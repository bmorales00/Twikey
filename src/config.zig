//! Optional `config.toml`, and the folders Twikey reads its files from.
//!
//! The file is a simple subset of TOML: `key = value` lines, `#` comments,
//! values bare or in "double" or 'single' quotes. No sections, arrays or
//! tables; settings are flat, so a few dozen lines read them. Unquoted text
//! (`style = neon`) is accepted too, though real TOML wants quotes.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Problem = @import("problem.zig").Problem;

/// `$XDG_CONFIG_HOME/twikey`, by default `~/.config/twikey`.
pub fn configDir(arena: Allocator, environ: *const std.process.Environ.Map) !?[]u8 {
    return xdgDir(arena, environ.get("XDG_CONFIG_HOME"), environ.get("HOME"), ".config", "twikey");
}

/// `$XDG_DATA_HOME/twikey`, by default `~/.local/share/twikey`.
pub fn dataDir(arena: Allocator, environ: *const std.process.Environ.Map) !?[]u8 {
    return xdgDir(arena, environ.get("XDG_DATA_HOME"), environ.get("HOME"), ".local/share", "twikey");
}

/// `$XDG_CACHE_HOME/io.zsa.keymapp/layouts`, by default
/// `~/.cache/io.zsa.keymapp/layouts`: where newer Keymapp caches layouts.
pub fn keymappCacheDir(arena: Allocator, environ: *const std.process.Environ.Map) !?[]u8 {
    return xdgDir(arena, environ.get("XDG_CACHE_HOME"), environ.get("HOME"), ".cache", "io.zsa.keymapp/layouts");
}

/// `$XDG_CONFIG_HOME/autostart`, by default `~/.config/autostart`: what to
/// start at login.
pub fn autostartDir(arena: Allocator, environ: *const std.process.Environ.Map) !?[]u8 {
    return xdgDir(arena, environ.get("XDG_CONFIG_HOME"), environ.get("HOME"), ".config", "autostart");
}

/// `<base>/<name>`, the base being the XDG variable's `value` when it is an
/// absolute path (the spec says to ignore others), else `fallback` in `home`.
fn xdgDir(arena: Allocator, value: ?[]const u8, home: ?[]const u8, fallback: []const u8, name: []const u8) !?[]u8 {
    if (value) |base| {
        if (std.fs.path.isAbsolute(base)) return try std.fs.path.join(arena, &.{ base, name });
    }
    const home_dir = home orelse return null;
    return try std.fs.path.join(arena, &.{ home_dir, fallback, name });
}

/// The running executable's folder: a checkout, when run from one.
pub fn executableDir(io: Io, arena: Allocator) ?[]u8 {
    return std.process.executableDirPathAlloc(io, arena) catch null;
}

/// The running executable's path. A rebuilt binary leaves the running one
/// marked "(deleted)"; the path is the new one's.
pub fn executablePath(io: Io, arena: Allocator) ![]const u8 {
    const path = try std.process.executablePathAlloc(io, arena);
    const suffix = " (deleted)";
    return if (std.mem.endsWith(u8, path, suffix)) path[0 .. path.len - suffix.len] else path;
}

pub fn isFile(io: Io, path: []const u8) bool {
    return isKind(io, path, .file);
}

pub fn isDir(io: Io, path: []const u8) bool {
    return isKind(io, path, .directory);
}

fn isKind(io: Io, path: []const u8, kind: Io.File.Kind) bool {
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return stat.kind == kind;
}

/// `sub_path` in `dir` (one of Twikey's XDG folders), else beside the
/// executable (a checkout's), whichever exists as a `kind`. With neither,
/// the first, where one belongs.
pub fn xdgOrBeside(io: Io, arena: Allocator, dir: ?[]const u8, sub_path: []const u8, kind: Io.File.Kind) !?[]u8 {
    var candidates: [2]?[]u8 = .{ null, null };
    if (dir) |xdg| candidates[0] = try std.fs.path.join(arena, &.{ xdg, sub_path });
    if (executableDir(io, arena)) |beside| candidates[1] = try std.fs.path.join(arena, &.{ beside, sub_path });
    for (candidates) |candidate| {
        if (candidate) |path| if (isKind(io, path, kind)) return path;
    }
    return candidates[0] orelse candidates[1];
}

/// The config file: `config.toml` in `configDir()`, else the one beside the
/// executable (a checkout's). With neither, the first, where one belongs.
pub fn defaultPath(io: Io, arena: Allocator, environ: *const std.process.Environ.Map) !?[]u8 {
    return xdgOrBeside(io, arena, try configDir(arena, environ), "config.toml", .file);
}

/// Reads `path` and calls `settings.set(key, value, problem)` for each
/// setting. A missing file is only an error when `required` (an explicit
/// `--config`).
pub fn load(io: Io, gpa: Allocator, path: []const u8, required: bool, problem: *Problem, settings: anytype) !void {
    const contents = Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch |err| {
        if (!required) return;
        problem.set("cannot read {s}: {t}", .{ path, err });
        return error.Config;
    };
    defer gpa.free(contents);
    var lines = std.mem.splitScalar(u8, contents, '\n');
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        const line = std.mem.trim(u8, stripComment(raw), &std.ascii.whitespace);
        if (line.len == 0) continue;
        if (line[0] == '[') {
            problem.set("{s}:{d}: sections like `{s}` aren't supported; settings are plain `key = value` lines", .{ path, number, line });
            return error.Config;
        }
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse {
            problem.set("{s}:{d}: expected `key = value`", .{ path, number });
            return error.Config;
        };
        const key = std.mem.trim(u8, line[0..equals], &std.ascii.whitespace);
        const value = unquote(std.mem.trim(u8, line[equals + 1 ..], &std.ascii.whitespace));
        settings.set(key, value, problem) catch {
            problem.wrap("{s}:{d}: invalid `{s}`", .{ path, number, key });
            return error.Config;
        };
    }
}

