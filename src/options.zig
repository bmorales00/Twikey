//! Settings: defaults, then `config.toml`, then command-line flags.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const config = @import("config.zig");
const history = @import("history.zig");
const theme_mod = @import("theme.zig");
const Style = @import("keyface.zig").Style;
const Ghost = @import("keyface.zig").Ghost;
const Filter = @import("filter.zig").Filter;
const Problem = @import("problem.zig").Problem;

/// Set in build.zig.zon.
pub const version = @import("build_options").version;

pub const help =
    \\twikey: an overlay of your ZSA keyboard
    \\
    \\Settings come from ~/.config/twikey/config.toml (or config.toml beside the
    \\executable), then command-line flags.
    \\Every setting also works as a flag, e.g. `auto_hide_delay = 2` or `--auto-hide-delay 2`.
    \\
    \\Settings:
    \\  width N                 Window width (default 780)
    \\  height N                Window height (default 390)
    \\  margin N                Screen-edge margin (default 42)
    \\  monitor NAME            Which monitor: its name (DP-1) or part of its description (a
    \\                          model, say); --diagnose lists them (default: the compositor picks)
    \\  position POSITION       top-left|top-center|top-right|center-left|center|center-right|
    \\                          bottom-left|bottom-center|bottom-right (default bottom-center)
    \\  split BOOL              Left half at the left screen edge, right half at the right;
    \\                          position then sets only the height (top/center/bottom) (default false)
    \\  style STYLE             classic|outline|flat|labels|neon|neon2|terminal|blueprint|keycap|
    \\                          dots|arcade|retro|glass|chiclet|aurora|soft|
    \\                          grimoire|overdrive|nocturne (default classic)
    \\  filter FILTER           none|crt|crt-ingame|glow|halftone|manga|foil|glitch
    \\                          (default none): an effect over the whole picture, with any
    \\                          style. crt: scanlines, bloom,
    \\                          colour fringing; crt-ingame: a modern game's old screen, with fine
    \\                          scanlines, a slight bulge and colours splitting towards the
    \\                          edges; glow: a soft halo; halftone: comic-print dots;
    \\                          manga: black ink and screentone on white paper; foil: holographic
    \\                          rainbow metal; glitch: a short burst of glitches on each key press
    \\  crt BOOL                The older form of filter = "crt" (default false)
    \\  ghost GHOST             off|original|ripple (default off): keys show only while pressed, in any
    \\                          style, and the panel is hidden; ripple also sends a ripple of light
    \\                          across the keys around each press
    \\  theme NAME              keyboard (your Oryx key colours on a neutral panel), nord, dracula,
    \\                          gruvbox, grimoire, overdrive, nocturne; ghostty to follow Ghostty's theme; or a file of your own
    \\                          in ~/.config/twikey/themes/ (default keyboard)
    \\  key_colors COLORS       theme|oryx: Oryx key colours as the closest theme colour, or
    \\                          exactly as set in Oryx (default: as the theme says)
    \\  opacity 0-1             Whole overlay opacity (default 1.0)
    \\  background_opacity 0-1  Panel background opacity (default 0.25)
    \\  auto_hide BOOL          Hide on the base layer when idle (default false)
    \\  show_on_keypress BOOL   With auto_hide, also show briefly after keypresses (default true)
    \\  auto_hide_delay SECONDS How long it stays after typing (default 1.5)
    \\  auto_hide_fade SECONDS  Its fade in and out; 0 = instant (default 0.12)
    \\  tap_linger SECONDS      How long a released key keeps glowing (default 0.15; grimoire's
    \\                          embers take four times as long to die)
    \\  show_header BOOL        Show the title, status and modifier row (default true)
    \\  show_layer_name BOOL    Show a layer's name for a moment on switching to it; grimoire,
    \\                          overdrive and nocturne each have their own way (default false)
    \\  key_symbols BOOL        Keys like Space, Enter and Backspace as symbols (␣ ⏎ ⌫), on the
    \\                          keyboard and in the key history; a PNG in ~/.config/twikey/symbols/
    \\                          named after one (meta.png, …) replaces it (default true)
    \\  key_history BOOL        A row of the keys you type, newest on the right; it shows
    \\                          everything typed, passwords too (default false)
    \\  key_history_position P  top|bottom: above or below the keyboard (default top)
    \\  key_history_linger SECONDS
    \\                          How long the row stays after the last key (default 3)
    \\  layer N                 Initial layer before the keyboard reports one
    \\  layout_db PATH          Older Keymapp's SQLite cache (newer Keymapp's, in
    \\                          ~/.cache/io.zsa.keymapp, is found by itself)
    \\
    \\Arcade style only (style = arcade; in split mode the lever is on the left
    \\half, the fighter on the right):
    \\  arcade_fighter BOOL     A fighting-game character between the halves, played by
    \\                          typing: the faster you type, the heavier the move, up to a
    \\                          special (default false)
    \\  arcade_character NAME   Which one: a folder in ~/.local/share/twikey/sprites/ (or
    \\                          sprites/ beside the executable), or a path. None ships with
    \\                          Twikey; see --import-character
    \\  arcade_palette NAMES    default; 1-3 (official alternates, or the costume dyed in the
    \\                          theme's red, green and blue for characters without
    \\                          any); theme / theme-<colour>; or #rrggbb. One for everyone, or
    \\                          per character: "ken:2, ryu:#3060ff, theme" (the plain
    \\                          entry covers the rest). A palette the character lacks falls
    \\                          back to its default colours (default default)
    \\
    \\Flags:
    \\  --toggle                Stop the running overlay, or start one (for launchers and
    \\                          keybinds; its output goes to $XDG_RUNTIME_DIR/twikey/overlay.log)
    \\  --start                 Start the overlay unless it is running (for login and keybinds)
    \\  --autostart on|off      Start the overlay at login, or stop doing so (an entry in
    \\                          ~/.config/autostart, which most desktops and sessions read)
    \\  --config PATH           Use this config file instead
    \\  --diagnose              Validate layout and device access without opening the overlay
    \\  --trace-events          Print the keyboard's evdev events with their source path
    \\  --check-physical        Print physical key reports for 20 seconds
    \\  --import-character FOLDER [--name NAME] [--flip]
    \\                          Make a fighter character from a folder of frames named by move
    \\                          (idle-1.png, idle-2.png, walk-1.png, …); --flip mirrors sprites
    \\                          that face left. docs/characters.md has the details
    \\  --version, -V           Print the version
    \\  --help, -h              Print this help
    \\
