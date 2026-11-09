package com.seatflow.reservation.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.extension.plugins.pagination.Page;
import com.seatflow.common.api.PageResult;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.config.ReservationProperties;
import com.seatflow.entity.CheckIn;
import com.seatflow.entity.Reservation;
import com.seatflow.entity.Room;
import com.seatflow.entity.TimeSlot;
import com.seatflow.entity.User;
import com.seatflow.mapper.CheckInMapper;
import com.seatflow.mapper.ReservationMapper;
import com.seatflow.mapper.RoomMapper;
import com.seatflow.mapper.TimeSlotMapper;
import com.seatflow.mapper.UserMapper;
import com.seatflow.reservation.dto.CancelReservationResponse;
import com.seatflow.reservation.event.SlotReleasedEvent;
import com.seatflow.reservation.dto.CheckInRequest;
import com.seatflow.reservation.dto.CheckInResponse;
import com.seatflow.reservation.dto.CheckinWindowResponse;
import com.seatflow.reservation.dto.CreateReservationRequest;
import com.seatflow.reservation.dto.ReservationResponse;
import io.micrometer.core.instrument.MeterRegistry;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DeadlockLoserDataAccessException;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionTemplate;

import java.security.SecureRandom;
import java.time.Clock;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeUnit;

@Slf4j
@Service
@RequiredArgsConstructor
public class ReservationService {

    private final Clock clock;
    private static final char[] CODE_ALPHABET =
            "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".toCharArray();

    private static final int STATUS_PENDING = 0;
    private static final int STATUS_CHECKED_IN = 1;
    private static final int STATUS_CANCELLED = 2;
    private static final int STATUS_TIMEOUT = 3;

    private final ReservationMapper reservationMapper;
    private final UserMapper userMapper;
    private final TimeSlotMapper timeSlotMapper;
    private final RoomMapper roomMapper;
    private final CheckInMapper checkInMapper;
    private final ViolationService violationService;
    private final ReservationRedisService redisService;
    private final ReservationProperties properties;
    private final TransactionTemplate transactionTemplate;
    private final ApplicationEventPublisher eventPublisher;
    private final MeterRegistry meterRegistry;
    private final SecureRandom secureRandom = new SecureRandom();

