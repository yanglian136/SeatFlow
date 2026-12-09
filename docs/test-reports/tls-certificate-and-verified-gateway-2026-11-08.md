# 管理端打不开：证书到期 + 没有 SAN，以及"验证链自己关着验证"这件事

- 日期：2026-11-08（Asia/Shanghai）
- 现象：`https://127.0.0.1:8081` 在浏览器里打不开；同一段时间内 `verify-release.sh`、`smoke-container.sh`、`ui-pass.js` 全部为绿。
- 结论：不是 Vue 端坏了。是管理端网关的证书在 2026-11-01 到期，而且它从来没有 `subjectAltName`；仓库里每一处探测都把 TLS 验证关掉了，所以门禁看不见这件事。

## 1. 证据

| 事实 | 命令 | 实测 |
| --- | --- | --- |
| 服务端本身是好的 | `docker ps` | `seatflow-admin Up (healthy)`、`seatflow-app Up (healthy)`、`/` 与 `/assets/*.js` 都 200 |
| 证书只有一天有效期且已过期 | `openssl x509 -in secrets/tls/fullchain.pem -noout -dates` | `notBefore=Oct 31 14:06:00 2026 GMT` / `notAfter=Nov 1 14:06:00 2026 GMT` |
| 证书没有任何扩展（因此无 SAN） | `openssl x509 -in secrets/tls/fullchain.pem -noout -ext subjectAltName` | `No extensions in certificate` |
| 关掉忽略开关就连不上 | `curl -s https://127.0.0.1:8081/`（不加 `-k`） | `000`，`curl` 退出 60；加 `-k` 立刻 200 |
| 浏览器侧真实症状 | Qoder 内置浏览器打开 `https://127.0.0.1:8081/` | `ERR_CERT_AUTHORITY_INVALID`，停在 `chrome-error://chromewebdata/` |
| 写 `http://` 也是"打不开" | `curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8081/` | `400`（明文请求打到 443 的 TLS 监听） |
| 端口只绑回环 | `netstat -ano \| grep 8081` | `TCP 127.0.0.1:8081 LISTENING` |

浏览器现在停在 `ERR_CERT_AUTHORITY_INVALID`（根不受信），已经不再是到期或名字不匹配——这两条被这次修复消掉了；剩下的那一条需要在这台机器上一次性信任本地 CA，见 §5。

## 2. 为什么门禁一直绿

| 位置 | 怎么绕过验证的 |
| --- | --- |
| `docker-compose.tls.yml` 健康检查 | `wget --no-check-certificate` |
| `scripts/smoke-container.sh` / `scripts/seed-demo.sh` | `curl -sk` |
| `scripts/ui-pass.js` | 浏览器 `--ignore-certificate-errors` + `NODE_TLS_REJECT_UNAUTHORIZED=0` |
| `scripts/check-secrets.sh` | 只检查 Compose 挂了哪几个文件，不看文件内容 |

这就是"埋点跟被测代码共用同一个盲区等于没测"的 TLS 版本：没有任何一条命令把验证**打开**过。

## 3. 修法

1. `scripts/gen-tls.sh`（新增）：本地 CA（`secrets/tls/ca.pem`，730 天）+ 带 SAN 的服务证书（397 天，`fullchain.pem` = 证书 + CA 链）。
   - SAN = `DNS:localhost, DNS:host.docker.internal, IP:127.0.0.1, IP:0:0:0:0:0:0:0:1`。
     两个坑实测过：`IP:::1` 让 OpenSSL 3.5 报 `a2i_GENERAL_NAME:bad ip address`；Git Bash 会把 `-subj "/O=..."` 里的 `/O=` 改写成 Windows 路径，需要 `MSYS2_ARG_CONV_EXCL='*'`。
   - 幂等：只在缺失 / 无 SAN / 链不上 CA / 剩余不足 `TLS_MIN_DAYS`（默认 30 天）时重签；`--check` 只判不写；`--force` 立刻重签。
   - 397 天是故意的：浏览器对超过 398 天的服务器证书即使链可信也不认，两年期会把同样的"某天突然打不开"推到将来。
2. `scripts/check-tls.sh`（新增，在线门禁）：把验证**打开**。端口在不在 → 带 `-verify_return_error` 的握手 → 剩余天数 → SAN 是否覆盖被输入的地址 → **容器在用的那份与磁盘上那份是否同一份**（SHA256 指纹比对）→ 在加密连接上真发一次 `GET /healthz` → 顺带读一眼 Windows 用户根存储里有没有本地 CA（只提示，不改动）。
   退出码沿用 `dev-offline.sh status` 的三态：`0` 可用 / `1` 有问题 / `2` 栈没起（避免把"没启动"诊断成"坏了"）。
   这台机器的 `curl` 是 Schannel 构建，不认 `--cacert` 给的 PEM 根，所以脚本走 `openssl` CLI。
3. `scripts/check-secrets.sh` 新增第 11、12 条（静态）：证书形状（SAN / 链到 CA / 剩余 ≥30 天 / 私钥与证书匹配）；`nginx-tls.conf` 的 HSTS 不得再回到一年。
4. `web-admin/nginx-tls.conf`：`Strict-Transport-Security` 从 `max-age=31536000; includeSubDomains` 降到 `max-age=2592000`。长 pin 配本机自建 CA 只会把"证书到期"升级成"浏览器连继续访问都不给"。
5. `scripts/up-demo.sh`：碰 Docker 之前先跑 `gen-tls.sh`；**重签后 force-recreate `admin`**（单文件 bind mount 记的是创建时的 inode，实测只换文件不重建容器时浏览器仍拿到旧证书）；栈起来后跑 `check-tls.sh`，判红就退出并说明这就是打不开的原因。`TLS_DISABLE=1` 是明确逃生口。
6. `scripts/verify-release.sh`：新增 `gateway TLS (browser view)` 步骤，`rc=2` 记 SKIP，`rc=1` 判红。
7. `scripts/ui-pass.js`：新增 Node 侧带 CA 的握手预检（authorized + SAN + 剩余 ≥14 天）。功能巡检仍用忽略证书错误的浏览器（截图工具不该因为根存储状态报"页面坏了"），但证书坏了现在会在第一步就说清楚。
8. `scripts/counterfactual-tls.sh`（新增，opt-in）：把三种坏形状喂给静态门禁，要求逐个点名拒绝。
9. 第二轮（见 §5）：本机信任本地 CA；`docker-compose.tls.yml` 同时发布 `[::1]`；端口门禁改问 `docker compose config`（新增 `scripts/lib-loopback-ports.sh` + `scripts/counterfactual-loopback-port.sh`）。

