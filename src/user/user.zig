//! Login user discovery from /etc/passwd.
const std = @import("std");

pub const User = struct {
    name: []u8,
    uid: u32,
    gecos: []u8,
    home: []u8,
    shell: []u8,

    pub fn displayName(self: User) []const u8 {
        const comma = std.mem.indexOfScalar(u8, self.gecos, ',') orelse self.gecos.len;
        const full = std.mem.trim(u8, self.gecos[0..comma], " \t");
        return if (full.len > 0) full else self.name;
    }
};

pub const Options = struct {
    min_uid: u32 = 1000,
    max_uid: u32 = 65534, // exclusive
};

pub fn isLoginShell(shell: []const u8) bool {
    if (shell.len == 0) return false;
    const base = std.fs.path.basename(shell);
    const bad = [_][]const u8{ "nologin", "false", "sync", "halt", "shutdown" };
    for (bad) |b| if (std.mem.eql(u8, base, b)) return false;
    return std.mem.startsWith(u8, shell, "/");
}

pub fn isValidUsername(name: []const u8) bool {
    if (name.len == 0 or name.len > 32) return false;
    const first = name[0];
    if (!(std.ascii.isAlphabetic(first) or first == '_')) return false;
    for (name) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == '.')) return false;
    }
    if (name[name.len - 1] == '.') return false;
    return true;
}

pub fn freeUsers(gpa: std.mem.Allocator, users: []User) void {
    for (users) |u| {
        gpa.free(u.name);
        gpa.free(u.gecos);
        gpa.free(u.home);
        gpa.free(u.shell);
    }
    gpa.free(users);
}

/// Parse passwd(5) content. Caller owns result (freeUsers).
pub fn parsePasswd(gpa: std.mem.Allocator, content: []const u8, opts: Options) ![]User {
    var list: std.ArrayList(User) = .empty;
    errdefer {
        for (list.items) |u| {
            gpa.free(u.name);
            gpa.free(u.gecos);
            gpa.free(u.home);
            gpa.free(u.shell);
        }
        list.deinit(gpa);
    }
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var fields: [7][]const u8 = undefined;
        var it = std.mem.splitScalar(u8, line, ':');
        var n: usize = 0;
        while (it.next()) |f| {
            if (n < 7) fields[n] = f;
            n += 1;
        }
        if (n != 7) continue;
        const uid = std.fmt.parseInt(u32, fields[2], 10) catch continue;
        if (uid < opts.min_uid or uid >= opts.max_uid) continue;
        if (!isValidUsername(fields[0])) continue;
        if (!isLoginShell(fields[6])) continue;
        var dup = false;
        for (list.items) |u| {
            if (std.mem.eql(u8, u.name, fields[0])) dup = true;
        }
        if (dup) continue;
        const name = try gpa.dupe(u8, fields[0]);
        errdefer gpa.free(name);
        const gecos = try gpa.dupe(u8, fields[4]);
        errdefer gpa.free(gecos);
        const home = try gpa.dupe(u8, fields[5]);
        errdefer gpa.free(home);
        const shell = try gpa.dupe(u8, fields[6]);
        errdefer gpa.free(shell);
        try list.append(gpa, .{ .name = name, .uid = uid, .gecos = gecos, .home = home, .shell = shell });
    }
    std.mem.sort(User, list.items, {}, struct {
        fn lt(_: void, a: User, b: User) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lt);
    return list.toOwnedSlice(gpa);
}

pub fn discover(gpa: std.mem.Allocator, io: std.Io, path: []const u8, opts: Options) ![]User {
    const content = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(content);
    return parsePasswd(gpa, content, opts);
}

pub fn findByName(users: []const User, name: []const u8) ?usize {
    for (users, 0..) |u, i| if (std.mem.eql(u8, u.name, name)) return i;
    return null;
}

test "passwd parsing filters system users and nologin shells" {
    const gpa = std.testing.allocator;
    const content =
        \\root:x:0:0:root:/root:/bin/bash
        \\daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin
        \\alice:x:1000:1000:Alice Wang,,,:/home/alice:/bin/bash
        \\bob:x:1001:1001:Bob:/home/bob:/usr/bin/zsh
        \\svc:x:1002:1002::/home/svc:/usr/sbin/nologin
        \\nobody:x:65534:65534:nobody:/:/usr/sbin/nologin
        \\carol:x:1003:1003::/home/carol:/bin/false
        \\dave:x:1004:1004::/home/dave:
        \\eve;rm:x:1005:1005::/home/eve:/bin/sh
        \\malformed line
        \\frank:x:abc:1006::/home/frank:/bin/sh
        \\sand:x:999:999::/home/box:/usr/sbin/nologin
    ;
    const users = try parsePasswd(gpa, content, .{});
    defer freeUsers(gpa, users);
    try std.testing.expectEqual(@as(usize, 2), users.len);
    try std.testing.expectEqualStrings("alice", users[0].name);
    try std.testing.expectEqualStrings("Alice Wang", users[0].displayName());
    try std.testing.expectEqualStrings("bob", users[1].name);
    try std.testing.expectEqualStrings("Bob", users[1].displayName());
}

test "username validation" {
    try std.testing.expect(isValidUsername("akylos"));
    try std.testing.expect(isValidUsername("_svc-1.x"));
    try std.testing.expect(!isValidUsername(""));
    try std.testing.expect(!isValidUsername("-rf"));
    try std.testing.expect(!isValidUsername("a b"));
    try std.testing.expect(!isValidUsername("a;b"));
    try std.testing.expect(!isValidUsername("a/b"));
    try std.testing.expect(!isValidUsername("$(id)"));
}
