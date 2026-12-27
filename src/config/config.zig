//! Simple key = value configuration for AZG and AZGD.
const std = @import("std");
const protocol = @import("../ipc/protocol.zig");

pub const default_paths = [_][]const u8{ "/etc/azg/azg.conf", "/etc/azg/config" };

pub const Config = struct {
    passwd_path: []u8,
    sessions_dirs: []u8,
    include_azrnos_session: bool = true,
    azrnos_session_name: []u8,
    azrnos_session_exec: []u8,
    default_user: []u8,
    min_uid: u32 = 1000,
    /// Prefer wlr-layer-shell when the compositor offers it.
    use_layer_shell: bool = true,
    /// Base backoff after a failed login, milliseconds (doubles per failure).
    backoff_base_ms: u32 = 1000,
    backoff_max_ms: u32 = 30000,
    /// UI language: "zh" (Simplified Chinese) or "en".
    language: []u8,
    /// Daemon (azgd) settings.
    greeter_user: []u8,
    greeter_command: []u8,
    vt: u8 = 1,
    socket_path: []u8,
    loaded_from: ?[]u8 = null,

    pub fn defaults(gpa: std.mem.Allocator) !Config {
        var c: Config = undefined;
        c.passwd_path = try gpa.dupe(u8, "/etc/passwd");
        errdefer gpa.free(c.passwd_path);
        c.sessions_dirs = try gpa.dupe(u8, "/usr/local/share/wayland-sessions:/usr/share/wayland-sessions");
        errdefer gpa.free(c.sessions_dirs);
        c.include_azrnos_session = true;
        c.azrnos_session_name = try gpa.dupe(u8, "AZRNOS 桌面");
        errdefer gpa.free(c.azrnos_session_name);
        c.azrnos_session_exec = try gpa.dupe(u8, "azc --session --exec azs");
        errdefer gpa.free(c.azrnos_session_exec);
        c.default_user = try gpa.dupe(u8, "");
        errdefer gpa.free(c.default_user);
        c.min_uid = 1000;
        c.use_layer_shell = true;
        c.backoff_base_ms = 1000;
        c.backoff_max_ms = 30000;
        c.language = try gpa.dupe(u8, "zh");
        errdefer gpa.free(c.language);
        c.greeter_user = try gpa.dupe(u8, "greeter");
        errdefer gpa.free(c.greeter_user);
        c.greeter_command = try gpa.dupe(u8, "azc --greeter --exec azg");
        errdefer gpa.free(c.greeter_command);
        c.vt = 1;
        c.socket_path = try gpa.dupe(u8, protocol.default_socket_path);
        c.loaded_from = null;
        return c;
    }

    pub fn deinit(self: *Config, gpa: std.mem.Allocator) void {
        gpa.free(self.passwd_path);
        gpa.free(self.sessions_dirs);
        gpa.free(self.azrnos_session_name);
        gpa.free(self.azrnos_session_exec);
        gpa.free(self.default_user);
        gpa.free(self.language);
        gpa.free(self.greeter_user);
        gpa.free(self.greeter_command);
        gpa.free(self.socket_path);
        if (self.loaded_from) |p| gpa.free(p);
        self.* = undefined;
    }

    fn setStr(gpa: std.mem.Allocator, field: *[]u8, value: []const u8) !void {
        const n = try gpa.dupe(u8, value);
        gpa.free(field.*);
        field.* = n;
    }

    fn parseBool(v: []const u8) !bool {
        if (std.ascii.eqlIgnoreCase(v, "true") or std.mem.eql(u8, v, "1") or std.ascii.eqlIgnoreCase(v, "yes")) return true;
        if (std.ascii.eqlIgnoreCase(v, "false") or std.mem.eql(u8, v, "0") or std.ascii.eqlIgnoreCase(v, "no")) return false;
        return error.InvalidConfigValue;
    }

    /// Apply key=value lines. Unknown keys are errors (strict).
    pub fn apply(self: *Config, gpa: std.mem.Allocator, content: []const u8) !void {
        var lines = std.mem.splitScalar(u8, content, '\n');
        while (lines.next()) |raw| {
            var line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidConfigLine;
            const key = std.mem.trim(u8, line[0..eq], " \t");
            var value = std.mem.trim(u8, line[eq + 1 ..], " \t");
            if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') value = value[1 .. value.len - 1];
            line = line;
            if (std.mem.eql(u8, key, "passwd_path")) {
                if (!std.fs.path.isAbsolute(value)) return error.InvalidConfigValue;
                try setStr(gpa, &self.passwd_path, value);
            } else if (std.mem.eql(u8, key, "sessions_dirs")) {
                try setStr(gpa, &self.sessions_dirs, value);
            } else if (std.mem.eql(u8, key, "include_azrnos_session")) {
                self.include_azrnos_session = try parseBool(value);
            } else if (std.mem.eql(u8, key, "azrnos_session_name")) {
                if (value.len == 0 or value.len > 64) return error.InvalidConfigValue;
                try setStr(gpa, &self.azrnos_session_name, value);
            } else if (std.mem.eql(u8, key, "azrnos_session_exec")) {
                if (value.len == 0) return error.InvalidConfigValue;
                try setStr(gpa, &self.azrnos_session_exec, value);
            } else if (std.mem.eql(u8, key, "default_user")) {
                try setStr(gpa, &self.default_user, value);
            } else if (std.mem.eql(u8, key, "min_uid")) {
                self.min_uid = std.fmt.parseInt(u32, value, 10) catch return error.InvalidConfigValue;
            } else if (std.mem.eql(u8, key, "use_layer_shell")) {
                self.use_layer_shell = try parseBool(value);
            } else if (std.mem.eql(u8, key, "backoff_base_ms")) {
                self.backoff_base_ms = std.fmt.parseInt(u32, value, 10) catch return error.InvalidConfigValue;
            } else if (std.mem.eql(u8, key, "backoff_max_ms")) {
                self.backoff_max_ms = std.fmt.parseInt(u32, value, 10) catch return error.InvalidConfigValue;
            } else if (std.mem.eql(u8, key, "language")) {
                if (!std.mem.eql(u8, value, "en") and !std.mem.eql(u8, value, "zh")) return error.InvalidConfigValue;
                try setStr(gpa, &self.language, value);
            } else if (std.mem.eql(u8, key, "greeter_user")) {
                if (value.len == 0 or value.len > 32) return error.InvalidConfigValue;
                try setStr(gpa, &self.greeter_user, value);
            } else if (std.mem.eql(u8, key, "greeter_command")) {
                if (value.len == 0) return error.InvalidConfigValue;
                try setStr(gpa, &self.greeter_command, value);
            } else if (std.mem.eql(u8, key, "vt")) {
                const v = std.fmt.parseInt(u8, value, 10) catch return error.InvalidConfigValue;
                if (v < 1 or v > 12) return error.InvalidConfigValue;
                self.vt = v;
            } else if (std.mem.eql(u8, key, "socket_path")) {
                if (!std.fs.path.isAbsolute(value)) return error.InvalidConfigValue;
                try setStr(gpa, &self.socket_path, value);
            } else return error.UnknownConfigKey;
        }
    }
};

