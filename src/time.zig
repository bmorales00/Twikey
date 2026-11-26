//! Monotonic instants and durations, in whole nanoseconds.
//!
//! `secs` turns a duration into seconds as whole seconds plus nanoseconds /
//! 1e9, not all nanoseconds / 1e9 at once: the two can differ in the last
//! bit, and fades and slides must match the reference renders (`make
//! parity`) exactly.

const std = @import("std");

pub const ns_per_ms: u64 = std.time.ns_per_ms;
pub const ns_per_s: u64 = std.time.ns_per_s;

pub const Duration = struct {
    ns: u64,

    pub const zero: Duration = .{ .ns = 0 };

    pub fn ms(milliseconds: u64) Duration {
        return .{ .ns = milliseconds * ns_per_ms };
    }

    pub fn secs(duration: Duration) f64 {
        const whole: f64 = @floatFromInt(duration.ns / ns_per_s);
        const fraction: f64 = @floatFromInt(duration.ns % ns_per_s);
        return whole + fraction / 1e9;
    }
};

pub const Instant = struct {
    ns: i128,

    /// Now on the monotonic clock (CLOCK_MONOTONIC, unaffected by clock
    /// changes).
    pub fn now(io: std.Io) Instant {
        return .{ .ns = std.Io.Timestamp.now(io, .awake).nanoseconds };
    }

    pub fn add(instant: Instant, duration: Duration) Instant {
        return .{ .ns = instant.ns + duration.ns };
    }

    pub fn sub(instant: Instant, duration: Duration) Instant {
        return .{ .ns = instant.ns - duration.ns };
    }

    /// The time from `earlier` to `instant`, or zero if `earlier` is later.
    pub fn since(instant: Instant, earlier: Instant) Duration {
        if (instant.ns <= earlier.ns) return .zero;
        return .{ .ns = @intCast(instant.ns - earlier.ns) };
    }
};

test "secs adds whole seconds and the fraction" {
    try std.testing.expectEqual(@as(f64, 1.5), (Duration{ .ns = 1_500_000_000 }).secs());
    try std.testing.expectEqual(@as(f64, 0.06), Duration.ms(60).secs());
}
