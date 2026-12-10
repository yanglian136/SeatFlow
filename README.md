# SeatFlow

校园自习室预约与排队系统（项目代号：StudyRoom-Booking）。

基于 **Spring Boot 3.2.5 + MyBatis-Plus 3.5.5 + MySQL 8.0 + Redis 7 + JWT** 的预约、签到、超时释放与违约管理闭环，重点展示 Redis 原子扣减、数据库条件更新兜底、延迟队列与并发一致性处理；配套 **Vue 3 + Vite + Element Plus** 管理端。

> **提交前默认动作**：`PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast`（约 5 分钟：静态密钥门禁 + 单测 + 集成 + 构建 + 部署 + 端口断言 + 七链路冒烟 + P95 预算与回归，退出码非 0 就别 push）。
> 发布前再跑一次完整档 `PERF_SNAPSHOT=1 bash scripts/verify-release.sh`（多一步备份与恢复演练）。
> 只有 Prometheus 在跑时第 9 步才有数据。**一条命令把演示栈按默认验收需要的形态起齐**（生产 Compose + TLS 网关 + Prometheus overlay，含旧卷迁移与健康等待）：`bash scripts/up-demo.sh`；不需要指标时 `NO_OBSERVABILITY=1`。演示前 `bash scripts/seed-demo.sh` 造数据，`PURGE=1` 清掉。

## 当前进度

- 需求分析：V2.7 完成（P0/P1/P2、部署、安全加固、镜像优化、持久化、备份与验收脚手架、学生端页面均已入档）
- 工程骨架：完成（Spring Boot、MyBatis-Plus、MySQL schema、统一响应/异常、实体与 Mapper）
- P0 鉴权模块：完成（注册、登录、BCrypt、JWT、RBAC、个人信息、违约记录、管理员种子；服务端登出撤销、种子管理员首登强制改密）
- P0 自习室与时段模块：完成（房间 CRUD、时段批量生成、余量查询、Redis 余量缓存）
- P0 预约创建/取消/签到：完成（Redis Lua 预扣减、MySQL 条件更新、限约、迟到取消违约）
- P0 超时自动取消：完成（Redis ZSet 延迟队列 + MySQL 扫描兜底）
- P0 管理端：完成（预约筛选、手动核销、用户查询、解除限制、重置密码）
- P0 系统支撑：完成（Swagger/OpenAPI、Actuator、缓存指标、`/actuator/prometheus` 抓取 + 可选 Prometheus overlay、Docker Compose 配置）
- P1 接口限流与统计：完成（登录/注册/预约/签到/管理写操作限流，管理员统计看板）
- P1 候补队列：完成（满员排队、释放事件通知队首、5 分钟确认）
- P1 余量对账：完成（定时比对 Redis/MySQL 并修正缓存）
- P1 动态规则配置：完成（`sys_config` 持久化，管理员修改后立即生效）
- P2 预约提醒：完成（开始前 30 分钟生成站内信，幂等去重，提供已读接口；候补席位释出也发一条站内信 `type=2`）
- P2 管理员操作日志：完成（记录核销、解封、容量调整、规则修改等操作及成功/失败结果）
- Vue 3 管理端：完成（验证码登录、看板、自习室/时段、预约核销、用户、规则、操作日志；浏览器验收与 `npm run build` 通过）
- 管理端验证码：完成（4 位 SVG 图形码，Redis 2 分钟有效，单次校验；普通登录拒绝管理员账号）
- Docker Compose 生产部署：完成（MySQL + Redis + 应用 + Nginx 管理端，`8081` 页面与 `/api` 反代验收通过）
- 生产安全加固：完成（Docker secrets、只发布 8081 且绑 `127.0.0.1`、Redis `requirepass`、Nginx CSP/限流、可选 TLS 覆盖、密钥回退门禁已本地验证）
- 镜像与构建优化：完成（jlink 定制 JRE + Alpine 非 root，后端镜像 519MB → 198MB；改 `pom.xml` 重建 >20 分钟 → 32 秒）
- JMeter HTTP 验收：完成（业务正确性通过；P95 审计完成，300ms 目标在当前同机测试拓扑下不可验证）
- 下一阶段：后续性能架构优化与可选增强

## 文档

- [需求分析文档](docs/需求分析文档.md)

## 技术栈

| 层次 | 选型 |
| --- | --- |
| 后端 | Java 17、Spring Boot 3.2.5、MyBatis-Plus 3.5.5 |
| 数据 | MySQL 8.0、Redis 7 |
| 认证 | JWT（HS256，2 小时）、BCrypt |
| 接口文档 | springdoc-openapi（Swagger UI） |
| 管理端前端 | Vue 3、Vite、TypeScript、Element Plus、Pinia、Vue Router、Axios |
| 测试 | JUnit 5、Spring Boot Test、Maven Failsafe、JMeter（压测阶段） |
| 部署 | Docker Compose + Nginx + Docker secrets + BuildKit | 四容器一键启动；生产仅暴露 8081；后端镜像 jlink 定制 JRE + Alpine 非 root（198MB）；支持可选 TLS 覆盖 |

## 已落地内容

### 基础骨架

- `src/main/resources/db/schema.sql`：7 张核心业务表、P2 的 `notification`/`operation_log` 表，以及 P1 的 `sys_config` 动态规则配置表。
- 预约表使用 `active_flag` 生成列 + `(user_id, slot_id, active_flag)` 唯一索引，保证同一用户同一时段最多一个有效预约。
- 统一响应体 `Result<T>`、分页结构 `PageResult<T>`、错误码、业务异常与全局异常处理。
- MyBatis-Plus 分页插件、全表更新/删除拦截、实体与 `BaseMapper`。
- Jackson 时间格式统一为 `yyyy-MM-dd HH:mm:ss` / `yyyy-MM-dd` / `HH:mm`。

### 鉴权模块（P0）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/auth/register` | POST | 学号注册，BCrypt 存储密码 |
| `/api/auth/captcha` | GET | 获取管理端图形验证码（SVG，Redis 2 分钟有效） |
| `/api/auth/admin/login` | POST | 管理端登录，校验图形验证码并签发 JWT |
| `/api/auth/login` | POST | 学生登录；管理员账号会返回 `20004`，需走管理端登录 |
| `/api/auth/logout` | POST | 登出：把当前令牌的 `jti` 写入 Redis 拒绝名单，此后再用该令牌返回 `10002`（V2.4） |
| `/api/users/me` | GET | 当前用户信息 |
| `/api/users/me` | PUT | 修改昵称/联系方式（P1） |
| `/api/users/me/password` | PUT | 自助改密（原密码 + 新密码）；种子管理员与被重置密码的用户必须先走这里（V2.4） |
| `/api/users/me/violations` | GET | 违约记录、当前计数与封禁状态，分页 |

- JWT 载荷包含 `userId`、`studentNo`、`role`、`jti`、`pwd`（首登待改密标记）、签发/过期时间；密钥长度不足 32 字节时启动失败。
- 鉴权拦截器保护 `/api/**`，公开接口为注册、学生登录、验证码与管理端登录；`/api/admin/**` 额外校验管理员角色。
- 服务端登出把令牌 `jti` 写入 Redis 拒绝名单，按令牌撤销；Redis 不可用时拒绝放行（`50002`）而不是当成有效。
- 种子管理员与被管理员重置密码的用户带"首登强制改密"标记：登录令牌只放行 `GET /api/users/me`、`PUT /api/users/me/password` 与登出，其余返回 `20006`；改密后必须重新登录。
- 改密与重置密码都会自增 `user.token_version`，拦截器逐请求比对 JWT 里的 `tv`：**该账号此前签发的所有令牌一起失效**（不只是提交改密的那一枚），因此管理员重置密码后旧会话立刻被踢；升级前签发、不带 `tv` 的令牌按 0 兼容。
- 管理端验证码为 4 位 SVG 图形码，验证码服务端存 Redis、2 分钟过期、校验一次即失效；普通登录接口拒绝管理员账号，避免绕过验证码。
- 用户密码不会出现在任何响应中，实体字段带 `@JsonIgnore`。
- 管理员种子账号由 `AdminInitializer` 在启动时按环境变量创建，已存在则跳过。

### 自习室与时段模块（P0）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/rooms` | GET | 学生查看启用中的自习室，可按位置筛选 |
| `/api/rooms/{id}` | GET | 自习室详情 |
| `/api/rooms/{id}/slots?date=` | GET | 查询某日时段容量与余量（仅今天起 7 天） |
| `/api/admin/rooms` | GET/POST | 管理端自习室列表/新增 |
| `/api/admin/rooms/{id}` | PUT/DELETE | 修改/停用自习室 |
| `/api/admin/slots/batch` | POST | 按日期范围、星期、时长批量生成时段 |
| `/api/admin/slots?roomId=&date=` | GET | 管理端查看时段余量 |

- 批量生成支持幂等：相同 `(自习室, 日期, 开始时间, 结束时间)` 的时段跳过；重叠或超出开放时间返回 `30014`。
- 余量优先从 Redis `seatflow:slot:remain:{slotId}` 读取；未命中时从 MySQL 初始化并写入 TTL；Redis 故障时降级直查 MySQL。
- 学生查询限制为今天起 7 天；时段返回 `BOOKABLE / FULL / ONGOING / ENDED / DISABLED` 与 `bookable` 标志。
- `SlotRemainCache` 记录命中/未命中计数，日志可查看缓存命中率（后续接入 Micrometer）。

### 预约模块（P0）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/reservations` | POST | 创建预约，返回 16 位签到码与签到窗口 |
| `/api/reservations/my` | GET | 我的预约，按状态筛选、分页 |
| `/api/reservations/{id}` | GET | 预约详情（仅本人） |
| `/api/reservations/{id}/cancel` | POST | 取消预约 |
| `/api/reservations/{id}/checkin` | POST | 提交签到码完成签到 |

- 创建预约采用 Redis Lua 原子检查重复、每日/待签到限额并预扣余量，再由 MySQL 条件更新兜底；数据库条件更新失败会补偿 Redis。
- 同一用户同一时段最多一个有效预约；每日最多 3 次（按 `slot_date`），同时最多 2 个待签到。
- 免费取消窗口为开始前 30 分钟；迟到取消会写入违约记录，累计 3 次封禁 7 天。
- 签到窗口为开始前 15 分钟至开始后 15 分钟；一单一签到，重复签到被拒绝。
- 创建事务先扣减时段热点行再插入预约，避免外键共享锁升级导致并发死锁，并对死锁重试一次。
- 超时任务双通道：Redis ZSet 延迟队列每 30 秒轮询，MySQL 每 60 秒扫描 `status=0 AND expire_at < NOW()`；处理时幂等置为超时取消、释放容量并记违约。

### 管理端（P0）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/admin/reservations` | GET | 按自习室/日期/状态/学号筛选预约并分页 |
| `/api/admin/reservations/{id}/checkin` | POST | 管理员手动核销（`[S-15min, E)` 窗口，记录操作人） |
| `/api/admin/users` | GET | 用户列表，按学号/昵称搜索 |
| `/api/admin/users/{id}/unban` | PUT | 解除违约限制并重置当前周期计数 |
| `/api/admin/users/{id}/password` | PUT | 重置用户密码 |
| `/api/admin/stats` | GET | 按日期/自习室查看预约量、签到率、取消率、超时与违约数 |
| `/api/admin/config` | GET/PUT | 查看/修改动态限约、签到、违约规则 |
| `/api/admin/slots/{id}` | PUT | 调整时段容量，不得低于已占用量 |
| `/api/admin/logs` | GET | 操作日志，支持 action/targetType/targetId/operatorId/result 筛选 |

- 管理员接口统一由鉴权拦截器校验 `ADMIN` 角色。
- 手动核销跳过学生端 `+15min` 截止，但不得晚于时段结束；签到记录写入 `operator_type=1` 与管理员 ID。
- 统计口径：签到率 = 已签到 / (已签到 + 超时取消)，取消率 = 主动取消 / 总预约量。
- 动态规则存储在 `sys_config`，启动时加载；修改后新的预约/签到/取消立即按新规则执行，已有预约的 `expire_at` 快照不回溯。
- 时段容量调整使用行锁 + `已占用 = capacity - remaining` 校验；调整成功后按 `afterCommit` 删除 Redis 余量缓存，避免旧值回填。

### 系统支撑（P0）

- Swagger UI：`http://localhost:8080/swagger-ui/index.html`；OpenAPI JSON：`/v3/api-docs`。
- 健康检查：`/actuator/health`；指标端点：`/actuator/metrics`。
- 自定义指标：`seatflow.slot_remain.cache.hits`、`seatflow.slot_remain.cache.misses`、`seatflow.slot_remain.cache.hit_rate`、`seatflow.perf.redis_fast_reserve`、`seatflow.perf.db_persist`。
- Docker Compose：`docker compose up -d --build` 启动 MySQL、Redis、应用与管理端；生产模式只发布管理端 `8081` 且只绑回环（TLS 形态同时发布 `127.0.0.1` 与 `::1`），MySQL/Redis/应用仅容器内网络可达。
- 凭据通过 Docker secrets 注入：MySQL root/应用密码、JWT 密钥、管理员种子密码；secret 文件由 `scripts/init-secrets.sh` 生成且不入库。
- 管理端使用 `web-admin/Dockerfile` 多阶段构建，Nginx 托管静态资源并将 `/api` 反向代理到 `app:8080`；已启用 CSP、X-Frame-Options、Referrer-Policy、Permissions-Policy 与 `/api` 20r/s 限流。
- 可选 TLS：`docker-compose.tls.yml` + `web-admin/nginx-tls.conf`，将 8081 改为 HTTPS；本机证书由 `bash scripts/gen-tls.sh` 生成（本地 CA + 带 SAN 的服务证书，397 天），生产把 `secrets/tls/` 换成域名证书即可。
- 后端使用 `docker/Dockerfile` 多阶段构建，应用连接容器内 `mysql:3306` / `redis:6379`，时区固定 `Asia/Shanghai`。
- 接口限流（P1）：登录 5 次/分钟/IP、注册 3 次/小时/IP、预约与签到 10 次/分钟/用户、管理端写操作 30 次/分钟；Redis 不可用时放行并记录日志，测试 profile 关闭。

### 候补队列（P1）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/waitlist` | POST | 满员时段加入候补 |
| `/api/waitlist/my` | GET | 我的候补列表与通知状态 |
| `/api/waitlist/{id}` | DELETE | 取消候补 |
| `/api/waitlist/{id}/confirm` | POST | 在通知有效期内确认并创建预约 |

- 同一用户同一时段只能有一个排队中/已通知候补；热门时段按加入时间排序。
- 预约取消或超时释放容量后，通过领域事件通知队首，状态变为“已通知”，确认窗口 5 分钟。
- 确认时复用正常预约创建流程；座位被他人抢走或额度/封禁拦截时，候补失效并顺延下一位。
- 这是 P1 的弱保证：不预占座位，通知后仍需实时抢余量；严格保序预占列入后续版本。

### 站内提醒（P2）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/notifications/my` | GET | 我的站内信，支持 `unreadOnly`、`page`、`size` |
| `/api/notifications/unread-count` | GET | 未读条数（侧栏角标用；与 `my?unreadOnly=true` 的 `total` 同口径，由集成用例盯着） |
| `/api/notifications/{id}/read` | POST | 标记单条通知已读 |
| `/api/notifications/read-all` | POST | 标记全部未读通知已读 |

- `ReminderScheduler` 默认每 60 秒扫描一次，将未来 30 分钟内开始且仍为待签到的预约生成站内信；提醒时长、扫描间隔、批量大小可通过 `seatflow.reminder.*` 配置。
- 通知按 `(reservation_id, type)` 唯一键去重，即使多实例或重复扫描也只生成一条；已取消、已签到和已过开始时间的预约不会收到提醒。
- 站内信不依赖邮件、短信或消息中间件，符合文档「不引入消息推送中间件」的约束。

### 管理员操作日志（P2）

| 操作 | action | targetType |
| --- | --- | --- |
| 手动核销 | `RESERVATION_CHECKIN` | `RESERVATION` |
| 解除违约限制 | `USER_UNBAN` | `USER` |
| 重置用户密码 | `USER_RESET_PASSWORD` | `USER` |
| 新增/修改/停用自习室 | `ROOM_CREATE` / `ROOM_UPDATE` / `ROOM_DISABLE` | `ROOM` |
| 批量生成时段 | `SLOT_BATCH_CREATE` | `ROOM` |
| 调整时段容量 | `SLOT_CAPACITY_UPDATE` | `SLOT` |
| 修改动态规则 | `CONFIG_UPDATE` | `CONFIG` |

- 每条日志记录操作人 ID/学号快照、操作时间、目标类型与 ID、成功（`result=1`）或失败（`result=0`）、操作说明与失败原因。
- 操作成功与业务失败都会落日志；日志写入失败只记录错误日志，不影响管理员业务操作。
- 审计日志不设置外键，保留用户/目标快照，避免用户删除后丢失追溯记录。
- 查询示例：`GET /api/admin/logs?action=SLOT_CAPACITY_UPDATE&result=0&page=1&size=20`。

