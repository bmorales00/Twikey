//! A keyboard layout from Oryx, as Keymapp caches it: per layer, each key's
//! labels, the key codes it sends, its colour, and whether it falls through
//! to the base layer. Drawing lives elsewhere; this is the data.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const c = @import("c");
const Board = @import("board.zig").Board;
const config = @import("config.zig");
const theme = @import("theme.zig");
const symbols = @import("symbols.zig");
const Color = theme.Color;
const Problem = @import("problem.zig").Problem;
const keynames = @import("keynames.zig");

/// Physical keys by their Oryx position (every board has fewer than 128).
pub const KeySet = std.StaticBitSet(128);

/// Output key codes held down, with how many sources hold each (two
/// keyboards' Shift keys, say). Indexed by evdev code.
pub const Held = struct {
    counts: [c.KEY_CNT]u16 = @splat(0),

    pub fn isDown(held: *const Held, code: u16) bool {
        return code < held.counts.len and held.counts[code] > 0;
    }
};

/// The evdev codes a key sends: at most one per action (tap, hold, double
/// tap, tap-and-hold), without repeats.
pub const Codes = struct {
    items: [4]u16 = undefined,
    len: u8 = 0,

    pub fn contains(codes: *const Codes, code: u16) bool {
        return std.mem.indexOfScalar(u16, codes.items[0..codes.len], code) != null;
    }

    fn add(codes: *Codes, code: u16) void {
        if (!codes.contains(code)) {
            codes.items[codes.len] = code;
            codes.len += 1;
        }
    }

    pub fn slice(codes: *const Codes) []const u16 {
        return codes.items[0..codes.len];
    }
};

pub const Key = struct {
    label: []const u8,
    /// Hold/double-tap action shown small under the main label.
    sub_label: []const u8,
    codes: Codes,
    glow: ?Color,
    /// Falls through to the base layer; drawn faded on other layers.
    inherited: bool,
};

pub const Layer = struct {
    position: i32,
    title: []const u8,
    /// Oryx layer colour; null when unset (Oryx stores `#000` for that).
    color: ?Color,
    /// The colour most of the layer's own keys have (not counting black,
    /// which is a light turned off), if any have one.
    key_color: ?Color,
    keys: []Key,
};

