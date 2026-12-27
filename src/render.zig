//! One frame of the overlay: the board (cached per layer), the keys lit on
//! it, the header, key history, layer dot and the arcade lever and fighter,
//! optionally through a CRT filter. `make parity` checks the result pixel by
//! pixel against reference renders, so drawing order matters here.

const std = @import("std");
const c = @import("c");
const board_mod = @import("board.zig");
const Board = board_mod.Board;
const history_mod = @import("history.zig");
const KeyHistory = history_mod.KeyHistory;
const layout_mod = @import("layout.zig");
const Layout = layout_mod.Layout;
const Key = layout_mod.Key;
const Held = layout_mod.Held;
const KeySet = layout_mod.KeySet;
const theme_mod = @import("theme.zig");
const Theme = theme_mod.Theme;
const Color = theme_mod.Color;
const time = @import("time.zig");
const Instant = time.Instant;
const Duration = time.Duration;
const Fighter = @import("fighter.zig").Fighter;
const filter_mod = @import("filter.zig");
const Filter = filter_mod.Filter;
const keyface = @import("keyface.zig");
const nocturne = @import("nocturne.zig");
const liquid = @import("liquid.zig");
const Style = keyface.Style;
const KeyShape = keyface.KeyShape;
const setColor = keyface.setColor;
const roundedRectangle = keyface.roundedRectangle;

pub const canvas_width = keyface.canvas_width;
pub const canvas_height = keyface.canvas_height;
const pi = std.math.pi;

/// (x, y, width, height) in canvas units.
pub const Rect = struct { x: f64, y: f64, width: f64, height: f64 };

/// The canvas margin beside the keys.
const side: f64 = 24.0;

/// libm's sine and cosine rather than Zig's own: the reference renders were
/// made with libm's, so tilted keys match them bit for bit.
fn sinCos(angle: f64) [2]f64 {
    return .{ c.sin(angle), c.cos(angle) };
}

fn buildShapes(board: Board, keys: []KeyShape) void {
    const top: f64 = 50.0; // below the header
    const gap: f64 = 0.1; // between keys, in units

    // Re-express each key by its centre, tilting each thumb cluster as one
    // piece about its pivot.
    const clusters = board.thumbClusters();
    for (board.unitKeys(), keys, 0..) |key, *placed, index| {
        const center = [2]f64{ key.x + key.width / 2.0, key.y + key.height / 2.0 };
        var pivot = center;
        var angle: f64 = 0.0;
        for (clusters) |cluster| {
            if (cluster.contains(index)) {
                pivot = cluster.pivot;
                angle = cluster.angle;
                break;
            }
        }
        const dx = center[0] - pivot[0];
        const dy = center[1] - pivot[1];
        const sin, const cos = sinCos(angle);
        placed.* = .{
            .index = index,
            .x = pivot[0] + dx * cos - dy * sin,
            .y = pivot[1] + dx * sin + dy * cos,
            .width = key.width,
            .height = key.height,
            .angle = angle,
        };
    }

    // Bounding box of every rotated corner, then scale to fit the canvas.
    var min_x = std.math.floatMax(f64);
    var min_y = std.math.floatMax(f64);
    var max_x = -std.math.floatMax(f64);
    var max_y = -std.math.floatMax(f64);
    for (keys) |key| {
        const sin, const cos = sinCos(key.angle);
        for ([_][2]f64{ .{ -1.0, -1.0 }, .{ 1.0, -1.0 }, .{ 1.0, 1.0 }, .{ -1.0, 1.0 } }) |corner| {
            const ox = corner[0] * key.width / 2.0;
            const oy = corner[1] * key.height / 2.0;
            const x = key.x + ox * cos - oy * sin;
            const y = key.y + ox * sin + oy * cos;
            min_x = @min(min_x, x);
            max_x = @max(max_x, x);
            min_y = @min(min_y, y);
            max_y = @max(max_y, y);
        }
    }
    const unit = @min((canvas_width - 2.0 * side) / (max_x - min_x), (canvas_height - top - side / 2.0) / (max_y - min_y));
    const left = (canvas_width - (max_x - min_x) * unit) / 2.0;
    for (keys) |*key| {
        const width = (key.width - gap) * unit;
        const height = (key.height - gap) * unit;
        key.x = left + (key.x - min_x) * unit - width / 2.0;
        key.y = top + (key.y - min_y) * unit - height / 2.0;
        key.width = width;
        key.height = height;
    }
}

var shape_store: [Board.all.len][76]KeyShape = undefined;
var shapes_built: [Board.all.len]bool = @splat(false);

/// The board's keys on the canvas, in Oryx order, built once per board.
fn shapes(board: Board) []const KeyShape {
    const slot = @backingInt(board);
    const keys = shape_store[slot][0..board.keyCount()];
    if (!shapes_built[slot]) {
        buildShapes(board, keys);
        shapes_built[slot] = true;
    }
    return keys;
}

/// When keys and key codes were let go of, for the short afterglow.
pub const Released = struct {
    keys: [128]?Instant = @splat(null),
    codes: [c.KEY_CNT]?Instant = @splat(null),
};

pub const Highlights = struct {
    output_codes: *const Held,
    /// Ripples spreading from pressed keys, for neon2 and `ghost = "ripple"`; empty slots are null.
    ripples: []const ?Ripple = &.{},
    /// Keys the keyboard reports held, when it reports them.
    physical_keys: ?*const KeySet,
    released: *const Released,
    linger: Duration,
    now: Instant,

    /// 1.0 while held, then fading to 0.0 over `linger` after release.
    fn intensity(highlights: *const Highlights, index: usize, codes: []const u16) f64 {
        const held = if (highlights.physical_keys) |keys|
            keys.isSet(index)
        else for (codes) |code| {
            if (highlights.output_codes.isDown(code)) break true;
        } else false;
        if (held) return 1.0;
        var released: ?Instant = null;
        if (highlights.physical_keys != null) {
            released = highlights.released.keys[index];
        } else for (codes) |code| {
            if (highlights.released.codes[code]) |at| {
                if (released == null or at.ns > released.?.ns) released = at;
            }
        }
        const at = released orelse return 0.0;
        const elapsed = highlights.now.since(at).secs();
        return @max(1.0 - elapsed / @max(highlights.linger.secs(), std.math.floatEps(f64)), 0.0);
    }
};

/// A ripple from a key pressed at `at`: a ring of light that
/// spreads out from the key and fades, lighting the keys it passes.
pub const Ripple = struct { key: usize, at: Instant };

/// How long a ripple lasts.
pub const ripple_life = Duration.ms(600);
/// How fast its ring spreads, and how wide it is, in key heights.
const ripple_speed: f64 = 8.0;
const ripple_width: f64 = 0.9;
/// How brightly the ring lights a key at most; the pressed key itself
/// shows at full.
const ripple_peak: f64 = 0.75;

/// Whether any ripple is still spreading at `now`: frames are needed.
pub fn rippling(ripples: []const ?Ripple, now: Instant) bool {
    for (ripples) |slot| {
        const ripple = slot orelse continue;
        if (now.since(ripple.at).ns < ripple_life.ns) return true;
    }
    return false;
}

/// How brightly the ripples light `shape` at `now`: the brightest ring
/// passing over it, fading as each ripple ages.
fn rippleIntensity(all: []const KeyShape, shape: KeyShape, ripples: []const ?Ripple, now: Instant) f64 {
    const unit = all[0].height;
    const center = [2]f64{ shape.x + shape.width / 2.0, shape.y + shape.height / 2.0 };
    var brightest: f64 = 0.0;
    for (ripples) |slot| {
        const ripple = slot orelse continue;
        if (ripple.key >= all.len or ripple.key == shape.index) continue;
        const age = now.since(ripple.at).secs();
        if (age >= ripple_life.secs()) continue;
        const origin = all[ripple.key];
        const distance = std.math.hypot(center[0] - (origin.x + origin.width / 2.0), center[1] - (origin.y + origin.height / 2.0)) / unit;
        // How far the key sits from the ring, in ring widths.
        const off = (distance - ripple_speed * age) / ripple_width;
        const fade = 1.0 - age / ripple_life.secs();
        brightest = @max(brightest, ripple_peak * fade * @exp(-off * off));
    }
    return brightest;
}

/// Which part of the keyboard a window shows.
pub const View = enum {
    full,
    left,
    right,

    /// The canvas columns this view covers: (left edge, width).
    fn region(view: View) [2]f64 {
        const half = canvas_width / 2.0;
        return switch (view) {
            .full => .{ 0.0, canvas_width },
            .left => .{ 0.0, half },
            .right => .{ half, half },
        };
    }
};

/// Everything one frame of the overlay depends on.
pub const Frame = struct {
    view: View,
    style: Style,
    layout: *const Layout,
    layer: i32,
    highlights: Highlights,
    status: []const u8,
    theme: *const Theme,
    show_header: bool,
    /// The filter over the finished picture.
    filter: Filter,
    /// Whether keys show only while pressed.
    ghost: keyface.Ghost = .off,
    /// The glitch filter's burst from the latest press.
    burst: filter_mod.Burst = .{},
    /// How long ago the layer was entered, while its name is shown
    /// (`area_life`), with `show_layer_name`.
    area: ?Duration = null,
    /// How far the arcade lever has popped up: 0.0 hidden to 1.0 shown.
    lever: f64,
    /// The idle board from earlier frames, rebuilt when the layer, size or
    /// `generation` (bumped on layout and theme reloads) changes.
    cache: *?BoardCache,
    generation: u64,
    /// Arcade only: the fighter sprite between the layer dot and the lever.
    fighter: ?*const Fighter,
    /// The key history row and where it goes, when it is on.
    history: ?struct { *const KeyHistory, history_mod.Position },
};

