package com.seatflow.reservation.service;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.config.ReservationProperties;
import com.seatflow.entity.User;
import com.seatflow.mapper.UserMapper;
import com.seatflow.mapper.ViolationMapper;
import lombok.RequiredArgsConstructor;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.LocalDateTime;
import java.time.ZoneId;

@Service
@RequiredArgsConstructor
public class ViolationService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private final UserMapper userMapper;
    private final ViolationMapper violationMapper;
    private final ReservationProperties properties;

    @Transactional
    public ViolationOutcome record(Long userId, Long reservationId, int type) {
        User user = userMapper.selectForUpdate(userId);
        if (user == null) {
            throw new BusinessException(ErrorCode.USER_NOT_FOUND);
        }
        int inserted = violationMapper.insertIgnore(userId, reservationId, type);
        if (inserted == 0) {
            return new ViolationOutcome(false, false,
                    user.getViolationCount() == null ? 0 : user.getViolationCount(),
                    user.getBanUntil());
        }

        int count = (user.getViolationCount() == null ? 0 : user.getViolationCount()) + 1;
        boolean banned = false;
        LocalDateTime banUntil = user.getBanUntil();
        if (count >= properties.getViolationThreshold()) {
            count = 0;
            banned = true;
            banUntil = LocalDateTime.now(ZONE).plusDays(properties.getBanDays());
        }

        User update = new User();
        update.setId(userId);
        update.setViolationCount(count);
        update.setBanUntil(banUntil);
        userMapper.updateById(update);
        return new ViolationOutcome(true, banned, count, banUntil);
    }
}
