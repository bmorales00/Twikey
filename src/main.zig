//! Twikey: an overlay of your ZSA keyboard. This is the entry point: the
//! toggle, the diagnostic flags, and starting the overlay (app.zig).

const std = @import("std");
const c = @import("c");
const app_mod = @import("app.zig");
const autostart = @import("autostart.zig");
const config = @import("config.zig");
const Board = @import("board.zig").Board;
const input = @import("input.zig");
const importer = @import("importer.zig");
const instance = @import("instance.zig");
const Layout = @import("layout.zig").Layout;
const options_mod = @import("options.zig");
const Options = options_mod.Options;
const physical = @import("physical.zig");
const Problem = @import("problem.zig").Problem;
const Theme = @import("theme.zig").Theme;
const symbols = @import("symbols.zig");
const time = @import("time.zig");
const wayland = @import("wayland.zig");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const environ = init.environ_map;
    const all_arguments = try init.minimal.args.toSlice(arena);
    const arguments = all_arguments[1..];
    var problem: Problem = .{};

    // --toggle and --start before anything else: stopping the running
    // overlay is then one lock file read and a signal.
    var lock_fd: ?c_int = null;
    const toggle = has(arguments, "--toggle");
    if (toggle or has(arguments, "--start")) {
        switch (instance.claim(arena, environ, &problem) catch return fail(&problem)) {
            .running => |pid| {
                // --start leaves a running overlay be; so does --toggle while
                // it is still starting up (no PID written yet).
                if (toggle) if (pid) |running| instance.stop(running, &problem) catch return fail(&problem);
                return;
            },
            .ours => |fd| {
                // Started from a launcher or keybind. A restart keeps its log.
                if (environ.get(app_mod.restarted_variable) == null) instance.logToFile(arena, environ, &problem) catch return fail(&problem);
                lock_fd = fd;
            },
        }
    }
    // Before reading the config, so both work while it has an error.
    if (has(arguments, "--help") or has(arguments, "-h")) return print(options_mod.help);
    if (has(arguments, "--version") or has(arguments, "-V")) return print("twikey " ++ options_mod.version ++ "\n");
    if (has(arguments, "--import-character")) return importCharacter(io, arena, environ, arguments, &problem);
    if (value(arguments, "--autostart")) |setting| return setAutostart(io, arena, environ, setting, &problem);

    const options = Options.parse(arena, io, environ, try app_mod.argumentSlices(arena, arguments), &problem) catch return fail(&problem);
    if (options.check_physical) return checkPhysical(io, gpa);

    const keyboard = physical.keyboard(io, arena);
    // Without a cached layout yet, start with blank keys; the layout watcher
    // loads it once Keymapp has cached one.
    var missing_layout: ?[]const u8 = null;
    var layout = app_mod.loadLayout(gpa, io, &options, keyboard, &problem) catch blk: {
        missing_layout = try arena.dupe(u8, problem.message());
        break :blk try Layout.placeholder(gpa, if (keyboard) |known| known.board else .moonlander);
    };
    var theme_arena = std.heap.ArenaAllocator.init(gpa);
    // A theme that won't load (a typo in a colour, say) costs only the
    // colours: the default stands in, and the user is told.
    var theme_problem: Problem = .{};
    const theme = app_mod.loadTheme(io, theme_arena.allocator(), environ, &options, &theme_problem) catch app_mod.fallbackTheme(&options);
    const theme_error: ?[]const u8 = if (theme_problem.message().len > 0) theme_problem.message() else null;
    // Pictures of your own replacing built-in symbols (symbols.zig).
    var symbols_problem: Problem = .{};
    if (app_mod.symbolsDir(arena, environ)) |dir| symbols.loadCustom(arena, dir, &symbols_problem);
    const symbols_error: ?[]const u8 = if (symbols_problem.message().len > 0) symbols_problem.message() else null;

    var sources: std.ArrayList(input.Source) = .empty;
    if (options.diagnose) {
        defer layout.deinit();
        defer theme_arena.deinit();
        input.scan(io, gpa, &sources);
        defer {
            for (sources.items) |source| _ = c.close(source.device.fd);
            sources.deinit(gpa);
        }
        return diagnose(io, gpa, arena, environ, &options, keyboard, &layout, missing_layout, &theme, theme_error, symbols_error, sources.items.len);
    }

    if (lock_fd == null) {
        switch (instance.claim(arena, environ, &problem) catch return fail(&problem)) {
            .ours => |fd| lock_fd = fd,
            .running => |pid| {
                if (pid) |running| {
                    std.debug.print("Error: Twikey is already running (pid {d}); `twikey --toggle` stops it\n", .{running});
                } else {
                    std.debug.print("Error: Twikey is already running; `twikey --toggle` stops it\n", .{});
                }
                std.process.exit(1);
            },
        }
    }

    input.scan(io, gpa, &sources);
    // A restart (config edit, Keymapp's folder appearing) already told the user.
    const restarted = environ.get(app_mod.restarted_variable) != null;
    if (missing_layout) |message| {
        std.debug.print("No layout yet: {s}\n", .{message});
        if (!restarted) instance.notify("No keyboard layout yet", app_mod.open_keymapp);
    }
    if (theme_error) |message| {
        std.debug.print("Theme not loaded, using the default: {s}\n", .{message});
        if (!restarted) instance.notify("Theme not loaded, using the default", message);
    }
    if (symbols_error) |message| {
        std.debug.print("Symbol picture not loaded: {s}\n", .{message});
        if (!restarted) instance.notify("Symbol picture not loaded", message);
    }
    if (keyboard != null and sources.items.len == 0) {
        std.debug.print("No readable keyboard interfaces\n", .{});
        if (!restarted) instance.notify("Twikey can't read your keyboard", app_mod.input_group);
    }

    var app: app_mod.App = .init(gpa, arena, io, environ, &options, arguments, layout, theme, theme_arena);
    defer app.deinit();
    app.run(sources, &problem) catch |err| return failOr(&problem, err);
}

