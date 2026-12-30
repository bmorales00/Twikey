//! The running overlay: its state, and one event loop that waits on every
//! source at once (the Wayland connection, the keyboard's input devices and
//! raw-HID interface, file changes) with a timeout for the next deadline.
//! Nothing polls: an idle overlay sleeps until something happens.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const c = @import("c");
const config = @import("config.zig");
const fighter_mod = @import("fighter.zig");
const Fighter = fighter_mod.Fighter;
const history_mod = @import("history.zig");
const input = @import("input.zig");
const instance = @import("instance.zig");
const layout_mod = @import("layout.zig");
const Layout = layout_mod.Layout;
const Options = @import("options.zig").Options;
const physical = @import("physical.zig");
const Problem = @import("problem.zig").Problem;
const render = @import("render.zig");
const filter = @import("filter.zig");
const symbols = @import("symbols.zig");
const theme_mod = @import("theme.zig");
const Theme = theme_mod.Theme;
const time = @import("time.zig");
const Instant = time.Instant;
const Duration = time.Duration;
const wayland = @import("wayland.zig");

const base_layer: i32 = 0;
/// The lever pops up over this long (seconds), holds after the last arrow,
/// then fades.
const lever_pop: f64 = 0.12;
const lever_hold: f64 = 0.6;
const lever_fade: f64 = 0.2;
/// File changes come in bursts (a save, SQLite's journal); act once they
/// settle.
const settle = Duration.ms(750);

/// Set for a process started by `restart()`.
pub const restarted_variable = "TWIKEY_RESTARTED";

/// What to do when Keymapp has no cached layout yet.
pub const open_keymapp = "Twikey takes the key labels from Keymapp's cache. Open Keymapp once with " ++
    "your keyboard connected; the overlay picks the layout up by itself.";

/// The warning for a symbol picture that won't load.
pub const symbols_not_loaded = "Symbol picture not loaded";

/// What to do when the keyboard is connected but its input devices can't be read.
pub const input_group = "Reading the keyboard needs the input group: run " ++
    "`sudo usermod -aG input $USER`, then log out and back in.";

/// Set by SIGTERM (what `--toggle` sends) and SIGINT; the loop then stops.
var stop_requested: std.atomic.Value(bool) = .init(false);

fn requestStop(_: std.posix.SIG) callconv(.c) void {
    stop_requested.store(true, .monotonic);
}

/// A watched folder, and when to act on what changed in it.
const Watch = struct {
    wd: c_int = -1,
    /// Act once things settle, at this moment.
    due: ?Instant = null,
};

/// What a batch of events did, for the work that follows it.
const Batch = struct {
    layer_before: i32,
    any: bool = false,
    changed: bool = false,
    pressed: bool = false,
    reconnected: bool = false,
};

