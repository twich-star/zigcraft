const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const lib_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zigcraft", .module = lib_mod },
        },
    });

    const exe = b.addExecutable(.{
        .name = "zigcraft",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());

    const run_step = b.step("run", "Run the zigcraft CLI");
    run_step.dependOn(&run_cmd.step);

    const launcher_mod = b.createModule(.{
        .root_source_file = b.path("launcher/src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const launcher_exe = b.addExecutable(.{
        .name = "zigcraft-launcher",
        .root_module = launcher_mod,
    });
    b.installArtifact(launcher_exe);

    const lib_tests = b.addTest(.{
        .root_module = lib_mod,
    });
    const run_lib_tests = b.addRunArtifact(lib_tests);

    const exe_tests = b.addTest(.{
        .root_module = exe_mod,
    });
    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run unit tests (offline, no Minecraft files needed)");
    test_step.dependOn(&run_lib_tests.step);
    test_step.dependOn(&run_exe_tests.step);
}