;

pub const Options = struct {
    /// Owns the strings below.
    arena: Allocator,
    width: i32 = 780,
    height: i32 = 390,
    margin: i32 = 42,
    position: []const u8 = "bottom-center",
    /// The `monitor` setting; empty lets the compositor pick.
    monitor: []const u8 = "",
    initial_layer: i32 = 0,
    /// Older Keymapp's SQLite cache.
    layout_db: []const u8,
    /// Newer Keymapp's cache folder (`config.keymappCacheDir`); not a setting.
    layout_cache: []const u8 = "",
    opacity: f64 = 1.0,
    background_opacity: f64 = 0.25,
    auto_hide: bool = false,
    show_on_keypress: bool = true,
    auto_hide_delay: f64 = 1.5,
    tap_linger: f64 = 0.15,
    /// The key history row: on, where, and how long it lingers.
    key_history: bool = false,
    key_history_position: history.Position = .top,
    key_history_linger: f64 = 3.0,
    auto_hide_fade: f64 = 0.12,
    show_header: bool = true,
    show_layer_name: bool = false,
    /// Keys like Backspace drawn as their symbol (⌫) instead of a word.
    key_symbols: bool = true,
    split: bool = false,
    style: Style = .classic,
    filter: Filter = .none,
    ghost: Ghost = .off,
    theme: []const u8 = theme_mod.default_name,
    /// Draw Oryx key colours as they are, instead of the closest theme
    /// colour; null leaves it to the theme.
    oryx_colors: ?bool = null,
    fighter: bool = false,
    /// The fighter's folder; none by default, as none ships.
    character: []const u8 = "",
    palette: []const u8 = "default",
    diagnose: bool = false,
    trace_events: bool = false,
    check_physical: bool = false,
    /// The config file read, if any.
    config_path: ?[]const u8 = null,

    pub fn init(arena: Allocator, environ: *const std.process.Environ.Map) !Options {
        const home = environ.get("HOME") orelse ".";
        return .{
            .arena = arena,
            .layout_db = try std.fs.path.join(arena, &.{ home, ".config/.keymapp/keymapp.sqlite3" }),
            .layout_cache = try config.keymappCacheDir(arena, environ) orelse try std.fs.path.join(arena, &.{ home, ".cache/io.zsa.keymapp/layouts" }),
        };
    }

    /// Applies one setting; `config.load` calls this for each line.
    pub fn set(options: *Options, key: []const u8, value: []const u8, problem: *Problem) !void {
        const eql = std.mem.eql;
        if (eql(u8, key, "width")) {
            options.width = try parseInt(i32, value, problem);
        } else if (eql(u8, key, "height")) {
            options.height = try parseInt(i32, value, problem);
        } else if (eql(u8, key, "margin")) {
            options.margin = try parseInt(i32, value, problem);
        } else if (eql(u8, key, "position")) {
            options.position = try options.arena.dupe(u8, value);
        } else if (eql(u8, key, "monitor")) {
            options.monitor = try options.arena.dupe(u8, value);
        } else if (eql(u8, key, "layer")) {
            options.initial_layer = try parseInt(i32, value, problem);
        } else if (eql(u8, key, "layout_db")) {
            options.layout_db = try options.arena.dupe(u8, value);
        } else if (eql(u8, key, "opacity")) {
            options.opacity = try parseFloat(value, problem);
        } else if (eql(u8, key, "background_opacity")) {
            options.background_opacity = try parseFloat(value, problem);
        } else if (eql(u8, key, "auto_hide")) {
            options.auto_hide = try config.parseBool(value, problem);
        } else if (eql(u8, key, "show_on_keypress")) {
            options.show_on_keypress = try config.parseBool(value, problem);
        } else if (eql(u8, key, "auto_hide_delay")) {
            options.auto_hide_delay = try parseFloat(value, problem);
        } else if (eql(u8, key, "tap_linger")) {
            options.tap_linger = try parseFloat(value, problem);
        } else if (eql(u8, key, "key_history")) {
            options.key_history = try config.parseBool(value, problem);
        } else if (eql(u8, key, "key_history_position")) {
            options.key_history_position = std.meta.stringToEnum(history.Position, value) orelse {
                problem.set("expected top or bottom", .{});
                return error.Invalid;
            };
        } else if (eql(u8, key, "key_history_linger")) {
            options.key_history_linger = try parseFloat(value, problem);
        } else if (eql(u8, key, "auto_hide_fade")) {
            options.auto_hide_fade = try parseFloat(value, problem);
        } else if (eql(u8, key, "show_header")) {
            options.show_header = try config.parseBool(value, problem);
        } else if (eql(u8, key, "show_layer_name")) {
            options.show_layer_name = try config.parseBool(value, problem);
        } else if (eql(u8, key, "key_symbols")) {
            options.key_symbols = try config.parseBool(value, problem);
        } else if (eql(u8, key, "split")) {
            options.split = try config.parseBool(value, problem);
        } else if (eql(u8, key, "style")) {
            options.style = Style.parse(value) orelse {
                problem.set("expected one of {s}", .{Style.names});
                return error.Invalid;
            };
        } else if (eql(u8, key, "ghost")) {
            options.ghost = Ghost.parse(value) orelse {
                problem.set("expected one of {s}", .{Ghost.names});
                return error.Invalid;
            };
        } else if (eql(u8, key, "filter")) {
            options.filter = std.meta.stringToEnum(Filter, value) orelse {
                problem.set("expected one of {s}", .{Filter.names});
                return error.Invalid;
            };
        } else if (eql(u8, key, "crt")) {
            // Kept from 1.0, before `filter`: on picks CRT, off drops only CRT.
            if (try config.parseBool(value, problem)) {
                options.filter = .crt;
            } else if (options.filter == .crt) {
                options.filter = .none;
            }
        } else if (eql(u8, key, "theme")) {
            options.theme = try options.arena.dupe(u8, value);
        } else if (eql(u8, key, "key_colors")) {
            options.oryx_colors = theme_mod.parseKeyColors(value) orelse {
                problem.set("expected theme or oryx, got {s}", .{value});
                return error.Invalid;
            };
        } else if (eql(u8, key, "arcade_fighter")) {
            options.fighter = try config.parseBool(value, problem);
        } else if (eql(u8, key, "arcade_character")) {
            options.character = try options.arena.dupe(u8, value);
        } else if (eql(u8, key, "arcade_palette")) {
            options.palette = try options.arena.dupe(u8, value);
        } else {
            problem.set("unknown setting `{s}`", .{key});
            return error.Invalid;
        }
    }

    /// The palette for the chosen character. `arcade_palette` is one palette
    /// for everyone (`theme`), or a list of `character:palette` entries plus
    /// an optional plain one for the rest (`ken:2, ryu:3, theme`).
    /// The character's own entry wins, then the plain one, then `default`.
    pub fn characterPalette(options: *const Options) []const u8 {
        const character = std.fs.path.basename(options.character);
        var shared: []const u8 = "default";
        var entries = std.mem.splitScalar(u8, options.palette, ',');
        while (entries.next()) |raw| {
            const entry = std.mem.trim(u8, raw, &std.ascii.whitespace);
            if (entry.len == 0) continue;
            if (std.mem.indexOfScalar(u8, entry, ':')) |colon| {
                const name = std.mem.trim(u8, entry[0..colon], &std.ascii.whitespace);
                if (std.mem.eql(u8, name, character)) return std.mem.trim(u8, entry[colon + 1 ..], &std.ascii.whitespace);
            } else {
                shared = entry;
            }
        }
        return shared;
    }

    /// The character's folder: `sprites/<character>` in `config.dataDir()`,
    /// else beside the executable (a checkout's), or `character` itself when
    /// it is a path.
    pub fn characterDir(options: *const Options, io: Io, environ: *const std.process.Environ.Map) ![]const u8 {
        const character = options.character;
        if (std.mem.indexOfScalar(u8, character, '/') != null) return character;
        const sub_path = try std.fs.path.join(options.arena, &.{ "sprites", character });
        return try config.xdgOrBeside(io, options.arena, try config.dataDir(options.arena, environ), sub_path, .directory) orelse character;
    }

    /// Reads the config and then `arguments` (without the program name).
    /// `--help` and `--version` are handled by the caller first.
    pub fn parse(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, arguments: []const []const u8, problem: *Problem) !Options {
        var options: Options = try .init(arena, environ);
        // The config file: `--config PATH`, else the default one.
        var explicit: ?[]const u8 = null;
        for (arguments, 0..) |argument, index| {
            if (std.mem.eql(u8, argument, "--config")) {
                if (index + 1 >= arguments.len) {
                    problem.set("--config requires a value", .{});
                    return error.Invalid;
                }
                explicit = arguments[index + 1];
            }
        }
        const path = explicit orelse try config.defaultPath(io, arena, environ);
        if (path) |config_path| {
            try config.load(io, arena, config_path, explicit != null, problem, &options);
            if (config.isFile(io, config_path)) options.config_path = config_path;
        }

        var index: usize = 0;
        while (index < arguments.len) : (index += 1) {
            const argument = arguments[index];
            const eql = std.mem.eql;
            if (eql(u8, argument, "--diagnose")) {
                options.diagnose = true;
            } else if (eql(u8, argument, "--trace-events")) {
                options.trace_events = true;
            } else if (eql(u8, argument, "--check-physical")) {
                options.check_physical = true;
            } else if (eql(u8, argument, "--toggle") or eql(u8, argument, "--start")) {
                // Handled first thing in main.
            } else if (eql(u8, argument, "--config")) {
                index += 1;
            } else if (std.mem.startsWith(u8, argument, "--")) {
                if (index + 1 >= arguments.len) {
                    problem.set("{s} requires a value", .{argument});
                    return error.Invalid;
                }
                const key = try arena.dupe(u8, argument[2..]);
                std.mem.replaceScalar(u8, key, '-', '_');
                index += 1;
                options.set(key, arguments[index], problem) catch {
                    problem.wrap("invalid {s}; use --help", .{argument});
                    return error.Invalid;
                };
            } else {
                problem.set("unexpected argument {s}; use --help", .{argument});
                return error.Invalid;
            }
        }
        try options.validate(problem);
        // A theme that doesn't exist is a config error, caught before a
        // running overlay restarts with it.
        _ = try theme_mod.find(io, arena, environ, options.theme, problem);
        return options;
    }

    /// Whether presses send ripples across the keys.
    pub fn ripples(options: *const Options) bool {
        return options.style.ripples() or options.ghost == .ripple;
    }

    fn validate(options: *const Options, problem: *Problem) !void {
        if (options.width < 320 or options.height < 160) {
            problem.set("minimum size is 320x160", .{});
            return error.Invalid;
        }
        if (options.initial_layer < 0) {
            problem.set("layer must be zero or greater", .{});
            return error.Invalid;
        }
        if (!(options.opacity >= 0.0 and options.opacity <= 1.0) or !(options.background_opacity >= 0.0 and options.background_opacity <= 1.0)) {
            problem.set("opacity values must be between 0 and 1", .{});
            return error.Invalid;
        }
        for ([_]struct { []const u8, f64 }{
            .{ "auto_hide_delay", options.auto_hide_delay },
            .{ "tap_linger", options.tap_linger },
            .{ "key_history_linger", options.key_history_linger },
            .{ "auto_hide_fade", options.auto_hide_fade },
        }) |entry| {
            if (!(entry[1] >= 0.0 and std.math.isFinite(entry[1]))) {
                problem.set("{s} must be zero or more seconds", .{entry[0]});
                return error.Invalid;
            }
        }
        const positions = [_][]const u8{ "top-left", "top-center", "top-right", "center-left", "center", "center-right", "bottom-left", "bottom-center", "bottom-right" };
        for (positions) |position| {
            if (std.mem.eql(u8, position, options.position)) return;
        }
        problem.set("invalid position {s}", .{options.position});
        return error.Invalid;
    }
};