pub const App = struct {
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    environ: *const std.process.Environ.Map,
    options: *const Options,
    /// The command line, for restarting.
    arguments: []const [:0]const u8,

    display: wayland.Display = undefined,
    windows: [2]wayland.Window = undefined,
    views: [2]render.View = undefined,
    caches: [2]?render.BoardCache = .{ null, null },
    /// How many windows are open: two in split mode, one otherwise, none
    /// while there is no monitor to show them on.
    window_count: usize = 0,

    layout: Layout,
    theme: Theme,
    theme_arena: std.heap.ArenaAllocator,
    /// Bumped on layout and theme reloads so each window rebuilds its board.
    generation: u64 = 0,

    // What the keyboard is doing.
    physical_connected: bool = false,
    physical_keys: layout_mod.KeySet = .empty,
    sources: std.ArrayList(input.Source) = .empty,
    held: layout_mod.Held = .{},
    /// Release times for the tap afterglow.
    released: render.Released = .{},
    /// Ripples from recent presses, for neon2 and `ghost = "ripple"`; null slots are free.
    ripples: [16]?render.Ripple = @splat(null),
    /// The latest key press and how many there have been, for the glitch
    /// filter's burst.
    last_press: ?Instant = null,
    presses: u64 = 0,
    active_layer: i32,
    /// Arcade lever: whether it is drawn at all, when it popped up, and when
    /// the last arrow was let go.
    lever_enabled: bool,
    /// When the active layer was entered (null on the base layer), for
    /// `show_layer_name`.
    layer_entered: ?Instant = null,
    lever_shown: ?Instant = null,
    lever_released: ?Instant = null,
    fighter: ?Fighter = null,
    history: ?history_mod.KeyHistory = null,

    // The raw-HID interface, while connected. Opening it takes the kernel
    // ~50 ms (it starts polling the keyboard), so the first connection waits
    // until the first frame is out.
    hidraw_after_first_frame: bool = true,
    hidraw: physical.Link = .{},

    // Auto-hide and the frame animations (show/hide fade, tap afterglow).
    /// 1.0 = fully shown, 0.0 = hidden; `shown` animates toward `target`.
    target: f64 = 1.0,
    shown: f64 = 1.0,
    /// Whether frames are being drawn for an animation, and the last one.
    ticking: bool = false,
    last_tick: Instant = .{ .ns = 0 },
    /// Stay visible on the base layer until this moment.
    until: ?Instant = null,
    /// When to look at the visibility again, the fighter's next frame, and
    /// when to check on the key history's fade.
    visibility_due: ?Instant = null,
    fighter_due: ?Instant = null,
    history_due: ?Instant = null,

    // File watching.
    inotify_fd: c_int = -1,
    config_watch: Watch = .{},
    config_name: []const u8 = "",
    /// Keymapp's caches: older Keymapp's database folder, newer Keymapp's
    /// layouts folder (both reload the layout through `layout_watch`).
    layout_watch: Watch = .{},
    cache_wd: c_int = -1,
    /// While newer Keymapp's folder doesn't exist yet: the nearest folder
    /// above it, and the name of its child to wait for.
    cache_appear_watch: Watch = .{},
    cache_appear_name: []const u8 = "",
    /// The folder of the theme in use (Ghostty's config folder for
    /// `ghostty`), so edits to it show up live.
    theme_watch: Watch = .{},
    /// `~/.config/twikey/symbols`, pictures replacing built-in symbols.
    symbols_watch: Watch = .{},
    symbols_dir: []const u8 = "",
    input_watch: Watch = .{},
    dev_watch: Watch = .{},

    running: bool = true,

    pub fn init(gpa: Allocator, arena: Allocator, io: Io, environ: *const std.process.Environ.Map, options: *const Options, arguments: []const [:0]const u8, layout: Layout, theme: Theme, theme_arena: std.heap.ArenaAllocator) App {
        const now = Instant.now(io);
        return .{
            .gpa = gpa,
            .arena = arena,
            .io = io,
            .environ = environ,
            .options = options,
            .arguments = arguments,
            .layout = layout,
            .theme = theme,
            .theme_arena = theme_arena,
            .active_layer = options.initial_layer,
            .lever_enabled = options.style == .arcade,
            .history = if (options.key_history) .init(gpa, seconds(options.key_history_linger)) else null,
            // Show briefly at launch so toggling it on is visible.
            .until = now.add(seconds(options.auto_hide_delay)),
        };
    }

    pub fn deinit(app: *App) void {
        symbols.clearCustom();
        if (app.fighter) |*loaded| loaded.deinit();
        if (app.history) |*keys| keys.deinit();
        for (app.sources.items) |source| _ = c.close(source.device.fd);
        app.sources.deinit(app.gpa);
        app.hidraw.close();
        if (app.inotify_fd >= 0) _ = c.close(app.inotify_fd);
        app.layout.deinit();
        app.theme_arena.deinit();
    }

    /// Opens the windows and runs until the overlay is stopped. `sources`
    /// are the keyboard's input devices main has opened already.
    pub fn run(app: *App, sources: std.ArrayList(input.Source), problem: *Problem) !void {
        app.sources = sources;
        try app.display.connect(problem);
        defer app.display.disconnect();
        var fighter_problem: Problem = .{};
        app.fighter = loadFighter(app.gpa, app.io, app.environ, app.options, &app.theme, &fighter_problem) catch blk: {
            // A bad setting or character folder only costs the fighter.
            instance.warn("Fighter not loaded", fighter_problem.message());
            break :blk null;
        };

        app.openWindows();
        defer app.closeWindows();

        // Stopping ends the loop, so the windows go first and the slow part
        // (the kernel closing the keyboard's input devices, ~7 ms each)
        // happens after the overlay is already gone.
        const stop: std.posix.Sigaction = .{ .handler = .{ .handler = requestStop }, .mask = std.posix.sigemptyset(), .flags = 0 };
        std.posix.sigaction(.TERM, &stop, null);
        std.posix.sigaction(.INT, &stop, null);
        app.startWatching();
        app.refreshVisibility();
        app.animateFighter();
        try app.loop();
    }

    fn loop(app: *App) !void {
        const display = app.display.display;
        var fds: [3 + 32]c.struct_pollfd = undefined;
        while (app.running and !stop_requested.load(.monotonic)) {
            // libwayland's read protocol: dispatch what is queued, then wait
            // on its socket along with everything else.
            while (c.wl_display_prepare_read(display) != 0) _ = c.wl_display_dispatch_pending(display);
            _ = c.wl_display_flush(display);
            var count: usize = 0;
            fds[count] = .{ .fd = app.display.fd(), .events = c.POLLIN, .revents = 0 };
            count += 1;
            const inotify_at = count;
            fds[count] = .{ .fd = app.inotify_fd, .events = c.POLLIN, .revents = 0 };
            count += 1;
            const hidraw_at = count;
            fds[count] = .{ .fd = app.hidraw.fd orelse -1, .events = c.POLLIN, .revents = 0 };
            count += 1;
            const sources_at = count;
            for (app.sources.items[0..@min(app.sources.items.len, fds.len - count)]) |source| {
                fds[count] = .{ .fd = source.device.fd, .events = c.POLLIN, .revents = 0 };
                count += 1;
            }
            const ready = c.poll(&fds, @intCast(count), app.timeout());
            if (ready < 0 and std.c._errno().* != c.EINTR) {
                c.wl_display_cancel_read(display);
                return error.Poll;
            }
            if (ready > 0 and fds[0].revents & c.POLLIN != 0) {
                _ = c.wl_display_read_events(display);
            } else {
                c.wl_display_cancel_read(display);
            }
            _ = c.wl_display_dispatch_pending(display);
            if (c.wl_display_get_error(display) != 0) {
                std.debug.print("Lost the Wayland connection\n", .{});
                return;
            }
            app.followMonitors();

            var batch: Batch = .{ .layer_before = app.active_layer };
            if (ready > 0 and fds[inotify_at].revents & c.POLLIN != 0) app.readInotify();
            if (ready > 0 and fds[hidraw_at].revents != 0) app.readHidraw(&batch);
            if (ready > 0) {
                // Backwards, so a device that went away can be removed.
                var index = count;
                while (index > sources_at) {
                    index -= 1;
                    if (fds[index].revents != 0) app.readSource(index - sources_at, &batch);
                }
            }
            if (batch.any) app.afterEvents(&batch);
            app.runDue();
        }
    }

    /// Milliseconds until the next deadline, or -1 for none.
    fn timeout(app: *App) c_int {
        var next: ?Instant = null;
        for ([_]?Instant{
            app.visibility_due,    app.fighter_due,      app.history_due,
            app.config_watch.due,  app.layout_watch.due, app.cache_appear_watch.due,
            app.theme_watch.due,   app.input_watch.due,  app.dev_watch.due,
            app.symbols_watch.due,
        }) |due| {
            if (due) |at| {
                if (next == null or at.ns < next.?.ns) next = at;
            }
        }
        const at = next orelse return -1;
        const now = Instant.now(app.io);
        const remaining = at.since(now).ns;
        return @intCast(@min((remaining + time.ns_per_ms - 1) / time.ns_per_ms, std.math.maxInt(c_int)));
    }

    /// Whatever is due now.
    fn runDue(app: *App) void {
        const now = Instant.now(app.io);
        const due = struct {
            fn check(slot: *?Instant, at: Instant) bool {
                const when = slot.* orelse return false;
                if (when.ns > at.ns) return false;
                slot.* = null;
                return true;
            }
        }.check;
        if (due(&app.config_watch.due, now)) app.reloadConfig();
        if (due(&app.cache_appear_watch.due, now)) {
            std.debug.print("Keymapp's folder appeared; restarting to watch it\n", .{});
            app.restart();
        }
        if (due(&app.layout_watch.due, now)) app.reloadLayout();
        if (due(&app.theme_watch.due, now)) app.reloadTheme();
        if (due(&app.symbols_watch.due, now)) app.reloadSymbols();
        if (due(&app.input_watch.due, now)) app.rescanDevices();
        if (due(&app.dev_watch.due, now)) app.connectHidraw();
        if (due(&app.visibility_due, now)) app.refreshVisibility();
        if (due(&app.fighter_due, now)) app.fighterTick();
        if (due(&app.history_due, now)) app.historyFadeCheck();
    }

    /// The work after a batch of events: redraws, reloading the layout after
    /// a flash, the linger timer, visibility and animations.
    fn afterEvents(app: *App, batch: *const Batch) void {
        if (batch.changed) app.redrawAll();
        // Flashing reconnects the keyboard, maybe running another layout.
        if (batch.reconnected and app.runsOtherLayout()) app.reloadLayout();
        const now = Instant.now(app.io);
        // Linger after leaving a layer (and after typing, if enabled).
        if ((batch.layer_before != base_layer and app.active_layer == base_layer) or (batch.pressed and app.options.auto_hide_show_on_keypress)) {
            app.until = now.add(seconds(app.options.auto_hide_delay));
        }
        app.refreshVisibility();
        app.animateFighter();
        if (app.animating(now)) app.startTicking();
        app.scheduleHistoryFade();
    }

    // Events.

    fn readSource(app: *App, index: usize, batch: *Batch) void {
        var events: [256]input.KeyEvent = undefined;
        switch (input.read(&app.sources.items[index].device, &events, app.options.trace_events)) {
            .events => |keys| for (keys) |event| {
                batch.any = true;
                batch.pressed = batch.pressed or event.pressed;
                if (app.applyKey(index, event.code, event.pressed)) batch.changed = true;
            },
            .gone => {
                batch.any = true;
                const source = app.sources.orderedRemove(index);
                std.debug.print("Keyboard input /dev/input/{s} stopped\n", .{source.device.nameSlice()});
                _ = c.close(source.device.fd);
                var codes = source.pressed.iterator(.{});
                while (codes.next()) |code| app.releaseCode(@intCast(code));
                if (app.lever_shown != null) app.updateLever();
                batch.changed = true;
            },
        }
    }

    fn readHidraw(app: *App, batch: *Batch) void {
        while (true) {
            const report, const first = switch (app.hidraw.read()) {
                .empty => return,
                .gone => |was_reporting| {
                    // Unplugged or flashing; /dev tells us when it is back.
                    if (was_reporting) {
                        batch.any = true;
                        batch.changed = true;
                        app.applyConnected(false);
                    }
                    return;
                },
                .report => |got| got,
            };
            batch.any = true;
            // Connected once reports arrive; until then key codes drive the
            // highlights, so a keyboard that never reports still lights up.
            if (first) {
                batch.reconnected = true;
                if (app.options.trace_events) std.debug.print("oryx: PhysicalConnected(true)\n", .{});
                batch.changed = true;
                app.applyConnected(true);
            }
            switch (report) {
                .layer => |layer| {
                    if (app.options.trace_events) std.debug.print("oryx: PhysicalLayer({d})\n", .{layer});
                    if (app.setLayer(layer)) batch.changed = true;
                },
                .key => |key| {
                    if (app.options.trace_events) std.debug.print("oryx: PhysicalKey({d}, {})\n", .{ key.index, key.pressed });
                    batch.pressed = batch.pressed or key.pressed;
                    if (app.applyPhysicalKey(key.index, key.pressed)) batch.changed = true;
                },
            }
        }
    }

    /// Reports started or stopped: either way, no physical key is held.
    fn applyConnected(app: *App, connected: bool) void {
        app.physical_connected = connected;
        app.physical_keys = .empty;
        app.released.keys = @splat(null);
    }

    fn applyPhysicalKey(app: *App, index: usize, pressed: bool) bool {
        if (index >= 128) return false;
        if (pressed) {
            app.released.keys[index] = null;
            const was = app.physical_keys.isSet(index);
            app.physical_keys.set(index);
            if (!was) {
                app.startRipple(index);
                app.notePress();
            }
            return !was;
        }
        const released = app.physical_keys.isSet(index);
        app.physical_keys.unset(index);
        if (released) app.released.keys[index] = Instant.now(app.io);
        return released;
    }

    /// A key code from input device `source`; returns whether to redraw.
    fn applyKey(app: *App, source: usize, code: u16, pressed: bool) bool {
        if (code >= c.KEY_CNT) return false;
        const set = &app.sources.items[source].pressed;
        const state_changed = set.isSet(code) != pressed;
        set.setValue(code, pressed);
        var first_press = false;
        if (state_changed) {
            if (pressed) {
                app.held.counts[code] += 1;
                first_press = app.held.counts[code] == 1;
                app.released.codes[code] = null;
            } else {
                app.releaseCode(code);
                app.released.codes[code] = Instant.now(app.io);
            }
        }
        const fought = state_changed and app.fight(code, pressed);
        if (first_press and !app.physical_connected) app.notePress();
        // Without physical reports, a ripple starts from the first key on
        // the layer that sends the code.
        if (first_press and !app.physical_connected and app.options.tracksPresses()) {
            for (app.layout.layer(app.active_layer).keys, 0..) |*key, index| {
                if (key.codes.contains(code)) {
                    app.startRipple(index);
                    break;
                }
            }
        }
        // Once per key, however many interfaces report it.
        const typed = first_press and !render.isModifier(code) and app.recordTyped(code);
        const lever = state_changed and app.lever_enabled and render.isArrow(code);
        if (lever) app.updateLever();
        // Output codes drive key highlights only without physical reports,
        // but modifiers always feed the header chips and arrows the lever.
        return fought or typed or (state_changed and (!app.physical_connected or render.isModifier(code) or lever));
    }

    /// Notes a press of key `index`, for ripples, liquid's ink and
    /// darknessflame's rising flames and eclipse's bursts: in a free slot, or over the oldest.
    fn startRipple(app: *App, index: usize) void {
        if (!app.options.tracksPresses()) return;
        var slot: usize = 0;
        for (app.ripples, 0..) |ripple, candidate| {
            const taken = ripple orelse {
                slot = candidate;
                break;
            };
            if (taken.at.ns < app.ripples[slot].?.at.ns) slot = candidate;
        }
        app.ripples[slot] = .{ .key = index, .at = Instant.now(app.io) };
    }

    /// A key went down (once per key, from physical reports when there are
    /// any): the glitch filter starts a burst.
    fn notePress(app: *App) void {
        app.last_press = Instant.now(app.io);
        app.presses +%= 1;
    }

    /// The glitch filter's burst at `now`.
    fn burst(app: *const App, now: Instant) filter.Burst {
        if (app.options.filter != .glitch) return .{};
        const at = app.last_press orelse return .{};
        return filter.burstAt(now.since(at).secs(), app.presses);
    }

    fn releaseCode(app: *App, code: u16) void {
        if (app.held.counts[code] > 0) app.held.counts[code] -= 1;
    }

    fn setLayer(app: *App, layer: i32) bool {
        if (app.layout.hasLayer(layer) and app.active_layer != layer) {
            app.active_layer = layer;
            // The base layer is home, not somewhere to arrive.
            app.layer_entered = if (layer == base_layer) null else Instant.now(app.io);
            return true;
        }
        return false;
    }

    /// Adds a typed key to the key history, when it is on. Returns whether
    /// it did.
    fn recordTyped(app: *App, code: u16) bool {
        const keys = if (app.history) |*keys| keys else return false;
        var buffer: [128]u8 = undefined;
        const label, const glow = app.layout.typedLabel(&buffer, app.active_layer, code, if (app.physical_connected) &app.physical_keys else null, &app.held);
        keys.push(label, glow, Instant.now(app.io)) catch return false;
        return true;
    }

    /// Feeds a key to the fighter: arrows and h/j/k/l move them, Backspace
    /// lands a hit on them, and any other key attacks, heavier the faster you
    /// type. Every press counts towards typing speed. Returns whether the
    /// fighter changed.
    fn fight(app: *App, code: u16, pressed: bool) bool {
        // Check for the fighter first, so a disabled one costs nothing per key.
        const fighter = if (app.fighter) |*loaded| loaded else return false;
        const now = Instant.now(app.io);
        if (pressed and !render.isModifier(code)) fighter.input(now);
        if (render.isArrow(code)) return fighter.changeDirection(render.numpad(&app.held), now);
        if (!pressed or render.isModifier(code)) return false;
        if (code == c.KEY_BACKSPACE) return fighter.hit(now);
        return fighter.press(now);
    }

    /// Pops the lever up while any arrow is held; starts its fade once none
    /// are.
    fn updateLever(app: *App) void {
        if (render.anyArrowHeld(&app.held)) {
            if (app.lever_shown == null) app.lever_shown = Instant.now(app.io);
            app.lever_released = null;
        } else if (app.lever_released == null) {
            app.lever_released = Instant.now(app.io);
        }
    }

    /// How far the lever has popped up: 0.0 hidden to 1.0 shown.
    fn leverAmount(app: *const App, now: Instant) f64 {
        const shown = app.lever_shown orelse return 0.0;
        const pop = @min(now.since(shown).secs() / lever_pop, 1.0);
        const fade = if (app.lever_released) |released|
            std.math.clamp((now.since(released).secs() - lever_hold) / lever_fade, 0.0, 1.0)
        else
            0.0;
        return pop * (1.0 - fade);
    }

    /// Whether the lever is popping up or fading out; holding still needs
    /// no frames.
    fn leverAnimating(app: *const App, now: Instant) bool {
        const shown = app.lever_shown orelse return false;
        return app.lever_released != null or now.since(shown).secs() < lever_pop;
    }

    fn anyReleased(app: *const App) bool {
        for (app.released.keys) |at| if (at != null) return true;
        for (app.released.codes) |at| if (at != null) return true;
        return false;
    }

    /// Whether darknessflame's flames are up: they move while a key is held.
    fn burning(app: *const App) bool {
        if (app.options.style != .darknessflame or !app.visible()) return false;
        if (app.physical_connected) return app.physical_keys.count() > 0;
        return !std.mem.allEqual(u16, &app.held.counts, 0);
    }

    /// Whether anything needs frames at `now`: held keys' flames, an afterglow, the lever, the
    /// key history, a ripple, a glitch burst, a layer's name.
    fn animating(app: *const App, now: Instant) bool {
        const history_animating = if (app.history) |*keys| keys.animating(now) else false;
        return app.anyReleased() or app.burning() or app.leverAnimating(now) or history_animating or render.rippling(&app.ripples, now) or app.burst(now).amount > 0.0 or app.areaAge(now) != null;
    }

    /// How long released keys glow in the current style.
    fn afterglow(app: *const App) Duration {
        return seconds(app.options.tap_linger * app.options.style.afterglow());
    }

    /// How long ago the layer was entered, while its name is up.
    fn areaAge(app: *const App, now: Instant) ?Duration {
        if (!app.options.show_layer_name) return null;
        const age = now.since(app.layer_entered orelse return null);
        return if (age.ns < render.area_life.ns) age else null;
    }

    // Windows and monitors.

    /// Opens the window(s) on the monitor the `monitor` setting names, or
    /// where the compositor likes. Split mode: one window per half, each
    /// against its own screen edge.
    fn openWindows(app: *App) void {
        const options = app.options;
        const output = app.wantedOutput();
        if (options.monitor.len > 0 and output == null) {
            std.debug.print("Monitor `{s}` isn't connected; showing the overlay where the compositor puts it\n", .{options.monitor});
        }
        const vertical, const horizontal = splitPosition(options.position);
        const top = std.mem.eql(u8, vertical, "top");
        const bottom = std.mem.eql(u8, vertical, "bottom");
        if (options.split) {
            app.views = .{ .left, .right };
            app.window_count = 2;
            const width = @divTrunc(options.width, 2);
            app.windows[0].create(&app.display, output, width, options.height, .{ .top = top, .bottom = bottom, .left = true, .margin = options.margin }, app, drawWindow, frameDone);
            app.windows[1].create(&app.display, output, width, options.height, .{ .top = top, .bottom = bottom, .right = true, .margin = options.margin }, app, drawWindow, frameDone);
        } else {
            app.views[0] = .full;
            app.window_count = 1;
            app.windows[0].create(&app.display, output, options.width, options.height, .{
                .top = top,
                .bottom = bottom,
                .left = std.mem.eql(u8, horizontal, "left"),
                .right = std.mem.eql(u8, horizontal, "right"),
                .margin = options.margin,
            }, app, drawWindow, frameDone);
        }
        // An animation running in the old windows carries on in these: its
        // frames come from the first window's frame callbacks.
        if (app.ticking) {
            app.ticking = false;
            app.startTicking();
        }
    }

    fn closeWindows(app: *App) void {
        for (app.windows[0..app.window_count]) |*window| window.destroy();
        app.window_count = 0;
        for (&app.caches) |*cache| if (cache.*) |*built| {
            built.deinit();
            cache.* = null;
        };
    }

    /// The monitor the `monitor` setting names, if it is connected.
    fn wantedOutput(app: *const App) ?*c.wl_output {
        if (app.options.monitor.len == 0) return null;
        const output = app.display.findOutput(app.options.monitor) orelse return null;
        return output.output;
    }

    /// Moves the overlay when monitors come and go: off a monitor that went
    /// away (the compositor closes its windows), onto the chosen one once
    /// it is plugged in, and back once there is a monitor at all.
    fn followMonitors(app: *App) void {
        const closed = for (app.windows[0..app.window_count]) |*window| {
            if (window.closed) break true;
        } else false;
        const changed = app.display.outputs_changed;
        app.display.outputs_changed = false;
        if (!closed and !changed) return;
        const wanted = app.wantedOutput();
        const misplaced = app.window_count > 0 and wanted != null and app.windows[0].output != wanted;
        if (!closed and !misplaced and app.window_count > 0) return;
        app.closeWindows();
        // With no monitor at all, wait for one to appear.
        if (!app.display.hasOutputs()) return;
        std.debug.print("Monitors changed; reopening the overlay\n", .{});
        app.openWindows();
    }

    // Visibility and animation.

    fn redrawAll(app: *App) void {
        for (app.windows[0..app.window_count]) |*window| window.redraw();
    }

    /// Shows the overlay off the base layer or before the linger deadline;
    /// otherwise fades it out. The surface stays mapped, so showing it again
    /// is instant.
    fn refreshVisibility(app: *App) void {
        const options = app.options;
        const now = Instant.now(app.io);
        const remaining: ?Duration = if (app.until) |until| (if (until.ns > now.ns) until.since(now) else null) else null;
        const show = !options.auto_hide or app.active_layer != base_layer or remaining != null;
        const target: f64 = if (show) 1.0 else 0.0;
        if (app.target != target) {
            app.target = target;
            if (options.auto_hide_fade == 0.0) {
                app.shown = target;
                app.redrawAll();
            } else {
                app.startTicking();
            }
        }
        // One timer at a time; it re-checks and re-arms if the deadline moved.
        if (remaining != null and options.auto_hide and app.active_layer == base_layer and app.visibility_due == null) {
            app.visibility_due = app.until;
        }
    }

    /// Draws every frame while something animates, then stops, so an idle
    /// overlay never wakes up.
    fn startTicking(app: *App) void {
        if (app.ticking) return;
        app.ticking = true;
        app.last_tick = Instant.now(app.io);
        app.redrawAll();
    }

    /// One animation frame (the first window's frame callback drives it).
    fn tick(app: *App) void {
        const now = Instant.now(app.io);
        const elapsed = now.since(app.last_tick).secs();
        app.last_tick = now;
        if (app.shown != app.target) {
            const step = elapsed / @max(seconds(app.options.auto_hide_fade).secs(), std.math.floatEps(f64));
            app.shown = if (app.target > app.shown) @min(app.shown + step, app.target) else @max(app.shown - step, app.target);
        }
        const linger = app.afterglow();
        expire(&app.released.keys, now, linger);
        expire(&app.released.codes, now, linger);
        if (app.lever_released != null and app.leverAmount(now) == 0.0) {
            app.lever_shown = null;
            app.lever_released = null;
        }
        if (app.history) |*keys| keys.prune(now);
        for (&app.ripples) |*slot| {
            if (slot.*) |ripple| if (now.since(ripple.at).ns >= render.ripple_life.ns) {
                slot.* = null;
            };
        }
        const still_animating = app.animating(now);
        app.redrawAll();
        if (!still_animating and app.shown == app.target) app.ticking = false;
    }

    fn visible(app: *const App) bool {
        return app.shown > 0.0 or app.target > 0.0;
    }

    /// Steps the fighter's animation while the overlay is shown. It stops
    /// once it hides or the fighter rests (idle, no keys for a few seconds),
    /// and the next event starts it again.
    fn animateFighter(app: *App) void {
        if (app.fighter == null or !app.visible() or app.fighter_due != null) return;
        app.fighter_due = Instant.now(app.io).add(fighter_mod.frame_time);
    }

    fn fighterTick(app: *App) void {
        const now = Instant.now(app.io);
        const fighter = if (app.fighter) |*loaded| loaded else return;
        fighter.update(now);
        if (!app.visible() or fighter.resting(now)) return;
        app.redrawAll();
        app.fighter_due = now.add(fighter_mod.frame_time);
    }

    /// Starts frames for the key history's fade once the row has lingered.
    /// One timer at a time; it waits again if more keys pushed the fade back.
    fn scheduleHistoryFade(app: *App) void {
        const keys = if (app.history) |*keys| keys else return;
        const now = Instant.now(app.io);
        const remaining = keys.untilFade(now) orelse return;
        if (app.history_due != null) return;
        app.history_due = now.add(remaining);
    }

    fn historyFadeCheck(app: *App) void {
        const keys = if (app.history) |*keys| keys else return;
        if (keys.untilFade(Instant.now(app.io)) != null) {
            app.scheduleHistoryFade();
        } else {
            app.startTicking();
        }
    }

    // Drawing.

    fn windowIndex(app: *const App, window: *const wayland.Window) usize {
        return if (window == &app.windows[0]) 0 else 1;
    }

    fn drawWindow(context: *anyopaque, window: *wayland.Window, cr: *c.cairo_t, size: [2]i32) void {
        const app: *App = @ptrCast(@alignCast(context));
        const index = app.windowIndex(window);
        if (app.hidraw_after_first_frame) {
            // Connect on the loop's next pass, once this frame is sent.
            app.hidraw_after_first_frame = false;
            app.dev_watch.due = Instant.now(app.io);
        }
        // Hidden: paint nothing (the buffer is already transparent).
        const opacity = app.options.opacity * app.shown;
        if (opacity <= 0.0) return;
        if (opacity < 1.0) c.cairo_push_group(cr);
        var status_buffer: [128]u8 = undefined;
        var input_buffer: [32]u8 = undefined;
        const input_status = if (app.physical_connected)
            "PHYSICAL"
        else if (app.sources.items.len == 0)
            "NO INPUT"
        else
            std.fmt.bufPrint(&input_buffer, "LIVE · {d} HID", .{app.sources.items.len}) catch "LIVE";
        const status = std.fmt.bufPrint(&status_buffer, "{s} · {s} {d}", .{ input_status, app.layout.layerTitle(app.active_layer), app.active_layer }) catch "";
        const now = Instant.now(app.io);
        const frame: render.Frame = .{
            .view = app.views[index],
            .style = app.options.style,
            .layout = &app.layout,
            .layer = app.active_layer,
            .highlights = .{
                .output_codes = &app.held,
                .ripples = &app.ripples,
                .physical_keys = if (app.physical_connected) &app.physical_keys else null,
                .released = &app.released,
                .linger = app.afterglow(),
                .now = now,
            },
            .status = status,
            .theme = &app.theme,
            .show_header = app.options.show_header,
            .filter = app.options.filter,
            .ghost = app.options.ghost,
            // Wrapped, to keep it precise.
            .flicker = @as(f64, @floatFromInt(@mod(now.ns, 1000 * std.time.ns_per_s))) / std.time.ns_per_s,
            .burst = app.burst(now),
            .area = app.areaAge(now),
            .lever = app.leverAmount(now),
            .cache = &app.caches[index],
            .generation = app.generation,
            .fighter = if (app.fighter) |*loaded| loaded else null,
            .history = if (app.history) |*keys| .{ keys, app.options.key_history_position } else null,
        };
        render.render(cr, size, &frame);
        if (opacity < 1.0) {
            c.cairo_pop_group_to_source(cr);
            c.cairo_paint_with_alpha(cr, opacity);
        }
    }

    fn frameDone(context: *anyopaque, window: *wayland.Window) void {
        const app: *App = @ptrCast(@alignCast(context));
        // One clock drives every window; the first one hosts it.
        if (app.ticking and window == &app.windows[0]) app.tick();
    }

    // Devices.

    fn rescanDevices(app: *App) void {
        const before = app.sources.items.len;
        input.scan(app.io, app.gpa, &app.sources);
        if (app.sources.items.len != before) app.redrawAll();
    }

    fn connectHidraw(app: *App) void {
        if (app.hidraw.fd != null) return;
        // Opening it blocks for ~50 ms; send any frame drawn meanwhile first.
        _ = c.wl_display_flush(app.display.display);
        app.hidraw.open(app.io, app.gpa);
    }

    // File watching.

    fn startWatching(app: *App) void {
        app.inotify_fd = c.inotify_init1(c.IN_NONBLOCK | c.IN_CLOEXEC);
        if (app.inotify_fd < 0) return;
        const arena = app.arena;
        // Older Keymapp's database folder, so SQLite journal renames are
        // seen too.
        if (std.fs.path.dirname(app.options.keymapp_db)) |directory| app.layout_watch.wd = app.addWatch(directory);
        // Newer Keymapp's layouts folder. One that doesn't exist yet (Keymapp
        // never ran) reports its own creation but nothing inside it, so
        // watch the nearest folder above it and restart once the next one
        // down appears: the new process watches from there.
        if (config.isDir(app.io, app.options.layout_cache)) {
            app.cache_wd = app.addWatch(app.options.layout_cache);
        } else if (nearestFolder(app.io, app.options.layout_cache)) |found| {
            app.cache_appear_watch.wd = app.addWatch(found[0]);
            app.cache_appear_name = found[1];
        }
        if (theme_mod.watchDir(app.io, arena, app.environ, app.options.theme)) |directory| app.theme_watch.wd = app.addWatch(directory);
        // Symbol pictures; the folder's appearing shows up in the config folder.
        if (symbolsDir(arena, app.environ)) |directory| {
            app.symbols_dir = directory;
            app.symbols_watch.wd = app.addWatch(directory);
        }
        // config.toml: restart with the new settings once they parse.
        const config_path = app.options.config_path orelse (config.defaultPath(app.io, arena, app.environ) catch null);
        if (config_path) |path| {
            app.config_name = std.fs.path.basename(path);
            if (std.fs.path.dirname(path)) |directory| app.config_watch.wd = app.addWatch(directory);
        }
        // New input devices show up as /dev/input/eventN, raw-HID ones as
        // /dev/hidrawN; udev sets their permissions just after, which counts
        // as a change too, so acting on them is never too early.
        app.input_watch.wd = app.addWatch("/dev/input");
        app.dev_watch.wd = app.addWatch("/dev");
    }

    fn addWatch(app: *App, path: []const u8) c_int {
        var buffer: [512]u8 = undefined;
        const path_z = std.fmt.bufPrintSentinel(&buffer, "{s}", .{path}, 0) catch return -1;
        const mask = c.IN_CREATE | c.IN_DELETE | c.IN_MODIFY | c.IN_CLOSE_WRITE | c.IN_MOVED_FROM | c.IN_MOVED_TO | c.IN_ATTRIB;
        return c.inotify_add_watch(app.inotify_fd, path_z, mask);
    }

    fn readInotify(app: *App) void {
        var buffer: [8192]u8 align(@alignOf(c.struct_inotify_event)) = undefined;
        while (true) {
            const length = c.read(app.inotify_fd, &buffer, buffer.len);
            if (length <= 0) return;
            const settled = Instant.now(app.io).add(settle);
            var offset: usize = 0;
            while (offset < @as(usize, @intCast(length))) {
                const event: *const c.struct_inotify_event = @ptrCast(@alignCast(&buffer[offset]));
                const name_bytes = buffer[offset + @sizeOf(c.struct_inotify_event) ..][0..event.len];
                const name = std.mem.sliceTo(name_bytes, 0);
                offset += @sizeOf(c.struct_inotify_event) + event.len;
                const later = struct {
                    fn set(watch: *Watch, at: Instant) void {
                        if (watch.due == null) watch.due = at;
                    }
                }.set;
                if (event.wd == app.config_watch.wd and std.mem.eql(u8, name, app.config_name)) later(&app.config_watch, settled);
                if (event.wd == app.layout_watch.wd and std.mem.startsWith(u8, name, std.fs.path.basename(app.options.keymapp_db))) later(&app.layout_watch, settled);
                if (event.wd == app.cache_wd and std.mem.endsWith(u8, name, ".json")) later(&app.layout_watch, settled);
                if (event.wd == app.cache_appear_watch.wd and std.mem.eql(u8, name, app.cache_appear_name)) later(&app.cache_appear_watch, settled);
                if (event.wd == app.theme_watch.wd) later(&app.theme_watch, settled);
                if (event.wd == app.symbols_watch.wd) later(&app.symbols_watch, settled);
                if (event.wd == app.config_watch.wd and std.mem.eql(u8, name, "symbols")) later(&app.symbols_watch, settled);
                if (event.wd == app.input_watch.wd and std.mem.startsWith(u8, name, "event")) later(&app.input_watch, settled);
                if (event.wd == app.dev_watch.wd and std.mem.startsWith(u8, name, "hidraw") and app.hidraw.fd == null) later(&app.dev_watch, settled);
            }
        }
    }

    // Reloads.

    /// Whether the connected keyboard is another board, or runs other
    /// firmware, than the layout was loaded for: after a flash, or a swap of
    /// keyboards.
    fn runsOtherLayout(app: *App) bool {
        var scratch = std.heap.ArenaAllocator.init(app.gpa);
        defer scratch.deinit();
        const keyboard = physical.keyboard(app.io, scratch.allocator()) orelse return true;
        if (keyboard.board != app.layout.board) return true;
        const now_firmware = keyboard.firmware orelse "";
        const loaded = app.layout.firmware orelse "";
        return (keyboard.firmware == null) != (app.layout.firmware == null) or !std.mem.eql(u8, now_firmware, loaded);
    }

    /// Reloads the layout Keymapp cached for the keyboard's current firmware.
    fn reloadLayout(app: *App) void {
        var scratch = std.heap.ArenaAllocator.init(app.gpa);
        defer scratch.deinit();
        var problem: Problem = .{};
        const keyboard = physical.keyboard(app.io, scratch.allocator());
        var new = loadLayout(app.gpa, app.io, app.options, keyboard, &problem) catch {
            std.debug.print("Keeping current layout; reload failed: {s}\n", .{problem.message()});
            return;
        };
        var summary: [256]u8 = undefined;
        std.debug.print("Reloaded layout: {s}\n", .{layoutSummary(&summary, &new)});
        std.mem.swap(Layout, &app.layout, &new);
        new.deinit();
        app.generation += 1;
        app.redrawAll();
    }

    /// Reloads the symbol pictures after a change in their folder (or its
    /// appearing), and watches the folder if it's new.
    fn reloadSymbols(app: *App) void {
        if (app.symbols_dir.len == 0) return;
        if (app.symbols_watch.wd < 0) app.symbols_watch.wd = app.addWatch(app.symbols_dir);
        var scratch = std.heap.ArenaAllocator.init(app.gpa);
        defer scratch.deinit();
        var problem: Problem = .{};
        symbols.loadCustom(scratch.allocator(), symbolDirs(app.io, scratch.allocator(), app.environ), &problem);
        if (problem.found()) |message| instance.warn(symbols_not_loaded, message);
        std.debug.print("Reloaded symbol pictures\n", .{});
        app.generation += 1;
        app.redrawAll();
    }

    fn reloadTheme(app: *App) void {
        var arena = std.heap.ArenaAllocator.init(app.gpa);
        var theme_problem: Problem = .{};
        const new = loadTheme(app.io, arena.allocator(), app.environ, app.options, &theme_problem) catch {
            arena.deinit();
            instance.warn("Theme error, keeping current colours", theme_problem.message());
            return;
        };
        // Any file in the theme's folder lands here; most leave it as is.
        if (app.theme.eql(&new)) {
            arena.deinit();
            return;
        }
        std.debug.print("Reloaded theme: {s} ({s})\n", .{ new.name, new.origin });
        // Theme palettes dye the fighter, so dye them afresh.
        if (app.options.fighter) {
            var problem: Problem = .{};
            if (loadFighter(app.gpa, app.io, app.environ, app.options, &new, &problem)) |fighter| {
                if (app.fighter) |*old| old.deinit();
                app.fighter = fighter;
            } else |_| {
                std.debug.print("Keeping current fighter; reload failed: {s}\n", .{problem.message()});
            }
        }
        app.theme = new;
        app.theme_arena.deinit();
        app.theme_arena = arena;
        app.generation += 1;
        app.redrawAll();
    }

    /// Applies an edited config by replacing this process with a fresh start
    /// of the same binary and arguments. The settings are checked first: a
    /// bad edit keeps the overlay running as it is and says what is wrong.
    fn reloadConfig(app: *App) void {
        var scratch = std.heap.ArenaAllocator.init(app.gpa);
        defer scratch.deinit();
        var problem: Problem = .{};
        const arguments = argumentSlices(scratch.allocator(), app.arguments) catch return;
        _ = Options.parse(scratch.allocator(), app.io, app.environ, arguments, &problem) catch {
            instance.warn("Config error, keeping current settings", problem.message());
            return;
        };
        std.debug.print("Config changed; restarting with the new settings\n", .{});
        app.restart();
    }

    /// Replaces this process with a fresh start of the same binary and
    /// arguments. Same PID; the exec frees the instance lock and the new
    /// start claims it again. Only returns on failure.
    fn restart(app: *App) void {
        restartProcess(app.gpa, app.io, app.environ, app.arguments) catch |err| {
            instance.warn("Restart failed", @errorName(err));
        };
    }
};

