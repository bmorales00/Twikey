//! A fighting-game character between the keyboard halves that you play by
//! typing: the faster you type, the heavier the move, from the quickest
//! attack up to the character's special. Arrows and h/j/k/l move them, and
//! Backspace lands a hit on them.
//!
//! A character is a folder of horizontal PNG strips named
//! `<move>-<frames>.png` (frames of equal width, aligned on the back foot at
//! the bottom left) plus an optional `character.toml` with the special's
//! effect placement and colour palettes. Every character uses the same move
//! names: `idle` (required), `walk`, `walk-back`, `crouch`, `jump`, attacks
//! `lp` `mp` `hp` `lk` `mk` `hk` (ranked by speed when loaded, so the names
//! don't matter), `hit`, `special-1` and an optional `special-1-effect`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const c = @import("c");
const config = @import("config.zig");
const theme_mod = @import("theme.zig");
const Theme = theme_mod.Theme;
const Color = theme_mod.Color;
const Problem = @import("problem.zig").Problem;
const Rect = @import("render.zig").Rect;
const time = @import("time.zig");
const Instant = time.Instant;
const Duration = time.Duration;

/// Time per animation frame, about the pace of the arcade original.
pub const frame_time = Duration.ms(100);
/// How long a projectile flies; by then it has left the overlay.
const projectile_life = Duration.ms(2500);
/// How high a jump rises, as a share of the fighter's height. The jump frames
/// are poses only; the game itself moves the fighter up and down.
const jump_height: f64 = 0.4;
/// After this long without a key press, an idle fighter freezes in their
/// stance and the animation timer stops until the next key.
const rest_after = Duration.ms(4000);
/// Typing speed is the number of key presses over this window.
const speed_window = Duration.ms(2000);
/// Keys per second for each step: the four attack tiers, quickest to
/// heaviest, then the special. Slower typing plays nothing.
const tiers = [5]f64{ 2.0, 4.0, 6.0, 8.0, 10.0 };
/// A special motion must be finished, and the key pressed, within this long.
const motion_window = Duration.ms(700);

/// A strip's or frame's file name without `.png`, split at its last `-`:
/// "walk-back-5" → ("walk-back", 5). Without a number there, the whole name
/// and null.
pub fn splitName(stem: []const u8) struct { []const u8, ?u32 } {
    const dash = std.mem.lastIndexOfScalar(u8, stem, '-') orelse return .{ stem, null };
    const number = std.fmt.parseInt(u32, stem[dash + 1 ..], 10) catch return .{ stem, null };
    return .{ stem[0..dash], number };
}

/// Every strip a character can use; anything else in the folder is ignored.
pub const Move = enum {
    idle,
    walk,
    walk_back,
    crouch,
    jump,
    lp,
    mp,
    hp,
    lk,
    mk,
    hk,
    hit,
    special_1,
    special_1_effect,

    /// The strip's file name before `-<frames>.png`.
    pub fn fileName(move: Move) []const u8 {
        return switch (move) {
            .walk_back => "walk-back",
            .special_1 => "special-1",
            .special_1_effect => "special-1-effect",
            else => @tagName(move),
        };
    }

    pub fn fromFileName(name: []const u8) ?Move {
        for (std.enums.values(Move)) |move| {
            if (std.mem.eql(u8, move.fileName(), name)) return move;
        }
        return null;
    }
};

/// The attack strips, ranked by cost when a character loads.
const attack_moves = [_]Move{ .lp, .mp, .hp, .lk, .mk, .hk };

const Strip = struct {
    surface: *c.cairo_surface_t,
    frames: usize,

    fn width(strip: Strip) i32 {
        return c.cairo_image_surface_get_width(strip.surface);
    }

    fn height(strip: Strip) i32 {
        return c.cairo_image_surface_get_height(strip.surface);
    }

    fn frameWidth(strip: Strip) i32 {
        return @divTrunc(strip.width(), @as(i32, @intCast(strip.frames)));
    }

    fn duration(strip: Strip) Duration {
        return .{ .ns = frame_time.ns * strip.frames };
    }

    /// One frame's area, the tie-breaker when ranking attacks.
    fn frameArea(strip: Strip) i32 {
        return strip.frameWidth() * strip.height();
    }
};

/// How a move plays: looping (idle, walking), once and then holding its last
/// frame (crouching), or once and back to the stance (everything else).
const Play = enum { loop, hold, once };

/// Where the special's effect starts (from the idle frame's top left, in
/// sprite pixels) and how fast it flies (0 stays put).
const Effect = struct { at: [2]f64, speed: f64 };

const Moves = std.EnumArray(Move, ?Strip);

