//! The key history: a row of the keys you typed, newest on the right. New
//! keys slide in from the right and push older ones left; the whole row fades
//! out a while after the last key.

const std = @import("std");
const Allocator = std.mem.Allocator;
const time = @import("time.zig");
const Instant = time.Instant;
const Duration = time.Duration;
const Color = @import("theme.zig").Color;

/// How long a new key takes to slide in.
const slide_time = Duration.ms(120);
/// How long the row takes to fade out once it has lingered.
const fade_time = Duration.ms(300);
/// Most keys kept; more than ever fit on the row.
const kept = 32;

/// Where the row goes: above or below the keyboard.
pub const Position = enum { top, bottom };

/// One typed key: its label, its Oryx colour, and how many times in a row.
pub const Entry = struct {
    label: []u8,
    glow: ?Color,
    count: u32,
};

pub const KeyHistory = struct {
    gpa: Allocator,
    /// Oldest first.
    entries: std.ArrayList(Entry) = .empty,
    /// How long the row stays after the last key before it fades.
    linger: Duration,
    /// The last key, and the last one that added an entry (repeats don't
    /// slide).
    last: ?Instant = null,
    added: ?Instant = null,

    pub fn init(gpa: Allocator, linger: Duration) KeyHistory {
        return .{ .gpa = gpa, .linger = linger };
    }

    pub fn deinit(history: *KeyHistory) void {
        history.clear();
        history.entries.deinit(history.gpa);
    }

    fn clear(history: *KeyHistory) void {
        for (history.entries.items) |entry| history.gpa.free(entry.label);
        history.entries.clearRetainingCapacity();
    }

    /// Adds a typed key; the same key again counts up instead.
    pub fn push(history: *KeyHistory, label: []const u8, glow: ?Color, now: Instant) !void {
        // A key typed after the row faded starts a fresh one.
        history.prune(now);
        history.last = now;
        if (history.entries.items.len > 0) {
            const newest = &history.entries.items[history.entries.items.len - 1];
            if (std.mem.eql(u8, newest.label, label)) {
                newest.count += 1;
                return;
            }
        }
        try history.entries.append(history.gpa, .{
            .label = try history.gpa.dupe(u8, label),
            .glow = glow,
            .count = 1,
        });
        if (history.entries.items.len > kept) {
            history.gpa.free(history.entries.orderedRemove(0).label);
        }
        history.added = now;
    }

    /// The keys, oldest first (draw them from the end for newest first).
    pub fn oldestFirst(history: *const KeyHistory) []const Entry {
        return history.entries.items;
    }

    /// When the row starts fading, if it is showing.
    fn fadeStart(history: *const KeyHistory) ?Instant {
        if (history.entries.items.len == 0) return null;
        const last = history.last orelse return null;
        return last.add(history.linger);
    }

    /// The row's opacity: 1 until it has lingered, then fading to 0.
    pub fn opacity(history: *const KeyHistory, now: Instant) f64 {
        const start = history.fadeStart() orelse return 0.0;
        const faded = now.since(start).secs();
        return std.math.clamp(1.0 - faded / fade_time.secs(), 0.0, 1.0);
    }

    /// How far the newest key has slid in: 0 just typed, 1 in place.
    pub fn slide(history: *const KeyHistory, now: Instant) f64 {
        const added = history.added orelse return 1.0;
        return @min(now.since(added).secs() / slide_time.secs(), 1.0);
    }

    /// Whether a key is sliding in or the row is fading: frames are needed.
    pub fn animating(history: *const KeyHistory, now: Instant) bool {
        if (history.fadeStart()) |start| {
            if (now.ns >= start.ns and now.ns < start.add(fade_time).ns) return true;
        }
        return history.slide(now) < 1.0;
    }

    /// How long until the row starts fading, while it is showing and not yet
    /// fading: when to start animating again.
    pub fn untilFade(history: *const KeyHistory, now: Instant) ?Duration {
        const start = history.fadeStart() orelse return null;
        const remaining = start.since(now);
        return if (remaining.ns == 0) null else remaining;
    }

    /// Forgets the keys once the row has faded out.
    pub fn prune(history: *KeyHistory, now: Instant) void {
        const start = history.fadeStart() orelse return;
        if (now.ns >= start.add(fade_time).ns) {
            history.clear();
            history.added = null;
        }
    }
};

