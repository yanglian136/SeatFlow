package com.seatflow.room.dto;

import com.seatflow.entity.Room;

import java.time.LocalTime;

public record RoomResponse(
        Long id,
        String name,
        String location,
        LocalTime openTime,
        LocalTime closeTime,
        Integer status
) {

    public static RoomResponse from(Room room) {
        return new RoomResponse(
                room.getId(),
                room.getName(),
                room.getLocation(),
                room.getOpenTime(),
                room.getCloseTime(),
                room.getStatus()
        );
    }
}
