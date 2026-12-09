package com.seatflow.mapper;

import com.baomidou.mybatisplus.core.mapper.BaseMapper;
import com.seatflow.entity.Reservation;
import org.apache.ibatis.annotations.Param;
import org.apache.ibatis.annotations.Select;
import org.apache.ibatis.annotations.Update;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.util.List;

public interface ReservationMapper extends BaseMapper<Reservation> {

    /**
     * Daily quota counts every reservation ever created for that slot date, cancelled ones included -
     * deliberate, see 需求分析文档 §5.3 R2 ("创建成功即计数，之后取消、超时、违约均不返还次数") and FR-13.
     * Do NOT add a status filter here: that would silently change the product rule.
     */
    @Select("""
            SELECT COUNT(*)
            FROM reservation r
            JOIN time_slot s ON r.slot_id = s.id
            WHERE r.user_id = #{userId} AND s.slot_date = #{slotDate}
            """)
    long countDailyBySlotDate(@Param("userId") Long userId, @Param("slotDate") LocalDate slotDate);

    @Select("SELECT COUNT(*) FROM reservation WHERE user_id = #{userId} AND status = 0")
    long countPending(@Param("userId") Long userId);

    @Select("""
            SELECT COUNT(*)
            FROM reservation
            WHERE user_id = #{userId} AND slot_id = #{slotId} AND status IN (0, 1)
            """)
    long countActiveForSlot(@Param("userId") Long userId, @Param("slotId") Long slotId);

    @Update("""
            UPDATE reservation
            SET status = 2, cancelled_at = NOW(), updated_at = NOW()
            WHERE id = #{id} AND user_id = #{userId} AND status = 0 AND expire_at > #{now}
            """)
    int cancel(@Param("id") Long id, @Param("userId") Long userId, @Param("now") LocalDateTime now);

    @Update("""
            UPDATE reservation
            SET status = 1, updated_at = NOW()
            WHERE id = #{id} AND user_id = #{userId} AND status = 0 AND expire_at >= #{now}
            """)
    int checkIn(@Param("id") Long id, @Param("userId") Long userId, @Param("now") LocalDateTime now);

    @Update("UPDATE reservation SET status = 1, updated_at = NOW() WHERE id = #{id} AND status = 0")
    int adminCheckIn(@Param("id") Long id);

    @Update("""
            UPDATE reservation
            SET status = 3, updated_at = NOW()
            WHERE id = #{id} AND status = 0 AND expire_at < #{now}
            """)
    int timeout(@Param("id") Long id, @Param("now") LocalDateTime now);

    @Select("""
            SELECT id FROM reservation
            WHERE status = 0 AND expire_at < #{now}
            ORDER BY expire_at
            LIMIT #{limit}
            """)
    List<Long> selectExpiredIds(@Param("limit") int limit, @Param("now") LocalDateTime now);
}
