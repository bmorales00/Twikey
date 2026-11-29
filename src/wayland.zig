//! The overlay's windows: layer-shell surfaces above other windows that never
//! take focus or clicks, drawn in software (Cairo) into shared-memory
//! buffers. No toolkit: this talks to the compositor through libwayland.
//!
//! A window draws when something asks it to and the compositor is ready for
//! a new frame (its frame callback has fired), so drawing keeps pace with the
//! screen and an idle overlay does nothing at all.

const std = @import("std");
const c = @import("c");
const Problem = @import("problem.zig").Problem;

/// What the app draws, given a Cairo context in logical units (the device
/// scale is set for HiDPI) and the window's logical size.
pub const DrawFn = *const fn (context: *anyopaque, window: *Window, cr: *c.cairo_t, size: [2]i32) void;
/// Called when the compositor is ready for another frame, before drawing.
pub const FrameFn = *const fn (context: *anyopaque, window: *Window) void;

/// A monitor, as the compositor describes it (wl_output).
pub const Output = struct {
    display: ?*Display = null,
    /// The registry's id for it, to know which one a removal means.
    global: u32 = 0,
    output: ?*c.wl_output = null,
    version: u32 = 0,
    /// Its connector name ("DP-1") and description (make, model, serial),
    /// which wl_output sends from version 4.
    name_bytes: [64]u8 = undefined,
    name_len: usize = 0,
    description_bytes: [160]u8 = undefined,
    description_len: usize = 0,

    pub fn name(output: *const Output) []const u8 {
        return output.name_bytes[0..output.name_len];
    }

    pub fn description(output: *const Output) []const u8 {
        return output.description_bytes[0..output.description_len];
    }

    /// Whether the `monitor` setting `wanted` means this one: its name
    /// exactly, or part of its description (any case).
    pub fn matches(output: *const Output, wanted: []const u8) bool {
        return std.mem.eql(u8, output.name(), wanted) or std.ascii.findIgnoreCase(output.description(), wanted) != null;
    }

    const listener: c.struct_wl_output_listener = .{
        .geometry = geometry,
        .mode = mode,
        .done = done,
        .scale = scale,
        .name = nameEvent,
        .description = descriptionEvent,
    };

    fn geometry(_: ?*anyopaque, _: ?*c.wl_output, _: i32, _: i32, _: i32, _: i32, _: i32, _: [*c]const u8, _: [*c]const u8, _: i32) callconv(.c) void {}
    fn mode(_: ?*anyopaque, _: ?*c.wl_output, _: u32, _: i32, _: i32, _: i32) callconv(.c) void {}
    fn scale(_: ?*anyopaque, _: ?*c.wl_output, _: i32) callconv(.c) void {}

    /// The monitor has described itself (sent after its other events).
    fn done(data: ?*anyopaque, _: ?*c.wl_output) callconv(.c) void {
        const output: *Output = @ptrCast(@alignCast(data));
        output.display.?.outputs_changed = true;
    }

    fn nameEvent(data: ?*anyopaque, _: ?*c.wl_output, text: [*c]const u8) callconv(.c) void {
        const output: *Output = @ptrCast(@alignCast(data));
        output.name_len = copyText(&output.name_bytes, text);
    }

    fn descriptionEvent(data: ?*anyopaque, _: ?*c.wl_output, text: [*c]const u8) callconv(.c) void {
        const output: *Output = @ptrCast(@alignCast(data));
        output.description_len = copyText(&output.description_bytes, text);
    }

    fn copyText(buffer: []u8, text: [*c]const u8) usize {
        const source = std.mem.span(text);
        const len = @min(source.len, buffer.len);
        @memcpy(buffer[0..len], source[0..len]);
        return len;
    }
};

