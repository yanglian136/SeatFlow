package com.seatflow.waitlist.controller;

import com.seatflow.common.api.Result;
import com.seatflow.common.security.UserContext;
import com.seatflow.reservation.dto.ReservationResponse;
import com.seatflow.waitlist.dto.JoinWaitlistRequest;
import com.seatflow.waitlist.dto.WaitlistResponse;
import com.seatflow.waitlist.service.WaitlistService;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;

@RestController
@RequestMapping("/api/waitlist")
@RequiredArgsConstructor
public class WaitlistController {

    private final WaitlistService waitlistService;

    @PostMapping
    public Result<WaitlistResponse> join(@Valid @RequestBody JoinWaitlistRequest request) {
        return Result.success(waitlistService.join(UserContext.requireUserId(), request));
    }

    @GetMapping("/my")
    public Result<List<WaitlistResponse>> my() {
        return Result.success(waitlistService.my(UserContext.requireUserId()));
    }

    @DeleteMapping("/{id}")
    public Result<Void> cancel(@PathVariable Long id) {
        waitlistService.cancel(UserContext.requireUserId(), id);
        return Result.success();
    }

    @PostMapping("/{id}/confirm")
    public Result<ReservationResponse> confirm(@PathVariable Long id) {
        return Result.success(waitlistService.confirm(UserContext.requireUserId(), id));
    }
}
