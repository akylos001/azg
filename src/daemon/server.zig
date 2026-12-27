//! azgd Unix domain socket IPC server.
//! Handles create_session -> auth_message(secret) -> post_auth_message_response -> start_session / cancel_session.
const std = @import("std");
const sys = @import("../sys.zig");
const user_mod = @import("../user/user.zig");
const protocol = @import("../ipc/protocol.zig");
const client_mod = @import("../ipc/client.zig");
const pam = @import("pam.zig");

extern "c" fn mkdir(path: [*:0]const u8, mode: std.posix.mode_t) c_int;
extern "c" fn chmod(path: [*:0]const u8, mode: std.posix.mode_t) c_int;
extern "c" fn chown(path: [*:0]const u8, owner: std.posix.uid_t, group: std.posix.gid_t) c_int;

pub const StartRequest = struct {
    username: []u8,
    cmd: [][]u8,
    env: [][]u8,
    pam_session: ?pam.Session,

    pub fn deinit(self: *StartRequest, gpa: std.mem.Allocator) void {
        if (self.pam_session) |*ps| ps.close();
        gpa.free(self.username);
        for (self.cmd) |s| gpa.free(s);
        gpa.free(self.cmd);
        for (self.env) |s| gpa.free(s);
        gpa.free(self.env);
        self.* = undefined;
    }

    pub fn cmdSlices(self: *const StartRequest, gpa: std.mem.Allocator) ![]const []const u8 {
        const out = try gpa.alloc([]const u8, self.cmd.len);
        for (self.cmd, 0..) |s, i| out[i] = s;
        return out;
    }

    pub fn envSlices(self: *const StartRequest, gpa: std.mem.Allocator) ![]const []const u8 {
        const out = try gpa.alloc([]const u8, self.env.len);
        for (self.env, 0..) |s, i| out[i] = s;
        return out;
    }
};

pub const AuthOutcome = union(enum) {
    ok: ?pam.Session,
    err: []const u8,
};

pub const Authenticator = struct {
    ctx: *anyopaque,
    authFn: *const fn (ctx: *anyopaque, username: []const u8, password_buf: []u8) AuthOutcome,

    pub fn authenticate(self: Authenticator, username: []const u8, password_buf: []u8) AuthOutcome {
        return self.authFn(self.ctx, username, password_buf);
    }
};

pub const PamAuthContext = struct {
    lib: *const pam.LibPam,
    service: [*:0]const u8,
    tty_name: [*:0]const u8,
    vt: u8,

    pub fn authenticator(self: *PamAuthContext) Authenticator {
        return .{ .ctx = self, .authFn = doAuth };
    }

    fn doAuth(ctx: *anyopaque, username: []const u8, password_buf: []u8) AuthOutcome {
        const self: *PamAuthContext = @ptrCast(@alignCast(ctx));
        var ubuf: [64]u8 = undefined;
        const uz = std.fmt.bufPrintSentinel(&ubuf, "{s}", .{username}, 0) catch {
            std.crypto.secureZero(u8, password_buf);
            return .{ .err = "用户名无效" };
        };
        return switch (pam.authenticateAndOpenUserSession(self.lib, self.service, uz.ptr, password_buf, self.tty_name, self.vt)) {
            .ok => |sess| .{ .ok = sess },
            .err => |e| .{ .err = e.message },
        };
    }
};

