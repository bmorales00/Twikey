//! The pixel-parity check: renders every scenario in `parity/scenarios.json`,
//! writes them to `parity/output/`, and compares each with
//! `parity/reference/<name>.png` pixel by pixel. Run with `make parity`;
//! `parity/README.md` says where the references come from.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const c = @import("c");
const Board = @import("board.zig").Board;
const history_mod = @import("history.zig");
const layout_mod = @import("layout.zig");
const render = @import("render.zig");
const Filter = @import("filter.zig").Filter;
const theme_mod = @import("theme.zig");
const Theme = theme_mod.Theme;
const time = @import("time.zig");
const Instant = time.Instant;
const Duration = time.Duration;
const Problem = @import("problem.zig").Problem;
const Style = @import("keyface.zig").Style;
const Fighter = @import("fighter.zig").Fighter;

/// Scenario times are milliseconds from an origin this far after the start,
/// so negative offsets (keys typed before the frame) stay valid instants.
const origin_ms: u64 = 10_000;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const root = if (args.len > 1) args[1] else "parity";
    const only = if (args.len > 2) args[2] else null;

    const scenarios_path = try std.fs.path.join(arena, &.{ root, "scenarios.json" });
    const text = try Io.Dir.cwd().readFileAlloc(io, scenarios_path, gpa, .limited(1 << 24));
    defer gpa.free(text);
    const parsed = try std.json.parseFromSlice(Value, gpa, text, .{});
    defer parsed.deinit();
    const output_dir = try std.fs.path.join(arena, &.{ root, "output" });
    try Io.Dir.cwd().createDirPath(io, output_dir);

    var identical: usize = 0;
    var different: usize = 0;
    for (parsed.value.array.items) |scenario| {
        const name = scenario.object.get("name").?.string;
        if (only) |wanted| if (std.mem.indexOf(u8, name, wanted) == null) continue;
        var problem: Problem = .{};
        const out_path = try std.fmt.allocPrintSentinel(arena, "{s}/{s}.png", .{ output_dir, name }, 0);
        renderScenario(io, gpa, arena, root, scenario, out_path, &problem) catch |err| {
            std.debug.print("{s}: {t} {s}\n", .{ name, err, problem.message() });
            different += 1;
            continue;
        };
        const reference = try std.fmt.allocPrintSentinel(arena, "{s}/reference/{s}.png", .{ root, name }, 0);
        const result = compare(reference, out_path);
        if (result.differing == 0) {
            identical += 1;
        } else {
            different += 1;
            std.debug.print("{s}: {d} pixels differ (largest channel difference {d})\n", .{ name, result.differing, result.largest });
        }
    }
    std.debug.print("parity: {d} identical, {d} different\n", .{ identical, different });
    if (different > 0) std.process.exit(1);
}

const Comparison = struct { differing: usize, largest: u8 };

fn compare(reference_path: [:0]const u8, output_path: [:0]const u8) Comparison {
    const reference = c.cairo_image_surface_create_from_png(reference_path);
    defer c.cairo_surface_destroy(reference);
    const output = c.cairo_image_surface_create_from_png(output_path);
    defer c.cairo_surface_destroy(output);
    if (c.cairo_surface_status(reference) != c.CAIRO_STATUS_SUCCESS or c.cairo_surface_status(output) != c.CAIRO_STATUS_SUCCESS) {
        return .{ .differing = std.math.maxInt(usize), .largest = 255 };
    }
    const width = c.cairo_image_surface_get_width(reference);
    const height = c.cairo_image_surface_get_height(reference);
    if (width != c.cairo_image_surface_get_width(output) or height != c.cairo_image_surface_get_height(output)) {
        return .{ .differing = std.math.maxInt(usize), .largest = 255 };
    }
    const stride: usize = @intCast(c.cairo_image_surface_get_stride(reference));
    const a = c.cairo_image_surface_get_data(reference);
    const b = c.cairo_image_surface_get_data(output);
    var result: Comparison = .{ .differing = 0, .largest = 0 };
    for (0..@intCast(height)) |y| {
        const row_a = a[y * stride ..][0 .. @as(usize, @intCast(width)) * 4];
        const row_b = b[y * stride ..][0 .. @as(usize, @intCast(width)) * 4];
        var pixel: usize = 0;
        while (pixel < row_a.len) : (pixel += 4) {
            var differs = false;
            for (0..4) |channel| {
                const difference = if (row_a[pixel + channel] > row_b[pixel + channel])
                    row_a[pixel + channel] - row_b[pixel + channel]
                else
                    row_b[pixel + channel] - row_a[pixel + channel];
                if (difference > 0) differs = true;
                result.largest = @max(result.largest, difference);
            }
            if (differs) result.differing += 1;
        }
    }
    return result;
}

