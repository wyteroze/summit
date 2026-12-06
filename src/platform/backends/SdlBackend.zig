// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const builtin = @import("builtin");
const sdl3 = @import("sdl3");
const desc = @import("../desc.zig");
const types = @import("../types.zig");
const Perf = @import("../../perf/Perf.zig");

const flags: sdl3.InitFlags = .{ .video = true, .audio = true, .joystick = true, .gamepad = true };

const PerfCategory = Perf.Category("Platform.SdlBackend");
const SdlBackend = @This();

pub fn init(_: SdlBackend) void {
    sdl3.hints.set(.trackpad_is_touch_only, "1") catch {};

    sdl3.init(flags) catch {
        std.log.err("Failed to init sdl3: {s}", .{sdl3.errors.get() orelse "no error message"});
    };
}

pub fn deinit(_: SdlBackend) void {
    sdl3.quit(flags);
}

pub fn createSurface(_: SdlBackend, d: desc.SurfaceDesc) !types.SurfaceHandle {
    const z = PerfCategory.beginZone(@src(), "Create surface");
    defer PerfCategory.endZone(z);
    const w: sdl3.video.Window = try .init(d.title, @intCast(d.width), @intCast(d.height), .{
        .metal = builtin.target.os.tag.isDarwin(),
        .high_pixel_density = true,
        .minimized = d.minimized,
        .maximized = d.maximized,
        .fullscreen = d.fullscreen,
        .utility = d.utility,
        .popup_menu = d.popup,
        .tooltip = d.tooltip,
        .hidden = d.hidden,
        .resizable = d.resizable,
        .always_on_top = d.always_on_top,
        .transparent = d.transparent,
        .borderless = d.borderless,
    });

    if (d.parent) |parent| {
        const p = try sdl3.video.Window.fromId(@intCast(parent.id));
        try w.setParent(p);
    }

    if (d.modal) try w.setModal(true);

    const props = try w.getProperties();

    const handle: types.NativeWindowHandle = blk: {
        if (comptime builtin.target.os.tag == .linux) {
            // wayland
            if (props.wayland_surface != null and props.wayland_display != null) {
                break :blk .{ .linux = .{
                    .display = props.wayland_display.?.value,
                    .wayland_surface = props.wayland_surface.?.value,
                } };
            }

            // x11
            if (props.x11_display != null and props.x11_window != null) {
                break :blk .{ .linux = .{
                    .display = props.x11_display.?.value,
                    .window_id = @intCast(props.x11_window.?),
                } };
            }

            return error.NoSupportedNativeWindow;
        }

        if (props.android_window) |win| break :blk .{ .generic = win.value.? };
        if (props.ui_kit_window) |win| break :blk .{ .generic = win.value.? };
        if (props.cocoa_window != null) break :blk .{ .generic = sdl3.c.SDL_Metal_CreateView(w.value).? };
        if (props.vivante_window) |win| break :blk .{ .generic = win.value.? };
        if (props.win32_hwnd) |win| break :blk .{ .generic = win.value.? };
        return error.NoSupportedNativeWindow;
    };

    return .{ .id = try w.getId(), .handle = handle };
}

pub fn getSurfacePixelSize(_: SdlBackend, h: types.SurfaceHandle) ![2]u32 {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    const size = try w.getSizeInPixels();

    return .{ @intCast(size[0]), @intCast(size[1]) };
}

pub fn getSurfaceLogicalSize(_: SdlBackend, h: types.SurfaceHandle) ![2]u32 {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    const size = try w.getSize();

    return .{ @intCast(size[0]), @intCast(size[1]) };
}

pub fn getSurfaceScale(_: SdlBackend, h: types.SurfaceHandle) !f32 {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    const scale = try w.getDisplayScale();

    return scale;
}

pub fn setSurfaceSize(_: SdlBackend, h: types.SurfaceHandle, size: [2]u32) !void {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    try w.setSize(size[0], size[1]);
}

pub fn setSurfaceFullscreen(_: SdlBackend, h: types.SurfaceHandle, enabled: bool) !void {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    try w.setFullscreen(enabled);
}

pub fn maximizeSurface(_: SdlBackend, h: types.SurfaceHandle) !void {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    try w.maximize();
}

pub fn minimizeSurface(_: SdlBackend, h: types.SurfaceHandle) !void {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    try w.minimize();
}

pub fn restoreSurface(_: SdlBackend, h: types.SurfaceHandle) !void {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    try w.restore();
}

pub fn getSurfaceFocused(_: SdlBackend, h: types.SurfaceHandle) !bool {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    const f = w.getFlags();

    return f.input_focus;
}

pub fn focusSurface(_: SdlBackend, h: types.SurfaceHandle) !void {
    const w = try sdl3.video.Window.fromId(@intCast(h.id));
    try w.raise();
}

pub fn destroySurface(_: SdlBackend, h: types.SurfaceHandle) void {
    const w = sdl3.video.Window.fromId(@intCast(h.id)) catch {
        std.log.debug("Failed to get window from id: {?s}", .{sdl3.errors.get()});
        return;
    };

    w.deinit();
}

