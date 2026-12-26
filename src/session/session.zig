//! Session discovery from freedesktop .desktop files in wayland-sessions dirs.
const std = @import("std");
const sys = @import("../sys.zig");

pub const Session = struct {
    id: []u8,
    name: []u8,
    argv: [][]u8,
    builtin: bool = false,
    /// Simplified Chinese name from Name[zh_CN] / Name[zh_Hans] / Name[zh], if any.
    name_zh: []u8 = &.{},
};

pub fn freeArgv(gpa: std.mem.Allocator, argv: []const []u8) void {
    for (argv) |a| gpa.free(a);
    gpa.free(argv);
}

pub fn freeSessions(gpa: std.mem.Allocator, sessions: []Session) void {
    for (sessions) |s| {
        gpa.free(s.id);
        gpa.free(s.name);
        if (s.name_zh.len > 0) gpa.free(s.name_zh);
        freeArgv(gpa, s.argv);
    }
    gpa.free(sessions);
}

fn isFieldCode(ch: u8) bool {
    return switch (ch) {
        'f', 'F', 'u', 'U', 'd', 'D', 'n', 'N', 'i', 'c', 'k', 'v', 'm' => true,
        else => false,
    };
}

/// Split a Desktop Entry Exec value into argv, honouring quoting and dropping field codes.
pub fn parseExec(gpa: std.mem.Allocator, exec: []const u8) ![][]u8 {
    var args: std.ArrayList([]u8) = .empty;
    errdefer {
        for (args.items) |a| gpa.free(a);
        args.deinit(gpa);
    }
    var cur: std.ArrayList(u8) = .empty;
    defer cur.deinit(gpa);
    var in_arg = false;
    var quoted = false;
    var i: usize = 0;
    while (i < exec.len) : (i += 1) {
        const ch = exec[i];
        if (quoted) {
            if (ch == '\\' and i + 1 < exec.len) {
                const nx = exec[i + 1];
                if (nx == '"' or nx == '\\' or nx == '$' or nx == '`') {
                    try cur.append(gpa, nx);
                    i += 1;
                    continue;
                }
            }
            if (ch == '"') {
                quoted = false;
                continue;
            }
            try cur.append(gpa, ch);
            continue;
        }
        switch (ch) {
            ' ', '\t' => {
                if (in_arg) {
                    try args.append(gpa, try cur.toOwnedSlice(gpa));
                    in_arg = false;
                }
            },
            '"' => {
                quoted = true;
                in_arg = true;
            },
            '\\' => {
                if (i + 1 < exec.len) {
                    i += 1;
                    try cur.append(gpa, exec[i]);
                    in_arg = true;
                }
            },
            '%' => {
                if (i + 1 < exec.len and exec[i + 1] == '%') {
                    try cur.append(gpa, '%');
                    i += 1;
                    in_arg = true;
                } else if (i + 1 < exec.len and isFieldCode(exec[i + 1])) {
                    i += 1;
                } else {
                    try cur.append(gpa, ch);
                    in_arg = true;
                }
            },
            else => {
                if (ch < 0x20 or ch == 0x7f) return error.InvalidExec;
                try cur.append(gpa, ch);
                in_arg = true;
            },
        }
    }
    if (quoted) return error.InvalidExec;
    if (in_arg) try args.append(gpa, try cur.toOwnedSlice(gpa));

    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |a| gpa.free(a);
        out.deinit(gpa);
    }
    for (args.items) |a| {
        if (a.len == 0) gpa.free(a) else try out.append(gpa, a);
    }
    args.deinit(gpa);
    args = .empty;
    if (out.items.len == 0) return error.InvalidExec;
    return out.toOwnedSlice(gpa);
}

fn unescapeValue(gpa: std.mem.Allocator, v: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < v.len) : (i += 1) {
        if (v[i] == '\\' and i + 1 < v.len) {
            i += 1;
            try out.append(gpa, switch (v[i]) {
                's' => ' ',
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                else => v[i],
            });
        } else try out.append(gpa, v[i]);
    }
    return out.toOwnedSlice(gpa);
}

fn truthy(v: []const u8) bool {
    return std.ascii.eqlIgnoreCase(v, "true") or std.mem.eql(u8, v, "1");
}

