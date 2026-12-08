//! One overlay at a time. The running one holds an exclusive lock on
//! `$XDG_RUNTIME_DIR/twikey/instance.lock` with its PID inside, so `--toggle`
//! finds it with one file read instead of a search through `/proc`, and the
//! kernel frees the lock however the process ends. Also the log file and
//! desktop notifications.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("c");
const Problem = @import("problem.zig").Problem;

/// `$XDG_RUNTIME_DIR/twikey`, created private to the user.
fn runtimeDir(arena: Allocator, environ: *const std.process.Environ.Map, problem: *Problem) ![:0]const u8 {
    const base = environ.get("XDG_RUNTIME_DIR") orelse {
        problem.set("XDG_RUNTIME_DIR is not set; a graphical user session is needed", .{});
        return error.NoRuntimeDir;
    };
    const dir = try std.fmt.allocPrintSentinel(arena, "{s}/twikey", .{base}, 0);
    if (c.mkdir(dir, 0o700) != 0 and std.c._errno().* != c.EEXIST) {
        problem.set("cannot create {s}", .{dir});
        return error.NoRuntimeDir;
    }
    return dir;
}

pub const Claim = union(enum) {
    /// No overlay was running; this process holds the lock now (keep the
    /// descriptor open for as long as it runs).
    ours: c_int,
    /// Another overlay holds the lock: its PID, if it has written it yet.
    running: ?c.pid_t,
};

pub fn claim(arena: Allocator, environ: *const std.process.Environ.Map, problem: *Problem) !Claim {
    const dir = try runtimeDir(arena, environ, problem);
    const path = try std.fmt.allocPrintSentinel(arena, "{s}/instance.lock", .{dir}, 0);
    // O_CLOEXEC: a restart's exec frees the lock and the new start claims it.
    const fd = c.open(path, c.O_RDWR | c.O_CREAT | c.O_CLOEXEC, @as(c_uint, 0o600));
    if (fd < 0) {
        problem.set("cannot open {s}", .{path});
        return error.Lock;
    }
    if (c.flock(fd, c.LOCK_EX | c.LOCK_NB) == 0) {
        _ = c.ftruncate(fd, 0);
        var buffer: [16]u8 = undefined;
        const pid = std.fmt.bufPrint(&buffer, "{d}", .{c.getpid()}) catch unreachable;
        _ = c.write(fd, pid.ptr, pid.len);
        return .{ .ours = fd };
    }
    defer _ = c.close(fd);
    if (std.c._errno().* != c.EWOULDBLOCK) {
        problem.set("cannot lock {s}", .{path});
        return error.Lock;
    }
    var buffer: [16]u8 = undefined;
    const length = c.read(fd, &buffer, buffer.len);
    if (length <= 0) return .{ .running = null };
    const text = std.mem.trim(u8, buffer[0..@intCast(length)], &std.ascii.whitespace);
    return .{ .running = std.fmt.parseInt(c.pid_t, text, 10) catch null };
}

/// Asks the overlay with `pid` to quit.
pub fn stop(pid: c.pid_t, problem: *Problem) !void {
    if (c.kill(pid, c.SIGTERM) != 0) {
        problem.set("cannot stop the running overlay", .{});
        return error.Stop;
    }
}

/// Sends this process's output to `overlay.log`, replacing the last run's,
/// as a launcher or keybind gives it nowhere useful to go.
pub fn logToFile(arena: Allocator, environ: *const std.process.Environ.Map, problem: *Problem) !void {
    const dir = try runtimeDir(arena, environ, problem);
    const path = try std.fmt.allocPrintSentinel(arena, "{s}/overlay.log", .{dir}, 0);
    const fd = c.open(path, c.O_WRONLY | c.O_CREAT | c.O_TRUNC | c.O_CLOEXEC, @as(c_uint, 0o600));
    if (fd < 0) {
        problem.set("cannot write {s}", .{path});
        return error.Log;
    }
    defer _ = c.close(fd);
    _ = c.dup2(fd, c.STDOUT_FILENO);
    _ = c.dup2(fd, c.STDERR_FILENO);
}

/// Something the user should know about, but no reason to stop: printed to
/// the log as "summary: body" and shown as a desktop notification.
pub fn warn(summary: []const u8, body: []const u8) void {
    std.debug.print("{s}: {s}\n", .{ summary, body });
    notify(summary, body);
}

/// A desktop notification, when a notification daemon is around; failures
/// are ignored. Runs `notify-send` in a grandchild so nothing waits on it
/// and no zombie is left behind.
fn notify(summary: []const u8, body: []const u8) void {
    var summary_buffer: [256]u8 = undefined;
    var body_buffer: [1024]u8 = undefined;
    const summary_z = std.fmt.bufPrintSentinel(&summary_buffer, "{s}", .{summary}, 0) catch return;
    const body_z = std.fmt.bufPrintSentinel(&body_buffer, "{s}", .{body}, 0) catch return;
    const child = c.fork();
    if (child < 0) return;
    if (child == 0) {
        if (c.fork() == 0) {
            const argv = [_:null]?[*:0]const u8{ "notify-send", "--app-name", "Twikey", "--urgency", "critical", "--icon", "twikey", summary_z, body_z };
            _ = c.execvp("notify-send", @ptrCast(&argv));
        }
        c._exit(0);
    }
    _ = c.waitpid(child, null, 0);
}
