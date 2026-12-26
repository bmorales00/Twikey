//! Filters over the finished picture of the board (`filter = …`): CRT is
//! drawn with Cairo in render.zig; the others work on its pixels here.
//!
//! Every filter is a function of the picture and absolute device pixel
//! positions, so filtering a small box afresh gives the same pixels as
//! filtering the whole board: render.zig caches the filtered idle board and
//! filters only the boxes around what changes, each with `reach` to spare.

const std = @import("std");

pub const Filter = enum {
    none,
    /// Scanlines, bloom, colour fringing and a vignette (render.zig).
    crt,
    /// The screen of a modern game that plays old: fine scanlines, a slight
    /// bulge, and red and blue drifting apart towards the edges.
    @"crt-ingame",
    /// A soft halo of light around everything drawn.
    glow,
    /// Comic-print dots in flat areas; outlines and labels stay sharp.
    halftone,
    /// Black ink on white paper, with screentone for mid-tones.
    manga,
    /// Holographic foil: rainbow metal with a sheen and sparkle.
    foil,
    /// A short burst of glitches on each key press.
    glitch,

    /// "none, crt, …", for messages.
    pub const names = blk: {
        const all = @typeInfo(Filter).@"enum".field_names;
        var list: []const u8 = all[0];
        for (all[1..]) |name| list = list ++ ", " ++ name;
        break :blk list;
    };

    /// How far, in device pixels, a pixel's result depends on its
    /// neighbours: a box filtered afresh is drawn this far around it.
    pub fn reach(filter: Filter) f64 {
        return switch (filter) {
            .none, .glitch => 0.0,
            .crt => 12.0,
            .@"crt-ingame" => bulge_most + drift_most + 3.0 * @as(f64, ingame_blur) + 2.0,
            .glow => 3.0 * @as(f64, glow_wide) + 2.0,
            .halftone => 3.0 * @as(f64, halftone_blur) + halftone_cell + 4.0,
            .manga => 3.0 * @as(f64, manga_blur) + 4.0,
            .foil => 2.0,
        };
    }

    /// Whether the idle board is kept filtered: glitch leaves it as it is
    /// between bursts.
    pub fn cached(filter: Filter) bool {
        return filter != .none and filter != .glitch;
    }
};

/// A glitch burst: `amount` 1 at a press, fading to 0; `seed` picks the
/// pattern, a new one every few frames so it flickers.
pub const Burst = struct { amount: f64 = 0.0, seed: u64 = 0 };

/// How long a glitch burst lasts, in seconds, and how often its pattern
/// changes.
pub const burst_life: f64 = 0.25;
pub const burst_step: f64 = 0.04;

/// The burst `age` seconds after a press, numbered `press`.
pub fn burstAt(age: f64, press: u64) Burst {
    if (age < 0.0 or age >= burst_life) return .{};
    const left = 1.0 - age / burst_life;
    const step: u64 = @intFromFloat(age / burst_step);
    return .{ .amount = left * @sqrt(left), .seed = press *% 0x9E3779B97F4A7C15 +% step };
}

/// Pixels to filter in place: Cairo's ARGB32 (premultiplied, native
/// endian), `stride` pixels a row. The first pixel is at device pixel
/// (`x`, `y`); the board covers `board` (x, y, width, height) in device
/// pixels.
pub const Pixels = struct {
    data: []u32,
    width: usize,
    height: usize,
    stride: usize,
    x: f64,
    y: f64,
    board: [4]f64,
};

/// Filters `pixels` with `filter` (not crt or none). Without memory for the
/// work, the pixels stay as they are.
pub fn apply(gpa: std.mem.Allocator, filter: Filter, pixels: Pixels, burst: Burst) void {
    var image = Image.read(gpa, pixels) catch return;
    defer image.deinit();
    (switch (filter) {
        .none, .crt => {},
        .@"crt-ingame" => crtInGame(&image),
        .glow => glow(&image),
        .halftone => halftone(&image),
        .manga => manga(&image),
        .foil => foil(&image),
        .glitch => glitch(&image, burst),
    }) catch return;
    image.write(pixels);
}