pub fn pollEvent(_: SdlBackend) ?desc.PlatformEvent {
    const event = sdl3.events.poll() orelse return null;
    const timestamp = getTimestamp(event);
    const info: desc.PlatformEvent.Info = switch (event) {
        .quit => .quit,
        .window_resized => |e| .{ .surface_resize = .{ .id = e.id, .width = @intCast(e.width), .height = @intCast(e.height) } },
        .window_close_requested => |e| .{ .surface_closed = e.id },
        .window_enter_fullscreen => |e| .{ .surface_fullscreened = e.id },
        .window_leave_fullscreen => |e| .{ .surface_fullscreen_exited = e.id },
        .window_maximized => |e| .{ .surface_maximized = e.id },
        .window_minimized => |e| .{ .surface_minimized = e.id },
        .window_restored => |e| .{ .surface_restored = e.id },
        .window_focus_gained => |e| .{ .surface_focus_gained = e.id },
        .window_focus_lost => |e| .{ .surface_focus_lost = e.id },
        .keyboard_added => |e| .{ .keyboard_connected = .{ .id = e.id.value } },
        .keyboard_removed => |e| .{ .keyboard_disconnected = .{ .id = e.id.value } },
        .key_down => |e| .{ .keyboard_key_down = .{
            .window_id = e.window_id orelse 0,
            .keyboard_id = if (e.id) |id| id.value else 0,
            .repeat = e.repeat,
            .keycode = sdlKeycodeToPlatformKeycode(e.key),
        } },
        .key_up => |e| .{ .keyboard_key_up = .{
            .window_id = e.window_id orelse 0,
            .keyboard_id = if (e.id) |id| id.value else 0,
            .repeat = e.repeat,
            .keycode = sdlKeycodeToPlatformKeycode(e.key),
        } },
        .mouse_added => |e| .{ .mouse_connected = .{ .id = e.id.value } },
        .mouse_removed => |e| .{ .mouse_disconnected = .{ .id = e.id.value } },
        // We use ID 1 as the default, because 0 is treated as invalid mouse in SDL.
        .mouse_button_down => |e| .{ .mouse_button_down = .{
            .window_id = e.window_id orelse 1,
            .mouse_id = if (e.id) |id| id.value else 1,
            .button = sdlMouseButtonToPlatformMouseButton(e.button),
        } },
        .mouse_button_up => |e| .{ .mouse_button_up = .{
            .window_id = e.window_id orelse 1,
            .mouse_id = if (e.id) |id| id.value else 1,
            .button = sdlMouseButtonToPlatformMouseButton(e.button),
        } },
        .mouse_motion => |e| .{ .mouse_moved = .{
            .window_id = e.window_id orelse 1,
            .mouse_id = if (e.id) |id| id.value else 1,
            .position = .{ e.x, e.y },
            .delta = .{ e.x_rel, e.y_rel },
        } },
        .mouse_wheel => |e| .{ .mouse_scrolled = .{
            .window_id = e.window_id orelse 1,
            .mouse_id = if (e.id) |id| id.value else 1,
            .delta = .{ e.scroll_x, e.scroll_y },
        } },
        .gamepad_added => |e| blk: {
            _ = sdl3.gamepad.Gamepad.init(e.id) catch {};
            break :blk .{ .gamepad_connected = .{ .id = e.id.value } };
        },
        .gamepad_removed => |e| blk: {
            if (sdl3.gamepad.Gamepad.getFromJoystickId(e.id)) |gp| gp.deinit() else |_| {}
            break :blk .{ .gamepad_disconnected = .{ .id = e.id.value } };
        },
        .gamepad_button_down => |e| .{ .gamepad_button_down = .{
            .gamepad_id = e.id.value,
            .button = sdlGamepadButtonToPlatformGamepadButton(e.button),
        } },
        .gamepad_button_up => |e| .{ .gamepad_button_up = .{
            .gamepad_id = e.id.value,
            .button = sdlGamepadButtonToPlatformGamepadButton(e.button),
        } },
        .gamepad_axis_motion => |e| .{ .gamepad_axis_changed = .{
            .gamepad_id = e.id.value,
            .axis = sdlGamepadAxisToPlatformGamepadAxis(e.axis),
            .value = e.value,
        } },
        .finger_down => |e| blk: {
            const kind: desc.TouchKind = if (e.id.getType() == .direct) .direct else .indirect;
            const sx, const sy = if (kind == .direct) windowScale(e.window_id) else .{ 1, 1 };

            const x, const y, const dx, const dy = .{
                e.x * sx,
                e.y * sy,
                e.dx * sx,
                e.dy * sy,
            };

            break :blk .{ .touch_down = .{
                .touch_id = e.id.value,
                .finger_id = e.finger_id.value,
                .window_id = e.window_id orelse 0,
                .pressure = e.pressure,
                .x = x,
                .y = y,
                .dx = dx,
                .dy = dy,
                .kind = kind,
            } };
        },
        .finger_up => |e| blk: {
            const kind: desc.TouchKind = if (e.id.getType() == .direct) .direct else .indirect;
            const sx, const sy = if (kind == .direct) windowScale(e.window_id) else .{ 1, 1 };

            const x, const y, const dx, const dy = .{
                e.x * sx,
                e.y * sy,
                e.dx * sx,
                e.dy * sy,
            };

            break :blk .{ .touch_up = .{
                .touch_id = e.id.value,
                .finger_id = e.finger_id.value,
                .window_id = e.window_id orelse 0,
                .pressure = e.pressure,
                .x = x,
                .y = y,
                .dx = dx,
                .dy = dy,
                .kind = kind,
            } };
        },
        .finger_motion => |e| blk: {
            const kind: desc.TouchKind = if (e.id.getType() == .direct) .direct else .indirect;
            const sx, const sy = if (kind == .direct) windowScale(e.window_id) else .{ 1, 1 };

            const x, const y, const dx, const dy = .{
                e.x * sx,
                e.y * sy,
                e.dx * sx,
                e.dy * sy,
            };

            break :blk .{ .touch_motion = .{
                .touch_id = e.id.value,
                .finger_id = e.finger_id.value,
                .window_id = e.window_id orelse 0,
                .pressure = e.pressure,
                .x = x,
                .y = y,
                .dx = dx,
                .dy = dy,
                .kind = kind,
            } };
        },
        .finger_canceled => |e| blk: {
            const kind: desc.TouchKind = if (e.id.getType() == .direct) .direct else .indirect;
            const sx, const sy = if (kind == .direct) windowScale(e.window_id) else .{ 1, 1 };

            const x, const y, const dx, const dy = .{
                e.x * sx,
                e.y * sy,
                e.dx * sx,
                e.dy * sy,
            };

            break :blk .{ .touch_canceled = .{
                .touch_id = e.id.value,
                .finger_id = e.finger_id.value,
                .window_id = e.window_id orelse 0,
                .pressure = e.pressure,
                .x = x,
                .y = y,
                .dx = dx,
                .dy = dy,
                .kind = kind,
            } };
        },
        else => return null,
    };

    return .{ .timestamp = timestamp, .info = info };
}