/// `line` up to its comment: a `#` outside quotes, so quoted colours like
/// `arcade_palette = "name:#3060ff"` keep theirs.
fn stripComment(line: []const u8) []const u8 {
    // The quote character of the string we are inside, if any.
    var open: ?u8 = null;
    for (line, 0..) |character, index| {
        if (open) |quote| {
            if (character == quote) open = null;
            continue;
        }
        switch (character) {
            '"', '\'' => open = character,
            '#' => return line[0..index],
            else => {},
        }
    }
    return line;
}

/// `value` without its quotes when it is quoted ("…" or '…'), else as is.
pub fn unquote(value: []const u8) []const u8 {
    if (value.len >= 2 and (value[0] == '"' or value[0] == '\'') and value[value.len - 1] == value[0]) {
        return value[1 .. value.len - 1];
    }
    return value;
}

pub fn parseBool(value: []const u8, problem: *Problem) !bool {
    if (std.mem.eql(u8, value, "true")) return true;
    if (std.mem.eql(u8, value, "false")) return false;
    problem.set("expected true or false, got {s}", .{value});
    return error.Invalid;
}

test "xdg folders use absolute variables, else home" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const home = "/home/someone";
    try std.testing.expectEqualStrings("/home/someone/.config/twikey", (try xdgDir(arena, null, home, ".config", "twikey")).?);
    try std.testing.expectEqualStrings("/xdg/config/autostart", (try xdgDir(arena, "/xdg/config", home, ".config", "autostart")).?);
    try std.testing.expectEqualStrings("/home/someone/.config/twikey", (try xdgDir(arena, "relative", home, ".config", "twikey")).?);
    try std.testing.expectEqual(null, try xdgDir(arena, null, null, ".config", "twikey"));
}

const Seen = struct {
    arena: Allocator,
    pairs: std.ArrayList([2][]const u8) = .empty,

    fn set(seen: *Seen, key: []const u8, value: []const u8, _: *Problem) !void {
        try seen.pairs.append(seen.arena, .{ try seen.arena.dupe(u8, key), try seen.arena.dupe(u8, value) });
    }
};

test "reads settings and skips comments" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{
        .sub_path = "config.toml",
        .data = "# comment\nwidth = 600\n\nposition = \"bottom-left\" # trailing\n" ++
            "arcade_palette = \"name:#3060ff, theme\" # colours keep their #\n",
    });
    const path = try tmp.dir.realPathFileAlloc(io, "config.toml", arena);
    var seen: Seen = .{ .arena = arena };
    var problem: Problem = .{};
    try load(io, std.testing.allocator, path, true, &problem, &seen);
    try std.testing.expectEqual(3, seen.pairs.items.len);
    const expected = [_][2][]const u8{ .{ "width", "600" }, .{ "position", "bottom-left" }, .{ "arcade_palette", "name:#3060ff, theme" } };
    for (expected, seen.pairs.items) |want, got| {
        try std.testing.expectEqualStrings(want[0], got[0]);
        try std.testing.expectEqualStrings(want[1], got[1]);
    }
}

test "quotes: double, single or none; # inside quotes stays" {
    try std.testing.expectEqualStrings("neon", unquote("\"neon\""));
    try std.testing.expectEqualStrings("neon", unquote("'neon'"));
    try std.testing.expectEqualStrings("neon", unquote("neon"));
    // Only a matching pair counts as quotes.
    try std.testing.expectEqualStrings("\"neon", unquote("\"neon"));
    try std.testing.expectEqualStrings("'neon\"", unquote("'neon\""));
    try std.testing.expectEqualStrings("palette = 'a:#3060ff' ", stripComment("palette = 'a:#3060ff' # blue"));
    try std.testing.expectEqualStrings("palette = \"a:#3060ff\" ", stripComment("palette = \"a:#3060ff\" # blue"));
    try std.testing.expectEqualStrings("width = 600 ", stripComment("width = 600 # it's wide"));
}

test "sections are refused with a clear message" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "width = 600\n[arcade]\n" });
    const path = try tmp.dir.realPathFileAlloc(io, "config.toml", arena);
    var seen: Seen = .{ .arena = arena };
    var problem: Problem = .{};
    try std.testing.expectError(error.Config, load(io, std.testing.allocator, path, true, &problem, &seen));
    try std.testing.expect(std.mem.endsWith(u8, problem.message(), ":2: sections like `[arcade]` aren't supported; settings are plain `key = value` lines"));
}

test "a missing optional file is fine, a required one is not" {
    const io = std.testing.io;
    var seen: Seen = .{ .arena = std.testing.allocator };
    var problem: Problem = .{};
    try load(io, std.testing.allocator, "/nonexistent/twikey/config.toml", false, &problem, &seen);
    try std.testing.expectError(error.Config, load(io, std.testing.allocator, "/nonexistent/twikey/config.toml", true, &problem, &seen));
}
