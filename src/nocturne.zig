//! The nocturne style, after a 1997 monster fighting game: everything is
//! pixel art. Its pieces are drawn on a small picture (`Pixels`) whose cells
//! are whole screen pixels, in flat bands of colour with checkered
//! dithering between them, then put on the board.

const std = @import("std");
const c = @import("c");
const keyface = @import("keyface.zig");
const KeyShape = keyface.KeyShape;
const mix = keyface.mix;
const setColor = keyface.setColor;
const theme_mod = @import("theme.zig");
const Color = theme_mod.Color;
const Theme = theme_mod.Theme;
const Rect = @import("render.zig").Rect;

const pi = std.math.pi;

/// A low-resolution picture over part of the board.
const Pixels = struct {
    outer: *c.cairo_t,
    surface: *c.cairo_surface_t,
    /// Top left corner and the size of a cell, in the board's units.
    x: f64,
    y: f64,
    cell: f64,
    width: usize,
    height: usize,
    /// Drawn turned (thumb keys), so its cells can't line up with the screen's.
    turned: bool,

    fn init(cr: *c.cairo_t, area: Rect) Pixels {
        // About the game's own pixels on a big board, one screen pixel on a small one.
        const scale = keyface.screenPixels(cr, 1.0);
        const cell = @max(1.0, @round(1.5 * scale - 0.2)) / scale;
        var matrix: c.cairo_matrix_t = undefined;
        c.cairo_get_matrix(cr, &matrix);
        const turned = @abs(matrix.yx) > 1e-6;
        var x = area.x;
        var y = area.y;
        if (!turned) {
            // Start on a whole screen pixel.
            const device = scale / matrix.xx;
            c.cairo_user_to_device(cr, &x, &y);
            x = @round(x * device) / device;
            y = @round(y * device) / device;
            c.cairo_device_to_user(cr, &x, &y);
        }
        const width: usize = @trunc(@max(1.0, @round(area.width / cell)));
        const height: usize = @trunc(@max(1.0, @round(area.height / cell)));
        return .{
            .outer = cr,
            .surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, @intCast(width), @intCast(height)).?,
            .x = x,
            .y = y,
            .cell = cell,
            .width = width,
            .height = height,
            .turned = turned,
        };
    }

    fn set(pixels: *const Pixels, x: usize, y: usize, color: Color) void {
        const data: [*]u32 = @ptrCast(@alignCast(c.cairo_image_surface_get_data(pixels.surface)));
        const stride = @as(usize, @intCast(c.cairo_image_surface_get_stride(pixels.surface))) / 4;
        const r: u32 = @trunc(std.math.clamp(color.r, 0.0, 1.0) * 255.0);
        const g: u32 = @trunc(std.math.clamp(color.g, 0.0, 1.0) * 255.0);
        const b: u32 = @trunc(std.math.clamp(color.b, 0.0, 1.0) * 255.0);
        data[y * stride + x] = 0xff000000 | r << 16 | g << 8 | b;
    }

    /// A context to draw on it in the board's units, without smoothing.
    fn context(pixels: *const Pixels) *c.cairo_t {
        const cr = c.cairo_create(pixels.surface).?;
        c.cairo_scale(cr, 1.0 / pixels.cell, 1.0 / pixels.cell);
        c.cairo_translate(cr, -pixels.x, -pixels.y);
        c.cairo_set_antialias(cr, c.CAIRO_ANTIALIAS_NONE);
        keyface.pixelText(cr);
        return cr;
    }

    /// Puts it on the board and lets it go.
    fn finish(pixels: *const Pixels, alpha: f64) void {
        const cr = pixels.outer;
        c.cairo_surface_mark_dirty(pixels.surface);
        c.cairo_save(cr);
        c.cairo_translate(cr, pixels.x, pixels.y);
        c.cairo_scale(cr, pixels.cell, pixels.cell);
        c.cairo_set_source_surface(cr, pixels.surface, 0.0, 0.0);
        c.cairo_pattern_set_filter(c.cairo_get_source(cr), if (pixels.turned) c.CAIRO_FILTER_BILINEAR else c.CAIRO_FILTER_NEAREST);
        c.cairo_paint_with_alpha(cr, alpha);
        c.cairo_restore(cr);
        c.cairo_surface_destroy(pixels.surface);
    }
};