fn get(scenario: Value, name: []const u8) Value {
    return scenario.object.get(name).?;
}

fn hex(value: []const u8) theme_mod.Color {
    return theme_mod.parseColor(value).?;
}

fn makeTheme(scenario: Value) !Theme {
    var theme: Theme = .{};
    const colors = get(scenario, "theme_colors");
    if (colors == .object) {
        theme.name = "parity";
        var entries = colors.object.iterator();
        while (entries.next()) |entry| theme.colorNamed(entry.key_ptr.*).?.* = hex(entry.value_ptr.string);
    }
    theme.panel_opacity = try std.fmt.parseFloat(f64, get(scenario, "panel_opacity").string);
    theme.oryx_colors = get(scenario, "oryx_colors").bool;
    return theme;
}

fn at(origin: Instant, ms: i64) Instant {
    if (ms >= 0) return origin.add(.ms(@intCast(ms)));
    return origin.sub(.ms(@intCast(-ms)));
}

/// Replays the scenario's fighter calls, with `update` every 20 ms up to
/// `draw_at` (events at the same millisecond first), as the app's tick does.
fn driveFighter(fighter: *Fighter, spec: Value, origin: Instant) void {
    const events = get(spec, "events").array.items;
    const draw_at = get(spec, "draw_at").integer;
    var next: usize = 0;
    var tick: i64 = 0;
    while (tick <= draw_at) : (tick += 20) {
        while (next < events.len and get(events[next], "at").integer <= tick) : (next += 1) {
            const event = events[next];
            const when = at(origin, get(event, "at").integer);
            const call = get(event, "call").string;
            if (std.mem.eql(u8, call, "input")) {
                fighter.input(when);
            } else if (std.mem.eql(u8, call, "press")) {
                _ = fighter.press(when);
            } else if (std.mem.eql(u8, call, "hit")) {
                _ = fighter.hit(when);
            } else if (std.mem.eql(u8, call, "direction")) {
                _ = fighter.changeDirection(@intCast(get(event, "dir").integer), when);
            }
        }
        fighter.update(at(origin, tick));
    }
}

