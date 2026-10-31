package com.seatflow.db;

import org.junit.jupiter.api.Test;
import org.springframework.core.io.ClassPathResource;

import java.nio.charset.StandardCharsets;

import static org.assertj.core.api.Assertions.assertThat;

class SchemaSqlTest {

    @Test
    void schemaContainsCoreTablesAndConcurrencyGuards() throws Exception {
        String sql = new String(new ClassPathResource("db/schema.sql").getInputStream().readAllBytes(),
                StandardCharsets.UTF_8);

        assertThat(sql).contains("CREATE DATABASE IF NOT EXISTS `seatflow`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `user`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `room`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `time_slot`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `reservation`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `check_in`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `violation`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `waitlist`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `notification`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `operation_log`");
        assertThat(sql).contains("CREATE TABLE IF NOT EXISTS `sys_config`");

        assertThat(sql).contains("UNIQUE KEY `uk_reservation_user_slot_active` (`user_id`, `slot_id`, `active_flag`)");
        assertThat(sql).contains("UNIQUE KEY `uk_notification_reservation_type` (`reservation_id`, `type`)");
        assertThat(sql).contains("CONSTRAINT `chk_operation_log_result` CHECK");
        assertThat(sql).contains("GENERATED ALWAYS AS");
        assertThat(sql).contains("CONSTRAINT `chk_slot_capacity` CHECK");
        assertThat(sql).contains("CONSTRAINT `chk_reservation_status` CHECK");
        assertThat(sql).contains("CONSTRAINT `fk_reservation_slot` FOREIGN KEY");
        assertThat(sql).doesNotContain("DROP TABLE");
    }
}