fn has(arguments: []const [:0]const u8, flag: []const u8) bool {
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument, flag)) return true;
    }
    return false;
}

/// The argument after `flag`, if `flag` is there ("" when it comes last).
fn value(arguments: []const [:0]const u8, flag: []const u8) ?[]const u8 {
    for (arguments, 0..) |argument, index| {
        if (std.mem.eql(u8, argument, flag)) return if (index + 1 < arguments.len) arguments[index + 1] else "";
    }
    return null;
}

fn print(text: []const u8) void {
    _ = c.write(c.STDOUT_FILENO, text.ptr, text.len);
}

fn fail(problem: *const Problem) noreturn {
    std.debug.print("Error: {s}\n", .{problem.message()});
    std.process.exit(1);
}

/// After `err`: exits with the problem's message when there is one, else
/// returns `err` (a failure with nothing to tell the user).
fn failOr(problem: *const Problem, err: anyerror) anyerror {
    if (problem.message().len > 0) fail(problem);
    return err;
}

/// `--diagnose`: what Twikey finds, without opening the overlay.
fn diagnose(io: std.Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, options: *const Options, keyboard: ?physical.Keyboard, layout: *const Layout, missing_layout: ?[]const u8, theme: *const Theme, theme_error: ?[]const u8, symbols_error: ?[]const u8, devices: usize) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buffer);
    const out = &stdout.interface;
    if (keyboard) |known| {
        try out.print("Keyboard: {s} (firmware {s})\n", .{ known.board.name(), known.firmware orelse "unknown" });
    } else {
        try out.writeAll("Keyboard: no ZSA keyboard connected\n");
    }
    if (options.config_path) |path| {
        try out.print("Config: {s}\n", .{path});
    } else {
        try out.writeAll("Config: none, using defaults\n");
    }
    if (missing_layout) |message| {
        try out.print("Layout: none yet ({s}); {s}\n", .{ message, app_mod.open_keymapp });
    } else {
        var summary: [256]u8 = undefined;
        try out.print("Layout: {s}\n", .{app_mod.layoutSummary(&summary, layout)});
    }
    if (theme_error) |message| {
        try out.print("Theme: not loaded ({s}); using the default\n", .{message});
    } else {
        try out.print("Theme: {s} ({s}{s})\n", .{ theme.name, theme.origin, if (theme.oryx_colors) "; Oryx key colours" else "" });
    }
    if (options.key_symbols) {
        try out.writeAll("Symbols: ");
        try symbols.describeCustom(out);
        if (symbols_error) |message| try out.print("; {s}", .{message});
        try out.writeAll("\n");
    } else {
        try out.writeAll("Symbols: off (words)\n");
    }
    try out.print("Initial layer: {d} ({s})\n", .{ options.initial_layer, layout.layerTitle(options.initial_layer) });
    try out.print("Readable ZSA keyboard interfaces: {d}\n", .{devices});
    if (keyboard != null and devices == 0) try out.print("  {s}\n", .{app_mod.input_group});
    try out.writeAll("Raw HID: ");
    try physical.rawHidSummary(io, arena, out);
    try out.writeAll("\n");
    try describeMonitors(options, out);
    const entry = try autostart.entryPath(arena, environ);
    if (entry != null and config.isFile(io, entry.?)) {
        try out.print("Autostart: on ({s})\n", .{entry.?});
    } else {
        try out.writeAll("Autostart: off\n");
    }
    var problem: Problem = .{};
    if (app_mod.loadFighter(gpa, io, environ, options, theme, &problem)) |loaded| {
        if (loaded) |fighter_value| {
            var fighter = fighter_value;
            defer fighter.deinit();
            try out.print("Fighter: {s} (", .{options.character});
            try fighter.summary(out);
            try out.writeAll(")\n");
        }
    } else |_| {
        try out.print("Fighter: {s}\n", .{problem.message()});
    }
    try out.flush();
}

