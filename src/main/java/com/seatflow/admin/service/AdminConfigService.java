package com.seatflow.admin.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.seatflow.admin.dto.RuleConfigRequest;
import com.seatflow.admin.dto.RuleConfigResponse;
import com.seatflow.config.ReservationProperties;
import com.seatflow.entity.SysConfig;
import com.seatflow.mapper.SysConfigMapper;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Slf4j
@Service
@RequiredArgsConstructor
public class AdminConfigService {

    public static final String DAILY_LIMIT = "reservation.daily-limit";
    public static final String PENDING_LIMIT = "reservation.pending-limit";
    public static final String AHEAD_DAYS = "reservation.ahead-days";
    public static final String CHECKIN_BEFORE = "reservation.checkin-before-minutes";
    public static final String CHECKIN_AFTER = "reservation.checkin-after-minutes";
    public static final String FREE_CANCEL_BEFORE = "reservation.free-cancel-before-minutes";
    public static final String VIOLATION_THRESHOLD = "violation.threshold";
    public static final String BAN_DAYS = "violation.ban-days";

    private final SysConfigMapper sysConfigMapper;
    private final ReservationProperties properties;
    private final TransactionTemplate transactionTemplate;

    public RuleConfigResponse current() {
        return new RuleConfigResponse(
                properties.getDailyLimit(),
                properties.getPendingLimit(),
                properties.getAheadDays(),
                properties.getCheckinBeforeMinutes(),
                properties.getCheckinAfterMinutes(),
                properties.getFreeCancelBeforeMinutes(),
                properties.getViolationThreshold(),
                properties.getBanDays()
        );
    }

    public RuleConfigResponse update(RuleConfigRequest request) {
        List<ConfigChange> changes = changes(request);
        if (changes.isEmpty()) {
            return current();
        }
        transactionTemplate.executeWithoutResult(status -> changes.forEach(this::upsert));
        apply(request);
        return current();
    }

    public void ensureDefaults() {
        for (Map.Entry<String, ConfigEntry> entry : defaultEntries().entrySet()) {
            if (sysConfigMapper.selectById(entry.getKey()) == null) {
                upsert(entry.getKey(), entry.getValue());
            }
        }
    }

    public void loadFromDatabase() {
        List<SysConfig> rows = sysConfigMapper.selectList(new LambdaQueryWrapper<>());
        Map<String, String> values = new LinkedHashMap<>();
        for (SysConfig row : rows) {
            values.put(row.getConfigKey(), row.getConfigValue());
        }
        applyIfPresent(values, DAILY_LIMIT, properties::setDailyLimit);
        applyIfPresent(values, PENDING_LIMIT, properties::setPendingLimit);
        applyIfPresent(values, AHEAD_DAYS, properties::setAheadDays);
        applyIfPresent(values, CHECKIN_BEFORE, properties::setCheckinBeforeMinutes);
        applyIfPresent(values, CHECKIN_AFTER, properties::setCheckinAfterMinutes);
        applyIfPresent(values, FREE_CANCEL_BEFORE, properties::setFreeCancelBeforeMinutes);
        applyIfPresent(values, VIOLATION_THRESHOLD, properties::setViolationThreshold);
        applyIfPresent(values, BAN_DAYS, properties::setBanDays);
    }

    private List<ConfigChange> changes(RuleConfigRequest request) {
        List<ConfigChange> changes = new ArrayList<>();
        addIfPresent(changes, DAILY_LIMIT, request.dailyLimit(), "每日预约上限");
        addIfPresent(changes, PENDING_LIMIT, request.pendingLimit(), "同时待签到上限");
        addIfPresent(changes, AHEAD_DAYS, request.aheadDays(), "可预约未来天数");
        addIfPresent(changes, CHECKIN_BEFORE, request.checkinBeforeMinutes(), "签到提前分钟数");
        addIfPresent(changes, CHECKIN_AFTER, request.checkinAfterMinutes(), "签到延后分钟数");
        addIfPresent(changes, FREE_CANCEL_BEFORE, request.freeCancelBeforeMinutes(), "免费取消提前分钟数");
        addIfPresent(changes, VIOLATION_THRESHOLD, request.violationThreshold(), "违约阈值");
        addIfPresent(changes, BAN_DAYS, request.banDays(), "封禁天数");
        return changes;
    }

