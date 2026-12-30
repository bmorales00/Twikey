//! The darknessflame style: keys brushed in black ink, rough and crooked as an
//! old anime cel. A pressed key burns with black flame, edged in violet, for as
//! long as it is held. Shapes are filled rather than stroked or clipped, which
//! costs Cairo several times as much.

const std = @import("std");
const c = @import("c");
const keyface = @import("keyface.zig");
const KeyShape = keyface.KeyShape;
const Rect = keyface.Rect;
const mix = keyface.mix;
const setColor = keyface.setColor;
const theme_mod = @import("theme.zig");
const Color = theme_mod.Color;
const Theme = theme_mod.Theme;

/// A fixed number from 0 to 1 for each `seed` and `at`: every key is brushed
/// its own way, and the same way each time.
pub fn chance(seed: usize, at: usize) f64 {
    var bits: u64 = @as(u64, seed) *% 0x9e3779b97f4a7c15 +% @as(u64, at) *% 0xc2b2ae3d27d4eb4f +% 0x165667b19e3779f9;
    bits = (bits ^ (bits >> 30)) *% 0xbf58476d1ce4e5b9;
    bits = (bits ^ (bits >> 27)) *% 0x94d049bb133111eb;
    return @as(f64, @floatFromInt((bits ^ (bits >> 31)) >> 11)) / (1 << 53);
}

pub fn between(from: f64, to: f64, amount: f64) f64 {
    return from + (to - from) * amount;
}

/// The smoke-grey of the flames' outer tongues, and their pale heart.
fn smoke(theme: *const Theme) Color {
    return mix(theme.dim, theme.foreground, 0.22);
}

fn heart(theme: *const Theme) Color {
    return mix(mix(theme.dim, theme.foreground, 0.62), theme.cyan, 0.12);
}

/// How long a flame takes to rise from a press, in seconds.
pub const rise_time: f64 = 0.16;

/// Flames move by this many drawings a second, as in hand-drawn animation.
const drawings: f64 = 12.0;

/// The time of the drawing on show at `clock`.
pub fn drawingAt(clock: f64) f64 {
    return @floor(clock * drawings) / drawings;
}

/// How high the flame stands `age` seconds after the press: it leaps a little
/// past its height, then settles.
pub fn riseAt(age: f64) f64 {
    const t = std.math.clamp(age / rise_time, 0.0, 1.0);
    const left = 1.0 - t;
    return 1.0 - left * left * left + 0.18 * @sin(std.math.pi * t) * t;
}

/// How far a flame reaches from its key: up, and to each side.
const reach_up: f64 = 38.0;
const reach_aside: f64 = 14.0;

/// Everything `drawFlame` may paint for a key.
pub fn flameBounds(shape: KeyShape) Rect {
    const sin = @abs(@sin(shape.angle));
    const cos = @abs(@cos(shape.angle));
    const half_width = (shape.width * cos + shape.height * sin) / 2.0 + reach_aside;
    const half_height = (shape.width * sin + shape.height * cos) / 2.0;
    const x = shape.x + shape.width / 2.0;
    const y = shape.y + shape.height / 2.0;
    return .{ .x = x - half_width, .y = y - half_height - reach_up, .width = half_width * 2.0, .height = half_height * 2.0 + reach_up };
}