pub const Layout = struct {
    /// Owns every string and slice below.
    arena: std.heap.ArenaAllocator,
    /// The keyboard the layout is for.
    board: Board,
    title: []const u8,
    /// Oryx's id for this revision of the layout.
    revision: []const u8,
    /// The keyboard's firmware id (`layout/revision`) it was picked for.
    firmware: ?[]const u8,
    /// Whether labels show keys like Backspace as symbols (`key_symbols`).
    symbols: bool = false,
    layers: []Layer,

    pub fn deinit(layout: *Layout) void {
        layout.arena.deinit();
    }

    /// The cached layout the keyboard runs: of the connected `board` (any
    /// supported one when none is connected), the revision named by
    /// `firmware` (Oryx's `layout/revision` id), else the newest revision of
    /// that layout, else the newest of all (firmware not from Oryx, or a
    /// revision Keymapp never downloaded).
    pub fn load(gpa: Allocator, io: Io, cache: Cache, board: ?Board, firmware: ?[]const u8, with_symbols: bool, problem: *Problem) !Layout {
        const has_folder = config.isDir(io, cache.folder);
        const has_database = config.isFile(io, cache.database);
        if (!has_folder and !has_database) {
            problem.set("no Keymapp cache in {s}", .{cache.folder});
            return error.NoCache;
        }
        // JSON trees live here until the chosen one has been copied out.
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const arena = scratch.allocator();

        // The flashed revision by its ids alone: parsing every cached revision
        // costs more than the rest of startup's reading together.
        if (firmware) |id| if (std.mem.indexOfScalar(u8, id, '/')) |slash| {
            const flashed = if (has_folder) cachedFile(io, arena, cache.folder, id[0..slash], id[slash + 1 ..], board) else null;
            const found = flashed orelse if (has_database) databaseRevision(arena, cache.database, id[slash + 1 ..], board) else null;
            if (found) |layout| return fromOryx(gpa, layout, firmware, with_symbols, problem);
        };

        var candidates: std.ArrayList(Value) = .empty;
        if (has_folder) try cachedFiles(io, arena, cache.folder, board, &candidates);
        if (has_database) databaseRevisions(arena, cache.database, board, &candidates, problem) catch |err| {
            // Older Keymapp's cache only matters when there is no newer one.
            if (!has_folder) return err;
        };
        const layout = pickRevision(candidates.items, firmware) orelse {
            problem.set("Keymapp has no cached {s} layout", .{if (board) |known| known.name() else "ZSA keyboard"});
            return error.NoLayout;
        };
        return fromOryx(gpa, layout, firmware, with_symbols, problem);
    }

    /// One Oryx layout (the `layout` object Keymapp caches and Oryx's API
    /// returns), for the board its `geometry` names.
    pub fn fromOryx(gpa: Allocator, layout: Value, firmware: ?[]const u8, with_symbols: bool, problem: *Problem) !Layout {
        const geometry = string(field(layout, "geometry")) orelse "";
        const board = Board.fromGeometry(geometry) orelse {
            problem.set("unsupported keyboard geometry \"{s}\"", .{geometry});
            return error.Unsupported;
        };
        const key_count = board.keyCount();
        const revision = field(layout, "revision");
        const raw_layers = array(field(revision, "layers")) orelse {
            problem.set("the layout's revision has no layers", .{});
            return error.NoLayers;
        };

        var result: Layout = .{
            .arena = std.heap.ArenaAllocator.init(gpa),
            .board = board,
            .title = "",
            .revision = "",
            .firmware = null,
            .layers = &.{},
        };
        errdefer result.deinit();
        const arena = result.arena.allocator();

        // Layers by position; a stable sort, so equal positions keep their
        // order.
        const sorted = try arena.dupe(Value, raw_layers);
        std.sort.insertion(Value, sorted, {}, struct {
            fn lessThan(_: void, a: Value, b: Value) bool {
                return (integer(field(a, "position")) orelse 0) < (integer(field(b, "position")) orelse 0);
            }
        }.lessThan);
        for (sorted) |raw| {
            const keys = array(field(raw, "keys")) orelse &.{};
            if (keys.len != key_count) {
                problem.set("the layout does not contain {d} keys per layer", .{key_count});
                return error.KeyCount;
            }
        }
        if (sorted.len == 0) {
            problem.set("the layout's revision has no layers", .{});
            return error.NoLayers;
        }
        var base = sorted[0];
        for (sorted) |raw| {
            if (integer(field(raw, "position")) == 0) {
                base = raw;
                break;
            }
        }
        const base_keys = array(field(base, "keys")).?;

        const layers = try arena.alloc(Layer, sorted.len);
        for (sorted, layers) |raw, *visual| {
            const position: i32 = @truncate(integer(field(raw, "position")) orelse 0);
            const keys = try arena.alloc(Key, key_count);
            for (array(field(raw, "keys")).?, base_keys, keys) |raw_key, base_key, *prepared| {
                prepared.* = try prepareKey(arena, raw_key, base_key, position, with_symbols);
            }
            const color = if (string(field(raw, "color"))) |hex| theme.parseColor(hex) else null;
            visual.* = .{
                .position = position,
                .title = try arena.dupe(u8, string(field(raw, "title")) orelse "Layer"),
                .color = if (color) |value| (if (value.r + value.g + value.b > 0.0) value else null) else null,
                .key_color = mostCommonColor(keys),
                .keys = keys,
            };
        }
        result.layers = layers;
        result.title = try arena.dupe(u8, string(field(layout, "title")) orelse "Oryx layout");
        result.revision = try arena.dupe(u8, string(field(revision, "hashId")) orelse "");
        result.firmware = if (firmware) |id| try arena.dupe(u8, id) else null;
        result.symbols = with_symbols;
        return result;
    }

    /// A stand-in until Keymapp has cached a layout: `board`'s keys, blank.
    pub fn placeholder(gpa: Allocator, board: Board) !Layout {
        var result: Layout = .{
            .arena = std.heap.ArenaAllocator.init(gpa),
            .board = board,
            .title = "No layout yet",
            .revision = "",
            .firmware = null,
            .layers = &.{},
        };
        errdefer result.deinit();
        const arena = result.arena.allocator();
        const keys = try arena.alloc(Key, board.keyCount());
        @memset(keys, .{ .label = "", .sub_label = "", .codes = .{}, .glow = null, .inherited = false });
        const layers = try arena.alloc(Layer, 1);
        layers[0] = .{ .position = 0, .title = "No layout", .color = null, .key_color = null, .keys = keys };
        result.layers = layers;
        return result;
    }

    /// Whether this is the exact revision the keyboard runs.
    pub fn isFlashed(layout: *const Layout) bool {
        const id = layout.firmware orelse return false;
        const slash = std.mem.indexOfScalar(u8, id, '/') orelse return false;
        return std.mem.eql(u8, id[slash + 1 ..], layout.revision);
    }

    pub fn hasLayer(layout: *const Layout, position: i32) bool {
        for (layout.layers) |candidate| {
            if (candidate.position == position) return true;
        }
        return false;
    }

    pub fn layerTitle(layout: *const Layout, position: i32) []const u8 {
        return layout.layer(position).title;
    }

    /// The layer at `position`, else the first one.
    pub fn layer(layout: *const Layout, position: i32) *const Layer {
        for (layout.layers) |*candidate| {
            if (candidate.position == position) return candidate;
        }
        return &layout.layers[0];
    }

    pub fn key(layout: *const Layout, position: i32, index: usize) *const Key {
        return &layout.layer(position).keys[index];
    }

    /// What the key history shows for output `code` typed on `position`,
    /// with the key's Oryx colour: the label of the held physical key that
    /// sends it (when reports say which; the lowest-numbered if several do),
    /// else of the first key on the layer or the base layer that sends it,
    /// else the code's own name. Held modifiers go in front. The label is
    /// written into `buffer`.
    pub fn typedLabel(layout: *const Layout, buffer: []u8, position: i32, code: u16, physical: ?*const KeySet, held: *const Held) struct { []const u8, ?Color } {
        const keys = layout.layer(position).keys;
        var found: ?*const Key = null;
        if (physical) |pressed| {
            var iterator = pressed.iterator(.{});
            while (iterator.next()) |index| {
                if (index < keys.len and sends(&keys[index], code)) {
                    found = &keys[index];
                    break;
                }
            }
        }
        if (found == null) found = firstSending(keys, code);
        if (found == null) found = firstSending(layout.layer(0).keys, code);
        var name_buffer: [64]u8 = undefined;
        const label = if (found) |pressed| pressed.label else codeName(&name_buffer, code);
        return .{ withModifiers(buffer, label, held, layout.symbols), if (found) |pressed| pressed.glow else null };
    }
};

fn sends(key: *const Key, code: u16) bool {
    return key.codes.contains(code) and key.label.len > 0;
}

fn firstSending(keys: []const Key, code: u16) ?*const Key {
    for (keys) |*candidate| {
        if (sends(candidate, code)) return candidate;
    }
    return null;
}

// JSON access that treats a missing field and a field of the wrong type
// alike (null): Oryx's schema is loose and partly undocumented.

fn field(value: ?Value, name: []const u8) ?Value {
    const object = value orelse return null;
    if (object != .object) return null;
    return object.object.get(name);
}

fn string(value: ?Value) ?[]const u8 {
    const v = value orelse return null;
    return if (v == .string) v.string else null;
}

fn integer(value: ?Value) ?i64 {
    const v = value orelse return null;
    return if (v == .integer) v.integer else null;
}

fn boolean(value: ?Value) ?bool {
    const v = value orelse return null;
    return if (v == .bool) v.bool else null;
}

fn array(value: ?Value) ?[]Value {
    const v = value orelse return null;
    return if (v == .array) v.array.items else null;
}

/// Missing or `null`.
fn isNull(value: ?Value) bool {
    const v = value orelse return true;
    return v == .null;
}

fn columnBytes(statement: ?*c.sqlite3_stmt) []const u8 {
    const data: ?[*]const u8 = @ptrCast(c.sqlite3_column_blob(statement, 0));
    const len: usize = @intCast(c.sqlite3_column_bytes(statement, 0));
    return if (data) |bytes| bytes[0..len] else "";
}

/// Where Keymapp caches layouts: newer Keymapp keeps one JSON file per
/// revision in `folder` (`<layout>-<revision>.json`), older Keymapp a SQLite
/// `database`. Either or both may be there.
pub const Cache = struct { folder: []const u8, database: []const u8 };

