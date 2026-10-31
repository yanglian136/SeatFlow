# SeatFlow

校园自习室预约与排队系统（项目代号：StudyRoom-Booking）。

基于 **Spring Boot 3.x + MyBatis + Redis + MySQL 8.0 + JWT** 的预约、签到、超时释放与违约管理闭环，重点展示 Redis 原子扣减、数据库条件更新兜底、延迟队列与并发一致性处理。

## 当前进度

- 需求分析：V1.1 完成（见下方文档）
- 代码：待开始，后续服务端代码统一放在本仓库

## 文档

- [需求分析文档](docs/需求分析文档.md)

## 技术栈

| 层次 | 选型 |
| --- | --- |
| 后端 | Java 17、Spring Boot 3.x、MyBatis |
| 数据 | MySQL 8.0、Redis 7 |
| 认证 | JWT（HS256）、BCrypt |
| 接口文档 | springdoc-openapi + Knife4j |
| 测试 | JUnit 5、Mockito、Spring Boot Test、JMeter |
| 部署 | Docker Compose |

## MVP 能力

- 学生注册、登录、JWT 鉴权、违约记录查询
- 自习室/时段/容量管理，按日期查询余量
- 预约创建、重复预约校验、限约、取消、签到
- 超时自动取消、违约累计、封禁与解除
- 管理端预约查询、手动核销、统计（P1）
- 200 并发抢 50 个名额，零超卖
- Docker Compose 一键启动

## 核心设计

- **防超卖**：Redis Lua 原子预扣减 + MySQL `UPDATE ... WHERE remaining > 0` 双重保障。
- **防重复**：MySQL 生成列唯一索引 + Redis 防重键。
- **自动释放**：Redis ZSet 延迟队列为主，MySQL 定时扫描兜底，状态条件更新保证幂等。
- **一致性**：MySQL 为最终事实源，Redis 可补偿、可对账，不追求分布式事务。
- **安全**：BCrypt 密码、JWT 鉴权、RBAC + 资源归属校验、MyBatis 预编译。

## 仓库结构（规划）

```text
SeatFlow/
├── docs/                 # 需求、设计、压测报告
├── src/main/java/        # Spring Boot 服务端
├── src/main/resources/   # 配置、Mapper、schema.sql
├── docker/               # Docker Compose
├── pom.xml
└── README.md
```

## 本地运行

项目处于需求阶段，构建与启动步骤将在工程骨架完成后补充。

## 仓库

<https://gitee.com/YL_studying/SeatFlow>