/// Premultiplied colour, 0 to 1.
const Rgba = @Vector(4, f32);

/// The pixels as premultiplied floats, with room for scratch planes.
const Image = struct {
    gpa: std.mem.Allocator,
    px: []Rgba,
    width: usize,
    height: usize,
    /// Device pixel position of the first pixel, and the board's rectangle.
    x: f32,
    y: f32,
    board: [4]f32,

    fn read(gpa: std.mem.Allocator, pixels: Pixels) !Image {
        const px = try gpa.alloc(Rgba, pixels.width * pixels.height);
        for (0..pixels.height) |row| {
            for (0..pixels.width) |column| {
                const value = pixels.data[row * pixels.stride + column];
                px[row * pixels.width + column] = .{
                    @as(f32, @floatFromInt((value >> 16) & 0xff)) / 255.0,
                    @as(f32, @floatFromInt((value >> 8) & 0xff)) / 255.0,
                    @as(f32, @floatFromInt(value & 0xff)) / 255.0,
                    @as(f32, @floatFromInt(value >> 24)) / 255.0,
                };
            }
        }
        return .{
            .gpa = gpa,
            .px = px,
            .width = pixels.width,
            .height = pixels.height,
            .x = @floatCast(pixels.x),
            .y = @floatCast(pixels.y),
            .board = .{ @floatCast(pixels.board[0]), @floatCast(pixels.board[1]), @floatCast(pixels.board[2]), @floatCast(pixels.board[3]) },
        };
    }

    fn write(image: *const Image, pixels: Pixels) void {
        for (0..image.height) |row| {
            for (0..image.width) |column| {
                const p = std.math.clamp(image.px[row * image.width + column], @as(Rgba, @splat(0.0)), @as(Rgba, @splat(1.0)));
                const a = p[3];
                // Premultiplied: no channel above the alpha.
                const byte = struct {
                    fn of(value: f32) u32 {
                        return @intFromFloat(@round(value * 255.0));
                    }
                }.of;
                pixels.data[row * pixels.stride + column] = (byte(a) << 24) | (byte(@min(p[0], a)) << 16) | (byte(@min(p[1], a)) << 8) | byte(@min(p[2], a));
            }
        }
    }

    fn deinit(image: *Image) void {
        image.gpa.free(image.px);
    }

    fn plane(image: *const Image) ![]f32 {
        return image.gpa.alloc(f32, image.px.len);
    }

    /// Device pixel centre of pixel (column, row).
    fn at(image: *const Image, column: usize, row: usize) [2]f32 {
        return .{ image.x + @as(f32, @floatFromInt(column)) + 0.5, image.y + @as(f32, @floatFromInt(row)) + 0.5 };
    }
};

/// The straight (not premultiplied) colour of `p`.
fn straight(p: Rgba) [3]f32 {
    if (p[3] <= 0.0) return .{ 0.0, 0.0, 0.0 };
    return .{ p[0] / p[3], p[1] / p[3], p[2] / p[3] };
}

fn luminance(rgb: [3]f32) f32 {
    return rgb[0] * 0.3 + rgb[1] * 0.59 + rgb[2] * 0.11;
}

fn brightest(rgb: [3]f32) f32 {
    return @max(rgb[0], rgb[1], rgb[2]);
}

fn clamp01(value: f32) f32 {
    return std.math.clamp(value, 0.0, 1.0);
}

