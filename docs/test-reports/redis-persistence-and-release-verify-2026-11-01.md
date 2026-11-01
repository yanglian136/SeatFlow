# SeatFlow Redis 持久化与一键交付验收记录（V2.1）

- 日期：2026-11-01
- 环境：Windows 11 26300 / Docker Desktop 29.9.2 / 四容器生产 + TLS overlay（自签证书）
- 触发原因：上一轮遗留的两条建议——Redis 处于「`appendonly no` 但又声称有兜底」的中间态；验收步骤散落在多个脚本与 README，靠人记住顺序。
- 结论：Redis AOF 决策落地并实测存活；备份与恢复演练、操作日志保留策略补齐；`scripts/verify-release.sh` 一条命令跑完 8 个阶段，full 档 **PASS 390s**、`--fast` 档 **PASS 285s**；冒烟覆盖六条真实链路（另有 `SMOKE_WAIT_EXPIRE=1` 夜间档验证真实超时取消），可连续重复执行。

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

补入备份演练并把冒烟扩到六条链路后的最终整跑（同机、同网络）：

| 阶段 | 内容 | 结果 | 耗时 |
| --- | --- | --- | --- |
| static checks | `check-secrets.sh` 9 项 + 三份 compose 语法 | PASS | 5s |
| unit tests | `mvn test`（23 用例） | PASS | 45s |
| integration + gate | 隔离 MySQL 13309 / Redis 16390，23 用例 + 门禁 | PASS | 138s |
| image build | `docker compose build app admin`（层缓存命中） | PASS | 9s |
| deploy + health | `up -d` 后四容器逐个等 healthy | PASS | 7s |
| published ports | 断言只有 `seatflow-admin` 发布宿主端口 | PASS | 1s |
| container smoke | 六条链路（含真实等待扫描周期与封禁/解封） | PASS | 139s |
| backup + restore drill | 导出 + 恢复进一次性库 + 断言 | PASS | 45s |
| **合计** | | **RELEASE VERIFY: PASS** | **390s** |

（演进过程如实记录：初版 7 阶段 250s（冒烟只覆盖预约与取消）→ 加备份演练 8 阶段 307s → 冒烟扩到六条链路 390s。）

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

## 5. 同轮再补：签到、违约/解封、日志保留

### 冒烟扩到六条链路

在原有基础上加了两条：

| 链路 | 断言 |
| --- | --- |
| 签到 | 复用提醒那条"15 分钟内开始"的预约：有效签到码通过；错误码被拒；重复签到被拒；`check_in` 行数恒为 1（`uk_check_in_reservation` 真实生效） |
| 违约 + 解封 | 5 分钟粒度时段上做 3 次"临近取消"，逐次断言 `violation` 行落库；账号被封（`ban_until` 非空）；**换到另一日期**探针仍返回 30008（排除是每日限额在拦）；管理端解封后 `violation_count/ban_until` 归位、`violation` 历史 3 行保留；同账号随后可再次预约 |

第二次连跑还顺带证明了这些状态不会跨运行泄漏：

```console
RUN1 EXIT=0  SMOKE PASS (... booking, waitlist, reminder+check-in, violation+unban, expire queue)  108s
RUN2 EXIT=0  SMOKE PASS (... booking, waitlist, reminder+check-in, violation+unban, expire queue)  121s
残留核对：rooms=0 violations=0 check_in=0 B账号=vc0/未封禁
```

### 又被自己的断言打一枪

第一版断言写的是"封禁后 `violationCount >= 3`"，实测读回 0 而**封禁确实生效**（30008 也拿到了）。回去读 `ViolationService.record` 才确认业务语义是：**第 3 次违约触发封禁时把计数清零（滚动）**，而 `clearBanAndViolation` 只清 `ban_until/violation_count`、保留 `violation` 历史行。于是断言改成按真实语义：违约行数 ≥3、`ban_until` 非空、`violation_count=0`、解封后历史行仍在。

教训很直白：**冒烟要断言"代码实际做了什么"，不是"我以为该做什么"**，否则门禁只会产出假红。

### `operation_log` 保留口径落地

新增 `scripts/archive-logs.sh`：默认 180 天窗口，先 `mysql --batch` 导出 TSV.gz，**核对导出行数 == 待删行数**才执行删除，对不上就一行不删并保留归档文件。

