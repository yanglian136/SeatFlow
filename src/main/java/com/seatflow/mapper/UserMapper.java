package com.seatflow.mapper;

import com.baomidou.mybatisplus.core.mapper.BaseMapper;
import com.seatflow.entity.User;
import org.apache.ibatis.annotations.Param;
import org.apache.ibatis.annotations.Select;
import org.apache.ibatis.annotations.Update;

public interface UserMapper extends BaseMapper<User> {

    @Select("SELECT * FROM `user` WHERE id = #{id} FOR UPDATE")
    User selectForUpdate(@Param("id") Long id);

    @Update("""
            UPDATE `user`
            SET ban_until = NULL, violation_count = 0, updated_at = NOW()
            WHERE id = #{id}
            """)
    int clearBanAndViolation(@Param("id") Long id);

    @Select("SELECT token_version FROM `user` WHERE id = #{id}")
    Integer selectTokenVersion(@Param("id") Long id);

    @Update("""
            UPDATE `user`
            SET token_version = token_version + 1, updated_at = NOW()
            WHERE id = #{id}
            """)
    int bumpTokenVersion(@Param("id") Long id);
}