/// Blurs `values` (a `width` × `height` grid of T, f32 or Rgba) with
/// `passes` box passes of `radius` each way (three come close to a
/// Gaussian). Outside the grid counts as zero.
fn blur(comptime T: type, gpa: std.mem.Allocator, values: []T, width: usize, height: usize, radius: usize, passes: usize) !void {
    if (radius == 0) return;
    const source = try gpa.alloc(T, values.len);
    defer gpa.free(source);
    const sums = try gpa.alloc(T, width);
    defer gpa.free(sums);
    const zero: T = if (T == f32) 0.0 else @splat(0.0);
    const scale: T = if (T == f32) 1.0 / @as(f32, @floatFromInt(radius * 2 + 1)) else @splat(1.0 / @as(f32, @floatFromInt(radius * 2 + 1)));
    for (0..passes) |_| {
        @memcpy(source, values);
        // Along each row: a running sum over 2·radius+1 values.
        for (0..height) |row| {
            const line = source[row * width ..][0..width];
            const out = values[row * width ..][0..width];
            var sum: T = zero;
            for (line[0..@min(radius, width)]) |value| sum += value;
            for (0..width) |i| {
                if (i + radius < width) sum += line[i + radius];
                out[i] = sum * scale;
                if (i >= radius) sum -= line[i - radius];
            }
        }
        // Down the columns, a whole row at a time so memory is read in order.
        @memcpy(source, values);
        @memset(sums, zero);
        for (0..@min(radius, height)) |row| {
            for (sums, source[row * width ..][0..width]) |*sum, value| sum.* += value;
        }
        for (0..height) |row| {
            if (row + radius < height) {
                for (sums, source[(row + radius) * width ..][0..width]) |*sum, value| sum.* += value;
            }
            for (values[row * width ..][0..width], sums) |*out, sum| out.* = sum * scale;
            if (row >= radius) {
                for (sums, source[(row - radius) * width ..][0..width]) |*sum, value| sum.* -= value;
            }
        }
    }
}

/// The largest of each value's 3 × 3 neighbourhood: across, then down.
fn dilate(gpa: std.mem.Allocator, values: []f32, width: usize, height: usize) !void {
    const source = try gpa.dupe(f32, values);
    defer gpa.free(source);
    for (0..height) |row| {
        const line = source[row * width ..][0..width];
        for (values[row * width ..][0..width], 0..) |*out, i| {
            out.* = @max(line[i], if (i > 0) line[i - 1] else 0.0, if (i + 1 < width) line[i + 1] else 0.0);
        }
    }
    @memcpy(source, values);
    for (0..height) |row| {
        const above = if (row > 0) source[(row - 1) * width ..][0..width] else null;
        const below = if (row + 1 < height) source[(row + 1) * width ..][0..width] else null;
        for (values[row * width ..][0..width], source[row * width ..][0..width], 0..) |*out, value, i| {
            out.* = @max(value, if (above) |line| line[i] else 0.0, if (below) |line| line[i] else 0.0);
        }
    }
}

/// How steeply `values` change at each point (central differences).
fn slope(gpa: std.mem.Allocator, values: []const f32, width: usize, height: usize) ![]f32 {
    const out = try gpa.alloc(f32, values.len);
    for (0..height) |row| {
        for (0..width) |column| {
            const get = struct {
                fn of(v: []const f32, w: usize, h: usize, r: usize, col: usize, dr: isize, dc: isize) f32 {
                    const rr = std.math.clamp(@as(isize, @intCast(r)) + dr, 0, @as(isize, @intCast(h - 1)));
                    const cc = std.math.clamp(@as(isize, @intCast(col)) + dc, 0, @as(isize, @intCast(w - 1)));
                    return v[@as(usize, @intCast(rr)) * w + @as(usize, @intCast(cc))];
                }
            }.of;
            const gx = (get(values, width, height, row, column, 0, 1) - get(values, width, height, row, column, 0, -1)) / 2.0;
            const gy = (get(values, width, height, row, column, 1, 0) - get(values, width, height, row, column, -1, 0)) / 2.0;
            out[row * width + column] = @sqrt(gx * gx + gy * gy);
        }
    }
    return out;
}

// Glow: everything drawn lit from within, its light spread wide and near,
// laid over the picture with "screen" so colours brighten without clipping.

const glow_wide = 10;
const glow_near = 4;

