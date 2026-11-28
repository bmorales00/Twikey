//! `twikey --import-character FOLDER`: turns a folder of loose frames into a
//! fighter character, the way `tools/cut_strips.py` does for a sprite sheet.
//!
//! Frames are PNGs named by move: `idle-1.png`, `idle-2.png`, `walk-1.png`,
//! … (`fighter.Move` lists the names). Each frame loses its solid background
//! (the top-left colour, when it's opaque) and is trimmed to its sprite. Each
//! move becomes one strip, its frames lined up on the back foot at the bottom
//! left (an effect's on its middle left), cut down to a few frames so the
//! fighter stays quick. The character lands in Twikey's sprites folder, with
//! a `character.toml` template for the optional settings.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const c = @import("c");
const config = @import("config.zig");
const fighter = @import("fighter.zig");
const Move = fighter.Move;
const Problem = @import("problem.zig").Problem;

/// Most frames a strip keeps; longer moves are sampled down evenly. Loops
/// (and the special) get more, as they show for longest.
const loop_cap = 8;
const move_cap = 6;

pub const Request = struct {
    folder: []const u8,
    /// The character's name; the folder's name by default.
    name: ?[]const u8 = null,
    /// Mirror every frame, for sprites facing left.
    flip: bool = false,
};

/// `--import-character FOLDER [--name NAME] [--flip]`, from the command line.
pub fn parseArguments(arguments: []const [:0]const u8, problem: *Problem) !Request {
    const usage = "usage: twikey --import-character FOLDER [--name NAME] [--flip]";
    var folder: ?[]const u8 = null;
    var request: Request = .{ .folder = "" };
    var index: usize = 0;
    while (index < arguments.len) : (index += 1) {
        const argument = arguments[index];
        if (std.mem.eql(u8, argument, "--flip")) {
            request.flip = true;
            continue;
        }
        const takes_value = std.mem.eql(u8, argument, "--import-character") or std.mem.eql(u8, argument, "--name");
        if (!takes_value or index + 1 >= arguments.len) {
            problem.set("unexpected {s}; " ++ usage, .{argument});
            return error.Invalid;
        }
        index += 1;
        if (std.mem.eql(u8, argument, "--name")) {
            request.name = arguments[index];
        } else {
            folder = arguments[index];
        }
    }
    request.folder = folder orelse {
        problem.set(usage, .{});
        return error.Invalid;
    };
    return request;
}

/// One frame file: its move and its number within the move.
const Pick = struct { move: Move, number: u32, path: [:0]const u8 };

/// Imports the character, writing what it did to `out`; returns its folder.
pub fn run(io: Io, arena: Allocator, environ: *const std.process.Environ.Map, request: Request, out: *Io.Writer, problem: *Problem) ![]const u8 {
    var picks: std.ArrayList(Pick) = .empty;
    var skipped: std.ArrayList([]const u8) = .empty;
    var dir = Io.Dir.cwd().openDir(io, request.folder, .{ .iterate = true }) catch |err| {
        problem.set("cannot open {s}: {t}", .{ request.folder, err });
        return error.Import;
    };
    defer dir.close(io);
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind != .file or !std.ascii.endsWithIgnoreCase(entry.name, ".png")) continue;
        const stem = entry.name[0 .. entry.name.len - ".png".len];
        const move_name, const number = fighter.splitName(stem);
        const move = Move.fromFileName(move_name) orelse {
            try skipped.append(arena, try arena.dupe(u8, entry.name));
            continue;
        };
        const path = try std.fs.path.joinZ(arena, &.{ request.folder, entry.name });
        // A frame without a number (idle.png) is the move's only one.
        try picks.append(arena, .{ .move = move, .number = number orelse 0, .path = path });
    }
    std.mem.sort(Pick, picks.items, {}, struct {
        fn lessThan(_: void, a: Pick, b: Pick) bool {
            if (a.move != b.move) return @backingInt(a.move) < @backingInt(b.move);
            return a.number < b.number;
        }
    }.lessThan);
    if (!hasMove(picks.items, .idle)) {
        problem.set("{s} has no idle frames (idle-1.png, idle-2.png, …); every character needs them", .{request.folder});
        return error.Import;
    }

    const name = request.name orelse std.fs.path.basename(request.folder);
    const data = try config.dataDir(arena, environ) orelse {
        problem.set("HOME is not set, so there is no sprites folder to import into", .{});
        return error.Import;
    };
    const target = try std.fs.path.join(arena, &.{ data, "sprites", name });
    try Io.Dir.cwd().createDirPath(io, target);

    var start: usize = 0;
    while (start < picks.items.len) {
        const move = picks.items[start].move;
        var end = start;
        while (end < picks.items.len and picks.items[end].move == move) end += 1;
        try importMove(io, arena, target, move, picks.items[start..end], request.flip, out, problem);
        start = end;
    }
    for (skipped.items) |file| try out.print("skipped {s}: not named after a move\n", .{file});
    try writeTemplate(io, arena, target, name);
    return target;
}

