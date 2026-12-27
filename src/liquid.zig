//! The liquid style: keys as drops of clear glass under one light. Each pixel
//! is worked out from its distance to the drops' edges, so drops that are
//! pressed together can melt into one.

const std = @import("std");
const c = @import("c");
const keyface = @import("keyface.zig");
const KeyShape = keyface.KeyShape;
const mix = keyface.mix;
const theme_mod = @import("theme.zig");
const Color = theme_mod.Color;

pub const Drop = struct {
    shape: KeyShape,
    /// The key's colour, if it has one: light gathers in it at the foot.
    accent: ?Color,
    /// What fills it when pressed, how strongly (0 to 1), and how far it has
    /// spread from the middle (0 to 1).
    ink: Color,
    filled: f64 = 0.0,
    spread: f64 = 1.0,
    /// How strongly its edges show: less for keys without a use.
    strength: f64 = 1.0,
};

const white: Color = .{ .r = 1.0, .g = 1.0, .b = 1.0 };
const black: Color = .{ .r = 0.0, .g = 0.0, .b = 0.0 };

/// Where the light is, on the board: above it, left of the middle.
const light = [2]f64{ 330.0, -240.0 };
/// The glass inside a drop. With Hyprland's hyprglass, whatever is more
/// opaque than its `mask_threshold` bends what's behind it, so the shadow
/// stays below this (docs/themes.md).
const body_alpha: f64 = 0.12;
const shadow_alpha: f64 = 0.08;
/// How far in from its edge a drop curves.
const bevel: f64 = 10.0;
/// Room around a drop for its shadow and for melting into the next.
const reach: f64 = 6.0;

/// How long the ink takes to fill a pressed drop, in seconds.
pub const spread_time: f64 = 0.18;

/// How far a press `age` seconds old has spread: quick, then settling.
pub fn spreadAt(age: f64) f64 {
    const left = 1.0 - std.math.clamp(age / spread_time, 0.0, 1.0);
    return 1.0 - left * left;
}

/// A point against the glass: how far outside its edge it is (negative
/// inside), which way the edge faces, and the ink there.
const Sample = struct {
    distance: f64,
    normal: [2]f64,
    ink: Color,
    filled: f64,
    accent: Color,
    tinted: f64,
    strength: f64,
};

/// `turn`: the sine and cosine of the drop's angle.
fn sample(drop: *const Drop, turn: [2]f64, x: f64, y: f64) Sample {
    const shape = drop.shape;
    const dx = x - shape.x - shape.width / 2.0;
    const dy = y - shape.y - shape.height / 2.0;
    const sin, const cos = turn;
    const local = [2]f64{ dx * cos + dy * sin, dy * cos - dx * sin };
    const half = [2]f64{ shape.width / 2.0 - 1.5, shape.height / 2.0 - 1.5 };
    const radius = @min(half[0], half[1]) * 0.88;
    const out = [2]f64{ @abs(local[0]) - half[0] + radius, @abs(local[1]) - half[1] + radius };
    const beyond = [2]f64{ @max(out[0], 0.0), @max(out[1], 0.0) };
    const length = std.math.hypot(beyond[0], beyond[1]);
    var facing: [2]f64 = if (length > 1e-6)
        .{ beyond[0] / length, beyond[1] / length }
    else if (out[0] > out[1]) .{ 1.0, 0.0 } else .{ 0.0, 1.0 };
    facing[0] = std.math.copysign(facing[0], local[0]);
    facing[1] = std.math.copysign(facing[1], local[1]);
    // The ink, spreading from the middle with a soft front.
    const front = drop.spread * (std.math.hypot(half[0], half[1]) + 10.0) - std.math.hypot(dx, dy);
    return .{
        .distance = length + @min(@max(out[0], out[1]), 0.0) - radius,
        .normal = .{ facing[0] * cos - facing[1] * sin, facing[0] * sin + facing[1] * cos },
        .ink = drop.ink,
        .filled = drop.filled * std.math.clamp(front / 9.0, 0.0, 1.0),
        .accent = drop.accent orelse white,
        .tinted = if (drop.accent != null) 1.0 else 0.0,
        .strength = drop.strength,
    };
}

/// Two drops as one, melting together within `range` of each other.
fn melt(a: Sample, b: Sample, range: f64) Sample {
    const share = if (range < 0.01)
        @as(f64, if (b.distance < a.distance) 1.0 else 0.0)
    else
        std.math.clamp(0.5 + 0.5 * (a.distance - b.distance) / range, 0.0, 1.0);
    const between = struct {
        fn of(from: f64, to: f64, part: f64) f64 {
            return from + (to - from) * part;
        }
    }.of;
    return .{
        .distance = between(a.distance, b.distance, share) - range * share * (1.0 - share),
        .normal = .{ between(a.normal[0], b.normal[0], share), between(a.normal[1], b.normal[1], share) },
        .ink = mix(a.ink, b.ink, share),
        .filled = between(a.filled, b.filled, share),
        .accent = mix(a.accent, b.accent, share),
        .tinted = between(a.tinted, b.tinted, share),
        .strength = between(a.strength, b.strength, share),
    };
}

