# 会话撤销、首登强制改密与指标抓取（V2.4）验收记录

- 日期：2026-11-02
- 环境：本机 Docker Desktop 29.9.2（Compose v2，BuildKit 开启），Spring Boot 3.2.5 / JDK 21 编译到 17，MySQL 8.0 容器，Redis 7 容器，Nginx 管理端 `8081→443`（自签 TLS）
- 范围：服务端登出撤销（按 `jti`）、种子管理员首登强制改密、改密即踢下线（`token_version`）、`/actuator/prometheus` + 可选 Prometheus overlay，以及配套的迁移脚本与门禁健壮性改进

## 1. 结果一览

| 层次 | 命令 | 结果 |
| --- | --- | --- |
| 单元测试 | `mvn test` | 40 条全通过（含新增 12 条：黑名单 6、拦截器 3、令牌版本 3） |
| 集成测试（真实 MySQL + Redis） | `bash scripts/test-integration.sh` | 27 条全通过（新增登出 1 条、强制改密/踢下线 3 条） |
| 密钥/端口门禁 | `bash scripts/check-secrets.sh` | 13 项通过（新增 observability overlay 只绑回环） |
| 前端 | `npm run build`（vue-tsc + vite） | 通过，产物 1.14MB / gzip 377KB |
| 一键交付验收（发布级） | `PERF_SNAPSHOT=1 bash scripts/verify-release.sh` | **最新一轮 PASS 470s，9 个阶段全绿**（见 §14 分步耗时；更早一轮为 367s） |
| 时刻矩阵（纯 bash） | `bash scripts/test-slot-window.sh` | PASS 1792 例 / 5.7s；`SWEEP=fast` 220 例 / 1.3s，已挂进门禁静态阶段 |
| 提交前档 | `PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast` | PASS 292s（快照 3 测 1 SKIP） |
| 压测回归 | `bash scripts/run-jmeter.sh` ×2 | 3670ms（建基线）→ 3386ms（对中位数判 PASS），零超卖 |
| 容器冒烟（完整档） | `bash scripts/smoke-container.sh` | PASS，七条链路 + 网关头 + 指标抓取 |
| 浏览器验收 | 管理端 8081 | 强制改密、改密后重登、登出撤销全部通过（见 §5） |

`--fast` 分步耗时（早期一轮）：静态 7s、单测 40s、集成+门禁 106s、镜像构建 12s（app/admin 拆分后命中缓存）、部署+健康 16s、端口断言 1s、容器冒烟 91s，备份演练按 fast 档跳过。

## 2. 服务端登出撤销

`POST /api/auth/logout` 把当前令牌的 `jti` 写入 `seatflow:token:blacklist:{jti}`，值为 userId，TTL 取剩余有效期、下限 5 分钟；`AuthInterceptor` 在验签之后、写入 `UserContext` 之前查名单，命中返回 10002。没有 `jti` 的令牌直接拒绝（无法被撤销）。Redis 读不到名单时抛 50002 而不是返回 false——**拒绝放行**，代价是 Redis 故障期间已认证请求返回 503，与"Redis 挂了预约本来也做不了"的影响面一致。

冒烟实测：`logout: deny entry seatflow:token:blacklist:f1396d2d-… TTL=7159s, revoked token refused, other session still valid`。集成测试额外断言"删掉 deny 键后同一令牌重新可用"，用来证明撤销只由这个键承载、而不是藏在数据库里的某个状态。

## 3. 首登强制改密与改密踢下线

- `user.password_change_required`：种子管理员（`ADMIN_FORCE_PASSWORD_CHANGE`，默认 true）与被管理员重置密码的用户置 1。
- 登录仍然成功，但 JWT 带 `pwd=true` 快照；受限令牌只放行 `GET /api/users/me`、`PUT /api/users/me/password`、`POST /api/auth/logout`，其余一律 `20006`。改密后必须重新登录。
- `user.token_version` + JWT `tv`：自助改密和管理端重置都会 `token_version + 1`，拦截器逐请求比对，**该账号此前签发的所有令牌一起失效**。这是对登出黑名单的补位——黑名单按 `jti` 只能撤销"手里这一枚"，而其它会话的 `jti` 无从得知。
- 该比对直接读 MySQL 主键，没有加 Redis 缓存：缓存会在"自增提交前被并发读回旧值"的窗口里让旧令牌继续活到 TTL，安全语义不值一次主键读。升级前签发、不带 `tv` 的令牌按 0 处理，与默认值一致，不会误踢在线用户。

集成测试 `passwordChangeAndAdminResetKillEveryOtherSession` 断言：两处登录都可用 → A 改密后 **A 与 B 一起 10002**、`token_version=1` → 新密码重登恢复 → 管理员重置后旧令牌再次 10002、`token_version=2` → 临时密码登录时 `passwordChangeRequired=true`。

## 4. 指标抓取

`micrometer-registry-prometheus` + `management.endpoints.web.exposure.include` 加 `prometheus`；可选 `docker-compose.observability.yml`（Prometheus 15s 抓 `app:8080`，UI 仅 `127.0.0.1:9091`，保留 7 天）。`/actuator/**` 不经 Nginx 反代，应用也不发布宿主端口，所以对外没有新增暴露面。

实测运行镜像内抓取：`text/plain;version=0.0.4`，**83 个指标族 / 357KB**，含 `seatflow_slot_remain_cache_hits_total` 与 1587 行 `http_server_requests_seconds_bucket`。

