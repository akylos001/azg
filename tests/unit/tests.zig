//! L1 unit tests: user discovery, session discovery, config.
const std = @import("std");
const azg = @import("azg");

test "unit: discover users from a passwd file on disk" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "passwd", .data = "root:x:0:0:root:/root:/bin/bash\n" ++
        "greeter:x:963:963::/var/lib/greetd:/usr/sbin/nologin\n" ++
        "zoe:x:1002:1002:Zoe:/home/zoe:/bin/zsh\n" ++
        "akylos:x:1000:1000:Akylos:/home/akylos:/bin/bash\n" ++
        "svc:x:1001:1001::/srv:/bin/false\n" });
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_path = path_buf[0..try tmp.dir.realPath(io, &path_buf)];
    const path = try std.fs.path.join(gpa, &.{ dir_path, "passwd" });
    defer gpa.free(path);
    const users = try azg.user.discover(gpa, io, path, .{});
    defer azg.user.freeUsers(gpa, users);
    try std.testing.expectEqual(@as(usize, 2), users.len);
    try std.testing.expectEqualStrings("akylos", users[0].name);
    try std.testing.expectEqualStrings("zoe", users[1].name);
    try std.testing.expectEqual(@as(?usize, 1), azg.user.findByName(users, "zoe"));
    try std.testing.expectEqual(@as(?usize, null), azg.user.findByName(users, "root"));
}

test "unit: discover sessions from a wayland-sessions directory" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "niri.desktop", .data = "[Desktop Entry]\nName=Niri\nExec=niri-session\nType=Application\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "hidden.desktop", .data = "[Desktop Entry]\nName=Hidden\nExec=x\nHidden=true\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "azrnos.desktop", .data = "[Desktop Entry]\nName=AZRNOS Desktop\nExec=azc --session --exec azs\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "quoted.desktop", .data = "[Desktop Entry]\nName=Quoted\nExec=\"/opt/my comp/start\" --flag %U\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "readme.txt", .data = "ignored" });
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_path = path_buf[0..try tmp.dir.realPath(io, &path_buf)];

    const sessions = try azg.session.discover(gpa, io, dir_path, true, "AZRNOS Desktop", "azc --session --exec azs");
    defer azg.session.freeSessions(gpa, sessions);
    try std.testing.expectEqual(@as(usize, 3), sessions.len);
    try std.testing.expect(sessions[0].builtin);
    try std.testing.expectEqualStrings("AZRNOS Desktop", sessions[0].name);
    try std.testing.expectEqualStrings("Niri", sessions[1].name);
    try std.testing.expectEqualStrings("Quoted", sessions[2].name);
    try std.testing.expectEqualStrings("/opt/my comp/start", sessions[2].argv[0]);
    try std.testing.expectEqual(@as(usize, 2), sessions[2].argv.len);

    const none = try azg.session.discover(gpa, io, "/nonexistent/wayland-sessions", false, "", "");
    defer azg.session.freeSessions(gpa, none);
    try std.testing.expectEqual(@as(usize, 0), none.len);
}

test "unit: config defaults and file loading" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "azg.conf", .data = "language = zh\nbackoff_base_ms = 250\n" });
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_path = path_buf[0..try tmp.dir.realPath(io, &path_buf)];
    const path = try std.fs.path.join(gpa, &.{ dir_path, "azg.conf" });
    defer gpa.free(path);
    var cfg = try azg.config.load(gpa, io, path);
    defer cfg.deinit(gpa);
    try std.testing.expectEqualStrings("zh", cfg.language);
    try std.testing.expectEqual(@as(u32, 250), cfg.backoff_base_ms);
    try std.testing.expectEqualStrings("azc --session --exec azs", cfg.azrnos_session_exec);
    try std.testing.expectError(error.FileNotFound, azg.config.load(gpa, io, "/nonexistent/azg.conf"));
}