/// Where flames take hold: the edges of a key that face up on the board,
/// left to right, however the key is turned.
const Hearth = struct {
    /// Up to two edges: where each starts, which way it runs, how long it is
    /// and how squarely it faces up.
    edges: [2]Edge,
    count: usize,

    /// `depth`: how far roots may cover the face; labels run up to its sides.
    const Edge = struct { from: [2]f64, along: [2]f64, length: f64, up: f64, depth: f64 };

    fn of(shape: KeyShape) Hearth {
        const sin = @sin(shape.angle);
        const cos = @cos(shape.angle);
        const w = shape.width / 2.0;
        const h = shape.height / 2.0;
        const center = [2]f64{ shape.x + w, shape.y + h };
        // Every edge, in the key's own frame, clockwise from the top.
        const corners = [_][2]f64{ .{ -w, -h }, .{ w, -h }, .{ w, h }, .{ -w, h } };
        var hearth: Hearth = .{ .edges = undefined, .count = 0 };
        for (0..4) |side| {
            const a = corners[side];
            const b = corners[(side + 1) % 4];
            const from = [2]f64{ center[0] + a[0] * cos - a[1] * sin, center[1] + a[0] * sin + a[1] * cos };
            const to = [2]f64{ center[0] + b[0] * cos - b[1] * sin, center[1] + b[0] * sin + b[1] * cos };
            const length = std.math.hypot(to[0] - from[0], to[1] - from[1]);
            // Clockwise, an edge that faces up runs to the right.
            const up = (to[0] - from[0]) / length;
            if (up < 0.25 or hearth.count == 2) continue;
            hearth.edges[hearth.count] = .{ .from = from, .along = .{ (to[0] - from[0]) / length, (to[1] - from[1]) / length }, .length = length, .up = up, .depth = if (side == 0) 1.0 else 0.35 };
            hearth.count += 1;
        }
        if (hearth.count == 2 and hearth.edges[1].from[0] < hearth.edges[0].from[0]) std.mem.swap(Edge, &hearth.edges[0], &hearth.edges[1]);
        return hearth;
    }

    /// The point `share` (0 to 1) of the way along, and how squarely it
    /// faces up. Corners are left out: they are round.
    fn at(hearth: *const Hearth, share: f64) struct { [2]f64, f64 } {
        const inset: f64 = 4.0;
        var total: f64 = 0.0;
        for (hearth.edges[0..hearth.count]) |edge| total += edge.length - inset * 2.0;
        var left = std.math.clamp(share, 0.0, 1.0) * total;
        for (hearth.edges[0..hearth.count], 0..) |edge, index| {
            const room = edge.length - inset * 2.0;
            if (left <= room or index + 1 == hearth.count) {
                const along = inset + @min(left, room);
                return .{ .{ edge.from[0] + edge.along[0] * along, edge.from[1] + edge.along[1] * along }, edge.up };
            }
            left -= room;
        }
        unreachable;
    }
};

/// A row of tongues of flame.
const Tongues = struct {
    count: usize,
    shortest: f64,
    longest: f64,
    /// Half as wide as a tongue is at its root.
    width: f64,
    /// Which of the key's rows this is, so they differ.
    row: usize,
    /// How much of its width each tongue is drawn at: less for a heart inside.
    share: f64 = 1.0,
    /// Drawn this much larger all round: under itself, it makes an outline.
    grown: f64 = 0.0,
    /// Moved by this much, as paint that missed its line.
    slip: [2]f64 = .{ 0.0, 0.0 },
    /// Seconds on the clock they move by; null stands still.
    clock: ?f64 = null,
    height: f64 = 1.0,
};

