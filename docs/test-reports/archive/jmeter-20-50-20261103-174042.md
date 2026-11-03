# SeatFlow JMeter 验收报告（20 并发 / 50 席位）

- 日期：2026-11-03 17:39:20 +0800
- 业务正确性：**PASS**
- NFR-01 性能目标（预约 P95 ≤300ms）：**FAIL**，本次 1347ms
- 场景：20 个独立 JWT 用户同时预约同一容量 50 的时段
- 环境：本地单实例应用，隔离 MySQL 8.0、Redis 3.2.100（managed，timeout=2s）、JMeter 5.6.3
- 应用端口：18082；MySQL：13579；Redis：16579
- 时段：明天 08:00-10:00，容量 50

## 结果

| 指标 | 值 |
| --- | --- |
| 请求总数 | 20 |
| HTTP 200（预约成功） | 20 |
| HTTP 409（余量不足） | 0 |
| 数据库预约记录 | 20 |
| MySQL remaining | 30 |
| Redis remaining | 30 |
| 请求耗时 P95 | 1347 ms |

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

原始 JTL：`docs/test-reports/jmeter-20-50.jtl`。本报告为本地压测口径，不代表生产 SLA。

## 压测尺度快照（Prometheus P95，与上一次压测比对）

- 基线文件：`docs/test-reports/perf-snapshot-load.tsv`（不与冒烟尺度的 `perf-snapshot.tsv` 互相当基线）
- 快照退出码：2（0 绿 / 1 超预算或回退 / 2 无数据 / 99 没起 Prometheus）

```
perf snapshot: NO DATA - keeping the previous baseline untouched (/d/Java项目/SeatFlow/docs/test-reports/perf-snapshot-load.tsv)
uri=UNKNOWN: 无
run the smoke first to create traffic: bash scripts/smoke-container.sh
```
