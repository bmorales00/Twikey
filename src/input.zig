//! The keyboard's input devices (evdev): which key codes it sends. The
//! fallback when physical reports aren't available, and the source for the
//! modifier chips, the lever, the fighter and the key history.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const c = @import("c");
const vendor_id = @import("board.zig").vendor_id;

/// An open input device: its /dev/input/eventN name and descriptor.
pub const Device = struct {
    /// "event7": what /dev/input/ and /sys/class/input/ call it.
    name: [32]u8,
    name_len: usize,
    fd: c_int,

    pub fn nameSlice(device: *const Device) []const u8 {
        return device.name[0..device.name_len];
    }
};

/// Where sysfs lists the input devices.
const sys_input = "/sys/class/input";

/// Whether input device `name` in `class` (sysfs's input class folder) is a
/// ZSA keyboard's: opening every device to ask costs a quarter of a second
/// on some systems.
fn isZsa(io: Io, arena: Allocator, class: []const u8, name: []const u8) bool {
    const vendor_path = std.fs.path.join(arena, &.{ class, name, "device/id/vendor" }) catch return false;
    if (Io.Dir.cwd().readFileAlloc(io, vendor_path, arena, .limited(64))) |vendor| {
        if (std.fmt.parseInt(u16, std.mem.trim(u8, vendor, &std.ascii.whitespace), 16) catch null == vendor_id) return true;
    } else |_| {}
    const name_path = std.fs.path.join(arena, &.{ class, name, "device/name" }) catch return false;
    const device_name = Io.Dir.cwd().readFileAlloc(io, name_path, arena, .limited(512)) catch return false;
    var lower: [512]u8 = undefined;
    const text = std.ascii.lowerString(&lower, device_name[0..@min(device_name.len, lower.len)]);
    return std.mem.indexOf(u8, text, "moonlander") != null or std.mem.indexOf(u8, text, "zsa") != null;
}

/// An open device and the key codes it holds down.
pub const Source = struct {
    device: Device,
    pressed: std.StaticBitSet(c.KEY_CNT) = .empty,
};

/// Opens every ZSA keyboard interface not open yet, adding them to
/// `sources`; call again when devices appear (a replug or a flash).
pub fn scan(io: Io, gpa: Allocator, sources: *std.ArrayList(Source)) void {
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    var dir = Io.Dir.cwd().openDir(io, sys_input, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var entries = dir.iterate();
    while (entries.next(io) catch null) |entry| {
        if (!std.mem.startsWith(u8, entry.name, "event") or entry.name.len > 31) continue;
        if (!isZsa(io, arena, sys_input, entry.name)) continue;
        const already = for (sources.items) |*source| {
            if (std.mem.eql(u8, source.device.nameSlice(), entry.name)) break true;
        } else false;
        if (already) continue;
        var path: [64]u8 = undefined;
        const path_z = std.fmt.bufPrintSentinel(&path, "/dev/input/{s}", .{entry.name}, 0) catch continue;
        // Unreadable without the input group; the caller says so.
        const fd = c.open(path_z, c.O_RDONLY | c.O_NONBLOCK | c.O_CLOEXEC);
        if (fd < 0) continue;
        var device: Device = .{ .name = undefined, .name_len = entry.name.len, .fd = fd };
        @memcpy(device.name[0..entry.name.len], entry.name);
        sources.append(gpa, .{ .device = device }) catch {
            _ = c.close(fd);
            continue;
        };
    }
}

/// One key event: its code and whether it went down (1) or up (0). Repeats
/// (2) and other event types are skipped.
pub const KeyEvent = struct { code: u16, pressed: bool };

/// What reading a device gave: the key events it had queued, or that it is
/// gone (unplugged, or the keyboard was flashed).
pub const Read = union(enum) {
    events: []const KeyEvent,
    gone,
};

/// Reads what a device has queued (it is non-blocking) into `out`.
pub fn read(device: *const Device, out: []KeyEvent, trace: bool) Read {
    var raw: [64]c.struct_input_event = undefined;
    var count: usize = 0;
    while (true) {
        const result = c.read(device.fd, &raw, @sizeOf(@TypeOf(raw)));
        if (result < 0) {
            const errno = std.c._errno().*;
            if (errno == c.EAGAIN or errno == c.EINTR) break;
            return .gone;
        }
        if (result == 0) return .gone;
        const events = raw[0 .. @as(usize, @intCast(result)) / @sizeOf(c.struct_input_event)];
        for (events) |event| {
            if (event.type != c.EV_KEY) continue;
            if (trace) std.debug.print("/dev/input/{s}\tcode={d}\tvalue={d}\n", .{ device.nameSlice(), event.code, event.value });
            if (event.value != 0 and event.value != 1) continue;
            if (count < out.len) {
                out[count] = .{ .code = event.code, .pressed = event.value == 1 };
                count += 1;
            }
        }
    }
    return .{ .events = out[0..count] };
}

test "input devices are the keyboard's by vendor id, or by name without one" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][2][]const u8{
        .{ "event3/device/id/vendor", "3297\n" },
        .{ "event4/device/id/vendor", "046d\n" },
        .{ "event4/device/name", "Logitech USB Receiver\n" },
        .{ "event5/device/name", "ZSA Technology Labs Voyager Keyboard\n" },
    }) |file| {
        try tmp.dir.createDirPath(io, std.fs.path.dirname(file[0]).?);
        try tmp.dir.writeFile(io, .{ .sub_path = file[0], .data = file[1] });
    }
    const class = try tmp.dir.realPathFileAlloc(io, ".", arena);
    try std.testing.expect(isZsa(io, arena, class, "event3"));
    try std.testing.expect(!isZsa(io, arena, class, "event4"));
    try std.testing.expect(isZsa(io, arena, class, "event5"));
    try std.testing.expect(!isZsa(io, arena, class, "event9"));
}
