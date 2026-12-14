//! Keys shown as symbols, as Keymapp shows them: ⌫ for Backspace, ⏎ for
//! Enter, ␣ for Space and so on (`key_symbols`, on by default).
//!
//! A label carries the symbol's Unicode character, so logs and the key
//! history read naturally, but no font draws it: `textExtents` and
//! `showText` in keyface.zig find these characters and draw small vector
//! icons in their place. They look the same, and sharp, whatever fonts the
//! system has.
//!
//! A picture of your own replaces a built-in icon:
//! `~/.config/twikey/symbols/<name>.png`, named after the symbol (`meta.png`,
//! `backspace.png`, …, as `Symbol` lists them). Like the built-in icons it's
//! drawn in the label's colour, so it suits every theme and style: it's
//! turned into a one-colour shape when it loads (see `toShape`).

const std = @import("std");
const c = @import("c");
const Problem = @import("problem.zig").Problem;

pub const Symbol = enum {
    space,
    enter,
    backspace,
    delete,
    tab,
    shift,
    caps_lock,
    /// The Meta (Super, GUI) key: a penguin, as Linux's key.
    meta,
    left,
    right,
    up,
    down,
    volume_up,
    volume_down,
    mute,
    play_pause,
    stop,
    next,
    previous,
    /// The keypad's arithmetic keys.
    plus,
    minus,
    multiply,
    divide,
    /// A key that switches layers: two stacked rhombuses, as Keymapp draws
    /// them. Its label carries the character and then the layer's number
    /// ("⧉3"). Alone on a key it's drawn big with the number in it
    /// (`drawBigLayer`); beside other text, small with the number after it.
    layer,

    /// The character a label carries for it.
    pub fn character(symbol: Symbol) []const u8 {
        return switch (symbol) {
            .space => "␣",
            .enter => "⏎",
            .backspace => "⌫",
            .delete => "⌦",
            .tab => "⇥",
            .shift => "⇧",
            .caps_lock => "⇪",
            .meta => "🐧",
            .left => "←",
            .right => "→",
            .up => "↑",
            .down => "↓",
            .volume_up => "🔊",
            .volume_down => "🔉",
            .mute => "🔇",
            .play_pause => "⏯",
            .stop => "⏹",
            .next => "⏭",
            .previous => "⏮",
            // Not "×": the key history writes repeats as "×3".
            .plus => "＋",
            .minus => "−",
            .multiply => "✕",
            .divide => "÷",
            .layer => "⧉",
        };
    }

    /// How wide its icon is, in font sizes.
    fn width(symbol: Symbol) f64 {
        return switch (symbol) {
            .space => 1.5,
            .backspace, .delete, .volume_up, .volume_down, .mute, .play_pause, .next, .previous => 1.25,
            .meta => 1.35,
            .tab, .enter => 1.05,
            .layer => 1.1,
            else => 0.9,
        };
    }
};

/// Pictures of your own as one-colour shapes (A8 surfaces: only coverage),
/// drawn instead of the built-in icons; null for none. One table for the
/// whole program, as every label drawn anywhere uses it.
var custom: [std.enums.values(Symbol).len]?*c.cairo_surface_t = @splat(null);

/// Loads the pictures named after symbols from `dirs`, replacing any loaded
/// before: for each symbol, the first folder with a readable one wins (your
/// own folder comes first, then the defaults installed with Twikey). A file
/// that isn't a readable PNG is skipped, and `problem` names it.
pub fn loadCustom(arena: std.mem.Allocator, dirs: []const []const u8, problem: *Problem) void {
    clearCustom();
    for (std.enums.values(Symbol)) |symbol| {
        // Its number is part of the icon, so no picture replaces it.
        if (symbol == .layer) continue;
        for (dirs) |dir| {
            const file = std.fmt.allocPrintSentinel(arena, "{s}/{s}.png", .{ dir, @tagName(symbol) }, 0) catch continue;
            const surface = c.cairo_image_surface_create_from_png(file).?;
            defer c.cairo_surface_destroy(surface);
            const status = c.cairo_surface_status(surface);
            if (status == c.CAIRO_STATUS_SUCCESS) {
                custom[@backingInt(symbol)] = toShape(surface);
                break;
            }
            if (status != c.CAIRO_STATUS_FILE_NOT_FOUND) problem.set("{s} isn't a PNG Cairo can read (an SVG renamed .png, say)", .{file});
        }
    }
}