/// A pixel's colour, built up in coats; premultiplied, as Cairo keeps it.
const Paint = struct {
    r: f64 = 0.0,
    g: f64 = 0.0,
    b: f64 = 0.0,
    a: f64 = 0.0,

    fn coat(paint: *Paint, color: Color, alpha: f64) void {
        const left = 1.0 - alpha;
        paint.r = paint.r * left + color.r * alpha;
        paint.g = paint.g * left + color.g * alpha;
        paint.b = paint.b * left + color.b * alpha;
        paint.a = paint.a * left + alpha;
    }

    fn pixel(paint: Paint, cover: f64) u32 {
        const channel = struct {
            fn of(value: f64) u32 {
                return @trunc(std.math.clamp(value, 0.0, 1.0) * 255.0 + 0.5);
            }
        }.of;
        return channel(paint.a * cover) << 24 | channel(paint.r * cover) << 16 | channel(paint.g * cover) << 8 | channel(paint.b * cover);
    }
};

/// A bright line `depth` into the glass, `width` wide.
fn line(depth: f64, at: f64, width: f64) f64 {
    const off = (depth - at) / width;
    return @exp(-off * off);
}

/// The glass at `point`. Unless `solid`, it is drawn over the idle key, so it
/// brings no body or shadow of its own.
fn shade(point: Sample, x: f64, y: f64, scale: f64, solid: bool) u32 {
    const cover = std.math.clamp(0.5 - point.distance * scale, 0.0, 1.0);
    if (cover <= 0.0) {
        if (!solid or point.distance > 4.0) return 0;
        var shadow: Paint = .{};
        shadow.coat(black, shadow_alpha * (1.0 - point.distance / 4.0) * point.strength);
        return shadow.pixel(1.0);
    }
    const depth = -point.distance;
    const curve = std.math.clamp(1.0 - depth / bevel, 0.0, 1.0);
    const to_light = [2]f64{ light[0] - x, light[1] - y };
    const far = std.math.hypot(to_light[0], to_light[1]);
    const facing = (point.normal[0] * to_light[0] + point.normal[1] * to_light[1]) / far;
    const towards = @max(facing, 0.0);
    const away = @max(-facing, 0.0);
    const strength = point.strength;

    var paint: Paint = .{};
    if (solid) paint.coat(white, body_alpha);
    // Thick glass darkens where it curves down.
    paint.coat(black, 0.26 * curve * curve * strength);
    if (point.filled > 0.0) {
        const deep = mix(point.ink, black, 0.22 * curve);
        paint.coat(mix(deep, white, 0.14 * towards * curve), 0.88 * point.filled);
    }
    // Light that went through gathers on the far side, in the key's colour.
    const pool = away * away * line(depth, 5.0, 4.5);
    paint.coat(mix(white, point.accent, 0.75 * point.tinted), pool * (0.42 + 0.4 * point.tinted) * strength);
    // A soft gleam inside the near edge.
    paint.coat(white, 0.5 * std.math.pow(f64, towards, 6.0) * line(depth, 5.5, 2.2) * strength);
    // The rim: brightest facing the light, its colours split apart a little.
    const glint = (0.28 + 0.72 * towards * towards + 0.5 * away * away * away) * strength;
    const wide = @max(1.1, 0.8 / scale);
    const red = line(depth, 1.0, wide);
    const green = line(depth, 1.3, wide);
    const blue = line(depth, 1.6, wide);
    const most = @max(red, green, blue);
    if (most > 0.004) paint.coat(.{ .r = red / most, .g = green / most, .b = blue / most }, @min(1.0, glint) * most);
    return paint.pixel(cover);
}