## 4. 实测

证书重签并重建 `admin` 后，服务端真实指纹：

```text
subject=O=SeatFlow, CN=localhost
notAfter=Dec 10 14:34:49 2027 GMT
X509v3 Subject Alternative Name: DNS:localhost, DNS:host.docker.internal, IP Address:127.0.0.1, IP Address:0:0:0:0:0:0:0:1
```

`bash scripts/check-tls.sh`（真栈）：

```text
ok:   127.0.0.1:8081 accepts connections
ok:   the served certificate is valid for another 396 day(s)
ok:   SAN covers 127.0.0.1
ok:   SAN covers DNS:localhost
ok:   the container serves the certificate in secrets/tls/fullchain.pem
ok:   GET /healthz over verified TLS returned 200 ok
note: the browser will still warn (unknown root). To stop that, trust the local CA once:
check-tls: passed - https://127.0.0.1:8081/ verifies against secrets/tls/ca.pem   (rc=0)
```

门禁自身的三条失败路径（负例，逐条实测）：

| 注入 | 结果 |
| --- | --- |
| `CA_PEM=` 指向一把无关的 CA | `FAIL: the chain does not verify ... Verify return code: 19 (self-signed certificate in certificate chain)` + `FAIL: GET /healthz over verified TLS did not return 200 ok`，`rc=1` |
| `TLS_PORT=28443`（端口空着） | `check-tls: ... is not accepting connections - the stack is down, not broken.`，`rc=2` |
| `CA_PEM=secrets/tls/nope.pem`（根不存在） | 点名缺信任锚 + 给出 `gen-tls.sh`，`rc=2` |

`bash scripts/counterfactual-tls.sh`：

```text
ok:   expired + SAN-less leaf -> gate refused with: FAIL: ... has no usable subjectAltName (Chrome/Edge ignore CN and refuse it)
ok:   leaf expiring in 3 days -> gate refused with: FAIL: leaf expires in 2 day(s) - under the 30-day floor
ok:   leaf/key mismatch -> gate refused with: FAIL: secrets/tls/privkey.pem does not match secrets/tls/fullchain.pem
ok:   current leaf -> gate passed
counterfactual-tls: every broken shape is refused and the real pair is accepted
```

`bash scripts/check-secrets.sh` 新增段：

```text
ok:   leaf SAN covers 127.0.0.1 and localhost
ok:   leaf chains to secrets/tls/ca.pem
ok:   leaf is valid for another 396 day(s)
ok:   leaf and private key match
ok:   HSTS max-age is 2592000s (30 days or less) - a lapsed leaf stays dismissible
```

`node scripts/ui-pass.js`（13 个页面，只读）：

```text
tls: verified against the local CA, 396 day(s) left, SAN covers 127.0.0.1 + localhost
UI PASS: 13/13 pages
```

截图：`D:/_tools/seatflow-shots/tlsfix/`（管理端 4 页 + 学生端桌面 5 页 + 学生端手机 4 页）。

`bash scripts/verify-release.sh --fast`（改完 nginx 配置与 6 个脚本之后的完整快档）：

```text
  static checks (secrets + compose)  PASS  40s
  unit tests                         PASS  46s [50 tests]
  integration tests + gate           PASS  138s [37 tests]
  image build                        PASS  57s
  deploy + health                    PASS  19s [lane=smoke]
  published ports                    PASS  3s
  gateway TLS (browser view)         PASS  7s [396 day]        <- 本次新增
  container smoke                    PASS  209s
  backup + restore drill             SKIP  -
  board sweep statements             PASS  47s
  perf snapshot (P95 budgets)        SKIP  set PERF_SNAPSHOT=1
  ui pass (read-only)                SKIP  full tier with UI_PASS=1 (needs node + headless Edge)
RELEASE VERIFY: PASS  (total 569s)
```

`gateway TLS` 这一步在 `deploy + health` 之后跑，也就是它判的是"刚被重建过的那套栈现在对外提供的证书"，不是磁盘上的期望值。

## 5. 第二轮：把"打不开"的两条尾巴收掉（同日）

### 5a. 本机已信任本地 CA（§1 最后那条症状消除）

`certutil -user -addstore -f secrets\\tls\\ca.pem` 执行成功（当前用户存储，非管理员）：

```text
ROOT "受信任的根证书颁发机构"
证书 "SeatFlow Local CA" 添加到存储。
CertUtil: -addstore 命令成功完成。
```

`check-tls.sh` 的那行 note 随之变成 `ok: the local CA is trusted in the current user's root store, so the browser shows no warning`。内置浏览器实测（不是带 `--ignore-certificate-errors` 的巡检实例）：

| 地址 | 结果 |
| --- | --- |
| `https://127.0.0.1:8081/` | 打开，落地 `/login`，`document.title="SeatFlow 管理端"`，`window.isSecureContext === true` |
| `https://localhost:8081/` | 打开，同上 |

撤销方法留在 `secrets/README.md` 与 `gen-tls.sh` 输出里：`certutil -user -delstore ROOT "SeatFlow Local CA"`。

