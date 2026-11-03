package com.seatflow.db;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;
import org.springframework.core.io.ClassPathResource;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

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

        // The waitlist-promotion message is type 2. schema.sql only runs on an empty data
        // directory, so scripts/migrate-db.sh has to widen the same clause for existing volumes;
        // the two literals must stay identical or an upgraded stack rejects the insert.
        assertThat(sql).contains("CONSTRAINT `chk_notification_type` CHECK (`type` IN (1, 2))");
        Path migration = Path.of("scripts/migrate-db.sh");
        Assumptions.assumeTrue(Files.isRegularFile(migration),
                "run from the repository root to compare the migration step");
        // The shell escapes the backquoted identifiers inside its double-quoted ALTER strings, so
        // compare the statement text, not the shell quoting.
        String migrationText = Files.readString(migration, StandardCharsets.UTF_8).replace("\\", "");
        assertThat(migrationText).contains("ADD CONSTRAINT `chk_notification_type` CHECK (`type` IN (1, 2))");
    }
}