/// The keyboard rendered once per layer: idle (panel, every key unlit, layer
/// dot) and with every key lit. Each frame paints the idle board and copies
/// lit keys over from the lit one, so no key is drawn per frame. That matters
/// most for text on the rotated thumb keys, which Cairo cannot draw from its
/// glyph cache.
pub const BoardCache = struct {
    key: CacheKey,
    surface: *c.cairo_surface_t,
    /// Every key lit, to copy lit keys from.
    lit: *c.cairo_surface_t,
    /// The idle board through the filter, when it keeps one
    /// (`Filter.cached`).
    filtered: ?*c.cairo_surface_t,
    /// The CRT vignette, rendered once: as a gradient it costs more per pixel
    /// than the rest of the filter together. Already placed in canvas units.
    vignette: ?*c.cairo_pattern_t,

    pub fn deinit(cache: *BoardCache) void {
        c.cairo_surface_destroy(cache.surface);
        c.cairo_surface_destroy(cache.lit);
        if (cache.filtered) |filtered| c.cairo_surface_destroy(filtered);
        if (cache.vignette) |vignette| c.cairo_pattern_destroy(vignette);
    }
};

const CacheKey = struct { layer: i32, generation: u64, width: i32, height: i32 };

/// The frame's transform: (x offset, y offset, scale).
const Place = struct { x: f64, y: f64, scale: f64 };

/// Height of the title/status/modifier strip at the top of the canvas.
const header_height: f64 = 38.0;
/// Height of the key history band above or below the keyboard, and of the
/// keys in it (a little under a key on the board), and the gap between them.
const history_band: f64 = 46.0;
const history_key: f64 = 38.0;
const history_gap: f64 = 6.0;

/// `pressed`: held or just let go, not only lit by a passing ripple.
const LitKey = struct { shape: KeyShape, intensity: f64, pressed: bool = true };
const TypedKey = struct { shape: KeyShape, key: Key, alpha: f64, label: [64]u8, sub: [16]u8 };

pub fn render(cr: *c.cairo_t, size: [2]i32, frame: *const Frame) void {
    const layout = frame.layout;
    const highlights = &frame.highlights;
    // Without the header, crop it away and let the keyboard fill the space.
    // The key history adds its band above or below. A half view crops the
    // canvas to its side of the keyboard.
    const header_top: f64 = if (frame.show_header) 0.0 else header_height;
    const band: ?f64 = if (frame.history) |history| switch (history[1]) {
        .top => header_top - history_band,
        .bottom => canvas_height,
    } else null;
    const top = if (band) |y| @min(y, header_top) else header_top;
    const canvas_tall = (if (band) |y| @max(y + history_band, canvas_height) else canvas_height) - top;
    const left, const region_width = frame.view.region();
    const width: f64 = @floatFromInt(size[0]);
    const height: f64 = @floatFromInt(size[1]);
    const scale = @min(width / region_width, height / canvas_tall);
    const x_offset = (width - region_width * scale) / 2.0 - left * scale;
    const y_offset = (height - canvas_tall * scale) / 2.0 - top * scale;
    c.cairo_save(cr);
    c.cairo_translate(cr, x_offset, y_offset);
    c.cairo_scale(cr, scale, scale);
    c.cairo_rectangle(cr, left, top, region_width, canvas_tall);
    c.cairo_clip(cr);
    const region: Rect = .{ .x = left, .y = top, .width = region_width, .height = canvas_tall };
    const place: Place = .{ .x = x_offset, .y = y_offset, .scale = scale };
    const key: CacheKey = .{ .layer = frame.layer, .generation = frame.generation, .width = size[0], .height = size[1] };
    if (frame.cache.* == null or !std.meta.eql(frame.cache.*.?.key, key)) {
        if (frame.cache.*) |*old| old.deinit();
        frame.cache.* = buildCache(cr, key, place, region, frame);
    }

    var lit_store: [76]LitKey = undefined;
    var lit_count: usize = 0;
    const all_shapes = shapes(layout.board);
    for (all_shapes) |shape| {
        const visual = layout.key(frame.layer, shape.index);
        var intensity = highlights.intensity(shape.index, visual.codes.slice());
        const pressed = intensity > 0.0;
        if (frame.style.ripples() or frame.ghost == .ripple) {
            // A ripple through solid key faces is much louder than through
            // neon2's outlines, which were made for it.
            const loudness: f64 = if (frame.style.ripples()) 1.0 else 0.6;
            intensity = @max(intensity, loudness * rippleIntensity(all_shapes, shape, highlights.ripples, highlights.now));
        }
        if (intensity > 0.0) {
            lit_store[lit_count] = .{ .shape = shape, .intensity = intensity, .pressed = pressed };
            lit_count += 1;
        }
    }
    const lit = lit_store[0..lit_count];
    const arcade = frame.style == .arcade;
    // Stands just above the lever, below the layer dot.
    const fighter_bottom = leverCenter(layout.board)[1] - lever_radius - 10.0;
    const fighter_height = fighter_bottom - (layerDotY(layout.board) + 10.0);
    const fighter_at: ?[3]f64 = if (frame.fighter) |fighter|
        fighterSpot(frame.view, layout.board, fighter, fighter_bottom, fighter_height)
    else
        null;
    const lever_at = leverSpot(frame.view, layout.board);
    var typed_store: [32]TypedKey = undefined;
    const typed: []TypedKey = if (frame.history) |history|
        historyKeys(cr, history[0], highlights.now, frame.style, frame.view, band.?, &typed_store)
    else
        typed_store[0..0];

    const changing: Changing = .{
        .frame = frame,
        .place = place,
        .lit = lit,
        .typed = typed,
        .arcade = arcade,
        .fighter_at = fighter_at,
        .lever_at = lever_at,
    };
    const cached = frame.cache.* orelse {
        // No memory for the cache: draw everything, every frame.
        if (frame.filter != .none) c.cairo_push_group(cr);
        drawBoard(cr, frame, region, .{ .lit = lit });
        changing.draw(cr, null);
        if (frame.filter != .none) {
            const board = c.cairo_pop_group(cr);
            defer c.cairo_pattern_destroy(board);
            applyFilter(cr, frame, board.?, region, scale, null);
        }
        c.cairo_restore(cr);
        return;
    };
    if (frame.filter == .glitch and frame.burst.amount > 0.0) {
        // A glitch burst moves rows across the whole board: filter it all.
        c.cairo_push_group(cr);
        paintCached(cr, cached.surface, place);
        changing.draw(cr, cached.lit);
        const board = c.cairo_pop_group(cr);
        defer c.cairo_pattern_destroy(board);
        applyFilter(cr, frame, board.?, region, scale, null);
        c.cairo_restore(cr);
        return;
    }
    const filtered = if (frame.filter.cached()) cached.filtered else null;
    if (filtered == null) {
        paintCached(cr, cached.surface, place);
        changing.draw(cr, cached.lit);
        c.cairo_restore(cr);
        return;
    }
    // Filtered: the filtered idle board is right wherever nothing changes, so
    // only the boxes around changing things are filtered afresh. Each is
    // redrawn with a margin so the filter's reach at its edge matches the
    // cached board.
    paintCached(cr, filtered.?, place);
    var changed_store: [160]Rect = undefined;
    var changed: std.ArrayList(Rect) = .initBuffer(&changed_store);
    for (lit) |entry| changed.appendAssumeCapacity(shapeBounds(entry.shape));
    if (frame.show_header) changed.appendAssumeCapacity(.{ .x = left, .y = 0.0, .width = region_width, .height = header_height });
    if (frame.area != null) changed.appendAssumeCapacity(areaBox(frame.view, layout.board, frame.style));
    for (typed) |entry| {
        const reach: f64 = 6.0;
        changed.appendAssumeCapacity(.{
            .x = entry.shape.x - reach,
            .y = entry.shape.y - reach,
            .width = entry.shape.width + reach * 2.0,
            .height = entry.shape.height + reach * 2.0,
        });
    }
    if (arcade) {
        if (frame.fighter) |fighter| if (fighter_at) |at| {
            var boxes: Fighter.Boxes = .{};
            fighter.bounds(highlights.now, at[0], at[1], at[2], &boxes);
            for (boxes.slice()) |box| changed.appendAssumeCapacity(box);
        };
        if (lever_at) |at| if (frame.lever > 0.0) {
            const reach = 32.0 * at[2];
            changed.appendAssumeCapacity(.{ .x = at[0] - reach, .y = at[1] - reach, .width = reach * 2.0, .height = reach * 2.0 });
        };
    }
    // Enough screen pixels to cover the filter's reach. Each area is drawn
    // with two margins and filtered within one, so its edge matches the cache.
    const margin = frame.filter.reach() / scale;
    var merged_store: [160]Rect = undefined;
    for (mergeOverlapping(changed.items, margin * 2.0, &merged_store)) |area| {
        c.cairo_save(cr);
        addBoxes(cr, &.{area}, 0.0);
        c.cairo_clip(cr);
        c.cairo_push_group(cr);
        paintCached(cr, cached.surface, place);
        changing.draw(cr, cached.lit);
        const board = c.cairo_pop_group(cr);
        defer c.cairo_pattern_destroy(board);
        addBoxes(cr, &.{area}, -margin);
        c.cairo_clip(cr);
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_CLEAR);
        c.cairo_paint(cr);
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_OVER);
        applyFilter(cr, frame, board.?, region, scale, cached.vignette);
        c.cairo_restore(cr);
    }
    c.cairo_restore(cr);
}