/// Adds a row of tongues to the current path. Each is a stroke that narrows
/// as it rises, swaying, and curls over at its tip.
fn addTongues(cr: *c.cairo_t, shape: KeyShape, tongues: Tongues) void {
    const hearth: Hearth = .of(shape);
    if (hearth.count == 0) return;
    const steps = 11;
    // The lines are drawn anew, by hand, for each drawing.
    const drawing: usize = if (tongues.clock) |clock| @trunc(@mod(@round(clock * drawings), 512.0)) else 0;
    // Rooted this far inside the key's edge, under its face.
    const root: f64 = 3.0;
    for (0..tongues.count) |index| {
        const seed = shape.index * 64 + tongues.row * 16 + index;
        const place = (@as(f64, @floatFromInt(index)) + 0.5 + (chance(seed, 0) - 0.5) * 0.55) / @as(f64, @floatFromInt(tongues.count));
        const at, const up = hearth.at(place);
        const phase = chance(seed, 1) * 2.0 * std.math.pi;
        var length = between(tongues.shortest, tongues.longest, std.math.pow(f64, chance(seed, 2), 1.4)) * (0.45 + 0.55 * up) * (1.1 - 0.35 * @abs(place * 2.0 - 1.0));
        if (tongues.clock) |clock| length *= 0.88 + 0.12 * @sin(clock * between(7.0, 12.0, chance(seed, 3)) + phase);
        length = length * tongues.height + root + tongues.grown * 1.6;
        const curl: f64 = (if (chance(seed, 4) < 0.25) @as(f64, -1.0) else 1.0) * between(0.7, 1.2, chance(seed, 5));
        const base = tongues.width * tongues.share * between(0.75, 1.2, chance(seed, 6)) * @min(1.0, 0.4 + 0.6 * tongues.height);
        var heading = -std.math.pi / 2.0 - between(0.1, 0.5, chance(seed, 7));
        var x = at[0] + tongues.slip[0];
        var y = at[1] + root + tongues.slip[1];
        var left: [steps + 1][2]f64 = undefined;
        var right: [steps + 1][2]f64 = undefined;
        for (0..steps + 1) |step| {
            const t = @as(f64, @floatFromInt(step)) / steps;
            const sway = if (tongues.clock) |clock| 0.42 * t * @sin(t * 5.0 - clock * 8.0 + phase) else 0.0;
            const angle = heading + sway;
            const half = base * (0.8 * std.math.pow(f64, 1.0 - t, 1.15) + 0.2 * @sqrt(1.0 - t)) * (1.0 + 0.15 * @sin(t * 6.0 + phase));
            // Torn, not smooth, except at the root and the tip.
            const torn = 0.34 * @min(half, 2.4) * @sin(t * std.math.pi);
            const near = half + (chance(seed, 20 + step + drawing * 64) - 0.5) * 2.0 * torn + tongues.grown;
            const far = half + (chance(seed, 40 + step + drawing * 64) - 0.5) * 2.0 * torn + tongues.grown;
            left[step] = .{ x + @sin(angle) * near, y - @cos(angle) * near };
            right[step] = .{ x - @sin(angle) * far, y + @cos(angle) * far };
            heading += (0.95 * @cos(t * 4.2 + 0.3) + curl * @max(0.0, t - 0.62) * 7.5) * 2.0 / steps;
            x += @cos(angle) * length / steps;
            y += @sin(angle) * length / steps;
        }
        c.cairo_new_sub_path(cr);
        for (left) |point| c.cairo_line_to(cr, point[0], point[1]);
        for (0..steps) |step| c.cairo_line_to(cr, right[steps - 1 - step][0], right[steps - 1 - step][1]);
        c.cairo_close_path(cr);
    }
}