### 余量对账（P1）

- `CacheReconciliationService` 每 5 分钟扫描未来时段，比较 Redis `seatflow:slot:remain:{slotId}` 与 MySQL `remaining`。
- 发现偏差时以 MySQL 为准修正 Redis 并输出告警日志；Redis 不可用时跳过本轮，不影响业务主链路。

> 已在本机完成四容器健康验收；当前运行的是 TLS 覆盖（本地 CA 签发的证书，SAN 覆盖 `127.0.0.1` 与 `localhost`）：管理端 <https://127.0.0.1:8081>，验证码登录与 `/api` 反代通过，`bash scripts/check-tls.sh` 按浏览器的方式验证握手。生产替换 `secrets/tls/` 中的证书并把 `server_name _` 改为域名即可。

## 生产安全加固

- 凭据：MySQL root/应用口令走 `MYSQL_*_PASSWORD_FILE`，Redis 走 `--requirepass` + secret，JWT 密钥、数据源密码、Redis 密码、管理员种子口令走 `SPRING_CONFIG_IMPORT=optional:configtree:/run/secrets/`；`application.yml` 中敏感项默认值为空串，缺密钥时应用启动失败、缺管理员口令时跳过种子，镜像与仓库内不含可用凭证。
- 端口：生产 Compose 只发布管理端 `8081`，且只绑回环——基础 HTTP 形态是 `127.0.0.1:8081->80`，TLS 覆盖是 `127.0.0.1:8081->443` **加** `[::1]:8081->443`（两个族都算回环；只发 IPv4 时，`localhost` 解析到 `::1` 且不做回退的客户端——`curl -6`、Node 在 Windows 上的默认解析顺序——会直接 `connection refused`，看起来跟"服务挂了"一模一样。浏览器看不出来，因为它们会回退，而回退不该当契约）。MySQL/Redis 无宿主映射、应用仅 `expose`；开发直连用 `docker-compose.dev.yml`，同样绑回环。判据不再正则扫 YAML：`scripts/lib-loopback-ports.sh` 直接问 `docker compose config` 每条映射的 `host_ip`，并核对"映射条数 == 有 host_ip 的条数"（**裸写 `:8081:443` 根本没有 `host_ip` 字段**，那是"发布到所有网卡"，只查坏值会漏掉它）。反例见 `scripts/counterfactual-loopback-port.sh`。要从局域网访问请自行改回 `8081:80`，但那意味着同网段可明文看到管理员口令。连接开发 Redis 需带口令：`redis-cli -a "$(cat secrets/redis_password.txt)"`。
- 回归门禁：`bash scripts/check-secrets.sh` 检查配置文件是否又出现非空默认口令或明文凭证、生产是否只发布 `admin` 端口、生产与 TLS 覆盖是否只绑 loopback、dev 覆盖是否只绑 loopback、`secrets/*.txt` 与 `secrets/tls/` 是否被 git 跟踪或暂存、Compose `secrets:` 引用的文件是否都存在且未被跟踪（管理员那份必须指向 `.container`）、`secrets/tls/` 里那对证书是否**浏览器能用**（SAN 覆盖 `127.0.0.1`+`localhost`、能链到 `ca.pem`、剩余有效期 ≥30 天、私钥与证书匹配），以及 `nginx-tls.conf` 的 HSTS 是否又回到一年（长 pin + 过期证书 = 浏览器连"继续访问"都不给）；`bash scripts/check-tls.sh` 是同一件事的**在线**版本，对真实端口做带验证的握手；`bash scripts/test-schema-migration.sh` 检查 `schema.sql` 里每条具名约束/索引相对基线是否有变化、变化是否同批写进了 `scripts/migrate-db.sh`（`schema.sql` 只在空卷执行，旧卷靠迁移脚本追平）；`bash scripts/check-perf-uris.sh` 检查冒烟探针列表与快照判定列表是不是同一份来源。都挂在验收脚本的静态阶段，每个大类收尾再单独跑一次。
- 网关：`server_tokens off`、`client_max_body_size 1m`、`/api` 20r/s + burst 40（超限 429）；CSP/`X-Frame-Options`/`nosniff`/`Referrer-Policy`/`Permissions-Policy` 在 `/`、`/api/*`、`/healthz` 全路由生效。
- 网关上游解析：Nginx 对 `proxy_pass` 里的静态主机名只解析一次，应用容器重建换 IP 会导致 `/api` 长期 502；已改为 `resolver 127.0.0.11` + 变量 upstream，应用重启无需重启网关。
- TLS：`docker-compose.tls.yml` + `web-admin/nginx-tls.conf`（仅 TLSv1.2/1.3、HSTS `max-age=2592000`）。证书不再手工 `openssl req -x509` 拍一份：`bash scripts/gen-tls.sh` 生成本地 CA（`secrets/tls/ca.pem`，730 天）+ 带 SAN 的服务证书（397 天，链到该 CA），幂等——只在缺失、无 SAN、链不上或剩余不足 30 天时重签，`--force` 立刻重签，`--check` 只判不写。`bash scripts/up-demo.sh` 在 compose 之前跑它，并在重签后 force-recreate `admin`（单文件 bind mount 记住的是创建时的 inode，只换文件不重建容器等于没换）。
- 浏览器告警只由"根不受信"引起，与证书本身无关：一次性信任本地 CA 就变成正常小锁图标 `certutil -user -addstore -f secrets/tls/ca.pem`（只写当前用户存储，不需要管理员权限；撤销：`certutil -user -delstore ROOT "SeatFlow Local CA"`）。
- 已知限制：TLS 走的是本机自建 CA（不是公网信任链）；`up-demo.sh` / `check-tls.sh` / **TLS overlay 的容器健康检查**都已把验证打开（健康检查用镜像里的 openssl 做带 `-verify_return_error` 的握手，过期证书会让容器自己变 unhealthy，反例实测过），但 `smoke-container.sh`、`seed-demo.sh` 与 `ui-pass.js` 的浏览器侧仍按 `-k`/`--ignore-certificate-errors` 跑，功能验收不受根存储状态影响；TLS overlay 下 80→301 需另开 80 端口；Redis ACL 分级用户与镜像/依赖漏洞扫描未做；详见验收记录。
- 网关镜像里的 openssl 不是免费午餐：包自身 installed size 769 KiB，但 base `nginx:1.27-alpine` 带的 libcrypto3/libssl3 是 3.3.3-r0，`apk add openssl` 会连带把它们升到 3.3.7-r2，**实测新增镜像层 6.76MB**（libcrypto 4.3M + libssl 0.78M + openssl 0.77M），镜像 75.9→85.4MB（另含浮动 tag 的基础层漂移）。嫌大就把 `web-admin/Dockerfile` 里那行 `RUN apk add --no-cache openssl` 删掉并退回旧健康检查，一条 revert 的事。

实测证据与遗留项见 [security-hardening-2026-10-31.md](docs/test-reports/security-hardening-2026-10-31.md)。

## 镜像与构建

| 配置 | 冷构建 | 改一次源码后重建 | 改 `pom.xml` 后重建 | 镜像体积 | 运行用户 |
| --- | --- | --- | --- | --- | --- |
| 基线（多阶段 + `eclipse-temurin:17-jre`） | 1104s | 88s | 需重跑 `go-offline` | 519MB | root |
| 当前（单次 `mvn package` + 国内镜像 + jlink + Alpine） | 未单独计时 | 32–41s | 32s | 198MB | `seatflow`（uid=100） |

- 运行时镜像由 `jlink` 生成 25 个模块的定制 JRE（54.7MB）+ `alpine:3.22`（12.9MB）+ 应用 fat jar（47.2MB），并以非 root 用户运行。
- 关键修法是**删掉 `dependency:go-offline`**：它会对每个构件做远程元数据复核，实测本机即使 `~/.m2` 缓存挂载已热，改一次 `pom.xml` 仍超过 20 分钟跑不完；改为单次 `mvn package` 后同一场景 32 秒。
- `docker/settings.xml` 为容器内 Maven 配置阿里云 `central` 镜像；海外环境删掉 `<mirror>` 块即回落 Central，构建行为不变。
- BuildKit 缓存挂载 `--mount=type=cache,target=/root/.m2` 让 `~/.m2` 跨构建复用；对首次（空缓存）构建没有收益。
- **Dockerfile 不写 `# syntax=docker/dockerfile:1`**：这一行会让 BuildKit 每次构建都联网解析外部前端，镜像站 TLS 一抖就把门禁判红（2026-11-02 完整档真实踩过一次，其余基础镜像全部本地命中）。Docker 23+ 的内置前端已支持 `RUN --mount=type=cache`，本机在 Docker 29.9.2 上验证过；`web-admin/Dockerfile` 从来没用该指令也一直是正常构建。更老的 builder 需要时把首行加回来即可。
- 基础镜像在本机需从 `docker.1ms.run` 拉取后 `docker tag` 回公共名称（Docker Hub 直连不稳定）。

详见 [build-and-ops-2026-11-01.md](docs/test-reports/build-and-ops-2026-11-01.md)。

## Redis 持久化口径

- 生产 Redis 以 `--appendonly yes --appendfsync everysec` 运行，AOF 存于命名卷 `seatflow-redis-data`。
- **Redis 仍是缓存 + 延迟队列，MySQL 是唯一事实源**。AOF 消除的是重启后余量键全空导致的回源抖动和延迟队列丢失，不承担正确性：余量键缺失会 `SET NX` 懒重建，`CacheReconciliationService` 每 5 分钟以 DB 为准修正已有键，`ReservationExpireService` 每 60 秒做一次 DB 过期扫描兜底超时取消。
- 整库丢弃（`docker volume rm seatflow-redis-data`）的恢复代价 = 按需回源 + 最长 5 分钟对账窗口，期间不会超卖（扣减由 DB 条件更新把关）。

## 演示数据

```bash
bash scripts/seed-demo.sh                      # 1 间 DemoStudyRoom + 今天/明天各 6 个时段 + demo0001..3 各 1 条预约
WITH_HISTORY=1 bash scripts/seed-demo.sh       # 追加 1 条已签到 + 1 条临近取消（违约），看板对应卡片不再为 0
WITH_EXPIRE=1 bash scripts/seed-demo.sh        # 再追加 1 条真实超时取消（临时把签到延后分钟数降到 1，约 4 分钟）
PURGE=1 bash scripts/seed-demo.sh              # 清掉 Demo% 业务数据（默认保留 demo 账号）
PURGE=1 PURGE_USERS=1 bash scripts/seed-demo.sh # 连 demo 账号一起清（注册限流 3/小时/IP，慎用）
```

- 走 HTTP API 而不是直接写库：这样 Redis 余量键、计数器和校验路径与真实用户操作一致，不会出现"库里有余量、缓存没扣"的假数据。
- **命名空间与冒烟严格分开**：seed 用 `Demo*` 房名和 `demo*` 学号，冒烟只清理 `Smoke%` / `SMOKE%`，两者互不波及（已实测：seed 之后连跑冒烟，演示数据 3 条预约原样保留）。
- **口令对不上会自愈**：demo0001..3 若早已存在、但库里的口令不是当前的 `DEMO_PASSWORD`（早期用别的常量建过），登录会回 `20002`；脚本现在按依赖顺序删掉该账号的通知/候补/签到/违约/预约与账号行，清掉注册限流键后重注册（BCrypt 列不能 `UPDATE` 成已知值，只能让应用重写），随后重新登录继续造预约。实测本机三个账号全部自愈、3 条预约照常生成（过程中会遇到 5 次/分钟·IP 的登录限流，脚本会等 20 秒重试）。
- 幂等口径按**业务真实语义**写：每日限约统计的是当天所有预约（含已取消、已超时，取消不退额度），所以判断"今天是否已有数据"不能只看待签到；被 `30004/30006/30007` 这类规则拦下时按跳过处理，不算 seed 失败。历史行需要一个 2/5 分钟粒度、与既有时段**不重叠**的专用房 `DemoHistoryRoom`，超时那张卡通过管理端动态规则临时把签到延后分钟数降到 1 分钟真实跑出来，`trap` 保证任何退出路径都把规则还原。
- 实测：`WITH_EXPIRE=1` 全流程 271s，看板变成 `checkedIn=1 cancelled=1 timeout=1 violation=2`，规则复原回 15。
- 中文文案通过 UTF-8 文件 + `--data-binary` 发送（Git Bash 内联 `-d` 中文会被转成 GBK，服务端会当成解码失败）。

## 可观测性（可选）

应用暴露 `/actuator/prometheus`，但**只在容器网络内可达**：应用不发布宿主端口，Nginx 也只反代 `/api/`、`/healthz` 和前端路由，所以经 8081 访问 `/actuator/**` 拿不到指标。要看指标就叠加可选 overlay：

```bash
docker compose -f docker-compose.yml -f docker-compose.observability.yml up -d
# http://127.0.0.1:9091  （仅回环，Prometheus UI 与 API）
```

- 抓取配置在 `monitoring/prometheus.yml`（15s 一次，目标 `app:8080`），本地保留 7 天，数据在命名卷 `seatflow-prometheus-data`。
- 容器冒烟会直接在**运行镜像内**抓取一次并断言指标族，顺带证明 198MB 的 jlink 模块集够用；这条不能用 MockMvc 断言——`@SpringBootTest` 默认关闭指标导出。

### 用指标回答"P95 是从哪一分钟开始变差的"

`http.server.requests` 已打开百分位直方图（`management.metrics.distribution.percentiles-histogram`），因此 `histogram_quantile()` 有桶可用：

```promql
# 预约接口的 P95（1m 窗口看趋势；换成 [5m] 更平滑）
histogram_quantile(0.95,
  sum by (le) (rate(http_server_requests_seconds_bucket{uri="/api/reservations",status="200"}[1m])))

# 整体 QPS 与 5xx 占比
sum(rate(http_server_requests_seconds_count[1m]))
sum(rate(http_server_requests_seconds_count{status=~"5.."}[1m])) / sum(rate(http_server_requests_seconds_count[1m]))

# 变慢时先排堆与 GC
sum(jvm_memory_used_bytes{area="heap"})
rate(jvm_gc_pause_seconds_sum[1m])
```

