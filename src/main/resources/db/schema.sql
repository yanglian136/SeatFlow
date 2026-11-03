-- ============================================================
-- SeatFlow 校园自习室预约与排队系统
-- MySQL 8.0+ schema
-- 与 docs/需求分析文档.md 第 7 章保持一致
-- 注意：脚本只创建缺失对象，不删除已有数据
-- ============================================================

CREATE DATABASE IF NOT EXISTS `seatflow`
  DEFAULT CHARACTER SET utf8mb4
  DEFAULT COLLATE utf8mb4_0900_ai_ci;

USE `seatflow`;

SET NAMES utf8mb4;

-- ------------------------------------------------------------
-- 用户
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `user` (
  `id`              BIGINT       NOT NULL AUTO_INCREMENT COMMENT '用户ID',
  `student_no`      VARCHAR(32)  NOT NULL COMMENT '学号，登录账号',
  `password`        VARCHAR(100) NOT NULL COMMENT 'BCrypt 密码哈希',
  `nickname`        VARCHAR(50)  NOT NULL DEFAULT '' COMMENT '昵称',
  `phone`           VARCHAR(20)  DEFAULT NULL COMMENT '联系方式（P1）',
  `role`            TINYINT      NOT NULL DEFAULT 0 COMMENT '0学生 1管理员',
  `violation_count` INT          NOT NULL DEFAULT 0 COMMENT '当前周期违约次数',
  `ban_until`       DATETIME     DEFAULT NULL COMMENT '封禁截止时间，NULL 表示未封禁',
  `password_change_required` TINYINT NOT NULL DEFAULT 0 COMMENT '1=下次登录必须先改密（种子管理员、被重置密码的用户）',
  `token_version` INT NOT NULL DEFAULT 0 COMMENT '令牌版本；改密/重置后自增，旧版本令牌全部失效',
  `created_at`      DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  `updated_at`      DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_user_student_no` (`student_no`),
  KEY `idx_user_ban_until` (`ban_until`),
  CONSTRAINT `chk_user_role` CHECK (`role` IN (0, 1)),
  CONSTRAINT `chk_user_violation_count` CHECK (`violation_count` >= 0)
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '用户表';

-- ------------------------------------------------------------
-- 自习室
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `room` (
  `id`          BIGINT       NOT NULL AUTO_INCREMENT COMMENT '自习室ID',
  `name`        VARCHAR(50)  NOT NULL COMMENT '名称',
  `location`    VARCHAR(100) NOT NULL COMMENT '位置',
  `open_time`   TIME         NOT NULL COMMENT '开放开始时间',
  `close_time`  TIME         NOT NULL COMMENT '开放结束时间',
  `status`      TINYINT      NOT NULL DEFAULT 1 COMMENT '0停用 1启用',
  `created_at`  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  `updated_at`  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (`id`),
  KEY `idx_room_status` (`status`),
  CONSTRAINT `chk_room_time` CHECK (`open_time` < `close_time`),
  CONSTRAINT `chk_room_status` CHECK (`status` IN (0, 1))
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '自习室表';

-- ------------------------------------------------------------
-- 时段
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `time_slot` (
  `id`          BIGINT   NOT NULL AUTO_INCREMENT COMMENT '时段ID',
  `room_id`     BIGINT   NOT NULL COMMENT '所属自习室',
  `slot_date`   DATE     NOT NULL COMMENT '时段日期',
  `start_time`  TIME     NOT NULL COMMENT '开始时间',
  `end_time`    TIME     NOT NULL COMMENT '结束时间',
  `capacity`    INT      NOT NULL COMMENT '总容量',
  `remaining`   INT      NOT NULL COMMENT '剩余容量，数据库最终事实源',
  `created_at`  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  `updated_at`  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_slot_room_date_start` (`room_id`, `slot_date`, `start_time`),
  KEY `idx_slot_date_room` (`slot_date`, `room_id`),
  CONSTRAINT `fk_slot_room` FOREIGN KEY (`room_id`) REFERENCES `room` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `chk_slot_time` CHECK (`start_time` < `end_time`),
  CONSTRAINT `chk_slot_capacity` CHECK (`capacity` > 0 AND `remaining` >= 0 AND `remaining` <= `capacity`)
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '时段表';

-- ------------------------------------------------------------
-- 预约单
-- active_flag 生成列用于实现“同一用户同一时段最多一个有效预约”：
-- status 为 0/1 时 active_flag = 1，其余状态为 NULL；
-- MySQL 唯一索引允许多个 NULL，因此历史取消/超时记录不冲突。
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `reservation` (
  `id`            BIGINT      NOT NULL AUTO_INCREMENT COMMENT '预约ID',
  `user_id`       BIGINT      NOT NULL COMMENT '预约人',
  `slot_id`       BIGINT      NOT NULL COMMENT '时段',
  `status`        TINYINT     NOT NULL DEFAULT 0 COMMENT '0待签到 1已签到 2已取消 3超时取消',
  `checkin_code`  VARCHAR(32) NOT NULL COMMENT '签到码',
  `expire_at`     DATETIME    NOT NULL COMMENT '签到截止时间',
  `cancelled_at`  DATETIME    DEFAULT NULL COMMENT '用户取消时间',
  `created_at`    DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  `updated_at`    DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  `active_flag`   TINYINT     GENERATED ALWAYS AS (
    CASE WHEN `status` IN (0, 1) THEN 1 ELSE NULL END
  ) STORED COMMENT '有效预约标记：0/1 状态为 1，其余为 NULL',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_reservation_checkin_code` (`checkin_code`),
  UNIQUE KEY `uk_reservation_user_slot_active` (`user_id`, `slot_id`, `active_flag`),
  KEY `idx_reservation_user_status_created` (`user_id`, `status`, `created_at`),
  KEY `idx_reservation_slot_status` (`slot_id`, `status`),
  KEY `idx_reservation_status_expire` (`status`, `expire_at`),
  CONSTRAINT `fk_reservation_user` FOREIGN KEY (`user_id`) REFERENCES `user` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `fk_reservation_slot` FOREIGN KEY (`slot_id`) REFERENCES `time_slot` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `chk_reservation_status` CHECK (`status` IN (0, 1, 2, 3))
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '预约单表';

-- ------------------------------------------------------------
-- 签到记录
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `check_in` (
  `id`              BIGINT   NOT NULL AUTO_INCREMENT COMMENT '签到ID',
  `reservation_id`  BIGINT   NOT NULL COMMENT '预约ID',
  `checkin_time`    DATETIME NOT NULL COMMENT '签到时间',
  `operator_type`   TINYINT  NOT NULL COMMENT '0学生自助 1管理员核销',
  `operator_id`     BIGINT   DEFAULT NULL COMMENT '管理员用户ID，学生自助时为空',
  `created_at`      DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_check_in_reservation` (`reservation_id`),
  KEY `idx_check_in_time` (`checkin_time`),
  CONSTRAINT `fk_check_in_reservation` FOREIGN KEY (`reservation_id`) REFERENCES `reservation` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `chk_check_in_operator_type` CHECK (`operator_type` IN (0, 1))
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '签到记录表';

-- ------------------------------------------------------------
-- 违约记录
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `violation` (
  `id`              BIGINT   NOT NULL AUTO_INCREMENT COMMENT '违约ID',
  `user_id`         BIGINT   NOT NULL COMMENT '违约用户',
  `reservation_id`  BIGINT   NOT NULL COMMENT '关联预约',
  `type`            TINYINT  NOT NULL COMMENT '1超时未签到 2临近取消',
  `created_at`      DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '违约时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_violation_reservation` (`reservation_id`),
  KEY `idx_violation_user_created` (`user_id`, `created_at`),
  CONSTRAINT `fk_violation_user` FOREIGN KEY (`user_id`) REFERENCES `user` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `fk_violation_reservation` FOREIGN KEY (`reservation_id`) REFERENCES `reservation` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `chk_violation_type` CHECK (`type` IN (1, 2))
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '违约记录表';

-- ------------------------------------------------------------
-- 候补（P1）
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `waitlist` (
  `id`                BIGINT   NOT NULL AUTO_INCREMENT COMMENT '候补ID',
  `user_id`           BIGINT   NOT NULL COMMENT '用户',
  `slot_id`           BIGINT   NOT NULL COMMENT '时段',
  `status`            TINYINT  NOT NULL DEFAULT 0 COMMENT '0排队中 1已通知 2已确认 3已过期/取消',
  `joined_at`         DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '加入时间',
  `notified_at`       DATETIME DEFAULT NULL COMMENT '通知时间',
  `notify_expire_at`  DATETIME DEFAULT NULL COMMENT '确认截止时间',
  `created_at`        DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  `updated_at`        DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  `active_flag`       TINYINT  GENERATED ALWAYS AS (
    CASE WHEN `status` IN (0, 1) THEN 1 ELSE NULL END
  ) STORED COMMENT '有效候补标记：排队中/已通知为 1，其余为 NULL',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_waitlist_user_slot_active` (`user_id`, `slot_id`, `active_flag`),
  KEY `idx_waitlist_slot_status_joined` (`slot_id`, `status`, `joined_at`),
  KEY `idx_waitlist_user_status` (`user_id`, `status`),
  CONSTRAINT `fk_waitlist_user` FOREIGN KEY (`user_id`) REFERENCES `user` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `fk_waitlist_slot` FOREIGN KEY (`slot_id`) REFERENCES `time_slot` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `chk_waitlist_status` CHECK (`status` IN (0, 1, 2, 3))
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '候补表（P1）';

-- ------------------------------------------------------------
-- 站内通知（P2）
-- 预约开始提醒（type=1）通过唯一键防止重复生成；候补释出（type=2）没有预约可挂，
-- reservation_id 为 NULL，唯一键中的 NULL 互不相等，因此不会互相顶掉。
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `notification` (
  `id`              BIGINT       NOT NULL AUTO_INCREMENT COMMENT '通知ID',
  `user_id`         BIGINT       NOT NULL COMMENT '接收人',
  `reservation_id`  BIGINT       DEFAULT NULL COMMENT '关联预约，预约提醒使用',
  `type`            TINYINT      NOT NULL COMMENT '1预约开始提醒 2候补席位释出',
  `title`           VARCHAR(100) NOT NULL COMMENT '标题',
  `content`         VARCHAR(500) NOT NULL COMMENT '内容',
  `is_read`         TINYINT      NOT NULL DEFAULT 0 COMMENT '0未读 1已读',
  `read_at`         DATETIME     DEFAULT NULL COMMENT '读取时间',
  `created_at`      DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uk_notification_reservation_type` (`reservation_id`, `type`),
  KEY `idx_notification_user_read_created` (`user_id`, `is_read`, `created_at`),
  CONSTRAINT `fk_notification_user` FOREIGN KEY (`user_id`) REFERENCES `user` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `fk_notification_reservation` FOREIGN KEY (`reservation_id`) REFERENCES `reservation` (`id`)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT `chk_notification_type` CHECK (`type` IN (1, 2)),
  CONSTRAINT `chk_notification_read` CHECK (`is_read` IN (0, 1))
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '站内通知表（P2）';

-- ------------------------------------------------------------
-- 管理员操作日志（P2）
-- 审计日志不设置外键，保留操作人账号与目标快照，避免用户删除后丢失记录
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `operation_log` (
  `id`                   BIGINT       NOT NULL AUTO_INCREMENT COMMENT '日志ID',
  `operator_id`          BIGINT       NOT NULL COMMENT '操作人用户ID',
  `operator_student_no`  VARCHAR(32)  NOT NULL COMMENT '操作人学号快照',
  `action`               VARCHAR(64)  NOT NULL COMMENT '操作类型',
  `target_type`          VARCHAR(32)  NOT NULL COMMENT '目标类型',
  `target_id`            VARCHAR(64)  DEFAULT NULL COMMENT '目标ID或配置键',
  `result`               TINYINT      NOT NULL COMMENT '0失败 1成功',
  `detail`               VARCHAR(500) DEFAULT NULL COMMENT '操作说明',
  `error_message`        VARCHAR(255) DEFAULT NULL COMMENT '失败原因',
  `created_at`           DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '操作时间',
  PRIMARY KEY (`id`),
  KEY `idx_operation_log_created` (`created_at`),
  KEY `idx_operation_log_operator` (`operator_id`, `created_at`),
  KEY `idx_operation_log_action` (`action`, `created_at`),
  KEY `idx_operation_log_target` (`target_type`, `target_id`),
  CONSTRAINT `chk_operation_log_result` CHECK (`result` IN (0, 1))
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '管理员操作日志表（P2）';

-- ------------------------------------------------------------
-- 动态规则配置（P1）
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `sys_config` (
  `config_key`   VARCHAR(64)  NOT NULL COMMENT '配置键',
  `config_value` VARCHAR(255) NOT NULL COMMENT '配置值',
  `description`  VARCHAR(255) DEFAULT NULL COMMENT '说明',
  `updated_at`   DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (`config_key`)
) ENGINE = InnoDB
  DEFAULT CHARSET = utf8mb4
  COLLATE = utf8mb4_0900_ai_ci
  COMMENT = '动态规则配置表（P1）';

-- 管理员种子账号由认证模块初始化脚本创建，避免在仓库中保存默认密码哈希。