pub fn clearCustom() void {
    for (&custom) |*slot| if (slot.*) |surface| {
        c.cairo_surface_destroy(surface);
        slot.* = null;
    };
}

/// Writes the names of the symbols with pictures of their own, for
/// `--diagnose`.
pub fn describeCustom(writer: *std.Io.Writer) !void {
    var any_custom = false;
    for (std.enums.values(Symbol)) |symbol| {
        if (custom[@backingInt(symbol)] == null) continue;
        try writer.print("{s}{s}.png", .{ if (any_custom) ", " else "", @tagName(symbol) });
        any_custom = true;
    }
    if (!any_custom) try writer.writeAll("built in");
}

/// The symbol for an Oryx (QMK) key code, if it has one.
pub fn fromCode(code: []const u8) ?Symbol {
    const table = [_]struct { []const u8, Symbol }{
        .{ "KC_SPACE", .space },       .{ "KC_SPC", .space },
        .{ "KC_ENTER", .enter },       .{ "KC_ENT", .enter },
        .{ "KC_BSPC", .backspace },    .{ "KC_BACKSPACE", .backspace },
        .{ "KC_DELETE", .delete },     .{ "KC_DEL", .delete },
        .{ "KC_TAB", .tab },           .{ "KC_LEFT_SHIFT", .shift },
        .{ "KC_RIGHT_SHIFT", .shift }, .{ "KC_LSFT", .shift },
        .{ "KC_RSFT", .shift },        .{ "KC_CAPS_LOCK", .caps_lock },
        .{ "KC_CAPS", .caps_lock },    .{ "KC_LEFT_GUI", .meta },
        .{ "KC_RIGHT_GUI", .meta },    .{ "KC_LGUI", .meta },
        .{ "KC_RGUI", .meta },         .{ "KC_LEFT", .left },
        .{ "KC_RIGHT", .right },       .{ "KC_UP", .up },
        .{ "KC_DOWN", .down },         .{ "KC_AUDIO_VOL_UP", .volume_up },
        .{ "KC_VOLU", .volume_up },    .{ "KC_AUDIO_VOL_DOWN", .volume_down },
        .{ "KC_VOLD", .volume_down },  .{ "KC_AUDIO_MUTE", .mute },
        .{ "KC_MUTE", .mute },         .{ "KC_MEDIA_PLAY_PAUSE", .play_pause },
        .{ "KC_MPLY", .play_pause },   .{ "KC_MEDIA_STOP", .stop },
        .{ "KC_MSTP", .stop },         .{ "KC_MEDIA_NEXT_TRACK", .next },
        .{ "KC_MNXT", .next },         .{ "KC_MEDIA_PREV_TRACK", .previous },
        .{ "KC_MPRV", .previous },     .{ "KC_KP_PLUS", .plus },
        .{ "KC_KP_MINUS", .minus },    .{ "KC_KP_ASTERISK", .multiply },
        .{ "KC_KP_SLASH", .divide },
    };
    for (table) |entry| {
        if (std.mem.eql(u8, entry[0], code)) return entry[1];
    }
    return null;
}

/// The symbol whose character starts `text`, if one does.
pub fn at(text: []const u8) ?Symbol {
    // Every symbol character is outside ASCII, so plain labels skip the search.
    if (text.len == 0 or text[0] < 0x80) return null;
    for (std.enums.values(Symbol)) |symbol| {
        if (std.mem.startsWith(u8, text, symbol.character())) return symbol;
    }
    return null;
}

