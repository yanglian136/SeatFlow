# SeatFlow Redis 持久化与一键交付验收记录（V2.1）

- 日期：2026-11-01
- 环境：Windows 11 26300 / Docker Desktop 29.9.2 / 四容器生产 + TLS overlay（自签证书）
- 触发原因：上一轮遗留的两条建议——Redis 处于「`appendonly no` 但又声称有兜底」的中间态；验收步骤散落在多个脚本与 README，靠人记住顺序。
- 结论：Redis AOF 决策落地并实测存活；备份与恢复演练补齐；`scripts/verify-release.sh` 一条命令跑完 8 个阶段，**RELEASE VERIFY: PASS（total 307s）**，且冒烟可连续重复执行。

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

`scripts/verify-release.sh` 串联 8 个阶段，任一步失败立即停止并打印已完成步骤的 PASS/FAIL 与耗时；`SKIP_TESTS=1` 可跳过两轮测试只跑构建与运行期校验。

补入备份演练后的最新整跑（同机、同网络）：

| 阶段 | 内容 | 结果 | 耗时 |
| --- | --- | --- | --- |
| static checks | `check-secrets.sh` 9 项 + 三份 compose 语法 | PASS | 6s |
| unit tests | `mvn test`（23 用例） | PASS | 39s |
| integration + gate | 隔离 MySQL 13309 / Redis 16390，23 用例 + 门禁 | PASS | 132s |
| image build | `docker compose build app admin`（层缓存命中） | PASS | 7s |
| deploy + health | `up -d` 后四容器逐个等 healthy | PASS | 7s |
| published ports | 断言只有 `seatflow-admin` 发布宿主端口 | PASS | 1s |
| container smoke | 四条链路（含真实等待扫描周期） | PASS | 69s |
| backup + restore drill | 导出 + 恢复进一次性库 + 断言 | PASS | 45s |
| **合计** | | **RELEASE VERIFY: PASS** | **307s** |

（首次不含备份的整跑为 250s / 7 个阶段，当时冒烟只覆盖预约与取消。）

`scripts/smoke-container.sh` 最新整跑的实际输出（备份前的单链路版本已被第 4 节记录的缺陷替换，此处只保留当前版本）：

```console
[smoke] gateway reachable (tls)
[smoke] admin login ok (captcha + secret password)
[smoke] basic: reservation 22 created (Redis 5->4, DB row, expire queue member)
[smoke] basic: cancelled and Redis back to 5
[smoke] waitlist: seat taken by A, B joined entry 5
[smoke] waitlist: B notified when A released the seat
[smoke] waitlist: B confirmed into reservation 24
[smoke] reminder: A reserved the 12:10 slot, waiting for the scan (<=100s)
[smoke] reminder: dispatched after 10s and the read API answers
[smoke] gateway security headers present
[smoke] smoke users' counters, ban state and per-slot remain keys cleared
[smoke] smoke data removed and verified (0 Smoke rooms, no orphan rows, smoke accounts unrestricted)
SMOKE PASS (tls gateway; basic + waitlist + reminder + expire-queue)
```

设计要点：

- **载荷全 ASCII**。本机 Git Bash 的 `curl -d` 会把中文转成 GBK 字节，服务端 Jackson 解码失败会返回通用 `10001 参数校验失败`——这个坑上一轮排查了很久，脚本从源头绕开。
- **验证码明码从 Redis 读**（而不是从截图/OCR），把「口令只走 secret」这条链路也当成断言在测。
- **清理是断言而不是自我声明**：按 `Smoke%` 名称前缀清库（顺带清掉异常中断的上一次），随后查询断言 0 残留 + 冒烟账号未被封禁；两个冒烟账号本身保留（注册限流 3 次/小时/IP，删号会让门禁一小时只能跑一次）。`KEEP_DATA=1` 保留现场。
- 冒烟同时是 **jlink 模块清单的机器判据**：预约链路要跑通 MyBatis/JSR-310/Lettuce-Netty/BCrypt/JWT，任何模块被裁坏都会在这里红，而不是靠人肉点页面。
- 「只暴露 8081」的运行期断言专门拦一类回退：把 `docker-compose.dev.yml` 误带进生产启动命令。

## 3. 备份与恢复演练（同轮补做）

AOF 只保活节点重启，**不等于备份**：卷被误删或损坏时仍然只剩 MySQL——而此前 MySQL 没有任何导出，也没有恢复路径。

### `scripts/backup-mysql.sh`

- `mysqldump --single-transaction --routines --triggers`，输出 `D:/_backups/seatflow/seatflow-<时间戳>.sql.gz`（仓库外，D 盘）。
- 口令通过容器环境变量传入，不落宿主机命令行；写入先 `.part` 再 `mv`，失败不会留下半截文件冒充成功。
- 三道自证：体积 ≥ 1KB、`gunzip -t` 完整性、必须包含 `reservation/time_slot/notification/operation_log` 的建表语句与 `uk_notification_reservation_type`。只查体积不足以发现"备份了个空库或错库"。
- 保留策略 `KEEP`（默认 14 份），只按自家前缀 `seatflow-*.sql.gz` 裁剪，不碰目录里的其他文件。

实测：`10 tables`、`4208 bytes`、6 秒、`BACKUP OK`。

### `scripts/verify-backup.sh`（恢复演练）

在同一容器里建一次性库 `seatflow_drill` → 灌入最新备份 → 断言 → `trap` 删除。断言内容：

