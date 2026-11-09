package com.seatflow.auth.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.seatflow.auth.dto.AdminLoginRequest;
import com.seatflow.auth.dto.LoginRequest;
import com.seatflow.auth.dto.LoginResponse;
import com.seatflow.auth.dto.RegisterRequest;
import com.seatflow.auth.security.JwtService;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.entity.User;
import com.seatflow.mapper.UserMapper;
import com.seatflow.user.dto.UserProfileResponse;
import lombok.RequiredArgsConstructor;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;

@Service
@RequiredArgsConstructor
public class AuthService {

    private final UserMapper userMapper;
    private final PasswordEncoder passwordEncoder;
    private final JwtService jwtService;
    private final CaptchaService captchaService;
    private final java.time.Clock clock;

    @Transactional
    public UserProfileResponse register(RegisterRequest request) {
        String studentNo = request.studentNo().trim();
        if (studentNo.length() < 4) {
            throw new BusinessException(ErrorCode.INVALID_PARAM, "学号长度需为 4-32 位");
        }
        Long existing = userMapper.selectCount(new LambdaQueryWrapper<User>()
                .eq(User::getStudentNo, studentNo));
        if (existing != null && existing > 0) {
            throw new BusinessException(ErrorCode.STUDENT_NO_EXISTS);
        }

        User user = new User();
        user.setStudentNo(studentNo);
        user.setPassword(passwordEncoder.encode(request.password()));
        user.setNickname(defaultNickname(request.nickname(), studentNo));
        user.setRole(0);
        user.setViolationCount(0);
        try {
            userMapper.insert(user);
        } catch (DuplicateKeyException exception) {
            throw new BusinessException(ErrorCode.STUDENT_NO_EXISTS);
        }
        return UserProfileResponse.from(user, java.time.LocalDateTime.now(clock));
    }

    @Transactional(readOnly = true)
    public LoginResponse login(LoginRequest request) {
        User user = authenticate(request.studentNo(), request.password());
        if (Integer.valueOf(1).equals(user.getRole())) {
            throw new BusinessException(ErrorCode.ADMIN_LOGIN_REQUIRED);
        }
        return issueToken(user);
    }

    @Transactional(readOnly = true)
    public LoginResponse loginAdmin(AdminLoginRequest request) {
        captchaService.verify(request.captchaId(), request.captchaCode());
        User user = authenticate(request.studentNo(), request.password());
        if (!Integer.valueOf(1).equals(user.getRole())) {
            throw new BusinessException(ErrorCode.FORBIDDEN, "该账号不是管理员");
        }
        return issueToken(user);
    }

    private User authenticate(String rawStudentNo, String password) {
        String studentNo = rawStudentNo.trim();
        User user = userMapper.selectOne(new LambdaQueryWrapper<User>()
                .eq(User::getStudentNo, studentNo)
                .last("LIMIT 1"));
        if (user == null || !passwordEncoder.matches(password, user.getPassword())) {
            throw new BusinessException(ErrorCode.BAD_CREDENTIALS);
        }
        return user;
    }

    private LoginResponse issueToken(User user) {
        String token = jwtService.generateToken(user);
        return new LoginResponse(token, "Bearer", jwtService.getExpiresInSeconds(),
                UserProfileResponse.from(user, java.time.LocalDateTime.now(clock)));
    }

    private String defaultNickname(String nickname, String studentNo) {
        if (StringUtils.hasText(nickname)) {
            return nickname.trim();
        }
        return "同学" + studentNo.substring(Math.max(0, studentNo.length() - 4));
    }
}