/// The flames over a pressed key. `heat` is 1 while it is held and falls to 0
/// as it dies down; `rise` is how high they have grown (`riseAt`).
pub fn drawFlame(cr: *c.cairo_t, shape: KeyShape, heat: f64, rise: f64, time: f64, theme: *const Theme) void {
    const clock = drawingAt(time);
    const height = std.math.pow(f64, heat, 0.7) * rise;
    const alpha = @min(1.0, heat * 3.0);
    c.cairo_new_path(cr);
    // Smoke-grey tongues in an ink line, their paint a little off it, with
    // paler hearts.
    const smoky: Tongues = .{ .count = 6, .shortest = 12.0, .longest = 30.0, .width = 6.6, .row = 0, .clock = clock, .height = height };
    var layer = smoky;
    layer.grown = 0.9;
    fillTongues(cr, shape, layer, theme.black, 0.95 * alpha);
    layer = smoky;
    layer.slip = .{ 0.55, -0.35 };
    fillTongues(cr, shape, layer, smoke(theme), alpha);
    layer.share = 0.42;
    fillTongues(cr, shape, layer, heart(theme), 0.85 * alpha);
    // Black flame over them, its edge alight.
    const dark: Tongues = .{ .count = 5, .shortest = 7.0, .longest = 21.0, .width = 6.6, .row = 1, .clock = clock, .height = height };
    layer = dark;
    layer.grown = 2.1;
    fillTongues(cr, shape, layer, theme.cyan, 0.28 * alpha);
    layer.grown = 0.95;
    fillTongues(cr, shape, layer, mix(theme.cyan, theme.foreground, 0.15), 0.95 * alpha);
    fillTongues(cr, shape, dark, theme.black, alpha);
    // Their roots go under the key's ink, so nothing marks where they leave it.
    const hearth: Hearth = .of(shape);
    for (hearth.edges[0..hearth.count]) |edge| {
        const down = [2]f64{ -edge.along[1], edge.along[0] };
        for ([_][2]f64{ .{ 2.0, 0.7 }, .{ edge.length - 2.0, 0.7 }, .{ edge.length - 2.0, 7.0 }, .{ edge.length * 0.7, 8.6 }, .{ edge.length * 0.35, 6.4 }, .{ 2.0, 7.8 } }) |point| {
            c.cairo_line_to(cr, edge.from[0] + edge.along[0] * point[0] + down[0] * point[1] * edge.depth, edge.from[1] + edge.along[1] * point[0] + down[1] * point[1] * edge.depth);
        }
        c.cairo_close_path(cr);
    }
    setColor(cr, theme.black, alpha);
    c.cairo_fill(cr);
    drawEmbers(cr, shape, height, alpha, clock, theme);
}

fn fillTongues(cr: *c.cairo_t, shape: KeyShape, tongues: Tongues, color: Color, alpha: f64) void {
    addTongues(cr, shape, tongues);
    setColor(cr, color, alpha);
    c.cairo_fill(cr);
}

/// Flecks of flame that come loose, rise and go out.
fn drawEmbers(cr: *c.cairo_t, shape: KeyShape, height: f64, alpha: f64, clock: f64, theme: *const Theme) void {
    const hearth: Hearth = .of(shape);
    if (hearth.count == 0) return;
    for (0..3) |index| {
        const seed = shape.index * 64 + 48 + index;
        const life = clock * between(0.9, 1.5, chance(seed, 0)) + chance(seed, 1);
        const age = life - @floor(life);
        // Another place each time around.
        const round: usize = @trunc(@mod(@floor(life), 997.0));
        const at, _ = hearth.at(chance(seed, 2 + round));
        const x = at[0] + 3.0 * @sin(age * 6.0 + chance(seed, 1) * 6.0);
        const y = at[1] - (12.0 + 21.0 * age) * height;
        const size = 1.5 * (1.0 - age) * height;
        if (size < 0.2) continue;
        c.cairo_new_path(cr);
        c.cairo_move_to(cr, x, y - size * 1.9);
        c.cairo_curve_to(cr, x + size, y - size * 0.4, x + size, y + size, x, y + size);
        c.cairo_curve_to(cr, x - size, y + size, x - size, y - size * 0.4, x, y - size * 1.9);
        setColor(cr, if (index == 0) theme.cyan else smoke(theme), alpha * (1.0 - age * 0.5));
        c.cairo_fill(cr);
    }
}

/// The low flames along a key at rest.
pub fn drawWisps(cr: *c.cairo_t, shape: KeyShape, theme: *const Theme) void {
    c.cairo_new_path(cr);
    var wisps: Tongues = .{ .count = 5, .shortest = 0.5, .longest = 9.0, .width = 6.0, .row = 2, .grown = 0.6 };
    fillTongues(cr, shape, wisps, theme.black, 0.85);
    wisps.grown = 0.0;
    wisps.slip = .{ 0.5, -0.2 };
    fillTongues(cr, shape, wisps, mix(smoke(theme), theme.black, 0.18), 0.92);
}