打开 `percentiles-histogram.http.server.requests` 是必要的：默认只导出 `sum/count/max`，`histogram_quantile()` 查不到任何东西。README 因此给出 P95/QPS/5xx 的 PromQL，并由冒烟断言桶序列存在，配置被删时门禁直接变红。

## 5. 浏览器验收（管理端 8081）

自签证书会拦 `https://127.0.0.1:8081`（`ERR_CERT_AUTHORITY_INVALID`），且 in-app 浏览器逐键输入 `thisisunsafe` 不可靠，因此把 `admin` 服务临时按基础（HTTP）配置重建后验收，验完恢复 TLS overlay：

1. 数据库置 `password_change_required=1` → 登录成功但落到 `/change-password`，提示"首次登录或密码被重置后，必须设置自己的密码才能继续使用管理端"，并显示当前账号。
2. 提交改密 → 会话清除并回到 `/login`；库里 `password_change_required=0`、`token_version=1`。
3. 用新密码登录 → 直达 `/dashboard`，看板与统计口径正常。
4. 账号下拉出现"修改密码 / 退出登录"两项 → 确认退出 → 跳回 `/login`，Redis 出现 `seatflow:token:blacklist:{jti}`（TTL 7044s，值 = 管理员 id）。

工具注意：`browser-use` 的 `fill` 只改 DOM value，不触发 Element Plus 的 `input` 事件，Vue 模型仍为空，导致连续 3 次登录 400；改用原生 setter + `dispatchEvent(new Event('input',{bubbles:true}))` 后一次通过。**这是驱动方式的问题，不是应用缺陷**，但值得记下来，否则会把工具行为误判成产品 bug。

## 6. 过程中抓到并修掉的四个真问题

1. **`set -o pipefail` + `grep -q` 在大输入上假红**：冒烟对 357KB 抓取结果做 `printf '%s' "$body" | grep -q …`，`grep -q` 命中即退出、`printf` 被 SIGPIPE 打成 141，pipefail 把整条管道判为失败——**匹配成功却报 FAIL**。用真实抓取内容复现：`pipe|grep -q rc=141`、`herestring rc=0`。改为 herestring（`grep -q pat <<<"$body"`）。同时修掉 `backup-mysql.sh` 里同一形态的锚点检查（那里 dump 变大后会变成误报失败），改用 `grep -c` 计数。
2. **`@SpringBootTest` 默认关闭指标导出**：`/actuator/prometheus` 在 MockMvc 里必然 404（条件报告写明 `@ConditionalOnEnabledMetricsExport … considered false`），试了两种属性也没打开。结论是这条**不该用 MockMvc 断言**，改到容器冒烟里跑真实镜像；已撤回那条 IT，没有留下一个"靠属性硬凑绿"的测试。
3. **迁移脚本回读为 0 的矛盾**：首次真实运行时 `ALTER + UPDATE` 之后计数打印 0，而随后冒烟确实遇到强制改密。用一次性 scratch 库复跑同一段代码，UPDATE 与回读都正常，无法复现原现场；因此把脚本改成"逐列幂等补列 + 回读校验 + 必要时重放 UPDATE + 不一致就 FAIL 退出"，不再打印一个可能误导的信息性计数。
4. **Docker 引擎在镜像构建期被打死两次**（`docker ps/version/info` 全部超时，杀残留 compose/buildx 客户端进程无效，只有客户端侧 `compose config` 能用）。门禁原本会静默挂 20 分钟：现在每个引擎动作都有超时与存活探测，`ENGINE_TIMEOUT=1` 实测 12 秒内失败并给出"引擎无响应，需重启 Docker Desktop"的正确诊断；app/admin 拆成两次构建。另外把集成测试临时端口的等待从 15s 提到 60s（连跑两次验收时 15s 会误判"端口被占用"）。

## 7. 两次"每请求读"的开销实测（对应"近期做 ③"）

| 测量 | 方法 | 结果 |
| --- | --- | --- |
| Redis GET（登出黑名单） | 容器内 `redis-cli --latency` 采样 95 次 | min 0 / max 1 / **avg 0.45ms** |
| MySQL 主键读（`token_version`） | 同一 `mysql` 会话内连续 300 次 `SELECT token_version FROM user WHERE id=1` | 总 1298ms，**约 4.3ms/次**（含客户端解析打印，是上界） |
| 已认证读接口端到端 | 打 25 次 `GET /api/users/me` 后查 Prometheus `histogram_quantile(0.95, ...{uri="/api/users/me"}[5m])` | **P95 27.3ms** |
| 预约压测回归 | `bash scripts/run-jmeter.sh`（200 线程/50 席位，同历史拓扑） | 成功 50、`409` 150、DB 预约 50、DB/Redis 余量 0、**零超卖**，**P95 3437ms** |

结论：两次读合计约 4.8ms，落在 27.3ms 的已认证读接口底噪里；预约 P95 3437ms 与加这两次读之前的基线 3327ms（历史区间 3.3~4.3s）同档，**没有可测出的退化**，因此不做"合并成一次用户态查询"的优化。真正的瓶颈仍是同一 `time_slot.remaining` 行的串行事务，与 V1.7 审计结论一致。