fn glow(image: *Image) !void {
    const gpa = image.gpa;
    const wide = try gpa.alloc(Rgba, image.px.len);
    defer gpa.free(wide);
    for (image.px, wide) |p, *light| {
        // Faint (see-through) parts count as more opaque, so styles like
        // ghost glow too; brighter parts more.
        const rgb = straight(p);
        const opacity = @sqrt(p[3]);
        const strength = @min(1.0, 0.35 + brightest(rgb)) * opacity;
        light.* = .{ rgb[0] * strength, rgb[1] * strength, rgb[2] * strength, strength };
    }
    const near = try gpa.dupe(Rgba, wide);
    defer gpa.free(near);
    try blur(Rgba, gpa, wide, image.width, image.height, glow_wide, 3);
    try blur(Rgba, gpa, near, image.width, image.height, glow_near, 3);
    const one: Rgba = @splat(1.0);
    for (image.px, wide, near) |*p, far, close| {
        // Light spills outwards: deep inside something bright (at its edge
        // half the light around is its own) it would only wash out a pressed
        // key's dark label.
        const inside = std.math.clamp((close[3] - 0.5) / 0.35, 0.0, 1.0);
        const strength: Rgba = @splat(0.9 * (1.0 - 0.8 * inside));
        const halo = std.math.clamp((far * @as(Rgba, @splat(1.1)) + close * @as(Rgba, @splat(0.7))) * strength, @as(Rgba, @splat(0.0)), one);
        p.* = one - (one - p.*) * (one - halo);
    }
}

// Halftone: dots on a 45° grid, each sized by the brightness under it and
// in its colour; near edges (outlines, labels) the picture stays as it is.

const halftone_cell: f32 = 6.0;
const halftone_blur = 3;

fn halftone(image: *Image) !void {
    const gpa = image.gpa;
    const smooth = try gpa.dupe(Rgba, image.px);
    defer gpa.free(smooth);
    try blur(Rgba, gpa, smooth, image.width, image.height, halftone_blur, 3);
    const edges = try edgeMask(image);
    defer gpa.free(edges);
    const root_half: f32 = std.math.sqrt1_2;
    for (0..image.height) |row| {
        for (0..image.width) |column| {
            const xy = image.at(column, row);
            // The nearest grid point, in the grid's rotated units.
            const u = (xy[0] + xy[1]) * root_half / halftone_cell;
            const v = (xy[1] - xy[0]) * root_half / halftone_cell;
            const ru = @round(u);
            const rv = @round(v);
            const distance = std.math.hypot(u - ru, v - rv) * halftone_cell;
            const centre_x = (ru - rv) * halftone_cell * root_half;
            const centre_y = (ru + rv) * halftone_cell * root_half;
            const sx = std.math.clamp(@as(isize, @intFromFloat(@floor(centre_x - image.x))), 0, @as(isize, @intCast(image.width - 1)));
            const sy = std.math.clamp(@as(isize, @intFromFloat(@floor(centre_y - image.y))), 0, @as(isize, @intCast(image.height - 1)));
            const sample = smooth[@as(usize, @intCast(sy)) * image.width + @as(usize, @intCast(sx))];
            var dot: Rgba = @splat(0.0);
            if (sample[3] >= 0.03) {
                const rgb = straight(sample);
                const radius = halftone_cell * 0.62 * @sqrt(clamp01(sample[3] * (0.35 + 0.65 * luminance(rgb))));
                const cover = clamp01(radius - distance + 0.5);
                if (radius >= 0.4 and cover > 0.0) {
                    dot = .{ clamp01(rgb[0] * 1.1) * cover, clamp01(rgb[1] * 1.1) * cover, clamp01(rgb[2] * 1.1) * cover, cover };
                }
            }
            const index = row * image.width + column;
            const keep: Rgba = @splat(edges[index]);
            image.px[index] = dot * (@as(Rgba, @splat(1.0)) - keep) + image.px[index] * keep;
        }
    }
}

/// 1 on and around edges of colour or opacity, 0 in flat areas.
fn edgeMask(image: *const Image) ![]f32 {
    const gpa = image.gpa;
    const shade = try image.plane();
    defer gpa.free(shade);
    for (image.px, shade) |p, *value| value.* = p[0] * 0.3 + p[1] * 0.59 + p[2] * 0.11 + p[3] * 0.2;
    const edges = try slope(gpa, shade, image.width, image.height);
    for (edges) |*value| value.* = clamp01(value.* * 16.0);
    try dilate(gpa, edges, image.width, image.height);
    try blur(f32, gpa, edges, image.width, image.height, 1, 1);
    return edges;
}

// Manga: tones from the brightest channel (light labels become ink, dark
// fills paper), solid ink at edges, screentone in flat mid-tones, and ink
// lines around every shape.