/// `layout` (Oryx's layout object), if it is one of a supported board (the
/// connected one, if any) with layers.
fn usable(layout: ?Value, board: ?Board) ?Value {
    const cached = Board.fromGeometry(string(field(layout, "geometry")) orelse "") orelse return null;
    if (board) |wanted| if (wanted != cached) return null;
    if (array(field(field(layout, "revision"), "layers")) == null) return null;
    return layout;
}

/// The layout in a JSON cache file, if usable.
fn parseFile(io: Io, arena: Allocator, path: []const u8, board: ?Board) ?Value {
    const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20)) catch return null;
    return usable(std.json.parseFromSliceLeaky(Value, arena, bytes, .{}) catch return null, board);
}

/// The revision `revision` of layout `layout_id` from newer Keymapp's cache
/// `folder`, if it is there and usable.
fn cachedFile(io: Io, arena: Allocator, folder: []const u8, layout_id: []const u8, revision: []const u8, board: ?Board) ?Value {
    const name = std.fmt.allocPrint(arena, "{s}-{s}.json", .{ layout_id, revision }) catch return null;
    return parseFile(io, arena, std.fs.path.join(arena, &.{ folder, name }) catch return null, board);
}

/// Every usable layout in newer Keymapp's cache `folder`, added to `candidates`.
fn cachedFiles(io: Io, arena: Allocator, folder: []const u8, board: ?Board, candidates: *std.ArrayList(Value)) !void {
    var dir = Io.Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var entries = dir.iterate();
    while (entries.next(io) catch null) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
        const path = try std.fs.path.join(arena, &.{ folder, entry.name });
        if (parseFile(io, arena, path, board)) |layout| try candidates.append(arena, layout);
    }
}

/// The layout in a row of older Keymapp's database, if usable.
fn parseRow(arena: Allocator, statement: ?*c.sqlite3_stmt, board: ?Board) ?Value {
    const data = std.json.parseFromSliceLeaky(Value, arena, columnBytes(statement), .{}) catch return null;
    return usable(field(data, "layout"), board);
}

/// Opens older Keymapp's database read-only.
fn openDatabase(arena: Allocator, database: []const u8, problem: *Problem) !?*c.sqlite3 {
    var db: ?*c.sqlite3 = null;
    if (c.sqlite3_open_v2(try arena.dupeSentinel(u8, database, 0), &db, c.SQLITE_OPEN_READONLY, null) != c.SQLITE_OK) {
        problem.set("cannot open Keymapp database {s}: {s}", .{ database, std.mem.span(c.sqlite3_errmsg(db)) });
        _ = c.sqlite3_close(db);
        return error.Database;
    }
    return db;
}

/// Revision `revision` from older Keymapp's database, if it is there and
/// usable.
fn databaseRevision(arena: Allocator, database: []const u8, revision: []const u8, board: ?Board) ?Value {
    var problem: Problem = .{};
    const db = openDatabase(arena, database, &problem) catch return null;
    defer _ = c.sqlite3_close(db);
    var statement: ?*c.sqlite3_stmt = null;
    defer _ = c.sqlite3_finalize(statement);
    if (c.sqlite3_prepare_v2(db, "SELECT data FROM revision WHERE revisionId = ?1", -1, &statement, null) != c.SQLITE_OK or
        c.sqlite3_bind_text(statement, 1, revision.ptr, @intCast(revision.len), null) != c.SQLITE_OK or
        c.sqlite3_step(statement) != c.SQLITE_ROW) return null;
    return parseRow(arena, statement, board);
}

/// Every usable layout in older Keymapp's database, added to `candidates`.
fn databaseRevisions(arena: Allocator, database: []const u8, board: ?Board, candidates: *std.ArrayList(Value), problem: *Problem) !void {
    const db = try openDatabase(arena, database, problem);
    defer _ = c.sqlite3_close(db);
    var statement: ?*c.sqlite3_stmt = null;
    defer _ = c.sqlite3_finalize(statement);
    if (c.sqlite3_prepare_v2(db, "SELECT data FROM revision", -1, &statement, null) != c.SQLITE_OK) {
        problem.set("cannot read Keymapp database {s}: {s}", .{ database, std.mem.span(c.sqlite3_errmsg(db)) });
        return error.Database;
    }
    while (c.sqlite3_step(statement) == c.SQLITE_ROW) {
        if (parseRow(arena, statement, board)) |layout| try candidates.append(arena, layout);
    }
}

/// The revision `firmware` names, else the newest of its layout, else the
/// newest overall; see `Layout.load`. Ties go to the last one.
fn pickRevision(candidates: []const Value, firmware: ?[]const u8) ?Value {
    var layout_id: ?[]const u8 = null;
    var revision_id: ?[]const u8 = null;
    if (firmware) |id| if (std.mem.indexOfScalar(u8, id, '/')) |slash| {
        layout_id = id[0..slash];
        revision_id = id[slash + 1 ..];
    };
    const Rank = struct {
        exact: bool,
        same_layout: bool,
        created: []const u8,

        fn of(layout: Value, layout_wanted: ?[]const u8, revision_wanted: ?[]const u8) @This() {
            const revision = field(layout, "revision");
            return .{
                .exact = matches(string(field(revision, "hashId")), revision_wanted),
                .same_layout = matches(string(field(layout, "hashId")), layout_wanted),
                .created = string(field(revision, "createdAt")) orelse "",
            };
        }

        fn matches(id: ?[]const u8, wanted: ?[]const u8) bool {
            return wanted != null and id != null and std.mem.eql(u8, id.?, wanted.?);
        }

        fn atLeast(rank: @This(), other: @This()) bool {
            if (rank.exact != other.exact) return rank.exact;
            if (rank.same_layout != other.same_layout) return rank.same_layout;
            return std.mem.order(u8, rank.created, other.created) != .lt;
        }
    };
    var best: ?Value = null;
    var best_rank: Rank = undefined;
    for (candidates) |candidate| {
        const rank = Rank.of(candidate, layout_id, revision_id);
        if (best == null or rank.atLeast(best_rank)) {
            best = candidate;
            best_rank = rank;
        }
    }
    return best;
}

/// The colour most of `keys` have of their own (see `ownColor`); the first
/// such colour on a tie.
fn mostCommonColor(keys: []const Key) ?Color {
    var best: ?Color = null;
    var best_count: usize = 0;
    for (keys, 0..) |key, index| {
        const color = ownColor(key) orelse continue;
        var count: usize = 0;
        for (keys[index..]) |other| {
            if (ownColor(other)) |other_color| if (std.meta.eql(other_color, color)) {
                count += 1;
            };
        }
        if (count > best_count) {
            best = color;
            best_count = count;
        }
    }
    return best;
}

