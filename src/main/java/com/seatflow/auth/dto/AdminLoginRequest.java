package com.seatflow.auth.dto;

import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;

public record AdminLoginRequest(
        @NotBlank(message = "学号不能为空")
        String studentNo,

        @NotBlank(message = "密码不能为空")
        String password,

        @NotBlank(message = "验证码标识不能为空")
        @Size(max = 64, message = "验证码标识不合法")
        String captchaId,

        @NotBlank(message = "验证码不能为空")
        @Size(max = 16, message = "验证码不合法")
        String captchaCode
) {
}
