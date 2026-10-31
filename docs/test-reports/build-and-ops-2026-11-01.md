# SeatFlow 镜像构建与运维加固验收记录（V2.0）

- 日期：2026-10-31 ~ 2026-11-01
- 环境：Windows 11 26300 / Docker Desktop（Linux 容器）/ 构建 JDK 17（容器内 Maven）/ 本机 IDEA JDK 21
- 启动方式：`bash scripts/init-secrets.sh` 后 `docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --build`
- 结论：镜像瘦身与 Redis 口令接入、Nginx 上游解析修复、密钥门禁均通过实测；「去掉 `dependency:go-offline` + 国内 Maven 镜像」这一项**未完成端到端验证**（构建途中 Docker 引擎失去响应），如实标为遗留。

## 1. 镜像与构建实测

| 配置 | 冷构建（`--no-cache`） | 改一次源码后重建 | 镜像体积 | 运行用户 |
| --- | --- | --- | --- | --- |
| 基线：多阶段 Maven + `eclipse-temurin:17-jre` | 1104 s | 88 s | 519 MB | root |
| 试验 A：layertools 分层导出 + jlink + Alpine | 1171 s | 189 s | 199 MB | 非 root |
| **最终：fat jar 单层 COPY + jlink + Alpine** | 未单独冷测 | **39 s** | **198 MB** | **非 root（uid=100 seatflow）** |

最终镜像构成（`docker exec` 实测）：定制 JRE `/opt/java` 54.7 MB（25 个模块），应用 `/app` 47.2 MB，底座 `alpine:3.22` 12.9 MB。

体积较基线 **-62%**，且容器不再以 root 运行。

### 关于 BuildKit 缓存挂载的真实结论

原以为「容器内每次构建重复拉依赖」是缓存缺失，实测推翻了这一半假设：

- 冷构建（空缓存）基线 1104 s、瘦身 1171 s，**缓存挂载对首次构建没有任何收益**。
- 在 `~/.m2` 缓存挂载已经 warmed 的情况下，改动 `pom.xml` 触发 `dependency:go-offline` 重跑，构建 **超过 20 分钟仍未结束**（被手动终止）。`go-offline` 会对每个构件做远程元数据复核，本机到 Maven Central 的链路把它变成了主要耗时。
- 因此真正的修法是**去掉 `dependency:go-offline`**，只保留一次 `mvn package`，并配国内镜像。该组合的构建日志显示 27 s 时已完成依赖解析并进入 `Compiling 119 source files`，但随后 Docker 引擎失去响应，**未能跑完构建，故未纳入本次提交**。配置与 settings.xml 已留在待办区 `D:\_tools\seatflow-next-round\settings.xml`。
- 附带收益：瘦身版把 432 MB 的 Ubuntu 底座换成 12.9 MB Alpine，少了大底座的层导出，日常改代码重建从 88 s 降到 39 s。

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

## 5. 容器内功能回归（瘦身后镜像）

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

排查记录：Git Bash 里用 `curl -d` 直接发中文 JSON 会被转成 GBK 字节，导致服务端 `HttpMessageNotReadableException` → 通用 `10001 参数校验失败`。该现象一度被误判为定制 JRE 缺模块；用纯 ASCII 请求体走同一网关即 `code=0`，容器内 `wget --post-data` 发中文也正常，确认与镜像无关，故**没有**为此把 `jdk.localedata` 留在 jlink 列表里。

验收数据已清理：`room/time_slot/reservation/notification/check_in/violation/waitlist` 与测试学生账号归零，Redis 余量键清空；`operation_log` 作为审计记录保留。

## 6. 测试

| 套件 | 数量 | 结果 |
| --- | --- | --- |
| 单元测试 `mvn test` | 23 | 全部通过 |
| 集成测试 `scripts/test-integration.sh` | 23 | 全部通过 |
| 密钥门禁（集成脚本内） | 9 项 | `Secret gate passed.` |

## 7. 遗留

1. **未完成**：去掉 `dependency:go-offline` + 国内 Maven 镜像的单次 Maven 调用构建，需在一次健康的 Docker 会话里跑完并复测体积/耗时。
2. **阻塞中**：Docker Desktop 引擎在最后一次构建后失去响应（`docker version` 超时）。重启会连带影响 flashtix/pzshop 的容器，需用户确认后再操作。
3. Redis ACL 分级用户、依赖与镜像漏洞扫描、管理员首登强制改密、服务端登出黑名单未做。
4. 本机自签证书；`jdk.localedata` 结论仅在本机 Alpine/musl 组合下验证。