/// A key's Oryx colour, unless it falls through to the base layer or is
/// black (a light turned off).
fn ownColor(key: Key) ?Color {
    const color = key.glow orelse return null;
    if (key.inherited or color.r + color.g + color.b == 0.0) return null;
    return color;
}

fn actionsFor(key: Value) [4]?Value {
    return .{ field(key, "tap"), field(key, "hold"), field(key, "doubleTap"), field(key, "tapHold") };
}

fn prepareKey(arena: Allocator, key: Value, base: Value, position: i32, with_symbols: bool) !Key {
    // Oryx's unassigned keys are transparent. KC_NO is the explicit disabled
    // key; macro carrier codes must not trigger inheritance.
    const actions = actionsFor(key);
    var inherits = position != 0;
    if (inherits) {
        var all_null = true;
        var all_transparent = true;
        for (actions) |action| {
            if (isNull(action)) continue;
            all_null = false;
            const transparent = std.mem.eql(u8, string(field(action, "code")) orelse "", "KC_TRANSPARENT");
            if (!transparent or !isNull(field(action, "macro"))) all_transparent = false;
        }
        inherits = all_null or all_transparent;
    }
    var labels = try keyLabels(arena, key, with_symbols);
    if (inherits and string(field(key, "customLabel")) == null) labels = try keyLabels(arena, base, with_symbols);
    const glow = blk: {
        if (string(field(key, "glowColor"))) |hex| if (theme.parseColor(hex)) |color| break :blk color;
        if (inherits) if (string(field(base, "glowColor"))) |hex| break :blk theme.parseColor(hex);
        break :blk null;
    };
    return .{
        .label = labels[0],
        .sub_label = labels[1],
        .codes = eventCodes(if (inherits) base else key),
        .glow = glow,
        .inherited = inherits,
    };
}

/// Main and secondary labels, filled in Keymapp's order: tap, hold, double
/// tap, tap-and-hold. A custom label replaces both. `with_symbols` shows
/// keys like Backspace as their symbol (symbols.zig).
fn keyLabels(arena: Allocator, key: Value, with_symbols: bool) ![2][]const u8 {
    if (string(field(key, "customLabel"))) |label| return .{ try arena.dupe(u8, label), "" };
    var labels: [2][]const u8 = .{ "", "" };
    var filled: usize = 0;
    for (actionsFor(key)) |action| {
        if (filled == 2) break;
        const label = try actionLabel(arena, action, with_symbols);
        if (label.len == 0) continue;
        labels[filled] = label;
        filled += 1;
    }
    return labels;
}

fn eventCodes(key: Value) Codes {
    var codes: Codes = .{};
    for (actionsFor(key)) |action| {
        // A macro emits several synthetic events. Its final key is normally
        // the distinguishing event (the earlier prefix is often shared).
        var code: ?[]const u8 = null;
        if (array(field(field(action, "macro"), "keys"))) |keys| {
            if (keys.len > 0) code = string(field(keys[keys.len - 1], "code"));
        }
        if (code == null) code = string(field(action, "code"));
        if (code) |name| if (qmkToEvdev(name)) |evdev| codes.add(evdev);
    }
    return codes;
}

fn actionLabel(arena: Allocator, action: ?Value, with_symbols: bool) ![]const u8 {
    if (isNull(action)) return "";
    if (!isNull(field(action, "macro"))) return "Macro";
    const code = string(field(action, "code")) orelse "";
    if (integer(field(action, "layer"))) |layer| {
        for ([_][]const u8{ "MO", "TO", "TG", "OSL", "DF" }) |layer_code| {
            if (!std.mem.eql(u8, code, layer_code)) continue;
            if (!with_symbols) return std.fmt.allocPrint(arena, "{s} L{d}", .{ code, layer });
            // The layer icon with its number; holding (MO) is the usual way
            // in, so only the other ways are named.
            const icon = symbols.Symbol.layer.character();
            if (std.mem.eql(u8, code, "MO")) return std.fmt.allocPrint(arena, "{s}{d}", .{ icon, layer });
            return std.fmt.allocPrint(arena, "{s} {s}{d}", .{ code, icon, layer });
        }
    }
    const symbol = if (with_symbols) symbols.fromCode(code) else null;
    const label = if (symbol) |shown| shown.character() else try qmkLabel(arena, code);
    const modifiers = field(action, "modifiers");
    if (label.len == 0 or isNull(modifiers)) return label;
    var text: std.ArrayList(u8) = .empty;
    const enabled = struct {
        fn check(mods: ?Value, left: []const u8, right: []const u8) bool {
            return (boolean(field(mods, left)) orelse false) or (boolean(field(mods, right)) orelse false);
        }
    }.check;
    if (enabled(modifiers, "leftCtrl", "rightCtrl")) try text.appendSlice(arena, "Ctrl+");
    if (enabled(modifiers, "leftAlt", "rightAlt")) try text.appendSlice(arena, "Alt+");
    if (enabled(modifiers, "leftShift", "rightShift")) try text.appendSlice(arena, "Shift+");
    if (enabled(modifiers, "leftGui", "rightGui")) {
        try text.appendSlice(arena, if (with_symbols) symbols.Symbol.meta.character() else "Meta");
        try text.append(arena, '+');
    }
    try text.appendSlice(arena, label);
    return text.items;
}

