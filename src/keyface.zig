//! One key drawn in one of its styles: its face, then its labels.
//! `make parity` checks every style pixel by pixel against reference renders.

const std = @import("std");
const c = @import("c");
const Color = @import("theme.zig").Color;
const Theme = @import("theme.zig").Theme;
const parseColor = @import("theme.zig").parseColor;
const symbols = @import("symbols.zig");
const darknessflame = @import("darknessflame.zig");
const eclipse = @import("eclipse.zig");
const grimoire = @import("grimoire.zig");
const liquid = @import("liquid.zig");
const overdrive = @import("overdrive.zig");
const Key = @import("layout.zig").Key;

const pi = std.math.pi;

/// The canvas the keyboard is laid out on, in its own units.
pub const canvas_width: f64 = 960.0;
// About the Moonlander's own proportions (17u wide, ~8.6u tall with thumbs).
pub const canvas_height: f64 = 480.0;

/// (x, y, width, height) in canvas units.
pub const Rect = struct { x: f64, y: f64, width: f64, height: f64 };

/// How keys are drawn.
pub const Style = enum {
    /// Filled keycaps with outlines coloured by their Oryx glow.
    classic,
    /// Outlines only; a pressed key fills in.
    outline,
    /// Soft filled tiles without outlines.
    flat,
    /// Labels only; a pressed key gets a highlight behind it.
    labels,
    /// Glowing outlines and coloured labels.
    neon,
    /// Like neon, fainter until pressed, and each press sends a ripple of
    /// light out across the keys around it (render.zig's `Ripple`).
    neon2,
    /// Square monospace cells in phosphor green; pressed keys invert.
    terminal,
    /// Dashed technical-drawing outlines.
    blueprint,
    /// Fake-3D caps on a darker base; pressed caps sink.
    keycap,
    /// Every key a circle.
    dots,
    /// Vewlix-cabinet Sanwa buttons; the fighter and lever live here too.
    arcade,
    /// 8-bit pixel art: stepped corners, unsmoothed uppercase labels, scanlines.
    retro,
    /// Translucent glass caps with a rim and a sheen.
    glass,
    /// Thin flat laptop caps on a soft shadow.
    chiclet,
    /// Caps filled with a gradient that drifts across the board: green,
    /// teal, violet.
    aurora,
    /// Neumorphism: keys softly raised from the surface; pressed ones sink.
    soft,
    /// A spellbook page: thin, slightly crooked double gold frames around
    /// midnight keys; a pressed key burns like an ember, dithered at its edge.
    grimoire,
    /// A fighting game's steel: chamfered tiles, mirrored between the halves;
    /// presses are player one's red on the left and player two's blue on the
    /// right, in a cursor's brackets.
    overdrive,
    /// Drops of clear glass under one light; pressed ones fill with colour and
    /// melt into their neighbours (liquid.zig).
    liquid,
    /// Keys brushed in black ink; pressed ones burn with black flame, edged in
    /// violet, while they are held (darknessflame.zig).
    darknessflame,
    /// Black iron plates lit in pen strokes; pressed ones turn red and throw a
    /// burst of it, and a black sun hangs between the halves (eclipse.zig).
    eclipse,

    /// "classic, outline, …", for messages.
    pub const names = blk: {
        const all = @typeInfo(Style).@"enum".field_names;
        var list: []const u8 = all[0];
        for (all[1..]) |name| list = list ++ ", " ++ name;
        break :blk list;
    };

    /// Whether presses send ripples across the keys (render.zig's `Ripple`).
    pub fn ripples(style: Style) bool {
        return style == .neon2;
    }

    /// How many times `tap_linger` a released key glows: embers and flames
    /// take a while to die, spilt red a little.
    pub fn afterglow(style: Style) f64 {
        return switch (style) {
            .grimoire, .darknessflame => 4.0,
            .eclipse => 2.0,
            else => 1.0,
        };
    }

    /// Whether it has a font of its own for the header and layer names.
    pub fn hasTitleFont(style: Style) bool {
        return style == .grimoire or style == .overdrive or style == .darknessflame or style == .eclipse;
    }

    pub fn parse(value: []const u8) ?Style {
        return std.meta.stringToEnum(Style, value);
    }
};

/// The `ghost` setting: whether keys show only while pressed, in any style.
pub const Ghost = enum {
    off,
    /// Nothing until pressed; no panel either.
    original,
    /// Like original, and each press sends a ripple across the keys around it.
    ripple,

    pub const names = "off, original, ripple";

    /// An empty value is off, like leaving the setting out.
    pub fn parse(value: []const u8) ?Ghost {
        if (value.len == 0) return .off;
        return std.meta.stringToEnum(Ghost, value);
    }
};

/// A key placed on the canvas: centre-relative box (top-left corner, size)
/// before rotating by `angle` about its centre.
pub const KeyShape = struct {
    index: usize,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    angle: f64,
};

pub fn setColor(cr: *c.cairo_t, color: Color, alpha: f64) void {
    c.cairo_set_source_rgba(cr, color.r, color.g, color.b, alpha);
}

/// `from` blended `amount` (0 to 1) of the way towards `to`.
pub fn mix(from: Color, to: Color, amount: f64) Color {
    return .{
        .r = from.r + (to.r - from.r) * amount,
        .g = from.g + (to.g - from.g) * amount,
        .b = from.b + (to.b - from.b) * amount,
    };
}

// Styles with colours of their own, whatever the theme: a phosphor screen,
// a blueprint, an aurora (green, teal, violet).
const phosphor_green = parseColor("#39e46f").?;
const blueprint_blue = parseColor("#6ea8ff").?;
const aurora_colors = [3]Color{ parseColor("#3fe08a").?, parseColor("#2fb7c9").?, parseColor("#8f6bff").? };

/// The aurora's colour `along` the board (0 at the left edge, 1 at the
/// right): green, then teal, then violet.
fn aurora(along: f64) Color {
    if (along < 0.5) return mix(aurora_colors[0], aurora_colors[1], along * 2.0);
    return mix(aurora_colors[1], aurora_colors[2], along * 2.0 - 1.0);
}

