package com.seatflow.admin.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.extension.plugins.pagination.Page;
import com.seatflow.admin.dto.OperationLogResponse;
import com.seatflow.common.api.PageResult;
import com.seatflow.common.security.CurrentUser;
import com.seatflow.common.security.UserContext;
import com.seatflow.entity.OperationLog;
import com.seatflow.mapper.OperationLogMapper;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;

import java.util.List;
import java.util.function.Function;
import java.util.function.Supplier;

@Slf4j
@Service
@RequiredArgsConstructor
public class OperationLogService {

    private final OperationLogMapper operationLogMapper;

    public <T> T execute(String action, String targetType, String targetId, String detail,
                         Supplier<T> supplier) {
        return execute(action, targetType, detail, supplier, ignored -> targetId, targetId);
    }

    public <T> T executeCreated(String action, String targetType, Function<T, String> targetIdResolver,
                                String detail, Supplier<T> supplier) {
        return execute(action, targetType, detail, supplier, targetIdResolver, null);
    }

    @Transactional(readOnly = true)
    public PageResult<OperationLogResponse> query(String action, String targetType, String targetId,
                                                   Long operatorId, Integer result, long page, long size) {
        LambdaQueryWrapper<OperationLog> query = new LambdaQueryWrapper<OperationLog>()
                .eq(StringUtils.hasText(action), OperationLog::getAction, trim(action))
                .eq(StringUtils.hasText(targetType), OperationLog::getTargetType, trim(targetType))
                .eq(StringUtils.hasText(targetId), OperationLog::getTargetId, trim(targetId))
                .eq(operatorId != null, OperationLog::getOperatorId, operatorId)
                .eq(result != null, OperationLog::getResult, result)
                .orderByDesc(OperationLog::getCreatedAt)
                .orderByDesc(OperationLog::getId);
        Page<OperationLog> pageResult = operationLogMapper.selectPage(new Page<>(page, size), query);
        List<OperationLogResponse> records = pageResult.getRecords().stream()
                .map(OperationLogResponse::from)
                .toList();
        return PageResult.of(records, pageResult.getTotal(), pageResult.getCurrent(), pageResult.getSize());
    }

    private <T> T execute(String action, String targetType, String detail, Supplier<T> supplier,
                          Function<T, String> targetIdResolver, String failureTargetId) {
        CurrentUser operator = UserContext.get();
        try {
            T result = supplier.get();
            String resolvedTargetId = failureTargetId;
            if (targetIdResolver != null) {
                try {
                    resolvedTargetId = targetIdResolver.apply(result);
                } catch (RuntimeException exception) {
                    log.warn("Failed to resolve operation log target for action {}", action, exception);
                }
            }
            safeRecord(operator, action, targetType, resolvedTargetId, 1, detail, null);
            return result;
        } catch (RuntimeException exception) {
            safeRecord(operator, action, targetType, failureTargetId, 0, detail, exception.getMessage());
            throw exception;
        }
    }

    private void safeRecord(CurrentUser operator, String action, String targetType, String targetId,
                            int result, String detail, String errorMessage) {
        try {
            OperationLog entry = new OperationLog();
            entry.setOperatorId(operator.id());
            entry.setOperatorStudentNo(operator.studentNo());
            entry.setAction(action);
            entry.setTargetType(targetType);
            entry.setTargetId(targetId);
            entry.setResult(result);
            entry.setDetail(truncate(detail, 500));
            entry.setErrorMessage(truncate(errorMessage, 255));
            operationLogMapper.insert(entry);
        } catch (RuntimeException exception) {
            log.error("Failed to write operation log action={} targetType={} targetId={} result={}",
                    action, targetType, targetId, result, exception);
        }
    }

    private String trim(String value) {
        return value == null ? null : value.trim();
    }

    private String truncate(String value, int maxLength) {
        if (value == null || value.length() <= maxLength) {
            return value;
        }
        return value.substring(0, maxLength);
    }
}