/// Everything that changes from frame to frame, drawn over the idle board.
/// Lit keys are copied from the all-lit board when there is one.
const Changing = struct {
    frame: *const Frame,
    place: Place,
    lit: []const LitKey,
    typed: []const TypedKey,
    arcade: bool,
    fighter_at: ?[3]f64,
    lever_at: ?[3]f64,

    fn draw(changing: *const Changing, cr: *c.cairo_t, lit_board: ?*c.cairo_surface_t) void {
        const frame = changing.frame;
        if (frame.show_header) {
            drawHeader(cr, frame.layout.board, frame.view, frame.status, frame.highlights.output_codes, frame.theme, frame.style);
        }
        if (frame.style == .liquid) {
            drawDrops(cr, frame, changing.lit);
        } else if (lit_board) |board| {
            for (changing.lit) |entry| {
                if (frame.style == .grimoire and entry.intensity < 1.0) {
                    drawEmber(cr, entry.shape, frame.layout.key(frame.layer, entry.shape.index), entry.intensity, frame.theme, frame.ghost);
                } else {
                    paintLitKey(cr, board, changing.place, entry.shape, entry.intensity);
                }
            }
        }
        if (frame.area) |age| {
            switch (frame.style) {
                .overdrive => drawChallenger(cr, frame, age),
                .nocturne => {
                    var buffer: [32]u8 = undefined;
                    const name = layerName(frame, &buffer);
                    nocturne.drawTitle(cr, areaBox(frame.view, frame.layout.board, frame.style), name, age.secs(), area_life.secs(), frame.theme);
                },
                .grimoire => drawAreaTitle(cr, frame, age),
                else => drawPlainTitle(cr, frame, age),
            }
        }
        for (changing.typed) |*entry| drawHistoryKey(cr, entry.shape, &entry.key, entry.alpha, frame.theme, frame.style);
        if (changing.arcade) {
            if (frame.fighter) |fighter| if (changing.fighter_at) |at| {
                fighter.draw(cr, frame.highlights.now, at[0], at[1], at[2]);
            };
            if (changing.lever_at) |at| if (frame.lever > 0.0) {
                drawLever(cr, frame.highlights.output_codes, frame.lever, frame.theme, at);
            };
        }
    }
};

/// The key history's keys at `now`, laid out from the right edge of the
/// canvas leftwards in the band at `band_y`, each with its opacity. The newest
/// slides in and pushes the rest along; keys fade past the left edge. In split
/// mode none straddles the gap between the two windows.
fn historyKeys(cr: *c.cairo_t, history: *const KeyHistory, now: Instant, style: Style, view: View, band_y: f64, out: *[32]TypedKey) []TypedKey {
    const opacity = history.opacity(now);
    if (opacity <= 0.0) return out[0..0];
    const slide = history.slide(now);
    const rest = 1.0 - slide;
    const eased = 1.0 - rest * (rest * rest);
    const middle = canvas_width / 2.0;
    var end = canvas_width - side;
    var offset: ?f64 = null;
    var count: usize = 0;
    const entries = history.oldestFirst();
    var newest_index: usize = 0;
    while (newest_index < entries.len) : (newest_index += 1) {
        const entry = entries[entries.len - 1 - newest_index];
        const width = historyKeyWidth(cr, entry.label, style);
        var start = end - width;
        if (view != .full and start < middle + history_gap and end > middle - history_gap) {
            start = middle - history_gap - width;
        }
        if (offset == null) offset = (width + history_gap) * (1.0 - eased);
        const x = start + offset.?;
        if (x + width <= side) break;
        const past_edge = std.math.clamp((x + width - side) / width, 0.0, 1.0);
        const arriving = if (newest_index == 0) eased else 1.0;
        const typed = &out[count];
        const label_len = @min(entry.label.len, typed.label.len);
        @memcpy(typed.label[0..label_len], entry.label[0..label_len]);
        const sub = if (entry.count > 1)
            std.fmt.bufPrint(&typed.sub, "×{d}", .{entry.count}) catch ""
        else
            typed.sub[0..0];
        typed.shape = .{
            .index = 0,
            .x = x,
            .y = band_y + (history_band - history_key) / 2.0,
            .width = width,
            .height = history_key,
            .angle = 0.0,
        };
        typed.key = .{
            .label = typed.label[0..label_len],
            .sub_label = sub,
            .codes = .{},
            .glow = entry.glow,
            .inherited = false,
        };
        typed.alpha = opacity * past_edge * arriving;
        count += 1;
        end = start - history_gap;
    }
    return out[0..count];
}

/// How wide a history key is: round styles keep their buttons round, the
/// others grow with the label, never narrower than they are tall.
fn historyKeyWidth(cr: *c.cairo_t, label_in: []const u8, style: Style) f64 {
    if (style == .arcade or style == .dots) return history_key;
    var buffer: [256]u8 = undefined;
    const label = if (style == .retro) keyface.upper(&buffer, label_in) else label_in;
    keyface.selectFont(cr, style, c.CAIRO_FONT_WEIGHT_BOLD, label);
    c.cairo_set_font_size(cr, keyface.labelSize(style, label, .{ 12.0, 9.0, 7.0 }));
    const text = keyface.textExtents(cr, label).width;
    return @max(text + 14.0, history_key);
}

/// A history key, drawn like a key on the board, at `alpha`.
fn drawHistoryKey(cr: *c.cairo_t, shape: KeyShape, key: *const Key, alpha: f64, theme: *const Theme, style: Style) void {
    drawFaceAt(cr, shape, key, false, alpha, theme, style);
}

/// A key face at `alpha`: as is when opaque, else through a group kept
/// key-sized by a clip.
fn drawFaceAt(cr: *c.cairo_t, shape: KeyShape, key: *const Key, pressed: bool, alpha: f64, theme: *const Theme, style: Style) void {
    if (alpha >= 1.0) return keyface.drawKeyFace(cr, shape, key, pressed, theme, style);
    c.cairo_save(cr);
    clipAround(cr, shape);
    c.cairo_push_group(cr);
    keyface.drawKeyFace(cr, shape, key, pressed, theme, style);
    c.cairo_pop_group_to_source(cr);
    c.cairo_paint_with_alpha(cr, alpha);
    c.cairo_restore(cr);
}

/// Grows each box by `margin`, then merges boxes that overlap until none do,
/// so no area is filtered twice. A merged box replaces the last one in the
/// list (swap-remove order), which decides how the boxes come out.
fn mergeOverlapping(boxes: []const Rect, margin: f64, out: []Rect) []Rect {
    var merged: std.ArrayList(Rect) = .initBuffer(out);
    for (boxes) |box| {
        var area: Rect = .{
            .x = box.x - margin,
            .y = box.y - margin,
            .width = box.width + margin * 2.0,
            .height = box.height + margin * 2.0,
        };
        while (true) {
            const index = for (merged.items, 0..) |other, at| {
                if (overlap(area, other)) break at;
            } else break;
            const other = merged.swapRemove(index);
            const x0 = @min(area.x, other.x);
            const y0 = @min(area.y, other.y);
            const x1 = @max(area.x + area.width, other.x + other.width);
            const y1 = @max(area.y + area.height, other.y + other.height);
            area = .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0 };
        }
        merged.appendAssumeCapacity(area);
    }
    return merged.items;
}

fn overlap(a: Rect, b: Rect) bool {
    return a.x < b.x + b.width and b.x < a.x + a.width and a.y < b.y + b.height and b.y < a.y + a.height;
}

/// The title, status and modifier chips along the top.
/// The header's font: sans-serif, but grimoire's own in grimoire.
fn headerFont(cr: *c.cairo_t, style: Style, weight: c.cairo_font_weight_t, text: []const u8) void {
    if (style.hasTitleFont()) return keyface.selectTitleFont(cr, style, weight, text);
    c.cairo_select_font_face(cr, "sans-serif", c.CAIRO_FONT_SLANT_NORMAL, weight);
}

fn drawHeader(cr: *c.cairo_t, board: Board, view: View, status: []const u8, held: *const Held, theme: *const Theme, style: Style) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    if (style == .grimoire and keyface.screenPixels(cr, 13.0) >= 16.0) keyface.pixelText(cr);
    // Split: title and modifier chips on the left half, status on the right.
    var title_buffer: [64]u8 = undefined;
    var upper_name: [32]u8 = undefined;
    const title = if (view == .full)
        std.fmt.bufPrint(&title_buffer, "TWIKEY  ·  {s}", .{keyface.upper(&upper_name, board.name())}) catch "TWIKEY"
    else
        "TWIKEY";
    const chips_right_edge: ?f64 = if (view == .full) null else canvas_width / 2.0 - @as(f64, if (style.hasTitleFont()) 30.0 else 16.0);
    if (view != .right) {
        headerFont(cr, style, c.CAIRO_FONT_WEIGHT_BOLD, title);
        c.cairo_set_font_size(cr, 13.0);
        setColor(cr, theme.foreground, 0.88);
        c.cairo_move_to(cr, 30.0, 32.0);
        keyface.showText(cr, title);
        drawModifiers(cr, held, theme, chips_right_edge, style);
    }
    headerFont(cr, style, c.CAIRO_FONT_WEIGHT_NORMAL, status);
    c.cairo_set_font_size(cr, 11.0);
    if (view != .left) {
        const extents = keyface.textExtents(cr, status);
        c.cairo_move_to(cr, canvas_width - 30.0 - extents.width, 32.0);
        setColor(cr, theme.cyan, 0.92);
        keyface.showText(cr, status);
    }
}

