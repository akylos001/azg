//! Power actions via systemd-logind D-Bus (org.freedesktop.login1.Manager).
//! AZG runs unprivileged; logind + polkit decide whether the action is allowed.
const std = @import("std");

const c = struct {
    const DBusConnection = opaque {};
    const DBusMessage = opaque {};
    const DBusError = extern struct {
        name: ?[*:0]const u8 = null,
        message: ?[*:0]const u8 = null,
        dummy: c_uint = 0,
        padding: ?*anyopaque = null,
    };
    const dbus_bool_t = c_uint;
    const DBUS_BUS_SYSTEM: c_int = 1;
    const DBUS_TYPE_BOOLEAN: c_int = 'b';
    const DBUS_TYPE_STRING: c_int = 's';
    const DBUS_TYPE_INVALID: c_int = 0;
    extern "c" fn dbus_error_init(e: *DBusError) void;
    extern "c" fn dbus_error_free(e: *DBusError) void;
    extern "c" fn dbus_error_is_set(e: *const DBusError) dbus_bool_t;
    extern "c" fn dbus_bus_get_private(t: c_int, e: *DBusError) ?*DBusConnection;
    extern "c" fn dbus_connection_set_exit_on_disconnect(conn: *DBusConnection, v: dbus_bool_t) void;
    extern "c" fn dbus_connection_close(conn: *DBusConnection) void;
    extern "c" fn dbus_connection_unref(conn: *DBusConnection) void;
    extern "c" fn dbus_message_new_method_call(dest: ?[*:0]const u8, path: [*:0]const u8, iface: ?[*:0]const u8, method: [*:0]const u8) ?*DBusMessage;
    extern "c" fn dbus_message_unref(m: *DBusMessage) void;
    extern "c" fn dbus_message_append_args(m: *DBusMessage, first: c_int, ...) dbus_bool_t;
    extern "c" fn dbus_message_get_args(m: *DBusMessage, e: ?*DBusError, first: c_int, ...) dbus_bool_t;
    extern "c" fn dbus_connection_send_with_reply_and_block(conn: *DBusConnection, m: *DBusMessage, timeout: c_int, e: *DBusError) ?*DBusMessage;
};

pub const Action = enum {
    poweroff,
    reboot,
    suspend_action,

    pub fn method(self: Action) [:0]const u8 {
        return switch (self) {
            .poweroff => "PowerOff",
            .reboot => "Reboot",
            .suspend_action => "Suspend",
        };
    }

    pub fn canMethod(self: Action) [:0]const u8 {
        return switch (self) {
            .poweroff => "CanPowerOff",
            .reboot => "CanReboot",
            .suspend_action => "CanSuspend",
        };
    }

    pub fn label(self: Action) []const u8 {
        return switch (self) {
            .poweroff => "Power off",
            .reboot => "Reboot",
            .suspend_action => "Suspend",
        };
    }
};

pub const PowerError = error{ BusUnavailable, CallFailed, Denied, OutOfMemory };

fn openBus() PowerError!*c.DBusConnection {
    var err: c.DBusError = undefined;
    c.dbus_error_init(&err);
    defer c.dbus_error_free(&err);
    const conn = c.dbus_bus_get_private(c.DBUS_BUS_SYSTEM, &err) orelse return error.BusUnavailable;
    c.dbus_connection_set_exit_on_disconnect(conn, 0);
    return conn;
}

fn closeBus(conn: *c.DBusConnection) void {
    c.dbus_connection_close(conn);
    c.dbus_connection_unref(conn);
}

fn call(conn: *c.DBusConnection, method: [:0]const u8, interactive: ?bool) PowerError!?*c.DBusMessage {
    const msg = c.dbus_message_new_method_call(
        "org.freedesktop.login1",
        "/org/freedesktop/login1",
        "org.freedesktop.login1.Manager",
        method.ptr,
    ) orelse return error.OutOfMemory;
    defer c.dbus_message_unref(msg);
    if (interactive) |i| {
        var b: c.dbus_bool_t = if (i) 1 else 0;
        if (c.dbus_message_append_args(msg, @as(c_int, c.DBUS_TYPE_BOOLEAN), &b, @as(c_int, c.DBUS_TYPE_INVALID)) == 0)
            return error.OutOfMemory;
    }
    var err: c.DBusError = undefined;
    c.dbus_error_init(&err);
    defer c.dbus_error_free(&err);
    const reply = c.dbus_connection_send_with_reply_and_block(conn, msg, 10000, &err);
    if (reply == null) {
        if (c.dbus_error_is_set(&err) != 0) {
            const name: []const u8 = if (err.name) |n| std.mem.span(n) else "";
            if (std.mem.indexOf(u8, name, "AccessDenied") != null or
                std.mem.indexOf(u8, name, "InteractiveAuthorizationRequired") != null or
                std.mem.indexOf(u8, name, "AuthFailed") != null) return error.Denied;
            if (std.mem.indexOf(u8, name, "ServiceUnknown") != null or
                std.mem.indexOf(u8, name, "NoReply") != null) return error.BusUnavailable;
        }
        return error.CallFailed;
    }
    return reply;
}

/// Returns true if logind reports the action as "yes" or "challenge".
pub fn can(action: Action) PowerError!bool {
    const conn = try openBus();
    defer closeBus(conn);
    const reply = (try call(conn, action.canMethod(), null)) orelse return error.CallFailed;
    defer c.dbus_message_unref(reply);
    var s: [*c]const u8 = null;
    if (c.dbus_message_get_args(reply, null, @as(c_int, c.DBUS_TYPE_STRING), &s, @as(c_int, c.DBUS_TYPE_INVALID)) == 0)
        return error.CallFailed;
    const v: []const u8 = if (s) |ss| std.mem.span(ss) else "";
    return std.mem.eql(u8, v, "yes") or std.mem.eql(u8, v, "challenge");
}

pub fn perform(action: Action) PowerError!void {
    const conn = try openBus();
    defer closeBus(conn);
    // interactive=true lets polkit prompt if a polkit agent exists; on a greeter it usually
    // resolves via the default policy for inactive/greeter sessions.
    const reply = (try call(conn, action.method(), true)) orelse return;
    c.dbus_message_unref(reply);
}

pub fn logindAvailable() bool {
    const conn = openBus() catch return false;
    closeBus(conn);
    return true;
}

test "power action names" {
    try std.testing.expectEqualStrings("Reboot", Action.reboot.method());
    try std.testing.expectEqualStrings("CanSuspend", Action.suspend_action.canMethod());
}