/// Which of `bands` a value from 0 to 1 falls in, checkered where two meet.
fn band(value: f64, bands: []const Color, x: usize, y: usize) Color {
    const checker: f64 = if ((x + y) % 2 == 0) 0.1 else -0.1;
    const count: f64 = @floatFromInt(bands.len);
    const index: usize = @trunc(std.math.clamp(value * count + checker, 0.0, count - 0.01));
    return bands[index];
}

/// A cell of the select screen's honeycomb: black outline, bright rim, flat
/// shades of violet. The key's Oryx colour fills its foot, checkered like a
/// life bar. A press flashes the whole cell acid green.
pub fn drawKey(cr: *c.cairo_t, shape: KeyShape, pressed: bool, mapped: bool, faded: bool, has_glow: bool, accent: Color, theme: *const Theme) void {
    c.cairo_new_path(cr);
    const pixels = Pixels.init(cr, .{ .x = 0.0, .y = 0.0, .width = shape.width, .height = shape.height });
    const width: f64 = @floatFromInt(pixels.width);
    const height: f64 = @floatFromInt(pixels.height);
    const small = @min(width, height);
    // The cut corners: wider than they are tall, as in the game.
    const cut = [2]f64{ small * 0.34, small * 0.25 };
    const slope = 1.0 / std.math.hypot(1.0 / cut[0], 1.0 / cut[1]);
    const violet = mix(theme.blue, theme.magenta, 0.3);
    const shades: [3]Color = if (pressed)
        .{ mix(theme.green, theme.foreground, 0.65), theme.green, mix(theme.green, theme.black, 0.22) }
    else
        .{ mix(violet, theme.foreground, 0.12), mix(violet, theme.black, 0.38), mix(violet, theme.black, 0.62) };
    const silver = mix(theme.foreground, theme.dim, 0.12);
    const line = @max(1.0, small / 30.0);
    for (0..pixels.height) |row| {
        for (0..pixels.width) |column| {
            const x = @as(f64, @floatFromInt(column)) + 0.5;
            const y = @as(f64, @floatFromInt(row)) + 0.5;
            const across = @min(x, width - x);
            const down = @min(y, height - y);
            const corner = (across / cut[0] + down / cut[1] - 1.0) * slope;
            // Cells in from the edge.
            const depth = @min(corner, across, down);
            if (depth < 0.0) continue;
            const diagonal = (x / width + y / height) / 2.0;
            const color = if (depth < line)
                theme.black
            else if (depth < line * 2.6)
                (if (pressed) theme.foreground else if (diagonal < 0.5) silver else mix(theme.dim, theme.black, 0.1))
            else if (depth < line * 3.6)
                theme.black
            else if (!pressed and has_glow and y > height * 0.76)
                (if ((column + row) % 2 == 0 or y > height * 0.86) accent else mix(accent, theme.black, 0.6))
            else
                band(diagonal * 1.15 - 0.05, &shades, column, row);
            pixels.set(column, row, color);
        }
    }
    pixels.finish(if (pressed) 1.0 else if (!mapped) 0.35 else if (faded) 0.6 else 1.0);
}

/// How hot a fire is at `x` (-1 to 1 across) and `y` (0 at its foot to 1 at
/// the tips): 0 or less is outside it.
fn heat(x: f64, y: f64, seconds: f64) f64 {
    const lick = @sin(x * 7.0 + 1.6 * @sin(y * 5.0 - seconds * 9.0)) * 0.6 + @sin(x * 15.0 - y * 6.0 + seconds * 13.0) * 0.4;
    // Rounded off at the foot.
    const foot = @max(0.0, 0.22 - y) * 3.0;
    return 0.92 * (1.0 - x * x) - y - foot * (5.0 * x * x + 0.5) + lick * (0.1 + 0.3 * y);
}