pub const Display = struct {
    display: *c.wl_display,
    registry: *c.wl_registry,
    compositor: ?*c.wl_compositor = null,
    shm: ?*c.wl_shm = null,
    layer_shell: ?*c.zwlr_layer_shell_v1 = null,
    viewporter: ?*c.wp_viewporter = null,
    fractional: ?*c.wp_fractional_scale_manager_v1 = null,
    /// wl_compositor's version: 6 and later send the preferred buffer scale.
    compositor_version: u32 = 0,
    /// The connected monitors; a slot with no `output` is free.
    outputs: [8]Output = @splat(.{}),
    /// Set when a monitor has been added (and described itself) or removed.
    outputs_changed: bool = false,

    /// Connects and binds the globals the overlay needs. The Display must
    /// stay where it is (its address is handed to libwayland).
    pub fn connect(display: *Display, problem: *Problem) !void {
        const handle = c.wl_display_connect(null) orelse {
            problem.set("cannot connect to the Wayland display (is WAYLAND_DISPLAY set?)", .{});
            return error.Wayland;
        };
        display.* = .{ .display = handle, .registry = c.wl_display_get_registry(handle).? };
        _ = c.wl_registry_add_listener(display.registry, &registry_listener, display);
        _ = c.wl_display_roundtrip(handle);
        // A second round trip for the monitors bound in the first to send
        // their names.
        _ = c.wl_display_roundtrip(handle);
        if (display.compositor == null or display.shm == null) {
            problem.set("the Wayland compositor lacks wl_compositor or wl_shm", .{});
            return error.Wayland;
        }
        if (display.layer_shell == null) {
            problem.set("the compositor doesn't support wlr-layer-shell (Hyprland, Sway, river and other wlroots compositors do; GNOME doesn't)", .{});
            return error.Wayland;
        }
    }

    pub fn fd(display: *const Display) c_int {
        return c.wl_display_get_fd(display.display);
    }

    pub fn disconnect(display: *Display) void {
        c.wl_display_disconnect(display.display);
    }

    /// The connected monitor the `monitor` setting `wanted` names: one with
    /// that exact name, else one whose description contains it.
    pub fn findOutput(display: *const Display, wanted: []const u8) ?*const Output {
        for (&display.outputs) |*output| {
            if (output.output != null and std.mem.eql(u8, output.name(), wanted)) return output;
        }
        for (&display.outputs) |*output| {
            if (output.output != null and output.matches(wanted)) return output;
        }
        return null;
    }

    pub fn hasOutputs(display: *const Display) bool {
        for (display.outputs) |output| if (output.output != null) return true;
        return false;
    }

    const registry_listener: c.struct_wl_registry_listener = .{
        .global = global,
        .global_remove = globalRemove,
    };

    fn global(data: ?*anyopaque, registry: ?*c.wl_registry, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
        const display: *Display = @ptrCast(@alignCast(data));
        const which = std.mem.span(interface);
        const eql = std.mem.eql;
        if (eql(u8, which, "wl_compositor")) {
            display.compositor_version = bindVersion(version, 6, &c.wl_compositor_interface);
            display.compositor = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_compositor_interface, display.compositor_version));
        } else if (eql(u8, which, "wl_shm")) {
            display.shm = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_shm_interface, 1));
        } else if (eql(u8, which, "zwlr_layer_shell_v1")) {
            display.layer_shell = @ptrCast(c.wl_registry_bind(registry, name, &c.zwlr_layer_shell_v1_interface, @min(version, 4)));
        } else if (eql(u8, which, "wp_viewporter")) {
            display.viewporter = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_viewporter_interface, 1));
        } else if (eql(u8, which, "wp_fractional_scale_manager_v1")) {
            display.fractional = @ptrCast(c.wl_registry_bind(registry, name, &c.wp_fractional_scale_manager_v1_interface, 1));
        } else if (eql(u8, which, "wl_output")) {
            for (&display.outputs) |*slot| {
                if (slot.output != null) continue;
                slot.* = .{ .display = display, .global = name, .version = bindVersion(version, 4, &c.wl_output_interface) };
                slot.output = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_output_interface, slot.version));
                _ = c.wl_output_add_listener(slot.output, &Output.listener, slot);
                break;
            }
        }
    }

    /// The version to bind a global at: the newest the compositor offers,
    /// Twikey knows (`known`) and the system's libwayland knows. An older
    /// libwayland than Twikey was built with would abort on events it can't
    /// decode.
    fn bindVersion(offered: u32, known: u32, interface: *const c.struct_wl_interface) u32 {
        return @min(offered, known, @as(u32, @intCast(interface.version)));
    }

    /// A global went away; for a monitor, forget it.
    fn globalRemove(data: ?*anyopaque, _: ?*c.wl_registry, name: u32) callconv(.c) void {
        const display: *Display = @ptrCast(@alignCast(data));
        for (&display.outputs) |*slot| {
            const output = slot.output orelse continue;
            if (slot.global != name) continue;
            if (slot.version >= 3) c.wl_output_release(output) else c.wl_output_destroy(output);
            slot.* = .{};
            display.outputs_changed = true;
        }
    }
};

