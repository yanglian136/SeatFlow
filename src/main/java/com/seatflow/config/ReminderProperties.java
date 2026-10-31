package com.seatflow.config;

import lombok.Data;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

@Data
@Component
@ConfigurationProperties(prefix = "seatflow.reminder")
public class ReminderProperties {

    private boolean enabled = true;
    private int beforeMinutes = 30;
    private long scanIntervalMs = 60000;
    private int batchSize = 200;
}
