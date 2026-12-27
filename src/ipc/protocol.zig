//! azgd IPC wire protocol: native-endian u32 length prefix followed by a JSON payload.
const std = @import("std");
const sys = @import("../sys.zig");

pub const default_socket_path = "/run/azgd/auth.sock";
pub const max_message_len: u32 = 64 * 1024;

pub const AuthMessageType = enum {
    visible,
    secret,
    info,
    error_msg,

    pub fn parse(s: []const u8) ?AuthMessageType {
        if (std.mem.eql(u8, s, "visible")) return .visible;
        if (std.mem.eql(u8, s, "secret")) return .secret;
        if (std.mem.eql(u8, s, "info")) return .info;
        if (std.mem.eql(u8, s, "error")) return .error_msg;
        return null;
    }

    pub fn wireName(self: AuthMessageType) []const u8 {
        return switch (self) {
            .visible => "visible",
            .secret => "secret",
            .info => "info",
            .error_msg => "error",
        };
    }
};

pub const ErrorType = enum {
    auth_error,
    error_generic,

    pub fn parse(s: []const u8) ErrorType {
        if (std.mem.eql(u8, s, "auth_error")) return .auth_error;
        return .error_generic;
    }

    pub fn wireName(self: ErrorType) []const u8 {
        return switch (self) {
            .auth_error => "auth_error",
            .error_generic => "error",
        };
    }
};

/// Owned response. Call deinit to release; secret-bearing buffers are not stored here.
pub const Response = struct {
    arena: std.heap.ArenaAllocator,
    kind: Kind,

    pub const Kind = union(enum) {
        success,
        err: struct { error_type: ErrorType, description: []const u8 },
        auth_message: struct { message_type: AuthMessageType, message: []const u8 },
    };

    pub fn deinit(self: *Response) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

const RawResponse = struct {
    type: []const u8,
    error_type: ?[]const u8 = null,
    description: ?[]const u8 = null,
    auth_message_type: ?[]const u8 = null,
    auth_message: ?[]const u8 = null,
};

pub const ParseError = error{ MalformedResponse, UnknownResponseType, OutOfMemory };

pub fn parseResponse(gpa: std.mem.Allocator, payload: []const u8) ParseError!Response {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const parsed = std.json.parseFromSliceLeaky(RawResponse, arena.allocator(), payload, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedResponse,
    };
    if (std.mem.eql(u8, parsed.type, "success")) {
        return .{ .arena = arena, .kind = .success };
    } else if (std.mem.eql(u8, parsed.type, "error")) {
        return .{ .arena = arena, .kind = .{ .err = .{
            .error_type = ErrorType.parse(parsed.error_type orelse "error"),
            .description = parsed.description orelse "",
        } } };
    } else if (std.mem.eql(u8, parsed.type, "auth_message")) {
        const mt = AuthMessageType.parse(parsed.auth_message_type orelse return error.MalformedResponse) orelse return error.MalformedResponse;
        return .{ .arena = arena, .kind = .{ .auth_message = .{
            .message_type = mt,
            .message = parsed.auth_message orelse "",
        } } };
    }
    return error.UnknownResponseType;
}

/// Owned server-side request parsed from a client frame.
/// Calling deinit() securely zeroes any auth response secret before freeing memory.
pub const Request = struct {
    arena: std.heap.ArenaAllocator,
    kind: Kind,

    pub const Kind = union(enum) {
        create_session: struct { username: []const u8 },
        post_auth_message_response: struct { response: ?[]u8 },
        start_session: struct { cmd: []const []const u8, env: []const []const u8 },
        cancel_session,
    };

    pub fn deinit(self: *Request) void {
        switch (self.kind) {
            .post_auth_message_response => |p| {
                if (p.response) |r| std.crypto.secureZero(u8, r);
            },
            else => {},
        }
        self.arena.deinit();
        self.* = undefined;
    }
};

const RawRequest = struct {
    type: []const u8,
    username: ?[]const u8 = null,
    response: ?[]const u8 = null,
    cmd: ?[]const []const u8 = null,
    env: ?[]const []const u8 = null,
};

pub const RequestParseError = error{ MalformedRequest, UnknownRequestType, OutOfMemory };

pub fn parseRequest(gpa: std.mem.Allocator, payload: []const u8) RequestParseError!Request {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const parsed = std.json.parseFromSliceLeaky(RawRequest, a, payload, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedRequest,
    };
    if (std.mem.eql(u8, parsed.type, "create_session")) {
        const username = parsed.username orelse return error.MalformedRequest;
        return .{ .arena = arena, .kind = .{ .create_session = .{ .username = username } } };
    } else if (std.mem.eql(u8, parsed.type, "post_auth_message_response")) {
        var mut_resp: ?[]u8 = null;
        if (parsed.response) |r| {
            mut_resp = try a.dupe(u8, r);
        }
        return .{ .arena = arena, .kind = .{ .post_auth_message_response = .{ .response = mut_resp } } };
    } else if (std.mem.eql(u8, parsed.type, "start_session")) {
        const cmd = parsed.cmd orelse return error.MalformedRequest;
        const env = parsed.env orelse &.{};
        return .{ .arena = arena, .kind = .{ .start_session = .{ .cmd = cmd, .env = env } } };
    } else if (std.mem.eql(u8, parsed.type, "cancel_session")) {
        return .{ .arena = arena, .kind = .cancel_session };
    }
    return error.UnknownRequestType;
}

// ---- Encoding ----------------------------------------------------------------

pub const EncodeError = error{OutOfMemory};

fn appendJsonString(gpa: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    try out.append(gpa, '"');
    for (s) |ch| {
        switch (ch) {
            '"' => try out.appendSlice(gpa, "\\\""),
            '\\' => try out.appendSlice(gpa, "\\\\"),
            '\n' => try out.appendSlice(gpa, "\\n"),
            '\r' => try out.appendSlice(gpa, "\\r"),
            '\t' => try out.appendSlice(gpa, "\\t"),
            0x08 => try out.appendSlice(gpa, "\\b"),
            0x0c => try out.appendSlice(gpa, "\\f"),
            else => {
                if (ch < 0x20) {
                    var buf: [6]u8 = undefined;
                    const piece = std.fmt.bufPrint(&buf, "\\u{x:0>4}", .{ch}) catch unreachable;
                    try out.appendSlice(gpa, piece);
                } else try out.append(gpa, ch);
            },
        }
    }
    try out.append(gpa, '"');
}

fn frame(gpa: std.mem.Allocator, body: *std.ArrayList(u8)) ![]u8 {
    defer {
        std.crypto.secureZero(u8, body.items);
        body.deinit(gpa);
    }
    const out = try gpa.alloc(u8, 4 + body.items.len);
    std.mem.writeInt(u32, out[0..4], @intCast(body.items.len), .little);
    @memcpy(out[4..], body.items);
    return out;
}

/// Caller owns returned frame and must secureZero it if it may contain a password.
pub fn encodeCreateSession(gpa: std.mem.Allocator, username: []const u8) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try body.appendSlice(gpa, "{\"type\":\"create_session\",\"username\":");
    try appendJsonString(gpa, &body, username);
    try body.append(gpa, '}');
    return frame(gpa, &body);
}

