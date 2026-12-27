//! The overdrive style: a fighting game's steel. Its keys, the plate behind
//! them, the round timer that is its layer dot, and the names of entered layers.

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

const pi = std.math.pi;

/// A character-select tile. The key's Oryx colour is a slash along the cut
/// corner; a press fills it with the player's colour, in a cursor's brackets.
pub fn drawKey(cr: *c.cairo_t, shape: KeyShape, pressed: bool, mapped: bool, faded: bool, has_glow: bool, accent: Color, theme: *const Theme) void {
    c.cairo_new_path(cr);
    const width = shape.width;
    const height = shape.height;
    const left = shape.x + width / 2.0 < keyface.canvas_width / 2.0;
    const cut = @min(width, height) * 0.3;
    const strength = if (pressed) 1.0 else keyface.byState(mapped, faded, 0.3, 0.4, 1.0);
    const player = playerColor(shape.x + width / 2.0, theme);

    // The face: a dark picture, lighter towards the top, or the player's.
    cutTile(cr, shape, 2.5, cut);
    const face = c.cairo_pattern_create_linear(0.0, 0.0, 0.0, height);
    defer c.cairo_pattern_destroy(face);
    const top = if (pressed) mix(player, theme.foreground, 0.12) else mix(theme.black, theme.dim, 0.75);
    const bottom = if (pressed) mix(player, theme.black, 0.45) else theme.black;
    const alpha = if (pressed) 1.0 else 0.35 + 0.57 * strength;
    c.cairo_pattern_add_color_stop_rgba(face, 0.0, top.r, top.g, top.b, alpha);
    c.cairo_pattern_add_color_stop_rgba(face, 0.75, bottom.r, bottom.g, bottom.b, alpha);
    c.cairo_set_source(cr, face);
    c.cairo_fill_preserve(cr);
    c.cairo_save(cr);
    c.cairo_clip(cr);
    if (mapped) {
        // Scanlines, as over the game's portraits: one screen pixel in three.
        const pixel = 1.0 / keyface.screenPixels(cr, 1.0);
        setColor(cr, theme.black, 0.3 * strength);
        var y: f64 = 0.0;
        while (y < height) : (y += pixel * 3.0) c.cairo_rectangle(cr, 0.0, y, width, pixel);
        c.cairo_fill(cr);
    }
    if (has_glow and !pressed) {
        // The slash, parallel to the outer bottom cut.
        const from = cut + 5.0;
        c.cairo_move_to(cr, if (left) 0.0 else width, height - from);
        c.cairo_line_to(cr, if (left) from else width - from, height);
        c.cairo_set_line_width(cr, 2.6);
        setColor(cr, accent, 0.95 * strength);
        c.cairo_stroke(cr);
    }
    c.cairo_restore(cr);

    // The steel rim, on a black edge.
    c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_MITER);
    cutTile(cr, shape, 2.5, cut);
    setColor(cr, theme.black, 0.9 * strength);
    c.cairo_set_line_width(cr, 3.6);
    c.cairo_stroke_preserve(cr);
    const rim = steel(theme, 0.0, height, strength);
    defer c.cairo_pattern_destroy(rim);
    if (pressed) setColor(cr, mix(player, theme.foreground, 0.75), 1.0) else c.cairo_set_source(cr, rim);
    keyface.thinLine(cr, 1.5);
    c.cairo_stroke(cr);

    if (pressed) {
        // The cursor: brackets on the two square corners.
        const arm = @min(width, height) * 0.36;
        setColor(cr, mix(player, theme.foreground, 0.2), 1.0);
        c.cairo_set_line_width(cr, 3.0);
        for ([_][3]f64{ .{ 0.0, 0.0, 1.0 }, .{ width, height, -1.0 } }) |corner| {
            const x = if (left) corner[0] else width - corner[0];
            const direction = if (left) corner[2] else -corner[2];
            c.cairo_move_to(cr, x + direction * arm, corner[1]);
            c.cairo_line_to(cr, x, corner[1]);
            c.cairo_line_to(cr, x, corner[1] + corner[2] * arm);
        }
        c.cairo_stroke(cr);
    }
}