pub fn roundedRectangle(cr: *c.cairo_t, x: f64, y: f64, width: f64, height: f64, radius_in: f64) void {
    const radius = @min(@min(radius_in, width / 2.0), height / 2.0);
    c.cairo_new_sub_path(cr);
    c.cairo_arc(cr, x + width - radius, y + radius, radius, -pi / 2.0, 0.0);
    c.cairo_arc(cr, x + width - radius, y + height - radius, radius, 0.0, pi / 2.0);
    c.cairo_arc(cr, x + radius, y + height - radius, radius, pi / 2.0, pi);
    c.cairo_arc(cr, x + radius, y + radius, radius, pi, pi * 1.5);
    c.cairo_close_path(cr);
}

/// `text` as a NUL-terminated string for Cairo, in `buffer` (cut short if
/// it doesn't fit, which no label comes near).
fn cString(buffer: []u8, text: []const u8) [:0]const u8 {
    const len = @min(text.len, buffer.len - 1);
    @memcpy(buffer[0..len], text[0..len]);
    buffer[len] = 0;
    return buffer[0..len :0];
}

/// The extents of `text`, its symbol characters counted as their icons
/// (symbols.zig).
pub fn textExtents(cr: *c.cairo_t, text: []const u8) c.cairo_text_extents_t {
    if (!symbols.any(text)) return plainExtents(cr, text);
    var matrix: c.cairo_matrix_t = undefined;
    c.cairo_get_font_matrix(cr, &matrix);
    const font_size = matrix.yy;
    // Laid end to end: text runs as Cairo measures them, icons as their boxes.
    var extents: c.cairo_text_extents_t = .{ .x_bearing = 0, .y_bearing = 0, .width = 0, .height = 0, .x_advance = 0, .y_advance = 0 };
    var top: f64 = 0.0;
    var bottom: f64 = 0.0;
    var segments = Segments{ .text = text, .size = font_size };
    while (segments.next()) |segment| {
        switch (segment) {
            .text => |run| {
                const run_extents = plainExtents(cr, run);
                top = @min(top, run_extents.y_bearing);
                bottom = @max(bottom, run_extents.y_bearing + run_extents.height);
                extents.x_advance += run_extents.x_advance;
            },
            .symbol => |symbol| {
                top = @min(top, -symbols.height(symbol, font_size));
                extents.x_advance += symbols.advance(symbol, font_size);
            },
            .big_layer => {
                top = @min(top, -symbols.bigLayerHeight(font_size));
                extents.x_advance += symbols.bigLayerAdvance(font_size);
            },
        }
    }
    extents.width = extents.x_advance;
    extents.y_bearing = top;
    extents.height = bottom - top;
    return extents;
}

/// Draws `text` at the current point, its symbol characters as icons.
pub fn showText(cr: *c.cairo_t, text: []const u8) void {
    if (!symbols.any(text)) return plainShow(cr, text);
    var matrix: c.cairo_matrix_t = undefined;
    c.cairo_get_font_matrix(cr, &matrix);
    var segments = Segments{ .text = text, .size = matrix.yy };
    while (segments.next()) |segment| {
        switch (segment) {
            .text => |run| plainShow(cr, run),
            .symbol => |symbol| symbols.draw(cr, symbol, matrix.yy),
            .big_layer => |number| symbols.drawBigLayer(cr, number, matrix.yy),
        }
    }
}

fn plainExtents(cr: *c.cairo_t, text: []const u8) c.cairo_text_extents_t {
    var buffer: [256]u8 = undefined;
    var extents: c.cairo_text_extents_t = undefined;
    c.cairo_text_extents(cr, cString(&buffer, text), &extents);
    return extents;
}

fn plainShow(cr: *c.cairo_t, text: []const u8) void {
    var buffer: [256]u8 = undefined;
    c.cairo_show_text(cr, cString(&buffer, text));
}

/// `text` split into runs of plain text and symbol characters. A label that
/// is only a layer icon and its number ("⧉3") is one segment, the big icon
/// with the number in it, unless the font `size` is too small for the number
/// to read (secondary labels).
const Segments = struct {
    text: []const u8,
    size: f64,
    index: usize = 0,

    const big_layer_size: f64 = 10.0;

    const Segment = union(enum) { text: []const u8, symbol: symbols.Symbol, big_layer: []const u8 };

    fn next(segments: *Segments) ?Segment {
        const rest = segments.text[segments.index..];
        if (rest.len == 0) return null;
        if (symbols.at(rest)) |symbol| {
            const whole_label = segments.index == 0;
            segments.index += symbol.character().len;
            if (symbol == .layer and whole_label and segments.size >= big_layer_size) {
                const number = segments.text[segments.index..];
                for (number) |character| {
                    if (!std.ascii.isDigit(character)) break;
                } else if (number.len > 0) {
                    segments.index = segments.text.len;
                    return .{ .big_layer = number };
                }
            }
            return .{ .symbol = symbol };
        }
        var end: usize = 1;
        while (end < rest.len and symbols.at(rest[end..]) == null) end += 1;
        segments.index += end;
        return .{ .text = rest[0..end] };
    }
};

/// The size for `text` by how many characters it has: short, medium, long.
pub fn fontSize(text: []const u8, sizes: [3]f64) f64 {
    const count = std.unicode.utf8CountCodepoints(text) catch text.len;
    if (count <= 5) return sizes[0];
    if (count <= 10) return sizes[1];
    return sizes[2];
}

/// The font family a style's labels use.
pub fn labelFamily(style: Style) [:0]const u8 {
    return switch (style) {
        .terminal, .blueprint, .retro, .grimoire => "monospace",
        else => "sans-serif",
    };
}

/// Picks the font for `text` in a style: its own, or the family.
pub fn selectFont(cr: *c.cairo_t, style: Style, weight: c.cairo_font_weight_t, text: []const u8) void {
    const own: ?BundledFont = switch (style) {
        .grimoire => .almendra,
        .overdrive => .russo_one,
        .darknessflame => .reggae_one,
        .eclipse => .noto_serif,
        else => null,
    };
    if (own) |font| if (font.select(cr, text)) return;
    c.cairo_select_font_face(cr, labelFamily(style), c.CAIRO_FONT_SLANT_NORMAL, weight);
}