fn drawFire(pixels: *const Pixels, area: Rect, seconds: f64, size: f64, theme: *const Theme) void {
    if (size <= 0.0) return;
    const orange = mix(theme.red, theme.yellow, 0.5);
    const cream = mix(theme.yellow, theme.foreground, 0.8);
    for (0..pixels.height) |row| {
        for (0..pixels.width) |column| {
            const x = pixels.x + (@as(f64, @floatFromInt(column)) + 0.5) * pixels.cell;
            const y = pixels.y + (@as(f64, @floatFromInt(row)) + 0.5) * pixels.cell;
            const across = (x - area.x) / area.width * 2.0 - 1.0;
            const up = (area.y + area.height - y) / area.height;
            if (@abs(across) > 1.0 or up < 0.0) continue;
            const hot = heat(across, up / size, seconds);
            if (hot <= 0.0) continue;
            pixels.set(column, row, if (hot > 0.42) cream else if (hot > 0.27) mix(theme.yellow, orange, 0.4) else if (hot > 0.13) orange else theme.red);
        }
    }
}

/// A silver scroll curling in on (x, y); `way` is 1 or -1 for its two hands.
fn scroll(cr: *c.cairo_t, x: f64, y: f64, radius: f64, start: f64, way: f64, theme: *const Theme) void {
    const steps = 40;
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    const passes = [_]struct { f64, Color, f64 }{
        .{ 0.62, theme.black, 0.0 },
        .{ 0.36, mix(theme.foreground, theme.black, 0.35), 0.0 },
        .{ 0.17, theme.foreground, -0.07 },
    };
    for (passes) |pass| {
        c.cairo_new_path(cr);
        for (0..steps + 1) |step| {
            const along = @as(f64, @floatFromInt(step)) / steps;
            const angle = start + way * along * 3.1 * pi;
            const out = radius * (1.0 - 0.8 * along);
            c.cairo_line_to(cr, x + out * @cos(angle) + pass[2] * radius, y + out * @sin(angle) + pass[2] * radius);
        }
        setColor(cr, pass[1], 1.0);
        c.cairo_set_line_width(cr, radius * pass[0]);
        c.cairo_stroke(cr);
    }
}

/// The layer dot: the round timer, burning between silver scrolls, with the
/// layer's number on the fire.
pub fn drawTimer(cr: *c.cairo_t, x: f64, y: f64, layer: i32, theme: *const Theme) void {
    c.cairo_new_path(cr);
    const pixels = Pixels.init(cr, .{ .x = x - 22.0, .y = y - 32.0, .width = 44.0, .height = 54.0 });
    const art = pixels.context();
    c.cairo_arc(art, x, y, 14.0, 0.0, 2.0 * pi);
    setColor(art, theme.black, 1.0);
    c.cairo_fill(art);
    c.cairo_surface_flush(pixels.surface);
    drawFire(&pixels, .{ .x = x - 14.0, .y = y - 30.0, .width = 28.0, .height = 42.0 }, 0.35, 1.0, theme);
    c.cairo_surface_mark_dirty(pixels.surface);
    for ([_]f64{ -1.0, 1.0 }) |way| {
        // Up the sides, then curling in under the fire.
        c.cairo_new_path(art);
        for ([_]struct { f64, Color }{ .{ 7.5, theme.black }, .{ 4.5, mix(theme.foreground, theme.black, 0.35) }, .{ 2.0, theme.foreground } }) |pass| {
            c.cairo_move_to(art, x + way * 11.0, y - 17.0);
            c.cairo_curve_to(art, x + way * 13.0, y - 8.0, x + way * 20.0, y - 6.0, x + way * 16.5, y + 7.0);
            setColor(art, pass[1], 1.0);
            c.cairo_set_line_width(art, pass[0]);
            c.cairo_stroke(art);
        }
        scroll(art, x + way * 8.5, y + 11.0, 8.5, if (way > 0.0) -0.3 else pi + 0.3, way, theme);
    }
    var buffer: [12]u8 = undefined;
    const number = std.fmt.bufPrint(&buffer, "{d}", .{layer}) catch "";
    keyface.selectTitleFont(art, .nocturne, c.CAIRO_FONT_WEIGHT_BOLD, number);
    const extents = keyface.fitText(art, number, 25.0, 18.0);
    c.cairo_move_to(art, x - extents.width / 2.0 - extents.x_bearing, y - 1.0 - extents.y_bearing - extents.height / 2.0);
    keyface.outlineText(art, number, theme.black, 1.6, 1.0);
    setColor(art, theme.yellow, 1.0);
    keyface.showText(art, number);
    c.cairo_destroy(art);
    pixels.finish(1.0);
}