### 5b. `::1` 也发布，`localhost` 不再依赖客户端回退

上一版我写的是"`localhost` 解析到 `::1` 而端口只绑了 `127.0.0.1`，所以打不开"。**这句对浏览器是错的**：Chrome 会 Happy-Eyeballs 回退，实测 `https://localhost:8081/` 当时就打得开。真问题更窄也更值得修：`curl -6 https://[::1]:8081/healthz` 被拒（rc=7）、`curl -4` 是 200 —— **不做回退的客户端**（`curl -6`、Node 在 Windows 的默认解析顺序）看到"连接被拒"，与"服务挂了"完全无法区分。

- `docker-compose.tls.yml`：`ports: !override ["127.0.0.1:8081:443", "[::1]:8081:443"]`（仍是回环，不外网），证书 SAN 本来就含 `::1`。
- 实测：`docker ps` 显示 `127.0.0.1:8081->443/tcp, [::1]:8081->443/tcp`；`curl -6` 与 `curl -4` 均 200。
- `check-tls.sh` 新增在线判据：`[::1]:8081` 必须用**同一条验证链**答 `GET /healthz`。负例 `TLS_V6=2001:db8::1` → `FAIL: [2001:db8::1]:8081 is not published ...` + rc=1。
- 静态判据从"正则扫 YAML"换成问 Compose：新增 `scripts/lib-loopback-ports.sh` 读 `docker compose config` 每条映射的 `host_ip`。**为什么换**：覆盖式 overlay 是 `ports: !override [...]` 流式写法，行式 `- "..."` 扫描读不到它；而裸写 `:8081:443` 根本不产生 `host_ip`（那是发布到所有网卡），只查"有没有坏值"会漏。所以既看值，也比"映射条数 == 带 host_ip 的条数"。
- 反例 `scripts/counterfactual-loopback-port.sh`（只用 `docker compose config`，客户端动作，不需要引擎）：

```text
ok:   0.0.0.0:8081:443 -> refused with:  0.0.0.0
ok:   8081:443 (every interface) -> refused with:  1 mapping(s) with no host_ip, i.e. every interface
ok:   IPv4-only loopback still passes - it is not a violation, just narrower
ok:   127.0.0.1 + [::1] passes
counterfactual-loopback-port: both wide bindings are refused and loopback passes
```

写它的时候踩到自己：替换 `ports: !override ...` 整行时漏写 `!override`，Compose 把覆盖值**追加**到基础文件的映射之后，于是第 2、3 用例仍在报第 1 用例的 `0.0.0.0`（现场表现是"文件改了、结果不变"）。现在替换完先 `grep -q 'ports: !override'` 自证那个状态真的存在，再判门禁。**反例脚本必须能证明它要验的那个状态确实被造出来了**，否则它证明的是别的东西。

`check-secrets.sh` 第 3 条现在打印真实数字，而不是"看起来没坏值"：

```text
ok:   docker-compose.yml publishes only loopback (PUBLISHED=1 BOUND=1 IPS=127.0.0.1 )
ok:   docker-compose.yml + docker-compose.tls.yml publishes only loopback (PUBLISHED=2 BOUND=2 IPS=127.0.0.1 ::1 )
ok:   docker-compose.yml + docker-compose.dev.yml publishes only loopback (PUBLISHED=4 BOUND=4 IPS=127.0.0.1 )
ok:   docker-compose.yml + docker-compose.observability.yml publishes only loopback (PUBLISHED=2 BOUND=2 IPS=127.0.0.1 )
```

顺带修掉一个 `set -e` 陷阱：库函数末尾的 `cmd && var=...` 在条件为假时会让整个函数死在调用方的命令替换里（errexit 会传进子 shell），`check-secrets.sh` 因此把"没问题"报成"发现问题"、四个组合同时 FAIL。改成显式 `if` 分支后正常——这条也是"判据自己坏掉时声音像被测对象坏掉"的又一个实例。

## 6. 重跑时撞到的第三个问题：夹具自己的跨午夜 bug（与本轮改动无关）

改完端口与 TLS 后重跑 `--fast`，集成阶段红了 9 条，全部停在同一个夹具调用：

```text
AdminFlowIT.adminQueriesReservationsAndManuallyChecksIn:29->ReservationTestSupport.batchSlots:192 Status expected:<200> but was:<400>
... NotificationFlowIT / ReservationExpireIT / ReservationFlowIT / AdminOperationLogIT 同样
[ERROR] Tests run: 37, Failures: 9, Errors: 0, Skipped: 0
```

日志里的请求体与响应把原因写得很清楚：

```text
Body = {"roomId":2,"startDate":"2026-11-08","endDate":"2026-11-08","weekdays":[7],
        "startTime":"23:40","endTime":"00:10","durationMinutes":30,"capacity":5}
Body = {"code":30014,"message":"时长、容量或起止时间不合法","data":null}
```

那一轮跑在 23:30（Asia/Shanghai）。`nearStartTime()` 取 `now + 10 分钟`，守卫写的是
`if (!start.plusMinutes(30).isBefore(LocalTime.of(23,59))) throw`——`LocalTime` 会回绕，23:40 + 30 = 00:10，
而 `00:10.isBefore(23:59)` 为真，于是守卫放行，夹具把 `endTime=00:10` 发给服务端，服务端**正确地**拒了。
报错文案指向产品，真因是时钟；同一份代码在 22:51 那一轮是 37/37 全绿。

修法（按这个仓库已有的"抽成可单测纯函数"路子）：

- 新增 `src/test/java/com/seatflow/reservation/NearStartTime.java`：`from(LocalTime now)`，两个回绕判据都在——
  `end.isBefore(start)`（23:40 → 00:10）与 `start.isBefore(now)`（23:50 的 now 让 start 自己先绕到 00:00，
  那种 payload 看着合法但属于明天，而所有调用方传的是今天）。越界抛 `IllegalStateException`，消息里直接写
  "23:20 之前或 00:10 之后重跑"。
