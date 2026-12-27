//! Native Linux-PAM bindings loaded dynamically from libpam.so.0.
//! No C header dependency is required at build time; works on any Linux system with PAM.
const std = @import("std");

extern "c" fn dlopen(filename: ?[*:0]const u8, flags: c_int) ?*anyopaque;
extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;
extern "c" fn dlclose(handle: *anyopaque) c_int;
extern "c" fn malloc(size: usize) ?*anyopaque;
extern "c" fn calloc(nmemb: usize, size: usize) ?*anyopaque;
extern "c" fn free(ptr: ?*anyopaque) void;

const RTLD_NOW: c_int = 2;
const RTLD_LOCAL: c_int = 0;

pub const PamHandle = opaque {};

pub const PamMessage = extern struct {
    msg_style: c_int,
    msg: ?[*:0]const u8,
};

pub const PamResponse = extern struct {
    resp: ?[*:0]u8,
    resp_retcode: c_int,
};

pub const PamConvFn = *const fn (
    num_msg: c_int,
    msg: [*]const *const PamMessage,
    resp: *?[*]PamResponse,
    appdata_ptr: ?*anyopaque,
) callconv(.c) c_int;

pub const PamConv = extern struct {
    conv: ?PamConvFn,
    appdata_ptr: ?*anyopaque,
};

// Standard Linux-PAM return codes and constants.
pub const PAM_SUCCESS: c_int = 0;
pub const PAM_BUF_ERR: c_int = 5;
pub const PAM_AUTH_ERR: c_int = 7;
pub const PAM_CRED_INSUFFICIENT: c_int = 8;
pub const PAM_AUTHINFO_UNAVAIL: c_int = 9;
pub const PAM_USER_UNKNOWN: c_int = 10;
pub const PAM_MAXTRIES: c_int = 11;
pub const PAM_NEW_AUTHTOK_REQD: c_int = 12;
pub const PAM_ACCT_EXPIRED: c_int = 13;
pub const PAM_SESSION_ERR: c_int = 14;
pub const PAM_CRED_ERR: c_int = 17;
pub const PAM_CONV_ERR: c_int = 19;

pub const PAM_PROMPT_ECHO_OFF: c_int = 1;
pub const PAM_PROMPT_ECHO_ON: c_int = 2;
pub const PAM_ERROR_MSG: c_int = 3;
pub const PAM_TEXT_INFO: c_int = 4;

pub const PAM_ESTABLISH_CRED: c_int = 0x0002;
pub const PAM_DELETE_CRED: c_int = 0x0004;
pub const PAM_TTY: c_int = 3;

const PamStartFn = *const fn ([*:0]const u8, ?[*:0]const u8, *const PamConv, *?*PamHandle) callconv(.c) c_int;
const PamEndFn = *const fn (*PamHandle, c_int) callconv(.c) c_int;
const PamAuthFn = *const fn (*PamHandle, c_int) callconv(.c) c_int;
const PamSetItemFn = *const fn (*PamHandle, c_int, ?*const anyopaque) callconv(.c) c_int;
const PamPutEnvFn = *const fn (*PamHandle, [*:0]const u8) callconv(.c) c_int;
const PamGetEnvListFn = *const fn (*PamHandle) callconv(.c) ?[*]?[*:0]u8;
const PamStrErrorFn = *const fn (?*PamHandle, c_int) callconv(.c) ?[*:0]const u8;