/// Whether `text` holds any symbol character.
pub fn any(text: []const u8) bool {
    for (0..text.len) |index| {
        if (at(text[index..]) != null) return true;
    }
    return false;
}

/// Icons are drawn this much bigger than a capital letter: at the same
/// size their thin lines look smaller than letters do.
const scale = 1.3;

/// How far a symbol's icon advances the text, at font size `size`, with a
/// little room either side.
pub fn advance(symbol: Symbol, size: f64) f64 {
    return (symbol.width() * scale + 0.24) * size;
}

/// The big layer icon (alone on its key, with its number in it): how much
/// taller than other icons, and how wide, in font sizes.
const big_layer_tall: f64 = 1.9;
const big_layer_width: f64 = 1.6;

/// How far the big layer icon advances the text, at font size `size`.
pub fn bigLayerAdvance(size: f64) f64 {
    return (big_layer_width * scale + 0.24) * size;
}

/// The big layer icon's height above the baseline.
pub fn bigLayerHeight(size: f64) f64 {
    return height(.layer, size) * big_layer_tall;
}

/// An icon's height above the baseline. The penguin stands taller, so its
/// details show.
pub fn height(symbol: Symbol, size: f64) f64 {
    const tall: f64 = switch (symbol) {
        .meta => 1.4,
        else => 1.0,
    };
    return 0.72 * scale * tall * size;
}

/// Draws `symbol` at the current point (on the text baseline) in the current
/// colour, at font size `size`, and moves the current point past it, as text
/// would.
pub fn draw(cr: *c.cairo_t, symbol: Symbol, size: f64) void {
    drawWithNumber(cr, symbol, size, null);
}

/// Draws the big layer icon with the layer's `number` in it, like `draw`.
pub fn drawBigLayer(cr: *c.cairo_t, number: []const u8, size: f64) void {
    drawWithNumber(cr, .layer, size, number);
}

