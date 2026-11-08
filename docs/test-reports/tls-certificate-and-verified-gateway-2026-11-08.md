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

## 5. 还剩什么

- **浏览器仍然会告警**，因为"根不受信"与证书本身无关，且这是一台机器的系统状态。一次性信任即可（写当前用户存储，不需要管理员权限，我没有代你执行）：
  `certutil -user -addstore -f secrets\tls\ca.pem`，撤销 `certutil -user -delstore ROOT "SeatFlow Local CA"`。
  信任之后 `check-tls.sh` 那行 note 会变成 `the local CA is trusted in the current user's root store`。
- `nginx:alpine` 镜像里没有 `openssl` CLI，busybox `wget` 也只支持 `--no-check-certificate`，所以容器内健康检查没法做带验证的握手；在线验证放在宿主机侧的 `check-tls.sh`。要连健康检查一起收口，得给网关镜像加 openssl，属于镜像体积决策，暂缓。
- `localhost` 在这里靠不住：`docker-compose.tls.yml` 只发布 `127.0.0.1:8081`，IPv6 的 `::1` 没有监听，所以浏览器把 `localhost` 解析到 IPv6 时会连不上。写 `https://127.0.0.1:8081`，或者把 `::1` 也发布出去。
- DayAxis 触屏浮层仍在等真机验证，本轮没有动。
