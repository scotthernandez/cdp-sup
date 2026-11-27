const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const httpz = b.dependency("httpz", .{
        .target = target,
        .optimize = optimize,
    });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "httpz", .module = httpz.module("httpz") },
        },
    });

    exe_mod.addIncludePath(b.path("vendor/quickjs"));
    exe_mod.addCSourceFiles(.{
        .root = b.path("vendor/quickjs"),
        .files = &.{
            "quickjs.c",
            "cutils.c",
            "libregexp.c",
            "libunicode.c",
            "dtoa.c",
            "quickjs_wrappers.c",
        },
        .flags = &.{
            "-std=gnu99",
            "-D_GNU_SOURCE",
            "-DCONFIG_VERSION=\"2024-01-13\"",
            "-fno-sanitize=all",
        },
    });
    exe_mod.link_libc = true;
    if (target.result.os.tag == .windows) {
        exe_mod.linkSystemLibrary("ws2_32", .{});
    }

    const exe = b.addExecutable(.{
        .name = "cdp-sup",
        .root_module = exe_mod,
    });

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // Unit tests
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "httpz", .module = httpz.module("httpz") },
        },
    });

    test_mod.addIncludePath(b.path("vendor/quickjs"));
    test_mod.addCSourceFiles(.{
        .root = b.path("vendor/quickjs"),
        .files = &.{
            "quickjs.c",
            "cutils.c",
            "libregexp.c",
            "libunicode.c",
            "dtoa.c",
            "quickjs_wrappers.c",
        },
        .flags = &.{
            "-std=gnu99",
            "-D_GNU_SOURCE",
            "-DCONFIG_VERSION=\"2024-01-13\"",
            "-fno-sanitize=all",
        },
    });
    test_mod.link_libc = true;
    if (target.result.os.tag == .windows) {
        test_mod.linkSystemLibrary("ws2_32", .{});
    }

    const unit_tests = b.addTest(.{
        .root_module = test_mod,
    });

    const test_exe = b.addInstallArtifact(unit_tests, .{});
    const build_test_step = b.step("build-test", "Build unit test binary");
    build_test_step.dependOn(&test_exe.step);

    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);
}