/// Draws `symbol`; with a `number`, the big layer icon holding it.
fn drawWithNumber(cr: *c.cairo_t, symbol: Symbol, size: f64, number: ?[]const u8) void {
    var x: f64 = 0.0;
    var baseline: f64 = 0.0;
    c.cairo_get_current_point(cr, &x, &baseline);
    c.cairo_save(cr);
    // Follow the label's own antialiasing (retro draws pixel-sharp text).
    const font_options = c.cairo_font_options_create();
    defer c.cairo_font_options_destroy(font_options);
    c.cairo_get_font_options(cr, font_options);
    if (c.cairo_font_options_get_antialias(font_options) == c.CAIRO_ANTIALIAS_NONE) c.cairo_set_antialias(cr, c.CAIRO_ANTIALIAS_NONE);
    // The icon's box: a unit of `h` across, from its top (0) to the baseline (1).
    const h = if (number != null) bigLayerHeight(size) else height(symbol, size);
    if (custom[@backingInt(symbol)]) |picture| {
        drawPicture(cr, picture, x + 0.12 * size, baseline - h, symbol.width() * scale * size, h);
        c.cairo_restore(cr);
        c.cairo_move_to(cr, x + advance(symbol, size), baseline);
        return;
    }
    c.cairo_translate(cr, x + 0.12 * size, baseline - h);
    c.cairo_scale(cr, h, h);
    c.cairo_new_path(cr);
    c.cairo_set_line_width(cr, 0.14);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_ROUND);
    const w = if (number != null) big_layer_width / (0.72 * big_layer_tall) else symbol.width() / 0.72;
    switch (symbol) {
        .space => stroke(cr, &.{ .{ 0.1, 0.3 }, .{ 0.1, 0.9 }, .{ w - 0.1, 0.9 }, .{ w - 0.1, 0.3 } }),
        .enter => {
            stroke(cr, &.{ .{ w - 0.08, 0.05 }, .{ w - 0.08, 0.62 }, .{ 0.1, 0.62 } });
            stroke(cr, &.{ .{ 0.45, 0.3 }, .{ 0.1, 0.62 }, .{ 0.45, 0.94 } });
        },
        .backspace, .delete => {
            // A key pointing the way it erases, with a cross in it.
            const flip = symbol == .delete;
            const point = mirrored;
            closed(cr, &.{ point(flip, w, 0.05, 0.5), point(flip, w, 0.5, 0.06), point(flip, w, w - 0.05, 0.06), point(flip, w, w - 0.05, 0.94), point(flip, w, 0.5, 0.94) });
            stroke(cr, &.{ point(flip, w, 0.82, 0.3), point(flip, w, 1.22, 0.7) });
            stroke(cr, &.{ point(flip, w, 1.22, 0.3), point(flip, w, 0.82, 0.7) });
        },
        .tab => {
            stroke(cr, &.{ .{ 0.05, 0.5 }, .{ w - 0.3, 0.5 } });
            stroke(cr, &.{ .{ w - 0.6, 0.2 }, .{ w - 0.3, 0.5 }, .{ w - 0.6, 0.8 } });
            stroke(cr, &.{ .{ w - 0.07, 0.12 }, .{ w - 0.07, 0.88 } });
        },
        .shift => closed(cr, &arrow(w, 0.04, 0.96)),
        .caps_lock => {
            closed(cr, &arrow(w, 0.04, 0.7));
            stroke(cr, &.{ .{ w * 0.3, 0.94 }, .{ w * 0.7, 0.94 } });
        },
        .meta => penguin(cr, w / 2.0),
        .left => {
            stroke(cr, &.{ .{ w - 0.08, 0.5 }, .{ 0.08, 0.5 } });
            stroke(cr, &.{ .{ 0.45, 0.13 }, .{ 0.08, 0.5 }, .{ 0.45, 0.87 } });
        },
        .right => {
            stroke(cr, &.{ .{ 0.08, 0.5 }, .{ w - 0.08, 0.5 } });
            stroke(cr, &.{ .{ w - 0.45, 0.13 }, .{ w - 0.08, 0.5 }, .{ w - 0.45, 0.87 } });
        },
        .up => {
            stroke(cr, &.{ .{ w / 2.0, 0.96 }, .{ w / 2.0, 0.04 } });
            stroke(cr, &.{ .{ w / 2.0 - 0.37, 0.41 }, .{ w / 2.0, 0.04 }, .{ w / 2.0 + 0.37, 0.41 } });
        },
        .down => {
            stroke(cr, &.{ .{ w / 2.0, 0.04 }, .{ w / 2.0, 0.96 } });
            stroke(cr, &.{ .{ w / 2.0 - 0.37, 0.59 }, .{ w / 2.0, 0.96 }, .{ w / 2.0 + 0.37, 0.59 } });
        },
        .volume_up, .volume_down, .mute => {
            filled(cr, &.{ .{ 0.05, 0.34 }, .{ 0.3, 0.34 }, .{ 0.66, 0.04 }, .{ 0.66, 0.96 }, .{ 0.3, 0.66 }, .{ 0.05, 0.66 } });
            switch (symbol) {
                .mute => {
                    stroke(cr, &.{ .{ 0.98, 0.32 }, .{ 1.34, 0.68 } });
                    stroke(cr, &.{ .{ 1.34, 0.32 }, .{ 0.98, 0.68 } });
                },
                else => {
                    wave(cr, 0.3);
                    if (symbol == .volume_up) wave(cr, 0.58);
                },
            }
        },
        .play_pause => {
            filled(cr, &.{ .{ 0.05, 0.06 }, .{ 0.75, 0.5 }, .{ 0.05, 0.94 } });
            filled(cr, &.{ .{ 0.98, 0.06 }, .{ 1.16, 0.06 }, .{ 1.16, 0.94 }, .{ 0.98, 0.94 } });
            filled(cr, &.{ .{ 1.34, 0.06 }, .{ 1.52, 0.06 }, .{ 1.52, 0.94 }, .{ 1.34, 0.94 } });
        },
        .stop => filled(cr, &.{ .{ 0.1, 0.1 }, .{ w - 0.1, 0.1 }, .{ w - 0.1, 0.9 }, .{ 0.1, 0.9 } }),
        .next, .previous => {
            // Two triangles and a bar, pointing the way it skips.
            const flip = symbol == .previous;
            const point = mirrored;
            filled(cr, &.{ point(flip, w, 0.05, 0.06), point(flip, w, 0.68, 0.5), point(flip, w, 0.05, 0.94) });
            filled(cr, &.{ point(flip, w, 0.68, 0.06), point(flip, w, 1.31, 0.5), point(flip, w, 0.68, 0.94) });
            filled(cr, &.{ point(flip, w, 1.36, 0.06), point(flip, w, 1.54, 0.06), point(flip, w, 1.54, 0.94), point(flip, w, 1.36, 0.94) });
        },
        .plus => {
            stroke(cr, &.{ .{ w / 2.0 - 0.36, 0.5 }, .{ w / 2.0 + 0.36, 0.5 } });
            stroke(cr, &.{ .{ w / 2.0, 0.14 }, .{ w / 2.0, 0.86 } });
        },
        .minus => stroke(cr, &.{ .{ w / 2.0 - 0.36, 0.5 }, .{ w / 2.0 + 0.36, 0.5 } }),
        .multiply => {
            stroke(cr, &.{ .{ w / 2.0 - 0.3, 0.2 }, .{ w / 2.0 + 0.3, 0.8 } });
            stroke(cr, &.{ .{ w / 2.0 + 0.3, 0.2 }, .{ w / 2.0 - 0.3, 0.8 } });
        },
        .divide => {
            stroke(cr, &.{ .{ w / 2.0 - 0.36, 0.5 }, .{ w / 2.0 + 0.36, 0.5 } });
            for ([_]f64{ 0.17, 0.83 }) |y| {
                c.cairo_new_sub_path(cr);
                c.cairo_arc(cr, w / 2.0, y, 0.09, 0.0, 2.0 * std.math.pi);
            }
            c.cairo_fill(cr);
        },
        .layer => layers(cr, w, number orelse ""),
    }
    c.cairo_restore(cr);
    c.cairo_move_to(cr, x + if (number != null) bigLayerAdvance(size) else advance(symbol, size), baseline);
}

