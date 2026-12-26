//! L2 integration tests against a real mock greetd Unix socket server.
const std = @import("std");
const azg = @import("azg");

fn sockPath(buf: []u8, tag: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "/tmp/azg-test-{s}-{d}.sock", .{ tag, azg.sys.getuid() });
}

fn answer(flow: *azg.auth.AuthFlow, pw: []const u8) !azg.auth.Outcome {
    var s: azg.secret.Secret = .{};
    _ = s.appendSlice(pw);
    const o = try flow.answer(&s);
    // answer() must wipe the secret.
    try std.testing.expect(s.isZeroed());
    return o;
}

test "integration: create_session -> secret prompt -> password -> start_session (success)" {
    const gpa = std.testing.allocator;
    var buf: [100]u8 = undefined;
    const path = try sockPath(&buf, "ok");
    const server = try azg.mock.MockServer.start(gpa, path, "azrnos");
    defer server.deinit();

    var client = azg.client.Client.init(gpa);
    try client.connect(path);
    var flow = azg.auth.AuthFlow.init(gpa, &client);
    defer flow.deinit();

    const o1 = try flow.begin("alice");
    try std.testing.expect(o1 == .prompt);
    try std.testing.expectEqual(azg.protocol.AuthMessageType.secret, o1.prompt.kind);
    gpa.free(o1.prompt.text);
    try std.testing.expect(client.session_active);

    const o2 = try answer(&flow, "azrnos");
    try std.testing.expect(o2 == .authenticated);

    const o3 = try flow.start(&.{ "azc", "--session", "--exec", "azs" }, &.{});
    try std.testing.expect(o3 == .started);
    try std.testing.expect(!client.session_active);
    client.close();

    try std.testing.expectEqual(@as(u32, 1), server.created.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 1), server.started.load(.seq_cst));
    var cmd_buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("azc --session --exec azs", server.lastCommand(&cmd_buf));
}

test "integration: wrong password fails, retry succeeds" {
    const gpa = std.testing.allocator;
    var buf: [100]u8 = undefined;
    const path = try sockPath(&buf, "retry");
    const server = try azg.mock.MockServer.start(gpa, path, "azrnos");
    defer server.deinit();

    var client = azg.client.Client.init(gpa);
    try client.connect(path);
    var flow = azg.auth.AuthFlow.init(gpa, &client);
    defer flow.deinit();
    flow.backoff.base_ms = 0; // no waiting in tests; backoff logic is unit-tested

    const o1 = try flow.begin("alice");
    try std.testing.expect(o1 == .prompt);
    gpa.free(o1.prompt.text);

    const o2 = try answer(&flow, "wrong");
    try std.testing.expect(o2 == .auth_failed);
    gpa.free(o2.auth_failed);
    try std.testing.expectEqual(@as(u32, 1), flow.backoff.failures);
    try std.testing.expect(!client.session_active);

    // retry
    const o3 = try flow.begin("alice");
    try std.testing.expect(o3 == .prompt);
    gpa.free(o3.prompt.text);
    const o4 = try answer(&flow, "azrnos");
    try std.testing.expect(o4 == .authenticated);
    try std.testing.expectEqual(@as(u32, 0), flow.backoff.failures);
    const o5 = try flow.start(&.{"weston"}, &.{});
    try std.testing.expect(o5 == .started);
    client.close();

    try std.testing.expectEqual(@as(u32, 2), server.created.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 1), server.failed_auth.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 1), server.started.load(.seq_cst));
}

test "integration: cancel_session during authentication" {
    const gpa = std.testing.allocator;
    var buf: [100]u8 = undefined;
    const path = try sockPath(&buf, "cancel");
    const server = try azg.mock.MockServer.start(gpa, path, "azrnos");
    defer server.deinit();

    var client = azg.client.Client.init(gpa);
    try client.connect(path);
    var flow = azg.auth.AuthFlow.init(gpa, &client);
    defer flow.deinit();

    const o1 = try flow.begin("alice");
    try std.testing.expect(o1 == .prompt);
    gpa.free(o1.prompt.text);
    flow.cancel();
    try std.testing.expect(!client.session_active);
    try std.testing.expectEqual(azg.auth.State.idle, flow.state);

    // After cancel a new login works on the same connection.
    const o2 = try flow.begin("bob");
    try std.testing.expect(o2 == .prompt);
    gpa.free(o2.prompt.text);
    client.close(); // closing with an open session must cancel it

    try std.testing.expectEqual(@as(u32, 2), server.cancelled.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 0), server.started.load(.seq_cst));
}

test "integration: rate limiting blocks immediate retries after repeated failures" {
    const gpa = std.testing.allocator;
    var buf: [100]u8 = undefined;
    const path = try sockPath(&buf, "rate");
    const server = try azg.mock.MockServer.start(gpa, path, "azrnos");
    defer server.deinit();

    var client = azg.client.Client.init(gpa);
    try client.connect(path);
    defer client.close();
    var flow = azg.auth.AuthFlow.init(gpa, &client);
    defer flow.deinit();

    var attempt: usize = 0;
    while (attempt < 2) : (attempt += 1) {
        const o = try flow.begin("alice");
        try std.testing.expect(o == .prompt);
        gpa.free(o.prompt.text);
        const f = try answer(&flow, "nope");
        try std.testing.expect(f == .auth_failed);
        gpa.free(f.auth_failed);
    }
    const blocked = try flow.begin("alice");
    try std.testing.expect(blocked == .rate_limited);
    try std.testing.expect(blocked.rate_limited > 0);
    try std.testing.expectEqual(@as(u32, 2), server.created.load(.seq_cst));
}

test "integration: raw protocol frames use native u32 length prefix" {
    const gpa = std.testing.allocator;
    var buf: [100]u8 = undefined;
    const path = try sockPath(&buf, "raw");
    const server = try azg.mock.MockServer.start(gpa, path, "pw");
    defer server.deinit();

    var client = azg.client.Client.init(gpa);
    try client.connect(path);
    defer client.close();
    var r1 = try client.createSession("carol");
    defer r1.deinit();
    try std.testing.expect(r1.kind == .auth_message);
    var r2 = try client.postAuthMessageResponse("pw");
    defer r2.deinit();
    try std.testing.expect(r2.kind == .success);
    var r3 = try client.startSession(&.{"niri-session"}, &.{"XDG_SESSION_TYPE=wayland"});
    defer r3.deinit();
    try std.testing.expect(r3.kind == .success);
}