pub const LibPam = struct {
    handle: *anyopaque,
    pam_start: PamStartFn,
    pam_end: PamEndFn,
    pam_authenticate: PamAuthFn,
    pam_acct_mgmt: PamAuthFn,
    pam_setcred: PamAuthFn,
    pam_open_session: PamAuthFn,
    pam_close_session: PamAuthFn,
    pam_set_item: PamSetItemFn,
    pam_putenv: PamPutEnvFn,
    pam_getenvlist: PamGetEnvListFn,
    pam_strerror: PamStrErrorFn,

    pub fn open() !LibPam {
        const h = dlopen("libpam.so.0", RTLD_NOW | RTLD_LOCAL) orelse
            dlopen("libpam.so", RTLD_NOW | RTLD_LOCAL) orelse
            return error.PamLibraryNotFound;
        errdefer _ = dlclose(h);

        return .{
            .handle = h,
            .pam_start = try loadSym(PamStartFn, h, "pam_start"),
            .pam_end = try loadSym(PamEndFn, h, "pam_end"),
            .pam_authenticate = try loadSym(PamAuthFn, h, "pam_authenticate"),
            .pam_acct_mgmt = try loadSym(PamAuthFn, h, "pam_acct_mgmt"),
            .pam_setcred = try loadSym(PamAuthFn, h, "pam_setcred"),
            .pam_open_session = try loadSym(PamAuthFn, h, "pam_open_session"),
            .pam_close_session = try loadSym(PamAuthFn, h, "pam_close_session"),
            .pam_set_item = try loadSym(PamSetItemFn, h, "pam_set_item"),
            .pam_putenv = try loadSym(PamPutEnvFn, h, "pam_putenv"),
            .pam_getenvlist = try loadSym(PamGetEnvListFn, h, "pam_getenvlist"),
            .pam_strerror = try loadSym(PamStrErrorFn, h, "pam_strerror"),
        };
    }

    pub fn close(self: *LibPam) void {
        _ = dlclose(self.handle);
        self.* = undefined;
    }

    fn loadSym(comptime T: type, h: *anyopaque, name: [*:0]const u8) !T {
        const ptr = dlsym(h, name) orelse return error.PamSymbolMissing;
        return @ptrCast(@alignCast(ptr));
    }
};

pub fn localizePamError(rc: c_int) []const u8 {
    return switch (rc) {
        PAM_AUTH_ERR, PAM_USER_UNKNOWN, PAM_CRED_INSUFFICIENT => "用户名或密码错误",
        PAM_MAXTRIES => "尝试次数过多，请稍后再试",
        PAM_ACCT_EXPIRED => "账户受限或已过期",
        PAM_NEW_AUTHTOK_REQD => "密码已过期，请先修改密码",
        PAM_SESSION_ERR => "无法建立用户会话",
        PAM_CRED_ERR => "无法设置用户凭据",
        else => "认证失败",
    };
}

const ConvState = struct {
    password: []const u8,
};

fn noopConv(
    num_msg: c_int,
    _: [*]const *const PamMessage,
    resp: *?[*]PamResponse,
    _: ?*anyopaque,
) callconv(.c) c_int {
    if (num_msg <= 0) return PAM_CONV_ERR;
    const raw = calloc(@intCast(num_msg), @sizeOf(PamResponse)) orelse return PAM_BUF_ERR;
    resp.* = @ptrCast(@alignCast(raw));
    return PAM_SUCCESS;
}

fn passwordConv(
    num_msg: c_int,
    msgs: [*]const *const PamMessage,
    resp: *?[*]PamResponse,
    appdata_ptr: ?*anyopaque,
) callconv(.c) c_int {
    if (num_msg <= 0) return PAM_CONV_ERR;
    const state: *const ConvState = @ptrCast(@alignCast(appdata_ptr orelse return PAM_CONV_ERR));
    const count: usize = @intCast(num_msg);
    const raw = calloc(count, @sizeOf(PamResponse)) orelse return PAM_BUF_ERR;
    const out: [*]PamResponse = @ptrCast(@alignCast(raw));

    for (0..count) |i| {
        const m = msgs[i];
        out[i] = .{ .resp = null, .resp_retcode = 0 };
        if (m.msg_style == PAM_PROMPT_ECHO_OFF or m.msg_style == PAM_PROMPT_ECHO_ON) {
            const dup = malloc(state.password.len + 1) orelse {
                for (0..i) |j| {
                    if (out[j].resp) |p| {
                        const s = std.mem.span(p);
                        std.crypto.secureZero(u8, s);
                        free(p);
                    }
                }
                free(raw);
                return PAM_BUF_ERR;
            };
            const dst: [*]u8 = @ptrCast(dup);
            if (state.password.len > 0) @memcpy(dst[0..state.password.len], state.password);
            dst[state.password.len] = 0;
            out[i].resp = @ptrCast(dst);
        }
    }
    resp.* = out;
    return PAM_SUCCESS;
}

