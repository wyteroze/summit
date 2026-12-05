// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const signal = @import("../core/core.zig").signal;
const math = @import("../core/math/math.zig");
const Perf = @import("../perf/Perf.zig");
const Platform = @import("../platform/Platform.zig");
const Ui = @import("../ui/Ui.zig");
const state = @import("state.zig");
const haptics = @import("haptics.zig");

pub const Keycode = Platform.desc.Keycode;
pub const MouseButton = Platform.desc.MouseButton;
pub const GamepadAxis = Platform.desc.GamepadAxis;
pub const GamepadButton = Platform.desc.GamepadButton;
pub const GamepadType = Platform.desc.GamepadType;
pub const GamepadStick = state.GamepadStick;
pub const DeviceKind = state.DeviceKind;
pub const InputPhase = state.InputPhase;
pub const KeyEvent = state.ButtonEvent(Keycode);
pub const MouseEvent = state.ButtonEvent(MouseButton);
pub const GamepadEvent = state.ButtonEvent(GamepadButton);
pub const TouchEvent = state.TouchEvent;
pub const PressedState = enum { just_pressed, just_released, down };
pub const KeyState = struct { key_code: Keycode, state: PressedState };
pub const KeyPress = struct { timestamp: u64, key: Keycode };
pub const CursorMode = enum { normal, hidden, locked };
pub const GamepadCapability = enum { rumble, trigger_rumble, led, gyro, accelerometer };
pub const TouchPhase = state.TouchPhase;
pub const EventFilter = struct {
    // Can't use `EnumSet` with Lua
    kinds: []const DeviceKind = &.{ .keyboard, .mouse, .gamepad, .touch },
    phase: ?state.InputPhase = null,
    device: ?u64 = null,
};
const default_deadzone = 0.05;

const PerfCategory = Perf.Category("Input");
const Input = @This();
allocator: std.mem.Allocator,
platform: *Platform,
ui: *Ui,
platform_event_con: signal.Connection,

// Some id values are u32 while others are u64,
// `Slots` just uses u64 which can fit all of those.
keyboards: state.Slots(state.KeyboardState) = .{},
mice: state.Slots(state.MouseState) = .{},
gamepads: state.Slots(state.GamepadState) = .{},
touch_devices: state.Slots(state.TouchDevice) = .{},
touches: state.Touches = .{},
key_events: std.ArrayList(KeyEvent) = .empty,
mouse_events: std.ArrayList(MouseEvent) = .empty,
gamepad_events: std.ArrayList(GamepadEvent) = .empty,
touch_events: std.ArrayList(TouchEvent) = .empty,

focused_window: ?u32 = null,
last_keyboard: ?u64 = null,
last_gamepad: ?u64 = null,
cursor_mode: CursorMode = .normal,

pub fn init(self: *Input, allocator: std.mem.Allocator, platform: *Platform, ui: *Ui) !void {
    self.* = .{ .allocator = allocator, .platform = platform, .ui = ui, .platform_event_con = undefined };
    self.platform_event_con = try platform.platform_event.connect(onPlatformEvent, self);
}

// TODO: There's a weird bug where gamepad rumble doesn't stop when you close the engine.
// I'm doing this on mac (27.2) with a series X controller, and this deinit function basically
// does nothing though I've kept it just in case. If I call `rumble()` with zeroes from Lua, it works though?
// I've tried changing SDL flags and updating my controller's firmware but nothing has fixed it.
pub fn deinit(self: *Input) void {
    self.key_events.deinit(self.allocator);
    self.mouse_events.deinit(self.allocator);
    self.gamepad_events.deinit(self.allocator);
    self.touch_events.deinit(self.allocator);

    const gamepads = self.getDevices(.gamepad);
    for (gamepads) |id| self.rumble(0, 0, null, 0, id);
    self.platform.pumpEvents();
    // wait for controller to get our commands
    self.platform.delay(50);

    for (gamepads) |id| self.platform.deinitGamepad(@intCast(id));
}

pub fn beginFrame(self: *Input) void {
    self.key_events.clearRetainingCapacity();
    self.mouse_events.clearRetainingCapacity();
    self.gamepad_events.clearRetainingCapacity();
    self.touch_events.clearRetainingCapacity();
    self.gamepads.beginFrame();
    self.touch_devices.beginFrame();
    self.touches.beginFrame();
    self.keyboards.beginFrame();
    self.mice.beginFrame();
}