pub fn pumpEvents(_: SdlBackend) void {
    sdl3.events.pump();
}

pub fn getPressedKeys(_: SdlBackend, allocator: std.mem.Allocator) ![]const desc.Keycode {
    const mod_state = sdl3.keyboard.getModState();
    const state = sdl3.keyboard.getState();

    var keys: std.ArrayList(desc.Keycode) = .empty;

    for (0..state.len) |i| {
        if (state[i]) {
            const key = sdl3.keyboard.getKeyFromScancode(@fromBackingInt(@intCast(i)), mod_state, true) orelse continue;

            try keys.append(allocator, sdlKeycodeToPlatformKeycode(key));
        }
    }

    return try keys.toOwnedSlice(allocator);
}

pub fn setCursorLocked(_: SdlBackend, mode: bool) void {
    const z = PerfCategory.beginZone(@src(), "Set cursor locked");
    defer PerfCategory.endZone(z);
    const windows = sdl3.video.getWindows() catch |e| {
        std.log.err("Failed to get windows: {s}", .{@errorName(e)});
        return;
    };
    defer sdl3.free(windows);

    if (windows.len == 0) return;
    sdl3.mouse.setWindowRelativeMode(windows[0], mode) catch |e| std.log.err("Failed to set cursor lock mode: {s}", .{@errorName(e)});
}

pub fn getCursorLocked(_: SdlBackend) bool {
    const z = PerfCategory.beginZone(@src(), "Get cursor locked");
    defer PerfCategory.endZone(z);
    const windows = sdl3.video.getWindows() catch |e| {
        std.log.err("Failed to get windows: {s}", .{@errorName(e)});
        return false;
    };
    defer sdl3.free(windows);

    if (windows.len == 0) return false;
    return sdl3.mouse.getWindowRelativeMode(windows[0]);
}

pub fn setCursorVisible(_: SdlBackend, mode: bool) void {
    if (mode) {
        sdl3.mouse.show() catch |e| std.log.err("Error when trying to show cursor: {s}", .{@errorName(e)});
    } else {
        sdl3.mouse.hide() catch |e| std.log.err("Error when trying to hide cursor: {s}", .{@errorName(e)});
    }
}

pub fn getCursorVisible(_: SdlBackend) bool {
    return sdl3.mouse.visible();
}

pub fn getGamepadCapabilities(_: SdlBackend, id: u32) !desc.GamepadCapabilities {
    const gp = try sdl3.gamepad.Gamepad.getFromJoystickId(.{ .value = id });
    const props = try gp.getProperties();

    return .{
        .rumble = props.rumble.?,
        .trigger_rumble = props.trigger_rumble.?,
        .led = props.mono_led.? or props.rgb_led.?,
        .gyro = gp.hasSensor(.gyroscope),
        .accelerometer = gp.hasSensor(.accelerometer),
    };
}

pub fn getKeyboardName(_: SdlBackend, id: u32) ?[]const u8 {
    const i: sdl3.keyboard.Id = .{ .value = id };
    return i.getName() catch null;
}

pub fn getMouseName(_: SdlBackend, id: u32) ?[]const u8 {
    const i: sdl3.mouse.Id = .{ .value = id };
    return i.getName() catch null;
}

pub fn getGamepadName(_: SdlBackend, id: u32) ?[]const u8 {
    const gp = sdl3.gamepad.Gamepad.getFromJoystickId(.{ .value = id }) catch return null;
    return gp.getName() catch null;
}

pub fn getGamepadType(_: SdlBackend, id: u32) !desc.GamepadType {
    const gp = try sdl3.gamepad.Gamepad.getFromJoystickId(.{ .value = id });
    return sdlGamepadTypeToPlatformGamepadType(gp.getType());
}

pub fn rumbleGamepad(_: SdlBackend, id: u32, low_freq: u16, high_freq: u16, duration_ms: u32) void {
    const gp = sdl3.gamepad.Gamepad.getFromJoystickId(.{ .value = id }) catch return;
    gp.rumble(low_freq, high_freq, duration_ms) catch {};
    sdl3.joystick.update();
}

pub fn rumbleGamepadTriggers(_: SdlBackend, id: u32, low_freq: u16, high_freq: u16, duration_ms: u32) void {
    const gp = sdl3.gamepad.Gamepad.getFromJoystickId(.{ .value = id }) catch return;
    gp.rumbleTriggers(low_freq, high_freq, duration_ms) catch {};
    sdl3.joystick.update();
}

