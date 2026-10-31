package com.seatflow.auth.dto;

import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;

public record RegisterRequest(
        @NotBlank(message = "学号不能为空")
        @Size(min = 4, max = 32, message = "学号长度需为 4-32 位")
        String studentNo,

        @NotBlank(message = "密码不能为空")
        @Size(min = 8, max = 64, message = "密码长度需为 8-64 位")
        String password,

        @Size(max = 50, message = "昵称不能超过 50 个字符")
        String nickname
) {
}
