# SeatFlow

校园自习室预约与排队系统（项目代号：StudyRoom-Booking）。

基于 **Spring Boot 3.2.5 + MyBatis-Plus 3.5.5 + MySQL 8.0 + Redis 7 + JWT** 的预约、签到、超时释放与违约管理闭环，重点展示 Redis 原子扣减、数据库条件更新兜底、延迟队列与并发一致性处理。

## 当前进度

- 需求分析：V1.2 完成
- 工程骨架：完成（Spring Boot、MyBatis-Plus、MySQL schema、统一响应/异常、实体与 Mapper）
- P0 鉴权模块：完成（注册、登录、BCrypt、JWT、RBAC、个人信息、违约记录、管理员种子）
- 下一阶段：P0 自习室/时段管理与余量查询

## 文档

- [需求分析文档](docs/需求分析文档.md)

## 技术栈

| 层次 | 选型 |
| --- | --- |
| 后端 | Java 17、Spring Boot 3.2.5、MyBatis-Plus 3.5.5 |
| 数据 | MySQL 8.0、Redis 7 |
| 认证 | JWT（HS256，2 小时）、BCrypt |
| 接口文档 | springdoc-openapi + Knife4j（下一阶段接入） |
| 测试 | JUnit 5、Spring Boot Test、Maven Failsafe、JMeter（压测阶段） |
| 部署 | Docker Compose（后续接入） |

## 已落地内容

### 基础骨架

- `src/main/resources/db/schema.sql`：`user`、`room`、`time_slot`、`reservation`、`check_in`、`violation`、`waitlist` 七张表。
- 预约表使用 `active_flag` 生成列 + `(user_id, slot_id, active_flag)` 唯一索引，保证同一用户同一时段最多一个有效预约。
- 统一响应体 `Result<T>`、分页结构 `PageResult<T>`、错误码、业务异常与全局异常处理。
- MyBatis-Plus 分页插件、全表更新/删除拦截、实体与 `BaseMapper`。
- Jackson 时间格式统一为 `yyyy-MM-dd HH:mm:ss` / `yyyy-MM-dd` / `HH:mm`。

### 鉴权模块（P0）

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/auth/register` | POST | 学号注册，BCrypt 存储密码 |
| `/api/auth/login` | POST | 登录并签发 2 小时 JWT |
| `/api/users/me` | GET | 当前用户信息 |
| `/api/users/me` | PUT | 修改昵称/联系方式（P1） |
| `/api/users/me/violations` | GET | 违约记录、当前计数与封禁状态，分页 |

- JWT 载荷包含 `userId`、`studentNo`、`role`、`jti`、签发/过期时间；密钥长度不足 32 字节时启动失败。
- 鉴权拦截器保护 `/api/**`，公开接口仅注册与登录；`/api/admin/**` 额外校验管理员角色。
- 用户密码不会出现在任何响应中，实体字段带 `@JsonIgnore`。
- 管理员种子账号由 `AdminInitializer` 在启动时按环境变量创建，已存在则跳过。

## 快速开始

### 1. 初始化数据库

使用 MySQL 8.0+，执行：

```bash
mysql -u root -p < src/main/resources/db/schema.sql
```

脚本会创建 `seatflow` 数据库、七张表、索引、外键和约束；使用 `CREATE TABLE IF NOT EXISTS`，可重复执行，不会删除已有数据。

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
| `JWT_SECRET` | 开发默认值 | JWT 密钥，至少 32 字节；生产必须替换 |
| `JWT_ISSUER` | `seatflow` | JWT 签发者 |
| `JWT_EXPIRE_HOURS` | `2` | JWT 有效期（小时） |
| `ADMIN_SEED_ENABLED` | `true` | 是否在启动时创建管理员种子 |
| `ADMIN_STUDENT_NO` | `admin` | 管理员学号 |
| `ADMIN_PASSWORD` | `Admin@123456` | 管理员初始密码 |
| `ADMIN_NICKNAME` | `系统管理员` | 管理员昵称 |

Git Bash 示例：

```bash
export DB_USERNAME=root
export DB_PASSWORD=你的密码
export JWT_SECRET=请替换为至少32字节的随机密钥
export ADMIN_PASSWORD=请替换管理员初始密码
mvn spring-boot:run
```

> 开发默认管理员密码用于本地演示，部署前必须通过环境变量替换。

### 3. 启动

```bash
mvn spring-boot:run
```

默认端口 `8080`。启动后可直接调用注册/登录/我的预约信息接口；自习室与预约业务接口仍在开发中。

## 测试

### 单元测试

```bash
mvn clean test
```

当前 15 个单元测试全部通过：

- JWT 签发/解析、篡改拒绝、过期识别、密钥长度校验
- 鉴权拦截器：Bearer 认证、缺失/非法令牌、管理员路径拦截、CORS 预检
- 统一响应/错误码、schema 静态检查

### 集成测试（真实 MySQL + Redis）

```bash
bash scripts/test-integration.sh
```

脚本会：

1. 在 `D:/_tools/seatflow-test` 启动隔离的 MySQL 8 与 Redis 实例，使用 `13309` / `16379` 端口；
2. 执行 `schema.sql`；
3. 运行 `mvn -Pintegration verify`（Failsafe）；
4. 无论成功失败，关闭实例并删除临时目录。

当前 4 个鉴权集成用例通过，覆盖注册、重复注册、登录、错误密码、JWT 鉴权、资料修改、违约记录查询、管理员种子登录，并断言数据库中的密码为 BCrypt 哈希。

脚本默认使用本机 `D:/MySQL/MySQL Server 8.0` 与 `D:/Redis`，可通过 `MYSQL_BASE`、`REDIS_SERVER`、`TEST_MYSQL_PORT`、`TEST_REDIS_PORT` 覆盖；不会连接或改动本机 3306 上的现有 MySQL 服务。

## 目录结构

```text
SeatFlow/
├── docs/
│   └── 需求分析文档.md
├── scripts/
│   └── test-integration.sh       # 隔离 MySQL/Redis + Failsafe 集成测试
├── src/
│   ├── main/
│   │   ├── java/com/seatflow/
│   │   │   ├── auth/             # 注册登录、JWT、鉴权拦截
│   │   │   ├── common/
│   │   │   │   ├── api/          # Result、PageResult
│   │   │   │   ├── exception/    # 错误码、业务异常、全局异常
│   │   │   │   └── security/     # CurrentUser、UserContext
│   │   │   ├── config/           # MyBatis-Plus、Jackson、JWT/Admin 配置
│   │   │   ├── entity/           # 七张表实体
│   │   │   ├── mapper/           # BaseMapper 接口
│   │   │   └── user/             # 个人信息、违约记录
│   │   └── resources/
│   │       ├── application.yml
│   │       └── db/schema.sql
│   └── test/
│       ├── java/com/seatflow/    # 单元测试 + AuthFlowIT
│       └── resources/
│           └── application-integration.yml
├── pom.xml
├── README.md
└── .gitignore
```

## 下一步

1. 自习室 CRUD、时段批量生成、按日期查询余量（Redis 缓存）。
2. 预约创建主链路：Redis Lua 预扣减 + MySQL 条件更新。
3. 取消、签到、超时取消、违约与封禁闭环。
4. 管理端预约查询、手动核销、解除限制、统计。
5. Swagger/Knife4j、Docker Compose、JMeter 压测与验收报告。

## 仓库

<https://gitee.com/YL_studying/SeatFlow>
