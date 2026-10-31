package com.seatflow.common.api;

import com.seatflow.common.exception.ErrorCode;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class ResultTest {

    @Test
    void successUsesZeroCodeAndPayload() {
        Result<String> result = Result.success("ok");

        assertThat(result.code()).isZero();
        assertThat(result.message()).isEqualTo("success");
        assertThat(result.data()).isEqualTo("ok");
    }

    @Test
    void successWithoutDataKeepsNullData() {
        Result<Void> result = Result.success();

        assertThat(result.code()).isZero();
        assertThat(result.data()).isNull();
    }

    @Test
    void failureUsesErrorCodeAndHttpStatus() {
        Result<Void> result = Result.failure(ErrorCode.NO_REMAINING);

        assertThat(result.code()).isEqualTo(30004);
        assertThat(result.message()).isEqualTo("该时段余量不足");
        assertThat(result.data()).isNull();
        assertThat(ErrorCode.NO_REMAINING.getHttpStatus().value()).isEqualTo(409);
    }

    @Test
    void failureAllowsCustomMessage() {
        Result<Void> result = Result.failure(ErrorCode.INVALID_PARAM, "slotId 不能为空");

        assertThat(result.code()).isEqualTo(10001);
        assertThat(result.message()).isEqualTo("slotId 不能为空");
    }
}