/// Parse a .desktop file. Returns null if the entry should not be listed.
pub fn parseDesktop(gpa: std.mem.Allocator, id: []const u8, content: []const u8) !?Session {
    var in_entry = false;
    var seen_group = false;
    var name: ?[]u8 = null;
    errdefer if (name) |n| gpa.free(n);
    var name_zh: ?[]u8 = null;
    var zh_score: u8 = 0;
    errdefer if (name_zh) |n| gpa.free(n);
    var exec: ?[]const u8 = null;
    var hidden = false;
    var no_display = false;
    var is_application = true;
    var try_exec: ?[]const u8 = null;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            if (seen_group and in_entry) break;
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            if (in_entry) seen_group = true;
            continue;
        }
        if (!in_entry) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const value = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.eql(u8, key, "Name")) {
            if (name) |n| gpa.free(n);
            name = try unescapeValue(gpa, value);
        } else if (std.mem.startsWith(u8, key, "Name[")) {
            const close = std.mem.indexOfScalar(u8, key, ']') orelse continue;
            const loc = key[5..close];
            const score: u8 = if (std.mem.startsWith(u8, loc, "zh_CN") or std.mem.startsWith(u8, loc, "zh_Hans")) 3 else if (std.mem.eql(u8, loc, "zh")) 2 else if (std.mem.startsWith(u8, loc, "zh")) 1 else 0;
            if (score > zh_score) {
                if (name_zh) |n| gpa.free(n);
                name_zh = try unescapeValue(gpa, value);
                zh_score = score;
            }
        } else if (std.mem.eql(u8, key, "Exec")) {
            exec = value;
        } else if (std.mem.eql(u8, key, "TryExec")) {
            try_exec = value;
        } else if (std.mem.eql(u8, key, "Hidden")) {
            hidden = truthy(value);
        } else if (std.mem.eql(u8, key, "NoDisplay")) {
            no_display = truthy(value);
        } else if (std.mem.eql(u8, key, "Type")) {
            is_application = std.mem.eql(u8, value, "Application");
        }
    }
    if (hidden or no_display or !is_application or exec == null) {
        if (name) |n| gpa.free(n);
        return null;
    }
    if (try_exec) |t| {
        if (std.fs.path.isAbsolute(t) and !sys.isExecutable(t)) {
            if (name) |n| gpa.free(n);
            return null;
        }
    }
    const argv = parseExec(gpa, exec.?) catch {
        if (name) |n| gpa.free(n);
        return null;
    };
    errdefer freeArgv(gpa, argv);
    const final_name = name orelse try gpa.dupe(u8, id);
    name = null;
    errdefer gpa.free(final_name);
    const zh_name: []u8 = name_zh orelse &.{};
    name_zh = null;
    return .{
        .id = try gpa.dupe(u8, id),
        .name = final_name,
        .name_zh = zh_name,
        .argv = argv,
    };
}

pub fn builtinAzrnos(gpa: std.mem.Allocator, name: []const u8, exec: []const u8) !Session {
    const argv = try parseExec(gpa, exec);
    errdefer freeArgv(gpa, argv);
    const n = try gpa.dupe(u8, name);
    errdefer gpa.free(n);
    return .{ .id = try gpa.dupe(u8, "azrnos"), .name = n, .argv = argv, .builtin = true };
}

fn lessThanName(_: void, a: Session, b: Session) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