- `ReservationTestSupport.nearStartTime()` 改为委托 `NearStartTime.from(LocalTime.now(ZONE))`。
- 新增 `NearStartTimeTest`：11 条，含 23:19（末班合法，end 正好 23:59）、23:20/23:30/23:40/23:50/23:55/23:59
  六个必须拒绝的时刻、00:05 恢复合法、秒/纳秒归零，以及**全天 1440 分钟逐分钟扫描**断言"被拒的只可能是
  23:20~23:59"。实测 `tests="11" failures="0"`。
- 反例自证：把守卫退回 `if (end.isAfter(ROOM_CLOSE))`（即丢掉两个回绕判据）再跑，`Tests run: 11, Failures: 7`，
  随后 `cp` 恢复并 `grep` 确认第 34 行回到三条件版本。
- `scripts/test-integration.sh` 在起临时 MySQL/Redis 之前先算一次当前时刻并提前警告。这里又踩一个环境坑：
  **Git Bash 没有 zoneinfo，`TZ=Asia/Shanghai date +%H%M` 返回的是 UTC**（实测 1300，而宿主本地是 2100），
  照抄会把警告提前八小时；改成 `date -u -d '+8 hours' +%H%M`，实测 2100 与宿主一致。

顺带记一笔工具自伤：第一次重跑时我在门禁运行期间编辑了 `scripts/check-secrets.sh`，bash 按字节偏移增量读脚本，
偏移错位后报 `line 224: syntax error near unexpected token 'then'`，静态阶段 FAIL。停跑后 `bash -n` 与单跑都通过，
所以那一轮作废重跑。**后台任务的 "completed exit 0" 也不代表门禁通过**：我用 `(... > log; echo FINAL_RC=$? >> log)`
包了一层，最后执行的是 `echo`，任务状态永远是 0，而日志里是 `FINAL_RC=1`。判成败只读日志摘要。

## 7. 收尾这一轮的完整读数（2026-11-09 晚，引擎重启后）

中途 Docker Desktop 完全退出过一次（进程不在、`com.docker.service=Stopped`、命名 pipe 不存在），
那一刻管理端连不上是**引擎没了**，与证书无关；经用户点头后启动 Docker Desktop，容器按 restart policy
回来，`bash scripts/up-demo.sh` 一条命令把栈恢复到验收形态（rc=0，含 `gen-tls` 幂等"nothing to do"、
`check-tls` 全绿、Prometheus 标签自证）。

`PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast`：

```text
  static checks (secrets + compose)  PASS  51s
  unit tests                         PASS  45s [61 tests]      <- 50 + NearStartTimeTest 11
  integration tests + gate           PASS  160s [37 tests]
  image build                        PASS  43s
  deploy + health                    PASS  83s [lane=cold]
  published ports                    PASS  4s
  gateway TLS (browser view)         PASS  13s [396 day]
  container smoke                    PASS  226s
  backup + restore drill             SKIP  -
  board sweep statements             PASS  47s
  perf snapshot (P95 budgets)        PASS  33s [lane=cold]
  perf artifact set                  FAIL  5s   <- 见下，唯一一条，且它的修法就是本次提交
```

`perf artifact set` 的 FAIL 是它**设计内的自解释行为**：冷车道在 2026-11-09（新 UTC 天）第一次写历史，
`docs/test-reports/perf-snapshot-cold-history-2026-11-09.tsv` 还没被 git 跟踪，门禁要求"产物与代码同提交"，
并明说"这是预期，不是回归；把它和代码一起提交，下一轮就绿"。所以本轮把三个冷车道产物
（`perf-snapshot-cold.md` / `.tsv` / 新历史文件）与代码放进同一个提交，提交后复跑该门禁确认转绿。

冷车道快照判定 **PASS**（超预算或回退 0 项；新的一天没有合格历史基线，回归比对按规则跳过并写明原因）：
`/api/users/me` 24.7ms、`/api/rooms/{id}/slots` 45.4ms（157 命中 / 122 回源）、`/api/public/overview`
26.4ms（3 built / 32 answered）、`/api/notifications/my` 35.6ms，预算均 500ms。

浏览器验收（真浏览器，非忽略证书的巡检实例）：`https://localhost:8081/` 与 `https://127.0.0.1:8081/`
均落地 `/login`、`window.isSecureContext === true`、登录卡正常渲染（截图见会话）；
`node scripts/ui-pass.js` 13/13 页面，截图 `D:/_tools/seatflow-shots/tlsfix-2/`。

## 8. 第三轮（2026-11-09）：注入 Clock，跨午夜窗口从"警告"变成"不存在"

设计：主代码所有业务时间读点改走注入的 `java.time.Clock`（`config/ClockConfig` 默认
`Clock.system(Asia/Shanghai)`）；`ReservationMapper` 中**参与比较**的四处 `NOW()`（cancel / checkIn /
timeout / selectExpiredIds）改成绑定 `#{now}`，审计列的 `NOW()` 保留；JWT 签发与校验同钟
（jjwt 解析器默认用自己的系统钟，第一版漏了校验侧，偏移钟签出的令牌在真实时间里"已过期"，
29 条集成用例当场 10003——这是接线过程中抓到的第一个真坑）。集成 profile 由
`src/test/java/com/seatflow/config/TestClockConfig` 提供 `@Primary` 的**偏移**钟：把真实时间平移到
当天 `TEST_CLOCK_LOCAL_TIME`（默认 10:00），只挪小时、不冻结，所以睡眠、TTL 时长、延迟队列的
经过时间语义都不变。刻意不接注入钟的两处：限流桶（真实经过时间，且集成 profile 关限流）与
MySQL `created_at/updated_at` 的 `CURRENT_TIMESTAMP`（审计列，无业务比较）。

