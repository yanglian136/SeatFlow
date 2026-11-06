package com.seatflow.notification.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.extension.plugins.pagination.Page;
import com.seatflow.common.api.PageResult;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.entity.Notification;
import com.seatflow.mapper.NotificationMapper;
import com.seatflow.notification.dto.NotificationResponse;
import lombok.RequiredArgsConstructor;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.List;

@Service
@RequiredArgsConstructor
public class NotificationService {

    private final NotificationMapper notificationMapper;

    @Transactional(readOnly = true)
    public PageResult<NotificationResponse> list(Long userId, boolean unreadOnly, long page, long size) {
        Page<Notification> pageRequest = new Page<>(page, size);
        Page<Notification> result = notificationMapper.selectPage(pageRequest,
                new LambdaQueryWrapper<Notification>()
                        .eq(Notification::getUserId, userId)
                        .eq(unreadOnly, Notification::getIsRead, 0)
                        .orderByDesc(Notification::getCreatedAt)
                        .orderByDesc(Notification::getId));
        List<NotificationResponse> records = result.getRecords().stream()
                .map(NotificationResponse::from)
                .toList();
        return PageResult.of(records, result.getTotal(), result.getCurrent(), result.getSize());
    }

    /**
     * The badge number. Same predicate as {@code list(userId, unreadOnly = true, ...)}, which
     * NotificationFlowIT asserts against that page's total rather than trusting the comment: the
     * badge used to ask for a whole page with size=1 just to read {@code total}, so every poll paid a
     * row fetch and the ordering for a number nobody sorts.
     */
    @Transactional(readOnly = true)
    public long unreadCount(Long userId) {
        return notificationMapper.countUnread(userId);
    }

    @Transactional
    public NotificationResponse markRead(Long userId, Long notificationId) {
        Notification notification = requireOwned(userId, notificationId);
        if (!Integer.valueOf(1).equals(notification.getIsRead())) {
            notificationMapper.markRead(notificationId, userId);
            notification = notificationMapper.selectById(notificationId);
        }
        return NotificationResponse.from(notification);
    }

    @Transactional
    public int markAllRead(Long userId) {
        return notificationMapper.markAllRead(userId);
    }

    private Notification requireOwned(Long userId, Long notificationId) {
        Notification notification = notificationMapper.selectById(notificationId);
        if (notification == null || !userId.equals(notification.getUserId())) {
            throw new BusinessException(ErrorCode.NOT_FOUND, "通知不存在");
        }
        return notification;
    }
}
