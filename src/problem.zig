//! A message for the user about what went wrong. Zig errors are names without
//! text, so a function that can fail in a way the user should read about
//! takes a `*Problem`, fills it in, and returns an error; the caller shows
//! `problem.message()`.

const std = @import("std");

pub const Problem = struct {
    buffer: [1024]u8 = undefined,
    len: usize = 0,

    /// Sets the message (cut short if it doesn't fit).
    pub fn set(problem: *Problem, comptime format: []const u8, args: anytype) void {
        // On overflow bufPrint has filled the whole buffer before failing.
        const written = std.fmt.bufPrint(&problem.buffer, format, args) catch problem.buffer[0..];
        problem.len = written.len;
    }

    /// Puts more context in front of the message: "context: message".
    pub fn wrap(problem: *Problem, comptime format: []const u8, args: anytype) void {
        var old: [1024]u8 = undefined;
        const inner = old[0..problem.len];
        @memcpy(inner, problem.buffer[0..problem.len]);
        if (inner.len == 0) {
            problem.set(format, args);
        } else {
            problem.set(format ++ ": {s}", args ++ .{inner});
        }
    }

    pub fn message(problem: *const Problem) []const u8 {
        return problem.buffer[0..problem.len];
    }

    /// The message, or null when nothing has been set.
    pub fn found(problem: *const Problem) ?[]const u8 {
        return if (problem.len > 0) problem.message() else null;
    }
};

test "wrap adds context in front" {
    var problem: Problem = .{};
    problem.set("expected true or false, got {s}", .{"yes"});
    problem.wrap("{s}:{d}: invalid `{s}`", .{ "config.toml", 3, "split" });
    try std.testing.expectEqualStrings(
        "config.toml:3: invalid `split`: expected true or false, got yes",
        problem.message(),
    );
}