const qmk_labels = [_]struct { []const u8, []const u8 }{
    .{ "KC_DELETE", "Del" },         .{ "KC_ESCAPE", "Esc" },          .{ "KC_BSPC", "Backspace" },
    .{ "KC_ENTER", "Enter" },        .{ "KC_SPACE", "Space" },         .{ "KC_TAB", "Tab" },
    .{ "KC_LEFT_SHIFT", "L Shift" }, .{ "KC_RIGHT_SHIFT", "R Shift" }, .{ "KC_LEFT_CTRL", "L Ctrl" },
    .{ "KC_RIGHT_CTRL", "R Ctrl" },  .{ "KC_LEFT_ALT", "L Alt" },      .{ "KC_RIGHT_ALT", "R Alt" },
    .{ "KC_LEFT_GUI", "L Meta" },    .{ "KC_RIGHT_GUI", "R Meta" },    .{ "KC_SCLN", ";" },
    .{ "KC_QUOTE", "'" },            .{ "KC_DQUO", "\"" },             .{ "KC_COMMA", "," },
    .{ "KC_DOT", "." },              .{ "KC_QUES", "?" },              .{ "KC_SLASH", "/" },
    .{ "KC_BSLS", "\\" },            .{ "KC_PIPE", "|" },              .{ "KC_GRAVE", "`" },
    .{ "KC_TILD", "~" },             .{ "KC_MINUS", "-" },             .{ "KC_UNDS", "_" },
    .{ "KC_EQUAL", "=" },            .{ "KC_PLUS", "+" },              .{ "KC_LBRC", "[" },
    .{ "KC_RBRC", "]" },             .{ "KC_LCBR", "{" },              .{ "KC_RCBR", "}" },
    .{ "KC_LPRN", "(" },             .{ "KC_RPRN", ")" },              .{ "KC_EXLM", "!" },
    .{ "KC_AT", "@" },               .{ "KC_HASH", "#" },              .{ "KC_DLR", "$" },
    .{ "KC_PERC", "%" },             .{ "KC_CIRC", "^" },              .{ "KC_AMPR", "&" },
    .{ "KC_ASTR", "*" },             .{ "KC_LEFT", "Left" },           .{ "KC_RIGHT", "Right" },
    .{ "KC_UP", "Up" },              .{ "KC_DOWN", "Down" },           .{ "KC_PAGE_UP", "PgUp" },
    .{ "KC_PGDN", "PgDn" },          .{ "KC_INSERT", "Ins" },          .{ "KC_HOME", "Home" },
    .{ "KC_END", "End" },            .{ "KC_KP_PLUS", "+" },           .{ "KC_KP_MINUS", "-" },
    .{ "KC_KP_ASTERISK", "*" },      .{ "KC_KP_SLASH", "/" },          .{ "KC_KP_DOT", "." },
    .{ "KC_TRANSPARENT", "▽" },
    .{ "KC_NO", "" },                .{ "QK_BOOT", "Reset" },
};

fn qmkLabel(arena: Allocator, code: []const u8) ![]const u8 {
    for (qmk_labels) |entry| {
        if (std.mem.eql(u8, entry[0], code)) return entry[1];
    }
    if (std.mem.startsWith(u8, code, "KC_")) {
        const spaced = try arena.dupe(u8, code["KC_".len..]);
        std.mem.replaceScalar(u8, spaced, '_', ' ');
        titlecase(spaced);
        return spaced;
    }
    const spaced = try arena.dupe(u8, code);
    std.mem.replaceScalar(u8, spaced, '_', ' ');
    return spaced;
}

/// The first letter of each space-separated word in upper case, in place.
fn titlecase(text: []u8) void {
    var at_word_start = true;
    for (text) |*character| {
        if (character.* == ' ') {
            at_word_start = true;
        } else {
            if (at_word_start) character.* = std.ascii.toUpper(character.*);
            at_word_start = false;
        }
    }
}

/// A key code's own name ("F13"), for keys no layout key sends.
fn codeName(buffer: []u8, code: u16) []const u8 {
    const name = keynames.name(code) orelse
        return std.fmt.bufPrint(buffer, "unknown key: {d}", .{code}) catch "unknown key";
    if (!std.mem.startsWith(u8, name, "KEY_")) return name;
    const rest = name["KEY_".len..];
    const text = buffer[0..rest.len];
    for (rest, text) |from, *to| to.* = if (from == '_') ' ' else std.ascii.toLower(from);
    titlecase(text);
    return text;
}

/// Digits and symbols and what Shift makes of them on a US layout.
const shifted = [_][2]u8{
    .{ '1', '!' },  .{ '2', '@' }, .{ '3', '#' },  .{ '4', '$' }, .{ '5', '%' }, .{ '6', '^' }, .{ '7', '&' },
    .{ '8', '*' },  .{ '9', '(' }, .{ '0', ')' },  .{ '-', '_' }, .{ '=', '+' }, .{ '[', '{' }, .{ ']', '}' },
    .{ '\\', '|' }, .{ ';', ':' }, .{ '\'', '"' }, .{ ',', '<' }, .{ '.', '>' }, .{ '/', '?' }, .{ '`', '~' },
};

/// `label` with the held modifiers in front, as Oryx writes them ("Ctrl+S"),
/// written into `buffer`. Shift turns a digit or symbol into what it types
/// ("!", not "Shift+1"), and is left out for symbols that already need it
/// ("(") and labels that name it themselves.
fn withModifiers(buffer: []u8, label_in: []const u8, held: *const Held, with_symbols: bool) []const u8 {
    var label = label_in;
    var shifted_char: [1]u8 = undefined;
    var prefixes: [4][]const u8 = undefined;
    var count: usize = 0;
    for ([_]struct { []const u8, u16, u16 }{
        .{ "Ctrl", c.KEY_LEFTCTRL, c.KEY_RIGHTCTRL },
        .{ "Alt", c.KEY_LEFTALT, c.KEY_RIGHTALT },
        .{ "Shift", c.KEY_LEFTSHIFT, c.KEY_RIGHTSHIFT },
        .{ if (with_symbols) symbols.Symbol.meta.character() else "Meta", c.KEY_LEFTMETA, c.KEY_RIGHTMETA },
    }) |modifier| {
        const name, const left, const right = modifier;
        if (!held.isDown(left) and !held.isDown(right)) continue;
        var with_plus: [16]u8 = undefined;
        if (std.mem.indexOf(u8, label, std.fmt.bufPrint(&with_plus, "{s}+", .{name}) catch unreachable) != null) continue;
        // Only a label of exactly one character can be a digit or symbol.
        if (std.mem.eql(u8, name, "Shift") and label.len == 1) {
            if (shiftOf(label[0])) |result| {
                shifted_char[0] = result;
                label = &shifted_char;
                continue;
            }
            if (isShiftedSymbol(label[0])) continue;
        }
        prefixes[count] = name;
        count += 1;
    }
    var writer = std.Io.Writer.fixed(buffer);
    for (prefixes[0..count]) |prefix| writer.print("{s}+", .{prefix}) catch break;
    writer.writeAll(label) catch {};
    return writer.buffered();
}

fn shiftOf(character: u8) ?u8 {
    for (shifted) |pair| {
        if (pair[0] == character) return pair[1];
    }
    return null;
}

fn isShiftedSymbol(character: u8) bool {
    for (shifted) |pair| {
        if (pair[1] == character) return true;
    }
    return false;
}