/// (`px`, `py`), mirrored across an icon `full` wide when `mirror` is set:
/// how Delete and Previous reuse Backspace's and Next's shapes.
fn mirrored(mirror: bool, full: f64, px: f64, py: f64) [2]f64 {
    return .{ if (mirror) full - px else px, py };
}

/// `picture` fitted into the box at (`x`, `y`), `width` by `height`, keeping
/// its proportions, centred, and as see-through as the label's colour (so it
/// fades with faded keys).
fn drawPicture(cr: *c.cairo_t, shape: *c.cairo_surface_t, x: f64, y: f64, width: f64, height_in: f64) void {
    const shape_width: f64 = @floatFromInt(c.cairo_image_surface_get_width(shape));
    const shape_height: f64 = @floatFromInt(c.cairo_image_surface_get_height(shape));
    const fit = @min(width / shape_width, height_in / shape_height);
    c.cairo_translate(cr, x + (width - shape_width * fit) / 2.0, y + (height_in - shape_height * fit) / 2.0);
    c.cairo_scale(cr, fit, fit);
    // The label's colour (and transparency), through the shape.
    c.cairo_mask_surface(cr, shape, 0.0, 0.0);
}

/// `picture` as a one-colour shape: how much of the label's colour each
/// pixel takes. A mostly dark picture (a black icon, or a dark figure with
/// light details) keeps its dark parts and loses its light ones; a mostly
/// light picture (a white icon) the other way round. Either way its details
/// survive as see-through parts, as in the built-in icons.
fn toShape(picture: *c.cairo_surface_t) *c.cairo_surface_t {
    const width = c.cairo_image_surface_get_width(picture);
    const height_px = c.cairo_image_surface_get_height(picture);
    // Onto ARGB32 first, whatever the PNG's own format.
    const argb = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, width, height_px).?;
    defer c.cairo_surface_destroy(argb);
    const painter = c.cairo_create(argb).?;
    c.cairo_set_source_surface(painter, picture, 0.0, 0.0);
    c.cairo_paint(painter);
    c.cairo_destroy(painter);
    c.cairo_surface_flush(argb);
    const pixels: [*]const u32 = @ptrCast(@alignCast(c.cairo_image_surface_get_data(argb)));
    const stride: usize = @intCast(@divExact(c.cairo_image_surface_get_stride(argb), 4));
    const w: usize = @intCast(width);
    const h: usize = @intCast(height_px);

    // Is it mostly dark or mostly light, weighting each pixel by its opacity?
    var light_sum: f64 = 0.0;
    var weight: f64 = 0.0;
    for (0..h) |y| for (pixels[y * stride ..][0..w]) |pixel| {
        const alpha = pixelAlpha(pixel);
        light_sum += lightness(pixel) * alpha;
        weight += alpha;
    };
    const keep_dark = weight == 0.0 or light_sum / weight < 0.5;

    const shape = c.cairo_image_surface_create(c.CAIRO_FORMAT_A8, width, height_px).?;
    const coverage: [*]u8 = c.cairo_image_surface_get_data(shape);
    const shape_stride: usize = @intCast(c.cairo_image_surface_get_stride(shape));
    for (0..h) |y| for (pixels[y * stride ..][0..w], 0..) |pixel, x| {
        const light = lightness(pixel);
        const amount = pixelAlpha(pixel) * (if (keep_dark) 1.0 - light else light);
        coverage[y * shape_stride + x] = @intFromFloat(@round(amount * 255.0));
    };
    c.cairo_surface_mark_dirty(shape);
    return shape;
}

