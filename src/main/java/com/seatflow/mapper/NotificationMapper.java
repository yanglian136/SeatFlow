package com.seatflow.mapper;

import com.baomidou.mybatisplus.core.mapper.BaseMapper;
import com.seatflow.entity.Notification;
import com.seatflow.notification.dto.ReminderCandidate;
import org.apache.ibatis.annotations.Param;
import org.apache.ibatis.annotations.Select;
import org.apache.ibatis.annotations.Update;

import java.time.LocalDateTime;
import java.util.List;

public interface NotificationMapper extends BaseMapper<Notification> {

    @Select("""
            SELECT r.id AS reservation_id,
                   r.user_id,
                   rm.name AS room_name,
                   s.slot_date,
                   s.start_time,
                   s.end_time
            FROM reservation r
            JOIN time_slot s ON s.id = r.slot_id
            JOIN room rm ON rm.id = s.room_id
            WHERE r.status = 0
              AND TIMESTAMP(s.slot_date, s.start_time) > #{now}
              AND TIMESTAMP(s.slot_date, s.start_time) <= #{deadline}
              AND NOT EXISTS (
                  SELECT 1 FROM notification n
                  WHERE n.reservation_id = r.id AND n.type = 1
              )
            ORDER BY s.slot_date, s.start_time
            LIMIT #{limit}
            """)
    List<ReminderCandidate> selectDueReminders(@Param("now") LocalDateTime now,
                                               @Param("deadline") LocalDateTime deadline,
                                               @Param("limit") int limit);

    @Select("SELECT COUNT(*) FROM notification WHERE user_id = #{userId} AND is_read = 0")
    long countUnread(@Param("userId") Long userId);

    @Update("""
            UPDATE notification
            SET is_read = 1, read_at = NOW()
            WHERE id = #{id} AND user_id = #{userId} AND is_read = 0
            """)
    int markRead(@Param("id") Long id, @Param("userId") Long userId);

    @Update("""
            UPDATE notification
            SET is_read = 1, read_at = NOW()
            WHERE user_id = #{userId} AND is_read = 0
            """)
    int markAllRead(@Param("userId") Long userId);
}
