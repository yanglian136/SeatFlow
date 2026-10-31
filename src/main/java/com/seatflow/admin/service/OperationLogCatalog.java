package com.seatflow.admin.service;

public final class OperationLogCatalog {

    public static final String ACTION_RESERVATION_CHECKIN = "RESERVATION_CHECKIN";
    public static final String ACTION_USER_UNBAN = "USER_UNBAN";
    public static final String ACTION_USER_RESET_PASSWORD = "USER_RESET_PASSWORD";
    public static final String ACTION_ROOM_CREATE = "ROOM_CREATE";
    public static final String ACTION_ROOM_UPDATE = "ROOM_UPDATE";
    public static final String ACTION_ROOM_DISABLE = "ROOM_DISABLE";
    public static final String ACTION_SLOT_BATCH_CREATE = "SLOT_BATCH_CREATE";
    public static final String ACTION_SLOT_CAPACITY_UPDATE = "SLOT_CAPACITY_UPDATE";
    public static final String ACTION_CONFIG_UPDATE = "CONFIG_UPDATE";

    public static final String TARGET_RESERVATION = "RESERVATION";
    public static final String TARGET_USER = "USER";
    public static final String TARGET_ROOM = "ROOM";
    public static final String TARGET_SLOT = "SLOT";
    public static final String TARGET_CONFIG = "CONFIG";

    private OperationLogCatalog() {
    }
}
