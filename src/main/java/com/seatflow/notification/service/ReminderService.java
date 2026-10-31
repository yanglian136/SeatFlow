package com.seatflow.notification.service;

import com.seatflow.config.ReminderProperties;
import com.seatflow.entity.Notification;
import com.seatflow.mapper.NotificationMapper;
import com.seatflow.notification.dto.ReminderCandidate;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.stereotype.Service;

import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.List;

@Slf4j
@Service
@RequiredArgsConstructor
public class ReminderService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    private static final int TYPE_START_REMINDER = 1;
    private static final DateTimeFormatter TIME_FORMAT = DateTimeFormatter.ofPattern("HH:mm");

    private final NotificationMapper notificationMapper;
    private final ReminderProperties properties;

    public int dispatchDueReminders() {
        LocalDateTime now = LocalDateTime.now(ZONE);
        LocalDateTime deadline = now.plusMinutes(properties.getBeforeMinutes());
        List<ReminderCandidate> candidates = notificationMapper.selectDueReminders(
                now, deadline, properties.getBatchSize());
        int created = 0;
        for (ReminderCandidate candidate : candidates) {
            try {
                created += notificationMapper.insert(toNotification(candidate));
            } catch (DuplicateKeyException exception) {
                log.debug("Reminder already exists for reservation {}", candidate.getReservationId());
            } catch (DataAccessException exception) {
                log.error("Failed to create reminder for reservation {}", candidate.getReservationId(), exception);
            }
        }
        if (created > 0) {
            log.info("Created {} reservation reminder notification(s)", created);
        }
        return created;
    }

    private Notification toNotification(ReminderCandidate candidate) {
        Notification notification = new Notification();
        notification.setUserId(candidate.getUserId());
        notification.setReservationId(candidate.getReservationId());
        notification.setType(TYPE_START_REMINDER);
        notification.setTitle("预约开始提醒");
        notification.setContent(String.format(
                "您预约的 %s %s %s-%s 将在 %d 分钟后开始，请及时签到。",
                candidate.getRoomName(),
                candidate.getSlotDate(),
                candidate.getStartTime().format(TIME_FORMAT),
                candidate.getEndTime().format(TIME_FORMAT),
                properties.getBeforeMinutes()));
        notification.setIsRead(0);
        return notification;
    }
}
