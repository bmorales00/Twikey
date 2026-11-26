//! Oryx's raw-HID reports: physical key positions and layer changes. The
//! keyboard only sends them once a host connects, so the overlay connects
//! itself, as Keymapp does; Keymapp need not run.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const c = @import("c");
const board_mod = @import("board.zig");
const Board = board_mod.Board;

/// Oryx's connect command ("pairing init", 1), which starts the reports and
/// needs no confirmation since QMK 25; the keyboard answers with its layer.
/// Another host connecting too only makes it announce the layer again.
/// hidraw takes the report number first, 0 for this unnumbered 32-byte
/// report.
const connect_command: [33]u8 = blk: {
    var packet: [33]u8 = @splat(0);
    packet[1] = 1;
    break :blk packet;
};

/// A connected ZSA keyboard: which board it is, and its firmware id. Oryx
/// firmware sets the USB serial number to `<layout>/<revision>`, the ids
/// Keymapp caches the layout under.
pub const Keyboard = struct {
    board: Board,
    firmware: ?[]const u8,
};

fn readText(io: Io, arena: Allocator, path: []const u8) ?[]const u8 {
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4096)) catch return null;
    return std.mem.trim(u8, text, &std.ascii.whitespace);
}

/// The connected ZSA keyboard; the first in sysfs order if there are several.
pub fn keyboard(io: Io, arena: Allocator) ?Keyboard {
    var dir = Io.Dir.cwd().openDir(io, "/sys/bus/usb/devices", .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var entries = dir.iterate();
    while (entries.next(io) catch null) |entry| names.append(arena, arena.dupe(u8, entry.name) catch return null) catch return null;
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);
    for (names.items) |name| {
        if (usbId(io, arena, name, "idVendor") != board_mod.vendor_id) continue;
        const board = Board.fromProductId(usbId(io, arena, name, "idProduct") orelse continue) orelse continue;
        const serial_path = std.fs.path.join(arena, &.{ "/sys/bus/usb/devices", name, "serial" }) catch return null;
        const serial = readText(io, arena, serial_path);
        return .{ .board = board, .firmware = if (serial) |text| (if (text.len > 0) text else null) else null };
    }
    return null;
}

/// A hex id from a USB device's sysfs folder (`idVendor`, `idProduct`).
fn usbId(io: Io, arena: Allocator, device: []const u8, file: []const u8) ?u16 {
    const path = std.fs.path.join(arena, &.{ "/sys/bus/usb/devices", device, file }) catch return null;
    const text = readText(io, arena, path) orelse return null;
    return std.fmt.parseInt(u16, text, 16) catch null;
}

pub const Device = struct { path: []const u8, board: Board };