fn expectLabels(history: *const KeyHistory, expected: []const struct { []const u8, u32 }) !void {
    const entries = history.oldestFirst();
    try std.testing.expectEqual(expected.len, entries.len);
    for (expected, 0..) |want, newest_index| {
        const entry = entries[entries.len - 1 - newest_index];
        try std.testing.expectEqualStrings(want[0], entry.label);
        try std.testing.expectEqual(want[1], entry.count);
    }
}

const t0: Instant = .{ .ns = 1_000 * time.ns_per_s };

test "keys line up newest first and repeats count up" {
    var history: KeyHistory = .init(std.testing.allocator, .ms(3000));
    defer history.deinit();
    for ([_][]const u8{ "H", "E", "L", "L", "O" }) |label| try history.push(label, null, t0);
    try expectLabels(&history, &.{ .{ "O", 1 }, .{ "L", 2 }, .{ "E", 1 }, .{ "H", 1 } });
}

test "new keys slide in but repeats do not" {
    var history: KeyHistory = .init(std.testing.allocator, .ms(3000));
    defer history.deinit();
    try history.push("A", null, t0);
    try std.testing.expectEqual(@as(f64, 0.0), history.slide(t0));
    try std.testing.expect(history.animating(t0));
    const later = t0.add(slide_time);
    try std.testing.expectEqual(@as(f64, 1.0), history.slide(later));
    try std.testing.expect(!history.animating(later));
    try history.push("A", null, later);
    try std.testing.expectEqual(@as(f64, 1.0), history.slide(later));
}

test "the row lingers, then fades and clears" {
    const linger = Duration.ms(3000);
    var history: KeyHistory = .init(std.testing.allocator, linger);
    defer history.deinit();
    try history.push("A", null, t0);
    try std.testing.expectEqual(@as(f64, 1.0), history.opacity(t0.add(linger)));
    try std.testing.expectEqual(linger, history.untilFade(t0).?);
    const halfway = t0.add(linger).add(.{ .ns = fade_time.ns / 2 });
    try std.testing.expect(@abs(history.opacity(halfway) - 0.5) < 1e-6);
    try std.testing.expect(history.animating(halfway));
    try std.testing.expectEqual(null, history.untilFade(halfway));
    history.prune(halfway);
    try std.testing.expect(history.oldestFirst().len > 0);
    const gone = t0.add(linger).add(fade_time);
    history.prune(gone);
    try std.testing.expectEqual(0, history.oldestFirst().len);
    try std.testing.expectEqual(@as(f64, 0.0), history.opacity(gone));
    // Typing again starts a fresh row.
    try history.push("B", null, gone);
    try expectLabels(&history, &.{.{ "B", 1 }});
}

test "a key after the fade starts a fresh row" {
    var history: KeyHistory = .init(std.testing.allocator, .ms(1000));
    defer history.deinit();
    try history.push("A", null, t0);
    try history.push("A", null, t0.add(.ms(5000)));
    try expectLabels(&history, &.{.{ "A", 1 }});
}

test "only the newest keys are kept" {
    var history: KeyHistory = .init(std.testing.allocator, .ms(3000));
    defer history.deinit();
    var buffer: [8]u8 = undefined;
    for (0..kept + 5) |number| try history.push(try std.fmt.bufPrint(&buffer, "{d}", .{number}), null, t0);
    try std.testing.expectEqual(kept, history.oldestFirst().len);
    try std.testing.expectEqualStrings("36", history.oldestFirst()[kept - 1].label);
}