接线时抓到的另外两个坑都在**测试侧还在读真实钟**：`ReservationExpireIT` 用
`DATE_SUB(NOW(), …)` 和 `System.currentTimeMillis()` 造"已到期"，`AuthFlowIT` 用 `Instant.now()`
算令牌剩余秒数——偏移钟下它们分别变成"未来才到期"和负数。改成绑定 `LocalDateTime.now(clock)` /
`clock.millis()` / `clock.instant()` 后一致。

实测：

| 注入钟 | 结果 |
| --- | --- |
| 10:00（默认） | 单测 61/61；集成 `Tests run: 37, Failures: 0, Errors: 0` |
| 23:35（反例） | 集成 `Tests run: 37, Failures: 0, Errors: 9`，九条全是 `IllegalStateException: now=23:35:… a 30-minute slot starting at 23:45 would end at 00:15, past the room's 23:59 close` |

第二行就是证明：失败现在**只取决于注入钟**，与宿主墙钟无关；而默认配置把那个窗口移走了，
所以"23:20–23:59 不能跑集成"这件事对套件不再存在。`NearStartTime` 纯函数与它的 11 条单测保留
（守卫退回旧写法仍 7 条判红），`test-integration.sh` 开头改为打印本轮用的注入钟与反例设法。

## 9. 第四轮：openssl 进网关镜像，健康检查自己拒绝坏证书（含一次报数纠正）

`web-admin/Dockerfile` 加 `RUN apk add --no-cache openssl`；`docker-compose.tls.yml` 的健康检查从
`wget --no-check-certificate` 换成带 `-verify_return_error` 的 openssl 握手 + `GET /healthz`，
信任锚优先用挂载的 `ca.pem`（演示形态），没挂时退回镜像系统信任库（公网证书的正确锚）——
两条路都**做验证**，overlay 里不再有任何免检路径。

**报数纠正**：上一轮我说代价 769 KiB，那是 `apk info -s openssl` 的包自身 installed size，而且是在
同一次 `apk add` 已经把库升级完之后量的——量错了对象。真实账：base `nginx:1.27-alpine` 带
libcrypto3/libssl3 **3.3.3-r0**，`apk add openssl`（3.3.7-r2）连带把两个库升到 3.3.7-r2，
`docker history` 实测新增层 **6.76MB**（libcrypto 4.3M + libssl 0.78M + openssl 0.77M），
镜像 75.9→85.4MB（另含浮动 tag 的基础层漂移）。README 已写明这笔账与一条 revert 的退路。

**接线时踩的坑**：健康检查第一版恒红且输出为空。原因是 Compose 会对 compose 文件做变量插值，
`$CA` 被当成未定义变量替换成空串，`-CAfile` 参数凭空消失，openssl 转而用系统信任库验本地 CA，
必然失败。改成 `$$CA` 转义后存储的命令里才真的留有 `$CA`。判据：`docker inspect` 看
`Config.Healthcheck.Test` 的原文，而不是只看容器状态。

反例（真栈，换证书再换回）：

| 状态 | 容器健康 | check-tls |
| --- | --- | --- |
| 换上 archive 里那张过期无 SAN 的证书 | `unhealthy` | rc=1 |
| 换回有效证书 | `healthy` | rc=0 |

即"证书坏了"现在不需要任何人打开浏览器就会变成容器级红灯。

## 10. DayAxis 真机验收：路径已备好，行为未动

容器栈只绑回环，手机够不着；起了一条不碰容器的 dev 代理：
`NODE_EXTRA_CA_CERTS=<repo>/secrets/tls/ca.pem VITE_PROXY_TARGET=https://127.0.0.1:8081 npm run dev`
（Node 不读 Windows 证书存储，所以要显式给 CA）。实测 WLAN `10.140.102.43:5173` 的 `/m/login`
与经代理的 `/api/public/overview` 均 200。真机步骤与观察清单写进 README（点日期轴看浮层是否随
tap 打开/跟手/点空白收起/横竖屏切换后是否还在）。**拿到真机现象之前不改 `DayAxis.vue`。**

## 11. 第五轮：冻结 + 手动推进的测试钟（TEST_CLOCK_MODE=frozen）

`TestClockConfig` 现在返回 `MutableClock`（`src/test/java/com/seatflow/config/MutableClock.java`）：
`offset`（默认）= 真实时间平移到目标小时、继续走字；`frozen` = 固定在目标时刻，**只有
`advance(Duration)` 才前进**。bean 的运行类型在两种模式下都是 `MutableClock`，所以同一份用例
body 两边都能跑；`MutableClockTest` 3 条单测守住"冻结不走字 / 推进精确叠加 / withZone 保持瞬间与偏移"。

`ReservationExpireIT` 的两处 `Thread.sleep(250)` 轮询（等真实调度器轮到它）删掉，改成直接调用
调度器调的那个方法（`pollDelayQueue()` / `scanExpiredReservations()`）；第二条用例还先断言
"expire_at 在未来时扫描不动它"，再 `advance(2min)` 后断言到期——把因果写成断言而不是等运气。

诚实的读数：这条用例类在 offset 模式下原本就只花 ~1.9s（轮询往往第一轮就命中，sleep 是**潜在的
flaky 来源**而不是固定开销），frozen 模式 1.6s。所以这一轮的收益是**确定性**（不再依赖调度器
时机、能断言"未到期→推进→到期"），不是可观的提速；别把它宣传成性能优化。

实测：`TEST_CLOCK_MODE=frozen` 集成 `Tests run: 37, Failures: 0, Errors: 0`，单测 64/64
（61 + MutableClockTest 3）。

