//! greetd IPC wire protocol: native-endian u32 length prefix followed by a JSON payload.
//! See greetd-ipc(7).
const std = @import("std");
const sys = @import("../sys.zig");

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
};

pub const ErrorType = enum {
    auth_error,
    error_generic,

    pub fn parse(s: []const u8) ErrorType {
        if (std.mem.eql(u8, s, "auth_error")) return .auth_error;
        return .error_generic;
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

// ---- Request encoding -------------------------------------------------------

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
    var r = try parseResponse(gpa, "{\"type\":\"auth_message\",\"auth_message_type\":\"secret\",\"auth_message\":\"Password:\"}");
    defer r.deinit();
    try std.testing.expectEqual(AuthMessageType.secret, r.kind.auth_message.message_type);
    try std.testing.expectEqualStrings("Password:", r.kind.auth_message.message);

    var e = try parseResponse(gpa, "{\"type\":\"error\",\"error_type\":\"auth_error\",\"description\":\"authentication failed\"}");
    defer e.deinit();
    try std.testing.expectEqual(ErrorType.auth_error, e.kind.err.error_type);

    try std.testing.expectError(error.MalformedResponse, parseResponse(gpa, "not json"));
    try std.testing.expectError(error.UnknownResponseType, parseResponse(gpa, "{\"type\":\"weird\"}"));
    try std.testing.expectError(error.MalformedResponse, parseResponse(gpa, "{\"type\":\"auth_message\",\"auth_message_type\":\"bogus\"}"));
}

test "request encoding escapes JSON and prefixes length" {
    const gpa = std.testing.allocator;
    const f = try encodePostAuthResponse(gpa, "p\"a\\\\ss\n");
    defer gpa.free(f);
    const len = std.mem.readInt(u32, f[0..4], .little);
    try std.testing.expectEqual(@as(usize, len), f.len - 4);
    const P = struct { type: []const u8, response: []const u8 };
    const parsed = try std.json.parseFromSlice(P, gpa, f[4..], .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("post_auth_message_response", parsed.value.type);
    try std.testing.expectEqual(@as(usize, 8), parsed.value.response.len);
    try std.testing.expectEqual(@as(u8, 0x5c), parsed.value.response[3]);
    try std.testing.expect(std.mem.indexOfScalar(u8, f[4..], '\n') == null);

    const c = try encodeCreateSession(gpa, "alice");
    defer gpa.free(c);
    try std.testing.expectEqualStrings("{\"type\":\"create_session\",\"username\":\"alice\"}", c[4..]);

    const s = try encodeStartSession(gpa, &.{ "azc", "--session" }, &.{});
    defer gpa.free(s);
    try std.testing.expectEqualStrings("{\"type\":\"start_session\",\"cmd\":[\"azc\",\"--session\"],\"env\":[]}", s[4..]);
}