/// Adds `boxes`, grown by `margin` and snapped out to whole screen pixels (so
/// clipping to them stays cheap), to the current path.
fn addBoxes(cr: *c.cairo_t, boxes: []const Rect, margin: f64) void {
    for (boxes) |box| {
        var x0 = box.x - margin;
        var y0 = box.y - margin;
        var x1 = box.x + box.width + margin;
        var y1 = box.y + box.height + margin;
        c.cairo_user_to_device(cr, &x0, &y0);
        c.cairo_user_to_device(cr, &x1, &y1);
        x0 = @floor(x0);
        y0 = @floor(y0);
        x1 = @ceil(x1);
        y1 = @ceil(y1);
        c.cairo_device_to_user(cr, &x0, &y0);
        c.cairo_device_to_user(cr, &x1, &y1);
        c.cairo_rectangle(cr, x0, y0, x1 - x0, y1 - y0);
    }
}

/// Paints a window-pixel cache image; `place` is the canvas transform to step
/// back out of.
fn paintCached(cr: *c.cairo_t, surface: *c.cairo_surface_t, place: Place) void {
    c.cairo_save(cr);
    toWindowPixels(cr, place);
    c.cairo_set_source_surface(cr, surface, 0.0, 0.0);
    c.cairo_paint(cr);
    c.cairo_restore(cr);
}

/// Undoes the canvas transform `place`, back to window pixels.
fn toWindowPixels(cr: *c.cairo_t, place: Place) void {
    c.cairo_scale(cr, 1.0 / place.scale, 1.0 / place.scale);
    c.cairo_translate(cr, -place.x, -place.y);
}

/// Renders the idle board into a window-sized image with the same transform
/// as the frame; with CRT on, also the filtered board and the vignette.
fn buildCache(cr: *c.cairo_t, key: CacheKey, place: Place, region: Rect, frame: *const Frame) ?BoardCache {
    var scale_x: f64 = 1.0;
    var scale_y: f64 = 1.0;
    c.cairo_surface_get_device_scale(c.cairo_get_target(cr), &scale_x, &scale_y);
    const Canvas = struct {
        place: Place,
        scale_x: f64,
        scale_y: f64,
        width: i32,
        height: i32,

        fn image(canvas: @This()) ?*c.cairo_surface_t {
            const surface = c.cairo_image_surface_create(
                c.CAIRO_FORMAT_ARGB32,
                @intFromFloat(@ceil(@as(f64, @floatFromInt(canvas.width)) * canvas.scale_x)),
                @intFromFloat(@ceil(@as(f64, @floatFromInt(canvas.height)) * canvas.scale_y)),
            ) orelse return null;
            if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) {
                c.cairo_surface_destroy(surface);
                return null;
            }
            return surface;
        }

        fn context(canvas: @This(), surface: *c.cairo_surface_t) *c.cairo_t {
            c.cairo_surface_set_device_scale(surface, canvas.scale_x, canvas.scale_y);
            const board = c.cairo_create(surface).?;
            c.cairo_translate(board, canvas.place.x, canvas.place.y);
            c.cairo_scale(board, canvas.place.scale, canvas.place.scale);
            return board;
        }
    };
    const canvas: Canvas = .{ .place = place, .scale_x = scale_x, .scale_y = scale_y, .width = key.width, .height = key.height };
    const surface = canvas.image() orelse return null;
    {
        const board = canvas.context(surface);
        defer c.cairo_destroy(board);
        drawBoard(board, frame, region, .{ .all = 0.0 });
    }
    const lit = canvas.image() orelse {
        c.cairo_surface_destroy(surface);
        return null;
    };
    {
        const board = canvas.context(lit);
        defer c.cairo_destroy(board);
        drawBoard(board, frame, region, .{ .all = 1.0 });
    }
    // With a filter on, also keep the idle board as filtered, and for CRT the
    // vignette. The vignette is drawn at the frame's transform like the
    // boards, and its pattern maps canvas units back onto it the way
    // `paintCached` does.
    var vignette: ?*c.cairo_pattern_t = null;
    var filtered: ?*c.cairo_surface_t = null;
    if (frame.filter.cached()) {
        const crt = region;
        if (frame.filter == .crt) if (canvas.image()) |image| {
            const board = canvas.context(image);
            const gradient = vignetteGradient(frame.theme, crt);
            c.cairo_set_source(board, gradient);
            c.cairo_pattern_destroy(gradient);
            c.cairo_paint(board);
            c.cairo_destroy(board);
            const pattern = c.cairo_pattern_create_for_surface(image).?;
            c.cairo_surface_destroy(image);
            var matrix: c.cairo_matrix_t = undefined;
            c.cairo_matrix_init(&matrix, place.scale, 0.0, 0.0, place.scale, place.x, place.y);
            c.cairo_pattern_set_matrix(pattern, &matrix);
            vignette = pattern;
        };
        if (canvas.image()) |image| {
            const board = canvas.context(image);
            c.cairo_push_group(board);
            paintCached(board, surface, place);
            const group = c.cairo_pop_group(board).?;
            applyFilter(board, frame, group, crt, place.scale, vignette);
            c.cairo_pattern_destroy(group);
            c.cairo_destroy(board);
            filtered = image;
        }
    }
    return .{ .key = key, .surface = surface, .lit = lit, .filtered = filtered, .vignette = vignette };
}

/// How lit each key is while drawing the board: all alike (for the caches),
/// or as the frame's lit keys say.
const Lighting = union(enum) {
    all: f64,
    lit: []const LitKey,

    fn of(lighting: Lighting, index: usize) f64 {
        return switch (lighting) {
            .all => |value| value,
            .lit => |keys| for (keys) |entry| {
                if (entry.shape.index == index) break entry.intensity;
            } else 0.0,
        };
    }
};

/// The panel, the keys lit by `lighting`, and the layer dot.
fn drawBoard(cr: *c.cairo_t, frame: *const Frame, region: Rect, lighting: Lighting) void {
    const theme = frame.theme;
    if (frame.ghost != .off) {
        // Nothing but what is pressed: no panel.
    } else if (frame.style == .grimoire) {
        drawPage(cr, frame, region);
    } else if (frame.style == .overdrive) {
        drawCabinet(cr, frame, region);
    } else if (frame.style == .nocturne) {
        nocturne.drawPanel(cr, boardArea(frame, region), frame.show_header, theme);
    } else {
        roundedRectangle(cr, region.x + 8.0, region.y + 8.0, region.width - 16.0, region.height - 16.0, 24.0);
        setColor(cr, theme.background, theme.panel_opacity);
        c.cairo_fill(cr);
    }
    for (shapes(frame.layout.board)) |shape| {
        drawKey(cr, shape, frame.layout.key(frame.layer, shape.index), lighting.of(shape.index), theme, frame.style, frame.ghost);
    }
    if (layerColor(frame.layout, frame.layer, theme)) |color| {
        // In split mode each half shows the dot near its inner edge.
        const x: f64 = switch (frame.view) {
            .full => canvas_width / 2.0,
            .left => canvas_width / 2.0 - 20.0,
            .right => canvas_width / 2.0 + 20.0,
        };
        if (frame.style == .overdrive) {
            drawTimer(cr, x, layerDotY(frame.layout.board), frame.layer, theme);
        } else if (frame.style == .nocturne) {
            nocturne.drawTimer(cr, x, layerDotY(frame.layout.board), frame.layer, theme);
        } else {
            drawLayerDot(cr, frame.layout.board, color, x);
        }
        if (frame.style == .grimoire) drawLayerSetting(cr, x, layerDotY(frame.layout.board), theme);
    }
}

/// The part of the region behind the keyboard, without the key history's band.
fn boardArea(frame: *const Frame, region: Rect) Rect {
    var area = region;
    if (frame.history) |history| {
        area.height -= history_band;
        if (history[1] == .top) area.y += history_band;
    }
    return area;
}

/// Overdrive's panel: a steel plate with cut corners and bolts, a gear
/// showing faintly behind it.
fn drawCabinet(cr: *c.cairo_t, frame: *const Frame, region: Rect) void {
    const theme = frame.theme;
    if (theme.panel_opacity <= 0.0) return;
    const area = boardArea(frame, region);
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
    const x = canvas_width / 2.0;
    const y = canvas_height * 0.62;
    setColor(cr, theme.red, 0.16 * theme.panel_opacity);
    keyface.gearPath(cr, x, y, 168.0, 24.0, 18);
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
    const rim = keyface.steel(theme, area.y, area.y + area.height, 0.9);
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
        const shine = keyface.steel(theme, bolt[1] - 3.4, bolt[1] + 3.4, 1.0);
        c.cairo_set_source(cr, shine);
        c.cairo_fill(cr);
        c.cairo_pattern_destroy(shine);
    }
}

/// Overdrive's layer dot: the round timer, a steel gear with the layer's
/// number in it.
fn drawTimer(cr: *c.cairo_t, x: f64, y: f64, layer: i32, theme: *const Theme) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_new_path(cr);
    keyface.gearPath(cr, x, y, 15.5, 3.0, 12);
    setColor(cr, theme.black, 0.9);
    c.cairo_set_line_width(cr, 2.0);
    c.cairo_stroke_preserve(cr);
    const metal = keyface.steel(theme, y - 18.5, y + 18.5, 1.0);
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