const manga_cell: f32 = 4.0;
const manga_blur = 2;
const paper: [3]f32 = .{ 0.96, 0.95, 0.92 };
const ink: f32 = 0.06;

fn manga(image: *Image) !void {
    const gpa = image.gpa;
    const count = image.px.len;
    // Tone: 1 paper, 0 solid ink.
    const tone = try image.plane();
    defer gpa.free(tone);
    const lit = try image.plane();
    defer gpa.free(lit);
    const solid = try image.plane();
    defer gpa.free(solid);
    for (image.px, tone, lit, solid) |p, *t, *l, *s| {
        const bright = brightest(straight(p));
        t.* = clamp01((1.0 - bright - 0.15) / 0.7);
        l.* = bright * p[3];
        s.* = if (p[3] > 0.04) 1.0 else 0.0;
    }
    // Ink what is darker (on paper) than its surroundings near edges, so
    // letters become ink and the fill around them paper, or the reverse.
    const local = try gpa.dupe(f32, tone);
    defer gpa.free(local);
    try blur(f32, gpa, local, image.width, image.height, manga_blur, 3);
    const near = try slope(gpa, lit, image.width, image.height);
    defer gpa.free(near);
    for (near) |*value| value.* = clamp01(value.* * 8.0);
    try dilate(gpa, near, image.width, image.height);
    // Lines around shapes: where opacity turns from nothing to something.
    try blur(f32, gpa, solid, image.width, image.height, 1, 1);
    const lines = try slope(gpa, solid, image.width, image.height);
    defer gpa.free(lines);
    for (lines) |*value| value.* = clamp01((value.* - 0.05) / 0.1);
    try dilate(gpa, lines, image.width, image.height);
    try blur(f32, gpa, lines, image.width, image.height, 1, 1);

    const root_half: f32 = std.math.sqrt1_2;
    for (0..count) |index| {
        const xy = image.at(index % image.width, index / image.width);
        const t = tone[index];
        const u = (xy[0] + xy[1]) * root_half / manga_cell;
        const v = (xy[1] - xy[0]) * root_half / manga_cell;
        const dots = std.math.hypot(u - @round(u), v - @round(v)) / root_half;
        const flat: f32 = if (t < 0.42) 1.0 else if (t > 0.82) 0.0 else if (dots < 1.0 - t) 1.0 else 0.0;
        const edge: f32 = if (t < local[index] - 0.04 or t < 0.42) 1.0 else 0.0;
        const n = clamp01(near[index] * 2.0);
        const inked = @max(flat * (1.0 - n) + edge * n, lines[index]);
        const page = 1.0 - inked;
        // Paper is opaque: anything drawn, even faintly, becomes a page.
        const alpha = @max(clamp01((image.px[index][3] - 0.04) / 0.16), lines[index]);
        image.px[index] = .{
            (page * paper[0] + inked * ink) * alpha,
            (page * paper[1] + inked * ink) * alpha,
            (page * paper[2] + inked * ink) * alpha,
            alpha,
        };
    }
}

// Foil: silver with rainbow bands running diagonally across the board,
// shifting with brightness as foil catches the light, a sheen and sparkle.

/// How far, in device pixels, the bulge moves a corner at most, and how far
/// red and blue drift from green there; and the radius of the light bleed.
const bulge_most = 8.0;
const drift_most = 1.4;
const ingame_blur = 2;

