package com.seatflow.config;

import com.seatflow.admin.service.AdminConfigService;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.dao.DataAccessException;
import org.springframework.stereotype.Component;

@Slf4j
@Component
@RequiredArgsConstructor
public class RuleConfigInitializer implements ApplicationRunner {

    private final AdminConfigService adminConfigService;

    @Override
    public void run(ApplicationArguments args) {
        try {
            adminConfigService.ensureDefaults();
            adminConfigService.loadFromDatabase();
            log.info("Dynamic rule configuration loaded");
        } catch (DataAccessException exception) {
            log.warn("Dynamic rule configuration unavailable, using application.yml defaults: {}",
                    exception.getMessage());
        }
    }
}