/// Player one's side is the left half of the board.
fn playerColor(x: f64, theme: *const Theme) Color {
    return if (x < keyface.canvas_width / 2.0) theme.red else theme.blue;
}

/// A tile with two opposite corners cut off, `inset` inside a key's box: top
/// inner and bottom outer, so the halves mirror each other.
fn cutTile(cr: *c.cairo_t, shape: KeyShape, inset: f64, cut_in: f64) void {
    const left = shape.x + shape.width / 2.0 < keyface.canvas_width / 2.0;
    const cut = cut_in - inset * 0.6;
    const x1 = shape.width - inset;
    const y1 = shape.height - inset;
    // As (x, y) for the left half; the right mirrors x.
    const points = [_][2]f64{
        .{ inset, inset }, .{ x1 - cut, inset }, .{ x1, inset + cut },
        .{ x1, y1 },       .{ inset + cut, y1 }, .{ inset, y1 - cut },
    };
    c.cairo_new_sub_path(cr);
    for (points) |point| c.cairo_line_to(cr, if (left) point[0] else shape.width - point[0], point[1]);
    c.cairo_close_path(cr);
}

/// The panel: a steel plate with cut corners and bolts, a gear
/// showing faintly behind it.
pub fn drawPanel(cr: *c.cairo_t, area: Rect, theme: *const Theme) void {
    if (theme.panel_opacity <= 0.0) return;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    const plate = struct {
        fn path(context: *c.cairo_t, box: Rect, inset: f64) void {
            const cut = 22.0 - inset * 0.6;
            const x0 = box.x + inset;
            const y0 = box.y + inset;
            const x1 = box.x + box.width - inset;
            const y1 = box.y + box.height - inset;
            c.cairo_new_sub_path(context);
            for ([_][2]f64{
                .{ x0 + cut, y0 }, .{ x1 - cut, y0 }, .{ x1, y0 + cut }, .{ x1, y1 - cut },
                .{ x1 - cut, y1 }, .{ x0 + cut, y1 }, .{ x0, y1 - cut }, .{ x0, y0 + cut },
            }) |point| c.cairo_line_to(context, point[0], point[1]);
            c.cairo_close_path(context);
        }
    }.path;
    plate(cr, area, 3.0);
    setColor(cr, theme.background, theme.panel_opacity);
    c.cairo_fill_preserve(cr);
    c.cairo_save(cr);
    c.cairo_clip(cr);
    // One gear, in the middle of the whole keyboard: each split half gets its half.
    const x = keyface.canvas_width / 2.0;
    const y = keyface.canvas_height * 0.62;
    setColor(cr, theme.red, 0.16 * theme.panel_opacity);
    gearPath(cr, x, y, 168.0, 24.0, 18);
    c.cairo_new_sub_path(cr);
    c.cairo_arc(cr, x, y, 128.0, 0.0, 2.0 * pi);
    for (0..9) |hole| {
        const angle = @as(f64, @floatFromInt(hole)) * 2.0 * pi / 9.0;
        c.cairo_new_sub_path(cr);
        c.cairo_arc(cr, x + 148.0 * @cos(angle), y + 148.0 * @sin(angle), 8.0, 0.0, 2.0 * pi);
    }
    c.cairo_set_fill_rule(cr, c.CAIRO_FILL_RULE_EVEN_ODD);
    c.cairo_fill(cr);
    c.cairo_restore(cr);
    const rim = steel(theme, area.y, area.y + area.height, 0.9);
    defer c.cairo_pattern_destroy(rim);
    plate(cr, area, 4.0);
    c.cairo_set_source(cr, rim);
    c.cairo_set_line_width(cr, 3.0);
    c.cairo_stroke(cr);
    plate(cr, area, 8.5);
    setColor(cr, theme.red, 0.8);
    c.cairo_set_line_width(cr, 1.0);
    c.cairo_stroke(cr);
    for ([_][2]f64{
        .{ area.x + 19.0, area.y + 19.0 },               .{ area.x + area.width - 19.0, area.y + 19.0 },
        .{ area.x + 19.0, area.y + area.height - 19.0 }, .{ area.x + area.width - 19.0, area.y + area.height - 19.0 },
    }) |bolt| {
        c.cairo_arc(cr, bolt[0], bolt[1], 3.4, 0.0, 2.0 * pi);
        const shine = steel(theme, bolt[1] - 3.4, bolt[1] + 3.4, 1.0);
        c.cairo_set_source(cr, shine);
        c.cairo_fill(cr);
        c.cairo_pattern_destroy(shine);
    }
}

