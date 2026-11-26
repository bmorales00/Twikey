//! The ZSA keyboards Twikey draws, and what differs between them: the name
//! Oryx gives the board, its USB product ids, its key matrix, its keys'
//! positions and how its thumb clusters tilt.
//!
//! Positions come from each board's `keyboard.json`/`info.json` in ZSA's QMK
//! fork (`keyboards/zsa/`), listed in Oryx order: the left half's rows top to
//! bottom, then its thumb keys, then the right half the same way. That is the
//! order Keymapp stores a layer's keys in and the one live reports are mapped
//! to. The tilts are Keymapp's, which the firmware data leaves out.
//!
//! Every board runs the same Oryx firmware module, so live reports look alike
//! on all of them; only the matrix behind a report's row and column differs.

const std = @import("std");

/// ZSA's USB vendor id, shared by every board.
pub const vendor_id: u16 = 0x3297;

pub const Board = enum {
    moonlander,
    voyager,
    ergodox_ez,

    pub const all = [_]Board{ .moonlander, .voyager, .ergodox_ez };

    /// Oryx's and Keymapp's `geometry` for the board.
    pub fn geometry(board: Board) []const u8 {
        return switch (board) {
            .moonlander => "moonlander",
            .voyager => "voyager",
            .ergodox_ez => "ergodox-ez",
        };
    }

    pub fn fromGeometry(wanted: []const u8) ?Board {
        for (all) |board| {
            if (std.mem.eql(u8, board.geometry(), wanted)) return board;
        }
        return null;
    }

    pub fn name(board: Board) []const u8 {
        return switch (board) {
            .moonlander => "Moonlander",
            .voyager => "Voyager",
            .ergodox_ez => "Ergodox EZ",
        };
    }

    /// USB product ids (vendor `vendor_id`), from each board's
    /// `keyboard.json`: Moonlander revisions A and B; Voyager and Wireless
    /// Voyager; Ergodox EZ base, Shine and Glow on the ATmega32U4, then Glow,
    /// Shine and base on the STM32.
    fn productIds(board: Board) []const u16 {
        return switch (board) {
            .moonlander => &.{ 0x1969, 0x1972 },
            .voyager => &.{ 0x1977, 0x1978 },
            .ergodox_ez => &.{ 0x4974, 0x4975, 0x4976, 0x2010, 0x2020, 0x2030 },
        };
    }

    pub fn fromProductId(product: u16) ?Board {
        for (all) |board| {
            if (std.mem.indexOfScalar(u16, board.productIds(), product) != null) return board;
        }
        return null;
    }

    /// The Oryx position of the key at QMK matrix `row` and `col`, as live
    /// reports name it.
    pub fn matrixIndex(board: Board, row: u8, col: u8) ?usize {
        const matrix: []const [2]u8 = switch (board) {
            .moonlander => &moonlander_matrix,
            .voyager => &voyager_matrix,
            .ergodox_ez => &ergodox_ez_matrix,
        };
        for (matrix, 0..) |key, index| {
            if (key[0] == row and key[1] == col) return index;
        }
        return null;
    }

    pub fn keyCount(board: Board) usize {
        return board.unitKeys().len;
    }

    /// Every key in Oryx order (a key's index is its position in the slice).
    pub fn unitKeys(board: Board) []const UnitKey {
        return switch (board) {
            .moonlander => &moonlander_keys,
            .voyager => &voyager_keys,
            .ergodox_ez => &ergodox_ez_keys,
        };
    }

    /// The left and right thumb clusters. The left one tilts clockwise so its
    /// inner end drops toward the middle, as on the hardware; the right one
    /// mirrors it.
    pub fn thumbClusters(board: Board) [2]Cluster {
        const left: [2]usize, const right: [2]usize, const left_pivot: [2]f64, const right_pivot: [2]f64, const degrees: f64 = switch (board) {
            .moonlander => .{ .{ 32, 35 }, .{ 68, 71 }, .{ 5.0, 5.5 }, .{ 12.0, 5.5 }, 40.0 },
            .voyager => .{ .{ 24, 25 }, .{ 50, 51 }, .{ 5.0, 4.5 }, .{ 11.0, 4.5 }, 30.0 },
            .ergodox_ez => .{ .{ 32, 37 }, .{ 70, 75 }, .{ 5.0, 5.0 }, .{ 12.0, 5.0 }, 20.0 },
        };
        // Degrees to radians in this order, so the angle matches the
        // reference renders bit for bit.
        const angle = degrees * std.math.pi / 180.0;
        return .{
            .{ .first = left[0], .last = left[1], .pivot = left_pivot, .angle = angle },
            .{ .first = right[0], .last = right[1], .pivot = right_pivot, .angle = -angle },
        };
    }

    /// Keys of the left half's inner side that things between the halves line
    /// up with: the layer dot sits level with the first's middle, and the
    /// arcade lever goes a little over two rows below the second.
    pub fn middleKeys(board: Board) [2]usize {
        return switch (board) {
            .moonlander => .{ 13, 20 },
            .voyager => .{ 11, 17 },
            .ergodox_ez => .{ 12, 19 },
        };
    }
};