/// An entered layer's name, as the game announces a fight: fire flares up and
/// the name spins round in it, in banded blue chrome, then goes out with it.
pub fn drawTitle(cr: *c.cairo_t, box: Rect, name: []const u8, seconds: f64, life: f64, theme: *const Theme) void {
    if (seconds >= life) return;
    const arriving = std.math.clamp(seconds / 0.45, 0.0, 1.0);
    const leaving = std.math.clamp((seconds - (life - 0.35)) / 0.35, 0.0, 1.0);
    c.cairo_new_path(cr);
    const pixels = Pixels.init(cr, box);
    const x = box.x + box.width / 2.0;
    const y = box.y + box.height * 0.62;
    const art = pixels.context();
    keyface.selectTitleFont(art, .nocturne, c.CAIRO_FONT_WEIGHT_BOLD, name);
    const extents = keyface.fitText(art, name, 34.0, box.width - 22.0);
    const flare = @min(1.0, seconds / 0.18) * (1.0 - leaving);
    const wide = @min(box.width, extents.width * 1.25 + 40.0);
    drawFire(&pixels, .{ .x = x - wide / 2.0, .y = box.y, .width = wide, .height = box.height }, seconds, 0.88 * flare, theme);
    c.cairo_surface_mark_dirty(pixels.surface);
    // One and a half turns in, edge on when it goes.
    const eased = 1.0 - (1.0 - arriving) * (1.0 - arriving);
    const turn = @cos((1.0 - eased) * 3.0 * pi) * (1.0 - leaving);
    if (@abs(turn) > 0.04) {
        c.cairo_translate(art, x, y);
        c.cairo_scale(art, turn, 1.0);
        c.cairo_move_to(art, -extents.width / 2.0 - extents.x_bearing, -extents.y_bearing - extents.height / 2.0);
        keyface.outlineText(art, name, theme.black, 2.0, 1.0);
        const chrome = c.cairo_pattern_create_linear(0.0, -extents.height / 2.0, 0.0, extents.height / 2.0);
        defer c.cairo_pattern_destroy(chrome);
        const pale = mix(theme.blue, theme.foreground, 0.85);
        const middle = mix(theme.blue, theme.foreground, 0.35);
        var from: f64 = 0.0;
        for ([_]struct { f64, Color }{ .{ 0.16, pale }, .{ 0.24, middle }, .{ 0.34, pale }, .{ 0.42, theme.blue }, .{ 0.6, pale }, .{ 1.0, theme.blue } }) |stripe| {
            for ([_]f64{ from, stripe[0] }) |edge| c.cairo_pattern_add_color_stop_rgb(chrome, edge, stripe[1].r, stripe[1].g, stripe[1].b);
            from = stripe[0];
        }
        c.cairo_set_source(art, chrome);
        keyface.showText(art, name);
    }
    c.cairo_destroy(art);
    pixels.finish(1.0);
}

