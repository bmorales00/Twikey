//! The colours Twikey draws with: the active Ghostty theme's, or a built-in
//! dark set when there is none.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Color = struct {
    r: f64,
    g: f64,
    b: f64,
};

pub const Theme = struct {
    name: []const u8 = "built-in",
    background: Color = .{ .r = 0.063, .g = 0.063, .b = 0.063 },
    foreground: Color = .{ .r = 0.80, .g = 0.80, .b = 0.80 },
    black: Color = .{ .r = 0.0, .g = 0.0, .b = 0.0 },
    dim: Color = .{ .r = 0.267, .g = 0.267, .b = 0.267 },
    red: Color = .{ .r = 0.843, .g = 0.0, .b = 0.0 },
    green: Color = .{ .r = 0.471, .g = 0.60, .b = 0.471 },
    yellow: Color = .{ .r = 0.671, .g = 0.671, .b = 0.467 },
    blue: Color = .{ .r = 0.467, .g = 0.533, .b = 0.667 },
    magenta: Color = .{ .r = 1.0, .g = 0.667, .b = 0.533 },
    cyan: Color = .{ .r = 0.439, .g = 0.502, .b = 0.565 },
    /// Panel background alpha; set from the `background_opacity` setting.
    panel_opacity: f64 = 0.25,
    /// Oryx key colours drawn as they are (`key_colors = "oryx"`) instead of
    /// as the closest theme colour.
    oryx_colors: bool = false,

    /// The theme Ghostty's config names (following its `config-file`
    /// includes), from `~/.config/ghostty/themes/`; the built-in one when
    /// there is none or it can't be read.
    pub fn loadGhostty(io: Io, arena: Allocator, environ: *const std.process.Environ.Map) Theme {
        const home = environ.get("HOME") orelse return .{};
        const config_dir = std.fs.path.join(arena, &.{ home, ".config/ghostty" }) catch return .{};
        const config = std.fs.path.join(arena, &.{ config_dir, "config" }) catch return .{};
        var name: ?[]const u8 = null;
        readConfigTheme(io, arena, config, config_dir, &name, 0);
        const theme_name = name orelse return .{};
        const path = std.fs.path.join(arena, &.{ config_dir, "themes", theme_name }) catch return .{};
        return fromFile(io, arena, path, theme_name) orelse .{};
    }

    /// The theme in a Ghostty theme file; null when it can't be read or its
    /// background or foreground isn't a colour.
    fn fromFile(io: Io, arena: Allocator, path: []const u8, name: []const u8) ?Theme {
        const contents = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch return null;
        return parse(contents, name);
    }

    pub fn parse(contents: []const u8, name: []const u8) ?Theme {
        var theme: Theme = .{ .name = name };
        var lines = std.mem.splitScalar(u8, contents, '\n');
        while (lines.next()) |raw| {
            const key, const value = setting(raw) orelse continue;
            if (std.mem.eql(u8, key, "background")) {
                theme.background = parseColor(value) orelse return null;
            } else if (std.mem.eql(u8, key, "foreground")) {
                theme.foreground = parseColor(value) orelse return null;
            } else if (std.mem.eql(u8, key, "palette")) {
                const equals = std.mem.indexOfScalar(u8, value, '=') orelse continue;
                const color = parseColor(std.mem.trim(u8, value[equals + 1 ..], &std.ascii.whitespace)) orelse continue;
                const index = std.mem.trim(u8, value[0..equals], &std.ascii.whitespace);
                const slot: ?*Color = if (std.mem.eql(u8, index, "0")) &theme.black //
                else if (std.mem.eql(u8, index, "1")) &theme.red //
                else if (std.mem.eql(u8, index, "2")) &theme.green //
                else if (std.mem.eql(u8, index, "3")) &theme.yellow //
                else if (std.mem.eql(u8, index, "4")) &theme.blue //
                else if (std.mem.eql(u8, index, "5")) &theme.magenta //
                else if (std.mem.eql(u8, index, "6")) &theme.cyan //
                else if (std.mem.eql(u8, index, "8")) &theme.dim //
                else null;
                if (slot) |target| target.* = color;
            }
        }
        return theme;
    }

    /// The theme colour standing in for an Oryx key colour (`glow`): the
    /// nearest hue, or the colour itself with `oryx_colors`; `dim` for none.
    pub fn accentForGlow(theme: Theme, glow: ?Color) Color {
        const c = glow orelse return theme.dim;
        if (theme.oryx_colors) return c;
        if (c.r > c.g * 1.25 and c.r > c.b * 1.25) return theme.red;
        if (c.g > c.r * 1.18 and c.g > c.b * 1.10) return theme.green;
        if (c.b > c.r * 1.18 and c.b > c.g * 1.10) return theme.blue;
        if (c.r > c.b * 1.15 and c.g > c.b * 1.15) return theme.yellow;
        if (c.r > c.g * 1.12 and c.b > c.g * 1.12) return theme.magenta;
        return theme.cyan;
    }
};

