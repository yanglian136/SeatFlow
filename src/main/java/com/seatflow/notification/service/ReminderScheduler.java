package com.seatflow.notification.service;

import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

@Slf4j
@Component
@RequiredArgsConstructor
@ConditionalOnProperty(prefix = "seatflow.reminder", name = "enabled", havingValue = "true", matchIfMissing = true)
public class ReminderScheduler {

    private final ReminderService reminderService;

    @Scheduled(fixedDelayString = "${seatflow.reminder.scan-interval-ms:60000}")
    public void scanDueReminders() {
        try {
            reminderService.dispatchDueReminders();
        } catch (Exception exception) {
            log.error("Failed to scan reservation reminders", exception);
        }
    }
}
