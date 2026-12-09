const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = .{
        .os_tag = .macos,
        .os_version_min = .{ .semver = .{ .major = 14, .minor = 0, .patch = 0 } },
    } });
    const optimize = b.standardOptimizeOption(.{});

    const libc = b.addTranslateC(.{
        .root_source_file = b.path("src/os.h"),
        .target = target,
        .optimize = optimize,
    });
    const sdk = std.mem.trimEnd(u8, b.run(&.{ "xcrun", "--sdk", "macosx", "--show-sdk-path" }), "\r\n");
    libc.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr", "include" }) });
    const c = libc.createModule();
    const core = b.addModule("droid", .{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = c }},
    });

    core.addFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System", "Library", "Frameworks" }) });
    core.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr", "lib" }) });
    core.linkFramework("CoreFoundation", .{});

    const bridge = b.addObject(.{
        .name = "droid",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/Panel.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "droid", .module = core },
                .{ .name = "c", .module = c },
            },
        }),
    });
    const desktop = b.addSystemCommand(&.{"sh"});
    desktop.addFileArg(b.path("macos/build.sh"));
    desktop.addArtifactArg(bridge);
    desktop.addDirectoryArg(b.path("macos"));
    desktop.addDirectoryArg(b.path("include"));
    desktop.addArg(@tagName(target.result.cpu.arch));
    const bundle = desktop.addOutputDirectoryArg("Droid.app");
    for ([_][]const u8{
        "macos/Info.plist",
        "macos/Resources/Droid.icns",
        "macos/Resources/Themes/ghostty-themes.tgz",
        "macos/Resources/Themes/LICENSE",
        "include/droid.h",
    }) |path| desktop.addFileInput(b.path(path));
    for ([_][]const u8{
        "macos/Sources/main.swift",
        "macos/Sources/TerminalSession.swift",
        "macos/Sources/TerminalView.swift",
        "macos/Sources/Theme.swift",
        "macos/Sources/ThemePicker.swift",
    }) |path| desktop.addFileArg(b.path(path));

    const install_app = b.addInstallDirectory(.{
        .source_dir = bundle,
        .install_dir = .prefix,
        .install_subdir = "Droid.app",
    });
    b.step("app", "Build the native macOS application").dependOn(&install_app.step);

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