fn hasMove(picks: []const Pick, move: Move) bool {
    for (picks) |pick| if (pick.move == move) return true;
    return false;
}

/// One move's frames, cut down to its cap, as one strip in `target`.
fn importMove(io: Io, arena: Allocator, target: []const u8, move: Move, picks: []const Pick, flip: bool, out: *Io.Writer, problem: *Problem) !void {
    const cap: usize = switch (move) {
        .idle, .walk, .walk_back, .jump, .special_1, .special_1_effect => loop_cap,
        else => move_cap,
    };
    const count = @min(picks.len, cap);
    var frames: [loop_cap]*c.cairo_surface_t = undefined;
    var loaded: usize = 0;
    defer for (frames[0..loaded]) |frame| c.cairo_surface_destroy(frame);
    for (0..count) |slot| {
        frames[slot] = try loadFrame(picks[evenPick(slot, count, picks.len)].path, flip, problem);
        loaded += 1;
    }
    try removeStrips(io, arena, target, move);
    const path = try std.fmt.allocPrintSentinel(arena, "{s}/{s}-{d}.png", .{ target, move.fileName(), count }, 0);
    const width, const height = try writeStrip(frames[0..count], move == .special_1_effect, path, problem);
    try out.print("{s:<17} {d} frames of {d}x{d}", .{ move.fileName(), count, width, height });
    if (picks.len > count) try out.print(" (from {d})", .{picks.len});
    try out.writeAll("\n");
}

/// Which of `total` frames goes in `slot` of `count`: evenly spaced, always
/// keeping the first and the last.
fn evenPick(slot: usize, count: usize, total: usize) usize {
    if (count == total or count == 1) return slot;
    const step = @as(f64, @floatFromInt(total - 1)) / @as(f64, @floatFromInt(count - 1));
    return @intFromFloat(@round(@as(f64, @floatFromInt(slot)) * step));
}

/// A frame file without its background, trimmed to its sprite, mirrored if
/// asked.
fn loadFrame(path: [:0]const u8, flip: bool, problem: *Problem) !*c.cairo_surface_t {
    const file = c.cairo_image_surface_create_from_png(path).?;
    defer c.cairo_surface_destroy(file);
    if (c.cairo_surface_status(file) != c.CAIRO_STATUS_SUCCESS) {
        problem.set("cannot read {s} as a PNG", .{path});
        return error.Import;
    }
    // Onto ARGB32, so a PNG without transparency reads as opaque pixels.
    const width = c.cairo_image_surface_get_width(file);
    const height = c.cairo_image_surface_get_height(file);
    const image = try paintedCopy(file, width, height, 0, 0, false);
    defer c.cairo_surface_destroy(image);
    const stride: usize = @intCast(@divExact(c.cairo_image_surface_get_stride(image), 4));
    const pixels: [*]u32 = @ptrCast(@alignCast(c.cairo_image_surface_get_data(image)));
    const w: usize = @intCast(width);
    const h: usize = @intCast(height);

    // A solid background is the top-left colour; clear it.
    const corner = pixels[0];
    if (corner >> 24 == 0xff) {
        for (0..h) |y| for (pixels[y * stride ..][0..w]) |*pixel| {
            if (pixel.* == corner) pixel.* = 0;
        };
    }
    c.cairo_surface_mark_dirty(image);

    // The sprite's box: every pixel that isn't transparent.
    var left = w;
    var right: usize = 0;
    var top = h;
    var bottom: usize = 0;
    for (0..h) |y| for (pixels[y * stride ..][0..w], 0..) |pixel, x| {
        if (pixel >> 24 == 0) continue;
        left = @min(left, x);
        right = @max(right, x + 1);
        top = @min(top, y);
        bottom = @max(bottom, y + 1);
    };
    if (left >= right) {
        problem.set("{s} is empty once its background is cleared", .{path});
        return error.Import;
    }
    return paintedCopy(image, @intCast(right - left), @intCast(bottom - top), @floatFromInt(left), @floatFromInt(top), flip);
}

