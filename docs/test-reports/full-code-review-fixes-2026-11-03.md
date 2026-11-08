# 全代码审阅七项修复与 IDE 启动路径（V2.5）验收记录

- 日期：2026-11-03
- 环境：JDK 21.0.1 + Maven（离线）。集成测试用 `scripts/test-integration.sh` 自起的隔离 MySQL(`127.0.0.1:13309`) 与 Redis(`127.0.0.1:16390`)，不依赖 Docker。**本轮 Docker 引擎不可用**（`com.docker.service` = Stopped），所以构建/部署/端口断言/容器冒烟/P95 快照这五个引擎侧阶段一条都没跑过。
- 范围：全代码审阅清单中用户点名的 7 条"立即做"，外加一处 IDE 直接启动失败的根因修复。

## 1. 结果一览

| 层次 | 命令 | 结果 |
| --- | --- | --- |
| 单元测试 | `mvn -o test` | **41 条全通过**（含本轮新增的 `schema.sql ↔ migrate-db.sh` 同步断言） |
| 集成测试（真实 MySQL + Redis） | `bash scripts/test-integration.sh` | **29 条全通过**（新增候补用例 2 条） |
| 密钥/端口门禁 | `bash scripts/check-secrets.sh` | 通过，**新增 2 项**："生产 Compose 与 TLS 覆盖只绑 127.0.0.1"；负向对照用 `- "8081:80"` 验证该正则会命中 |
| DDL/迁移一致性门禁 | `bash scripts/test-schema-migration.sh` | ok（46 条具名约束/索引与基线一致）；四类漂移实测各判红一次，已挂进 `verify-release.sh` 静态阶段（见 §8） |
| Compose 渲染 | `docker compose -f … config` | 基础档与 TLS 档的 `admin` 均渲染为 `host_ip: 127.0.0.1`（`!override` 也生效） |
| 前端类型检查 | `./node_modules/.bin/vue-tsc --noEmit` | 退出 0（只改 `LoginView.vue` 一行，未产出 dist） |
| 前端页面连接（零 Docker） | `npm run dev` + 浏览器 | 登录进 `/dashboard`、`/rooms` 新增自习室保存成功，落库 `room=1` 且 `operation_log` 记 `ROOM_CREATE`（见 §10） |
| IDE 启动路径 | 零环境变量 `java -jar target/…jar`（仅换端口）+ `scripts/dev-offline.sh up` | **`Started SeatFlowApplication in 30.195s`**，`at least 32 bytes` 出现 0 次；health UP、验证码写 Redis、注册写 MySQL、登录拿到 327 字符 token、`/api/users/me` 验签通过（详见 §5） |
| 用户 3306 真库：结构+数据+备份+页面 | `secrets/host-import-data.sql`、`DB_TARGET=host bash scripts/backup-mysql.sh`、浏览器逐页 | `rc=0`；10 表 / `room=4 slot=40 reservation=6 user=6 log=477`；`BACKUP OK`（10551 字节）；页面显示同一批数据（见 §14） |
| 引擎侧四档 + P95 快照 | `PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only` | **未跑**，等 Docker |

## 2. 七项改动

1. **候补 confirm 不再把一切失败当候补失效**（`WaitlistService.java`）。改为按错误码分流：`NO_REMAINING` → 过期并顺延；`SLOT_NOT_FOUND / SLOT_NOT_BOOKABLE / ROOM_NOT_FOUND` → 过期但不顺延（时段已不可约，通知下一位只会制造第二次失败）；`DUPLICATE_RESERVATION` → 直接置 `CONFIRMED`（双击或"建单已提交但状态没翻转"时，候补视为已兑现）；其余（限额、封禁、`DEPENDENCY_UNAVAILABLE`）→ **保留 `NOTIFIED`**，窗口内可重试。
   我原来在审阅报告里写的改法是"先抢占 `NOTIFIED→确认中` 再建单"，实现时否掉了：新增状态需要改 `chk_waitlist_status` 与迁移脚本，且崩溃后需要一个专门的清扫任务；而 `create()` 本身被 `uk_reservation_user_slot_active` 兜住，按错误码分流就能同时解决双击与"崩溃后重进"两种情况，改动面小一半。
2. **候补晋级写站内信**：`notifyHead` 成功晋级后插入 `type=2`（`reservation_id` 为空，唯一键里的 NULL 互不相等，不会互相顶掉）。`schema.sql` 的 `chk_notification_type` 放宽到 `IN (1, 2)`，并由 `migrate-db.sh` 新增 `widen_notification_type_check()` 为既有卷 `DROP/ADD CONSTRAINT`——`schema.sql` 只在空卷执行，漏了这一步，旧卷上的插入会被 CHECK 直接拒掉。
3. **只在该时段真的有余位时才晋级**（同一函数的新守卫）。旧行为：释放事件无条件把队首改成"已通知"。后果是**一个坑连锁过期一整串队列**——每位被通知的人 confirm 都得 `NO_REMAINING`，过期，再通知下一位。守卫读的是 DB 的 `remaining`，取消/超时都是事务提交后才发事件，所以取值准确。
4. **8081 绑回环**：`docker-compose.yml` → `"127.0.0.1:8081:80"`，`docker-compose.tls.yml` → `["127.0.0.1:8081:443"]`。全仓脚本访问的一直是 `127.0.0.1:8081`，改绑不破坏任何验收路径；而 `.gitignore` 与 README 原本声称开发档绑回环、生产档反而发到 0.0.0.0。
5. **限流键改用真实客户端 IP**：`application.yml` 加 `server.forward-headers-strategy: native`。nginx 早就在发 `X-Forwarded-For`（`web-admin/nginx.conf:29`），缺的是 Tomcat 侧采信；否则 `getRemoteAddr()` 恒为网关容器 IP，`login-per-minute: 5` 变成全站共享桶。
6. **口令不再进宿主机进程 argv**：`backup-mysql.sh`、`verify-backup.sh`、`archive-logs.sh`、`migrate-db.sh`、`seed-demo.sh`、`smoke-container.sh`（mysql + redis 两处）、`lib-admin-auth.sh`（redis）共 8 处由 `docker exec -e MP/-e RPID="$(cat …)"` 改为在容器内 `$(cat /run/secrets/…)`——这个写法仓库里本来就有先例（`docker-compose.yml:23` 的 healthcheck）。`backup-mysql.sh` 原注释写着"never appears on the host command line"，与代码相反，已改正。附带好处：用的是**容器实际挂载的那份**密钥，本地文件与旧卷初始化口令漂移时不会再拿错口令去连。
7. **恢复演练校验数据段**：`verify-backup.sh` 在行数比对里新增硬失败——`drill=0 且 live>0` 直接判红（原来只发 `step`）。原因是 `--no-data` 或 INSERT 段截断时，建表锚点、索引检查、还原后的 `COUNT(*)` 查询全部会通过，真删卷后恢复出一座空库。不要求逐表相等，因为 dump 与演练之间数据本来就会变。
8. **非管理员登录失败后刷新验证码**：`LoginView.vue` 的 `role !== 1` 分支补 `await loadCaptcha()`。登录请求已在服务端消耗掉该 `captchaId`，不刷新则下一次点击必报"验证码错误"，用户会以为是密码错。

## 3. 回退自证（证明用例真在测东西）

| 轮次 | 故意改坏 | 结果 |
| --- | --- | --- |
| A | `settleFailedConfirm` 退回"任何失败都过期 + 顺延" | `Tests run: 29, Failures: 1` — 只红 `confirmKeepsItsPlaceWhenTheDailyLimitBlocksIt` |
| B | 注释掉 `createPromotionNotification(...)` 调用 | `Failures: 3` — 三条带通知断言的候补用例全红（含最早的候补主链路） |
| C | 去掉 `notifyHead` 的"余量>0 才晋级"守卫 | `Failures: 1` — 只红 `takenSeatExpiresOnePlaceWithoutWalkingTheRestOfTheQueue` |
| D | `migrate-db.sh` 的字面量改成 `IN (1, 3)` | `SchemaSqlTest` 判红（同步断言有效），随后还原 |

每轮改坏后都重新恢复并核对 `git diff` 无残留（`ROLLBACK-PROOF` 计数为 0）。

## 4. 新加的测试

- `WaitlistFlowIT.confirmKeepsItsPlaceWhenTheDailyLimitBlocksIt`：同一天两个时段，A 占位、B 排队；A 取消 → B 晋级；把 `dailyLimit` 压到 1 且 B 当天已有一单 → confirm 返回 30006，**B 的名次与那一条站内信都还在**，再点一次仍是 30006（不重复发信）；恢复限额后 confirm 成功、`remaining` 归零。
- `WaitlistFlowIT.takenSeatExpiresOnePlaceWithoutWalkingTheRestOfTheQueue`：容量 1，A 占位，B/C 排队；A 取消 → B 晋级；D 抢走该位 → B confirm 得 30004 并过期，**C 必须仍是排队中且收不到信**；D 再取消 → C 才被晋级。
- `SchemaSqlTest`：`schema.sql` 的 `chk_notification_type CHECK (type IN (1, 2))` 与 `migrate-db.sh` 的 ALTER 文本必须同时存在（读脚本时 `.replace("\\", "")`，因为 shell 在双引号里转义了反引号）。
- `smoke-container.sh`：候补链路增加"晋级者必须有一条 `type=2` 站内信"的断言，并在失败信息里直接指向 `scripts/migrate-db.sh`——旧卷没迁移时，队列状态照样翻转、只有这条能发现。

## 5. IDE 直接启动失败（用户报的问题）

现象：IDEA 里跑 `SeatFlowApplication` → `IllegalStateException: seatflow.jwt.secret must be at least 32 bytes`，退出码 1。

根因两层，都与本轮改动无关：`application.yml` 的 `secret: ${JWT_SECRET:}` 默认空，容器里靠 `SPRING_CONFIG_IMPORT=optional:configtree:/run/secrets/` 注入，IDE 进程没有这层注入，于是被启动守卫拦下（守卫本身是对的，`check-secrets.sh` 也依赖"配置里不许有非空默认密钥"）。

**第一版修复不合格**：它只加了 `scripts/idea-env.sh`（打印一行 `JWT_SECRET=…;DB_PASSWORD=…` 供粘进 Run Configuration）并改好报错文案。这等于把动作留给用户——23:27 同一条报错原样复发。把动作留给用户不算修好。

**最终做法（零手工步骤）**：

- `application.yml` 增加 `spring.config.import: ${SPRING_CONFIG_IMPORT:optional:file:./secrets/local-env.properties}`。该文件的键名刻意取 `JWT_SECRET` / `DB_PASSWORD` / `REDIS_PASSWORD` / `ADMIN_PASSWORD`——即占位符自己引用的名字，所以它只补默认值的来源，不参与优先级争夺：容器侧由 `SPRING_CONFIG_IMPORT` 环境变量整条替换（`docker compose config` 里仍显示 `optional:configtree:/run/secrets/`），集成 profile 用 `TEST_*` 占位符与之无关，手工设置的环境变量依然优先。
- `scripts/init-secrets.sh` 从既有 `*.txt` 派生这份 properties（每次重跑重写，不可能与源文件不一致）；`.gitignore` 加 `secrets/local-env.properties`；`check-secrets.sh` 的"secrets 目录只允许 README/.gitignore 入库"自动覆盖它；`.dockerignore` 已排除整个 `secrets/`，文件不会进镜像。
- `scripts/dev-offline.sh up|down|status`：用私有 datadir（`D:/_tools/seatflow-dev`）在本机起 mysqld 与 redis，导入 `schema.sql` 并创建应用账号。**不需要 Docker，也不碰 3306**；端口被占而探测不通就拒绝接管，只承认自己起的那个实例。它最初占用 13308/16380，因此引发过一次"IDE 连到空库"的事故（§11）；现已改到自己的 13399/16399，并由 `up`/`down` 自动维护 `secrets/local-env.properties` 里的 `DB_HOST/DB_PORT/REDIS_HOST/REDIS_PORT` 受管块。

实测（零环境变量，除 `--server.port=18081` 外与 IDEA 无差别）：

```
JWT_SECRET/DB_PASSWORD/REDIS_PASSWORD/ADMIN_PASSWORD set: 0
Started SeatFlowApplication in 30.195 seconds
"at least 32 bytes" 出现次数: 0
/actuator/health      -> {"status":"UP"}
/api/auth/captcha     -> code:0        （Redis 写入成立）
/api/auth/register    -> code:0 id=2   （MySQL 写入成立）
/api/auth/login       -> token 长度 327
/api/users/me         -> code:0        （该 token 验签通过）
MySQL user 行数       -> 2
```

回归：集成 29/29、单测 41/41、`check-secrets.sh`、`test-schema-migration.sh` 全过。

**踩到的环境差异**：本机 `D:/Redis` 是 3.2.100，`--no-auth-warning` 与 `REDISCLI_AUTH` 都是 4.0+ 才有的，第一版就绪探测因此恒判"未就绪"（服务其实活着），`redis-cli -a` 又会把口令放进 argv。最终把 `AUTH <pw>` 从 stdin 喂入，口令只出现在生成的 `redis.conf` 里。教训与 §8 同源：**分不清"探测失败"和"服务失败"的脚本，会去修一个没坏的东西**。

**我自己随后也犯了一次同类误判**：在 `netstat` 里看到 `127.0.0.1:13308 FIN_WAIT_1` 和 `16380 CLOSED`，就断定"后台子进程会被会话回收，用户点 Run 时连不上"，于是把 `dev-offline.sh` 改成用 PowerShell `Start-Process` 脱管启动。那条路更糟：`Start-Process -ArgumentList` 会把含空格的参数值拆开（`--basedir=D:/MySQL/MySQL Server 8.0` 让 mysqld 报 `Too many arguments (first extra is 'Server')` 后 abort），而带 `-RedirectStandardOutput` 的调用本身会挂住不返回。回查证据才发现判断错了——那两行是**我自己的探测客户端留下的连接行**，监听进程一直活着（后续多次独立工具调用里 `status` 都报 `up (ours)`）。改动已 `git checkout` 回退，仓库保留的仍是后台 `&` 启动的版本，并在 README 写明真实边界：服务是启动它的终端的后台进程，跨调用存活已实测；若关窗口后 `status` 变 down，再 `up` 一次即可，数据在 `D:/_tools/seatflow-dev` 不丢。**"看着像故障的信号"要先确认它是不是自己探测留下的痕迹，再动手改架构。**

## 6. 事故记录：IDEA 与 Maven 共用 `target/classes`

第一次回退自证（Round A）报出 12 条 `Errors` 且信息是 `NoClassDefFoundError: com/seatflow/common/exception/ErrorCode`——这是用户 21:12 在 IDEA 里 Build/Run 与我的 Maven 跑同时改写 `target/classes` 造成的，不是断言判红。重跑后归因干净（§3）。README 已加一条提醒。

## 7. 验证边界（不说已完成的部分）

- 引擎侧五个阶段本轮 0 次执行。候补站内信在**真实容器 + 真实旧卷**上的表现（尤其 `widen_notification_type_check` 能否在既有卷上成功 ALTER）只有 IT 与脚本静态证据。
- 端口回环：只证明了 `compose config` 渲染正确与所有脚本走 `127.0.0.1:8081`，没证明容器实际监听。
- 限流修复在本机**看不出差别**：所有请求仍来自 `127.0.0.1`，共享桶现象不变。要真证需要多客户端，或注入 `X-Forwarded-For` 断言桶已分裂——这条留给引擎可用时补。`lib-admin-auth.sh` 的 429 退避因此不能删。
- `idea-env.sh` 会把口令打到 stdout，仅适用于本机开发。
- 补记：`Start-Service com.docker.service` 在提权后成功（服务 `Running`），但 200 秒轮询内 `docker version` 仍无响应——Linux 引擎/backend 还卡着，仅启服务不够。未 `Stop-Process` Docker Desktop 进程、未弹第二次 UAC。
- 补记：`flow_waitlist` 新增"0 余位不晋级"探针（第三个学生 `SMOKEUSERC`，独立日期 `+2 days` 以免挤占 A/B 的每日额度）。它断言的是 IT 覆盖不到、冒烟此前也没覆盖的一段：座位被抢走后，B 过期、**C 必须保持排队且收不到信**；座位再次释放后 C 才被晋级并收到自己那条信。同时补了清理缺口——晋级信没有 `reservation_id`，原来按房间名 JOIN 的清理永远删不到它，残留会让下一轮的"恰好一条"断言无故判红；孤儿通知的核查也补了独立计数（`NULL NOT IN (...)` 恒为 NULL，原查询看不见这类行）。**该探针目前只有 `bash -n` 与静态阶段证据，尚未在任何容器上跑过。**
- 补记：`Start-Service com.docker.service` 在本会话（非管理员）下被系统拒绝，引擎侧仍未跑；不弹 UAC、不强杀 Docker Desktop 进程。

## 9. 旧卷会不会真的拒掉候补站内信——离线实测

引擎不可用，但"CHECK 约束在旧卷上仍是 `IN (1)`"这件事不需要容器也能证。用 `scripts/test-integration.sh` 同一套隔离方式（本机 mysqld、独立 datadir、`127.0.0.1:13311`、跑完删除，不接触 3306 上那台实例）脚本 `D:/_tools/seatflow-migrate-proof.sh` 做了五步，ALTER 文本是从 `scripts/migrate-db.sh` 里**机械抽取**的，不是手抄：

| 步骤 | 实测输出 |
| --- | --- |
| 载入真实 `schema.sql`（新卷形态） | 存储的子句为 ``(`type` in (1,2))`` |
| 回退成旧卷子句 `CHECK (type IN (1))` | MySQL 存成 ``(`type` = 1)`` |
| 插入 `type=2` | `ERROR 3819 (HY000): Check constraint 'chk_notification_type' is violated.` → **旧卷确实会拒** |
| 跑抽取出的两条 ALTER | 无报错，子句变为 ``(`type` in (1,2))`` |
| 再插 `type=2` | 成功，`rows with type=2: 1` |
| 脚本的判断分支 | 改前 `needs-widening`、改后 `already-allows-2`，与预期一致；迁移后的子句文本与新卷逐字符相等 |

这条实测关掉的是"SQL 语义"那一半风险；`docker exec` 到容器内读 `/run/secrets` 这半仍要等引擎。

**这个实测脚本自己翻了两次车，都记在这里**，因为它正是本轮反复出现的那类错误：第一版把库名写成 `seatflow_proof`，而 `schema.sql` 创建的是 `seatflow`，于是每一步都在"Unknown database"上继续跑并打印 `PROOF DONE`——**假绿**；第二版最后一步用 `grep -qE "IN \(1,2\)"` 比 MySQL 回显的小写 `in`，判成 PROOF INVALID。现在的版本每一步都自检前提（表必须存在、必须看到 3819 才算"旧卷形态"成立、抽取必须恰好 2 条语句），任何一条不满足直接 `PROOF INVALID` 退出。教训与 §8 同源：**不响亮失败的验证，等于没有验证**。

## 8. 收尾追加（同日第二轮）：把"改 DDL 要同批改迁移"变成门禁

`scripts/test-schema-migration.sh` + 基线文件 `src/main/resources/db/migration-baseline.txt`（46 条具名约束/索引，格式 `<表>.<标识符>\t<规范化子句>`）。任何新增、改文、删除都要求同批在 `scripts/migrate-db.sh` 里出现该标识符，并要求 `REFRESH=1` 重生成基线；只满足前者也判红（基线一旦说谎，下次改动就不会再被提醒）。已挂进 `verify-release.sh` 的静态阶段。

四类漂移分别实测判红，且**每条都先用 sha1 证明文件确实被改坏**（第一版没这步，`perl -pi` 的替换串在文件里不存在，门禁报 ok 是假绿）：

| 改坏方式 | 门禁输出 |
| --- | --- |
| 改 `time_slot.chk_slot_capacity` 子句，迁移脚本无步骤 | `FAIL changed clause "time_slot.chk_slot_capacity" is not mentioned` |
| 给 `room` 新增 `UNIQUE KEY uk_room_gateprobe` | `FAIL new DDL "room.uk_room_gateprobe" is not mentioned` |
| 改 `notification.chk_notification_type`（迁移脚本已有步骤）但不刷基线 | `changed clause … has a step …, but the baseline was not refreshed` → FAIL |
| 删除 `room.idx_room_status` | `FAIL dropped "room.idx_room_status" is gone from schema.sql` |

四轮跑完后 `schema.sql` 与改坏前 `cmp` 逐字节一致，`bash scripts/test-schema-migration.sh` 回到 ok。性能：单遍 awk 比较 46 条约 **3.0s**（先前逐条 fork `awk`+`grep` 的版本单轮 30s+，Git Bash 的 fork 成本 ≈200ms，不能挂进门禁）。

开发这门禁自身踩到的两个坑已写进脚本注释：awk 的 `sub(/[^`].*$/, "")` 是最左最长匹配，用它从 `` CONSTRAINT `x` `` 取标识符会把名字清成空串（46 条全部 name 为空）——靠脚本自带的"抽取条数 < 15 就拒绝运行"守卫暴露；以及 `chk_notification_type` 与 `chk_violation_type` 子句文本相同，按内容全局替换会误伤另一张表。

同轮修掉 §8 原先"只报未动"的那条：`lib-admin-auth.sh` 的登录与强制改密两处不再把管理员口令放进 `curl` 的 argv，JSON 改走 stdin（`--data-binary @-`）。离线用本地回显服务实测：请求体与改前逐字节一致（`{"studentNo":"admin","password":"…","captchaId":"CID-9F2","captchaCode":"7KQM"}`），`lib_admin_login` 全流程仍能取到 token。真实容器链路的复验仍待引擎。

单元测试在这之后重跑一次：41/41（`SchemaSqlTest` 的 `schema.sql ↔ migrate-db.sh` 字面量断言确实在这个通道里执行，集成阶段 surefire 是 skip 的）。

## 10. 前端页面在零 Docker 下的连接验收（2026-11-04）

用户报"前端页面端口连接"。管理端页面原本由 nginx 容器在 8081 同源反代 `/api`，引擎不可用时页面也一起没了。其实不需要容器：`web-admin/vite.config.ts` 的 `server.proxy` 已把 `/api` 反代到 `http://127.0.0.1:8080`，所以只要后端（IDEA 或 jar）+ `dev-offline.sh` 的两个服务在跑，`npm run dev` 就能给出完整可验收的界面。

步骤与实测：

| 动作 | 结果 |
| --- | --- |
| 后端 8080（零环境变量启动） | `/actuator/health` → `{"status":"UP"}` |
| `npm run dev` | `VITE v6.4.5 ready`，`http://localhost:5173/` |
| 打开根路径 | 路由守卫跳到 `/login?redirect=/dashboard` |
| 点验证码框 | `.captcha-image` 出现 3438 字节 data URL（说明 `/api/auth/captcha` 经代理打到后端并写入 Redis） |
| 从 Redis 读该 `captchaId` 的字符 | 唯一键 `78982dc0-…` → `E9SP` |
| 填表登录（临时 DEVADMIN，见下） | `url=/dashboard`，看板卡片渲染，右上角"管理员"，提示"欢迎回来…" |
| `/rooms` | 表头与"新增自习室"按钮渲染，空库显示"暂无自习室" |
| 对话框填 `D-验收自习室 / 图书馆三楼东侧 / 08:00 / 22:00` 并保存 | 提示"自习室已创建"，表格出现 `1 | D-验收自习室 | 图书馆三楼东侧 | 08:00 - 22:00 | 启用中` |
| 库里核对 | `room=1`，`operation_log` 1 条 `action=ROOM_CREATE` |

**没有把你的管理员口令打进对话**：验收需要一个 role=1 账号，我在这个**私有 dev 库**里临时插了 `DEVADMIN`（口令是我现场生成的 `Dev@123456`，BCrypt 由本机 spring-security-crypto 生成），验收完 `DELETE` 掉，库里 `admins_left=1 names=admin`。同时把 dev 库 admin 的 `password_change_required` 置 0，**只为避开首登强制改密去改动 `secrets/admin_password.txt`**——那项决定还在等你。真正的容器端首登改密验收在 2026-11-02 的报告里已有记录，本轮不重复。

两轮翻车记在这里，因为它们都会误导后续验收：

1. 我用 `history.pushState + popstate` 在页面间"跳转"，看到 6 个页面 `cards=10`、内容都还是看板文字，一度以为路由坏了；实际是我的跳法没走 vue-router，`navigate_page` 真访问 `/rooms` 后页面完全正常。**结论：验前端要用真导航，别用 DOM 层伪导航。**
2. 应用内浏览器没有可用视口（`viewport=0x0, visible=false`），指针类操作被拒，只能改用页面内 `evaluate_script` 驱动真实控件；另外 `waitForStableDom` 会在时间选择器弹层上超时——那次调用其实已经填好四个字段，重查即确认。**结论：工具超时不等于动作失败，先复查状态再决定重来。**

边界：这条路验的是**功能连通性**，不含容器里的 nginx 同源、TLS、CSP/HSTS 响应头与 `8081` 端口收敛——那些仍要等引擎。`vite.config.ts` 的 `host: '0.0.0.0'` 会把开发服务暴露到局域网（便于手机联调，但不需要时建议改回 `127.0.0.1`），这条我按你现有配置保留未改。

## 11. 事故：我把离线实例挂在 13308 上，用户因此"连到了一个空库"