    public ReservationResponse create(Long userId, CreateReservationRequest request) {
        LocalDateTime now = LocalDateTime.now(clock);

        long fastResult;
        try {
            fastResult = redisService.fastReserve(userId, request.slotId());
        } catch (DataAccessException exception) {
            log.error("Redis unavailable while fast-reserving slot {}", request.slotId(), exception);
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
        if (fastResult == -1) {
            throw new BusinessException(ErrorCode.DUPLICATE_RESERVATION);
        }
        if (fastResult == -2) {
            throw new BusinessException(ErrorCode.NO_REMAINING);
        }
        if (fastResult < 0 && fastResult != -3) {
            throw new BusinessException(ErrorCode.SYSTEM_ERROR);
        }
        boolean capacityReserved = fastResult == 0;

        TimeSlot slot;
        try {
            slot = timeSlotMapper.selectById(request.slotId());
        } catch (DataAccessException exception) {
            if (capacityReserved) {
                redisService.compensateFastCapacity(userId, request.slotId());
            }
            log.error("Database unavailable while loading slot {}", request.slotId(), exception);
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
        if (slot == null) {
            if (capacityReserved) {
                redisService.compensateFastCapacity(userId, request.slotId());
            }
            throw new BusinessException(ErrorCode.SLOT_NOT_FOUND);
        }
        if (!isBookableDate(slot.getSlotDate(), now.toLocalDate())) {
            if (capacityReserved) {
                redisService.compensateCapacity(userId, slot);
            }
            throw new BusinessException(ErrorCode.SLOT_NOT_BOOKABLE, "仅可预约今天起 7 天内的时段");
        }
        LocalDateTime slotStart = LocalDateTime.of(slot.getSlotDate(), slot.getStartTime());
        if (!now.isBefore(slotStart)) {
            if (capacityReserved) {
                redisService.compensateCapacity(userId, slot);
            }
            throw new BusinessException(ErrorCode.SLOT_NOT_BOOKABLE, "时段已开始");
        }
        LocalDateTime expireAt = slotStart.plusMinutes(properties.getCheckinAfterMinutes());

        if (!capacityReserved) {
            long capacityResult;
            try {
                capacityResult = redisService.reserveCapacity(userId, slot);
            } catch (DataAccessException exception) {
                log.error("Redis unavailable while reserving capacity for slot {}", slot.getId(), exception);
                throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
            }
            if (capacityResult == -1) {
                throw new BusinessException(ErrorCode.DUPLICATE_RESERVATION);
            }
            if (capacityResult == -2) {
                throw new BusinessException(ErrorCode.NO_REMAINING);
            }
            if (capacityResult < 0) {
                throw new BusinessException(ErrorCode.SYSTEM_ERROR);
            }
            capacityReserved = true;
        }

        Room room;
        try {
            room = roomMapper.selectById(slot.getRoomId());
            if (room == null || !Integer.valueOf(1).equals(room.getStatus())) {
                throw new BusinessException(ErrorCode.ROOM_NOT_FOUND);
            }
            User user = userMapper.selectById(userId);
            if (user == null) {
                throw new BusinessException(ErrorCode.USER_NOT_FOUND);
            }
            if (user.getBanUntil() != null && user.getBanUntil().isAfter(now)) {
                throw new BusinessException(ErrorCode.USER_BANNED);
            }

            long quotaResult = redisService.reserveQuota(userId, slot.getSlotDate());
            if (quotaResult == -3) {
                throw new BusinessException(ErrorCode.DAILY_LIMIT_EXCEEDED);
            }
            if (quotaResult == -4) {
                throw new BusinessException(ErrorCode.PENDING_LIMIT_EXCEEDED);
            }
            if (quotaResult < 0) {
                throw new BusinessException(ErrorCode.SYSTEM_ERROR);
            }
        } catch (BusinessException exception) {
            redisService.compensateCapacity(userId, slot);
            throw exception;
        } catch (DataAccessException exception) {
            redisService.compensateCapacity(userId, slot);
            log.error("Redis/DB unavailable while checking quota for user {} slot {}", userId, slot.getId(), exception);
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }

        String checkinCode = generateCheckinCode();
        Reservation reservation;
        try {
            reservation = persistWithRetry(userId, slot, slotStart, expireAt, checkinCode);
        } catch (BusinessException exception) {
            redisService.compensateAfterCreate(userId, slot);
            throw exception;
        } catch (DuplicateKeyException exception) {
            redisService.compensateAfterCreate(userId, slot);
            throw new BusinessException(ErrorCode.DUPLICATE_RESERVATION);
        } catch (DataAccessException exception) {
            redisService.compensateAfterCreate(userId, slot);
            log.error("Database failure while persisting reservation for user {} slot {}", userId, slot.getId(), exception);
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        } catch (RuntimeException exception) {
            redisService.compensateAfterCreate(userId, slot);
            log.error("Unexpected failure while persisting reservation for user {} slot {}", userId, slot.getId(), exception);
            throw new BusinessException(ErrorCode.SYSTEM_ERROR);
        }

        redisService.enqueueExpire(reservation.getId(), reservation.getExpireAt());
        return toResponse(reservation, slot, room);
    }

    public PageResult<ReservationResponse> myReservations(Long userId, Integer status, long page, long size) {
        if (status != null && (status < STATUS_PENDING || status > STATUS_TIMEOUT)) {
            throw new BusinessException(ErrorCode.INVALID_PARAM, "预约状态不合法");
        }
        Page<Reservation> pageRequest = new Page<>(page, size);
        LambdaQueryWrapper<Reservation> query = new LambdaQueryWrapper<Reservation>()
                .eq(Reservation::getUserId, userId)
                .eq(status != null, Reservation::getStatus, status)
                .orderByDesc(Reservation::getCreatedAt);
        Page<Reservation> result = reservationMapper.selectPage(pageRequest, query);
        if (result.getRecords().isEmpty()) {
            return PageResult.of(List.of(), result.getTotal(), result.getCurrent(), result.getSize());
        }

        List<Long> slotIds = result.getRecords().stream().map(Reservation::getSlotId).distinct().toList();
        Map<Long, TimeSlot> slots = toMap(timeSlotMapper.selectBatchIds(slotIds), TimeSlot::getId);
        List<Long> roomIds = slots.values().stream().map(TimeSlot::getRoomId).distinct().toList();
        Map<Long, Room> rooms = toMap(roomMapper.selectBatchIds(roomIds), Room::getId);

        List<ReservationResponse> records = new ArrayList<>(result.getRecords().size());
        for (Reservation reservation : result.getRecords()) {
            TimeSlot slot = slots.get(reservation.getSlotId());
            if (slot == null) {
                continue;
            }
            Room room = rooms.get(slot.getRoomId());
            if (room == null) {
                continue;
            }
            records.add(toResponse(reservation, slot, room));
        }
        return PageResult.of(records, result.getTotal(), result.getCurrent(), result.getSize());
    }

    public ReservationResponse getById(Long userId, Long reservationId) {
        Reservation reservation = reservationMapper.selectById(reservationId);
        if (reservation == null || !Objects.equals(reservation.getUserId(), userId)) {
            throw new BusinessException(ErrorCode.RESERVATION_NOT_FOUND);
        }
        TimeSlot slot = timeSlotMapper.selectById(reservation.getSlotId());
        if (slot == null) {
            throw new BusinessException(ErrorCode.SLOT_NOT_FOUND);
        }
        Room room = roomMapper.selectById(slot.getRoomId());
        if (room == null) {
            throw new BusinessException(ErrorCode.ROOM_NOT_FOUND);
        }
        return toResponse(reservation, slot, room);
    }

    public CancelReservationResponse cancel(Long userId, Long reservationId) {
        Reservation reservation = reservationMapper.selectById(reservationId);
        if (reservation == null || !Objects.equals(reservation.getUserId(), userId)) {
            throw new BusinessException(ErrorCode.RESERVATION_NOT_FOUND);
        }
        if (!Integer.valueOf(STATUS_PENDING).equals(reservation.getStatus())) {
            throw new BusinessException(ErrorCode.RESERVATION_STATE_INVALID);
        }
        TimeSlot slot = timeSlotMapper.selectById(reservation.getSlotId());
        if (slot == null) {
            throw new BusinessException(ErrorCode.SLOT_NOT_FOUND);
        }
        LocalDateTime now = LocalDateTime.now(clock);
        if (!now.isBefore(reservation.getExpireAt())) {
            throw new BusinessException(ErrorCode.CANCEL_TIME_EXPIRED);
        }
        LocalDateTime slotStart = LocalDateTime.of(slot.getSlotDate(), slot.getStartTime());
        LocalDateTime freeCancelUntil = slotStart.minusMinutes(properties.getFreeCancelBeforeMinutes());
        boolean lateCancel = !now.isBefore(freeCancelUntil);

        CancelOutcome outcome;
        try {
            outcome = transactionTemplate.execute(status -> {
                User locked = userMapper.selectForUpdate(userId);
                if (locked == null) {
                    throw new BusinessException(ErrorCode.USER_NOT_FOUND);
                }
                int updated = reservationMapper.cancel(reservationId, userId, LocalDateTime.now(clock));
                if (updated != 1) {
                    throw new BusinessException(ErrorCode.RESERVATION_STATE_INVALID);
                }
                int released = timeSlotMapper.incrementRemaining(slot.getId());
                if (released != 1) {
                    log.warn("Slot {} remaining was not incremented on cancel (already at capacity?)", slot.getId());
                }
                ViolationOutcome violation = null;
                if (lateCancel) {
                    violation = violationService.record(userId, reservationId, 2);
                }
                return new CancelOutcome(violation);
            });
        } catch (DataAccessException exception) {
            log.error("Database failure while cancelling reservation {}", reservationId, exception);
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
        if (outcome == null) {
            throw new BusinessException(ErrorCode.SYSTEM_ERROR);
        }
        redisService.releaseAfterCancel(userId, slot, reservationId);
        eventPublisher.publishEvent(new SlotReleasedEvent(slot.getId()));
        ViolationOutcome violation = outcome.violation();
        return new CancelReservationResponse(
                reservationId,
                STATUS_CANCELLED,
                statusText(STATUS_CANCELLED),
                violation != null && violation.recorded(),
                violation != null && violation.banned(),
                violation == null ? null : violation.banUntil()
        );
    }

    public CheckInResponse checkIn(Long userId, Long reservationId, CheckInRequest request) {
        Reservation reservation = reservationMapper.selectById(reservationId);
        if (reservation == null || !Objects.equals(reservation.getUserId(), userId)) {
            throw new BusinessException(ErrorCode.RESERVATION_NOT_FOUND);
        }
        if (Integer.valueOf(STATUS_CHECKED_IN).equals(reservation.getStatus())) {
            throw new BusinessException(ErrorCode.ALREADY_CHECKED_IN);
        }
        if (!Integer.valueOf(STATUS_PENDING).equals(reservation.getStatus())) {
            throw new BusinessException(ErrorCode.RESERVATION_STATE_INVALID);
        }
        if (!Objects.equals(reservation.getCheckinCode(), request.checkinCode())) {
            throw new BusinessException(ErrorCode.CHECKIN_CODE_INVALID);
        }
        TimeSlot slot = timeSlotMapper.selectById(reservation.getSlotId());
        if (slot == null) {
            throw new BusinessException(ErrorCode.SLOT_NOT_FOUND);
        }
        LocalDateTime now = LocalDateTime.now(clock);
        LocalDateTime windowStart = LocalDateTime.of(slot.getSlotDate(), slot.getStartTime())
                .minusMinutes(properties.getCheckinBeforeMinutes());
        if (now.isBefore(windowStart) || now.isAfter(reservation.getExpireAt())) {
            throw new BusinessException(ErrorCode.CHECKIN_WINDOW_CLOSED);
        }

        LocalDateTime checkinTime;
        try {
            checkinTime = transactionTemplate.execute(status -> {
                int updated = reservationMapper.checkIn(reservationId, userId, LocalDateTime.now(clock));
                if (updated != 1) {
                    Reservation current = reservationMapper.selectById(reservationId);
                    if (current != null && Integer.valueOf(STATUS_CHECKED_IN).equals(current.getStatus())) {
                        throw new BusinessException(ErrorCode.ALREADY_CHECKED_IN);
                    }
                    throw new BusinessException(ErrorCode.RESERVATION_STATE_INVALID);
                }
                CheckIn checkIn = new CheckIn();
                checkIn.setReservationId(reservationId);
                checkIn.setCheckinTime(now);
                checkIn.setOperatorType(0);
                checkInMapper.insert(checkIn);
                return now;
            });
        } catch (DuplicateKeyException exception) {
            throw new BusinessException(ErrorCode.ALREADY_CHECKED_IN);
        } catch (DataAccessException exception) {
            log.error("Database failure while checking in reservation {}", reservationId, exception);
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
        if (checkinTime == null) {
            throw new BusinessException(ErrorCode.SYSTEM_ERROR);
        }
        redisService.afterCheckIn(userId, reservationId);
        return new CheckInResponse(reservationId, STATUS_CHECKED_IN,
                statusText(STATUS_CHECKED_IN), checkinTime);
    }

    private Reservation persistWithRetry(Long userId, TimeSlot slot, LocalDateTime slotStart,
                                         LocalDateTime expireAt, String checkinCode) {
        DeadlockLoserDataAccessException lastDeadlock = null;
        for (int attempt = 1; attempt <= 2; attempt++) {
            long start = System.nanoTime();
            try {
                return transactionTemplate.execute(status ->
                        persistReservation(userId, slot, slotStart, expireAt, checkinCode));
            } catch (DeadlockLoserDataAccessException exception) {
                lastDeadlock = exception;
                log.warn("Deadlock while creating reservation for user {} slot {}, retrying attempt {}",
                        userId, slot.getId(), attempt);
            } finally {
                meterRegistry.timer("seatflow.perf.db_persist")
                        .record(System.nanoTime() - start, TimeUnit.NANOSECONDS);
            }
        }
        if (lastDeadlock != null) {
            throw lastDeadlock;
        }
        throw new BusinessException(ErrorCode.SYSTEM_ERROR);
    }

    private Reservation persistReservation(Long userId, TimeSlot slot, LocalDateTime slotStart,
                                           LocalDateTime expireAt, String checkinCode) {
        User locked = userMapper.selectForUpdate(userId);
        if (locked == null) {
            throw new BusinessException(ErrorCode.USER_NOT_FOUND);
        }
        if (locked.getBanUntil() != null && locked.getBanUntil().isAfter(LocalDateTime.now(clock))) {
            throw new BusinessException(ErrorCode.USER_BANNED);
        }
        if (!LocalDateTime.now(clock).isBefore(slotStart)) {
            throw new BusinessException(ErrorCode.SLOT_NOT_BOOKABLE, "时段已开始");
        }
        if (reservationMapper.countDailyBySlotDate(userId, slot.getSlotDate()) >= properties.getDailyLimit()) {
            throw new BusinessException(ErrorCode.DAILY_LIMIT_EXCEEDED);
        }
        if (reservationMapper.countPending(userId) >= properties.getPendingLimit()) {
            throw new BusinessException(ErrorCode.PENDING_LIMIT_EXCEEDED);
        }

        // Update the hot slot row first so FK checks on insert do not promote a shared lock to exclusive.
        int updated = timeSlotMapper.decrementRemaining(slot.getId());
        if (updated != 1) {
            throw new BusinessException(ErrorCode.NO_REMAINING);
        }

        Reservation reservation = new Reservation();
        reservation.setUserId(userId);
        reservation.setSlotId(slot.getId());
        reservation.setStatus(STATUS_PENDING);
        reservation.setCheckinCode(checkinCode);
        reservation.setExpireAt(expireAt);
        reservationMapper.insert(reservation);
        return reservation;
    }

    private ReservationResponse toResponse(Reservation reservation, TimeSlot slot, Room room) {
        LocalDateTime slotStart = LocalDateTime.of(slot.getSlotDate(), slot.getStartTime());
        CheckinWindowResponse window = new CheckinWindowResponse(
                slotStart.minusMinutes(properties.getCheckinBeforeMinutes()),
                reservation.getExpireAt());
        return new ReservationResponse(
                reservation.getId(),
                slot.getId(),
                room.getName(),
                slot.getSlotDate(),
                slot.getStartTime(),
                slot.getEndTime(),
                reservation.getStatus(),
                statusText(reservation.getStatus()),
                reservation.getCheckinCode(),
                window,
                reservation.getExpireAt()
        );
    }

    private boolean isBookableDate(LocalDate slotDate, LocalDate today) {
        return !slotDate.isBefore(today) && !slotDate.isAfter(today.plusDays(properties.getAheadDays() - 1L));
    }

    private String generateCheckinCode() {
        char[] code = new char[16];
        for (int i = 0; i < code.length; i++) {
            code[i] = CODE_ALPHABET[secureRandom.nextInt(CODE_ALPHABET.length)];
        }
        return new String(code);
    }

    private String statusText(Integer status) {
        if (status == null) {
            return "未知";
        }
        return switch (status) {
            case STATUS_PENDING -> "待签到";
            case STATUS_CHECKED_IN -> "已签到";
            case STATUS_CANCELLED -> "已取消";
            case STATUS_TIMEOUT -> "超时取消";
            default -> "未知";
        };
    }

    private <T> Map<Long, T> toMap(Collection<T> values, java.util.function.Function<T, Long> idGetter) {
        Map<Long, T> result = new HashMap<>();
        for (T value : values) {
            result.put(idGetter.apply(value), value);
        }
        return result;
    }

    private record CancelOutcome(ViolationOutcome violation) {
    }
}
