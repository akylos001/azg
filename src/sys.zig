//! Thin wrappers around libc primitives used across AZG.
const std = @import("std");

pub const fd_t = std.posix.fd_t;

pub extern "c" fn socket(domain: c_int, sock_type: c_int, protocol: c_int) c_int;
pub extern "c" fn connect(fd: c_int, addr: *const std.posix.sockaddr, len: std.posix.socklen_t) c_int;
pub extern "c" fn bind(fd: c_int, addr: *const std.posix.sockaddr, len: std.posix.socklen_t) c_int;
pub extern "c" fn listen(fd: c_int, backlog: c_int) c_int;
pub extern "c" fn accept(fd: c_int, addr: ?*std.posix.sockaddr, len: ?*std.posix.socklen_t) c_int;
pub extern "c" fn read(fd: c_int, buf: [*]u8, count: usize) isize;
pub extern "c" fn write(fd: c_int, buf: [*]const u8, count: usize) isize;
pub extern "c" fn close(fd: c_int) c_int;
pub extern "c" fn unlink(path: [*:0]const u8) c_int;
pub extern "c" fn ftruncate(fd: c_int, length: i64) c_int;
pub extern "c" fn poll(fds: [*]std.posix.pollfd, nfds: usize, timeout: c_int) c_int;
pub extern "c" fn shutdown(fd: c_int, how: c_int) c_int;
pub extern "c" fn setsockopt(fd: c_int, level: c_int, optname: c_int, optval: *const anyopaque, optlen: std.posix.socklen_t) c_int;
pub extern "c" fn signal(sig: c_int, handler: usize) usize;
pub extern "c" fn getuid() std.posix.uid_t;
pub extern "c" fn geteuid() std.posix.uid_t;
pub extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
pub extern "c" fn usleep(usec: c_uint) c_int;

pub const SIG_IGN: usize = 1;
pub const SIGPIPE: c_int = 13;
pub const SIGINT: c_int = 2;
pub const SIGTERM: c_int = 15;
pub const X_OK: c_int = 1;

pub fn ignoreSigpipe() void {
    _ = signal(SIGPIPE, SIG_IGN);
}

pub fn sleepMs(ms: u64) void {
    var left = ms;
    while (left > 0) {
        const chunk: u64 = @min(left, 1000);
        _ = usleep(@intCast(chunk * 1000));
        left -= chunk;
    }
}

/// Monotonic milliseconds.
pub fn nowMs() i64 {
    var ts: std.posix.timespec = undefined;
    _ = clock_gettime(1, &ts); // CLOCK_MONOTONIC = 1 on Linux
    return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
}
pub extern "c" fn clock_gettime(clk: c_int, tp: *std.posix.timespec) c_int;

pub const UnixError = error{ SocketFailed, PathTooLong, ConnectFailed, BindFailed, ListenFailed };

fn fillUnixAddr(path: []const u8) UnixError!std.posix.sockaddr.un {
    var addr: std.posix.sockaddr.un = .{ .path = undefined };
    if (path.len == 0 or path.len >= addr.path.len) return error.PathTooLong;
    @memset(&addr.path, 0);
    @memcpy(addr.path[0..path.len], path);
    return addr;
}

pub fn connectUnix(path: []const u8) UnixError!fd_t {
    const addr = try fillUnixAddr(path);
    const fd = socket(std.posix.AF.UNIX, std.posix.SOCK.STREAM | std.posix.SOCK.CLOEXEC, 0);
    if (fd < 0) return error.SocketFailed;
    const rc = connect(fd, @ptrCast(&addr), @sizeOf(std.posix.sockaddr.un));
    if (rc != 0) {
        _ = close(fd);
        return error.ConnectFailed;
    }
    return fd;
}

pub fn listenUnix(path: []const u8) UnixError!fd_t {
    const addr = try fillUnixAddr(path);
    const fd = socket(std.posix.AF.UNIX, std.posix.SOCK.STREAM | std.posix.SOCK.CLOEXEC, 0);
    if (fd < 0) return error.SocketFailed;
    _ = unlink(@ptrCast(addr.path[0..].ptr));
    if (bind(fd, @ptrCast(&addr), @sizeOf(std.posix.sockaddr.un)) != 0) {
        _ = close(fd);
        return error.BindFailed;
    }
    if (listen(fd, 8) != 0) {
        _ = close(fd);
        return error.ListenFailed;
    }
    return fd;
}

pub fn writeAll(fd: fd_t, bytes: []const u8) error{WriteFailed}!void {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = write(fd, bytes[off..].ptr, bytes.len - off);
        if (n <= 0) return error.WriteFailed;
        off += @intCast(n);
    }
}

pub fn readFull(fd: fd_t, buf: []u8) error{ ReadFailed, EndOfStream }!void {
    var off: usize = 0;
    while (off < buf.len) {
        const n = read(fd, buf[off..].ptr, buf.len - off);
        if (n == 0) return error.EndOfStream;
        if (n < 0) return error.ReadFailed;
        off += @intCast(n);
    }
}

pub fn isExecutable(path: []const u8) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    return access(@ptrCast(&buf), X_OK) == 0;
}