/// The nearest folder above `path` that exists, and the name of its child on
/// the way down to `path`.
fn nearestFolder(io: Io, path: []const u8) ?[2][]const u8 {
    var child = path;
    while (std.fs.path.dirname(child)) |parent| {
        if (config.isDir(io, parent)) return .{ parent, std.fs.path.basename(child) };
        child = parent;
    }
    return null;
}

/// Clears the release times in `times` that are `linger` or more before
/// `now`.
fn expire(times: []?Instant, now: Instant, linger: Duration) void {
    for (times) |*at| {
        if (at.*) |when| if (now.since(when).ns >= linger.ns) {
            at.* = null;
        };
    }
}

/// The command line as plain slices, the form `Options.parse` takes.
pub fn argumentSlices(arena: Allocator, arguments: []const [:0]const u8) ![]const []const u8 {
    const slices = try arena.alloc([]const u8, arguments.len);
    for (arguments, slices) |argument, *slice| slice.* = argument;
    return slices;
}

/// Execs this binary again with the same arguments and `TWIKEY_RESTARTED`.
fn restartProcess(gpa: Allocator, io: Io, environ: *const std.process.Environ.Map, arguments: []const [:0]const u8) !void {
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const program = try arena.dupeSentinel(u8, try config.executablePath(io, arena), 0);
    const argv = try arena.alloc(?[*:0]const u8, arguments.len + 2);
    argv[0] = program;
    for (arguments, 0..) |argument, index| argv[index + 1] = argument.ptr;
    argv[arguments.len + 1] = null;
    var envp: std.ArrayList(?[*:0]const u8) = .empty;
    var variables = environ.iterator();
    while (variables.next()) |entry| {
        if (std.mem.eql(u8, entry.key_ptr.*, restarted_variable)) continue;
        try envp.append(arena, try std.fmt.allocPrintSentinel(arena, "{s}={s}", .{ entry.key_ptr.*, entry.value_ptr.* }, 0));
    }
    try envp.append(arena, restarted_variable ++ "=1");
    try envp.append(arena, null);
    _ = c.execve(program, @ptrCast(argv.ptr), @ptrCast(envp.items.ptr));
    return error.ExecFailed;
}