/// A key in key units before any tilt: its top-left corner and size.
pub const UnitKey = struct {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
};

/// A thumb cluster (keys `first` to `last`), tilted as one piece about
/// `pivot` (key units) by `angle` (radians, clockwise).
pub const Cluster = struct {
    first: usize,
    last: usize,
    pivot: [2]f64,
    angle: f64,

    pub fn contains(cluster: Cluster, index: usize) bool {
        return index >= cluster.first and index <= cluster.last;
    }
};

/// Per-column vertical stagger in key units, outer column first, from ZSA's
/// keyboards/zsa/moonlander/rev*/keyboard.json. The right half mirrors it.
const moonlander_stagger = [7]f64{ 0.375, 0.375, 0.125, 0.0, 0.125, 0.25, 0.25 };

/// The Moonlander's keys, built from its stagger when compiling.
const moonlander_keys: [72]UnitKey = keys: {
    var keys: [72]UnitKey = undefined;
    // Left half: rows 0-2 have 7 keys, row 3 has 6, the bottom row 5.
    for ([_][3]usize{ .{ 0, 7, 0 }, .{ 1, 7, 7 }, .{ 2, 7, 14 }, .{ 3, 6, 21 }, .{ 4, 5, 27 } }) |row| {
        for (0..row[1]) |column| {
            keys[row[2] + column] = .{
                .x = @floatFromInt(column),
                .y = @as(f64, @floatFromInt(row[0])) + moonlander_stagger[column],
                .width = 1.0,
                .height = 1.0,
            };
        }
    }
    keys[32] = .{ .x = 5.0, .y = 4.5, .width = 2.0, .height = 1.0 }; // red thumb key
    for (33..36, 0..) |index, offset| {
        keys[index] = .{ .x = 5.0 + @as(f64, @floatFromInt(offset)), .y = 5.5, .width = 1.0, .height = 1.5 };
    }
    // Right half, inner column (x = 10) first; the stagger is mirrored.
    for ([_][3]usize{ .{ 0, 0, 36 }, .{ 1, 0, 43 }, .{ 2, 0, 50 }, .{ 3, 1, 56 }, .{ 4, 2, 61 } }) |row| {
        for (row[1]..7) |column| {
            keys[row[2] + column] = .{
                .x = 10.0 + @as(f64, @floatFromInt(column)),
                .y = @as(f64, @floatFromInt(row[0])) + moonlander_stagger[6 - column],
                .width = 1.0,
                .height = 1.0,
            };
        }
    }
    keys[68] = .{ .x = 10.0, .y = 4.5, .width = 2.0, .height = 1.0 }; // red thumb key
    for (69..72, 0..) |index, offset| {
        keys[index] = .{ .x = 9.0 + @as(f64, @floatFromInt(offset)), .y = 5.5, .width = 1.0, .height = 1.5 };
    }
    break :keys keys;
};

/// Turns rows of (x, y, width, height) into keys, when compiling.
fn table(comptime rows: anytype) [rows.len]UnitKey {
    var keys: [rows.len]UnitKey = undefined;
    for (rows, 0..) |row, index| {
        keys[index] = .{ .x = row[0], .y = row[1], .width = row[2], .height = row[3] };
    }
    return keys;
}