pub fn deinitGamepad(_: SdlBackend, id: u32) void {
    const gp = sdl3.gamepad.Gamepad.getFromJoystickId(.{ .value = id }) catch return;
    gp.deinit();
}

pub fn delay(_: SdlBackend, ms: u32) void {
    sdl3.timer.delayMilliseconds(ms);
}

pub fn getTouchName(_: SdlBackend, id: u64) ?[]const u8 {
    const touch = sdl3.touch.Id{ .value = id };
    return touch.getName() catch null;
}

pub fn openAudioDevice(_: SdlBackend, d: desc.AudioSpec) !types.AudioDeviceHandle {
    const device = sdl3.audio.Device.default_playback.open(platformAudioSpecToSdlAudioSpec(d)) catch |e| {
        std.log.err("SDL error: {?s} ({s})", .{ sdl3.errors.get(), @errorName(e) });
        return e;
    };

    return .{ .id = device.value };
}

pub fn closeAudioDevice(_: SdlBackend, h: types.AudioDeviceHandle) void {
    (sdl3.audio.Device{ .value = h.id }).close();
}

pub fn audioDeviceCreateStream(
    _: SdlBackend,
    h: types.AudioDeviceHandle,
    d: desc.AudioSpec,
    comptime Userdata: type,
    comptime callback: ?*const fn (?*Userdata, types.AudioStreamHandle, usize, usize) void,
    user_data: ?*Userdata,
) !types.AudioStreamHandle {
    const device = sdl3.audio.Device{ .value = h.id };
    const stream = try device.openStream(platformAudioSpecToSdlAudioSpec(d), Userdata, struct {
        fn c(ud: ?*Userdata, str: sdl3.audio.Stream, needed: usize, total: usize) void {
            callback.?(ud, .{ .handle = str.value }, needed, total);
        }
    }.c, user_data);

    return .{ .handle = @ptrCast(stream.value) };
}

pub fn deinitStream(_: SdlBackend, h: types.AudioStreamHandle) void {
    (sdl3.audio.Stream{ .value = @ptrCast(h.handle) }).deinit();
}

pub fn pauseAudioStream(_: SdlBackend, h: types.AudioStreamHandle) void {
    const z = PerfCategory.beginZone(@src(), "Pause audio stream");
    defer PerfCategory.endZone(z);
    (sdl3.audio.Stream{ .value = @ptrCast(h.handle) }).pauseDevice() catch |e| std.log.err("Failed to pause audio stream: {s}", .{@errorName(e)});
}

pub fn resumeAudioStream(_: SdlBackend, h: types.AudioStreamHandle) void {
    const z = PerfCategory.beginZone(@src(), "Resume audio stream");
    defer PerfCategory.endZone(z);
    (sdl3.audio.Stream{ .value = @ptrCast(h.handle) }).resumeDevice() catch |e| std.log.err("Failed to resume audio stream: {s}", .{@errorName(e)});
}

pub fn setAudioStreamGain(_: SdlBackend, h: types.AudioStreamHandle, gain: f32) void {
    const z = PerfCategory.beginZone(@src(), "Set audio stream gain");
    defer PerfCategory.endZone(z);
    (sdl3.audio.Stream{ .value = @ptrCast(h.handle) }).setGain(gain) catch |e| std.log.err("Failed to set audio gain: {s}", .{@errorName(e)});
}

pub fn getAudioStreamGain(_: SdlBackend, h: types.AudioStreamHandle) f32 {
    const z = PerfCategory.beginZone(@src(), "Get audio stream gain");
    defer PerfCategory.endZone(z);
    return (sdl3.audio.Stream{ .value = @ptrCast(h.handle) }).getGain() catch |e| blk: {
        std.log.err("Failed to get audio gain: {s}", .{@errorName(e)});
        break :blk 0;
    };
}

pub fn putAudioStreamData(_: SdlBackend, h: types.AudioStreamHandle, data: []const u8) !void {
    const z = PerfCategory.beginZone(@src(), "Put audio stream data");
    defer PerfCategory.endZone(z);
    try (sdl3.audio.Stream{ .value = @ptrCast(h.handle) }).putData(data);
}

// Helpers

fn platformAudioSpecToSdlAudioSpec(spec: desc.AudioSpec) sdl3.audio.Spec {
    return .{
        .format = switch (spec.format) {
            .f32_le => .floating_32_bit_little_endian,
        },
        .sample_rate = @intCast(spec.sample_rate),
        .num_channels = @intCast(spec.channels),
    };
}

