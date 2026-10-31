package com.seatflow.config;

import lombok.Data;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

@Data
@Component
@ConfigurationProperties(prefix = "seatflow.reservation")
public class ReservationProperties {

    private int dailyLimit = 3;
    private int pendingLimit = 2;
    private int aheadDays = 7;
    private int checkinBeforeMinutes = 15;
    private int checkinAfterMinutes = 15;
    private int freeCancelBeforeMinutes = 30;
    private int violationThreshold = 3;
    private int banDays = 7;
    private long expirePollIntervalMs = 30000;
    private long expireScanIntervalMs = 60000;
}