/// For `--diagnose`: the monitors, and which one the `monitor` setting
/// picks.
fn describeMonitors(options: *const Options, out: *std.Io.Writer) !void {
    var display: wayland.Display = undefined;
    var problem: Problem = .{};
    display.connect(&problem) catch return out.print("Monitors: unknown ({s})\n", .{problem.message()});
    defer display.disconnect();
    try out.writeAll("Monitors:");
    for (display.outputs) |output| {
        if (output.output != null) try out.print(" {s} \"{s}\";", .{ output.name(), output.description() });
    }
    if (options.monitor.len == 0) {
        try out.writeAll(" the compositor picks (set `monitor` to choose)\n");
    } else if (display.findOutput(options.monitor)) |chosen| {
        try out.print(" `monitor = {s}` picks {s}\n", .{ options.monitor, chosen.name() });
    } else {
        try out.print(" `monitor = {s}` matches none, so the compositor picks\n", .{options.monitor});
    }
}

/// `--autostart on|off`.
fn setAutostart(io: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, setting: []const u8, problem: *Problem) !void {
    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buffer);
    autostart.run(io, arena, environ, setting, &stdout.interface, problem) catch |err| return failOr(problem, err);
    try stdout.interface.flush();
}

/// `--import-character`: a folder of frames into a fighter character.
fn importCharacter(io: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, arguments: []const [:0]const u8, problem: *Problem) !void {
    const request = importer.parseArguments(arguments, problem) catch return fail(problem);
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buffer);
    const out = &stdout.interface;
    const target = importer.run(io, arena, environ, request, out, problem) catch |err| {
        // Show the moves done before the failure, then why it failed.
        out.flush() catch {};
        return failOr(problem, err);
    };
    const name = std.fs.path.basename(target);
    try out.print("Imported {s} into {s}.\nTo play it: style = \"arcade\", arcade_fighter = true, arcade_character = \"{s}\".\n", .{ name, target, name });
    try out.flush();
}

/// `--check-physical`: prints the keyboard's raw-HID reports for 20 seconds.
fn checkPhysical(io: std.Io, gpa: std.mem.Allocator) !void {
    const until = time.Instant.now(io).add(.ms(20_000));
    var keys: usize = 0;
    var fd: ?c_int = null;
    var board: Board = .moonlander;
    var reporting = false;
    while (time.Instant.now(io).ns < until.ns) {
        if (fd == null) {
            var scratch = std.heap.ArenaAllocator.init(gpa);
            defer scratch.deinit();
            if (physical.devicePath(io, scratch.allocator())) |device| {
                fd = physical.connect(device.path);
                board = device.board;
            }
        }
        var poll_fd: c.struct_pollfd = .{ .fd = fd orelse -1, .events = c.POLLIN, .revents = 0 };
        const remaining = until.since(time.Instant.now(io)).ns / time.ns_per_ms;
        _ = c.poll(&poll_fd, 1, @intCast(@min(remaining, if (fd == null) 1000 else remaining)));
        const handle = fd orelse continue;
        var packet: [64]u8 = undefined;
        const length = c.read(handle, &packet, packet.len);
        if (length < 0 and std.c._errno().* == c.EAGAIN) continue;
        if (length <= 0) {
            _ = c.close(handle);
            fd = null;
            if (reporting) std.debug.print("PhysicalConnected(false)\n", .{});
            reporting = false;
            continue;
        }
        const report = physical.decode(board, packet[0..@intCast(length)]) orelse continue;
        if (!reporting) {
            reporting = true;
            std.debug.print("PhysicalConnected(true)\n", .{});
        }
        switch (report) {
            .layer => |layer| std.debug.print("PhysicalLayer({d})\n", .{layer}),
            .key => |key| {
                keys += 1;
                std.debug.print("PhysicalKey({d}, {})\n", .{ key.index, key.pressed });
            },
        }
    }
    if (fd) |handle| _ = c.close(handle);
    if (keys == 0) {
        std.debug.print("Error: no physical key reports received; press a key during the 20-second check\n", .{});
        std.process.exit(1);
    }
}

test {
    // Every module's tests run with `zig build test`.
    _ = @import("app.zig");
    _ = @import("autostart.zig");
    _ = @import("board.zig");
    _ = @import("config.zig");
    _ = @import("fighter.zig");
    _ = @import("history.zig");
    _ = @import("importer.zig");
    _ = @import("input.zig");
    _ = @import("instance.zig");
    _ = @import("keyface.zig");
    _ = @import("keynames.zig");
    _ = @import("layout.zig");
    _ = @import("options.zig");
    _ = @import("physical.zig");
    _ = @import("problem.zig");
    _ = @import("symbols.zig");
    _ = @import("render.zig");
    _ = @import("theme.zig");
    _ = @import("time.zig");
    _ = @import("wayland.zig");
}
