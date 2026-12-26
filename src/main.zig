//! AZG - AZRNOS Greeter. Low-privilege Wayland login client for greetd.
const std = @import("std");

pub const sys = @import("sys.zig");
pub const user = @import("user/user.zig");
pub const session = @import("session/session.zig");
pub const config = @import("config/config.zig");
pub const protocol = @import("greetd/protocol.zig");
pub const secret = @import("greetd/secret.zig");
pub const client = @import("greetd/client.zig");
pub const auth = @import("greetd/auth.zig");
pub const mock = @import("greetd/mock.zig");
pub const power = @import("power/power.zig");
pub const canvas = @import("ui/canvas.zig");
pub const wl = @import("ui/wl.zig");
pub const app = @import("ui/app.zig");

pub const version = "0.2.1";
const help_text =
    \\AZG - AZRNOS Greeter - low-privilege Wayland login client for greetd
    \\
    \\Usage: azg [OPTIONS]
    \\
    \\Options:
    \\  -h, --help            Show this help
    \\  -V, --version         Show version
    \\  -c, --config <path>   Use configuration file <path>
    \\      --check           Check users, sessions, config and greetd socket; no display needed
    \\      --mock-greetd     Testing: talk to a built-in mock greetd (password: azrnos)
    \\                        unless GREETD_SOCK is already set
    \\      --exit-after <s>  Exit the UI after <s> seconds (testing)
    \\
    \\Environment:
    \\  GREETD_SOCK           greetd IPC socket (set by greetd)
    \\  WAYLAND_DISPLAY       Wayland compositor socket
    \\  AZG_EXIT_AFTER        Same as --exit-after
    \\
;

const Out = struct {
    file: std.Io.File,
    io: std.Io,

    fn print(self: Out, comptime fmt: []const u8, args: anytype) void {
        var buf: [4096]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
        sys.writeAll(self.file.handle, s) catch {};
    }
};

