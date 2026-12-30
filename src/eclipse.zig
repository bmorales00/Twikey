//! The eclipse style: plates of black iron, their light cut in by pen as in
//! old ink drawings: close, tapered strokes laid side by side. A pressed key
//! turns solid red and throws a burst of red off the board. Between the halves
//! hangs a black sun. Two inks only, so nothing is shaded or see-through.

const std = @import("std");
const c = @import("c");
const darknessflame = @import("darknessflame.zig");
const chance = darknessflame.chance;
const between = darknessflame.between;
const keyface = @import("keyface.zig");
const KeyShape = keyface.KeyShape;
const Rect = keyface.Rect;
const mix = keyface.mix;
const setColor = keyface.setColor;
const theme_mod = @import("theme.zig");
const Color = theme_mod.Color;
const Theme = theme_mod.Theme;

/// Adds a pen stroke through `middle`: it swells from a point and tapers to
/// another, bowed sideways by `bend`.
fn addStroke(cr: *c.cairo_t, middle: [2]f64, angle: f64, length: f64, width: f64, bend: f64) void {
    const along = [2]f64{ @cos(angle), @sin(angle) };
    const from = [2]f64{ middle[0] - along[0] * length / 2.0, middle[1] - along[1] * length / 2.0 };
    const to = [2]f64{ middle[0] + along[0] * length / 2.0, middle[1] + along[1] * length / 2.0 };
    // Fattest a little before its middle.
    const belly = [2]f64{ middle[0] - along[0] * length * 0.08 - along[1] * bend, middle[1] - along[1] * length * 0.08 + along[0] * bend };
    const out = [2]f64{ -along[1] * width, along[0] * width };
    c.cairo_move_to(cr, from[0], from[1]);
    c.cairo_curve_to(cr, belly[0] + out[0], belly[1] + out[1], belly[0] + out[0], belly[1] + out[1], to[0], to[1]);
    c.cairo_curve_to(cr, belly[0] - out[0], belly[1] - out[1], belly[0] - out[0], belly[1] - out[1], from[0], from[1]);
    c.cairo_close_path(cr);
}

/// A band of light or shade: strokes side by side across a line.
const Fold = struct {
    from: [2]f64,
    to: [2]f64,
    /// How far across the line the strokes reach, and which way they run.
    reach: f64,
    angle: f64,
    width: f64,
};

/// Between one stroke of a fold and the next, and the least that may be on
/// screen, in pixels: any closer, strokes blur into a checkerboard.
const pen_gap: f64 = 2.0;
const least_gap: f64 = 2.7;

fn addFold(cr: *c.cairo_t, fold: Fold, seed: usize) void {
    // Small keys get fewer, broader strokes.
    const broader = @max(1.0, least_gap / keyface.screenPixels(cr, pen_gap));
    const length = std.math.hypot(fold.to[0] - fold.from[0], fold.to[1] - fold.from[1]);
    const count: usize = @trunc(@max(length / (pen_gap * broader), 1.0));
    const phase = chance(seed, 0) * 6.0;
    for (0..count) |index| {
        const at = 1 + index * 5;
        // The pen skips now and then.
        if (chance(seed, at) < 0.05) continue;
        const t = @as(f64, @floatFromInt(index)) / @as(f64, @floatFromInt(count));
        const reach = fold.reach * (0.66 + 0.24 * @sin(t * 5.0 + phase) + between(-0.14, 0.18, chance(seed, at + 1)));
        const angle = fold.angle + (t - 0.5) * 0.35 + (chance(seed, at + 2) - 0.5) * 0.06;
        addStroke(
            cr,
            .{ between(fold.from[0], fold.to[0], t), between(fold.from[1], fold.to[1], t) },
            angle,
            reach,
            fold.width * broader * between(0.8, 1.25, chance(seed, at + 3)),
            between(0.2, 1.0, chance(seed, at + 4)),
        );
    }
}

