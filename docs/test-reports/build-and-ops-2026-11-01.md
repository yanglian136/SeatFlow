# SeatFlow 镜像构建与运维加固验收记录（V2.0）

- 日期：2026-10-31 ~ 2026-11-01
- 环境：Windows 11 26300 / Docker Desktop（Linux 容器）/ 构建 JDK 17（容器内 Maven）/ 本机 IDEA JDK 21
- 启动方式：`bash scripts/init-secrets.sh` 后 `docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --build`
- 结论：镜像瘦身（含去除 `dependency:go-offline` + 国内 Maven 镜像）、Redis 口令接入、Nginx 上游解析修复、密钥门禁均通过实测与容器内功能回归。

## 1. 镜像与构建实测

| 配置 | 冷构建（`--no-cache`） | 改一次源码后重建 | 改 `pom.xml` 后重建 | 镜像体积 | 运行用户 |
| --- | --- | --- | --- | --- | --- |
| 基线：多阶段 Maven + `go-offline` + `eclipse-temurin:17-jre` | 1104 s | 88 s | 需重跑 `go-offline`（≈冷构建） | 519 MB | root |
| 试验 A：`go-offline` + layertools 分层导出 + jlink + Alpine | 1171 s | 189 s | >1200 s 未跑完（手动终止） | 199 MB | 非 root |
| **最终：单次 `mvn package` + 国内镜像 + jlink + Alpine** | 未单独冷测 | 32–41 s | **32 s** | **198 MB** | **非 root（uid=100 seatflow）** |

最终镜像构成（`docker exec` 实测）：定制 JRE `/opt/java` 54.7 MB（25 个模块），应用 `/app` 47.2 MB，底座 `alpine:3.22` 12.9 MB。

体积较基线 **-62%**，容器不再以 root 运行，改 `pom.xml` 的重建从「20 分钟跑不完」降到 **32 秒**。

### 关于 BuildKit 缓存挂载的真实结论

原以为「容器内每次构建重复拉依赖」是依赖缓存缺失，实测推翻了这一半假设：

- 冷构建（空缓存）基线 1104 s、瘦身 1171 s：**缓存挂载对首次构建没有任何收益**。
- 在 `~/.m2` 缓存挂载已经 warmed 的情况下，改动 `pom.xml` 触发 `dependency:go-offline` 重跑，构建 **超过 20 分钟仍未结束**（手动终止）。`go-offline` 会对每个构件做远程元数据复核，本机到 Maven Central 的链路使这一步成为主要耗时。
- 真正的修法是**去掉 `dependency:go-offline`**：`docker/Dockerfile` 只保留一次 `mvn -s /root/maven-settings.xml -Dmaven.test.skip=true package`，配合 `docker/settings.xml` 的阿里云 `central` 镜像。settings 放在缓存挂载之外（`/root/maven-settings.xml`），否则会被挂载点遮蔽。
- 该组合已完整跑通并部署：构建 41 s、改 pom 后 32 s、镜像 198 MB，容器 healthy，预约链路回归通过。
- 附带收益：432 MB 的 Ubuntu 底座换成 12.9 MB Alpine，少了大底座的层导出。
- 海外环境删掉 `<mirror>` 块即回落 Maven Central，构建行为不变。

### 一次误判的记录

去掉 `go-offline` 的首次尝试曾在 `commons-io:2.12.0` 的构件描述读取上失败；当时归因于「Central 不稳」。改用镜像后同一步骤 32 s 通过，说明是远程解析失败而非配置不可行——记录以免下次重复怀疑。

### 基础镜像获取

`eclipse-temurin:17-jdk-alpine` / `17-jre-alpine` / `alpine:3.22` / `maven:3.9-eclipse-temurin-17` 直连 Docker Hub 超时，改由 `docker.1ms.run` 拉取后 `docker tag` 回短名，Dockerfile 保持公共名称不变。

## 2. Redis 口令接入

`docker-compose.yml` 的 Redis 改为 `--requirepass "$(cat /run/secrets/redis_password)"`，应用侧通过 configtree 注入 `spring.data.redis.password`；健康检查带 `-a` 认证。实测：

```console
$ docker exec seatflow-redis redis-cli ping
NOAUTH Authentication required.

$ docker exec seatflow-redis sh -c 'redis-cli -a "$(cat /run/secrets/redis_password)" --no-auth-warning ping'
PONG
```

`scripts/init-secrets.sh` 新增 `redis_password.txt`（`openssl rand -hex 24`，已被 `secrets/.gitignore` 排除）。开发直连 `127.0.0.1:16380` 需 `redis-cli -a "$(cat secrets/redis_password.txt)"`。