/// Draws `drops` as one piece of glass; they melt together where they are
/// close, more the fuller both are. `solid` includes the clear glass and its
/// shadow; without it only what a press adds is drawn, over the idle key.
pub fn draw(cr: *c.cairo_t, drops: []const Drop, solid: bool, alpha: f64) void {
    if (drops.len == 0) return;
    var x0 = std.math.inf(f64);
    var y0 = std.math.inf(f64);
    var x1 = -std.math.inf(f64);
    var y1 = -std.math.inf(f64);
    // A drop pulls on others from further off than it reaches itself.
    const pull: f64 = if (drops.len > 1) melt_range else 0.0;
    var turns: [76][2]f64 = undefined;
    var pulls: [76][4]f64 = undefined;
    for (drops, 0..) |drop, index| {
        const box = around(drop.shape);
        turns[index] = .{ @sin(drop.shape.angle), @cos(drop.shape.angle) };
        pulls[index] = .{ box[0] - pull, box[1] - pull, box[2] + pull, box[3] + pull };
        x0 = @min(x0, box[0]);
        y0 = @min(y0, box[1]);
        x1 = @max(x1, box[2]);
        y1 = @max(y1, box[3]);
    }
    // One cell per screen pixel, lined up with the screen's.
    const scale = keyface.screenPixels(cr, 1.0);
    const cell = 1.0 / scale;
    var matrix: c.cairo_matrix_t = undefined;
    c.cairo_get_matrix(cr, &matrix);
    const device = scale / matrix.xx;
    c.cairo_user_to_device(cr, &x0, &y0);
    x0 = @floor(x0 * device) / device;
    y0 = @floor(y0 * device) / device;
    c.cairo_device_to_user(cr, &x0, &y0);
    const width: usize = @trunc(@max(1.0, @ceil((x1 - x0) * scale)));
    const height: usize = @trunc(@max(1.0, @ceil((y1 - y0) * scale)));
    const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intCast(width), @intCast(height)).?;
    defer c.cairo_surface_destroy(surface);
    if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return;
    const data: [*]u32 = @ptrCast(@alignCast(c.cairo_image_surface_get_data(surface)));
    const stride = @as(usize, @intCast(c.cairo_image_surface_get_stride(surface))) / 4;
    for (0..height) |row| {
        const y = y0 + (@as(f64, @floatFromInt(row)) + 0.5) * cell;
        for (0..width) |column| {
            const x = x0 + (@as(f64, @floatFromInt(column)) + 0.5) * cell;
            var glass: ?Sample = null;
            var fullness: f64 = 0.0;
            for (drops, turns[0..drops.len], pulls[0..drops.len]) |*drop, turn, box| {
                if (x < box[0] or x > box[2] or y < box[1] or y > box[3]) continue;
                const next = sample(drop, turn, x, y);
                if (glass) |sofar| {
                    glass = melt(sofar, next, melt_range * @min(fullness, drop.filled * drop.spread));
                    fullness = @max(fullness, drop.filled * drop.spread);
                } else {
                    glass = next;
                    fullness = drop.filled * drop.spread;
                }
            }
            if (glass) |point| data[row * stride + column] = shade(point, x, y, scale, solid);
        }
    }
    c.cairo_surface_mark_dirty(surface);
    c.cairo_save(cr);
    c.cairo_translate(cr, x0, y0);
    c.cairo_scale(cr, cell, cell);
    c.cairo_set_source_surface(cr, surface, 0.0, 0.0);
    c.cairo_pattern_set_filter(c.cairo_get_source(cr), c.CAIRO_FILTER_NEAREST);
    c.cairo_paint_with_alpha(cr, alpha);
    c.cairo_restore(cr);
}

/// How close two full drops' edges pull each other in.
const melt_range: f64 = 26.0;

/// A box around a drop with room to melt into its neighbours: left, top,
/// right, bottom.
fn around(shape: KeyShape) [4]f64 {
    const sin = @abs(@sin(shape.angle));
    const cos = @abs(@cos(shape.angle));
    const across = (shape.width * cos + shape.height * sin) / 2.0 + reach;
    const down = (shape.width * sin + shape.height * cos) / 2.0 + reach;
    const x = shape.x + shape.width / 2.0;
    const y = shape.y + shape.height / 2.0;
    return .{ x - across, y - down, x + across, y + down };
}

/// Whether two keys are close enough to melt together: their boxes touch.
pub fn touching(a: KeyShape, b: KeyShape) bool {
    const one = around(a);
    const two = around(b);
    return one[0] < two[2] and two[0] < one[2] and one[1] < two[3] and two[1] < one[3];
}

test "pressed neighbours melt into one, idle ones stay apart" {
    const shape: KeyShape = .{ .index = 0, .x = 0.0, .y = 0.0, .width = 40.0, .height = 40.0, .angle = 0.0 };
    var beside = shape;
    beside.x = 45.0;
    const one: Drop = .{ .shape = shape, .accent = null, .ink = white, .filled = 1.0 };
    const two: Drop = .{ .shape = beside, .accent = null, .ink = white, .filled = 1.0 };
    // Halfway between them is outside both, but inside the two together.
    const a = sample(&one, .{ 0.0, 1.0 }, 42.5, 20.0);
    const b = sample(&two, .{ 0.0, 1.0 }, 42.5, 20.0);
    try std.testing.expect(a.distance > 0.0 and b.distance > 0.0);
    try std.testing.expect(melt(a, b, melt_range).distance < 0.0);
    try std.testing.expect(melt(a, b, 0.0).distance > 0.0);
    try std.testing.expect(touching(shape, beside));
    beside.x = 90.0;
    try std.testing.expect(!touching(shape, beside));
}

test "the shadow stays too faint for hyprglass to take for glass" {
    try std.testing.expect(shadow_alpha < 0.1 and body_alpha > 0.1);
}