/// Adds a block laid down with a worn brush: its corners out of true, its
/// edges uneven and chipped, frayed on the right, where the brush left it.
fn addBlock(cr: *c.cairo_t, shape: KeyShape, grown: f64) void {
    const seed = shape.index + 5000;
    var corners: [4][2]f64 = .{ .{ 0.9, 0.9 }, .{ shape.width - 0.9, 0.9 }, .{ shape.width - 0.9, shape.height - 0.9 }, .{ 0.9, shape.height - 0.9 } };
    for (&corners, 0..) |*corner, index| {
        corner[0] += (chance(seed, 700 + index) - 0.5) * 2.8;
        corner[1] += (chance(seed, 710 + index) - 0.5) * 2.4;
    }
    var count: usize = 0;
    for (0..4) |side| {
        const a = corners[side];
        const b = corners[(side + 1) % 4];
        const length = std.math.hypot(b[0] - a[0], b[1] - a[1]);
        const in = [2]f64{ -(b[1] - a[1]) / length, (b[0] - a[0]) / length };
        const points: usize = @trunc(length / 2.0);
        for (1..points) |index| {
            const rough: f64 = if (side == 1) 2.6 else 1.3;
            var off = (chance(seed, count) - 0.35) * rough;
            // A chip here and there.
            if (chance(seed, count + 600) > 0.92) off += 1.7;
            off -= grown;
            count += 1;
            const along = @as(f64, @floatFromInt(index)) / @as(f64, @floatFromInt(points));
            c.cairo_line_to(cr, between(a[0], b[0], along) + in[0] * off, between(a[1], b[1], along) + in[1] * off);
        }
    }
    c.cairo_close_path(cr);
}

/// Adds a fleck: small enough that three sides will do.
fn addFleck(cr: *c.cairo_t, x: f64, y: f64, size: f64) void {
    c.cairo_move_to(cr, x - size, y - size * 0.6);
    c.cairo_line_to(cr, x + size * 1.1, y - size * 0.2);
    c.cairo_line_to(cr, x - size * 0.2, y + size * 1.2);
    c.cairo_close_path(cr);
}

/// Adds a hard-edged patch of shade or light down one corner of a key, its
/// inner edge torn, as cel paint was laid.
fn addPatch(cr: *c.cairo_t, shape: KeyShape, seed: usize, low: bool) void {
    const w = shape.width;
    const h = shape.height;
    const corner = if (low) [2]f64{ 2.6, h - 2.6 } else [2]f64{ w - 3.4, 2.6 };
    const across = @as(f64, if (low) 1.0 else -1.0) * w * between(0.45, 0.72, chance(seed, 0));
    const along = @as(f64, if (low) -1.0 else 1.0) * h * between(0.38, 0.62, chance(seed, 1));
    c.cairo_move_to(cr, corner[0], corner[1]);
    c.cairo_line_to(cr, corner[0] + across, corner[1]);
    for (1..7) |index| {
        const t = @as(f64, @floatFromInt(index)) / 7.0;
        const pull = between(0.55, 1.08, chance(seed, 2 + index));
        c.cairo_line_to(cr, corner[0] + across * (1.0 - t) * pull, corner[1] + along * t * pull);
    }
    c.cairo_line_to(cr, corner[0], corner[1] + along);
    c.cairo_close_path(cr);
}

/// Adds one stroke of a dry brush, pointed at both ends.
fn addStroke(cr: *c.cairo_t, from: [2]f64, to: [2]f64, width: f64) void {
    const length = @max(std.math.hypot(to[0] - from[0], to[1] - from[1]), 0.01);
    const across = [2]f64{ -(to[1] - from[1]) / length * width, (to[0] - from[0]) / length * width };
    const a = [2]f64{ between(from[0], to[0], 0.3), between(from[1], to[1], 0.3) };
    const b = [2]f64{ between(from[0], to[0], 0.7), between(from[1], to[1], 0.7) };
    c.cairo_move_to(cr, from[0], from[1]);
    c.cairo_curve_to(cr, a[0] + across[0], a[1] + across[1], b[0] + across[0], b[1] + across[1], to[0], to[1]);
    c.cairo_curve_to(cr, b[0] - across[0], b[1] - across[1], a[0] - across[0], a[1] - across[1], from[0], from[1]);
    c.cairo_close_path(cr);
}