/// Where a window goes: which screen edges it is anchored to (an axis with
/// neither edge centres it) and its margin from them.
pub const Placement = struct {
    top: bool = false,
    bottom: bool = false,
    left: bool = false,
    right: bool = false,
    margin: i32 = 0,
};

const Buffer = struct {
    /// The window it belongs to, for when the compositor releases it.
    window: ?*Window = null,
    buffer: ?*c.wl_buffer = null,
    memory: []align(std.heap.page_size_min) u8 = &.{},
    width: i32 = 0,
    height: i32 = 0,
    /// Held by the compositor until it releases it.
    busy: bool = false,

    fn destroy(buffer: *Buffer) void {
        if (buffer.buffer) |wl_buffer| c.wl_buffer_destroy(wl_buffer);
        if (buffer.memory.len > 0) _ = c.munmap(buffer.memory.ptr, buffer.memory.len);
        buffer.* = .{};
    }
};

pub const Window = struct {
    display: *Display,
    surface: *c.wl_surface,
    layer_surface: *c.zwlr_layer_surface_v1,
    viewport: ?*c.wp_viewport = null,
    fractional: ?*c.wp_fractional_scale_v1 = null,
    /// The monitor it was asked to go on; null lets the compositor pick.
    output: ?*c.wl_output,
    /// The frame callback awaited, cancelled if the window goes first.
    frame_callback: ?*c.wl_callback = null,
    /// Logical size, as the compositor configured it.
    width: i32 = 0,
    height: i32 = 0,
    /// The scale to draw at, in 120ths (fractional scaling), and the integer
    /// buffer scale used without it.
    scale120: u32 = 120,
    integer_scale: i32 = 1,
    configured: bool = false,
    /// The compositor closed the surface (its output went away).
    closed: bool = false,
    frame_pending: bool = false,
    needs_draw: bool = false,
    buffers: [2]Buffer = .{ .{}, .{} },
    draw_fn: DrawFn,
    frame_fn: FrameFn,
    context: *anyopaque,

    /// Creates the window on `output` (or where the compositor likes, with
    /// null) and asks for its first configure. It must stay where it is.
    pub fn create(window: *Window, display: *Display, output: ?*c.wl_output, width: i32, height: i32, placement: Placement, context: *anyopaque, draw_fn: DrawFn, frame_fn: FrameFn) void {
        const surface = c.wl_compositor_create_surface(display.compositor).?;
        const layer_surface = c.zwlr_layer_shell_v1_get_layer_surface(
            display.layer_shell,
            surface,
            output,
            c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY,
            "twikey",
        ).?;
        window.* = .{
            .display = display,
            .output = output,
            .surface = surface,
            .layer_surface = layer_surface,
            .draw_fn = draw_fn,
            .frame_fn = frame_fn,
            .context = context,
        };
        _ = c.wl_surface_add_listener(surface, &surface_listener, window);
        _ = c.zwlr_layer_surface_v1_add_listener(layer_surface, &layer_listener, window);
        if (display.fractional != null and display.viewporter != null) {
            window.fractional = c.wp_fractional_scale_manager_v1_get_fractional_scale(display.fractional, surface);
            _ = c.wp_fractional_scale_v1_add_listener(window.fractional, &fractional_listener, window);
            window.viewport = c.wp_viewporter_get_viewport(display.viewporter, surface);
        }
        c.zwlr_layer_surface_v1_set_size(layer_surface, @intCast(width), @intCast(height));
        var anchor: u32 = 0;
        if (placement.top) anchor |= c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP;
        if (placement.bottom) anchor |= c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM;
        if (placement.left) anchor |= c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT;
        if (placement.right) anchor |= c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;
        c.zwlr_layer_surface_v1_set_anchor(layer_surface, anchor);
        // Margins only count on anchored edges.
        const margin = placement.margin;
        c.zwlr_layer_surface_v1_set_margin(
            layer_surface,
            if (placement.top) margin else 0,
            if (placement.right) margin else 0,
            if (placement.bottom) margin else 0,
            if (placement.left) margin else 0,
        );
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(layer_surface, c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
        c.zwlr_layer_surface_v1_set_exclusive_zone(layer_surface, 0);
        // Click-through: an empty input region.
        const region = c.wl_compositor_create_region(display.compositor);
        c.wl_surface_set_input_region(surface, region);
        c.wl_region_destroy(region);
        c.wl_surface_commit(surface);
    }

    pub fn destroy(window: *Window) void {
        if (window.frame_callback) |callback| c.wl_callback_destroy(callback);
        for (&window.buffers) |*buffer| buffer.destroy();
        if (window.viewport) |viewport| c.wp_viewport_destroy(viewport);
        if (window.fractional) |fractional| c.wp_fractional_scale_v1_destroy(fractional);
        c.zwlr_layer_surface_v1_destroy(window.layer_surface);
        c.wl_surface_destroy(window.surface);
    }

    /// Asks for a redraw: now, if the compositor is ready, else on its next
    /// frame callback.
    pub fn redraw(window: *Window) void {
        window.needs_draw = true;
        if (window.configured and !window.frame_pending) window.draw();
    }

    /// The scale to draw at.
    pub fn scale(window: *const Window) f64 {
        if (window.viewport != null) return @as(f64, @floatFromInt(window.scale120)) / 120.0;
        return @floatFromInt(window.integer_scale);
    }

    fn draw(window: *Window) void {
        const pixel_width, const pixel_height = window.pixelSize();
        const buffer = window.freeBuffer(pixel_width, pixel_height) orelse return;
        window.needs_draw = false;
        const surface = c.cairo_image_surface_create_for_data(buffer.memory.ptr, c.CAIRO_FORMAT_ARGB32, pixel_width, pixel_height, pixel_width * 4).?;
        defer c.cairo_surface_destroy(surface);
        const device_scale = window.scale();
        c.cairo_surface_set_device_scale(surface, device_scale, device_scale);
        const cr = c.cairo_create(surface).?;
        // Buffers are reused, so clear the last frame drawn into this one.
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_CLEAR);
        c.cairo_paint(cr);
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_OVER);
        window.draw_fn(window.context, window, cr, .{ window.width, window.height });
        c.cairo_destroy(cr);
        c.cairo_surface_flush(surface);

        c.wl_surface_attach(window.surface, buffer.buffer, 0, 0);
        c.wl_surface_damage_buffer(window.surface, 0, 0, pixel_width, pixel_height);
        if (window.viewport) |viewport| {
            c.wp_viewport_set_destination(viewport, window.width, window.height);
        } else if (window.display.compositor_version >= 3) {
            c.wl_surface_set_buffer_scale(window.surface, window.integer_scale);
        }
        const callback = c.wl_surface_frame(window.surface);
        _ = c.wl_callback_add_listener(callback, &frame_listener, window);
        window.frame_callback = callback;
        window.frame_pending = true;
        buffer.busy = true;
        c.wl_surface_commit(window.surface);
    }

    fn pixelSize(window: *const Window) [2]i32 {
        if (window.viewport != null) {
            // Logical size × scale, rounded half away from zero, as the
            // fractional-scale protocol asks.
            const scale120: i64 = window.scale120;
            return .{
                @intCast(@divTrunc(@as(i64, window.width) * scale120 + 60, 120)),
                @intCast(@divTrunc(@as(i64, window.height) * scale120 + 60, 120)),
            };
        }
        return .{ window.width * window.integer_scale, window.height * window.integer_scale };
    }

    /// A buffer the compositor isn't using, the right size (remade if not).
    fn freeBuffer(window: *Window, width: i32, height: i32) ?*Buffer {
        for (&window.buffers) |*buffer| {
            if (buffer.busy) continue;
            if (buffer.width != width or buffer.height != height) {
                buffer.destroy();
                makeBuffer(window, buffer, width, height) catch return null;
            }
            return buffer;
        }
        return null;
    }

    const surface_listener: c.struct_wl_surface_listener = .{
        .enter = surfaceEnter,
        .leave = surfaceLeave,
        .preferred_buffer_scale = preferredBufferScale,
        .preferred_buffer_transform = preferredBufferTransform,
    };

    fn surfaceEnter(_: ?*anyopaque, _: ?*c.wl_surface, _: ?*c.wl_output) callconv(.c) void {}
    fn surfaceLeave(_: ?*anyopaque, _: ?*c.wl_surface, _: ?*c.wl_output) callconv(.c) void {}
    fn preferredBufferTransform(_: ?*anyopaque, _: ?*c.wl_surface, _: u32) callconv(.c) void {}

    fn preferredBufferScale(data: ?*anyopaque, _: ?*c.wl_surface, factor: i32) callconv(.c) void {
        const window: *Window = @ptrCast(@alignCast(data));
        if (window.integer_scale == factor or factor < 1) return;
        window.integer_scale = factor;
        if (window.viewport == null) window.redraw();
    }

    const fractional_listener: c.struct_wp_fractional_scale_v1_listener = .{ .preferred_scale = preferredScale };

    fn preferredScale(data: ?*anyopaque, _: ?*c.wp_fractional_scale_v1, scale120: u32) callconv(.c) void {
        const window: *Window = @ptrCast(@alignCast(data));
        if (window.scale120 == scale120) return;
        window.scale120 = scale120;
        window.redraw();
    }

    const layer_listener: c.struct_zwlr_layer_surface_v1_listener = .{ .configure = configure, .closed = layerClosed };

    fn configure(data: ?*anyopaque, layer_surface: ?*c.zwlr_layer_surface_v1, serial: u32, width: u32, height: u32) callconv(.c) void {
        const window: *Window = @ptrCast(@alignCast(data));
        c.zwlr_layer_surface_v1_ack_configure(layer_surface, serial);
        window.width = @intCast(width);
        window.height = @intCast(height);
        window.configured = true;
        window.needs_draw = true;
        if (!window.frame_pending) window.draw();
    }

    fn layerClosed(data: ?*anyopaque, _: ?*c.zwlr_layer_surface_v1) callconv(.c) void {
        const window: *Window = @ptrCast(@alignCast(data));
        window.closed = true;
    }

    const frame_listener: c.struct_wl_callback_listener = .{ .done = frameDone };

    fn frameDone(data: ?*anyopaque, callback: ?*c.wl_callback, _: u32) callconv(.c) void {
        const window: *Window = @ptrCast(@alignCast(data));
        c.wl_callback_destroy(callback);
        window.frame_callback = null;
        window.frame_pending = false;
        window.frame_fn(window.context, window);
        if (window.needs_draw) window.draw();
    }
};