const KeyPair = struct { sdl: sdl3.keycode.Keycode, plat: desc.Keycode };
const key_pairs = [_]KeyPair{
    .{ .sdl = .return_key, .plat = .@"return" },
    .{ .sdl = .escape, .plat = .escape },
    .{ .sdl = .backspace, .plat = .backspace },
    .{ .sdl = .tab, .plat = .tab },
    .{ .sdl = .space, .plat = .space },
    .{ .sdl = .exclaim, .plat = .exclaim },
    .{ .sdl = .dblapostrophe, .plat = .double_apostrophe },
    .{ .sdl = .hash, .plat = .hash },
    .{ .sdl = .dollar, .plat = .dollar },
    .{ .sdl = .percent, .plat = .percent },
    .{ .sdl = .ampersand, .plat = .ampersand },
    .{ .sdl = .apostrophe, .plat = .apostrophe },
    .{ .sdl = .left_paren, .plat = .left_paren },
    .{ .sdl = .right_paren, .plat = .right_paren },
    .{ .sdl = .asterisk, .plat = .asterisk },
    .{ .sdl = .plus, .plat = .plus },
    .{ .sdl = .comma, .plat = .comma },
    .{ .sdl = .minus, .plat = .minus },
    .{ .sdl = .period, .plat = .period },
    .{ .sdl = .slash, .plat = .slash },
    .{ .sdl = .zero, .plat = .zero },
    .{ .sdl = .one, .plat = .one },
    .{ .sdl = .two, .plat = .two },
    .{ .sdl = .three, .plat = .three },
    .{ .sdl = .four, .plat = .four },
    .{ .sdl = .five, .plat = .five },
    .{ .sdl = .six, .plat = .six },
    .{ .sdl = .seven, .plat = .seven },
    .{ .sdl = .eight, .plat = .eight },
    .{ .sdl = .nine, .plat = .nine },
    .{ .sdl = .colon, .plat = .colon },
    .{ .sdl = .semicolon, .plat = .semicolon },
    .{ .sdl = .less, .plat = .less },
    .{ .sdl = .equals, .plat = .equals },
    .{ .sdl = .greater, .plat = .greater },
    .{ .sdl = .question, .plat = .question },
    .{ .sdl = .at, .plat = .at },
    .{ .sdl = .left_bracket, .plat = .left_bracket },
    .{ .sdl = .backslash, .plat = .backslash },
    .{ .sdl = .right_bracket, .plat = .right_bracket },
    .{ .sdl = .caret, .plat = .caret },
    .{ .sdl = .underscore, .plat = .underscore },
    .{ .sdl = .grave, .plat = .grave },
    .{ .sdl = .a, .plat = .a },
    .{ .sdl = .b, .plat = .b },
    .{ .sdl = .c, .plat = .c },
    .{ .sdl = .d, .plat = .d },
    .{ .sdl = .e, .plat = .e },
    .{ .sdl = .f, .plat = .f },
    .{ .sdl = .g, .plat = .g },
    .{ .sdl = .h, .plat = .h },
    .{ .sdl = .i, .plat = .i },
    .{ .sdl = .j, .plat = .j },
    .{ .sdl = .k, .plat = .k },
    .{ .sdl = .l, .plat = .l },
    .{ .sdl = .m, .plat = .m },
    .{ .sdl = .n, .plat = .n },
    .{ .sdl = .o, .plat = .o },
    .{ .sdl = .p, .plat = .p },
    .{ .sdl = .q, .plat = .q },
    .{ .sdl = .r, .plat = .r },
    .{ .sdl = .s, .plat = .s },
    .{ .sdl = .t, .plat = .t },
    .{ .sdl = .u, .plat = .u },
    .{ .sdl = .v, .plat = .v },
    .{ .sdl = .w, .plat = .w },
    .{ .sdl = .x, .plat = .x },
    .{ .sdl = .y, .plat = .y },
    .{ .sdl = .z, .plat = .z },
    .{ .sdl = .left_brace, .plat = .left_brace },
    .{ .sdl = .pipe, .plat = .pipe },
    .{ .sdl = .right_brace, .plat = .right_brace },
    .{ .sdl = .tilde, .plat = .tilde },
    .{ .sdl = .delete, .plat = .delete },
    .{ .sdl = .plus_minus, .plat = .plus_minus },
    .{ .sdl = .caps_lock, .plat = .caps_lock },
    .{ .sdl = .func1, .plat = .f1 },
    .{ .sdl = .func2, .plat = .f2 },
    .{ .sdl = .func3, .plat = .f3 },
    .{ .sdl = .func4, .plat = .f4 },
    .{ .sdl = .func5, .plat = .f5 },
    .{ .sdl = .func6, .plat = .f6 },
    .{ .sdl = .func7, .plat = .f7 },
    .{ .sdl = .func8, .plat = .f8 },
    .{ .sdl = .func9, .plat = .f9 },
    .{ .sdl = .func10, .plat = .f10 },
    .{ .sdl = .func11, .plat = .f11 },
    .{ .sdl = .func12, .plat = .f12 },
    .{ .sdl = .print_screen, .plat = .print_screen },
    .{ .sdl = .scroll_lock, .plat = .scroll_lock },
    .{ .sdl = .pause, .plat = .pause },
    .{ .sdl = .insert, .plat = .insert },
    .{ .sdl = .home, .plat = .home },
    .{ .sdl = .page_up, .plat = .page_up },
    .{ .sdl = .end, .plat = .end },
    .{ .sdl = .page_down, .plat = .page_down },
    .{ .sdl = .right, .plat = .right },
    .{ .sdl = .left, .plat = .left },
    .{ .sdl = .down, .plat = .down },
    .{ .sdl = .up, .plat = .up },
    .{ .sdl = .num_lock_clear, .plat = .num_lock_clear },
    .{ .sdl = .kp_divide, .plat = .keypad_divide },
    .{ .sdl = .kp_multiply, .plat = .keypad_multiply },
    .{ .sdl = .kp_minus, .plat = .keypad_minus },
    .{ .sdl = .kp_plus, .plat = .keypad_plus },
    .{ .sdl = .kp_enter, .plat = .keypad_enter },
    .{ .sdl = .kp_1, .plat = .keypad1 },
    .{ .sdl = .kp_2, .plat = .keypad2 },
    .{ .sdl = .kp_3, .plat = .keypad3 },
    .{ .sdl = .kp_4, .plat = .keypad4 },
    .{ .sdl = .kp_5, .plat = .keypad5 },
    .{ .sdl = .kp_6, .plat = .keypad6 },
    .{ .sdl = .kp_7, .plat = .keypad7 },
    .{ .sdl = .kp_8, .plat = .keypad8 },
    .{ .sdl = .kp_9, .plat = .keypad9 },
    .{ .sdl = .kp_0, .plat = .keypad0 },
    .{ .sdl = .kp_period, .plat = .keypad_period },
    .{ .sdl = .application, .plat = .application },
    .{ .sdl = .power, .plat = .power },
    .{ .sdl = .kp_equals, .plat = .keypad_equals },
    .{ .sdl = .func13, .plat = .f13 },
    .{ .sdl = .func14, .plat = .f14 },
    .{ .sdl = .func15, .plat = .f15 },
    .{ .sdl = .func16, .plat = .f16 },
    .{ .sdl = .func17, .plat = .f17 },
    .{ .sdl = .func18, .plat = .f18 },
    .{ .sdl = .func19, .plat = .f19 },
    .{ .sdl = .func20, .plat = .f20 },
    .{ .sdl = .func21, .plat = .f21 },
    .{ .sdl = .func22, .plat = .f22 },
    .{ .sdl = .func23, .plat = .f23 },
    .{ .sdl = .func24, .plat = .f24 },
    .{ .sdl = .execute, .plat = .execute },
    .{ .sdl = .help, .plat = .help },
    .{ .sdl = .menu, .plat = .menu },
    .{ .sdl = .select, .plat = .select },
    .{ .sdl = .stop, .plat = .stop },
    .{ .sdl = .again, .plat = .again },
    .{ .sdl = .undo, .plat = .undo },
    .{ .sdl = .cut, .plat = .cut },
    .{ .sdl = .copy, .plat = .copy },
    .{ .sdl = .paste, .plat = .paste },
    .{ .sdl = .find, .plat = .find },
    .{ .sdl = .mute, .plat = .mute },
    .{ .sdl = .volume_up, .plat = .volume_up },
    .{ .sdl = .volume_down, .plat = .volume_down },
    .{ .sdl = .kp_comma, .plat = .keypad_comma },
    .{ .sdl = .kp_equals_as_400, .plat = .keypad_equals_as400 },
    .{ .sdl = .alt_erase, .plat = .alt_erase },
    .{ .sdl = .cancel, .plat = .cancel },
    .{ .sdl = .clear, .plat = .clear },
    .{ .sdl = .prior, .plat = .prior },
    .{ .sdl = .separator, .plat = .separator },
    .{ .sdl = .out, .plat = .out },
    .{ .sdl = .oper, .plat = .oper },
    .{ .sdl = .clear_again, .plat = .clear_again },
    .{ .sdl = .cr_sel, .plat = .cr_sel },
    .{ .sdl = .ex_sel, .plat = .ex_sel },
    .{ .sdl = .kp_00, .plat = .keypad00 },
    .{ .sdl = .kp_000, .plat = .keypad000 },
    .{ .sdl = .thousands_separator, .plat = .thousands_separator },
    .{ .sdl = .decimal_separator, .plat = .decimal_separator },
    .{ .sdl = .currency_unit, .plat = .currency_unit },
    .{ .sdl = .currency_subunit, .plat = .currency_subunit },
    .{ .sdl = .kp_left_paren, .plat = .keypad_left_paren },
    .{ .sdl = .kp_right_paren, .plat = .keypad_right_paren },
    .{ .sdl = .kp_left_brace, .plat = .keypad_left_brace },
    .{ .sdl = .kp_right_brace, .plat = .keypad_right_brace },
    .{ .sdl = .kp_tab, .plat = .keypad_tab },
    .{ .sdl = .kp_backspace, .plat = .keypad_backspace },
    .{ .sdl = .kp_a, .plat = .keypad_a },
    .{ .sdl = .kp_b, .plat = .keypad_b },
    .{ .sdl = .kp_c, .plat = .keypad_c },
    .{ .sdl = .kp_d, .plat = .keypad_d },
    .{ .sdl = .kp_e, .plat = .keypad_e },
    .{ .sdl = .kp_f, .plat = .keypad_f },
    .{ .sdl = .kp_xor, .plat = .keypad_xor },
    .{ .sdl = .kp_power, .plat = .keypad_power },
    .{ .sdl = .kp_percent, .plat = .keypad_percent },
    .{ .sdl = .kp_less, .plat = .keypad_less },
    .{ .sdl = .kp_greater, .plat = .keypad_greater },
    .{ .sdl = .kp_ampersand, .plat = .keypad_ampersand },
    .{ .sdl = .kp_dblampersand, .plat = .keypad_double_ampersand },
    .{ .sdl = .kp_verticalbar, .plat = .keypad_verticalbar },
    .{ .sdl = .kp_dbl_vertical_bar, .plat = .keypad_double_vertical_bar },
    .{ .sdl = .kp_colon, .plat = .keypad_colon },
    .{ .sdl = .kp_hash, .plat = .keypad_hash },
    .{ .sdl = .kp_space, .plat = .keypad_space },
    .{ .sdl = .kp_at, .plat = .keypad_at },
    .{ .sdl = .kp_exclam, .plat = .keypad_exclam },
    .{ .sdl = .kp_mem_store, .plat = .keypad_mem_store },
    .{ .sdl = .kp_mem_recall, .plat = .keypad_mem_recall },
    .{ .sdl = .kp_mem_clear, .plat = .keypad_mem_clear },
    .{ .sdl = .kp_mem_add, .plat = .keypad_mem_add },
    .{ .sdl = .kp_mem_subtract, .plat = .keypad_mem_subtract },
    .{ .sdl = .kp_mem_multiply, .plat = .keypad_mem_multiply },
    .{ .sdl = .kp_mem_divide, .plat = .keypad_mem_divide },
    .{ .sdl = .kp_plus_minus, .plat = .keypad_plus_minus },
    .{ .sdl = .kp_clear, .plat = .keypad_clear },
    .{ .sdl = .kp_clear_entry, .plat = .keypad_clear_entry },
    .{ .sdl = .kp_binary, .plat = .keypad_binary },
    .{ .sdl = .kp_octal, .plat = .keypad_octal },
    .{ .sdl = .kp_decimal, .plat = .keypad_decimal },
    .{ .sdl = .kp_hexadecimal, .plat = .keypad_hexadecimal },
    .{ .sdl = .left_ctrl, .plat = .left_ctrl },
    .{ .sdl = .left_shift, .plat = .left_shift },
    .{ .sdl = .left_alt, .plat = .left_alt },
    .{ .sdl = .left_gui, .plat = .left_gui },
    .{ .sdl = .right_ctrl, .plat = .right_ctrl },
    .{ .sdl = .right_shift, .plat = .right_shift },
    .{ .sdl = .right_alt, .plat = .right_alt },
    .{ .sdl = .right_gui, .plat = .right_gui },
    .{ .sdl = .mode, .plat = .mode },
    .{ .sdl = .sleep, .plat = .sleep },
    .{ .sdl = .wake, .plat = .wake },
    .{ .sdl = .channel_increment, .plat = .channel_increment },
    .{ .sdl = .channel_decrement, .plat = .channel_decrement },
    .{ .sdl = .media_play, .plat = .media_play },
    .{ .sdl = .media_pause, .plat = .media_pause },
    .{ .sdl = .media_record, .plat = .media_record },
    .{ .sdl = .media_fast_forward, .plat = .media_fast_forward },
    .{ .sdl = .media_rewind, .plat = .media_rewind },
    .{ .sdl = .media_next_track, .plat = .media_next_track },
    .{ .sdl = .media_previous_track, .plat = .media_previous_track },
    .{ .sdl = .media_stop, .plat = .media_stop },
    .{ .sdl = .media_eject, .plat = .media_eject },
    .{ .sdl = .media_play_pause, .plat = .media_play_pause },
    .{ .sdl = .media_select, .plat = .media_select },
    .{ .sdl = .ac_new, .plat = .ac_new },
    .{ .sdl = .ac_open, .plat = .ac_open },
    .{ .sdl = .ac_close, .plat = .ac_close },
    .{ .sdl = .ac_exit, .plat = .ac_exit },
    .{ .sdl = .ac_save, .plat = .ac_save },
    .{ .sdl = .ac_print, .plat = .ac_print },
    .{ .sdl = .ac_properties, .plat = .ac_properties },
    .{ .sdl = .ac_search, .plat = .ac_search },
    .{ .sdl = .ac_home, .plat = .ac_home },
    .{ .sdl = .ac_back, .plat = .ac_back },
    .{ .sdl = .ac_forward, .plat = .ac_forward },
    .{ .sdl = .ac_stop, .plat = .ac_stop },
    .{ .sdl = .ac_refresh, .plat = .ac_refresh },
    .{ .sdl = .ac_bookmarks, .plat = .ac_bookmarks },
    .{ .sdl = .soft_left, .plat = .soft_left },
    .{ .sdl = .soft_right, .plat = .soft_right },
    .{ .sdl = .call, .plat = .call },
    .{ .sdl = .end_call, .plat = .end_call },
    .{ .sdl = .left_tab, .plat = .left_tab },
    .{ .sdl = .level5_shift, .plat = .level5_shift },
    .{ .sdl = .multi_key_compose, .plat = .multi_key_compose },
    .{ .sdl = .left_meta, .plat = .left_meta },
    .{ .sdl = .right_meta, .plat = .right_meta },
    .{ .sdl = .left_hyper, .plat = .left_hyper },
    .{ .sdl = .right_hyper, .plat = .right_hyper },
};

