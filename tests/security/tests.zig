//! L7 security tests: password zeroing, input validation, malformed protocol data.
const std = @import("std");
const azg = @import("azg");

test "security: password buffer is zeroed after clear" {
    var s: azg.secret.Secret = .{};
    try std.testing.expect(s.appendSlice("correct horse battery staple"));
    try std.testing.expect(!s.isZeroed());
    s.clear();
    try std.testing.expect(s.isZeroed());
    for (s.buf) |b| try std.testing.expectEqual(@as(u8, 0), b);
}

test "security: backspace wipes removed bytes including multibyte characters" {
    var s: azg.secret.Secret = .{};
    _ = s.appendSlice("ab\xe4\xb8\xad");
    s.backspace();
    try std.testing.expectEqualStrings("ab", s.slice());
    for (s.buf[2..]) |b| try std.testing.expectEqual(@as(u8, 0), b);
}

test "security: password is limited to buffer size" {
    var s: azg.secret.Secret = .{};
    var i: usize = 0;
    while (i < azg.secret.max_len) : (i += 1) try std.testing.expect(s.appendByte('x'));
    try std.testing.expect(!s.appendByte('y'));
    try std.testing.expectEqual(azg.secret.max_len, s.len);
}

test "security: malicious usernames are rejected before reaching greetd" {
    const bad = [_][]const u8{
        "root; reboot",
        "$(reboot)",
        "`id`",
        "../../etc/shadow",
        "alice bob",
        "alice\n",
        "-alice",
        "",
        "a|b",
        "alice&",
    };
    var c = azg.client.Client.init(std.testing.allocator);
    for (bad) |name| {
        try std.testing.expect(!azg.user.isValidUsername(name));
        try std.testing.expectError(error.InvalidUsername, c.createSession(name));
    }
    try std.testing.expect(azg.user.isValidUsername("alice"));
}

test "security: invalid session commands are rejected" {
    try std.testing.expect(!azg.client.validateCommand(&.{}));
    try std.testing.expect(!azg.client.validateCommand(&.{""}));
    try std.testing.expect(!azg.client.validateCommand(&.{ "azc", "--session\nrm -rf /" }));
    try std.testing.expect(!azg.client.validateCommand(&.{"azc\x00"}));
    try std.testing.expect(azg.client.validateCommand(&.{ "azc", "--session" }));
    var c = azg.client.Client.init(std.testing.allocator);
    try std.testing.expectError(error.InvalidCommand, c.startSession(&.{}, &.{}));
    try std.testing.expectError(error.NotConnected, c.startSession(&.{"azc"}, &.{}));
    try std.testing.expectError(error.InvalidCommand, c.startSession(&.{"azc"}, &.{"NOEQUALS"}));
}

test "security: malformed greetd responses are rejected" {
    const gpa = std.testing.allocator;
    const bad = [_][]const u8{
        "",
        "{",
        "[]",
        "{\"type\":42}",
        "{\"type\":\"auth_message\"}",
        "{\"type\":\"auth_message\",\"auth_message_type\":\"shell\"}",
        "{\"type\":\"execute\",\"cmd\":\"rm\"}",
    };
    for (bad) |payload| {
        if (azg.protocol.parseResponse(gpa, payload)) |r| {
            var rr = r;
            rr.deinit();
            return error.MalformedAccepted;
        } else |_| {}
    }
}

test "security: oversized and empty frames are rejected" {
    const gpa = std.testing.allocator;
    var fds: [2]c_int = undefined;
    try std.testing.expectEqual(@as(c_int, 0), socketpair(1, 1, 0, &fds));
    defer _ = azg.sys.close(fds[0]);
    defer _ = azg.sys.close(fds[1]);
    var hdr: [4]u8 = undefined;
    std.mem.writeInt(u32, &hdr, azg.protocol.max_message_len + 1, .little);
    try azg.sys.writeAll(fds[0], &hdr);
    try std.testing.expectError(error.MessageTooLarge, azg.protocol.readFrame(gpa, fds[1]));
    std.mem.writeInt(u32, &hdr, 0, .little);
    try azg.sys.writeAll(fds[0], &hdr);
    try std.testing.expectError(error.MessageTooLarge, azg.protocol.readFrame(gpa, fds[1]));
}

extern "c" fn socketpair(domain: c_int, t: c_int, protocol: c_int, sv: *[2]c_int) c_int;

test "security: passwd entries with injection-like names are not offered" {
    const gpa = std.testing.allocator;
    const users = try azg.user.parsePasswd(gpa, "ev il:x:1000:1000::/home/e:/bin/sh\nbad;x:x:1001:1001::/h:/bin/sh\nok:x:1002:1002::/h:/bin/sh\n", .{});
    defer azg.user.freeUsers(gpa, users);
    try std.testing.expectEqual(@as(usize, 1), users.len);
    try std.testing.expectEqualStrings("ok", users[0].name);
}

test "security: backoff grows and caps after repeated failures" {
    var b: azg.auth.Backoff = .{ .base_ms = 1000, .max_ms = 8000 };
    var last: u32 = 0;
    var i: u32 = 0;
    while (i < 10) : (i += 1) {
        b.recordFailure(0);
        const d = b.remainingMs(0);
        try std.testing.expect(d >= last);
        try std.testing.expect(d <= 8000);
        last = d;
    }
    try std.testing.expectEqual(@as(u32, 8000), last);
}