/// The panel: the select screen's carved gate and dark hills on flat
/// magenta, framed like a life bar.
pub fn drawPanel(cr: *c.cairo_t, area: Rect, header: bool, theme: *const Theme) void {
    if (theme.panel_opacity <= 0.0) return;
    c.cairo_new_path(cr);
    const pixels = Pixels.init(cr, area);
    const art = pixels.context();
    const right = area.x + area.width;
    const bottom = area.y + area.height;
    const maroon = mix(theme.black, theme.dim, 0.18);
    const stone = [_]Color{ mix(theme.black, theme.dim, 0.35), mix(theme.black, theme.dim, 0.6), theme.dim, mix(theme.dim, theme.foreground, 0.3) };
    c.cairo_rectangle(art, area.x, area.y, area.width, area.height);
    setColor(art, theme.background, 1.0);
    c.cairo_fill(art);
    const x = keyface.canvas_width / 2.0;
    // The hills, sweeping down to the gate from both sides, on a darker edge.
    for ([_]struct { f64, Color }{ .{ 0.0, mix(theme.background, theme.black, 0.35) }, .{ 9.0, maroon } }) |layer| {
        for ([_]f64{ -1.0, 1.0 }) |way| {
            c.cairo_move_to(art, x + way * 490.0, 178.0 + layer[0]);
            c.cairo_curve_to(art, x + way * 400.0, 205.0 + layer[0], x + way * 330.0, 290.0 + layer[0], x + way * 290.0, 350.0 + layer[0]);
            c.cairo_curve_to(art, x + way * 250.0, 405.0 + layer[0], x + way * 190.0, 425.0 + layer[0], x, 432.0 + layer[0]);
            c.cairo_line_to(art, x, bottom);
            c.cairo_line_to(art, x + way * 490.0, bottom);
            c.cairo_close_path(art);
            setColor(art, layer[1], 1.0);
            c.cairo_fill(art);
        }
    }
    drawGate(art, x, 78.0, bottom, stone, theme);
    if (header) {
        c.cairo_rectangle(art, area.x, area.y, area.width, 47.0);
        setColor(art, theme.black, 1.0);
        c.cairo_fill(art);
        c.cairo_rectangle(art, area.x, area.y + 44.0, area.width, 3.0);
        setColor(art, theme.cyan, 1.0);
        c.cairo_fill(art);
        c.cairo_rectangle(art, area.x, area.y + 47.0, area.width, 2.0);
        setColor(art, theme.black, 1.0);
        c.cairo_fill(art);
    }
    var inset: f64 = 0.0;
    for ([_]struct { f64, Color }{ .{ 3.0, theme.black }, .{ 4.0, theme.cyan }, .{ 2.0, theme.black } }) |line| {
        c.cairo_set_line_join(art, c.CAIRO_LINE_JOIN_MITER);
        const middle = inset + line[0] / 2.0;
        c.cairo_rectangle(art, area.x + middle, area.y + middle, area.width - 2.0 * middle, area.height - 2.0 * middle);
        setColor(art, line[1], 1.0);
        c.cairo_set_line_width(art, line[0]);
        c.cairo_stroke(art);
        inset += line[0];
    }
    for ([_][3]f64{ .{ area.x + 13.0, bottom - 13.0, 0.0 }, .{ right - 13.0, bottom - 13.0, pi } }) |at| {
        scroll(art, at[0], at[1], 11.0, at[2] + 0.5 * pi, if (at[2] == 0.0) 1.0 else -1.0, theme);
    }
    c.cairo_destroy(art);
    pixels.finish(theme.panel_opacity);
}