fn qmkToEvdev(code: []const u8) ?u16 {
    const known = [_]struct { []const u8, u16 }{
        .{ "KC_DELETE", c.KEY_DELETE },          .{ "KC_ESCAPE", c.KEY_ESC },             .{ "KC_BSPC", c.KEY_BACKSPACE },
        .{ "KC_ENTER", c.KEY_ENTER },            .{ "KC_SPACE", c.KEY_SPACE },            .{ "KC_TAB", c.KEY_TAB },
        .{ "KC_LEFT_SHIFT", c.KEY_LEFTSHIFT },   .{ "KC_RIGHT_SHIFT", c.KEY_RIGHTSHIFT }, .{ "KC_LEFT_CTRL", c.KEY_LEFTCTRL },
        .{ "KC_RIGHT_CTRL", c.KEY_RIGHTCTRL },   .{ "KC_LEFT_ALT", c.KEY_LEFTALT },       .{ "KC_RIGHT_ALT", c.KEY_RIGHTALT },
        .{ "KC_LEFT_GUI", c.KEY_LEFTMETA },      .{ "KC_RIGHT_GUI", c.KEY_RIGHTMETA },    .{ "KC_SCLN", c.KEY_SEMICOLON },
        .{ "KC_QUOTE", c.KEY_APOSTROPHE },       .{ "KC_DQUO", c.KEY_APOSTROPHE },        .{ "KC_COMMA", c.KEY_COMMA },
        .{ "KC_DOT", c.KEY_DOT },                .{ "KC_QUES", c.KEY_SLASH },             .{ "KC_SLASH", c.KEY_SLASH },
        .{ "KC_BSLS", c.KEY_BACKSLASH },         .{ "KC_PIPE", c.KEY_BACKSLASH },         .{ "KC_GRAVE", c.KEY_GRAVE },
        .{ "KC_TILD", c.KEY_GRAVE },             .{ "KC_MINUS", c.KEY_MINUS },            .{ "KC_UNDS", c.KEY_MINUS },
        .{ "KC_EQUAL", c.KEY_EQUAL },            .{ "KC_PLUS", c.KEY_EQUAL },             .{ "KC_LBRC", c.KEY_LEFTBRACE },
        .{ "KC_LCBR", c.KEY_LEFTBRACE },         .{ "KC_RBRC", c.KEY_RIGHTBRACE },        .{ "KC_RCBR", c.KEY_RIGHTBRACE },
        .{ "KC_LPRN", c.KEY_9 },                 .{ "KC_RPRN", c.KEY_0 },                 .{ "KC_EXLM", c.KEY_1 },
        .{ "KC_AT", c.KEY_2 },                   .{ "KC_HASH", c.KEY_3 },                 .{ "KC_DLR", c.KEY_4 },
        .{ "KC_PERC", c.KEY_5 },                 .{ "KC_CIRC", c.KEY_6 },                 .{ "KC_AMPR", c.KEY_7 },
        .{ "KC_ASTR", c.KEY_8 },                 .{ "KC_LEFT", c.KEY_LEFT },              .{ "KC_RIGHT", c.KEY_RIGHT },
        .{ "KC_UP", c.KEY_UP },                  .{ "KC_DOWN", c.KEY_DOWN },              .{ "KC_PAGE_UP", c.KEY_PAGEUP },
        .{ "KC_PGDN", c.KEY_PAGEDOWN },          .{ "KC_INSERT", c.KEY_INSERT },          .{ "KC_HOME", c.KEY_HOME },
        .{ "KC_END", c.KEY_END },                .{ "KC_KP_PLUS", c.KEY_KPPLUS },         .{ "KC_KP_MINUS", c.KEY_KPMINUS },
        .{ "KC_KP_ASTERISK", c.KEY_KPASTERISK }, .{ "KC_KP_SLASH", c.KEY_KPSLASH },       .{ "KC_KP_DOT", c.KEY_KPDOT },
    };
    for (known) |entry| {
        if (std.mem.eql(u8, entry[0], code)) return entry[1];
    }
    // Letters: Linux numbers them by keyboard row, not alphabetically.
    const letters = [26]u16{
        c.KEY_A, c.KEY_B, c.KEY_C, c.KEY_D, c.KEY_E, c.KEY_F, c.KEY_G, c.KEY_H, c.KEY_I,
        c.KEY_J, c.KEY_K, c.KEY_L, c.KEY_M, c.KEY_N, c.KEY_O, c.KEY_P, c.KEY_Q, c.KEY_R,
        c.KEY_S, c.KEY_T, c.KEY_U, c.KEY_V, c.KEY_W, c.KEY_X, c.KEY_Y, c.KEY_Z,
    };
    if (code.len == 4 and std.mem.startsWith(u8, code, "KC_")) {
        const last = code[3];
        if (last >= 'A' and last <= 'Z') return letters[last - 'A'];
        if (last >= '1' and last <= '9') return @intCast(c.KEY_1 + (last - '1'));
        if (last == '0') return c.KEY_0;
        return null;
    }
    if (std.mem.startsWith(u8, code, "KC_F")) {
        const number = std.fmt.parseInt(u16, code[4..], 10) catch return null;
        if (number >= 1 and number <= 10) return @intCast(c.KEY_F1 + number - 1);
        if (number == 11) return c.KEY_F11;
        if (number == 12) return c.KEY_F12;
        return null;
    }
    return null;
}

// Tests.

fn parseJson(arena: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{});
}

test "transparent keys show the inherited label" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const base = try parseJson(arena, "{\"tap\": {\"code\": \"KC_A\"}}");
    const transparent = try parseJson(arena, "{\"tap\": {\"code\": \"KC_TRANSPARENT\"}}");
    const custom = try parseJson(arena, "{\"customLabel\": \"ReSize L\", \"tap\": {\"code\": \"KC_TRANSPARENT\"}}");
    try std.testing.expectEqualStrings("A", (try prepareKey(arena, transparent, base, 1, false)).label);
    try std.testing.expectEqualStrings("ReSize L", (try prepareKey(arena, custom, base, 1, false)).label);
}