fn onPlatformEvent(self: *Input, evt: Platform.desc.PlatformEvent) void {
    switch (evt.info) {
        // Keyboards
        .keyboard_connected => |e| {
            _ = self.keyboards.add(e.id) catch {
                std.log.warn("Too many keyboards connected, ignoring id {d}", .{e.id});
                return;
            };
        },
        .keyboard_disconnected => |e| {
            if (self.keyboards.find(e.id)) |kb| {
                var held = kb.keys.down.iterator();
                while (held.next()) |k| self.buttonReleased(&self.keyboards, "keys", e.id, k, evt.timestamp);
            }
            self.keyboards.remove(e.id);
            if (self.last_keyboard == e.id) self.last_keyboard = null;
        },
        .keyboard_key_down => |e| {
            if (e.repeat) return;
            self.buttonPressed(&self.keyboards, "keys", e.keyboard_id, e.keycode, e.window_id, evt.timestamp, false);
            self.last_keyboard = e.keyboard_id;
        },
        .keyboard_key_up => |e| {
            self.buttonReleased(&self.keyboards, "keys", e.keyboard_id, e.keycode, evt.timestamp);
        },

        // Mice
        .mouse_connected => |e| {
            _ = self.mice.add(e.id) catch {
                std.log.warn("Too many mice connected, ignoring id {d}", .{e.id});
                return;
            };
        },
        .mouse_disconnected => |e| {
            if (self.mice.find(e.id)) |ms| {
                var held = ms.buttons.down.iterator();
                while (held.next()) |b| self.buttonReleased(&self.mice, "buttons", e.id, b, evt.timestamp);
            }
            self.mice.remove(e.id);
        },
        .mouse_button_down => |e| {
            const pos = (self.mice.find(e.mouse_id) orelse &self.mice.any).pos;
            const consumed = self.ui.pointerPressed(e.window_id, .fromArr(pos));
            self.buttonPressed(&self.mice, "buttons", e.mouse_id, e.button, e.window_id, evt.timestamp, consumed);
        },
        .mouse_button_up => |e| {
            const pos = (self.mice.find(e.mouse_id) orelse &self.mice.any).pos;
            _ = self.ui.pointerReleased(e.window_id, .fromArr(pos));
            self.buttonReleased(&self.mice, "buttons", e.mouse_id, e.button, evt.timestamp);
        },
        .mouse_moved => |e| {
            if (self.mice.find(e.mouse_id)) |ms| ms.move(e.delta, e.position, e.window_id, evt.timestamp);
            self.mice.any.move(e.delta, e.position, e.window_id, evt.timestamp);
            _ = self.ui.pointerMoved(e.window_id, .fromArr(e.position));
        },
        .mouse_scrolled => |e| {
            if (self.mice.find(e.mouse_id)) |ms| ms.scrolled(e.delta, evt.timestamp);
            self.mice.any.scrolled(e.delta, evt.timestamp);
        },

        // Gamepad
        .gamepad_connected => |e| {
            const pad = self.gamepads.add(e.id) catch {
                std.log.warn("Too many gamepads connected, ignoring id {d}", .{e.id});
                return;
            };
            pad.capabilities = self.platform.getGamepadCapabilities(e.id) catch .{};
        },
        .gamepad_disconnected => |e| {
            if (self.gamepads.find(e.id)) |pad| {
                var held = pad.buttons.down.iterator();
                while (held.next()) |b| self.buttonReleased(&self.gamepads, "buttons", e.id, b, evt.timestamp);
            }
            self.gamepads.remove(e.id);
            self.refreshAxes();
            if (self.last_gamepad == e.id) self.last_gamepad = null;
        },
        .gamepad_button_down => |e| {
            self.buttonPressed(&self.gamepads, "buttons", e.gamepad_id, e.button, self.focused_window orelse 0, evt.timestamp, false);
            self.last_gamepad = e.gamepad_id;
        },
        .gamepad_button_up => |e| {
            self.buttonReleased(&self.gamepads, "buttons", e.gamepad_id, e.button, evt.timestamp);
        },
        .gamepad_axis_changed => |e| {
            const pad = self.gamepads.find(e.gamepad_id) orelse return;
            const v = @as(f32, @floatFromInt(e.value)) / std.math.maxInt(i16);
            pad.setAxis(e.axis, v, evt.timestamp);
            self.refreshAxes();
            self.last_gamepad = e.gamepad_id;
        },

        // Touch
        .touch_down => |e| {
            const d = self.touch_devices.add(e.touch_id) catch return;
            d.kind = e.kind;

            const pos: [2]f32 = .{ e.x, e.y };
            const consumed = d.kind == .direct and self.ui.pointerPressed(e.window_id, .fromArr(pos));
            const window = if (d.kind == .direct) e.window_id else 0;
            self.touches.down(e.touch_id, e.finger_id, d.kind, window, pos, e.pressure, evt.timestamp, consumed);
            self.pushTouch(e.touch_id, e.finger_id, window, evt.timestamp, consumed, .began);
        },
        .touch_motion => |e| {
            self.touches.move(e.touch_id, e.finger_id, .{ e.x, e.y }, .{ e.dx, e.dy }, e.pressure, evt.timestamp);
            self.pushTouch(e.touch_id, e.finger_id, 0, evt.timestamp, false, .moved);
        },
        .touch_up => |e| {
            self.touches.up(e.touch_id, e.finger_id, evt.timestamp, false);
            self.pushTouch(e.touch_id, e.finger_id, 0, evt.timestamp, false, .ended);
        },
        .touch_canceled => |e| {
            self.touches.up(e.touch_id, e.finger_id, evt.timestamp, true);
            self.pushTouch(e.touch_id, e.finger_id, 0, evt.timestamp, false, .cancelled);
        },

        // Focus
        .surface_focus_gained => |id| {
            self.focused_window = id;
            self.syncKeys(evt.timestamp);
        },
        .surface_focus_lost => |id| {
            if (self.focused_window != id) return;
            self.focused_window = null;
            self.clearKeys(evt.timestamp);
        },
        else => {},
    }
}