pub const Session = struct {
    lib: *const LibPam,
    handle: *PamHandle,
    has_creds: bool,
    session_open: bool,

    pub fn close(self: *Session) void {
        var last_rc: c_int = PAM_SUCCESS;
        if (self.session_open) {
            last_rc = self.lib.pam_close_session(self.handle, 0);
            self.session_open = false;
        }
        if (self.has_creds) {
            _ = self.lib.pam_setcred(self.handle, PAM_DELETE_CRED);
            self.has_creds = false;
        }
        _ = self.lib.pam_end(self.handle, last_rc);
        self.* = undefined;
    }

    pub fn getEnvList(self: *const Session) ?[*]?[*:0]u8 {
        return self.lib.pam_getenvlist(self.handle);
    }

    pub fn freeEnvList(list: [*]?[*:0]u8) void {
        var i: usize = 0;
        while (list[i]) |entry| : (i += 1) {
            free(entry);
        }
        free(@ptrCast(list));
    }
};

pub const AuthResult = union(enum) {
    ok,
    err: struct {
        rc: c_int,
        message: []const u8,
    },
};

fn putEnvPairs(lib: *const LibPam, h: *PamHandle, pairs: []const [*:0]const u8) void {
    for (pairs) |kv| _ = lib.pam_putenv(h, kv);
}

/// Authenticate a user via PAM (auth + account checks) without opening a session.
/// The logind session itself is registered later by the session child process
/// (see daemon/session.zig), because pam_systemd registers the calling PID and
/// azgd is already the leader of the greeter's logind session.
/// Always securely zeroes `password_buf` before returning!
pub fn authenticateUser(
    lib: *const LibPam,
    service: [*:0]const u8,
    username: [*:0]const u8,
    password_buf: []u8,
    tty_name: [*:0]const u8,
) AuthResult {
    defer std.crypto.secureZero(u8, password_buf);

    var conv_state = ConvState{ .password = password_buf };
    const conv = PamConv{ .conv = passwordConv, .appdata_ptr = &conv_state };
    var handle: ?*PamHandle = null;
    var rc = lib.pam_start(service, username, &conv, &handle);
    if (rc != PAM_SUCCESS or handle == null) {
        return .{ .err = .{ .rc = rc, .message = localizePamError(rc) } };
    }
    const h = handle.?;

    _ = lib.pam_set_item(h, PAM_TTY, tty_name);

    rc = lib.pam_authenticate(h, 0);
    if (rc != PAM_SUCCESS) {
        _ = lib.pam_end(h, rc);
        return .{ .err = .{ .rc = rc, .message = localizePamError(rc) } };
    }

    rc = lib.pam_acct_mgmt(h, 0);
    if (rc != PAM_SUCCESS) {
        _ = lib.pam_end(h, rc);
        return .{ .err = .{ .rc = rc, .message = localizePamError(rc) } };
    }

    _ = lib.pam_end(h, PAM_SUCCESS);
    return .ok;
}