fn sdlKeycodeToPlatformKeycode(keycode: ?sdl3.keycode.Keycode) desc.Keycode {
    if (keycode == null) return .unknown;
    inline for (key_pairs) |p| if (p.sdl == keycode.?) return p.plat;

    return .unknown;
}

fn platformKeycodeToSdlKeycode(keycode: desc.Keycode) ?sdl3.keycode.Keycode {
    inline for (key_pairs) |p| if (p.plat == keycode) return p.sdl;

    return null;
}

const MousePair = struct { sdl: sdl3.mouse.Button, plat: desc.MouseButton };
const mouse_pairs = [_]MousePair{
    .{ .sdl = .left, .plat = .left },
    .{ .sdl = .middle, .plat = .middle },
    .{ .sdl = .right, .plat = .right },
    .{ .sdl = .x1, .plat = .side_button_back },
    .{ .sdl = .x2, .plat = .side_button_forward },
};

fn sdlMouseButtonToPlatformMouseButton(button: sdl3.mouse.Button) desc.MouseButton {
    inline for (mouse_pairs) |p| if (p.sdl == button) return p.plat;
    unreachable;
}

fn platformMouseButtonToSdlMouseButton(button: desc.MouseButton) sdl3.mouse.Button {
    inline for (mouse_pairs) |p| if (p.plat == button) return p.sdl;
    unreachable;
}