/// Adds a plate's outline: corners out of true, edges uneven, a bite or two
/// knocked out. It stays inside the key's box, as pressed keys are copied
/// from the cached board by it. `rough`: how far its edges stray, 0 to 1.
fn addPlate(cr: *c.cairo_t, shape: KeyShape, rough: f64) void {
    const seed = shape.index + 21000;
    const w = shape.width;
    const h = shape.height;
    var corners: [4][2]f64 = .{ .{ 0.0, 0.0 }, .{ w, 0.0 }, .{ w, h }, .{ 0.0, h } };
    for (&corners, 0..) |*corner, index| {
        for (corner, 0..) |*value, axis| {
            const in = chance(seed, index * 2 + axis) * 2.1 * rough;
            value.* += if (value.* == 0.0) in else -in;
        }
    }
    for (0..4) |side| {
        const a = corners[side];
        const b = corners[(side + 1) % 4];
        const length = std.math.hypot(b[0] - a[0], b[1] - a[1]);
        const in = [2]f64{ -(b[1] - a[1]) / length, (b[0] - a[0]) / length };
        const bite = between(0.15, 0.85, chance(seed, 20 + side));
        const depth = if (chance(seed, 30 + side) < 0.55) between(1.2, 3.2, chance(seed, 40 + side)) else 0.0;
        const points: usize = @trunc(length / 2.4);
        for (0..points) |index| {
            const t = @as(f64, @floatFromInt(index)) / @as(f64, @floatFromInt(points));
            const off = 0.7 * rough * chance(seed, 100 + side * 200 + index) + depth * @max(0.0, 1.0 - @abs(t - bite) / 0.07);
            c.cairo_line_to(cr, between(a[0], b[0], t) + in[0] * off, between(a[1], b[1], t) + in[1] * off);
        }
    }
    c.cairo_close_path(cr);
}

/// Adds a struck edge: overlapping strokes from `from` to `to`.
fn addEdge(cr: *c.cairo_t, from: [2]f64, to: [2]f64, width: f64, seed: usize) void {
    const length = std.math.hypot(to[0] - from[0], to[1] - from[1]);
    const angle = std.math.atan2(to[1] - from[1], to[0] - from[0]);
    const count: usize = @trunc(@max(length / 9.0, 2.0));
    for (0..count) |index| {
        if (chance(seed, index * 3) < 0.07) continue;
        const t = (@as(f64, @floatFromInt(index)) + 0.5) / @as(f64, @floatFromInt(count));
        addStroke(
            cr,
            .{ between(from[0], to[0], t), between(from[1], to[1], t) + (chance(seed, index * 3 + 1) - 0.5) * 0.6 },
            angle,
            length / @as(f64, @floatFromInt(count)) * 1.35,
            width * between(0.75, 1.3, chance(seed, index * 3 + 2)),
            0.0,
        );
    }
}

fn addDisc(cr: *c.cairo_t, x: f64, y: f64, radius: f64) void {
    c.cairo_new_sub_path(cr);
    c.cairo_arc(cr, x, y, radius, 0.0, 2.0 * std.math.pi);
}

/// What `drawKey` needs to know about a key besides its shape.
pub const Look = struct {
    pressed: bool,
    mapped: bool,
    faded: bool,
    /// The key's own colour, when it has one.
    accent: ?Color,
    /// Riveted on: keys labelled with more than one letter. With a second
    /// label along the foot, only at the top.
    rivets: enum { none, top, all },
};