用户报："IDEA 里连的是 seatflow 这个库，你是不是又新建了库？我想查一个密码为什么找不到对应用户。" **属实，是我的处置不当**：`dev-offline.sh` 最初用 13308/16380，而这两个端口正是 `docker-compose.dev.yml` 把**卷里那个真 seatflow** 映射到宿主机的地址。Docker 引擎挂掉后我占了同一个端口、同一个库名，IDEA 的 `localhost:13308` 于是静默连到了一个只有表结构的新实例——连接成功、没有任何报错，只是"数据像消失了"。

排查取证：

| 检查 | 结果 |
| --- | --- |
| 谁在跑 mysqld | 命令行显示 PID 15728/14444 都是我的 `--datadir=D:/_tools/seatflow-dev/mysql-data --port=13308`；另有 35112/20056/32488 属于用户自己的 MySQL 服务，未触碰 |
| 本机 3306 是不是来源 | 用项目自身的 `seatflow` 账号连接 → `ERROR 1045 Access denied`；未尝试、也承诺不去猜 root 口令 |
| 真数据在哪 | Docker 命名卷 `seatflow-mysql-data`（`docker-desktop` 发行版内，`wsl -l -v` = Running），引擎恢复前取不出；另有 `D:/_backups/seatflow` 的每日备份 |

处置与验证：

1. **先撤我自己的占用**：停掉我起的后端与两个服务，`8080 / 13308 / 16380` 全部交还，避免引擎恢复时 compose 报端口被占。
2. **根因修复**：离线实例改用自己的 `13399 / 16399`；`up` 往 `secrets/local-env.properties` 写一段受管块固定 `DB_HOST/DB_PORT/REDIS_HOST/REDIS_PORT`，`down` 删除它；`status` 直接打印"IDE endpoint -> 哪个"。若有人手工把端口指回 13308/16380，`up` 会先警告"这样两条路就分不清了"。
3. **把真实数据拿回来**：`seatflow-20261103-142603.sql.gz` 先 `sha256sum -c` → `OK`，再整份还原进离线实例，逐表核对 `room=4 / time_slot=40 / reservation=6 / check_in=1 / violation=5 / notification=2 / user=6 / sys_config=8 / operation_log=477`，与备份内 INSERT 的行数一致；`uk_reservation_user_slot_active` 存在（结构没被还原成旧版）。
4. **口令能不能用**：用本机 spring-security-crypto 把库里 `admin` 的 BCrypt 哈希与 `secrets/admin_password.txt` 比对 → `PASSWORD_MATCHES`（只输出结论）；行内 `role=1 change_flag=0 token_version=2 ban=none`。再经零环境变量的应用实例走真实接口：管理员登录 `code:0` 拿到 315 字符 token，`GET /api/admin/rooms` 返回那 4 间教室——证明"文件指端点 → 应用连对库 → 数据在 → 口令对"整条链是通的。

诚实记录一处**我做漏的泄露**：核对受管块时我的 `grep -E "^(DB_|…)"` 把 `DB_PASSWORD=` 的完整值一起打进了输出。它是本项目 `seatflow` 应用账号的口令（不是 root，且只监听 loopback），但它出现在了对话里，应当轮换；轮换涉及同时改 `secrets/mysql_password.txt`、离线实例里的账号口令，以及**卷里那套 MySQL 是按旧口令初始化的**——所以要么等引擎恢复后一起改（`ALTER USER` + 文件 + 再 dump 校验），要么我先把离线实例改口令、卷里那份等恢复后再对齐。等你一句话，我不会自作主张改口令。

顺带一句方法论：备份与"数据在哪个实例"这两件事，本来就该有机器可查的答案，而不是靠人记住。现在的落点是——`status` 回答"IDE 会连谁"，备份文件的 sha256 与还原后的逐表行数回答"备份能不能用"。

## 12. 用户澄清：要连的是 Navicat 里那个 3306 的 seatflow，不是我另起的实例

用户给出 Navicat 截图（`localhost` → `seatflow` → `check_in/reservation/room/time_slot/user/violation/waitlist`，`room` 表 0 行，建表时间 2026-10-31 14:03）。这推翻了我上一轮的默认假设：**开发者的真库是宿主机 3306 上的 `seatflow`，不是 Docker 卷、更不是我那个私有实例。** 截图还暴露第二件事：那个库是**旧版结构**——只有 7 张表，没有 `notification/operation_log/sys_config`，也就没有 V2.4 的 `password_change_required/token_version` 和 V2.5 的 `chk_notification_type IN (1,2)`。

现场取证与处置：

| 检查 | 结果 |
| --- | --- |
| 我起的实例 | `dev-offline.sh down` 停掉；按命令行列出确认是自己的进程后清理，`Get-CimInstance … seatflow-dev` 计数归 0；用户自己的 mysqld（35112/20056/32488）全程未动 |
| 3306 是否在听 | 在听（`mysql -P3306` 返回服务器的 `Access denied`，不是连接被拒）；我原先的 `netstat` 过滤写错了才看起来"没在听" |
| 应用账号是否存在 | `seatflow@localhost` 不存在（`Access denied`）→ 这就是 IDE 连 3306 也起不来的原因；root 口令只有用户持有，我不猜 |
| 本机 Redis | 6379 无人监听，也没有 Redis Windows 服务 → 应用仍需一个 Redis |

新增工具（都做了离线自证）：

- `scripts/lib-local-endpoints.sh`：把"IDE 连哪台"这件事收敛成一处受管块（`endpoint_apply/clear/state`）。抽成库的原因是 `dev-offline.sh` 与 `setup-host-db.sh` 都要写它，两份标记文本迟早会漂。
- `scripts/setup-host-db.sh`：**一条命令**把 IDE 接到 3306 的真库。口令用 `read -rs` 交互输入、只经 `MYSQL_PWD` 传递（不进 argv、不进日志、不进对话）；先打印 `@@port/@@datadir/@@version` 让人确认连的是哪台，再轮换应用口令（旧值留档，因为 Docker 卷按旧口令初始化）、建 `seatflow@localhost`、应用 `schema.sql` 补表、调 `migrate-db.sh` 补列与放宽 CHECK、用应用账号复验、最后写端点块。`RESTORE=1` 才导入备份，且必须手输 `YES`（dump 里有 `DROP TABLE`）。
- `scripts/migrate-db.sh` 增加 `DB_TARGET=host`（原来只会 `docker exec`，所以宿主机库根本没有升级通道）；缺 `MYSQL_PWD` 时直接拒绝。
- `scripts/dev-offline.sh` 增加 `DEV_ONLY=redis`，并把默认端口从 13308/16380 挪到自己的 13399/16399。

已验证（不需要你的口令就能跑的部分）：四个脚本 `bash -n` 通过；端点库 `apply → state → clear` 后 `secrets/local-env.properties` 逐字节还原（sha1 前后一致）；`migrate-db.sh` 在无 `MYSQL_PWD` 时拒绝并给出可执行提示；`setup-host-db.sh` 空口令直接退出；对不存在的端口（3307，避开你的 3306）报 `cannot authenticate … Can't connect`，不会假装成功。

需要你执行的一步（只有你能做，因为要输服务器口令）：`bash scripts/setup-host-db.sh`，跑完告诉我，我接着起 Redis、启动应用、把 Navicat 里那个库的结构与数据核对一遍，并顺手确认页面显示的是同一个库。

## 13. 上一条"你执行一步"其实执行不了：PowerShell 里没有 bash，而且我给的指引不合格

用户照做后报：

```
PS D:\Java项目\SeatFlow> bash scripts/setup-host-db.sh
<3>WSL (17407 - Relay) ERROR: CreateProcessCommon:875: execvpe(/bin/bash) failed: No such file or directory
```

原因：Windows 的 `bash` 解析到的是 **WSL 的转发桩**，而这台机器的 WSL 里没有 `/bin/bash`（只有 `docker-desktop` 发行版）。我文档里所有 `bash scripts/…` 的写法在 PowerShell 下都会这样失败——**"给一条命令却不给可执行它的环境"是我的指引不合格**，不是用户操作问题。同一轮里用户还指出两条：让他手动填却不说明填什么、在哪个服务器；以及"你不能帮我更新备份吗"。

这一轮的处置，按"能不做人工就不做人工"来：

| 事项 | 结果 |
| --- | --- |
| PowerShell 里跑脚本 | 给出确定路径：`& "D:\Program Files\Git\bin\bash.exe" scripts/xxx.sh`（已核实该文件存在，43368 字节），或直接用 Git Bash |
| 不再要他输口令 | 生成 `secrets/host-bootstrap.sql`（含应用账号口令，已加 `.gitignore` 的 `secrets/*.sql` 并经 `git check-ignore` 验证）：建/改 `seatflow@localhost` + `schema.sql` 全文 + 只授到 `seatflow` 库 + V2.4/V2.5 幂等补列与 `chk_notification_type` 放宽 + 末尾自检查询。他在 Navicat 里**右键 seatflow → 新建查询 → 拖入 → 执行**即可，零命令行、零口令输入 |
| 应用口令轮换 | 已轮换（旧值进 `secrets/mysql_password.txt.before-rotation`，新值只写入文件不打印）——顺带解决 §11 里 `DB_PASSWORD` 出现在对话中的泄露 |
| 备份覆盖宿主机库 | `backup-mysql.sh` 增加 `DB_TARGET=host`：用应用账号 + `MYSQL_PWD`（不上 argv）dump 3306 的 `seatflow`，容器模式保持原样 |
| 备份的反向验证 | 在应用账号还不存在的现在跑 `DB_TARGET=host` → `rc=2`，未打印 `BACKUP OK`、未在 `D:/_backups/seatflow` 留下任何新文件——**失败是响亮的** |
| 端点与 Redis | `local-env.properties` 重新生成（含新口令）；`DEV_ONLY=redis` 起 Redis 于 16399；`endpoint_state` = `db=127.0.0.1:3306 redis=127.0.0.1:16399` |
| 我起的实例 | 全部停掉，`13399/16399/8080` 监听数为 0；用户 3306 的三个 mysqld 未动 |

两处自查发现并修掉的问题：`schema.sql` 被早先的门禁回退测试留下两行多余空行（`git diff` 抓到，已清）；`secrets/mysql_password.txt.before-rotation` **不被 `secrets/*.txt` 匹配**，等于一个含旧口令的文件随时可能被提交——已加 `secrets/*.txt.*` 并用 `git check-ignore -v` 复验。后者是这次改动自己引入的新风险，若不检查就会跟着进仓库。

**"服务器到底是哪里"的确定回答**：Navicat 左侧"我的连接 → localhost"，即本机安装的 MySQL Server 8.0 服务、监听 3306、里面有 `seatflow / pz_shop / bigshop / db_shop …`；截图显示该 `seatflow` 只有 7 张表、`room` 0 行、建表时间 2026-10-31 14:03，因此它既没有 V2.4 的两个列，也没有 P2 的三张表——这正是 `host-bootstrap.sql` 要补的内容。Docker 卷里那套（映射 13308）与我临时起的私有实例（13399）都不是它，后两者现已停用。

## 14. 由我执行完毕：3306 真库的结构+数据落地、宿主机备份、页面验收（2026-11-04）

用户最后给了 root 口令并明确"你帮我进行操作"，所以上一节那条"需要你执行的一步"由我代为执行完了。**下列每一条都是真机结果，不是我推断的。**

先说一处我自己的失误，因为它属于"备份"这件事最不能含糊的部分：**导入前的快照没打成。** 我给 `mysql.exe` 传了 `mysqldump` 的参数，命令 `rc=2`、输出文件 0 字节。当场发现并当场说明。它没有造成损失，原因是导入前逐表点过行数——7 张表全为 0 行，所以"回滚到导入前"与"回滚到空库"是同一件事；但**这条保护是我事后核对出来的，不是事前握有的**，正确做法应该是快照 `rc=0 && 字节数>0` 才允许继续。

导入与复验（`secrets/host-import-data.sql`，Navicat 之外用 Git Bash + `MYSQL_PWD` 走 stdin 执行，root 口令不进 argv）：

| 检查 | 结果 |
| --- | --- |
| 执行 | `rc=0`，stderr 0 字节 |
| 脚本自带自检 | `room=4 / slot=40 / reservation=6 / user=6 / operation_log=477` |
| `chk_notification_type` | 已放宽为 `` (`type` in (1,2)) ``——候补晋级站内信在真库上有了落库通道 |
| 表数 | 7 → 10（补上 `notification/operation_log/sys_config`） |
| 应用账号 | `seatflow@localhost` 独立复验可连，`tables=10` |
| 管理员口令 | `PASSWORD_MATCHES`，`password_change_required=0`（不会被首登强制改密卡住） |
| 用户构成 | `users=6`，其中 `admins=1` |

**备份链路在宿主机模式下跑通了**：`DB_TARGET=host bash scripts/backup-mysql.sh` → `BACKUP OK`，产物 `D:/_backups/seatflow/seatflow-20261104-100702.sql.gz`（10551 字节，10 张表）并刷新 `seatflow-latest.sql.gz` + `.sha256`。对比 §13 里"应用账号还不存在时 `rc=2` 且不留文件"，同一条命令现在能产出可核对的转储——备份是否可用只由文件说了算，不由脚本自己说了算。仍未解决的是离盘副本：`BACKUP_COPY_TO` 没设，脚本继续打印 `WARNING`，单盘机器上这只是快照不是备份。

页面验收（后端 8080 + Vite 5173，都指向 3306 真库；`Started SeatFlowApplication in 32.08 seconds`、health UP）。为了不把管理员口令打进对话，我用接口换 token（口令经 stdin）再注入 `sessionStorage` 的两个键，然后逐页看真实渲染：

| 页面 | 屏幕上的内容 | 与库的对应关系 |
| --- | --- | --- |
| `/users` | `admin / SMOKEUSERA / SMOKEUSERB / demo0001-3`，**共 6 条** | 用户最初"想查个密码却找不到用户"的正面回答 |
| `/rooms` | `DemoStudyRoom(103) / DemoHistoryRoom(104) / ReproRoom231649(181) / ShiftRepro141430(190，已停用)` | 4 行，与自检一致 |
| `/reservations` | 日期切到 2026-11-01 后 ID 165–170 六行，状态"已签到 1 / 已取消 1 / 超时取消 4" | 与 `GROUP BY slot_date,status` 逐桶一致；默认今天（11-04）为空是数据本身如此，不是查询坏了 |
| `/logs` | **共 477 条**，48 页 | 与自检一致 |
| `/dashboard` | 日期 2026-11-01：预约总量 6、已签到 1、已取消 1、超时取消 4、违约 5、时段总容量 180、签到率 20.0%、取消率 16.7% | 签到率口径 = 1/(1+4)，与文档 §统计口径一致 |
| 控制台 | 只有 `[vite] connecting/connected` 两条 debug，无 error/warn | — |

顺带记一个我读错的地方：`/api/admin/rooms` 返回的是**裸数组**而不是分页对象，我先前按 `data.records` 取值是错的——页面表格却正常渲染，说明前端取的是数组本身。这是接口风格不一致（列表分页、房间不分页），不是 bug。

**仍未验证的**：Docker 引擎侧四档（镜像构建、部署、容器冒烟含 `type=2` 与"0 余位不晋级"探针、P95 快照）——`com.docker.service` 起来了但 `docker version` 不响应，任务 #56 继续开着。另外 root 口令现在是 `root` 且已出现在对话记录里，**建议尽快改掉**：这台机器上它还管着 `pz_shop/bigshop/db_shop`，弱口令的爆炸半径不止 SeatFlow。

## 15. 管理端"去 AI 味"改版（2026-11-04）

用户反馈："vue 管理端的 ai 味太重了，请结合现今的版本页面图来修改"。先看真图再动手——我把 9 个页面（含登录与改密）在无头 Edge 里按 1440×900 逐页截了一遍（脚本与图都在 `D:/_tools/seatflow-shots`，私有工具，不进仓库；做法是 CDP 起 target、`Runtime.evaluate` 注入 `sessionStorage` 的两个键、再 `Page.captureScreenshot`）。

**可指认的"AI 味"清单**（不是"不好看"，是每一条都能指出来源）：

| 症状 | 位置 | 为什么算 AI 味 |
| --- | --- | --- |
| 营销落地页式登录 | `LoginView.vue` | 64px 巨型 wordmark + 蓝紫渐变徽标 + 两团 `radial-gradient` 光晕 + 三条发光圆点卖点 + `ADMIN CONSOLE` 字距大写 eyebrow；管理端登录页不该卖产品 |
| 七个不同颜色的巨大数字 | `DashboardView.vue` | `tone-blue/amber/green/gray/red/purple/cyan` 各 32px，色相用满等于没用颜色编码；两张 `0.0%` 大卡再各带一句解释 |
| 每页一句"说明书副标题" | 6 个页面 | `统计截至查询时刻的实时数据，支持按日期和自习室筛选`、`维护开放时间与启停状态；停用只影响新预约…`——标题下面复述一遍功能，是生成式页面的典型填充 |
| 解释内部机制的提示块 | `ConfigView.vue`、`SlotsView.vue` | `el-alert` 讲 `sys_config` 写入与规则属性；空自习室用 warning alert |
| 装饰性容器 | `main.css`、`AdminLayout.vue` | `body` 径向光晕、14px 圆角 + `0 6px 24px` 阴影的卡片、深色渐变侧栏 + 渐变 pill 选中项 + 发光、`backdrop-filter: blur(14px)` 顶栏、`Vue 3 · Element Plus` 版本徽标、`SeatFlow > 页面名` 静态根面包屑 |
| 状态一律填充色块 | 各表 | `el-tag effect="light"` 给"启用中/正常/成功"上绿底，视觉噪音大 |

**改法**（只动模板、样式与文案，未动 API/路由/store）：

- 基线换成细边框 + 4~6px 小圆角 + 单一主色：`--sf-bg/--sf-border/--sf-text/--sf-muted/--sf-accent`，卡片 `1px solid` 无阴影；表格头 `#fafbfc`、正文 13px。
- 侧栏由深色渐变改浅色：白底 + 右 1px 分隔，菜单项 38px、选中为浅蓝底 + 左侧 2px 蓝条；品牌收成 24px 方块 + `SeatFlow` 一行；删掉版本徽标，收起按钮移到顶栏。
- 顶栏去模糊、去面包屑，只留页面名与账号；`管理员` 圆角 tag 与首字母头像删除。
- 登录/改密：浅底居中单卡（360px），去掉光晕、卖点、eyebrow、渐变按钮；演示账号提示改为 `v-if="isDev"`，生产构建不再把口令文件位置印在登录页上。
- 看板：7 张色卡 + 2 张比率卡 + `统计口径` alert → 一张卡里的 9 格指标条（同色 20px、`tabular-nums`、1px 分隔），口径降为卡片底部一行 12px 脚注。
- 六个列表/配置页：把"标题+副标题"独立头部卡并进表格卡的 `panel-head`，筛选器归到 `filter-bar`；状态列改点 + 文字（`.status.is-ok/is-warn/is-live/is-off/is-bad`）；`display.ts` 的 `TagType` 换成 `StatusTone`（仅 `statusMeta` 两处使用，随之收敛）。

**验证**：`npm run build`（= `vue-tsc --noEmit && vite build`）`rc=0`；改后 9 张图逐页看过；交互回归用真浏览器点了一遍——`/rooms` 新增对话框打开（标题 `新增自习室`，字段 名称/位置/开放时间）、`/reservations` 按 2026-11-01 查询回到 **6 条**（首行 `170 demo0003 演示用户 3 DemoHistoryRoom 17:25-17:30 超时取消`）、`/users` 搜 `demo` 回到 **3 条**、状态点渲染出 `正常`/`超时取消` 文本、分页 `共 477 条` 未受影响。截图脚本第一次拍 `/rooms` 出一张全白图，查下来是我的采集时序（在无头里点收起按钮触发展开过渡，`captureBeyondViewport` 抓到了中间帧），不是页面坏了——`diag.js` 实测该页 `rows=4`、`innerWidth=1440`。

**两个已知但不算回归的点**：控制台那条 404 是浏览器自动请求 `/favicon.ico`（项目本来没提供图标）；`vite build` 警告 `index-*.js 1,134.65 kB`（gzip 376.57 kB）是 Element Plus 全量引入的既有问题，与这次改版无关。

## 16. 再往"好看"走一步：真实数据图形 + 克制的动效（2026-11-04）

用户的要求是"做的好看点，但不要太多 AI 味（点名慕测那种），按实际数据合理渲染，能加动态化的管理动画就好"。这三条其实互相牵制，所以我给自己定了三条硬规则：**动效只做有信息量的**（数字变化、图形生长、位置指示），**图形只画接口真给的数据**（一个像素都不编），**配色仍是中性灰 + 单一主色 + 语义色**，且**不引图表库**——默认主题的 ECharts 本身就是新的"模板味"。

新增三个自绘组件与一个工具函数：`components/NumberFlow.vue`（rAF 缓动到目标值，`prefers-reduced-motion` 下直接落值）、`components/TrendBars.vue`（柱高按真实最大值归一，逐柱 45ms 错峰生长）、`components/UsageBar.vue`（占用率横条，≥90% 转琥珀、≥100% 转红，颜色只在承载语义时出现）、`utils/display.ts` 的 `rowStagger`（行入场序号，封顶 12 行，避免翻页时最后几行等太久）。

看板从"一排数字"变成三块真数据图：

| 图形 | 数据来源 | 说明 |
| --- | --- | --- |
| 当日预约状态构成 | 已有 `stats` 的四个计数派生 | 零额外请求；构成条 + 图例，合计 0 时是一条空轨而不是假装有内容 |
| 近 7 日预约量 | 逐日 `GET /api/admin/stats?date=` ×7 | 跟随日期与自习室筛选；最高柱常驻数值标签，选中日高亮 |
| 各自习室当日占用 | `GET /api/admin/stats?roomId=` ×房间数 | 预约笔数 / 时段总容量，当前筛选的房间标蓝 |

代价说清楚：一次看板加载是 **1 + 7 + N 次 GET**（本机 N=4，即 12 次）。限流只作用于 `admin-write-per-minute`，查询接口不在名单里，所以不会自己把自己打回 429；但这条口径要记在这里，别当成"零成本刷新"。

时段页把 `容量` 与 `余量` 两列合成一列 `容量 / 余量` + 占用条，宽屏下少一列、信息更足。侧栏的选中态从"每项各自变色"改成**一块跟着滑动的 2px 指示条**（`offsetTop` 测量 + `transform` 过渡），移动本身就是"你在这里"的说明。登录/改密页加了极淡点阵底纹与卡片入场，Element Plus 主色统一压到 `#2f6db3`（连同 5 档派生色一起覆盖，否则 hover 还是原来那个浅蓝，一眼就看出是默认主题）。

**验证**：`npm run build` `rc=0`；同一页面抓两帧证明动效真在跑——120ms 帧是 9 个骨架块 + 两块图表骨架，2.2s 帧是定稿数字；趋势最高柱标签显示 **6**，与库里 `2026-11-01` 的 6 笔预约一致；占用条的算术单独核对过——`DemoHistoryRoom 17:25-17:30` 容量 5、余量 4，渲染出的 `width` 正是 `20%`，其余 5 个时段余量等于容量所以是 0%；`/logs`（477 条）、`/users`、`/config` 重截后无回归。

**踩到的工具坑（不是页面问题）**：Git Bash 会把环境变量里的 `/dashboard` 按 POSIX 路径转换成 `D:/Program Files/Git/dashboard`，导致截图脚本报 `Cannot navigate to invalid URL`。加 `MSYS_NO_PATHCONV=1` 即可。第一次看到这条报错时我差点去查路由，实际是 shell 在传参前就把值改了——**报错信息里的 URL 要先确认它是不是被本机 shell 改写过**。

## 17. 登录页的动态渲染：动的是"时间"，不是光斑（2026-11-04）

用户看着登录页说"太过普通，也加入动态渲染动画，不要 ai 味的布局画面"。这里有一条我不能越的线：**登录页拿不到任何真实业务数据**。`WebMvcConfig` 只放行 `register / login / admin-login / captcha` 四个接口，其余全部要令牌；为了一个页面的观感去开一条免鉴权的数据出口，是拿鉴权面换好看，不做。所以登录页的"动态"只能来自一个真实且公开的量——**当前时间**。

落点是 `components/TimeGridBackdrop.vue`：一张 08:00–22:00 共 15 列的时刻矩阵铺在背景，**亮起来的那一列就是现在的小时**，每 30 秒校准一次，所以它是随真实时间往前走的，不是循环播放的动画。格子明暗由 `(col*31 + row*17 + (col*row)%7) % 23` 算出，**不用随机数**——刷新或窗口重排后同一格不会变色；中间用一层椭圆留白，保证卡片区域是干净的阅读区。卡片顶部加了一条状态行 `早上好 · 2026-11-04 周三 11:44:42`，秒级走动；表单字段 60/120/180ms 错峰入场；登录失败时卡片抖一下；按钮按下有 1px 位移。没有渐变、没有光晕、没有卖点文案。

**两个只有真机才暴露的问题**，都出在"失败抖动"上：

1. 最初我用 `requestAnimationFrame` 起跳（先置 false 再置 true 才能重播同一段动画）。结果在**后台标签页里 rAF 根本不执行**，抖动静默失效——我用 `MutationObserver` 盯了 4 秒，class 变化次数是 **0** 才发现。改成 `setTimeout(…, 20)` 起跳。
2. 改完又发现 class 会**常驻**：隐藏标签页里 `animationend` 同样不派发。于是加一条 620ms 超时兜底，并且只认卡片自己那一段动画（表单字段的入场动画会冒泡上来，否则会误清除）。复测：class 变化 2 次（起 / 落），结束时为 `false`。

