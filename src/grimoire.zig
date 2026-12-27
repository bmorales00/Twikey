//! The grimoire style: a dark-fantasy spellbook. Its keys and their dying
//! embers, the page behind them, the setting around the layer dot and the names
//! of entered layers.

const std = @import("std");
const c = @import("c");
const keyface = @import("keyface.zig");
const KeyShape = keyface.KeyShape;
const Rect = keyface.Rect;
const Key = @import("layout.zig").Key;
const mix = keyface.mix;
const setColor = keyface.setColor;
const theme_mod = @import("theme.zig");
const Color = theme_mod.Color;
const Theme = theme_mod.Theme;

/// A spellbook slot: a double gold frame, a bar in the key's Oryx colour
/// along the bottom, and an ember inside when pressed.
pub fn drawKey(cr: *c.cairo_t, shape: KeyShape, pressed: bool, mapped: bool, faded: bool, has_glow: bool, accent: Color, theme: *const Theme) void {
    const width = shape.width;
    const height = shape.height;
    c.cairo_new_path(cr);
    c.cairo_set_antialias(cr, c.CAIRO_ANTIALIAS_NONE);
    c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_MITER);
    crookedBox(cr, 1.0, 1.0, width - 2.0, height - 2.0, shape.index);
    setColor(cr, if (mapped) theme.black else theme.dim, if (mapped) keyface.byState(mapped, faded, 0.0, 0.5, 0.85) else 0.35);
    c.cairo_fill(cr);
    if (pressed) {
        const ember = legible(if (has_glow) accent else theme.cyan, theme);
        ditherInside(cr, shape, ember, emberInk, 1.0);
        ditherInside(cr, shape, mix(ember, theme.foreground, 0.4), coreInk, 1.0);
    } else if (mapped and !faded) {
        ditherInside(cr, shape, mix(theme.black, theme.dim, 0.55), duskInk, 1.0);
    }
    // The frame: a bright line and a fainter one inside it.
    const strength = if (pressed) 1.0 else keyface.byState(mapped, faded, 0.22, 0.35, 0.9);
    const gold = if (pressed) mix(theme.yellow, theme.foreground, 0.6) else theme.yellow;
    keyface.thinLine(cr, 1.2);
    crookedBox(cr, 1.0, 1.0, width - 2.0, height - 2.0, shape.index);
    setColor(cr, gold, strength);
    c.cairo_stroke(cr);
    if (!mapped) {
        diamond(cr, width / 2.0, height / 2.0, 1.8);
        return;
    }
    if (!pressed) {
        keyface.thinLine(cr, 0.8);
        crookedBox(cr, 3.6, 3.6, width - 7.2, height - 7.2, shape.index);
        setColor(cr, gold, strength * 0.4);
        c.cairo_stroke(cr);
        if (has_glow) {
            c.cairo_rectangle(cr, 5.0, height - 4.8, width - 10.0, 1.8);
            setColor(cr, accent, 0.95);
            c.cairo_fill(cr);
        }
    }
    // Studs over the corners.
    setColor(cr, gold, strength);
    for ([_][2]f64{ .{ 0.0, 0.0 }, .{ width - 3.0, 0.0 }, .{ 0.0, height - 3.0 }, .{ width - 3.0, height - 3.0 } }) |at| {
        c.cairo_rectangle(cr, at[0], at[1], 3.0, 3.0);
    }
    c.cairo_fill(cr);
}