/// keyboards/zsa/voyager/keyboard.json, except the inner thumb keys (25, 50):
/// Keymapp draws them one and a half keys tall, as on the hardware, and they
/// sit level with the outer ones here because the cluster's tilt replaces the
/// file's quarter-key step down.
const voyager_keys = table([_][4]f64{
    // left, rows 0-3 .{ 0-23 }
    .{ 0.0, 0.5, 1.0, 1.0 },  .{ 1.0, 0.5, 1.0, 1.0 },  .{ 2.0, 0.25, 1.0, 1.0 }, .{ 3.0, 0.0, 1.0, 1.0 },   .{ 4.0, 0.25, 1.0, 1.0 }, .{ 5.0, 0.5, 1.0, 1.0 },
    .{ 0.0, 1.5, 1.0, 1.0 },  .{ 1.0, 1.5, 1.0, 1.0 },  .{ 2.0, 1.25, 1.0, 1.0 }, .{ 3.0, 1.0, 1.0, 1.0 },   .{ 4.0, 1.25, 1.0, 1.0 }, .{ 5.0, 1.5, 1.0, 1.0 },
    .{ 0.0, 2.5, 1.0, 1.0 },  .{ 1.0, 2.5, 1.0, 1.0 },  .{ 2.0, 2.25, 1.0, 1.0 }, .{ 3.0, 2.0, 1.0, 1.0 },   .{ 4.0, 2.25, 1.0, 1.0 }, .{ 5.0, 2.5, 1.0, 1.0 },
    .{ 0.0, 3.5, 1.0, 1.0 },  .{ 1.0, 3.5, 1.0, 1.0 },  .{ 2.0, 3.25, 1.0, 1.0 }, .{ 3.0, 3.0, 1.0, 1.0 },   .{ 4.0, 3.25, 1.0, 1.0 }, .{ 5.0, 3.5, 1.0, 1.0 },
    // left thumbs .{ 24-25 }
    .{ 5.0, 4.5, 1.0, 1.0 },  .{ 6.0, 4.5, 1.0, 1.5 },
    // right, rows 0-3 .{ 26-49 }
     .{ 10.0, 0.5, 1.0, 1.0 }, .{ 11.0, 0.25, 1.0, 1.0 }, .{ 12.0, 0.0, 1.0, 1.0 }, .{ 13.0, 0.25, 1.0, 1.0 },
    .{ 14.0, 0.5, 1.0, 1.0 }, .{ 15.0, 0.5, 1.0, 1.0 }, .{ 10.0, 1.5, 1.0, 1.0 }, .{ 11.0, 1.25, 1.0, 1.0 }, .{ 12.0, 1.0, 1.0, 1.0 }, .{ 13.0, 1.25, 1.0, 1.0 },
    .{ 14.0, 1.5, 1.0, 1.0 }, .{ 15.0, 1.5, 1.0, 1.0 }, .{ 10.0, 2.5, 1.0, 1.0 }, .{ 11.0, 2.25, 1.0, 1.0 }, .{ 12.0, 2.0, 1.0, 1.0 }, .{ 13.0, 2.25, 1.0, 1.0 },
    .{ 14.0, 2.5, 1.0, 1.0 }, .{ 15.0, 2.5, 1.0, 1.0 }, .{ 10.0, 3.5, 1.0, 1.0 }, .{ 11.0, 3.25, 1.0, 1.0 }, .{ 12.0, 3.0, 1.0, 1.0 }, .{ 13.0, 3.25, 1.0, 1.0 },
    .{ 14.0, 3.5, 1.0, 1.0 }, .{ 15.0, 3.5, 1.0, 1.0 },
    // right thumbs .{ 50-51 }
    .{ 9.0, 4.5, 1.0, 1.5 },  .{ 10.0, 4.5, 1.0, 1.0 },
});