/// Overdrive: an entered layer's name, announced as a game does a new
/// challenger: slats shoot in, the name slams down on them, holds and goes.
fn drawChallenger(cr: *c.cairo_t, frame: *const Frame, age: Duration) void {
    const seconds = age.secs();
    const life = area_life.secs();
    if (seconds >= life) return;
    const theme = frame.theme;
    const box = areaBox(frame.view, frame.layout.board, frame.style);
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
    var buffer: [32]u8 = undefined;
    var upper_buffer: [64]u8 = undefined;
    const name = keyface.upper(&upper_buffer, layerName(frame, &buffer));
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

/// Grimoire's panel: a page with a gold border, leaving out the key history's
/// band so typed keys don't cross the border.
fn drawPage(cr: *c.cairo_t, frame: *const Frame, region: Rect) void {
    const theme = frame.theme;
    // With no panel there is no page to frame.
    if (theme.panel_opacity <= 0.0) return;
    const page = boardArea(frame, region);
    c.cairo_rectangle(cr, page.x + 3.0, page.y + 3.0, page.width - 6.0, page.height - 6.0);
    setColor(cr, theme.background, theme.panel_opacity);
    c.cairo_fill(cr);
    drawPageBorder(cr, page, frame.show_header, theme);
}

/// Grimoire's page border, ruled by hand: two gold lines with a row of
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
        keyface.diamond(cr, at[0], at[1], 3.2);
    }
    const x = region.x + region.width / 2.0;
    const y = region.y + region.height / 2.0;
    for ([_][2]f64{ .{ x, region.y + middle }, .{ x, bottom - middle }, .{ region.x + middle, y }, .{ right - middle, y } }) |at| {
        setColor(cr, theme.black, 1.0);
        keyface.diamond(cr, at[0], at[1], 6.5);
        setColor(cr, theme.yellow, 1.0);
        keyface.diamond(cr, at[0], at[1], 4.5);
    }
    if (header) {
        const rule = 43.5;
        ruledLine(cr, .{ region.x + 30.0, rule }, .{ right - 30.0, rule });
        setColor(cr, theme.yellow, 0.35);
        keyface.thinLine(cr, 1.0);
        c.cairo_stroke(cr);
        setColor(cr, theme.yellow, 0.9);
        for ([_]f64{ region.x + 30.0, x, right - 30.0 }) |at| keyface.diamond(cr, at, rule, 2.8);
    }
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

/// Copies a key's spot from the all-lit board over its unlit face; a key
/// fading after release blends it in instead.
fn paintLitKey(cr: *c.cairo_t, lit_board: *c.cairo_surface_t, place: Place, shape: KeyShape, intensity: f64) void {
    c.cairo_save(cr);
    keyBox(cr, shape);
    // The path is set; now step out to window pixels to line the image up.
    toWindowPixels(cr, place);
    c.cairo_set_source_surface(cr, lit_board, 0.0, 0.0);
    if (intensity >= 1.0) {
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_SOURCE);
        c.cairo_fill(cr);
    } else {
        c.cairo_clip(cr);
        c.cairo_paint_with_alpha(cr, intensity);
    }
    c.cairo_restore(cr);
}

/// An upright box around a key, glow included.
fn shapeBounds(shape: KeyShape) Rect {
    const reach = std.math.hypot(shape.width, shape.height) / 2.0 + 6.0;
    const cx = shape.x + shape.width / 2.0;
    const cy = shape.y + shape.height / 2.0;
    return .{ .x = cx - reach, .y = cy - reach, .width = reach * 2.0, .height = reach * 2.0 };
}

/// Adds a key's box (its outline plus a little room) to the current path.
fn keyBox(cr: *c.cairo_t, shape: KeyShape) void {
    c.cairo_save(cr);
    c.cairo_translate(cr, shape.x + shape.width / 2.0, shape.y + shape.height / 2.0);
    c.cairo_rotate(cr, shape.angle);
    c.cairo_rectangle(cr, -shape.width / 2.0 - 2.0, -shape.height / 2.0 - 2.0, shape.width + 4.0, shape.height + 4.0);
    c.cairo_restore(cr);
}

/// Paints `board` (a frame drawn into a group) through the frame's filter,
/// within the current clip. `vignette` is CRT's cached one.
fn applyFilter(cr: *c.cairo_t, frame: *const Frame, board: *c.cairo_pattern_t, region: Rect, scale: f64, vignette: ?*c.cairo_pattern_t) void {
    switch (frame.filter) {
        .none => {
            c.cairo_set_source(cr, board);
            c.cairo_paint(cr);
        },
        .crt => crtFilter(cr, board, frame.theme, region, scale, vignette),
        else => pixelFilter(cr, frame, board, region),
    }
}

/// The filters that work on pixels (filter.zig): `board` is drawn into an
/// image covering the clip plus the filter's reach (the whole region for a
/// glitch, whose rows move across it), filtered, and painted back.
fn pixelFilter(cr: *c.cairo_t, frame: *const Frame, board: *c.cairo_pattern_t, region: Rect) void {
    // Device pixels, as the filters work in: the image is made at the
    // transform from user space to device space, device scale included.
    var scale_x: f64 = 1.0;
    var scale_y: f64 = 1.0;
    c.cairo_surface_get_device_scale(c.cairo_get_group_target(cr), &scale_x, &scale_y);
    const corners = struct {
        fn of(context: *c.cairo_t, x0: f64, y0: f64, x1: f64, y1: f64, sx: f64, sy: f64) [4]f64 {
            var ax = x0;
            var ay = y0;
            var bx = x1;
            var by = y1;
            c.cairo_user_to_device(context, &ax, &ay);
            c.cairo_user_to_device(context, &bx, &by);
            // cairo_user_to_device leaves out the device scale.
            return .{ @min(ax, bx) * sx, @min(ay, by) * sy, @max(ax, bx) * sx, @max(ay, by) * sy };
        }
    }.of;
    const whole = corners(cr, region.x, region.y, region.x + region.width, region.y + region.height, scale_x, scale_y);
    var clip: [4]f64 = whole;
    if (frame.filter != .glitch) {
        var x0: f64 = undefined;
        var y0: f64 = undefined;
        var x1: f64 = undefined;
        var y1: f64 = undefined;
        c.cairo_clip_extents(cr, &x0, &y0, &x1, &y1);
        const reach = frame.filter.reach();
        const box = corners(cr, x0, y0, x1, y1, scale_x, scale_y);
        clip = .{ box[0] - reach, box[1] - reach, box[2] + reach, box[3] + reach };
    }
    const left = @floor(@max(clip[0], whole[0]));
    const top = @floor(@max(clip[1], whole[1]));
    const right = @ceil(@min(clip[2], whole[2]));
    const bottom = @ceil(@min(clip[3], whole[3]));
    if (right <= left or bottom <= top) return;
    const width: c_int = @intFromFloat(right - left);
    const height: c_int = @intFromFloat(bottom - top);
    const image = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, width, height);
    defer c.cairo_surface_destroy(image);
    if (c.cairo_surface_status(image) != c.CAIRO_STATUS_SUCCESS) return;
    {
        const draw = c.cairo_create(image).?;
        defer c.cairo_destroy(draw);
        c.cairo_translate(draw, -left, -top);
        c.cairo_scale(draw, scale_x, scale_y);
        var matrix: c.cairo_matrix_t = undefined;
        c.cairo_get_matrix(cr, &matrix);
        c.cairo_transform(draw, &matrix);
        c.cairo_set_source(draw, board);
        c.cairo_paint(draw);
    }
    c.cairo_surface_flush(image);
    const stride: usize = @intCast(@divExact(c.cairo_image_surface_get_stride(image), 4));
    const data: [*]u32 = @ptrCast(@alignCast(c.cairo_image_surface_get_data(image)));
    filter_mod.apply(std.heap.c_allocator, frame.filter, .{
        .data = data[0 .. stride * @as(usize, @intCast(height))],
        .width = @intCast(width),
        .height = @intCast(height),
        .stride = stride,
        .x = left,
        .y = top,
        .board = .{ whole[0], whole[1], whole[2] - whole[0], whole[3] - whole[1] },
    }, frame.burst);
    c.cairo_surface_mark_dirty(image);
    c.cairo_save(cr);
    c.cairo_identity_matrix(cr);
    c.cairo_scale(cr, 1.0 / scale_x, 1.0 / scale_y);
    c.cairo_set_source_surface(cr, image, left, top);
    c.cairo_paint(cr);
    c.cairo_restore(cr);
}