const GamepadButtonPair = struct { sdl: sdl3.gamepad.Button, plat: desc.GamepadButton };
const gamepad_button_pairs = [_]GamepadButtonPair{
    .{ .sdl = .north, .plat = .north },
    .{ .sdl = .south, .plat = .south },
    .{ .sdl = .east, .plat = .east },
    .{ .sdl = .west, .plat = .west },
    .{ .sdl = .dpad_up, .plat = .dpad_up },
    .{ .sdl = .dpad_down, .plat = .dpad_down },
    .{ .sdl = .dpad_left, .plat = .dpad_left },
    .{ .sdl = .dpad_right, .plat = .dpad_right },
    .{ .sdl = .left_stick, .plat = .left_stick_click },
    .{ .sdl = .right_stick, .plat = .right_stick_click },
    .{ .sdl = .touchpad, .plat = .touchpad_click },
    .{ .sdl = .left_shoulder, .plat = .left_shoulder },
    .{ .sdl = .right_shoulder, .plat = .right_shoulder },
    .{ .sdl = .start, .plat = .start },
    .{ .sdl = .guide, .plat = .guide },
    .{ .sdl = .back, .plat = .select },
    // While a misc button, it's commonly utilized on many controllers,
    // like Share on xbox X/S, Mic/Mute on dualsense, Quick Access on steam controller, etc.
    .{ .sdl = .misc1, .plat = .utility },
    .{ .sdl = .left_paddle1, .plat = .top_left_paddle },
    .{ .sdl = .left_paddle2, .plat = .bottom_left_paddle },
    .{ .sdl = .right_paddle1, .plat = .top_right_paddle },
    .{ .sdl = .right_paddle2, .plat = .bottom_right_paddle },
};