/// A key's face, in its own frame, without its label or flames.
pub fn drawKey(cr: *c.cairo_t, shape: KeyShape, pressed: bool, mapped: bool, faded: bool, has_glow: bool, accent: Color, theme: *const Theme) void {
    const w = shape.width;
    const h = shape.height;
    // Solid when pressed, used or not: there is violet under the ink.
    const strength = if (pressed) 1.0 else keyface.byState(mapped, faded, 0.30, 0.5, 1.0);
    const seed = shape.index + 9000;
    c.cairo_new_path(cr);
    if (pressed) {
        addBlock(cr, shape, 1.15);
        setColor(cr, theme.cyan, 0.92);
        c.cairo_fill(cr);
    }
    addBlock(cr, shape, 0.0);
    if (mapped) addSpatter(cr, shape);
    setColor(cr, theme.black, 0.97 * strength);
    c.cairo_fill(cr);
    if (mapped) {
        // Two flat tones, no blending: light from the upper right, or from
        // the fire once it burns.
        addPatch(cr, shape, seed + 40, pressed);
        setColor(cr, if (pressed) mix(theme.black, theme.cyan, 0.26) else mix(theme.black, theme.dim, 0.24), strength);
        c.cairo_fill(cr);
    }
    // Where the ink ran out: dry strokes from the upper right.
    for ([_]Color{ mix(theme.black, theme.dim, 0.55), mix(theme.black, smoke(theme), 0.8) }, 0..) |color, coat| {
        for (0..@as(usize, if (coat == 0) 11 else 8)) |index| {
            const at = coat * 400 + index * 4;
            const slide = chance(seed, at);
            const x = w * between(0.28, 0.98, slide);
            const y = h * 0.55 * chance(seed, at + 1) * slide + 1.0;
            const length = @min(between(6.0, 21.0, chance(seed, at + 2)) * (0.5 + 0.5 * slide), (w - x) / 0.8);
            addStroke(cr, .{ x, y }, .{ x + length * 0.8, y + length * 0.6 }, between(0.3, 1.1, chance(seed, at + 3)));
        }
        setColor(cr, color, strength * 0.95);
        c.cairo_fill(cr);
    }
    // Bare grain, where the brush skipped.
    for (0..18) |index| {
        const at = 2000 + index * 3;
        const size = between(0.15, 0.5, std.math.pow(f64, chance(seed, at + 2), 3.0));
        const x = w * @sqrt(chance(seed, at));
        const y = h * (1.0 - @sqrt(chance(seed, at + 1)));
        addFleck(cr, x, y, size * 1.3);
    }
    setColor(cr, smoke(theme), strength * 0.7);
    c.cairo_fill(cr);
    // The key's own colour, dragged down the side and along the foot.
    const own = if (pressed) mix(theme.cyan, theme.foreground, 0.12) else if (has_glow) accent else smoke(theme);
    for (0..11) |index| {
        // Bristles, each leaving off somewhere else.
        const at = 3000 + index * 4;
        const deep = between(1.2, 4.2, std.math.pow(f64, chance(seed, at), 1.6));
        const start = chance(seed, at + 1);
        const width = between(0.3, 0.95, chance(seed, at + 3));
        if (index < 4) {
            addStroke(cr, .{ deep, h * between(0.30, 0.62, start) }, .{ deep + 0.3, h - 3.0 }, width);
        } else {
            const from = w * between(0.04, 0.60, start);
            addStroke(cr, .{ from, h - deep }, .{ @min(from + w * between(0.18, 0.5, chance(seed, at + 2)), w - 2.0), h - deep + 0.4 }, width);
        }
    }
    setColor(cr, own, strength * if (has_glow or pressed) @as(f64, 0.95) else 0.45);
    c.cairo_fill(cr);
}

