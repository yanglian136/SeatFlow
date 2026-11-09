package com.seatflow.user.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.extension.plugins.pagination.Page;
import com.seatflow.common.api.PageResult;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.entity.User;
import com.seatflow.entity.Violation;
import com.seatflow.mapper.UserMapper;
import com.seatflow.mapper.ViolationMapper;
import com.seatflow.user.dto.ChangePasswordRequest;
import com.seatflow.user.dto.UpdateProfileRequest;
import com.seatflow.user.dto.UserProfileResponse;
import com.seatflow.user.dto.ViolationRecordResponse;
import com.seatflow.user.dto.ViolationSummaryResponse;
import lombok.RequiredArgsConstructor;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;

import java.time.Clock;
import java.time.LocalDateTime;
import java.util.List;

@Service
@RequiredArgsConstructor
public class UserService {

    private final UserMapper userMapper;
    private final ViolationMapper violationMapper;
    private final PasswordEncoder passwordEncoder;
    private final Clock clock;

    @Transactional(readOnly = true)
    public UserProfileResponse getProfile(Long userId) {
        return UserProfileResponse.from(requireUser(userId), LocalDateTime.now(clock));
    }

    @Transactional
    public UserProfileResponse updateProfile(Long userId, UpdateProfileRequest request) {
        requireUser(userId);
        User update = new User();
        update.setId(userId);
        boolean changed = false;
        if (StringUtils.hasText(request.nickname())) {
            update.setNickname(request.nickname().trim());
            changed = true;
        }
        if (StringUtils.hasText(request.phone())) {
            update.setPhone(request.phone().trim());
            changed = true;
        }
        if (changed) {
            userMapper.updateById(update);
        }
        return UserProfileResponse.from(requireUser(userId), LocalDateTime.now(clock));
    }

    @Transactional(readOnly = true)
    public ViolationSummaryResponse getViolations(Long userId, long page, long size) {
        User user = requireUser(userId);
        Page<Violation> pageRequest = new Page<>(page, size);
        Page<Violation> result = violationMapper.selectPage(pageRequest,
                new LambdaQueryWrapper<Violation>()
                        .eq(Violation::getUserId, userId)
                        .orderByDesc(Violation::getCreatedAt));
        List<ViolationRecordResponse> records = result.getRecords().stream()
                .map(ViolationRecordResponse::from)
                .toList();
        LocalDateTime banUntil = user.getBanUntil();
        boolean banned = banUntil != null && banUntil.isAfter(LocalDateTime.now(clock));
        return new ViolationSummaryResponse(
                user.getViolationCount() == null ? 0 : user.getViolationCount(),
                banUntil,
                banned,
                PageResult.of(records, result.getTotal(), result.getCurrent(), result.getSize())
        );
    }

    private User requireUser(Long userId) {
        User user = userMapper.selectById(userId);
        if (user == null) {
            throw new BusinessException(ErrorCode.USER_NOT_FOUND);
        }
        return user;
    }

    @Transactional
    public void changePassword(Long userId, ChangePasswordRequest request) {
        User user = requireUser(userId);
        if (!passwordEncoder.matches(request.oldPassword(), user.getPassword())) {
            throw new BusinessException(ErrorCode.PASSWORD_MISMATCH);
        }
        if (passwordEncoder.matches(request.newPassword(), user.getPassword())) {
            throw new BusinessException(ErrorCode.INVALID_PARAM, "新密码不能与原密码相同");
        }
        User update = new User();
        update.setId(userId);
        update.setPassword(passwordEncoder.encode(request.newPassword()));
        update.setPasswordChangeRequired(0);
        userMapper.updateById(update);
        // Kicks every session of this account, including the one that just changed the password.
        userMapper.bumpTokenVersion(userId);
    }
}