pub fn encodePostAuthResponse(gpa: std.mem.Allocator, response: ?[]const u8) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try body.appendSlice(gpa, "{\"type\":\"post_auth_message_response\"");
    if (response) |r| {
        try body.appendSlice(gpa, ",\"response\":");
        try appendJsonString(gpa, &body, r);
    }
    try body.append(gpa, '}');
    return frame(gpa, &body);
}

pub fn encodeStartSession(gpa: std.mem.Allocator, cmd: []const []const u8, env: []const []const u8) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try body.appendSlice(gpa, "{\"type\":\"start_session\",\"cmd\":[");
    for (cmd, 0..) |c, i| {
        if (i > 0) try body.append(gpa, ',');
        try appendJsonString(gpa, &body, c);
    }
    try body.appendSlice(gpa, "],\"env\":[");
    for (env, 0..) |e, i| {
        if (i > 0) try body.append(gpa, ',');
        try appendJsonString(gpa, &body, e);
    }
    try body.appendSlice(gpa, "]}");
    return frame(gpa, &body);
}

pub fn encodeCancelSession(gpa: std.mem.Allocator) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try body.appendSlice(gpa, "{\"type\":\"cancel_session\"}");
    return frame(gpa, &body);
}

pub fn encodeSuccess(gpa: std.mem.Allocator) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try body.appendSlice(gpa, "{\"type\":\"success\"}");
    return frame(gpa, &body);
}

pub fn encodeError(gpa: std.mem.Allocator, err_type: ErrorType, description: []const u8) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try body.appendSlice(gpa, "{\"type\":\"error\",\"error_type\":");
    try appendJsonString(gpa, &body, err_type.wireName());
    try body.appendSlice(gpa, ",\"description\":");
    try appendJsonString(gpa, &body, description);
    try body.append(gpa, '}');
    return frame(gpa, &body);
}

pub fn encodeAuthMessage(gpa: std.mem.Allocator, msg_type: AuthMessageType, message: []const u8) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try body.appendSlice(gpa, "{\"type\":\"auth_message\",\"auth_message_type\":");
    try appendJsonString(gpa, &body, msg_type.wireName());
    try body.appendSlice(gpa, ",\"auth_message\":");
    try appendJsonString(gpa, &body, message);
    try body.append(gpa, '}');
    return frame(gpa, &body);
}

// ---- Frame IO -----------------------------------------------------------------

pub const IoError = error{ ReadFailed, WriteFailed, EndOfStream, MessageTooLarge, OutOfMemory };

pub fn writeFrame(fd: sys.fd_t, frame_bytes: []const u8) IoError!void {
    sys.writeAll(fd, frame_bytes) catch return error.WriteFailed;
}

