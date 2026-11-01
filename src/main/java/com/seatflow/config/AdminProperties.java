package com.seatflow.config;

import lombok.Data;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

@Data
@Component
@ConfigurationProperties(prefix = "seatflow.admin")
public class AdminProperties {

    private boolean seedEnabled = true;
    private String studentNo = "admin";
    private String password;
    private String nickname = "系统管理员";
    /** Seeded admins must replace the bootstrap password before they can use the console. */
    private boolean forcePasswordChange = true;
}
