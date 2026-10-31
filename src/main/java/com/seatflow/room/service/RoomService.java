package com.seatflow.room.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.entity.Room;
import com.seatflow.mapper.RoomMapper;
import com.seatflow.room.dto.RoomCreateRequest;
import com.seatflow.room.dto.RoomResponse;
import com.seatflow.room.dto.RoomUpdateRequest;
import lombok.RequiredArgsConstructor;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;

import java.time.LocalTime;
import java.util.List;

@Service
@RequiredArgsConstructor
public class RoomService {

    private final RoomMapper roomMapper;
    private final SlotRemainCache slotRemainCache;

    @Transactional(readOnly = true)
    public List<RoomResponse> list(boolean admin, String location) {
        LambdaQueryWrapper<Room> query = new LambdaQueryWrapper<>();
        if (!admin) {
            query.eq(Room::getStatus, 1);
        }
        if (StringUtils.hasText(location)) {
            query.like(Room::getLocation, location.trim());
        }
        query.orderByAsc(Room::getId);
        return roomMapper.selectList(query).stream().map(RoomResponse::from).toList();
    }

    @Transactional(readOnly = true)
    public RoomResponse get(Long roomId, boolean admin) {
        Room room = requireRoom(roomId);
        if (!admin && !Integer.valueOf(1).equals(room.getStatus())) {
            throw new BusinessException(ErrorCode.ROOM_NOT_FOUND);
        }
        return RoomResponse.from(room);
    }

    @Transactional
    public RoomResponse create(RoomCreateRequest request) {
        validateRoomFields(request.name(), request.location(), request.openTime(), request.closeTime());
        Room room = new Room();
        room.setName(request.name().trim());
        room.setLocation(request.location().trim());
        room.setOpenTime(request.openTime());
        room.setCloseTime(request.closeTime());
        room.setStatus(1);
        roomMapper.insert(room);
        return RoomResponse.from(room);
    }

    @Transactional
    public RoomResponse update(Long roomId, RoomUpdateRequest request) {
        Room room = requireRoom(roomId);
        validateRoomFields(request.name(), request.location(), request.openTime(), request.closeTime());
        if (request.status() != null && request.status() != 0 && request.status() != 1) {
            throw new BusinessException(ErrorCode.INVALID_PARAM, "状态只能为 0 或 1");
        }
        room.setName(request.name().trim());
        room.setLocation(request.location().trim());
        room.setOpenTime(request.openTime());
        room.setCloseTime(request.closeTime());
        if (request.status() != null) {
            room.setStatus(request.status());
        }
        roomMapper.updateById(room);
        if (Integer.valueOf(0).equals(room.getStatus())) {
            slotRemainCache.evictRoom(roomId);
        }
        return RoomResponse.from(room);
    }

    @Transactional
    public void disable(Long roomId) {
        Room room = requireRoom(roomId);
        if (Integer.valueOf(0).equals(room.getStatus())) {
            return;
        }
        Room update = new Room();
        update.setId(roomId);
        update.setStatus(0);
        roomMapper.updateById(update);
        slotRemainCache.evictRoom(roomId);
    }

    private Room requireRoom(Long roomId) {
        Room room = roomMapper.selectById(roomId);
        if (room == null) {
            throw new BusinessException(ErrorCode.ROOM_NOT_FOUND);
        }
        return room;
    }

    private void validateRoomFields(String name, String location, LocalTime openTime, LocalTime closeTime) {
        if (!StringUtils.hasText(name) || !StringUtils.hasText(location)) {
            throw new BusinessException(ErrorCode.INVALID_PARAM, "自习室名称和位置不能为空");
        }
        if (openTime == null || closeTime == null || !openTime.isBefore(closeTime)) {
            throw new BusinessException(ErrorCode.INVALID_PARAM, "开放时间必须早于关闭时间");
        }
    }
}
