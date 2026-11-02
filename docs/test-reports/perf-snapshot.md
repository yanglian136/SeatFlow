# 性能快照（Prometheus P95）

- 生成时间：2026-11-02 18:56:44 +0800
- 数据源：`http://127.0.0.1:9091`，`rate()` 窗口 `5m`，回归阈值 `20%`
- 判定：**PASS**（超预算或回退 0 项，无样本 2 项）

| uri | P95 (ms) | 预算 (ms) | 结果 | 说明 |
| --- | --- | --- | --- | --- |
| `/api/users/me` | 19.2 | 500 | PASS | budget 500ms, previous 19.2ms (+0.0%) |
| `/api/rooms/{roomId}/slots` | NaN | 500 | SKIP | no samples in 5m |
| `/api/reservations` | NaN | 500 | SKIP | no samples in 5m |
| `/api/auth/login` | 222.0 | 500 | PASS | budget 500ms, previous 222.0ms (+0.0%) |

机器可读副本：`docs/test-reports/perf-snapshot.tsv`（下一轮用它做回归比对）。

注意：`rate()` 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`，这类 uri 记为 SKIP，
不算绿也不算红——先制造流量（`bash scripts/smoke-container.sh`）再跑本脚本。
