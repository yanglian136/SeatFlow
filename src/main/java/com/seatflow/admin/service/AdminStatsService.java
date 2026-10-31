package com.seatflow.admin.service;

import com.seatflow.admin.dto.AdminStatsResponse;
import lombok.RequiredArgsConstructor;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.LocalDate;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

@Service
@RequiredArgsConstructor
public class AdminStatsService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private final JdbcTemplate jdbcTemplate;

    @Transactional(readOnly = true)
    public AdminStatsResponse stats(LocalDate date, Long roomId) {
        LocalDate targetDate = date == null ? LocalDate.now(ZONE) : date;
        List<Object> args = new ArrayList<>();
        args.add(targetDate);
        StringBuilder where = new StringBuilder(" WHERE s.slot_date = ?");
        if (roomId != null) {
            where.append(" AND s.room_id = ?");
            args.add(roomId);
        }

        Map<String, Object> row = jdbcTemplate.queryForMap("""
                SELECT COUNT(*) AS total,
                       COALESCE(SUM(r.status = 0), 0) AS pending,
                       COALESCE(SUM(r.status = 1), 0) AS checked_in,
                       COALESCE(SUM(r.status = 2), 0) AS cancelled,
                       COALESCE(SUM(r.status = 3), 0) AS timeout_count
                FROM reservation r
                JOIN time_slot s ON r.slot_id = s.id
                """ + where, args.toArray());

        Long capacity = jdbcTemplate.queryForObject(
                "SELECT COALESCE(SUM(s.capacity), 0) FROM time_slot s" + where,
                Long.class, args.toArray());
        Long violations = jdbcTemplate.queryForObject("""
                SELECT COUNT(*)
                FROM violation v
                JOIN reservation r ON v.reservation_id = r.id
                JOIN time_slot s ON r.slot_id = s.id
                """ + where, Long.class, args.toArray());

        long total = number(row.get("total"));
        long pending = number(row.get("pending"));
        long checkedIn = number(row.get("checked_in"));
        long cancelled = number(row.get("cancelled"));
        long timeout = number(row.get("timeout_count"));
        long violationCount = violations == null ? 0 : violations;
        long totalCapacity = capacity == null ? 0 : capacity;

        long attended = checkedIn + timeout;
        double checkinRate = attended == 0 ? 0.0 : round((double) checkedIn / attended);
        double cancelRate = total == 0 ? 0.0 : round((double) cancelled / total);

        return new AdminStatsResponse(
                targetDate,
                roomId,
                total,
                pending,
                checkedIn,
                cancelled,
                timeout,
                violationCount,
                totalCapacity,
                checkinRate,
                cancelRate
        );
    }

    private long number(Object value) {
        return value == null ? 0 : ((Number) value).longValue();
    }

    private double round(double value) {
        return Math.round(value * 10000.0) / 10000.0;
    }
}
