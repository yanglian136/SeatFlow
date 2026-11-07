# 性能快照（Prometheus P95）

- 生成时间：2026-11-07 13:24:12 +0800
- 数据源：`http://127.0.0.1:9091`，`rate()` 窗口 `5m`，回归阈值 `20%`，回归最少样本 `20`，绝对死区 `50ms`
- 流量尺度：`scale=smoke`，车道 `smoke`（基线 `docs/test-reports/perf-snapshot.tsv`，历史 `docs/test-reports/perf-snapshot-history-2026-11-07.tsv`）
- 回归基线：本车道历史里**同日、同尺度、状态合格、样本 >= 20** 的最近 5 行的**中位数**（不再是"上一轮那一个数"）

- 判定：**PASS**（超预算或回退 0 项，无样本 0 项，样本过少未做回归比对 2 项）

| uri | P95 (ms) | 预算 (ms) | 结果 | 样本 | 说明 |
| --- | --- | --- | --- | --- | --- |
| `/api/users/me` | 16.6 | 500 | PASS | 34 | budget 500ms, 34 samples, no comparable baseline (0 eligible history row(s) today) |
| `/api/rooms/{id}/slots` | 32.5 | 500 | PASS | 37 | budget 500ms, 37 samples, no comparable baseline (0 eligible history row(s) today), slot-remain cache 157 hits / 124 back-to-source in window |
| `/api/reservations/my` | 27.0 | 500 | PASS | 32 | budget 500ms, 32 samples, no comparable baseline (0 eligible history row(s) today) |
| `/api/notifications/my` | 22.1 | 500 | PASS | 34 | budget 500ms, 34 samples, no comparable baseline (0 eligible history row(s) today) |
| `/api/public/overview` | 17.8 | 500 | PASS | 35 | budget 500ms, 35 samples, no comparable baseline (0 eligible history row(s) today), board snapshot 2 built / 32 answered from it in window |
| `/api/reservations` | 100.7 | 500 | PASS | 11 | budget 500ms, 11 samples, regression check skipped (< 20 samples) |
| `/api/auth/login` | 242.7 | 500 | PASS | 3 | budget 500ms, 3 samples, regression check skipped (< 20 samples) |

未匹配路径：`uri=UNKNOWN` 计数 无。

机器可读副本：`docs/test-reports/perf-snapshot.tsv`（同尺度下一轮用它做回归比对）。

判定规则（绝对预算看样本量、回归比对看样本量加绝对差，都是本机实测出来的）：

1. **绝对预算**：窗口里有样本就判定。没有固定探针的 uri 在冒烟级流量下只有个位数样本，此时 P95
   实际接近最慢一笔，仍然能抓到"接口本身变慢"，这也是这些行唯一的判定依据。
2. **回归比对**：基线是**本车道历史里最近 5 行合格记录的中位数**（`SNAPSHOT_REGRESSION_N`），不再是
   "上一轮那一个数"——一次异常读数当三轮 yardstick 是这个判定最容易烂掉的方式，和 `run-jmeter.sh`
   的中位数口径对齐。合格 = 状态 `PASS`/`FAIL`、同尺度、**同一天（UTC）**、样本 `>= MIN_SAMPLES`（默认 20）。
   只取同日：本机实测同形状两次压测差 <=10%，跨天能差到 36%，那是机器的状态不是构建。
   冒烟末尾的固定探针让 `/api/users/me`、`/api/rooms/{id}/slots`、`/api/reservations/my`、
   `/api/notifications/my` 每轮各得 30 笔（`PERF_PROBE_COUNT` 可调；多给 10 笔是因为抓取间隔 15s，
   最后一批常赶不上快照前那次抓取），这四行真判回归。时段那行会轮换 2~3 个有未来时段的房间，
   并在说明里附窗口内的 `slot-remain cache hits / back-to-source` 比例（`seatflow_slot_remain_cache_*`
   计数器）——只打一个房间时首笔之后全是缓存命中，读成"混合负载"是错的。
   `/api/auth/login`（5 次/分钟·每 IP）与
   `POST /api/reservations`（10 次/分钟 + 每日限约）不去凑数，因为它们够到门槛的唯一办法是绕过限流
   或伪造预约。个位数样本的 P95 抖动本来就大于 20%，之前一次误报（+28.8%）就是这么来的。
3. **绝对差死区**：过了百分比阈值还不够，绝对差要 `>= MIN_REGRESSION_MS`（默认 50 毫秒，设 0 关闭）
   才判红。同一份代码、同一套容器连跑三轮实测 `/api/users/me` 13.4 → 29.1 → 20.1ms，每一步都过
   20%，但最大也只有 15.7ms——那是 JIT、连接池与冷缓存，不是回归。这条死区是探针把这几行送进回归
   比对之后才暴露出来的：之前样本不够、比对根本不跑，所以没人看见阈值在这个量级上过紧。
4. **冷启动单列一条道**：`PERF_LANE=cold` 时基线与历史都换成 `perf-snapshot-cold.*`，重建过容器的
   那一轮只跟其它冷启动轮比。Prometheus 的 `scale` 是按抓取目标的静态标签，做不了"按时间分道"，
   所以车道体现在文件上，不体现在序列上。
5. 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`：该行沿用上一轮数值、样本记 0，标注
   `carried forward`；这类行、样本不足的行、`SKIP` 行与旧格式行都进不了基线。
6. **有读数但窗口数出 0 笔**（容器刚重建、计数器从零开始、窗口里只有一次抓取）同样按无样本处理：
   不判红、不写进历史，数值沿用上一轮并标注 `untrustworthy, value carried forward`。
7. 整轮都没有样本时不覆盖基线文件 `docs/test-reports/perf-snapshot.tsv`，也不追加历史，直接以退出码 2 结束。