fn pixelAlpha(pixel: u32) f64 {
    return @as(f64, @floatFromInt(pixel >> 24)) / 255.0;
}

/// A premultiplied ARGB pixel's lightness, 0 (black) to 1 (white).
fn lightness(pixel: u32) f64 {
    const alpha: f64 = @floatFromInt(pixel >> 24);
    if (alpha == 0.0) return 0.0;
    const channel = struct {
        fn of(value: u32, shift: u5, a: f64) f64 {
            return @as(f64, @floatFromInt((value >> shift) & 0xff)) / a;
        }
    }.of;
    return 0.2126 * channel(pixel, 16, alpha) + 0.7152 * channel(pixel, 8, alpha) + 0.0722 * channel(pixel, 0, alpha);
}

/// The outline of an up arrow for Shift, `w` across, from `top` to `bottom`.
fn arrow(w: f64, top: f64, bottom: f64) [7][2]f64 {
    const middle = top + (bottom - top) * 0.48;
    const half = w / 2.0;
    return .{
        .{ half, top },           .{ w - 0.04, middle },    .{ half + 0.24, middle },
        .{ half + 0.24, bottom }, .{ half - 0.24, bottom }, .{ half - 0.24, middle },
        .{ 0.04, middle },
    };
}

/// A penguin centred on `x`, in outline like the rest: body, belly,
/// flippers held out and feet, with small eyes and a beak.
fn penguin(cr: *c.cairo_t, x: f64) void {
    c.cairo_set_line_width(cr, 0.075);
    // The body: a narrow head widening into a round body.
    c.cairo_move_to(cr, x, 0.03);
    c.cairo_curve_to(cr, x + 0.16, 0.03, x + 0.2, 0.17, x + 0.2, 0.29);
    c.cairo_curve_to(cr, x + 0.2, 0.42, x + 0.34, 0.54, x + 0.34, 0.7);
    c.cairo_curve_to(cr, x + 0.34, 0.84, x + 0.18, 0.9, x, 0.9);
    c.cairo_curve_to(cr, x - 0.18, 0.9, x - 0.34, 0.84, x - 0.34, 0.7);
    c.cairo_curve_to(cr, x - 0.34, 0.54, x - 0.2, 0.42, x - 0.2, 0.29);
    c.cairo_curve_to(cr, x - 0.2, 0.17, x - 0.16, 0.03, x, 0.03);
    c.cairo_close_path(cr);
    c.cairo_stroke(cr);
    // The belly.
    c.cairo_move_to(cr, x, 0.45);
    c.cairo_curve_to(cr, x + 0.13, 0.45, x + 0.2, 0.6, x + 0.2, 0.7);
    c.cairo_curve_to(cr, x + 0.2, 0.8, x + 0.1, 0.84, x, 0.84);
    c.cairo_curve_to(cr, x - 0.1, 0.84, x - 0.2, 0.8, x - 0.2, 0.7);
    c.cairo_curve_to(cr, x - 0.2, 0.6, x - 0.13, 0.45, x, 0.45);
    c.cairo_close_path(cr);
    c.cairo_stroke(cr);
    // Flippers, held out from the sides.
    for ([_]f64{ -1.0, 1.0 }) |side| {
        c.cairo_move_to(cr, x + side * 0.27, 0.5);
        c.cairo_curve_to(cr, x + side * 0.42, 0.56, x + side * 0.47, 0.66, x + side * 0.45, 0.75);
        c.cairo_stroke(cr);
    }
    // Eyes and beak.
    for ([_]f64{ -0.07, 0.07 }) |side| {
        c.cairo_new_sub_path(cr);
        c.cairo_arc(cr, x + side, 0.18, 0.035, 0.0, 2.0 * std.math.pi);
    }
    c.cairo_fill(cr);
    filled(cr, &.{ .{ x - 0.07, 0.26 }, .{ x + 0.07, 0.26 }, .{ x, 0.33 } });
    // Feet: two flat outlined ovals.
    for ([_]f64{ -0.15, 0.15 }) |side| {
        c.cairo_save(cr);
        c.cairo_translate(cr, x + side, 0.95);
        c.cairo_scale(cr, 0.14, 0.05);
        c.cairo_new_sub_path(cr);
        c.cairo_arc(cr, 0.0, 0.0, 1.0, 0.0, 2.0 * std.math.pi);
        c.cairo_restore(cr);
        c.cairo_stroke(cr);
    }
}