/// The colour of a layer's name, in styles without their own way to show it:
/// as their labels.
pub fn titleColor(style: Style, theme: *const Theme) Color {
    return switch (style) {
        .neon, .neon2 => theme.cyan,
        .terminal => phosphor_green,
        .blueprint => blueprint_blue,
        else => theme.foreground,
    };
}

/// Picks the font for titles (the header, layer names): overdrive has another
/// for these, too wild for keys.
pub fn selectTitleFont(cr: *c.cairo_t, style: Style, weight: c.cairo_font_weight_t, text: []const u8) void {
    if (style == .overdrive and BundledFont.metal_mania.select(cr, text)) return;
    selectFont(cr, style, weight, text);
}

/// Styles' own fonts, compiled in (src/fonts/, SIL Open Font License) and
/// loaded the first time each is needed, so other styles pay nothing for them.
const BundledFont = enum {
    almendra,
    russo_one,
    metal_mania,
    /// Only its Latin letters, digits and signs: whole, it is 2 MB of Japanese.
    reggae_one,
    /// Its black weight, only its Latin.
    noto_serif,

    const Loaded = struct { face: *c.cairo_font_face_t, glyphs: c.FT_Face };
    var loaded: std.EnumArray(BundledFont, ?Loaded) = .initFill(null);
    var tried: std.EnumSet(BundledFont) = .empty;

    fn data(font: BundledFont) []const u8 {
        return switch (font) {
            .almendra => @embedFile("fonts/Almendra-Bold.ttf"),
            .russo_one => @embedFile("fonts/RussoOne-Regular.ttf"),
            .metal_mania => @embedFile("fonts/MetalMania-Regular.ttf"),
            .reggae_one => @embedFile("fonts/ReggaeOne-Regular.ttf"),
            .noto_serif => @embedFile("fonts/NotoSerif-Black.ttf"),
        };
    }

    /// Null if FreeType can't load it; labels are then in the family.
    fn get(font: BundledFont) ?Loaded {
        if (tried.contains(font)) return loaded.get(font);
        tried.insert(font);
        var library: c.FT_Library = undefined;
        if (c.FT_Init_FreeType(&library) != 0) return null;
        var glyphs: c.FT_Face = undefined;
        const bytes = font.data();
        if (c.FT_New_Memory_Face(library, bytes.ptr, @intCast(bytes.len), 0, &glyphs) != 0) return null;
        const face = c.cairo_ft_font_face_create_for_ft_face(glyphs, 0) orelse return null;
        loaded.set(font, .{ .face = face, .glyphs = glyphs });
        return loaded.get(font);
    }

    /// Makes it the current font if it can draw all of `text`.
    fn select(font: BundledFont, cr: *c.cairo_t, text: []const u8) bool {
        const ready = font.get() orelse return false;
        if (!font.covers(text)) return false;
        c.cairo_set_font_face(cr, ready.face);
        return true;
    }

    /// Whether it has every letter of `text`. Symbol characters are drawn as
    /// icons, so they don't count.
    fn covers(font: BundledFont, text: []const u8) bool {
        const ready = font.get() orelse return false;
        var index: usize = 0;
        while (index < text.len) {
            if (symbols.at(text[index..])) |symbol| {
                index += symbol.character().len;
                continue;
            }
            const len = std.unicode.utf8ByteSequenceLength(text[index]) catch return false;
            if (index + len > text.len) return false;
            const codepoint = std.unicode.utf8Decode(text[index..][0..len]) catch return false;
            if (c.FT_Get_Char_Index(ready.glyphs, codepoint) == 0) return false;
            index += len;
        }
        return true;
    }
};

/// `fontSize` for a style: Almendra runs small, its digits most of all, and
/// darknessflame's and eclipse's letters are drawn large.
pub fn labelSize(style: Style, text: []const u8, sizes: [3]f64) f64 {
    const size = fontSize(text, sizes);
    if (style == .darknessflame) {
        const larger: f64 = if (size < 10.0) 1.2 else if (text.len <= 3) 1.75 else 1.3;
        return size * larger;
    }
    if (style == .eclipse) return size * @as(f64, if (size < 10.0) 1.15 else if ((std.unicode.utf8CountCodepoints(text) catch 0) < 2) 1.75 else 1.25);
    if (style != .grimoire) return size;
    for (text) |character| {
        if (!std.ascii.isDigit(character)) return size * 1.15;
    }
    return size * 1.35;
}

/// Sets the font to `size`, shrunk if needed so `text` fits in `room`.
pub fn fitText(cr: *c.cairo_t, text: []const u8, size: f64, room: f64) c.cairo_text_extents_t {
    c.cairo_set_font_size(cr, size);
    const extents = textExtents(cr, text);
    if (extents.width <= room) return extents;
    c.cairo_set_font_size(cr, size * room / extents.width);
    return textExtents(cr, text);
}

/// A rectangle with stepped one-"pixel" corners, like 8-bit sprites.
fn pixelRectangle(cr: *c.cairo_t, width: f64, height: f64, step: f64) void {
    c.cairo_move_to(cr, step, 0.0);
    const points = [_][2]f64{
        .{ width - step, 0.0 },    .{ width - step, step },          .{ width, step },
        .{ width, height - step }, .{ width - step, height - step }, .{ width - step, height },
        .{ step, height },         .{ step, height - step },         .{ 0.0, height - step },
        .{ 0.0, step },            .{ step, step },
    };
    for (points) |point| c.cairo_line_to(cr, point[0], point[1]);
    c.cairo_close_path(cr);
}

/// Upper-cases ASCII letters into `buffer`, cut short if it doesn't fit.
pub fn upper(buffer: []u8, text: []const u8) []const u8 {
    const len = @min(text.len, buffer.len);
    for (text[0..len], buffer[0..len]) |from, *to| to.* = std.ascii.toUpper(from);
    return buffer[0..len];
}

/// An alpha by whether the key is mapped and whether it is faded.
pub fn byState(mapped: bool, faded: bool, unmapped: f64, faded_alpha: f64, normal: f64) f64 {
    if (!mapped) return unmapped;
    if (faded) return faded_alpha;
    return normal;
}