/// What is left of a released key's ember at `heat` (1 just after
/// release, down to 0), over the key's unpressed face: the fire crumbles and
/// cools, and the label turns from dark to light as it goes.
pub fn drawDyingEmber(cr: *c.cairo_t, shape: KeyShape, key: *const Key, heat: f64, theme: *const Theme) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_translate(cr, shape.x + shape.width / 2.0, shape.y + shape.height / 2.0);
    c.cairo_rotate(cr, shape.angle);
    c.cairo_translate(cr, -shape.width / 2.0, -shape.height / 2.0);
    c.cairo_new_path(cr);
    c.cairo_set_antialias(cr, c.CAIRO_ANTIALIAS_NONE);
    const has_glow = key.glow != null;
    const accent = theme.accentForGlow(key.glow);
    const ember = legible(if (has_glow) accent else theme.cyan, theme);
    ditherInside(cr, shape, mix(theme.black, ember, 0.35 + 0.65 * heat), emberInk, heat);
    ditherInside(cr, shape, mix(ember, theme.foreground, 0.4 * heat), coreInk, heat * heat);
    // The bright frame dims back to gold.
    crookedBox(cr, 1.0, 1.0, shape.width - 2.0, shape.height - 2.0, shape.index);
    keyface.thinLine(cr, 1.2);
    setColor(cr, mix(theme.yellow, theme.foreground, 0.6), heat);
    c.cairo_stroke(cr);
    const mapped = key.label.len > 0 or key.codes.len > 0;
    if (mapped) keyface.drawLabels(cr, shape, key, heat > 0.88, mapped, key.inherited and heat < 0.3, has_glow, accent, theme, .grimoire);
}

/// The panel: a page with a gold border. `header`: whether the header's row
/// is there to rule off.
pub fn drawPage(cr: *c.cairo_t, page: Rect, header: bool, theme: *const Theme) void {
    // With no panel there is no page to frame.
    if (theme.panel_opacity <= 0.0) return;
    c.cairo_rectangle(cr, page.x + 3.0, page.y + 3.0, page.width - 6.0, page.height - 6.0);
    setColor(cr, theme.background, theme.panel_opacity);
    c.cairo_fill(cr);
    drawPageBorder(cr, page, header, theme);
}

/// The page's border, ruled by hand: two gold lines with a row of
/// stitches between them, studs at the corners and diamonds halfway along,
/// and a rule under the header.
fn drawPageBorder(cr: *c.cairo_t, region: Rect, header: bool, theme: *const Theme) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_set_antialias(cr, c.CAIRO_ANTIALIAS_NONE);
    const right = region.x + region.width;
    const bottom = region.y + region.height;
    for ([_][3]f64{ .{ 3.0, 1.4, 0.95 }, .{ 6.0, 1.0, 0.6 }, .{ 9.0, 1.0, 0.5 } }, 0..) |line, index| {
        const inset = line[0];
        const corners = [5][2]f64{
            .{ region.x + inset, region.y + inset }, .{ right - inset, region.y + inset },
            .{ right - inset, bottom - inset },      .{ region.x + inset, bottom - inset },
            .{ region.x + inset, region.y + inset },
        };
        for (corners[0..4], corners[1..]) |from, to| ruledLine(cr, from, to);
        setColor(cr, theme.yellow, line[2]);
        keyface.thinLine(cr, line[1]);
        // The middle line is the stitches.
        const stitches = [_]f64{ 2.0, 3.0 };
        c.cairo_set_dash(cr, &stitches, if (index == 1) stitches.len else 0, 0.0);
        c.cairo_stroke(cr);
    }
    c.cairo_set_dash(cr, null, 0, 0.0);
    const middle = 6.5;
    for ([_][2]f64{
        .{ region.x + middle, region.y + middle }, .{ right - middle, region.y + middle },
        .{ region.x + middle, bottom - middle },   .{ right - middle, bottom - middle },
    }) |at| {
        c.cairo_rectangle(cr, at[0] - 5.5, at[1] - 5.5, 11.0, 11.0);
        setColor(cr, theme.black, 1.0);
        c.cairo_fill_preserve(cr);
        setColor(cr, theme.yellow, 1.0);
        keyface.thinLine(cr, 1.4);
        c.cairo_stroke(cr);
        diamond(cr, at[0], at[1], 3.2);
    }
    const x = region.x + region.width / 2.0;
    const y = region.y + region.height / 2.0;
    for ([_][2]f64{ .{ x, region.y + middle }, .{ x, bottom - middle }, .{ region.x + middle, y }, .{ right - middle, y } }) |at| {
        setColor(cr, theme.black, 1.0);
        diamond(cr, at[0], at[1], 6.5);
        setColor(cr, theme.yellow, 1.0);
        diamond(cr, at[0], at[1], 4.5);
    }
    if (header) {
        const rule = 43.5;
        ruledLine(cr, .{ region.x + 30.0, rule }, .{ right - 30.0, rule });
        setColor(cr, theme.yellow, 0.35);
        keyface.thinLine(cr, 1.0);
        c.cairo_stroke(cr);
        setColor(cr, theme.yellow, 0.9);
        for ([_]f64{ region.x + 30.0, x, right - 30.0 }) |at| diamond(cr, at, rule, 2.8);
    }
}

