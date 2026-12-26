//! In-process mock greetd server speaking the greetd IPC protocol, used by
//! --mock-greetd and the integration tests.
const std = @import("std");
const sys = @import("../sys.zig");
const protocol = @import("protocol.zig");

pub const MockServer = struct {
    gpa: std.mem.Allocator,
    path: [:0]u8,
    listen_fd: sys.fd_t,
    password: []const u8,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    // Stats (read after join, or atomically).
    created: std.atomic.Value(u32) = .init(0),
    started: std.atomic.Value(u32) = .init(0),
    cancelled: std.atomic.Value(u32) = .init(0),
    failed_auth: std.atomic.Value(u32) = .init(0),
    disconnects_with_open_session: std.atomic.Value(u32) = .init(0),
    mutex: std.atomic.Mutex = .unlocked,
    last_cmd: [512]u8 = @splat(0),
    last_cmd_len: usize = 0,
    last_user: [64]u8 = @splat(0),
    last_user_len: usize = 0,

    pub fn start(gpa: std.mem.Allocator, path: []const u8, password: []const u8) !*MockServer {
        const self = try gpa.create(MockServer);
        errdefer gpa.destroy(self);
        const p = try gpa.allocSentinel(u8, path.len, 0);
        @memcpy(p, path);
        errdefer gpa.free(p);
        const fd = try sys.listenUnix(path);
        self.* = .{
            .gpa = gpa,
            .path = p,
            .listen_fd = fd,
            .password = password,
        };
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    pub fn deinit(self: *MockServer) void {
        self.stop.store(true, .seq_cst);
        // Wake the accept loop by connecting to ourselves.
        if (sys.connectUnix(self.path)) |fd| {
            _ = sys.close(fd);
        } else |_| {}
        if (self.thread) |t| t.join();
        _ = sys.close(self.listen_fd);
        _ = sys.unlink(self.path.ptr);
        const gpa = self.gpa;
        gpa.free(self.path);
        gpa.destroy(self);
    }

    fn lock(self: *MockServer) void {
        while (!self.mutex.tryLock()) std.atomic.spinLoopHint();
    }

    pub fn lastCommand(self: *MockServer, buf: []u8) []const u8 {
        self.lock();
        defer self.mutex.unlock();
        const n = @min(buf.len, self.last_cmd_len);
        @memcpy(buf[0..n], self.last_cmd[0..n]);
        return buf[0..n];
    }

    fn sendJson(fd: sys.fd_t, json: []const u8) !void {
        var hdr: [4]u8 = undefined;
        std.mem.writeInt(u32, &hdr, @intCast(json.len), .little);
        try sys.writeAll(fd, &hdr);
        try sys.writeAll(fd, json);
    }

    const Request = struct {
        type: []const u8,
        username: ?[]const u8 = null,
        response: ?[]const u8 = null,
        cmd: ?[]const []const u8 = null,
        env: ?[]const []const u8 = null,
    };

    const Phase = enum { idle, awaiting_password, authenticated };

    fn handleConn(self: *MockServer, fd: sys.fd_t) void {
        var phase: Phase = .idle;
        defer {
            if (phase != .idle) _ = self.disconnects_with_open_session.fetchAdd(1, .seq_cst);
        }
        while (!self.stop.load(.seq_cst)) {
            const payload = protocol.readFrame(self.gpa, fd) catch return;
            defer {
                std.crypto.secureZero(u8, payload);
                self.gpa.free(payload);
            }
            var arena = std.heap.ArenaAllocator.init(self.gpa);
            defer arena.deinit();
            const req = std.json.parseFromSliceLeaky(Request, arena.allocator(), payload, .{ .ignore_unknown_fields = true }) catch {
                sendJson(fd, "{\"type\":\"error\",\"error_type\":\"error\",\"description\":\"malformed request\"}") catch return;
                continue;
            };
            if (std.mem.eql(u8, req.type, "create_session")) {
                const username = req.username orelse "";
                if (phase != .idle) {
                    sendJson(fd, "{\"type\":\"error\",\"error_type\":\"error\",\"description\":\"session already open\"}") catch return;
                    continue;
                }
                _ = self.created.fetchAdd(1, .seq_cst);
                self.lock();
                self.last_user_len = @min(username.len, self.last_user.len);
                @memcpy(self.last_user[0..self.last_user_len], username[0..self.last_user_len]);
                self.mutex.unlock();
                phase = .awaiting_password;
                sendJson(fd, "{\"type\":\"auth_message\",\"auth_message_type\":\"secret\",\"auth_message\":\"Password: \"}") catch return;
            } else if (std.mem.eql(u8, req.type, "post_auth_message_response")) {
                if (phase != .awaiting_password) {
                    sendJson(fd, "{\"type\":\"error\",\"error_type\":\"error\",\"description\":\"no pending auth message\"}") catch return;
                    continue;
                }
                const resp = req.response orelse "";
                if (std.mem.eql(u8, resp, self.password)) {
                    phase = .authenticated;
                    sendJson(fd, "{\"type\":\"success\"}") catch return;
                } else {
                    phase = .idle;
                    _ = self.failed_auth.fetchAdd(1, .seq_cst);
                    sendJson(fd, "{\"type\":\"error\",\"error_type\":\"auth_error\",\"description\":\"Login incorrect\"}") catch return;
                }
            } else if (std.mem.eql(u8, req.type, "start_session")) {
                if (phase != .authenticated) {
                    sendJson(fd, "{\"type\":\"error\",\"error_type\":\"error\",\"description\":\"session not authenticated\"}") catch return;
                    continue;
                }
                const cmd = req.cmd orelse &.{};
                if (cmd.len == 0) {
                    sendJson(fd, "{\"type\":\"error\",\"error_type\":\"error\",\"description\":\"empty command\"}") catch return;
                    continue;
                }
                self.lock();
                var n: usize = 0;
                for (cmd, 0..) |c, i| {
                    if (i > 0 and n < self.last_cmd.len) {
                        self.last_cmd[n] = ' ';
                        n += 1;
                    }
                    const k = @min(c.len, self.last_cmd.len - n);
                    @memcpy(self.last_cmd[n..][0..k], c[0..k]);
                    n += k;
                }
                self.last_cmd_len = n;
                self.mutex.unlock();
                phase = .idle;
                _ = self.started.fetchAdd(1, .seq_cst);
                sendJson(fd, "{\"type\":\"success\"}") catch return;
            } else if (std.mem.eql(u8, req.type, "cancel_session")) {
                phase = .idle;
                _ = self.cancelled.fetchAdd(1, .seq_cst);
                sendJson(fd, "{\"type\":\"success\"}") catch return;
            } else {
                sendJson(fd, "{\"type\":\"error\",\"error_type\":\"error\",\"description\":\"unknown request\"}") catch return;
            }
        }
    }

    fn run(self: *MockServer) void {
        while (!self.stop.load(.seq_cst)) {
            const fd = sys.accept(self.listen_fd, null, null);
            if (fd < 0) continue;
            if (self.stop.load(.seq_cst)) {
                _ = sys.close(fd);
                break;
            }
            self.handleConn(fd);
            _ = sys.close(fd);
        }
    }
};