test "with symbols, keys like Backspace show their symbol; custom labels stay" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const base = try parseJson(arena, "{}");
    const backspace = try parseJson(arena, "{\"tap\": {\"code\": \"KC_BSPC\"}, \"hold\": {\"code\": \"KC_LEFT_SHIFT\"}}");
    const meta_l = try parseJson(arena, "{\"tap\": {\"code\": \"KC_L\", \"modifiers\": {\"leftGui\": true}}}");
    const custom = try parseJson(arena, "{\"customLabel\": \"Space\", \"tap\": {\"code\": \"KC_SPACE\"}}");
    const with = try prepareKey(arena, backspace, base, 0, true);
    try std.testing.expectEqualStrings("⌫", with.label);
    try std.testing.expectEqualStrings("⇧", with.sub_label);
    try std.testing.expectEqualStrings("Backspace", (try prepareKey(arena, backspace, base, 0, false)).label);
    try std.testing.expectEqualStrings("🐧+L", (try prepareKey(arena, meta_l, base, 0, true)).label);
    try std.testing.expectEqualStrings("Meta+L", (try prepareKey(arena, meta_l, base, 0, false)).label);
    try std.testing.expectEqualStrings("Space", (try prepareKey(arena, custom, base, 0, true)).label);
    // The key history's prefixes follow too.
    var buffer: [64]u8 = undefined;
    var held: Held = .{};
    held.counts[c.KEY_LEFTMETA] = 1;
    try std.testing.expectEqualStrings("🐧+L", withModifiers(&buffer, "L", &held, true));
    try std.testing.expectEqualStrings("Meta+L", withModifiers(&buffer, "L", &held, false));
}

test "tap and hold split into main and secondary labels" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const base = try parseJson(arena, "{}");
    const key = try parseJson(arena, "{\"tap\": {\"code\": \"KC_LPRN\"}, \"hold\": {\"code\": \"KC_LCBR\"}}");
    const prepared = try prepareKey(arena, key, base, 1, false);
    try std.testing.expectEqualStrings("(", prepared.label);
    try std.testing.expectEqualStrings("{", prepared.sub_label);
    try std.testing.expect(!prepared.inherited);
    const hold_only = try parseJson(arena, "{\"hold\": {\"code\": \"MO\", \"layer\": 3}}");
    const layer_key = try prepareKey(arena, hold_only, base, 0, false);
    try std.testing.expectEqualStrings("MO L3", layer_key.label);
    try std.testing.expectEqualStrings("", layer_key.sub_label);
}

test "with symbols, layer keys show the layer icon and number" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const base = try parseJson(arena, "{}");
    const hold = try parseJson(arena, "{\"hold\": {\"code\": \"MO\", \"layer\": 3}}");
    const toggle = try parseJson(arena, "{\"tap\": {\"code\": \"TG\", \"layer\": 12}}");
    try std.testing.expectEqualStrings("⧉3", (try prepareKey(arena, hold, base, 0, true)).label);
    try std.testing.expectEqualStrings("TG ⧉12", (try prepareKey(arena, toggle, base, 0, true)).label);
    try std.testing.expectEqualStrings("TG L12", (try prepareKey(arena, toggle, base, 0, false)).label);
}

test "empty layer keys inherit base labels and events" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const base = try parseJson(arena, "{\"tap\": {\"code\": \"KC_A\"}}");
    const empty = try parseJson(arena, "{\"tap\": null, \"hold\": null}");
    const prepared = try prepareKey(arena, empty, base, 2, false);
    try std.testing.expectEqualStrings("A", prepared.label);
    try std.testing.expectEqualSlices(u16, &.{c.KEY_A}, prepared.codes.slice());
}

test "explicitly disabled keys do not inherit" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const base = try parseJson(arena, "{\"tap\": {\"code\": \"KC_A\"}}");
    const disabled = try parseJson(arena, "{\"tap\": {\"code\": \"KC_NO\"}}");
    const prepared = try prepareKey(arena, disabled, base, 2, false);
    try std.testing.expectEqualStrings("", prepared.label);
    try std.testing.expectEqual(0, prepared.codes.len);
}

test "macros with transparent carriers use their distinguishing key" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const base = try parseJson(arena, "{\"tap\": {\"code\": \"KC_Q\"}}");
    const macro_key = try parseJson(arena,
        \\{"customLabel": "ReSize L", "tap": {"code": "KC_TRANSPARENT",
        \\  "macro": {"keys": [{"code": "KC_B"}, {"code": "KC_H"}]}}}
    );
    const prepared = try prepareKey(arena, macro_key, base, 2, false);
    try std.testing.expectEqualStrings("ReSize L", prepared.label);
    try std.testing.expectEqualSlices(u16, &.{c.KEY_H}, prepared.codes.slice());
}

test "picks the flashed revision, then its layout, then the newest" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const cached = [_]Value{
        try parseJson(arena, "{\"hashId\": \"old\", \"revision\": {\"hashId\": \"o1\", \"createdAt\": \"2025-01-01\"}}"),
        try parseJson(arena, "{\"hashId\": \"mylay\", \"revision\": {\"hashId\": \"c1\", \"createdAt\": \"2026-01-01\"}}"),
        try parseJson(arena, "{\"hashId\": \"mylay\", \"revision\": {\"hashId\": \"c2\", \"createdAt\": \"2026-02-01\"}}"),
        try parseJson(arena, "{\"hashId\": \"new\", \"revision\": {\"hashId\": \"n1\", \"createdAt\": \"2026-03-01\"}}"),
    };
    const picked = struct {
        fn revision(candidates: []const Value, firmware: ?[]const u8) []const u8 {
            return string(field(field(pickRevision(candidates, firmware).?, "revision"), "hashId")).?;
        }
    }.revision;
    try std.testing.expectEqualStrings("c1", picked(&cached, "mylay/c1"));
    try std.testing.expectEqualStrings("o1", picked(&cached, "old/o1"));
    // A revision Keymapp never cached: the newest of its layout.
    try std.testing.expectEqualStrings("c2", picked(&cached, "mylay/c9"));
    // Unknown or non-Oryx firmware: the newest of all.
    try std.testing.expectEqualStrings("n1", picked(&cached, "QMK"));
    try std.testing.expectEqualStrings("n1", picked(&cached, null));
}

