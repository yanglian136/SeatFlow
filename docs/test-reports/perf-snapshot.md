# 性能快照（Prometheus P95）

- 生成时间：2026-11-02 21:50:56 +0800
- 数据源：`http://127.0.0.1:9091`，`rate()` 窗口 `5m`，回归阈值 `20%`
- 判定：**PASS**（超预算或回退 0 项，无样本 2 项）

| uri | P95 (ms) | 预算 (ms) | 结果 | 说明 |
| --- | --- | --- | --- | --- |
| `/api/users/me` | 15.9 | 500 | PASS | budget 500ms, previous 21.8ms (-27.1%) |
| `/api/rooms/{roomId}/slots` | NaN | 500 | SKIP | no samples in 5m |
| `/api/reservations` | 66.0 | 500 | SKIP | carried forward from the previous snapshot (no samples in 5m) |
| `/api/auth/login` | 222.6 | 500 | PASS | budget 500ms, previous 243.8ms (-8.7%) |

未匹配路径：`uri=UNKNOWN` 计数 无。

机器可读副本：`docs/test-reports/perf-snapshot.tsv`（下一轮用它做回归比对）。

注意：`rate()` 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`，这类 uri 会沿用上一轮的
数值并标注 carried forward；整轮都没有样本时本脚本不覆盖基线，直接以退出码 2 结束。