/// `position` as (vertical, horizontal): "bottom-left" → ("bottom", "left"),
/// "center" → ("center", "center").
fn splitPosition(position: []const u8) [2][]const u8 {
    const dash = std.mem.indexOfScalar(u8, position, '-') orelse return .{ position, "center" };
    return .{ position[0..dash], position[dash + 1 ..] };
}

pub fn seconds(value: f64) Duration {
    return .{ .ns = @intFromFloat(@round(value * 1e9)) };
}

/// The cached layout for the connected keyboard (see `Layout.load`).
pub fn loadLayout(gpa: Allocator, io: Io, options: *const Options, keyboard: ?physical.Keyboard, problem: *Problem) !Layout {
    return Layout.load(gpa, io, .{ .folder = options.layout_cache, .database = options.keymapp_db }, if (keyboard) |known| known.board else null, if (keyboard) |known| known.firmware else null, options.key_symbols, problem);
}

/// The layout's title, board and revision, and whether the keyboard runs it.
pub fn layoutSummary(buffer: []u8, layout: *const Layout) []const u8 {
    var source_buffer: [128]u8 = undefined;
    const source = if (layout.isFlashed())
        "on the keyboard"
    else if (layout.firmware) |firmware|
        std.fmt.bufPrint(&source_buffer, "newest cached; the keyboard runs {s}", .{firmware}) catch "newest cached"
    else
        "newest cached; keyboard firmware unknown";
    return std.fmt.bufPrint(buffer, "{s} for the {s} (revision {s}, {s})", .{ layout.title, layout.board.name(), layout.revision, source }) catch layout.title;
}

