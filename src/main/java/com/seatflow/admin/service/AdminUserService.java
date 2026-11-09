package com.seatflow.admin.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.extension.plugins.pagination.Page;
import com.seatflow.admin.dto.AdminUserResponse;
import com.seatflow.common.api.PageResult;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.entity.User;
import com.seatflow.mapper.UserMapper;
import lombok.RequiredArgsConstructor;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;

import java.util.List;

@Service
@RequiredArgsConstructor
public class AdminUserService {

    private final UserMapper userMapper;
    private final PasswordEncoder passwordEncoder;
    private final java.time.Clock clock;

    @Transactional(readOnly = true)
    public PageResult<AdminUserResponse> query(String keyword, long page, long size) {
        LambdaQueryWrapper<User> query = new LambdaQueryWrapper<>();
        if (StringUtils.hasText(keyword)) {
            String trimmed = keyword.trim();
            query.and(wrapper -> wrapper
                    .like(User::getStudentNo, trimmed)
                    .or()
                    .like(User::getNickname, trimmed));
        }
        query.orderByAsc(User::getId);
        Page<User> result = userMapper.selectPage(new Page<>(page, size), query);
        java.time.LocalDateTime now = java.time.LocalDateTime.now(clock);
        List<AdminUserResponse> records = result.getRecords().stream()
                .map(user -> AdminUserResponse.from(user, now))
                .toList();
        return PageResult.of(records, result.getTotal(), result.getCurrent(), result.getSize());
    }

    @Transactional
    public AdminUserResponse unban(Long userId) {
        User user = userMapper.selectForUpdate(userId);
        if (user == null) {
            throw new BusinessException(ErrorCode.USER_NOT_FOUND);
        }
        userMapper.clearBanAndViolation(userId);
        User updated = userMapper.selectById(userId);
        return AdminUserResponse.from(updated, java.time.LocalDateTime.now(clock));
    }

    @Transactional
    public void resetPassword(Long userId, String newPassword) {
        User user = userMapper.selectForUpdate(userId);
        if (user == null) {
            throw new BusinessException(ErrorCode.USER_NOT_FOUND);
        }
        User update = new User();
        update.setId(userId);
        update.setPassword(passwordEncoder.encode(newPassword));
        // Whoever sent the reset knows this password, so it must not stay in force.
        update.setPasswordChangeRequired(1);
        userMapper.updateById(update);
        // The reset holder must not inherit the user's existing sessions either.
        userMapper.bumpTokenVersion(userId);
    }
}