/// Composites `board` like an old CRT: colour fringing, phosphor bloom, then
/// scanlines and a vignette. Everything after the fringing is masked by the
/// board itself, so a transparent background stays transparent. `vignette`
/// is the cached one; without it the gradient is drawn afresh.
fn crtFilter(cr: *c.cairo_t, board: *c.cairo_pattern_t, theme: *const Theme, region: Rect, scale: f64, vignette: ?*c.cairo_pattern_t) void {
    // Effects are sized in screen pixels, whatever the overlay's scale.
    const pixel = 1.0 / scale;

    // Colour fringing: red and blue copies of the board's shape, slightly apart.
    for ([_]struct { f64, Color }{ .{ -pixel, theme.red }, .{ pixel, theme.blue } }) |fringe| {
        c.cairo_save(cr);
        c.cairo_translate(cr, fringe[0], 0.0);
        setColor(cr, fringe[1], 0.2);
        c.cairo_mask(cr, board);
        c.cairo_restore(cr);
    }

    // Bloom: the board shrunk 4x and stretched back with smoothing is a cheap
    // blur, one small pass instead of many full-size ones. Only the clipped
    // area is blurred, on a grid anchored to the whole board so the result
    // matches a full-size pass pixel for pixel.
    const shrink: f64 = 4.0;
    var bx = region.x;
    var by = region.y;
    c.cairo_user_to_device(cr, &bx, &by);
    var bx1 = region.x + region.width;
    var by1 = region.y + region.height;
    c.cairo_user_to_device(cr, &bx1, &by1);
    var cx0: f64 = undefined;
    var cy0: f64 = undefined;
    var cx1: f64 = undefined;
    var cy1: f64 = undefined;
    c.cairo_clip_extents(cr, &cx0, &cy0, &cx1, &cy1);
    c.cairo_user_to_device(cr, &cx0, &cy0);
    c.cairo_user_to_device(cr, &cx1, &cy1);
    const snap = struct {
        fn at(start: f64, point: f64) f64 {
            return start + @max(@floor((point - start) / 4.0 - 1.0), 0.0) * 4.0;
        }
    }.at;
    const x0 = snap(bx, cx0);
    const y0 = snap(by, cy0);
    const x1 = @min(cx1, bx1) + shrink * 2.0;
    const y1 = @min(cy1, by1) + shrink * 2.0;
    const small = c.cairo_image_surface_create(
        c.CAIRO_FORMAT_ARGB32,
        @as(c_int, @intFromFloat(@ceil((x1 - x0) / shrink))) + 1,
        @as(c_int, @intFromFloat(@ceil((y1 - y0) / shrink))) + 1,
    );
    defer c.cairo_surface_destroy(small);
    if (c.cairo_surface_status(small) == c.CAIRO_STATUS_SUCCESS) {
        const blur = c.cairo_create(small).?;
        c.cairo_scale(blur, 1.0 / shrink, 1.0 / shrink);
        c.cairo_translate(blur, -x0, -y0);
        var matrix: c.cairo_matrix_t = undefined;
        c.cairo_get_matrix(cr, &matrix);
        c.cairo_transform(blur, &matrix);
        c.cairo_set_source(blur, board);
        c.cairo_paint(blur);
        c.cairo_destroy(blur);
        c.cairo_save(cr);
        c.cairo_identity_matrix(cr);
        c.cairo_translate(cr, x0, y0);
        c.cairo_scale(cr, shrink, shrink);
        c.cairo_set_source_surface(cr, small, 0.0, 0.0);
        c.cairo_pattern_set_filter(c.cairo_get_source(cr), c.CAIRO_FILTER_BILINEAR);
        c.cairo_paint_with_alpha(cr, 0.5);
        c.cairo_restore(cr);
    }

    // The sharp image on top.
    c.cairo_set_source(cr, board);
    c.cairo_paint(cr);

    // Scanlines, only where the board has content: a repeating 1x3 tile with
    // one dark row, laid out in screen pixels.
    const tile = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 1, 3);
    defer c.cairo_surface_destroy(tile);
    if (c.cairo_surface_status(tile) == c.CAIRO_STATUS_SUCCESS) {
        const paint = c.cairo_create(tile).?;
        c.cairo_rectangle(paint, 0.0, 2.0, 1.0, 1.0);
        setColor(paint, theme.black, 0.3);
        c.cairo_fill(paint);
        c.cairo_destroy(paint);
        const lines = c.cairo_pattern_create_for_surface(tile).?;
        defer c.cairo_pattern_destroy(lines);
        c.cairo_pattern_set_extend(lines, c.CAIRO_EXTEND_REPEAT);
        c.cairo_pattern_set_filter(lines, c.CAIRO_FILTER_NEAREST);
        var matrix: c.cairo_matrix_t = undefined;
        c.cairo_get_matrix(cr, &matrix);
        c.cairo_pattern_set_matrix(lines, &matrix);
        c.cairo_set_source(cr, lines);
        c.cairo_mask(cr, board);
    }

    const gradient = if (vignette == null) vignetteGradient(theme, region) else null;
    defer if (gradient) |made| c.cairo_pattern_destroy(made);
    c.cairo_set_source(cr, vignette orelse gradient.?);
    c.cairo_mask(cr, board);
}

/// The CRT vignette: darker towards the edges of the "glass".
fn vignetteGradient(theme: *const Theme, region: Rect) *c.cairo_pattern_t {
    const cx = region.x + region.width / 2.0;
    const cy = region.y + region.height / 2.0;
    const vignette = c.cairo_pattern_create_radial(cx, cy, region.height * 0.35, cx, cy, @max(region.width, region.height) * 0.7).?;
    c.cairo_pattern_add_color_stop_rgba(vignette, 0.0, theme.black.r, theme.black.g, theme.black.b, 0.0);
    c.cairo_pattern_add_color_stop_rgba(vignette, 1.0, theme.black.r, theme.black.g, theme.black.b, 0.4);
    return vignette;
}

/// A small dot between the halves, level with the second key row, while a
/// layer other than the base layer is active.
fn drawLayerDot(cr: *c.cairo_t, board: Board, color: Color, x: f64) void {
    c.cairo_new_sub_path(cr);
    c.cairo_arc(cr, x, layerDotY(board), 7.0, 0.0, 2.0 * pi);
    setColor(cr, color, 0.95);
    c.cairo_fill(cr);
}

/// How long a layer's name stays up after entering it, fades included.
pub const area_life = Duration.ms(1900);
const area_fade_in: f64 = 0.35;
const area_fade_out: f64 = 0.6;

/// Where the name of an entered layer goes: between the halves below the
/// layer dot, or in split mode in each half's free bottom outer corner.
fn areaBox(view: View, board: Board, style: Style) Rect {
    if (style == .arcade and view == .full) {
        // The fighter and the lever stand below the layer dot: go above it,
        // as wide as the gap between the halves.
        const height: f64 = 50.0;
        const top = layerDotY(board) - 11.0 - height;
        var half: f64 = 75.0;
        for (shapes(board)) |key| {
            if (key.angle != 0.0 or key.y > top + height or key.y + key.height < top) continue;
            const inner = if (key.x < canvas_width / 2.0) canvas_width / 2.0 - key.x - key.width else key.x - canvas_width / 2.0;
            half = @min(half, inner - 3.0);
        }
        return .{ .x = canvas_width / 2.0 - half, .y = top, .width = half * 2.0, .height = height };
    }
    const width: f64 = if (view == .full) 150.0 else 200.0;
    const height: f64 = 64.0;
    const x: f64 = switch (view) {
        .full => canvas_width / 2.0,
        .left => 130.0,
        .right => canvas_width - 130.0,
    };
    var y = canvas_height - 76.0;
    if (view == .full) {
        y = layerDotY(board) + 82.0;
        // The Ergodox EZ's inner columns reach into this gap: go below them.
        for (shapes(board)) |key| {
            const between = key.x + key.width > x - width / 2.0 and key.x < x + width / 2.0;
            if (key.angle == 0.0 and between) y = @max(y, key.y + key.height + 28.0);
        }
    }
    return .{ .x = x - width / 2.0, .y = y - height / 2.0, .width = width, .height = height };
}

/// The current layer's name from Oryx, or its number if it has none.
fn layerName(frame: *const Frame, buffer: *[32]u8) []const u8 {
    const title = frame.layout.layerTitle(frame.layer);
    return if (title.len > 0) title else std.fmt.bufPrint(buffer, "Layer {d}", .{frame.layer}) catch "";
}

/// How visible a layer's name is as it fades in and out.
fn areaAlpha(seconds: f64) f64 {
    const left = area_life.secs() - seconds;
    return std.math.clamp(@min(seconds / area_fade_in, left / area_fade_out), 0.0, 1.0);
}

/// A band of shadow behind a layer's name, for reading it over a bare desktop.
fn areaShadow(cr: *c.cairo_t, box: Rect, theme: *const Theme, alpha: f64) void {
    const shadow = c.cairo_pattern_create_linear(box.x, 0.0, box.x + box.width, 0.0);
    defer c.cairo_pattern_destroy(shadow);
    for ([_][2]f64{ .{ 0.0, 0.0 }, .{ 0.25, 0.7 }, .{ 0.75, 0.7 }, .{ 1.0, 0.0 } }) |stop| {
        c.cairo_pattern_add_color_stop_rgba(shadow, stop[0], theme.black.r, theme.black.g, theme.black.b, stop[1] * alpha);
    }
    c.cairo_rectangle(cr, box.x, box.y + box.height / 2.0 - 20.0, box.width, 40.0);
    c.cairo_set_source(cr, shadow);
    c.cairo_fill(cr);
}

/// An entered layer's name in the style's own lettering, fading in and out.
fn drawPlainTitle(cr: *c.cairo_t, frame: *const Frame, age: Duration) void {
    const alpha = areaAlpha(age.secs());
    if (alpha <= 0.0) return;
    const box = areaBox(frame.view, frame.layout.board, frame.style);
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    areaShadow(cr, box, frame.theme, alpha);
    var buffer: [32]u8 = undefined;
    var upper_buffer: [64]u8 = undefined;
    var name = layerName(frame, &buffer);
    if (frame.style == .retro) {
        keyface.pixelText(cr);
        name = keyface.upper(&upper_buffer, name);
    }
    keyface.selectFont(cr, frame.style, c.CAIRO_FONT_WEIGHT_BOLD, name);
    const extents = keyface.fitText(cr, name, 21.0, box.width - 40.0);
    c.cairo_move_to(cr, box.x + (box.width - extents.width) / 2.0 - extents.x_bearing, box.y + (box.height - extents.height) / 2.0 - extents.y_bearing);
    setColor(cr, keyface.titleColor(frame.style, frame.theme), alpha);
    keyface.showText(cr, name);
}