顺带确认的两件事：Prometheus target `app:8080` 状态 `up`、单次抓取 103ms、UI 只在 `127.0.0.1:9091`（AC-37 的 target 断言补齐）；`rate()` 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`（一开始误以为查询写错），已在 README 注明。

## 8. 收尾轮：白名单收口、性能红绿灯、端口断言修正

- **白名单收口**：`AuthInterceptor` 的受限令牌白名单由 if 链改为常量 `SELF_SERVICE_WHITELIST`，并加漂移防护单测钉住三条内容；集成测试补"第二张待改密令牌可以登出、且不影响另一张"。
- **性能红绿灯**：`scripts/perf-snapshot.sh` 从 Prometheus 取 per-uri P95，既比预算也比上一轮快照，产物 `docs/test-reports/perf-snapshot.{md,tsv}`。三条路径都实测过：正常 `PASS`（`/api/users/me` 19.2ms、`/api/auth/login` 222ms）→ 退出 0；`P95_BUDGET_MS=1` → `FAIL` → 退出 1；`PROM_URL` 指向不可达地址 → 退出 2。
- **压测历史可比较**：`run-jmeter.sh` 新增时间戳归档与 `perf-history.csv` 追加。归档块用 `sed` 抽出来在真实代码上跑：预置 5 份旧档 + `JMETER_ARCHIVE_KEEP=2` → 新档写入、只保留最新 2 份、CSV 表头与数据行正确。
- **端口断言修正**：`check_published_ports` 原来把任何非管理端发布端口都判红，Prometheus overlay 的 `127.0.0.1:9091` 被误判（第一次完整档就因此 FAIL）。改为只禁止**非回环**发布，并用一次性探针容器双向验证：`0.0.0.0:18099->80` 判红并指名容器，删掉后判绿。
- **踩到的两个小坑**：`for uri in $URIS` 会让 `/api/rooms/{roomId}/slots` 被花括号展开啃掉字符（改成数组）；`GET /api/reservations` 其实是 405，Micrometer 把它记到 `UNKNOWN` 标签下，所以快照里那条 NaN 是正确行为而不是查询坏了。

## 9. 收尾轮补充：快照进门禁、压测中位数回归、离盘介质复核

- **快照作为第 9 步**：`PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast` 端到端跑通，**PASS 292s**，快照阶段实测 `/api/users/me` 15.2ms、`/api/reservations` 85.0ms、`/api/auth/login` 222.6ms 全部在 500ms 预算内，`/api/rooms/{roomId}/slots` 因窗口内无样本记 SKIP（不判失败）。默认不开，`run_step` 新增 rc=99 → SKIP 的约定来区分"没数据"与"失败"。
- **压测回归判定统一到中位数**：`run-jmeter.sh` 现在把本次 P95 与前 `JMETER_REGRESSION_N`（默认 5）次同形状运行的中位数比，超过 `×(1+JMETER_REGRESSION_PCT%)`（默认 20%）即 `regression=FAIL` 并退出 1。归档+回归块用 `sed` 抽出后在临时仓库跑四种情形：无历史 → `SKIP`/0；中位数 3380、本次 3437（上限 4056）→ `PASS`/0；本次 6000 → `FAIL`/1；`JMETER_STRICT=0` → 记录但不失败/0。
- **离盘介质复核（决定 ① 走哪条分支）**：`Get-PhysicalDisk` 只有 `NVMe SAMSUNG MZVL4512HBLU-00BTW` 一块 512GB（`C:`/`D:` 是同盘两卷），`net use` 无任何映射位置，所以这台机器**当前不存在可用的离盘目标**。README 与需求文档据此改为明确声明"只承诺恢复被演练过，不承诺灾备"，并写清升级只需接上任意其它介质后设 `BACKUP_COPY_TO`。
- 顺带修掉测试脚手架自身的一个问题：验证脚本片段时必须把片段用到的**所有**变量都设齐，否则 `set -u` 会让退出码反映的是"变量未定义"而不是被测逻辑（本轮第一次测回归判定就是四个用例全返回 1，实为 `DB_COUNT` 未设）。

## 10. 收尾轮补充：真机压测历史与发布级复跑

- **中位数回归判定首次在真数据上落地**：连跑两轮 `run-jmeter.sh`（200 并发/50 席位）。第一轮 `perf-history.csv` 无历史 → `regression=SKIP` 并建立基线（P95 3670ms）；第二轮实测 P95 3386ms，对中位数 3670ms、上限 4404ms 判 `PASS`。两轮业务正确性均为 `PASS`（成功 50、409 150、DB 预约 50、DB/Redis 余量 0、零超卖），归档各一份在 `docs/test-reports/archive/`。
- **`uri=UNKNOWN` 提示**：`perf-snapshot.sh` 现在会报窗口内落到 `UNKNOWN` 的请求数。用 3 次 `GET /api/reservations`（405）实测能抓到；完整档复跑时该计数为 0，说明前端没有调用错方法。
- **发布级复跑**：`PERF_SNAPSHOT=1 bash scripts/verify-release.sh`（完整档）→ **PASS 367s，9 个阶段全绿**：静态 8s / 单测 40s / 集成+门禁 110s / 构建 14s / 部署健康 16s / 端口 3s / 冒烟 119s / 备份+恢复演练 47s / P95 快照 9s。
- 默认动作已在 README 首屏改为 `PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast`；Prometheus 不在跑时第 9 步记 SKIP，不影响红绿。

## 11. 收尾轮补充：演示栈一条命令起齐、20 并发档基线、快照不再冲掉基线

- **`scripts/up-demo.sh`**：一条命令起齐"生产 Compose + TLS + Prometheus overlay"，先起 MySQL/Redis → 跑 `migrate-db.sh` → 再起其余服务并等健康，最后打印管理端/Prometheus 地址与下一步命令。实测幂等重跑 rc=0。配套给 Prometheus 加了 `/-/ready` 健康检查（镜像内 busybox `wget` 可用），并修掉 `wait_healthy` 对"无 healthcheck 容器"的判断——`{{.State.Health.Status}}` 在 nil 上取值会让 `docker inspect` 报多行错误，原逻辑既不等于 healthy 也不匹配回退分支，误报"prometheus 不健康"。现在先问"有没有 healthcheck"，再分别按 `healthy` / `running` 判定。
- **20 并发档真机基线**：`JMETER_THREADS=20` 连跑两轮 → 1168ms（该档无历史，`SKIP`）→ 1257ms（对中位数 1168、上限 1401.6 判 `PASS`，实际 +7.6%）。同时验证分组正确：20 档不会拿 200 档的行算中位数。`perf-history.csv` 现有 4 行、两组。
- **`uri=UNKNOWN` 升级为可选告警**：默认只提示；`UNKNOWN_STRICT=1` 计入失败。实测造 2 次 405 后：默认 rc=0 并提示"2 次请求落到 uri=UNKNOWN"，strict 下 rc=1 且判定 FAIL。
- **修掉自己埋的数据完整性问题**：某轮压测后机器安静，快照 4 个 uri 全 `NaN`，而脚本照样把 `perf-snapshot.tsv` 覆写成 NaN 行——**回归基线被一次"没流量"抹掉了**。改为：单 uri 无样本沿用上一轮值并标注 `carried forward`；整轮无样本不写文件、退出码 2。两条路径都实测：`WINDOW=10s` 制造全 NaN → 提示 keeping baseline、tsv 逐字节未变、rc=2；正常窗口下部分无样本 → 该行显示 `carried forward from the previous snapshot`。
- **默认动作复跑**：`PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast` → **PASS 296s**，第 9 步实测 3 项（`/api/users/me` 15.9ms 等）、1 项 carried forward、无 breach。

## 13. 收尾轮补充：第 9 步的假警复盘与判定加固

完整档复跑时第 9 步报红：`/api/reservations 85.0ms，previous 66.0ms（+28.8%）> 20%`。复核后确认是**假警**，并顺带挖出三个真问题。

- **假警复核**：同一时间窗改查 15m → `87.2ms vs 85.0ms（+2.6%）PASS`；改查 5m → 该 uri 本轮无样本，脚本正确地以退出码 2 结束。两个对比数值本身就没有可比性：`66.0` 来自更早、样本更薄的一轮，被 `carried forward` 反复沿用后仍充当回归基线。
- **加固一：绝对预算与回归比对分档**。本机实测一轮完整冒烟每个 uri 只有 2~8 笔，一轮 JMeter 压测 39~47 笔；P95 是尾部分位数，个位数样本的估计抖动本来就大于 20%。因此绝对预算有样本即判定（几笔样本的 P95 近似"最慢那一笔"，仍能抓到接口变慢），回归比对要求本轮与基线轮都 `>= MIN_SAMPLES`（默认 20），不满足时在说明里写 `regression check skipped (< 20 samples)`，不假装判定过。
- **加固二：基线资格**。tsv 新增第 5 列 `samples`；只有上一行状态为 `PASS`/`FAIL` 且样本达标才准作基线。`carried forward`（样本记 0）、样本不足的薄行、旧 5 列格式行、损坏行一律显示 `no comparable baseline`。四条分支逐一对着活 Prometheus 验证：可信基线（20.0ms/30 样本）→ 实测 55.7ms 判 `FAIL +178.5%`（红绿灯仍可抓真回退）；其余三类 → 不比对。验证过程中还踩到一个 awk 坑：`-v` 传入的两个值只要有一边不是数字就按**字符串**比较，`"fabricated" >= "20"` 为真，导致薄行漏过门槛；统一改走 `at_least()` 先 `+0` 数值化后复测通过。
- **真问题一：uri 模板写错**。`URIS_DEFAULT` 里是 `/api/rooms/{roomId}/slots`，而 micrometer 的标签取自映射，实际值是 `/api/rooms/{id}/slots`（Prometheus `/api/v1/label/uri/values` 可直接核对）。旧写法与任何序列都不匹配，这一行永远只能是 `SKIP`——300ms 目标针对的读路径其实一直没被门禁看过。
- **真问题二：冒烟不覆盖用户端容量浏览**。容器内冒烟只打 `/api/admin/slots`，`/api/rooms/{id}/slots` 仅在 MockMvc 里测过。已在 `flow_basic` 补上预约后的浏览断言："被订的那个时段 `remaining=4`、其余五个 `remaining=5`"。反向验证过：把期望改成 9 后冒烟 rc=1 并打印 `expected one slot with remaining=4, got '1'`，然后恢复。
- **真问题三：一次性突发流量在 Prometheus 里几乎不存在**。为造样本先发了 26 笔集中请求（约 1.1s 打完），`increase(...[15m])` 只报 8；把这些请求摊到 15s 抓取间隔之外（50 笔 / 分 5 批、批间隔 3s）后同样的量报出 54。原因是计数器序列在两次抓取之间从 0 跳到 26，Prometheus 看不到这段上升。**读快照的样本列时要把这一条放在心里**：脚本自己造不出样本，样本来自真实分布的流量。
- **真问题四（完整档复跑时抓到）：冒烟在深夜必然红**。第 9 步之前先撞到了冒烟：`violation room: expected >=10 five-minute slots, got '0'`。手工复现拿到真实响应 `{"code":30014,"message":"时长、容量或起止时间不合法"}`——违约链路按"当前时间向下取整到 5 分钟栅格 + 50 分钟"生成时段，本机 23:10 之后这个窗口跨过零点，`endTime` 落到第二天，批量接口判定起止非法。提醒链路（+40 分钟）与超时链路（+30 分钟）有同一个坑，只是撞线时间更晚。
- **修法**：新增 `future_grid <step> <count>`，把"栅格、日期、可容纳槽位数"收在一处：窗口头取"至少领先 120s 的下一个整点栅格"，当天放不下 `count` 个就按当天剩余时间裁剪槽位数，连一个都放不下时整体挪到次日 `00:00` 之后再保持 120s 领先——因此窗口永远落在同一天，且窗口头永远在 1~12 分钟内（提醒链路要求 `<= 30` 分钟内命中 `reminder.beforeMinutes`）。违约链路原先靠"时段恰好在 10~25 分钟后开始"来满足"临近取消算违约"，跨零点挪到次日就不成立了，改为在该链路内临时把 `freeCancelBeforeMinutes` 提到 1440、三次取消后立即恢复并断言恢复成功（与超时链路临时借 `checkinAfterMinutes` 的既有做法一致）。
- **验证状态（如实）**：`future_grid` 的边界数学用脚本里同一份实现做了 8 个时点的逐一核对（14:07 / 22:58 / 23:12 / 23:31 / 23:48 / 23:58 / 23:59:30 / 00:00:30），所有输出都满足"同一天、领先 ≥120s、槽位数够用"；`bash -n` 通过。**跨天场景的端到端冒烟与完整档还没跑**——复跑时本机 Docker Desktop 已被关闭（引擎 socket 不存在），需要引擎起来后由 `PERF_SNAPSHOT=1 bash scripts/verify-release.sh` 补齐发布级结论。
- 退出码语义不变：`0` 全绿、`1` 超预算或真回退、`2` 不可达或整轮无样本；`P95_BUDGET_MS=1` 仍稳定判红（rc=1，4 项 breach），安静窗口仍逐字节不动 tsv。

## 14. 收尾轮补充：把"时刻"变成可测维度，阈值改为有据可依

§13 的跨零点缺陷只靠 8 个手工时点验证过，这轮把它做成有回归测试的东西。

- **抽成纯函数**：`future_grid` 从冒烟脚本移入 `scripts/lib-slot-window.sh`，签名 `future_grid <步长> <想要点数> <至少几个点> [伪造 now]`。第三个参数是关键——原语只有"想要 10 个点"，无法区分"当天只剩 6 个也够用"和"必须顺延到次日"，因为三条链路各自消费的栅格点数不同（提醒 1 个、超时 2 个、违约 4 个）。这个参数是被一次真失败逼出来的：第一版只做"整窗顺延到次日"，完整档跑到提醒链路就报 `no in-site notification row after 100s`——当时窗口被顺延到次日 00:10，比"现在"晚了约 40 分钟，而扫描只看开始前 30 分钟，断言对象直接落到了扫描窗口之外。
- **时刻矩阵**：`scripts/test-slot-window.sh` 对 22:40~00:40 逐分钟、23:55~00:05 逐 5 秒，再把同一批时刻按"昨天"跑一遍（覆盖不同星期几的日期长度），四种窗口形状共 **1792 例，5.7s 跑完**。五条不变量：头节点与 `endTime` 同一天、至少领先 120s、`head % step == 0`、`slots >=` 该链路消费数（提醒 1 / 超时 2 / 违约 4）、领先不超过**实测上限**（两天、13 秒步长扫出的最坏值：reminder 1320s@23:38、violation 1620s@23:33、expire 1020s@23:43、single 720s@23:48；上限取整档，且 reminder 的 1800s 还受产品侧 `reminder.beforeMinutes=30` 约束）。
- **反向验证（用例会红）**：两次。① 把 `slots=$(( (room - 1) / step ))` 改成 `slots=$(( room / step ))`（去掉"endTime 不能正好落在午夜"那道保护），矩阵立刻 `FAIL` 42 例并打印出错窗口，例如 `window="2026-11-03 23:10 00:00 ... 10"`——正是当初 `30014` 的形状；恢复后 `PASS`。② 我自己先写了一条"领先 ≤ `count*step+120`"的推理性断言，矩阵在 23:50 的 `single-slot-head` 上判红（实测 600s > 推出的 420s），因为跨零点顺延那支本来就会把头部推到次日零点——于是把这条换成上面实测出来的上限。**这条红的价值在于：它约束的是真实行为，不是我以为的行为。**
- **为速度重写实现**：初版矩阵 220 例要 2 分钟——瓶颈不是算法而是 fork：`date` 在本机约 200ms/次，`$(...)` 也 fork。改为 `printf %()T`（bash 内置 strftime）+ `read` 拆字段 + 参数展开取列，并在测试里用 `__future_grid_into` 直接赋值。**等价性核对**：与改写前的 `date` 版实现做 39 个午夜边界 epoch 的逐字段对比，0 差异；另实测 bash 内置 strftime 与 GNU `date` 在本机同zone同值（`+0800`），排除了时区口径漂移。
- **深夜分支不必等深夜**：冒烟违约链路新增"伪造时钟打真接口"的断言——用模拟 23:20 与 23:50 生成的两种窗口（当天裁剪、次日顺延）真调批量接口，实测 `created:6` 与 `created:10` 均通过；同一脚本另证旧形状 `23:50 -> 00:40` 返回 `{"code":30014,...}`。矩阵已挂进 `verify-release.sh` 静态阶段（`SWEEP=fast`，220 例约 1.5s），三档验收都覆盖。
- **`calibrate-perf-thresholds.sh`**：按 `threads×capacity` 分组算"偏离中位数"与"两两相差"上界，并列出快照各 uri 的实测样本数。当前读数：`20x50` 两两 ≤8.1% / 偏离中位数 ≤4.0%，`200x50` 同量级（每组仅 2 行，n=2 看不见离群值，只能当下界）；Prometheus 侧 15m 窗口实测 `/api/reservations` 15 笔、`/api/users/me` 2 笔、`/api/auth/login` 2 笔。**结论写清楚**：20% 约为实测两两噪声带的 2.5 倍、`MIN_SAMPLES=20` 在冒烟档位必然跳过回归比对——两个数从"拍的"变成"有实测但样本薄"，等每组 ≥5 行再重算；脚本只报告不判红，否则历史短的时候只会教会别人把它关掉。
- **完整档复跑（覆盖本轮全部改动）**：`PERF_SNAPSHOT=1 bash scripts/verify-release.sh` → **PASS 470s，9 个阶段全绿**：静态 31s（含 `SWEEP=fast` 时刻矩阵 220 例）/ 单测 50s / 集成+门禁 124s / 构建 22s / 部署健康 17s / 端口 3s / 冒烟 153s / 备份+恢复演练 52s / P95 快照 16s。第 9 步这次**四个 uri 全部实测到值**（`/api/users/me` 12.5ms、`/api/rooms/{id}/slots` 33.3ms、`/api/reservations` 102.9ms、`/api/auth/login` 201.0ms，`quiet=0`），都在 500ms 预算内，四项都标注 `regression check skipped (< 20 samples)`——冒烟级流量下不做回归比对，这是设计而不是遗漏；`uri=UNKNOWN` 为 0。`perf-snapshot.tsv` 已转为 6 列新格式（含 `samples` 列）。
- **发布级结论覆盖范围**：这次 470s 覆盖到 `61ef22c` 之后的三次改动（快照判定加固 + 时刻矩阵与阈值校准 + Dockerfile 去掉 syntax 指令与静态阶段矩阵接入）。上一轮 367s 的结论对应的提交已不再是他；把它当历史基线看，不要当当前发布结论。

## 15. 收尾轮补充：矩阵进门禁、尺度分开、压测后真的比对上了

- **调用点同步断言（立即做①）**：`test-slot-window.sh` 现在自己 `grep` 冒烟脚本里的 `future_grid <步长> <点数> <最少点数>` 字面量，与 `SHAPES` 双向比对：冒烟调了而矩阵没有 → 判红；矩阵标了 `source=smoke` 但已无人调用 → 判红；另外还拦住"用变量当参数"这种会悄悄绕过检查的写法。反向验证：把违约链路改成 `future_grid 300 12 6` → `FAIL the smoke calls future_grid 300 12 6, and no matrix shape covers it`；两处调用全改 → 同时报 `FAIL matrix shape "violation-late-cancel" (300 10 4) is no longer called by the smoke`；恢复后 `call-site sync: ok (3 distinct window shape(s) used by the smoke, all covered)`，`SWEEP=fast` 220 例随门禁静态阶段每档执行（本轮 `--fast` 日志可见该行；14:12 的完整档 470s 那次跑在这条断言之前，只有矩阵 220 例）。
- **压测的样本原来根本读不到（近期做②的前置）**：`run-jmeter.sh` 跑的是**宿主机上的独立 JVM**（隔离 MySQL/Redis，避免污染演示数据），而 Prometheus 只抓容器 `app:8080`——所以"压测后立刻快照"这条路径即使写了也只会 `NO DATA`。改法：`monitoring/prometheus.yml` 增加 `seatflow-app-load` 采集任务（`host.docker.internal:18082`，5s 一次），给两条序列打上 `scale=smoke / scale=load` 标签；`perf-snapshot.sh` 按 `PROM_SCALE` 过滤（默认 `smoke`），基线文件也按尺度分开（`perf-snapshot-load.tsv` vs `perf-snapshot.tsv`），**避免拿 100ms 的冒烟行去和 4000ms 的压测行互相当基线**。配置改动需重启 Prometheus 才生效（实测：未重启时 `count(...{scale="smoke"})` 为空，重启后立刻有值）。
- **我自己引入的两个坑（都靠实测暴露）**：① 拼接 selector 时漏了逗号，`{uri="/api/x"scale="smoke"}` 是不合法 PromQL，于是所有查询静默返回空 → 快照永远 `NO DATA`；手敲一条带逗号的查询拿到 `77.9 笔 / 0.42ms` 才定位到。② `set -euo pipefail` 下，未加 `|| SNAP_RC=$?` 的快照调用把它自己的退出码 2 直接变成了整条压测脚本的退出码。同类问题还有三处：MySQL 就绪检查只发 `SELECT 1`，被上一轮遗留的实例应答（改为核对 `@@port` + `@@datadir`，并处理 MySQL 回报的双反斜杠路径）；schema 导入失败被静默忽略（改为显式失败）；负载跑完之后任何一个客户端读失败会连整轮结果一起丢掉（改为标记"未能读取"并判 FAIL，绝不补 0）。另外把失败日志留在 `D:/_tools/seatflow-jmeter-failure`——正是这条改动当场抓出 `C409` 为空：20 线程 / 50 席位没有 409，属于合法值，不该当"不可用"。
- **两条尺度都真的执行过回归比对了**（此前从未发生过）：
  - 冒烟尺度：造两轮分散流量 → 快照#1 `110 笔 / 973.8ms，no comparable baseline` → 快照#2 `146 笔 / 920.1ms，previous 973.8ms (-5.5%)`，两侧样本均 ≥ `MIN_SAMPLES=20`，比对分支第一次在真实数据上跑通。
  - 压测尺度：加入 4 轮 settle（含 409 预约尝试，使热写路径的序列至少被采到两次）后，200 线程那一轮输出 `snapshot (load scale): exit 0`，`/api/users/me 35.2ms，previous 33.2ms (+6.0%)`、`50 笔`。
- **压测历史由 4 行增至 9 行，中位数门限第一次显形**：`200/50` 组现有 3670 / 3386 / 4617 / 4376 四条，median 3933.5ms、20% 上限 4720.2ms；其中 `4617ms` 那一轮被自己判了 `regression=FAIL`（对中位数 +30.9%），下一轮 `4376ms` 判 `PASS`。这既证明中位数判定在起作用，也说明 §14 里"实测噪声带 ≤8.1%"确实只是 n=2 的下界——本机单轮之间的波动可以到 30%，`JMETER_REGRESSION_PCT=20` 还需要按这几条新数据重算（脚本已就绪）。
- **冒烟/门禁的一个真实脆弱点**：`/api/auth/captcha` 有按 IP 的限流（实测连打 40 次出现 `HTTP 429`，响应体没有 `captchaId`），而 `lib-admin-auth.sh` 原来只对 `10005` 重试，于是把限流报成"你是不是在控制台改过密码"。现在 `_lib_captcha_id` 对空 id/限流退避重试（最多 4 次、间隔 15s）并打印真实响应片段；学生侧登录本来就不走验证码，不受影响。

- **本轮发布级结论仍未覆盖最后这批改动（如实说明）**：18:00 那次 `PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast` 跑完前三档全绿（静态 12s 含矩阵+同步断言 / 单测 55s / 集成 156s），**停在 `image build`：Docker 引擎无响应，门禁的存活探测 26 秒内就报 `the Docker engine is not answering ... restart Docker Desktop`**（这正是该探测存在的意义——不再静默挂 20 分钟）。因此部署/端口/冒烟/第 9 步这四档对本批改动的验证要等引擎重启后补跑；已单独验证的部分：`count(http_server_requests_seconds_count{scale="smoke"})` 返回 31 条序列 ✓、快照默认尺度过滤生效 ✓、`run-jmeter.sh` 两轮真实跑通 ✓。
- **阈值不再靠直觉，但也别拿日历当基线**：把历史攒到 9 行后用 `calibrate-perf-thresholds.sh` 按天分桶重算，结论和 §14 当时的估计不一样——同形状**当天**两跑相差 ≤10.0%，**跨天**能到 36.4%（`200x50` 从昨天的 3386ms 走到今天的 4617ms，中间代码没动）。所以 `run-jmeter.sh` 的中位数基线改为**只取当天**同形状最近 N 行，20% 阈值保持不动（脚本打印出它正好是当天噪声带的 2.0 倍），当天不足两行就 `SKIP` 并写明理由。这一改动同时消掉一类假红：本轮就出现过一次 `regression vs history: FAIL (median 3528ms of 2 run(s), limit 4233.6ms)`，比对对象是昨天的两台机器状态。
- **验证码限流退避（尚未在干净环境复验）**：`/api/auth/captcha` 确实按 IP 限流（实测连打出现 `HTTP 429`、响应无 `captchaId`），`lib-admin-auth.sh` 已加退避重试；但改完后第一次手工验证正赶上引擎卡死，`docker exec` 读 Redis 超时，登录返回 `20005 验证码错误或已过期`——这条既没证明重试有效也没证明它有问题，需在引擎稳定时重跑"先打到 429、再调 `lib_admin_login`"的确认。
- **本轮一次"自己抓自己"**：`bash -n` 直接报 `syntax error near unexpected token '('`——原因是在单引号包住的 awk 程序里写了注释 `awk's hash order`，那个撇号提前闭合了字符串。同类问题这轮还抓到两个，都是"跑起来才知道"的那种：拼接 PromQL 时漏逗号（`{uri="x"scale="smoke"}` 静默返回空）、以及在 `set -e` 里用 `cmd; RC=$?` 之外的写法收集退出码（快照的 2 直接变成压测脚本的 2）。