/// Two stacked rhombuses, `w` across: the top one whole, the one below
/// showing only its lower edges. The layer's `number`, if any, sits in the
/// top one.
fn layers(cr: *c.cairo_t, w: f64, number: []const u8) void {
    const middle = w / 2.0;
    const side = 0.05;
    c.cairo_set_line_width(cr, if (number.len > 0) 0.09 else 0.11);
    closed(cr, &.{ .{ middle, 0.02 }, .{ w - side, 0.35 }, .{ middle, 0.68 }, .{ side, 0.35 } });
    stroke(cr, &.{ .{ side, 0.64 }, .{ middle, 0.97 }, .{ w - side, 0.64 } });
    centredNumber(cr, number, middle, 0.35, 0.3);
}

/// `number` in the current font, `size` tall, centred on (`x`, `y`).
fn centredNumber(cr: *c.cairo_t, number: []const u8, x: f64, y: f64, size: f64) void {
    if (number.len == 0) return;
    var buffer: [8]u8 = undefined;
    const len = @min(number.len, buffer.len - 1);
    @memcpy(buffer[0..len], number[0..len]);
    buffer[len] = 0;
    const text: [*:0]const u8 = @ptrCast(&buffer);
    c.cairo_set_font_size(cr, size / 0.72);
    var extents: c.cairo_text_extents_t = undefined;
    c.cairo_text_extents(cr, text, &extents);
    c.cairo_move_to(cr, x - extents.width / 2.0 - extents.x_bearing, y - extents.height / 2.0 - extents.y_bearing);
    c.cairo_show_text(cr, text);
}

/// One sound wave beside the speaker, `radius` out from its cone.
fn wave(cr: *c.cairo_t, radius: f64) void {
    c.cairo_new_sub_path(cr);
    c.cairo_arc(cr, 0.66, 0.5, radius, -0.85, 0.85);
    c.cairo_stroke(cr);
}