test "typed keys take their layout labels and held modifiers" {
    const key = struct {
        fn make(label: []const u8, codes: []const u16) Key {
            var set: Codes = .{};
            for (codes) |code| set.add(code);
            return .{ .label = label, .sub_label = "", .codes = set, .glow = null, .inherited = false };
        }
    }.make;
    var base_keys = [_]Key{ key("A", &.{c.KEY_A}), key("Esc", &.{c.KEY_ESC}) };
    var layer_keys = [_]Key{ key("9", &.{c.KEY_9}), key("(", &.{c.KEY_9}), key("1", &.{c.KEY_1}) };
    var layers = [_]Layer{
        .{ .position = 0, .title = "", .color = null, .key_color = null, .keys = &base_keys },
        .{ .position = 1, .title = "", .color = null, .key_color = null, .keys = &layer_keys },
    };
    // Built by hand; its arena is never used, so it needs no deinit.
    const layout: Layout = .{
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
        .board = .moonlander,
        .title = "",
        .revision = "",
        .firmware = null,
        .layers = &layers,
    };
    var buffer: [64]u8 = undefined;
    const none: Held = .{};
    var ctrl_shift: Held = .{};
    ctrl_shift.counts[c.KEY_LEFTCTRL] = 1;
    ctrl_shift.counts[c.KEY_RIGHTSHIFT] = 1;
    var shift: Held = .{};
    shift.counts[c.KEY_LEFTSHIFT] = 1;
    try std.testing.expectEqualStrings("A", layout.typedLabel(&buffer, 0, c.KEY_A, null, &none)[0]);
    try std.testing.expectEqualStrings("Ctrl+Shift+A", layout.typedLabel(&buffer, 0, c.KEY_A, null, &ctrl_shift)[0]);
    // Not on this layer: the base layer's label, else the code's name.
    try std.testing.expectEqualStrings("Esc", layout.typedLabel(&buffer, 1, c.KEY_ESC, null, &none)[0]);
    try std.testing.expectEqualStrings("F13", layout.typedLabel(&buffer, 0, c.KEY_F13, null, &none)[0]);
    // Shift makes a digit what it types; a held key's own label wins.
    try std.testing.expectEqualStrings("!", layout.typedLabel(&buffer, 1, c.KEY_1, null, &shift)[0]);
    var second = KeySet.empty;
    second.set(1);
    try std.testing.expectEqualStrings("(", layout.typedLabel(&buffer, 1, c.KEY_9, &second, &shift)[0]);
    var first = KeySet.empty;
    first.set(0);
    try std.testing.expectEqualStrings("9", layout.typedLabel(&buffer, 1, c.KEY_9, &first, &none)[0]);
}

test "modifiers already in a label are not repeated" {
    var buffer: [64]u8 = undefined;
    var ctrl: Held = .{};
    ctrl.counts[c.KEY_LEFTCTRL] = 1;
    try std.testing.expectEqualStrings("Ctrl+B", withModifiers(&buffer, "Ctrl+B", &ctrl, false));
    try std.testing.expectEqualStrings("Space", withModifiers(&buffer, "Space", &.{}, false));
}

test "qmk letters map to non-contiguous linux codes" {
    try std.testing.expectEqual(c.KEY_A, qmkToEvdev("KC_A").?);
    try std.testing.expectEqual(c.KEY_B, qmkToEvdev("KC_B").?);
    try std.testing.expectEqual(c.KEY_Z, qmkToEvdev("KC_Z").?);
    try std.testing.expectEqual(c.KEY_F, qmkToEvdev("KC_F").?);
    try std.testing.expectEqual(c.KEY_F12, qmkToEvdev("KC_F12").?);
    try std.testing.expectEqual(null, qmkToEvdev("KC_FOO"));
}

test "a layer's key colour: its own keys' most common, not black" {
    const orange: Color = .{ .r = 1.0, .g = 0.6, .b = 0.0 };
    const red: Color = .{ .r = 1.0, .g = 0.2, .b = 0.0 };
    const black: Color = .{ .r = 0.0, .g = 0.0, .b = 0.0 };
    const key = struct {
        fn make(glow: ?Color, inherited: bool) Key {
            return .{ .label = "", .sub_label = "", .codes = .{}, .glow = glow, .inherited = inherited };
        }
    }.make;
    const keys = [_]Key{ key(black, false), key(black, false), key(black, false), key(red, true), key(red, true), key(orange, false), key(red, false), key(orange, false), key(null, false) };
    try std.testing.expectEqual(orange, mostCommonColor(&keys).?);
    try std.testing.expectEqual(null, mostCommonColor(&.{ key(black, false), key(red, true) }));
}

test "code names follow the kernel's" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("F13", codeName(&buffer, c.KEY_F13));
    try std.testing.expectEqualStrings("Kpplus", codeName(&buffer, c.KEY_KPPLUS));
    try std.testing.expectEqualStrings("Leftshift", codeName(&buffer, c.KEY_LEFTSHIFT));
    try std.testing.expectEqualStrings("BTN_LEFT", codeName(&buffer, c.BTN_LEFT));
}

test "the placeholder has every key of its board blank" {
    for (Board.all) |board| {
        var layout = try Layout.placeholder(std.testing.allocator, board);
        defer layout.deinit();
        try std.testing.expectEqual(board, layout.board);
        for (0..board.keyCount()) |index| {
            try std.testing.expectEqualStrings("", layout.key(0, index).label);
            try std.testing.expectEqual(0, layout.key(3, index).codes.len);
        }
    }
}

test "newer Keymapp's cache folder: the flashed revision, else the newest" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // Two revisions of layout `lay`, each a Moonlander layer of blank keys.
    var keys: std.ArrayList(u8) = .empty;
    for (0..Board.moonlander.keyCount()) |index| try keys.appendSlice(arena, if (index == 0) "{}" else ",{}");
    for ([_][2][]const u8{ .{ "old", "2026-01-01" }, .{ "new", "2026-02-01" } }) |revision| {
        const json = try std.fmt.allocPrint(arena,
            \\{{"title": "{s}", "hashId": "lay", "geometry": "moonlander", "revision": {{"hashId": "{s}",
            \\"createdAt": "{s}", "layers": [{{"position": 0, "title": "Main", "keys": [{s}]}}]}}}}
        , .{ revision[0], revision[0], revision[1], keys.items });
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "lay-{s}.json", .{revision[0]}), .data = json });
    }
    const cache: Cache = .{ .folder = try tmp.dir.realPathFileAlloc(io, ".", arena), .database = "/nonexistent/keymapp.sqlite3" };
    var problem: Problem = .{};
    for ([_][2]?[]const u8{ .{ "lay/old", "old" }, .{ "lay/gone", "new" }, .{ null, "new" } }) |case| {
        var layout = try Layout.load(std.testing.allocator, io, cache, .moonlander, case[0], false, &problem);
        defer layout.deinit();
        try std.testing.expectEqualStrings(case[1].?, layout.revision);
    }
    const missing: Cache = .{ .folder = "/nonexistent/layouts", .database = "/nonexistent/keymapp.sqlite3" };
    try std.testing.expectError(error.NoCache, Layout.load(std.testing.allocator, io, missing, null, null, false, &problem));
}