## 16. 收尾轮补充：新依赖自己发声，以及一条没加的档

- **第 9 步的隐藏前提被写成了显式提示**：`perf-snapshot.sh` 默认只读 `scale="smoke"` 的序列，而 `scale` 标签是这轮才加进 `monitoring/prometheus.yml` 的——已经在跑的 Prometheus 不会热加载，标签为空时第 9 步会以"没数据"的名义空转。根因还有一层：`docker compose up -d` 只比对服务定义、**不看 bind-mount 文件的内容**，所以改了 `monitoring/prometheus.yml` 也不会让容器重建——`up-demo.sh` 对 prometheus 改用 `--force-recreate`（这一条尚未在真机验证，引擎此刻仍卡死）。`verify-release.sh` 开头现在分三种情况说话：连不上（指向 `up-demo.sh`）、连得上但读不到 `scale` 标签（指向 `docker restart seatflow-prometheus`）、连得上却读不回可解析响应（直接说明"这条我判断不了原因"）。
- **这条拆分是被自己的误诊逼出来的**：第一版探测写成"连得上但没标签"就提示重启 Prometheus。实际在引擎卡死时跑了一次，`/-/ready` 仍返回 200 而查询接口为空，于是门禁把**引擎故障**报成了**配置过旧**——正好是指责错了对象。改法是要求"配置过旧"这一支必须看到 `{"status":"success"}` 才成立，否则走"读不回东西"分支。四个分支（含标签齐全时什么都不打印）用桩服务逐个实测：`good` 无输出、`stale` 提示重启、`junk` 提示判断不了、`unreachable` 指向 up-demo。
- **没有新增 `--build-only`**：核对后发现这条链路（构建→部署→端口→冒烟→快照，跳过 JVM 测试）**就是已有 `--smoke-only` 的定义**，加同义模式只会让文档翻倍。真正的缺口是"引擎被打死后没人告诉你走哪条"，所以改在两处失败出口直接把命令打出来：`require_engine` 与 `run_timeboxed` 的超时分支。实测该输出已生效（本次引擎仍卡死，门禁在 `image build` 处停下并打印 `PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only`）。
- **关于"把构建拆出去"我做了不同选择**：提议是把镜像构建从验收链路里摘出来单独跑，代价是丢掉"一条命令复现全部门禁"这个交付口径（§10 与 DoD 都依赖它）。真正的痛点是"引擎死了要等 3 分钟测试跑完才知道"，所以改成**开头一次 `docker version` 预检**：不通就直接退出，并打印重启后的补跑命令与"只跑 JVM 测试不需要引擎"的替代路径。实测引擎卡死时 `--fast` **27 秒**退出、静态阶段一行未跑（此前是同一条命令跑到 `image build` 才失败，白烧约 3.5 分钟）。构建阶段的超时上限与前后存活探测保持不变。
- **本轮的验证边界（仍然如实）**：预检、四类 Prometheus 探测分支、时刻矩阵与同步断言、快档快照判定都离线或半离线实测过；`up-demo.sh` 的 `--force-recreate` 与引擎侧四档（构建/部署/端口/冒烟/第 9 步）**尚未在本批改动下跑绿**——这台机器的引擎从 18:0x 起一直没恢复（`docker ps` 超时、9091 的端口转发也断）。两个提交停在本地。