fn parseInt(comptime T: type, value: []const u8, problem: *Problem) !T {
    return std.fmt.parseInt(T, value, 10) catch {
        problem.set("expected a whole number, got `{s}`", .{value});
        return error.Invalid;
    };
}

fn parseFloat(value: []const u8, problem: *Problem) !f64 {
    return std.fmt.parseFloat(f64, value) catch {
        problem.set("expected a number, got `{s}`", .{value});
        return error.Invalid;
    };
}

test "palette per character, then shared, then default" {
    const palette = struct {
        fn of(character: []const u8, setting: []const u8) []const u8 {
            const options: Options = .{ .arena = std.testing.allocator, .layout_db = "", .character = character, .palette = setting };
            return options.characterPalette();
        }
    }.of;
    try std.testing.expectEqualStrings("theme-red", palette("ryu", "theme-red"));
    try std.testing.expectEqualStrings("3", palette("ryu", "ken:2, ryu:3, theme"));
    try std.testing.expectEqualStrings("theme", palette("guile", "ken:2, ryu:3, theme"));
    try std.testing.expectEqualStrings("default", palette("guile", "ken:2, ryu:3"));
    // A path picks its folder's entry.
    try std.testing.expectEqualStrings("b", palette("/art/ryu", "ryu:b"));
}