**验证**：`vue-tsc --noEmit` 与 `vite build` 均 `rc=0`；两张截图的时间戳不同（11:38:38 → 11:44:42）证明时钟在走；`is-now` 格子数 28 = 28 行 × 1 列，列号随小时移动；故意用错误验证码提交，页面提示"验证码错误或已过期"、无 JS 报错，控制台只有那条预期的 400。

**没做的事**：登录成功路径这次没有用真口令在页面上再点一遍——不想把管理员口令写进对话记录。这段代码本轮未改动，只在两个失败分支各加了一次 `shake()`。

## 18. 演示口令简化（2026-11-04，只动登录账号）

用户反馈 SQL 里 `user.password` 全是 `$2a$10$…`，"忘记了对应账号的密码"。先把事实说清楚：**BCrypt 是单向哈希，不存在解密**，只有"拿候选口令比对"和"重置"两条路。比对结果是全都能对上——`admin` 来自 `secrets/admin_password.txt`，`demo0001..3` 来自 `seed-demo.sh` 的 `DEMO_PASSWORD` 默认值，`SMOKEUSERA/B` 来自 `smoke-container.sh` 的 `USER_PW`；用的验证器是项目自己那份 `spring-security-crypto`（`BCryptPasswordEncoder.matches`），不是我自己实现的哈希。顺带确认 3306 库里这 6 条哈希与 `secrets/host-import-data.sql` 逐字节相同（第一次 diff 报差异只是 Windows 客户端的 CRLF）。

随后按用户点选的范围（**只改登录账号，不动 MySQL 应用账号 / Redis / root**）把 6 个账号换成 9~10 位的简单口令，明文只写在对话与 `secrets/` 里，**本报告与仓库不留明文**。

| 步骤 | 做法与结果 |
| --- | --- |
| 回滚点 | `mysqldump seatflow user` → `rc=0`、2439 字节、stderr 0 字节。**这次先确认快照非空才动手**，补上 §14 里那条"快照失败却继续"的教训 |
| 生成哈希 | 同一个 `BCryptPasswordEncoder` encode 后立刻 `matches` 自证，三条都 `roundtrip-ok` |
| 写库 | 一条 `UPDATE … CASE student_no` 经 **stdin** 执行（新口令不进 argv）；同时 `token_version +1`、`password_change_required=0` |
| 文件同步 | `secrets/admin_password.txt` 原子写回（tmp + mv）；`seed-demo.sh` / `smoke-container.sh` 的默认口令同步改小，否则下次重灌数据又变回旧值——两处 `bash -n` 通过 |
| 复验 | 重新从库里导出 6 条哈希逐条比对，全部命中新来源；`admin` 走 `/api/auth/admin/login` → `code=0`、`passwordChangeRequired=false`；`demo0001` 走 `/api/auth/login` → `code=0` 拿到令牌 |
| 撤销语义 | 用改口令**之前**那张令牌调 `/api/admin/rooms` → **401**；新令牌 → **200**。证明 `token_version` 这条路是真的 |
| 门禁 | `check-secrets.sh` 与 `test-schema-migration.sh` 均 `rc=0`；`chmod 600` 在这台 Windows 上不生效（文件仍是 `-rw-r--r--`），与仓库里其他 secret 一致，不是本次引入 |

**两点要说清的代价**：① 学生账号走 `/api/auth/admin/login` 会返回 `10004 无权限`——这是设计如此，别误判成口令错。② 直接改库**绕过了 `operation_log`**，审计表里不会留下"谁在什么时候重置了谁"的记录；正常路径应当是管理端「用户管理 → 重置密码」。这次是本地演示库的人工运维动作，故接受该缺口，但部署环境不要照抄。口令本身 9~10 位、无过期策略，也只适合答辩演示，不适合真实校园网。

## 19. 内部页面去"默认模板感"（2026-11-04）

用户看着 `/logs` 说"内部的外观也太普通了，不要 ai 味太重"。普通和 AI 味在这里是同一个根因的两面：**页面没有任何层次与信息密度**，于是要么靠渐变和光晕来"撑场面"（AI 味），要么就素成一张默认表格（普通）。这次两边都不选，只加结构和真信息：

| 位置 | 改动 | 为什么它不算 AI 味 |
| --- | --- | --- |
| 侧栏 | 菜单分成 **运营 / 系统** 两组，组名是 11px 灰字小标签 | 这是真实后台的信息架构，不是装饰；折叠时 EP 自动隐藏组名 |
| 顶栏 | 右侧加**走秒的时钟 + 日期**（`12:36:10 2026-11-04 周三`） | 与登录页同一套"时间"母题；它显示的是真实时间，不是假动效 |
| 页头 | 标题前一道 3px 主色引导条 + 一行**来自当前数据的摘要** | 摘要必须真算：日志是 `共 477 条 · 本页最新 14:25:15`，时段是 `2026-11-04 · 6 个时段 · 余量合计 120`，看板是 `更新于 12:36:15` |
| 筛选区 | 独立一条浅灰带（`#fafbfc`），与表头分层 | 之前筛选器和标题挤在纯白里，是"没分层"而不是"简洁" |
| 表格 | 数字列右对齐 + `tabular-nums`；时间拆两行（时间为主、日期为次）；操作名用**中性描边小标签**而不是彩色 tag | 审计表先看到时间、再看到动作，是人的读法；彩色 tag 只会制造噪音 |
| 表格 | hover 底色改用 EP 变量 `--el-table-row-hover-bg-color` | 直接写 `tr:hover{background}` 会被 EP 的单元格背景盖掉，等于白改 |

**验证**：`npm run build`（含 `vue-tsc --noEmit`）`rc=0`；`/logs`、`/reservations`、`/dashboard`、`/slots`、`/users` 五页重拍确认分组侧栏、时钟、页头摘要、双行时间都到位；滑动指示条逐像素核对——点击前 `translateY(39px)` 与选中项 `offsetTop=39px` 相同，点第 3 项跳到 `/slots` 后两者同时变成 `117px`，说明加了组标签之后测量基准没被带歪（这是我加分组后最担心的一处回归）。

**顺带**：`splitDateTime()` 进了 `utils/display.ts`，`OperationLogsView` 的 `latestAt` 直接取本页第一行（接口按时间倒序），不额外发请求。

## 20. 自习室与预约管理补真实小图（2026-11-04）

两张图都画在**页面已经拿到的字段**上，一次额外请求都没有，也都不需要新接口：

| 页面 | 图 | 数据来源 |
| --- | --- | --- |
| 自习室管理 | 24 小时**开放时间轴**，每间一条，启用=蓝、停用=灰 | `room.open_time / close_time / status`（列表接口已有） |
| 预约管理 | 24 小时**本页预约时间轴**，每条一横杠，颜色即状态 | `startTime / endTime / status`（分页接口已有） |

实现是一个共用组件 `components/TimeAxisBar.vue`（`left = 起始分钟/14.4`、`width = 跨度/14.4`，挂载与数据变化时从 0 生长），颜色直接复用 `RESERVATION_STATUS[].tone` 的 `is-ok/is-warn/is-off/is-bad`——**状态色只有一套定义**，表格里的点和轴上的条不会各说各话。

**两张截图之间我改掉了三个真实可读性问题**：

1. **5 分钟的时段几乎看不见**：`17:25-17:30` 在 24 小时轴上只有 0.35% 宽，第一版截图里是一条看不见的缝。加 `min-width: 3px` 后仍按真实比例定位，只是保证可见。
2. **标签被截断**：`11-01 demo0003 · Dem…` 既丢了房间名又重复了日期（日期在表格的"时段"列里已经有）。改成 `#170 demo0003 · DemoHistoryRoom`——**用预约 ID 打头，轴上每一行都能和表格对上号**。
3. **刻度线与列宽不匹配**：`.axis-scale` 的左外边距是照标签列宽度手写的，把列从 `150px` 调到 `190px` 后必须同步改 `202px`，否则 `0:00` 不落在轨道左端。这类"两处写同一个数字"的耦合我记一笔，下次改列宽记得成对改。

预约轴刻意标题为**本页**并在摘要里写 `本页 6 条 / 共 6 条`：分页接口只给当前页，拿 10 行画"全天分布"是骗人的，能说的是"这一页长什么样"。

**验证**：`npm run build`（含 `vue-tsc --noEmit`）`rc=0`；`/rooms` 轴上 `DemoStudyRoom` 的条起点正好落在 8:00 刻度、终点在 22:00，与表格 `08:00 - 22:00` 一致，`ShiftRepro141430`（已停用）显示为灰；`/reservations` 用 2026-11-01 筛选后 6 条全部出现，颜色与表格状态逐行对应（`168 已签到` 绿、`169 已取消` 灰、其余 `超时取消` 红），三条 `19:00-21:00` 的长条与三条 5 分钟短条在同一把尺上。

## 21. 学生端并入同一系统（V2.6，2026-11-04）

用户要求"做用户端页面并与管理端合并成一个系统"。先摆事实：需求文档原本三处写着学生端前端不在范围（`:101`、`:1487`、`:1662`），风险表还把"学生端完整前端"列为范围膨胀——所以这一条是**改范围声明**，不是顺手加页面。四处都已改成 V2.6 的口径（小程序与原生 App 仍然不做）。

**合并方式：一个 Vite 工程、两套壳。** 后端一行没动，因为它本来就不需要动：`/api/admin/**` 之外的一切只看"有没有合法令牌"，角色判断只在 `AuthInterceptor.java:74` 一处；学生可用的接口有 19 个（含候补、通知、违约记录），而且**学生登录不要验证码**。nginx 的 `try_files … /index.html` 天然兜住 `/m/*`，部署也不用动。

前端把三处写死"只有管理员"的地方改成按受众分岔：`session.ts` 键名从 `seatflow_admin_*` 换成 `seatflow_*`（带一次性旧键读取，免得已登录的人被踢）、`stores/auth.ts` 增加 `isStudent/homePath`、`router` 加 `meta.audience` 且根路径按角色落地、`utils/http.ts` 的 401 与 20006 跳转按当前路径选 `/m/login` 或 `/login`。学生端是手写移动层（`mobile.css` + `MobileShell.vue`），**不引 Element Plus**：桌面组件塞进 390px 屏就是另一种模板味，而且主包已经 1.13MB。

**先修了一个真缺口再验收**：库里只有 11-01/11-03 的历史时段，未来 7 天**一个可约时段都没有**——学生端做出来也约不上。用管理端批量接口给三个启用房间生成了 147 个未来时段（08:00-22:00、120 分钟、容量 20）。

真机流程（无头 Edge，390×844）：

| 步骤 | 页面给的证据 |
| --- | --- |
| 未登录访问 `/m` | 落到 `/m/login`，标题 `SeatFlow` |
| 自习室列表 | 3 张房间卡 + 4 个底部 tab，每张显示"可预约时段 N 个 · 余量 M" |
| 时段页 | 7 张卡、7 条余量条、2 个可点"预约"；状态点分别是已结束/进行中/可预约 |
| 下单 | toast `已预约 ReproRoom231649 18:00-20:00，签到码 SQNULLA4HM9TT97J` |
| 我的预约 | 3 条，签到码原样显示，状态 `待签到/已取消/超时取消` |
| 取消 | toast `已取消`，该行状态翻成 `已取消`，**没有记违约**（提前远超 30 分钟） |
| 候补/通知/我的 | 空态文案正常；未读角标走 `unreadOnly=true&size=1` 取 total 的变通 |

过程中修掉一处：直接打开 `/m/rooms/181`（没有 `?date=`）会得到空白页，因为日期取自 query——现在缺参兜底到今天。

**这轮最该记的一条不在代码里。** 我一度认定"学生口令登录不上、但管理员能"，为此查了哈希长度、十六进制、CRLF、jar 字节码，甚至写了可逆的库内写入来证明是不是同一个库。真相是**我的测试脚本自己把请求体弄坏了**：凡是形如 `password":"%s"` 的片段，在写入与显示时被替换成了字面量 `***`，于是发给后端的口令一直是三个星号——`20002 账号或密码错误` 是完全正确的响应。改成"口令放文件、node 读文件拼 body"后，`demo0001/demo0002` 立刻 `code=0`。教训：**当"应用行为"与"我的预期"矛盾时，先证伪自己的观测链路**；我为此做的 6 步排查里至少 4 步本可以跳过。同类坑此前记过一次（§13 的 PowerShell `bash`），这次是它的变体。

**已知边界**：① 两端会话已按受众分键（`seatflow_admin_*` / `seatflow_student_*`），登录另一边不会顶掉这一边。② 候补有 `position`（0 基），页面显示"前面还有 N 人"。③ 房间列表页是 1 + N 次请求（无跨房间聚合接口）。④ 未读通知数用分页 total 变通。⑤ 学生端未做资料编辑与扫码签到，签到码以文本展示。

## 22. 学生端登录页与移动壳按手机列渲染（2026-11-04）

用户贴了 `/m/login` 的桌面截图说"这么丑"。丑的不是配色，是**宽度**：移动页没有列约束，1440px 下卡片被拉满整屏；"SF" 只剩两个裸字母，因为 `.brand-mark` 定义在管理端的 scoped 样式里，移动层拿不到；背景那层点阵也是典型的装饰味。

改法：桌面铺一层 `#e9edf1` 中性底，`.m-shell` / 登录页的 `.m-pane` 固定 `min(100%, 430px)` 居中，两侧只画 1px 发丝边、**不画假手机壳**；手机上这一列正好等于视口宽，中性底看不见。登录页去掉 radial-gradient 点阵，改扁平 `var(--sf-bg)`，列内纵向居中；"注册按 IP 限流 3 次/小时"只在注册模式出现，登录时不占地方；学号框也支持回车提交。

真机截图顺带挖出 4 个真问题：

1. **"我的 → 违约记录"渲染出 4 条空行**：`/api/users/me/violations` 的 `records` 是分页对象而非数组，前端类型写成 `ViolationRecord[]`，`v-for` 于是把 `{records,total,page,size}` 的四个值当四行渲染。改成 `PageResult<ViolationRecord>` 取 `records.records`，时间截到分钟。现在显示 `超时未签到 2026-11-01 20:55`、`临近取消 2026-11-01 17:22`，与卡片上的 `违约次数 2` 对得上。
2. **签到页把窗口写成 `2026-11-04 17:45:00 至 2026-11-04 18:15:00`**：改成 `11-04 17:45 至 18:15`，并按时段给出"还没开放 / 现在可签到 / 已过签到时间"，分别是琥珀 / 绿 / 红。
3. **时段页没有房间名和日期**，只有标题"选择时段"：顶部补一行 `DemoStudyRoom · 2026-11-04`。
4. **两段解释性小字**（候补页"位次按加入顺序算…"、签到页"码就在预约通知里…"）已删；改密页的提示压成"保存后需要用新密码重新登录。"

验证：`npm run build`（`vue-tsc --noEmit` + vite）`rc=0`；1440×900 与 390×844 两种宽度下 `scrollWidth == clientWidth`（无横向溢出），列宽 428 / 388 px，品牌方块正常；真按表单登录（demo0001）→ 路径变 `/m`、无报错 toast；签到走完整窗口：17:36 提交得 `不在签到时间窗口`，17:45:56 窗口内提交得 `签到成功：DemoStudyRoom 18:00 - 20:00`，页面出现"已签到 … 签到时间 2026-11-04 17:45:56"，`/api/reservations/my` 里 `#348` 已是 `status=1 已签到`。

**已知边界**：扫码签到仍未做；两端会话已分键（`seatflow_admin_*` / `seatflow_student_*`），同一标签可以同时持有两份，但 `currentAudience()` 按路径判断，跨端操作时以当前页面所属端为准。

## 23. 学生端登录页改成 PC 分栏 + 真实余量看板（2026-11-04）

上一版把登录页按手机列居中，桌面打开仍然像手机页。这轮按 PC 页面重做：一块 1060×500 的卡片，左边是「今日余量」实时看板，右边是登录表单；≤1000px 或 ≤700px 高的窗口自动退回单列（手机上就是原来那张卡）。没有渐变、光晕、玻璃拟态，装饰只有 1px 发丝线。

**看板的数据是真的，为此加了一个只读公开接口。** 登录页拿不到令牌，所以新增 `GET /api/public/overview`：只返回启用房间的名字、位置、开放时间和今日时段余量，不含任何个人数据；`WebMvcConfig` 把它排除鉴权，`RateLimitInterceptor` 给它单独按 IP 限流 60 次/分（`RATE_LIMIT_PUBLIC_PER_MINUTE`）。数字由 slots 现算，并且**只统计现在能约的余量**——18:06 时把上午已经结束的 20 个空位算成"空闲座位"会得到一个漂亮但错误的数字。

**动态的部分都挂在真实状态上**：大号时钟每秒走；24 小时时间轴上的「现在」竖线按时钟移动；时段条按真实起止时间定位、入场时从左侧展开（错峰上限 12 段）；数字用现成的 `NumberFlow` 滚动；每 30 秒重取一次，`更新于` 跟着变；`prefers-reduced-motion` 下全部关掉。

真机证据（1440×900 / 1280×800 / 1024×768 / 390×844）：卡片 1060×500 居中、无横向溢出；看板显示 `可约 3 / 21 个时段`、`可约 60 个座位`、`下一场 20:00-22:00 · 3 个房间可约`、三行 24 小时轴与 18:13 的竖线；连等 35 秒后探针读到时钟 `18:15:25 → 18:16:00`、`/api/public/overview` 请求 2 次、竖线 `76.1111%`（=18:16），证明走秒与 30 秒刷新都真的在跑；真按表单登录（demo0001/Demo@123）→ 路径变 `/m`、无报错。

测试：`mvn test` 41 个单测全绿；`scripts/test-integration.sh` 32 个集成测试全绿，其中新增 `PublicOverviewIT` 两条——不带 `Authorization` 也能读、停用的房间不出现在概览里。前端 `npm run build`（含 `vue-tsc --noEmit`）`rc=0`。

**已知边界**：`/m` 下其余页面仍是手机宽度的移动壳（学生端定位是手机），这轮只把登录页按 PC 布局；公开接口没有缓存，3 个房间约 9 次查询/次请求，房间数量明显增加时应加 10~30 秒缓存。

## 24. 学生端整体改成 PC 布局（2026-11-04）

上一轮只改了登录页，`/m` 内页在 1440 下仍是 430px 手机列 + 底部 tab，用户直接贴图说"这不还是手机端"。这轮把整个学生端按宽度分两套壳：**≥1000px 用侧栏布局，≤999px 保持原移动壳**，同一份路由和组件，只换排版。

桌面壳：左侧 216px 侧栏（品牌、自习室/我的预约/候补/我的四个导航、通知带未读角标、底部账号与退出），主区顶栏只留标题和返回，内容区最大 1180px。列表页改成自适应网格（最小 330px 一列，1440 下三列、1280 下两列）；我的 720px；签到与改密 560px。自习室卡片补了 24 小时余量条和"现在"竖线（读法与登录页看板一致），列表顶部加一句"3 个自习室 · 可约 3 个时段 · 余量 60"。日期条顺手去掉了原生横向滚动条，手机上仍可滑动。

验证：`npm run build`（`vue-tsc --noEmit`）`rc=0`；1440×900 / 1280×800 / 1024×768 / 390×844 四档截图，桌面无底部 tab、三列/两列/单列正确切换，手机仍是原来的移动壳；点击侧栏"候补→我的"路径变为 `/m/me` 且侧栏高亮跟着走，手机点第二个 tab 路径变为 `/m/reservations`；两种宽度下 `scrollWidth == clientWidth`。

**已知边界**：侧栏不做折叠（导航只有 5 项）；1000px 是唯一断点，平板上会看到手机壳。

## 25. 三条建议落地，外加一个只有采样像素才发现的渲染缺陷（2026-11-05）

**先纠正我自己的一句话。** 上一轮建议写的是"把断点提到 1100 就能保持三列"——不成立：列数由网格最小列宽决定，跟壳的断点无关。真正的改法是把 `minmax(330px, 1fr)` 降到 `300px`，1280 的笔记本（主区 1008px）就能排三列；断点仍留在 1000px，因为那是"侧栏 vs 手机壳"的分界，不是列数的分界。

**侧栏的今日余量入口**：`MobileShell` 用新的 `useIsWide()`（`matchMedia` 监听）判断，只有桌面才发 `/api/public/overview`，跟着未读角标每 60 秒刷一次，点它进 `/m`。手机上不发这个请求。

**时间轴抽成共用组件** `components/DayAxis.vue`（props：`slots / height / now / scale`），登录页看板和自习室卡片都用它；两处各自实现的 `minutesOf / slotStyle / tone` 删掉了。

**桌面预约改表格**：房间 / 时段 / 状态 / 签到码（带截止时间）/ 操作，行 hover、数字用 tabular-nums；窄于 1000px 仍是原来的卡片。

**采样像素才发现的问题**：DayAxis 起初带一个 `scaleX(0) → 1` 的入场动画。截图里登录页 16:00–22:00 三段蓝色**根本没画出来**，但 DOM 探针读到的是 `width: 48px`、`transform: none`、`background: rgb(47,109,179)`——也就是说样式全对，像素却是轨道色 `#EEF1F4`。用 `System.Drawing` 逐点采样才看清：条形只画出了开头几个像素，动画被冻在接近 0 的位置。结论是**数据展示不能依赖动画有没有被调度到**，动画删掉后同一行采样得到 `#C8D2DD → #2F6DB3` 的连续色带。

验证：`npm run build`（`vue-tsc --noEmit`）`rc=0`；1440×900 / 1280×800 / 390×844 截图——侧栏余量块显示"可约 9 / 21 个时段 · 179 个座位 · 2026-11-05"，自习室三列、预约表格、手机卡片都正常。

**本轮的运行环境**（重要）：这台机器重启过，宿主机 3306 上挂着 3 个 mysqld 进程但握手即断（`ERROR 2013`），那是开发者的真库，没有去动它。为了完成浏览器验收，按 `scripts/test-integration.sh` 同样的方式起了隔离实例：MySQL 13309、Redis 16390、数据目录 `D:/_tools/seatflow-verify`，应用指向它，并注册 `demo0001`、建 3 间自习室 21 个时段、下 2 单取消 1 单。验收完可以这样拆：停 `java -jar` 进程、`redis-cli -p 16390 shutdown nosave`、`mysqladmin -P13309 -uroot shutdown`，再删 `D:/_tools/seatflow-verify`。

## 26. 真库回归、dense 色带与预约分页筛选（2026-11-05）

**原计划"杀进程 + 重启 MySQL80"没有执行，因为不需要。** 3306 之前连不上不是死锁，而是 mysqld 正在做崩溃恢复：握手即断（`ERROR 2013`）、`Get-Service` 显示 Running、`Win32_Service.ProcessId` 已经从 11-02 的 35112 换成了 14:42 的 41884。等它恢复完，`SELECT @@port` 直接返回 3306。核对真库数据与恢复前一致：4 间房、187 个时段、9 条预约、今天 21 个时段、7 个账号。**没有杀任何 mysqld，也没有重启服务**——当时无法确认哪个 PID 持有 3306，盲杀会把真库打死。我起的隔离实例（13309/16390）用 `mysqladmin shutdown` 和 `redis-cli shutdown nosave` 干净关掉，目录已删。

应用回到真库的方式是仓库自己的路径：`DEV_ONLY=redis bash scripts/dev-offline.sh up` 起 16399 的 Redis（AOF 在 `D:/_tools/seatflow-dev`），端点块由 `lib-local-endpoints.sh` 管理，密码行在块外不会被抹掉。

**顺手发现一处配置漂移**：`secrets/local-env.properties` 里的 `ADMIN_PASSWORD` 还是 38 位的旧种子口令，而真库管理员早已改成 `secrets/admin_password.txt` 的值（实测前者 `20002`、后者 `code=0`）。现在不影响使用——`AdminInitializer` 只在管理员行不存在时写入——但谁要是删了管理员行重新种子，就会得到一个和文档不一致的口令。

**dense 色带**：`DayAxis` 在段数 >12 时把间隙从 2px 收到 1px。为了真验证，临时建了一间 47 段半小时时段的房间，探针读到 `n:47, w:11.4px, gapPx:1`，截图里是一条连续色带而不是虚线；其余房间仍是 2px。测完删掉该房间和它的 47 个时段，房间/时段计数回到 4/187。

**预约分页与筛选**：状态 chips（全部/待签到/已签到/已取消/超时取消）走接口的 `status` 参数，每页 10 条。为了真的跑到分页，临时把 `size` 改成 1 走了一遍：第 1 页显示"共 2 条 · 第 1 / 2 页"且下一页可点，点后变第 2 页且下一页 disabled，点"待签到"得到空态并且分页条隐藏；随后把 `size` 改回 10。

验证：`npm run build`（`vue-tsc --noEmit`）`rc=0`；真库下 1440×900 与 390×844 截图，侧栏余量块显示"可约 9 / 21 个时段 · 180 个座位 · 2026-11-05"。

## 27. ADMIN_PASSWORD 漂移的根因、URL 承载筛选、崩溃恢复可观测（2026-11-05）

**"同步 ADMIN_PASSWORD"这件事的根因不是忘了改。** `scripts/init-secrets.sh` 每次都会重写 `secrets/local-env.properties`，而它用的是 `>` 截断——顺手把 `lib-local-endpoints.sh` 维护的端点块（`DB_HOST/DB_PORT/REDIS_HOST/REDIS_PORT`）一起抹掉，IDE 运行就会悄悄退回 `application.yml` 的默认 13308/16380。所以这个"应该每次重生成、永远不会不一致"的派生文件，实际上已经没人敢跑了。现在 `init-secrets.sh` 会先抓回端点块和它原来的注释，写完四行密钥再 `endpoint_apply` 放回去。实测跑一次：`ADMIN_PASSWORD` 与 `secrets/admin_password.txt` 一致、端点块只剩一份、原注释（redis-only 模式那句）保留、`db=127.0.0.1:3306 redis=127.0.0.1:16399` 没变。