/// A key's face, in its own frame, without its label or burst.
pub fn drawKey(cr: *c.cairo_t, shape: KeyShape, look: Look, theme: *const Theme) void {
    const w = shape.width;
    const h = shape.height;
    const seed = shape.index * 16 + 23000;
    const strength: f64 = if (look.pressed) 1.0 else keyface.byState(look.mapped, look.faded, 0.30, 0.5, 1.0);
    const iron = if (look.pressed) theme.cyan else theme.black;
    const ink = if (look.pressed) theme.black else theme.foreground;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_new_path(cr);
    // Pressed, flush with its box, so its burst joins it.
    addPlate(cr, shape, if (look.pressed) 0.2 else 1.0);
    setColor(cr, iron, strength);
    c.cairo_fill_preserve(cr);
    if (!look.mapped) return c.cairo_new_path(cr);
    c.cairo_clip(cr);
    if (look.pressed) {
        // Shade in the lower right corner, clear of the label.
        addFold(cr, .{ .from = .{ w * 0.60, h + 1.0 }, .to = .{ w + 1.0, h * 0.60 }, .reach = 15.0, .angle = 0.66, .width = 0.85 }, seed);
        addFold(cr, .{ .from = .{ 0.0, h * 0.62 }, .to = .{ 0.0, h }, .reach = 10.0, .angle = 0.1, .width = 0.65 }, seed + 1);
        // No edge drawn where the burst leaves it, up and to the sides.
        addEdge(cr, .{ 1.0, h - 1.2 }, .{ w - 1.0, h - 1.2 }, 1.0, seed + 2);
        setColor(cr, ink, 1.0);
        c.cairo_fill(cr);
    } else {
        // Light from the upper left, over the corner.
        addFold(cr, .{
            .from = .{ -1.0, h * between(0.48, 0.60, chance(seed, 900)) },
            .to = .{ @min(w, h * 1.3) * between(0.60, 0.80, chance(seed, 901)), -1.0 },
            .reach = 22.0,
            .angle = 0.79 + (chance(seed, 902) - 0.5) * 0.16,
            .width = 0.62,
        }, seed);
        addFold(cr, .{ .from = .{ 0.0, h * 0.32 }, .to = .{ @min(w, h) * 0.38, 0.0 }, .reach = 13.0, .angle = 0.74, .width = 0.75 }, seed + 1);
        addEdge(cr, .{ 1.6, 1.8 }, .{ w - 1.6, 1.8 }, 0.95, seed + 2);
        addEdge(cr, .{ 1.8, 1.6 }, .{ 1.8, h - 1.6 }, 0.95, seed + 3);
        setColor(cr, ink, strength);
        c.cairo_fill(cr);
        // A little light back on the far corner, in the key's own colour.
        addFold(cr, .{ .from = .{ w * 0.66, h + 0.5 }, .to = .{ w + 0.5, h * 0.66 }, .reach = 9.0, .angle = 0.75, .width = 0.5 }, seed + 4);
        addEdge(cr, .{ w - 1.7, 2.0 }, .{ w - 1.7, h - 1.6 }, 0.6, seed + 5);
        addEdge(cr, .{ 2.0, h - 1.7 }, .{ w - 1.6, h - 1.7 }, 0.6, seed + 6);
        setColor(cr, look.accent orelse ink, strength);
        c.cairo_fill(cr);
        // A nick from use.
        const x = w * between(0.15, 0.85, chance(seed, 910));
        const y = h * between(0.70, 0.90, chance(seed, 911));
        addStroke(cr, .{ x, y }, between(-1.0, -0.4, chance(seed, 912)), between(6.0, 13.0, chance(seed, 913)), 0.45, 0.0);
        setColor(cr, ink, strength * 0.8);
        c.cairo_fill(cr);
    }
    const rows: usize = switch (look.rivets) {
        .none => 0,
        .top => 1,
        .all => 2,
    };
    if (rows > 0) for ([_]struct { [2]f64, f64, Color }{
        .{ .{ 0.0, 0.0 }, 3.4, iron },
        .{ .{ 0.0, 0.0 }, 2.1, ink },
        .{ .{ 0.4, 0.5 }, 1.5, iron },
        .{ .{ -0.4, -0.5 }, 0.7, ink },
    }) |ring| {
        const at, const radius, const color = ring;
        for (0..rows * 2) |index| {
            const x = if (index % 2 == 0) 6.2 else w - 6.2;
            const y = if (index < 2) 6.2 else h - 6.2;
            addDisc(cr, x + at[0], y + at[1], radius);
        }
        setColor(cr, color, strength);
        c.cairo_fill(cr);
    };
}

/// Turns the key's frame for its label: letters lean, each cut by hand.
pub fn leanLabel(cr: *c.cairo_t, shape: KeyShape) void {
    c.cairo_translate(cr, shape.width / 2.0, shape.height / 2.0);
    c.cairo_rotate(cr, (chance(shape.index + 25000, 0) - 0.5) * 0.09);
    var slant: c.cairo_matrix_t = undefined;
    c.cairo_matrix_init(&slant, 1.0, 0.0, -0.10, 1.0, 0.0, 0.0);
    c.cairo_transform(cr, &slant);
    c.cairo_translate(cr, -shape.width / 2.0, -shape.height / 2.0);
}