/// Open a PAM session in the calling process (must be the session child, as root,
/// not yet inside any logind session). On success the returned session owns the
/// PAM handle; its environment (XDG_SESSION_ID, XDG_RUNTIME_DIR, ...) is read
/// with getEnvList(). `establish_creds` calls pam_setcred(PAM_ESTABLISH_CRED).
pub fn openSessionHere(
    lib: *const LibPam,
    service: [*:0]const u8,
    username: [*:0]const u8,
    tty_name: [*:0]const u8,
    vt: u8,
    is_greeter: bool,
) !Session {
    const conv = PamConv{ .conv = noopConv, .appdata_ptr = null };
    var handle: ?*PamHandle = null;
    var rc = lib.pam_start(service, username, &conv, &handle);
    if (rc != PAM_SUCCESS or handle == null) return error.PamStartFailed;
    const h = handle.?;
    errdefer _ = lib.pam_end(h, rc);

    _ = lib.pam_set_item(h, PAM_TTY, tty_name);

    var vt_buf: [24]u8 = undefined;
    const vt_env = std.fmt.bufPrintSentinel(&vt_buf, "XDG_VTNR={d}", .{vt}, 0) catch "XDG_VTNR=1";
    if (is_greeter) {
        putEnvPairs(lib, h, &.{
            "XDG_SESSION_TYPE=wayland",
            "XDG_SESSION_CLASS=greeter",
            "XDG_SEAT=seat0",
            vt_env.ptr,
        });
    } else {
        putEnvPairs(lib, h, &.{
            "XDG_SESSION_TYPE=wayland",
            "XDG_SESSION_CLASS=user",
            "XDG_SEAT=seat0",
            "XDG_CURRENT_DESKTOP=AZRNOS",
            "XDG_SESSION_DESKTOP=AZRNOS",
            vt_env.ptr,
        });
    }

    var has_creds = false;
    if (!is_greeter) {
        rc = lib.pam_setcred(h, PAM_ESTABLISH_CRED);
        if (rc != PAM_SUCCESS) return error.PamSetcredFailed;
        has_creds = true;
    }

    rc = lib.pam_open_session(h, 0);
    if (rc != PAM_SUCCESS) {
        if (has_creds) _ = lib.pam_setcred(h, PAM_DELETE_CRED);
        return error.PamOpenSessionFailed;
    }

    return .{
        .lib = lib,
        .handle = h,
        .has_creds = has_creds,
        .session_open = true,
    };
}

test "pam: libpam.so.0 loads dynamically and resolves all symbols" {
    var lib = try LibPam.open();
    defer lib.close();
}

test "pam: localized Chinese error messages" {
    try std.testing.expectEqualStrings("用户名或密码错误", localizePamError(PAM_AUTH_ERR));
    try std.testing.expectEqualStrings("用户名或密码错误", localizePamError(PAM_USER_UNKNOWN));
    try std.testing.expectEqualStrings("尝试次数过多，请稍后再试", localizePamError(PAM_MAXTRIES));
    try std.testing.expectEqualStrings("账户受限或已过期", localizePamError(PAM_ACCT_EXPIRED));
    try std.testing.expectEqualStrings("密码已过期，请先修改密码", localizePamError(PAM_NEW_AUTHTOK_REQD));
    try std.testing.expectEqualStrings("无法建立用户会话", localizePamError(PAM_SESSION_ERR));
    try std.testing.expectEqualStrings("认证失败", localizePamError(99));
}

test "pam: conversation callback copies password for echo-off prompt" {
    var pw = "test-secret-123".*;
    var state = ConvState{ .password = &pw };
    const m1 = PamMessage{ .msg_style = PAM_PROMPT_ECHO_OFF, .msg = "Password:" };
    const m2 = PamMessage{ .msg_style = PAM_TEXT_INFO, .msg = "info" };
    const msgs = [_]*const PamMessage{ &m1, &m2 };
    var resp: ?[*]PamResponse = null;
    const rc = passwordConv(2, &msgs, &resp, &state);
    try std.testing.expectEqual(PAM_SUCCESS, rc);
    try std.testing.expect(resp != null);
    const out = resp.?;
    defer {
        if (out[0].resp) |p| {
            std.crypto.secureZero(u8, std.mem.span(p));
            free(p);
        }
        free(out);
    }
    try std.testing.expectEqualStrings("test-secret-123", std.mem.span(out[0].resp.?));
    try std.testing.expect(out[1].resp == null);
}
