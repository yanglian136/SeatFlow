package com.seatflow.waitlist.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.config.ReservationProperties;
import com.seatflow.entity.Notification;
import com.seatflow.entity.Room;
import com.seatflow.entity.TimeSlot;
import com.seatflow.entity.Waitlist;
import com.seatflow.mapper.NotificationMapper;
import com.seatflow.mapper.RoomMapper;
import com.seatflow.mapper.TimeSlotMapper;
import com.seatflow.mapper.WaitlistMapper;
import com.seatflow.reservation.dto.CreateReservationRequest;
import com.seatflow.reservation.dto.ReservationResponse;
import com.seatflow.reservation.event.SlotReleasedEvent;
import com.seatflow.reservation.service.ReservationService;
import com.seatflow.waitlist.dto.JoinWaitlistRequest;
import com.seatflow.waitlist.dto.WaitlistResponse;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.context.event.EventListener;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.Clock;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;
import java.util.stream.Collectors;

@Slf4j
@Service
@RequiredArgsConstructor
public class WaitlistService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private final Clock clock;
    private static final int STATUS_WAITING = 0;
    private static final int STATUS_NOTIFIED = 1;
    private static final int STATUS_CONFIRMED = 2;
    private static final int STATUS_EXPIRED = 3;
    private static final int NOTIFY_MINUTES = 5;
    private static final int TYPE_WAITLIST_PROMOTED = 2;
    private static final int PROMOTE_ATTEMPTS = 3;
    private static final DateTimeFormatter TIME_FORMAT = DateTimeFormatter.ofPattern("HH:mm");

    private final WaitlistMapper waitlistMapper;
    private final TimeSlotMapper timeSlotMapper;
    private final RoomMapper roomMapper;
    private final NotificationMapper notificationMapper;
    private final ReservationService reservationService;
    private final ReservationProperties reservationProperties;
    private final StringRedisTemplate redisTemplate;

    @Transactional
    public WaitlistResponse join(Long userId, JoinWaitlistRequest request) {
        TimeSlot slot = timeSlotMapper.selectById(request.slotId());
        if (slot == null) {
            throw new BusinessException(ErrorCode.SLOT_NOT_FOUND);
        }
        Room room = roomMapper.selectById(slot.getRoomId());
        if (room == null || !Integer.valueOf(1).equals(room.getStatus())) {
            throw new BusinessException(ErrorCode.ROOM_NOT_FOUND);
        }
        LocalDateTime now = LocalDateTime.now(clock);
        LocalDate today = now.toLocalDate();
        if (slot.getSlotDate().isBefore(today)
                || slot.getSlotDate().isAfter(today.plusDays(reservationProperties.getAheadDays() - 1L))) {
            throw new BusinessException(ErrorCode.SLOT_NOT_BOOKABLE, "仅可候补今天起 7 天内的时段");
        }
        LocalDateTime start = LocalDateTime.of(slot.getSlotDate(), slot.getStartTime());
        if (!now.isBefore(start)) {
            throw new BusinessException(ErrorCode.SLOT_NOT_BOOKABLE, "时段已开始");
        }
        if (slot.getRemaining() != null && slot.getRemaining() > 0) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "该时段仍有余量，请直接预约");
        }
        long active = waitlistMapper.selectCount(new LambdaQueryWrapper<Waitlist>()
                .eq(Waitlist::getUserId, userId)
                .eq(Waitlist::getSlotId, slot.getId())
                .in(Waitlist::getStatus, STATUS_WAITING, STATUS_NOTIFIED));
        if (active > 0) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "已在该时段候补中");
        }

        Waitlist waitlist = new Waitlist();
        waitlist.setUserId(userId);
        waitlist.setSlotId(slot.getId());
        waitlist.setStatus(STATUS_WAITING);
        waitlist.setJoinedAt(now);
        try {
            waitlistMapper.insert(waitlist);
        } catch (DuplicateKeyException exception) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "已在该时段候补中");
        }
        addToQueue(slot.getId(), waitlist.getId(), now);
        List<Long> waitingIds = waitlistMapper.selectList(new LambdaQueryWrapper<Waitlist>()
                        .select(Waitlist::getId)
                        .eq(Waitlist::getSlotId, slot.getId())
                        .eq(Waitlist::getStatus, STATUS_WAITING)
                        .orderByAsc(Waitlist::getId))
                .stream()
                .map(Waitlist::getId)
                .toList();
        return WaitlistResponse.of(waitlist, slot, room, positionOf(waitlist, waitingIds));
    }

    @Transactional(readOnly = true)
    public List<WaitlistResponse> my(Long userId) {
        List<Waitlist> waitlists = waitlistMapper.selectList(new LambdaQueryWrapper<Waitlist>()
                .eq(Waitlist::getUserId, userId)
                .orderByDesc(Waitlist::getCreatedAt));
        if (waitlists.isEmpty()) {
            return List.of();
        }
        List<Long> slotIds = waitlists.stream().map(Waitlist::getSlotId).distinct().toList();
        Map<Long, TimeSlot> slots = toMap(timeSlotMapper.selectBatchIds(slotIds), TimeSlot::getId);
        List<Long> roomIds = slots.values().stream().map(TimeSlot::getRoomId).distinct().toList();
        Map<Long, Room> rooms = roomIds.isEmpty()
                ? Map.of()
                : toMap(roomMapper.selectBatchIds(roomIds), Room::getId);
        // 一次把涉及时段的排队者全部取回来，在内存里排名次；避免每条候补各查一次
        Map<Long, List<Long>> queueBySlot = waitlistMapper.selectList(new LambdaQueryWrapper<Waitlist>()
                        .select(Waitlist::getId, Waitlist::getSlotId)
                        .in(Waitlist::getSlotId, slotIds)
                        .eq(Waitlist::getStatus, STATUS_WAITING)
                        .orderByAsc(Waitlist::getId))
                .stream()
                .collect(Collectors.groupingBy(Waitlist::getSlotId,
                        Collectors.mapping(Waitlist::getId, Collectors.toList())));
        List<WaitlistResponse> result = new ArrayList<>(waitlists.size());
        for (Waitlist waitlist : waitlists) {
            TimeSlot slot = slots.get(waitlist.getSlotId());
            Room room = slot == null ? null : rooms.get(slot.getRoomId());
            if (slot != null && room != null) {
                result.add(WaitlistResponse.of(waitlist, slot, room,
                        positionOf(waitlist, queueBySlot.get(waitlist.getSlotId()))));
            }
        }
        return result;
    }

    /** 排队中按 id 升序取名次；已通知说明已经轮到你了；确认或过期没有位次 */
    private Integer positionOf(Waitlist waitlist, List<Long> waitingIds) {
        if (waitlist.getStatus() != null && waitlist.getStatus() == STATUS_NOTIFIED) {
            return 1;
        }
        if (waitlist.getStatus() == null || waitlist.getStatus() != STATUS_WAITING || waitingIds == null) {
            return null;
        }
        int index = waitingIds.indexOf(waitlist.getId());
        return index < 0 ? null : index + 1;
    }

    @Transactional
    public void cancel(Long userId, Long waitlistId) {
        Waitlist waitlist = requireOwned(userId, waitlistId);
        if (waitlist.getStatus() == null
                || (waitlist.getStatus() != STATUS_WAITING && waitlist.getStatus() != STATUS_NOTIFIED)) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "候补状态不允许取消");
        }
        int updated = waitlistMapper.update(null, new LambdaUpdateWrapper<Waitlist>()
                .eq(Waitlist::getId, waitlistId)
                .eq(Waitlist::getStatus, waitlist.getStatus())
                .set(Waitlist::getStatus, STATUS_EXPIRED));
        if (updated != 1) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "候补状态已变化");
        }
        removeFromQueue(waitlist.getSlotId(), waitlistId);
        if (waitlist.getStatus() == STATUS_NOTIFIED) {
            notifyHead(waitlist.getSlotId());
        }
    }

    public ReservationResponse confirm(Long userId, Long waitlistId) {
        Waitlist waitlist = requireOwned(userId, waitlistId);
        LocalDateTime now = LocalDateTime.now(clock);
        if (Integer.valueOf(STATUS_CONFIRMED).equals(waitlist.getStatus())) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "候补已确认");
        }
        if (Integer.valueOf(STATUS_EXPIRED).equals(waitlist.getStatus())) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "候补已过期或取消");
        }
        if (!Integer.valueOf(STATUS_NOTIFIED).equals(waitlist.getStatus())) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "尚未收到候补通知");
        }
        if (waitlist.getNotifyExpireAt() == null || now.isAfter(waitlist.getNotifyExpireAt())) {
            expire(waitlist);
            notifyHead(waitlist.getSlotId());
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "候补通知已过期");
        }

        ReservationResponse reservation;
        try {
            reservation = reservationService.create(userId, new CreateReservationRequest(waitlist.getSlotId()));
        } catch (BusinessException exception) {
            settleFailedConfirm(waitlist, exception);
            throw exception;
        }
        markConfirmed(waitlist.getId());
        removeFromQueue(waitlist.getSlotId(), waitlistId);
        return reservation;
    }

    /**
     * Only a failure that means "this seat is no longer yours" may end a queue place. Limits,
     * bans and dependency errors are transient, and every expire() immediately promotes the next
     * head - treating those as fatal lets one Redis blip run the whole queue to exhaustion.
     */
    private void settleFailedConfirm(Waitlist waitlist, BusinessException exception) {
        switch (exception.getErrorCode()) {
            case DUPLICATE_RESERVATION -> markConfirmed(waitlist.getId());
            case NO_REMAINING -> {
                expire(waitlist);
                notifyHead(waitlist.getSlotId());
            }
            case SLOT_NOT_FOUND, SLOT_NOT_BOOKABLE, ROOM_NOT_FOUND -> expire(waitlist);
            default -> {
                // Leave the place NOTIFIED so the user can retry while the window is still open.
            }
        }
    }

    private void markConfirmed(Long waitlistId) {
        waitlistMapper.update(null, new LambdaUpdateWrapper<Waitlist>()
                .eq(Waitlist::getId, waitlistId)
                .eq(Waitlist::getStatus, STATUS_NOTIFIED)
                .set(Waitlist::getStatus, STATUS_CONFIRMED));
    }

    @EventListener
    public void onSlotReleased(SlotReleasedEvent event) {
        try {
            notifyHead(event.slotId());
        } catch (Exception exception) {
            log.error("Failed to notify waitlist head for slot {}", event.slotId(), exception);
        }
    }

    @Scheduled(fixedDelayString = "${seatflow.waitlist.expire-scan-ms:60000}")
    public void expireNotified() {
        List<Waitlist> expired = waitlistMapper.selectList(new LambdaQueryWrapper<Waitlist>()
                .eq(Waitlist::getStatus, STATUS_NOTIFIED)
                .lt(Waitlist::getNotifyExpireAt, LocalDateTime.now(clock))
                .last("LIMIT 100"));
        for (Waitlist waitlist : expired) {
            int updated = waitlistMapper.update(null, new LambdaUpdateWrapper<Waitlist>()
                    .eq(Waitlist::getId, waitlist.getId())
                    .eq(Waitlist::getStatus, STATUS_NOTIFIED)
                    .set(Waitlist::getStatus, STATUS_EXPIRED));
            removeFromQueue(waitlist.getSlotId(), waitlist.getId());
            if (updated == 1) {
                notifyHead(waitlist.getSlotId());
            }
        }
    }

    private void notifyHead(Long slotId) {
        TimeSlot slot = timeSlotMapper.selectById(slotId);
        // Promising a seat that does not exist only walks the queue one failure at a time:
        // each notified head confirms, gets NO_REMAINING, expires and notifies the next one.
        if (slot == null || slot.getRemaining() == null || slot.getRemaining() <= 0) {
            return;
        }
        // A lost compare-and-set means another release promoted this same head; the seat it was
        // meant for may still be free, so try for the next position instead of dropping the event.
        for (int attempt = 1; attempt <= PROMOTE_ATTEMPTS; attempt++) {
            Waitlist head = waitlistMapper.selectOne(new LambdaQueryWrapper<Waitlist>()
                    .eq(Waitlist::getSlotId, slotId)
                    .eq(Waitlist::getStatus, STATUS_WAITING)
                    .orderByAsc(Waitlist::getJoinedAt)
                    .last("LIMIT 1"));
            if (head == null) {
                return;
            }
            LocalDateTime now = LocalDateTime.now(clock);
            int updated = waitlistMapper.update(null, new LambdaUpdateWrapper<Waitlist>()
                    .eq(Waitlist::getId, head.getId())
                    .eq(Waitlist::getStatus, STATUS_WAITING)
                    .set(Waitlist::getStatus, STATUS_NOTIFIED)
                    .set(Waitlist::getNotifiedAt, now)
                    .set(Waitlist::getNotifyExpireAt, now.plusMinutes(NOTIFY_MINUTES)));
            if (updated == 1) {
                removeFromQueue(slotId, head.getId());
                createPromotionNotification(head.getUserId(), slot);
                log.info("Waitlist {} notified for slot {}", head.getId(), slotId);
                return;
            }
        }
    }

    private void createPromotionNotification(Long userId, TimeSlot slot) {
        Room room = roomMapper.selectById(slot.getRoomId());
        Notification notification = new Notification();
        notification.setUserId(userId);
        notification.setType(TYPE_WAITLIST_PROMOTED);
        notification.setTitle("候补席位已释出");
        notification.setContent(String.format(
                "您候补的 %s %s %s-%s 已释出余位，请在 %d 分钟内确认预约，逾期名额顺延给下一位。",
                room.getName(),
                slot.getSlotDate(),
                slot.getStartTime().format(TIME_FORMAT),
                slot.getEndTime().format(TIME_FORMAT),
                NOTIFY_MINUTES));
        notification.setIsRead(0);
        notificationMapper.insert(notification);
    }

    private void expire(Waitlist waitlist) {
        waitlistMapper.update(null, new LambdaUpdateWrapper<Waitlist>()
                .eq(Waitlist::getId, waitlist.getId())
                .eq(Waitlist::getStatus, STATUS_NOTIFIED)
                .set(Waitlist::getStatus, STATUS_EXPIRED));
        removeFromQueue(waitlist.getSlotId(), waitlist.getId());
    }

    private Waitlist requireOwned(Long userId, Long waitlistId) {
        Waitlist waitlist = waitlistMapper.selectById(waitlistId);
        if (waitlist == null || !userId.equals(waitlist.getUserId())) {
            throw new BusinessException(ErrorCode.WAITLIST_CONFLICT, "候补不存在或无权操作");
        }
        return waitlist;
    }

    public static String waitlistKey(Long slotId) {
        return "seatflow:waitlist:" + slotId;
    }

    private void addToQueue(Long slotId, Long waitlistId, LocalDateTime joinedAt) {
        try {
            redisTemplate.opsForZSet().add(waitlistKey(slotId), String.valueOf(waitlistId),
                    joinedAt.atZone(ZONE).toInstant().toEpochMilli());
        } catch (DataAccessException exception) {
            log.warn("Redis waitlist queue unavailable for slot {}: {}", slotId, exception.getMessage());
        }
    }

    private void removeFromQueue(Long slotId, Long waitlistId) {
        try {
            redisTemplate.opsForZSet().remove(waitlistKey(slotId), String.valueOf(waitlistId));
        } catch (DataAccessException exception) {
            log.warn("Failed to remove waitlist {} from Redis: {}", waitlistId, exception.getMessage());
        }
    }

    private <T> Map<Long, T> toMap(Collection<T> values, Function<T, Long> idGetter) {
        Map<Long, T> result = new HashMap<>();
        for (T value : values) {
            result.put(idGetter.apply(value), value);
        }
        return result;
    }
}
