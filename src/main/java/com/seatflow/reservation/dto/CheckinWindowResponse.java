package com.seatflow.reservation.dto;

import java.time.LocalDateTime;

public record CheckinWindowResponse(LocalDateTime start, LocalDateTime end) {
}