pub const Fighter = struct {
    gpa: Allocator,
    moves: Moves,
    current: Move = .idle,
    play: Play = .loop,
    since: Instant,
    /// Held direction in numpad notation (5 is neutral).
    direction: u8 = 5,
    /// Recent key presses, for typing speed.
    presses: std.ArrayList(Instant) = .empty,
    /// Recent held directions (numpad notation), for special motions.
    directions: std.ArrayList(struct { u8, Instant }) = .empty,
    /// The special's effect, when it has one, and when each launched one
    /// appears.
    effect: ?Effect,
    effects: std.ArrayList(Instant) = .empty,
    /// The palette in use, after any fallback.
    palette: []const u8,
    /// The attack strips, quickest first; see `rankAttacks`.
    attacks: [attack_moves.len]Move,
    attack_count: usize,
    /// How much bigger than the standard height to draw them (`size` in
    /// character.toml, 1 by default), for slim sprites that look small.
    size: f64,
    /// The idle pose's visible columns; see `idleBody`.
    body: [2]f64,

    /// The boxes a fighter frame covers: its body and any effects.
    pub const Boxes = struct {
        items: [16]Rect = undefined,
        len: usize = 0,

        pub fn slice(boxes: *const Boxes) []const Rect {
            return boxes.items[0..boxes.len];
        }

        fn add(boxes: *Boxes, box: Rect) void {
            if (boxes.len < boxes.items.len) {
                boxes.items[boxes.len] = box;
                boxes.len += 1;
            }
        }
    };

    /// Loads a character folder, recoloured by `palette`: "default", a
    /// palette from its `character.toml`, or "theme" / "theme-<colour>". A
    /// palette the character lacks falls back to its default colours, with a
    /// warning. `now` starts the idle animation.
    pub fn load(gpa: Allocator, io: Io, directory: []const u8, palette: []const u8, theme: *const Theme, now: Instant, problem: *Problem) !Fighter {
        var arena_state = std.heap.ArenaAllocator.init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var settings: Settings = .{ .arena = arena };
        const toml = try std.fs.path.join(arena, &.{ directory, "character.toml" });
        try config.load(io, gpa, toml, false, problem, &settings);
        const effect = try readEffect(&settings.map, problem);
        const size = if (settings.map.get("size")) |text| blk: {
            const value = std.fmt.parseFloat(f64, text) catch null;
            if (value == null or value.? < 0.5 or value.? > 2.0) {
                problem.set("size: expected 0.5 to 2, got `{s}`", .{text});
                return error.Invalid;
            }
            break :blk value.?;
        } else 1.0;
        var chosen_palette = palette;
        var recolour = colourMap(arena, &settings.map, palette, theme, problem) catch blk: {
            std.debug.print("{s}: {s}; using its default colours\n", .{ directory, problem.message() });
            chosen_palette = "default";
            break :blk ColourMap.init(arena);
        };
        _ = &recolour;

        var moves: Moves = .initFill(null);
        errdefer for (moves.values) |strip| if (strip) |loaded| c.cairo_surface_destroy(loaded.surface);
        var dir = Io.Dir.cwd().openDir(io, directory, .{ .iterate = true }) catch |err| {
            problem.set("cannot read {s}: {t}", .{ directory, err });
            return error.Invalid;
        };
        defer dir.close(io);
        var entries = dir.iterate();
        while (try entries.next(io)) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".png")) continue;
            const name, const number = splitName(entry.name[0 .. entry.name.len - ".png".len]);
            const move = Move.fromFileName(name) orelse continue;
            const path = try std.fs.path.join(arena, &.{ directory, entry.name });
            const frames: usize = number orelse {
                problem.set("{s}: needs its frame count after a `-` ({s}-4.png, say)", .{ path, name });
                return error.Invalid;
            };
            const surface = c.cairo_image_surface_create_from_png(try arena.dupeSentinel(u8, path, 0)).?;
            if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) {
                c.cairo_surface_destroy(surface);
                problem.set("cannot load {s}", .{path});
                return error.Invalid;
            }
            if (frames == 0 or c.cairo_image_surface_get_width(surface) < frames) {
                c.cairo_surface_destroy(surface);
                problem.set("{s}: bad frame count {d}", .{ path, frames });
                return error.Invalid;
            }
            // The effect (a projectile, a burst) keeps its own colours.
            if (move != .special_1_effect) recolourSurface(surface, &recolour);
            if (moves.get(move)) |old| c.cairo_surface_destroy(old.surface);
            moves.set(move, .{ .surface = surface, .frames = frames });
        }
        if (moves.get(.idle) == null) {
            problem.set("{s} has no idle-<frames>.png", .{directory});
            return error.Invalid;
        }
        if (effect != null and moves.get(.special_1_effect) == null) {
            problem.set("{s}: special.1.effect_at is set but there is no special-1-effect-<frames>.png", .{directory});
            return error.Invalid;
        }
        var fighter: Fighter = .{
            .gpa = gpa,
            .moves = moves,
            .since = now,
            .effect = effect,
            .palette = try gpa.dupe(u8, chosen_palette),
            .attacks = undefined,
            .attack_count = 0,
            .size = size,
            .body = idleBody(&moves),
        };
        fighter.rankAttacks();
        return fighter;
    }

    pub fn deinit(fighter: *Fighter) void {
        for (fighter.moves.values) |strip| if (strip) |loaded| c.cairo_surface_destroy(loaded.surface);
        fighter.presses.deinit(fighter.gpa);
        fighter.directions.deinit(fighter.gpa);
        fighter.effects.deinit(fighter.gpa);
        fighter.gpa.free(fighter.palette);
    }

    /// Palette and moves, for `--diagnose`, written to `writer`.
    pub fn summary(fighter: *const Fighter, writer: *std.Io.Writer) !void {
        try writer.print("palette {s}; attacks quickest first ", .{fighter.palette});
        for (fighter.attacks[0..fighter.attack_count], 0..) |move, index| {
            try writer.print("{s}{s}", .{ if (index > 0) ", " else "", move.fileName() });
        }
        var names: [std.enums.values(Move).len][]const u8 = undefined;
        var count: usize = 0;
        for (std.enums.values(Move)) |move| {
            if (fighter.moves.get(move) != null) {
                names[count] = move.fileName();
                count += 1;
            }
        }
        std.mem.sort([]const u8, names[0..count], {}, struct {
            fn lessThan(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.order(u8, a, b) == .lt;
            }
        }.lessThan);
        try writer.writeAll("; moves ");
        for (names[0..count], 0..) |name, index| try writer.print("{s}{s}", .{ if (index > 0) ", " else "", name });
    }

    /// Notes a key press: it counts towards typing speed and wakes a resting
    /// fighter.
    pub fn input(fighter: *Fighter, now: Instant) void {
        fighter.presses.append(fighter.gpa, now) catch return;
        while (fighter.presses.items.len > 0 and now.since(fighter.presses.items[0]).ns > speed_window.ns) {
            _ = fighter.presses.orderedRemove(0);
        }
    }

    /// The held direction changed (numpad notation). Returns whether the
    /// fighter changed what they are doing.
    pub fn changeDirection(fighter: *Fighter, direction: u8, now: Instant) bool {
        fighter.direction = direction;
        fighter.directions.append(fighter.gpa, .{ direction, now }) catch {};
        while (fighter.directions.items.len > 0 and now.since(fighter.directions.items[0][1]).ns > motion_window.ns) {
            _ = fighter.directions.orderedRemove(0);
        }
        return !fighter.busy(now) and fighter.stance(now);
    }

    /// Whether a special motion was just made: down, then any direction with
    /// a sideways part (diagonals count), within the motion window. That
    /// covers every classic motion (↓↘→, ↓↙←, →↓↘, half circles) without a
    /// per-character list.
    fn motionDone(fighter: *const Fighter, now: Instant) bool {
        var down = false;
        for (fighter.directions.items) |entry| {
            const direction, const at = entry;
            if (now.since(at).ns > motion_window.ns) continue;
            if (direction == 2) {
                down = true;
            } else if (down and direction % 3 != 2) {
                return true;
            }
        }
        return false;
    }

    /// A typed key: right after a special motion, the special; otherwise the
    /// faster the typing, the heavier the move, up to the special at top
    /// speed. Moves play out before the next one starts.
    pub fn press(fighter: *Fighter, now: Instant) bool {
        if (fighter.busy(now)) return false;
        const speed = @as(f64, @floatFromInt(fighter.presses.items.len)) / speed_window.secs();
        var tier: usize = 0;
        for (tiers) |keys| {
            if (speed >= keys) tier += 1;
        }
        const motion = fighter.motionDone(now);
        if ((motion or tier == tiers.len) and fighter.moves.get(.special_1) != null) {
            fighter.directions.clearRetainingCapacity();
            if (fighter.effect != null) {
                // The effect leaves halfway through the move.
                const half: Duration = .{ .ns = fighter.moves.get(.special_1).?.duration().ns / 2 };
                fighter.effects.append(fighter.gpa, now.add(half)) catch {};
            }
            return fighter.start(.special_1, .once, now);
        }
        const attack = pickAttack(fighter.attacks[0..fighter.attack_count], tier) orelse return false;
        return fighter.start(attack, .once, now);
    }

    /// A typo: the fighter takes a hit, whatever they were doing.
    pub fn hit(fighter: *Fighter, now: Instant) bool {
        return fighter.start(.hit, .once, now);
    }

    /// Standing idle with nothing in flight and no key pressed for a while:
    /// nothing needs animating.
    pub fn resting(fighter: *const Fighter, now: Instant) bool {
        if (fighter.current != .idle or fighter.effects.items.len > 0) return false;
        if (fighter.presses.items.len > 0) {
            if (now.since(fighter.presses.items[fighter.presses.items.len - 1]).ns < rest_after.ns) return false;
        }
        return now.since(fighter.since).ns >= rest_after.ns;
    }

    /// Ends finished moves and effects; called every animation frame.
    pub fn update(fighter: *Fighter, now: Instant) void {
        if (fighter.play == .once and !fighter.busy(now)) _ = fighter.stance(now);
        const life: Duration = if (fighter.effect != null and fighter.effect.?.speed > 0.0)
            projectile_life
        else if (fighter.moves.get(.special_1_effect)) |strip|
            strip.duration()
        else
            .zero;
        var index: usize = 0;
        while (index < fighter.effects.items.len) {
            if (now.since(fighter.effects.items[index]).ns < life.ns) {
                index += 1;
            } else {
                _ = fighter.effects.orderedRemove(index);
            }
        }
    }

    fn busy(fighter: *const Fighter, now: Instant) bool {
        if (fighter.play != .once) return false;
        const strip = fighter.moves.get(fighter.current) orelse return false;
        return now.since(fighter.since).ns < strip.duration().ns;
    }

    /// Back to what the held direction says: walking, crouching, jumping or
    /// standing.
    fn stance(fighter: *Fighter, now: Instant) bool {
        const move: Move, const play: Play = switch (fighter.direction) {
            6 => .{ .walk, .loop },
            4 => if (fighter.moves.get(.walk_back) != null) .{ .walk_back, .loop } else .{ .walk, .loop },
            1...3 => .{ .crouch, .hold },
            7...9 => .{ .jump, .once },
            else => .{ .idle, .loop },
        };
        if (move == fighter.current and fighter.play == play and play != .once) return false;
        const started = fighter.start(move, play, now);
        return started or fighter.start(.idle, .loop, now);
    }

    fn start(fighter: *Fighter, move: Move, play: Play, now: Instant) bool {
        if (fighter.moves.get(move) == null) return false;
        fighter.current = move;
        fighter.play = play;
        fighter.since = now;
        return true;
    }

    const Placement = struct { strip: Strip, width: f64, x: f64, y: f64, scale: f64 };

    /// Where to draw a frame of `move`, standing on `bottom`, `height` tall
    /// at idle, with the idle pose's body centred on `center_x`.
    fn placement(fighter: *const Fighter, move: Move, center_x: f64, bottom: f64, height: f64) ?Placement {
        const idle = fighter.moves.get(.idle) orelse return null;
        const strip = fighter.moves.get(move) orelse return null;
        // One scale for every move, so the fighter keeps their size.
        const scale = height * fighter.size / @as(f64, @floatFromInt(idle.height()));
        const left, const body = fighter.body;
        return .{
            .strip = strip,
            .width = @floatFromInt(strip.frameWidth()),
            .x = center_x - (left + body / 2.0) * scale,
            .y = bottom - @as(f64, @floatFromInt(strip.height())) * scale,
            .scale = scale,
        };
    }

    /// How wide the idle pose's body is when drawn `height` tall, in canvas
    /// units.
    pub fn idleWidth(fighter: *const Fighter, height: f64) f64 {
        const idle = fighter.moves.get(.idle) orelse return 0.0;
        return fighter.body[1] * height * fighter.size / @as(f64, @floatFromInt(idle.height()));
    }

    const Flying = struct { strip: Strip, frame: usize, x: f64, y: f64, scale: f64 };

    /// Each effect in flight at `now`, written into `out`.
    fn effectsAt(fighter: *const Fighter, now: Instant, center_x: f64, bottom: f64, height: f64, out: []Flying) []Flying {
        const effect = fighter.effect orelse return out[0..0];
        const strip = fighter.moves.get(.special_1_effect) orelse return out[0..0];
        const idle = fighter.placement(.idle, center_x, bottom, height) orelse return out[0..0];
        const top = bottom - @as(f64, @floatFromInt(idle.strip.height())) * idle.scale;
        var count: usize = 0;
        for (fighter.effects.items) |start_at| {
            if (now.ns < start_at.ns or count == out.len) continue;
            const elapsed = now.since(start_at).secs();
            const index: usize = @intFromFloat(elapsed / frame_time.secs());
            // Projectiles loop their frames; anything else plays once.
            const frame = if (effect.speed > 0.0) index % strip.frames else @min(index, strip.frames - 1);
            out[count] = .{
                .strip = strip,
                .frame = frame,
                .x = idle.x + (effect.at[0] + effect.speed * elapsed) * idle.scale,
                .y = top + effect.at[1] * idle.scale - @as(f64, @floatFromInt(strip.height())) * idle.scale / 2.0,
                .scale = idle.scale,
            };
            count += 1;
        }
        return out[0..count];
    }

    /// How far a jump has lifted the fighter at `now`, in canvas units: one
    /// arc over the length of the jump.
    fn lift(fighter: *const Fighter, now: Instant, height: f64) f64 {
        if (fighter.current != .jump) return 0.0;
        const jump = fighter.moves.get(.jump) orelse return 0.0;
        const progress = now.since(fighter.since).secs() / jump.duration().secs();
        return jump_height * height * c.sin(std.math.pi * std.math.clamp(progress, 0.0, 1.0));
    }

    /// The boxes the fighter and their effects cover.
    pub fn bounds(fighter: *const Fighter, now: Instant, center_x: f64, bottom: f64, height: f64, boxes: *Boxes) void {
        if (fighter.placement(fighter.current, center_x, bottom - fighter.lift(now, height), height)) |at| {
            boxes.add(.{ .x = at.x, .y = at.y, .width = at.width * at.scale, .height = @as(f64, @floatFromInt(at.strip.height())) * at.scale });
        }
        var flying: [16]Flying = undefined;
        for (fighter.effectsAt(now, center_x, bottom, height, &flying)) |effect| {
            const width: f64 = @floatFromInt(effect.strip.frameWidth());
            boxes.add(.{ .x = effect.x, .y = effect.y, .width = width * effect.scale, .height = @as(f64, @floatFromInt(effect.strip.height())) * effect.scale });
        }
    }

    /// Draws the fighter and their effects; see `placement` for the
    /// arguments.
    pub fn draw(fighter: *const Fighter, cr: *c.cairo_t, now: Instant, center_x: f64, bottom: f64, height: f64) void {
        if (fighter.placement(fighter.current, center_x, bottom - fighter.lift(now, height), height)) |at| {
            const index: usize = @intFromFloat(now.since(fighter.since).secs() / frame_time.secs());
            const frame = switch (fighter.play) {
                .loop => index % at.strip.frames,
                .hold, .once => @min(index, at.strip.frames - 1),
            };
            drawFrame(cr, at.strip, frame, at.x, at.y, at.scale);
        }
        var flying: [16]Flying = undefined;
        for (fighter.effectsAt(now, center_x, bottom, height, &flying)) |effect| {
            drawFrame(cr, effect.strip, effect.frame, effect.x, effect.y, effect.scale);
        }
    }

    /// The attack strips, quickest first: fewest frames, then the smallest
    /// frame, so faster typing steps up to heavier moves whatever the source
    /// game called them. A stable sort, so equal attacks keep their order.
    fn rankAttacks(fighter: *Fighter) void {
        fighter.attack_count = 0;
        for (attack_moves) |move| {
            if (fighter.moves.get(move) != null) {
                fighter.attacks[fighter.attack_count] = move;
                fighter.attack_count += 1;
            }
        }
        std.sort.insertion(Move, fighter.attacks[0..fighter.attack_count], &fighter.moves, struct {
            fn lessThan(moves: *const Moves, a: Move, b: Move) bool {
                const strip_a = moves.get(a).?;
                const strip_b = moves.get(b).?;
                if (strip_a.frames != strip_b.frames) return strip_a.frames < strip_b.frames;
                return strip_a.frameArea() < strip_b.frameArea();
            }
        }.lessThan);
    }
};

