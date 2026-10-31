package com.seatflow.notification.dto;

import com.seatflow.entity.Notification;

import java.time.LocalDateTime;

public record NotificationResponse(
        Long id,
        Integer type,
        String title,
        String content,
        Long reservationId,
        boolean read,
        LocalDateTime readAt,
        LocalDateTime createdAt
) {

    public static NotificationResponse from(Notification notification) {
        return new NotificationResponse(
                notification.getId(),
                notification.getType(),
                notification.getTitle(),
                notification.getContent(),
                notification.getReservationId(),
                Integer.valueOf(1).equals(notification.getIsRead()),
                notification.getReadAt(),
                notification.getCreatedAt()
        );
    }
}