- 表数量与备份声明的 `CREATE TABLE` 数一致（10 = 10），恢复耗时 3 秒。
- **关键唯一索引必须存在**（`uk_user_student_no`、`uk_slot_room_date_start`、`uk_reservation_user_slot_active`、`uk_notification_reservation_type`、`uk_check_in_reservation`）——防超卖和幂等站内信靠的是这些约束，光有表名不够。索引名逐条对照 `schema.sql` 核实过，不是凭印象写死。
- 在恢复出的库上执行应用自己的 4 条代表性查询（预约→时段→房间联表、待签到计数、操作日志、未读站内信联表），全部返回计数。
- 逐表报 live/restored 行数；不一致只提示不判失败，因为在备份之后还在写入数据是正常状态。

实测：`RESTORE DRILL: PASS (restore 3s, 10 tables)`，行数 live 与 restored 完全一致（user=3、operation_log=35、sys_config=8，业务表为 0）。

### 演练暴露并修掉的两个真 bug

1. `sql()` 用 `docker exec -i`，在 `while read` 循环里**把循环的 stdin 吞掉**：4 条应用查询实际只跑了 1 条，而脚本照样报 PASS。加 `</dev/null` 后正确报 `4 application queries executed`。
2. `mysqldump` 默认输出不带库名的建表语句，恢复时必须客户端选中目标库，否则 `No database selected`。`sqlfile()` 改为 `mysql ... $DRILL_DB`。

同类隐患在 `smoke-container.sh` 的 Redis 计数清理循环里也存在，一并加了 `</dev/null`。

## 4. 冒烟扩展与一次自我打脸

冒烟原本只覆盖"预约 + 取消"。补成四条链路后，第一版就暴露出清理逻辑根本没生效：

- `ROOM_IDS+=()` 写在 `$(make_room ...)` 里，命令替换是子 shell，父进程拿不到数组 → 清理条件恒为假 → **一行数据都没删，脚本却打印了 "smoke data removed"**。改为按 `Smoke%` 名称前缀清理（顺带能清掉上次异常中断的残留），并在清理**之后查询断言**残留为 0，不再自报平安。
- 重跑又暴露第二层：注册限流 3 次/小时/IP 会让门禁一小时只能跑一次。改为固定两个冒烟账号 + 先登录再注册，并在清理时移除这两个账号自己的 `user:daily/pending/dup` 计数键与 `limit:register:*` 窗口（注释写明：只影响本机演示栈，且发生在全部断言通过之后）。
- 把新脚本接进 `verify-release.sh` 后第一次整跑就 **FAIL 在冒烟**：三条链路的预约全部被拒。查证结果是 `SMOKEUSERA` 的 `ban_until=2026-11-08`（7 天封禁），而 `violation_count` 已经是 0——**清理删掉了 `violation` 行，却没重置 `user.ban_until`**，于是封禁状态永久残留。元凶是提醒流程：它预约的是 30 分钟内开始的时段，取消必然落在"临近取消"窗口内，每次跑记 1 条违约，累计 3 次触发封禁。修法是双管：提醒流程不再用 API 取消（改由 SQL 清行，避免制造违约），并且清理时把两个冒烟账号的 `violation_count/ban_until` 一并复位，残留断言里新增"账号未被封禁"这一项。

这条最能说明门禁的价值：**它抓到的不是业务代码的 bug，而是"验收脚本自己会把自己用坏"的状态泄漏**——不接进一条命令，这个坑要到第 4 次演示当场失败才会被发现。

连跑两次结果：

```console
RUN 1  SMOKE PASS (tls gateway; basic + waitlist + reminder + expire-queue)   EXIT=0
RUN 2  SMOKE PASS (tls gateway; basic + waitlist + reminder + expire-queue)   EXIT=0
```

覆盖到的链路（都是真实接口调用，不是模拟）：

| 链路 | 断言 |
| --- | --- |
| 预约/取消 | Redis `5→4`、MySQL 落库、取消后回 `5` |
| 超时取消接线 | 预约 id 出现在 `seatflow:reserve:expire:queue`（轮询器读的就是它） |
| 候补 | A 占满 1 席 → B 入队 → A 取消 → **B 立即被通知**（`@EventListener` 同步）→ B 确认转成真实预约 |
| 预约提醒 | 预约 10 分钟粒度、开始后 ≤30 分钟的时段 → 等真实扫描周期 → `notification` 落库（10~50s）+ `/api/notifications/my` 可读；预约行由 SQL 清理，不走 API 取消（避免制造临近取消违约） |

**明确不覆盖**：超时自动取消的最终状态变化要等 `签到截止`（默认 15 分钟）之后才被扫描到，冒烟不等这个时间；它只断言延迟队列成员已写入，完整定时行为仍由集成测试覆盖。这条写在脚本头部注释里，不假装覆盖。

## 5. 结论与遗留

本轮实测合计：**AOF 重启存活、恢复演练 PASS、冒烟连跑两次 PASS、四条链路真实覆盖、两个脚本级 bug（子 shell 数组、`docker exec -i` 吞 stdin）被自己的演练抓出来并修掉**。

遗留：

1. `verify-release.sh` 尚未接进任何 CI（Gitee Go 的配置格式无法在这台机器上验证，不凭猜提交）。目前它是「一条命令的人工门禁」，且备份/演练已作为最后一步纳入；要全自动需要一个能跑 Docker 的 runner。
2. 备份目前靠手动或验收流程触发，**没有定时调度**。Windows 侧可用计划任务每日跑 `backup-mysql.sh`，但这属于用户机器上的定时任务改动，未擅自配置；文档给出命令由用户决定。
3. 超时自动取消的最终状态仍不进冒烟（要等 15 分钟窗口），由集成用例覆盖。
4. Redis ACL 分级用户、依赖与镜像漏洞扫描、管理员首登强制改密、服务端登出黑名单未做。
5. 300ms P95 与可观测性（Prometheus/集中日志）维持原判断：前者需换拓扑，后者上线前必备。
