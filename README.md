# SeatFlow

校园自习室预约与排队系统（项目代号：StudyRoom-Booking）。

基于 **Spring Boot 3.2.5 + MyBatis-Plus 3.5.5 + MySQL 8.0 + Redis 7** 的预约、签到、超时释放与违约管理闭环，重点展示 Redis 原子扣减、数据库条件更新兜底、延迟队列与并发一致性处理。JWT 认证将在下一阶段接入。

## 当前进度

- 需求分析：V1.2 完成
- 工程骨架：已初始化（Spring Boot、MyBatis-Plus、MySQL schema、统一响应/异常、实体与 Mapper）
- 业务接口：待开发

## 文档

- [需求分析文档](docs/需求分析文档.md)

## 技术栈

| 层次 | 选型 |
| --- | --- |
| 后端 | Java 17、Spring Boot 3.2.5、MyBatis-Plus 3.5.5 |
| 数据 | MySQL 8.0、Redis 7 |
| 认证 | JWT（下一阶段接入）、BCrypt |
| 接口文档 | springdoc-openapi + Knife4j（下一阶段接入） |
| 测试 | JUnit 5、Spring Boot Test、JMeter（压测阶段） |
| 部署 | Docker Compose（后续接入） |

## 已落地内容

- `src/main/resources/db/schema.sql`：`user`、`room`、`time_slot`、`reservation`、`check_in`、`violation`、`waitlist` 七张表。
- 预约表使用 `active_flag` 生成列 + `(user_id, slot_id, active_flag)` 唯一索引，保证同一用户同一时段最多一个有效预约。
- 时段表、预约表、签到表、违约表具备外键、CHECK 约束与查询索引。
- 统一响应体 `Result<T>`、分页结构 `PageResult<T>`、错误码 `ErrorCode`、业务异常与全局异常处理。
- MyBatis-Plus 配置：Mapper 扫描、分页插件、全表更新/删除拦截。
- 七张表的实体类与 `BaseMapper` 接口，已配置下划线转驼峰、主键自增与生成列忽略写入。
- Jackson 时间格式统一为 `yyyy-MM-dd HH:mm:ss` / `yyyy-MM-dd` / `HH:mm`。
- 数据库、Redis 连接参数全部支持环境变量覆盖。

## 快速开始

### 1. 初始化数据库

使用 MySQL 8.0+，执行：

```bash
mysql -u root -p < src/main/resources/db/schema.sql
```

脚本会创建 `seatflow` 数据库、七张表、索引、外键和约束；使用 `CREATE TABLE IF NOT EXISTS`，可重复执行，不会删除已有数据。

> 当前 schema 不写入默认管理员密码哈希，管理员种子账号将在认证模块实现时通过初始化脚本或环境变量创建。

### 2. 配置环境变量

默认连接 `localhost:3306/seatflow` 与 `localhost:6379`，可按需覆盖：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `DB_HOST` | `localhost` | MySQL 主机 |
| `DB_PORT` | `3306` | MySQL 端口 |
| `DB_NAME` | `seatflow` | 数据库名 |
| `DB_USERNAME` | `root` | 数据库用户 |
| `DB_PASSWORD` | 空 | 数据库密码 |
| `REDIS_HOST` | `localhost` | Redis 主机 |
| `REDIS_PORT` | `6379` | Redis 端口 |
| `REDIS_PASSWORD` | 空 | Redis 密码 |
| `REDIS_DATABASE` | `0` | Redis 库号 |

Git Bash 示例：

```bash
export DB_USERNAME=root
export DB_PASSWORD=你的密码
mvn spring-boot:run
```

### 3. 启动

```bash
mvn spring-boot:run
```

默认端口 `8080`。当前阶段尚未实现学生/管理端业务接口，启动成功即表示 Web、MyBatis-Plus 与配置文件装配正常。

## 测试

```bash
mvn clean test
```

当前验证结果：

- 5 个单元测试全部通过（统一响应/错误码 + schema 静态检查）。
- `mvn -DskipTests package` 打包成功，应用在无数据库连接时可正常启动。
- 启动后请求不存在的路径，实际返回 HTTP 404 与 `{"code":10006,"message":"资源不存在","data":null}`。
- schema 已在独立临时 MySQL 8.0.39 实例执行两次，验证幂等。
- 实测通过：重复有效预约被生成列唯一索引拦截；取消后可重新预约；容量与时间 CHECK 约束按预期失败。

> 临时 MySQL 实例只用于验证，验证后已关闭并删除；未改动本机现有 MySQL 服务。

## 目录结构

```text
SeatFlow/
├── docs/
│   └── 需求分析文档.md
├── src/
│   ├── main/
│   │   ├── java/com/seatflow/
│   │   │   ├── SeatFlowApplication.java
│   │   │   ├── common/
│   │   │   │   ├── api/          # Result、PageResult
│   │   │   │   └── exception/    # ErrorCode、业务异常、全局异常处理
│   │   │   ├── config/           # MyBatis-Plus、Jackson
│   │   │   ├── entity/           # 七张表实体
│   │   │   └── mapper/           # BaseMapper 接口
│   │   └── resources/
│   │       ├── application.yml
│   │       └── db/schema.sql
│   └── test/java/com/seatflow/
│       ├── common/api/           # 响应体单元测试
│       └── db/                   # schema 静态检查
├── pom.xml
├── README.md
└── .gitignore
```

## 下一步

1. 注册/登录、JWT 鉴权与 BCrypt 密码存储。
2. 自习室/时段管理、按日期查询余量。
3. 预约创建主链路：Redis Lua 预扣减 + MySQL 条件更新。
4. 取消、签到、超时取消、违约与封禁闭环。
5. Swagger/Knife4j、Docker Compose、JMeter 压测与验收报告。

## 仓库

<https://gitee.com/YL_studying/SeatFlow>