/// A `width`×`height` ARGB32 image of `source` from (`x`, `y`), mirrored if
/// `flip`.
fn paintedCopy(source: *c.cairo_surface_t, width: c_int, height: c_int, x: f64, y: f64, flip: bool) !*c.cairo_surface_t {
    const copy = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, width, height).?;
    const cr = c.cairo_create(copy).?;
    defer c.cairo_destroy(cr);
    if (flip) {
        c.cairo_translate(cr, @floatFromInt(width), 0.0);
        c.cairo_scale(cr, -1.0, 1.0);
    }
    c.cairo_set_source_surface(cr, source, -x, -y);
    // Nearest-neighbour keeps the exact colours palettes swap.
    c.cairo_pattern_set_filter(c.cairo_get_source(cr), c.CAIRO_FILTER_NEAREST);
    c.cairo_paint(cr);
    c.cairo_surface_flush(copy);
    return copy;
}

/// The frames side by side in slots as wide as the widest, each on the
/// bottom (or, for an effect, the middle) at its slot's left. Returns the
/// slot size.
fn writeStrip(frames: []const *c.cairo_surface_t, centred: bool, path: [:0]const u8, problem: *Problem) ![2]c_int {
    var width: c_int = 0;
    var height: c_int = 0;
    for (frames) |frame| {
        width = @max(width, c.cairo_image_surface_get_width(frame));
        height = @max(height, c.cairo_image_surface_get_height(frame));
    }
    const count: c_int = @intCast(frames.len);
    const strip = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, width * count, height).?;
    defer c.cairo_surface_destroy(strip);
    const cr = c.cairo_create(strip).?;
    defer c.cairo_destroy(cr);
    for (frames, 0..) |frame, slot| {
        const room = height - c.cairo_image_surface_get_height(frame);
        const top = if (centred) @divTrunc(room, 2) else room;
        c.cairo_set_source_surface(cr, frame, @floatFromInt(@as(c_int, @intCast(slot)) * width), @floatFromInt(top));
        c.cairo_paint(cr);
    }
    if (c.cairo_surface_write_to_png(strip, path) != c.CAIRO_STATUS_SUCCESS) {
        problem.set("cannot write {s}", .{path});
        return error.Import;
    }
    return .{ width, height };
}

/// Deletes `move`'s strips from an earlier import, so the new one is the
/// only one the fighter finds.
fn removeStrips(io: Io, arena: Allocator, target: []const u8, move: Move) !void {
    var dir = try Io.Dir.cwd().openDir(io, target, .{ .iterate = true });
    defer dir.close(io);
    var stale: std.ArrayList([]const u8) = .empty;
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".png")) continue;
        const move_name, _ = fighter.splitName(entry.name[0 .. entry.name.len - ".png".len]);
        if (std.mem.eql(u8, move_name, move.fileName())) try stale.append(arena, try arena.dupe(u8, entry.name));
    }
    for (stale.items) |name| try dir.deleteFile(io, name);
}