实测（造 3 条 200/300/400 天前的行）：

```console
operation_log: total=62 older_than_180d=3
archived: operation_log-before-180d-20261101-121536.tsv.gz (224 bytes gz, 3 rows)
operation_log: 62 -> 59 rows kept
ARCHIVE OK
```

窗口内无到期行时输出 `nothing outside the window (no-op)`；`DRY_RUN=1` 只打印前几行不写不删。中文 `detail` 在归档文件里完好。演练用的 3 行与归档文件均已清除。

### 一个必须说清的限制

这台机器**只有一块物理盘**（NVMe 512G，C:/D: 是同盘两个分区）。`D:/_backups` 与 MySQL 数据卷在同一块盘上，所以当前备份**不是异地备份**：盘坏了两者一起消失。真要防灾需要把副本挪到别的介质/主机，这不属于我在代码里能替你解决的事，已写进 README 与需求文档附录 C 的第一条。计划任务也未擅自建（属于你机器上的定时变更）。

## 6. 同轮再补：验收分档与备份离盘复制

### 分档实测

| 档 | 命令 | 内容 | 实测 |
| --- | --- | --- | --- |
| fast 冒烟 | `SMOKE_FAST=1 bash scripts/smoke-container.sh` | 去掉"等调度器"的时间断言，状态断言全留 | 82s、83s 连跑两次 PASS |
| full 冒烟 | `bash scripts/smoke-container.sh` | 含提醒扫描真实等待 | ~139s |
| 夜间档 | `SMOKE_WAIT_EXPIRE=1 bash scripts/smoke-container.sh` | **真实超时取消**：管理端动态规则把 `checkinAfterMinutes` 临时降到 1 分钟，等调度器真的跑，随后复原 | 278s PASS，超时在等待 110s 后发生；违约记账、余量释放、规则复原到 15 |
| fast 整跑 | `bash scripts/verify-release.sh --fast` | 全部状态断言 + 跳过备份演练 | **PASS 285s**（静态 6 / 单测 41 / 集成+门禁 143 / 构建 7 / 部署 6 / 端口 1 / 冒烟 80 / 备份 SKIP） |
| full 整跑 | `bash scripts/verify-release.sh` | 上面全部 + 备份演练 | PASS 390s |

说明：原本承诺 fast 档能压到 3~4 分钟，实测 285s（4.8 分钟），多出来的是集成测试本身（143s）。没有靠删断言去凑那个数字；再往下压需要拆分集成用例，属于另一件事。

夜间档的一个关键设计：**规则复原放在失败路径里**。第一次跑就在"选时段"这步失败，日志确认 `checkinAfterMinutes` 已被还原成 15，`GET /api/admin/config` 复核一致——否则会留下一个"签到窗口只有 1 分钟"的演示环境。

### 备份离盘复制

`BACKUP_COPY_TO=<目标>`：拷到 `<目标>/seatflow/<同名>.sql.gz`，比对 sha256，并在**目标处**再跑一次 `gunzip -t`（只比校验和挡不住一个半挂载/时好时坏的共享盘）。实测：

- 未设变量：明确告警 `treat this as a snapshot, not a backup`，退出码仍是 0（本机备份成功，只是没离盘）。
- 设成可写目录：`off-disk copy: ... (sha256 verified, gzip readable at target)`。
- 设成不可写目录（`C:/Windows/...`）：`FAIL: cannot write to BACKUP_COPY_TO=...`，**真实退出码 1**。（这里差点自欺：`... | tail -3; echo $?` 读的是 `tail` 的状态，显示 0；改成不带管道重测才看到 1。）
- 校验和不一致的守卫单独验证过：两个文件哈希不同即判不一致，逻辑与脚本内一致。

计划任务安装器 `scripts/install-backup-task.ps1` 只提供、**未在你的机器上运行**：它改 Task Scheduler，属于系统状态。已做 PowerShell 解析校验（`Parser::ParseFile` 无错误）与 ASCII 检查（含中文的默认路径会导致 PS 5.1 按 GBK 误读，所以仓库路径改为运行时从 `$PSScriptRoot` 推导）。注册动作本身未经执行验证，第一次运行请看着它输出 `registered:`。

### 这一轮又抓到自己的两个错

