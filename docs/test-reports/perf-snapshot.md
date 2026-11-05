# 性能快照（Prometheus P95）

- 生成时间：2026-11-05 19:25:01 +0800
- 数据源：`http://127.0.0.1:9091`，`rate()` 窗口 `5m`，回归阈值 `20%`，回归最少样本 `20`
- 流量尺度：`scale=smoke`（基线文件 `docs/test-reports/perf-snapshot.tsv`，只与同一尺度的上一轮比对）
- 判定：**PASS**（超预算或回退 0 项，无样本 0 项，样本过少未做回归比对 2 项）

| uri | P95 (ms) | 预算 (ms) | 结果 | 样本 | 说明 |
| --- | --- | --- | --- | --- | --- |
| `/api/users/me` | 13.6 | 500 | PASS | 23 | budget 500ms, 23 samples, previous 14.8ms (-8.1%) |
| `/api/rooms/{id}/slots` | 21.7 | 500 | PASS | 22 | budget 500ms, 22 samples, previous 22.3ms (-2.7%) |
| `/api/reservations` | 64.3 | 500 | PASS | 11 | budget 500ms, 11 samples, regression check skipped (< 20 samples) |
| `/api/auth/login` | 242.7 | 500 | PASS | 3 | budget 500ms, 3 samples, regression check skipped (< 20 samples) |

未匹配路径：`uri=UNKNOWN` 计数 无。

机器可读副本：`docs/test-reports/perf-snapshot.tsv`（同尺度下一轮用它做回归比对）。

判定规则（两条检查对样本量的要求不同，都是本机实测出来的）：

1. **绝对预算**：窗口里有样本就判定。没有固定探针的 uri 在冒烟级流量下只有个位数样本，此时 P95
   实际接近最慢一笔，仍然能抓到"接口本身变慢"，这也是这些行唯一的判定依据。
2. **回归比对**：本轮与上一轮都要 `>= MIN_SAMPLES`（默认 20）。冒烟末尾的固定探针让
   `/api/users/me` 与 `/api/rooms/{id}/slots` 每轮各得 20 笔（`PERF_PROBE_COUNT` 可调），这两行真判
   回归；`/api/auth/login`（5 次/分钟·每 IP）与 `POST /api/reservations`（10 次/分钟 + 每日限约）不去
   凑数，因为它们够到门槛的唯一办法是绕过限流或伪造预约。个位数样本的 P95 抖动本来就大于 20%，
   之前一次误报（+28.8%）就是这么来的。
3. 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`：该行沿用上一轮数值、样本记 0，标注
   `carried forward`。
4. 样本列为 0 或低于 `MIN_SAMPLES`、状态为 `SKIP`、以及旧格式行，都不能当回归基线，比对时显示
   `no comparable baseline`。
5. 整轮都没有样本时不覆盖基线文件 `docs/test-reports/perf-snapshot.tsv`，直接以退出码 2 结束。
