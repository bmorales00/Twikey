const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The version, from build.zig.zon, for `twikey --version`. Importing
    // the file needs its whole shape spelled out.
    const zon: struct {
        name: @EnumLiteral(),
        version: []const u8,
        fingerprint: u64,
        minimum_zig_version: []const u8,
        dependencies: struct {},
        paths: []const []const u8,
    } = @import("build.zig.zon");
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", zon.version);

    // Wayland protocols: wayland-scanner turns each XML file into a C header
    // and the C code behind it. The layer shell's XML is vendored; the rest
    // come from the system's wayland-protocols, wherever pkg-config says it
    // is (/usr/share/wayland-protocols on most systems).
    const system_protocols = switch (b.runFallible(&.{ "pkg-config", "--variable=pkgdatadir", "wayland-protocols" }, .{ .stderr_behavior = .ignore })) {
        .success => |stdout| std.mem.trim(u8, stdout, &std.ascii.whitespace),
        else => "/usr/share/wayland-protocols",
    };
    const protocols = b.addWriteFiles();
    var protocol_code: [4]std.Build.LazyPath = undefined;
    for ([_][]const u8{
        "protocols/wlr-layer-shell-unstable-v1.xml",
        b.pathJoin(&.{ system_protocols, "stable/xdg-shell/xdg-shell.xml" }),
        b.pathJoin(&.{ system_protocols, "stable/viewporter/viewporter.xml" }),
        b.pathJoin(&.{ system_protocols, "staging/fractional-scale/fractional-scale-v1.xml" }),
    }, &protocol_code) |xml, *code| {
        const source: std.Build.LazyPath = if (std.fs.path.isAbsolute(xml)) .{ .cwd_relative = xml } else b.path(xml);
        const name = std.fs.path.stem(xml);
        const header = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
        header.addFileArg(source);
        _ = protocols.addCopyFile(header.addOutputFileArg(b.fmt("{s}.h", .{name})), b.fmt("{s}.h", .{name}));
        const private = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
        private.addFileArg(source);
        code.* = private.addOutputFileArg(b.fmt("{s}.c", .{name}));
    }

    // The C headers, translated to Zig once per build and imported as "c".
    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });
    c.addIncludePath(protocols.getDirectory());
    const c_module = c.createModule();
    for ([_][]const u8{ "cairo", "freetype2", "sqlite3", "wayland-client" }) |library| {
        c.linkSystemLibrary(library, .{});
        c_module.linkSystemLibrary(library, .{});
    }
    for (protocol_code) |code| {
        c_module.addCSourceFile(.{ .file = code });
    }
    c_module.addIncludePath(protocols.getDirectory());

    const exe = b.addExecutable(.{
        .name = "twikey",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "c", .module = c_module }},
        }),
    });
    exe.root_module.addOptions("build_options", build_options);
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run Twikey").dependOn(&run.step);

    // The pixel-parity check against the reference renders (parity/README.md).
    const parity = b.addExecutable(.{
        .name = "parity",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/parity.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "c", .module = c_module }},
        }),
    });
    const run_parity = b.addRunArtifact(parity);
    run_parity.addDirectoryArg(b.path("parity"));
    run_parity.addPassthruArgs();
    b.step("parity", "Compare renders with the reference images").dependOn(&run_parity.step);
    // The same renderer as a program, for tools/screenshots.py.
    b.step("parity-tool", "Install the parity renderer (for tools/screenshots.py)").dependOn(&b.addInstallArtifact(parity, .{}).step);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    const run_tests = b.addRunArtifact(tests);
    // Read by the tests, so a change to it runs them again.
    run_tests.addFileInput(b.path("config.example.toml"));
    b.step("test", "Run the tests").dependOn(&run_tests.step);
}