/// Finds the `theme =` in Ghostty's config, following `config-file` includes
/// (at most 8 deep). The last one read wins, as in Ghostty.
fn readConfigTheme(io: Io, arena: Allocator, path: []const u8, config_dir: []const u8, theme: *?[]const u8, depth: usize) void {
    if (depth > 8) return;
    const contents = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch return;
    var lines = std.mem.splitScalar(u8, contents, '\n');
    while (lines.next()) |raw| {
        const key, const value = setting(raw) orelse continue;
        if (std.mem.eql(u8, key, "theme")) {
            const quoted = std.mem.trim(u8, value, "\"");
            // For dark/light pairs, prefer the dark entry for this dark overlay.
            var selected = quoted;
            var parts = std.mem.splitScalar(u8, quoted, ',');
            while (parts.next()) |part| {
                const trimmed = std.mem.trim(u8, part, &std.ascii.whitespace);
                if (std.mem.startsWith(u8, trimmed, "dark:")) {
                    selected = trimmed["dark:".len..];
                    break;
                }
            }
            theme.* = std.mem.trim(u8, selected, &std.ascii.whitespace);
        } else if (std.mem.eql(u8, key, "config-file")) {
            const include = std.mem.trim(u8, std.mem.trimStart(u8, value, "?"), "\"");
            const full = if (std.fs.path.isAbsolute(include))
                include
            else
                std.fs.path.join(arena, &.{ config_dir, include }) catch continue;
            readConfigTheme(io, arena, full, config_dir, theme, depth + 1);
        }
    }
}

/// `key = value` from a Ghostty config line; null for comments and others.
fn setting(line: []const u8) ?struct { []const u8, []const u8 } {
    const trimmed = std.mem.trim(u8, line, &std.ascii.whitespace);
    if (std.mem.startsWith(u8, trimmed, "#")) return null;
    const equals = std.mem.indexOfScalar(u8, trimmed, '=') orelse return null;
    return .{
        std.mem.trim(u8, trimmed[0..equals], &std.ascii.whitespace),
        std.mem.trim(u8, trimmed[equals + 1 ..], &std.ascii.whitespace),
    };
}

/// `#rrggbb` as a colour, each channel byte / 255.
pub fn parseColor(value: []const u8) ?Color {
    const trimmed = std.mem.trim(u8, value, &std.ascii.whitespace);
    if (trimmed.len != 7 or trimmed[0] != '#') return null;
    const channel = struct {
        fn parse(hex: []const u8) ?f64 {
            const byte = std.fmt.parseInt(u8, hex, 16) catch return null;
            return @as(f64, @floatFromInt(byte)) / 255.0;
        }
    }.parse;
    return .{
        .r = channel(trimmed[1..3]) orelse return null,
        .g = channel(trimmed[3..5]) orelse return null,
        .b = channel(trimmed[5..7]) orelse return null,
    };
}

test "parses rgb hex" {
    const color = parseColor("#090b08").?;
    try std.testing.expectEqual(Color{ .r = 9.0 / 255.0, .g = 11.0 / 255.0, .b = 8.0 / 255.0 }, color);
}

test "key colours snap to the theme unless oryx" {
    const orange: Color = .{ .r = 1.0, .g = 0.5, .b = 0.0 };
    var theme: Theme = .{};
    try std.testing.expectEqual(theme.red, theme.accentForGlow(orange));
    theme.oryx_colors = true;
    try std.testing.expectEqual(orange, theme.accentForGlow(orange));
    try std.testing.expectEqual(theme.dim, theme.accentForGlow(null));
}

test "ignores comments and whitespace" {
    const key, const value = setting(" theme = frozen").?;
    try std.testing.expectEqualStrings("theme", key);
    try std.testing.expectEqualStrings("frozen", value);
    try std.testing.expectEqual(null, setting("# theme = ignored"));
}

test "a bad background falls back, a bad palette entry is skipped" {
    try std.testing.expectEqual(null, Theme.parse("background = nope\n", "x"));
    const theme = Theme.parse("palette = 1=bad\npalette = 2=#00ff00\n", "x").?;
    try std.testing.expectEqual((Theme{}).red, theme.red);
    try std.testing.expectEqual(@as(f64, 1.0), theme.green.g);
}