/// The layer dot: the round timer, a steel gear with the layer's
/// number in it.
pub fn drawTimer(cr: *c.cairo_t, x: f64, y: f64, layer: i32, theme: *const Theme) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_new_path(cr);
    gearPath(cr, x, y, 15.5, 3.0, 12);
    setColor(cr, theme.black, 0.9);
    c.cairo_set_line_width(cr, 2.0);
    c.cairo_stroke_preserve(cr);
    const metal = steel(theme, y - 18.5, y + 18.5, 1.0);
    defer c.cairo_pattern_destroy(metal);
    c.cairo_set_source(cr, metal);
    c.cairo_fill(cr);
    c.cairo_arc(cr, x, y, 11.5, 0.0, 2.0 * pi);
    setColor(cr, theme.black, 1.0);
    c.cairo_fill(cr);
    var buffer: [8]u8 = undefined;
    const number = std.fmt.bufPrint(&buffer, "{d}", .{layer}) catch return;
    keyface.selectFont(cr, .overdrive, c.CAIRO_FONT_WEIGHT_BOLD, number);
    const extents = keyface.fitText(cr, number, 16.0, 17.0);
    c.cairo_move_to(cr, x - extents.width / 2.0 - extents.x_bearing, y - extents.y_bearing - extents.height / 2.0);
    setColor(cr, theme.yellow, 1.0);
    keyface.showText(cr, number);
}

