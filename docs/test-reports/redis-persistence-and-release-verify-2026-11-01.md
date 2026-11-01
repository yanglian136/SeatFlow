# SeatFlow Redis 持久化与一键交付验收记录（V2.1）

- 日期：2026-11-01
- 环境：Windows 11 26300 / Docker Desktop 29.9.2 / 四容器生产 + TLS overlay（自签证书）
- 触发原因：上一轮遗留的两条建议——Redis 处于「`appendonly no` 但又声称有兜底」的中间态；验收步骤散落在多个脚本与 README，靠人记住顺序。
- 结论：Redis AOF 决策落地并实测存活；`scripts/verify-release.sh` 一条命令跑完 7 个阶段，**RELEASE VERIFY: PASS（total 250s）**。

## 1. Redis 持久化拍板

### 决策与理由

生产 Redis 由 `--appendonly no` 改为 `--appendonly yes --appendfsync everysec`，AOF 存于命名卷 `seatflow-redis-data`。

关键是**不把定性写错**：这**不是**正确性修复。MySQL 仍是唯一事实源，三层兜底一条都没少——

1. 余量键缺失时 `SET NX` 从 MySQL 懒重建；
2. `CacheReconciliationService` 每 5 分钟以 DB 值修正 Redis 中已存在的键（所以即便 AOF 恢复出一个过期值，最长一个周期内自愈）；
3. `ReservationExpireService` 除轮询 ZSet 外，每 60 秒做 DB 过期扫描（实测代码 `expire-scan-interval-ms` 默认 60000）。

AOF 真正消除的是两件事：重启后余量键全空导致首批请求全部回源 DB 的读放大与 P95 抖动；以及超时取消延迟队列成员丢失后只能等 DB 扫描的时间窗。

### 实测

```console
$ docker exec seatflow-redis redis-cli -a *** config get appendonly   # yes
$ docker exec seatflow-redis redis-cli -a *** config get appendfsync  # everysec
$ ls /data
appendonlydir                       # appendonly.aof.1.base.rdb / .incr.aof / .manifest
$ du -sh /data/appendonlydir
16.0K

$ redis-cli set seatflow:aof:probe alive-after-restart
before_restart=alive-after-restart
$ docker restart seatflow-redis
after_restart=alive-after-restart    # 键存活
$ docker inspect seatflow-redis --format '{{range .Mounts}}...'
volume seatflow_seatflow-redis-data -> /data

$ redis-cli info persistence
aof_enabled:1
aof_last_bgrewrite_status:ok
rdb_last_bgsave_status:ok
```

Redis 重启期间应用侧表现：`/api/auth/captcha` 在 Redis 恢复后返回 200，Lettuce 自动重连并带 `AUTH`，无需重启应用容器。

### 回退方式（文档化）

整库丢弃是**允许的操作**而不是事故：`docker compose down` 后 `docker volume rm seatflow_seatflow-redis-data`，恢复代价 = 按需回源 + 最长 5 分钟对账窗口，期间不会超卖（扣减始终由 DB 条件更新把关）。这条口径同时写进需求文档 7.4。

## 2. 一键交付验收

`scripts/verify-release.sh` 串联 7 个阶段，任一步失败立即停止并打印已完成步骤的 PASS/FAIL 与耗时；`SKIP_TESTS=1` 可跳过两轮测试只跑构建与运行期校验。

实测输出（本机、栈已在运行的冷启动会话）：

| 阶段 | 内容 | 结果 | 耗时 |
| --- | --- | --- | --- |
| static checks | `check-secrets.sh` 9 项 + 三份 compose 语法 | PASS | 6s |
| unit tests | `mvn test`（23 用例） | PASS | 45s |
| integration + gate | 隔离 MySQL 13309 / Redis 16390，23 用例 + 门禁 | PASS | 145s |
| image build | `docker compose build app admin` | PASS | 22s |
| deploy + health | `up -d` 后四容器逐个等 healthy | PASS | 7s |
| published ports | 断言只有 `seatflow-admin` 发布宿主端口 | PASS | 1s |
| container smoke | 见下 | PASS | 21s |
| **合计** | | **RELEASE VERIFY: PASS** | **250s** |

`scripts/smoke-container.sh` 实测逐条：

```console
[smoke] gateway reachable (tls)
[smoke] admin login ok (captcha + secret password)
[smoke] room 9 with 6 slots on 2026-11-02
[smoke] student SMK20261101112125 registered and logged in
[smoke] reservation 5 created: Redis 5->4, MySQL row present
[smoke] reservation cancelled: Redis back to 5
[smoke] gateway security headers present
[smoke] smoke data removed
SMOKE PASS (tls gateway)
```

设计要点：

- **载荷全 ASCII**。本机 Git Bash 的 `curl -d` 会把中文转成 GBK 字节，服务端 Jackson 解码失败会返回通用 `10001 参数校验失败`——这个坑上一轮排查了很久，脚本从源头绕开。
- **验证码明码从 Redis 读**（而不是从截图/OCR），把「口令只走 secret」这条链路也当成断言在测。
- **自动清理**建房的自习室、时段、预约、站内信、签到、违约、候补与测试账号；`KEEP_DATA=1` 保留现场。带 TTL 的计数键不强行删除，注释里写明原因。
- 冒烟同时是 **jlink 模块清单的机器判据**：预约链路要跑通 MyBatis/JSR-310/Lettuce-Netty/BCrypt/JWT，任何模块被裁坏都会在这里红，而不是靠人肉点页面。
- 「只暴露 8081」的运行期断言专门拦一类回退：把 `docker-compose.dev.yml` 误带进生产启动命令。

## 3. 遗留

1. `verify-release.sh` 尚未接进任何 CI（Gitee Go 的配置格式我没能在这台机器上验证，不猜着装）；目前它是「一条命令的人工门禁」，要变成自动门禁需要一个能跑 Docker 的 runner。
2. 冒烟只覆盖预约主链路与核销前置步骤，没覆盖候补、提醒扫描、超时自动取消（这些仍由 23 个集成用例覆盖，但那些跑在隔离的本地 mysqld/redis 上，不是容器栈）。
3. Redis ACL 分级用户、依赖与镜像漏洞扫描、管理员首登强制改密、服务端登出黑名单未做。
4. 300ms P95 与可观测性/备份两档维持原判断（需换拓扑 / 上线前必备）。