/// A setting for the layer dot: a gold diamond around it, on a rule.
pub fn drawLayerSetting(cr: *c.cairo_t, x: f64, y: f64, theme: *const Theme) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_set_antialias(cr, c.CAIRO_ANTIALIAS_NONE);
    setColor(cr, theme.yellow, 0.9);
    keyface.thinLine(cr, 1.2);
    for ([_]f64{ 13.0, 17.0 }) |reach| {
        c.cairo_move_to(cr, x, y - reach);
        c.cairo_line_to(cr, x + reach, y);
        c.cairo_line_to(cr, x, y + reach);
        c.cairo_line_to(cr, x - reach, y);
        c.cairo_close_path(cr);
    }
    // Short enough for the inner edge of a split half.
    c.cairo_move_to(cr, x, y - 30.0);
    c.cairo_line_to(cr, x, y - 17.0);
    c.cairo_move_to(cr, x, y + 17.0);
    c.cairo_line_to(cr, x, y + 30.0);
    c.cairo_stroke(cr);
    for ([_]f64{ y - 32.0, y + 32.0 }) |end| diamond(cr, x, end, 2.8);
}

/// An entered layer's name in `box`, as games name an area on arrival: it fades
/// in between two rules drawing themselves out from the middle (`rise`, 0 to
/// 1), holds, and fades.
pub fn drawTitle(cr: *c.cairo_t, box: Rect, name: []const u8, rise: f64, alpha: f64, theme: *const Theme) void {
    const x = box.x + box.width / 2.0;
    const y = box.y + box.height / 2.0;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    keyface.pixelText(cr);
    keyface.selectFont(cr, .grimoire, c.CAIRO_FONT_WEIGHT_BOLD, name);
    const extents = keyface.fitText(cr, name, 25.0, box.width - 16.0);
    c.cairo_move_to(cr, x - extents.width / 2.0 - extents.x_bearing, y - extents.y_bearing - extents.height / 2.0);
    setColor(cr, theme.foreground, alpha);
    keyface.showText(cr, name);

    c.cairo_set_antialias(cr, c.CAIRO_ANTIALIAS_NONE);
    keyface.thinLine(cr, 1.2);
    setColor(cr, theme.yellow, alpha);
    // Quick at first, then settling.
    const reach = (box.width / 2.0 - 6.0) * (1.0 - (1.0 - rise) * (1.0 - rise));
    for ([_]f64{ y - 22.0, y + 22.0 }) |rule| {
        c.cairo_move_to(cr, x - reach, rule);
        c.cairo_line_to(cr, x + reach, rule);
        c.cairo_stroke(cr);
        for ([_]f64{ x - reach, x, x + reach }) |at| diamond(cr, at, rule, 2.8);
    }
}

/// A box whose corners sit up to a unit off square, the same way every time
/// for the same `seed`, as if ruled by hand.
pub fn crookedBox(cr: *c.cairo_t, x: f64, y: f64, width: f64, height: f64, seed: usize) void {
    c.cairo_new_sub_path(cr);
    const corners = [4][2]f64{ .{ x, y }, .{ x + width, y }, .{ x + width, y + height }, .{ x, y + height } };
    for (corners, 0..) |corner, index| {
        const bits = (seed *% 2654435761 +% index *% 40503) >> 7;
        const dx = @as(f64, @floatFromInt(bits % 5)) * 0.5 - 1.0;
        const dy = @as(f64, @floatFromInt(bits / 5 % 5)) * 0.5 - 1.0;
        c.cairo_line_to(cr, corner[0] + dx, corner[1] + dy);
    }
    c.cairo_close_path(cr);
}

