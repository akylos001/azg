//! AZGD - AZRNOS Native Login Daemon.
//! Minimal, root-owned PAM login manager for AZG + AZC + AZS.
const std = @import("std");
pub const sys = @import("sys.zig");
pub const config = @import("config/config.zig");
pub const user = @import("user/user.zig");
pub const session = @import("session/session.zig");
pub const protocol = @import("ipc/protocol.zig");
pub const client = @import("ipc/client.zig");
pub const pam = @import("daemon/pam.zig");
pub const daemon_session = @import("daemon/session.zig");
pub const server = @import("daemon/server.zig");

pub const version = "0.3.0";

const usage =
    \\AZGD - AZRNOS Login Daemon (native Zig PAM session manager)
    \\
    \\Usage: azgd [options]
    \\
    \\Options:
    \\  -c, --config <path>   Configuration file (default: /etc/azg/azg.conf)
    \\      --check           Validate config, PAM library, /etc/pam.d/azg and greeter user
    \\  -v, --version         Print version
    \\  -h, --help            Show this help
    \\
;

var stop_requested = std.atomic.Value(bool).init(false);

fn handleSignal(_: c_int) callconv(.c) void {
    stop_requested.store(true, .seq_cst);
}

fn logMsg(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "azgd: " ++ fmt ++ "\n", args) catch return;
    _ = sys.write(2, line.ptr, line.len);
}

fn writeOut(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, fmt, args) catch return;
    _ = sys.write(1, line.ptr, line.len);
}