/// Curves the picture like a slightly bulging screen, splits its red and
/// blue towards the edges, bleeds a little light, and lays fine scanlines
/// over it. Green carries most of a letter's brightness and stays put, so
/// labels stay sharp.
fn crtInGame(image: *Image) !void {
    const gpa = image.gpa;
    const source = try gpa.dupe(Rgba, image.px);
    defer gpa.free(source);
    const light = try gpa.dupe(Rgba, image.px);
    defer gpa.free(light);
    try blur(Rgba, gpa, light, image.width, image.height, ingame_blur, 3);

    const half_width = image.board[2] / 2.0;
    const half_height = image.board[3] / 2.0;
    const middle_x = image.board[0] + half_width;
    const middle_y = image.board[1] + half_height;
    // At a corner `out` is 2, so this is the corner's shift along the longer
    // side, kept small on big overlays.
    const bulge = @min(0.011, bulge_most / (2.0 * std.math.hypot(half_width, half_height)));
    // Lines three pixels apart: one dark, one half so.
    const lines = [3]f32{ 1.18, 1.04, 0.8 };
    for (0..image.height) |row| {
        for (0..image.width) |column| {
            const xy = image.at(column, row);
            // From the middle, -1 to 1 each way.
            const across = (xy[0] - middle_x) / half_width;
            const down = (xy[1] - middle_y) / half_height;
            const out = across * across + down * down;
            // Whole pixels, so letters and thin lines step instead of blurring.
            const x = @as(i32, @intCast(column)) + @as(i32, @intFromFloat(@round(across * half_width * bulge * out)));
            const y = @as(i32, @intCast(row)) + @as(i32, @intFromFloat(@round(down * half_height * bulge * out)));
            const drift = drift_most / 2.0 * out / @max(@sqrt(out), 0.001);
            const drift_x = drift * across / @sqrt(2.0);
            const drift_y = drift * down / @sqrt(2.0);
            const green = sampleAt(image, source, x, y, 0.0, 0.0);
            const red = sampleAt(image, source, x, y, drift_x, drift_y);
            const blue = sampleAt(image, source, x, y, -drift_x, -drift_y);
            const bleed = sampleAt(image, light, x, y, 0.0, 0.0);
            const line = lines[@as(usize, @intFromFloat(@floor(xy[1]))) % 3];
            const shade = line * (1.0 - 0.09 * out);
            const split: Rgba = .{ red[0], green[1], blue[2], green[3] };
            var result: Rgba = undefined;
            inline for (0..4) |channel| {
                const lit = 1.0 - (1.0 - split[channel]) * (1.0 - 0.16 * bleed[channel]);
                result[channel] = clamp01(if (channel == 3) lit else lit * shade);
            }
            // Premultiplied: a fringe past the shape's edge needs some alpha.
            result[3] = @max(result[3], @max(result[0], @max(result[1], result[2])));
            image.px[row * image.width + column] = result;
        }
    }
}

/// `plane` at (`dx`, `dy`) from a pixel, blending the four pixels around that
/// point; nothing outside.
fn sampleAt(image: *const Image, plane: []const Rgba, x: i32, y: i32, dx: f32, dy: f32) Rgba {
    const left = x + @as(i32, @intFromFloat(@floor(dx)));
    const top = y + @as(i32, @intFromFloat(@floor(dy)));
    const fx = dx - @floor(dx);
    const fy = dy - @floor(dy);
    var sum: Rgba = @splat(0.0);
    for ([_]f32{ (1.0 - fx) * (1.0 - fy), fx * (1.0 - fy), (1.0 - fx) * fy, fx * fy }, 0..) |weight, corner| {
        if (weight <= 0.0) continue;
        const px = left + @as(i32, @intCast(corner % 2));
        const py = top + @as(i32, @intCast(corner / 2));
        if (px < 0 or py < 0 or px >= image.width or py >= image.height) continue;
        sum += plane[@as(usize, @intCast(py)) * image.width + @as(usize, @intCast(px))] * @as(Rgba, @splat(weight));
    }
    return sum;
}

fn foil(image: *Image) !void {
    const span = image.board[2] + image.board[3];
    for (0..image.height) |row| {
        for (0..image.width) |column| {
            const index = row * image.width + column;
            const p = image.px[index];
            if (p[3] <= 0.0) continue;
            const xy = image.at(column, row);
            const x = xy[0] - image.board[0];
            const y = xy[1] - image.board[1];
            const lum = brightest(straight(p));
            const wave = 0.06 * @sin(x / 19.0) + 0.05 * @sin(y / 13.0 + x / 41.0);
            const hue = @mod((x + y) / span * 2.2 + wave + lum * 0.9, 1.0);
            const rainbow = hsv(hue, 0.35 + 0.35 * lum);
            const silver: [3]f32 = .{ 0.78, 0.80, 0.84 };
            const shade = 0.22 + 0.9 * lum;
            const d = (x * 0.8 - y - image.board[2] * 0.25) / (image.board[2] * 0.07);
            const sheen = @exp(-d * d) * 0.7 * shade;
            const glint = sparkle(xy[0], xy[1]) * lum * lum;
            var out: Rgba = undefined;
            inline for (0..3) |channel| {
                const metal = (silver[channel] * 0.45 + rainbow[channel] * 0.55) * shade;
                out[channel] = clamp01(1.0 - (1.0 - metal) * (1.0 - sheen) + glint) * p[3];
            }
            out[3] = p[3];
            image.px[index] = out;
        }
    }
}