/// A key as one of the liquid style's drops, empty.
pub fn liquidDrop(shape: KeyShape, key: *const Key, theme: *const Theme) liquid.Drop {
    const accent = if (key.glow != null and !key.inherited) theme.accentForGlow(key.glow) else null;
    return .{ .shape = shape, .accent = accent, .ink = accent orelse theme.cyan };
}

/// Only a pressed key's labels, for liquid's drops, which are drawn together.
pub fn drawPressedLabels(cr: *c.cairo_t, shape: KeyShape, key: *const Key, theme: *const Theme, style: Style) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_translate(cr, shape.x + shape.width / 2.0, shape.y + shape.height / 2.0);
    c.cairo_rotate(cr, shape.angle);
    c.cairo_translate(cr, -shape.width / 2.0, -shape.height / 2.0);
    const mapped = key.label.len > 0 or key.codes.len > 0;
    drawLabels(cr, shape, key, true, mapped, false, key.glow != null, theme.accentForGlow(key.glow), theme, style);
}

pub fn drawKeyFace(cr: *c.cairo_t, shape: KeyShape, key: *const Key, pressed: bool, theme: *const Theme, style: Style) void {
    const mapped = key.label.len > 0 or key.codes.len > 0;
    // Inherited keys recede so the keys this layer defines stand out.
    const faded = key.inherited and !pressed;
    const glow = if (faded) null else key.glow;
    if (style == .liquid) {
        var drop = liquidDrop(shape, key, theme);
        drop.filled = if (pressed) 1.0 else 0.0;
        if (!pressed) drop.strength = byState(mapped, faded, 0.35, 0.5, 1.0);
        c.cairo_new_path(cr);
        liquid.draw(cr, &.{drop}, true, 1.0);
    }
    // Flames rise on the board, whichever way the key is turned.
    if (style == .darknessflame and mapped and !faded and !pressed) darknessflame.drawWisps(cr, shape, theme);
    c.cairo_save(cr);
    c.cairo_translate(cr, shape.x + shape.width / 2.0, shape.y + shape.height / 2.0);
    c.cairo_rotate(cr, shape.angle);
    c.cairo_translate(cr, -shape.width / 2.0, -shape.height / 2.0);
    const corner: f64 = if (style == .flat) 11.0 else 9.0;
    roundedRectangle(cr, 0.0, 0.0, shape.width, shape.height, corner);
    const accent = theme.accentForGlow(glow);
    switch (style) {
        .classic => {
            if (pressed) {
                setColor(cr, theme.cyan, 0.96);
            } else if (!mapped) {
                setColor(cr, theme.dim, 0.34);
            } else if (faded) {
                setColor(cr, theme.black, 0.35);
            } else if (glow != null) {
                setColor(cr, accent, 0.16);
            } else {
                setColor(cr, theme.black, 0.76);
            }
            c.cairo_fill_preserve(cr);
            if (pressed) {
                setColor(cr, theme.foreground, 1.0);
                c.cairo_set_line_width(cr, 2.4);
            } else if (glow != null) {
                setColor(cr, accent, 0.88);
                c.cairo_set_line_width(cr, 1.4);
            } else {
                setColor(cr, theme.dim, if (faded) 0.3 else 0.62);
                c.cairo_set_line_width(cr, 1.2);
            }
            c.cairo_stroke(cr);
        },
        .outline => {
            if (pressed) {
                setColor(cr, theme.cyan, 0.96);
                c.cairo_fill(cr);
            } else {
                const alpha = byState(mapped, faded, 0.18, 0.25, 0.75);
                setColor(cr, if (glow != null) accent else theme.foreground, alpha);
                c.cairo_set_line_width(cr, 1.1);
                c.cairo_stroke(cr);
            }
        },
        .flat => {
            if (pressed) {
                setColor(cr, theme.cyan, 0.96);
            } else if (!mapped) {
                setColor(cr, theme.foreground, 0.04);
            } else if (faded) {
                setColor(cr, theme.foreground, 0.06);
            } else if (glow != null) {
                setColor(cr, accent, 0.30);
            } else {
                setColor(cr, theme.foreground, 0.14);
            }
            c.cairo_fill(cr);
        },
        .labels => {
            if (pressed) {
                setColor(cr, theme.cyan, 0.9);
                c.cairo_fill(cr);
            } else {
                c.cairo_new_path(cr);
            }
        },
        .neon => {
            const color = if (glow != null) accent else theme.cyan;
            if (pressed) {
                setColor(cr, color, 0.95);
            } else {
                setColor(cr, theme.black, 0.55);
            }
            c.cairo_fill_preserve(cr);
            glowStrokes(cr, color, neon_strokes, byState(mapped, faded, 0.15, 0.3, 1.0));
        },
        .terminal => {
            c.cairo_new_path(cr);
            c.cairo_rectangle(cr, 0.0, 0.0, shape.width, shape.height);
            if (pressed) {
                setColor(cr, phosphor_green, 0.95);
                c.cairo_fill(cr);
            } else {
                setColor(cr, theme.black, 0.6);
                c.cairo_fill_preserve(cr);
                setColor(cr, phosphor_green, if (mapped and !faded) 0.55 else 0.18);
                c.cairo_set_line_width(cr, 1.0);
                c.cairo_stroke(cr);
            }
        },
        .blueprint => {
            if (pressed) {
                setColor(cr, blueprint_blue, 0.9);
                c.cairo_fill(cr);
            } else {
                setColor(cr, blueprint_blue, 0.07);
                c.cairo_fill_preserve(cr);
                const dashes = [_]f64{ 4.0, 3.0 };
                c.cairo_set_dash(cr, &dashes, dashes.len, 0.0);
                setColor(cr, blueprint_blue, if (mapped and !faded) 0.85 else 0.3);
                c.cairo_set_line_width(cr, 1.0);
                c.cairo_stroke(cr);
                c.cairo_set_dash(cr, null, 0, 0.0);
            }
        },
        .keycap => {
            // A darker base below the cap; pressing sinks the cap onto it.
            c.cairo_new_path(cr);
            const depth: f64 = 5.0;
            const face = if (glow != null) accent else theme.foreground;
            const face_alpha = byState(mapped, faded, 0.06, 0.1, 0.22);
            roundedRectangle(cr, 0.0, 0.0, shape.width, shape.height, 8.0);
            setColor(cr, theme.black, 0.85);
            c.cairo_fill(cr);
            const lift: f64 = if (pressed) 0.0 else depth;
            roundedRectangle(cr, 2.0, depth - lift + 1.0, shape.width - 4.0, shape.height - depth - 2.0, 7.0);
            if (pressed) {
                setColor(cr, theme.cyan, 0.95);
            } else {
                setColor(cr, face, face_alpha);
            }
            c.cairo_fill(cr);
            // Labels sit on the cap and move with it.
            c.cairo_translate(cr, 0.0, -lift / 2.0 + depth / 2.0 - 1.0);
        },
        .arcade => drawArcadeButton(cr, shape, pressed, mapped, faded, glow != null, accent, theme),
        .retro => {
            c.cairo_new_path(cr);
            c.cairo_set_antialias(cr, c.CAIRO_ANTIALIAS_NONE);
            pixelRectangle(cr, shape.width, shape.height, 4.0);
            const color = if (glow != null) accent else theme.foreground;
            if (pressed) {
                setColor(cr, color, 0.95);
                c.cairo_fill_preserve(cr);
            } else {
                setColor(cr, theme.black, 0.7);
                c.cairo_fill_preserve(cr);
                setColor(cr, color, byState(mapped, faded, 0.2, 0.3, 0.9));
                c.cairo_set_line_width(cr, 2.0);
                c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_MITER);
                c.cairo_stroke_preserve(cr);
            }
            // CRT scanlines, kept inside the key so the background stays clear.
            c.cairo_save(cr);
            c.cairo_clip(cr);
            setColor(cr, theme.black, 0.28);
            var y: f64 = 1.0;
            while (y < shape.height) : (y += 3.0) c.cairo_rectangle(cr, 0.0, y, shape.width, 1.0);
            c.cairo_fill(cr);
            c.cairo_restore(cr);
        },
        .dots => {
            c.cairo_new_path(cr);
            const radius = @min(shape.width, shape.height) / 2.0;
            c.cairo_arc(cr, shape.width / 2.0, shape.height / 2.0, radius, 0.0, 2.0 * pi);
            if (pressed) {
                setColor(cr, theme.cyan, 0.95);
            } else {
                setColor(cr, if (glow != null) accent else theme.foreground, byState(mapped, faded, 0.05, 0.08, 0.2));
            }
            c.cairo_fill(cr);
        },
        .aurora => {
            // Each key a slice of one aurora across the board: its gradient
            // starts where it stands and runs a little further along. The
            // key's Oryx colour goes on its rim, so the aurora stays whole.
            c.cairo_new_path(cr);
            const along = std.math.clamp((shape.x + shape.width / 2.0) / canvas_width, 0.0, 1.0);
            const start = aurora(along);
            const end = aurora(@min(along + 0.3, 1.0));
            const first: f64, const last: f64 = if (pressed)
                .{ 0.95, 0.85 }
            else if (!mapped)
                .{ 0.08, 0.04 }
            else if (faded)
                .{ 0.22, 0.14 }
            else
                .{ 0.65, 0.45 };
            const fill = c.cairo_pattern_create_linear(0.0, 0.0, shape.width, shape.height);
            defer c.cairo_pattern_destroy(fill);
            c.cairo_pattern_add_color_stop_rgba(fill, 0.0, start.r, start.g, start.b, first);
            c.cairo_pattern_add_color_stop_rgba(fill, 1.0, end.r, end.g, end.b, last);
            roundedRectangle(cr, 0.5, 0.5, shape.width - 1.0, shape.height - 1.0, 9.0);
            c.cairo_set_source(cr, fill);
            c.cairo_fill_preserve(cr);
            if (pressed) {
                setColor(cr, theme.foreground, 0.9);
                c.cairo_set_line_width(cr, 1.6);
            } else if (glow != null) {
                setColor(cr, accent, 0.6);
                c.cairo_set_line_width(cr, 1.2);
            } else {
                setColor(cr, theme.foreground, if (mapped and !faded) 0.15 else 0.06);
                c.cairo_set_line_width(cr, 1.0);
            }
            c.cairo_stroke(cr);
        },
        // Drawn above, before turning to the key: its light is the board's.
        .liquid => c.cairo_new_path(cr),
        .overdrive => overdrive.drawKey(cr, shape, pressed, mapped, faded, glow != null, accent, theme),
        .darknessflame => darknessflame.drawKey(cr, shape, pressed, mapped, faded, glow != null, accent, theme),
        .eclipse => eclipse.drawKey(cr, shape, .{
            .pressed = pressed,
            .mapped = mapped,
            .faded = faded,
            .accent = if (glow != null) accent else null,
            .rivets = if ((std.unicode.utf8CountCodepoints(key.label) catch 0) < 2) .none else if (key.sub_label.len > 0) .top else .all,
        }, theme),
        .grimoire => grimoire.drawKey(cr, shape, pressed, mapped, faded, glow != null, accent, theme),
        .soft => drawSoft(cr, shape, pressed, mapped, faded, theme),
        .glass => {
            c.cairo_new_path(cr);
            const strength = byState(mapped, faded, 0.35, 0.5, 1.0);
            const width = shape.width;
            const height = shape.height;
            const radius: f64 = 10.0;
            // A soft shadow under the glass.
            roundedRectangle(cr, 1.5, 3.0, width - 3.0, height - 3.0, radius);
            setColor(cr, theme.black, 0.25 * strength);
            c.cairo_fill(cr);
            // The body: tinted, lighter at the top; then its rim.
            const tint = if (pressed) theme.cyan else if (glow != null) accent else theme.foreground;
            const top: f64, const bottom: f64 = if (pressed) .{ 0.9, 0.62 } else .{ 0.2 * strength, 0.05 * strength };
            const body = c.cairo_pattern_create_linear(0.0, 0.0, 0.0, height);
            defer c.cairo_pattern_destroy(body);
            c.cairo_pattern_add_color_stop_rgba(body, 0.0, tint.r, tint.g, tint.b, top);
            c.cairo_pattern_add_color_stop_rgba(body, 1.0, tint.r, tint.g, tint.b, bottom);
            roundedRectangle(cr, 0.5, 0.5, width - 1.0, height - 1.0, radius);
            c.cairo_set_source(cr, body);
            c.cairo_fill_preserve(cr);
            if (pressed) {
                setColor(cr, theme.cyan, 0.95);
            } else {
                setColor(cr, theme.foreground, 0.3 * strength);
            }
            c.cairo_set_line_width(cr, 1.0);
            c.cairo_stroke(cr);
            // A sheen across the top half.
            const sheen_height = height * 0.42;
            const sheen = c.cairo_pattern_create_linear(0.0, 2.5, 0.0, 2.5 + sheen_height);
            defer c.cairo_pattern_destroy(sheen);
            c.cairo_pattern_add_color_stop_rgba(sheen, 0.0, 1.0, 1.0, 1.0, 0.22 * strength);
            c.cairo_pattern_add_color_stop_rgba(sheen, 1.0, 1.0, 1.0, 1.0, 0.0);
            roundedRectangle(cr, 3.0, 2.5, width - 6.0, sheen_height, radius * 0.7);
            c.cairo_set_source(cr, sheen);
            c.cairo_fill(cr);
        },
        .chiclet => {
            // Pressing presses the cap flat, so its shadow shrinks.
            c.cairo_new_path(cr);
            const width = shape.width;
            const height = shape.height;
            const radius: f64 = 6.0;
            const lift: f64 = if (pressed) 0.6 else 1.8;
            const shade: f64 = if (faded) 0.5 else 1.0;
            for ([_][2]f64{ .{ lift + 1.2, 0.18 }, .{ lift, 0.35 } }) |shadow| {
                roundedRectangle(cr, 1.0, 1.0 + shadow[0], width - 2.0, height - 2.0, radius);
                setColor(cr, theme.black, shadow[1] * shade);
                c.cairo_fill(cr);
            }
            roundedRectangle(cr, 1.0, 1.0, width - 2.0, height - 2.0, radius);
            if (pressed) {
                setColor(cr, theme.cyan, 0.95);
            } else if (!mapped) {
                setColor(cr, theme.foreground, 0.05);
            } else if (faded) {
                setColor(cr, theme.foreground, 0.07);
            } else if (glow != null) {
                setColor(cr, accent, 0.3);
            } else {
                setColor(cr, theme.foreground, 0.14);
            }
            c.cairo_fill(cr);
            if (mapped and !pressed) {
                // A faint highlight along the top edge.
                c.cairo_move_to(cr, radius, 1.6);
                c.cairo_line_to(cr, width - radius, 1.6);
                setColor(cr, theme.foreground, 0.14 * shade);
                c.cairo_set_line_width(cr, 1.0);
                c.cairo_stroke(cr);
            }
        },
        .neon2 => {
            // Neon's glow, at under half strength until the key is pressed.
            const color = if (glow != null) accent else theme.cyan;
            if (pressed) {
                setColor(cr, color, 0.95);
            } else {
                setColor(cr, theme.black, 0.3);
            }
            c.cairo_fill_preserve(cr);
            glowStrokes(cr, color, neon_strokes, if (pressed) 1.0 else byState(mapped, faded, 0.08, 0.15, 0.45));
        },
    }
    if (style == .darknessflame) {
        c.cairo_translate(cr, shape.width / 2.0, shape.height / 2.0);
        c.cairo_rotate(cr, darknessflame.lean(shape));
        c.cairo_translate(cr, -shape.width / 2.0, -shape.height / 2.0);
    }
    if (style == .eclipse) eclipse.leanLabel(cr, shape);
    drawLabels(cr, shape, key, pressed, mapped, faded, glow != null, accent, theme, style);
    if (style == .darknessflame and mapped and !faded) darknessflame.drawWear(cr, shape, pressed, theme);
    c.cairo_restore(cr);
}