fn renderScenario(io: Io, gpa: Allocator, arena: Allocator, root: []const u8, scenario: Value, out_path: [:0]const u8, problem: *Problem) !void {
    const theme = try makeTheme(scenario);
    const layout_name = get(scenario, "layout").string;
    var layout = if (std.mem.startsWith(u8, layout_name, "placeholder-"))
        try layout_mod.Layout.placeholder(gpa, Board.fromGeometry(layout_name["placeholder-".len..]).?)
    else blk: {
        const path = try std.fmt.allocPrint(arena, "{s}/data/{s}.json", .{ root, layout_name });
        const text = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 24));
        defer gpa.free(text);
        const parsed = try std.json.parseFromSlice(Value, gpa, text, .{});
        defer parsed.deinit();
        // Scenarios from before symbols draw words, as their references do.
        const with_symbols = if (scenario.object.get("symbols")) |value| value.bool else false;
        break :blk try layout_mod.Layout.fromOryx(gpa, parsed.value, null, with_symbols, problem);
    };
    defer layout.deinit();

    // One clock reading for the fighter's start and the scenario's origin, so
    // however long loading takes, the fighter is origin_ms old at the origin.
    const start = Instant.now(io);
    const origin = start.add(.ms(origin_ms));
    var fighter: ?Fighter = null;
    defer if (fighter) |*loaded| loaded.deinit();
    const fighter_spec = get(scenario, "fighter");
    if (fighter_spec == .object) {
        const directory = try std.fs.path.join(arena, &.{ root, "..", "sprites", get(fighter_spec, "character").string });
        fighter = try Fighter.load(gpa, io, directory, get(fighter_spec, "palette").string, &theme, start, problem);
    }
    var now = origin;
    if (fighter) |*loaded| {
        driveFighter(loaded, fighter_spec, origin);
        now = at(origin, get(fighter_spec, "draw_at").integer);
    }
    var history: ?history_mod.KeyHistory = null;
    defer if (history) |*keys| keys.deinit();
    var position: history_mod.Position = .top;
    const history_spec = get(scenario, "history");
    if (history_spec == .object) {
        var keys: history_mod.KeyHistory = .init(gpa, .ms(@intCast(get(history_spec, "linger_ms").integer)));
        for (get(history_spec, "typed").array.items) |typed| {
            const glow = get(typed, "glow");
            try keys.push(get(typed, "label").string, if (glow == .string) hex(glow.string) else null, at(origin, get(typed, "at").integer));
        }
        position = std.meta.stringToEnum(history_mod.Position, get(history_spec, "position").string).?;
        now = at(origin, get(history_spec, "draw_at").integer);
        history = keys;
    }

    var physical: layout_mod.KeySet = .empty;
    const physical_spec = get(scenario, "physical");
    if (physical_spec == .array) for (physical_spec.array.items) |index| physical.set(@intCast(index.integer));
    var held: layout_mod.Held = .{};
    var codes = get(scenario, "output_codes").object.iterator();
    while (codes.next()) |entry| held.counts[try std.fmt.parseInt(u16, entry.key_ptr.*, 10)] = @intCast(entry.value_ptr.integer);
    var released: render.Released = .{};
    var released_keys = get(scenario, "released_keys").object.iterator();
    while (released_keys.next()) |entry| released.keys[try std.fmt.parseInt(usize, entry.key_ptr.*, 10)] = at(now, -entry.value_ptr.integer);
    var released_codes = get(scenario, "released_codes").object.iterator();
    while (released_codes.next()) |entry| released.codes[try std.fmt.parseInt(usize, entry.key_ptr.*, 10)] = at(now, -entry.value_ptr.integer);
    // Ripples: keys pressed some milliseconds before the frame.
    var ripples: [16]?render.Ripple = @splat(null);
    if (scenario.object.get("ripples")) |spec| for (spec.array.items, 0..) |ripple, index| {
        ripples[index] = .{ .key = @intCast(get(ripple, "key").integer), .at = at(now, -get(ripple, "ago").integer) };
    };

    const size_spec = get(scenario, "size").array.items;
    const size = [2]i32{ @intCast(size_spec[0].integer), @intCast(size_spec[1].integer) };
    const view = std.meta.stringToEnum(render.View, get(scenario, "view").string).?;
    var cache: ?render.BoardCache = null;
    defer if (cache) |*built| built.deinit();
    const frame: render.Frame = .{
        .view = view,
        .style = Style.parse(get(scenario, "style").string).?,
        .layout = &layout,
        .layer = @intCast(get(scenario, "layer").integer),
        .highlights = .{
            .ripples = &ripples,
            .output_codes = &held,
            .physical_keys = if (physical_spec == .array) &physical else null,
            .released = &released,
            .linger = .ms(@intCast(get(scenario, "linger_ms").integer)),
            .now = now,
        },
        .status = get(scenario, "status").string,
        .theme = &theme,
        .show_header = get(scenario, "show_header").bool,
        .filter = std.meta.stringToEnum(Filter, get(scenario, "filter").string).?,
        // A glitch burst: [amount, seed].
        .burst = if (scenario.object.get("burst")) |spec| .{
            .amount = try std.fmt.parseFloat(f64, spec.array.items[0].string),
            .seed = @intCast(spec.array.items[1].integer),
        } else .{},
        .flicker = if (scenario.object.get("flicker")) |seconds| try std.fmt.parseFloat(f64, seconds.string) else 0.0,
        .ghost = if (scenario.object.get("ghost")) |mode| std.meta.stringToEnum(@import("keyface.zig").Ghost, mode.string).? else .off,
        // The layer's name, some milliseconds after entering the layer.
        .area = if (scenario.object.get("area")) |age| .ms(@intCast(age.integer)) else null,
        .lever = try std.fmt.parseFloat(f64, get(scenario, "lever").string),
        .cache = &cache,
        .generation = 0,
        .fighter = if (fighter) |*loaded| loaded else null,
        .history = if (history) |*keys| .{ keys, position } else null,
    };
    const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, size[0], size[1]);
    defer c.cairo_surface_destroy(surface);
    const cr = c.cairo_create(surface).?;
    render.render(cr, size, &frame);
    c.cairo_destroy(cr);
    if (c.cairo_surface_write_to_png(surface, out_path) != c.CAIRO_STATUS_SUCCESS) return error.WritePng;
}
