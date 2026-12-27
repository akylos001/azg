//! Process and user session management for azgd (greeter & user Wayland sessions).
const std = @import("std");
const sys = @import("../sys.zig");

const Passwd = extern struct {
    pw_name: ?[*:0]u8,
    pw_passwd: ?[*:0]u8,
    pw_uid: std.posix.uid_t,
    pw_gid: std.posix.gid_t,
    pw_gecos: ?[*:0]u8,
    pw_dir: ?[*:0]u8,
    pw_shell: ?[*:0]u8,
};

extern "c" fn getpwnam(name: [*:0]const u8) ?*Passwd;
extern "c" fn fork() std.posix.pid_t;
extern "c" fn setsid() std.posix.pid_t;
extern "c" fn open(path: [*:0]const u8, oflag: c_int, ...) c_int;
extern "c" fn ioctl(fd: c_int, request: c_ulong, ...) c_int;
extern "c" fn dup2(oldfd: c_int, newfd: c_int) c_int;
extern "c" fn initgroups(user: [*:0]const u8, group: std.posix.gid_t) c_int;
extern "c" fn setgid(gid: std.posix.gid_t) c_int;
extern "c" fn setuid(uid: std.posix.uid_t) c_int;
extern "c" fn chdir(path: [*:0]const u8) c_int;
extern "c" fn clearenv() c_int;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn _exit(status: c_int) noreturn;
extern "c" fn waitpid(pid: std.posix.pid_t, status: ?*c_int, options: c_int) std.posix.pid_t;
extern "c" fn kill(pid: std.posix.pid_t, sig: c_int) c_int;

const SIG_DFL: usize = 0;
const SIGKILL: c_int = 9;
const WNOHANG: c_int = 1;
const O_RDWR: c_int = 2;
const O_NOCTTY: c_int = 0o400;
const TIOCSCTTY: c_ulong = 0x540E;

pub const UserInfo = struct {
    name: []u8,
    uid: std.posix.uid_t,
    gid: std.posix.gid_t,
    home: []u8,
    shell: []u8,

    pub fn deinit(self: *UserInfo, gpa: std.mem.Allocator) void {
        gpa.free(self.name);
        gpa.free(self.home);
        gpa.free(self.shell);
        self.* = undefined;
    }
};

pub fn lookupUser(gpa: std.mem.Allocator, username: []const u8) !UserInfo {
    const name_z = try gpa.dupeSentinel(u8, username, 0);
    defer gpa.free(name_z);
    const pw = getpwnam(name_z.ptr) orelse return error.UserNotFound;
    const home = if (pw.pw_dir) |p| std.mem.span(p) else "/";
    const shell = if (pw.pw_shell) |p| std.mem.span(p) else "/bin/sh";
    const name_copy = try gpa.dupe(u8, username);
    errdefer gpa.free(name_copy);
    const home_copy = try gpa.dupe(u8, home);
    errdefer gpa.free(home_copy);
    const shell_copy = try gpa.dupe(u8, shell);
    return .{
        .name = name_copy,
        .uid = pw.pw_uid,
        .gid = pw.pw_gid,
        .home = home_copy,
        .shell = shell_copy,
    };
}

pub const SpawnOptions = struct {
    user: *const UserInfo,
    cmd: []const []const u8,
    extra_env: []const []const u8 = &.{},
    pam_env: ?[*]?[*:0]u8 = null,
    vt: u8 = 1,
    is_greeter: bool = false,
    socket_path: ?[]const u8 = null,
};

fn setEnvStr(gpa: std.mem.Allocator, key: [*:0]const u8, val: []const u8) void {
    const vz = gpa.dupeSentinel(u8, val, 0) catch return;
    defer gpa.free(vz);
    _ = setenv(key, vz.ptr, 1);
}

fn applyKv(gpa: std.mem.Allocator, kv: []const u8) void {
    const eq = std.mem.indexOfScalar(u8, kv, '=') orelse return;
    if (eq == 0) return;
    const kz = gpa.dupeSentinel(u8, kv[0..eq], 0) catch return;
    defer gpa.free(kz);
    const vz = gpa.dupeSentinel(u8, kv[eq + 1 ..], 0) catch return;
    defer gpa.free(vz);
    _ = setenv(kz.ptr, vz.ptr, 1);
}

