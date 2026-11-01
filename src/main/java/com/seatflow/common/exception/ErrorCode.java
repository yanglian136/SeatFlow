package com.seatflow.common.exception;

import org.springframework.http.HttpStatus;

public enum ErrorCode {

    SUCCESS(0, "success", HttpStatus.OK),

    INVALID_PARAM(10001, "参数校验失败", HttpStatus.BAD_REQUEST),
    UNAUTHORIZED(10002, "未登录或令牌无效", HttpStatus.UNAUTHORIZED),
    TOKEN_EXPIRED(10003, "令牌已过期", HttpStatus.UNAUTHORIZED),
    FORBIDDEN(10004, "无权限", HttpStatus.FORBIDDEN),
    RATE_LIMITED(10005, "请求过于频繁", HttpStatus.TOO_MANY_REQUESTS),
    NOT_FOUND(10006, "资源不存在", HttpStatus.NOT_FOUND),
    METHOD_NOT_ALLOWED(10007, "请求方法不支持", HttpStatus.METHOD_NOT_ALLOWED),
    UNSUPPORTED_MEDIA_TYPE(10008, "不支持的媒体类型", HttpStatus.UNSUPPORTED_MEDIA_TYPE),

    STUDENT_NO_EXISTS(20001, "学号已注册", HttpStatus.CONFLICT),
    BAD_CREDENTIALS(20002, "账号或密码错误", HttpStatus.UNAUTHORIZED),
    USER_NOT_FOUND(20003, "用户不存在", HttpStatus.NOT_FOUND),
    ADMIN_LOGIN_REQUIRED(20004, "管理员请使用管理端登录", HttpStatus.FORBIDDEN),
    CAPTCHA_INVALID(20005, "验证码错误或已过期", HttpStatus.BAD_REQUEST),
    PASSWORD_CHANGE_REQUIRED(20006, "请先修改初始密码", HttpStatus.FORBIDDEN),
    PASSWORD_MISMATCH(20007, "原密码错误", HttpStatus.BAD_REQUEST),

    ROOM_NOT_FOUND(30001, "自习室不存在或已停用", HttpStatus.NOT_FOUND),
    SLOT_NOT_FOUND(30002, "时段不存在", HttpStatus.NOT_FOUND),
    SLOT_NOT_BOOKABLE(30003, "时段不可预约", HttpStatus.CONFLICT),
    NO_REMAINING(30004, "该时段余量不足", HttpStatus.CONFLICT),
    DUPLICATE_RESERVATION(30005, "重复预约", HttpStatus.CONFLICT),
    DAILY_LIMIT_EXCEEDED(30006, "超出每日预约次数", HttpStatus.CONFLICT),
    PENDING_LIMIT_EXCEEDED(30007, "超出同时待签到数量", HttpStatus.CONFLICT),
    USER_BANNED(30008, "违约封禁中", HttpStatus.FORBIDDEN),
    RESERVATION_NOT_FOUND(30009, "预约不存在或无权操作", HttpStatus.NOT_FOUND),
    RESERVATION_STATE_INVALID(30010, "预约状态不允许该操作", HttpStatus.CONFLICT),
    CHECKIN_WINDOW_CLOSED(30011, "不在签到时间窗口", HttpStatus.CONFLICT),
    CHECKIN_CODE_INVALID(30012, "签到码错误", HttpStatus.BAD_REQUEST),
    ALREADY_CHECKED_IN(30013, "已签到", HttpStatus.CONFLICT),
    SLOT_CONFIG_INVALID(30014, "容量或时段配置非法", HttpStatus.BAD_REQUEST),
    CANCEL_TIME_EXPIRED(30015, "取消时间已过", HttpStatus.CONFLICT),
    CAPACITY_BELOW_USED(30016, "容量调整低于已占用量", HttpStatus.CONFLICT),

    WAITLIST_CONFLICT(40001, "候补状态冲突", HttpStatus.CONFLICT),

    SYSTEM_ERROR(50001, "系统内部错误", HttpStatus.INTERNAL_SERVER_ERROR),
    DEPENDENCY_UNAVAILABLE(50002, "依赖服务不可用", HttpStatus.SERVICE_UNAVAILABLE);

    private final int code;
    private final String message;
    private final HttpStatus httpStatus;

    ErrorCode(int code, String message, HttpStatus httpStatus) {
        this.code = code;
        this.message = message;
        this.httpStatus = httpStatus;
    }

    public int getCode() {
        return code;
    }

    public String getMessage() {
        return message;
    }

    public HttpStatus getHttpStatus() {
        return httpStatus;
    }
}