const buffer_listener: c.struct_wl_buffer_listener = .{ .release = bufferRelease };

fn bufferRelease(data: ?*anyopaque, _: ?*c.wl_buffer) callconv(.c) void {
    const buffer: *Buffer = @ptrCast(@alignCast(data));
    buffer.busy = false;
    const window = buffer.window.?;
    if (window.needs_draw and window.configured and !window.frame_pending) window.draw();
}

/// A shared-memory buffer for `width`×`height` ARGB pixels, which is the
/// layout Cairo's ARGB32 images use.
fn makeBuffer(window: *Window, buffer: *Buffer, width: i32, height: i32) !void {
    const display = window.display;
    const stride = width * 4;
    const size: usize = @intCast(stride * height);
    const fd = c.memfd_create("twikey-buffer", c.MFD_CLOEXEC);
    if (fd < 0) return error.Memory;
    defer _ = c.close(fd);
    if (c.ftruncate(fd, @intCast(size)) != 0) return error.Memory;
    const memory = c.mmap(null, size, c.PROT_READ | c.PROT_WRITE, c.MAP_SHARED, fd, 0);
    if (memory == c.MAP_FAILED) return error.Memory;
    const pool = c.wl_shm_create_pool(display.shm, fd, @intCast(size));
    defer c.wl_shm_pool_destroy(pool);
    buffer.* = .{
        .window = window,
        .buffer = c.wl_shm_pool_create_buffer(pool, 0, width, height, stride, c.WL_SHM_FORMAT_ARGB8888),
        .memory = @as([*]align(std.heap.page_size_min) u8, @ptrCast(@alignCast(memory)))[0..size],
        .width = width,
        .height = height,
    };
    _ = c.wl_buffer_add_listener(buffer.buffer, &buffer_listener, buffer);
}

test "a monitor setting matches the exact name or part of the description" {
    var display: Display = .{ .display = undefined, .registry = undefined };
    const dummy: *c.wl_output = @ptrFromInt(0x1000);
    for ([_][2][]const u8{ .{ "DP-1", "Lenovo Group Limited Y34wz-30" }, .{ "HDMI-A-1", "Dell U2720Q (DP-1 adapter)" } }, 0..) |monitor, index| {
        const slot = &display.outputs[index];
        slot.output = dummy;
        slot.name_len = Output.copyText(&slot.name_bytes, monitor[0].ptr);
        slot.description_len = Output.copyText(&slot.description_bytes, monitor[1].ptr);
    }
    try std.testing.expectEqualStrings("DP-1", display.findOutput("DP-1").?.name());
    try std.testing.expectEqualStrings("DP-1", display.findOutput("y34wz").?.name());
    try std.testing.expectEqualStrings("HDMI-A-1", display.findOutput("Dell").?.name());
    try std.testing.expectEqual(null, display.findOutput("DP-2"));
}

test "every function compiles" {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(Window);
    std.testing.refAllDecls(Display);
}