/// Grimoire: an entered layer's name, `age` after entering, as games name an
/// area on arrival: it fades in between two rules drawing themselves out from
/// the middle, holds, and fades.
fn drawAreaTitle(cr: *c.cairo_t, frame: *const Frame, age: Duration) void {
    const seconds = age.secs();
    const life = area_life.secs();
    if (seconds >= life) return;
    const rise = std.math.clamp(seconds / area_fade_in, 0.0, 1.0);
    const alpha = areaAlpha(seconds);
    const theme = frame.theme;
    const box = areaBox(frame.view, frame.layout.board, frame.style);
    const x = box.x + box.width / 2.0;
    const y = box.y + box.height / 2.0;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    areaShadow(cr, box, theme, alpha);

    var buffer: [32]u8 = undefined;
    const name = layerName(frame, &buffer);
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
        for ([_]f64{ x - reach, x, x + reach }) |at| keyface.diamond(cr, at, rule, 2.8);
    }
}

/// Grimoire's setting for the layer dot: a gold diamond around it, on a rule.
fn drawLayerSetting(cr: *c.cairo_t, x: f64, y: f64, theme: *const Theme) void {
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
    for ([_]f64{ y - 32.0, y + 32.0 }) |end| keyface.diamond(cr, x, end, 2.8);
}

/// Level with the middle of the left half's second-row inner key.
fn layerDotY(board: Board) f64 {
    const key = shapes(board)[board.middleKeys()[0]];
    return key.y + key.height / 2.0;
}

/// Between the halves, a little over two rows below the left half's
/// third-row inner key, leaving the fighter room above it.
fn leverCenter(board: Board) [2]f64 {
    const key = shapes(board)[board.middleKeys()[1]];
    return .{ canvas_width / 2.0, key.y + key.height * 2.75 };
}

/// Where the lever goes in a view, as (x, y, size): between the halves in
/// the full view, or just inside the inner edge of the left half in split
/// mode, a little smaller to fit beside the keys. Null for the right half.
fn leverSpot(view: View, board: Board) ?[3]f64 {
    const x, const y = leverCenter(board);
    return switch (view) {
        .full => .{ x, y, 1.0 },
        .left => .{ x - 44.0, y, 0.85 },
        .right => null,
    };
}

/// Where the fighter stands in a view, as (x of the idle pose's centre,
/// bottom, height): between the halves in the full view, above the lever. In
/// split mode, on the right half where the lever is on the left: centred on
/// its height and as far from the inner edge, a little smaller to fit beside
/// the keys. Null for the left half.
fn fighterSpot(view: View, board: Board, fighter: *const Fighter, bottom: f64, height: f64) ?[3]f64 {
    return switch (view) {
        .full => .{ canvas_width / 2.0, bottom, height },
        .right => {
            const x, const y, const size = leverSpot(.left, board).?;
            const scaled = height * size;
            const inner = canvas_width - (x + lever_radius * size);
            return .{ inner + fighter.idleWidth(scaled) / 2.0, y + scaled / 2.0, scaled };
        },
        .left => null,
    };
}

/// The lever's dust washer, its widest part.
const lever_radius: f64 = 26.0;

/// The layer indicator colour: Oryx's colour for the layer if set; with
/// Oryx key colours, the colour most of the layer's keys have; otherwise a
/// theme colour per layer. Null on the base layer.
fn layerColor(layout: *const Layout, layer: i32, theme: *const Theme) ?Color {
    if (layer == 0 or !layout.hasLayer(layer)) return null;
    if (layout.layer(layer).color) |color| return color;
    if (theme.oryx_colors) if (layout.layer(layer).key_color) |color| return color;
    const palette = [_]Color{ theme.blue, theme.magenta, theme.yellow, theme.green, theme.cyan, theme.red };
    return palette[@as(usize, @intCast(layer - 1)) % palette.len];
}

/// Arrow keys and vim's h/j/k/l, and which way each tilts the arcade lever
/// (y points down).
const arrows = [_]struct { u16, f64, f64 }{
    .{ c.KEY_LEFT, -1.0, 0.0 }, .{ c.KEY_RIGHT, 1.0, 0.0 }, .{ c.KEY_UP, 0.0, -1.0 }, .{ c.KEY_DOWN, 0.0, 1.0 },
    .{ c.KEY_H, -1.0, 0.0 },    .{ c.KEY_L, 1.0, 0.0 },     .{ c.KEY_K, 0.0, -1.0 },  .{ c.KEY_J, 0.0, 1.0 },
};

pub fn isArrow(code: u16) bool {
    for (arrows) |arrow| {
        if (arrow[0] == code) return true;
    }
    return false;
}

/// Whether any arrow (or h/j/k/l) is held, even two that cancel out.
pub fn anyArrowHeld(held: *const Held) bool {
    for (arrows) |arrow| {
        if (held.isDown(arrow[0])) return true;
    }
    return false;
}

/// The direction the held arrows (and h/j/k/l) point, each axis -1, 0 or 1;
/// y points down. Left plus h still counts once.
fn heldDirection(held: *const Held) [2]f64 {
    var dx: f64 = 0.0;
    var dy: f64 = 0.0;
    for (arrows) |arrow| {
        if (held.isDown(arrow[0])) {
            dx += arrow[1];
            dy += arrow[2];
        }
    }
    return .{ std.math.clamp(dx, -1.0, 1.0), std.math.clamp(dy, -1.0, 1.0) };
}

/// The held direction in fighting-game numpad notation: 5 is neutral, 6
/// right, 2 down, 3 down-right, and so on.
pub fn numpad(held: *const Held) u8 {
    const dx, const dy = heldDirection(held);
    return @intFromFloat(5.0 + dx - 3.0 * dy);
}

/// A Vewlix-style lever between the halves, below the layer dot: a ball top
/// on a shaft in a square gate, tilted toward the held arrows (two make a
/// diagonal). It pops up by growing in as `amount` rises.
fn drawLever(cr: *c.cairo_t, held: *const Held, amount: f64, theme: *const Theme, at: [3]f64) void {
    const dx, const dy = heldDirection(held);
    c.cairo_save(cr);
    c.cairo_translate(cr, at[0], at[1]);
    const grow = (0.6 + 0.4 * amount) * at[2];
    c.cairo_scale(cr, grow, grow);
    c.cairo_rectangle(cr, -32.0, -32.0, 64.0, 64.0);
    c.cairo_clip(cr);
    c.cairo_push_group(cr);
    // Drop the current point the last label left behind.
    c.cairo_new_path(cr);
    // Dust washer, with the square gate showing through.
    c.cairo_arc(cr, 0.0, 0.0, lever_radius, 0.0, 2.0 * pi);
    setColor(cr, theme.black, 0.85);
    c.cairo_fill_preserve(cr);
    setColor(cr, theme.dim, 0.8);
    c.cairo_set_line_width(cr, 1.2);
    c.cairo_stroke(cr);
    roundedRectangle(cr, -14.0, -14.0, 28.0, 28.0, 3.0);
    setColor(cr, theme.dim, 0.6);
    c.cairo_set_line_width(cr, 1.0);
    c.cairo_stroke(cr);
    // A square gate lets diagonals reach its corners.
    const bx = dx * 14.0;
    const by = dy * 14.0;
    c.cairo_move_to(cr, 0.0, 0.0);
    c.cairo_line_to(cr, bx, by);
    setColor(cr, theme.foreground, 0.55);
    c.cairo_set_line_width(cr, 7.0);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    c.cairo_stroke(cr);
    // Ball top: a glossy sphere lit from the top left.
    c.cairo_arc(cr, bx, by, 15.0, 0.0, 2.0 * pi);
    setColor(cr, theme.red, 1.0);
    c.cairo_fill_preserve(cr);
    const shine = c.cairo_pattern_create_radial(bx - 5.0, by - 6.0, 1.0, bx, by, 15.0);
    defer c.cairo_pattern_destroy(shine);
    c.cairo_pattern_add_color_stop_rgba(shine, 0.0, 1.0, 1.0, 1.0, 0.55);
    c.cairo_pattern_add_color_stop_rgba(shine, 0.45, 1.0, 1.0, 1.0, 0.0);
    c.cairo_pattern_add_color_stop_rgba(shine, 1.0, 0.0, 0.0, 0.0, 0.35);
    c.cairo_set_source(cr, shine);
    c.cairo_fill(cr);
    c.cairo_pop_group_to_source(cr);
    c.cairo_paint_with_alpha(cr, amount);
    c.cairo_restore(cr);
}

const modifiers = [_]struct { []const u8, u16, u16 }{
    .{ "CTRL", c.KEY_LEFTCTRL, c.KEY_RIGHTCTRL },
    .{ "SHIFT", c.KEY_LEFTSHIFT, c.KEY_RIGHTSHIFT },
    .{ "ALT", c.KEY_LEFTALT, c.KEY_RIGHTALT },
    .{ "META", c.KEY_LEFTMETA, c.KEY_RIGHTMETA },
};

pub fn isModifier(code: u16) bool {
    for (modifiers) |modifier| {
        if (code == modifier[1] or code == modifier[2]) return true;
    }
    return false;
}