test "settings validate" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    var environ: std.process.Environ.Map = .init(state.allocator());
    var problem: Problem = .{};
    const parse = struct {
        fn run(arena: Allocator, env: *const std.process.Environ.Map, args: []const []const u8, p: *Problem) !Options {
            return Options.parse(arena, std.testing.io, env, args, p);
        }
    }.run;
    // A config named with --config must exist.
    try std.testing.expectError(error.Config, parse(state.allocator(), &environ, &.{ "--config", "/nonexistent/x.toml" }, &problem));
    const options = try parse(state.allocator(), &environ, &.{ "--style", "neon", "--auto-hide-delay", "2" }, &problem);
    try std.testing.expectEqual(Style.neon, options.style);
    try std.testing.expectEqual(@as(f64, 2.0), options.auto_hide_delay);
    try std.testing.expectError(error.Invalid, parse(state.allocator(), &environ, &.{ "--width", "100" }, &problem));
    try std.testing.expectEqualStrings("minimum size is 320x160", problem.message());
    try std.testing.expectError(error.Invalid, parse(state.allocator(), &environ, &.{ "--split", "maybe" }, &problem));
    try std.testing.expectEqualStrings("invalid --split; use --help: expected true or false, got maybe", problem.message());
}

/// The settings `--help` lists: the first word of each indented line in
/// its settings sections.
fn helpSettings(arena: Allocator) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    const settings_end = std.mem.indexOf(u8, help, "\nFlags:").?;
    var lines = std.mem.splitScalar(u8, help[0..settings_end], '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "  ") or line[2] == ' ') continue;
        const end = std.mem.indexOfAnyPos(u8, line, 2, " ") orelse line.len;
        try names.append(arena, line[2..end]);
    }
    return names.items;
}

