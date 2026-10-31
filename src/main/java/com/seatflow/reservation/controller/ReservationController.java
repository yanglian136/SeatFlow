package com.seatflow.reservation.controller;

import com.seatflow.common.api.PageResult;
import com.seatflow.common.api.Result;
import com.seatflow.common.security.UserContext;
import com.seatflow.reservation.dto.CancelReservationResponse;
import com.seatflow.reservation.dto.CheckInRequest;
import com.seatflow.reservation.dto.CheckInResponse;
import com.seatflow.reservation.dto.CreateReservationRequest;
import com.seatflow.reservation.dto.ReservationResponse;
import com.seatflow.reservation.service.ReservationService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import lombok.RequiredArgsConstructor;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@Validated
@RestController
@RequestMapping("/api/reservations")
@RequiredArgsConstructor
public class ReservationController {

    private final ReservationService reservationService;

    @PostMapping
    public Result<ReservationResponse> create(@Valid @RequestBody CreateReservationRequest request) {
        return Result.success(reservationService.create(UserContext.requireUserId(), request));
    }

    @GetMapping("/my")
    public Result<PageResult<ReservationResponse>> my(
            @RequestParam(required = false) @Min(value = 0, message = "状态不合法")
            @Max(value = 3, message = "状态不合法") Integer status,
            @RequestParam(defaultValue = "1") @Min(value = 1, message = "page 最小为 1") long page,
            @RequestParam(defaultValue = "10") @Min(value = 1, message = "size 最小为 1")
            @Max(value = 50, message = "size 最大为 50") long size) {
        return Result.success(reservationService.myReservations(UserContext.requireUserId(), status, page, size));
    }

    @GetMapping("/{id}")
    public Result<ReservationResponse> detail(@PathVariable Long id) {
        return Result.success(reservationService.getById(UserContext.requireUserId(), id));
    }

    @PostMapping("/{id}/cancel")
    public Result<CancelReservationResponse> cancel(@PathVariable Long id) {
        return Result.success(reservationService.cancel(UserContext.requireUserId(), id));
    }

    @PostMapping("/{id}/checkin")
    public Result<CheckInResponse> checkIn(@PathVariable Long id, @Valid @RequestBody CheckInRequest request) {
        return Result.success(reservationService.checkIn(UserContext.requireUserId(), id, request));
    }
}