/// Load config. If `explicit` is given it must exist; otherwise default paths are tried.
pub fn load(gpa: std.mem.Allocator, io: std.Io, explicit: ?[]const u8) !Config {
    var cfg = try Config.defaults(gpa);
    errdefer cfg.deinit(gpa);
    if (explicit) |p| {
        const content = try std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(1024 * 1024));
        defer gpa.free(content);
        try cfg.apply(gpa, content);
        cfg.loaded_from = try gpa.dupe(u8, p);
        return cfg;
    }
    for (default_paths) |p| {
        const content = std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(1024 * 1024)) catch continue;
        defer gpa.free(content);
        try cfg.apply(gpa, content);
        cfg.loaded_from = try gpa.dupe(u8, p);
        break;
    }
    return cfg;
}

test "config parsing" {
    const gpa = std.testing.allocator;
    var cfg = try Config.defaults(gpa);
    defer cfg.deinit(gpa);
    try cfg.apply(gpa,
        \\# comment
        \\include_azrnos_session = false
        \\azrnos_session_exec = "azc --session --debug"
        \\language=zh
        \\min_uid = 500
        \\greeter_user = azg
        \\greeter_command = "azc --greeter --exec azg"
        \\vt = 2
        \\socket_path = /run/azgd/custom.sock
    );
    try std.testing.expect(!cfg.include_azrnos_session);
    try std.testing.expectEqualStrings("azc --session --debug", cfg.azrnos_session_exec);
    try std.testing.expectEqualStrings("zh", cfg.language);
    try std.testing.expectEqual(@as(u32, 500), cfg.min_uid);
    try std.testing.expectEqualStrings("azg", cfg.greeter_user);
    try std.testing.expectEqual(@as(u8, 2), cfg.vt);
    try std.testing.expectEqualStrings("/run/azgd/custom.sock", cfg.socket_path);
    try std.testing.expectError(error.UnknownConfigKey, cfg.apply(gpa, "password = hunter2\n"));
    try std.testing.expectError(error.InvalidConfigValue, cfg.apply(gpa, "language = fr\n"));
    try std.testing.expectError(error.InvalidConfigValue, cfg.apply(gpa, "vt = 0\n"));
    try std.testing.expectError(error.InvalidConfigValue, cfg.apply(gpa, "socket_path = relative.sock\n"));
    try std.testing.expectError(error.InvalidConfigLine, cfg.apply(gpa, "nonsense\n"));
}