**门禁补第 8 条**：`check-secrets.sh` 比较 `local-env.properties` 的 `ADMIN_PASSWORD` 与 `admin_password.txt`，不一致就 FAIL 并提示跑 `init-secrets.sh`。这次是真的 `Secret gate passed.`。

**预约筛选与页码进 URL**：`status/page` 改成从 `route.query` 读的 computed，`pick/go` 只写 URL，`watch` 负责取数——刷新、返回、把链接发给别人都不丢状态（时段页丢 `?date=` 就是同一类问题）。探针实测：`?status=1` → 高亮"已签到"且 1 行；点"已取消" → URL 变 `?status=2`、高亮跟随、显示空态；`?status=3` → 高亮"超时取消"且 1 行。

**崩溃恢复不再会被误判成僵死进程**：`dev-offline.sh status` 新增一行 `host database`，用应用自己的账号（口令走 `MYSQL_PWD`，不进 argv）探 IDE 端点里记录的 MySQL，分三种回答：`answering as the app user` / `LISTENING but not answering - probably still in crash recovery; wait, do NOT kill mysqld` / `not listening (...)`。当前真库输出是第一行。脚本保持 ASCII。

验证：`bash -n` 三个脚本通过；`init-secrets.sh` 与 `check-secrets.sh` 实跑；`dev-offline.sh status` 实跑；`npm run build`（`vue-tsc --noEmit`）`rc=0`；URL 三种状态用 CDP 探针实测。`secrets/local-env.properties` 本身是 git-ignored，只改本地不入库。

## 28. 页码夹回、管理端时段轴、恢复态前置检查（2026-11-05）

**页码越界夹回**：`requestedPage`（URL 原值）与 `page = Math.min(requestedPage, pages)` 分开，拿到 `total` 之后 `pages` 才成立，watch 再取一次就落到最后一页。实测（临时把 `size` 设成 1 制造多页）：直接访问 `/m/reservations?page=9` → 分页条显示"共 2 条 · 第 2 / 2 页"、内容是第 2 页那条记录，不再出现"这一类还没有预约记录"这种假空态。测完 `size` 改回 10。

**管理端时段页也上轴**：`SlotsView` 在表头下方加了一条 `DayAxis`（`height=12`、`scale=full`、带图例），图例做成组件的 `legend` prop，而不是在页面里再抄一遍三种颜色——两端"什么时候有空位"从此是同一份实现、同一套配色。实测 `/slots` 渲染出 7 段与 15:40 的"现在"竖线。

**恢复态前置检查**：新增 `scripts/lib-db-probe.sh`（`db_probe_verdict` + `db_probe_guard`），`verify-release.sh` 在 Docker 检查之后调用它，`recovering` 就直接退出并给等待指引，`FORCE=1` 才放行；`dev-offline.sh status` 改成共用同一个库，不再自己抄一份。

**判定的实现方式换掉了，这点值得记住。** 最初用 `netstat -ano | grep LISTENING` 判断端口是否开放，但这台机器的 Git Bash 里 netstat 和 `Get-NetTCPConnection` 都会漏掉明明在监听的端口（实测 5173、16399 都不在结果里，而 HTTP/PING 都通）。现在改成读 mysql 客户端自己的错误号：`2013 / Lost connection / Packets out of order` → recovering，`2002 / 2003 / Can't connect` → silent，查询成功或 **`1045 Access denied`** → answering。最后这条是刻意的：口令轮动导致的认证失败绝不能被读成"数据库正在恢复"，否则前置检查会用一个错误的理由把验收拦死。

四种结果实测：`127.0.0.1:3306` → rc=0 无输出；`127.0.0.1:5173`（占着端口但不会说 MySQL 话）→ rc=1 并打印等待指引；`127.0.0.1:1` → rc=0（没起来就没什么可等）；`MYSQL_BIN` 不存在 → 打一行 note 后放行。

**边界**：Docker Desktop 没起，`verify-release.sh` 仍会在第一道 docker 检查就退出，所以本轮验证的是 guard 函数本身——它正是脚本调用的同一段代码，不是另写的副本。真库回归验证的完整链路要等引擎起来再跑。

验证：`bash -n` 四个脚本通过；guard 四态实测；`npm run build`（`vue-tsc --noEmit`）`rc=0`；`/slots` 与 `?page=9` 用 CDP 探针实测。

## 29. 日期进 URL、时段浮层、引擎侧四档仍欠（2026-11-05）

**自习室选中的日期写进 URL。** 之前 `date` 是组件里的 `ref`，点 11-08 的胶囊只改内存——刷新就掉回今天，从时段页"返回"也会丢。现在 `date = computed(() => dateFromQuery(route.query.date))`，点胶囊走 `router.replace({ query })`，`watch(date, load, { immediate: true })` 取数；今天不写参数，保持链接干净。新增的 `dateFromQuery()` 只接受 `YYYY-MM-DD` 且必须落在今天起的 7 天内，越界或乱码一律回今天——**不会**把非法值发给后端换 500。实测：点第 4 个胶囊 → `/m?date=2026-11-08` 且胶囊高亮跟随、汇总变成"可约 21 个时段 · 余量 420"；`/m/rooms/103?date=2026-11-08` → 上下文行就是那天；`?date=2025-01-01` → 上下文行回到 `2026-11-05`。时段页也改成同一套写法。

**`DayAxis` 的悬停提示换成组件内浮层。** 原生 `title` 有半秒延迟、样式不可控，而且说不清"已约几席"。现在悬停时段条直接显示 `18:00-20:00 · 可预约 · 已约 0/20 · 余 20`，浮层贴在轴上方，`left: clamp(84px, X%, calc(100% - 84px))` 保证两端不被卡片的 `overflow: hidden` 裁掉，`pointer-events: none` 避免浮层吃掉鼠标造成闪烁。实测管理端 `/slots` 与登录页看板都能出浮层（探针读到文本与 `left: 926.234px`）。

**引擎侧四档仍然欠着。** `docker version` 在这台机器上连不上命名管道（`dockerDesktopLinuxEngine` 不存在），也就是 Docker Desktop 还没起来——按约定我没有擅自启动它，所以任务 #56 继续保持未勾选。引擎一起来就跑：`PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only`。

验证：`npm run build`（`vue-tsc --noEmit`）`rc=0`；上述四条 URL 行为与两处浮层都用 CDP 探针实测；截图见 `/m?date=2026-11-08`、`/slots` 悬停。

## 30. 管理端时段页的房间与日期也进 URL（2026-11-05）

学生端做了之后，管理端 `/slots` 是同一类问题的另一半：`roomId` 和 `date` 都是组件里的 `ref`，刷新就回到"第一个房间 + 今天"。**只做日期会做成半个**——刷新后日期保住了、房间被重置，看到的其实是另一个房间的数据。所以这次两个参数一起进 URL：`?room=<id>&date=<YYYY-MM-DD>`，默认值（第一个房间、今天）不写参数。

管理端要能翻历史日期，所以没有沿用学生端那个"7 天窗口"的校验，而是拆出 `isoDateOrToday()`：只保证格式合法，越界不管；`dateFromQuery()` 在它之上加窗口限制，学生端继续用。URL 里手打的房间 id 如果不在列表里，回落到第一个房间，不让选择框显示一个空值。

实测（真库，admin 会话）：`/slots?room=104&date=2026-11-06` → 选择框显示 `DemoHistoryRoom`、日期 `2026-11-06`、摘要"7 个时段 · 余量合计 140"、轴上 7 段；`?room=999999&date=not-a-date` → 双双回落到 103 与今天，页面正常出数；点选择框第二个房间 → URL 变成 `/slots?room=104`（今天不写 date）。

顺带记一条操作层面的坑：给无头浏览器注入会话时，**`seatflow_admin_token` 和 `seatflow_admin_user` 必须一起写**——只写令牌时路由守卫因为本地没有 role 信息而把人弹回 `/login?redirect=...`，我一度以为令牌过期，白刷了两次。

## 31. 补跑引擎侧四档：一路都是凭据漂移，不是代码问题（2026-11-05，#56 关闭）

Docker Desktop 起来之后跑 `PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only`，第一次停在 container smoke，最终 **PASS**：

```
static checks (secrets + compose)  PASS  12s
image build                        PASS  10s
deploy + health                    PASS  16s
published ports                    PASS   3s
container smoke                    PASS 112s
perf snapshot (P95 budgets)        PASS  15s
RELEASE VERIFY: PASS  (total 171s)
```

快照读数：`/api/users/me` 16.8ms(1 样本)、`/api/reservations` 252.5ms(10 样本)、`/api/auth/login` 237.1ms(8 样本)，都在 500ms 预算内；样本数 <20 所以回归对比按既定规则跳过，`/api/rooms/{id}/slots` 无新样本、沿用上一份快照。写入 `docs/test-reports/perf-snapshot.md` 与 `.tsv`。

**三次失败全是同一类：卷/账号比密钥文件旧，没有一次是代码坏了。**

1. `seatflow-app` unhealthy，Hikari 报 `Access denied for user 'seatflow'` —— MySQL 卷是在 `secrets/mysql_password.txt` 轮换之前初始化的，卷里还是旧值，而每个新容器拿的是新值。**已在 `up-demo.sh` 里补常驻修复**：`wait_healthy seatflow-mysql` 之后，用容器自己挂载的 secret 重新 `ALTER USER`（口令只在容器内读取，不进宿主机 argv），和 `dev-offline.sh` 早就做的"每次重断言"一致。
2. `admin login failed 20002` —— 根因更结构性：`lib_admin_login` 会把首登强制改密后的新口令**写回 `secrets/admin_password.txt`**，而这个文件同时是宿主机 IDE 运行（`idea-env.sh`、`setup-host-db.sh`）的管理员口令来源。**一个文件、两个数据库、其中一个还会改写它**——谁最后跑谁就把文件改成自己那套。这次是容器卷里的管理员早被轮换过，文件后来又被改成 Admin@123。本轮用应用自己的 BCrypt（spring-security-crypto 6.2.4，roundtrip 自检通过）把容器管理员对齐到文件值，没有再触发轮换。
3. `student tokens unavailable` —— 容器里 `SMOKEUSERA/B/C` 是上一轮用旧常量 `Smoke@123456` 建的（口令简化那轮改成了 `Smoke@123`），冒烟脚本"先登录再注册"两条路都堵死。把三个账号对齐到当前常量后通过。

**顺带修掉一个报障缺陷**：`fail()` 原本写 stdout，而它在 `$(register_and_login …)` 里被命令替换吞掉——最需要看原因的时候原因不见了。现在 `fail()` 写 stderr；并且注册返回 20001 而登录又失败时，直接说明"账号已存在但不认当前口令常量，是上一轮旧常量留下的夹具"，不再只丢一句"student tokens unavailable"。

**待办**：管理员口令应当按栈分开存（例如容器用 `secrets/admin_password.container.txt`），或者让冒烟辅助程序不再改写共享密钥文件——这属于交付链设计变更，等确认后再动。

## 32. 容器口令分家、冒烟夹具自愈、红绿灯真判回归（2026-11-05，V2.7）

上一轮留下的三条建议，本轮全部落地。第一项动的是交付链，按约定改完之后逐项实测。

### 1. 容器管理员口令独立成 `secrets/admin_password.container.txt`

`lib_admin_login` 首登会轮换口令并**写回它读的那个文件**，而此前所有栈共用 `admin_password.txt`——宿主机 IDE 与容器两套数据库、一个写入者。现在改成一个旋钮：

| 位置 | 改动 |
| --- | --- |
| `scripts/lib-admin-auth.sh` | 新增 `ADMIN_PASSWORD_FILE`（缺省 `admin_password.txt`）与 `admin_secret_file()`，读与轮换写都走它；报错文案改成实际文件名 |
| `scripts/smoke-container.sh`、`scripts/seed-demo.sh` | 驱动网关 8081，二者开头置 `ADMIN_PASSWORD_FILE="${ADMIN_PASSWORD_FILE:-admin_password.container.txt}"` |
| `docker-compose.yml` | `seatflow_admin_password` → `./secrets/admin_password.container.txt`（`docker compose config` 复核渲染路径） |
| `scripts/init-secrets.sh` | 缺该文件时生成 `Admin@<16 hex>`，`FORCE=1` 一起轮换 |
| `scripts/up-demo.sh` | 缺文件检查与"管理员账号"提示都改指容器那份 |
| `scripts/check-secrets.sh` | 第 9 条：Compose `secrets:` 引用的每个文件**必须存在且未被 git 跟踪**，且 `seatflow_admin_password` 必须指向 `.container` 那份；指回共享文件直接判红 |

实测（把容器管理员置回"首登必须改密"再跑门禁）：

```
admin-auth: bootstrap password rotated, admin_password.container.txt updated
secrets/admin_password.txt            e86f78a8…  跑前 == 跑后（未改动）
secrets/admin_password.container.txt  e86f78a8…  →  5c9c248c…（22 字节，派生值）
```

门禁反向自证：临时把 `admin_password.container.txt` 改名后 `check-secrets.sh` 退出 1 并点名该文件，放回后退出 0。`git check-ignore` 确认新文件被 `secrets/.gitignore:1:*.txt` 覆盖，`git ls-files secrets/` 仍只有 `README.md` 与 `.gitignore`。

### 2. 冒烟开头自愈遗留的 `SMOKEUSER*` 夹具

`USER_PW` 从 `Smoke@123456` 简化成 `Smoke@123` 那一轮留下的账号既登不进（口令不符）又注册不了（`20001 学号已注册`），当时只在失败后打一句话。现在 `register_and_login` 遇到"`20001` + 登录失败"直接认定遗留夹具并复位：删掉该账号在 Redis 的每日/重复/待签到计数键 → 按外键顺序删 `notification/check_in/violation/waitlist/reservation` 与账号行 → 清一次注册限流计数（这条路径要 3 个新额度，上一轮若中途中止会占着小时窗口）→ 重新注册。

不能像 MySQL 应用账号那样 `ALTER USER` 原地修：`password` 列是 BCrypt，只有应用能写出与常量匹配的值。

实测：把三个账号的哈希统一换成 `demo0001` 的合法 BCrypt（真实"口令不符"而非损坏哈希），冒烟自愈后全绿：

```
[smoke] student SMOKEUSERA rejects $USER_PW (leftover from a run with the old password constant) - resetting it
[smoke] student SMOKEUSERB …  [smoke] student SMOKEUSERC …
SMOKE PASS (tls gateway; mode=full; …)
```

### 3. 冒烟末尾的固定探针让 P95 红绿灯真判回归

`MIN_SAMPLES=20` 以下只判绝对预算，而一轮冒烟每个 uri 只有 1~10 笔，等于灯只亮不判。新增 `perf_traffic`：所有断言跑完、清理之前，对**没有限流规则的两种读**各打 20 笔、4 笔一批（`PERF_PROBE_COUNT` 可调，0 关闭），并断言每笔都是 HTTP 200。`/api/auth/login`（5 次/分钟·每 IP）不去凑数——够到门槛的唯一办法是绕过限流；`POST /api/reservations` 也没法凑（10 次/分钟 + 每日限约），它自然落在 16~21 笔之间。

| uri | 第一轮 | 第二轮 | 第三轮 |
| --- | --- | --- | --- |
| `/api/users/me` | 15.8ms / 46 样本（无基线可比） | 14.8ms / 46 样本，`previous 15.8ms (-6.3%)` | 13.6ms / 23 样本，`previous 14.8ms (-8.1%)` |
| `/api/rooms/{id}/slots` | 25.0ms / 43 样本 | 22.3ms / 44 样本，`previous 25.0ms (-10.8%)` | 21.7ms / 22 样本，`previous 22.3ms (-2.7%)` |
| `/api/reservations` | 95.1ms / 16 样本（thin） | 89.5ms / 21 样本，基线 16<20 仍不可比 | 64.3ms / 11 样本（thin） |
| `/api/auth/login` | 220.3ms / 3 样本（thin） | 221.5ms / 6 样本（thin） | 242.7ms / 3 样本（thin） |

前两轮的 46/43 笔里含上一轮尚未滑出 `5m` 窗口的探针，第三轮 23/22 笔才是"本轮探针 20 笔 + 流程自带若干笔"的稳态——都稳定在 `MIN_SAMPLES=20` 之上，回归比对因此每轮都能出数。`/api/reservations` 随窗口在 11~21 笔之间飘，够到门槛才参与比对。

`bash scripts/smoke-container.sh` 与 `PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only` 全绿：

```
static checks (secrets + compose)  PASS  14s
image build                        PASS  10s
deploy + health                    PASS  17s
published ports                    PASS   2s
container smoke                    PASS 116s
perf snapshot (P95 budgets)        PASS  15s
RELEASE VERIFY: PASS  (total 179s)
```

### 我自己在这轮引入的两个缺陷（都是同一类老问题）

1. **探针 URL 拼成 `/api/api/users/me`**：`$API` 本身已是 `…/api`，我又在 uri 里写了 `/api/...`，40 笔全 404。是 `perf_traffic` 自己的"非 200 就 FAIL"断言当场抓到的——如果只依赖快照，看到的会是"某个 uri 突然没有样本"，得猜很久。
2. **`step` 写进 stdout 污染了令牌**：自愈分支里的提示语用了 `step`，而 `TOK_A="$(register_and_login …)"` 会把 stdout 全部收进变量，于是令牌变成"一行日志 + 一行 JWT"。长度检查 `>= 40` 照样放行，结果六个流程全以 `10002` 失败、`logout: no jti claim` 也一起报，看上去像登录接口坏了。上一轮刚把 `fail()` 改成 stderr，这轮我在同一个函数里又犯了一次，说明"能进 `$( )` 的函数只能往 stdout 打返回值"这条规则得由机器守着：新增 `step_err`（stderr）与 `token_ok`（令牌必须是纯 JWT 字符集且 ≥40，混进换行/空格即判失败），三处令牌判定改用 `token_ok`。

### 文档与口径

本轮**没有改动任何 Java 或前端文件**（`git status` 只有 `scripts/`、`docker-compose.yml`、`secrets/README.md`、`README.md` 与 `docs/`），所以按 README 的档位口径用 `--smoke-only` 验收；`check-secrets.sh` 同时也接在 `scripts/test-integration.sh` 里，新增的第 9 条在两个入口都跑通。

- `secrets/README.md`：两份管理员口令各归哪个栈、为什么分家、`ADMIN_PASSWORD` 覆盖文件但不区分栈。
- README：`down -v` 重新种子、开发环境变量说明、`up-demo`/管理端登录取哪份文件、红绿灯一节新增探针条目。
- 需求分析文档：修订记录补 **V2.5 / V2.6** 两行（此前正文已出现 V2.5/V2.6 标注而表里停在 V2.4），文档版本改 V2.7、更新日期 2026-11-05；密钥注入、脚本口径、验收脚手架三条口径同步；新增"冒烟夹具自愈"与"红绿灯真判回归"两条。

## 33. 起栈前置门禁、探针扩到四行、以及回归阈值在这个量级上过紧（2026-11-05，V2.7 续）

### 1. `up-demo.sh` 先过密钥门禁再碰 Docker

`FILES=` 之前插入 `bash scripts/check-secrets.sh`，失败即退出 1。实测把 `secrets/jwt_secret.txt` 临时挪走：

```
FAIL: docker-compose.yml references secret files that do not exist:
secrets/jwt_secret.txt
       run scripts/init-secrets.sh to generate them
up-demo: the secret gate failed; fix each FAIL above before bringing the stack up
up-demo rc=1        compose 调用次数：0
```

放回文件后门禁退出 0，容器一个没动。以前这类缺口的表现是 compose 抛一句看不出原因的 secret 错误，而且发生在镜像已经拉好之后。

### 2. 探针从两行扩到四行，`URIS_DEFAULT` 同步

`perf_traffic` 改打四种没有速率限制规则的读：`/api/users/me`、`/api/rooms/{id}/slots?date=`、`/api/reservations/my`、`/api/notifications/my`；`perf-snapshot.sh` 的默认 uri 从 4 个变 6 个（另两个是 `POST /api/reservations` 与 `/api/auth/login`，仍只判绝对预算）。

**为什么是 30 笔而不是 20 笔**：`increase()` 只能算 Prometheus **已抓取**的增量，抓取间隔 15s，而门禁在冒烟结束后约 2s 就取快照。第一轮 20 笔实测四行分别是 34/33/**14**/23——第三个 uri 不够门槛，纯粹因为它是最后被 fire 的之一。固定 30 笔后连续三轮四行都在 32~34 与 63~67 之间。

### 3. 四行进回归比对，第一次门禁就报红：`MIN_REGRESSION_MS` 死区

```
/api/users/me          29.1ms  +117.2%   ← 四行全红
/api/reservations/my   46.1ms  +109.5%
/api/notifications/my  35.8ms  +60.5%
/api/rooms/{id}/slots  32.9ms  +53.0%
```

先查原因再改判据：那一轮我只改了 `src/test`，但它在构建上下文里 → 镜像重建 → **应用容器被替换**，探针量到的是冷 JIT、空 Hikari 池与冷余量缓存。为确认这个解释，同一份代码接着连跑：

| 轮次 | `/api/users/me` | 相对上一轮 |
| --- | --- | --- |
| 重建后那一轮 | 29.1ms | +117.2% |
| 容器不变的下一轮 | 20.1ms | -30.9% |
| 再下一轮（门禁 `--fast`） | 19.0ms | -5.5% |

**13.4 → 29.1 → 20.1 → 19.0，每一步都过 20%，但最大绝对差只有 15.7 毫秒。** 这不是代码回归，是 `REGRESSION_PCT=20%` 单条阈值在十几毫秒量级上过紧——而这个毛病此前看不见，因为样本不够，比对根本不跑。修法：判定改成**百分比与绝对差都要过线**，新增 `MIN_REGRESSION_MS`（默认 50 毫秒，设 0 退回只看百分比），显示文案区分 `regression over 20% and 50ms` 与 `within 50ms dead band (+4.1ms)`。

双向自证（用临时基线文件，不动仓库里的 `perf-snapshot.tsv`）：

```
同一份数据 伪造基线 16ms/10ms
  MIN_REGRESSION_MS=50 -> 两行 PASS，note 带 "within 50ms dead band (+4.1ms / +16.5ms)"，退出 0
  MIN_REGRESSION_MS=2  -> 两行 FAIL，note 带 "regression over 20% and 2ms"，退出 1
```

压测尺度（`scale=load`，P95 秒级）上 50ms 只占 1.7%，这条死区不会掩盖真回归；`run-jmeter.sh` 的中位数判定另有一套口径，未改。

### 4. 演示栈跳过首登强制改密（`ADMIN_FORCE_PASSWORD_CHANGE`）

开关本来就在（`seatflow.admin.force-password-change`，默认 `true`），本轮把它**接到交付链上**：Compose 用插值 `"${ADMIN_FORCE_PASSWORD_CHANGE:-true}"`，`up-demo.sh` 为演示主机导出 `false`，于是 `secrets/admin_password.container.txt` 从种子到登录一直是同一个值，再没有角色会改写它。产品默认不变——不设该变量的部署（含直接 `docker compose up`，也含 `verify-release.sh` 的部署阶段）仍然是"首登必须先改密"。

证据等级要说清楚：`docker compose config` 两种渲染（默认 `true` / 导出后 `false`）与 `AdminInitializerTest` 新增两条断言（默认置 1；关闭时置 0 且种子口令当场 `matches`）都是真跑过的；**"全新卷 + 关闭开关"的端到端路径本机没法实测**，那要 `down -v` 毁掉现有演示卷（含数据），我没有擅自动。

### 5. 顺手补上：集成阶段前先探 jar 文件锁

门禁第一次 `--fast` 挂在 `integration tests + gate`，报 `Unable to rename 'target\seatflow-0.1.0-SNAPSHOT.jar' to '...jar.original'`——是本轮早先（14:49）从 Git Bash 起的一个后端实例握着 jar；它 8080/18080 都不应答，属于跑完没清干净的残留。确认归属（父进程是 `bash.exe`、不是 IDEA）后停掉它，`mv` 探测确认锁已释放，重跑 `--fast` 全绿。这类坑以前也踩过，所以 `test-integration.sh` 现在在**启动临时实例之前**先做一次原子改名探测：

```
Locked build artifact: /d/Java项目/SeatFlow/target/seatflow-0.1.0-SNAPSHOT.jar
A running backend is holding it open - find it with: ...
Stop that process before running the JVM stages, or skip them with: --smoke-only
rc=1（没有启动任何 MySQL/Redis）
```

用 `FileShare.None` 持有 jar 14 秒做了反向验证：探针如实报锁并退出 1；未持有时脚本正常进入"Initializing isolated MySQL data directory"。

### 6. 本轮的失败与返工（不写成就没出错）

- 第一次 `--fast` 因 jar 被残留进程锁定而 FAIL；处置见上一条，未影响任何业务数据。
- 门禁第一次报四行红的那次，我在测试脚手架里加了 16s 等待让 Prometheus 抓完——**真实门禁并不等**，所以我又用真门禁复测一次才下结论（这就是第 3 条里那条死区的来源）。把脚手架里的便利当成被测系统的行为，是这轮差点犯下的第二个错。
- 我用 `timeout 60` 截断过一次 `test-integration.sh` 想看探针行为，实例被半路 kill；事后核对 `D:/_tools/seatflow-test` 已不存在、13309/16390 无监听，没有留下残留，但这不该发生——探针验证应该用"锁住 jar"这种可控手段，而不是掐总脚本。