test "every setting --help lists is accepted" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // A typical value for each; a setting added to --help needs one here.
    const samples = [_][2][]const u8{
        .{ "width", "800" },                      .{ "height", "400" },           .{ "margin", "10" },
        .{ "monitor", "DP-1" },                   .{ "position", "top-left" },    .{ "split", "true" },
        .{ "style", "neon" },                     .{ "crt", "true" },             .{ "filter", "manga" },
        .{ "theme", "nord" },                     .{ "key_colors", "oryx" },      .{ "opacity", "0.9" },
        .{ "background_opacity", "0.5" },         .{ "auto_hide", "true" },       .{ "show_on_keypress", "false" },
        .{ "auto_hide_delay", "2" },              .{ "auto_hide_fade", "0" },     .{ "key_symbols", "false" },
        .{ "tap_linger", "0.3" },                 .{ "show_header", "false" },    .{ "key_history", "true" },
        .{ "key_history_position", "bottom" },    .{ "key_history_linger", "5" }, .{ "layer", "1" },
        .{ "layout_db", "/tmp/keymapp.sqlite3" }, .{ "arcade_fighter", "true" },  .{ "arcade_character", "ken" },
        .{ "arcade_palette", "ken:2, theme" },    .{ "ghost", "ripple" },         .{ "show_layer_name", "true" },
    };
    const listed = try helpSettings(arena);
    try std.testing.expect(listed.len >= samples.len);
    for (listed) |name| {
        const sample = for (samples) |sample| {
            if (std.mem.eql(u8, sample[0], name)) break sample[1];
        } else {
            std.debug.print("--help lists `{s}`, which has no sample value in this test\n", .{name});
            return error.NoSample;
        };
        var options: Options = .{ .arena = arena, .layout_db = "" };
        var problem: Problem = .{};
        options.set(name, sample, &problem) catch {
            std.debug.print("`{s} = {s}`: {s}\n", .{ name, sample, problem.message() });
            return error.Rejected;
        };
    }
}

