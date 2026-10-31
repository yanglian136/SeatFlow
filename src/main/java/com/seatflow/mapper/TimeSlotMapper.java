package com.seatflow.mapper;

import com.baomidou.mybatisplus.core.mapper.BaseMapper;
import com.seatflow.entity.TimeSlot;
import org.apache.ibatis.annotations.Param;
import org.apache.ibatis.annotations.Update;

public interface TimeSlotMapper extends BaseMapper<TimeSlot> {

    @Update("UPDATE time_slot SET remaining = remaining - 1 WHERE id = #{id} AND remaining > 0")
    int decrementRemaining(@Param("id") Long id);

    @Update("UPDATE time_slot SET remaining = remaining + 1 WHERE id = #{id} AND remaining < capacity")
    int incrementRemaining(@Param("id") Long id);
}