fn sdlGamepadButtonToPlatformGamepadButton(button: sdl3.gamepad.Button) desc.GamepadButton {
    inline for (gamepad_button_pairs) |p| if (p.sdl == button) return p.plat;
    unreachable;
}

fn platformGamepadButtonToSdlGamepadButton(button: desc.GamepadButton) sdl3.gamepad.Button {
    inline for (gamepad_button_pairs) |p| if (p.plat == button) return p.sdl;
    unreachable;
}

const GamepadAxisPair = struct { sdl: sdl3.gamepad.Axis, plat: desc.GamepadAxis };
const gamepad_axis_pairs = [_]GamepadAxisPair{
    .{ .sdl = .left_trigger, .plat = .left_trigger },
    .{ .sdl = .right_trigger, .plat = .right_trigger },
    .{ .sdl = .left_x, .plat = .left_stick_x },
    .{ .sdl = .left_y, .plat = .left_stick_y },
    .{ .sdl = .right_x, .plat = .right_stick_x },
    .{ .sdl = .right_y, .plat = .right_stick_y },
};

fn sdlGamepadAxisToPlatformGamepadAxis(axis: sdl3.gamepad.Axis) desc.GamepadAxis {
    inline for (gamepad_axis_pairs) |p| if (p.sdl == axis) return p.plat;
    unreachable;
}

fn platformGamepadAxisToSdlGamepadAxis(axis: desc.GamepadAxis) sdl3.gamepad.Axis {
    inline for (gamepad_axis_pairs) |p| if (p.plat == axis) return p.sdl;
    unreachable;
}

const gamepad_type_pairs = [_]struct { sdl: sdl3.gamepad.Type, plat: desc.GamepadType }{
    .{ .sdl = .standard, .plat = .generic },
    .{ .sdl = .xbox360, .plat = .xbox_360 },
    .{ .sdl = .xbox_one, .plat = .xbox_one },
    .{ .sdl = .ps3, .plat = .playstation_3 },
    .{ .sdl = .ps4, .plat = .playstation_4 },
    .{ .sdl = .ps5, .plat = .playstation_5 },
    .{ .sdl = .switch_pro, .plat = .nintendo_switch_pro },
    .{ .sdl = .switch_joycon_left, .plat = .nintendo_switch_left_joycon },
    .{ .sdl = .switch_joycon_right, .plat = .nintendo_switch_right_joycon },
    .{ .sdl = .switch_joycon_pair, .plat = .nintendo_switch_joycon_pair },
    .{ .sdl = .gamecube, .plat = .nintendo_gamecube },
};

fn sdlGamepadTypeToPlatformGamepadType(typ: ?sdl3.gamepad.Type) desc.GamepadType {
    if (typ == null) return .generic;
    inline for (gamepad_type_pairs) |p| if (p.sdl == typ.?) return p.plat;
    unreachable;
}

fn platformGamepadTypeToSdlGamepadType(typ: desc.GamepadType) sdl3.gamepad.Type {
    inline for (gamepad_type_pairs) |p| if (p.plat == typ) return p.sdl;
    unreachable;
}

fn windowScale(window_id: ?sdl3.video.WindowId) [2]f32 {
    const id = window_id orelse return .{ 1, 1 };
    const w = sdl3.video.Window.fromId(id) catch return .{ 1, 1 };
    const sx, const sy = w.getSize() catch return .{ 1, 1 };
    return .{ @floatFromInt(sx), @floatFromInt(sy) };
}

fn getTimestamp(event: sdl3.events.Event) u64 {
    return switch (event) {
        inline else => |e| blk: {
            const T = @TypeOf(e);
            if (T == sdl3.events.Common) break :blk e.timestamp;
            if (@hasField(T, "common")) break :blk e.common.timestamp;
            break :blk 0;
        },
    };
}