test "the example config is valid with every line uncommented" {
    const io = std.testing.io;
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // Tests run from the repository's root.
    const example = try Io.Dir.cwd().readFileAlloc(io, "config.example.toml", arena, .limited(1 << 16));
    var uncommented: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, example, '\n');
    while (lines.next()) |line| {
        // "# width = 780" is a setting ("# " then a word then " ="); other
        // comments ("# Twikey settings…") stay comments.
        const rest = if (std.mem.startsWith(u8, line, "# ")) line[2..] else "";
        const word_end = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
        const setting = std.mem.startsWith(u8, rest[word_end..], " =");
        try uncommented.appendSlice(arena, if (setting) line[2..] else line);
        try uncommented.append(arena, '\n');
    }
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = uncommented.items });
    const path = try tmp.dir.realPathFileAlloc(io, "config.toml", arena);
    var environ: std.process.Environ.Map = .init(arena);
    var problem: Problem = .{};
    const options = Options.parse(arena, io, &environ, &.{ "--config", path }, &problem) catch {
        std.debug.print("config.example.toml: {s}\n", .{problem.message()});
        return error.InvalidExample;
    };
    try std.testing.expect(options.config_path != null);
}

test "ghost is off unless asked for" {
    var problem: Problem = .{};
    var options: Options = .{ .arena = std.testing.allocator, .layout_db = "" };
    try std.testing.expectEqual(Ghost.off, options.ghost);
    try options.set("ghost", "original", &problem);
    try std.testing.expectEqual(Ghost.original, options.ghost);
    try options.set("ghost", "", &problem);
    try std.testing.expectEqual(Ghost.off, options.ghost);
    try std.testing.expectError(error.Invalid, options.set("ghost", "on", &problem));
    try std.testing.expectEqualStrings("expected one of off, original, ripple", problem.message());
}