/// The attack for a speed tier: 1 the quickest, 2 the next quickest, 3 the
/// third (semi-heavy), 4 and above the heaviest (the special falls back to
/// it when there is none). Tier 0 is too slow to attack. Characters with
/// fewer attacks repeat their heaviest.
fn pickAttack(ranked: []const Move, tier: usize) ?Move {
    if (ranked.len == 0 or tier == 0) return null;
    const last = ranked.len - 1;
    const index = if (tier <= 3) @min(tier - 1, last) else last;
    return ranked[index];
}

/// The idle pose's visible columns in its first frame, as (left, width) in
/// sprite pixels. Body-anchored strips pad every frame on the side their
/// poses reach into, so the fighter is placed by their body, not the padding.
fn idleBody(moves: *const Moves) [2]f64 {
    const idle = moves.get(.idle) orelse return .{ 0.0, 0.0 };
    const width = idle.frameWidth();
    c.cairo_surface_flush(idle.surface);
    const data = c.cairo_image_surface_get_data(idle.surface);
    const stride: usize = @intCast(c.cairo_image_surface_get_stride(idle.surface));
    const rows: usize = @intCast(idle.height());
    const opaque_column = struct {
        fn check(pixels: [*c]u8, row_stride: usize, row_count: usize, x: usize) bool {
            for (0..row_count) |y| {
                const at = y * row_stride + x * 4;
                const value = std.mem.readInt(u32, pixels[at..][0..4], .native);
                if (value >> 24 != 0) return true;
            }
            return false;
        }
    }.check;
    var left: ?i32 = null;
    var right: ?i32 = null;
    var x: i32 = 0;
    while (x < width) : (x += 1) {
        if (opaque_column(data, stride, rows, @intCast(x))) {
            left = x;
            break;
        }
    }
    x = width - 1;
    while (x >= 0) : (x -= 1) {
        if (opaque_column(data, stride, rows, @intCast(x))) {
            right = x;
            break;
        }
    }
    if (left == null or right == null) return .{ 0.0, @floatFromInt(width) };
    return .{ @floatFromInt(left.?), @floatFromInt(right.? - left.? + 1) };
}