fn path(cr: *c.cairo_t, points: []const [2]f64) void {
    c.cairo_move_to(cr, points[0][0], points[0][1]);
    for (points[1..]) |point| c.cairo_line_to(cr, point[0], point[1]);
}

fn stroke(cr: *c.cairo_t, points: []const [2]f64) void {
    path(cr, points);
    c.cairo_stroke(cr);
}

fn closed(cr: *c.cairo_t, points: []const [2]f64) void {
    path(cr, points);
    c.cairo_close_path(cr);
    c.cairo_stroke(cr);
}

fn filled(cr: *c.cairo_t, points: []const [2]f64) void {
    path(cr, points);
    c.cairo_close_path(cr);
    c.cairo_fill(cr);
}

test "codes map to symbols, and labels find them" {
    try std.testing.expectEqual(Symbol.backspace, fromCode("KC_BSPC").?);
    try std.testing.expectEqual(Symbol.volume_up, fromCode("KC_AUDIO_VOL_UP").?);
    try std.testing.expectEqual(null, fromCode("KC_A"));
    try std.testing.expectEqual(Symbol.enter, at("⏎").?);
    try std.testing.expectEqual(null, at("Enter"));
    try std.testing.expect(any("Ctrl+⌫"));
    try std.testing.expect(!any("Ctrl+S"));
    // Every symbol's character is found again, and none starts another's.
    for (std.enums.values(Symbol)) |symbol| try std.testing.expectEqual(symbol, at(symbol.character()).?);
}

test "a picture of your own replaces a symbol's icon, in the label's colour" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    // A dark picture with a white middle for Meta, and a file that isn't a PNG.
    const picture = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 16, 16).?;
    defer c.cairo_surface_destroy(picture);
    const paint = c.cairo_create(picture).?;
    c.cairo_set_source_rgb(paint, 0.0, 0.0, 0.0);
    c.cairo_paint(paint);
    c.cairo_set_source_rgb(paint, 1.0, 1.0, 1.0);
    c.cairo_rectangle(paint, 6.0, 6.0, 4.0, 4.0);
    c.cairo_fill(paint);
    c.cairo_destroy(paint);
    try std.testing.expect(c.cairo_surface_write_to_png(picture, try std.fmt.allocPrintSentinel(arena, "{s}/meta.png", .{dir}, 0)) == c.CAIRO_STATUS_SUCCESS);
    try tmp.dir.writeFile(io, .{ .sub_path = "enter.png", .data = "<svg/>" });
    var problem: Problem = .{};
    loadCustom(arena, &.{dir}, &problem);
    defer clearCustom();
    try std.testing.expect(custom[@backingInt(Symbol.meta)] != null);
    try std.testing.expect(std.mem.endsWith(u8, problem.message(), "enter.png isn't a PNG Cairo can read (an SVG renamed .png, say)"));
    // Drawn in a green label colour: the dark part is green, the white middle see-through.
    const canvas = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 64, 64).?;
    defer c.cairo_surface_destroy(canvas);
    const cr = c.cairo_create(canvas).?;
    defer c.cairo_destroy(cr);
    c.cairo_set_source_rgb(cr, 0.0, 1.0, 0.0);
    c.cairo_move_to(cr, 4.0, 48.0);
    draw(cr, .meta, 20.0);
    c.cairo_surface_flush(canvas);
    const pixels: [*]u32 = @ptrCast(@alignCast(c.cairo_image_surface_get_data(canvas)));
    const stride: usize = @intCast(@divExact(c.cairo_image_surface_get_stride(canvas), 4));
    // The picture lands about 26 px square at (10.9, 21.8): near its dark edge,
    // then in its white middle.
    try std.testing.expectEqual(@as(u32, 0xff00ff00), pixels[23 * stride + 12]);
    try std.testing.expectEqual(@as(u32, 0), pixels[35 * stride + 24]);
}
