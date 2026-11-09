package com.seatflow.reservation.service;

import com.seatflow.entity.Reservation;
import com.seatflow.entity.TimeSlot;
import com.seatflow.entity.User;
import com.seatflow.mapper.ReservationMapper;
import com.seatflow.mapper.TimeSlotMapper;
import com.seatflow.mapper.UserMapper;
import com.seatflow.reservation.event.SlotReleasedEvent;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.dao.DataAccessException;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.List;

@Slf4j
@Service
@RequiredArgsConstructor
public class ReservationExpireService {

    private static final int STATUS_PENDING = 0;
    private static final int STATUS_TIMEOUT = 3;
    private static final int BATCH_SIZE = 200;

    private final ReservationMapper reservationMapper;
    private final TimeSlotMapper timeSlotMapper;
    private final UserMapper userMapper;
    private final ViolationService violationService;
    private final ReservationRedisService redisService;
    private final TransactionTemplate transactionTemplate;
    private final ApplicationEventPublisher eventPublisher;
    private final java.time.Clock clock;

    @Scheduled(fixedDelayString = "${seatflow.reservation.expire-poll-interval-ms:30000}")
    public void pollDelayQueue() {
        List<Long> ids = redisService.pollExpiredIds(BATCH_SIZE);
        for (Long reservationId : ids) {
            try {
                expireOne(reservationId);
            } catch (Exception exception) {
                log.error("Failed to process expiry queue entry {}", reservationId, exception);
            }
        }
    }

    @Scheduled(fixedDelayString = "${seatflow.reservation.expire-scan-interval-ms:60000}")
    public void scanExpiredReservations() {
        List<Long> ids = reservationMapper.selectExpiredIds(BATCH_SIZE, java.time.LocalDateTime.now(clock));
        if (ids.isEmpty()) {
            return;
        }
        log.info("Scanning {} expired reservation(s)", ids.size());
        for (Long reservationId : ids) {
            try {
                expireOne(reservationId);
            } catch (Exception exception) {
                log.error("Failed to expire reservation {} during database scan", reservationId, exception);
            }
        }
    }

    public boolean expireOne(Long reservationId) {
        Reservation reservation = reservationMapper.selectById(reservationId);
        if (reservation == null || !Integer.valueOf(STATUS_PENDING).equals(reservation.getStatus())) {
            redisService.removeExpire(reservationId);
            return false;
        }

        ExpireOutcome outcome;
        try {
            outcome = transactionTemplate.execute(status -> {
                User locked = userMapper.selectForUpdate(reservation.getUserId());
                if (locked == null) {
                    log.warn("Skip expiry for reservation {}: user {} not found",
                            reservationId, reservation.getUserId());
                    return null;
                }
                int updated = reservationMapper.timeout(reservationId, java.time.LocalDateTime.now(clock));
                if (updated != 1) {
                    return null;
                }
                TimeSlot slot = timeSlotMapper.selectById(reservation.getSlotId());
                if (slot == null) {
                    throw new IllegalStateException("Slot not found for reservation " + reservationId);
                }
                int released = timeSlotMapper.incrementRemaining(slot.getId());
                if (released != 1) {
                    log.warn("Slot {} remaining was not incremented on timeout (already at capacity?)", slot.getId());
                }
                violationService.record(reservation.getUserId(), reservationId, 1);
                return new ExpireOutcome(slot);
            });
        } catch (DataAccessException exception) {
            log.error("Database failure while expiring reservation {}", reservationId, exception);
            return false;
        }

        if (outcome == null) {
            redisService.removeExpire(reservationId);
            return false;
        }
        redisService.releaseAfterCancel(reservation.getUserId(), outcome.slot(), reservationId);
        eventPublisher.publishEvent(new SlotReleasedEvent(outcome.slot().getId()));
        log.info("Reservation {} expired, slot {} released", reservationId, outcome.slot().getId());
        return true;
    }

    private record ExpireOutcome(TimeSlot slot) {
    }
}
