package com.seatflow.notification.dto;

import lombok.Data;

import java.time.LocalDate;
import java.time.LocalTime;

@Data
public class ReminderCandidate {

    private Long reservationId;

    private Long userId;

    private String roomName;

    private LocalDate slotDate;

    private LocalTime startTime;

    private LocalTime endTime;
}