1. `waited: unbound variable`：加 fast 分支后，公共路径里仍引用只在等待分支赋值的 `waited`，`set -u` 直接炸——fast 档第一次跑就红了。
2. 夜间档选不到空闲时段：`grep -A1 '"remaining":1'` 方向写反（`slotId` 在 `remaining` 的**前**一行），改成按 `startTime` 精确匹配网格点。

两条都是"新代码没被自己的门禁放过"，属于预期收益，不是意外。

## 7. 追加：演示数据、重复执行与限流互相干扰（V2.2）

### `scripts/seed-demo.sh`

走 HTTP API 造数据（不直写 SQL），因此 Redis 余量键、每日/待签到计数器与真实用户操作一致。命名空间与冒烟严格分开：seed 用 `Demo*` / `demo*`，冒烟只清 `Smoke%` / `SMOKE%`。

实测：

```console
$ bash scripts/seed-demo.sh
[seed] created room 91 (DemoStudyRoom, Chinese location stored as UTF-8)
[seed] slots for 2026-11-01: created=6 skipped=0
[seed] demo0001..3 registered
[seed] rooms=1 slots=12 reservations=6 pending=6 users=6
SEED OK

$ # 看板与列表接口（页面渲染的就是这两个响应）
GET /api/admin/stats -> reservationCount=3, pendingCount=3, capacity=120
GET /api/admin/reservations -> {"studentNo":"demo0003","nickname":"演示用户 3","roomName":"DemoStudyRoom",...}
```

两个必须说清的坑：

1. **中文只能走文件**。`curl -d '{"location":"图书馆…"}'` 在这台机器上会被转成 GBK，服务端解码失败回通用 `10001`。改成 UTF-8 临时文件 + `--data-binary` 后，`HEX(location)` 校验为 `E59BBE E4B9A6 E9A686 20 33 20 E6A5BC E6BC94 E7A4BA E58CBA`（`图书馆 3 楼 演示区`）。
2. **看板按 `slot_date` 过滤**。第一版把预约造到了明天，接口 `reservationCount=0`——不是 bug，是 seed 选错了时段。改成优先订"今天且未开始"的时段，并按日期判断幂等，重跑后当天看板就有数字。幂等判定也修正过一次：学生已有同日预约时返回的是业务码 `30005 重复预约`，那是正确行为，不该记成 seed 失败。

### 集成阶段不再重复跑单测

`mvn -Pintegration verify` 原本连 surefire 一起跑，和验收第一步的 `mvn test` 重复。日志确认现在输出 `Tests are skipped.`，只剩 failsafe 的 23 个 IT。

**收益如实说**：脚本墙钟从 143s 到 137s，只有约 6 秒，不是我先前估的 40 秒——那 40 秒主要是 Maven/JVM 启动，不是重复执行本身。分组方案（P0 / P1-P2 两组 IT）在测量后被否决：5 个类合计约 10 秒，且无论哪一组先跑都要付同一次 Spring 上下文启动，收益不抵复杂度。

### 两个脚本会互相挤掉限流额度

seed 之后立刻跑冒烟，冒烟直接 `student tokens unavailable`：登录限流是 **5 次/分钟/IP**，seed 的 4 次登录 + 冒烟的 3 次共用同一 IP 预算。手动复现确认（下一分钟同一请求就 `code=0`）。修法是两边登录都加 `10005` 退避重试（最多 4 次、每次等 20 秒）：

```console
[smoke] login rate-limited for SMOKEUSERA, waiting 20s (attempt 1)
[smoke] login rate-limited for SMOKEUSERA, waiting 20s (attempt 2)
SMOKE PASS (tls gateway; mode=fast; ...)
```

### README 首屏

`bash scripts/verify-release.sh --fast` 与 `seed-demo.sh` 提到第一屏，作为提交前默认动作；完整档留给发布前。理由很直白：一条要跑 5 分钟的检查如果藏在文档中段，实际结果就是没人跑。
## 8. 再补：`latest` 单文件、三档验收与完整看板（V2.3）

### 备份多了一个人能用的入口

`seatflow-latest.sql.gz` + 同名 `.sha256`，每次备份刷新，**不参与保留裁剪**（裁剪只看 `seatflow-2*.sql.gz` 时间戳前缀）。人肉拷 U 盘只需拖一个文件，落地后一条命令自证：

```console
$ cd /d/_backups/seatflow && sha256sum -c seatflow-latest.sql.gz.sha256
seatflow-latest.sql.gz: OK
```

