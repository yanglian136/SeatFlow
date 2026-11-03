# SeatFlow JMeter 验收报告（200 并发 / 50 席位）

- 日期：2026-11-03 17:56:54 +0800
- 业务正确性：**PASS**
- NFR-01 性能目标（预约 P95 ≤300ms）：**FAIL**，本次 4376ms
- 场景：200 个独立 JWT 用户同时预约同一容量 50 的时段
- 环境：本地单实例应用，隔离 MySQL 8.0、Redis 3.2.100（managed，timeout=2s）、JMeter 5.6.3
- 应用端口：18082；MySQL：13609；Redis：16609
- 时段：明天 08:00-10:00，容量 50

## 结果

| 指标 | 值 |
| --- | --- |
| 请求总数 | 200 |
| HTTP 200（预约成功） | 50 |
| HTTP 409（余量不足） | 150 |
| 数据库预约记录 | 50 |
| MySQL remaining | 0 |
| Redis remaining | 0 |
| 请求耗时 P95 | 4376 ms |

## 校验

- 成功数必须等于 min(并发, 容量)，超卖数为 0。
- 数据库预约数必须等于成功数，MySQL/Redis 余量必须等于容量减成功数。
- 所有用户、token 均针对同一时段。

## 性能备注

- 本轮正确性验收通过；P95 未达文档 300ms 目标时，报告如实记录，不做夸大。
- JTL 中 409 业务拒绝可能被 JMeter 标记为 failed（HTTP 4xx），本报告的 200/409 分布按 `responseCode` 统计。
- 当前瓶颈集中在同一 `time_slot.remaining` 行的高并发更新串行化与本地 MySQL 提交延迟；后续可通过分桶容量、批量落账或更细粒度时段时间片优化。

## 复现

```bash
bash scripts/run-jmeter.sh
```

原始 JTL：`docs/test-reports/jmeter-200-50.jtl`。本报告为本地压测口径，不代表生产 SLA。

## 压测尺度快照（Prometheus P95，与上一次压测比对）

- 基线文件：`docs/test-reports/perf-snapshot-load.tsv`（不与冒烟尺度的 `perf-snapshot.tsv` 互相当基线）
- 快照退出码：0（0 绿 / 1 超预算或回退 / 2 无数据 / 99 没起 Prometheus）

```
/api/users/me	35.2	500	PASS	50	budget 500ms, 50 samples, previous 33.2ms (+6.0%)
/api/rooms/{id}/slots	44.4	500	SKIP	0	carried forward from the previous snapshot (no samples in 15m)
/api/reservations	4268.1	500	SKIP	0	carried forward from the previous snapshot (no samples in 15m)
/api/auth/login	NaN	500	SKIP	0	no samples in 15m
uri=UNKNOWN: 无
wrote: docs/test-reports/perf-snapshot-load.md and docs/test-reports/perf-snapshot-load.tsv
```
