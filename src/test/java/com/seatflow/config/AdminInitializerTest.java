package com.seatflow.config;

import com.seatflow.entity.User;
import com.seatflow.mapper.UserMapper;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.mockito.ArgumentMatchers;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class AdminInitializerTest {


    private final UserMapper userMapper = mock(UserMapper.class);
    private final PasswordEncoder passwordEncoder = new BCryptPasswordEncoder();

    private AdminProperties properties(String studentNo, String password) {
        AdminProperties properties = new AdminProperties();
        properties.setSeedEnabled(true);
        properties.setStudentNo(studentNo);
        properties.setPassword(password);
        properties.setNickname("系统管理员");
        return properties;
    }

    private void run(AdminProperties properties) {
        new AdminInitializer(properties, userMapper, passwordEncoder).run(null);
    }

    @Test
    void skipsSeedWhenPasswordIsBlank() {
        when(userMapper.selectCount(ArgumentMatchers.any())).thenReturn(0L);

        run(properties("admin", ""));

        verify(userMapper, never()).insert(ArgumentMatchers.any());
    }

    @Test
    void seedsAdminWhenPasswordIsProvided() {
        when(userMapper.selectCount(ArgumentMatchers.any())).thenReturn(0L);

        run(properties("admin", "Admin@0123456789abcdef"));

        verify(userMapper).insert(ArgumentMatchers.any());
    }

    @Test
    void marksSeededAdminForForcedChangeByDefault() {
        when(userMapper.selectCount(ArgumentMatchers.any())).thenReturn(0L);

        run(properties("admin", "Admin@0123456789abcdef"));

        assertEquals(Integer.valueOf(1), inserted().getPasswordChangeRequired());
    }

    @Test
    void seedsWorkingPasswordWhenForcedChangeIsSwitchedOff() {
        when(userMapper.selectCount(ArgumentMatchers.any())).thenReturn(0L);
        AdminProperties properties = properties("admin", "Admin@0123456789abcdef");
        properties.setForcePasswordChange(false);

        run(properties);

        User admin = inserted();
        assertEquals(Integer.valueOf(0), admin.getPasswordChangeRequired());
        assertTrue(passwordEncoder.matches(properties.getPassword(), admin.getPassword()));
    }

    private User inserted() {
        ArgumentCaptor<User> captor = ArgumentCaptor.forClass(User.class);
        verify(userMapper).insert(captor.capture());
        return captor.getValue();
    }
}