/// Header chips that light up while a modifier is held: centred, or ending
/// at `right_edge` when given.
fn drawModifiers(cr: *c.cairo_t, held: *const Held, theme: *const Theme, right_edge: ?f64, style: Style) void {
    const chip_width: f64 = 50.0;
    const gap: f64 = 8.0;
    const total = chip_width * 4.0 + gap * 3.0;
    var x = if (right_edge) |edge| edge - total else (canvas_width - total) / 2.0;
    headerFont(cr, style, c.CAIRO_FONT_WEIGHT_BOLD, "CTRL");
    c.cairo_set_font_size(cr, 9.0);
    for (modifiers, 0..) |modifier, index| {
        const name, const left, const right = modifier;
        const active = held.isDown(left) or held.isDown(right);
        if (style == .nocturne) {
            nocturne.drawLifeBar(cr, .{ .x = x, .y = 18.0, .width = chip_width, .height = 19.0 }, active, theme);
        } else if (style == .grimoire) {
            keyface.crookedBox(cr, x, 19.0, chip_width, 17.0, index);
        } else if (style == .overdrive) {
            // Slanted, like life bars.
            c.cairo_new_sub_path(cr);
            for ([_][2]f64{ .{ 5.0, 19.0 }, .{ chip_width, 19.0 }, .{ chip_width - 5.0, 36.0 }, .{ 0.0, 36.0 } }) |point| c.cairo_line_to(cr, x + point[0], point[1]);
            c.cairo_close_path(cr);
        } else {
            roundedRectangle(cr, x, 19.0, chip_width, 17.0, 8.5);
        }
        if (style == .nocturne) {
            // Drawn already.
        } else if (active) {
            setColor(cr, theme.cyan, 0.96);
            c.cairo_fill(cr);
        } else {
            setColor(cr, if (style == .grimoire) theme.yellow else theme.dim, 0.5);
            c.cairo_set_line_width(cr, 1.0);
            c.cairo_stroke(cr);
        }
        const extents = keyface.textExtents(cr, name);
        c.cairo_move_to(cr, x + (chip_width - extents.width) / 2.0 - extents.x_bearing, 31.0);
        if (active) {
            setColor(cr, if (style == .nocturne) theme.black else theme.background, 1.0);
        } else {
            setColor(cr, theme.foreground, 0.45);
        }
        keyface.showText(cr, name);
        x += chip_width + gap;
    }
}

/// Liquid's lit keys: those pressed next to each other as one drop.
fn drawDrops(cr: *c.cairo_t, frame: *const Frame, lit: []const LitKey) void {
    const theme = frame.theme;
    const highlights = &frame.highlights;
    var drawn: [76]bool = @splat(false);
    for (lit, 0..) |first, start| {
        if (drawn[start]) continue;
        // Everything it touches, then everything those touch.
        var together: [76]usize = undefined;
        together[0] = start;
        drawn[start] = true;
        var count: usize = 1;
        var at: usize = 0;
        while (first.pressed and at < count) : (at += 1) {
            for (lit, 0..) |other, index| {
                if (drawn[index] or !other.pressed or !liquid.touching(lit[together[at]].shape, other.shape)) continue;
                together[count] = index;
                drawn[index] = true;
                count += 1;
            }
        }
        var drops: [76]liquid.Drop = undefined;
        for (together[0..count], drops[0..count]) |index, *drop| {
            const entry = lit[index];
            drop.* = keyface.liquidDrop(entry.shape, frame.layout.key(frame.layer, entry.shape.index), theme);
            drop.filled = entry.intensity;
            drop.strength = entry.intensity;
            for (highlights.ripples) |slot| {
                const press = slot orelse continue;
                if (press.key == entry.shape.index) drop.spread = @min(drop.spread, liquid.spreadAt(highlights.now.since(press.at).secs()));
            }
        }
        // In ghost mode there is no idle glass under them.
        liquid.draw(cr, drops[0..count], frame.ghost != .off, if (frame.ghost != .off) @min(1.0, first.intensity * 1.5) else 1.0);
    }
    for (lit) |entry| {
        const key = frame.layout.key(frame.layer, entry.shape.index);
        if (entry.intensity >= 1.0) {
            keyface.drawPressedLabels(cr, entry.shape, key, theme, .liquid);
            continue;
        }
        c.cairo_save(cr);
        clipAround(cr, entry.shape);
        c.cairo_push_group(cr);
        keyface.drawPressedLabels(cr, entry.shape, key, theme, .liquid);
        c.cairo_pop_group_to_source(cr);
        c.cairo_paint_with_alpha(cr, entry.intensity);
        c.cairo_restore(cr);
    }
}

/// A released grimoire key's dying ember. In ghost mode there is no unlit key
/// under it, so its slot is drawn too, and all of it fades away at the end.
fn drawEmber(cr: *c.cairo_t, shape: KeyShape, key: *const Key, heat: f64, theme: *const Theme, ghost: keyface.Ghost) void {
    if (ghost == .off) return keyface.drawDyingEmber(cr, shape, key, heat, theme);
    c.cairo_save(cr);
    clipAround(cr, shape);
    c.cairo_push_group(cr);
    keyface.drawKeyFace(cr, shape, key, false, theme, .grimoire);
    keyface.drawDyingEmber(cr, shape, key, heat, theme);
    c.cairo_pop_group_to_source(cr);
    c.cairo_paint_with_alpha(cr, @min(heat * 2.0, 1.0));
    c.cairo_restore(cr);
}

/// A key on the board: unlit, with its lit face over it at `intensity`.
fn drawKey(cr: *c.cairo_t, shape: KeyShape, key: *const Key, intensity: f64, theme: *const Theme, style: Style, ghost: keyface.Ghost) void {
    if (intensity < 1.0 and ghost == .off) keyface.drawKeyFace(cr, shape, key, false, theme, style);
    if (style == .grimoire and intensity > 0.0 and intensity < 1.0) return drawEmber(cr, shape, key, intensity, theme, ghost);
    if (intensity > 0.0) drawFaceAt(cr, shape, key, true, intensity, theme, style);
}

/// Clips to a box around a key, glow included. Groups are as big as the
/// clip, so this keeps per-key groups small instead of canvas-sized.
fn clipAround(cr: *c.cairo_t, shape: KeyShape) void {
    const bounds = shapeBounds(shape);
    c.cairo_rectangle(cr, bounds.x, bounds.y, bounds.width, bounds.height);
    c.cairo_clip(cr);
}

test "in ghost mode an idle board is empty in every style, and a press isn't" {
    var layout = try Layout.placeholder(std.testing.allocator, .moonlander);
    defer layout.deinit();
    const theme: Theme = .{};
    const held: Held = .{};
    const released: Released = .{};
    for (std.enums.values(Style)) |style| {
        for ([_]bool{ false, true }) |press| {
            var keys: KeySet = .empty;
            if (press) keys.set(9);
            var cache: ?BoardCache = null;
            defer if (cache) |*built| built.deinit();
            const frame: Frame = .{
                .view = .full,
                .style = style,
                .layout = &layout,
                .layer = 0,
                .highlights = .{ .output_codes = &held, .physical_keys = &keys, .released = &released, .linger = .ms(150), .now = .{ .ns = 0 } },
                .status = "",
                .theme = &theme,
                .show_header = false,
                .filter = .none,
                .ghost = .original,
                .lever = 0.0,
                .cache = &cache,
                .generation = 0,
                .fighter = null,
                .history = null,
            };
            const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 400, 200).?;
            defer c.cairo_surface_destroy(surface);
            const cr = c.cairo_create(surface).?;
            render(cr, .{ 400, 200 }, &frame);
            c.cairo_destroy(cr);
            c.cairo_surface_flush(surface);
            const size: usize = @intCast(c.cairo_image_surface_get_stride(surface) * 200);
            const empty = std.mem.allEqual(u8, c.cairo_image_surface_get_data(surface)[0..size], 0);
            try std.testing.expectEqual(!press, empty);
        }
    }
}

test "a layer's name covers no key on any board, split or not" {
    for (Board.all) |board| {
        for ([_]View{ .full, .left, .right }) |view| for ([_]Style{ .classic, .arcade }) |style| {
            const box = areaBox(view, board, style);
            for (shapes(board)) |key| {
                // Its rules are the widest part: 22 either side of the middle.
                const middle = box.y + box.height / 2.0;
                const sin, const cos = sinCos(key.angle);
                for ([_][2]f64{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 }, .{ 0, 0 } }) |corner| {
                    const dx = corner[0] * key.width / 2.0;
                    const dy = corner[1] * key.height / 2.0;
                    const x = key.x + key.width / 2.0 + dx * cos - dy * sin;
                    const y = key.y + key.height / 2.0 + dx * sin + dy * cos;
                    try std.testing.expect(x < box.x or x > box.x + box.width or y < middle - 25.0 or y > middle + 25.0);
                }
            }
        };
    }
}

test "the moonlander's right meta sits below and left of its backspace" {
    const keys = shapes(.moonlander);
    try std.testing.expect(keys[69].y > keys[71].y);
    try std.testing.expect(keys[69].x < keys[71].x);
}

test "macro highlights don't leak to the keys they generate" {
    var keys: KeySet = .empty;
    keys.set(16);
    var outputs: Held = .{};
    outputs.counts[c.KEY_LEFTCTRL] = 1;
    outputs.counts[c.KEY_B] = 1;
    outputs.counts[c.KEY_MINUS] = 1;
    const released: Released = .{};
    const highlights: Highlights = .{
        .output_codes = &outputs,
        .physical_keys = &keys,
        .released = &released,
        .linger = .ms(150),
        .now = .{ .ns = 0 },
    };
    try std.testing.expectEqual(@as(f64, 1.0), highlights.intensity(16, &.{}));
    for ([_]struct { usize, u16 }{ .{ 27, c.KEY_LEFTCTRL }, .{ 26, c.KEY_B }, .{ 70, c.KEY_B }, .{ 20, c.KEY_MINUS } }) |pair| {
        try std.testing.expectEqual(@as(f64, 0.0), highlights.intensity(pair[0], &.{pair[1]}));
    }
}

test "every board's shapes hold each position once" {
    for (Board.all) |board| {
        for (shapes(board), 0..) |shape, index| try std.testing.expectEqual(index, shape.index);
    }
}