/// The gate's stone arch, in four shades from dark to light, around (x, top).
fn drawGate(cr: *c.cairo_t, x: f64, top: f64, bottom: f64, stone: [4]Color, theme: *const Theme) void {
    const arch = struct {
        fn path(context: *c.cairo_t, center: f64, peak: f64, foot: f64, half: f64) void {
            c.cairo_new_path(context);
            c.cairo_move_to(context, center - half * 0.84, foot);
            c.cairo_line_to(context, center - half, peak + half);
            c.cairo_arc(context, center, peak + half, half, pi, 2.0 * pi);
            c.cairo_line_to(context, center + half * 0.84, foot);
            c.cairo_close_path(context);
        }
    }.path;
    // Nested arches, each a shade: outline, lit edge, band of blocks, inner edge, dark way in.
    for ([_]struct { f64, Color }{
        .{ 128.0, theme.black }, .{ 125.0, stone[3] }, .{ 121.0, stone[1] }, .{ 98.0, theme.black },
        .{ 95.0, stone[2] },     .{ 91.0, stone[0] },
    }) |ring| {
        arch(cr, x, top + 128.0 - ring[0], bottom, ring[0]);
        setColor(cr, ring[1], 1.0);
        c.cairo_fill(cr);
    }
    // A starry night through it, scattered the same way every time.
    var random = std.Random.DefaultPrng.init(1997);
    for (0..70) |index| {
        const angle = random.random().float(f64) * 2.0 * pi;
        const out = @sqrt(random.random().float(f64)) * 82.0;
        const size: f64 = if (index % 9 == 0) 3.2 else 1.6;
        c.cairo_rectangle(cr, x + out * @cos(angle), top + 170.0 + out * @sin(angle) * 1.65, size, size);
        setColor(cr, if (index % 3 == 0) theme.background else mix(theme.blue, theme.foreground, 0.3), 1.0);
        c.cairo_fill(cr);
    }
    // Joints between the arch's blocks, each with a lit edge.
    for ([_]struct { f64, Color }{ .{ 0.0, theme.black }, .{ 0.022, stone[2] } }) |pass| {
        for (0..12) |joint| {
            const angle = pi + (@as(f64, @floatFromInt(joint)) + 0.5) * pi / 12.0 + pass[0];
            c.cairo_move_to(cr, x + 99.0 * @cos(angle), top + 128.0 + 99.0 * @sin(angle));
            c.cairo_line_to(cr, x + 120.0 * @cos(angle), top + 128.0 + 120.0 * @sin(angle));
        }
        for ([_]f64{ -1.0, 1.0 }) |way| {
            var y = top + 160.0;
            while (y < bottom - 60.0) : (y += 34.0) {
                const at = y + pass[0] * 90.0;
                c.cairo_move_to(cr, x + way * 93.0, at);
                c.cairo_line_to(cr, x + way * 114.0, at);
            }
        }
        setColor(cr, pass[1], 1.0);
        c.cairo_set_line_width(cr, 1.8);
        c.cairo_stroke(cr);
    }
    // Steps up to it, and claws at its feet.
    for (0..4) |index| {
        const step: f64 = @floatFromInt(index);
        const half = 104.0 + step * 14.0;
        const y = bottom - 58.0 + step * 13.0;
        for ([_]struct { f64, f64, Color }{ .{ 0.0, 14.0, theme.black }, .{ 1.6, 3.0, stone[3] }, .{ 4.6, 8.0, stone[1] } }) |slab| {
            c.cairo_rectangle(cr, x - half, y + slab[0], half * 2.0, slab[1]);
            setColor(cr, slab[2], 1.0);
            c.cairo_fill(cr);
        }
    }
    for ([_]f64{ -1.0, 1.0 }) |way| {
        for ([_]struct { f64, Color }{ .{ 0.0, theme.black }, .{ 3.0, stone[2] }, .{ 9.0, stone[1] } }) |claw| {
            const in = claw[0];
            c.cairo_move_to(cr, x + way * (106.0 + in), bottom - 104.0 + in * 2.0);
            c.cairo_curve_to(cr, x + way * (112.0 + in), bottom - 50.0, x + way * 150.0, bottom - 24.0 + in * 0.4, x + way * (206.0 - in * 3.0), bottom - 26.0 + in * 0.6);
            c.cairo_curve_to(cr, x + way * 176.0, bottom - 10.0 - in * 0.4, x + way * 140.0, bottom - 6.0 - in * 0.4, x + way * (106.0 + in), bottom - 8.0 - in * 0.4);
            c.cairo_close_path(cr);
            setColor(cr, claw[1], 1.0);
            c.cairo_fill(cr);
        }
    }
}

/// A modifier chip: a life bar in its pale frame, full while the key is held.
pub fn drawLifeBar(cr: *c.cairo_t, area: Rect, full: bool, theme: *const Theme) void {
    const pixels = Pixels.init(cr, area);
    for (0..pixels.height) |row| {
        for (0..pixels.width) |column| {
            const edge = @min(column, row, pixels.width - 1 - column, pixels.height - 1 - row);
            const line: usize = @trunc(@max(1.0, @round(1.6 / pixels.cell)));
            const shade = if (full and row * 3 < pixels.height) mix(theme.green, theme.foreground, 0.4) else theme.green;
            pixels.set(column, row, if (edge < line)
                theme.cyan
            else if (edge < line * 2 or !full)
                theme.black
            else if (row * 4 > pixels.height * 3 and (column + row) % 2 == 0)
                mix(theme.green, theme.black, 0.4)
            else
                shade);
        }
    }
    pixels.finish(1.0);
}