/// Adds flecks of ink flung just past a key's edge.
fn addSpatter(cr: *c.cairo_t, shape: KeyShape) void {
    const seed = shape.index + 7000;
    for (0..9) |index| {
        const at = index * 4;
        const along = chance(seed, at);
        const out = between(0.5, 3.4, chance(seed, at + 1));
        const size = between(0.25, 0.95, std.math.pow(f64, chance(seed, at + 2), 2.0));
        // Mostly off the frayed side and the foot.
        const point: [2]f64 = if (chance(seed, at + 3) < 0.6) .{ shape.width + out, shape.height * along } else .{ shape.width * along, shape.height + out };
        addFleck(cr, point[0], point[1], size * 1.2);
    }
}

/// How far a key's label leans, in radians: each was lettered by hand.
pub fn lean(shape: KeyShape) f64 {
    return (chance(shape.index + 12000, 0) - 0.5) * 0.17;
}

/// Wear over a key's label, in the key's own frame: scratches along the
/// brush's path and flecks, down to the ink. Fewer where the label glows.
pub fn drawWear(cr: *c.cairo_t, shape: KeyShape, pressed: bool, theme: *const Theme) void {
    const w = shape.width;
    const h = shape.height;
    const seed = shape.index + 11000;
    c.cairo_new_path(cr);
    for (0..@as(usize, if (pressed) 6 else 13)) |index| {
        const at = index * 4;
        const x = w * between(0.12, 0.80, chance(seed, at));
        const y = h * between(0.18, 0.72, chance(seed, at + 1));
        const length = between(3.0, 13.0, chance(seed, at + 2));
        addStroke(cr, .{ x, y }, .{ x + length * 0.8, y + length * 0.6 }, between(0.12, 0.50, std.math.pow(f64, chance(seed, at + 3), 1.5)));
    }
    for (0..@as(usize, if (pressed) 5 else 16)) |index| {
        const at = 200 + index * 3;
        addFleck(cr, w * between(0.2, 0.8, chance(seed, at)), h * between(0.2, 0.8, chance(seed, at + 1)), 1.2 * between(0.15, 0.6, std.math.pow(f64, chance(seed, at + 2), 2.0)));
    }
    setColor(cr, theme.black, if (pressed) 0.7 else 0.92);
    c.cairo_fill(cr);
}

test "a flame leaps up, then settles at its full height" {
    try std.testing.expectEqual(0.0, riseAt(0.0));
    try std.testing.expect(riseAt(rise_time * 0.8) > 1.0);
    try std.testing.expectApproxEqAbs(1.0, riseAt(rise_time), 1e-9);
    try std.testing.expectApproxEqAbs(1.0, riseAt(60.0), 1e-9);
}

test "a flame stays inside its bounds, however its key is turned" {
    const theme: Theme = .{};
    const size = 160;
    for ([_]f64{ 0.0, 0.6, -0.6, 1.2 }) |angle| for (0..12) |index| {
        const shape: KeyShape = .{ .index = index, .x = 58.0, .y = 70.0, .width = 43.0, .height = 43.0, .angle = angle };
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, size, size).?;
        defer c.cairo_surface_destroy(surface);
        const cr = c.cairo_create(surface).?;
        defer c.cairo_destroy(cr);
        for (0..8) |moment| drawFlame(cr, shape, 1.0, 1.1, @as(f64, @floatFromInt(moment)) * 0.37, &theme);
        // Clear what is inside; nothing may be left.
        const bounds = flameBounds(shape);
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_CLEAR);
        c.cairo_rectangle(cr, @floor(bounds.x), @floor(bounds.y), @ceil(bounds.width) + 1.0, @ceil(bounds.height) + 1.0);
        c.cairo_fill(cr);
        c.cairo_surface_flush(surface);
        const bytes: usize = @intCast(c.cairo_image_surface_get_stride(surface) * size);
        try std.testing.expect(std.mem.allEqual(u8, c.cairo_image_surface_get_data(surface)[0..bytes], 0));
    };
}
