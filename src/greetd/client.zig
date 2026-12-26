//! greetd Unix socket IPC client.
const std = @import("std");
const sys = @import("../sys.zig");
const protocol = @import("protocol.zig");
const user = @import("../user/user.zig");

pub const Response = protocol.Response;

pub const ClientError = error{
    NotConnected,
    InvalidUsername,
    InvalidCommand,
    WriteFailed,
    ReadFailed,
    EndOfStream,
    MessageTooLarge,
    MalformedResponse,
    UnknownResponseType,
    OutOfMemory,
};

/// Session commands are passed as argv to greetd (never through a shell), but we
/// still reject control characters and empty programs.
pub fn validateCommand(cmd: []const []const u8) bool {
    if (cmd.len == 0 or cmd[0].len == 0) return false;
    for (cmd) |arg| {
        if (arg.len > 4096) return false;
        for (arg) |ch| if (ch < 0x20 or ch == 0x7f) return false;
    }
    return true;
}

pub const Client = struct {
    gpa: std.mem.Allocator,
    fd: sys.fd_t = -1,
    /// True while greetd holds a session created by us that has not been started/cancelled.
    session_active: bool = false,

    pub fn init(gpa: std.mem.Allocator) Client {
        return .{ .gpa = gpa };
    }

    pub fn connect(self: *Client, path: []const u8) !void {
        self.fd = try sys.connectUnix(path);
    }

    pub fn isConnected(self: *const Client) bool {
        return self.fd >= 0;
    }

    fn transact(self: *Client, frame: []u8, sensitive: bool) ClientError!Response {
        defer {
            if (sensitive) std.crypto.secureZero(u8, frame);
            self.gpa.free(frame);
        }
        if (self.fd < 0) return error.NotConnected;
        protocol.writeFrame(self.fd, frame) catch return error.WriteFailed;
        if (sensitive) std.crypto.secureZero(u8, frame);
        const payload = protocol.readFrame(self.gpa, self.fd) catch |e| return switch (e) {
            error.EndOfStream => error.EndOfStream,
            error.MessageTooLarge => error.MessageTooLarge,
            error.OutOfMemory => error.OutOfMemory,
            else => error.ReadFailed,
        };
        defer self.gpa.free(payload);
        return protocol.parseResponse(self.gpa, payload) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.UnknownResponseType => error.UnknownResponseType,
            else => error.MalformedResponse,
        };
    }

    pub fn createSession(self: *Client, username: []const u8) ClientError!Response {
        if (!user.isValidUsername(username)) return error.InvalidUsername;
        const frame = try protocol.encodeCreateSession(self.gpa, username);
        const resp = try self.transact(frame, false);
        // greetd keeps the session open unless it answered with an error.
        self.session_active = resp.kind != .err;
        return resp;
    }

    /// Send an auth response. `response` may point at a password; the encoded frame is wiped.
    pub fn postAuthMessageResponse(self: *Client, response: ?[]const u8) ClientError!Response {
        if (response) |r| {
            if (r.len > 4096) return error.InvalidCommand;
            for (r) |ch| if (ch == 0) return error.InvalidCommand;
        }
        const frame = try protocol.encodePostAuthResponse(self.gpa, response);
        return self.transact(frame, true);
    }

    pub fn startSession(self: *Client, cmd: []const []const u8, env: []const []const u8) ClientError!Response {
        if (!validateCommand(cmd)) return error.InvalidCommand;
        for (env) |e| {
            const eq = std.mem.indexOfScalar(u8, e, '=') orelse return error.InvalidCommand;
            if (eq == 0) return error.InvalidCommand;
            for (e) |ch| if (ch < 0x20 or ch == 0x7f) return error.InvalidCommand;
        }
        const frame = try protocol.encodeStartSession(self.gpa, cmd, env);
        const resp = try self.transact(frame, false);
        if (resp.kind == .success) self.session_active = false;
        return resp;
    }

    pub fn cancelSession(self: *Client) ClientError!Response {
        const frame = try protocol.encodeCancelSession(self.gpa);
        const resp = try self.transact(frame, false);
        self.session_active = false;
        return resp;
    }

    /// Best-effort cancel of an open session, then close the socket.
    pub fn close(self: *Client) void {
        if (self.fd >= 0) {
            if (self.session_active) {
                if (self.cancelSession()) |r| {
                    var rr = r;
                    rr.deinit();
                } else |_| {}
                self.session_active = false;
            }
            _ = sys.close(self.fd);
            self.fd = -1;
        }
    }
};