/// Neon's strokes, widest first: (width, alpha).
const neon_strokes: []const [2]f64 = &.{ .{ 7.0, 0.07 }, .{ 4.0, 0.14 }, .{ 1.4, 0.9 } };

/// Strokes the current path in `color`, wide faint strokes under a thin
/// bright one so they read as a glow, each stroke's alpha times `strength`;
/// then clears the path.
fn glowStrokes(cr: *c.cairo_t, color: Color, strokes: []const [2]f64, strength: f64) void {
    for (strokes) |stroke| {
        setColor(cr, color, stroke[1] * strength);
        c.cairo_set_line_width(cr, stroke[0]);
        c.cairo_stroke_preserve(cr);
    }
    c.cairo_new_path(cr);
}

/// Vewlix-style Sanwa buttons: a raised rim around a flat, slightly dished
/// plunger, plain white unless Oryx gives the key a colour.
fn drawArcadeButton(cr: *c.cairo_t, shape: KeyShape, pressed: bool, mapped: bool, faded: bool, has_glow: bool, accent: Color, theme: *const Theme) void {
    c.cairo_new_path(cr);
    const cx = shape.width / 2.0;
    const cy = shape.height / 2.0;
    const radius = @min(shape.width, shape.height) / 2.0 - 1.0;
    if (!mapped) {
        // An empty button hole.
        c.cairo_arc(cr, cx, cy, radius * 0.8, 0.0, 2.0 * pi);
        setColor(cr, theme.black, 0.6);
        c.cairo_fill_preserve(cr);
        setColor(cr, theme.dim, 0.35);
        c.cairo_set_line_width(cr, 1.0);
        c.cairo_stroke(cr);
        return;
    }
    const color = if (pressed) theme.cyan else if (has_glow) accent else theme.foreground;
    c.cairo_save(cr);
    if (faded) {
        // Faded buttons fade as a whole, through a group kept button-sized by
        // the clip. Others draw directly: a group clipped on a rotated thumb
        // key is several times slower.
        c.cairo_rectangle(cr, cx - radius, cy - radius, radius * 2.0, radius * 2.0);
        c.cairo_clip(cr);
        c.cairo_push_group(cr);
    }
    // Rim: the button colour in shadow, lit along its top edge.
    c.cairo_arc(cr, cx, cy, radius, 0.0, 2.0 * pi);
    setColor(cr, color, 1.0);
    c.cairo_fill_preserve(cr);
    setColor(cr, theme.black, 0.45);
    c.cairo_fill(cr);
    c.cairo_arc(cr, cx, cy, radius - 0.75, pi * 1.1, pi * 1.9);
    c.cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.3);
    c.cairo_set_line_width(cr, 1.5);
    c.cairo_stroke(cr);
    // Plunger: the dish is shaded at the top and catches light at the
    // bottom; pressing pushes it down into the rim.
    const plunger = radius * 0.78;
    const drop: f64 = if (pressed) 1.0 else 0.0;
    c.cairo_arc(cr, cx, cy + drop, plunger, 0.0, 2.0 * pi);
    setColor(cr, color, 1.0);
    c.cairo_fill_preserve(cr);
    const dish = c.cairo_pattern_create_linear(0.0, cy - plunger, 0.0, cy + plunger);
    defer c.cairo_pattern_destroy(dish);
    c.cairo_pattern_add_color_stop_rgba(dish, 0.0, 0.0, 0.0, 0.0, if (pressed) 0.35 else 0.2);
    c.cairo_pattern_add_color_stop_rgba(dish, 0.5, 0.0, 0.0, 0.0, 0.0);
    c.cairo_pattern_add_color_stop_rgba(dish, 1.0, 1.0, 1.0, 1.0, 0.15);
    c.cairo_set_source(cr, dish);
    c.cairo_fill_preserve(cr);
    setColor(cr, theme.black, 0.5);
    c.cairo_set_line_width(cr, 1.0);
    c.cairo_stroke(cr);
    if (faded) {
        c.cairo_pop_group_to_source(cr);
        c.cairo_paint_with_alpha(cr, 0.25);
    }
    c.cairo_restore(cr);
    c.cairo_translate(cr, 0.0, drop);
}

