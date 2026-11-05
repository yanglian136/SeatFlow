# 性能快照（Prometheus P95）

- 生成时间：2026-11-05 20:23:52 +0800
- 数据源：`http://127.0.0.1:9091`，`rate()` 窗口 `5m`，回归阈值 `20%`，回归最少样本 `20`，绝对死区 `50ms`
- 流量尺度：`scale=smoke`（基线文件 `docs/test-reports/perf-snapshot.tsv`，只与同一尺度的上一轮比对）
- 判定：**PASS**（超预算或回退 0 项，无样本 0 项，样本过少未做回归比对 2 项）

| uri | P95 (ms) | 预算 (ms) | 结果 | 样本 | 说明 |
| --- | --- | --- | --- | --- | --- |
| `/api/users/me` | 16.4 | 500 | PASS | 34 | budget 500ms, 34 samples, previous 19.0ms (-13.7%) |
| `/api/rooms/{id}/slots` | 22.1 | 500 | PASS | 33 | budget 500ms, 33 samples, previous 21.7ms (+1.8%) |
| `/api/reservations/my` | 23.8 | 500 | PASS | 32 | budget 500ms, 32 samples, previous 25.9ms (-8.1%) |
| `/api/notifications/my` | 21.5 | 500 | PASS | 34 | budget 500ms, 34 samples, previous 22.2ms (-3.2%) |
| `/api/reservations` | 78.3 | 500 | PASS | 11 | budget 500ms, 11 samples, regression check skipped (< 20 samples) |
| `/api/auth/login` | 222.0 | 500 | PASS | 3 | budget 500ms, 3 samples, regression check skipped (< 20 samples) |

未匹配路径：`uri=UNKNOWN` 计数 无。

机器可读副本：`docs/test-reports/perf-snapshot.tsv`（同尺度下一轮用它做回归比对）。

判定规则（绝对预算看样本量、回归比对看样本量加绝对差，都是本机实测出来的）：

1. **绝对预算**：窗口里有样本就判定。没有固定探针的 uri 在冒烟级流量下只有个位数样本，此时 P95
   实际接近最慢一笔，仍然能抓到"接口本身变慢"，这也是这些行唯一的判定依据。
2. **回归比对**：本轮与上一轮都要 `>= MIN_SAMPLES`（默认 20）。冒烟末尾的固定探针让
   `/api/users/me`、`/api/rooms/{id}/slots`、`/api/reservations/my`、`/api/notifications/my` 每轮各得
   30 笔（`PERF_PROBE_COUNT` 可调；多给 10 笔是因为抓取间隔 15s，最后一批常赶不上快照前那
   次抓取），这四行真判回归；`/api/auth/login`（5 次/分钟·每 IP）与
   `POST /api/reservations`（10 次/分钟 + 每日限约）不去凑数，因为它们够到门槛的唯一办法是绕过限流
   或伪造预约。个位数样本的 P95 抖动本来就大于 20%，之前一次误报（+28.8%）就是这么来的。
3. **绝对差死区**：过了百分比阈值还不够，绝对差要 `>= MIN_REGRESSION_MS`（默认 50 毫秒，设 0 关闭）
   才判红。同一份代码、同一套容器连跑三轮实测 `/api/users/me` 13.4 → 29.1 → 20.1ms，每一步都过
   20%，但最大也只有 15.7ms——那是 JIT、连接池与冷缓存，不是回归。这条死区是探针把这几行送进回归
   比对之后才暴露出来的：之前样本不够、比对根本不跑，所以没人看见阈值在这个量级上过紧。
4. 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`：该行沿用上一轮数值、样本记 0，标注
   `carried forward`。
5. 样本列为 0 或低于 `MIN_SAMPLES`、状态为 `SKIP`、以及旧格式行，都不能当回归基线，比对时显示
   `no comparable baseline`。
6. 整轮都没有样本时不覆盖基线文件 `50`，直接以退出码 2 结束。
6. 整轮都没有样本时不覆盖基线文件 `docs/test-reports/perf-snapshot.tsv`，直接以退出码 2 结束。
