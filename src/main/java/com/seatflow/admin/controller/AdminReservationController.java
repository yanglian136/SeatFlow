package com.seatflow.admin.controller;

import com.seatflow.admin.dto.AdminReservationResponse;
import com.seatflow.admin.service.AdminReservationService;
import com.seatflow.common.api.PageResult;
import com.seatflow.common.api.Result;
import com.seatflow.common.security.UserContext;
import com.seatflow.reservation.dto.CheckInResponse;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import lombok.RequiredArgsConstructor;
import org.springframework.format.annotation.DateTimeFormat;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.time.LocalDate;

@Validated
@RestController
@RequestMapping("/api/admin/reservations")
@RequiredArgsConstructor
public class AdminReservationController {

    private final AdminReservationService adminReservationService;

    @GetMapping
    public Result<PageResult<AdminReservationResponse>> list(
            @RequestParam(required = false) Long roomId,
            @RequestParam(required = false) @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate date,
            @RequestParam(required = false) @Min(value = 0, message = "状态不合法")
            @Max(value = 3, message = "状态不合法") Integer status,
            @RequestParam(required = false) String studentNo,
            @RequestParam(defaultValue = "1") @Min(value = 1, message = "page 最小为 1") long page,
            @RequestParam(defaultValue = "10") @Min(value = 1, message = "size 最小为 1")
            @Max(value = 50, message = "size 最大为 50") long size) {
        return Result.success(adminReservationService.query(roomId, date, status, studentNo, page, size));
    }

    @PostMapping("/{id}/checkin")
    public Result<CheckInResponse> checkIn(@PathVariable Long id) {
        return Result.success(adminReservationService.manualCheckIn(UserContext.requireUserId(), id));
    }
}