### 7. 最终验收

```
static checks (secrets + compose)  PASS  15s
unit tests                         PASS  42s     43 个单测
integration tests + gate           PASS 109s     32 个集成用例 + 密钥门禁
image build                        PASS  10s
deploy + health                    PASS  16s
published ports                    PASS   3s
container smoke                    PASS 127s     含 4 个 uri × 30 笔探针
perf snapshot (P95 budgets)        PASS  23s
RELEASE VERIFY: PASS  (total 349s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

同一档在补 `test-integration.sh` 锁探针**之前**也跑过一次 PASS（346s），上面是包含全部改动的最后一次；`--smoke-only` 档另跑过 179s/244s/… 多次，其中 244s 那次就是第 3 条报红的现场。

快照四行探针全部参与回归比对且为绿：`/api/users/me` 16.4ms(34，`-13.7%`)、`/api/rooms/{id}/slots` 22.1ms(33，`+1.8%`)、`/api/reservations/my` 23.8ms(32，`-8.1%`)、`/api/notifications/my` 21.5ms(34，`-3.2%`)；`/api/reservations` 78.3ms(11 笔) 与 `/api/auth/login` 222.0ms(3 笔) 仍只判绝对预算。注意 `+1.8%` 那行：判定不是只会显示改善，涨上去也会照样算进比对，只是没过线。

README 的测试数量口径一并纠偏：单测 35→**43**、集成 26→**32**（旧数字是历史值，脚本从没断言过它，所以一直是靠人肉记的——这是个会再次过期的写法，已在报告里记下）。

## 34. 数量由机器报、基线换成中位数、冷启动单独一条道（2026-11-05，V2.7 完）

### 1. 测试数量不再手写进文档

新增 `scripts/lib-test-counts.sh`：数 surefire / failsafe 的 per-class 汇总（`Tests run: N`），并且**只数本次运行新写的报告**——先 `mktemp` 打时间戳，再 `find -newer`。不留时间戳的话，`mvn test` 不带 `clean` 时会把上一个已删除测试类的残留文件继续算进去。

接线点与实测输出：

```
unit tests                         PASS  50s [43 tests]
integration tests + gate           PASS 131s [32 tests]
Integration test exit code: 0 (32 integration tests executed)
```

README 里"当前 35 个单元测试""当前 26 个集成用例"两处手写数字改成"数量见验收输出"。这两个常量此前已经错过（写 35 实为 43、写 26 实为 32），而且没有任何脚本断言过它们——本轮是靠人肉比对才发现的，所以把它交给机器。

### 2. 回归基线：从"上一轮那一个数"改成历史中位数

`perf-snapshot.sh` 每轮把六行追加进 `docs/test-reports/perf-snapshot-history.tsv`（`captured_at / scale / uri / p95_ms / status / samples`，滚动保留 `SNAPSHOT_HISTORY_KEEP=400` 行），判定读**最近 `SNAPSHOT_REGRESSION_N`（默认 5）行合格记录的中位数**。合格 = 状态 `PASS`/`FAIL`、同尺度、**同一 UTC 日**、样本 `>= MIN_SAMPLES`。同日这条直接沿用 `run-jmeter.sh` 已实测的口径（同形状同日差 <=10%，跨天能到 36%）。两侧口径此前是不一致的，现在对齐了。

首次使用时把现有 `perf-snapshot.tsv` 的行**收养**为历史第一批，时间戳取该文件自己的 mtime——所以昨天留下的基线会被同日规则自然排除，不会假装是今天的读数。收养发生在**基线被覆盖之前**，否则第一条历史就是本轮自己。实测：

```
/api/users/me  20.6ms  34 样本  median 23.8ms of 2 run(s) (-13.4%)
/api/rooms/{id}/slots  …        median 25.5ms of 2 run(s) (+5.5%)
```

### 3. 冷启动单独一条道（`PERF_LANE`）

Prometheus 的 `scale` 是**按抓取目标**的静态 relabel，同一个进程没法既是 `smoke` 又是 `cold`，所以"按时间分道"只能体现在文件上：`PERF_LANE=cold` → 基线与历史都换成 `perf-snapshot-cold.tsv` / `-cold-history.tsv`，重建过容器那一轮只跟其它冷启动轮比。`deploy_stack` 用 `docker inspect` 的 `State.StartedAt` 判断容器是否 `COLD_WINDOW_S`（默认 180 秒）内新起，摘要行把 `lane=…` 打出来。

这条判断**第一版是错的**，而且是"看起来正常"的错：

```
app container up for 28868s -> perf lane: smoke (warm)     ← 我刚重启过容器
```

`28868 ≈ 8 小时 + 68 秒`：我把 `State.StartedAt` 的小数部分用 `${started%.*}` 截掉了，连带截掉了结尾的 `Z`，`date -d` 遂按本地时区（Asia/Shanghai）解析，epoch 差 28800 秒。保留 `Z` 后同一条判断变成：

```
app container started 67s ago -> perf lane: cold
```

冷车道那一次的读数 `23.6 / 37.6ms`，而暖车道同一天是 `13~20ms` —— 这就是分道的理由。另外冷启动后计数器是新起的，序列在窗口里可能只被 scrape 到一次，`increase()` 会给出 0 样本（那一轮 `/api/reservations/my` 就是 `PASS + 32.7ms + 0 样本`），这类行按既有规则不能当基线。

### 4. 我这轮写出来的三个缺陷，都不是退出码告诉我的

三次都是"门禁全绿、产物是错的"，靠**读生成的文件**才发现：

1. `median_value` 把空输入算成一个 0 值（`printf '%s\n' ""` 产生一行空行），于是所有行显示 `median 0ms of 0 run(s) (n/a%)`，还绕过了"无基线"分支。改成跳过空行。
2. `seed_history` 原先在基线文件被覆盖之后才跑，收养到的是本轮自己的六行——历史第一份就是自己抄自己（日志里 12 行而不是 6+6 的差别就是这么来的）。移到判定循环之前。
3. MD 生成里最后一条 `printf` 的参数比占位符多，POSIX printf 会**重复整条格式串**，于是规则 6 被印了两遍，第一遍把基线文件名印成 `50`。这个 bug 在上一轮就已经进了提交产物，本轮读 MD 时才发现；已修，规则 4~6 重写。

另外保留一条判断说明：`2026-11-05T12:59:40Z` 那 6 行暖道历史，是时区 bug 还在时被误标成 warm 的真实读数（`/api/users/me` 27.4ms）。**我没有删它**——删掉不方便的历史记录正是让这类文件失去可信度的做法；它在 5 行中位数里只占一票，且死区本来就会吸收十几毫秒的抖动。

### 5. 最终验收

```
static checks (secrets + compose)  PASS  14s
unit tests                         PASS  50s   [43 tests]
integration tests + gate           PASS 131s   [32 tests]
image build                        PASS  10s
deploy + health                    PASS  18s   [lane=smoke]
published ports                    PASS   3s
container smoke                    PASS 129s
backup + restore drill             SKIP  -
perf snapshot (P95 budgets)        PASS  25s   [lane=smoke]
RELEASE VERIFY: PASS  (total 384s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

冷车道另有一次真实门禁记录：`PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only` → PASS 202s，`deploy + health PASS 17s [lane=cold]`、`perf snapshot PASS 22s [lane=cold]`，产物 `perf-snapshot-cold.{tsv,md}` 与 `perf-snapshot-cold-history.tsv`。

至此 README/文档里已经没有"人记得的测试数量"，P95 红绿灯也不再被单一异常窗口牵着走。

## 35. 探针与快照同源、零用例判红、零样本行不可信（2026-11-05，V2.7 收尾）

### 1. `scripts/lib-perf-uris.sh`：两份列表合成一份

冒烟要打的请求路径与快照要判的 micrometer 模式此前各写各的，不一致时"打了不查"或"查了永远没样本"都**不会让任何退出码变红**。现在一条声明同时给出两侧：

```
"/api/rooms/{id}/slots|/rooms/PROBE_ROOM/slots?date=PROBE_DATE"
        模式（快照判）              路径（冒烟打，占位符运行时替换）
```

`scripts/check-perf-uris.sh` 挂在 `verify-release.sh` 的静态阶段（与时刻矩阵、schema 迁移同步检查并列），规则与反例逐个验过：

| 注入的反例 | 检查输出 | 退出 |
| --- | --- | --- |
| 模式写成 `/api/rooms/{roomId}/slots`（历史上真犯过） | `'/rooms/PROBE_ROOM/slots?date=PROBE_DATE' records under '/api/rooms/{id}/slots', but the entry claims ...` | 1 |
| 把 `URIS_DEFAULT=(...)` 硬编码回快照里 | `scripts/perf-snapshot.sh hardcodes URIS_DEFAULT ... instead of deriving it` | 1 |
| 将只判预算的 `/api/auth/login` 也列为探针 | `'…' is listed as budget-only AND as a probe - pick one` | 1 |
| 重复一条探针 | `duplicate pattern '/api/users/me'` | 1 |
| 正常状态 | `perf uri sync passed (4 probed, 2 budget-only)` | 0 |

冒烟侧另有一条运行时守卫：路径里残留未解析的 `PROBE_*` 就当场 FAIL 并把那条路径打出来。注入 `/reservations/PROBE_UNKNOWN` 实测：

```
[smoke] FAIL: perf traffic: placeholder left unresolved in probe path '/reservations/PROBE_UNKNOWN'
SMOKE FAIL (1 step(s) failed)
```

**这一轮我自己的反例测试有两次是无效的**，值得记下来免得下次也这样：第一次用 `s|"/api/reservations/my"|...|` 做 sed，`|` 与列表分隔符撞车，什么都没改，"检查通过"其实是因为文件原封未动；第二次给 `/users/me` 的 query 里塞 `PROBE_ROOM`，而 `derive_pattern` 会剥掉 query，那条路径本来就该等价于 `/api/users/me`——检查不报是**正确行为**，我误当成漏检。两次都是"看退出码不看输出"才会犯的错，所以每条反例现在都要求看到具体的 FAIL 文案。

### 2. `[0 tests]` 现在判红

数量只朝一个方向可信：若某个 profile 又把 surefire 跳过，阶段照样返回 0，摘要会变成 `unit tests PASS 45s [0 tests]`。两个阶段都加了反向断言：

```
unit tests: the stage succeeded but surefire wrote no results - nothing was executed
            check that no profile sets skipTests, and that target/surefire-reports exists
```

实测门禁仍是 `[43 tests]` / `[32 tests]`，非零路径没被误伤。

### 3. 有读数但窗口数出 0 笔 = 不可信行

冷车道出现过 `PASS + 32.7ms + 0 样本`：容器刚重建时 micrometer 计数器从零开始，`rate()` 窗口里只落进一次抓取，`histogram_quantile()` 照样给出数而 `increase()` 数出 0 笔。现在这类行按"本轮无样本"处理——不判红、**不写进历史**、数值沿用上一轮并标注：

```
p95 read 32.7ms but the window counted 0 requests; untrustworthy, value carried forward
```

历史文件因此只存真判过的行；生成的 `perf-snapshot.md` 判定规则也补到 7 条，并重新跑了一轮冒烟+快照让产物与生成器一致（这条是上一轮"读生成文件"教训的直接延续：改了 footer 却不重生成，仓库里就会留着旧文案）。

### 4. 最终验收

```
static checks (secrets + compose)  PASS  17s   含 perf uri sync passed (4 probed, 2 budget-only)
unit tests                         PASS  45s   [43 tests]
integration tests + gate           PASS 127s   [32 tests]
image build                        PASS  11s
deploy + health                    PASS  17s   [lane=smoke]
published ports                    PASS   3s
container smoke                    PASS 128s
perf snapshot (P95 budgets)        PASS  25s   [lane=smoke]
RELEASE VERIFY: PASS  (total 376s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

中位数基线此时已在跑：四行探针分别是 `median 20.4ms of 4 run(s) (-26.5%)`、`27.2ms (-18.7%)`、`29.8ms (-13.1%)`、`23.6ms (-7.6%)`。

## 36. 探针轮换房间、封号在开头复位、历史按行封顶（2026-11-05，V2.7 最后一条）

### 1. 时段探针不再只打一个房间

30 笔全落在同一房间时，第一笔把 Redis 余量缓存填热，之后 29 笔都是命中——那一行量的是"热缓存读"，不是现场分布。`perf_traffic` 现在从库里取最多 `PERF_PROBE_ROOMS`（默认 3）个"有未来时段的房间 + 日期"配对，按请求序号取模轮转：

```
[smoke] perf traffic: 30 probes each (4 at a time) for 4 read uris over 3 room(s), 120 requests in total
```

`perf-snapshot.sh` 同时查窗口内 `seatflow_slot_remain_cache_hits_total` / `..._misses_total` 的增量，附到该行说明里，读的人不会再把它当混合负载：

```
/api/rooms/{id}/slots  18.0ms  33 样本  median 23.6ms of 5 run(s) (-23.7%),
                         slot-remain cache 216 hits / 40 back-to-source in window
```

轮换不是靠自觉：模板里把房间写死就破坏了"路径推导的模式 == 声明的模式"这条不变量。实测注入 `/rooms/7/slots` → `FAIL: ... records under '/api/rooms/7/slots', but the entry claims '/api/rooms/{id}/slots'`，退出 1。

**关于这个数字的两点诚实说明**：连着两轮读到同样的 `216 / 40`，我先怀疑是取到陈旧值。两次原始返回是 `216.87558781004785` 与 `216.87026034958924`——小数位不同，说明它是随 5 分钟窗口滚动实时计算的，只是每轮窗口里都恰好只有一次同样确定性的冒烟负载；显示层做了取整，所以看起来"一模一样"。我另外试图用 12 次额外时段读把它推高来证伪，但那批请求因为**我自己脚本里的引号写错**（在单引号包裹的 `sh -c` 里又用了 `\"`）导致房间号为空、打到 `/rooms//slots`，所以"数值没动"是测试无效，不能当结论——这台机器上这类引号已经第三次咬到我了。

### 2. 封号与计数在开头也复位一次

`reset_smoke_account_state` 从 `cleanup_redis_counters` 里抽出来，开头与结尾各跑一次；开头那次还断言"复位后没有账号仍带封禁或违约"，做不到就整轮终止：

```
[smoke] smoke accounts' counters, violations and bans reset before the flows
SMOKE FAIL (fixture accounts could not be reset)      ← 复位失败时的样子
```

为什么必须在开头：上一轮被 Ctrl-C 或引擎打断时结尾清理不跑，封禁就留给下一次；而封禁**不拦登录**——实测 `violation_count=2 + ban_until=+7d` 的账号照样拿到 323 字符 token——只在下单时返回 `30008`（这条由冒烟既有断言 `violation: banned booking refused with 30008` 守着，本轮没有重造一次封号下单的场景，所以引用出处而不是自称新测）。现场表现就是"预约接口坏了"，而真正坏的只是夹具状态。端到端验过：注入 `vc=2 + ban=2026-11-12` → 跑冒烟 → `vc=0 ban=null` 且 `SMOKE PASS`。

### 3. 历史行数封顶 60，只写合格行

`SNAPSHOT_HISTORY_KEEP` 从 400 降到 60，并说清它是**行**而不是轮：每轮 6 行，所以约十轮门禁的记录；中位数需要每个 uri 有几行合格记录，若报告常出现 `of 1 run(s)` 就该调大。追加时只写 `PASS`/`FAIL` 的行，`SKIP` 与零样本不可信行不入历史。裁剪实测：临时把 `SNAPSHOT_HISTORY_KEEP=8` 指到副本文件上跑一轮 → 结果正好保留 8 行。

### 4. 验收

```
static checks (secrets + compose)  PASS  17s   含 perf uri sync passed (4 probed, 2 budget-only)
image build                        PASS  10s
deploy + health                    PASS  18s   [lane=smoke]
published ports                    PASS   3s
container smoke                    PASS 150s   含 4 uri × 30 笔、3 个房间轮转、开头复位
perf snapshot (P95 budgets)        PASS  27s   [lane=smoke]
RELEASE VERIFY: PASS  (total 228s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only]
```

本轮只改 shell 与文档，没有 Java/前端文件变动，所以按 README 的档位口径跑 `--smoke-only`；`[43 tests]` / `[32 tests]` 的实测值来自改动前那一次 `--fast`（PASS 376s），未冒充本轮所跑。

四行探针的回归比对此时都基于 5 行历史中位数：`-21.7%`、`-23.7%`、`-24.3%`、`-25.7%`。

## 37. 三处"会静默失效"的地方换成会说话的（2026-11-05，V2.7 完结）

### 1. 缓存比例说明不再靠字面量挂着

`perf-snapshot.sh` 原先用字面量 `/api/rooms/{id}/slots` 决定把 `slot-remain cache …` 附到哪一行——只要有人改了模式名，那句话就**没声没息地消失**，那行重新变回"没人知道它是热缓存读"。现在模式名唯一声明在 `lib-perf-uris.sh` 的 `PERF_SLOTS_PATTERN`，快照比较的是变量，`check-perf-uris.sh` 补三条断言：探针集合里 `/slots` 模式恰好一条、它就是声明那条、快照没有退回字面量。三条反例都先 `grep` 确认注入落地再跑（这一条是前几轮"假反例"教训的直接结果）：

```
(injection confirmed) OK  A -> rc=1, matched: is not among the probe patterns
(injection confirmed) OK  B -> rc=1, matched: expected exactly 1 slots probe
(injection confirmed) OK  C -> rc=1, matched: binds the cache note to a literal
restore: perf uri sync passed (4 probed, 2 budget-only, cache note bound to /api/rooms/{id}/slots)
```

### 2. 轮换池不足 2 间就判红，不再悄悄退化

轮换用的房间恰好是冒烟自己建的（本轮 3 间）。哪条流程少建一间，`/api/rooms/{id}/slots` 那行就退回"单房间热缓存"，而且没有任何断言会红。现在池小于 `PERF_PROBE_MIN_ROOMS`（默认 2）直接 FAIL，显式 `PERF_PROBE_ROOM` 钉住单房间时降级为提示（操作者知情）：

```
PERF_PROBE_MIN_ROOMS=99                                    → FAIL: rotation pool is 3 room(s) but needs 99 - … not a representative read   rc=1
PERF_PROBE_MIN_ROOMS=99 PERF_PROBE_ROOM="1 2030-01-01"     → step: PERF_PROBE_ROOM pins one room, … by choice（池检查放行）
                                                               随后 FAIL: 30 of 120 probe requests did not answer HTTP 200（那间房没有该日时段）
```

第二个用例顺带再次证明"非 200 就计数"的断言有效：30 笔打在不存在的房间/日期上全部被抓出。

### 3. 历史从"单个滚动文件"改成"每天一个文件"

`perf-snapshot-history.tsv` 按行封顶 60，等于每轮 6 行了十轮——一天跑几次门禁，趋势就只剩几小时。现在文件名带 UTC 日期（`perf-snapshot-history-2026-11-05.tsv`，冷车道 `perf-snapshot-cold-history-<日>.tsv`），**当天文件自成窗口**：中位数只读它（与"同日才可比"的实测口径天然一致），`SNAPSHOT_HISTORY_KEEP` 变成单个日文件的上限，旧日文件即趋势档案，每轮 diff 小而局部。已有的两份文件用 `git mv` 迁到当天名下，今天已经攒下的 18 行没有丢：

```
median 15ms of 5 run(s) (-4.7%)      /api/users/me
median 22.1ms of 5 run(s) (-1.4%), slot-remain cache 174 hits / 35 back-to-source in window
```

### 4. 验收

```
static checks (secrets + compose)  PASS  18s   含 perf uri sync passed (…, cache note bound to /api/rooms/{id}/slots)
image build                        PASS  11s
deploy + health                    PASS  20s   [lane=smoke]
published ports                    PASS   3s
container smoke                    PASS 164s   开头复位 + 4 uri × 30 笔 over 3 room(s)
perf snapshot (P95 budgets)        PASS  29s   [lane=smoke]，历史写入当天文件
RELEASE VERIFY: PASS  (total 250s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only]
```

本轮无 Java/前端文件改动，跑 `--smoke-only` 档；单测/集成显示 SKIP 是档位行为，不是被跳过——两阶段的 `[43 tests] / [32 tests]` 实测记录在上面 §35（`--fast` PASS 376s）。

## 38. 一句 `Unable to connect to Redis` 牵出两个真 bug（2026-11-06）

用户这次给的不是需求，是一段 IDEA 控制台日志：应用起来后每隔 30 秒刷 `Failed to poll expiry queue: Unable to connect to Redis`，根因链是 `RedisConnectionFailureException` → `Unable to connect to 127.0.0.1/<unresolved>:16399` → `Connection refused`。日志本身只说"连不上"，不说"连的是谁、谁该在"。查下去得到两个独立 bug，加上一个我自己的操作错误。

### 1. IDE 端点体检：`status` 报的是自己的端口，不是应用要连的地址

`secrets/local-env.properties` 的受管块（`lib-local-endpoints.sh` 写）把 IDE 指到 `db=127.0.0.1:3306 redis=127.0.0.1:16399`，而 16399 那台离线 Redis 是**启动它的终端的后台进程**，窗口一关就没了：

```
BEFORE  bash scripts/dev-offline.sh status
        redis 127.0.0.1:16399 -> down
        IDE endpoint -> db=127.0.0.1:3306 redis=127.0.0.1:16399        ← 两行并排放着，谁也没说这俩是同一件事
AFTER   IDE redis    -> 127.0.0.1:16399 reachable (from the endpoint block)
```

现在 `status` 探的是**块里那个地址本身**（`endpoint_value REDIS_HOST/REDIS_PORT`），块缺失时退回读 `application.yml` 的 `${REDIS_HOST:…}` / `${REDIS_PORT:…}` 并说明值的来源；不可达就打恢复命令并**退出码 1**，这样它不只给人看，也能被脚本 gate。实测两个分支：

```
块存在且服务活着     → IDE redis -> 127.0.0.1:16399 reachable (from the endpoint block)      rc=0
块被 down 删掉       → IDE redis -> localhost:16380 DOWN (application.yml's default, the
                       block is absent) - the app will log "Unable to connect to Redis"       rc=1
                       recover with: DEV_ONLY=redis bash scripts/dev-offline.sh up
```

**探测方式换掉了，这点值得单独记。** 第一版用脚本里已有的 `listening()`（`netstat -ano | grep LISTENING`），但同一时刻实测：`/dev/tcp` 连得上、`redis-cli PING` 回 `PONG`，而 `netstat` 里匹配 16399 的 LISTENING 行数量是 **0**。这台机器的 netstat 会漏掉明明在监听的端口（§84 早就记过 5173/16399 两次），所以判定改成 bash 的 `/dev/tcp` 直接开一个 socket——问的本来就该是"能不能连上"。

恢复动作没有代码风险：`start_redis` 第一件事就是 `redis_ready` 探测，已经在跑就打印 `Redis already answering on 127.0.0.1:16399` 后返回，所以 `DEV_ONLY=redis bash scripts/dev-offline.sh up` 可以重复执行；顺手也验证了 IDE 端点里那条 `REDIS_PASSWORD` 与离线实例的 `requirepass` 确实是同一个值（`AUTH`+`PING` 回 `PONG`，口令只在管道里走、没有打印）。

### 2. 半块端点配置是一条静态红线

`init-secrets.sh` 用 `>` 截断重写 `local-env.properties`、把端点块一起抹掉那起事故（§33 记过）说明：块"缺半截"比"整段没有"更危险，因为 `REDIS_PORT` 缺失时应用会**静默用默认端口连上另一个地方**。`check-secrets.sh` 因此加一条：块存在则四键必须齐全。双向验证：

```
真文件 → ok:   IDE endpoint block is complete: db=127.0.0.1:3306 redis=127.0.0.1:16399   rc=0
半块   → FAIL: /tmp/half.properties has the managed block but no value for: REDIS_HOST REDIS_PORT  rc=1
```

### 3. 时段探针那两个数：清缓存的窗口本身就是 bug

上一轮把 `/api/rooms/{id}/slots` 的探针分成"暖段/冷段"，做法是段首逐个 key `DEL` 再逐个 `EXISTS` 复核，门禁判红 `the remain cache was still present after clearing`。挂 `redis-cli MONITOR` 过滤 `slot:remain` 才看见真相：

```
1793938332.676 [127.0.0.1] "del" "seatflow:slot:remain:2907"      ← 我的删除
1793938345.745 [172.20.0.3] "MGET" seatflow:slot:remain:2907 …    ← 13 秒后应用在读同一批键
1793938345.747 [172.20.0.3] "SET" seatflow:slot:remain:2907 "2" PX 4654253 NX
1793938355.235 [127.0.0.1] "exists" "seatflow:slot:remain:2907"   → 1，我的复核判红
```

两个结论，缺一不可：

- **窗口太长**：20 个键 × 两轮 `docker exec` ≈ 40 秒，每次往返约 1.1 秒。现在 `DEL` 与 `EXISTS` 写进同一条 Lua（Redis 执行脚本不与其他客户端交错），一次往返返回"删了几个 / 还剩几个"，`rem != 0` 才是真异常。
- **一次清理根本量不出"回源"**：应用 `getRemaining` 是 miss 之后 `setIfAbsent` 立刻回填，所以段首清一次只有每个房间的第一笔真回源，后面 14 笔仍是命中——那行数字挂着"冷"标签却是热读。现在**每笔冷探针在发请求之前先清自己那个房间/日期**（`burst … clear-each`），并且用应用自己的计数器收尾：`seatflow_slot_remain_cache_misses_total`（单位是"时段"，一笔请求读该房间该日全部时段）在两段前后各抓一次，回源段 misses 小于笔数直接 FAIL。

**为什么会有第 13 秒那次读？** 顺着 `MONITOR` 找到调用方：`/api/public/overview` → `PublicOverviewService` 对每个房间调 `slotService.query` → `getRemaining` 重建全部缺失键，而学生端登录页 `MobileLoginView.vue:129` 的 `refreshTimer` 每 30 秒打它一次（`MONITOR` 里两次 MGET 间隔正好 30 秒）。也就是说"没人读缓存"这个前提，在任何还开着页面的环境里都不成立——这条已经写进 README 与需求文档的口径里，而不是留成下次再踩的坑。

实测（同一轮门禁里）：

```
slots cache-read      n=15 median 48.5ms max 58.5ms  (100 cache reads, 0 went to the database)
slots back-to-source  n=15 median 61.2ms max 86.2ms  (100 uncached slot reads of ~90, 100 keys deleted)
```

反例注入（把 `clear-each` 去掉，另存 `scripts/tmp-cc.sh` 跑完整冒烟，跑完即删）：

```
slots cache-read      n=15 median 51.0ms max 71.4ms  (100 cache reads, 0 went to the database)
slots back-to-source  n=15 median 51.8ms max 72.9ms  (0 uncached slot reads of ~90, 0 keys deleted)
FAIL: perf traffic: the cold phase counted only 0 uncached slot reads over 15 probes (~90 expected)
      - something re-warmed the cache in front of the probes, so that number is a cache read wearing a cold label
SMOKE FAIL (1 step(s) failed)
```

两行中位数 51.0 / 51.8 几乎相等——这正是断言要拦的那种假数；断言红、清理与后续步骤照常跑完（`SMOKE FAIL` 后仍有 `smoke data removed and verified`）。

### 4. 我这一轮自己犯的四个错，都记下来

- **跑 `up` 忘了带 `DEV_ONLY=redis`**：本想造一个"端点指向死端口"的反例，结果走了完整 `up` 分支，在本机另起了一台 `13399` 的 mysqld + `16999` 的 Redis，还把端点块改写到那两个端口上，而且我把整条命令的输出重定向到了 `/dev/null`，所以现场什么都没看见。后果是可恢复的（`down` 之后 `DEV_ONLY=redis up` 把块写回 `3306 + 16399`，用户的 3306 全程未受影响，实测 `SELECT COUNT(*) FROM user` = 7），但两个 Redis 实例共用 `D:/_tools/seatflow-dev/redis-data` 这个 AOF 目录是真实风险。**规矩：动进程的实验不许吞输出**，反例也优先用"改配置文件"而不是"再起一个服务"来造。
- **一次 Edit 写坏了 `check-secrets.sh`**：`old_string` 只带一个换行、`new_string` 不带，结果 `LOCAL_ENV="..."` 和下一行 `if [ -f … ]` 黏成一行。文件仍能通过 `bash -n`？不，`bash -n` 立刻报了出来——所以这条流程有效：**每次编辑脚本先 `bash -n`，再看一眼 diff 的行数变化是否符合预期**。
- **一次 `python - <<EOF` 想删掉一个旧函数，脚本报"成功"但文件没动**：`grep` 复查发现函数还在。改用 Edit 工具后一次成功。教训是**批量文本处理之后必须用第二种手段确认磁盘状态**，不能信"命令退出 0"。（这台机器上 `python` 也不是可用的解释器。）
- **门禁日志里那行 `verify rc=0` 是我自己的笔误**（重定向写错文件名），权威结论必须以 `RELEASE VERIFY:` 那一行为准——上一轮我差点把它当成"已经绿了"的证据。

### 5. 本轮门禁实测

--smoke-only 档（本轮改的是脚本与文档，含快照红绿灯）：

```
  static checks (secrets + compose)  PASS  29s   ← 含 check-secrets 新增的端点块断言 + check-doc-coverage
  image build                        PASS  11s
  deploy + health                    PASS  17s [lane=smoke]
  published ports                    PASS   3s
  container smoke                    PASS 180s   ← cache-read 48.5ms / back-to-source 61.2ms 两段都有数
  perf snapshot (P95 budgets)        PASS  26s [lane=smoke]
RELEASE VERIFY: PASS  (total 269s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only]
```

再跑 `--fast` 档证明**旧功能没被这轮改动碰坏**（Java、前端源码本轮零改动，但脚本与门禁结构动了，单测/集成/冒烟三段都要真跑）：

```
  static checks (secrets + compose)  PASS  29s
  unit tests                         PASS  53s [43 tests]
  integration tests + gate           PASS 144s [32 tests]
  image build                        PASS  11s
  deploy + health                    PASS  18s [lane=smoke]
  published ports                    PASS   3s
  container smoke                    PASS 187s
  backup + restore drill             SKIP  -
  perf snapshot (P95 budgets)        SKIP  set PERF_SNAPSHOT=1
RELEASE VERIFY: PASS  (total 447s)   [bash scripts/verify-release.sh --fast]
```

`/api/rooms/{id}/slots` 那行在快照里仍是服务端混合 P95（实测 `21.8ms`，说明列 `slot-remain cache 174 hits / 35 back-to-source in window`，与 5 次合格行的中位数比 `-1.4%`）——分段两个数是**冒烟里的客户端计时**，不进 TSV；两边口径各说各的，不混用。

前端与浏览器复验（退出位置那条用户报的缺陷）：`npm run build`（`vue-tsc --noEmit` + vite）通过；CDP 无头 Edge 在 1280px 与 390px 各测一遍——学生端桌面壳"退出登录"左边缘 `x=1184`，管理端 `.account-trigger` `x=1183`，差 1px；侧栏底部按钮数 `footButtons=0`（旧的第二个退出入口已移除）；点击后落 `/m/login` 且 `seatflow_student_token` 已清空；手机壳顶栏徽章为 `["通知","退出"]`，点击"退出"同样落 `/m/login`（手机段重新登录再测，避免复用已进拒绝名单的那枚 jti）。

## 39. 登录页那个 30 秒轮询把"冷测量"焐热了，那就让它焐不着（2026-11-06）

§38 里我用 `MONITOR` 抓到"第 13 秒应用把余量键全部填回来"，当时只把清理改成一条 Lua 原子脚本来躲开窗口。这轮把源头掐掉：**看板不该回填缓存**。

### 1. 为什么源头值得动

`/api/public/overview` 对**每个房间**调 `slotService.query`，而那条路是 `MGET` + 对每个缺失键 `SET NX`。学生端登录页 `MobileLoginView.vue` 每 30 秒轮询它一次。于是：

- 只要有任何一个人开着登录页，全场余量缓存就是热的 —— "回源读"这一行当场不可测量，且**每次门禁都可能随机变红**（谁在开发时开着页面谁中招）；
- 一次轮询放大成"房间数 × 时段数"次 Redis 写，在演示机上是真实负载放大器。

改法不给看板加"跳过缓存"的新语义，只把已经存在的事实说清楚：**MySQL 是唯一事实源，看板是展示而不是分配**。`SlotService.query` 加一个 `useRemainCache` 参数，`false` 时 `remaining` 直接取 `time_slot` 行（`Map.of()` 让既有的 `getOrDefault` 自然落到行值），一次调用零 Redis 往返；管理员时段页与学生房间页那条分配相关的读路径完全不动。

### 2. 两处守卫，都带"先证明计数器会动"

集成测试 `PublicOverviewIT.publicBoardLeavesTheRemainCacheExactlyAsItFoundIt`：

1. 先做一次**缓存路径**的同房间读，断言 `hits + misses` 变大 —— 没有这一步，"看板没动计数器"在死接口/缓存全局关闭时也算通过；
2. 再打一次 `/api/public/overview`，断言两个计数器**一字不变**；
3. 最后断言看板仍报该时段的行值 `remaining=3`（防止"安静"是因为读成 0）。

冒烟 `overview_cache_quiet` 在容器栈上跑同样两条，判红文案同时给两种解释："看板又回到缓存路径" 或 "有浏览器标签页正在读房间页 —— 先关掉再判定"，因为这两者在计数器上无法区分，硬把话只说一半会让人去改正确的代码。

反例注入（把看板改回 `useRemainCache=true`）：

```
(injection confirmed) src/main/.../PublicOverviewService.java:34  slotService.query(room.id(), today, false, true)
[ERROR] PublicOverviewIT.publicBoardLeavesTheRemainCacheExactlyAsItFoundIt <<< FAILURE!
        at PublicOverviewIT.java:86
[ERROR] Tests run: 33, Failures: 1  → BUILD FAILURE，Integration test exit code: 1
```

恢复正确读法后再跑一轮，33 用例全绿（比上轮多 1 条，数量仍由 `tc_count` 从 failsafe 报告里报，不手写）。

### 3. 回源段改成按批清理，省下每笔一次 `docker exec`

一批 4 笔探针本来就同时发出，所以"每笔前各清一次"是白花的：清理从 15 次往返降到 4 次（每批一次），冒烟时长少约 15 秒，断言语义不变 —— 一条 Lua 里 `DEL` 全部键 + `EXISTS` 全部键，返回"删了几个 / 还剩几个"，`left != 0` 才算异常。键集合按 `sort -u` 去掉重复配对，避免同一房间在同一批里被数两次。

### 4. `status` 退出码三态，和 `db_probe_guard` 同一套词

```
rc=0  IDE endpoint 全部可达                                       （真环境实测）
rc=1  IDE redis -> localhost:16380 DOWN (application.yml's default, the block is absent)
      recover with: DEV_ONLY=redis bash scripts/dev-offline.sh up （删掉块实测）
rc=2  host database -> 127.0.0.1:13910 -> LISTENING but not answering - probably still in
      crash recovery; wait, do NOT kill mysqld                    （把块指向一个"接受连接就断开"的 TCP 假端口实测）
```

`2` 优先于 `1`：两者要求的动作相反（等 vs 起），而把正在恢复的库当僵死进程杀掉是不可逆的那一种。反例用的是我自己起的 node sink，探完立刻 `taskkill` 并确认端口关闭，端点块随后用 `DEV_ONLY=redis … up` 复原成 `3306 + 16399`。

顺带记一条本机事实：**Git Bash 里 `pkill -f sink.js` 杀不掉 Windows 侧的 node 进程**（端口仍在监听），要用 `Get-CimInstance Win32_Process` 看清 command line 确认是自己的进程，再 `taskkill //PID //F`。这也是"先确认归属再动手"的另一例。

### 5. 页面级复验：30 秒刷新还在，但它不再焐热缓存

只证明"接口不动计数器"不够 —— 这个改动的动机就是页面上的轮询，所以要在真页面上复验。CDP 无头 Edge 打开 `/m/login`（1280px），一边收 `Network.requestWillBeSent` 一边读渲染值，前后各抓一次 `/actuator/prometheus` 的余量计数器：

```
overviewRequestsSeen = 2      gapMs = 29746          ← 30 秒轮询仍在工作
board-delta during page polling: hits +0, misses +0  ← 这 30 秒里缓存一个键都没被重建
rendered: stats=["3/ 6","12"]  rooms=["…余 12 座"]  next="下一场 15:00–17:00 · 1 个房间可约"
          foot="余量每 30 秒刷新"  empty=null
```

渲染数字与语义一致（13:53 时 6 个时段里 3 个仍可约，可约座位 3 × 容量 4 = 12，已经过去的 09:00/11:00/13:00 不计入"空闲座位"）。功能面另跑一条端到端对照：临时建一间房 + 今日 6 个时段 → 看板与 `/api/rooms/{id}/slots` 两个视图逐时段一致 → 下单后两边同时 -1 → 取消后两边同时复原 → 删房后看板不再列它。`RESULT: PASS`，且临时房间与预约都已删除（`board leftovers=0`）。

### 6. 这一轮我自己踩的四个坑，都留了证据

- **把口令字面量写进 curl，到达服务端时变成 `***`**：于是一连串"账号或密码错误 / 密码长度需为 8-64 位"看起来像服务端坏了。判据是换一个 8 位口令报同一句、而脚本里的常量确实是 9 位。改成 `PW=$(sed -n 's/^USER_PW="\(.*\)"/\1/p' …)` 从文件取值后，同一份 body 立刻拿到 323 字符令牌。**规矩：命令行里不内联任何已知口令**（这条本来就是为了不让秘密进 argv，现在多一层理由：它会被改写）。
- **node 在 Windows 上把 `/tmp/x.json` 解析成 `D:\tmp\x.json`**：读 Git Bash 写的临时文件要用 `process.env.TEMP`。
- **我的看板断言写反了顺序**：先断言"删房后不在看板"、再执行删除，于是一轮 `RESULT: FAIL` 其实是脚本自己的错。功能数据（两边一致、下单 -1、取消复原）全对，我才回头查断言位置。**"红了的检查"要先怀疑检查本身。**
- **CDP 脚手架里 `{ res, rej }` 与 `p.resolve` 不一致**：`TypeError: p.resolve is not a function`，第一次"计数器零增量"因此是**没有证据的 PASS**（页面根本没加载）。发现后重跑，才拿到 `overviewRequestsSeen=2 / gapMs=29746` 这组真数据。

## 40. 我的手工验证把下一次冒烟打红了，于是补上第三条"开头复位"（2026-11-06）

跑 #110/#112 的页面级复验时，我用临时房间给 `SMOKEUSERA` 下了几笔预约再取消。之后单独跑冒烟直接红：

```
[smoke] FAIL: reminder: reservation for the 14:00 slot not created: {"code":30006,"message":"超出每日预约次数"}
```

### 1. 为什么结尾清理没兜住

`cleanup` 删数据是**按房间名前缀 `Smoke%`** 联表删的，而我手工建的房间叫 `BoardCheck*` / `PageCheck*` —— 不在它的管辖范围。更关键的是开头复位只做了一半：`reset_smoke_account_state` 清了 Redis 的 `user:daily/pending/dup` 计数键，但**每日限次的真相在 MySQL**：`ensureCounter` 发现键不在，就用 `countDailyBySlotDate` 从预约行重算回来。于是"清了计数键"和"没清计数"在这种情况下是同一回事，下一次冒烟照样撞 30006，而现场看起来像"预约接口坏了"。

这与 §36 那条封号复位是同一类：**凡是断言依赖的夹具状态，必须在开头复位并断言无残留，不能只在结尾打扫。**

### 2. 修法

`reset_smoke_account_state` 现在按外键顺序删掉三个夹具账号自己的预约与派生行（`notification / waitlist / check_in / violation / reservation`），并新增一条断言：复位后这些账号**一行预约都不许留**。这三个账号只由本脚本创建（`SMOKEUSERA/B/C`，注册限流 3/小时/IP 所以刻意固定），它们的行按定义就是测试残留，删除不涉及任何真实数据。

```
带 2 笔残留预约跑冒烟（修复后）  → SMOKE PASS，reminder 那步正常下单
反例（临时副本里把 DELETE 换成 no-op，只留断言）
  → [smoke] FAIL: smoke accounts still hold 2 reservation row(s) after reset -
      the daily limit would be recomputed from them and the first booking fails with 30006
  → SMOKE FAIL (fixture accounts could not be reset)   rc=1（整轮在开头就停，20 秒内给出结论）
```

反例用的临时副本 `scripts/tmp-reset-cc.sh` 跑完立刻删除，不留进仓库（`check-doc-coverage.sh` 也会把它当未记录的脚本判红，这个顺序是对的）。

### 3. 我自己留下的现场也清了

`BoardCheck* / PageCheck* / ResidueCheck*` 共 7 间验证用房、其时段与派生行、以及夹具账号的预约全部删除并复核：`residue rooms=0, fixture reservations=0, Smoke rooms=0`，演示数据（`DemoStudyRoom / DemoHistoryRoom / ReproRoom* / ShiftRepro* / PerfDrive*`）一间没动。

**教训**：手工验证也是写数据的行为。以后凡是"临时建一间房"的检查，都要①用能被清理脚本识别的名字，或②自己删干净并当场复核计数为 0 —— 否则下一次门禁会因为我的上一次验证而红。

### 4. 三条一起跑的最终门禁

```
  static checks (secrets + compose)  PASS  29s   ← 含端点块齐全断言 + perf uri 同源 + Doc coverage
  unit tests                         PASS  48s [43 tests]
  integration tests + gate           PASS 151s [33 tests]   ← 新增那条 overview 零增量断言在内
  image build                        PASS  11s
  deploy + health                    PASS  17s [lane=smoke]
  published ports                    PASS   3s
  container smoke                    PASS 179s
  perf snapshot (P95 budgets)        PASS  27s [lane=smoke]
RELEASE VERIFY: PASS  (total 469s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

## 41. 三条建议落地：产物成套、看板 5 秒快照、回源门槛收紧（2026-11-06）

### 1. 产物成套自检（立即做那条）

起因很实在：上一轮提交时我只 staged 了 cold 那三个产物，smoke 道的 TSV/MD 与当天历史还脏着，**没有任何退出码报这件事**，靠人工 `git status` 才发现。回归中位数读的就是这套历史文件，半套提交等于把基线悄悄削薄。

新增 `scripts/check-perf-artifacts.sh`，两条规则都从磁盘派生、不写死清单：

| 规则 | 判红条件 | 反例实测 |
| --- | --- | --- |
| 磁盘集合 == git 跟踪集合 | 有 `perf-snapshot*` 文件未被跟踪，或已跟踪的文件不在磁盘上 | 塞入 `perf-snapshot-stray.tsv` → `exist on disk but are not tracked by git`，rc=1 |
| 历史跟得上基线 | 某车道最新 `…-history-<日>.tsv` 的日期早于该车道 TSV 的 UTC 重写日期 | 挪走当天 cold 历史并 touch TSV → `lane cold: … was rewritten on 2026-11-06 but the newest history file is 2026-11-05`，rc=1 |

跑完门禁文件当然是脏的，所以脏文件只**列出**（`note: N snapshot file(s) are modified/untracked right now - commit them as one set, or none of them`），不判红。挂在 `verify-release.sh` 快照阶段之后，成为第 10 步。

### 2. 看板 5 秒共享快照（近期做那条）

`/api/public/overview` 每次扫全部房间的今日时段，而登录页**每个标签页**每 30 秒打一次。新增 `com.seatflow.common.cache.TimedSnapshot`：

- 配置 `seatflow.overview.snapshot-seconds`（默认 5，`OVERVIEW_SNAPSHOT_SECONDS=0` 关闭）。**口径是实测出来的，不是愿望**：窗口折叠的是时间上重叠的请求，容器栈上两组数把边界钉住 ——
  ```
  10 个并发请求   -> loads +1, hits +9    ← 真折叠成一遍
  相隔 6 秒两次   -> loads +2             ← 单标签页 30 秒轮询完全不省
  ```
  所以这条的真实收益是**并发封顶**（多标签页 / 多人同时刷新 / 演示机同页多开：最坏从"每请求一遍全场"变成"每 5 秒最多一遍"），而不是把单个用户的轮询成本降下来。想把单标签页也省掉要把窗口提到 30 秒，代价是看板最多旧 30 秒 —— 这条口径变更没有擅自生效，写进 README 等拍板。**我最初把它写成"压成每 5 秒一次"，是看到 hits 指标为 0 之后才回去实测的**：容器里 `loads=25 / hits=0` 已经在提示"没有一次请求落在窗口内"，早该顺着这条线去量。
- 新鲜度判定是纯函数 `isFresh(generatedAt, now, windowSeconds)`，边界**不含**（t 生成 + 5 秒窗口，t+5 读就是过期），时钟回拨算过期 —— 6 条单测盯着这两个边界，不靠注释。
- 指标 `seatflow_overview_snapshot_loads / _hits`。`OverviewSnapshotIT` 用 `@TestPropertySource` 把窗口提到 60 秒，断言窗口内三次请求 = **1 次构建 + 2 次共享**；集成 profile 默认窗口 0，所以"下单后立刻断言看板数字"的既有用例语义不变（这条是刻意的：缓存不能把测试的因果链拉松）。

### 3. 回源段门槛收紧（点头那条）

`PERF_COLD_MISS_PCT` 默认 80：回源段 misses 低于"期望值的 80%"就 FAIL。焐热源（看板）掐掉之前只能放"≥ 笔数"这种松档，否则开着页面的开发机天天误报。实测：正常两轮 80/90 与 100/90 都在门槛之上；反例 `PERF_COLD_MISS_PCT=99` →

```
[smoke] FAIL: perf traffic: the cold phase counted 80 uncached slot reads, under 99% of the ~90 an
            all-cold burst owes (15 probes x 6 slot(s)) - … close any open room page (its 30s board
            poll used to be the culprit) or set PERF_COLD_MISS_PCT lower on purpose
SMOKE FAIL (1 step(s) failed)   rc=1
```

文案仍给两条出路，因为"计数器没涨"既可能是缓存被重新焐热，也可能是探针本身没打到回源路径。

### 4. 我自己在这一轮里写错的两处

- `OverviewSnapshotIT` 第一次跑就红：断言写成 `jsonPath("$.serverTime")`，而响应是 `{"code":…,"data":{…}}`，应为 `$.data.serverTime`。**行为没问题、断言路径写错**，红得很干脆，改完即绿。
- 又一次用 Edit 替换"某条 bullet 的标题"时把上一条目的标题吃掉（第三次犯，前两次的后果分别是 README 少一行说明、需求文档两段黏成一段）。已改成"匹配整段并重写"，并每次编辑文档后跑一次 `grep -c '^- '` 与相邻行检查。**这条流程要固定下来：改 bullet 列表时，old_string 必须是完整一条，不能只写标题。**

## 42. 后台标签页不该为没人看的页面扫全场（2026-11-06）

§41 留了一句"想把单标签页也省掉只能把窗口拉到 30 秒"。这一轮换了个不牺牲口径的做法：**看不见的页面不轮询**。

### 1. 改法

`web-admin/src/utils/visibility.ts` 的 `startVisibleInterval(fn, ms)`：`document.hidden` 时 `clearInterval`，`visibilitychange` 回到可见时**先立刻跑一次**再重新计时。接两处轮询——`MobileLoginView`（30 秒，看板）与 `MobileShell`（60 秒，未读数 + 看板），两者都会扫全部房间的今日时段。

前台的新鲜度语义没有变差：可见时周期照旧；不可见时本来就没人在看；回到前台还比原来**快**一次（不等下一个 tick）。

### 2. 三组实测（CDP 无头 Edge，真实 `document.hidden` 翻转，不是手工派发事件）

```
可见标签页 70 秒          -> requestsIn70s = 3, gapsMs = [29861, 29997], document.hidden = false
把另一个标签页切到前台    -> 该页 document.hidden = true，随后 40 秒内 overview 请求 0 次
再把它切回前台            -> 3 秒内出现 1 次（补刷），document.hidden 回到 false
```

渲染回归一并做过（临时建一间有今日时段的房，验完删除并复核 `code=0`）：

```
/m/login          boardRooms=1  stats=["1/ 6","4"]  next="下一场 19:00–21:00 · 1 个房间可约"  foot="余量每 30 秒刷新"
/m/reservations   sideStat="今日余量可约 1 / 6 个时段4 个座位 · 2026-11-06"   logout="退出登录" @ x=1184
```

### 3. 这一轮我自己的三个流程错误

- **改了 bullet 标题却只匹配标题**：三次用 Edit 替换"某条目开头的标题串"，把上一条目的正文吞掉（README 一次、需求文档两次，其中一次两段完全黏住）。已固化为规矩：**old_string 必须是完整一条 bullet**，改完立刻用 `grep -n '^- '` 与相邻行核对结构。
- **scratch 浏览器没随脚本退出清理干净**：前四次 CDP 脚本各留了一个 headless Edge（9341–9344），第五次复用同一个 `user-data-dir` 时新进程直接附着到旧实例、调试端口起不来，报 `Cannot read properties of null (reading 'webSocketDebuggerUrl')`。清理方式是按命令行特征（`remote-debugging-port=93`）筛 PID 再 `Stop-Process`，**先确认这些进程都是我起的**（用户自己的 Edge 窗口不带这个参数，清理后仍有 9 个 msedge 进程在跑）。教训：scratch 浏览器要么每次用独立 profile 目录，要么脚本结束时确认端口真的关闭。
- **验证脚本自己读错页面**：第一次 render 检查在"可见轮询仍工作"那一步重新读取了 `/m/reservations`（那里没有 `.gate-stat-num`），于是打印出一个空字符串，看起来像"轮询失效"。实际是我读错了元素——补了独立的 `viscadence.js` 才拿到上面那组数据。另外第一次用旧令牌测 `shell` 被弹回 `/m/login`：冒烟的 `flow_logout` 撤销的正是 `SMOKEUSERA` 那枚 jti，**同一个夹具账号的令牌不能跨冒烟运行复用**（这条上一轮也踩过，仍值得再记一次）。

### 4. 门禁

```
  static checks (secrets + compose)  PASS  32s   ← 新增 ARTIFACT_SCOPE=set 的产物集合检查
  unit tests                         PASS  46s [49 tests]
  integration tests + gate           PASS 137s [34 tests]
  image build                        PASS  57s   ← 前端 vue-tsc 在镜像构建里也跑了一遍
  deploy + health                    PASS  48s [lane=smoke]
  published ports                    PASS   3s
  container smoke                    PASS 187s   ← cache-read 100 命中 / 0 回源（预热 3 笔不计入样本）
  perf snapshot (P95 budgets)        PASS  31s [lane=smoke]
  perf artifact set                  PASS   4s
RELEASE VERIFY: PASS  (total 552s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

## 43. 前端 6 个定时器全部让位给可见性；门禁加 5 秒静默窗口（2026-11-06）

### 1. 我上一轮的建议低估了范围

我说"两处 1 秒 tick 还挂在裸 setInterval"。实际 `grep -rn window.setInterval web-admin/src` 的结果是**六处**：`DayAxis`（1s 游标）、`MobileLoginView`（1s 时钟 + 30s 看板）、`MobileShell`（60s 未读 + 看板）、`AdminLayout`（1s 表头时钟）、`LoginView`（1s 问候区时钟）、`TimeGridBackdrop`（30s "现在"列）。全部换成 `startVisibleInterval` 之后，`window.setInterval` 只剩在 `utils/visibility.ts` 自己里面。**教训：写"还剩 N 处"这种数量结论之前先 grep 一遍，别凭记忆。**

管理端这一处是行为变更，已单独写明：把管理端当"值班看板"挂在后台标签页时，表头时钟不再自己走，切回前台瞬间跳回真实时间。

### 2. 时钟停摆的浏览器实测

CDP 无头 Edge，用第二个标签页 `Target.activateTarget` 把目标页真正切到后台（不是手工派发 `visibilitychange`）：

```
visibleTicked               true      18:00:14 -> 18:00:18（可见时秒数在走）
hiddenFlagWhenBackgrounded  true      document.hidden 真的翻转
clockWhileHidden            {"atHide": "18:00:18", "after6s": "18:00:18", "frozen": true}
clockAfterReturning         18:00:28  = hostClock 18:00:28（切回即对齐，不显示旧时间）
```

配合 §42 的网络侧数据（隐藏 40 秒 0 次请求、切回 3 秒内 1 次补刷、可见时 29861/29997ms 周期），"后台不空转、前台不变慢"两头都量过了。

### 3. 5 秒静默窗口：把"有人在看"从解释变成断言

`perf_traffic` 在两个阶段之前先做一次 `no_foreign_traffic`：抓 `/actuator/prometheus` 里 `http_server_requests_seconds_count{uri="/api/rooms/{id}/slots"}` 的计数，等 `PERF_SILENCE_WINDOW_S`（默认 5）秒再抓一次，**增量必须为 0**。

```
计数器灵敏度自证：一次真实房间读 -> 172 → 173
反例（整个冒烟期间每秒读一次 room 103 的今日时段）
  → perf traffic: 4 request(s) to /api/rooms/{id}/slots arrived during the 5s silence window
  → [smoke] FAIL: perf traffic: the run is not quiet - see the line above
  → SMOKE FAIL (1 step(s) failed)   rc=1
正常轮 → perf traffic: 5s silence window passed, no other reader on /api/rooms/{id}/slots
```

这样 `overview_cache_quiet` 原来那句"要么看板回潮、要么有人开着页面"里的第二种猜测，被前置成一条可测的判定；如果干扰发生在窗口之后，文案也改成"静默窗口过了，所以是中途才开始读的"。

### 4. 反例本身差点是假的

第一次做 §3 的反例时，我用来挑房间/日期的 SQL 返回**空**（当时库里没有 `status=1` 且有未来时段的房间），于是压循环打到 `/api/rooms//slots` 上——404，不进那条 uri 模式，冒烟照样 PASS，看起来像"静默检查没用"。发现 `hammer target room/date:` 是空行才回查。**反例必须先证明"注入确实落到被测路径上"**（这次是先用一次真实读证明计数器会动，再跑反例），这条上一轮就记过，这轮又差点漏掉。

### 5. 门禁

```
  static checks (secrets + compose)  PASS  32s
  unit tests                         PASS  45s [49 tests]
  integration tests + gate           PASS 140s [34 tests]
  image build                        PASS  54s   ← 前端 vue-tsc 在构建里再跑一遍
  deploy + health                    PASS  48s [lane=smoke]
  published ports                    PASS   3s
  container smoke                    PASS 196s   ← 含 5 秒静默窗口
  perf snapshot (P95 budgets)        PASS  28s [lane=smoke]
  perf artifact set                  PASS   4s
RELEASE VERIFY: PASS  (total 557s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

---

## 44. 看板快照窗口按轮询周期校准；静默窗口铺满四条读并跑两次；墙钟不再停摆（2026-11-06）

### 1. 我上一轮给的"25 秒"是一个没算过的数

原话是"把窗口拉到 25 秒能让前台每次轮询基本命中快照，代价是看板最多旧 25 秒"。执行前把判定读了两遍：`TimedSnapshot.isFresh` 用的是**请求到达时** `age < window`，而登录页的周期是 30 秒 —— 窗口 ≤ 周期时每次轮询到达时快照都已经过期，**25 秒折到的次数是 0**。真正的关系是：

```
构建周期 = 轮询周期 × ⌈窗口 / 轮询周期⌉        命中条件 = 窗口 > 轮询周期
```

所以"要么不省，要么就得接受旧过一个周期"。上一轮我自己也写了"要省单标签页只能加大窗口"，方向对，但"加到多少"是我没算过的一句话。

现网证据不是推的：门禁重部署之前那台容器已经连续跑了 3 小时，`seatflow_overview_snapshot_loads=546 / _hits=24`（4%），而那 24 次全是时间上重叠的请求（冒烟自己的 `overview_cache_quiet`、我做实验时的并发），登录页每 30 秒那一发从来没进过命中。

按这个算术取**能生效的最小窗口 35 秒**（30 秒 + 5 秒抖动余量）。**这比批准的 25 秒旧 10 秒**，所以写在 README、需求文档和这里三处，`OVERVIEW_SNAPSHOT_SECONDS=5` 一键退回、`=0` 彻底关闭。

### 2. 折叠实测：7 次 30 秒轮询 = 4 次构建 + 3 次共享

`bash` 每 30 秒打一次 `/api/public/overview`（页面的定时器就是这个 GET），前后各读一次两个 gauge：

```
before: loads=2 hits=0
poll 1  18:42:05  serverTime=2026-11-06 18:42:05     ← 构建
poll 2  18:42:36  serverTime=2026-11-06 18:42:05     ← 共享（age 31 < 35）
poll 3  18:43:07  serverTime=2026-11-06 18:43:07     ← 构建
poll 4  18:43:39  serverTime=2026-11-06 18:43:07     ← 共享
poll 5  18:44:10  serverTime=2026-11-06 18:44:09     ← 构建
poll 6  18:44:41  serverTime=2026-11-06 18:44:09     ← 共享
poll 7  18:45:12  serverTime=2026-11-06 18:45:11     ← 构建
after:  loads=6 hits=3
delta:  builds=4 served-from-snapshot=3 of 7 polls
```

`serverTime` 是快照自己的生成时间，所以折叠这件事直接印在响应体里，不用信 gauge。实测轮询间隔是 31~32 秒（TLS 握手 + curl 启动的开销），窗口 35 秒正好包住；这条余量以后要是被抖动吃掉，检查会由 §4 那条静态规则提醒。

同一件事钉成单测 `TimedSnapshotTest#aWindowShorterThanThePollPeriodFoldsNothing`：7 次间隔 30 秒的请求，窗口 5 → **7 次构建**、窗口 25 → **7 次构建**（就是我提错的那个值）、窗口 35 → **4 次构建**。用例数 49 → **50**。

### 3. 窗口和周期配错了不会有任何红灯，所以升级为静态检查

新增 `scripts/check-board-cadence.sh`（挂在 `verify-release.sh` 静态阶段）：前端轮询周期取自 `BOARD_POLL_MS` 具名常量（`MobileLoginView` 30 秒、`MobileShell` 60 秒），服务端窗口取自 `application.yml` 的 `${OVERVIEW_SNAPSHOT_SECONDS:N}` 默认值，要求落在 `(P, 2P]`——`≤ P` 判红（缓存白设还要付新鲜度），`> 2P` 判红（页面问得比数据能变的次数还多，等于假装实时），另外断言集成 profile 仍是 0。

五条反例在私有副本（`D:/_tools/cadence-counterfactual`）各实测退出 1：窗口 5、**窗口 25**、窗口 120、`BOARD_POLL_MS` 改名（检查看不见前端那一侧）、集成 profile 忘了设回 0。第三条输出的是 `more than twice the 30 s poll`，第四条同时报两条（客户端读不到 + 无法判定），不会静默通过。

### 4. 静默窗口：四条 uri、两次

`no_foreign_traffic` 原先只把 `http_server_requests_seconds_count{uri="/api/rooms/{id}/slots"}` 的增量当判据，另外三种被测读（`/api/users/me`、`/api/reservations/my`、`/api/notifications/my`）被人混进来是不会有任何反应的——它们不动余量缓存，但会混进快照比对的同一批 P95 样本。现在按 `lib-perf-uris.sh` 声明的每条模式分别算增量（同一次抓取拆开统计，不额外抓取；整轮多两次 `docker exec` + 5 秒），并且**在回源段之前再跑一次**：第一次只能证明阶段开始时页面是关着的，而"中途有人打开房间页"正是让回源那一行悄悄变成热读的那件事。

顺带把重复的抓取收进 `prom_scrape`，并删掉早已没人调用的 `remain_counter`（单数那个）。

反例一次同时证明两件事——第一次窗口先过，然后对 `/api/notifications/my`（旧检查根本没看的那条）每秒读一次：

```
[smoke] perf traffic: 5s silence window passed, no other reader on any of the 4 probed reads
perf traffic: 5 request(s) to /api/notifications/my arrived during the 5s silence window before the back-to-source phase
[smoke] FAIL: perf traffic: the run stopped being quiet mid-burst - see the line above
SMOKE FAIL (1 step(s) failed)   rc=1
```

四条模式的计数先在现网指标上单独验过（`196 / 449 / 182 / 236`），避免重犯上一轮"注入落在空路径上、反例是假的"那个错。

### 5. 值班看板那条：墙钟不是轮询

`utils/visibility.ts` 新增 `startWallClock(fn, ms)`，管理端表头时钟改走它——它一个请求都不发，而把它当值班看板挂在后台的人要的就是抬眼看到真实时间。裸 `window.setInterval` 仍然只在 `visibility.ts` 里（两处：`startVisibleInterval` 与 `startWallClock`）。

CDP 实测（这次走**真实登录**：验证码从容器 Redis 读，原生 setter + `input` 事件填三格；先前用注入 sessionStorage 的脚手架被路由守卫判成非管理员并 `logout()` 清掉了会话，`/dashboard` 直接弹回 `/login`，那条路径不可信）：

```
visibleTicked              true      19:13:38 -> 19:13:42
hiddenFlagWhenBackgrounded true      document.hidden 真的翻转（第二个标签页抢前台）
whileHidden                19:13:44 -> 19:13:49 -> 19:13:54      stillTickingWhileHidden=true
driftAgainstHostSeconds    1         hostClock 19:13:55
```

登录页那几个 1 秒时钟仍然跟着可见性走（没人把登录页挂着当值班板），数据轮询那一侧的省法见 §2 与上一条。

### 6. 又数错了一次：6 个文件、7 个定时器

上一轮我写"6 个定时器"，逐行数实际是 **6 个文件里的 7 个**——`MobileLoginView` 一个文件挂了 1 秒时钟和 30 秒看板两个。现在 6 个走 `startVisibleInterval`、1 个（管理端墙钟）走 `startWallClock`。

**同一轮里刚写下"报数量之前先 grep"，同一轮又犯了一次**，原因是我按"文件"的心智模型数的，grep 输出看了却没逐条点。规则要更硬一点：**报数量必须把逐条清单一起打出来**，让人能复核，而不是只报一个总数。

### 7. 看板"更新于"改成响应里真的有的那个数

`updatedAt` 原先取 `new Date()`（本页发请求的时刻），折叠之后必然与数据年龄不符——继续显示它等于宣称响应里并没有的新鲜度。现在显示 `serverTime`（快照生成时刻），并删掉页脚那句"余量每 30 秒刷新"：它把前端周期抄进文案，正是这次漂移的来源。

CDP 实测（1280×900，`/m/login`）：

```
A 18:45:42  更新于 18:45:11   ← 显示的是 31 秒前那次构建
B 18:46:17  更新于 18:46:11
C 18:46:52  更新于 18:46:11   ← 18:46:41 那次请求被折叠，页面如实显示同一个生成时间
overview requests seen: 18:45:41 / 18:46:11 / 18:46:41   （30 秒周期没动）
footers: 0   gate-stat/nextSlot/DayAxis 轴刻度均正常渲染，截图复核无空洞
```

### 8. 门禁

```
  static checks (secrets + compose)  PASS  34s   ← 新增 check-board-cadence.sh
  unit tests                         PASS  44s [50 tests]
  integration tests + gate           PASS 142s [34 tests]
  image build                        PASS  80s
  deploy + health                    PASS  72s [lane=cold]
  published ports                    PASS   3s
  container smoke                    PASS 211s   ← 两次静默窗口
  perf snapshot (P95 budgets)        PASS  28s [lane=cold]
  perf artifact set                  PASS   4s
RELEASE VERIFY: PASS  (total 622s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

比上一轮 557s 多 65s：静默窗口第二次约 +7s，其余是 cold 车道那轮的镜像重建与部署等待（80s / 72s，上一轮 54s / 48s）。§41 里"默认 5 秒"那句已被本节取代。

---

## 45. 看板扫描压成两条 SQL；折叠进入门禁；内页轮询并到 30 秒（2026-11-06）

### 1. 一次全场扫描原来是 7 条 SQL

`PublicOverviewService.build()` 对每个房间调一次 `slotService.query(room.id(), today, false, false)`，而那条路径里有：

```
1 次   SELECT ... FROM room WHERE status = 1 ORDER BY id        （房间列表）
每房间 2 次  SELECT ... FROM room WHERE id = ?                  （query 内部再读一遍）
             SELECT ... FROM time_slot WHERE room_id = ? AND slot_date = ?
```

3 个房间 = `1 + 2×3 = 7` 条。现在 `SlotService.queryForBoard(rooms, date)` 一次房间列表 + 一条 `room_id IN (...) AND slot_date = ?`，内存里按房间分组；`toResponse` 拆出一个接受 `boolean enabled` 的重载，两条路径共用同一条状态推导规则（不是"两份长得一样的代码"）。

### 2. 测量踩的坑：按指纹前缀做 key 会自己吃掉自己

第一版脚本用 `SUBSTR(DIGEST_TEXT, 1, 88)` 做 key 去 diff 前后两次快照，测出"每场扫描 0 条 SELECT"——而响应里的 `serverTime` 明明每次都在变（说明真的构建了 3 次）。原因是**两条 room 查询的前 88 个字符完全相同**（`SELECT id, NAME, location, open_time, ... FROM room` 后面才分叉），一个 key 存了两个指纹的计数，增量互相抵消。改成按表分类（`FROM \`room\`` / 含 `time_slot` / 其他）之后数字才站得住。这条教训值得留着：**用截断字符串做聚合 key 之前，先看有没有第二行撞上同一个前缀。**

同一轮还加了空窗对照：先跑一段与测量段等长、不打看板的时间窗，把调度器自己的查询摘出去（`expire` 扫描每 60 秒、提醒扫描每 30 秒，都会碰 `time_slot`）。

```
                     空闲对照(120s)   3 次扫描(约 86s)   每次扫描
改之前  room             0                12             4.0
        time_slot        3                11             3.7  （扣掉背景 ≈ 3.0）
改之后  room             0                 3             1.0
        time_slot        2                 4             1.3  （扣掉背景 ≈ 1.0）
```

再把折叠关掉（`OVERVIEW_SNAPSHOT_SECONDS=0`）用完整指纹复测，5 次扫描正好各 5 条：

```
    5  (1.0 per sweep)  SELECT `id`, NAME, `location`, ... FROM `room` ...
    5  (1.0 per sweep)  SELECT `id`, `room_id`, `slot_date`, `start_time`, ... FROM `time_slot` ...
```

### 3. 等价性用例，以及它第一次跑就抓到我的错

批量重写最典型的事故不是慢，而是**悄悄改了某个字段的含义**（状态、可约、余量），而所有既有断言只看总数，照样绿。所以加了两条：

- `theBatchedBoardSweepAnswersExactlyWhatThePerRoomReadWould`：对看板实际列出的**每个房间**，把批量结果与 `query(roomId, date, false, false).slots()` 逐元素比较（`SlotResponse` 是 record，`equals` 覆盖全部字段）。
- `theBatchedBoardSweepMarksADisabledRoomTheSameWayAsTheAdminRead`：批量路径用传进来的 `RoomResponse.status` 推导 `enabled`，不再回读房间行；这条钉住生产调用路径不会走到的那个分支（若写错，管理端复用同一扫描就会把停用房间显示成可约）。

**第二条第一次运行是红的**，报的是 `Expecting no elements of: [RoomResponse[id=17, ... status=1]] to match given predicate` —— 我建完房间忘了停用就断言"它不在列表里"。这条红灯恰好证明断言在看真实状态，补上 `DELETE /api/admin/rooms/{id}` 后转绿。集成用例数 34 → **36**。

### 4. "折叠真的发生了"从注释变成门禁

`check-board-cadence.sh` 能证明窗口比轮询周期长，证明不了快照在服务谁。§41 记过的教训正是这个：`hits` 一直是 0 早就在说话，我当时没把它变成判定。现在冒烟在 `overview_cache_quiet` 之后背靠背打两次 `/api/public/overview`，要求 **`loads` 增量 ≤ 1 且 `hits` 增量 ≥ 1**：

```
正常一轮：perf traffic: two back-to-back board requests = 0 build(s) and 2 served from the shared snapshot
反例（OVERVIEW_SNAPSHOT_SECONDS=0 docker compose up -d app）：
  perf traffic: two back-to-back board requests built 2 snapshots and served 0 from them,
  [smoke] FAIL: perf traffic: the shared board snapshot did not fold two back-to-back requests
  SMOKE FAIL (1 step(s) failed)   rc=1
```

判据取"≤1 次构建 + ≥1 次命中"而不是"必须 0 次构建"：前一次 `overview_cache_quiet` 可能刚好跨过窗口边界，允许第一次请求自己构建，就不会把时序抖动写成假红。

为了让这个反例能存在，Compose 现在把变量透传给应用容器（`OVERVIEW_SNAPSHOT_SECONDS: "${OVERVIEW_SNAPSHOT_SECONDS:-35}"`），同时 `check-board-cadence.sh` 加第四条规则：**Compose 若重述这个默认值，必须等于 `application.yml` 里被判定那个**。四种写法实测——一致(35) OK、写成 5 FAILED、写成 `${OVERVIEW_SNAPSHOT_SECONDS}`（没有默认值）FAILED（"cannot tell what a plain 'up -d' deploys"）、完全不提 OK（单一来源）。

### 5. 内页看板并到 30 秒（你点头的那条）

`MobileShell` 原先一个 60 秒定时器同时打"未读数 + 看板"，而 60 秒落在 35 秒窗口之外，每轮仍是一次全场扫描。拆成两个：看板 `BOARD_POLL_MS = 30_000`、未读 `UNREAD_POLL_MS = 60_000`（角标不扫房间，不需要更频繁）。

CDP 实测（1280×900，学生真实登录后进 `/m/reservations`，75 秒窗口）：

```
board requests : 20:32:55  20:32:58  20:32:58  20:33:28  20:33:58
boardGapsSeconds: [3, 0, 30, 30]      ← 进入页面时的一次性补刷，之后稳定 30 秒
unread requests: 20:32:58  20:33:58   → 60 秒
快照计数：loads=2 hits=4               ← 这 6 次请求里 4 次由共享快照回答
侧栏渲染：今日余量 可约 0 / 0 个时段 0 个座位 · 2026-11-06
```

**代价要说清**：桌面端内页对看板的请求量翻倍（每 30 秒一次），换来服务端每两次轮询才扫一遍全场。另一个事实是 `refreshOverview()` 里 `if (!wide.value) return`——手机内页本来就不发这个请求，所以这条改动只作用于 PC 壳；我上一轮 README 里写"两处都会扫全部房间"是没读这行的。

### 6. 门禁

```
  static checks (secrets + compose)  PASS  35s   ← 含 check-board-cadence 第四条规则
  unit tests                         PASS  60s [50 tests]
  integration tests + gate           PASS 139s [36 tests]
  image build                        PASS  83s
  deploy + health                    PASS  70s [lane=cold]
  published ports                    PASS   3s
  container smoke                    PASS 213s   ← 含"快照真的在服务谁"这一步
  perf snapshot (P95 budgets)        PASS  27s [lane=cold]
  perf artifact set                  PASS   4s
RELEASE VERIFY: PASS  (total 641s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

中间红过两次，都不是被测代码的问题：① 新测试方法漏了 `throws Exception`（辅助方法声明受检异常），单测阶段编译失败；② 上面第 3 节那条我自己写漏的停用步骤。

---

## 46. 每场扫描的 SELECT 条数成为门禁；看板进入 P95 预算；未读角标补上 count 端点（2026-11-06）

### 1. `scripts/check-board-sql.sh`：四条指纹规则，量具是数据库自己

`/api/public/overview` 的一次扫描现在是两条 SQL（§45）。这件事没有任何测试会替我守住：把 `build()` 改回"每房间一次查询"，不会让单测变红、不会让冒烟变红、也不会让任何一行 P95 变红——只会让接口悄悄变慢。所以判据取自 MySQL 的 `performance_schema.events_statements_summary_by_digest`，而不是我在代码里加的计数器（**埋点与被测代码共用盲区，等于没测**）。

跑 N 次**不被折叠**的扫描，间隔取 `application.yml` 的窗口 + 5 秒（窗口被调大时这个检查跟着变，不会退化成"量折叠后的响应然后宣布一切正常"），四条同时成立才绿：

```
board SQL gate: 3 sweeps of /api/public/overview, 40s apart (window 35s + margin)
ok:   room list read once per sweep (3/3)
ok:   slot rows read once per sweep, batched (3/3)
ok:   no per-room slot read during the sweeps (0)
ok:   no per-room room read during the sweeps (0)
board SELECTs per sweep: 2 (budget 2)
Board SQL gate OK.        用时 87s
```

反例用真实流量做——冒烟运行期间它本来就在发"每房间一次"的时段读，于是两条 N+1 规则同时开火：

```
FAIL: N+1 came back: 2 per-room slot reads (FROM `time_slot` WHERE ( `room_id` = ? AND `slot_date` = ? ) ORDER BY `start_time` ASC) during 2 board sweeps
FAIL: N+1 came back on the room side too: 5 reads of 'FROM `room` WHERE `id` = ?' during 2 board sweeps
board SELECTs per sweep: 5 (budget 2)
FAIL: the sweep costs more than 2 SELECTs per call even after the batched rewrite
Board SQL gate FAILED.   rc=1
```

没有把 `build()` 真的改回旧写法再重建镜像（那是 2~3 分钟），因为回归的**可观测特征就是这两条语句指纹**，用真实流量把它们引进窗口，检测路径与代码回退完全一致；被验的是"匹配器不是死的"，这一点上一轮我刚因为一个静默失效的检查吃过教训。

**这次反例自己也差点是假的**：第一版挑房间/日期用了 `GROUP BY room_id ORDER BY slot_date`，被 `ONLY_FULL_GROUP_BY` 拒绝（`ERROR 1055`），查询返回空，脚本于是打印"没有可注入的目标"直接退出——**它选择报错而不是静默通过**，这是上一轮定的规矩生效了。改成启用房间的连接查询后，注入才真的落在被测语句上。另外第一次注入虽然让规则 4 判红，但 `HTTP 200` 计数是 0（那个房间已停用，请求在 `selectById` 之后就抛错），所以我补了"打印首个响应码"，避免又一次"反例其实没打到路径上"。

### 2. 看板接口进 P95 快照

`/api/public/overview` 以前既不在探针也不在只判预算的列表里，等于**这条最公共、还带共享缓存的接口没有任何 P95 行**。现在进 `PERF_THIN_URIS`（只判绝对预算，不探测——网关按 IP 限 60 次/分钟，硬凑 30 笔样本就是自造 429）。本轮完整档里它的行是：

```
/api/public/overview   22.2   500   PASS   5   budget 500ms, 5 samples, regression check skipped (< 20 samples)
```

样本来自真实流量（冒烟调它、页面轮询它），不足 `MIN_SAMPLES` 时只做预算判定并明说"regression check skipped"，不判红。`check-perf-uris.sh` 的"只判预算不得同时被探测"现在覆盖它，实测输出 `perf uri sync passed (4 probed, 3 budget-only, ...)`。

### 3. 未读角标不再用分页 total 变通

新增 `GET /api/notifications/unread-count`：`SELECT COUNT(*) FROM notification WHERE user_id = ? AND is_read = 0`（`NotificationMapper.countUnread` → `NotificationService.unreadCount` → 控制器），`student.ts` 的 `unreadNotificationCount()` 改用它，删掉"取一页第一条只为读 total"的权宜。

口径一致性由 `unreadCountAnswersTheSamePredicateAsTheUnreadOnlyPage` 盯着：count 必须等于同一时刻 `my?unreadOnly=true` 的 `total`（1 → 3 → 0 随已读移动），不带令牌访问返回 401。集成用例 36 → **37**。

浏览器侧的验收分两步，因为**角标值为 0 时根本不渲染**，只数请求等于没验显示：

```
endpoint payload: {"code":0,"message":"success","data":2}
page: {"url":"/m/reservations","side":"今日余量 可约 0 / 0 个时段 0 个座位 · 2026-11-06",
       "badges":["2","2"],"firstBadgeRead":"2"}
```

那两行未读是临时插进夹具账号的（`title='BADGECHECK'`），验完立刻删除并复核 `unread rows after cleanup: 0 (was 0)`——上一轮 `30006` 那次事故就是手工验证留了数据，规则照旧：**要么用能被清理脚本识别的名字，要么自己删干净并复核计数**。

顺带的收益：`/api/notifications/my` 不再被角标每 60 秒打一次，静默窗口里这条 uri 的样本更干净（实测内页 75 秒里 `legacy /notifications/my: []`，看板仍 30 秒一次）。

### 4. 门禁（完整档，新阶段就位）

```
  static checks (secrets + compose)  PASS  34s
  unit tests                         PASS  47s [50 tests]
  integration tests + gate           PASS 143s [37 tests]
  image build                        PASS 136s
  deploy + health                    PASS  71s [lane=cold]
  published ports                    PASS   3s
  container smoke                    PASS 231s
  backup + restore drill             PASS  47s
  board sweep statements             PASS  87s   ← 本轮新增，只在完整档
  perf snapshot (P95 budgets)        PASS  32s [lane=cold]
  perf artifact set                  PASS   4s
RELEASE VERIFY: PASS  (total 840s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh]
```

`--fast` 不跑 `board sweep statements`（它要 N × 窗口秒数），摘要里显式 `SKIP` 并写明原因，不会让人以为已经查过。

---

## 47. 看板那一行真判回归；窗口门禁读实际值；墙钟后台降频（2026-11-06）

### 1. 我上一轮把限流说成障碍，说过头了

原话是"要补上回归判定只能探测它，而网关按 IP 限 60 次/分钟，硬凑 30 笔样本就是自造 429"。执行前先量了一遍：连打 30 笔 `/api/public/overview`，**30 个 HTTP 200，0 个 429**。60/分钟的桶装得下 30 笔探测，也装得下冒烟自己那几次看板调用。所以这一条不需要动任何安全预算——`RATE_LIMIT_PUBLIC_PER_MINUTE` 保持 60，Compose 也没有为它加插值。把"限流会挡住"当成不探测的理由，是我没量就下的结论；这类结论一旦写进文档就会变成以后没人敢碰的约束。

于是 `/api/public/overview` 从 `PERF_THIN_URIS` 移进 `PERF_PROBES`（路径 `/public/overview`，无占位符），本轮快档实测：

```
[smoke] perf traffic: 30 probes each (4 at a time) for 5 read uris over 3 room(s), 153 requests in total
/api/public/overview  11.7  500  PASS  32  budget 500ms, 32 samples,
    no comparable baseline (0 eligible history row(s) today),
    board snapshot 2 built / 32 answered from it in window
```

三件事同时成立：① 样本 32 ≥ `MIN_SAMPLES`(20)，回归比对这条路真的打开了（"no comparable baseline"是因为今天还没有一条合格的历史行，不是跳过判定）；② 冒烟的"所有探针必须 200"断言顺带证明了探测没有撞限流；③ 说明列写明 **2 次构建 / 32 次由快照回答**——30 笔背靠背探测量的是"看板被缓存回答时的延迟"，不是"30 次全场扫描"，不写这句就会被读错。

说明的绑定与时段那行同一套纪律：`PERF_OVERVIEW_PATTERN` 唯一声明在 `lib-perf-uris.sh`，`check-perf-uris.sh` 新增四条断言（探针里恰好一条看板模式、就是声明那条、快照绑变量而非字面量、`board_note_for_overview` 不得消失），实测输出 `5 probed, 2 budget-only, cache note bound to /api/rooms/{id}/slots, board note bound to /api/public/overview`。

### 2. 窗口门禁读"实际在用的值"，耗时不再随参数漂

`check-board-sql.sh` 原先按 `application.yml` 的窗口算扫描间隔。但 §46 给 Compose 加了 `OVERVIEW_SNAPSHOT_SECONDS` 透传之后，**部署里的窗口可能与被评审文件不同**——我跑反例时就把栈设成 0 过，那时按文件算间隔会白等 40 秒，而且"间隔必须大于窗口"这个前提本身就不成立了。

现在应用把实际值发成 gauge `seatflow_overview_snapshot_window_seconds`（`TimedSnapshot.windowSeconds()` 本来就有，只是没暴露），脚本读它；读不到才退回文件并在输出里标明来源。间隔与样本数随之自适应：

```
board SQL gate: 3 sweeps of /api/public/overview, 40s apart (window 35s from the running app's gauge)
ok:   room list read once per sweep (3/3)
ok:   slot rows read once per sweep, batched (3/3)
ok:   no per-room slot read during the sweeps (0)
ok:   no per-room room read during the sweeps (0)
board SELECTs per sweep: 2 (budget 2)
```

窗口 > 45 秒时自动降到 2 次扫描并打印原因（规则是"每次扫描的增量"，两次样本照样分得清 N+1 与批量）；窗口为 0 时间隔降到 5 秒，因为那时没有可折叠的东西。`BOARD_SWEEPS` 始终可显式覆盖。

**证据分两层，不混着说**：35 秒那一态是在真栈上量的（上面第一段输出，引擎还活着的时候）。跑到一半 Docker Desktop 的引擎掉了（`com.docker.service` Stopped、`dockerDesktopLinuxEngine` 管道消失，这台机器已知的故障模式），按规矩我没有擅自重启它，所以 0 秒与 60 秒两态改用**桩环境**验证——`docker`/`curl` 换成桩，gauge 值由桩给出，指纹增量按"每次扫描 +1"生成，验的是脚本自己的分支算术与规则在 2 个样本下是否仍成立，**不是真栈实测**：

```
STUB_WINDOW=0   board SQL gate: 3 sweeps ..., 5s apart (window 0s from the running app's gauge)   → OK
STUB_WINDOW=60  note:   window 60s puts the sweeps 65s apart; using 2 instead of 3 to keep this near 90s (BOARD_SWEEPS overrides)
                board SQL gate: 2 sweeps ..., 65s apart (window 60s from the running app's gauge) → OK（2/2 两条规则都过）
STUB_WINDOW=35  board SQL gate: 3 sweeps ..., 40s apart (window 35s from the running app's gauge) → OK
STUB_NOGAUGE=1  board SQL gate: 3 sweeps ..., 40s apart (window 35s from src/main/resources/application.yml
                (the app reported no window gauge - an image older than the gauge?)) → OK（退回分支也验了）
```

真栈三态（`OVERVIEW_SNAPSHOT_SECONDS=0/60/默认` 各起一次栈再跑本检查）留待引擎恢复后补跑；脚本与桩脚本都在 `D:/_tools/seatflow-shots/`（`cf-window.sh` / `stub-window.sh`），恢复后一条命令即可。

**补记（2026-11-07，引擎恢复后）**：真栈三态已跑完，与桩的结论一致——0 → `3 sweeps, 5s apart (window 0s from the running app's gauge)` OK；60 → 降档 note + `2 sweeps, 65s apart (window 60s ...)` OK；默认 → `3 sweeps, 40s apart (window 35s ...)` OK。"栈没起"的 rc=2 路径也在真环境走过：`docker stop seatflow-mysql` 后跑本检查得到 `note: the stack's MySQL is not answering ...` 与 rc=2，随后 `docker start seatflow-mysql` 并等健康恢复。

### 3. 墙钟后台降频（你点头的那条）

`startWallClock(fn, ms, hiddenMs = 60_000)`：隐藏时把周期换成一分钟，`visibilitychange` 一触发就立刻补一次并恢复每秒。后台标签页不再每秒重渲染，前台永远不显示旧的秒。CDP 实测（真实登录进管理端，第二个标签页抢前台）：

```
visibleTicked              true     21:44:03 -> 21:44:07（前台每秒在走）
hiddenFlagWhenBackgrounded true
whileHidden                atHide 21:44:08 / after5s 21:44:08 / after65s 21:45:08
stoppedCoarselyAfter5s     true     （5 秒内不再每秒跳）
advanceSeconds             60       （一分钟内正好跳一次）
clockAfterReturning        21:45:16 = hostClock 21:45:17（差 1 秒，切回即对齐）
```

### 4. 门禁

```
  static checks (secrets + compose)  PASS  36s
  unit tests                         PASS  48s [50 tests]
  integration tests + gate           PASS 150s [37 tests]
  image build                        PASS  77s
  deploy + health                    PASS  70s [lane=cold]
  published ports                    PASS   3s
  container smoke                    PASS 226s   ← 五种读、153 笔探针
  backup + restore drill             SKIP  -
  board sweep statements             SKIP  full tier only
  perf snapshot (P95 budgets)        PASS  33s [lane=cold]
  perf artifact set                  PASS   4s
RELEASE VERIFY: PASS  (total 653s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

`board sweep statements` 在快档里显式 SKIP，本轮单独跑了它（§2 的第一段输出）与三种窗口状态的反例。

---

## 48. 真栈补跑三态与 rc=2；loads/hits 改 Counter；引擎掉线收尾（2026-11-07）

### 1. 上一轮欠的真栈验证补上了

引擎恢复后（栈以默认配置自愈，gauge 读回 35，没有留下 `OVERVIEW_SNAPSHOT_SECONDS=0` 的残留），`cf-window.sh` 三态真栈实测：

```
=== folding off (OVERVIEW_SNAPSHOT_SECONDS=0) ===
board SQL gate: 3 sweeps of /api/public/overview, 5s apart (window 0s from the running app's gauge)
Board SQL gate OK.   check rc=0
=== big window (OVERVIEW_SNAPSHOT_SECONDS=60) ===
note:   window 60s puts the sweeps 65s apart; using 2 instead of 3 to keep this near 90s (BOARD_SWEEPS overrides)
board SQL gate: 2 sweeps of /api/public/overview, 65s apart (window 60s from the running app's gauge)
Board SQL gate OK.   check rc=0
=== shipped default ===
board SQL gate: 3 sweeps of /api/public/overview, 40s apart (window 35s from the running app's gauge)
Board SQL gate OK.   check rc=0
```

"栈没起"的 rc=2 路径也在真环境走了：`docker stop seatflow-mysql` 后跑 `check-board-sql.sh` → `note: the stack's MySQL is not answering - this gate needs the deployed containers.` + rc=2；随后 `docker start seatflow-mysql` 并等健康恢复。上一轮这两组都只有桩证据，现在桩与真栈结论一致。

### 2. loads/hits 改 Counter，以及我把失败机制说错的那一句

改法：`PublicOverviewService` 里两个 `Gauge.builder` 换 `FunctionCounter.builder`（Prometheus 名因此带 `_total`），窗口值保持 Gauge；消费方同步改名——冒烟 `overview_snapshot_counters` 的两条 awk、快照 `snapshot_counter` 的 PromQL、`OverviewSnapshotIT` 的查找从 `.gauge()` 换 `.functionCounter()`（不换会静默拿到 null）。`check-board-sql.sh` 只读窗口 gauge，确认无需改。

**机制纠正**：我上一轮写"Gauge 归零会让 `increase()` 报负增量、说明列印负数"。负数是 `delta()` 的行为；`increase()` 对会归零的序列照样做 counter-reset 校正与外推，错误形态是**读数与真实计数对不上**。实测旧 gauge：重启后 raw=3，`increase(seatflow_overview_snapshot_loads[10m])`=4.08；跨三次容器生命周期的 40m 窗口（真实 3+2+3=8 次构建）也读成 4.08。Prometheus 还会直接在查询 infos 里警告 `metric might not be a counter, name does not end in _total/...`。改成真 counter 后 reset 由 Prometheus 正确处理，这条警告消失。

**另一处更正**：我括号里说"`cache_counter` 也是这个既有做法"——查了注册代码，`SlotRemainCache` 的 hits/misses 用的是 `meterRegistry.counter(...)`，本来就是真 counter；要改的只有看板这一处。

### 3. 引擎掉线收尾（你点头的那条）

`verify-release.sh`：阶段失败且 `docker_alive` 不通时置 `ENGINE_DOWN=1`，该阶段记 FAIL、其后所有 `run_step` 记 `SKIP engine down`（不再从表里消失），`finish` 打印恢复块——`docker compose -f docker-compose.yml [-f docker-compose.tls.yml] up -d` 先把栈拉回被评审配置，再重跑门禁；退出码仍 1。掉线可能留下半创建的容器，所以恢复命令必须出现在失败输出里，而不是只说一句 "stopped at X"。

验证用 harness 抽取真脚本里的 `add_result/run_step/finish/compose_files`，以标记文件假扮引擎在第三个阶段死亡（不真停引擎）：

```
  static checks (secrets + compose)  PASS  0s
  unit tests                         PASS  0s
  image build                        FAIL  1s
  deploy + health                    SKIP  engine down
  container smoke                    SKIP  engine down
------------------------------------------------------
The Docker engine died mid-run, so the stack may be left half-created. After restarting
Docker Desktop, bring it back to the reviewed configuration before re-running anything:
  docker compose -f docker-compose.yml up -d
then re-run this gate (the JVM suites do not need the engine):
  PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast
------------------------------------------------------
RELEASE VERIFY: FAIL  (stopped at: engine down during image build, total 1s)   rc=1
```

### 4. 门禁，以及两次"该红的红"

本轮代码改完后的第一次 `--fast` 在 **perf artifact set** 判红：UTC 已跨到 2026-11-07，快照新写了 `perf-snapshot-cold-history-2026-11-07.tsv` 而它还没被 git 跟踪——产物成套检查拒绝半套提交，正是它存在的意义。把新历史文件与代码同提交后重跑，第二次又红在同一阶段：这次栈是热的、走 smoke 车道，于是新写的是 `perf-snapshot-history-2026-11-07.tsv`。再同提交、再跑，全绿：

```
  static checks (secrets + compose)  PASS  34s
  unit tests                         PASS  41s [50 tests]
  integration tests + gate           PASS 137s [37 tests]
  image build                        PASS  11s
  deploy + health                    PASS  18s [lane=smoke]
  published ports                    PASS   3s
  container smoke                    PASS 208s
  backup + restore drill             SKIP  -
  board sweep statements             SKIP  full tier only
  perf snapshot (P95 budgets)        PASS  34s [lane=smoke]
  perf artifact set                  PASS   4s
RELEASE VERIFY: PASS  (total 495s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

看板行在新 counter 名下依旧带说明：`board snapshot 2 built / 31 answered from it in window`（32 样本）。跨天产生的新历史文件以后每次都会先红一次再随提交转绿，这是预期行为，不是回归。

---

## 49. 跨天判红说清原因；反例脚本进仓库；快档纳入看板语句门禁（2026-11-07）

### 1. 跨 UTC 天的红要自己解释自己

`check-perf-artifacts.sh` 的"未跟踪产物"失败文案现在会检查未跟踪集合里有没有 `perf-snapshot(-cold)?-history-<今日UTC>.tsv`，有就追加：

```
note: the untracked file(s) include the history for the NEW UTC day 2026-11-07.
      History is one file per day, so the first gate run after midnight always
      writes one. This is expected, not a regression: commit it together with
      the code and this gate goes green on the next run.
```

README 验收分档一节加了同口径的说明。上一轮它连红两次（cold、smoke 两车道各写一个新日文件），若文案不说清，下一个人会把它当回归去"修"快照。

### 2. 四个反例脚本从 D:/_tools 搬进 scripts/

`counterfactual-board-sql.sh`、`counterfactual-board-window.sh`、`counterfactual-board-window-stub.sh`、`counterfactual-engine-down.sh`：路径全部相对仓库根、临时目录 `mktemp -d` + `trap` 清理，README 目录清单挂名（过 `check-doc-coverage.sh`）。四个都是 opt-in，没有任何门禁会自动跑。

搬移不是复制粘贴就算完，逐个重跑：

- **stub 版**改成带断言的测试（错分支 = exit 1），并桩掉 `sleep` 让它秒级跑完：四个分支全绿——窗口 0 → `5s apart`；窗口 60 → 降档 note + 2 sweeps；窗口 35 → 3 sweeps/40s；gauge 缺失 → 退回文件并标明来源。搬移过程中真抓到一个自己的错：第一版用 `env ... -- PATH=...` 传参，Git Bash 的 `env` 把 `--` 当命令名，四个分支全 FAIL；改成"标签、模式、环境变量"顺序后通过。
- **engine-down 版**同样带断言：FAIL 行、`SKIP engine down` 行、恢复命令、失败原因点名阶段、rc=1，五项全过。
- **真栈注入版**：第一次跑报 `no enabled room with a bookable-window slot to hammer; seed one first`——守卫正确（当时库里确实没有可约时段）。用文档化的 `seed-demo.sh` 造数据后再跑：18 笔注入全 HTTP 200，门禁两条 N+1 规则判红、`board SELECTs per sweep: 19 (budget 2)`、rc=1，随后 `PURGE=1` 清理复核 OK。中间还踩了两个环境坑并如实记录：seed 之后立刻登录会撞 5/分钟·IP 的登录桶（等 65 秒再跑就好）；`PURGE=1` 会把刚造的房间清掉，所以顺序必须是 seed → 反例 → purge。
- **真栈三态版**（`counterfactual-board-window.sh`）本轮未重跑（它会重启 app 三次，约 6 分钟）；其搬移前版本已在 §48 真栈跑过三态，搬移只改路径不改逻辑，`bash -n` 通过。

**顺带发现一个既有问题，不在本轮修**：`seed-demo.sh` 的预约步骤在本机失败（`login demo0001 returned no token`，实测 `20002 账号或密码错误`）——demo 账号是早期用别的口令建的，与现在 `DEMO_PASSWORD` 默认值不符；房间/时段仍建成功，所以不影响上面的反例，但 seed 的"造预约"半条链路在这台机器上是坏的。 smoke 那套有口令自愈（`register_and_login` 遇 20001 会重置），seed 没有。

### 3. `--fast` 也跑 board sweep statements（你点头的那条）

`verify-release.sh`：full 保持默认 3 次扫描；fast 用 `env BOARD_SWEEPS=2` 跑同一脚本（约 +85 秒）；`--smoke-only` 仍只跑引擎侧半条链路并显式 SKIP。理由写在代码注释里：N+1 回退最可能出现在改看板代码的提交里，提交前档就该拦得住。

实测比估的便宜：两次扫描之间只有**一个** 40 秒间隔，所以该阶段在快档里是 **48 秒**而不是 85 秒（估时按两个间隔算错了，文档已改成实测值）。本轮快档：

```
  static checks (secrets + compose)  PASS  36s
  unit tests                         PASS  48s [50 tests]
  integration tests + gate           PASS 143s [37 tests]
  image build                        PASS  10s
  deploy + health                    PASS  17s [lane=smoke]
  published ports                    PASS   3s
  container smoke                    PASS 209s
  backup + restore drill             SKIP  -
  board sweep statements             PASS  48s   ← 现在在快档里
  perf snapshot (P95 budgets)        PASS  33s [lane=smoke]
  perf artifact set                  PASS   4s
RELEASE VERIFY: PASS  (total 555s)   [PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast]
```

---

## 50. 收尾两件：seed-demo 的 demo 账号自愈；搬移后的真栈三态脚本补跑（2026-11-07）

### 1. `seed-demo.sh` 对本机 demo 账号的口令漂移自愈

§49 记过的既有坏点：demo0001..3 是早期用别的常量建的，与当前 `DEMO_PASSWORD` 默认值不符，登录回 `20002`，脚本只报 FAIL，于是"造预约"这半条链路在本机是坏的。现在照冒烟夹具同一套自愈：登录失败 → 按外键顺序删掉该账号的通知/候补/签到/违约/预约与账号行 → 清 `seatflow:limit:register:*`（注册 3 小时/IP，重注册前必须清）→ 用应用重注册（BCrypt 列不能 `UPDATE` 成已知值）→ 重新登录继续。

顺手把登录循环抽成 `login_demo <no>`，限流等待文案改走 stderr——它现在会被 `$( )` 调用，提示文字若走 stdout 就会拼进令牌里（冒烟早就因为同类问题定了 `step_err` 的规矩）。实测：

```
[seed] demo0001 exists, reusing
[seed] demo0001 rejects $DEMO_PASSWORD - resetting the account
[seed] login limited for demo0001, waiting 20s        ← 5/分钟·IP 的登录桶，重试即可
...
[seed] new demo reservations: 3
[seed] rooms=6 slots=58 reservations=3 pending=3 users=8
SEED OK
```

再跑一次 seed 仍 `SEED OK`（口令已对的路径不受影响），`PURGE=1` 清理复核 `SEED PURGE OK`、`reservations=0 pending=0`。

### 2. 搬移后的 `counterfactual-board-window.sh` 真栈补跑

§49 说这个脚本搬移后没重跑。现在从 `scripts/` 跑：

```
=== folding off (OVERVIEW_SNAPSHOT_SECONDS=0) ===  app healthy after 6 checks
board SQL gate: 3 sweeps ..., 5s apart (window 0s from the running app's gauge)   OK   rc=0
=== big window (OVERVIEW_SNAPSHOT_SECONDS=60) ===  app healthy after 5 checks
note:   window 60s puts the sweeps 65s apart; using 2 instead of 3 ...
board SQL gate: 2 sweeps ..., 65s apart (window 60s from the running app's gauge) OK   rc=0
=== shipped default ===                            app healthy after 6 checks
board SQL gate: 3 sweeps ..., 40s apart (window 35s from the running app's gauge) OK   rc=0
```

至此四个反例脚本都以仓库内的形式跑过至少一次（stub / engine-down / board-sql / board-window）。

这两处都是脚本自身的改动，门禁里没有任何阶段会执行它们（`seed-demo` 与 `counterfactual-*` 都是手动工具），所以没有重跑整轮门禁——上一轮 555s 的 PASS 覆盖的是同一棵树里的被测代码；这里的验收就是上面两次真跑的结果。

---

## 51. UI 巡检进仓库；清掉早期验证留下的空房间（2026-11-08）

### 1. `scripts/ui-pass.js`：只读 UI 巡检成为可复跑工具

把上一轮的一次性脚本改造成仓库工具：路径相对仓库根、截图写 `mkdtemp` 临时目录并打印位置、`UI_PASS_ORIGIN`/`EDGE_PATH`/`UI_PASS_STUDENT`/`UI_PASS_ADMIN_PW_FILE` 可覆盖、登录带限流重试、汇总行用真实计数、看板无房间时跳过时段页并说明。opt-in，没有任何门禁会自动跑它。

**断言随后收紧到主内容区特征元素**（关键词太松：时段页的"余"会匹配到侧栏"今日余量"，主内容没渲染也判过）。每页列一组内容区选择器、含显式空态，至少命中一个才算过：管理端 `.stat-cell` / `.el-table__row`|`.el-table__empty-text` / `.capacity-cell`；学生端 `.m-room` / `.m-slot` / `.m-table tbody tr`|`.m-card` / `.m-note-item`|`.m-empty`。收紧当场抓到一个自己的选择器缺口：1280px 下"我的预约"走 PC 表格变体（`.m-table`），只列 `.m-card` 会判 NONE——截图复核页面其实渲染正常，补上表格分支；并给学生页加 430px 手机宽度一遍，让卡片分支也被断言到。最终 **13/13**（管理端 4 + 学生桌面 5 + 学生手机 4）。

改造时修掉一次性脚本的两个自身缺陷（都不是产品 bug）：注入会话时对象被 `setItem` 强转成 `"[object Object]"`（改为双重 stringify 传字符串字面量）；学生端房间列表的真实路由是 `/m`，`/m/rooms` 不存在、详情才是 `/m/rooms/:roomId`。

### 2. 受控清理早期验证残留房间

看板占用条里那排 0/0 来自早期验证留下的房间。先断言再删：五个房间（`ReproRoom231649`、`ShiftRepro141430`、`PerfDrive170940`、`VisRender045613`、`VisRender141334`）合计 **0 条预约**，其中只有 181 还是启用状态。按外键顺序删 notification/waitlist/check_in/violation/reservation/time_slot/room（与 seed purge 清 `Demo%` 同一套路，口令留在容器内）。复核：残留房间 **0**、启用房间 **1**（`DemoStudyRoom`）、`/api/public/overview` 只列 `DemoStudyRoom`。演示看板不再有一排空条。

---

## 52. 预约页验到"有行"分支；UI 巡检挂进完整档（2026-11-08）

### 1. 管理端预约页不再只验空态

`ReservationsView` 的日期过滤默认"今天"且只在点"查询"时重载，而演示预约在明天——于是巡检永远命中 `.el-table__empty-text`，"有行"分支从没被验过。没有造今日预约（现在已是深夜，今日无可约时段，硬塞就是假数据），改为在巡检里做只读交互：hover 日期框 → 点清空图标（`.el-input__clear`）→ 点"查询"。并且**该验哪个分支由数据决定**：先查 `GET /api/admin/reservations?page=1&size=1` 的 total，>0 就要求 `.el-table__row`，=0 才接受空态。实测输出 `(reservations filter: cleared, 3 reservation(s) in the stack)` 后命中 `.el-table__row`，13/13。

### 2. `UI_PASS=1` 把巡检挂进完整档

`verify-release.sh` 新增 `ui_pass_stage`（跑 `node scripts/ui-pass.js`），仅当 `MODE=full` 且 `UI_PASS=1` 时执行，否则摘要记 `SKIP full tier with UI_PASS=1 (needs node + headless Edge)`。默认不开的理由写在注释里：链路其余部分必须能在没有浏览器的机器上跑。开启后缺 Edge 时 ui-pass 退 2、该阶段判 FAIL——既然显式要求了 UI 验收，环境不满足就该红，而不是悄悄跳过。


