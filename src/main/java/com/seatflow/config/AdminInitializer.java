package com.seatflow.config;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.seatflow.entity.User;
import com.seatflow.mapper.UserMapper;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;
import org.springframework.util.StringUtils;

@Slf4j
@Component
@RequiredArgsConstructor
public class AdminInitializer implements ApplicationRunner {

    private final AdminProperties adminProperties;
    private final UserMapper userMapper;
    private final PasswordEncoder passwordEncoder;

    @Override
    public void run(ApplicationArguments args) {
        if (!adminProperties.isSeedEnabled()) {
            return;
        }
        if (!StringUtils.hasText(adminProperties.getStudentNo())
                || !StringUtils.hasText(adminProperties.getPassword())) {
            log.warn("Admin seed skipped: student number or password is empty");
            return;
        }

        try {
            Long count = userMapper.selectCount(new LambdaQueryWrapper<User>()
                    .eq(User::getStudentNo, adminProperties.getStudentNo()));
            if (count != null && count > 0) {
                return;
            }
            User admin = new User();
            admin.setStudentNo(adminProperties.getStudentNo());
            admin.setPassword(passwordEncoder.encode(adminProperties.getPassword()));
            admin.setNickname(adminProperties.getNickname());
            admin.setRole(1);
            admin.setViolationCount(0);
            // The seed password sits in a file on the deploy host; treat it as a bootstrap
            // credential that must be replaced on first login.
            admin.setPasswordChangeRequired(adminProperties.isForcePasswordChange() ? 1 : 0);
            userMapper.insert(admin);
            log.info("Admin account seeded: {}", admin.getStudentNo());
        } catch (DuplicateKeyException exception) {
            log.info("Admin account already exists: {}", adminProperties.getStudentNo());
        } catch (DataAccessException exception) {
            log.warn("Admin seed skipped because database is unavailable: {}", exception.getMessage());
        }
    }
}