/// Neumorphism: raised from the surface, or sunk into it when pressed.
fn drawSoft(cr: *c.cairo_t, shape: KeyShape, pressed: bool, mapped: bool, faded: bool, theme: *const Theme) void {
    c.cairo_new_path(cr);
    const Face = struct {
        width: f64,
        height: f64,
        fn at(face: @This(), context: *c.cairo_t, offset: f64) void {
            roundedRectangle(context, 1.0 + offset, 1.0 + offset, face.width - 2.0, face.height - 2.0, 10.0);
        }
    };
    const face: Face = .{ .width = shape.width, .height = shape.height };
    const surface = mix(theme.background, theme.foreground, 0.06);
    if (pressed) {
        // Sunk into the surface: a darker face, faintly lit cyan so the press
        // reads at a glance, with inner shadows dark along the top left and
        // light along the bottom right.
        face.at(cr, 0.0);
        const sunk = mix(theme.background, theme.black, 0.35);
        setColor(cr, mix(sunk, theme.cyan, 0.12), 0.95);
        c.cairo_fill_preserve(cr);
        c.cairo_save(cr);
        c.cairo_clip(cr);
        for ([_]struct { f64, Color, f64 }{ .{ 2.0, theme.black, 0.55 }, .{ -2.0, theme.foreground, 0.08 } }) |inner| {
            face.at(cr, inner[0]);
            setColor(cr, inner[1], inner[2]);
            c.cairo_set_line_width(cr, 5.0);
            c.cairo_stroke(cr);
        }
        c.cairo_restore(cr);
        face.at(cr, 0.0);
        setColor(cr, theme.cyan, 0.55);
        c.cairo_set_line_width(cr, 1.2);
        c.cairo_stroke(cr);
    } else {
        // Raised: soft dark shadows towards the bottom right and a faint
        // light edge towards the top left, stacked to look blurred, then the
        // face in the surface's own colour.
        const strength = byState(mapped, faded, 0.3, 0.55, 1.0);
        for ([_][2]f64{ .{ 4.5, 0.07 }, .{ 3.0, 0.14 }, .{ 1.5, 0.22 } }) |shadow| {
            face.at(cr, shadow[0]);
            setColor(cr, theme.black, shadow[1] * strength);
            c.cairo_fill(cr);
        }
        for ([_][2]f64{ .{ -3.0, 0.05 }, .{ -1.5, 0.09 } }) |light| {
            face.at(cr, light[0]);
            setColor(cr, theme.foreground, light[1] * strength);
            c.cairo_fill(cr);
        }
        face.at(cr, 0.0);
        setColor(cr, surface, 0.92);
        c.cairo_fill(cr);
    }
}