**先确认再切默认**：随后跑了一轮**完整档**（`TEST_CLOCK_MODE=frozen PERF_SNAPSHOT=1 UI_PASS=1`）：
静态 72s / 64 单测 / 37 集成 160s / 镜像 / deploy+health / 端口 / TLS 在线 / 冒烟 241s /
**备份恢复演练 48s** / 看板语句 88s（3 次扫描）/ P95 快照 33s 全 PASS——确认没有用例依赖真实
经过时间。唯一 FAIL 仍是 `perf artifact set`：新 UTC 天（2026-11-10）的 smoke 车道历史文件要与
代码同提交，属设计内行为，随提交带上。该轮停在产物门禁，ui-pass 没跑到，提交后补跑 13/13。

确认之后把 `TestClockConfig` 默认从 offset 改成 **frozen**（`TEST_CLOCK_MODE=offset` 仍可退回），
再跑默认配置快档 PASS 618s（日志里 `integration clock: mode=frozen target=10:00` 证明默认生效）
+ ui-pass 13/13。至此 CI 的集成阶段与宿主墙钟、真实经过时间都无关。

## 12. Docker Desktop 两次"自退"的根因（只读调查，2026-11-10）

不是崩溃，也不是 SeatFlow 的问题：**两次都是 Windows 新型待机（modern standby）把 WSL2 VM 拆了**。

| 事件 | 证据（System 事件日志） |
| --- | --- |
| 死亡 A：11-09 21:01 发现引擎不在 | 11-09 20:51:42 `Kernel-Power 506/507`（进入/退出新型待机）+ `Kernel-Boot 27/18`、`Kernel-General 1`（系统时间从 11-08T15:34Z 跳变）= 机器休眠/关机后恢复；20:52:09 `Service Control Manager 7011`"等待 WSLService 响应超时 30000ms"；21:08 `7034` MySQL80 服务意外停止（第 8 次） |
| 死亡 B：11-10 12:46 发现引擎不在 | 11-10 12:37:12 `Kernel-Power 506/507` 同一秒进入又退出待机；12:37:13 `VfpExt` 过滤器 restart、12:37:35 `Hyper-V-VmSwitch 69` 删除 WSL 交换机端口 + `7011` WSLService 超时 = WSL VM 被 teardown |

Docker 侧佐证：`%LOCALAPPDATA%/Docker/log/host/Docker Desktop.exe.log` 里反复出现
`backend process exited: exit status 0x40010004`（外部终止码，非应用异常），且多发生在待机/恢复时刻；
恢复后 Docker Desktop **不会自己重新拉起**，于是命名 pipe 消失、`docker version` 报"找不到文件"。

结论与处置（2026-11-10 复核后修正）：
1. **先纠正我自己上一版的建议**：实测 `powercfg /query` 交流电 idle 待机索引本来就是 0、合盖动作
   交流电也是"不采取任何操作"，HKCU Run 里也本来就有 `Docker Desktop` 自启项——所以"改电源计划"
   和"加登录自启"两条都是 no-op，收回。真正的原因链是：**恢复（resume）不走登录流程，Run 自启
   不触发**；`Docker Desktop.exe.log` 里 20:51 / 12:37 两个恢复点没有任何 launching 记录，
   仅有的两条 launching（21:05 / 12:47）都是人工拉起。`Kernel-Boot 27` 引导类型 0x1 = 从休眠恢复。
2. 已落地的兜底：`scripts/ensure-engine.sh`（opt-in）——pipe 不在就拉起 Docker Desktop 并轮询到
   应答，已在世直接返回、不重启活引擎；**救活后 force-recreate 栈**，因为恢复会留下旧的宿主端口
   转发：实测容器内 nginx 健康、`wget https://127.0.0.1/healthz` 在容器里 200，但宿主 8081 accept
   后立刻 EOF、`[::1]:8081` 不监听，`check-tls` 全红；`up -d` 不重建（服务定义没变），
   `up -d --force-recreate --no-deps admin` 之后立刻全绿。这一步已写进脚本。
   `verify-release.sh` 预检失败时第一行提示它。桩反例 `counterfactual-ensure-engine.sh` 三条路全过；
   写它的当天还赶上一次真掉线，脚本 ~50s 自己救回（容器按 restart policy 回来）。
3. 仍可选、等拍板的机器级选项：`wsl --update`（改善 WSL 对恢复的处理，需 UAC）；或一个"工作站
   解锁时触发"的计划任务去跑 ensure-engine（覆盖恢复场景，但属于新增系统任务，未做）。

## 13. 第六轮：解锁触发的看门狗 + 门禁 opt-in 自动救援（2026-11-10）

- `scripts/install-engine-watchdog.ps1`：注册当前用户、交互式、Limited 的计划任务
  `SeatFlow engine watchdog`，触发器 = 登录 + **工作站解锁（SessionStateChange=8，延迟 30s）**，
  动作 = Git Bash 跑 `scripts/ensure-engine.sh`（日志落 `%TEMP%\seatflow-engine-watchdog.log`）。
  解锁触发才是覆盖"恢复"场景的那一个；登录触发覆盖冷启动。根任务库写入需要一次 UAC
  （非提权 Register-ScheduledTask 报 0x80070005），已提权注册成功；`-Remove` 一条命令删除。
  实测：触发器 CIM 类为 `MSFT_TaskLogonTrigger` + `MSFT_TaskSessionStateChangeTrigger state=8 delay=PT30S`，
  手动 `Start-ScheduledTask` 后 `LastTaskResult=0`，日志为 `engine already answers; nothing to do`。
- `verify-release.sh` 预检加 `AUTO_RESCUE=1`：失败时自动跑一次 ensure-engine 再复探，救活就继续、
  救不活退出 1；**默认仍只提示命令**（门禁不该悄悄重启机器的 Docker 掩盖真故障）。
  桩 docker 验过两条分支：默认打印提示并 exit 1 不救；`AUTO_RESCUE=1` 打印
  `trying scripts/ensure-engine.sh once` → `brought the engine back; continuing` 后越过预检。