fn buttonPressed(self: *Input, slots: anytype, comptime field: []const u8, id: u64, b: anytype, window: u32, timestamp: u64, consumed: bool) void {
    if (slots.find(id)) |s| @field(s, field).press(b, window, timestamp, consumed);
    @field(&slots.any, field).press(b, window, timestamp, consumed);

    self.push(id, window, timestamp, consumed, b, .pressed);
}

fn buttonReleased(self: *Input, slots: anytype, comptime field: []const u8, id: u64, b: anytype, timestamp: u64) void {
    const was_down = if (slots.find(id)) |s| @field(s, field).down.contains(b) else false;

    if (slots.find(id)) |s| @field(s, field).release(b, timestamp);
    if (was_down) self.push(id, 0, timestamp, false, b, .released);

    for (slots.items()) |*s| {
        if (@field(s, field).down.contains(b)) return;
    }
    @field(&slots.any, field).release(b, timestamp);
}

fn syncKeys(self: *Input, timestamp: u64) void {
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();

    const keys = self.platform.getPressedKeys(arena.allocator()) catch return;
    var down: std.enums.EnumSet(Keycode) = .empty;
    for (keys) |k| down.insert(k);

    var old = self.keyboards.any.keys.down.differenceWith(down).iterator();
    while (old.next()) |k| {
        for (self.keyboards.items()) |*s| s.keys.release(k, timestamp);
        self.keyboards.any.keys.release(k, timestamp);
    }

    var missed = down.differenceWith(self.keyboards.any.keys.down).iterator();
    while (missed.next()) |k| {
        if (self.keyboards.find(self.last_keyboard)) |s| s.keys.restore(k);
        self.keyboards.any.keys.restore(k);
    }
}

fn clearKeys(self: *Input, timestamp: u64) void {
    for (self.keyboards.ids[0..self.keyboards.len]) |id| {
        const kb = self.keyboards.find(id) orelse continue;
        var held = kb.keys.down.iterator();
        while (held.next()) |k| self.buttonReleased(&self.keyboards, "keys", id, k, timestamp);
    }

    for (self.mice.ids[0..self.mice.len]) |id| {
        const ms = self.mice.find(id) orelse continue;
        var held = ms.buttons.down.iterator();
        while (held.next()) |b| self.buttonReleased(&self.mice, "buttons", id, b, timestamp);
    }
}

fn refreshAxes(self: *Input) void {
    const any = &self.gamepads.any;
    inline for (.{ GamepadStick.left, GamepadStick.right }) |s| {
        const ax = s.axes();
        var best: [2]f32 = .{ 0, 0 };
        var best_len: f32 = 0;
        for (self.gamepads.items()) |*pad| {
            const x = pad.axes.get(ax[0]);
            const y = pad.axes.get(ax[1]);
            const len = x * x + y * y;
            if (len > best_len) {
                best_len = len;
                best = .{ x, y };
            }
        }
        any.axes.set(ax[0], best[0]);
        any.axes.set(ax[1], best[1]);
    }

    inline for (.{ GamepadAxis.left_trigger, GamepadAxis.right_trigger }) |t| {
        var best: f32 = 0;
        for (self.gamepads.items()) |*pad| best = @max(best, pad.axes.get(t));
        any.axes.set(t, best);
    }
}

