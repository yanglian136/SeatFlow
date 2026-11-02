package com.seatflow.entity;

import com.baomidou.mybatisplus.annotation.FieldStrategy;
import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableField;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableName;
import com.fasterxml.jackson.annotation.JsonIgnore;
import lombok.Data;
import lombok.NoArgsConstructor;
import lombok.ToString;

import java.time.LocalDateTime;

@Data
@NoArgsConstructor
@TableName("`user`")
public class User {

    @TableId(type = IdType.AUTO)
    private Long id;

    private String studentNo;

    @JsonIgnore
    @ToString.Exclude
    private String password;

    private String nickname;

    private String phone;

    private Integer role;

    private Integer violationCount;

    private LocalDateTime banUntil;

    private Integer passwordChangeRequired;

    private Integer tokenVersion;

    @TableField(value = "created_at", insertStrategy = FieldStrategy.NEVER, updateStrategy = FieldStrategy.NEVER)
    private LocalDateTime createdAt;

    @TableField(value = "updated_at", insertStrategy = FieldStrategy.NEVER, updateStrategy = FieldStrategy.NEVER)
    private LocalDateTime updatedAt;
}
