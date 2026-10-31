# SeatFlow 生产安全加固验收记录（V1.9）

- 日期：2026-10-31
- 环境：Windows 11 26300 / Docker Desktop（Linux 容器）/ JDK 21 构建、`eclipse-temurin:17-jre` 运行
- 启动方式：`docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --build`
- 结论：AC-26、AC-27 通过；预约/管理链路无回归；未达成的项如实列在“遗留”。

## 1. 凭据不再内置

| 项 | 加固前 | 加固后 | 证据 |
| --- | --- | --- | --- |
| MySQL root / 应用口令 | Compose 明文 `seatflow` | `MYSQL_ROOT_PASSWORD_FILE` / `MYSQL_PASSWORD_FILE` 读 `/run/secrets/` | `docker-compose.yml` secrets 段 |
| JWT 密钥 | `application.yml` 开发默认值 | `${JWT_SECRET:}`，空值时 `JwtService` 抛 `IllegalStateException` | 单测 `rejectsMissingSecret` |
| 管理员种子口令 | `Admin@123456` | `${ADMIN_PASSWORD:}`，空值时 `AdminInitializer` 跳过种子 | 单测 `skipsSeedWhenPasswordIsBlank` |
| 注入方式 | `environment` 明文 | `SPRING_CONFIG_IMPORT=optional:configtree:/run/secrets/` + secret→配置键映射 | `docker inspect` env 无口令 |

口令文件由 `bash scripts/init-secrets.sh` 生成（`openssl rand -hex`，管理员口令 `Admin@<16 hex>`），`secrets/*.txt` 与 `secrets/tls/` 均被 `.gitignore` 排除：

```console
$ git ls-files secrets/
secrets/.gitignore
secrets/README.md
```

### 旧默认口令已失效

```console
POST https://127.0.0.1:8081/api/auth/admin/login  (password=Admin@123456, 验证码正确)
{"code":20002,"message":"账号或密码错误","data":null}

POST 同路径（password=secrets/admin_password.txt）
{"code":0,"message":"success","data":{"token":"eyJhbGciOiJIUzUxMiJ9..."}}
```

管理员口令轮换后同时更新了 MySQL 中已存在的 `admin` 记录（Docker secrets 不会改写已有数据卷，需在 README 记录的轮换步骤里通过管理端重置密码接口完成）。

## 2. 端口收敛

```console
$ docker ps --filter name=seatflow --format "{{.Names}}\t{{.Status}}\t{{.Ports}}"
seatflow-admin   Up (healthy)   0.0.0.0:8081->443/tcp, [::]:8081->443/tcp
seatflow-app     Up (healthy)   8080/tcp
seatflow-redis   Up (healthy)   6379/tcp
seatflow-mysql   Up (healthy)   3306/tcp, 33060/tcp

$ # netstat 探测宿主机监听
13308 closed
16380 closed
8080  closed
```

- 生产 `docker-compose.yml`：MySQL/Redis 无 `ports`，应用仅 `expose: 8080`，只有管理端发布 `8081`。
- 开发调试需要直连时叠加 `docker-compose.dev.yml`，端口一律绑定 `127.0.0.1`。

## 3. 网关响应头与限流

`/`、`/api/*`、`/healthz` 三条路由实测（TLS 模式）：

```console
HTTP/1.1 200 OK
Server: nginx                       # server_tokens off，无版本号
Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline';
  img-src 'self' data:; font-src 'self' data:; connect-src 'self'; object-src 'none';
  frame-ancestors 'none'; base-uri 'self'; form-action 'self'
Strict-Transport-Security: max-age=31536000; includeSubDomains
X-Frame-Options: DENY
X-Content-Type-Options: nosniff
Referrer-Policy: strict-origin-when-cross-origin
Permissions-Policy: geolocation=(), microphone=(), camera=()
```

修复点：`/healthz` 原先用 `add_header Content-Type text/plain`，Nginx 中 `location` 内出现 `add_header` 会中断 `server` 级继承，导致该路由丢失全部安全头；改为 `default_type text/plain` 后三条路由响应头一致。

Nginx 层限流（`rate=20r/s`、`burst=40`、`limit_req_status 429`），70 个并发请求实测：

```console
前 30 个 → 200；随后 40 个 → 429
GET /healthz → 200（不在 /api 限流域内）
```

应用层限流同时生效：Nginx 放行到后端的一批请求触发 `{"code":10005,"message":"请求过于频繁"}`，验证码 30 次/分钟/IP 的 Redis 计数窗口过后自动恢复。

## 4. 验证码与管理员隔离（回归）

| 用例 | 结果 |
| --- | --- |
| 正确验证码 + 正确口令登录 | `code=0`，返回 `role=1` 的 JWT |
| 同一验证码复用 | `code=20005 验证码错误或已过期`（Redis key 在校验前删除） |
| 持新 token 调 `/api/admin/logs` | `code=0`，返回操作日志分页 |

## 5. 测试与构建

| 套件 | 数量 | 结果 |
| --- | --- | --- |
| 单元测试（`mvn test`） | 23 | 全部通过（新增 `rejectsMissingSecret`、`skipsSeedWhenPasswordIsBlank`、`seedsAdminWhenPasswordIsProvided`） |
| 集成测试（`scripts/test-integration.sh`，隔离 MySQL 13309 / Redis 16390） | 23 | 全部通过，`BUILD SUCCESS` |
| Vue 管理端 | `npm run build` | 通过（镜像内 `npm ci` + Vite 构建，产物 75.7MB 运行层） |

## 6. 遗留

1. 生产 Redis 未设 `requirepass`/ACL：当前仅靠“不发布宿主端口”收口，跨主机或多实例部署前必须补上。
2. 本机使用自签证书，只验证 HTTPS 链路；正式域名证书与 `server_name` 未配置。
3. TLS overlay 只发布 443，`nginx-tls.conf` 的 80→301 跳转需另开 80 端口或由上游负载均衡才生效。
4. 管理员首次登录强制改密、服务端登出黑名单、依赖漏洞扫描仍未实现（文档中列为安全补强项）。
5. 单机 Compose 无 WAF/抗 DDoS 能力，`limit_req` 只覆盖应用层滥用。