/// `text` spread `width` around the current point, which it keeps, for an
/// outline.
pub fn outlineText(cr: *c.cairo_t, text: []const u8, color: Color, width: f64, alpha: f64) void {
    var x: f64 = 0.0;
    var y: f64 = 0.0;
    c.cairo_get_current_point(cr, &x, &y);
    setColor(cr, color, alpha);
    for ([_][2]f64{ .{ -1.0, 0.0 }, .{ 1.0, 0.0 }, .{ 0.0, -1.0 }, .{ 0.0, 1.0 }, .{ -0.7, -0.7 }, .{ 0.7, -0.7 }, .{ -0.7, 0.7 }, .{ 0.8, 0.8 } }) |offset| {
        c.cairo_move_to(cr, x + offset[0] * width, y + offset[1] * width);
        showText(cr, text);
    }
    c.cairo_move_to(cr, x, y);
}

/// How many screen pixels `length` canvas units come to.
pub fn screenPixels(cr: *c.cairo_t, length: f64) f64 {
    var matrix: c.cairo_matrix_t = undefined;
    c.cairo_get_matrix(cr, &matrix);
    var scale_x: f64 = 1.0;
    var scale_y: f64 = 1.0;
    c.cairo_surface_get_device_scale(c.cairo_get_group_target(cr), &scale_x, &scale_y);
    return length * std.math.hypot(matrix.xx, matrix.yx) * scale_x;
}

/// Sets the line width, but never under a screen pixel: without smoothing, a
/// thinner line has gaps.
pub fn thinLine(cr: *c.cairo_t, width: f64) void {
    c.cairo_set_line_width(cr, @max(width, 1.05 / screenPixels(cr, 1.0)));
}

