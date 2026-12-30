//! The colours Twikey draws with: a theme picked by name (`theme = …`).
//!
//! A theme is one of the built-in ones (src/themes/, compiled in), a file of
//! your own in `~/.config/twikey/themes/`, or `ghostty`: whatever theme
//! Ghostty is set to. A theme file is `key = value` lines with whole-line `#`
//! comments: Twikey's named colours (`red = #bf616a`), or a terminal theme's
//! numbered ones (`palette = 1=#bf616a`), so terminal themes work as they
//! are. Settings only terminals use (a cursor colour, say) are ignored, but
//! a name that is neither's is a mistake and says so.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const config = @import("config.zig");
const Problem = @import("problem.zig").Problem;

pub const Color = struct {
    r: f64,
    g: f64,
    b: f64,
};

pub const Theme = struct {
    name: []const u8 = "built-in",
    /// Where it came from, for `--diagnose`: "built in", a file path, or
    /// what Ghostty is set to.
    origin: []const u8 = "built in",
    background: Color = .{ .r = 0.063, .g = 0.063, .b = 0.063 },
    foreground: Color = .{ .r = 0.80, .g = 0.80, .b = 0.80 },
    black: Color = .{ .r = 0.0, .g = 0.0, .b = 0.0 },
    dim: Color = .{ .r = 0.267, .g = 0.267, .b = 0.267 },
    red: Color = .{ .r = 0.843, .g = 0.0, .b = 0.0 },
    green: Color = .{ .r = 0.471, .g = 0.60, .b = 0.471 },
    yellow: Color = .{ .r = 0.671, .g = 0.671, .b = 0.467 },
    blue: Color = .{ .r = 0.467, .g = 0.533, .b = 0.667 },
    magenta: Color = .{ .r = 1.0, .g = 0.667, .b = 0.533 },
    /// Also the colour of pressed keys and the modifier chips.
    cyan: Color = .{ .r = 0.439, .g = 0.502, .b = 0.565 },
    /// Panel background alpha; set from the `background_opacity` setting.
    panel_opacity: f64 = 0.25,
    /// Oryx key colours drawn as they are (`key_colors = oryx`) instead of
    /// as the closest theme colour.
    oryx_colors: bool = false,
    /// Standing in for a theme that couldn't be used (see `fallback`): it
    /// always shows the Oryx colours, whatever `key_colors` says.
    fallback: bool = false,

    /// Whether two themes are the same in every field, so a reload that
    /// changed nothing can be skipped.
    pub fn eql(a: *const Theme, b: *const Theme) bool {
        const info = @typeInfo(Theme).@"struct";
        inline for (info.field_names, info.field_types) |field_name, field_type| {
            const x = @field(a, field_name);
            const y = @field(b, field_name);
            const same = if (field_type == []const u8) std.mem.eql(u8, x, y) else std.meta.eql(x, y);
            if (!same) return false;
        }
        return true;
    }

    /// The colour called `name` ("background", "red", …: the field's name),
    /// as theme files name them.
    pub fn colorNamed(theme: *Theme, name: []const u8) ?*Color {
        const info = @typeInfo(Theme).@"struct";
        inline for (info.field_names, info.field_types) |field_name, field_type| {
            if (field_type == Color and std.mem.eql(u8, field_name, name)) return &@field(theme, field_name);
        }
        return null;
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

const Builtin = struct { name: []const u8, contents: []const u8 };

/// The themes compiled in, the default first.
const builtins = [_]Builtin{
    .{ .name = "keyboard", .contents = @embedFile("themes/keyboard") },
    .{ .name = "nord", .contents = @embedFile("themes/nord") },
    .{ .name = "dracula", .contents = @embedFile("themes/dracula") },
    .{ .name = "gruvbox", .contents = @embedFile("themes/gruvbox") },
    .{ .name = "grimoire", .contents = @embedFile("themes/grimoire") },
    .{ .name = "overdrive", .contents = @embedFile("themes/overdrive") },
    .{ .name = "darknessflame", .contents = @embedFile("themes/darknessflame") },
    .{ .name = "eclipse", .contents = @embedFile("themes/eclipse") },
};

pub const default_name = builtins[0].name;

/// "keyboard, nord, dracula, gruvbox, grimoire, overdrive, darknessflame, eclipse", for messages.
const builtin_names = blk: {
    var names: []const u8 = builtins[0].name;
    for (builtins[1..]) |builtin| names = names ++ ", " ++ builtin.name;
    break :blk names;
};

/// The default theme.
pub fn keyboard() Theme {
    var problem: Problem = .{};
    // The built-in files are checked by a test, so this can't fail.
    return parse(builtins[0].contents, default_name, &problem) catch unreachable;
}

/// The default theme standing in for one that can't be used: it failed to
/// load, or Ghostty has none set. Always the Oryx colours.
pub fn fallback(origin: []const u8) Theme {
    var theme = keyboard();
    theme.fallback = true;
    theme.origin = origin;
    return theme;
}

/// Where a theme named in the config comes from.
pub const Source = union(enum) {
    builtin: []const u8,
    file: []const u8,
    ghostty,
};

/// Your own themes: `$XDG_CONFIG_HOME/twikey/themes`, by default
/// `~/.config/twikey/themes`.
fn userDir(arena: Allocator, environ: *const std.process.Environ.Map) !?[]u8 {
    const dir = try config.configDir(arena, environ) orelse return null;
    return try std.fs.path.join(arena, &.{ dir, "themes" });
}

/// The themes Ghostty ships.
const ghostty_shipped_themes = "/usr/share/ghostty/themes";

/// Ghostty's config folder, `~/.config/ghostty`.
fn ghosttyDir(arena: Allocator, environ: *const std.process.Environ.Map) !?[]u8 {
    const home = environ.get("HOME") orelse return null;
    return try std.fs.path.join(arena, &.{ home, ".config/ghostty" });
}

/// The folder to watch for edits to theme `name`: the file's own folder,
/// Ghostty's config folder, or for a built-in theme your themes folder (a
/// file of the same name appearing there replaces it).
pub fn watchDir(io: Io, arena: Allocator, environ: *const std.process.Environ.Map, name: []const u8) ?[]const u8 {
    var problem: Problem = .{};
    return switch (find(io, arena, environ, name, &problem) catch return null) {
        .file => |path| std.fs.path.dirname(path),
        .ghostty => ghosttyDir(arena, environ) catch null,
        .builtin => userDir(arena, environ) catch null,
    };
}

/// Finds the theme `name`: `ghostty`; a path (with a `/`); a file of that
/// name in `userDir()`, which wins over a built-in one; or a built-in one.
pub fn find(io: Io, arena: Allocator, environ: *const std.process.Environ.Map, name: []const u8, problem: *Problem) !Source {
    if (std.mem.eql(u8, name, "ghostty")) return .ghostty;
    if (std.mem.indexOfScalar(u8, name, '/') != null) {
        if (config.isFile(io, name)) return .{ .file = name };
        problem.set("no theme file at {s}", .{name});
        return error.UnknownTheme;
    }
    const dir = try userDir(arena, environ);
    if (dir) |themes| {
        const path = try std.fs.path.join(arena, &.{ themes, name });
        if (config.isFile(io, path)) return .{ .file = path };
    }
    for (builtins) |builtin| {
        if (std.mem.eql(u8, builtin.name, name)) return .{ .builtin = builtin.contents };
    }
    problem.set("unknown theme `{s}`: the built-in ones are " ++ builtin_names ++ ", or ghostty to follow Ghostty; your own go in {s}", .{ name, dir orelse "~/.config/twikey/themes" });
    return error.UnknownTheme;
}

/// Loads the theme `name` (see `find`).
pub fn load(io: Io, arena: Allocator, environ: *const std.process.Environ.Map, name: []const u8, problem: *Problem) !Theme {
    switch (try find(io, arena, environ, name, problem)) {
        .builtin => |contents| return parse(contents, name, problem),
        .file => |path| return fromFile(io, arena, path, std.fs.path.basename(path), path, problem),
        .ghostty => return loadGhostty(io, arena, environ, problem),
    }
}

/// The theme Ghostty's config names (following its `config-file`
/// includes), from Ghostty's theme folders. With no theme set there, the
/// default theme.
fn loadGhostty(io: Io, arena: Allocator, environ: *const std.process.Environ.Map, problem: *Problem) !Theme {
    const config_dir = try ghosttyDir(arena, environ) orelse return fallback("no home folder to find Ghostty's theme in, so the default");
    var name: ?[]const u8 = null;
    readConfigTheme(io, arena, try std.fs.path.join(arena, &.{ config_dir, "config" }), config_dir, &name, 0);
    const theme_name = name orelse return fallback("Ghostty sets no theme, so the default");
    // Your own Ghostty themes, then the ones Ghostty ships.
    const user_themes = try std.fs.path.join(arena, &.{ config_dir, "themes" });
    for ([_][]const u8{ user_themes, ghostty_shipped_themes }) |dir| {
        const path = try std.fs.path.join(arena, &.{ dir, theme_name });
        if (!config.isFile(io, path)) continue;
        return fromFile(io, arena, path, theme_name, try std.fmt.allocPrint(arena, "Ghostty's {s}", .{theme_name}), problem);
    }
    problem.set("Ghostty's theme `{s}` isn't in {s} or " ++ ghostty_shipped_themes, .{ theme_name, user_themes });
    return error.UnknownTheme;
}

/// The theme in the file at `path`, named `name`; `origin` says where it
/// came from.
fn fromFile(io: Io, arena: Allocator, path: []const u8, name: []const u8, origin: []const u8, problem: *Problem) !Theme {
    const contents = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |err| {
        problem.set("cannot read {s}: {t}", .{ path, err });
        return error.Theme;
    };
    var theme = parse(contents, name, problem) catch {
        problem.wrap("{s}", .{path});
        return error.Theme;
    };
    theme.origin = origin;
    return theme;
}

/// "background, foreground, …": the colours a theme can set, for messages.
const color_names = blk: {
    var list: []const u8 = "";
    const info = @typeInfo(Theme).@"struct";
    for (info.field_names, info.field_types) |field_name, field_type| {
        if (field_type == Color) list = list ++ (if (list.len > 0) ", " else "") ++ field_name;
    }
    break :blk list;
};

/// A theme file's colours, over the defaults for any it leaves out.
fn parse(contents: []const u8, name: []const u8, problem: *Problem) !Theme {
    var theme: Theme = .{ .name = name };
    var lines = std.mem.splitScalar(u8, contents, '\n');
    // The first name that isn't Twikey's: a mistake, unless `palette` lines
    // show that this is a terminal's theme.
    var unknown: ?struct { []const u8, usize } = null;
    var terminal = false;
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        const key, const quoted = setting(raw) orelse continue;
        const value = config.unquote(quoted);
        if (std.mem.eql(u8, key, "key_colors")) {
            theme.oryx_colors = parseKeyColors(value) orelse {
                problem.set("line {d}: key_colors is oryx or theme, not `{s}`", .{ number, value });
                return error.Theme;
            };
        } else if (std.mem.eql(u8, key, "palette")) {
            // `palette = N=#rrggbb`: terminal colour N.
            terminal = true;
            const equals = std.mem.indexOfScalar(u8, value, '=') orelse continue;
            const index = std.fmt.parseInt(u8, std.mem.trim(u8, value[0..equals], &std.ascii.whitespace), 10) catch continue;
            const slot = paletteSlot(&theme, index) orelse continue;
            slot.* = parseColor(value[equals + 1 ..]) orelse {
                problem.set("line {d}: palette {d} needs a colour like #rrggbb", .{ number, index });
                return error.Theme;
            };
        } else if (theme.colorNamed(key)) |slot| {
            slot.* = parseColor(value) orelse {
                problem.set("line {d}: {s} needs a colour like #rrggbb, not `{s}`", .{ number, key, value });
                return error.Theme;
            };
        } else if (unknown == null and std.mem.indexOfScalar(u8, key, '-') == null) {
            // Names with a dash (`cursor-color`) are only ever a terminal's.
            unknown = .{ key, number };
        }
    }
    if (unknown) |name_and_line| if (!terminal) {
        problem.set("line {d}: no such theme colour `{s}`; there are " ++ color_names ++ " and key_colors", .{ name_and_line[1], name_and_line[0] });
        return error.Theme;
    };
    return theme;
}

/// A `key_colors` value: `oryx` (true: Oryx key colours as they are) or
/// `theme` (false: the closest theme colour).
pub fn parseKeyColors(value: []const u8) ?bool {
    if (std.mem.eql(u8, value, "oryx")) return true;
    if (std.mem.eql(u8, value, "theme")) return false;
    return null;
}

/// Terminal colours 0-6 are black to cyan; 8, "bright black", is `dim`.
/// The rest (white, the bright ones) aren't used.
fn paletteSlot(theme: *Theme, index: u8) ?*Color {
    return switch (index) {
        0 => &theme.black,
        1 => &theme.red,
        2 => &theme.green,
        3 => &theme.yellow,
        4 => &theme.blue,
        5 => &theme.magenta,
        6 => &theme.cyan,
        8 => &theme.dim,
        else => null,
    };
}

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

/// `key = value` from a theme or Ghostty config line; null for blank lines
/// and comments. Comments take whole lines only, as `#rrggbb` values are
/// written bare.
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

test "themes compare by every field" {
    var a = keyboard();
    const b = keyboard();
    try std.testing.expect(a.eql(&b));
    a.fallback = true;
    try std.testing.expect(!a.eql(&b));
}

test "every built-in theme parses, and keyboard keeps Oryx colours" {
    for (builtins) |builtin| {
        var problem: Problem = .{};
        _ = try parse(builtin.contents, builtin.name, &problem);
    }
    try std.testing.expect(keyboard().oryx_colors);
    try std.testing.expectEqual(parseColor("#e6e6e6").?, keyboard().cyan);
}

test "built-in themes set everything, in the same order, for copying" {
    const order = [_][]const u8{ "background", "black", "dim", "foreground", "cyan", "red", "green", "yellow", "blue", "magenta", "key_colors" };
    for (builtins) |builtin| {
        var lines = std.mem.splitScalar(u8, builtin.contents, '\n');
        var next: usize = 0;
        while (lines.next()) |line| {
            const key, _ = setting(line) orelse continue;
            try std.testing.expect(next < order.len);
            try std.testing.expectEqualStrings(order[next], key);
            next += 1;
        }
        try std.testing.expectEqual(order.len, next);
    }
}

test "a misspelled name is a mistake, but not in a terminal's theme" {
    var problem: Problem = .{};
    try std.testing.expectError(error.Theme, parse("red = #ff0000\nforground = #ffffff\n", "mine", &problem));
    try std.testing.expect(std.mem.startsWith(u8, problem.message(), "line 2: no such theme colour `forground`; there are background, "));
    _ = try parse("palette = 1=#ff0000\nbold = bright\n", "terminal", &problem);
    _ = try parse("background = #000000\ncursor-color = #ffffff\n", "terminal", &problem);
}

test "named colours, terminal palette lines, quotes; terminal settings ignored" {
    var problem: Problem = .{};
    const theme = try parse(
        \\# a comment
        \\background = #2e3440
        \\red = "#bf616a"
        \\palette = 2=#a3be8c
        \\palette = 8=#4c566a
        \\palette = 12=#ffffff
        \\cursor-color = #ffffff
        \\key_colors = oryx
    , "mine", &problem);
    try std.testing.expectEqual(parseColor("#2e3440").?, theme.background);
    try std.testing.expectEqual(parseColor("#bf616a").?, theme.red);
    try std.testing.expectEqual(parseColor("#a3be8c").?, theme.green);
    try std.testing.expectEqual(parseColor("#4c566a").?, theme.dim);
    try std.testing.expect(theme.oryx_colors);
    // Colours a theme leaves out keep their defaults.
    try std.testing.expectEqual((Theme{}).yellow, theme.yellow);
}

test "a bad colour names its line" {
    var problem: Problem = .{};
    try std.testing.expectError(error.Theme, parse("background = #000000\nred = crimson\n", "x", &problem));
    try std.testing.expectEqualStrings("line 2: red needs a colour like #rrggbb, not `crimson`", problem.message());
}

test "your own theme wins over a built-in one of the same name" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "twikey/themes");
    try tmp.dir.writeFile(io, .{ .sub_path = "twikey/themes/nord", .data = "red = #010203\n" });
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("XDG_CONFIG_HOME", try tmp.dir.realPathFileAlloc(io, ".", arena));
    var problem: Problem = .{};
    const nord = try load(io, arena, &environ, "nord", &problem);
    try std.testing.expectEqual(parseColor("#010203").?, nord.red);
    try std.testing.expect(std.mem.endsWith(u8, nord.origin, "twikey/themes/nord"));
    const dracula = try load(io, arena, &environ, "dracula", &problem);
    try std.testing.expectEqual(parseColor("#ff5555").?, dracula.red);
    try std.testing.expectError(error.UnknownTheme, find(io, arena, &environ, "nope", &problem));
}
