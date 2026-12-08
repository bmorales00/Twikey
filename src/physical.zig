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
    return keyboardIn(io, arena, "/sys");
}

/// `keyboard`, reading sysfs at `sys` (a fake tree, in tests).
fn keyboardIn(io: Io, arena: Allocator, sys: []const u8) ?Keyboard {
    const usb = std.fs.path.join(arena, &.{ sys, "bus/usb/devices" }) catch return null;
    var dir = Io.Dir.cwd().openDir(io, usb, .{ .iterate = true }) catch return null;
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
        if (usbId(io, arena, usb, name, "idVendor") != board_mod.vendor_id) continue;
        const board = Board.fromProductId(usbId(io, arena, usb, name, "idProduct") orelse continue) orelse continue;
        const serial_path = std.fs.path.join(arena, &.{ usb, name, "serial" }) catch return null;
        const serial = readText(io, arena, serial_path);
        return .{ .board = board, .firmware = if (serial) |text| (if (text.len > 0) text else null) else null };
    }
    return null;
}

/// A hex id from a USB device's sysfs folder in `usb` (`idVendor`,
/// `idProduct`).
fn usbId(io: Io, arena: Allocator, usb: []const u8, device: []const u8, file: []const u8) ?u16 {
    const path = std.fs.path.join(arena, &.{ usb, device, file }) catch return null;
    const text = readText(io, arena, path) orelse return null;
    return std.fmt.parseInt(u16, text, 16) catch null;
}

const Device = struct { path: []const u8, board: Board };

/// The raw-HID interface of a connected ZSA keyboard, and which board it is.
fn devicePath(io: Io, arena: Allocator) ?Device {
    return devicePathIn(io, arena, "/sys");
}

/// `devicePath`, reading sysfs at `sys` (a fake tree, in tests).
fn devicePathIn(io: Io, arena: Allocator, sys: []const u8) ?Device {
    const hidraw = std.fs.path.join(arena, &.{ sys, "class/hidraw" }) catch return null;
    var dir = Io.Dir.cwd().openDir(io, hidraw, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var entries = dir.iterate();
    while (entries.next(io) catch null) |entry| {
        const uevent = std.fs.path.join(arena, &.{ hidraw, entry.name, "device/uevent" }) catch continue;
        const info = Io.Dir.cwd().readFileAlloc(io, uevent, arena, .limited(8192)) catch continue;
        var lines = std.mem.splitScalar(u8, info, '\n');
        const board = while (lines.next()) |line| {
            if (hidBoard(line)) |found| break found;
        } else continue;
        const descriptor_path = std.fs.path.join(arena, &.{ hidraw, entry.name, "device/report_descriptor" }) catch continue;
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
fn connect(path: []const u8) ?c_int {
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

/// The keyboard's raw-HID interface, while it is open.
pub const Link = struct {
    fd: ?c_int = null,
    board: Board = .moonlander,
    /// Whether reports have arrived since it opened.
    reporting: bool = false,

    /// Opens the connected keyboard's interface and asks it to report,
    /// unless it is open already or there is none.
    pub fn open(link: *Link, io: Io, gpa: Allocator) void {
        if (link.fd != null) return;
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const device = devicePath(io, scratch.allocator()) orelse return;
        link.* = .{ .fd = connect(device.path) orelse return, .board = device.board };
    }

    pub fn close(link: *Link) void {
        if (link.fd) |fd| _ = c.close(fd);
        link.* = .{};
    }

    pub const Read = union(enum) {
        /// Nothing (more) queued.
        empty,
        /// Unplugged or flashing: the interface is closed now. Whether it
        /// had been reporting.
        gone: bool,
        /// A report, and whether it is the first since the interface opened.
        report: struct { Report, bool },
    };

    /// The next report queued (the descriptor is non-blocking).
    pub fn read(link: *Link) Read {
        const fd = link.fd orelse return .empty;
        var packet: [64]u8 = undefined;
        while (true) {
            const length = c.read(fd, &packet, packet.len);
            if (length < 0 and (std.c._errno().* == c.EAGAIN or std.c._errno().* == c.EINTR)) return .empty;
            if (length <= 0) {
                const was_reporting = link.reporting;
                link.close();
                return .{ .gone = was_reporting };
            }
            const report = decode(link.board, packet[0..@intCast(length)]) orelse continue;
            const first = !link.reporting;
            link.reporting = true;
            return .{ .report = .{ report, first } };
        }
    }
};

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

/// Writes `contents` to `path` in `dir`, making its folders.
fn writeFake(dir: Io.Dir, path: []const u8, contents: []const u8) !void {
    const io = std.testing.io;
    if (std.fs.path.dirname(path)) |folder| try dir.createDirPath(io, folder);
    try dir.writeFile(io, .{ .sub_path = path, .data = contents });
}

test "finds the ZSA keyboard among USB devices, with its board and firmware" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const sys = try tmp.dir.realPathFileAlloc(io, ".", arena);
    try std.testing.expectEqual(null, keyboardIn(io, arena, sys));
    // A mouse first, then a Voyager without a serial: no firmware id.
    try writeFake(tmp.dir, "bus/usb/devices/1-1/idVendor", "046d\n");
    try writeFake(tmp.dir, "bus/usb/devices/1-1/idProduct", "c52b\n");
    try writeFake(tmp.dir, "bus/usb/devices/1-2/idVendor", "3297\n");
    try writeFake(tmp.dir, "bus/usb/devices/1-2/idProduct", "1977\n");
    const voyager = keyboardIn(io, arena, sys).?;
    try std.testing.expectEqual(Board.voyager, voyager.board);
    try std.testing.expectEqual(null, voyager.firmware);
    // An Ergodox EZ that sorts first wins, with its Oryx layout/revision.
    try writeFake(tmp.dir, "bus/usb/devices/1-0/idVendor", "3297\n");
    try writeFake(tmp.dir, "bus/usb/devices/1-0/idProduct", "4976\n");
    try writeFake(tmp.dir, "bus/usb/devices/1-0/serial", "Ab12C/Xy34Z\n");
    const ergodox = keyboardIn(io, arena, sys).?;
    try std.testing.expectEqual(Board.ergodox_ez, ergodox.board);
    try std.testing.expectEqualStrings("Ab12C/Xy34Z", ergodox.firmware.?);
}

test "finds the raw-HID interface by its usage page, not the keyboard one" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const sys = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const moonlander = "HID_ID=0003:00003297:00001969\nHID_NAME=ZSA Technology Labs Moonlander\n";
    // The ordinary keyboard interface (generic desktop usage page) is skipped.
    try writeFake(tmp.dir, "class/hidraw/hidraw0/device/uevent", moonlander);
    try writeFake(tmp.dir, "class/hidraw/hidraw0/device/report_descriptor", &.{ 0x05, 0x01, 0x09, 0x06 });
    try std.testing.expectEqual(null, devicePathIn(io, arena, sys));
    try writeFake(tmp.dir, "class/hidraw/hidraw3/device/uevent", moonlander);
    try writeFake(tmp.dir, "class/hidraw/hidraw3/device/report_descriptor", &.{ 0x06, 0x60, 0xff, 0x09, 0x61, 0xa1 });
    const device = devicePathIn(io, arena, sys).?;
    try std.testing.expectEqualStrings("/dev/hidraw3", device.path);
    try std.testing.expectEqual(Board.moonlander, device.board);
}