fn getEventList(self: *Input, comptime B: type) *std.ArrayList(state.ButtonEvent(B)) {
    return switch (B) {
        Keycode => &self.key_events,
        MouseButton => &self.mouse_events,
        GamepadButton => &self.gamepad_events,
        else => @compileError("unsupported button type: " ++ @typeName(B)),
    };
}

fn push(self: *Input, device: u64, window: u32, timestamp: u64, consumed: bool, b: anytype, phase: InputPhase) void {
    self.getEventList(@TypeOf(b)).append(self.allocator, .{
        .timestamp = nsToS(timestamp),
        .device = device,
        .window = window,
        .consumed = consumed,
        .code = b,
        .phase = phase,
    }) catch std.log.warn("Input event log full, dropping event", .{});
}

fn pushTouch(self: *Input, device: u64, finger: u64, window: u32, timestamp: u64, consumed: bool, phase: TouchPhase) void {
    self.touch_events.append(self.allocator, .{
        .timestamp = nsToS(timestamp),
        .device = device,
        .window = window,
        .consumed = consumed,
        .finger = finger,
        .phase = phase,
    }) catch std.log.warn("Input event log full, dropping event", .{});
}

// Keyboard API

pub fn isKeyDown(self: *Input, key: Keycode, keyboard: ?u64) bool {
    const kb = self.keyboards.find(keyboard) orelse return false;
    return kb.keys.down.contains(key);
}

pub fn wasKeyPressed(self: *Input, key: Keycode, keyboard: ?u64) bool {
    const kb = self.keyboards.find(keyboard) orelse return false;
    return kb.keys.pressed.contains(key);
}

pub fn wasKeyReleased(self: *Input, key: Keycode, keyboard: ?u64) bool {
    const kb = self.keyboards.find(keyboard) orelse return false;
    return kb.keys.released.contains(key);
}

pub fn getKeyAxis(self: *Input, positive: Keycode, negative: Keycode, keyboard: ?u64) f32 {
    const pos: f32 = if (self.isKeyDown(positive, keyboard)) 1.0 else 0.0;
    const neg: f32 = if (self.isKeyDown(negative, keyboard)) 1.0 else 0.0;
    return pos - neg;
}

// Mouse

pub fn isMouseButtonDown(self: *Input, button: MouseButton, mouse: ?u64) bool {
    const ms = self.mice.find(mouse) orelse return false;
    return ms.buttons.down.contains(button);
}

pub fn wasMouseButtonPressed(self: *Input, button: MouseButton, mouse: ?u64) bool {
    const ms = self.mice.find(mouse) orelse return false;
    return ms.buttons.pressed.contains(button);
}

pub fn wasMouseButtonReleased(self: *Input, button: MouseButton, mouse: ?u64) bool {
    const ms = self.mice.find(mouse) orelse return false;
    return ms.buttons.released.contains(button);
}

pub fn getMouseDelta(self: *Input, mouse: ?u64) struct { f32, f32 } {
    const ms = self.mice.find(mouse) orelse return .{ 0, 0 };
    return .{ ms.delta[0], ms.delta[1] };
}

pub fn getMousePosition(self: *Input, mouse: ?u64) struct { f32, f32 } {
    const ms = self.mice.find(mouse) orelse return .{ 0, 0 };
    return .{ ms.pos[0], ms.pos[1] };
}

pub fn getScrollDelta(self: *Input, mouse: ?u64) struct { f32, f32 } {
    const ms = self.mice.find(mouse) orelse return .{ 0, 0 };
    return .{ ms.scroll[0], ms.scroll[1] };
}

// Cursor

pub fn setCursorMode(self: *Input, mode: CursorMode) void {
    self.cursor_mode = mode;

    switch (mode) {
        .normal => {
            self.platform.setCursorVisible(true);
            self.platform.setCursorLocked(false);
        },
        .hidden => {
            self.platform.setCursorVisible(false);
            self.platform.setCursorLocked(false);
        },
        .locked => {
            self.platform.setCursorVisible(false);
            self.platform.setCursorLocked(true);
        },
    }
}

pub fn getCursorMode(self: *Input) CursorMode {
    return self.cursor_mode;
}

// Gamepad

pub fn getGamepadAxis(self: *Input, axis: GamepadAxis, deadzone: ?f32, gamepad: ?u64) f32 {
    const gp = self.gamepads.find(gamepad) orelse return 0;
    return gp.axis(axis, deadzone orelse default_deadzone);
}