fn socketStatus(path: ?[]const u8) enum { unset, missing, ok } {
    const p = path orelse return .unset;
    const fd = sys.connectUnix(p) catch return .missing;
    _ = sys.close(fd);
    return .ok;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const out = Out{ .file = .stdout(), .io = io };
    const err_out = Out{ .file = .stderr(), .io = io };

    var config_path: ?[]const u8 = null;
    var do_check = false;
    var mock_mode = false;
    var exit_after: u64 = 0;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h")) {
            out.print("{s}", .{help_text});
            return;
        } else if (std.mem.eql(u8, a, "--version") or std.mem.eql(u8, a, "-V")) {
            out.print("azg {s} (AZRNOS Greeter)\n", .{version});
            return;
        } else if (std.mem.eql(u8, a, "--config") or std.mem.eql(u8, a, "-c")) {
            if (i + 1 >= args.len) {
                err_out.print("azg: --config requires a path\n", .{});
                std.process.exit(2);
            }
            i += 1;
            config_path = args[i];
        } else if (std.mem.startsWith(u8, a, "--config=")) {
            config_path = a["--config=".len..];
        } else if (std.mem.eql(u8, a, "--check")) {
            do_check = true;
        } else if (std.mem.eql(u8, a, "--mock-greetd")) {
            mock_mode = true;
        } else if (std.mem.eql(u8, a, "--exit-after")) {
            if (i + 1 >= args.len) std.process.exit(2);
            i += 1;
            exit_after = std.fmt.parseInt(u64, args[i], 10) catch 0;
        } else {
            err_out.print("azg: unknown option '{s}' (see --help)\n", .{a});
            std.process.exit(2);
        }
    }

    if (exit_after == 0) {
        if (init.environ_map.get("AZG_EXIT_AFTER")) |v| exit_after = std.fmt.parseInt(u64, v, 10) catch 0;
    }

    var cfg = config.load(gpa, io, config_path) catch |e| {
        err_out.print("azg: failed to load config: {t}\n", .{e});
        std.process.exit(1);
    };
    defer cfg.deinit(gpa);

    const users = user.discover(gpa, io, cfg.passwd_path, .{ .min_uid = cfg.min_uid }) catch |e| blk: {
        if (!do_check) {
            err_out.print("azg: warning: cannot read {s}: {t}\n", .{ cfg.passwd_path, e });
        }
        break :blk try gpa.alloc(user.User, 0);
    };
    defer user.freeUsers(gpa, users);

    const sessions = try session.discover(gpa, io, cfg.sessions_dirs, cfg.include_azrnos_session, cfg.azrnos_session_name, cfg.azrnos_session_exec);
    defer session.freeSessions(gpa, sessions);

    var greetd_sock: ?[]const u8 = init.environ_map.get("GREETD_SOCK");
    var mock_server: ?*mock.MockServer = null;
    defer if (mock_server) |m| m.deinit();
    var mock_path_buf: [108]u8 = undefined;
    if (mock_mode and greetd_sock == null) {
        const p = try std.fmt.bufPrint(&mock_path_buf, "/tmp/azg-mock-greetd-{d}.sock", .{sys.getuid()});
        mock_path_buf[p.len] = 0;
        mock_server = try mock.MockServer.start(gpa, p, "azrnos");
        greetd_sock = p;
    }

    if (do_check) {
        var problems: usize = 0;
        out.print("AZG {s} check\n", .{version});
        out.print("  config:        {s}\n", .{cfg.loaded_from orelse "defaults (no config file found)"});
        out.print("  users ({s}): {d}\n", .{ cfg.passwd_path, users.len });
        for (users) |u| out.print("    - {s} (uid {d}, {s})\n", .{ u.name, u.uid, u.shell });
        if (users.len == 0) problems += 1;
        out.print("  sessions:      {d}\n", .{sessions.len});
        for (sessions) |s| {
            const cmd = try std.mem.join(gpa, " ", s.argv);
            defer gpa.free(cmd);
            out.print("    - {s}: {s}{s}\n", .{ s.name, cmd, if (s.builtin) " [built-in]" else "" });
        }
        if (sessions.len == 0) problems += 1;
        switch (socketStatus(greetd_sock)) {
            .unset => out.print("  greetd socket: GREETD_SOCK not set (normal outside greetd)\n", .{}),
            .missing => {
                out.print("  greetd socket: {s} NOT reachable\n", .{greetd_sock.?});
                problems += 1;
            },
            .ok => out.print("  greetd socket: {s} reachable\n", .{greetd_sock.?}),
        }
        out.print("  system D-Bus:  {s}\n", .{if (power.logindAvailable()) "reachable (logind power actions possible)" else "not reachable (power buttons will report an error)"});
        out.print("  process uid:   {d}{s}\n", .{ sys.geteuid(), if (sys.geteuid() == 0) " (root: AZG should run as the unprivileged greeter user)" else "" });
        if (problems == 0) {
            out.print("result: OK\n", .{});
        } else {
            out.print("result: {d} problem(s)\n", .{problems});
            std.process.exit(1);
        }
        return;
    }

    if (sys.geteuid() == 0) {
        err_out.print("azg: refusing to run the login UI as root; configure greetd to run AZG as the 'greeter' user\n", .{});
        std.process.exit(1);
    }
    if (greetd_sock == null) {
        err_out.print("azg: warning: GREETD_SOCK is not set; login will fail (use --mock-greetd for testing)\n", .{});
    }
    if (mock_server != null) {
        err_out.print("azg: mock greetd active; the mock password is 'azrnos'\n", .{});
    }

    const code = app.run(gpa, users, sessions, cfg.default_user, .{
        .socket_path = greetd_sock,
        .prefer_layer_shell = cfg.use_layer_shell,
        .language_zh = std.mem.eql(u8, cfg.language, "zh"),
        .exit_after_ms = exit_after * 1000,
        .dump_ppm = init.environ_map.get("AZG_DUMP_PPM"),
    }) catch |e| {
        err_out.print("azg: UI failed: {t}\n", .{e});
        std.process.exit(1);
    };
    std.process.exit(code);
}

test {
    _ = user;
    _ = session;
    _ = config;
    _ = protocol;
    _ = secret;
    _ = client;
    _ = auth;
    _ = mock;
    _ = power;
    _ = canvas;
    _ = wl;
    _ = app;
}