/// How long a burst takes to land, in seconds.
pub const burst_time: f64 = 0.15;

/// How far a burst has flown `age` seconds after the press: four drawings,
/// the third past where it settles.
pub fn burstAt(age: f64) f64 {
    const drawings = [_]f64{ 0.45, 0.85, 1.12 };
    const drawing = @max(age, 0.0) / burst_time * drawings.len;
    return if (drawing < drawings.len) drawings[@trunc(drawing)] else 1.0;
}

/// How far a burst reaches past its key, when it flies furthest.
const burst_reach: f64 = 31.0;

/// Everything `drawBurst` may paint for a key.
pub fn burstBounds(shape: KeyShape) Rect {
    const sin = @abs(@sin(shape.angle));
    const cos = @abs(@cos(shape.angle));
    const half_width = (shape.width * cos + shape.height * sin) / 2.0 + burst_reach;
    const half_height = (shape.width * sin + shape.height * cos) / 2.0 + burst_reach;
    return .{
        .x = shape.x + shape.width / 2.0 - half_width,
        .y = shape.y + shape.height / 2.0 - half_height,
        .width = half_width * 2.0,
        .height = half_height * 2.0,
    };
}

/// The red a press throws off, drawn on the board under the key's face: dry
/// streaks up and outwards, and specks all round. `flown` is `burstAt`.
pub fn drawBurst(cr: *c.cairo_t, shape: KeyShape, flown: f64, alpha: f64, theme: *const Theme) void {
    const seed = shape.index + 27000;
    const center = [2]f64{ shape.x + shape.width / 2.0, shape.y + shape.height / 2.0 };
    // Away from the middle of the board.
    const heading: f64 = if (center[0] < keyface.canvas_width / 2.0) -2.25 else std.math.pi + 2.25;
    c.cairo_new_path(cr);
    for (0..84) |index| {
        const at = index * 6;
        // Two draws make the middle likelier.
        const aside = (chance(seed, at) + chance(seed, at + 1) - 1.0) * 1.15;
        const force = 1.0 - @abs(aside) / 1.5;
        const angle = heading + aside;
        const shift = between(-6.0, 6.0, chance(seed, at + 2));
        const length = between(7.0, 25.0, chance(seed, at + 3)) * force * flown;
        const far = between(2.0, 27.0 / 1.12, std.math.pow(f64, chance(seed, at + 4), 1.7)) * force * flown;
        // From just under the key: a fading face would show any more.
        const out = edgeAt(shape, angle) + @max(far - length / 2.0, length / 2.0 - 3.0);
        addStroke(
            cr,
            .{ center[0] + @cos(angle) * out - @sin(angle) * shift, center[1] + @sin(angle) * out + @cos(angle) * shift },
            angle,
            length,
            between(0.4, 1.5, chance(seed, at + 5)) * force,
            0.3,
        );
    }
    for (0..110) |index| {
        const at = 1000 + index * 5;
        const angle = if (chance(seed, at) < 0.8)
            heading + (chance(seed, at + 1) + chance(seed, at + 2) - 1.0) * 1.7
        else
            chance(seed, at + 1) * 2.0 * std.math.pi;
        const out = edgeAt(shape, angle) + 25.0 * std.math.pow(f64, chance(seed, at + 3), 1.4) * flown;
        const size = between(0.3, 1.5, std.math.pow(f64, chance(seed, at + 4), 5.0));
        // Stretched the way it flew.
        addStroke(cr, .{ center[0] + @cos(angle) * out, center[1] + @sin(angle) * out }, angle, size * 3.6, size * 1.1, 0.0);
    }
    setColor(cr, theme.cyan, alpha);
    c.cairo_fill(cr);
}

/// How far a key's edge is from its middle, towards `angle` on the board.
fn edgeAt(shape: KeyShape, angle: f64) f64 {
    const cos = @max(@abs(@cos(angle - shape.angle)), 1e-6);
    const sin = @max(@abs(@sin(angle - shape.angle)), 1e-6);
    return @min(shape.width / 2.0 / cos, shape.height / 2.0 / sin);
}