/// A colour of full value from `hue` (0 to 1) and `saturation`.
fn hsv(hue: f32, saturation: f32) [3]f32 {
    const sector = hue * 6.0;
    const f = sector - @floor(sector);
    const p = 1.0 - saturation;
    const q = 1.0 - f * saturation;
    const t = 1.0 - (1.0 - f) * saturation;
    return switch (@as(u32, @intFromFloat(@floor(sector))) % 6) {
        0 => .{ 1.0, t, p },
        1 => .{ q, 1.0, p },
        2 => .{ p, 1.0, t },
        3 => .{ p, q, 1.0 },
        4 => .{ t, p, 1.0 },
        else => .{ 1.0, p, q },
    };
}

/// Sparse glints fixed to device pixels: a few points and their neighbours.
fn sparkle(x: f32, y: f32) f32 {
    const point = struct {
        fn of(px: i64, py: i64) f32 {
            var h: u64 = @bitCast(px *% 73856093 ^ py *% 19349663);
            h ^= h >> 33;
            h *%= 0xff51afd7ed558ccd;
            h ^= h >> 33;
            return if (h % 10000 >= 9965) 1.0 else 0.0;
        }
    }.of;
    const px: i64 = @intFromFloat(@floor(x));
    const py: i64 = @intFromFloat(@floor(y));
    const around = point(px - 1, py) + point(px + 1, py) + point(px, py - 1) + point(px, py + 1);
    return point(px, py) * 1.2 + around * 0.45;
}

// Glitch: a burst on each press. The colour channels split apart, bands of
// rows slide sideways (some left in one channel), and a few blocks flip.

fn glitch(image: *Image, burst: Burst) !void {
    if (burst.amount <= 0.0) return;
    const gpa = image.gpa;
    const amount: f32 = @floatCast(burst.amount);
    const width = image.width;
    const source = try gpa.dupe(Rgba, image.px);
    defer gpa.free(source);
    // Channel split: red from the right, blue from the left.
    const split: usize = @intFromFloat(@round(6.0 * amount));
    for (0..image.height) |row| {
        for (0..width) |column| {
            const index = row * width + column;
            const red = if (column + split < width) source[index + split] else @as(Rgba, @splat(0.0));
            const blue = if (column >= split) source[index - split] else @as(Rgba, @splat(0.0));
            const p = source[index];
            image.px[index] = .{ red[0], p[1], blue[2], @max(p[3], red[3], blue[3]) };
        }
    }
    var prng = std.Random.DefaultPrng.init(burst.seed);
    const random = prng.random();
    const row_copy = try gpa.alloc(Rgba, width);
    defer gpa.free(row_copy);
    var top: usize = 0;
    while (top < image.height) {
        const band = random.intRangeAtMost(usize, 4, 28);
        if (random.float(f32) < 0.35 * amount) {
            const shift: isize = @intFromFloat(@round(random.floatNorm(f32) * 22.0 * amount));
            const single_channel = random.float(f32) < 0.3;
            const keep = random.uintLessThan(usize, 3);
            for (top..@min(top + band, image.height)) |row| {
                const line = image.px[row * width ..][0..width];
                @memcpy(row_copy, line);
                for (line, 0..) |*p, column| {
                    const from = @as(isize, @intCast(column)) - shift;
                    p.* = if (from >= 0 and from < width) row_copy[@intCast(from)] else @splat(0.0);
                    if (single_channel) {
                        inline for (0..3) |channel| {
                            if (channel != keep) p.*[channel] *= 0.25;
                        }
                    }
                }
            }
        }
        top += band;
    }
    // Blocks flipped left to right.
    const blocks: usize = @intFromFloat(6.0 * amount);
    for (0..blocks) |_| {
        if (width < 100 or image.height < 12) break;
        const block_width = random.intRangeAtMost(usize, 20, 90);
        const block_height = random.intRangeAtMost(usize, 3, 10);
        const left = random.uintLessThan(usize, width - block_width);
        const block_top = random.uintLessThan(usize, image.height - block_height);
        for (block_top..block_top + block_height) |row| {
            std.mem.reverse(Rgba, image.px[row * width + left ..][0..block_width]);
        }
    }
}