- 桶位是配置项，容易被顺手删掉：冒烟会断言 `http_server_requests_seconds_bucket` 存在，删掉配置门禁直接变红。
- **`rate()` 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`**，不是查询写错：空闲系统请先打几个请求再查，或把窗口拉到覆盖最近一次流量。
- 2026-11-02 实测（容器栈，15s 抓取）：`GET /api/users/me`（含 JWT 解析 + 登出黑名单 Redis GET + `token_version` 主键读）P95 **27.3ms**；单独测得 Redis 往返 0.45ms、MySQL 主键读约 4.3ms。同拓扑 JMeter 200 并发/50 席位预约 P95 **3437ms**，与加这两次读之前的基线 3327ms（历史区间 3.3~4.3s）同档，**没有可测出的退化**，因此暂不合并这两次读；瓶颈仍是同一 `time_slot.remaining` 行的串行事务。
- **这些是运行期观测，不是验收结论**：300ms P95 目标在当前"压测机与应用同机"的拓扑下仍不可验证（同机底噪实测约 1s，见 `docs/test-reports/p95-audit-2026-10-31.md`）。指标能回答"什么时候开始劣化、是不是 GC/堆引起的"，不能替你宣布达标。
- 没做的：Grafana 面板、告警规则、`http.server.requests` 标签裁剪。

### 性能回归红绿灯

指标只有面板不算闭环，`bash scripts/perf-snapshot.sh` 把 P95 变成一条有退出码的命令：

```bash
bash scripts/perf-snapshot.sh                     # 默认查 6 个 uri，预算 500ms
P95_BUDGET_MS=200 bash scripts/perf-snapshot.sh    # 收紧预算
MIN_SAMPLES=5 bash scripts/perf-snapshot.sh        # 允许在更薄的流量上做回归比对
SNAPSHOT_REGRESSION_N=3 bash scripts/perf-snapshot.sh   # 中位数只取最近 3 行
PERF_LANE=cold bash scripts/perf-snapshot.sh       # 另开一条道：自己的基线与历史
WINDOW=10m URIS="/api/users/me" bash scripts/perf-snapshot.sh
```

- 读 Prometheus 的 `histogram_quantile(0.95, ...)`，与 `docs/test-reports/perf-snapshot-history-<UTC日>.tsv`（每天一个文件）里**最近 `SNAPSHOT_REGRESSION_N`（默认 5）行合格记录的中位数**比对（不再是"上一轮那一个数"），回退超过 20% **且绝对差 ≥ `MIN_REGRESSION_MS`（默认 50 毫秒）** 才判红。合格 = 状态 `PASS`/`FAIL`、同尺度、**同一 UTC 日**、样本 `>= MIN_SAMPLES`；这与 `run-jmeter.sh` 的中位数口径一致。当天的第一个文件会把现有 `perf-snapshot.tsv` 收养为自己的第一行。
- **有读数但零样本 = 不可信行**：容器刚重建时 micrometer 计数器是从零开始的，窗口里可能只落进一次抓取，于是 `histogram_quantile()` 给出一个数而 `increase()` 数出 0 笔（冷车道实测出现过 `PASS + 32.7ms + 0 样本`）。这类行现在**既不判红也不写进历史**，按"本轮无样本"处理：沿用上一轮数值、样本记 0、标注 `p95 read 32.7ms but the window counted 0 requests; untrustworthy, value carried forward`。历史文件因此只含真判过的行，越滚越干净。
- **测试数量为 0 直接判红**：`unit tests PASS 50s [43 tests]` 这个数字现在只朝一个方向可信——若哪天某个 profile 又把 surefire 跳过，阶段照样返回 0 而计数会是 `[0 tests]`，所以两个阶段都加了反向断言："阶段成功但一条结果都没写"就是失败，并提示去查 `skipTests` / `TEST_SKIPPED_BY_PROFILE`。
- 退出码：`0` 全绿、`1` 超预算或回退、`2` Prometheus 不可达或整轮无样本（不给结论）。
- **两条检查对样本量的要求不一样**（本机实测：没有固定探针时一轮完整冒烟每个 uri 只有 1~10 笔，一轮压测 39~47 笔）：
  - *绝对预算*有样本就判定——个位数样本的 P95 近似"最慢那一笔"，仍能抓到接口本身变慢；
  - *回归比对*要求本轮与基线轮都 `>= MIN_SAMPLES`（默认 20），否则显示 `regression check skipped (< 20 samples)`。
    两轮各几笔请求时，估计量自身的抖动就大于 20%——第 9 步第一次报的那个 `+28.8%` FAIL 就是这么来的假警。
- **冒烟末尾自带一串固定探针，所以灯现在真判回归**：`scripts/smoke-container.sh` 在所有断言跑完、清理之前，对**没有限流规则的五种读**各打 30 笔（4 笔一批，`PERF_PROBE_COUNT` 可调、置 0 关闭）——`GET /api/users/me`、`GET /api/rooms/{id}/slots?date=`、`GET /api/reservations/my`、`GET /api/notifications/my`、`GET /api/public/overview`；给 30 而不是 20，是因为 `increase()` 只算已抓取的增量，最后一批常赶不上快照前那次 15s 抓取。`/api/auth/login`（5 次/分钟·每 IP）**不凑这个数**：把它顶到门槛只有绕过限流一条路，那一行继续只判绝对预算。
- **时段探针把"缓存读"和"回源读"分成两个数，而不是一个混合 P95**：30 笔全打在同一房间时，第一笔把 Redis 余量缓存填热，之后全是命中，那一行量的其实是"热缓存读"而不是现场分布。现在 `perf_traffic` 从库里取最多 `PERF_PROBE_ROOMS`（默认 3）个"有未来时段的房间+日期"配对，按请求序号轮转；前 15 笔按缓存现状读（缓存读），后 15 笔**每个批次在发请求之前用一条 Lua 脚本原子地 `DEL` 掉该批会读到的全部房间/日期余量键并 `EXISTS` 复核**（回源读）。分成两段是必要的：只在段首清一次的话，只有每个房间的第一笔真回源，其余 14 笔仍是命中，那一行就变成"挂着冷标签的热读"。按**批**清理而不是按**笔**：一批 4 笔本来就同时发出，清一次就够，而按笔要每笔一次 `docker exec`（约 1 秒/笔，15 笔白多 15 秒）。清与查必须在同一条脚本里：先前逐个 key `DEL` + 逐个 `EXISTS` 要 40 次 `docker exec`、约 40 秒，而 `MONITOR` 实测第 13 秒应用就把键全部重新写回来了，检查因此判红——报错的原因不是代码，是窗口太长。`/api/public/overview`（学生端登录页每 30 秒轮询它，`MobileLoginView.vue` 的 `refreshTimer`）原先会为**每个房间**调 `slotService.query`，进而把所有缺失的余量键 `SET NX` 填回去，"没人读缓存"这个前提只要有人开着页面就不成立——**这条已经改掉**：看板现在走 `SlotService.query(..., useRemainCache=false)`，`remaining` 直接取 `time_slot` 行（MySQL 本来就是唯一事实源，看板是展示不是分配），一次轮询不再产生任何 Redis 写。守它的是两处断言：集成测试 `PublicOverviewIT.publicBoardLeavesTheRemainCacheExactlyAsItFoundIt` 要求"一次 overview 之后 hits/misses **零增量**"，且先证明同一房间的缓存读**会**动计数器（否则该断言在死接口上也能通过）；冒烟的 `overview_cache_quiet` 在容器栈上跑同样两条，判红时同时给出两种解释（看板又回到缓存路径 / 有浏览器标签页正在读房间页）。反例注入（看板改回缓存读）实测 `PublicOverviewIT:86` FAIL、构建退出 1。这两件事由**应用自己的计数器**收尾证明：冒烟在两段前后各抓一次 `seatflow_slot_remain_cache_hits_total / ..._misses_total`（计数单位是"时段"，一笔请求会一口气读该房间该日全部时段），**回源段 misses 低于期望值的 `PERF_COLD_MISS_PCT`（默认 80%）就 FAIL**，并把"实际 misses / 按 `SLOTS_PER_PAIR` 推算的期望"印在行里；焐热源掐掉之前门槛只能放在"≥ 笔数"这种松档，现在收紧到 80% 也稳定过（实测 80/90 与 100/90 两轮）。**对称地，缓存读那一行也不再靠"假设已经热"**：warm 段之前先打 `PERF_PRIME_COUNT`（默认 3）笔**不计入样本**的预热读，把余量缓存置成该行声称的状态，再用 `PERF_WARM_HIT_PCT`（默认 80%）判定命中率——实测预热后是 `100 次命中 / 0 次回源`（此前同一轮是 94/6），反例把门槛设成不可能达到的 120% 时报 `the cache-read phase answered only 100 of ~90 slot reads from the cache, under 120% even after 3 priming reads` 并 SMOKE FAIL。`fired` 总数与 step 文案都写明这 3 笔不计入 n。实测一轮：缓存读 `n=15 median 50.2ms max 56.0ms（100 次命中，0 次回源）`，回源读 `n=15 median 63.0ms max 98.3ms（100 次回源 / 期望约 90，删除 100 个键）`。`perf-snapshot.sh` 那一行仍给服务端混合 P95，说明列附窗口内的 `slot-remain cache 216 hits / 40 back-to-source in window`，以后谁把这行当纯热缓存读都会看见这句话。轮换是**被检查守着**的：模板里把房间写死成 `/rooms/7/slots` 会破坏"路径推导的模式 == 声明的模式"这条不变量，`check-perf-uris.sh` 直接判红。**轮换池不足 `PERF_PROBE_MIN_ROOMS`（默认 2）时冒烟直接 FAIL**——这些房间恰好是冒烟自己建的，哪条流程少建一个就会静默退化成单房间热缓存。实测 `PERF_PROBE_MIN_ROOMS=99` → `rotation pool is 3 room(s) but needs 99 - ... not a representative read`；显式 `PERF_PROBE_ROOM` 钉住一间时降级为提示（`pins one room, ... by choice`），不再算池检查失败。那行说明绑定的是 `PERF_SLOTS_PATTERN` 变量而非字面量，`check-perf-uris.sh` 断言"探针里恰好一条是时段模式、且就是声明的那条、且快照没写死字面量"，改名字不会再让那句提示静默消失。
- **看板的一次全场扫描从 7 条 SQL 压到 2 条**：`build()` 原先对每个房间调一次 `slotService.query`，而那条路径里有一次 `selectById(room)`（房间列表刚刚查过）加一次 `selectList(time_slot)`——3 个房间就是 `1 + 2×3 = 7` 条。现在走 `SlotService.queryForBoard(rooms, date)`：一次房间列表 + 一条 `WHERE room_id IN (...) AND slot_date = ?`，按房间在内存里分组。**这是这一轮里唯一不拿新鲜度换性能的省法**（上一条的窗口折叠要付"最多旧 35 秒"，这个不付）。测量方法是数据库自己的口径，不是我推的：`performance_schema.events_statements_summary_by_digest` 按语句指纹计数，跑 3 次**不被折叠**的扫描（间隔 40 秒 > 窗口），并先跑一段等长的空闲窗口做对照，把调度器自己的查询摘出去。实测每场扫描 `room 4 条 + time_slot 3.7 条` → `room 1 条 + time_slot 1 条`（3 次扫描合计 23 → 7 条，含调度器噪声）。**踩过的坑**：第一版脚本按指纹前 88 个字符做 key，而两条 room 查询的前缀完全相同，增量互相抵消，测出"每场扫描 0 条"这种荒谬结果——按表分类计数才不会撞。
- **共享快照是否真的在服务请求，现在是门禁而不是注释**：冒烟在 `overview_cache_quiet` 之后背靠背打两次 `/api/public/overview`，要求 **`loads` 增量 ≤ 1 且 `hits` 增量 ≥ 1**，否则判红。`check-board-cadence.sh` 只能证明"窗口比轮询周期长"，证明不了"折叠真的发生"；而 §41 记过的教训正是 `hits` 恒为 0 早就在说话、我没去看。正常一轮实测输出 `two back-to-back board requests = 0 build(s) and 2 served from the shared snapshot`（前面 `overview_cache_quiet` 刚构建过一次，所以两次都命中）。反例：`OVERVIEW_SNAPSHOT_SECONDS=0 docker compose up -d app` 把折叠关掉后整轮冒烟判红。为此 Compose 现在把该变量透传给应用容器（`${OVERVIEW_SNAPSHOT_SECONDS:-35}`），并且 `check-board-cadence.sh` 加了第四条规则：**Compose 里若重述了这个默认值，必须等于 `application.yml` 的那个**——两处写同一个数字正是漂移的开始。
- **内页看板轮询并到 30 秒**：`MobileShell` 原先一个 60 秒定时器同时打"未读数 + 看板"，而 60 秒落在 35 秒窗口之外，每轮都还是一次全场扫描。现在拆成两个定时器：看板 `BOARD_POLL_MS = 30_000`（与登录页同一周期，因此能折进窗口），未读角标 `UNREAD_POLL_MS = 60_000`（它不扫房间，不需要更频繁）。**副作用要如实说**：桌面端内页对看板的请求量翻倍（每 30 秒一次），换来的是服务端每两次轮询才扫一遍全场。另外一个事实是 `refreshOverview()` 只在宽屏执行（手机内页本来就不发这个请求），所以这条改动只作用于 PC 壳。
- **每场扫描的 SELECT 条数现在是门禁，不是我的私有脚本**：`bash scripts/check-board-sql.sh`（`--fast` 固定 2 次扫描实测 48 秒、完整档默认 3 次约 87 秒）读 MySQL `performance_schema` 的语句指纹，跑 N 次**不被折叠**的看板扫描（间隔 = **应用实际在用的窗口** + 5 秒：读 `seatflow_overview_snapshot_window_seconds` 这个 gauge，而不是 `application.yml`——Compose 透传该变量，部署里的窗口可能与被评审文件不同，我跑反例时就把栈设成 0 过，按文件算间隔会白等 40 秒还可能误判；gauge 读不到时才退回文件并说明来源），然后要求四条同时成立：房间列表指纹 `+N`、批量 `room_id IN (...)` 指纹 `+N`、单房间 `room_id = ? AND slot_date = ?` 指纹 `+0`、`room WHERE id = ?` 指纹 `+0`，合计每场不超过 `BOARD_SQL_MAX`（默认 2）。**为什么用数据库而不是自己计数**：埋点跟被测代码共用同一个盲区，等于没测。反例两条都实测过：冒烟运行期间跑它（那时确有每房间一次的读）→ `FAIL: N+1 came back: 2 per-room slot reads ...` 加 `5 reads of 'FROM \`room\` WHERE \`id\` = ?'` → 退出 1；正常一轮 → `board SELECTs per sweep: 2 (budget 2)` OK。**它自己的耗时也不再随参数漂**：窗口超过 45 秒时自动降到 2 次扫描并打印原因（规则是"每次扫描的增量"，两次样本照样分得清 N+1 与批量），`BOARD_SWEEPS` 始终可显式覆盖；窗口为 0（折叠关闭）时间隔降到 5 秒，因为那时根本没有可折叠的东西。**真栈三态已补跑**（引擎恢复后）：`OVERVIEW_SNAPSHOT_SECONDS=0` → `3 sweeps, 5s apart (window 0s from the running app's gauge)` OK；`=60` → 打印降档 note 后 `2 sweeps, 65s apart` OK；默认 → `3 sweeps, 40s apart (window 35s ...)` OK。"栈没起"的 rc=2 提示路径也在真环境走过：临时 `docker stop seatflow-mysql` 后跑本检查 → `note: the stack's MySQL is not answering ...` + rc=2，随后 `docker start` 恢复。
- **看板的 loads/hits 现在是 Counter，不是 Gauge**：它们单调递增、又被快照脚本用 `increase()` 读，而会归零的 Gauge 不是 counter 序列：Prometheus 照样对它做 reset 校正与外推，读数和真实计数对不上——实测旧 gauge 重启后 raw=3，`increase(...[10m])` 却是 4.08，跨三次重启的 40m 窗口（真实 8 次构建）也读成 4.08，并且 Prometheus 直接警告 `metric might not be a counter`。**更正我上一轮说的"负增量"**：负数是 `delta()` 的行为，`increase()` 的错误形态是这种对不上的读数，不是负号。改成 `FunctionCounter`（Prometheus 名带 `_total`：`seatflow_overview_snapshot_loads_total / _hits_total`）后 reset 由 Prometheus 按 counter 正确处理。消费方同步改名：冒烟的 `overview_snapshot_counters`、快照的 `snapshot_counter`；`OverviewSnapshotIT` 的查找从 `.gauge()` 换成 `.functionCounter()`（否则静默返回 null）。**再更正一处**：`SlotRemainCache` 的 hits/misses 本来就是 `meterRegistry.counter(...)`，不需要改；要改的只有看板这一处。窗口值仍是 Gauge（它不是计数）。
- **引擎掉线时门禁给出可读收尾**：某个阶段失败且 `docker version` 探测不通时，摘要保留已完成阶段的 PASS、把失败阶段记 FAIL、其后所有阶段记 `SKIP engine down`（而不是从表里消失），并打印恢复命令 `docker compose -f docker-compose.yml [-f docker-compose.tls.yml] up -d` 与重跑提示；退出码仍为 1。掉线可能留下半创建的容器，所以"先恢复栈再重跑"必须写在失败输出里。用抽取 `run_step`/`finish` 真函数 + 标记文件假扮引擎死亡的 harness 验过：表里 `static PASS / unit PASS / image build FAIL / deploy SKIP engine down / smoke SKIP engine down`，恢复块与 `FAIL (stopped at: engine down during image build)` 都在，rc=1。
- **看板那一行现在真判回归，不只是预算**：`/api/public/overview` 以前既不在探针也不在只判预算的列表里，也就是这条最公共、还带共享缓存的接口**没有任何 P95 行**——扫描变慢、快照不再折叠，都不会让任何一行变红。上一轮我把它放进 `PERF_THIN_URIS` 的理由是"网关按 IP 限 60 次/分钟，硬凑 30 笔样本就是自造 429"，**这句说过头了**：实测连打 30 笔全部 HTTP 200，60/分钟的桶装得下 30 笔探测，也装得下冒烟自己那几次看板调用，所以不需要动任何限流。现在它进 `PERF_PROBES`，样本 ≥ `MIN_SAMPLES` 之后进入与历史中位数的回归比对。**这一行量的到底是什么必须写在行里**：30 笔背靠背探测绝大多数由共享快照回答，所以它是"看板被缓存回答时的延迟"，不是"30 次全场扫描"——`perf-snapshot.sh` 因此给这一行附上窗口内的 `board snapshot N built / M answered from it`（计数来自 `seatflow_overview_snapshot_loads/_hits`），并且这个绑定和时段那行一样由 `check-perf-uris.sh` 盯着：探针里必须恰好一条看板模式、必须就是声明的 `PERF_OVERVIEW_PATTERN`、快照不得退回字面量、`board_note_for_overview` 不得消失。实测输出 `5 probed, 2 budget-only, cache note bound to /api/rooms/{id}/slots, board note bound to /api/public/overview`。
- **未读角标不再用分页 total 变通**：新增 `GET /api/notifications/unread-count`（一条 `SELECT COUNT(*) ... WHERE user_id = ? AND is_read = 0`），`MobileShell` 的角标改用它。原先每次轮询要 `unreadOnly=true&size=1` 取一整页的第一行只为读一个数字，还得按 `created_at` 排序。口径一致性由集成用例 `unreadCountAnswersTheSamePredicateAsTheUnreadOnlyPage` 盯着：同一时刻 count 必须等于 `my?unreadOnly=true` 的 `total`（1 → 3 → 0 随已读移动），且不带令牌访问返回 401。附带效果：`/api/notifications/my` 不再被角标每 60 秒打一次，静默窗口那条 uri 的样本更干净。

- **只读 UI 巡检是仓库工具，不是一次性脚本**：`node scripts/ui-pass.js` 以管理员（验证码从栈的 Redis 读）与演示学生登录，巡管理端 4 页 + 学生端 5 页，**学生页再按手机宽度（430px）巡一遍**（两种壳 markup 不同，只巡桌面宽度永远走不到卡片分支），共 13 次。断言不是关键词而是**主内容区特征元素**：每页列一组内容区选择器（含显式空态，如 `.stat-cell`、`.el-table__row`/`.el-table__empty-text`、`.capacity-cell`、`.m-room`、`.m-slot`、`.m-table tbody tr`/`.m-card`、`.m-note-item`/`.m-empty`），至少命中一个才算过——"路由对但内容空"会被抓住。截图到临时目录并打印路径供人复核。**只读**：不预约、不标已读、不改配置。登录带 5 次/分钟·IP 的限流重试；看板没有房间时跳过时段页并说明。`UI_PASS_ORIGIN` 可指向 Vite（`http://127.0.0.1:5173`），`EDGE_PATH`/`UI_PASS_STUDENT`/`UI_PASS_ADMIN_PW_FILE` 可覆盖。opt-in，没有任何门禁会自动跑它；实测 13/13 通过。**管理端预约页默认过滤"今天"，只有未来预约时永远渲染空态**——巡检会先清掉日期过滤再点"查询"（只读操作），并按库里实际有没有预约决定该验 `.el-table__row` 还是空态，保证"有行"分支也被走到。**完整档加 `UI_PASS=1` 时把它挂成一个阶段**（`ui pass (read-only)`），发布前验收覆盖到 UI 层；默认 SKIP，门禁其余部分不依赖 node/Edge。**写操作另有 opt-in 段：`UI_PASS_WRITE=1 node scripts/ui-pass.js`**——在桌面学生壳上真点按钮走五条写链路：预约→我的预约取消（含 ElMessageBox 确认）、满员时段加入候补→他人释放→确认转正、未读通知点击→角标减一；夹具是两个临时 `UI-WRITE-*` 房间。**可重复性靠两件事**：① 用两个一次性学生账号并缓存在 `secrets/.ui-write-accounts.txt`（"每日预约次数"按当日**发起次数**计、含已取消——`countDailyBySlotDate` 没有状态过滤而取消只回退 pending——复用 demo 账号第二次跑就 30006；而现注册受 3 次/小时·IP 限制，门禁里冒烟已经吃掉额度）；② 开头与结尾都按 `UI-WRITE-%` 前缀做夹具复位（FK 顺序删通知/候补/签到/违约/预约/时段/房间，再清两个账号的 Redis 日/待签到计数器），所以连跑两次都 5/5、库里残留 0。默认不开，门禁的 `ui pass` 阶段仍只读；完整档加 `UI_PASS=1 UI_PASS_WRITE=1` 时该阶段标签会变成 `ui pass (read-only + write)`（实测完整档 PASS 835s）。
- **冒烟在测"缓存读 / 回源读"之前先证明这段时间没有别人在读**：`no_foreign_traffic` 抓一次 `/actuator/prometheus` 里 `http_server_requests_seconds_count{uri="…"}`，等 `PERF_SILENCE_WINDOW_S`（默认 5）秒再抓一次，**五条被测读逐条拆增量**（uri 列表取自 `scripts/lib-perf-uris.sh`，不是这里手写的），任何一条动了就当场 FAIL 并点名是哪条 uri、动了几个。它跑**两次**：一次在两段之前，一次在**回源段之前**——前者只能证明阶段开始时页面是关着的，而"中途有人打开了房间页"恰恰是让回源那一行悄悄变成热读的那件事；同一次抓取按 uri 拆开统计不额外花钱（整轮多两次 `docker exec` + 5 秒，不是每 uri 一次）。灵敏度与反例都实测过：一次真实房间读让计数器 `172 → 173`；整个冒烟期间每秒读一次 → `4 request(s) to /api/rooms/{id}/slots arrived during the 5s silence window before the back-to-source phase` → `SMOKE FAIL`。做反例时必须先证明注入真的落在被测路径上（第一次我用来挑房间/日期的 SQL 返回空，请求打到 `/api/rooms//slots` 吃了 404，不进任何 uri 模式，冒烟照样 PASS，反例是假的）。
- **看板共享快照的窗口必须比前端轮询周期长，否则它一分钱也不省**：`/api/public/overview` 每次都要扫全部房间的今日时段，而登录页**每个可见标签页**每 30 秒轮询一次。`TimedSnapshot`（`seatflow.overview.snapshot-seconds`，`OVERVIEW_SNAPSHOT_SECONDS=0` 关闭）的默认窗口从 5 秒改成 **35 秒**。理由是一条算术：命中判定是"请求到达时 `age < 窗口`"，所以**窗口 ≤ 轮询周期时每次轮询到达时快照都已过期**，单个标签页等于没有缓存。上一轮加 5 秒窗口时我自己写的"能省单标签页"就是错的，而容器上跑了 3 小时的真实计数直接把这件事摊开：`loads 546 / hits 24`（4%，那 24 次全是时间上重叠的请求，登录页每 30 秒那一发一次都没折进去）。窗口 35 秒变成"每两次轮询构建一次"（实测 7 次 30 秒轮询 = **4 次构建 + 3 次共享**，而且折叠直接看得见：被折叠那次的响应里 `serverTime` 还是上一次构建的时间），代价是看板最多旧 35 秒——**这条口径是你点头的**（你批准的原话是"拉到 25 秒"，而 25 < 30 等于完全不省，所以我按同一个意图取了能生效的最小值 35，比批准值旧 10 秒，写在这里）；想退回旧行为设 `OVERVIEW_SNAPSHOT_SECONDS=5` 即可，想彻底关掉设 0。窗口与周期这对数字现在由 `bash scripts/check-board-cadence.sh`（门禁静态阶段）守着：它从前端 `BOARD_POLL_MS` 常量取最短轮询周期，要求窗口落在 `(P, 2P]`——`≤ P` 判红（缓存白设还要付新鲜度），`> 2P` 判红（页面问得比数据能变的次数还多，等于假装实时）。五条反例都在私有副本里实测退出 1：窗口 5、窗口 25（就是我提的那个）、窗口 120、`BOARD_POLL_MS` 被改名（检查看不见前端）、集成 profile 忘了把窗口设回 0。新鲜度判定仍是纯函数 `isFresh`（边界不含、时钟回拨算过期），并新增一条单测把上面那段算术钉成可执行事实：同样 7 次、间隔 30 秒的请求，窗口 5 与 25 都是 **7 次构建**，窗口 35 是 **4 次构建**。指标 `seatflow_overview_snapshot_loads / _hits` 由 `OverviewSnapshotIT` 断言"窗口内三次请求 = 1 次构建 + 2 次共享"（集成 profile 窗口 0，所以"下单后立刻看板可见"的用例不受影响）。另外看板顶栏的"更新于"现在显示**快照自己的生成时间**（响应里的 `serverTime`）而不是"本页发起请求的时刻"：折叠之后两者必然不同，继续显示后者等于宣称一个响应里并没有的新鲜度；页脚那句"余量每 30 秒刷新"随之删掉——它把前端周期抄进文案，正是这类漂移的成因。
- **标签页不可见时不再轮询看板**：`web-admin/src/utils/visibility.ts` 的 `startVisibleInterval(fn, ms)` 在 `document.hidden` 时停掉定时器，回到前台**立刻补一次**再重新计时——所以"后台标签页省掉请求"不以牺牲前台新鲜度为代价。接了两处：`MobileLoginView` 的 30 秒看板轮询、`MobileShell` 的看板与未读轮询（原先两者合在一个 60 秒定时器里，现在拆开：看板 30 秒、未读 60 秒，见下一条）。CDP 无头 Edge 三组实测：可见标签页 70 秒内 3 次 `/api/public/overview`（间隔 29861 / 29997ms，`document.hidden=false`）；把另一个标签页切到前台使其隐藏后，40 秒内 **0 次**；再切回来，3 秒内出现 **1 次**（是补刷，不是等下一个 30 秒）。渲染回归同时过：登录页看板 `boardRooms=1 / 可约 1/6 / 4 个座位 / 下一场 19:00–21:00`，学生壳侧栏"今日余量可约 1 / 6 个时段 4 个座位"，顶栏"退出登录"仍在 `x=1184`（与管理端同一位置）。
- **前端定时器分成两类：数据轮询让位可见性，墙钟不让**（`grep window.setInterval web-admin/src` 只剩 `utils/visibility.ts` 自己里面的两处）。**先更正上一轮的数量**：我写的是"6 个定时器"，逐行数是 **6 个文件里的 7 个**（`MobileLoginView` 一个文件挂了 1 秒时钟和 30 秒看板两个），那次"先 grep 再报数"的教训只执行了一半。把 `MobileShell` 的"未读 + 看板"合表拆成两个定时器之后（见"内页看板并到 30 秒"那条）是 **6 个文件里的 8 个**：现在 7 个走 `startVisibleInterval`——`DayAxis` 游标(1s)、`MobileLoginView` 时钟(1s) 与看板(30s)、`LoginView` 问候区(1s)、`MobileShell` 看板(30s) 与未读(60s)、`TimeGridBackdrop` "现在"列(30s)——不可见时停表、回到前台立刻补一次。第 8 个，管理端 `AdminLayout` 的表头时钟，改走新增的 `startWallClock`：**它是墙钟不是轮询，一个请求都不发**，而把它当"值班看板"挂在后台的人要的恰恰是抬眼就能看到真实时间，上一轮让它跟着停摆是我把两类混为一谈了（当时的实测是"隐藏 6 秒停在 18:00:18，切回跳 18:00:28"，而"反正切回来就对了"这个理由站不住：停着不动的时钟本身就是错的时间）。不过"后台也每秒重渲染一次、挂一整天"同样是白费的工，所以 `startWallClock(fn, ms, hiddenMs = 60_000)` 在隐藏时把周期换成一分钟，`visibilitychange` 一触发就立刻补一次并恢复每秒——**后台标签页最多粗到分钟，前台永远不显示旧的秒**（实测见 §47）。例外只有这一处——登录页那几个 1 秒时钟仍然跟着可见性走，没人把登录页挂着当值班板。数据轮询那一侧的省法见上一条与下一条。
- **快照产物必须成套提交**：`bash scripts/check-perf-artifacts.sh` 挂在门禁快照阶段之后，另外**"磁盘集合 == git 跟踪集合"这半条以 `ARTIFACT_SCOPE=set` 同时跑在静态阶段**——它不需要 Prometheus 也不需要运行中的栈，所以不带 `PERF_SNAPSHOT` 的档（默认 `--fast`）现在也能拦下半套提交；此前只有开了快照才会查这件事。它做两条从磁盘派生的规则——`docs/test-reports/perf-snapshot*` 里"在磁盘上但没被 git 跟踪"或"被跟踪但磁盘上没有"都判红；每条车道的 `…-history-<日>.tsv` 最新日期不得早于该车道 `perf-snapshot*.tsv` 的重写日期（基线被改写而历史没跟上是同一类事故）。跑完门禁文件当然是脏的，所以脏文件只**列出**不判红，提醒"要么一起提交，要么都别提交"。反例两条都实测过：塞一个未跟踪的 `perf-snapshot-stray.tsv` → `exist on disk but are not tracked by git`；把当天 cold 历史挪走并 touch 该车道 TSV → `lane cold: … was rewritten on 2026-11-06 but the newest history file is 2026-11-05`。- **绝对差死区是探针逼出来的**：这四行进入回归比对后，第一次门禁就报四行全红（`+117%`、`+109%`、`+60%`、`+53%`）。原因是那一轮 `src/test` 变了 → 镜像重建 → 应用容器被替换，探针量到的是冷 JIT + 空连接池 + 冷余量缓存。同一份代码连跑三轮实测 `/api/users/me` 13.4 → 29.1 → 20.1ms：**每一步都过 20%，但最大只有 15.7ms**。所以判定改成"百分比 + 绝对差"两条都过才红，`MIN_REGRESSION_MS=0` 可退回只看百分比；双向验过：同一份伪造基线（16ms/10ms）下，死区 50ms 时两行显示 `within 50ms dead band (+4.1ms / +16.5ms)` 且退出 0，把死区降到 2ms 后同一批读数立刻 `regression over 20% and 2ms` 且退出 1。压测尺度（P95 秒级）上 50ms 只占 1.7%，不会掩盖真回归。
- **基线不会被"安静的一轮"抹掉**：某个 uri 本轮无样本时沿用上一轮数值、样本记 0 并标注 `carried forward`；整轮都没有样本时脚本**不覆盖** `perf-snapshot.tsv` 直接以 2 退出（否则回归比对的历史就被 NaN 行冲掉了）。
- **只有真测出来的行才能当基线**：历史里的行要状态是 `PASS`/`FAIL`、同尺度、同日、样本达标才会被算进中位数；`SKIP`、`carried forward`、薄样本与旧格式行一律排除，全被排除时显示 `no comparable baseline (N eligible history row(s) today)`。tsv 的第 5 列 `samples` 就是为这个判断存在的。
- **冷启动单独一条车道**：`PERF_LANE=cold` 时基线与历史都换成 `perf-snapshot-cold.tsv` / `-cold-history.tsv`，重建过容器的那一轮只跟其它冷启动轮比，不再把十几毫秒的冷读数塞进 warm 基线。`verify-release.sh` 的部署阶段会读 `docker inspect` 的 `State.StartedAt`，容器是 180 秒内新起的就自动把这一轮标成 cold（摘要行显示 `[lane=cold]`）。之所以是文件级车道而不是 Prometheus 标签：`scale` 是**按抓取目标**的静态标签，做不了"按时间分道"。
- uri 列表用的是 micrometer 的**路径模板**（可从 Prometheus `/api/v1/label/uri/values` 读出来）：时段查询是 `/api/rooms/{id}/slots`，写成 `{roomId}` 会一直匹配不到、该行永远 `SKIP`。
- **两条流量尺度分开存基线**：`PROM_SCALE`（默认 `smoke`）决定读哪一路序列，基线文件也跟着分开——门禁读 `docs/test-reports/perf-snapshot.tsv`，压测读 `perf-snapshot-load.tsv`。拿 100ms 的冒烟行去和 4000ms 的压测行互相当基线不是"回退"，是两个实验。序列上的 `scale` 标签由 `monitoring/prometheus.yml` 打（`app:8080 → smoke`，压测 JVM `host.docker.internal:18082 → load`）。
- `UNKNOWN_STRICT=1` 可把"`uri=UNKNOWN` 计数 > 0"（404/405、前端调错方法）从提示升级为判红；默认只提示，避免一次探测就弄红整条门禁。
- 产物：`perf-snapshot.md`（人看的表）、`perf-snapshot.tsv`（最近一轮，滚动覆盖）与 `perf-snapshot-history-<UTC日>.tsv`（**每天一个**追加式历史，判定只读当天那个）。按天分文件的原因：单一滚动文件要按行封顶（每轮 6 行，`SNAPSHOT_HISTORY_KEEP=60` 只够十轮），一天跑几次门禁趋势就只剩几小时；按天分之后每天的文件自成窗口（`SNAPSHOT_HISTORY_KEEP` 变成**当天文件**的行上限），diff 小而局部，旧文件天然就是趋势档案。三份都随仓库提交，只写合格（`PASS`/`FAIL`）的行；跨机可比性优先于 diff 干净。冷车道同理：`perf-snapshot-cold-history-<UTC日>.tsv`。
- **历史保留策略（所以"趋势看多远"有明确答案）**：`perf-snapshot.sh` 写完当天文件后删掉早于 `SNAPSHOT_HISTORY_DAYS`（默认 **14** 天）的日文件，并打印 `history: pruned 2026-10-01 (older than 14 days, keeping from 2026-10-23)`；设 0 关闭。要看更久以前就读 git 历史，不要指望目录里堆着。这段是删文件的逻辑，所以在临时目录里按 1/3/14 天三档验过才接进门禁——第一版把 `2026-10-01` 用 `${day##*-}` 截成了 `"01"`，连**当天文件**都会被删掉，沙箱测试当场抓到。
- 无样本的 uri 记 `SKIP`（先跑 `bash scripts/smoke-container.sh` 造流量再快照）；`GET /api/reservations` 这类不存在的组合会返回 405，只留下 `UNKNOWN` 标签，不会污染快照。

### 压测历史可比较

`bash scripts/run-jmeter.sh` 除了滚动覆盖 `docs/test-reports/jmeter-<线程>-<容量>.md`，还会：

- 写一份带时间戳的副本到 `docs/test-reports/archive/`，默认保留最近 10 份（`JMETER_ARCHIVE_KEEP=5` 调整）；
- 往 `docs/test-reports/perf-history.csv` 追加一行 `timestamp,threads,capacity,total,code200,code409,p95_ms,correctness,perf,regression`；
- **回归判定与同日 N 次中位数比**：本次 P95 超过 `中位数 ×(1+JMETER_REGRESSION_PCT%)`（默认 20%，窗口 `JMETER_REGRESSION_N` 默认 5 次**同一天**同形状运行）即 `regression=FAIL` 并**以退出码 1 结束**；只想记录不想失败时设 `JMETER_STRICT=0`，当天还没有第二行历史时记 `SKIP`（不会拿昨天的数当基线）。
  - 为什么限定"同日"：`bash scripts/calibrate-perf-thresholds.sh` 实测本机同一形状**当天两次运行**相差 ≤10%，**跨天**能差到 36%（3386ms→4617ms）。跨天那条带是机器状态，不是被测改动；此前用跨天中位数做过基线，结果把日历判成了回退。
- **末尾自动跑一次压测尺度的 P95 快照**（`perf-snapshot-load.tsv`）：只有刚跑完压测，Prometheus 的窗口里才有几十笔样本，回归比对才不是空话。为此压测 JVM 结束后还会做 4 轮 settle（含一次 409 预约尝试）让热路径序列被采到两次以上。快照的**预算**结论不并入压测退出码（满载时绝对 P95 超预算是已知的 300ms 差距，压测侧的回退判定以中位数为准），要一起失败就设 `SNAPSHOT_STRICT=1`。
- 压测跑在**宿主机独立 JVM + 隔离 MySQL/Redis** 上（不污染演示数据），所以 `monitoring/prometheus.yml` 里专门有一条 `seatflow-app-load` 采集任务（`host.docker.internal:18082`，5s），并按 `scale=load` 打标签；没有这条任务时"压测后快照"只能读到空窗口。改配置后要重启 Prometheus 才生效。
- 失败时不再自我销毁证据：`D:/_tools/seatflow-jmeter-failure/` 保留最近一次失败的 mysqld/redis/app/jmeter 日志与 `failure.txt`（`JMETER_FAILURE_LOG_DIR` 改路径）。同时 MySQL 就绪检查改为核对 `@@port` + `@@datadir`，防止上一轮遗留实例应答后把整轮跑歪；负载跑完后的读数失败标成"未能读取"并判 FAIL，不会补 0。

"P95 有没有回退"因此可以直接读文件比较，不必翻 git，也不用只盯 300ms 这一条绝对线。

### 阈值与时间窗口也要被测

两个 20（`JMETER_REGRESSION_PCT=20%`、`MIN_SAMPLES=20`）和一个"从现在起 n 个栅格点"的算法，都是会在夜里或压测后悄悄出错的代码，所以都有对应的检查：

```bash
SWEEP=full bash scripts/test-slot-window.sh        # 时刻矩阵，约 5s / 1792 例
bash scripts/test-schema-migration.sh              # schema.sql 改了哪条约束、迁移脚本跟没跟上
bash scripts/check-perf-uris.sh                    # 冒烟探针列表 == 快照判定列表
bash scripts/check-perf-artifacts.sh                # 快照产物是否成套（未跟踪/丢失/历史没跟上都判红）
bash scripts/check-board-cadence.sh               # 看板快照窗口与前端轮询周期配不配得上（配错了两边都健康）
bash scripts/check-board-sql.sh                   # 看板一次扫描的 SELECT 条数（读 MySQL 语句指纹，约 90 秒，需容器栈）
bash scripts/calibrate-perf-thresholds.sh          # 用实测噪声带回答阈值该是多少
```

- `scripts/lib-slot-window.sh` 把时段窗口算成纯函数（`future_grid <步长> <想要点数> <至少几个点> [伪造 now]`），冒烟三条"相对现在"的链路都用它；批量接口拒绝 `endTime <= startTime`（`30014`），跨零点的窗口就是这么炸的。
- `scripts/test-slot-window.sh` 对 22:40~00:40 逐分钟、23:55~00:05 逐 5 秒、并额外跑一遍"昨天同一刻"，断言五条不变量：① 窗口头与 `endTime` 同一天；② 至少领先 120s；③ `head % step == 0`（栅格对齐）；④ 点数够该链路消费（提醒 1、超时 2、违约 4）；⑤ 领先不超过**实测上限**（全量扫描两天、13 秒步长得 reminder 1320s、violation 1620s、expire 1020s、single 720s，断言值各留一档余量）。已反向验证两次会红：去掉 `(room - 1) / step` 的 `-1` → 42 例判红并打印出错窗口；把上限写成我自推的 `count*step+120` → 立刻在 23:50 的 `single-slot-head` 上判红（实测 600s > 420s），说明矩阵卡的是真实行为而不是我的推测。
- 这个矩阵跑在 `verify-release.sh` 的**静态阶段**（`SWEEP=fast`，约 1.5s），三档验收都覆盖；纯 bash 不碰 Docker 与网络。
- **探针与快照共用一份清单**：`scripts/lib-perf-uris.sh` 里每条写成 `"<micrometer 模式>|<请求路径>"`，冒烟只 `perf_probe_paths` 取路径打，快照只 `perf_snapshot_uris` 取模式判。此前两边各存一份手写列表，不一致时要么打了不查、要么查了永远没样本，而且**没有任何退出码会报这件事**。`scripts/check-perf-uris.sh` 双向盯：路径推导出的模式必须等于声明的模式（`{roomId}` 这类写错的模式以前就是让该行永远 `SKIP`）、模式不得重复、标成"只判预算"的 uri 不得同时是探针目标、两个消费方必须走共享清单而不是把 `URIS_DEFAULT=(...)` / `PERF_URIS=(...)` 再硬编码回去。反例逐个验过：把模式改成 `/api/rooms/{roomId}/slots` → `records under ... but the entry claims ...`；给快照塞回硬编码数组 → `hardcodes URIS_DEFAULT ... again`；把一个只判预算的 uri 加进探针 → `listed as budget-only AND as a probe - pick one`；重复一条 → `duplicate pattern`。都退出 1。
- 冒烟本身还会用**伪造时钟**打一次真接口：把模拟 23:20 / 23:50 得到的两种窗口（当天裁剪、次日顺延）交给批量接口，断言各自建成（实测 `created:6` 与 `created:10`），而旧代码那种 `23:50 -> 00:40` 直接返回 `30014`。深夜那条分支不再只能等真到深夜才被发现。
- `calibrate-perf-thresholds.sh` 按 `threads×capacity` 分组算"偏离中位数"与"两两相差"，再列出 Prometheus 各 uri 在窗口内的真实样本数。当前实测：压测两两相差 ≤8.1%、偏离中位数 ≤4.0%（每组仅 2 行，只能当下界）；快照侧一轮冒烟每 uri 只有 1~15 笔。所以 20% 约为实测噪声带的 2.5 倍、`MIN_SAMPLES=20` 在冒烟档位会跳过回归比对——**这两个数现在是"有数据但样本薄"，不是拍脑袋，也不是已校准定论**；等每组攒到 ≥5 行再按同一脚本重算。

## 备份与恢复演练

AOF 只保活节点重启，**不等于备份**。卷被误删或损坏时只剩 MySQL，所以备份必须独立存在并且被演练过。

```bash
bash scripts/backup-mysql.sh     # mysqldump --single-transaction 到 D:/_backups/seatflow，保留 14 份
bash scripts/verify-backup.sh    # 把最新备份恢复到一次性库，断言表数/唯一索引/应用查询，然后删掉
```

- 备份自证三道：体积、`gunzip -t` 完整性、必须包含 `reservation/time_slot/notification/operation_log` 建表与 `uk_notification_reservation_type`；先写 `.part` 再 `mv`，失败不会留下半截文件冒充成功。
- 每次备份额外维护一个稳定名文件 `seatflow-latest.sql.gz` 及其 `.sha256`，**人工拷 U 盘/移动盘时只需要拷这一个文件**，拷完在目标处 `sha256sum -c` 即可验证；它不参与保留裁剪，也不会被 `verify-backup.sh` 误当旧备份。
- 演练断言**关键唯一索引**而不只是表名：防超卖与幂等站内信靠 `uk_reservation_user_slot_active`、`uk_notification_reservation_type` 这类约束。
- 演练会在同一容器里建 `seatflow_drill` 再删除；若该库已存在则直接拒绝，不覆盖。
- 实测：备份 6s / 10 表 / 4.2KB gz，恢复 3s，4 条应用查询通过，行数与在线库一致。
- **本备份不算异地备份**：这台机器只有一块物理盘（NVMe 512G，C:/D: 是同盘两个分区），`D:/_backups` 与数据卷同生共死。真正防灾需要把副本挪到另一块介质或另一台主机——在那之前，别把它当成"已经有备份了"。
- 定时调度没有擅自配置（属于你机器上的计划任务）；仓库只提供安装器，运行前请自己确认：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-backup-task.ps1 -CopyTo "E:\" -Time "03:30"
powershell -File scripts\install-backup-task.ps1 -Uninstall
```

- 有 `BACKUP_COPY_TO` 时会把成品拷到目标盘的 `seatflow/` 子目录，**比对 sha256 并在目标处再跑一次 `gunzip -t`** 才算成功；不一致留 `.mismatch` 并退出非 0。没设该变量时明确告警"这不是备份，是快照"，不会假装成功。
- **本演示机没有离盘副本**（如实声明）：2026-11-02 复核 `Get-PhysicalDisk` 只有 1 块 NVMe（`C:`/`D:` 是同盘两个卷），`net use` 无映射网络位置，因此 `D:/_backups/seatflow` 与数据卷同生共死——**这台机器只承诺"可恢复性被演练过"，不承诺灾备**。要升级成真正的备份只需两步：接上任意其它介质，然后 `BACKUP_COPY_TO=<该介质路径> bash scripts/backup-mysql.sh`（机制已在不可写目标上验证过会明确 FAIL）。

## 停止与卸载

```bash
docker compose stop     # 只停容器：数据与 AOF 全在
docker compose down     # 删容器和网络：命名卷保留（推荐）
docker compose down -v  # 连卷删除：MySQL 数据 + Redis AOF 一起没了
```

- **别顺手 `down -v`**：它会同时删掉 `seatflow_seatflow-mysql-data` 与 `seatflow_seatflow-redis-data`，演示库、候补队列、站内信和审计日志全部消失。之后应用启动会用 `secrets/admin_password.container.txt` **重新种子一个全新管理员**（所以能登录，但历史数据不会回来）。
- 反向的坑也要知道：卷保留时轮换 secret **不会**改动已有的管理员密码，那属于业务数据，必须走管理端"重置密码"接口；轮换步骤见 [secrets/README.md](secrets/README.md)。
- 只有确认要重置环境时才用 `-v`，并且先 `bash scripts/backup-mysql.sh`；恢复路径由 `scripts/verify-backup.sh` 演练过。
- **保留卷升级到 V2.4 时**先执行 `bash scripts/migrate-db.sh`（幂等补 `user.password_change_required` 列，并把现有管理员标记为待改密）；`verify-release.sh` 会在启动应用前自动调用它。
- AOF 只让 Redis 重启后仍有缓存，不承担灾备；卷被删就是整库丢弃场景，恢复口径见需求文档 7.4。

## 操作日志保留口径

`operation_log` 是这套表里唯一只增不删的表（核销、解封、重置密码、改容量、改规则每次追加一行）。保留策略：在线 180 天，到期先导出再删。

```bash
bash scripts/archive-logs.sh                    # 归档 180 天前的行到 D:/_backups/seatflow/logs
DRY_RUN=1 bash scripts/archive-logs.sh          # 只看会归档哪些行
RETENTION_DAYS=90 bash scripts/archive-logs.sh  # 自定义窗口
```

- 顺序是**先导出、核对导出行数与待删行数相等、再删除**；对不上就一行都不删并保留归档文件供检查。
- 导出用 `mysql --batch`（不加 `--raw`），保证换行/制表符被转义，一行记录对应一行文件。
- 实测：造 3 条 200/300/400 天前的行 → `total=62 due=3` → 归档 3 行（224B gz，中文完好）→ 删除后 `62 → 59`，`SELECT` 残留为 0；窗口内无到期行时明确报 no-op。

## 一键交付验收

```bash
bash scripts/verify-release.sh              # 完整档：全部 8 步 + 备份与恢复演练，约 6.5 分钟
bash scripts/verify-release.sh --fast       # 提交前默认：跳过备份演练与等待型断言，约 5 分钟
bash scripts/verify-release.sh --smoke-only # 只改镜像/网关/配置时：静态+构建+部署+端口+冒烟，约 1.9 分钟
PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast  # 追加第 9 步：P95 预算与回归判定（需 Prometheus 在跑）
SMOKE_FAST=1 bash scripts/smoke-container.sh         # 只跑冒烟快档
SMOKE_WAIT_EXPIRE=1 bash scripts/smoke-container.sh  # 夜间档，含真实超时取消
```

- `PERF_SNAPSHOT=1` 默认**不开**：快照依赖近期流量，空闲系统上只会得到 `SKIP`（噪声大于价值）。开启后 `perf-snapshot.sh` 返回 1（超预算/回退）会让整条门禁变红，返回 2（无数据）记 `SKIP` 不判失败。
- 既然要红绿灯，就不允许它静默失效：`PERF_SNAPSHOT=1` 但探测不到 Prometheus 时，门禁**开头**就会打印"step 9 将 SKIP + 跑 `bash scripts/up-demo.sh`"，而不是最后悄悄给一行 SKIP。

- 三档的取舍：越短的档跳过的越多，`--smoke-only` 不跑任何 JVM 测试，只适合镜像/网关/配置类改动；改到业务代码请用 `--fast`，发布前跑完整档。**`--fast` 现在也跑 `board sweep statements`，但固定 `BOARD_SWEEPS=2`（实测 +48 秒：两次扫描之间只有一个 40 秒间隔）**：N+1 回退最可能出现在"改看板代码"的提交里，提交前档就该拦得住；完整档保持默认 3 次扫描。
- **跨 UTC 天的第一次运行会在"产物成套"阶段红一次，这是预期不是回归**：历史按 UTC 日一天一个文件，跨天后第一次快照必写 `perf-snapshot*-history-<新日期>.tsv`，而它还没被 git 跟踪，`check-perf-artifacts.sh` 拒绝半套提交。失败文案现在会点名"这是新 UTC 日 `<日期>` 的历史文件，随代码同提交即绿"。2026-11-07 实测连红两次（先 cold 车道、后 smoke 车道各写了一个新日文件），都是同提交后转绿；别把它当回归去"修"快照。
- **`--smoke-only` 也是引擎被打死后的补跑档**。这台机器的 Docker 引擎在 `image build` 阶段已经卡死多次（`docker version` 都不应答），`--fast` 于是只能证明前三档。重启 Docker Desktop 后不需要重跑 JVM 测试，两分钟就能把"构建→部署→端口→冒烟→P95 快照"这半条链路补齐：`PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only`。门禁在引擎类失败处会直接把这条命令打出来。
- **引擎死了会在 27 秒内告诉你，而不是等你跑完 3 分钟测试**：门禁开头有一次 `docker version` 预检，不通就直接退出并给出上面那条补跑命令（以及"只想跑 JVM 测试的话 `bash scripts/test-integration.sh` 不需要引擎"）。这里刻意**没有**把构建从验收链路里拆出去：拆出去就丢了"一条命令复现全部门禁"这个交付口径，而预检已经让引擎故障的代价从"整轮 4 分钟"降到"一次探测"。实测：引擎卡死时 `--fast` 27 秒退出，静态阶段一行都没跑。
- **第 9 步不再依赖"你记得重启过 Prometheus"**：`perf-snapshot.sh` 默认只读 `scale="smoke"` 的序列（压测跑在另一个尺度上），而配置里加标签之后必须让 Prometheus 重新加载才生效——`up -d` 只比服务定义、不看挂载文件的内容，所以 `scripts/up-demo.sh` 现在对 prometheus 用 `--force-recreate`。门禁开头还会探测三种情况并分别说话：连不上（提示 `bash scripts/up-demo.sh`）、连得上但读不到 `scale` 标签（提示 `docker restart seatflow-prometheus`）、连得上却读不回可解析响应（引擎卡死的典型症状，明说"这条我判断不了原因"）。第三个分支是必需的：第一版只有前两种，实测在引擎卡死时被触发成"提示你重启 Prometheus"——那时 `/-/ready` 仍返回 200 而查询接口为空，等于把引擎故障诊断成了配置过旧。四个分支（含标签齐全时不打印）都用桩服务实测。

- 冒烟覆盖七条真实链路：预约/取消（Redis 与 DB 双校验 + 延迟队列成员存在）、候补（占满→入队→释放即通知→确认转预约）、预约提醒（真实等一轮扫描后 `notification` 落库且可读）、签到（有效码通过、错误码与重复签到被拒、`check_in` 恒为一行）、违约与解封（3 次临近取消触发封禁 + 跨日期探针返回 30008 + 管理端解封保留历史违约）、服务端登出（拒绝名单键与 TTL、旧令牌 10002、另一会话不受影响）、网关安全响应头。超时自动取消的**最终状态**不在冒烟里等 15 分钟，脚本头部注释明确写出这个边界。
- 冒烟里"从现在开始几分钟内"的时段窗口统一走 `future_grid`：窗口头至少领先 120s、槽位数按当天剩余时间裁剪、当天连一个都放不下时整体挪到次日零点之后。**这样批量接口永远不会收到跨零点的 `endTime`**（此前 23:10 之后跑完整档必红：违约链路报 `expected >=10 five-minute slots, got '0'`，真实响应是 `30014 时长、容量或起止时间不合法`）。违约链路对"临近取消"的判定不再依赖"时段恰好 10~25 分钟后开始"，改为在该链路内临时把 `freeCancelBeforeMinutes` 提到 1440、取消三次后立即恢复并断言恢复成功。
- 断言按代码真实语义写：第 3 次违约封禁时 `violation_count` 会归零（计数滚动），解封只清 `ban_until/violation_count`、**保留 `violation` 历史行**。曾按直觉断言"封禁时计数=3"，被自己抓红。

- 冒烟用纯 ASCII 载荷（Git Bash 的 `curl -d` 会把中文转成 GBK，服务端解码失败会伪装成 `10001 参数校验失败`），链路为验证码登录 → 建房 → 生成 6 个时段 → 学生注册登录 → 预约（校验 Redis `5→4` 与 DB 落库）→ 取消（校验回到 5）→ 断言网关安全响应头。
- 结束自动清理本次产生的自习室、时段、预约、站内信、签到、违约、候补与测试账号；`KEEP_DATA=1` 可保留现场。
- 任一步失败即停止并打印已完成步骤的 PASS/FAIL 与耗时；退出码非 0。
- 步骤里包含“只有 `seatflow-admin` 发布宿主端口”的运行期断言，专门拦 dev 覆盖文件被误用到生产启动这种回退。
- **`SMOKEUSERA` / `SMOKEUSERB` 是冒烟脚本自管的固定账号，不是脏数据，别手删**：注册限流是 3 次/小时/IP，删号后下一次门禁要么等窗口、要么直接红。脚本本身有自愈——先登录、失败才注册，所以账号在时不消耗注册额度；清理时会复位它们的 `violation_count/ban_until` 与每日/待签到计数键，并断言残留为 0。
- **同一次复位现在在开头也做一次**（`reset_smoke_account_state`）：上一轮如果在断言中途被 Ctrl-C 或引擎打断，结尾的清理不会跑，于是封禁与计数被留给下一次。而封禁**不拦登录**——实测照样拿到 323 字符的 token——只在下单时返回 `30008`（这条由冒烟既有断言 `violation: banned booking refused with 30008` 守着），所以下一次门禁会表现为"预约接口坏了"。现在开头就复位并断言无残留，复位失败直接 `SMOKE FAIL (fixture accounts could not be reset)`；端到端验过：给 `SMOKEUSERA` 注入 `violation_count=2` + 7 天封禁后跑冒烟，开头复位把它清成 `vc=0 ban=null` 且整轮 PASS。
- **复位也清夹具账号的预约行，不只清 Redis 计数键**：每日限次的真相在 MySQL——`ensureCounter` 发现 `seatflow:user:daily:*` 不在，就用 `countDailyBySlotDate` 从预约行**重算**回来。结尾清理是按房间名前缀 `Smoke%` 联表删的，所以任何**不叫 Smoke 的**残留（手工验证建的临时房、演示数据、被中断的一轮）都不会被它带走，下一次冒烟就在第一个下单点撞 `30006 超出每日预约次数`，现场同样像"接口坏了"。现在开头按外键顺序删掉三个夹具账号的 `notification/waitlist/check_in/violation/reservation`，并断言"复位后一行预约都不许留"；反例（把删除换成 no-op、只留断言）实测 20 秒内 `SMOKE FAIL (fixture accounts could not be reset)` 并打印 `still hold 2 reservation row(s) after reset`。这三个账号只由本脚本创建，它们的行按定义是测试残留。
- 分档：`SMOKE_FAST=1` 跳过"等调度器触发"这类时间断言（状态断言全留，约 83 秒）；`SMOKE_WAIT_EXPIRE=1` 额外验证真实超时取消（通过管理端动态规则把签到延后分钟数临时调到 1 分钟，跑完自动复原，约数分钟）；`bash scripts/verify-release.sh --fast` 走前者并跳过备份演练，适合 push 前自检。

本机实测：full 档 `RELEASE VERIFY: PASS（390s）`；`--fast` 档两次分别 **285s / 319s**（构建与部署两步受 Docker 当时负载影响有 ±35s 抖动，集成阶段固定为 ~122-143s）。也就是说 fast 档实际约 **5 分钟**，不是我先前估的 3~4 分钟。冒烟 fast 子档 82s、full 139s；`SMOKE_WAIT_EXPIRE=1` 夜间档另需 ~278s。明细见验收记录。

## 快速开始

### 1. 初始化 secrets 与开发依赖

```bash
bash scripts/init-secrets.sh
docker compose -f docker-compose.yml -f docker-compose.dev.yml up -d mysql redis
```

- 生产 Compose 不发布 MySQL/Redis 端口；开发覆盖文件仅把它们绑定在 `127.0.0.1:13308` / `127.0.0.1:16380`。
- 容器首次启动会自动执行 `src/main/resources/db/schema.sql`。
- 本机已有 MySQL 时，可自行执行 `mysql -u root -p < src/main/resources/db/schema.sql`，并设置 `DB_PORT`/`DB_USERNAME`/`DB_PASSWORD`。

### 2. 配置环境变量

开发运行（IDE 或 `mvn spring-boot:run`）默认连 `localhost:13308/seatflow` 与 `localhost:16380`——那是 `application.yml` 的默认值；**实际连哪儿由 `secrets/local-env.properties` 里的受管端点块决定**（本机目前是 `127.0.0.1:3306` + `127.0.0.1:16399`，见下面"IDE 连哪个数据库"一节），`bash scripts/dev-offline.sh status` 一屏就能看出真值。应用不再内置 JWT/管理员/数据库密码，必须显式提供：

```bash
export DB_USERNAME=seatflow
export DB_PASSWORD="$(cat secrets/mysql_password.txt)"
export JWT_SECRET="$(cat secrets/jwt_secret.txt)"
export ADMIN_PASSWORD="$(cat secrets/admin_password.txt)"
mvn spring-boot:run
```

> 开发运行连的是本机库，管理员口令取 `secrets/admin_password.txt`；容器栈（`up-demo.sh` / `smoke-container.sh` / `seed-demo.sh`）取 `secrets/admin_password.container.txt`。两个文件各归各的栈，脚本首登改密只轮换自己那一侧。

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `DB_HOST` | `localhost` | MySQL 主机 |
| `DB_PORT` | `13308` | MySQL 端口（Docker 开发库） |
| `DB_NAME` | `seatflow` | 数据库名 |
| `DB_USERNAME` | `seatflow` | 数据库用户 |
| `DB_PASSWORD` | 空 | 数据库密码；开发读 secrets，Compose 由 configtree 注入 |
| `REDIS_HOST` | `localhost` | Redis 主机 |
| `REDIS_PORT` | `16380` | Redis 端口（Docker 开发库默认值；有受管端点块时被块里的值覆盖，本机为 `16399`） |
| `REDIS_PASSWORD` | 空 | Redis 密码；Compose 由 secret 注入 `spring.data.redis.password` |
| `REDIS_DATABASE` | `0` | Redis 库号 |
| `REDIS_TIMEOUT` | `500ms` | Redis 命令超时；JMeter 验收使用 2s |
| `JWT_SECRET` | 空 | JWT 密钥，至少 32 字节；缺失时应用启动失败；Compose 由 secret 注入 |
| `JWT_ISSUER` | `seatflow` | JWT 签发者 |
| `JWT_EXPIRE_HOURS` | `2` | JWT 有效期（小时） |
| `ADMIN_PASSWORD` | 空 | 新管理员种子的密码；缺失时跳过种子，不创建弱口令账号；Compose 由 secret 注入 |
| `ADMIN_SEED_ENABLED` | `true` | 是否在启动时创建管理员种子 |
| `ADMIN_STUDENT_NO` | `admin` | 管理员学号 |
| `ADMIN_NICKNAME` | `系统管理员` | 管理员昵称 |
| `ADMIN_FORCE_PASSWORD_CHANGE` | `true` | 种子管理员首登必须改密；纯自动化部署可关 |
| `REMINDER_ENABLED` | `true` | 是否启用预约提醒扫描 |
| `REMINDER_BEFORE_MINUTES` | `30` | 开始前多少分钟提醒 |
| `REMINDER_SCAN_INTERVAL_MS` | `60000` | 提醒扫描间隔 |
| `REMINDER_BATCH_SIZE` | `200` | 单次扫描最多处理数量 |
| `RATE_LIMIT_CAPTCHA_PER_MINUTE` | `30` | 验证码获取每 IP 每分钟上限 |

> 管理员口令按运行形态各有一份：宿主机 IDE 直连的库用 `secrets/admin_password.txt`，Compose 栈用 `secrets/admin_password.container.txt`（V2.7 分家，此前两套共用一个文件、而 `scripts/lib-admin-auth.sh` 首登改密会改写它，谁最后跑谁就把文件改成自己那套）。首次启动会用它创建管理员，已存在账号不会被自动覆盖。`ADMIN_FORCE_PASSWORD_CHANGE=true`（产品默认）时种子管理员**首次登录必须改密**，`smoke-container.sh` / `seed-demo.sh` 会自动完成这次改密并把新口令写回**该栈自己那份**文件；`up-demo.sh` 为演示栈导出 `false`，于是文件里那行在任何时刻就是当前口令。人工改过密码后请同步对应那份文件，或临时设 `ADMIN_PASSWORD`（它不区分栈，慎用）。
> `/api/auth/captcha` 有按 IP 的限流（连打几十次会返回 `HTTP 429`，响应里没有 `captchaId`），共享登录库对这种情况退避重试；早期版本会把限流误报成"你是不是在控制台改过密码"。

### IDE / JDK 兼容性

项目编译目标为 Java 17，推荐 IDE Project SDK 使用 JDK 21。`pom.xml` 已固定：

- Lombok `1.18.48`（IDE 注解处理器需指向同一版本）
- Byte Buddy `1.18.16`（支持 JDK 25 的测试运行）

如果 IntelliJ IDEA 仍出现：

```text
java.lang.ExceptionInInitializerError
com.sun.tools.javac.code.TypeTag :: UNKNOWN
```

依次执行：

1. `File → Reload All Maven Projects`（让 IDEA 重新导入 Lombok 版本）；
2. `Build → Rebuild Project`；必要时 `File → Invalidate Caches / Restart`；
3. 检查 `Settings → Build, Execution, Deployment → Compiler → Annotation Processors`，确认使用 `lombok-1.18.48.jar`；
4. 仍失败时，将 Project SDK 切换为 JDK 21（`D:/Yang`）并重新构建。

该错误是 Lombok 旧版本与 IDE 所用 JDK 25 的兼容问题，不是业务代码或测试逻辑错误。

### JDK 25 运行时告警

用 JDK 25 启动应用时，控制台会打印：

```text
WARNING: A terminally deprecated method in sun.misc.Unsafe has been called
WARNING: sun.misc.Unsafe::objectFieldOffset has been called by io.netty.util.internal.PlatformDependent0$4
```

来源是 Lettuce 依赖的 Netty 4.1.109 在类加载时探测 `sun.misc.Unsafe`，属于依赖层的 JDK 25 过渡期告警，与 SeatFlow 业务代码无关；JDK 21 下不会出现（实测完整启动无任何 WARNING）。若必须使用 JDK 25，在 Run Configuration 的 VM options 中加入：

```text
--sun-misc-unsafe-memory-access=allow
--enable-native-access=ALL-UNNAMED
```

前者消除 Netty 的 Unsafe 告警，后者消除 Tomcat `System.load` 的 native-access 告警。

### 3. 启动

```bash
mvn spring-boot:run
```

默认端口 `8080`。注册登录、自习室/时段、预约、签到、取消、超时、候补与管理端接口均已可用。

### 4. 管理端前端（Vue 3）

```bash
cd web-admin
npm install
npm run dev
```

开发地址为 `http://127.0.0.1:5173`，Vite 默认将 `/api` 代理到 `http://127.0.0.1:8080`。后端使用其他端口时：

```bash
VITE_PROXY_TARGET=http://127.0.0.1:18091 npm run dev
```

生产构建：

```bash
cd web-admin
npm run build
```

产物位于 `web-admin/dist/`，可交给 Nginx 同源托管并将 `/api` 反向代理到后端，避免额外 CORS 配置。管理端页面：

- 登录（图形验证码，点击刷新）、统计看板（按日期/自习室筛选）
- 自习室新增/编辑/停用
- 时段批量生成、余量查看、容量调整
- 预约筛选与手动核销
- 用户搜索、解除违约限制、重置密码
- 动态规则配置
- 管理员操作日志筛选与失败原因查看

### 5. Docker Compose 一键启动（含管理端）

```bash
bash scripts/init-secrets.sh
docker compose up -d --build
```

- 生产模式只发布管理端 `8081`（HTTP 形态 `127.0.0.1:8081->80`；TLS 形态 `127.0.0.1:8081->443` 与 `[::1]:8081->443`），MySQL/Redis/应用只在容器网络内可达。
- HTTP 管理端：<http://127.0.0.1:8081>（Nginx 托管，`/api` 反代到 `app:8080`）
- 可选 TLS 覆盖（本机证书由 `scripts/gen-tls.sh` 用自建 CA 签发，SAN 覆盖 `127.0.0.1` 与 `localhost`）：

```bash
bash scripts/gen-tls.sh                        # 缺失/无 SAN/快过期才重签，平时打印"nothing to do"
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --build
# https://127.0.0.1:8081
bash scripts/check-tls.sh                      # 0=浏览器能信 1=有问题 2=栈没起
```

- **管理端打不开时按这三步定位，不要猜**：① `bash scripts/check-tls.sh`——它按浏览器的方式做带验证的握手（链、SAN、剩余天数、磁盘上的证书与容器里那份是否同一份、两个回环族是否都在听），退出 1 就照它给的命令修；② 端口通不通：`docker ps --filter name=seatflow-admin`，没起就 `bash scripts/up-demo.sh`；③ 地址写法：TLS overlay 下只有 `https://127.0.0.1:8081` 或 `https://localhost:8081`（`8081` 同时发布在 `127.0.0.1` 与 `::1`，所以两种写法都不依赖客户端回退），写 `http://` 会拿到 nginx 的 400（明文请求打到 443 的 TLS 监听）。背景：2026-11-08 那次"Vue 端突然打不开"，是证书 11-01 到期且从来没有 SAN，而仓库里每一处探测都关了验证（`wget --no-check-certificate`、`curl -sk`、`--ignore-certificate-errors`），门禁连着绿了一周；同一轮还查出 `8081` 只发 IPv4，`curl -6`/部分 Node 客户端因此报"连不上"。
- 生产 TLS：将域名证书放到 `secrets/tls/fullchain.pem`、`secrets/tls/privkey.pem`，并把 `web-admin/nginx-tls.conf` 的 `server_name _` 改为实际域名。
- **引擎掉了有一条命令救**：`bash scripts/ensure-engine.sh`——pipe 不在就拉起 Docker Desktop 并轮询到引擎应答（默认等 180s），已在世则直接返回、绝不重启正在跑的引擎，也不碰容器和卷；**救活之后只 force-recreate 端口转发确实坏掉的服务**（逐个 published 映射做协议级探针：TLS 443 探 `/healthz`、HTTP 探 `/`、其余探 TCP；IPv6 才加方括号），不再整栈 recreate 白白丢掉热缓存与 JIT；`bash scripts/ensure-engine.sh --probe-only` 可单独诊断当前哪些转发是坏的、什么都不改。背景：本机两次"引擎自退"都是**从睡眠/休眠恢复**（`Kernel-Power 506/507`、`Kernel-Boot` 类型 0x1），恢复不走登录、HKCU Run 里的 Docker 自启项不会触发，而 WSL2 VM 被 teardown 会把 backend 以 `0x40010004` 带走；交流电_idle_ 待机本来就是 0、自启项本来就在，所以改电源计划/加自启都救不了"恢复"这一场景。恢复还会留下**旧的宿主端口转发**（实测容器内 nginx 健康、但宿主 8081 accept 后立刻 EOF、`[::1]:8081` 根本不监听；另一次是 prometheus 容器 healthy 但宿主 9091 空响应），`up -d` 不重建、必须 recreate 坏的那几个。`verify-release.sh` 的引擎预检失败时第一行就提示这条命令，加 `AUTO_RESCUE=1` 则自动试救一次再复探（默认不自动救，避免门禁悄悄重启机器掩盖真故障；两条分支都用桩 docker 验过）。想让它**在恢复后自己跑**：`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-engine-watchdog.ps1` 注册一个当前用户、交互式的计划任务（登录 + 工作站解锁 +30s 两个触发器；根任务库需要一次 UAC），删除用同脚本 `-Remove`；任务实际调用 `engine-watchdog-run.sh`——给每次运行写 `=== yyyy-mm-dd HH:mm:ss +0800 ===` 的**时间戳头尾**（事后能回答"18:03 那次到底是它还是我手动跑的"），日志超过 1MB 先轮转成 `.1`（保留上一份、更老的丢弃）。已实测手动触发 LastTaskResult=0 且日志带成对时间戳。反例 `scripts/counterfactual-ensure-engine.sh` 用桩 docker 验五条路（救活 / 已在世不重启 / 救不活判 1 / 死端口判 stale / 活端口判健康）；实测还赶上一次真掉线，脚本 ~50s 自己救回。**手机验收用的 dev 代理也能一起兜住**：加 `ENSURE_ENGINE_VITE=1`，5173 不在听就拉起 Vite 并把当前 `Network:` 地址打印出来（默认关——不该每次解锁都替人起一个开发服务器；WLAN IP 会变，别抄旧值）。
- **一条命令起齐演示形态**（生产 Compose + TLS + Prometheus overlay，自动跑旧卷迁移并等健康）：`bash scripts/up-demo.sh`；不需要指标就 `NO_OBSERVABILITY=1 bash scripts/up-demo.sh`。它**先跑 `check-secrets.sh` 再碰 Docker**——少一个 `secrets/*.txt` 时脚本直接点名是哪个文件、退出 1，而不是等 compose 抛一句看不懂的 secret 错。碰 Docker 之前还先跑 `gen-tls.sh`：证书缺、无 SAN 或剩不到 30 天就重签，并在重签后 force-recreate `admin`（不然容器还在用创建时那个 inode）；栈起来以后跑 `check-tls.sh` 把验证打开证明"浏览器打得开"，判红就直接退出并给出修法——`TLS_DISABLE=1` 是明确的逃生口。它还会**自己证明第 9 步有数据**：force-recreate Prometheus 之后轮询 `/api/v1/label/scale/values`（标签要等第一次抓取成功才可查询，最多 60s），读不到 `smoke` 就把 `/api/v1/targets` 与 `docker logs seatflow-prometheus` 两条自查命令打出来。所有 compose 调用都受 `COMPOSE_TIMEOUT`（默认 600s）约束，超时后区分"引擎还在、这步太慢"和"引擎已经不该答"，后者直接要求重启 Docker Desktop。
- 管理端登录：`admin` + `cat secrets/admin_password.container.txt` 中的密码 + 图形验证码。容器栈用这个专属文件，宿主机 IDE 直连的真库仍读 `secrets/admin_password.txt`——冒烟/seed 脚本首登改密后只会轮换前者，两套口令不再互相覆盖（V2.7）。**`up-demo.sh` 起的演示栈会导出 `ADMIN_FORCE_PASSWORD_CHANGE=false`**，种子管理员不需要先改密，`cat` 出来的那行在任何时刻都是当前可用口令；不设这个变量的部署（含直接 `docker compose up`）保持产品默认 `true`，首登必须先改密。
- **学生端（V2.6）：同一个工程的 `/m/*` 路由，不用另起服务**。浏览器开 <http://localhost:5173/m>（手机访问把 localhost 换成局域网 IP，Vite 已 `host: '0.0.0.0'`），未登录会跳到 `/m/login`。学生登录**不需要验证码**，演示账号 `demo0001..3` 的口令见 `scripts/seed-demo.sh` 的 `DEMO_PASSWORD`；页面覆盖自习室与选时段、下单、我的预约与取消、候补、通知、个人中心。学生端不依赖 Element Plus，是手写的移动层（`src/styles/mobile.css` + `src/layouts/MobileShell.vue`），与管理端共用 `http/session/types`。**两套会话按受众分键**（`seatflow_admin_*` / `seatflow_student_*`），同一浏览器里同时开着两个端不会互相顶掉。**退出入口与受众一致**：手机壳在顶栏右侧的"退出"徽章；桌面壳（≥1000px）在**顶栏右上角**——账号名 + "退出登录"，与管理端 `.account-trigger` 同一位置（1280px 下实测两者左边缘 x=1184 / x=1183），侧栏底部不再有第二个退出按钮，也不重复显示昵称。
- 开发全栈需要直连 8080/13308/16380 时使用：`docker compose -f docker-compose.yml -f docker-compose.dev.yml up -d`（端口仅绑定 loopback）。
- 若本机已有进程占用 `8080`，先停止开发用后端再启动 Compose。
- **在 PowerShell 里跑本仓库的 `.sh` 脚本**：直接写 `bash xxx.sh` 会去叫 WSL 的 bash，而这台机器的 WSL 里没有 `/bin/bash`，报 `execvpe(/bin/bash) failed`。用 Git 自带的那个：
  ```powershell
  & "D:\Program Files\Git\bin\bash.exe" scripts/dev-offline.sh status
  ```
  或者直接用开始菜单里的 **Git Bash**，进去后 `cd /d/Java项目/SeatFlow`，再按文档里的 `bash scripts/…` 执行。
- **把 3306 的 seatflow 补齐到当前版本，不用输任何口令**：`secrets/host-bootstrap.sql`（含应用账号口令、已 gitignore、**不要提交不要外发**）里一次放好了：建/改 `seatflow@localhost`、`schema.sql` 全文（`IF NOT EXISTS`，可重复执行）、只授到 `seatflow` 库的权限、V2.4/V2.5 的幂等补列与 `chk_notification_type` 放宽，末尾一条自检查询应显示 `tables_now=10`、`v24_columns_now=2`、check 允许 `(1,2)`。在 Navicat 里：**右键 `seatflow` → 新建查询 → 把该文件拖进来 → 执行**。执行完 IDEA 直接点 Run 即可（端点已指向 `127.0.0.1:3306`，Redis 已在 `16399`）。想同时把 11-03 备份里的数据灌进去，再执行一次带 `RESTORE=1` 的 `setup-host-db.sh`，或把 dump 内容追加到同一个查询里跑。
- **连数据一起补齐（已在本机 3306 执行过，2026-11-04）**：`secrets/host-import-data.sql` = 上面那份的内容 + `D:/_backups/seatflow/seatflow-20261103-142603.sql.gz` 解压后的数据段 + 幂等的 CHECK 放宽 + 自检。同样已 gitignore、同样含口令、同样**不要提交不要外发**；用法与上一条相同（拖进查询执行）。跑完应看到 `room=4 / slot=40 / reservation=6 / user=6 / operation_log=477`。执行过程与页面验收见 `docs/test-reports/full-code-review-fixes-2026-11-03.md` §14。宿主机库也能直接备份：`DB_TARGET=host bash scripts/backup-mysql.sh`（用应用账号 + `MYSQL_PWD`，不需要 root）。
- **IDE 连哪个数据库，由一个受管块决定，而不是由谁先占用端口决定**：`application.yml` 有
  `spring.config.import: ${SPRING_CONFIG_IMPORT:optional:file:./secrets/local-env.properties}`，其中 `DB_HOST/DB_PORT/REDIS_HOST/REDIS_PORT` 这一段由脚本写入、由脚本删除（`scripts/lib-local-endpoints.sh`）。导入的键名就是占位符自己引用的名字，所以它不会盖过容器里的 `configtree:/run/secrets/`、不会盖过集成 profile 的 `TEST_*`、也不会盖过你手工设的环境变量。
  **首选：连你自己 Navicat 里那个库（`127.0.0.1:3306` 的 `seatflow`）**
  ```bash
  bash scripts/setup-host-db.sh        # 交互式输入该服务器口令；只走 MYSQL_PWD，不进 argv/日志/文件
  ```
  它会打印 `@@port/@@datadir/@@version` 让你确认连的是哪台，然后：轮换应用口令（旧值留在 `secrets/mysql_password.txt.before-rotation`，因为 Docker 卷是按旧口令初始化的）、创建/更新 `seatflow@localhost`、应用 `schema.sql` 补上缺的表、跑 V2.4/V2.5 迁移（`password_change_required`、`token_version`、`chk_notification_type` 放宽）、用应用账号复验、最后把端点块指向 `3306`。想连库名下的数据也回来：`RESTORE=1 bash scripts/setup-host-db.sh`（会 `DROP TABLE`，需手输 `YES` 确认）。
  之后还需要一个 Redis（本机没有 Redis 服务）：
  ```bash
  DEV_ONLY=redis bash scripts/dev-offline.sh up    # 只起 Redis 16399，MySQL 继续用你的 3306
  ```
  然后 IDEA 点 Run，管理端页面 `cd web-admin && npm run dev` → http://localhost:5173/。
  **备选：完全独立的私有实例** `bash scripts/dev-offline.sh up` 会另起一台 `13399` 的 MySQL（自带 `schema.sql`，数据在 `D:/_tools/seatflow-dev`，不碰你 3306）+ Redis，并把端点指向它们；`down` 收回。**这条路的实例你在 Navicat 里看不到**，所以只适合临时验证，别当日常开发库——曾经因为它占了 `13308` 导致 IDE 静默连到空库，见 `docs/test-reports/full-code-review-fixes-2026-11-03.md` §11。
  随时查"IDE 现在会连谁"：`bash scripts/dev-offline.sh status`。末三行分别是 `IDE endpoint -> db=… redis=…`（`unset` 表示走 `application.yml` 默认值）、`IDE redis -> host:port reachable/DOWN`、`host database -> …`。**`IDE redis` 那一行探的是端点块里那个地址本身**，不是脚本自己的默认端口，探测方式是 bash 的 `/dev/tcp`（这台机器的 `netstat -ano` 会漏掉明明在监听的端口，实测 16399 在监听时 netstat 一行都没有）；端点块缺失时它退回读 `application.yml` 里的 `${REDIS_PORT:…}` 默认值，并且**明确说出这个值是从哪来的**——因为"块被抹掉→静默连到另一个库/另一个 Redis"是本仓库真发生过的事故。

退出码是三态的，与 `verify-release.sh` 用的 `lib-db-probe.sh` 判定同一套口径，免得同一个脚本里两套语义：

| 退出码 | 含义 | 该做什么 |
| --- | --- | --- |
| `0` | 端点块里的 MySQL 与 Redis 都能用 | 直接点 Run |
| `1` | Redis 端点连不上（块指向的服务没起） | `DEV_ONLY=redis bash scripts/dev-offline.sh up`（幂等，已在跑就只报一句） |
| `2` | MySQL **占着端口却不答查询**（多半是 InnoDB 正在崩溃恢复） | **等**，反复跑 status 直到那行变成 `answering as the app user`；**不要杀 mysqld**，杀掉正在恢复的库才是真事故 |

`2` 优先于 `1`：两种故障要求的动作相反（等 vs 起），而误判成"进程僵死"的代价更高。实测三态各跑过一次：真环境 `rc=0`；把块指到一个"接受连接就立刻断开"的 TCP 假端口 → `LISTENING but not answering` + `rc=2`；删掉块（走 `application.yml` 的 16380，没人监听）→ `DOWN` + `rc=1`。
- Docker 开发栈（`docker compose -f docker-compose.yml -f docker-compose.dev.yml up -d mysql redis`，`127.0.0.1:13308/16380`）与 `bash scripts/idea-env.sh`（打印一行四个凭证供手工粘贴）都仍然可用；`idea-env.sh` 会把本机 secrets 打到 stdout，别把输出贴进 issue 或提交信息。
- **本机 Redis 是 3.2.100**：`--no-auth-warning`（4.0+）和 `REDISCLI_AUTH`（4.0+）都不存在，`redis-cli -a` 会把口令写进命令行。`dev-offline.sh` 因此把 `AUTH` 从 stdin 喂进去，口令只在配置文件里。
- **前端页面也不要 Docker**：后端在 8080 跑起来后，直接在 `web-admin/` 下 `npm run dev`，Vite 会开在 <http://localhost:5173/> 并把 `/api` 反代到 `http://127.0.0.1:8080`（`vite.config.ts` 的 `server.proxy`，可用 `VITE_PROXY_TARGET` 改目标）。这条路和容器里 nginx 的同源反代等价，只是没有 TLS 与 CSP 那些响应头——**用它做功能验收可以，别把它当成生产形态的验收**。`vite.config.ts` 里 `host: '0.0.0.0'` 是有意的（方便手机/局域网联调），不需要就改成 `127.0.0.1`，否则同网段能直连你的开发后端。
- **真机（触屏）验收 DayAxis 浮层的路径**：容器栈只绑回环，手机够不着；不用改容器，起一条 dev 代理即可——`cd web-admin && NODE_EXTRA_CA_CERTS=<repo>/secrets/tls/ca.pem VITE_PROXY_TARGET=https://127.0.0.1:8081 npm run dev`（`NODE_EXTRA_CA_CERTS` 是因为 Node 不读 Windows 证书存储，而代理目标是自签 CA 的 HTTPS），然后手机开 `http://<本机 WLAN IPv4>:5173/m`（`ipconfig` 看 WLAN 的 IPv4；2026-11-09 实测 `10.140.102.43`，`/m/login` 与 `/api/public/overview` 经代理均 200）。学生登录 `demo0001` / `scripts/seed-demo.sh` 的 `DEMO_PASSWORD`，进任一自习室的选时段页，**用手指点日期轴上的某一天**，观察浮层：是否随 tap 打开、是否跟着手指滚动、点空白处是否收起、横竖屏切换后是否还在。把现象（或录屏）带回来再改 `DayAxis.vue`——在拿到真机现象之前不动它的行为，桌面 hover 语义不能替触屏做决定。**完整清单见 `docs/真机巡检清单.md`**（DayAxis 六条 + 选时段/下单/取消/候补/通知/签到/稳定性，逐项 ✅/❌ 与录屏命名约定）。
- 浏览器验收（2026-11-04，零 Docker 那条路）：`http://localhost:5173/login` → 登录 → `/dashboard` 渲染统计卡片；`/rooms` 表格、"新增自习室"对话框填写后保存 → 提示"自习室已创建"、表格出现 `D-验收自习室 08:00-22:00 启用中`，库里 `room=1`、`operation_log` 落了一条 `ROOM_CREATE`。详见 `docs/test-reports/full-code-review-fixes-2026-11-03.md` §10。
- **IDEA 的编译输出与 Maven 共用 `target/classes`**：跑 `bash scripts/test-integration.sh` 期间不要同时点 IDEA 的 Build/Run，两边会互相替换已加载的类，表现为成片的 `NoClassDefFoundError`（不是断言判红，需要重跑）。

## 测试

### 单元测试

```bash
mvn clean test
```

单元测试数量**由脚本自己报**（`verify-release.sh` 从 surefire 汇总统计，摘要行显示 `PASS 42s [43 tests]`），本文不再手写这个数字——它以前写着写着就过期了两次。覆盖范围：

- JWT 签发/解析、篡改拒绝、过期识别、密钥长度校验、`pwd`（待改密）声明往返
- 鉴权拦截器：Bearer 认证、缺失/非法令牌、已登出令牌拒绝、无 `jti` 拒绝、待改密令牌的放行白名单、管理员路径拦截、CORS 预检
- 登出拒绝名单：TTL 跟随令牌剩余有效期、下限 5 分钟、Redis 不可用时拒绝放行
- Redis 余量缓存命中/初始化、Redis 故障降级
- 接口限流：登录超限拒绝、禁用开关、预约按用户维度计数
- 统一响应/错误码、schema 静态检查
- 管理员种子：`ADMIN_FORCE_PASSWORD_CHANGE` 两个方向——默认置 `password_change_required=1`，关闭时置 0 且种子口令当场可校验

### 集成测试（真实 MySQL + Redis）

```bash
bash scripts/test-integration.sh
```

集成测试结束后脚本会自动跑一遍密钥门禁 `scripts/check-secrets.sh`（也可单独执行）：检查配置文件是否回退出非空默认口令、Compose 是否内联凭证、生产是否只发布 `admin` 端口、dev 与 observability 覆盖是否只绑 loopback、`secrets/*.txt` 是否被 git 跟踪或暂存、`.dockerignore` 是否排除 `secrets/`、根 Dockerfile 是否整目录 COPY；任一失败则整体失败。

脚本会：

1. 在 `D:/_tools/seatflow-test` 启动隔离的 MySQL 8 与 Redis 实例，使用 `13309` / `16390` 端口；
2. 执行 `schema.sql`；
3. 运行 `mvn -Pintegration verify`（Failsafe）；
4. 无论成功失败，关闭实例并删除临时目录。

集成用例数量同样**由脚本自己报**：`test-integration.sh` 结束时打印 `Integration test exit code: 0 (N integration tests executed)`，`verify-release.sh` 的摘要行也带 `[N tests]`，都是从 failsafe 的 per-class 汇总里数出来的（只数本次运行新写的报告文件，所以删掉的测试类不会被上一次运行的残留算进来）。覆盖注册、重复注册、学生登录、错误密码、JWT 鉴权、管理员验证码登录、验证码错误/复用拒绝、资料修改、违约记录查询、管理员种子登录，**服务端登出（deny 键内容与 TTL、旧令牌 10002、重复登出、另一会话不受影响、删除 deny 键后令牌恢复）**，**首登强制改密（受限令牌只能读自己/改密/登出、原密码错误 20007、改密后旧令牌仍受限、重新登录恢复；管理员重置密码后学生被迫先改密）**，自习室创建、时段批量生成幂等、学生余量查询、Redis 缓存写入、学生访问管理端 403、时段重叠拒绝、停用自习室后的查询行为，预约创建/防重、每日/待签到限额、免费取消、签到窗口、迟到取消违约与封禁、延迟队列与数据库扫描两条超时取消路径，管理端筛选、手动核销、解封、重置密码与统计看板，动态配置修改后限约规则即时生效，候补加入、释放通知、确认成单，站内提醒生成/去重/已读/越权拒绝，管理员操作日志成功/失败记录、容量调整与结果筛选，余量对账修正，以及 OpenAPI、Actuator 健康检查和缓存指标端点。

其中 `ReservationConcurrencyIT` 使用 200 个独立用户并发抢容量 50 的时段，实际结果为成功 50、其余均返回 `30004`、数据库预约数 50、数据库与 Redis 余量均为 0，零超卖。

脚本默认使用本机 `D:/MySQL/MySQL Server 8.0` 与 `D:/Redis`，可通过 `MYSQL_BASE`、`REDIS_SERVER`、`TEST_MYSQL_PORT`、`TEST_REDIS_PORT` 覆盖；不会连接或改动本机 3306 上的现有 MySQL 服务。

**集成套件不再看墙钟脸色（2026-11-09 起）**：主代码所有业务时间读点走注入的 `java.time.Clock`（`ClockConfig` 默认 `Clock.system(Asia/Shanghai)`），`ReservationMapper` 里参与比较的 `NOW()` 改成绑定 `#{now}`（审计列的 `NOW()` 保留），JWT 的签发与**校验**都用同一个钟（jjwt 默认用自己的系统钟，漏掉校验侧会让偏移钟签出的令牌当场"过期"）。集成 profile 由 `TestClockConfig` 提供一个 `MutableClock`，两种模式：**`frozen`（默认）**= 固定在目标时刻、只有测试调用 `advance(...)` 才前进，整套用例与真实经过时间无关（完整档实测确认）；`TEST_CLOCK_MODE=offset` 退回"真实时间平移到目标小时、继续走字"。`TEST_CLOCK_LOCAL_TIME=HH:mm` 改目标小时（默认 10:00）。于是"23:20–23:59 造不出近开始时段"这个窗口对集成套件**不存在**了；想复现旧失败就设 `TEST_CLOCK_LOCAL_TIME=23:35`，那是证明"结果只取决于注入钟"的反例。超时用例（`ReservationExpireIT`）改成"推进注入钟 + 直接调用调度器调的那个方法"，不再 `Thread.sleep` 等真实调度器轮到它，两种模式跑同一份用例 body。限流桶仍用真实经过时间（集成 profile 本就关限流），MySQL `created_at/updated_at` 的 `CURRENT_TIMESTAMP` 是审计列、无业务比较，二者刻意不接注入钟。

**如果 `integration` 阶段在 `repackage` 挂掉**，报 `Unable to rename 'target\seatflow-0.1.0-SNAPSHOT.jar' to '...jar.original'`，不是代码问题：本机有后端进程正握着那个 jar（`java -jar target/seatflow-…jar` 起的实例，IDEA 的运行或上一轮验证留下的都算）。`scripts/test-integration.sh` 现在会在启动临时实例**之前**先探一次锁并直接点名原因；处理办法是停掉那个 java 进程（先确认它有没有在监听：`Get-NetTCPConnection -OwningProcess <pid>`），或改用 `--smoke-only` 档跳过 JVM 测试。本轮实测就是被一个 14:49 从 Git Bash 起、8080/18080 都不应答的残留实例卡住的。

### JMeter HTTP 并发验收

```bash
bash scripts/run-jmeter.sh
```

默认使用本机 Redis；使用 Redis 7 容器做性能验证时：

```bash
docker run -d --rm --name seatflow-perf-redis -p 16480:6379 redis:7.2.4 redis-server --appendonly no
EXTERNAL_REDIS=1 EXTERNAL_REDIS_FLUSH=1 JMETER_REDIS_PORT=16480 bash scripts/run-jmeter.sh
# 正常负载参考（20 并发）
JMETER_THREADS=20 EXTERNAL_REDIS=1 EXTERNAL_REDIS_FLUSH=1 JMETER_REDIS_PORT=16480 bash scripts/run-jmeter.sh
```

脚本会启动隔离 MySQL、构建应用、生成 JWT、预热连接池，再用 JMeter 对真实 HTTP 接口发起预约，校验数据库与 Redis 后生成报告。

最新 P95 审计（2026-10-31，外部 Redis 7.4、JMeter 与服务同机）：

- **200 并发 / 50 席位**：HTTP 200 = 50、HTTP 409 = 150、数据库预约数 = 50、MySQL/Redis 余量 = 0，零超卖；最终 P95 = **3327ms**（本轮多次运行约 3.3~4.3s）。
- **同机 200 并发 HTTP 健康检查**（无业务逻辑）：P95 约 **0.9~1.0s**（实测 1045ms / 908ms），说明当前测试拓扑本身有接近 1s 的延迟底噪。
- **20 并发 / 50 席位**历史参考：P95 = **1095ms**。

P95 仍未达到文档 NFR-01 的 300ms 目标，且在当前“JMeter 与被测应用同机、同时运行 IDE/Docker/其他服务”的拓扑下无法验证 300ms。报告如实记录，不包装为生产 SLA。详细拆分见 [p95-audit-2026-10-31.md](docs/test-reports/p95-audit-2026-10-31.md)。

- [最终 200/50 报告](docs/test-reports/jmeter-final-200-50.md) / [JTL](docs/test-reports/jmeter-final-200-50.jtl)
- [基线 200/50 报告](docs/test-reports/jmeter-baseline-200-50.md) / [JTL](docs/test-reports/jmeter-baseline-200-50.jtl)
- 历史报告：[jmeter-200-50.md](docs/test-reports/jmeter-200-50.md)、[jmeter-20-50.md](docs/test-reports/jmeter-20-50.md)
- 部署与安全：[security-hardening-2026-10-31.md](docs/test-reports/security-hardening-2026-10-31.md)、[build-and-ops-2026-11-01.md](docs/test-reports/build-and-ops-2026-11-01.md)、[redis-persistence-and-release-verify-2026-11-01.md](docs/test-reports/redis-persistence-and-release-verify-2026-11-01.md)
- 复现 HTTP 底噪：`py -3 scripts/perf_health_floor.py --threads 200`

> 本轮保留的优化：Redis 先行容量预占、Redis 连接池 `max-active=200`、Hikari `min/max=50`、Tomcat accept/线程扩容、Lettuce TCP_NODELAY、JMeter 预热。移除 DB 限额复核只带来噪声级收益，已回退；DB 限额复核、用户行锁、时段条件更新和唯一索引继续保留。欲达到 300ms，需要独立负载生成器/干净主机，并考虑批量落账或容量分桶；当前不宣称已达成。

## 目录结构

```text
SeatFlow/
├── docker/
│   ├── Dockerfile              # 单次 mvn package + jlink 定制 JRE + Alpine 非 root
│   └── settings.xml            # 容器内 Maven 国内镜像（可删除回落 Central）
├── docker-compose.yml          # 生产：secrets + 仅暴露 8081
├── docker-compose.dev.yml      # 开发端口覆盖（loopback）
├── docker-compose.tls.yml      # 可选 HTTPS 覆盖
├── docker-compose.observability.yml # 可选 Prometheus 抓取（UI 仅 127.0.0.1:9091）
├── monitoring/
│   └── prometheus.yml          # 抓取 app:8080/actuator/prometheus（容器网络内）
├── secrets/
│   └── README.md               # 本地 secrets 生成说明（*.txt 不入库）
├── docs/
│   ├── 需求分析文档.md
│   └── test-reports/
│       ├── p95-audit-2026-10-31.md   # P95 审计与环境底噪
│       ├── jmeter-final-200-50.md    # 最终 200 并发报告
│       ├── jmeter-final-200-50.jtl
│       ├── jmeter-baseline-200-50.md
│       ├── jmeter-baseline-200-50.jtl
│       ├── jmeter-200-50.md          # 历史 200 并发正确性报告
│       ├── jmeter-200-50.jtl
│       ├── jmeter-20-50.md           # 20 并发性能参考
│       └── jmeter-20-50.jtl
├── jmeter/
│   └── seatflow-booking.jmx      # 200 并发预约计划
├── scripts/
│   ├── test-integration.sh       # 隔离 MySQL/Redis + Failsafe 集成测试
│   ├── check-secrets.sh          # 密钥/端口回退门禁
│   ├── smoke-container.sh        # 运行期最小链路冒烟（自动清理验收数据）
│   ├── verify-release.sh         # 一键交付验收（静态→测试→构建→部署→冒烟→备份演练）
│   ├── backup-mysql.sh           # mysqldump 到 D:/_backups/seatflow，带完整性自证
│   ├── verify-backup.sh          # 恢复演练：一次性库 + 表/索引/查询断言
│   ├── archive-logs.sh           # operation_log 180 天保留：先导出核对，再删除
│   ├── install-backup-task.ps1   # 每日备份计划任务安装器（需你确认后自行运行）
│   ├── seed-demo.sh              # 演示数据（Demo 房 / demo 账号），PURGE=1 清除
│   ├── lib-admin-auth.sh         # 冒烟/seed 共用的管理员登录（含首登强制改密轮换）
│   ├── lib-slot-window.sh        # 纯函数：把"从现在起 n 个栅格点"算成同一天的时段窗口
│   ├── lib-perf-uris.sh          # 探针路径与 micrometer 模式的唯一来源（冒烟与快照共用）
│   ├── check-perf-uris.sh        # 两份列表必须同源：模式错、重复、硬编码回潮都判红
│   ├── lib-test-counts.sh        # 从 surefire/failsafe 汇总数本次真正执行的用例数
│   ├── test-slot-window.sh       # 时刻矩阵：跨午夜逐分钟/逐 5 秒扫窗口不变量（门禁静态阶段跑）
│   ├── test-schema-migration.sh  # schema.sql 的约束/索引改动必须有对应迁移步骤（门禁静态阶段跑）
│   ├── check-doc-coverage.sh     # scripts/*.sh 必须都出现在本清单里，反向也查（门禁静态阶段跑）
│   ├── check-perf-artifacts.sh   # 快照产物必须成套：未跟踪/丢失/历史没跟上当天基线都判红（快照阶段后跑）
│   ├── check-board-cadence.sh    # 看板快照窗口必须落在前端轮询周期的 (P, 2P] 内（门禁静态阶段跑）
│   ├── check-board-sql.sh        # 看板一次扫描的 SELECT 条数（读 performance_schema 指纹；--fast 2 次 / 完整档 3 次）
│   ├── counterfactual-board-sql.sh       # 反例：往测量窗口里注入每房间一次的读，门禁必须判红（需真栈）
│   ├── counterfactual-board-window.sh    # 反例：真栈三态 0/60/默认，验窗口自适应（会重启 app 三次）
│   ├── counterfactual-board-window-stub.sh # 同上但 docker/curl/sleep 全桩，秒级、带断言、不需要引擎
│   ├── counterfactual-engine-down.sh     # 反例：抽真 run_step/finish 假扮引擎死亡，验掉线收尾（不需要引擎）
│   ├── ui-pass.js                # 只读 UI 巡检：管理端 4 页 + 学生端 5 页 + 手机宽度；UI_PASS_WRITE=1 追加写操作巡检（opt-in，需 node/Edge/栈）
│   ├── lib-db-probe.sh           # 共用库：用 mysql 客户端错误号判断本机库是"在恢复/静默/可答"
│   ├── idea-env.sh               # 打印 IDE 直接跑所需的环境变量（本地开发用）
│   ├── dev-offline.sh            # 本机拉起 13399/16399 的 MySQL+Redis（或 DEV_ONLY=redis 只起 Redis）
│   ├── setup-host-db.sh          # 把 IDE 指向你自己在 3306 的 seatflow 库并补齐结构（交互式输口令）
│   ├── lib-local-endpoints.sh    # 共用库：读写 local-env.properties 里的"IDE 连哪台"受管块
│   ├── up-demo.sh                # 一条命令起齐演示形态（生产 + TLS + Prometheus）并迁移旧卷
│   ├── ensure-engine.sh          # opt-in 救引擎：pipe 不在就拉起 Docker Desktop 并等就绪（只重建坏转发的服务）
│   ├── engine-watchdog-run.sh    # 看门狗 wrapper：日志加时间戳头尾 + 超 1MB 轮转 + 互斥锁，再跑 ensure-engine
│   ├── engine-watchdog-task.ps1  # 计划任务动作：只分离启动上面的 wrapper 后立即 exit 0（防任务被中途杀）
│   ├── install-engine-watchdog.ps1 # 注册/删除"登录+解锁"触发看门狗任务（根任务库需一次 UAC）
│   ├── counterfactual-ensure-engine.sh # 反例：桩 docker 验"救活 / 已在世不重启 / 救不活判 1 / 死端口与活端口判定"五条路（opt-in）
│   ├── perf-snapshot.sh          # P95 预算与回归红绿灯（读 Prometheus，写 perf-snapshot.md/tsv）
│   ├── calibrate-perf-thresholds.sh  # 用实测噪声带回答"20% / MIN_SAMPLES=20 该是多少"
│   ├── migrate-db.sh             # 旧卷幂等补列（V2.4 user.password_change_required）
│   ├── run-jmeter.sh             # 真实 HTTP 压测编排
│   ├── perf_health_floor.py      # 200 并发 HTTP 底噪测量
│   ├── init-secrets.sh           # 生成不入库的 Docker secrets
│   ├── gen-tls.sh                # 自建 CA + 带 SAN 的服务证书（幂等：只在缺失/无 SAN/快到期时重签）
│   ├── check-tls.sh              # 按浏览器的方式验证 8081：链、SAN、剩余天数、容器里那份=磁盘那份
│   ├── counterfactual-tls.sh     # 反例：过期无 SAN / 只剩 3 天 / 密钥不匹配三种证书，门禁必须逐个拒（opt-in）
│   ├── lib-loopback-ports.sh     # 共用库：问 `docker compose config` 每条映射的 host_ip，裸写(无 host_ip)也算越界
│   ├── counterfactual-loopback-port.sh # 反例：0.0.0.0 与裸 `:8081:443` 两种发布方式必须被拒，回环对必须过（opt-in）
│   ├── jmeter_tokens.py          # 离线 JWT 生成
│   └── jmeter_summarize.py       # JTL 汇总
├── web-admin/                 # Vue 3 管理端
│   ├── src/
│   │   ├── api/               # 管理端接口封装
│   │   ├── layouts/           # 管理端布局
│   │   ├── router/            # 路由与管理员守卫
│   │   ├── stores/            # Pinia 登录状态
│   │   ├── views/             # 看板、自习室、时段、预约、用户、规则、日志
│   │   └── utils/             # 请求、会话、展示辅助
│   ├── Dockerfile             # Node 构建 + Nginx 运行
│   ├── nginx.conf             # SPA fallback、CSP/限流、/api 反代
│   ├── nginx-tls.conf         # 可选 HTTPS 配置
│   ├── vite.config.ts         # 开发期 /api 代理
│   └── package.json
├── src/
│   ├── main/
│   │   ├── java/com/seatflow/
│   │   │   ├── admin/            # 管理端预约、用户、核销与操作日志
│   │   │   ├── auth/             # 注册登录、JWT、鉴权拦截
│   │   │   ├── common/
│   │   │   │   ├── api/          # Result、PageResult
│   │   │   │   ├── exception/    # 错误码、业务异常、全局异常
│   │   │   │   └── security/     # CurrentUser、UserContext
│   │   │   ├── config/           # MyBatis-Plus、Jackson、JWT/Admin 配置
│   │   │   ├── entity/           # 核心表、notification、operation_log 与 sys_config 实体
│   │   │   ├── mapper/           # BaseMapper 接口
│   │   │   ├── notification/     # 站内提醒、通知列表与已读
│   │   │   ├── reservation/      # 预约、取消、签到、违约
│   │   │   ├── room/             # 自习室、时段、余量缓存
│   │   │   ├── user/             # 个人信息、违约记录
│   │   │   └── waitlist/         # 候补队列
│   │   └── resources/
│   │       ├── application.yml
│   │       └── db/schema.sql
│   └── test/
│       ├── java/com/seatflow/    # 单元测试 + AuthFlowIT
│       └── resources/
│           └── application-integration.yml
├── pom.xml
├── README.md
└── .gitignore
```

## 下一步

1. 如追求 NFR-01，在独立负载生成器/干净主机上复测，并实施批量落账或容量分桶。
2. 备份真正离盘：给 `BACKUP_COPY_TO` 定一个其它介质上的目标并装好每日任务（本机单物理盘，现状只是快照）。
3. 可选增强：二维码签到、邮件提醒、学生端轻量页面、刷新令牌与会话并发上限、依赖与镜像漏洞扫描、Redis ACL 分级、CI runner。

## 仓库

<https://github.com/yanglian136/SeatFlow>（远端已从 Gitee 切到 GitHub；Gitee 旧地址保留为 `gitee` 远端）