/// The widest `drawSun` spreads.
pub const sun_reach: f64 = 64.0;

/// The black sun between the halves, light turning round it, at most `reach`
/// from (x, y).
pub fn drawSun(cr: *c.cairo_t, x: f64, y: f64, reach: f64, theme: *const Theme) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_translate(cr, x, y);
    c.cairo_scale(cr, reach / sun_reach, reach / sun_reach);
    const radius: f64 = 25.0;
    const rings = 13;
    c.cairo_new_path(cr);
    setColor(cr, theme.cyan, 1.0);
    for (0..rings) |ring| {
        const outward = @as(f64, @floatFromInt(ring)) / rings;
        const out = radius + outward * (sun_reach - radius - 3.0);
        const count: usize = @trunc(out * 2.6 * (1.0 - outward * 0.75));
        for (0..count) |index| {
            const seed = 29000 + ring;
            const angle = chance(seed, index * 4) * 2.0 * std.math.pi;
            // Nearly along the ring, falling outwards.
            const turned = angle + 1.22 + (chance(seed, index * 4 + 1) - 0.5) * 0.16;
            addStroke(cr, .{ @cos(angle) * out, @sin(angle) * out }, turned, between(5.0, 11.0, chance(seed, index * 4 + 2)), 1.05 * (1.0 - outward * 0.8), -0.6);
        }
        c.cairo_fill(cr);
    }
    for (0..90) |index| {
        const angle = @as(f64, @floatFromInt(index)) / 90.0 * 2.0 * std.math.pi;
        const out = radius + (chance(29500, index) - 0.5) * 0.8;
        c.cairo_line_to(cr, @cos(angle) * out, @sin(angle) * out);
    }
    c.cairo_close_path(cr);
    setColor(cr, mix(theme.black, .{ .r = 0.0, .g = 0.0, .b = 0.0 }, 0.7), 1.0);
    c.cairo_fill(cr);
}

test "a burst overshoots, then settles" {
    try std.testing.expect(burstAt(0.0) < burstAt(burst_time * 0.5));
    try std.testing.expect(burstAt(burst_time * 0.9) > 1.0);
    try std.testing.expectEqual(1.0, burstAt(burst_time));
    try std.testing.expectEqual(1.0, burstAt(60.0));
}

/// Fails if anything on `surface` (`size` square) lies outside `bounds`.
fn expectInside(cr: *c.cairo_t, surface: *c.cairo_surface_t, size: i32, bounds: Rect) !void {
    c.cairo_set_operator(cr, c.CAIRO_OPERATOR_CLEAR);
    c.cairo_rectangle(cr, @floor(bounds.x), @floor(bounds.y), @ceil(bounds.width) + 1.0, @ceil(bounds.height) + 1.0);
    c.cairo_fill(cr);
    c.cairo_surface_flush(surface);
    const bytes: usize = @intCast(c.cairo_image_surface_get_stride(surface) * size);
    try std.testing.expect(std.mem.allEqual(u8, c.cairo_image_surface_get_data(surface)[0..bytes], 0));
}

test "a burst stays inside its bounds, and a face inside its key" {
    const theme: Theme = .{};
    const size = 200;
    for ([_]f64{ 0.0, 0.7, -0.7 }) |angle| for (0..72) |index| {
        const shape: KeyShape = .{ .index = index, .x = 78.0, .y = 78.0, .width = 43.0, .height = 43.0, .angle = angle };
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, size, size).?;
        defer c.cairo_surface_destroy(surface);
        const cr = c.cairo_create(surface).?;
        defer c.cairo_destroy(cr);
        for ([_]f64{ 0.45, 1.0, 1.12 }) |flown| drawBurst(cr, shape, flown, 1.0, &theme);
        try expectInside(cr, surface, size, burstBounds(shape));
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_OVER);
        c.cairo_translate(cr, shape.x, shape.y);
        for ([_]bool{ false, true }) |pressed| {
            drawKey(cr, shape, .{ .pressed = pressed, .mapped = true, .faded = false, .accent = null, .rivets = .all }, &theme);
        }
        try expectInside(cr, surface, size, .{ .x = 0.0, .y = 0.0, .width = shape.width - 1.0, .height = shape.height - 1.0 });
    };
}