fn drawFrame(cr: *c.cairo_t, strip: Strip, frame: usize, x: f64, y: f64, scale: f64) void {
    const width: f64 = @floatFromInt(strip.frameWidth());
    c.cairo_save(cr);
    c.cairo_translate(cr, x, y);
    c.cairo_scale(cr, scale, scale);
    c.cairo_rectangle(cr, 0.0, 0.0, width, @floatFromInt(strip.height()));
    c.cairo_clip(cr);
    c.cairo_set_source_surface(cr, strip.surface, -@as(f64, @floatFromInt(frame)) * width, 0.0);
    // Nearest-neighbour keeps the pixel art crisp.
    c.cairo_pattern_set_filter(c.cairo_get_source(cr), c.CAIRO_FILTER_NEAREST);
    c.cairo_paint(cr);
    c.cairo_restore(cr);
}

/// character.toml's settings, as config.load hands them over.
const Settings = struct {
    arena: Allocator,
    map: std.StringHashMapUnmanaged([]const u8) = .empty,

    pub fn set(settings: *Settings, key: []const u8, value: []const u8, _: *Problem) !void {
        try settings.map.put(settings.arena, try settings.arena.dupe(u8, key), try settings.arena.dupe(u8, value));
    }
};

const SettingsMap = std.StringHashMapUnmanaged([]const u8);