pub fn getGamepadAxisDelta(self: *Input, axis: GamepadAxis, gamepad: ?u64) f32 {
    const gp = self.gamepads.find(gamepad) orelse return 0;
    return gp.axisDelta(axis);
}

pub fn getGamepadStick(self: *Input, stick: GamepadStick, deadzone: ?f32, gamepad: ?u64) struct { f32, f32 } {
    const gp = self.gamepads.find(gamepad) orelse return .{ 0, 0 };
    const stk = gp.stick(stick, deadzone orelse default_deadzone);
    return .{ stk[0], stk[1] };
}

// Touch

pub fn getTouchCount(self: *Input, device: ?u64) u8 {
    return self.touches.count(device);
}

pub fn getTouch(self: *Input, index: u8, device: ?u64) struct { u64, f32, f32, TouchPhase, f32, f32, f32 } {
    const touch = self.touches.get(device, index) orelse return .{ 0, 0, 0, .ended, 0, 0, 0 };
    return .{ touch.id, touch.pos[0], touch.pos[1], touch.phase(), touch.delta[0], touch.delta[1], touch.pressure };
}

// Devices

pub fn getDevices(self: *Input, kind: DeviceKind) []u64 {
    return switch (kind) {
        .keyboard => self.keyboards.ids[0..self.keyboards.len],
        .mouse => self.mice.ids[0..self.mice.len],
        .gamepad => self.gamepads.ids[0..self.gamepads.len],
        .touch => self.touch_devices.ids[0..self.touch_devices.len],
    };
}

pub fn getDeviceName(self: *Input, kind: DeviceKind, id: u64) ?[]const u8 {
    return switch (kind) {
        .keyboard => self.platform.getKeyboardName(@intCast(id)),
        .mouse => self.platform.getMouseName(@intCast(id)),
        .gamepad => self.platform.getGamepadName(@intCast(id)),
        .touch => self.platform.getTouchName(id),
    };
}

pub fn getGamepadType(self: *Input, id: u64) !GamepadType {
    return self.platform.getGamepadType(@intCast(id));
}

pub fn getGamepadButtonName(self: *Input, button: GamepadButton, id: u64) ?[]const u8 {
    return button.nameForGamepadType(self.getGamepadType(id) catch return null);
}

pub fn gamepadHasCapability(self: *Input, id: u64, capability: GamepadCapability) !bool {
    const gp = self.gamepads.find(id) orelse return error.InvalidId;
    return switch (capability) {
        inline else => |c| @field(gp.capabilities, @tagName(c)),
    };
}

// Haptics/rumble

pub fn rumble(self: *Input, intensity: f32, duration: f32, position: ?math.Vec3, radius: f32, gamepad: ?u64) void {
    const id = gamepad orelse self.last_gamepad orelse return;
    const amount = std.math.clamp(intensity, 0, 1);
    const dur_ms: u32 = @intFromFloat(duration * std.time.ms_per_s);
    const levels = haptics.weights((position orelse math.Vec3.zero).arr(), radius, amount);
    const levels_u16 = haptics.motorLevelsToU16(levels);

    self.platform.rumbleGamepad(@intCast(id), levels_u16[0], levels_u16[1], dur_ms);
    self.platform.rumbleGamepadTriggers(@intCast(id), levels_u16[2], levels_u16[3], dur_ms);
}

// Events (only way to get timestamps for inputs)

fn filterEvents(list: anytype, device: ?u64, allocator: std.mem.Allocator) ![]std.meta.Elem(@TypeOf(list.items)) {
    const T = std.meta.Elem(@TypeOf(list.items));
    var out: std.ArrayList(T) = .empty;
    errdefer out.deinit(allocator);

    for (list.items) |e| {
        if (device) |d| if (e.device != d) continue;
        try out.append(allocator, e);
    }
    return out.toOwnedSlice(allocator);
}

pub fn getKeyboardEvents(self: *Input, keyboard: ?u64, allocator: std.mem.Allocator) ![]KeyEvent {
    return filterEvents(self.key_events, keyboard, allocator);
}
pub fn getMouseEvents(self: *Input, mouse: ?u64, allocator: std.mem.Allocator) ![]MouseEvent {
    return filterEvents(self.mouse_events, mouse, allocator);
}
pub fn getGamepadEvents(self: *Input, gamepad: ?u64, allocator: std.mem.Allocator) ![]GamepadEvent {
    return filterEvents(self.gamepad_events, gamepad, allocator);
}
pub fn getTouchEvents(self: *Input, device: ?u64, allocator: std.mem.Allocator) ![]TouchEvent {
    return filterEvents(self.touch_events, device, allocator);
}

