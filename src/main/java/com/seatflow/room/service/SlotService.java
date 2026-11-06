package com.seatflow.room.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.entity.Room;
import com.seatflow.entity.TimeSlot;
import com.seatflow.mapper.RoomMapper;
import com.seatflow.mapper.TimeSlotMapper;
import com.seatflow.room.dto.RoomResponse;
import com.seatflow.room.dto.RoomSlotsResponse;
import com.seatflow.room.dto.SlotBatchCreateRequest;
import com.seatflow.room.dto.SlotBatchCreateResponse;
import com.seatflow.room.dto.SlotResponse;
import lombok.RequiredArgsConstructor;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import java.time.Duration;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.ZoneId;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

@Service
@RequiredArgsConstructor
public class SlotService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    private static final int BOOKING_DAYS = 7;

    private static final String STATUS_BOOKABLE = "BOOKABLE";
    private static final String STATUS_FULL = "FULL";
    private static final String STATUS_ONGOING = "ONGOING";
    private static final String STATUS_ENDED = "ENDED";
    private static final String STATUS_DISABLED = "DISABLED";

    private final RoomMapper roomMapper;
    private final TimeSlotMapper timeSlotMapper;
    private final SlotRemainCache slotRemainCache;

    @Transactional(readOnly = true)
    public RoomSlotsResponse query(Long roomId, LocalDate date, boolean admin) {
        return query(roomId, date, admin, true);
    }

    /**
     * useRemainCache=false answers straight from the time_slot row and touches Redis zero times.
     * The public board wants that: it loops every room, so the cached read turned one page poll into
     * "one MGET plus a SET NX per slot" every 30 seconds per open tab, and every room's remain cache
     * back to warm - which is what made a cold-read measurement impossible to take.
     */
    @Transactional(readOnly = true)
    public RoomSlotsResponse query(Long roomId, LocalDate date, boolean admin, boolean useRemainCache) {
        Room room = roomMapper.selectById(roomId);
        if (room == null || (!admin && !Integer.valueOf(1).equals(room.getStatus()))) {
            throw new BusinessException(ErrorCode.ROOM_NOT_FOUND);
        }
        LocalDate today = LocalDate.now(ZONE);
        if (!admin && (date.isBefore(today) || date.isAfter(today.plusDays(BOOKING_DAYS - 1)))) {
            throw new BusinessException(ErrorCode.SLOT_NOT_BOOKABLE, "仅可查询今天起 7 天内的时段");
        }

        List<TimeSlot> slots = timeSlotMapper.selectList(new LambdaQueryWrapper<TimeSlot>()
                .eq(TimeSlot::getRoomId, roomId)
                .eq(TimeSlot::getSlotDate, date)
                .orderByAsc(TimeSlot::getStartTime));
        Map<Long, Integer> remaining = useRemainCache ? slotRemainCache.getRemaining(slots) : Map.of();
        LocalDateTime now = LocalDateTime.now(ZONE);
        List<SlotResponse> responses = slots.stream()
                .map(slot -> toResponse(room, slot, remaining.getOrDefault(slot.getId(), slot.getRemaining()), now))
                .toList();
        return new RoomSlotsResponse(room.getId(), room.getName(), date, responses);
    }

    /**
     * One sweep for the public board: every room's slots of one date in a single query.
     *
     * The board loops all rooms, and going through {@link #query} per room costs two SELECTs each -
     * the room row again (the caller just listed the rooms) plus that room's slots - so a sweep of
     * five rooms was eleven statements. Here it is one, and the Redis remain cache is still not
     * touched: same rule as {@code query(..., useRemainCache = false)}, the board is a display, not
     * an allocation read.
     *
     * The per-room path is the reference for what a slot means; the equivalence is asserted in
     * PublicOverviewIT, because a batched rewrite that quietly drops a status rule is exactly the
     * kind of bug no exit code reports.
     */
    @Transactional(readOnly = true)
    public Map<Long, List<SlotResponse>> queryForBoard(Collection<RoomResponse> rooms, LocalDate date) {
        if (rooms.isEmpty()) {
            return Map.of();
        }
        Map<Long, Boolean> enabledByRoom = new HashMap<>();
        for (RoomResponse room : rooms) {
            enabledByRoom.put(room.id(), Integer.valueOf(1).equals(room.status()));
        }
        List<TimeSlot> slots = timeSlotMapper.selectList(new LambdaQueryWrapper<TimeSlot>()
                .in(TimeSlot::getRoomId, enabledByRoom.keySet())
                .eq(TimeSlot::getSlotDate, date)
                .orderByAsc(TimeSlot::getRoomId)
                .orderByAsc(TimeSlot::getStartTime));
        LocalDateTime now = LocalDateTime.now(ZONE);
        Map<Long, List<SlotResponse>> byRoom = new LinkedHashMap<>();
        for (TimeSlot slot : slots) {
            byRoom.computeIfAbsent(slot.getRoomId(), k -> new ArrayList<>())
                    .add(toResponse(Boolean.TRUE.equals(enabledByRoom.get(slot.getRoomId())),
                            slot, slot.getRemaining(), now));
        }
        return byRoom;
    }

    @Transactional
    public SlotBatchCreateResponse batchCreate(SlotBatchCreateRequest request) {
        validateBatchRequest(request);
        Room room = roomMapper.selectById(request.roomId());
        if (room == null || !Integer.valueOf(1).equals(room.getStatus())) {
            throw new BusinessException(ErrorCode.ROOM_NOT_FOUND);
        }

        int duration = request.durationMinutes();
        long totalMinutes = Duration.between(request.startTime(), request.endTime()).toMinutes();
        if (totalMinutes <= 0 || totalMinutes % duration != 0) {
            throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "起止时间必须能被单场时长整除");
        }
        if (request.startTime().isBefore(room.getOpenTime()) || request.endTime().isAfter(room.getCloseTime())) {
            throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "时段必须落在自习室开放时间内");
        }

        Set<Integer> weekdays = new HashSet<>(request.weekdays());
        int created = 0;
        int skipped = 0;
        try {
            for (LocalDate date = request.startDate();
                 !date.isAfter(request.endDate());
                 date = date.plusDays(1)) {
                if (!weekdays.contains(date.getDayOfWeek().getValue())) {
                    continue;
                }
                List<TimeSlot> existing = timeSlotMapper.selectList(new LambdaQueryWrapper<TimeSlot>()
                        .eq(TimeSlot::getRoomId, request.roomId())
                        .eq(TimeSlot::getSlotDate, date));
                LocalTime cursor = request.startTime();
                while (cursor.isBefore(request.endTime())) {
                    LocalTime next = cursor.plusMinutes(duration);
                    if (next.isAfter(request.endTime())) {
                        throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "时段时长无法整除");
                    }
                    LocalTime candidateStart = cursor;
                    LocalTime candidateEnd = next;
                    boolean same = existing.stream().anyMatch(slot ->
                            candidateStart.equals(slot.getStartTime()) && candidateEnd.equals(slot.getEndTime()));
                    if (same) {
                        skipped++;
                        cursor = next;
                        continue;
                    }
                    boolean overlaps = existing.stream().anyMatch(slot ->
                            candidateStart.isBefore(slot.getEndTime()) && slot.getStartTime().isBefore(candidateEnd));
                    if (overlaps) {
                        throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "生成时段与已有/本次时段重叠");
                    }
                    if (candidateStart.isBefore(room.getOpenTime()) || candidateEnd.isAfter(room.getCloseTime())) {
                        throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "时段必须落在自习室开放时间内");
                    }
                    TimeSlot slot = new TimeSlot();
                    slot.setRoomId(room.getId());
                    slot.setSlotDate(date);
                    slot.setStartTime(candidateStart);
                    slot.setEndTime(candidateEnd);
                    slot.setCapacity(request.capacity());
                    slot.setRemaining(request.capacity());
                    timeSlotMapper.insert(slot);
                    created++;
                    cursor = next;
                }
            }
        } catch (DuplicateKeyException exception) {
            throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "时段已存在，请重试");
        }
        return new SlotBatchCreateResponse(created, skipped);
    }

    @Transactional
    public SlotResponse updateCapacity(Long slotId, int newCapacity) {
        TimeSlot slot = timeSlotMapper.selectForUpdate(slotId);
        if (slot == null) {
            throw new BusinessException(ErrorCode.SLOT_NOT_FOUND);
        }
        int used = slot.getCapacity() - slot.getRemaining();
        if (newCapacity < used) {
            throw new BusinessException(ErrorCode.CAPACITY_BELOW_USED);
        }
        int newRemaining = newCapacity - used;
        if (!Integer.valueOf(newCapacity).equals(slot.getCapacity())) {
            slot.setCapacity(newCapacity);
            slot.setRemaining(newRemaining);
            if (timeSlotMapper.updateById(slot) != 1) {
                throw new BusinessException(ErrorCode.SYSTEM_ERROR);
            }
            evictSlotAfterCommit(slotId);
        }
        Room room = roomMapper.selectById(slot.getRoomId());
        if (room == null) {
            throw new BusinessException(ErrorCode.ROOM_NOT_FOUND);
        }
        return toResponse(room, slot, newRemaining, LocalDateTime.now(ZONE));
    }

    private void evictSlotAfterCommit(Long slotId) {
        if (TransactionSynchronizationManager.isSynchronizationActive()) {
            TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
                @Override
                public void afterCommit() {
                    slotRemainCache.evictSlot(slotId);
                }
            });
        } else {
            slotRemainCache.evictSlot(slotId);
        }
    }

    private SlotResponse toResponse(Room room, TimeSlot slot, Integer remainingValue, LocalDateTime now) {
        return toResponse(Integer.valueOf(1).equals(room.getStatus()), slot, remainingValue, now);
    }

    /**
     * The single place a slot's display status is derived. Taking the flag rather than the room keeps
     * the batched board sweep and the per-room read from drifting apart: both go through this rule,
     * and PublicOverviewIT asserts they answer the same thing.
     */
    private SlotResponse toResponse(boolean enabled, TimeSlot slot, Integer remainingValue, LocalDateTime now) {
        int remaining = Math.max(0, remainingValue == null ? 0 : remainingValue);
        LocalDateTime start = LocalDateTime.of(slot.getSlotDate(), slot.getStartTime());
        LocalDateTime end = LocalDateTime.of(slot.getSlotDate(), slot.getEndTime());

        String status;
        if (!enabled) {
            status = STATUS_DISABLED;
        } else if (now.isAfter(end)) {
            status = STATUS_ENDED;
        } else if (!now.isBefore(start)) {
            status = STATUS_ONGOING;
        } else if (remaining <= 0) {
            status = STATUS_FULL;
        } else {
            status = STATUS_BOOKABLE;
        }
        boolean bookable = enabled && now.isBefore(start) && remaining > 0;
        return new SlotResponse(slot.getId(), slot.getStartTime(), slot.getEndTime(),
                slot.getCapacity(), remaining, status, bookable);
    }

    private void validateBatchRequest(SlotBatchCreateRequest request) {
        if (request.roomId() == null || request.startDate() == null || request.endDate() == null
                || request.startTime() == null || request.endTime() == null
                || request.durationMinutes() == null || request.capacity() == null
                || request.weekdays() == null || request.weekdays().isEmpty()) {
            throw new BusinessException(ErrorCode.INVALID_PARAM, "批量生成参数不完整");
        }
        if (request.endDate().isBefore(request.startDate())) {
            throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "结束日期不能早于开始日期");
        }
        if (ChronoUnit.DAYS.between(request.startDate(), request.endDate()) > 30) {
            throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "单次最多生成 31 天时段");
        }
        if (request.weekdays().stream().anyMatch(day -> day == null || day < 1 || day > 7)) {
            throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "星期取值必须为 1-7");
        }
        if (request.durationMinutes() <= 0 || request.capacity() <= 0
                || !request.startTime().isBefore(request.endTime())) {
            throw new BusinessException(ErrorCode.SLOT_CONFIG_INVALID, "时长、容量或起止时间不合法");
        }
    }
}