/// The special's effect placement from `special.1.effect_at` and
/// `special.1.effect_speed`, if set.
fn readEffect(settings: *const SettingsMap, problem: *Problem) !?Effect {
    const at = settings.get("special.1.effect_at") orelse return null;
    const comma = std.mem.indexOfScalar(u8, at, ',');
    const x = if (comma) |split| std.fmt.parseFloat(f64, std.mem.trim(u8, at[0..split], " \t")) catch null else null;
    const y = if (comma) |split| std.fmt.parseFloat(f64, std.mem.trim(u8, at[split + 1 ..], " \t")) catch null else null;
    if (x == null or y == null) {
        problem.set("special.1.effect_at: expected x,y, got `{s}`", .{at});
        return error.Invalid;
    }
    const speed = if (settings.get("special.1.effect_speed")) |text| std.fmt.parseFloat(f64, text) catch {
        problem.set("special.1.effect_speed: `{s}` isn't a number", .{text});
        return error.Invalid;
    } else 0.0;
    return .{ .at = .{ x.?, y.? }, .speed = speed };
}

/// Original colour → replacement, both 0xRRGGBB.
const ColourMap = std.AutoHashMap(u32, u32);

/// The colour map for `palette`:
/// - `default`: no change;
/// - `1`-`3`: the character's official alternates, or, for a rip without
///   any, the costume dyed in the Ghostty theme's red, green and blue;
/// - `theme` / `theme-<colour>`: the costume dyed in a Ghostty theme colour;
/// - `#rrggbb`: the costume dyed in that colour.
fn colourMap(arena: Allocator, settings: *const SettingsMap, palette: []const u8, theme: *const Theme, problem: *Problem) !ColourMap {
    var map = ColourMap.init(arena);
    if (palette.len == 0 or std.mem.eql(u8, palette, "default")) return map;
    const key = try std.fmt.allocPrint(arena, "palette.{s}", .{palette});
    if (settings.get(key)) |pairs| {
        var parts = std.mem.splitScalar(u8, pairs, ',');
        while (parts.next()) |pair| {
            const colon = std.mem.indexOfScalar(u8, pair, ':') orelse {
                problem.set("bad colour pair `{s}`", .{pair});
                return error.Invalid;
            };
            try map.put(try hex(pair[0..colon], problem), try hex(pair[colon + 1 ..], problem));
        }
        return map;
    }
    var official = false;
    var keys = settings.keyIterator();
    while (keys.next()) |name| {
        if (std.mem.startsWith(u8, name.*, "palette.")) official = true;
    }
    const target: Color = if (!official and palette.len == 1 and palette[0] >= '1' and palette[0] <= '3')
        ([_]Color{ theme.red, theme.green, theme.blue })[palette[0] - '1']
    else if (palette[0] == '#') blk: {
        const rgb = try hex(palette[1..], problem);
        const channel = struct {
            fn of(value: u32, shift: u5) f64 {
                return @as(f64, @floatFromInt((value >> shift) & 0xff)) / 255.0;
            }
        }.of;
        break :blk .{ .r = channel(rgb, 16), .g = channel(rgb, 8), .b = channel(rgb, 0) };
    } else if (std.mem.startsWith(u8, palette, "theme")) blk: {
        const name = std.mem.trimStart(u8, palette["theme".len..], "-");
        const named = [_]struct { []const u8, Color }{
            .{ "", theme.cyan },           .{ "cyan", theme.cyan },             .{ "red", theme.red },
            .{ "green", theme.green },     .{ "yellow", theme.yellow },         .{ "blue", theme.blue },
            .{ "magenta", theme.magenta }, .{ "foreground", theme.foreground },
        };
        for (named) |entry| {
            if (std.mem.eql(u8, entry[0], name)) break :blk entry[1];
        }
        problem.set("palette theme-{s}: use red, green, yellow, blue, magenta, cyan or foreground", .{name});
        return error.Invalid;
    } else {
        problem.set("no palette `{s}`; use default, 1-3, theme, theme-<colour> or #rrggbb", .{palette});
        return error.Invalid;
    };
    return dye(arena, settings, target, problem);
}

