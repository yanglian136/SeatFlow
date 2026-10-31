package com.seatflow.admin.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.extension.plugins.pagination.Page;
import com.seatflow.admin.dto.AdminReservationResponse;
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
import com.seatflow.reservation.dto.CheckInResponse;
import com.seatflow.reservation.service.ReservationRedisService;
import com.seatflow.reservation.service.ReservationStatusText;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.util.StringUtils;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.function.Function;

@Slf4j
@Service
@RequiredArgsConstructor
public class AdminReservationService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    private static final int STATUS_PENDING = 0;
    private static final int STATUS_CHECKED_IN = 1;
    private static final int STATUS_CANCELLED = 2;
    private static final int STATUS_TIMEOUT = 3;

    private final ReservationMapper reservationMapper;
    private final TimeSlotMapper timeSlotMapper;
    private final RoomMapper roomMapper;
    private final UserMapper userMapper;
    private final CheckInMapper checkInMapper;
    private final ReservationRedisService redisService;
    private final ReservationProperties properties;
    private final TransactionTemplate transactionTemplate;

    public PageResult<AdminReservationResponse> query(Long roomId, LocalDate date, Integer status,
                                                       String studentNo, long page, long size) {
        if (status != null && (status < STATUS_PENDING || status > STATUS_TIMEOUT)) {
            throw new BusinessException(ErrorCode.INVALID_PARAM, "预约状态不合法");
        }
        Long userIdFilter = null;
        if (StringUtils.hasText(studentNo)) {
            User user = userMapper.selectOne(new LambdaQueryWrapper<User>()
                    .eq(User::getStudentNo, studentNo.trim())
                    .last("LIMIT 1"));
            if (user == null) {
                return emptyPage(page, size);
            }
            userIdFilter = user.getId();
        }

        List<Long> slotIdsFilter = null;
        if (roomId != null || date != null) {
            LambdaQueryWrapper<TimeSlot> slotQuery = new LambdaQueryWrapper<TimeSlot>()
                    .select(TimeSlot::getId)
                    .eq(roomId != null, TimeSlot::getRoomId, roomId)
                    .eq(date != null, TimeSlot::getSlotDate, date);
            List<TimeSlot> slots = timeSlotMapper.selectList(slotQuery);
            if (slots.isEmpty()) {
                return emptyPage(page, size);
            }
            slotIdsFilter = slots.stream().map(TimeSlot::getId).toList();
        }

        Page<Reservation> pageRequest = new Page<>(page, size);
        LambdaQueryWrapper<Reservation> query = new LambdaQueryWrapper<Reservation>()
                .eq(userIdFilter != null, Reservation::getUserId, userIdFilter)
                .eq(status != null, Reservation::getStatus, status)
                .in(slotIdsFilter != null, Reservation::getSlotId, slotIdsFilter)
                .orderByDesc(Reservation::getCreatedAt);
        Page<Reservation> result = reservationMapper.selectPage(pageRequest, query);
        if (result.getRecords().isEmpty()) {
            return PageResult.of(List.of(), result.getTotal(), result.getCurrent(), result.getSize());
        }

        List<Long> slotIds = result.getRecords().stream().map(Reservation::getSlotId).distinct().toList();
        List<Long> userIds = result.getRecords().stream().map(Reservation::getUserId).distinct().toList();
        Map<Long, TimeSlot> slots = toMap(timeSlotMapper.selectBatchIds(slotIds), TimeSlot::getId);
        List<Long> roomIds = slots.values().stream().map(TimeSlot::getRoomId).distinct().toList();
        Map<Long, Room> rooms = roomIds.isEmpty()
                ? Map.of()
                : toMap(roomMapper.selectBatchIds(roomIds), Room::getId);
        Map<Long, User> users = toMap(userMapper.selectBatchIds(userIds), User::getId);

        List<AdminReservationResponse> records = new ArrayList<>(result.getRecords().size());
        for (Reservation reservation : result.getRecords()) {
            TimeSlot slot = slots.get(reservation.getSlotId());
            Room room = slot == null ? null : rooms.get(slot.getRoomId());
            User user = users.get(reservation.getUserId());
            if (slot == null || room == null || user == null) {
                continue;
            }
            records.add(new AdminReservationResponse(
                    reservation.getId(),
                    user.getId(),
                    user.getStudentNo(),
                    user.getNickname(),
                    room.getId(),
                    room.getName(),
                    slot.getId(),
                    slot.getSlotDate(),
                    slot.getStartTime(),
                    slot.getEndTime(),
                    reservation.getStatus(),
                    ReservationStatusText.of(reservation.getStatus()),
                    reservation.getExpireAt(),
                    reservation.getCreatedAt()
            ));
        }
        return PageResult.of(records, result.getTotal(), result.getCurrent(), result.getSize());
    }

    public CheckInResponse manualCheckIn(Long adminId, Long reservationId) {
        Reservation reservation = reservationMapper.selectById(reservationId);
        if (reservation == null) {
            throw new BusinessException(ErrorCode.RESERVATION_NOT_FOUND);
        }
        if (Integer.valueOf(STATUS_CHECKED_IN).equals(reservation.getStatus())) {
            throw new BusinessException(ErrorCode.ALREADY_CHECKED_IN);
        }
        if (!Integer.valueOf(STATUS_PENDING).equals(reservation.getStatus())) {
            throw new BusinessException(ErrorCode.RESERVATION_STATE_INVALID);
        }
        TimeSlot slot = timeSlotMapper.selectById(reservation.getSlotId());
        if (slot == null) {
            throw new BusinessException(ErrorCode.SLOT_NOT_FOUND);
        }
        LocalDateTime now = LocalDateTime.now(ZONE);
        LocalDateTime slotStart = LocalDateTime.of(slot.getSlotDate(), slot.getStartTime());
        LocalDateTime slotEnd = LocalDateTime.of(slot.getSlotDate(), slot.getEndTime());
        LocalDateTime windowStart = slotStart.minusMinutes(properties.getCheckinBeforeMinutes());
        if (now.isBefore(windowStart) || !now.isBefore(slotEnd)) {
            throw new BusinessException(ErrorCode.CHECKIN_WINDOW_CLOSED);
        }

        LocalDateTime checkinTime;
        try {
            checkinTime = transactionTemplate.execute(status -> {
                int updated = reservationMapper.adminCheckIn(reservationId);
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
                checkIn.setOperatorType(1);
                checkIn.setOperatorId(adminId);
                checkInMapper.insert(checkIn);
                return now;
            });
        } catch (DuplicateKeyException exception) {
            throw new BusinessException(ErrorCode.ALREADY_CHECKED_IN);
        } catch (DataAccessException exception) {
            log.error("Database failure during admin check-in for reservation {}", reservationId, exception);
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
        if (checkinTime == null) {
            throw new BusinessException(ErrorCode.SYSTEM_ERROR);
        }
        redisService.afterCheckIn(reservation.getUserId(), reservationId);
        return new CheckInResponse(reservationId, STATUS_CHECKED_IN,
                ReservationStatusText.of(STATUS_CHECKED_IN), checkinTime);
    }

    private PageResult<AdminReservationResponse> emptyPage(long page, long size) {
        return PageResult.of(List.of(), 0, page, size);
    }

    private <T> Map<Long, T> toMap(Collection<T> values, Function<T, Long> idGetter) {
        Map<Long, T> result = new HashMap<>();
        for (T value : values) {
            result.put(idGetter.apply(value), value);
        }
        return result;
    }
}