test "flags override the config file" {
    const io = std.testing.io;
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "width = 600\nstyle = \"neon\"\n" });
    const path = try tmp.dir.realPathFileAlloc(io, "config.toml", arena);
    var environ: std.process.Environ.Map = .init(arena);
    var problem: Problem = .{};
    const options = try Options.parse(arena, io, &environ, &.{ "--config", path, "--width", "900" }, &problem);
    try std.testing.expectEqual(900, options.width);
    try std.testing.expectEqual(Style.neon, options.style);
    try std.testing.expectError(error.Invalid, Options.parse(arena, io, &environ, &.{ "--config", path, "--colour", "red" }, &problem));
    try std.testing.expectEqualStrings("invalid --colour; use --help: unknown setting `colour`", problem.message());
}

test "--help and the example config list every style and filter, in order" {
    const io = std.testing.io;
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // Tests run from the repository's root.
    const example = try Io.Dir.cwd().readFileAlloc(io, "config.example.toml", arena, .limited(1 << 16));
    for ([_][2][]const u8{ .{ "style STYLE", Style.names }, .{ "filter FILTER", Filter.names }, .{ "ghost GHOST", Ghost.names } }) |setting| {
        // --help: "classic|outline|…", maybe across lines, then "(default …".
        const start = std.mem.indexOf(u8, help, setting[0]).? + setting[0].len;
        const end = std.mem.indexOfPos(u8, help, start, "(default").?;
        var from_help: std.ArrayList(u8) = .empty;
        var words = std.mem.tokenizeAny(u8, help[start..end], "| \n");
        while (words.next()) |word| try from_help.print(arena, "{s}{s}", .{ if (from_help.items.len > 0) ", " else "", word });
        try std.testing.expectEqualStrings(setting[1], from_help.items);
        // config.example.toml: the comment on the setting's line.
        const name = setting[0][0..std.mem.indexOfScalar(u8, setting[0], ' ').?];
        const line_start = std.mem.indexOf(u8, example, try std.fmt.allocPrint(arena, "# {s} =", .{name})).?;
        const line = example[line_start..std.mem.indexOfScalarPos(u8, example, line_start, '\n').?];
        const comment = line[std.mem.lastIndexOf(u8, line, "# ").? + 2 ..];
        try std.testing.expectEqualStrings(setting[1], comment);
    }
}

test "crt = true is the older form of filter = \"crt\"" {
    var options: Options = .{ .arena = std.testing.allocator, .layout_db = "" };
    var problem: Problem = .{};
    try options.set("crt", "true", &problem);
    try std.testing.expectEqual(Filter.crt, options.filter);
    try options.set("crt", "false", &problem);
    try std.testing.expectEqual(Filter.none, options.filter);
    // Off leaves another filter alone, wherever the line is.
    try options.set("filter", "manga", &problem);
    try options.set("crt", "false", &problem);
    try std.testing.expectEqual(Filter.manga, options.filter);
}