fn hex(text: []const u8, problem: *Problem) !u32 {
    return std.fmt.parseInt(u32, std.mem.trim(u8, text, &std.ascii.whitespace), 16) catch {
        problem.set("bad colour `{s}`", .{text});
        return error.Invalid;
    };
}

/// The costume colours (`theme = …` in character.toml) dyed `target`,
/// keeping their shading around the main colour (the one below the
/// highlight), which becomes `target` itself.
fn dye(arena: Allocator, settings: *const SettingsMap, target: Color, problem: *Problem) !ColourMap {
    const costume_text = settings.get("theme") orelse {
        problem.set("dyeing needs a `theme = …` costume colour list in character.toml", .{});
        return error.Invalid;
    };
    var costume: std.ArrayList(u32) = .empty;
    var parts = std.mem.splitScalar(u8, costume_text, ',');
    while (parts.next()) |part| try costume.append(arena, try hex(part, problem));
    const lumas = try arena.alloc(f64, costume.items.len);
    for (costume.items, lumas) |colour, *value| value.* = luma(colour);
    std.mem.sort(f64, lumas, {}, std.sort.asc(f64));
    const main = @max(lumas[lumas.len -| 2], 1.0);
    var map = ColourMap.init(arena);
    for (costume.items) |colour| try map.put(colour, scaled(target, luma(colour) / main));
    return map;
}

fn luma(colour: u32) f64 {
    const channel = struct {
        fn of(value: u32, shift: u5) f64 {
            return @floatFromInt((value >> shift) & 0xff);
        }
    }.of;
    return 0.299 * channel(colour, 16) + 0.587 * channel(colour, 8) + 0.114 * channel(colour, 0);
}

/// `colour` darkened by `factor` below 1, or lightened towards white above.
fn scaled(colour: Color, factor: f64) u32 {
    const channel = struct {
        fn of(value_in: f64, by: f64) u32 {
            const value = if (by <= 1.0) value_in * by else value_in + (1.0 - value_in) * @min(by - 1.0, 1.0);
            return @intFromFloat(@round(std.math.clamp(value, 0.0, 1.0) * 255.0));
        }
    }.of;
    return channel(colour.r, factor) << 16 | channel(colour.g, factor) << 8 | channel(colour.b, factor);
}

