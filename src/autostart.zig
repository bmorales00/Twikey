//! `twikey --autostart on|off`: start the overlay at login, or stop doing
//! so. It adds or removes a launcher entry in the XDG autostart folder
//! (`~/.config/autostart`), which most desktops and session managers start
//! at login. It runs `twikey --start`, which starts the overlay unless it is
//! already running, so a second start at login does no harm.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const config = @import("config.zig");
const Problem = @import("problem.zig").Problem;

const file_name = "twikey.desktop";

/// `~/.config/autostart/twikey.desktop`.
pub fn entryPath(arena: Allocator, environ: *const std.process.Environ.Map) !?[]u8 {
    const dir = try config.autostartDir(arena, environ) orelse return null;
    return try std.fs.path.join(arena, &.{ dir, file_name });
}

/// Turns starting at login on or off (`setting` is "on" or "off"), and says
/// what it did.
pub fn run(io: Io, arena: Allocator, environ: *const std.process.Environ.Map, setting: []const u8, out: *Io.Writer, problem: *Problem) !void {
    const path = try entryPath(arena, environ) orelse {
        problem.set("HOME is not set, so there is no autostart folder", .{});
        return error.Autostart;
    };
    if (std.mem.eql(u8, setting, "on")) {
        try Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(path).?);
        const entry = try desktopEntry(arena, try config.executablePath(io, arena));
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = entry });
        try out.print("Twikey now starts at login ({s}). `twikey --autostart off` undoes it.\n", .{path});
    } else if (std.mem.eql(u8, setting, "off")) {
        Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => return out.writeAll("Twikey wasn't set to start at login.\n"),
            else => return err,
        };
        try out.print("Twikey no longer starts at login (removed {s}).\n", .{path});
    } else {
        problem.set("--autostart takes on or off, not `{s}`", .{setting});
        return error.Autostart;
    }
}

/// The autostart entry, starting the binary at `program`.
fn desktopEntry(arena: Allocator, program: []const u8) ![]u8 {
    return std.fmt.allocPrint(arena,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Twikey
        \\Comment=Start the overlay of your ZSA keyboard at login
        \\Exec={s} --start
        \\Icon=twikey
        \\Terminal=false
        \\NoDisplay=true
        \\
    , .{try execQuoted(arena, program)});
}

/// `program` as the desktop entry spec wants it on an `Exec=` line: as is,
/// or in double quotes with `"`, `` ` ``, `$` and `\` escaped when it has
/// spaces or any of those.
fn execQuoted(arena: Allocator, program: []const u8) ![]const u8 {
    const special = " \t\"`$\\";
    if (std.mem.indexOfAny(u8, program, special) == null) return program;
    var quoted: std.ArrayList(u8) = .empty;
    try quoted.append(arena, '"');
    for (program) |character| {
        if (std.mem.indexOfScalar(u8, special[2..], character) != null) try quoted.append(arena, '\\');
        try quoted.append(arena, character);
    }
    try quoted.append(arena, '"');
    return quoted.items;
}

test "an Exec path with spaces is quoted, special characters escaped" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("/usr/bin/twikey", try execQuoted(arena, "/usr/bin/twikey"));
    try std.testing.expectEqualStrings("\"/home/a b/twikey\"", try execQuoted(arena, "/home/a b/twikey"));
    try std.testing.expectEqualStrings("\"/home/\\$x/twikey\"", try execQuoted(arena, "/home/$x/twikey"));
}

test "on writes the entry, off removes it" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("XDG_CONFIG_HOME", try tmp.dir.realPathFileAlloc(io, ".", arena));
    var buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    var problem: Problem = .{};
    const path = (try entryPath(arena, &environ)).?;
    try run(io, arena, &environ, "on", &out, &problem);
    const entry = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4096));
    try std.testing.expect(std.mem.indexOf(u8, entry, " --start\n") != null);
    try run(io, arena, &environ, "off", &out, &problem);
    try std.testing.expect(!config.isFile(io, path));
    try std.testing.expectError(error.Autostart, run(io, arena, &environ, "maybe", &out, &problem));
}