/// A `character.toml` listing the optional settings, unless there is one.
fn writeTemplate(io: Io, arena: Allocator, target: []const u8, name: []const u8) !void {
    const path = try std.fs.path.join(arena, &.{ target, "character.toml" });
    if (config.isFile(io, path)) return;
    const template = try std.fmt.allocPrint(arena,
        \\# {s}, imported with `twikey --import-character`.
        \\# The moves are the <move>-<frames>.png strips in this folder. Every
        \\# setting is optional; docs/characters.md explains each.
        \\
        \\# Draw taller than the standard idle height, for slim sprites:
        \\# size = 1.15
        \\
        \\# Where a special-1-effect strip starts (x,y from the idle frame's top
        \\# left, in sprite pixels) and how fast it flies (pixels per second):
        \\# special.1.effect_at = 72,45
        \\# special.1.effect_speed = 400
        \\
        \\# Alternate colours (arcade_palette = 1, 2 or 3): original:replacement:
        \\# palette.1 = 181018:181818, 302830:282828
        \\
        \\# The costume colours that theme palettes dye:
        \\# theme = 484838, 686850
        \\
    , .{name});
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = template });
}

test "long moves are sampled evenly, keeping the first and last" {
    var picked: [6]usize = undefined;
    for (&picked, 0..) |*pick, slot| pick.* = evenPick(slot, 6, 11);
    try std.testing.expectEqualSlices(usize, &.{ 0, 2, 4, 6, 8, 10 }, &picked);
    try std.testing.expectEqual(2, evenPick(2, 3, 3));
}

test "arguments" {
    var problem: Problem = .{};
    const request = try parseArguments(&.{ "--import-character", "frames/ken", "--flip", "--name", "kenny" }, &problem);
    try std.testing.expectEqualStrings("frames/ken", request.folder);
    try std.testing.expectEqualStrings("kenny", request.name.?);
    try std.testing.expect(request.flip);
    try std.testing.expectError(error.Invalid, parseArguments(&.{ "--import-character", "a", "--size", "2" }, &problem));
}

test "imports a folder of frames into strips" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "frames/ken");
    const root = try tmp.dir.realPathFileAlloc(io, ".", arena);
    // Ten idle frames on a green background (cut to eight), one walk frame, a stray file.
    for (1..11) |number| try writeTestFrame(arena, root, try std.fmt.allocPrint(arena, "idle-{d}.png", .{number}), 4 + @as(c_int, @intCast(number % 3)));
    try writeTestFrame(arena, root, "walk-1.png", 6);
    try writeTestFrame(arena, root, "notes.png", 6);
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("XDG_DATA_HOME", root);
    var buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    var problem: Problem = .{};
    const target = try run(io, arena, &environ, .{ .folder = try std.fs.path.join(arena, &.{ root, "frames/ken" }) }, &out, &problem);
    try std.testing.expect(std.mem.endsWith(u8, target, "twikey/sprites/ken"));
    const written = out.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, "idle              8 frames of 6x6 (from 10)") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "skipped notes.png") != null);
    const strip_path = try std.fs.path.joinZ(arena, &.{ target, "idle-8.png" });
    const strip = c.cairo_image_surface_create_from_png(strip_path).?;
    defer c.cairo_surface_destroy(strip);
    try std.testing.expectEqual(48, c.cairo_image_surface_get_width(strip));
    // The green background is gone: the top-left corner is transparent.
    const pixels: [*]u32 = @ptrCast(@alignCast(c.cairo_image_surface_get_data(strip)));
    try std.testing.expectEqual(0, pixels[0] >> 24);
    try std.testing.expect(config.isFile(io, try std.fs.path.join(arena, &.{ target, "character.toml" })));
}

/// A 16×16 green frame with a red `size`×`size` sprite standing on its bottom.
fn writeTestFrame(arena: Allocator, root: []const u8, name: []const u8, size: c_int) !void {
    const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 16, 16).?;
    defer c.cairo_surface_destroy(surface);
    const cr = c.cairo_create(surface).?;
    defer c.cairo_destroy(cr);
    c.cairo_set_source_rgb(cr, 0.0, 1.0, 0.0);
    c.cairo_paint(cr);
    c.cairo_set_source_rgb(cr, 1.0, 0.0, 0.0);
    c.cairo_rectangle(cr, 3.0, @floatFromInt(16 - size), @floatFromInt(size), @floatFromInt(size));
    c.cairo_fill(cr);
    const path = try std.fs.path.joinZ(arena, &.{ root, "frames/ken", name });
    if (c.cairo_surface_write_to_png(surface, path) != c.CAIRO_STATUS_SUCCESS) return error.TestFrame;
}