/// Read one frame. Caller owns the returned payload.
pub fn readFrame(gpa: std.mem.Allocator, fd: sys.fd_t) IoError![]u8 {
    var hdr: [4]u8 = undefined;
    sys.readFull(fd, &hdr) catch |e| return switch (e) {
        error.EndOfStream => error.EndOfStream,
        else => error.ReadFailed,
    };
    const len = std.mem.readInt(u32, &hdr, .little);
    if (len == 0 or len > max_message_len) return error.MessageTooLarge;
    const buf = try gpa.alloc(u8, len);
    errdefer gpa.free(buf);
    sys.readFull(fd, buf) catch |e| return switch (e) {
        error.EndOfStream => error.EndOfStream,
        else => error.ReadFailed,
    };
    return buf;
}

test "response parsing" {
    const gpa = std.testing.allocator;
    var r = try parseResponse(gpa, "{\"type\":\"auth_message\",\"auth_message_type\":\"secret\",\"auth_message\":\"请输入密码：\"}");
    defer r.deinit();
    try std.testing.expectEqual(AuthMessageType.secret, r.kind.auth_message.message_type);
    try std.testing.expectEqualStrings("请输入密码：", r.kind.auth_message.message);

    var ok = try parseResponse(gpa, "{\"type\":\"success\"}");
    defer ok.deinit();
    try std.testing.expect(ok.kind == .success);

    var err_r = try parseResponse(gpa, "{\"type\":\"error\",\"error_type\":\"auth_error\",\"description\":\"用户名或密码错误\"}");
    defer err_r.deinit();
    try std.testing.expectEqual(ErrorType.auth_error, err_r.kind.err.error_type);
    try std.testing.expectEqualStrings("用户名或密码错误", err_r.kind.err.description);

    try std.testing.expectError(error.MalformedResponse, parseResponse(gpa, "{broken"));
    try std.testing.expectError(error.UnknownResponseType, parseResponse(gpa, "{\"type\":\"wat\"}"));
}

test "request encoding and parsing roundtrip" {
    const gpa = std.testing.allocator;

    const f1 = try encodeCreateSession(gpa, "akylos");
    defer gpa.free(f1);
    var r1 = try parseRequest(gpa, f1[4..]);
    defer r1.deinit();
    try std.testing.expectEqualStrings("akylos", r1.kind.create_session.username);

    const f2 = try encodePostAuthResponse(gpa, "s3cr\"et\\pw");
    defer {
        std.crypto.secureZero(u8, f2);
        gpa.free(f2);
    }
    var r2 = try parseRequest(gpa, f2[4..]);
    defer r2.deinit();
    try std.testing.expectEqualStrings("s3cr\"et\\pw", r2.kind.post_auth_message_response.response.?);

    const f3 = try encodeStartSession(gpa, &.{ "azc", "--session", "--exec", "azs" }, &.{"XDG_CURRENT_DESKTOP=AZRNOS"});
    defer gpa.free(f3);
    var r3 = try parseRequest(gpa, f3[4..]);
    defer r3.deinit();
    try std.testing.expectEqual(@as(usize, 4), r3.kind.start_session.cmd.len);
    try std.testing.expectEqualStrings("azc", r3.kind.start_session.cmd[0]);
    try std.testing.expectEqual(@as(usize, 1), r3.kind.start_session.env.len);

    const f4 = try encodeCancelSession(gpa);
    defer gpa.free(f4);
    var r4 = try parseRequest(gpa, f4[4..]);
    defer r4.deinit();
    try std.testing.expect(r4.kind == .cancel_session);

    try std.testing.expectError(error.MalformedRequest, parseRequest(gpa, "{\"type\":\"create_session\"}"));
    try std.testing.expectError(error.UnknownRequestType, parseRequest(gpa, "{\"type\":\"nope\"}"));
}

test "server response encoding roundtrip" {
    const gpa = std.testing.allocator;
    const f1 = try encodeSuccess(gpa);
    defer gpa.free(f1);
    var r1 = try parseResponse(gpa, f1[4..]);
    defer r1.deinit();
    try std.testing.expect(r1.kind == .success);

    const f2 = try encodeError(gpa, .auth_error, "用户名或密码错误");
    defer gpa.free(f2);
    var r2 = try parseResponse(gpa, f2[4..]);
    defer r2.deinit();
    try std.testing.expectEqual(ErrorType.auth_error, r2.kind.err.error_type);
    try std.testing.expectEqualStrings("用户名或密码错误", r2.kind.err.description);

    const f3 = try encodeAuthMessage(gpa, .secret, "请输入密码：");
    defer gpa.free(f3);
    var r3 = try parseResponse(gpa, f3[4..]);
    defer r3.deinit();
    try std.testing.expectEqual(AuthMessageType.secret, r3.kind.auth_message.message_type);
    try std.testing.expectEqualStrings("请输入密码：", r3.kind.auth_message.message);
}
