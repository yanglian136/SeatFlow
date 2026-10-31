package com.seatflow.config;

import lombok.Data;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

@Data
@Component
@ConfigurationProperties(prefix = "seatflow.jwt")
public class JwtProperties {

    private String secret;
    private String issuer = "seatflow";
    private long expireHours = 2;
}