fn nsToS(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
}

const bind = @import("../scripting/bind/bind.zig");
pub const api = bind.module("input", .{
    .kind = .{ .singleton = Input },
    .members = &.{
        bind.func("isKeyDown", isKeyDown).doc(.{
            .since = "0.1.0",
            .summary = "Returns if the given key is currently down",
            .params = &.{
                .{ .name = "key", .doc = "The key to be checked" },
                .{ .name = "keyboard", .doc = "If provided, checks that the key is down on the given keyboard ID. Otherwise, checks if it's down on any keyboard." },
            },
        }),
        bind.func("wasKeyPressed", wasKeyPressed).doc(.{
            .since = "0.1.0",
            .summary = "Returns if the given key was pressed this frame.",
            .params = &.{
                .{ .name = "key", .doc = "The key to be checked" },
                .{ .name = "keyboard", .doc = "If provided, checks that the key was pressed on the given keyboard ID (or returns false if the ID is invalid). Otherwise, checks if it was pressed on any keyboard." },
            },
        }),
        bind.func("wasKeyReleased", wasKeyReleased).doc(.{
            .since = "0.1.0",
            .summary = "Returns if the given key was released this frame.",
            .params = &.{
                .{ .name = "key", .doc = "The key to be checked" },
                .{ .name = "keyboard", .doc = "If provided, checks that the key was released on the given keyboard ID (or returns false if the ID is invalid). Otherwise, checks if it was released on any keyboard." },
            },
        }),
        bind.func("getKeyAxis", getKeyAxis).doc(.{
            .since = "0.1.0",
            .summary = "Helper that returns a number that's 1 if only `positive` is pressed, -1 if only `negative` is pressed, or 0 if both are pressed.",
            .body =
            \\Helper that returns a number that's 1 if only `positive` is pressed, -1 if only `negative` is pressed, or 0 if both are pressed.
            \\The function is essentially identical to this Lua snippet:
            \\```
            \\return (if keyDown(positive) then 1 else 0) - (if keyDown(negative) then 1 else 0)
            \\```
            \\
            \\You might want functionality like this when, for example, determining the movement axis of a character.
            \\Instead of having to write all of the functionality yourself, you could write something like `Vec2.new(getKeyAxis("d", "a"), getKeyAxis("w", "s"))` 
            ,
            .params = &.{
                .{ .name = "positive", .doc = "Returns 1 if this key is pressed, or 0 if `negative` is also pressed." },
                .{ .name = "negative", .doc = "Returns -1 if this key is pressed, or 0 if `positive` is also pressed." },
                .{ .name = "keyboard", .doc = "If provided, checks that the keys are down on the given keyboard ID (or returns 0 if the ID is invalid). Otherwise, checks if they're pressed on any keyboard." },
            },
        }),
        bind.func("getMouseDelta", getMouseDelta).doc(.{
            .since = "0.1.0",
            .summary = "Returns how much the mouse has moved this frame.",
            .params = &.{
                .{ .name = "mouse", .doc = "If provided, returns the delta of the given mouse ID (or `0, 0` if the ID is invalid). Otherwise, returns the delta of the last moved mouse." },
            },
            .returns_luau = "(x: number, y: number)",
        }),
        bind.func("getMousePosition", getMousePosition).doc(.{
            .since = "0.1.0",
            .summary = "Returns the mouse's position.",
            .params = &.{
                .{ .name = "mouse", .doc = "If provided, returns the position of the given mouse ID (or `0, 0` if the ID is invalid). Otherwise, returns the position of the last moved mouse." },
            },
            .returns_luau = "(x: number, y: number)",
        }),
        bind.func("isMouseButtonDown", isMouseButtonDown).doc(.{
            .since = "0.1.0",
            .summary = "Returns if the given mouse button is currently down",
            .params = &.{
                .{ .name = "button", .doc = "The button to be checked" },
                .{ .name = "mouse", .doc = "If provided, checks that the button is down on the given mouse ID. Otherwise, checks if it's down on any mouse." },
            },
        }),
        bind.func("wasMouseButtonPressed", wasMouseButtonPressed).doc(.{
            .since = "0.1.0",
            .summary = "Returns if the given mouse button was pressed this frame.",
            .params = &.{
                .{ .name = "button", .doc = "The button to be checked" },
                .{ .name = "mouse", .doc = "If provided, checks that the button is down on the given mouse ID. Otherwise, checks if it's down on any mouse." },
            },
        }),
        bind.func("wasMouseButtonReleased", wasMouseButtonReleased).doc(.{
            .since = "0.1.0",
            .summary = "Returns if the given mouse button was released this frame.",
            .params = &.{
                .{ .name = "button", .doc = "The button to be checked" },
                .{ .name = "mouse", .doc = "If provided, checks that the button is down on the given mouse ID. Otherwise, checks if it's down on any mouse." },
            },
        }),
        bind.func("getScrollDelta", getScrollDelta).doc(.{
            .since = "0.1.0",
            .summary = "Returns how much the mouse has scrolled this frame.",
            .params = &.{
                .{ .name = "mouse", .doc = "If provided, returns the scroll delta of the given mouse ID (or `0, 0` if the ID is invalid). Otherwise, returns the scroll delta of the last moved mouse." },
            },
            .returns_luau = "(x: number, y: number)",
        }),
        bind.func("setCursorMode", setCursorMode).doc(.{
            .since = "0.1.0",
            .summary = "Sets the cursor's mode.",
            .body = "Sets the cursor's mode. This has no effect when a cursor isn't being used other than updating what `getCursorMode()` returns.",
            .params = &.{.{ .name = "mode" }},
        }),
        bind.func("getCursorMode", getCursorMode).doc(.{
            .since = "0.1.0",
            .summary = "Gets the cursor's mode.",
        }),
        bind.func("getGamepadAxis", getGamepadAxis).doc(.{
            .since = "0.1.0",
            .summary = "Returns the value of a gamepad axis, ranging from 0-1.",
            .body = "Returns the value of a gamepad axis, ranging from 0-1. An example of a gamepad axis is the left or right triggers, or the X and Y axes of a joystick.",
            .params = &.{
                .{ .name = "axis", .doc = "The axis to return the value of" },
                .{ .name = "deadzone", .doc = "The deadzone to apply to the axis value. If below the value, the function returns zero." },
                .{ .name = "gamepad", .doc = "The gamepad ID to check the axis on. Providing no ID will return the axis on the last gamepad that was interacted with." },
            },
        }),
        bind.func("getGamepadAxisDelta", getGamepadAxisDelta).doc(.{
            .since = "0.1.0",
            .summary = "Returns how much the given gamepad axis has changed this frame.",
            .params = &.{
                .{ .name = "axis", .doc = "The axis to return the value of" },
                .{ .name = "gamepad", .doc = "The gamepad ID to check the axis on. Providing no ID will return the axis on the last gamepad that was interacted with." },
            },
        }),
        bind.func("getGamepadStick", getGamepadStick).doc(.{
            .since = "0.1.0",
            .summary = "Returns the value of a gamepad stick, ranging from 0-1 on both axes.",
            .body =
            \\Returns the value of a gamepad stick, ranging from 0-1 on both axes. Unlike retrieving the axis data from `getGamepadAxis()` directly, this uses radial deadzone instead of axis deadzone.
            ,
            .params = &.{
                .{ .name = "stick", .doc = "The stick to return the value of" },
                .{ .name = "deadzone", .doc = "The deadzone to apply to the stick value. If below the value, the function returns zero." },
                .{ .name = "gamepad", .doc = "The gamepad ID to check the stick on. Providing no ID will return the stick on the last gamepad that was interacted with." },
            },
        }),
        bind.func("getTouchCount", getTouchCount).doc(.{
            .since = "0.1.0",
            .summary = "Returns the number of touches that are currently active.",
        }),
        bind.func("getTouch", getTouch).doc(.{
            .since = "0.1.0",
            .summary = "Returns information about an active touch.",
            .returns =
            \\| | |
            \\| --- | --- |
            \\| `id` | The touch ID. This ID is only ever used once. |
            \\| `x` | The X axis of the touch position. If this touch is on a touchscreen, it's measured in logical pixels relative to the window. If not, it ranges from 0-1. |
            \\| `y` | The Y axis of the touch position. If this touch is on a touchscreen, it's measured in logical pixels relative to the window. If not, it ranges from 0-1. |
            \\| `phase` | The current phase of this touch. |
            \\| `xDelta` | How much the X axis of this touch position changed this frame. If this touch is on a touchscreen, it's measured in logical pixels. If not, it ranges from -1-1. |
            \\| `yDelta` | How much the Y axis of this touch position changed this frame. If this touch is on a touchscreen, it's measured in logical pixels. If not, it ranges from -1-1. |
            \\| `pressure` | The pressure of this touch, which ranges from 0-1. |
            ,
            .returns_luau = "(id: number, x: number, y: number, phase: TouchPhase, xDelta: number, yDelta: number, pressure: number)",
        }),
        bind.func("getDevices", getDevices).doc(.{
            .since = "0.1.0",
            .summary = "Returns the IDs of all connected devices of a type.",
            .body = "Returns the IDs of all connected devices of a type. When `\"touch\"` is passed, it returns the currently active touches' IDs, not connected touch devices.",
            .params = &.{
                .{ .name = "kind" },
            },
        }),
        bind.func("getDeviceName", getDeviceName).doc(.{
            .since = "0.1.0",
            .summary = "Returns the name of a device or nil if it doesn't have one.",
            .body = "Returns the name of a device or nil if it doesn't have one. It isn't a user-customized name, rather the name is provided by the device/OS.",
            .params = &.{
                .{ .name = "kind", .doc = "The device kind that the ID corresponds to" },
                .{ .name = "id", .doc = "The ID of the device" },
            },
        }),
        bind.func("getGamepadType", getGamepadType).doc(.{
            .since = "0.1.0",
            .summary = "Returns the type/family of a gamepad.",
            .body = "Returns the type/family of a gamepad. This is determined from its button layout, so third-party gamepads are treated the same as first-party ones.",
            .params = &.{
                .{ .name = "id", .doc = "The ID of the gamepad" },
            },
        }),
        bind.func("getGamepadButtonName", getGamepadButtonName).doc(.{
            .since = "0.1.0",
            .summary = "Returns the name of a button on a gamepad.",
            .body = "Returns the name of a button on a gamepad. This is based on `getGamepadType()`.",
            .params = &.{
                .{ .name = "button", .doc = "The button to get the name of" },
                .{ .name = "id", .doc = "The ID of the gamepad." },
            },
        }),
        bind.func("gamepadHasCapability", gamepadHasCapability).doc(.{
            .since = "0.1.0",
            .summary = "Returns if the given gamepad has a capability",
            .params = &.{
                .{ .name = "id", .doc = "The ID of the gamepad." },
                .{ .name = "capability", .doc = "The capability to check" },
            },
        }),
        bind.func("rumble", rumble).doc(.{
            .since = "0.1.0",
            .summary = "Applies rumble to a gamepad.",
            .body =
            \\Applies rumble to a gamepad. Because rumble capabilities are inconsistent across gamepads (e.g. trigger rumble),
            \\the `position` and `radius` given are used to determine what motors to rumble, and how intensely.
            \\When `position` and `radius` are not provided, the rumble applies to all available motors.
            \\
            \\The left and right rumble motors are positioned at `(-1, -0.3, 0)` and `(1, -0.3, 0)` respectively,
            \\while trigger motors are located at `(-0.5, 0.5, 1)` and `(0.5, 0.5, 1)`. 
            \\
            \\To stop all rumble, provide an intensity of `0` with a duration greater than `0`.
            ,
            .params = &.{
                .{ .name = "intensity", .doc = "The intensity of the rumble, ranging between 0-1." },
                .{ .name = "duration", .doc = "The duration to rumble the gamepad in seconds." },
                .{ .name = "position", .doc = "Position of the rumble relative to the controller." },
                .{ .name = "radius", .doc = "The radius of the rumble." },
                .{ .name = "gamepad", .doc = "If provided, the ID of the gamepad to rumble. Otherwise, rumbles the last used gamepad." },
            },
        }),
        bind.func("getKeyboardEvents", getKeyboardEvents).doc(.{
            .since = "0.1.0",
            .summary = "Returns a list of keyboard key events that occurred this frame.",
        }),
        bind.func("getMouseEvents", getMouseEvents).doc(.{
            .since = "0.1.0",
            .summary = "Returns a list of mouse button events that occurred this frame.",
        }),
        bind.func("getGamepadEvents", getGamepadEvents).doc(.{
            .since = "0.1.0",
            .summary = "Returns a list of gamepad button events that occurred this frame.",
        }),
        bind.func("getTouchEvents", getTouchEvents).doc(.{
            .since = "0.1.0",
            .summary = "Returns a list of touch events that occurred this frame.",
        }),
    },
}).doc(.{
    .since = "0.1.0",
    .summary = "Module that provides functionality for capturing and controlling user input from keyboards, mice, gamepads, and touch devices.",
    .body =
    \\The input module provides functionality for capturing and controlling user input from keyboards, mice, gamepads, and touch devices.
    \\
    \\Most functions take an optional device ID. When it's omitted, the function considers input from **all** devices of that kind, so you don't have to care which keyboard or mouse something came from. 
    \\Device IDs come from `getDevices`, or the `device` field of input events. Note that they are specific per-device, so gamepad ID 1 is different from mouse ID 1.
    ,
});