fn greeterAlive(ctx: ?*anyopaque) bool {
    const pid_ptr: *const std.posix.pid_t = @ptrCast(@alignCast(ctx orelse return false));
    return daemon_session.isAlive(pid_ptr.*);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    sys.ignoreSigpipe();

    var config_path: ?[]const u8 = null;
    var check_mode = false;

    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.next();
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help")) {
            writeOut("{s}", .{usage});
            return;
        } else if (std.mem.eql(u8, a, "-v") or std.mem.eql(u8, a, "--version")) {
            writeOut("azgd {s} (AZRNOS Login Daemon)\n", .{version});
            return;
        } else if (std.mem.eql(u8, a, "--check")) {
            check_mode = true;
        } else if (std.mem.eql(u8, a, "-c") or std.mem.eql(u8, a, "--config")) {
            config_path = args.next() orelse {
                logMsg("missing argument for {s}", .{a});
                std.process.exit(2);
            };
        } else {
            logMsg("unknown option '{s}' (try --help)", .{a});
            std.process.exit(2);
        }
    }

    var cfg = config.load(gpa, io, config_path) catch |e| {
        logMsg("failed to load configuration: {t}", .{e});
        std.process.exit(1);
    };
    defer cfg.deinit(gpa);

    if (check_mode) {
        var problems: u32 = 0;
        writeOut("azgd {s} self-check\n", .{version});
        writeOut("  config:          {s}\n", .{cfg.loaded_from orelse "built-in defaults"});
        writeOut("  socket_path:     {s}\n", .{cfg.socket_path});
        writeOut("  vt:              tty{d}\n", .{cfg.vt});
        writeOut("  greeter_user:    {s}\n", .{cfg.greeter_user});
        writeOut("  greeter_command: {s}\n", .{cfg.greeter_command});

        if (pam.LibPam.open()) |lib_val| {
            var lib = lib_val;
            lib.close();
            writeOut("  libpam.so.0:     OK\n", .{});
        } else |e| {
            writeOut("  libpam.so.0:     MISSING ({t})\n", .{e});
            problems += 1;
        }

        const pam_conf_ok = sys.access("/etc/pam.d/azg", 0) == 0;
        writeOut("  /etc/pam.d/azg:  {s}\n", .{if (pam_conf_ok) "present" else "NOT found (install packaging/pam.d/azg)"});

        if (daemon_session.lookupUser(gpa, cfg.greeter_user)) |u_val| {
            var u = u_val;
            writeOut("  greeter uid/gid: {d}:{d}\n", .{ u.uid, u.gid });
            u.deinit(gpa);
        } else |_| {
            writeOut("  greeter user:    '{s}' NOT found in /etc/passwd\n", .{cfg.greeter_user});
        }

        if (problems == 0) {
            writeOut("result: OK\n", .{});
        } else {
            writeOut("result: {d} problem(s)\n", .{problems});
            std.process.exit(1);
        }
        return;
    }

    if (sys.geteuid() != 0) {
        logMsg("must run as root (managed by systemd azg.service)", .{});
        std.process.exit(1);
    }

    _ = sys.signal(sys.SIGTERM, @intFromPtr(&handleSignal));
    _ = sys.signal(sys.SIGINT, @intFromPtr(&handleSignal));

    var libpam = pam.LibPam.open() catch |e| {
        logMsg("failed to load libpam.so.0: {t}", .{e});
        std.process.exit(1);
    };
    defer libpam.close();

    var greeter_u = daemon_session.lookupUser(gpa, cfg.greeter_user) catch {
        logMsg("greeter user '{s}' not found; create it with useradd -r -M -s /usr/bin/nologin -G video,input {s}", .{ cfg.greeter_user, cfg.greeter_user });
        std.process.exit(1);
    };
    defer greeter_u.deinit(gpa);

    const greeter_argv = session.parseExec(gpa, cfg.greeter_command) catch |e| {
        logMsg("invalid greeter_command '{s}': {t}", .{ cfg.greeter_command, e });
        std.process.exit(1);
    };
    defer {
        for (greeter_argv) |a| gpa.free(a);
        gpa.free(greeter_argv);
    }
    if (greeter_argv.len == 0) {
        logMsg("greeter_command is empty", .{});
        std.process.exit(1);
    }

    var tty_buf: [24]u8 = undefined;
    const tty_name = std.fmt.bufPrintSentinel(&tty_buf, "tty{d}", .{cfg.vt}, 0) catch "tty1";
    const greeter_user_z = try gpa.dupeSentinel(u8, cfg.greeter_user, 0);
    defer gpa.free(greeter_user_z);

    logMsg("starting AZRNOS login daemon v{s} on {s} (socket {s})", .{ version, tty_name, cfg.socket_path });

    while (!stop_requested.load(.seq_cst)) {
        // 1. Open greeter PAM session so systemd-logind grants DRM/input on the VT.
        var greeter_pam = pam.openGreeterSession(&libpam, "azg", greeter_user_z.ptr, tty_name.ptr, cfg.vt) catch |e| {
            logMsg("failed to open greeter PAM session: {t}; retrying in 2s", .{e});
            sys.sleepMs(2000);
            continue;
        };

        // 2. Bind private IPC socket (0660, owned by greeter user).
        var srv = server.Server.bind(gpa, cfg.socket_path, greeter_u.uid, greeter_u.gid) catch |e| {
            logMsg("failed to bind {s}: {t}; retrying in 2s", .{ cfg.socket_path, e });
            greeter_pam.close();
            sys.sleepMs(2000);
            continue;
        };

        // 3. Spawn greeter compositor + UI (e.g. azc --greeter --exec azg).
        const greeter_pam_env = greeter_pam.getEnvList();
        const greeter_pid = daemon_session.spawn(gpa, .{
            .user = &greeter_u,
            .cmd = greeter_argv,
            .pam_env = greeter_pam_env,
            .vt = cfg.vt,
            .is_greeter = true,
            .socket_path = cfg.socket_path,
        }) catch |e| {
            if (greeter_pam_env) |l| pam.Session.freeEnvList(l);
            logMsg("failed to spawn greeter: {t}; retrying in 2s", .{e});
            srv.deinit();
            greeter_pam.close();
            sys.sleepMs(2000);
            continue;
        };
        if (greeter_pam_env) |l| pam.Session.freeEnvList(l);
        logMsg("spawned greeter pid={d} as {s}", .{ greeter_pid, cfg.greeter_user });

        // 4. Serve IPC until user authenticates and requests start_session, or greeter exits.
        var pam_ctx = server.PamAuthContext{
            .lib = &libpam,
            .service = "azg",
            .tty_name = tty_name.ptr,
            .vt = cfg.vt,
        };
        var gpid = greeter_pid;
        const start_req = srv.serveUntilStart(
            pam_ctx.authenticator(),
            &stop_requested,
            &gpid,
            greeterAlive,
        ) catch |e| blk: {
            logMsg("IPC server error: {t}", .{e});
            break :blk null;
        };

        // 5. Cleanly tear down IPC socket, greeter process, and greeter PAM session.
        srv.deinit();
        daemon_session.terminateAndWait(greeter_pid, 3000);
        greeter_pam.close();

        // 6. Launch authenticated user session if requested.
        if (start_req) |req_val| {
            var req = req_val;
            defer req.deinit(gpa);

            var target_user = daemon_session.lookupUser(gpa, req.username) catch {
                logMsg("authenticated user '{s}' disappeared from passwd", .{req.username});
                continue;
            };
            defer target_user.deinit(gpa);

            const cmd_slices = try req.cmdSlices(gpa);
            defer gpa.free(cmd_slices);
            const env_slices = try req.envSlices(gpa);
            defer gpa.free(env_slices);

            const user_pam_env = if (req.pam_session) |*ps| ps.getEnvList() else null;
            defer if (user_pam_env) |l| pam.Session.freeEnvList(l);

            const user_pid = daemon_session.spawn(gpa, .{
                .user = &target_user,
                .cmd = cmd_slices,
                .extra_env = env_slices,
                .pam_env = user_pam_env,
                .vt = cfg.vt,
                .is_greeter = false,
            }) catch |e| {
                logMsg("failed to spawn session for '{s}': {t}", .{ req.username, e });
                continue;
            };

            logMsg("started session pid={d} for user '{s}'", .{ user_pid, req.username });
            daemon_session.waitUntilExit(user_pid, &stop_requested);
            logMsg("session pid={d} for user '{s}' exited", .{ user_pid, req.username });
        } else if (!stop_requested.load(.seq_cst)) {
            logMsg("greeter exited without starting a session; respawning in 1s", .{});
            sys.sleepMs(1000);
        }
    }

    logMsg("shutting down cleanly", .{});
}

test {
    _ = pam;
    _ = daemon_session;
    _ = server;
}
