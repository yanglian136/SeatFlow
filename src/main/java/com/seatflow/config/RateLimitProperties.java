package com.seatflow.config;

import lombok.Data;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

@Data
@Component
@ConfigurationProperties(prefix = "seatflow.rate-limit")
public class RateLimitProperties {

    private boolean enabled = true;
    private int loginPerMinute = 5;
    private int captchaPerMinute = 30;
    private int registerPerHour = 3;
    private int reservationPerMinute = 10;
    private int checkinPerMinute = 10;
    private int adminWritePerMinute = 30;
    private int publicPerMinute = 60;
}