- 仍未做、等拍板：`wsl --update`（需 UAC，改善 WSL 自身对恢复的处理）。看门狗是兜底，不是根治。
  **2026-11-10 复核**：`wsl --version` = 3.0.5.0（内核 6.18.58.1-1），`wsl --update` 回"已安装最新版本"，
  即该项为 no-op，无需重装。看门狗的解锁触发**尚未经历真实唤醒**：安装后系统日志里唯一一条
  `Kernel-Power 507` 在 12:37:12，早于任务注册（~14:47）；任务 LastRunTime 14:47:26 是手动
  `Start-ScheduledTask` 的那次（LastResult 0）。所以"解锁是否真的 fired"待下次真实睡眠/唤醒后核对
  `%TEMP%\seatflow-engine-watchdog.log` 与任务 LastRunTime；若届时有 507 而无对应运行记录，再补
  基于 `Kernel-Power 507` 的事件触发器（条件未满足，本轮未加）。

## 14. 第七轮：ensure-engine 只重建坏转发的服务（2026-11-10）

整栈 force-recreate 的冷启动代价（空缓存、冷 JIT）没必要付给那些转发本来就好好的服务。现在
`ensure-engine.sh` 救活引擎后逐个 published 映射做**协议级**探针（443 探 TLS `/healthz`、
80/8080/9090 探 HTTP `/`、其余探 TCP；裸 TCP connect 会把"accept 后 EOF"的旧转发误判为活），
只 recreate 被判 stale 的服务；全健康则一个都不重建。`--probe-only` 单独诊断、不改任何东西。

实测与抓到的两个自伤：
- **真故障被探针抓到**：prometheus 容器 `Up (healthy)` 但宿主 9091 空响应（curl rc 52）——定向
  recreate prometheus 后 `/-/ready` 200、`--probe-only` 转"all published forwards healthy"。
- 自伤 1：探针给 IPv4 也加了方括号（`https://[127.0.0.1]:8081` 是非法 URL，curl rc 3），导致健康栈
  被全判 stale；改为仅 IPv6 加括号。
- 自伤 2：反例脚本的桩 docker heredoc 里写 `\${*\}`，转义的右花括号让参数展开永不闭合，桩直接
  语法错误、inspect 无输出，case 4/5 变成空转；改 `\$*` 后五条用例全过。
- 桩反例扩到五条：救活 / 已在世不重启 / 救不活判 1 / 死端口判 stale(admin) / 活端口判健康。
  活端口用例起一个本地 node HTTP listener 当"好转发"，避免空断言。

## 15. 第八轮：看门狗日志加时间戳与轮转（2026-11-10）

原来看门狗直接把 ensure-engine 的输出追加进 `%TEMP%\seatflow-engine-watchdog.log`，每行没有时刻——
事后无法回答"18:03 那次是自动触发还是我手动跑的"，而这正是装看门狗要回答的问题。新增
`scripts/engine-watchdog-run.sh`：每次运行写
`=== yyyy-mm-dd HH:mm:ss +0800 watchdog run (ensure-engine) ===` 头、`=== exit=N <时间> ===` 尾，
日志超过 `ENGINE_WATCHDOG_MAX_BYTES`（默认 1MB）先轮转为 `.1`（保留上一份、更老的丢弃）；
退出码透传 ensure-engine 的，任务历史照旧能看到失败。计划任务的动作改为调用这个 wrapper（重新
注册一次，UAC 一次）。实测：手动跑两次日志成对时间戳正确；把阈值调到 500 字节并灌到 2KB 后，
轮转出 `.1`、新日志只剩本次内容；任务 `Start-ScheduledTask` → `LastTaskResult=0`。

同日 18:04 复核第 2 条：系统日志仍只有 12:37:12 那条 `Kernel-Power 507`（早于任务注册 ~14:47），
`LastRunTime` 仍是 14:47（手动那次），`NextRunTime` 为空（触发式任务本就不排期）——**安装后尚未
发生真实睡眠/唤醒**，"解锁是否 fired"继续待观察，事件触发器仍未加（条件未满足）。

## 16. 真机巡检清单已交付（2026-11-10）

`docs/真机巡检清单.md`：DayAxis 浮层六条（tap 打开 / 跟手滚动 / 点空白收起 / 旋转 / 连点）+
选时段下单 / 我的预约取消 / 候补 / 通知未读 / 签到 / 稳定性，逐项 ✅/❌ 与录屏命名约定；README
的真机路径段已链接过去。**DayAxis 的期望行为那一列故意留空**——先拿真机现象再定，不靠猜。

同轮 18:22 复核：仍无新的 `Kernel-Power 507`（唯一一条 12:37 早于任务注册），看门狗日志里
18:05 那次带时间戳运行是手动触发的；"解锁是否 fired"继续待观察，事件触发器未加。

## 17. 看门狗真的 fired 了一次，但被中途杀死——修成分离式启动（2026-11-11）

11-11 07:56:00 真实唤醒（`Kernel-Power 507`），**解锁触发确实 fired**：日志有
`=== 2026-11-11 07:56:18 +0800 watchdog run ===` 且发现 pipe  gone 开始拉 Docker。但
`LastTaskResult=3221225786 (0xC000013A，控制台被关闭)`，日志停在 "launching…waiting" 没有收尾行；
07:57:02 还有第二个实例又拉了一次 Docker。Win11 默认不开 TaskScheduler/Operational 日志，拿不到
kill 事件，故不纠结精确死因，直接让任务免疫两类问题：
- 任务动作改为 `powershell -File scripts/engine-watchdog-task.ps1`：它只 `Start-Process -WindowStyle
  Hidden` 分离启动真正的 worker 然后立即 exit 0——任务自身的控制台/寿命再也切不断救援；
  **日志（带时间戳）才是事实来源，不是 LastTaskResult**。