/// `~/.config/twikey/symbols`, where your own pictures replacing built-in
/// symbols go.
pub fn symbolsDir(arena: Allocator, environ: *const std.process.Environ.Map) ?[]const u8 {
    const dir = (config.configDir(arena, environ) catch return null) orelse return null;
    return std.fs.path.join(arena, &.{ dir, "symbols" }) catch null;
}

/// Where symbol pictures are looked for, in order: your own folder, then the
/// defaults installed with Twikey (`../share/twikey/symbols` beside the
/// binary), then a checkout's `symbols/` (beside `./twikey`).
pub fn symbolDirs(io: Io, arena: Allocator, environ: *const std.process.Environ.Map) []const []const u8 {
    var dirs: std.ArrayList([]const u8) = .empty;
    if (symbolsDir(arena, environ)) |dir| dirs.append(arena, dir) catch {};
    if (config.executableDir(io, arena)) |exe| {
        for ([_][]const u8{ "../share/twikey/symbols", "symbols" }) |relative| {
            const dir = std.fs.path.join(arena, &.{ exe, relative }) catch continue;
            dirs.append(arena, dir) catch {};
        }
    }
    return dirs.items;
}

/// The chosen theme with the overlay's own settings applied.
pub fn loadTheme(io: Io, arena: Allocator, environ: *const std.process.Environ.Map, options: *const Options, problem: *Problem) !Theme {
    const theme = try theme_mod.load(io, arena, environ, options.theme, problem);
    return applySettings(theme, options);
}