## 3. Nginx 上游解析修复（真实缺陷）

现象：应用容器重建后，网关 `/api` 持续 `502 Bad Gateway`，而容器内直连 `127.0.0.1:8080` 正常。

根因：`proxy_pass http://app:8080;` 里的静态主机名只在 nginx **加载配置时解析一次**并记住 IP；应用重建换了 IP，nginx 仍打旧地址。

修复：两份 nginx 配置改用 Docker 内置 DNS + 变量 upstream：

```nginx
resolver 127.0.0.11 valid=10s ipv6=off;
...
set $seatflow_upstream http://app:8080;
proxy_pass $seatflow_upstream;
```

验证：`docker restart seatflow-app`（新 IP `172.20.0.4`）后**不重启网关**，`GET /api/auth/captcha` 返回 200。

## 4. 密钥/端口回退门禁

新增 `scripts/check-secrets.sh`，并接入 `scripts/test-integration.sh` 末尾（任一项失败则整体失败）。检查五类：非空默认口令、明文凭证、Compose 内联口令、生产端口发布范围、dev 覆盖 loopback、secrets 文件是否被跟踪/暂存。

- 当前仓库：9 项全部 ok，`Secret gate passed.`
- 沙箱注入两类回退（把 `${DB_PASSWORD:}` 改回 `${DB_PASSWORD:seatflow}`；给 app 加 `ports: - "3306:3306"`）：脚本分别报 `FAIL: ... non-empty secret default` 与 `FAIL: only the admin service may publish host ports`，退出码 1。

## 5. 容器内功能回归

同一套链路在两个镜像变体上各跑一次（`go-offline` 分层版与最终单次调用版），结果一致：

| 步骤 | 结果 |
| --- | --- |
| 验证码 + 管理员登录（TLS 网关） | `code=0`，token 290 字符 |
| 创建自习室 / 批量生成时段 | `code=0`，`created=6, skipped=0` |
| 学生注册 + 登录 | `code=0`，token 296 字符 |
| 创建预约 | `code=0`，`statusText=待签到` |
| Redis 余量 | 5 → 4（Lua 预占生效，需带口令读取） |
| MySQL 预约数 | 1 |
| 取消预约 | `code=0`，`status=2 已取消`，Redis 余量 4 → 5 |
| 中文 JSON 序列化 | `/api/admin/logs` 正常返回 `detail":"批量生成时段"`（无需 `jdk.localedata`） |
| 应用重启后网关 | `docker restart seatflow-app` 换 IP 后 `/api` 仍 200，无需重启 Nginx |

排查记录：Git Bash 里用 `curl -d` 直接发中文 JSON 会被转成 GBK 字节，导致服务端 `HttpMessageNotReadableException` → 通用 `10001 参数校验失败`。该现象一度被误判为定制 JRE 缺模块；用纯 ASCII 请求体走同一网关即 `code=0`，容器内 `wget --post-data` 发中文也正常，确认与镜像无关，故**没有**为此把 `jdk.localedata` 留在 jlink 列表里。

验收数据已清理：两轮共 3 个测试自习室、18 个时段、预约/站内信/签到/违约/候补及测试账号全部归零，Redis 余量键清空；`operation_log` 作为审计记录保留。

## 6. 测试

| 套件 | 数量 | 结果 |
| --- | --- | --- |
| 单元测试 `mvn test` | 23 | 全部通过 |
| 集成测试 `scripts/test-integration.sh` | 23 | 全部通过 |
| 密钥门禁（集成脚本内） | 9 项 | `Secret gate passed.` |

## 7. 过程事件

- 中途 Docker Desktop 引擎一度无响应（`docker version` 超时、`system df` 返回 500），几分钟后自行恢复；期间未重启 Docker Desktop，也未触碰 flashtix/pzshop 的容器。
- 因此产生了一次保守回退：那一版镜像在只跑到编译的情况下被判定为「未验证」，先提交已验证的配置，恢复后再补完验证——最终数字见上表。

## 8. 遗留

1. Redis ACL 分级用户、依赖与镜像漏洞扫描（OWASP Dependency-Check / trivy）、管理员首登强制改密、服务端登出黑名单未做。
2. 本机自签证书；正式域名证书与 `server_name` 待配置。
3. 最终版镜像未单独做 `--no-cache` 冷构建计时（该场景由 Maven 依赖下载量决定，两轮实测为 1104 s / 1171 s，换国内镜像后预期显著下降但未实测，不写结论）。
4. `jdk.localedata` 的取舍结论仅在本机 Alpine/musl 组合下验证。