/// Adds a line from `from` to `to` to the path, wavering by up to half a unit
/// as if ruled by hand.
fn ruledLine(cr: *c.cairo_t, from: [2]f64, to: [2]f64) void {
    const steps: usize = @intFromFloat(@max(@round(std.math.hypot(to[0] - from[0], to[1] - from[1]) / 45.0), 1.0));
    c.cairo_move_to(cr, from[0], from[1]);
    for (1..steps) |step| {
        const along = @as(f64, @floatFromInt(step)) / @as(f64, @floatFromInt(steps));
        const waver = @as(f64, @floatFromInt((step *% 2654435761 >> 9) % 5)) * 0.25 - 0.5;
        c.cairo_line_to(cr, from[0] + (to[0] - from[0]) * along + waver, from[1] + (to[1] - from[1]) * along + waver);
    }
    c.cairo_line_to(cr, to[0], to[1]);
}

/// A small filled diamond, the ornament on grimoire's frames.
fn diamond(cr: *c.cairo_t, x: f64, y: f64, radius: f64) void {
    c.cairo_move_to(cr, x, y - radius);
    c.cairo_line_to(cr, x + radius, y);
    c.cairo_line_to(cr, x, y + radius);
    c.cairo_line_to(cr, x - radius, y);
    c.cairo_close_path(cr);
    c.cairo_fill(cr);
}

/// Ordered dithering: how much ink a cell needs before it is filled.
const bayer = [4][4]f64{ .{ 0, 8, 2, 10 }, .{ 12, 4, 14, 6 }, .{ 3, 11, 1, 9 }, .{ 15, 7, 13, 5 } };

/// Fills the inside of a key with dithered cells: `ink` says how much, 0 to
/// 1, at a spot given as (across, down) from the centre, each -1 to 1.
fn ditherInside(cr: *c.cairo_t, shape: KeyShape, color: Color, comptime ink: fn (f64, f64) f64, heat: f64) void {
    const cell: f64 = 1.6;
    const inset: f64 = 3.0;
    const columns: usize = @intFromFloat((shape.width - inset * 2.0) / cell);
    const rows: usize = @intFromFloat((shape.height - inset * 2.0) / cell);
    // Centred, so the pattern sits evenly inside the frame.
    const left = (shape.width - @as(f64, @floatFromInt(columns)) * cell) / 2.0;
    const top = (shape.height - @as(f64, @floatFromInt(rows)) * cell) / 2.0;
    for (0..rows) |row| {
        const y = top + @as(f64, @floatFromInt(row)) * cell;
        for (0..columns) |column| {
            const x = left + @as(f64, @floatFromInt(column)) * cell;
            const amount = ink((x + cell / 2.0) / shape.width * 2.0 - 1.0, (y + cell / 2.0) / shape.height * 2.0 - 1.0);
            // A dying fire (`heat` under 1) also loses cells here and there, so
            // it crumbles rather than thinning out evenly.
            const crumble = @as(f64, @floatFromInt((row *% 73856093 ^ column *% 19349663) >> 4 & 15)) / 15.0;
            const left_over = @min(amount, 1.0) - (1.0 - heat) * (0.55 + 0.7 * crumble);
            if (left_over * 16.0 > bayer[row % 4][column % 4] + 0.5 or (heat >= 1.0 and amount >= 1.0)) c.cairo_rectangle(cr, x, y, cell, cell);
        }
    }
    setColor(cr, color, 1.0);
    c.cairo_fill(cr);
}

/// The ember: solid in the middle, breaking up towards the corners.
fn emberInk(x: f64, y: f64) f64 {
    return (1.3 - std.math.hypot(x, y)) / 0.5;
}

/// The hotter heart of the ember.
fn coreInk(x: f64, y: f64) f64 {
    return (0.72 - std.math.hypot(x, y)) / 0.5;
}

/// Dusk gathering at the foot of an unpressed key.
fn duskInk(_: f64, y: f64) f64 {
    return (y - 0.25) * 0.75;
}

fn luma(color: Color) f64 {
    return 0.299 * color.r + 0.587 * color.g + 0.114 * color.b;
}

/// `color`, moved towards the foreground as far as a label in the background
/// colour needs to read on it (a grey theme's accents are close to both).
fn legible(color: Color, theme: *const Theme) Color {
    const contrast = @abs(luma(color) - luma(theme.background));
    const most = @max(@abs(luma(theme.foreground) - luma(theme.background)), 0.01);
    return mix(color, theme.foreground, std.math.clamp((0.42 - contrast) / most, 0.0, 1.0));
}