/// keyboards/zsa/ergodox_ez/info.json, `LAYOUT_ergodox` (already in Oryx
/// order).
const ergodox_ez_keys = table([_][4]f64{
    // left, rows 0-4 .{ 0-31 }
    .{ 0.0, 0.375, 1.5, 1.0 },  .{ 1.5, 0.375, 1.0, 1.0 },  .{ 2.5, 0.125, 1.0, 1.0 },  .{ 3.5, 0.0, 1.0, 1.0 },   .{ 4.5, 0.125, 1.0, 1.0 },  .{ 5.5, 0.25, 1.0, 1.0 },   .{ 6.5, 0.25, 1.0, 1.0 },
    .{ 0.0, 1.375, 1.5, 1.0 },  .{ 1.5, 1.375, 1.0, 1.0 },  .{ 2.5, 1.125, 1.0, 1.0 },  .{ 3.5, 1.0, 1.0, 1.0 },   .{ 4.5, 1.125, 1.0, 1.0 },  .{ 5.5, 1.25, 1.0, 1.0 },   .{ 6.5, 1.25, 1.0, 1.5 },
    .{ 0.0, 2.375, 1.5, 1.0 },  .{ 1.5, 2.375, 1.0, 1.0 },  .{ 2.5, 2.125, 1.0, 1.0 },  .{ 3.5, 2.0, 1.0, 1.0 },   .{ 4.5, 2.125, 1.0, 1.0 },  .{ 5.5, 2.25, 1.0, 1.0 },   .{ 0.0, 3.375, 1.5, 1.0 },
    .{ 1.5, 3.375, 1.0, 1.0 },  .{ 2.5, 3.125, 1.0, 1.0 },  .{ 3.5, 3.0, 1.0, 1.0 },    .{ 4.5, 3.125, 1.0, 1.0 }, .{ 5.5, 3.25, 1.0, 1.0 },   .{ 6.5, 2.75, 1.0, 1.5 },   .{ 0.5, 4.375, 1.0, 1.0 },
    .{ 1.5, 4.375, 1.0, 1.0 },  .{ 2.5, 4.125, 1.0, 1.0 },  .{ 3.5, 4.0, 1.0, 1.0 },    .{ 4.5, 4.125, 1.0, 1.0 },
    // left thumbs .{ 32-37 }
    .{ 6.0, 5.0, 1.0, 1.0 },    .{ 7.0, 5.0, 1.0, 1.0 },    .{ 7.0, 6.0, 1.0, 1.0 },
    .{ 5.0, 6.0, 1.0, 2.0 },    .{ 6.0, 6.0, 1.0, 2.0 },    .{ 7.0, 7.0, 1.0, 1.0 },
    // right, rows 0-4 .{ 38-69 }
       .{ 9.5, 0.25, 1.0, 1.0 },  .{ 10.5, 0.25, 1.0, 1.0 },  .{ 11.5, 0.125, 1.0, 1.0 }, .{ 12.5, 0.0, 1.0, 1.0 },
    .{ 13.5, 0.125, 1.0, 1.0 }, .{ 14.5, 0.375, 1.0, 1.0 }, .{ 15.5, 0.375, 1.5, 1.0 }, .{ 9.5, 1.25, 1.0, 1.5 },  .{ 10.5, 1.25, 1.0, 1.0 },  .{ 11.5, 1.125, 1.0, 1.0 }, .{ 12.5, 1.0, 1.0, 1.0 },
    .{ 13.5, 1.125, 1.0, 1.0 }, .{ 14.5, 1.375, 1.0, 1.0 }, .{ 15.5, 1.375, 1.5, 1.0 }, .{ 10.5, 2.25, 1.0, 1.0 }, .{ 11.5, 2.125, 1.0, 1.0 }, .{ 12.5, 2.0, 1.0, 1.0 },   .{ 13.5, 2.125, 1.0, 1.0 },
    .{ 14.5, 2.375, 1.0, 1.0 }, .{ 15.5, 2.375, 1.5, 1.0 }, .{ 9.5, 2.75, 1.0, 1.5 },   .{ 10.5, 3.25, 1.0, 1.0 }, .{ 11.5, 3.125, 1.0, 1.0 }, .{ 12.5, 3.0, 1.0, 1.0 },   .{ 13.5, 3.125, 1.0, 1.0 },
    .{ 14.5, 3.375, 1.0, 1.0 }, .{ 15.5, 3.375, 1.5, 1.0 }, .{ 11.5, 4.125, 1.0, 1.0 }, .{ 12.5, 4.0, 1.0, 1.0 },  .{ 13.5, 4.125, 1.0, 1.0 }, .{ 14.5, 4.375, 1.0, 1.0 }, .{ 15.5, 4.375, 1.0, 1.0 },
    // right thumbs .{ 70-75 }
    .{ 9.0, 5.0, 1.0, 1.0 },    .{ 10.0, 5.0, 1.0, 1.0 },   .{ 9.0, 6.0, 1.0, 1.0 },    .{ 9.0, 7.0, 1.0, 1.0 },   .{ 10.0, 6.0, 1.0, 2.0 },   .{ 11.0, 6.0, 1.0, 2.0 },
});