/// The default theme, with the overlay's own settings, for when the chosen
/// one can't be loaded.
pub fn fallbackTheme(options: *const Options) Theme {
    return applySettings(theme_mod.fallback("the default, as the chosen theme didn't load"), options);
}

/// `background_opacity`, and `key_colors` unless the theme is a fallback
/// (which always shows the Oryx colours).
fn applySettings(theme: Theme, options: *const Options) Theme {
    var applied = theme;
    applied.panel_opacity = options.background_opacity;
    if (options.oryx_colors) |oryx| {
        if (!applied.fallback) applied.oryx_colors = oryx;
    }
    return applied;
}

/// The fighter, when `arcade_fighter` is on. It belongs to the arcade style,
/// so any other style is an error that says why.
pub fn loadFighter(gpa: Allocator, io: Io, environ: *const std.process.Environ.Map, options: *const Options, theme: *const Theme, problem: *Problem) !?Fighter {
    if (!options.fighter) return null;
    if (options.style != .arcade) {
        problem.set("arcade_fighter needs style = \"arcade\"", .{});
        return error.NotArcade;
    }
    if (options.character.len == 0) {
        problem.set("arcade_fighter needs a character: none ships with Twikey; make one with `twikey --import-character` and set arcade_character", .{});
        return error.NoCharacter;
    }
    const directory = try options.characterDir(io, environ);
    return try Fighter.load(gpa, io, directory, options.characterPalette(), theme, Instant.now(io), problem);
}

test "key_colors applies to a chosen theme but never to the fallback" {
    var options: Options = .{ .arena = std.testing.allocator, .keymapp_db = "", .oryx_colors = false };
    try std.testing.expect(!applySettings(theme_mod.keyboard(), &options).oryx_colors);
    try std.testing.expect(fallbackTheme(&options).oryx_colors);
    options.oryx_colors = true;
    try std.testing.expect(applySettings(.{}, &options).oryx_colors);
}

test "positions split into their parts" {
    try std.testing.expectEqualStrings("bottom", splitPosition("bottom-left")[0]);
    try std.testing.expectEqualStrings("left", splitPosition("bottom-left")[1]);
    try std.testing.expectEqualStrings("center", splitPosition("center")[0]);
    try std.testing.expectEqualStrings("center", splitPosition("center")[1]);
}

test "every function compiles" {
    std.testing.refAllDecls(App);
}
