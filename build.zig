const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const libc = b.addTranslateC(.{
        .root_source_file = b.path("src/os.h"),
        .target = target,
        .optimize = optimize,
    });
    const c = libc.createModule();
    const core = b.addModule("droid", .{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = c }},
    });

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/session.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "droid", .module = core },
                .{ .name = "c", .module = c },
            },
        }),
    });
    b.default_step.dependOn(&tests.step);
    b.step("test", "Run the PTY integration tests").dependOn(&b.addRunArtifact(tests).step);
}