/// Swaps colours in place. Sprite pixels are fully opaque or transparent, so
/// premultiplied alpha needs no care.
fn recolourSurface(surface: *c.cairo_surface_t, map: *const ColourMap) void {
    if (map.count() == 0) return;
    c.cairo_surface_flush(surface);
    const data = c.cairo_image_surface_get_data(surface);
    const stride: usize = @intCast(c.cairo_image_surface_get_stride(surface));
    const rows: usize = @intCast(c.cairo_image_surface_get_height(surface));
    const bytes = data[0 .. stride * rows];
    var at: usize = 0;
    while (at + 4 <= bytes.len) : (at += 4) {
        const pixel = bytes[at..][0..4];
        const value = std.mem.readInt(u32, pixel, .native);
        if (value >> 24 == 0xff) {
            if (map.get(value & 0xff_ffff)) |colour| std.mem.writeInt(u32, pixel, 0xff00_0000 | colour, .native);
        }
    }
    // Cairo caches surfaces; it must know the pixels changed.
    c.cairo_surface_mark_dirty(surface);
}

// Tests.

test "file names split into move and number" {
    const move, const number = splitName("special-1-effect-12");
    try std.testing.expectEqualStrings("special-1-effect", move);
    try std.testing.expectEqual(12, number.?);
    try std.testing.expectEqualStrings("idle", splitName("idle")[0]);
    try std.testing.expectEqual(null, splitName("walk-back")[1]);
}

fn testStrip(frames: usize, width: i32) Strip {
    return .{ .surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, width * @as(i32, @intCast(frames)), 10).?, .frames = frames };
}

fn testFighter(moves_list: []const struct { Move, Strip }) Fighter {
    var moves: Moves = .initFill(null);
    for (moves_list) |entry| moves.set(entry[0], entry[1]);
    var fighter: Fighter = .{
        .gpa = std.testing.allocator,
        .moves = moves,
        .since = .{ .ns = 0 },
        .effect = null,
        .palette = std.testing.allocator.dupe(u8, "default") catch unreachable,
        .attacks = undefined,
        .attack_count = 0,
        .size = 1.0,
        .body = idleBody(&moves),
    };
    fighter.rankAttacks();
    return fighter;
}

/// Types `keys` presses spread over the speed window, ending at `now`.
fn typeKeys(fighter: *Fighter, keys: u64, now: Instant) void {
    for (0..keys) |key| {
        const back = speed_window.ns * (keys - 1 - key) / @max(keys, 1);
        fighter.input(now.sub(.{ .ns = back }));
    }
}

fn full() Fighter {
    // Attack names deliberately don't match their cost.
    return testFighter(&.{
        .{ .idle, testStrip(2, 4) }, .{ .hk, testStrip(2, 4) },        .{ .lp, testStrip(3, 4) },
        .{ .mk, testStrip(4, 4) },   .{ .hp, testStrip(5, 4) },        .{ .lk, testStrip(6, 4) },
        .{ .mp, testStrip(9, 4) },   .{ .special_1, testStrip(3, 4) },
    });
}

const test_now: Instant = .{ .ns = 100 * time.ns_per_s };

test "faster typing plays heavier moves" {
    const plays = struct {
        fn after(keys: u64) ?Move {
            var fighter = full();
            defer fighter.deinit();
            typeKeys(&fighter, keys, test_now);
            return if (fighter.press(test_now)) fighter.current else null;
        }
    }.after;
    // Keys per second over a 2 s window: 1, 2, 4, 6, 8, 10.
    try std.testing.expectEqual(null, plays(2));
    // Ranked hk, lp, mk, hp, lk, mp: quickest, next, third, heaviest.
    try std.testing.expectEqual(Move.hk, plays(4).?);
    try std.testing.expectEqual(Move.lp, plays(8).?);
    try std.testing.expectEqual(Move.mk, plays(12).?);
    try std.testing.expectEqual(Move.mp, plays(16).?);
    try std.testing.expectEqual(Move.special_1, plays(20).?);
}

test "fewer attacks repeat the heaviest" {
    const two = [_]Move{ .lp, .hp };
    const expected = [_]?Move{ null, .lp, .hp, .hp, .hp, .hp };
    for (expected, 0..) |want, tier| try std.testing.expectEqual(want, pickAttack(&two, tier));
    try std.testing.expectEqual(null, pickAttack(&.{}, 3));
}

test "a motion then any key plays the special" {
    const ms = struct {
        fn at(n: u64) Instant {
            return test_now.add(.ms(n));
        }
    }.at;
    // Down then forward, diagonal optional, then a key at typing speed 0.
    for ([_][]const u8{ &.{ 2, 3, 6, 5 }, &.{ 2, 6, 5 }, &.{ 2, 1, 4, 5 }, &.{ 6, 2, 3, 5 } }) |motion| {
        var fighter = full();
        defer fighter.deinit();
        for (motion, 0..) |direction, step| _ = fighter.changeDirection(direction, ms(step * 50));
        try std.testing.expect(fighter.press(ms(300)));
        try std.testing.expectEqual(Move.special_1, fighter.current);
    }
    // No motion, too slow: nothing. A stale motion doesn't count either.
    var slow = full();
    defer slow.deinit();
    try std.testing.expect(!slow.press(test_now));
    _ = slow.changeDirection(2, test_now);
    _ = slow.changeDirection(6, ms(50));
    try std.testing.expect(!slow.press(ms(50 + 700 * 2)));
    // Down alone, or sideways alone, isn't a motion.
    var sideways = full();
    defer sideways.deinit();
    _ = sideways.changeDirection(6, test_now);
    _ = sideways.changeDirection(2, ms(50));
    _ = sideways.changeDirection(5, ms(100));
    try std.testing.expect(!sideways.press(ms(150)));
}