## 17. 收尾轮补充：up-demo 自己证明"第 9 步有数据"，以及构建方式的下一步实验

- **`up-demo.sh` 之前只负责"起"，不负责"起对"**：它会 force-recreate Prometheus，但不验证 Prometheus 到底有没有把带 `scale` 标签的序列暴露出来——而那正是第 9 步唯一的读法。现在收尾时轮询 `/api/v1/label/scale/values`，最多 60s（`SCRAPE_WAIT_TRIES`），读到就打印"step 9 has a data source"，读不到就把两条自查命令打出来（`/api/v1/targets` 与 `docker logs seatflow-prometheus`）。轮询而不是立即检查是对的：标签要等**第一次抓取成功**才可查询。
- **这个检查自己先被抓到写错了**：第一版匹配的是字符串 `scale`，而 label-values 接口只返回**值**（`["load","smoke"]`），于是"标签齐全"的桩也判失败、白等 74 秒。改成匹配 `"smoke"` 后：good 分支 1 秒返回 0、empty 分支按预算返回 1。桩测试顺带把这条接口契约钉住了。
- **compose 调用不再可能永久挂起**：这台机器的引擎会在构建期间卡死，而 `docker compose up -d` 原本没有超时。新增 `compose_up`（`COMPOSE_TIMEOUT` 默认 600s），超时后区分"引擎还在但这一步太慢"与"引擎已经不该答"，后者直接说 restart Docker Desktop。用一个 `sleep 40` 的假 `docker` 实测：3 秒超时、正确报出"引擎停止响应"、rc=1。`up-demo.sh` 的引擎预检也验证过：引擎卡死时 26 秒退出，不做任何 compose 调用。
- **构建方式实验（尚未执行，引擎还死着）**：四次卡死都发生在 `docker compose build`。两个待试方向，等引擎恢复后按顺序做，并把结论补在这里：
  1. `docker buildx build --progress=plain -f docker/Dockerfile -t seatflow-app:probe .` 单独跑一次，看引擎是否同样卡死——若不复现，说明问题在 compose 的多服务构建编排，可把 `build_images()` 换成两条 buildx 调用而**保留**"一条命令复现全部"的口径；
  2. 若 buildx 也卡死，则不是调用方式问题，保持现状（预检 + 超时 + 明确指示），并把 `ENGINE_TIMEOUT` 调低到构建能在卡死前自己收尾的值。
  这一条刻意没有提前写进脚本：未跑过的代码路径比没有路径更糟。

## 12. 已知限制（如实记录）

- 登出与踢下线都以 Redis/MySQL 中的状态为准；AOF `everysec` 下最坏丢约 1 秒内的登出记录。
- 改密会把自己也踢下线（需要重新登录），这是设计而非缺陷；但没有"其它设备保持登录"的选项。
- `secrets/admin_password.txt` 会被 `scripts/lib-admin-auth.sh` 在首次强制改密时轮换覆盖；人工在控制台改密后需同步该文件或设 `ADMIN_PASSWORD`，否则脚本以明确错误退出。
- Prometheus 只抓不告警：无 Grafana 面板、无告警规则、未裁剪 `http.server.requests` 标签。
- 备份离盘目标与每日计划任务仍未落地（本机单物理盘，现状是快照不是备份）。
- 300ms P95 目标在本拓扑下依旧不可验证；本轮没有做任何性能达标声明。