/// Draws text from here on without smoothing, which makes it look like a
/// bitmap font.
pub fn pixelText(cr: *c.cairo_t) void {
    const options = c.cairo_font_options_create();
    defer c.cairo_font_options_destroy(options);
    c.cairo_font_options_set_antialias(options, c.CAIRO_ANTIALIAS_NONE);
    c.cairo_set_font_options(cr, options);
}

pub fn drawLabels(cr: *c.cairo_t, shape: KeyShape, key: *const Key, pressed: bool, mapped: bool, faded: bool, has_glow: bool, accent: Color, theme: *const Theme, style: Style) void {
    const text_alpha: f64 = if (faded) 0.38 else 0.94;
    var label_buffer: [256]u8 = undefined;
    var sub_buffer: [256]u8 = undefined;
    var label = key.label;
    var sub_label = key.sub_label;
    if (style == .retro or style == .grimoire) {
        // Grimoire's letters are too fine to draw without smoothing when small.
        if (style == .retro or screenPixels(cr, 13.0) >= 16.0) pixelText(cr);
        if (style == .retro) {
            label = upper(&label_buffer, label);
            sub_label = upper(&sub_buffer, sub_label);
        }
    }
    const has_sub = sub_label.len > 0;
    const text_color = switch (style) {
        .neon, .neon2 => if (has_glow) accent else theme.cyan,
        .soft => if (has_glow) accent else theme.foreground,
        .terminal => phosphor_green,
        .blueprint => blueprint_blue,
        // Legends are printed dark on the button.
        .arcade => if (mapped and !faded) theme.background else theme.foreground,
        else => theme.foreground,
    };
    selectFont(cr, style, c.CAIRO_FONT_WEIGHT_BOLD, label);
    // Round buttons leave less room than the key's box.
    const room = switch (style) {
        .arcade, .dots => @min(shape.width, shape.height) * 0.72,
        // Clear of the flames' roots.
        .darknessflame => shape.width - 11.0,
        .eclipse => shape.width - 11.0,
        else => shape.width - 6.0,
    };
    // Pressed labels go dark on the filled key; a sunk soft key is dark, so
    // its label lights.
    const pressed_text = switch (style) {
        .overdrive => theme.foreground,
        // White-hot, a glow around it.
        .darknessflame => mix(theme.foreground, .{ .r = 1.0, .g = 1.0, .b = 1.0 }, 0.7),
        .soft => theme.cyan,
        else => theme.background,
    };
    const extents = fitText(cr, label, labelSize(style, label, .{ 12.0, 9.0, 7.0 }), room);
    const baseline = if (has_sub)
        shape.height / 2.0 + extents.height / 2.0 - 5.0
    else
        (shape.height + extents.height) / 2.0;
    c.cairo_move_to(cr, (shape.width - extents.width) / 2.0 - extents.x_bearing, baseline);
    // Clear glass may have anything behind it.
    if (style == .liquid and !pressed) outlineText(cr, label, theme.black, 0.8, text_alpha * 0.13);
    // Cut out of the strokes behind it.
    if (style == .eclipse) outlineText(cr, label, if (pressed) theme.cyan else theme.black, 1.7, if (pressed) 1.0 else text_alpha);
    if (style == .darknessflame and pressed) {
        for ([_][2]f64{ .{ 3.6, 0.045 }, .{ 2.2, 0.08 }, .{ 1.0, 0.16 } }) |glow| outlineText(cr, label, theme.cyan, glow[0], glow[1]);
    }
    if (pressed) {
        setColor(cr, pressed_text, 1.0);
    } else {
        setColor(cr, text_color, text_alpha);
    }
    showText(cr, label);
    if (has_sub) {
        selectFont(cr, style, c.CAIRO_FONT_WEIGHT_NORMAL, sub_label);
        const size = labelSize(style, sub_label, .{ 8.0, 7.0, 6.0 });
        const sub_extents = fitText(cr, sub_label, size, room);
        c.cairo_move_to(cr, (shape.width - sub_extents.width) / 2.0 - sub_extents.x_bearing, shape.height - 6.0);
        if (pressed) {
            setColor(cr, pressed_text, 0.8);
        } else {
            const gilded = style == .grimoire;
            setColor(cr, if (gilded) theme.yellow else text_color, text_alpha * @as(f64, if (gilded) 0.9 else 0.6));
        }
        showText(cr, sub_label);
    }
}

test "a layer icon alone is big with its number; beside text or small, before it" {
    var alone = Segments{ .text = "⧉12", .size = 12.0 };
    try std.testing.expectEqualStrings("12", alone.next().?.big_layer);
    try std.testing.expectEqual(null, alone.next());
    var small = Segments{ .text = "⧉12", .size = 8.0 };
    try std.testing.expectEqual(symbols.Symbol.layer, small.next().?.symbol);
    try std.testing.expectEqualStrings("12", small.next().?.text);
    var beside = Segments{ .text = "TG ⧉12", .size = 12.0 };
    try std.testing.expectEqualStrings("TG ", beside.next().?.text);
    try std.testing.expectEqual(symbols.Symbol.layer, beside.next().?.symbol);
    try std.testing.expectEqualStrings("12", beside.next().?.text);
    try std.testing.expectEqual(null, beside.next());
}

test "the bundled fonts load, and say which text they can't draw" {
    for (std.enums.values(BundledFont)) |font| {
        try std.testing.expect(font.get() != null);
        try std.testing.expect(font.covers("LShift 1"));
    }
    const font: BundledFont = .almendra;
    try std.testing.expect(font.covers("Shift é ß 1"));
    try std.testing.expect(font.covers("TG ⧉12"));
    try std.testing.expect(!font.covers("Ж"));
}

test "the aurora drifts from green through teal to violet" {
    try std.testing.expectEqual(aurora_colors[0], aurora(0.0));
    try std.testing.expectEqual(aurora_colors[1], aurora(0.5));
    try std.testing.expectEqual(aurora_colors[2], aurora(1.0));
    try std.testing.expectEqual(mix(aurora_colors[0], aurora_colors[1], 0.5), aurora(0.25));
}