    private void addIfPresent(List<ConfigChange> changes, String key, Integer value, String description) {
        if (value != null) {
            changes.add(new ConfigChange(key, String.valueOf(value), description));
        }
    }

    private void upsert(ConfigChange change) {
        upsert(change.key(), new ConfigEntry(change.value(), change.description()));
    }

    private void upsert(String key, ConfigEntry entry) {
        SysConfig existing = sysConfigMapper.selectById(key);
        if (existing == null) {
            SysConfig config = new SysConfig();
            config.setConfigKey(key);
            config.setConfigValue(entry.value());
            config.setDescription(entry.description());
            sysConfigMapper.insert(config);
        } else {
            existing.setConfigValue(entry.value());
            existing.setDescription(entry.description());
            sysConfigMapper.updateById(existing);
        }
    }

    private void apply(RuleConfigRequest request) {
        if (request.dailyLimit() != null) properties.setDailyLimit(request.dailyLimit());
        if (request.pendingLimit() != null) properties.setPendingLimit(request.pendingLimit());
        if (request.aheadDays() != null) properties.setAheadDays(request.aheadDays());
        if (request.checkinBeforeMinutes() != null) properties.setCheckinBeforeMinutes(request.checkinBeforeMinutes());
        if (request.checkinAfterMinutes() != null) properties.setCheckinAfterMinutes(request.checkinAfterMinutes());
        if (request.freeCancelBeforeMinutes() != null) {
            properties.setFreeCancelBeforeMinutes(request.freeCancelBeforeMinutes());
        }
        if (request.violationThreshold() != null) properties.setViolationThreshold(request.violationThreshold());
        if (request.banDays() != null) properties.setBanDays(request.banDays());
    }

    private void applyIfPresent(Map<String, String> values, String key,
                                java.util.function.IntConsumer setter) {
        String value = values.get(key);
        if (value == null) {
            return;
        }
        try {
            setter.accept(Integer.parseInt(value));
        } catch (NumberFormatException exception) {
            log.warn("Ignore invalid integer config {}={}", key, value);
        }
    }

    private Map<String, ConfigEntry> defaultEntries() {
        Map<String, ConfigEntry> entries = new LinkedHashMap<>();
        entries.put(DAILY_LIMIT, new ConfigEntry(String.valueOf(properties.getDailyLimit()), "每日预约上限"));
        entries.put(PENDING_LIMIT, new ConfigEntry(String.valueOf(properties.getPendingLimit()), "同时待签到上限"));
        entries.put(AHEAD_DAYS, new ConfigEntry(String.valueOf(properties.getAheadDays()), "可预约未来天数"));
        entries.put(CHECKIN_BEFORE, new ConfigEntry(String.valueOf(properties.getCheckinBeforeMinutes()), "签到提前分钟数"));
        entries.put(CHECKIN_AFTER, new ConfigEntry(String.valueOf(properties.getCheckinAfterMinutes()), "签到延后分钟数"));
        entries.put(FREE_CANCEL_BEFORE, new ConfigEntry(String.valueOf(properties.getFreeCancelBeforeMinutes()), "免费取消提前分钟数"));
        entries.put(VIOLATION_THRESHOLD, new ConfigEntry(String.valueOf(properties.getViolationThreshold()), "违约阈值"));
        entries.put(BAN_DAYS, new ConfigEntry(String.valueOf(properties.getBanDays()), "封禁天数"));
        return entries;
    }

    private record ConfigChange(String key, String value, String description) {
    }

    private record ConfigEntry(String value, String description) {
    }
}
