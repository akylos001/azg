//! Login flow state machine on top of the greetd client, with failure backoff.
const std = @import("std");
const sys = @import("../sys.zig");
const client_mod = @import("client.zig");
const protocol = @import("protocol.zig");
const secret_mod = @import("secret.zig");

pub const Secret = secret_mod.Secret;

pub const Backoff = struct {
    failures: u32 = 0,
    base_ms: u32 = 1000,
    max_ms: u32 = 30000,
    blocked_until_ms: i64 = 0,

    pub fn delayFor(self: *const Backoff, failures: u32) u32 {
        if (failures == 0) return 0;
        // First failure: no wait. Then base, 2*base, 4*base ... capped.
        if (failures == 1) return 0;
        var d: u64 = self.base_ms;
        var i: u32 = 2;
        while (i < failures and d < self.max_ms) : (i += 1) d *= 2;
        return @intCast(@min(d, self.max_ms));
    }

    pub fn recordFailure(self: *Backoff, now_ms: i64) void {
        self.failures +|= 1;
        self.blocked_until_ms = now_ms + self.delayFor(self.failures);
    }

    pub fn recordSuccess(self: *Backoff) void {
        self.failures = 0;
        self.blocked_until_ms = 0;
    }

    pub fn remainingMs(self: *const Backoff, now_ms: i64) u32 {
        if (now_ms >= self.blocked_until_ms) return 0;
        return @intCast(self.blocked_until_ms - now_ms);
    }
};

pub const State = enum {
    idle,
    /// greetd asked a question; waiting for user input.
    prompt,
    /// authenticated, ready to start the session
    authenticated,
    /// session started
    started,
    failed,
};

pub const Prompt = struct {
    kind: protocol.AuthMessageType,
    text: []u8,
};

pub const Outcome = union(enum) {
    prompt: Prompt,
    authenticated,
    started,
    auth_failed: []u8,
    error_msg: []u8,
    rate_limited: u32,
};

pub const AuthFlow = struct {
    gpa: std.mem.Allocator,
    client: *client_mod.Client,
    state: State = .idle,
    backoff: Backoff = .{},
    prompt_kind: protocol.AuthMessageType = .secret,
    /// info/error messages collected during conversation, shown to the user.
    notices: std.ArrayList(u8) = .empty,

    pub fn init(gpa: std.mem.Allocator, client: *client_mod.Client) AuthFlow {
        return .{ .gpa = gpa, .client = client };
    }

    pub fn deinit(self: *AuthFlow) void {
        self.notices.deinit(self.gpa);
    }

    fn dupe(self: *AuthFlow, s: []const u8) ![]u8 {
        return self.gpa.dupe(u8, s);
    }

    /// Handle a response from greetd, automatically acknowledging info/error messages.
    fn advance(self: *AuthFlow, first: protocol.Response) anyerror!Outcome {
        var resp = first;
        while (true) {
            switch (resp.kind) {
                .success => {
                    resp.deinit();
                    if (self.state == .authenticated) {
                        self.state = .started;
                        return .started;
                    }
                    self.state = .authenticated;
                    self.backoff.recordSuccess();
                    return .authenticated;
                },
                .err => |e| {
                    const msg = try self.dupe(if (e.description.len > 0) e.description else "authentication failed");
                    const is_auth = e.error_type == .auth_error;
                    resp.deinit();
                    self.client.session_active = false;
                    self.state = .failed;
                    if (is_auth) {
                        self.backoff.recordFailure(sys.nowMs());
                        return .{ .auth_failed = msg };
                    }
                    return .{ .error_msg = msg };
                },
                .auth_message => |m| {
                    switch (m.message_type) {
                        .info, .error_msg => {
                            if (m.message.len > 0) {
                                if (self.notices.items.len > 0) try self.notices.append(self.gpa, '\n');
                                try self.notices.appendSlice(self.gpa, m.message);
                            }
                            resp.deinit();
                            resp = try self.client.postAuthMessageResponse(null);
                            continue;
                        },
                        .visible, .secret => {
                            const text = try self.dupe(m.message);
                            self.prompt_kind = m.message_type;
                            resp.deinit();
                            self.state = .prompt;
                            return .{ .prompt = .{ .kind = self.prompt_kind, .text = text } };
                        },
                    }
                },
            }
        }
    }

    pub fn begin(self: *AuthFlow, username: []const u8) anyerror!Outcome {
        const wait = self.backoff.remainingMs(sys.nowMs());
        if (wait > 0) return .{ .rate_limited = wait };
        if (self.client.session_active) self.cancel();
        self.notices.clearRetainingCapacity();
        const resp = try self.client.createSession(username);
        self.state = .idle;
        return self.advance(resp);
    }

    /// Answer the current prompt. The secret is wiped before returning.
    pub fn answer(self: *AuthFlow, secret: *Secret) anyerror!Outcome {
        defer secret.clear();
        if (self.state != .prompt) return error.NoPendingPrompt;
        const resp = try self.client.postAuthMessageResponse(secret.slice());
        return self.advance(resp);
    }

    pub fn start(self: *AuthFlow, cmd: []const []const u8, env: []const []const u8) anyerror!Outcome {
        if (self.state != .authenticated) return error.NotAuthenticated;
        const resp = try self.client.startSession(cmd, env);
        return self.advance(resp);
    }

    pub fn cancel(self: *AuthFlow) void {
        if (self.client.session_active) {
            if (self.client.cancelSession()) |r| {
                var rr = r;
                rr.deinit();
            } else |_| {}
        }
        self.state = .idle;
    }
};

test "backoff schedule" {
    var b: Backoff = .{};
    b.recordFailure(0);
    try std.testing.expectEqual(@as(u32, 0), b.remainingMs(0));
    b.recordFailure(0);
    try std.testing.expectEqual(@as(u32, 1000), b.remainingMs(0));
    b.recordFailure(0);
    try std.testing.expectEqual(@as(u32, 2000), b.remainingMs(0));
    b.recordFailure(0);
    try std.testing.expectEqual(@as(u32, 4000), b.remainingMs(0));
    for (0..20) |_| b.recordFailure(0);
    try std.testing.expectEqual(@as(u32, 30000), b.remainingMs(0));
    try std.testing.expectEqual(@as(u32, 0), b.remainingMs(30000));
    b.recordSuccess();
    try std.testing.expectEqual(@as(u32, 0), b.failures);
}