/// Each key's QMK matrix (row, col) in Oryx order, from the `matrix` of each
/// board's layout in ZSA's `keyboard.json`/`info.json`. Checked against ZSA's
/// stock Oryx layouts: the firmware's stock keymap, read through these, puts
/// every key where Oryx has it.
const moonlander_matrix = [_][2]u8{
    // left
    .{ 0, 0 },  .{ 0, 1 },  .{ 0, 2 },  .{ 0, 3 },  .{ 0, 4 },  .{ 0, 5 },  .{ 0, 6 },
    .{ 1, 0 },  .{ 1, 1 },  .{ 1, 2 },  .{ 1, 3 },  .{ 1, 4 },  .{ 1, 5 },  .{ 1, 6 },
    .{ 2, 0 },  .{ 2, 1 },  .{ 2, 2 },  .{ 2, 3 },  .{ 2, 4 },  .{ 2, 5 },  .{ 2, 6 },
    .{ 3, 0 },  .{ 3, 1 },  .{ 3, 2 },  .{ 3, 3 },  .{ 3, 4 },  .{ 3, 5 },  .{ 4, 0 },
    .{ 4, 1 },  .{ 4, 2 },  .{ 4, 3 },  .{ 4, 4 },  .{ 5, 3 },  .{ 5, 0 },  .{ 5, 1 },
    .{ 5, 2 },
    // right
     .{ 6, 0 },  .{ 6, 1 },  .{ 6, 2 },  .{ 6, 3 },  .{ 6, 4 },  .{ 6, 5 },
    .{ 6, 6 },  .{ 7, 0 },  .{ 7, 1 },  .{ 7, 2 },  .{ 7, 3 },  .{ 7, 4 },  .{ 7, 5 },
    .{ 7, 6 },  .{ 8, 0 },  .{ 8, 1 },  .{ 8, 2 },  .{ 8, 3 },  .{ 8, 4 },  .{ 8, 5 },
    .{ 8, 6 },  .{ 9, 1 },  .{ 9, 2 },  .{ 9, 3 },  .{ 9, 4 },  .{ 9, 5 },  .{ 9, 6 },
    .{ 10, 2 }, .{ 10, 3 }, .{ 10, 4 }, .{ 10, 5 }, .{ 10, 6 }, .{ 11, 3 }, .{ 11, 4 },
    .{ 11, 5 }, .{ 11, 6 },
};

const voyager_matrix = [_][2]u8{
    // left
    .{ 0, 1 }, .{ 0, 2 }, .{ 0, 3 },  .{ 0, 4 },  .{ 0, 5 }, .{ 0, 6 },
    .{ 1, 1 }, .{ 1, 2 }, .{ 1, 3 },  .{ 1, 4 },  .{ 1, 5 }, .{ 1, 6 },
    .{ 2, 1 }, .{ 2, 2 }, .{ 2, 3 },  .{ 2, 4 },  .{ 2, 5 }, .{ 2, 6 },
    .{ 3, 1 }, .{ 3, 2 }, .{ 3, 3 },  .{ 3, 4 },  .{ 3, 5 }, .{ 4, 4 },
    .{ 5, 0 }, .{ 5, 1 },
    // right
    .{ 6, 0 },  .{ 6, 1 },  .{ 6, 2 }, .{ 6, 3 },
    .{ 6, 4 }, .{ 6, 5 }, .{ 7, 0 },  .{ 7, 1 },  .{ 7, 2 }, .{ 7, 3 },
    .{ 7, 4 }, .{ 7, 5 }, .{ 8, 0 },  .{ 8, 1 },  .{ 8, 2 }, .{ 8, 3 },
    .{ 8, 4 }, .{ 8, 5 }, .{ 10, 2 }, .{ 9, 1 },  .{ 9, 2 }, .{ 9, 3 },
    .{ 9, 4 }, .{ 9, 5 }, .{ 11, 5 }, .{ 11, 6 },
};