设了 `BACKUP_COPY_TO` 时目标目录同样刷新一份 `latest`。

### 验收三档实测

| 档 | 用途 | 实测 |
| --- | --- | --- |
| `--smoke-only` | 只改镜像/网关/Compose/nginx 配置 | **PASS 113s**（静态 6 + 构建 12 + 部署 7 + 端口 1 + 冒烟 87） |
| `--fast` | 提交前默认 | PASS 285s / 319s |
| 完整 | 发布前（含备份与恢复演练） | PASS 390s |

### 看板四张卡都能造出来了

`WITH_HISTORY=1` 造 1 条已签到 + 1 条临近取消违约；`WITH_EXPIRE=1` 再造 1 条**真实超时**（临时把签到延后分钟数降到 1，实测 190s 后调度器置为超时取消，`trap` 把规则复原到 15，已核对 `sys_config`）。整跑 271s：

```console
GET /api/admin/stats -> reservationCount=6 pending=3 checkedIn=1 cancelled=1 timeout=1 violation=2
```

### 这一轮被自己抓到的四个问题

1. **`/api/admin/config` 是 PUT**，我用 `post_json` 发 POST 拿到 405，还把响应丢进 `/dev/null` —— 于是"临时降到 1 分钟"完全没生效，等待 420 秒后判定失败。修成独立 `put_json` + `set_checkin_after`，响应里没有期望值就直接 FAIL。这是"吞返回值"这类错误的教科书案例。
2. **5 分钟网格保证不了 4 分钟窗口内有时段**：17:05:17 时下一个网格点在 17:10（283s 后），我的窗口上限 240s 差 43 秒漏掉。先改 2 分钟网格，结果撞上 `30014 时段重叠`（房内已有 5 分钟网格时段），最终回到 5 分钟网格 + 窗口放宽到 360s + 等待 540s，按最坏情况算而不是按运气算。
3. **`PURGE` 删掉 demo 账号会被注册限流反噬**：清完 20 分钟内无法重建（3 次/小时/IP 已耗尽），seed 直接全红。改为默认只清业务数据、保留账号，`PURGE_USERS=1` 才删。
4. **幂等判断与业务口径不一致**：每日限约统计当天**全部状态**的预约（取消/超时不退额度），我只数 `status=0`，于是重复下单撞上 `30006`。改成统计当天全部行，并把 `30004/30006/30007` 归类为"跳过"而不是"失败"。

另外验证过程中确认：演示库放着不管，超时那张卡也会随今天时段过窗自然长出数字（早前一次查询就是 `timeout=3`）——`WITH_EXPIRE` 的价值是**新库刚建好就能演示**，不是唯一来源。

## 9. 结论与遗留（截至 V2.3）


本轮实测合计：**AOF 重启存活、恢复演练 PASS、日志保留 62→59、冒烟六条链路可连跑、夜间档真实等到超时取消（110s）并复原规则、fast 整跑 285s / full 390s 均 PASS、演示数据 seed 幂等且看板有数**；五个脚本级缺陷（子 shell 数组、`docker exec -i` 吞 stdin、`set -u` 未绑定变量、`grep -A1` 方向写反、跨脚本登录限流互相挤掉）全部由门禁自己抓出并修掉。

遗留：

1. `verify-release.sh` 尚未接进任何 CI（Gitee Go 配置无法在这台机器上验证，不凭猜提交）。
2. **备份仍未离盘、仍未定时**：机制已就绪（`BACKUP_COPY_TO` + 校验和 + 目标处解压验证，`install-backup-task.ps1` 已过解析校验），但这台机器只有一块物理盘，且计划任务改动需要你自己运行安装器确认。
3. 验收时长已如实分档：`--fast` 285~319s ≈ 5 分钟（比我最初承诺的 3~4 分钟长，多出的主要是两次 JVM/Spring 冷启动，不靠删断言凑数）；新增的 `--smoke-only` 113s 覆盖"只改镜像/网关/配置"这一高频场景。再想压 fast 只能拆分或并行 IT，属于另一件事。
4. Redis ACL 分级用户、依赖与镜像漏洞扫描、管理员首登强制改密、服务端登出黑名单未做。
5. 300ms P95 与可观测性（Prometheus/集中日志）维持原判断：前者需换拓扑，后者上线前必备。
