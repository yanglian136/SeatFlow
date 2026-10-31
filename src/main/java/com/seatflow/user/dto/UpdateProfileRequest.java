package com.seatflow.user.dto;

import jakarta.validation.constraints.Size;

public record UpdateProfileRequest(
        @Size(max = 50, message = "昵称不能超过 50 个字符")
        String nickname,

        @Size(max = 20, message = "联系方式不能超过 20 个字符")
        String phone
) {
}
