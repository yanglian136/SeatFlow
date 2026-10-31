package com.seatflow.mapper;

import com.baomidou.mybatisplus.core.mapper.BaseMapper;
import com.seatflow.entity.Violation;
import org.apache.ibatis.annotations.Insert;
import org.apache.ibatis.annotations.Param;

public interface ViolationMapper extends BaseMapper<Violation> {

    @Insert("""
            INSERT IGNORE INTO violation (user_id, reservation_id, type, created_at)
            VALUES (#{userId}, #{reservationId}, #{type}, NOW())
            """)
    int insertIgnore(@Param("userId") Long userId,
                     @Param("reservationId") Long reservationId,
                     @Param("type") Integer type);
}