/// An entered layer's name in `box`, `seconds` into its `life`, announced as a
/// game does a new challenger: slats shoot in, the name slams down on them,
/// holds and goes.
pub fn drawTitle(cr: *c.cairo_t, box: Rect, layer_name: []const u8, seconds: f64, life: f64, theme: *const Theme) void {
    const x = box.x + box.width / 2.0;
    const y = box.y + box.height / 2.0;
    const leaving = std.math.clamp((seconds - (life - 0.22)) / 0.22, 0.0, 1.0);
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_rectangle(cr, box.x, box.y, box.width, box.height);
    c.cairo_clip(cr);
    // The slats, alternately from the left and the right, and on out the other side.
    const slats = 5;
    const tall = 44.0 / @as(f64, slats);
    for (0..slats) |slat| {
        const order: f64 = @floatFromInt(slat);
        const late = order * 0.025;
        const rest = 1.0 - std.math.clamp((seconds - late) / 0.16, 0.0, 1.0);
        const way: f64 = if (slat % 2 == 0) 1.0 else -1.0;
        const shift = (leaving * leaving - rest * rest) * way * box.width * 1.1;
        const width = box.width - 14.0 - @as(f64, @floatFromInt((slat * 7) % 4)) * 7.0;
        const top = y - 22.0 + order * tall;
        c.cairo_rectangle(cr, x - width / 2.0 + shift, top, width, tall - 1.2);
        setColor(cr, theme.black, 0.88);
        c.cairo_fill_preserve(cr);
        setColor(cr, theme.red, 0.9);
        c.cairo_set_line_width(cr, 1.0);
        c.cairo_stroke(cr);
    }
    // The name lands once they are in, too big at first, with a white flash.
    const landing = std.math.clamp((seconds - 0.14) / 0.12, 0.0, 1.0);
    if (landing <= 0.0) return;
    const alpha = landing * (1.0 - leaving);
    var upper_buffer: [64]u8 = undefined;
    const name = keyface.upper(&upper_buffer, layer_name);
    keyface.selectTitleFont(cr, .overdrive, c.CAIRO_FONT_WEIGHT_BOLD, name);
    c.cairo_translate(cr, x, y);
    const grown = 1.0 + (1.0 - landing) * 0.8;
    c.cairo_scale(cr, grown, grown);
    const extents = keyface.fitText(cr, name, 30.0, box.width - 30.0);
    const at = [2]f64{ -extents.width / 2.0 - extents.x_bearing, -extents.y_bearing - extents.height / 2.0 };
    for ([_][2]f64{ .{ 2.0, 2.0 }, .{ -1.0, 0.0 }, .{ 1.0, 0.0 }, .{ 0.0, -1.0 }, .{ 0.0, 1.0 } }) |edge| {
        c.cairo_move_to(cr, at[0] + edge[0], at[1] + edge[1]);
        setColor(cr, if (edge[0] == 2.0) theme.red else theme.black, alpha);
        keyface.showText(cr, name);
    }
    // Chrome: bright, with a dark horizon just under the middle.
    const chrome = c.cairo_pattern_create_linear(0.0, -extents.height / 2.0, 0.0, extents.height / 2.0);
    defer c.cairo_pattern_destroy(chrome);
    for ([_][2]f64{ .{ 0.0, 1.0 }, .{ 0.5, 0.88 }, .{ 0.56, 0.5 }, .{ 1.0, 0.95 } }) |stop| {
        const light = theme.foreground;
        c.cairo_pattern_add_color_stop_rgba(chrome, stop[0], light.r * stop[1], light.g * stop[1], light.b * stop[1], alpha);
    }
    c.cairo_move_to(cr, at[0], at[1]);
    c.cairo_set_source(cr, chrome);
    keyface.showText(cr, name);
    const flash = 1.0 - std.math.clamp((seconds - 0.26) / 0.2, 0.0, 1.0);
    if (flash > 0.0) {
        c.cairo_move_to(cr, at[0], at[1]);
        setColor(cr, theme.foreground, flash * alpha);
        keyface.showText(cr, name);
    }
}

/// A gradient of brushed steel, lit from the top.
fn steel(theme: *const Theme, y0: f64, y1: f64, alpha: f64) *c.cairo_pattern_t {
    const pattern = c.cairo_pattern_create_linear(0.0, y0, 0.0, y1).?;
    const dark = mix(theme.black, theme.dim, 0.7);
    for ([_]struct { f64, Color }{
        .{ 0.0, mix(theme.dim, theme.foreground, 0.85) }, .{ 0.35, mix(theme.dim, theme.foreground, 0.35) },
        .{ 0.5, dark },                                   .{ 0.75, mix(theme.dim, theme.foreground, 0.2) },
        .{ 1.0, dark },
    }) |stop| c.cairo_pattern_add_color_stop_rgba(pattern, stop[0], stop[1].r, stop[1].g, stop[1].b, alpha);
    return pattern;
}

/// A gear: `teeth` around a circle of `radius`, each `depth` tall.
fn gearPath(cr: *c.cairo_t, x: f64, y: f64, radius: f64, depth: f64, teeth: usize) void {
    const step = 2.0 * pi / @as(f64, @floatFromInt(teeth));
    c.cairo_new_sub_path(cr);
    for (0..teeth) |tooth| {
        const start = @as(f64, @floatFromInt(tooth)) * step - pi / 2.0 - step * 0.25;
        for ([_][2]f64{ .{ 0.0, radius }, .{ 0.1, radius + depth }, .{ 0.4, radius + depth }, .{ 0.5, radius } }) |point| {
            const angle = start + point[0] * step;
            c.cairo_line_to(cr, x + point[1] * @cos(angle), y + point[1] * @sin(angle));
        }
    }
    c.cairo_close_path(cr);
}