test "moves play out and directions move" {
    var fighter = testFighter(&.{
        .{ .idle, testStrip(2, 4) },   .{ .walk, testStrip(2, 4) },
        .{ .crouch, testStrip(2, 4) }, .{ .lp, testStrip(2, 4) },
    });
    defer fighter.deinit();
    _ = fighter.changeDirection(6, test_now);
    try std.testing.expectEqual(Move.walk, fighter.current);
    _ = fighter.changeDirection(2, test_now);
    try std.testing.expectEqual(Move.crouch, fighter.current);
    _ = fighter.changeDirection(5, test_now);
    typeKeys(&fighter, 8, test_now);
    try std.testing.expect(fighter.press(test_now));
    try std.testing.expectEqual(Move.lp, fighter.current);
    // Busy until it finishes, then back to the stance.
    try std.testing.expect(!fighter.press(test_now));
    fighter.update(test_now.add(.{ .ns = frame_time.ns * 3 }));
    try std.testing.expectEqual(Move.idle, fighter.current);
}

test "an idle fighter rests until a key" {
    var fighter = full();
    defer fighter.deinit();
    fighter.since = test_now;
    fighter.input(test_now);
    try std.testing.expect(!fighter.resting(test_now.add(.ms(1000))));
    try std.testing.expect(fighter.resting(test_now.add(rest_after)));
    // A key and a move keep them awake.
    const later = test_now.add(.{ .ns = rest_after.ns * 2 });
    typeKeys(&fighter, 8, later);
    _ = fighter.press(later);
    try std.testing.expect(!fighter.resting(later.add(.ms(1000))));
}

test "special effect placement is read" {
    var problem: Problem = .{};
    var settings: SettingsMap = .empty;
    defer settings.deinit(std.testing.allocator);
    try settings.put(std.testing.allocator, "special.1.effect_at", "10,20");
    try settings.put(std.testing.allocator, "special.1.effect_speed", "300");
    const placed = (try readEffect(&settings, &problem)).?;
    try std.testing.expectEqual(Effect{ .at = .{ 10.0, 20.0 }, .speed = 300.0 }, placed);
    const empty: SettingsMap = .empty;
    try std.testing.expectEqual(null, try readEffect(&empty, &problem));
}

test "jumps arc up and land" {
    var fighter = testFighter(&.{ .{ .idle, testStrip(2, 4) }, .{ .jump, testStrip(2, 4) } });
    defer fighter.deinit();
    _ = fighter.changeDirection(8, test_now);
    try std.testing.expectEqual(@as(f64, 0.0), fighter.lift(test_now, 100.0));
    // Two frames: the top of the arc is halfway, one frame in.
    try std.testing.expect(@abs(fighter.lift(test_now.add(frame_time), 100.0) - jump_height * 100.0) < 1e-6);
    try std.testing.expect(@abs(fighter.lift(test_now.add(.{ .ns = frame_time.ns * 2 }), 100.0)) < 1e-6);
}

test "placed by the idle body, not its padding" {
    // A 10-wide frame whose body fills columns 4-5.
    const idle = testStrip(2, 10);
    {
        const cr = c.cairo_create(idle.surface).?;
        c.cairo_rectangle(cr, 4.0, 2.0, 2.0, 6.0);
        c.cairo_fill(cr);
        c.cairo_destroy(cr);
    }
    var fighter = testFighter(&.{.{ .idle, idle }});
    defer fighter.deinit();
    try std.testing.expectEqual([2]f64{ 4.0, 2.0 }, fighter.body);
    // Drawn at scale 1, the body's centre (column 5) lands on center_x.
    const at = fighter.placement(.idle, 100.0, 10.0, 10.0).?;
    try std.testing.expectEqual(@as(f64, 95.0), at.x);
    try std.testing.expectEqual(@as(f64, 1.0), at.scale);
    try std.testing.expectEqual(@as(f64, 2.0), fighter.idleWidth(10.0));
}

test "palettes and theme recolour" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var problem: Problem = .{};
    var settings: SettingsMap = .empty;
    try settings.put(arena, "palette.1", "f0d000:e07000, 603000:400000");
    try settings.put(arena, "theme", "603000, f0d000");
    const theme: Theme = .{};
    const one = try colourMap(arena, &settings, "1", &theme, &problem);
    try std.testing.expectEqual(@as(u32, 0xe07000), one.get(0xf0d000).?);
    const themed = try colourMap(arena, &settings, "theme-red", &theme, &problem);
    // The main costume colour (below the highlight) becomes the theme colour.
    try std.testing.expectEqual(scaled(theme.red, 1.0), themed.get(0x603000).?);
    try std.testing.expectError(error.Invalid, colourMap(arena, &settings, "7", &theme, &problem));
    // Custom colours dye the costume too.
    const custom = try colourMap(arena, &settings, "#ff0000", &theme, &problem);
    try std.testing.expectEqual(@as(u32, 0xff0000), custom.get(0x603000).?);
}

test "rips without alternates get theme palettes" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var problem: Problem = .{};
    var settings: SettingsMap = .empty;
    try settings.put(arena, "theme", "603000, f0d000");
    const theme: Theme = .{};
    for ([_]struct { []const u8, Color }{ .{ "1", theme.red }, .{ "2", theme.green }, .{ "3", theme.blue } }) |entry| {
        const map = try colourMap(arena, &settings, entry[0], &theme, &problem);
        try std.testing.expectEqual(scaled(entry[1], 1.0), map.get(0x603000).?);
    }
    try std.testing.expectError(error.Invalid, colourMap(arena, &settings, "4", &theme, &problem));
}
