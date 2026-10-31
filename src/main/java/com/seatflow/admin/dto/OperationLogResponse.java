package com.seatflow.admin.dto;

import com.seatflow.entity.OperationLog;

import java.time.LocalDateTime;

public record OperationLogResponse(
        Long id,
        Long operatorId,
        String operatorStudentNo,
        String action,
        String targetType,
        String targetId,
        Integer result,
        String detail,
        String errorMessage,
        LocalDateTime createdAt
) {

    public static OperationLogResponse from(OperationLog log) {
        return new OperationLogResponse(
                log.getId(),
                log.getOperatorId(),
                log.getOperatorStudentNo(),
                log.getAction(),
                log.getTargetType(),
                log.getTargetId(),
                log.getResult(),
                log.getDetail(),
                log.getErrorMessage(),
                log.getCreatedAt()
        );
    }
}
