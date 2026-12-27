const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // ---- azg (low-privilege Wayland login UI) ----
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // Generate Wayland protocol glue from the bundled XML files (offline build).
    const protocols = [_][]const u8{ "xdg-shell", "wlr-layer-shell-unstable-v1" };
    inline for (protocols) |name| {
        const xml = b.path("protocols/" ++ name ++ ".xml");

        const header_cmd = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
        header_cmd.addFileArg(xml);
        const header = header_cmd.addOutputFileArg(name ++ "-client-protocol.h");
        mod.addIncludePath(header.dirname());

        const code_cmd = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
        code_cmd.addFileArg(xml);
        const code = code_cmd.addOutputFileArg(name ++ "-protocol.c");
        mod.addCSourceFile(.{ .file = code, .flags = &.{"-std=c99"} });
    }

    mod.addIncludePath(.{ .cwd_relative = "/usr/include/dbus-1.0" });
    mod.addIncludePath(.{ .cwd_relative = "/usr/lib/dbus-1.0/include" });
    mod.addIncludePath(.{ .cwd_relative = "/usr/lib/x86_64-linux-gnu/dbus-1.0/include" });
    mod.addIncludePath(.{ .cwd_relative = "/usr/lib64/dbus-1.0/include" });
    mod.addIncludePath(.{ .cwd_relative = "/usr/include/freetype2" });

    mod.addCSourceFile(.{ .file = b.path("src/ui/wl_shim.c"), .flags = &.{ "-std=c99", "-D_GNU_SOURCE" } });
    mod.addCSourceFile(.{ .file = b.path("src/ui/text_shim.c"), .flags = &.{ "-std=c99", "-D_GNU_SOURCE" } });

    const libs = [_][]const u8{ "wayland-client", "xkbcommon", "freetype", "fontconfig", "dbus-1" };
    for (libs) |lib| mod.linkSystemLibrary(lib, .{});

    const exe = b.addExecutable(.{ .name = "azg", .root_module = mod });
    b.installArtifact(exe);

    // ---- azgd (native Zig PAM login daemon) ----
    const daemon_mod = b.createModule(.{
        .root_source_file = b.path("src/azgd.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const daemon_exe = b.addExecutable(.{ .name = "azgd", .root_module = daemon_mod });
    b.installArtifact(daemon_exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run AZG");
    run_step.dependOn(&run_cmd.step);

    const test_step = b.step("test", "Run unit, security and integration tests");

    const unit_tests = b.addTest(.{ .root_module = mod });
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);

    const daemon_tests = b.addTest(.{ .root_module = daemon_mod });
    test_step.dependOn(&b.addRunArtifact(daemon_tests).step);

    const suites = [_][]const u8{
        "tests/unit/tests.zig",
        "tests/security/tests.zig",
        "tests/integration/tests.zig",
    };
    for (suites) |suite| {
        const tmod = b.createModule(.{
            .root_source_file = b.path(suite),
            .target = target,
            .optimize = optimize,
        });
        tmod.addImport("azg", mod);
        const t = b.addTest(.{ .root_module = tmod });
        test_step.dependOn(&b.addRunArtifact(t).step);
    }
}