- `engine-watchdog-run.sh` 加 mkdir 互斥锁：持锁时第二次运行写一行 `skipped: another watchdog run
  holds the lock (Ns old)` 并退出；锁超过 10 分钟视为被杀残留、回收。实测持锁→skip、20 分钟旧锁→回收后正常跑。
- 重新注册任务（UAC 一次），手动 `Start-ScheduledTask` → rc 0、日志成对时间戳。
结论：不需要补 `Kernel-Power 507` 事件触发器——解锁触发已经证明会 fired；要修的是" fired 之后被杀"。

## 18. 写操作纳入 opt-in 巡检：UI_PASS_WRITE=1（2026-11-11）

`ui-pass.js` 追加 opt-in 写段（默认仍只读，门禁 `ui pass` 阶段不变）：桌面学生壳真点按钮走
预约→取消（含确认框）、满员加入候补→释放→确认转正、未读点击→角标减一；夹具为两个临时
`UI-WRITE-*` 房间（admin API 建、用完 DELETE 停用），所有自建预约跑完成销。实测五条全 ok
（`write-book/cancel/waitlist-join/waitlist-confirm/mark-read`，mark-read before=1→after=0），
收尾 SQL 核对：启用中的 UI-WRITE 房间 0、演示账号待签到预约 0。截图在
`D:/_tools/seatflow-shots/writepass/`。

## 19. 写巡检的两次假红与"可重复"改造（2026-12-09）

把 `UI_PASS_WRITE=1` 挂进完整档后第一次跑就红了一半（waitlist 链 `clicked=false`、mark-read
`before=0`），单独跑却全绿。两次都是**我的巡检自己**的问题，不是产品回归，但都值得记：

1. **每日额度被自己的历史吃掉**：`countDailyBySlotDate` **不按状态过滤**（含已取消），而取消只回退
   `pending`（RELEASE 脚本不碰 daily），所以"每日预约次数"= 当日**发起**次数；`dailyLimit=3`。
   反复"预约→取消"同一日期，第三次就 `30006 超出每日预约次数`，我原先没检查 `code`，把它误读成
   "页面上没有满员时段"，于是三条链连环假红。**先让失败可解释**：所有写接口统一走 `apiWrite`，
   限流重试（10005 等 20s×3），任何非 0 code 直接抛 `POST /api/... failed: {...}`。
2. **注册额度被冒烟吃掉**：现注册受 3 次/小时·IP 限制，门禁里冒烟已注册 3 个夹具账号，巡检再注册
   两个必然 10005。改为**账号缓存**（`secrets/.ui-write-accounts.txt`，存在就登录、不存在才注册）。
3. **可重复**靠"开头+结尾都复位夹具"：按 `UI-WRITE-%` 前缀、FK 顺序删
   通知/候补/签到/违约/预约/时段/房间，再清两个账号的 `seatflow:user:daily|pending` 计数器。

实测：连跑两次 5/5；收尾 SQL 核对 `UI-WRITE` 房间 0、一次性账号预约 0、通知 0、demo 待签到 0；
完整档 `UI_PASS=1 UI_PASS_WRITE=1` **PASS 835s**，`ui pass (read-only + write)` 132s 五条全过。

**更正一处我自己的说法**：上一轮我说这条口径"只在代码注释与验收记录里"——不对，需求分析文档
**早就写了**：§5.3 R2「创建成功即计数，之后取消、超时、违约均不返还次数」、FR-13「取消/超时不返还
额度」、参数表「创建即计数」。真正缺的是**代码里没标"这是有意的"**，后人很可能给
`countDailyBySlotDate` 加个 `status = 0` 当 bug 修掉。已补两处注释并指向 §5.3/FR-13：
`ReservationMapper.countDailyBySlotDate` 与 `ReservationRedisService` 的 `RELEASE_SCRIPT`
（取消只回退 pending、刻意不回退 daily；只有"创建失败"的 COMPENSATE 才归还 daily）。
另：写巡检的夹具复位在**开头**失败现在直接抛错（否则额度没清干净，后面会冒出与原因无关的
30006），结尾失败只告警；复位走容器内 mysql 是因为**没有任何删除预约的管理 API**（`DELETE
/api/admin/rooms/{id}` 只是停用），若将来栈不在容器里跑，这段必须先有 API 才能改。

**把口径锁进测试（2026-12-09）**：新增 `ReservationQuotaSemanticsIT` 两条——① 三次"预约→取消"后
`countDailyBySlotDate` 仍是 3，删掉 Redis 日计数让下一次预约**从数据库回源**后第 4 次必须 `30006`；
② 被拒绝的重复预约（`30005`）不占额度，所以三次成功创建后第 4 次才 `30006`。之所以要直连 mapper
并删 Redis 键：取消从不回退 Redis 日计数，只断言接口的话，SQL 被加 `status = 0` 也照样绿。
反例自证：把 mapper 临时改成 `AND r.status = 0` 再跑集成 → 两条都红（`expected: 3L but was: 0L / 2L`），
恢复后 `git diff` 为空、集成 39/39 全绿（37 + 新增 2）。

## 20. 还剩什么

- 网关镜像里做不了带验证的握手：`nginx:alpine` 没有 `openssl` CLI，busybox `wget` 只认 `--no-check-certificate`（给 `--ca-certificate` 直接打 usage）。在线验证留在宿主机侧的 `check-tls.sh`；把 `openssl` 装进网关镜像是几 MB 换"健康检查自己也会拒绝坏证书"，暂缓，等它真出过一次事再决定。
- 旧证书对（到期、无 SAN）留在 `secrets/tls/archive/expired-2026-11-08/`，`counterfactual-tls.sh` 拿它当用例 1 的输入，不删。
- DayAxis 触屏浮层仍在等真机验证，本轮没有动。