/// The Ergodox EZ's matrix is turned on its side: the row is the column of
/// keys (0-6 left, 7-13 right) and the column the row of keys (5: thumbs).
const ergodox_ez_matrix = [_][2]u8{
    // left
    .{ 0, 0 },  .{ 1, 0 },  .{ 2, 0 },  .{ 3, 0 },  .{ 4, 0 },  .{ 5, 0 },  .{ 6, 0 },
    .{ 0, 1 },  .{ 1, 1 },  .{ 2, 1 },  .{ 3, 1 },  .{ 4, 1 },  .{ 5, 1 },  .{ 6, 1 },
    .{ 0, 2 },  .{ 1, 2 },  .{ 2, 2 },  .{ 3, 2 },  .{ 4, 2 },  .{ 5, 2 },  .{ 0, 3 },
    .{ 1, 3 },  .{ 2, 3 },  .{ 3, 3 },  .{ 4, 3 },  .{ 5, 3 },  .{ 6, 3 },  .{ 0, 4 },
    .{ 1, 4 },  .{ 2, 4 },  .{ 3, 4 },  .{ 4, 4 },  .{ 5, 5 },  .{ 6, 5 },  .{ 4, 5 },
    .{ 3, 5 },  .{ 2, 5 },  .{ 1, 5 },
    // right
     .{ 7, 0 },  .{ 8, 0 },  .{ 9, 0 },  .{ 10, 0 },
    .{ 11, 0 }, .{ 12, 0 }, .{ 13, 0 }, .{ 7, 1 },  .{ 8, 1 },  .{ 9, 1 },  .{ 10, 1 },
    .{ 11, 1 }, .{ 12, 1 }, .{ 13, 1 }, .{ 8, 2 },  .{ 9, 2 },  .{ 10, 2 }, .{ 11, 2 },
    .{ 12, 2 }, .{ 13, 2 }, .{ 7, 3 },  .{ 8, 3 },  .{ 9, 3 },  .{ 10, 3 }, .{ 11, 3 },
    .{ 12, 3 }, .{ 13, 3 }, .{ 9, 4 },  .{ 10, 4 }, .{ 11, 4 }, .{ 12, 4 }, .{ 13, 4 },
    .{ 7, 5 },  .{ 8, 5 },  .{ 9, 5 },  .{ 12, 5 }, .{ 11, 5 }, .{ 10, 5 },
};

test "every matrix position names one key" {
    for (Board.all) |board| {
        var seen: [76]bool = @splat(false);
        var count: usize = 0;
        for (0..16) |row| {
            for (0..16) |col| {
                if (board.matrixIndex(@intCast(row), @intCast(col))) |index| {
                    try std.testing.expect(!seen[index]);
                    seen[index] = true;
                    count += 1;
                }
            }
        }
        try std.testing.expectEqual(board.keyCount(), count);
    }
}

test "product ids pick their board" {
    for (Board.all) |board| {
        for (board.productIds()) |product| {
            try std.testing.expectEqual(board, Board.fromProductId(product).?);
        }
    }
    try std.testing.expectEqual(null, Board.fromProductId(0x0001));
}

test "matrix corners land on their Oryx keys" {
    // Keys whose matrix spot breaks the pattern: the Voyager's row-3 inner
    // keys and last thumb, the Ergodox EZ's thumbs and outer key.
    try std.testing.expectEqual(0, Board.voyager.matrixIndex(0, 1).?);
    try std.testing.expectEqual(23, Board.voyager.matrixIndex(4, 4).?);
    try std.testing.expectEqual(44, Board.voyager.matrixIndex(10, 2).?);
    try std.testing.expectEqual(51, Board.voyager.matrixIndex(11, 6).?);
    try std.testing.expectEqual(37, Board.ergodox_ez.matrixIndex(1, 5).?);
    try std.testing.expectEqual(44, Board.ergodox_ez.matrixIndex(13, 0).?);
    try std.testing.expectEqual(75, Board.ergodox_ez.matrixIndex(10, 5).?);
}

test "geometry names round trip" {
    for (Board.all) |board| {
        try std.testing.expectEqual(board, Board.fromGeometry(board.geometry()).?);
    }
    try std.testing.expectEqual(null, Board.fromGeometry("planck-ez"));
}

test "thumb clusters hold the last keys of each half" {
    for (Board.all) |board| {
        const clusters = board.thumbClusters();
        try std.testing.expectEqual(board.keyCount() / 2 - 1, clusters[0].last);
        try std.testing.expectEqual(board.keyCount() - 1, clusters[1].last);
        try std.testing.expect(clusters[0].angle > 0 and clusters[1].angle == -clusters[0].angle);
    }
}

test "key counts" {
    try std.testing.expectEqual(72, Board.moonlander.keyCount());
    try std.testing.expectEqual(52, Board.voyager.keyCount());
    try std.testing.expectEqual(76, Board.ergodox_ez.keyCount());
}