/// The raw-HID interface of a connected ZSA keyboard, and which board it is.
pub fn devicePath(io: Io, arena: Allocator) ?Device {
    var dir = Io.Dir.cwd().openDir(io, "/sys/class/hidraw", .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var entries = dir.iterate();
    while (entries.next(io) catch null) |entry| {
        const uevent = std.fs.path.join(arena, &.{ "/sys/class/hidraw", entry.name, "device/uevent" }) catch continue;
        const info = Io.Dir.cwd().readFileAlloc(io, uevent, arena, .limited(8192)) catch continue;
        var lines = std.mem.splitScalar(u8, info, '\n');
        const board = while (lines.next()) |line| {
            if (hidBoard(line)) |found| break found;
        } else continue;
        const descriptor_path = std.fs.path.join(arena, &.{ "/sys/class/hidraw", entry.name, "device/report_descriptor" }) catch continue;
        const descriptor = Io.Dir.cwd().readFileAlloc(io, descriptor_path, arena, .limited(8192)) catch continue;
        // QMK raw usage page FF60, usage 61. Exclude ordinary keyboard reports.
        if (std.mem.startsWith(u8, descriptor, &.{ 0x06, 0x60, 0xff, 0x09, 0x61 })) {
            return .{ .path = std.fs.path.join(arena, &.{ "/dev", entry.name }) catch continue, .board = board };
        }
    }
    return null;
}

/// The board a uevent's `HID_ID=<bus>:<vendor>:<product>` line names.
fn hidBoard(line: []const u8) ?Board {
    if (!std.mem.startsWith(u8, line, "HID_ID=")) return null;
    var ids = std.mem.splitScalar(u8, line["HID_ID=".len..], ':');
    _ = ids.next() orelse return null;
    const vendor = std.fmt.parseInt(u32, ids.next() orelse return null, 16) catch return null;
    const product = std.fmt.parseInt(u32, ids.next() orelse return null, 16) catch return null;
    if (vendor != board_mod.vendor_id) return null;
    return Board.fromProductId(std.math.cast(u16, product) orelse return null);
}

/// Opens the raw-HID interface and asks the keyboard to report, returning a
/// non-blocking descriptor. Without write access it only listens, and
/// reports start once Keymapp connects.
pub fn connect(path: []const u8) ?c_int {
    var buffer: [256]u8 = undefined;
    const path_z = std.fmt.bufPrintSentinel(&buffer, "{s}", .{path}, 0) catch return null;
    const fd = c.open(path_z, c.O_RDWR | c.O_NONBLOCK | c.O_CLOEXEC);
    if (fd >= 0) {
        if (c.write(fd, &connect_command, connect_command.len) != connect_command.len) {
            std.debug.print("Cannot ask {s} to report\n", .{path});
        }
        return fd;
    }
    const read_only = c.open(path_z, c.O_RDONLY | c.O_NONBLOCK | c.O_CLOEXEC);
    return if (read_only >= 0) read_only else null;
}

/// For `--diagnose`: the raw-HID interface and how far it can be opened.
pub fn rawHidSummary(io: Io, arena: Allocator, writer: *std.Io.Writer) !void {
    const device = devicePath(io, arena) orelse return writer.writeAll("no ZSA raw-HID interface found");
    const path_z = try arena.dupeSentinel(u8, device.path, 0);
    const access = blk: {
        const read_write = c.open(path_z, c.O_RDWR | c.O_CLOEXEC);
        if (read_write >= 0) {
            _ = c.close(read_write);
            break :blk "read/write";
        }
        const read_only = c.open(path_z, c.O_RDONLY | c.O_CLOEXEC);
        if (read_only >= 0) {
            _ = c.close(read_only);
            break :blk "read only; key positions start once Keymapp connects";
        }
        break :blk "no access; ZSA's udev rules (the ones Keymapp needs) grant it";
    };
    try writer.print("{s} ({s})", .{ device.path, access });
}

/// What a raw-HID report says.
pub const Report = union(enum) {
    layer: i32,
    key: struct { index: usize, pressed: bool },
};

/// Unnumbered 32-byte raw HID reports; 0xFE terminates the meaningful part.
/// Key reports are [6 down | 7 up, col, row, 0xFE].
pub fn decode(board: Board, packet: []const u8) ?Report {
    if (packet.len != 32) return null;
    switch (packet[0]) {
        5 => if (packet[2] == 0xfe) return .{ .layer = packet[1] },
        6, 7 => if (packet[3] == 0xfe) {
            const index = board.matrixIndex(packet[2], packet[1]) orelse return null;
            return .{ .key = .{ .index = index, .pressed = packet[0] == 6 } };
        },
        else => {},
    }
    return null;
}

test "the V Split key is one physical key on press and release" {
    var packet: [32]u8 = @splat(0);
    packet[0..4].* = .{ 6, 2, 2, 0xfe };
    const down = decode(.moonlander, &packet).?;
    try std.testing.expectEqual(@as(usize, 16), down.key.index);
    try std.testing.expect(down.key.pressed);
    packet[0] = 7;
    try std.testing.expect(!decode(.moonlander, &packet).?.key.pressed);
    try std.testing.expectEqual(null, decode(.moonlander, packet[0..4]));
}

test "connect is Oryx's pairing init as one unnumbered report" {
    try std.testing.expectEqual(33, connect_command.len);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1 }, connect_command[0..2]);
    for (connect_command[2..]) |byte| try std.testing.expectEqual(0, byte);
    // The keyboard's reply (pairing success) is no key or layer event.
    var reply: [32]u8 = @splat(0);
    reply[0..2].* = .{ 4, 0xfe };
    try std.testing.expectEqual(null, decode(.moonlander, &reply));
}

test "Voyager reports use the Voyager matrix" {
    // Row 4, column 4 is the Voyager's left row-3 inner key (B), Oryx 23;
    // on a Moonlander it is the bottom row's last key, 31.
    var packet: [32]u8 = @splat(0);
    packet[0..4].* = .{ 6, 4, 4, 0xfe };
    try std.testing.expectEqual(@as(usize, 23), decode(.voyager, &packet).?.key.index);
    try std.testing.expectEqual(@as(usize, 31), decode(.moonlander, &packet).?.key.index);
}

test "HID ids name every ZSA board" {
    try std.testing.expectEqual(Board.moonlander, hidBoard("HID_ID=0003:00003297:00001969").?);
    try std.testing.expectEqual(Board.moonlander, hidBoard("HID_ID=0003:00003297:00001972").?);
    try std.testing.expectEqual(Board.voyager, hidBoard("HID_ID=0003:00003297:00001977").?);
    try std.testing.expectEqual(Board.ergodox_ez, hidBoard("HID_ID=0003:00003297:00004976").?);
    try std.testing.expectEqual(null, hidBoard("HID_ID=0003:0000046D:0000C52B"));
    try std.testing.expectEqual(null, hidBoard("HID_NAME=ZSA Technology Labs Voyager"));
}