/// Fork and exec a greeter or user session with dropped privileges and clean Wayland env.
pub fn spawn(gpa: std.mem.Allocator, opts: SpawnOptions) !std.posix.pid_t {
    if (opts.cmd.len == 0) return error.EmptyCommand;

    // Pre-allocate null-terminated argv in parent so child does minimal work after fork.
    const argv_buf = try gpa.allocSentinel(?[*:0]const u8, opts.cmd.len, null);
    defer {
        for (argv_buf[0..opts.cmd.len]) |p| {
            if (p) |s| gpa.free(std.mem.span(s));
        }
        gpa.free(argv_buf);
    }
    for (argv_buf[0..opts.cmd.len]) |*slot| slot.* = null;
    for (opts.cmd, 0..) |arg, i| {
        const z = try gpa.dupeSentinel(u8, arg, 0);
        argv_buf[i] = z.ptr;
    }

    const user_z = try gpa.dupeSentinel(u8, opts.user.name, 0);
    defer gpa.free(user_z);
    const home_z = try gpa.dupeSentinel(u8, opts.user.home, 0);
    defer gpa.free(home_z);

    const pid = fork();
    if (pid < 0) return error.ForkFailed;
    if (pid > 0) return pid;

    // ---- Child process ----
    _ = sys.signal(sys.SIGTERM, SIG_DFL);
    _ = sys.signal(sys.SIGINT, SIG_DFL);
    _ = sys.signal(sys.SIGPIPE, SIG_DFL);

    _ = setsid();

    // Acquire controlling TTY if available.
    var tty_buf: [32]u8 = undefined;
    if (std.fmt.bufPrintSentinel(&tty_buf, "/dev/tty{d}", .{opts.vt}, 0)) |tty_path| {
        const tty_fd = open(tty_path.ptr, O_RDWR | O_NOCTTY);
        if (tty_fd >= 0) {
            _ = ioctl(tty_fd, TIOCSCTTY, @as(c_int, 0));
            _ = dup2(tty_fd, 0);
            if (tty_fd > 2) _ = sys.close(tty_fd);
        }
    } else |_| {}

    if (initgroups(user_z.ptr, opts.user.gid) != 0) _exit(126);
    if (setgid(opts.user.gid) != 0) _exit(126);
    if (setuid(opts.user.uid) != 0) _exit(126);

    if (chdir(home_z.ptr) != 0) {
        _ = chdir("/");
    }

    // Build a clean modern Wayland environment.
    _ = clearenv();

    // First apply any PAM-provided environment (e.g. XDG_RUNTIME_DIR from pam_systemd).
    if (opts.pam_env) |list| {
        var i: usize = 0;
        while (list[i]) |entry| : (i += 1) {
            applyKv(gpa, std.mem.span(entry));
        }
    }

    setEnvStr(gpa, "HOME", opts.user.home);
    setEnvStr(gpa, "USER", opts.user.name);
    setEnvStr(gpa, "LOGNAME", opts.user.name);
    setEnvStr(gpa, "SHELL", opts.user.shell);
    _ = setenv("PATH", "/usr/local/sbin:/usr/local/bin:/usr/bin:/bin", 1);

    var rt_buf: [64]u8 = undefined;
    if (std.fmt.bufPrintSentinel(&rt_buf, "/run/user/{d}", .{opts.user.uid}, 0)) |rt| {
        _ = setenv("XDG_RUNTIME_DIR", rt.ptr, 0); // keep pam_systemd value if set
    } else |_| {}

    var vt_buf: [16]u8 = undefined;
    if (std.fmt.bufPrintSentinel(&vt_buf, "{d}", .{opts.vt}, 0)) |vts| {
        _ = setenv("XDG_VTNR", vts.ptr, 1);
    } else |_| {}

    _ = setenv("XDG_SESSION_TYPE", "wayland", 1);
    _ = setenv("XDG_SEAT", "seat0", 1);
    _ = unsetenv("DISPLAY");

    if (opts.is_greeter) {
        _ = setenv("XDG_SESSION_CLASS", "greeter", 1);
        if (opts.socket_path) |sp| setEnvStr(gpa, "AZGD_SOCK", sp);
    } else {
        _ = setenv("XDG_SESSION_CLASS", "user", 1);
        _ = setenv("XDG_CURRENT_DESKTOP", "AZRNOS", 1);
        _ = setenv("XDG_SESSION_DESKTOP", "AZRNOS", 1);
        for (opts.extra_env) |kv| applyKv(gpa, kv);
    }

    _ = execvp(argv_buf[0].?, argv_buf.ptr);
    _exit(127);
}

/// Non-blocking check: returns true if child is still running.
pub fn isAlive(pid: std.posix.pid_t) bool {
    var status: c_int = 0;
    const r = waitpid(pid, &status, WNOHANG);
    return r == 0;
}

/// Blocking wait until child exits (or stop_flag becomes true, in which case SIGTERM is sent).
pub fn waitUntilExit(pid: std.posix.pid_t, stop_flag: *const std.atomic.Value(bool)) void {
    while (true) {
        var status: c_int = 0;
        const r = waitpid(pid, &status, WNOHANG);
        if (r == pid or r < 0) return;
        if (stop_flag.load(.seq_cst)) {
            terminateAndWait(pid, 3000);
            return;
        }
        sys.sleepMs(100);
    }
}

/// Send SIGTERM, wait up to timeout_ms, then SIGKILL and reap.
pub fn terminateAndWait(pid: std.posix.pid_t, timeout_ms: u32) void {
    if (!isAlive(pid)) return;
    _ = kill(pid, sys.SIGTERM);
    const deadline = sys.nowMs() + @as(i64, timeout_ms);
    while (sys.nowMs() < deadline) {
        if (!isAlive(pid)) return;
        sys.sleepMs(50);
    }
    _ = kill(pid, SIGKILL);
    var status: c_int = 0;
    _ = waitpid(pid, &status, 0);
}