pub const Server = struct {
    gpa: std.mem.Allocator,
    path: []u8,
    listen_fd: sys.fd_t,

    /// Create parent directory, bind Unix socket, set mode 0660, and optionally chown to greeter uid/gid.
    pub fn bind(
        gpa: std.mem.Allocator,
        socket_path: []const u8,
        owner_uid: ?std.posix.uid_t,
        owner_gid: ?std.posix.gid_t,
    ) !Server {
        if (std.fs.path.dirname(socket_path)) |dir| {
            const dir_z = try gpa.dupeSentinel(u8, dir, 0);
            defer gpa.free(dir_z);
            _ = mkdir(dir_z.ptr, 0o755);
        }

        const fd = try sys.listenUnix(socket_path);
        errdefer _ = sys.close(fd);

        const path_z = try gpa.dupeSentinel(u8, socket_path, 0);
        defer gpa.free(path_z);
        _ = chmod(path_z.ptr, 0o660);
        if (sys.geteuid() == 0) {
            if (owner_uid != null or owner_gid != null) {
                const uid: std.posix.uid_t = owner_uid orelse @bitCast(@as(i32, -1));
                const gid: std.posix.gid_t = owner_gid orelse @bitCast(@as(i32, -1));
                _ = chown(path_z.ptr, uid, gid);
            }
        }

        return .{
            .gpa = gpa,
            .path = try gpa.dupe(u8, socket_path),
            .listen_fd = fd,
        };
    }

    pub fn deinit(self: *Server) void {
        _ = sys.close(self.listen_fd);
        const pz = self.gpa.dupeSentinel(u8, self.path, 0) catch null;
        if (pz) |z| {
            _ = sys.unlink(z.ptr);
            self.gpa.free(z);
        }
        self.gpa.free(self.path);
        self.* = undefined;
    }

    /// Serve connections until a StartRequest is received, stop_flag is set, or keepAlive returns false.
    pub fn serveUntilStart(
        self: *Server,
        auth: Authenticator,
        stop_flag: *const std.atomic.Value(bool),
        keep_alive_ctx: ?*anyopaque,
        keep_alive_fn: ?*const fn (?*anyopaque) bool,
    ) !?StartRequest {
        while (!stop_flag.load(.seq_cst)) {
            if (keep_alive_fn) |kf| {
                if (!kf(keep_alive_ctx)) return null;
            }
            var pfd = [_]std.posix.pollfd{.{
                .fd = self.listen_fd,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            const pr = sys.poll(&pfd, 1, 100);
            if (pr <= 0) continue;
            if ((pfd[0].revents & std.posix.POLL.IN) == 0) continue;

            const cfd = sys.accept(self.listen_fd, null, null);
            if (cfd < 0) continue;
            defer _ = sys.close(cfd);

            if (try self.handleConnection(cfd, auth, stop_flag, keep_alive_ctx, keep_alive_fn)) |req| {
                return req;
            }
        }
        return null;
    }

    fn sendFrame(self: *Server, fd: sys.fd_t, frame_bytes: []u8) !void {
        defer self.gpa.free(frame_bytes);
        try protocol.writeFrame(fd, frame_bytes);
    }

    fn handleConnection(
        self: *Server,
        fd: sys.fd_t,
        auth: Authenticator,
        stop_flag: *const std.atomic.Value(bool),
        keep_alive_ctx: ?*anyopaque,
        keep_alive_fn: ?*const fn (?*anyopaque) bool,
    ) !?StartRequest {
        const Phase = enum { idle, waiting_secret, authenticated };
        var phase: Phase = .idle;
        var pending_user: ?[]u8 = null;
        var pending_pam: ?pam.Session = null;

        defer {
            if (pending_user) |u| self.gpa.free(u);
            if (pending_pam) |*ps| ps.close();
        }

        while (!stop_flag.load(.seq_cst)) {
            if (keep_alive_fn) |kf| {
                if (!kf(keep_alive_ctx)) return null;
            }
            var pfd = [_]std.posix.pollfd{.{
                .fd = fd,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            const pr = sys.poll(&pfd, 1, 100);
            if (pr == 0) continue;
            if (pr < 0) return null;
            if ((pfd[0].revents & (std.posix.POLL.HUP | std.posix.POLL.ERR | std.posix.POLL.NVAL)) != 0 and
                (pfd[0].revents & std.posix.POLL.IN) == 0)
            {
                return null;
            }

            const payload = protocol.readFrame(self.gpa, fd) catch |e| switch (e) {
                error.EndOfStream, error.ReadFailed, error.WriteFailed => return null,
                error.MessageTooLarge => {
                    self.sendFrame(fd, try protocol.encodeError(self.gpa, .error_generic, "请求过大")) catch {};
                    return null;
                },
                error.OutOfMemory => return error.OutOfMemory,
            };
            defer {
                std.crypto.secureZero(u8, payload);
                self.gpa.free(payload);
            }

            var req = protocol.parseRequest(self.gpa, payload) catch {
                self.sendFrame(fd, try protocol.encodeError(self.gpa, .error_generic, "无效的请求格式")) catch return null;
                continue;
            };
            defer req.deinit();

            switch (req.kind) {
                .create_session => |cs| {
                    if (pending_pam) |*ps| {
                        ps.close();
                        pending_pam = null;
                    }
                    if (pending_user) |u| {
                        self.gpa.free(u);
                        pending_user = null;
                    }
                    phase = .idle;

                    if (!user_mod.isValidUsername(cs.username)) {
                        self.sendFrame(fd, try protocol.encodeError(self.gpa, .auth_error, "用户名无效")) catch return null;
                        continue;
                    }
                    pending_user = try self.gpa.dupe(u8, cs.username);
                    phase = .waiting_secret;
                    self.sendFrame(fd, try protocol.encodeAuthMessage(self.gpa, .secret, "请输入密码：")) catch return null;
                },
                .post_auth_message_response => |pr_msg| {
                    if (phase != .waiting_secret or pending_user == null) {
                        self.sendFrame(fd, try protocol.encodeError(self.gpa, .error_generic, "没有待处理的认证请求")) catch return null;
                        continue;
                    }
                    const resp_slice = pr_msg.response orelse "";
                    const pw_copy = try self.gpa.dupe(u8, resp_slice);
                    defer {
                        std.crypto.secureZero(u8, pw_copy);
                        self.gpa.free(pw_copy);
                    }

                    switch (auth.authenticate(pending_user.?, pw_copy)) {
                        .ok => |maybe_sess| {
                            pending_pam = maybe_sess;
                            phase = .authenticated;
                            self.sendFrame(fd, try protocol.encodeSuccess(self.gpa)) catch return null;
                        },
                        .err => |msg| {
                            phase = .idle;
                            if (pending_user) |u| {
                                self.gpa.free(u);
                                pending_user = null;
                            }
                            self.sendFrame(fd, try protocol.encodeError(self.gpa, .auth_error, msg)) catch return null;
                        },
                    }
                },
                .start_session => |ss| {
                    if (phase != .authenticated or pending_user == null) {
                        self.sendFrame(fd, try protocol.encodeError(self.gpa, .error_generic, "会话尚未通过认证")) catch return null;
                        continue;
                    }
                    if (!client_mod.validateCommand(ss.cmd)) {
                        self.sendFrame(fd, try protocol.encodeError(self.gpa, .error_generic, "会话启动命令无效")) catch return null;
                        continue;
                    }
                    for (ss.env) |kv| {
                        if (std.mem.indexOfScalar(u8, kv, '=') == null or
                            std.mem.indexOfAny(u8, kv, "\x00\r\n") != null)
                        {
                            self.sendFrame(fd, try protocol.encodeError(self.gpa, .error_generic, "会话环境变量无效")) catch return null;
                            continue;
                        }
                    }

                    const cmd_copy = try self.gpa.alloc([]u8, ss.cmd.len);
                    var cmd_done: usize = 0;
                    errdefer {
                        for (cmd_copy[0..cmd_done]) |s| self.gpa.free(s);
                        self.gpa.free(cmd_copy);
                    }
                    for (ss.cmd, 0..) |s, i| {
                        cmd_copy[i] = try self.gpa.dupe(u8, s);
                        cmd_done += 1;
                    }

                    const env_copy = try self.gpa.alloc([]u8, ss.env.len);
                    var env_done: usize = 0;
                    errdefer {
                        for (env_copy[0..env_done]) |s| self.gpa.free(s);
                        self.gpa.free(env_copy);
                    }
                    for (ss.env, 0..) |s, i| {
                        env_copy[i] = try self.gpa.dupe(u8, s);
                        env_done += 1;
                    }

                    self.sendFrame(fd, try protocol.encodeSuccess(self.gpa)) catch {};

                    const uname = pending_user.?;
                    pending_user = null;
                    const ps = pending_pam;
                    pending_pam = null;
                    phase = .idle;

                    return StartRequest{
                        .username = uname,
                        .cmd = cmd_copy,
                        .env = env_copy,
                        .pam_session = ps,
                    };
                },
                .cancel_session => {
                    if (pending_pam) |*ps| {
                        ps.close();
                        pending_pam = null;
                    }
                    if (pending_user) |u| {
                        self.gpa.free(u);
                        pending_user = null;
                    }
                    phase = .idle;
                    self.sendFrame(fd, try protocol.encodeSuccess(self.gpa)) catch return null;
                },
            }
        }
        return null;
    }
};

test "daemon server: full auth + start_session + password zeroing" {
    const gpa = std.testing.allocator;
    const FakeAuth = struct {
        expected: []const u8,
        calls: u32 = 0,
        fn check(ctx: *anyopaque, username: []const u8, pw_buf: []u8) AuthOutcome {
            defer std.crypto.secureZero(u8, pw_buf);
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.calls += 1;
            if (std.mem.eql(u8, username, "akylos") and std.mem.eql(u8, pw_buf, self.expected)) {
                return .{ .ok = null };
            }
            return .{ .err = "用户名或密码错误" };
        }
    };

    var pbuf: [96]u8 = undefined;
    const path = try std.fmt.bufPrint(&pbuf, "/tmp/azgd-server-test-{d}.sock", .{sys.getuid()});
    var srv = try Server.bind(gpa, path, null, null);
    defer srv.deinit();

    var fake = FakeAuth{ .expected = "azrnos-secret" };
    var stop = std.atomic.Value(bool).init(false);

    const ThreadCtx = struct {
        srv: *Server,
        auth: Authenticator,
        stop: *const std.atomic.Value(bool),
        result: ?StartRequest = null,
        fn run(self: *@This()) void {
            self.result = self.srv.serveUntilStart(self.auth, self.stop, null, null) catch null;
        }
    };
    var tctx = ThreadCtx{
        .srv = &srv,
        .auth = .{ .ctx = &fake, .authFn = FakeAuth.check },
        .stop = &stop,
    };
    const th = try std.Thread.spawn(.{}, ThreadCtx.run, .{&tctx});

    // Connect as azg client: first wrong password, then right password, then start_session.
    var cli = client_mod.Client.init(gpa);
    defer cli.close();
    try cli.connect(path);

    var r1 = try cli.createSession("akylos");
    defer r1.deinit();
    try std.testing.expect(r1.kind == .auth_message);

    var r2 = try cli.postAuthMessageResponse("wrong-pw");
    defer r2.deinit();
    try std.testing.expect(r2.kind == .err);
    try std.testing.expectEqualStrings("用户名或密码错误", r2.kind.err.description);

    var r3 = try cli.createSession("akylos");
    defer r3.deinit();
    try std.testing.expect(r3.kind == .auth_message);

    var r4 = try cli.postAuthMessageResponse("azrnos-secret");
    defer r4.deinit();
    try std.testing.expect(r4.kind == .success);

    var r5 = try cli.startSession(&.{ "azc", "--session", "--exec", "azs" }, &.{"XDG_CURRENT_DESKTOP=AZRNOS"});
    defer r5.deinit();
    try std.testing.expect(r5.kind == .success);

    th.join();
    try std.testing.expect(tctx.result != null);
    var start_req = tctx.result.?;
    defer start_req.deinit(gpa);
    try std.testing.expectEqualStrings("akylos", start_req.username);
    try std.testing.expectEqual(@as(usize, 4), start_req.cmd.len);
    try std.testing.expectEqualStrings("azc", start_req.cmd[0]);
    try std.testing.expectEqual(@as(u32, 2), fake.calls);
}