test "every filter keeps transparent pixels transparent, except glow's halo" {
    const gpa = std.testing.allocator;
    var data: [16 * 16]u32 = @splat(0);
    // One opaque white pixel in the middle.
    data[8 * 16 + 8] = 0xffffffff;
    for ([_]Filter{ .@"crt-ingame", .halftone, .manga, .foil }) |filter| {
        var copy = data;
        apply(gpa, filter, .{ .data = &copy, .width = 16, .height = 16, .stride = 16, .x = 0, .y = 0, .board = .{ 0, 0, 16, 16 } }, .{});
        try std.testing.expectEqual(@as(u32, 0), copy[0] >> 24);
    }
    var lit = data;
    apply(gpa, .glow, .{ .data = &lit, .width = 16, .height = 16, .stride = 16, .x = 0, .y = 0, .board = .{ 0, 0, 16, 16 } }, .{});
    try std.testing.expect(lit[8 * 16 + 10] >> 24 > 0);
}

test "a filtered box matches the same pixels filtered as part of the whole" {
    const gpa = std.testing.allocator;
    const size = 64;
    var whole: [size * size]u32 = undefined;
    for (&whole, 0..) |*value, index| {
        const x = index % size;
        const y = index / size;
        // Squares with an outline and a dot of text, on transparency.
        const inside = (x / 16) % 2 == (y / 16) % 2 and x % 16 > 2 and y % 16 > 2;
        value.* = if (!inside) 0 else if (x % 16 == 3 or y % 16 == 3) 0xffc0c0c0 else if (x % 16 == 9 and y % 16 == 9) 0xffffffff else 0xc0202830;
    }
    for ([_]Filter{ .@"crt-ingame", .glow, .halftone, .manga, .foil }) |filter| {
        var all = whole;
        apply(gpa, filter, .{ .data = &all, .width = size, .height = size, .stride = size, .x = 0, .y = 0, .board = .{ 0, 0, size, size } }, .{});
        // A box with `reach` to spare around its middle 8 × 8.
        const spare: usize = @intFromFloat(@ceil(filter.reach()));
        const from: usize = 28 - @min(spare, 28);
        const to: usize = @min(36 + spare, size);
        const box_size: usize = to - from;
        var box: [size * size]u32 = undefined;
        for (0..box_size) |row| @memcpy(box[row * box_size ..][0..box_size], whole[(from + row) * size + from ..][0..box_size]);
        apply(gpa, filter, .{ .data = box[0 .. box_size * box_size], .width = box_size, .height = box_size, .stride = box_size, .x = @floatFromInt(from), .y = @floatFromInt(from), .board = .{ 0, 0, size, size } }, .{});
        for (28..36) |y| for (28..36) |x| {
            try std.testing.expectEqual(all[y * size + x], box[(y - from) * box_size + (x - from)]);
        };
    }
}

test "a glitch burst fades out and changes its pattern as it goes" {
    try std.testing.expectEqual(@as(f64, 1.0), burstAt(0.0, 1).amount);
    try std.testing.expect(burstAt(0.1, 1).amount < 1.0);
    try std.testing.expectEqual(@as(f64, 0.0), burstAt(burst_life, 1).amount);
    try std.testing.expect(burstAt(0.0, 1).seed != burstAt(0.05, 1).seed);
    try std.testing.expect(burstAt(0.0, 1).seed != burstAt(0.0, 2).seed);
}