/// Discover sessions from colon-separated directories. Optionally prepend the built-in AZRNOS Desktop entry.
pub fn discover(
    gpa: std.mem.Allocator,
    io: std.Io,
    dirs: []const u8,
    include_builtin: bool,
    builtin_name: []const u8,
    builtin_exec: []const u8,
) ![]Session {
    var list: std.ArrayList(Session) = .empty;
    errdefer {
        for (list.items) |s| {
            gpa.free(s.id);
            gpa.free(s.name);
            freeArgv(gpa, s.argv);
        }
        list.deinit(gpa);
    }
    if (include_builtin) {
        try list.append(gpa, try builtinAzrnos(gpa, builtin_name, builtin_exec));
    }
    var dir_it = std.mem.tokenizeScalar(u8, dirs, ':');
    while (dir_it.next()) |dir_path| {
        var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".desktop")) continue;
            if (entry.kind == .directory) continue;
            const content = dir.readFileAlloc(io, entry.name, gpa, .limited(1024 * 1024)) catch continue;
            defer gpa.free(content);
            const id = entry.name[0 .. entry.name.len - ".desktop".len];
            const parsed = parseDesktop(gpa, id, content) catch continue;
            const s = parsed orelse continue;
            var dup = false;
            for (list.items) |existing| {
                if (std.mem.eql(u8, existing.id, s.id)) dup = true;
                if (existing.builtin and std.mem.eql(u8, existing.name, s.name)) dup = true;
            }
            if (dup) {
                gpa.free(s.id);
                gpa.free(s.name);
                freeArgv(gpa, s.argv);
                continue;
            }
            try list.append(gpa, s);
        }
    }
    const start: usize = if (list.items.len > 0 and list.items[0].builtin) 1 else 0;
    if (list.items.len > start + 1) std.mem.sort(Session, list.items[start..], {}, lessThanName);
    return list.toOwnedSlice(gpa);
}

test "exec parsing with quotes and field codes" {
    const gpa = std.testing.allocator;
    const argv = try parseExec(gpa, "env FOO=1 \"/usr/bin/my compositor\" --flag %U");
    defer freeArgv(gpa, argv);
    try std.testing.expectEqual(@as(usize, 4), argv.len);
    try std.testing.expectEqualStrings("env", argv[0]);
    try std.testing.expectEqualStrings("/usr/bin/my compositor", argv[2]);
    try std.testing.expectEqualStrings("--flag", argv[3]);
    try std.testing.expectError(error.InvalidExec, parseExec(gpa, "\"unterminated"));
    try std.testing.expectError(error.InvalidExec, parseExec(gpa, "%f"));
}

test "desktop parsing" {
    const gpa = std.testing.allocator;
    const content =
        \\[Desktop Entry]
        \\Name=Niri
        \\Name[zh_CN]=Niri CN
        \\Comment=Scrollable
        \\Exec=niri-session %U
        \\Type=Application
        \\
        \\[Desktop Action x]
        \\Exec=evil
        \\Name=Evil
        \\Type=Application
    ;
    const s = (try parseDesktop(gpa, "niri", content)).?;
    defer {
        gpa.free(s.id);
        gpa.free(s.name);
        if (s.name_zh.len > 0) gpa.free(s.name_zh);
        freeArgv(gpa, s.argv);
    }
    try std.testing.expectEqualStrings("Niri", s.name);
    try std.testing.expectEqualStrings("Niri CN", s.name_zh);
    try std.testing.expectEqual(@as(usize, 1), s.argv.len);
    try std.testing.expectEqualStrings("niri-session", s.argv[0]);

    const hidden = try parseDesktop(gpa, "h", "[Desktop Entry]\nName=H\nExec=h\nNoDisplay=true\n");
    try std.testing.expect(hidden == null);
    const noexec = try parseDesktop(gpa, "h", "[Desktop Entry]\nName=H\n");
    try std.testing.expect(noexec == null);
}

/// Display name for a session in the Chinese greeter. The built-in AZRNOS
/// session and any "AZRNOS Desktop" entry are shown as "AZRNOS 桌面"; a
/// Chinese Name[zh_CN] from the desktop file wins when present.
pub fn displayNameZh(s: *const Session) []const u8 {
    if (s.name_zh.len > 0) return s.name_zh;
    if (s.builtin or std.ascii.eqlIgnoreCase(s.name, "AZRNOS Desktop") or std.ascii.eqlIgnoreCase(s.name, "AZRNOS")) return "AZRNOS 桌面";
    return s.name;
}

test "session names shown in Chinese" {
    var s = Session{ .id = @constCast("azrnos"), .name = @constCast("AZRNOS Desktop"), .argv = &.{}, .builtin = true };
    try std.testing.expectEqualStrings("AZRNOS 桌面", displayNameZh(&s));
    var n = Session{ .id = @constCast("niri"), .name = @constCast("Niri"), .argv = &.{} };
    try std.testing.expectEqualStrings("Niri", displayNameZh(&n));
    n.name_zh = @constCast("Niri 桌面");
    try std.testing.expectEqualStrings("Niri 桌面", displayNameZh(&n));
}
