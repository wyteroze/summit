// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const Platform = @import("../platform/Platform.zig");
const Keycode = Platform.desc.Keycode;
const MouseButton = Platform.desc.MouseButton;
const GamepadButton = Platform.desc.GamepadButton;
const GamepadAxis = Platform.desc.GamepadAxis;
const GamepadCapabilities = Platform.desc.GamepadCapabilities;
const TouchKind = Platform.desc.TouchKind;

pub const max_devices = 16;
// I would be concerned if you had any more.
pub const max_fingers = 20;

pub const InputPhase = enum { pressed, released };
pub const TouchPhase = enum { began, moved, stationary, ended, cancelled };
pub const DeviceKind = enum { keyboard, mouse, gamepad, touch };
pub const GamepadStick = enum {
    left,
    right,

    pub fn axes(self: GamepadStick) [2]GamepadAxis {
        return switch (self) {
            .left => .{ .left_stick_x, .left_stick_y },
            .right => .{ .right_stick_x, .right_stick_y },
        };
    }
};

pub fn ButtonState(comptime E: type) type {
    return struct {
        const Self = @This();
        const Set = std.enums.EnumSet(E);

        /// Currently held
        down: Set = .empty,
        /// Just pressed since the last `beginFrame()`
        pressed: Set = .empty,
        /// Just released since the last `beginFrame()`
        released: Set = .empty,
        /// Presses consumed by UI
        consumed: Set = .empty,
        /// The window ID each button was pressed in
        windows: std.enums.EnumArray(E, u32) = .initFill(0),
        press_time: std.enums.EnumArray(E, u64) = .initFill(0),
        release_time: std.enums.EnumArray(E, u64) = .initFill(0),

        pub fn beginFrame(self: *Self) void {
            self.pressed = .empty;
            self.released = .empty;
        }

        pub fn press(self: *Self, b: E, window: u32, timestamp: u64, consumed: bool) void {
            if (consumed) {
                self.consumed.insert(b);
                return;
            }

            if (!self.down.contains(b)) self.pressed.insert(b);
            self.down.insert(b);
            self.windows.set(b, window);
            self.press_time.set(b, timestamp);
        }

        pub fn release(self: *Self, b: E, timestamp: u64) void {
            if (self.consumed.contains(b)) {
                self.consumed.remove(b);
                return;
            }

            if (!self.down.contains(b)) return;
            self.down.remove(b);
            self.released.insert(b);
            self.release_time.set(b, timestamp);
        }

        pub fn restore(self: *Self, b: E) void {
            if (!self.consumed.contains(b)) self.down.insert(b);
        }

        pub fn releaseAll(self: *Self, timestamp: u64) void {
            var it = self.down.iterator();
            while (it.next()) |b| self.release_time.set(b, timestamp);
            self.released = self.released.unionWith(self.down);
            self.down = .empty;
            self.consumed = .empty;
        }
    };
}

pub const KeyboardState = struct {
    keys: ButtonState(Keycode) = .{},

    pub fn beginFrame(self: *KeyboardState) void {
        self.keys.beginFrame();
    }
};

pub const MouseState = struct {
    buttons: ButtonState(MouseButton) = .{},
    // Accumulated per frame
    delta: [2]f32 = @splat(0),
    scroll: [2]f32 = @splat(0),
    // Relative to window
    pos: [2]f32 = @splat(0),
    window: ?u32 = null,
    last_move_time: u64 = 0,
    last_scroll_time: u64 = 0,

    pub fn beginFrame(self: *MouseState) void {
        self.buttons.beginFrame();
        self.delta = @splat(0);
        self.scroll = @splat(0);
    }

    pub fn move(self: *MouseState, delta: [2]f32, pos: [2]f32, window: u32, timestamp: u64) void {
        self.delta[0] += delta[0];
        self.delta[1] += delta[1];
        self.pos = pos;
        self.window = window;
        self.last_move_time = timestamp;
    }

    pub fn scrolled(self: *MouseState, delta: [2]f32, timestamp: u64) void {
        self.scroll[0] += delta[0];
        self.scroll[1] += delta[1];
        self.last_scroll_time = timestamp;
    }
};

pub const GamepadState = struct {
    buttons: ButtonState(GamepadButton) = .{},
    axes: std.enums.EnumArray(GamepadAxis, f32) = .initFill(0),
    last_axes: std.enums.EnumArray(GamepadAxis, f32) = .initFill(0),
    axis_time: std.enums.EnumArray(GamepadAxis, u64) = .initFill(0),
    capabilities: GamepadCapabilities = .{},

    pub fn beginFrame(self: *GamepadState) void {
        self.buttons.beginFrame();
        self.last_axes = self.axes;
    }

    pub fn setAxis(self: *GamepadState, a: GamepadAxis, value: f32, timestamp: u64) void {
        self.axes.set(a, std.math.clamp(value, -1, 1));
        self.axis_time.set(a, timestamp);
    }

    pub fn axis(self: *const GamepadState, a: GamepadAxis, deadzone: f32) f32 {
        const v = self.axes.get(a);
        const m = @abs(v);
        if (m <= deadzone) return 0;

        return std.math.sign(v) * @min(1, (m - deadzone) / (1 - deadzone));
    }

    // Radial deadzone
    pub fn stick(self: *const GamepadState, s: GamepadStick, deadzone: f32) [2]f32 {
        const ax = s.axes();
        const x = self.axes.get(ax[0]);
        const y = self.axes.get(ax[1]);

        const len = @sqrt(x * x + y * y);
        if (len <= deadzone) return .{ 0, 0 };

        const scaled = @min(1, (len - deadzone) / (1 - deadzone));
        return .{ x / len * scaled, y / len * scaled };
    }

    pub fn axisDelta(self: *const GamepadState, a: GamepadAxis) f32 {
        return self.axes.get(a) - self.last_axes.get(a);
    }

    pub fn axisAbove(self: *const GamepadState, a: GamepadAxis, threshold: f32) bool {
        return self.axes.get(a) >= threshold;
    }
    pub fn axisCrossedUp(self: *const GamepadState, a: GamepadAxis, threshold: f32) bool {
        return self.last_axes.get(a) < threshold and self.axes.get(a) >= threshold;
    }
    pub fn axisCrossedDown(self: *const GamepadState, a: GamepadAxis, threshold: f32) bool {
        return self.last_axes.get(a) >= threshold and self.axes.get(a) < threshold;
    }
};

pub const TouchDevice = struct {
    kind: TouchKind = .direct,
    pub fn beginFrame(_: *TouchDevice) void {}
};

pub const Finger = struct {
    id: u64,
    device: u64,
    kind: TouchKind,
    // 0 for indirect touches
    window: u32,
    // Pos, start, and delta are measured in logical pixels when the `kind` is direct,
    // otherwise normalized 0..1 (or -1..1 for delta)
    pos: [2]f32,
    start: [2]f32,
    delta: [2]f32 = .{ 0, 0 },
    pressure: f32 = 1,
    began: bool = true,
    ended: bool = false,
    cancelled: bool = false,
    consumed: bool = false,
    start_time: u64,
    // Last move/down/up event
    last_time: u64,

    pub fn phase(self: Finger) TouchPhase {
        if (self.cancelled) return .cancelled;
        if (self.ended) return .ended;
        if (self.began) return .began;
        return if (self.delta[0] != 0 or self.delta[1] != 0) .moved else .stationary;
    }
};

pub const Touches = struct {
    fingers: [max_fingers]Finger = undefined,
    len: u8 = 0,

    pub fn beginFrame(self: *Touches) void {
        var w: u8 = 0;
        for (self.fingers[0..self.len]) |f| {
            if (f.ended) continue;
            var keep = f;
            keep.began = false;
            keep.delta = .{ 0, 0 };
            self.fingers[w] = keep;
            w += 1;
        }

        self.len = w;
    }

    fn find(self: *Touches, device: u64, id: u64) ?*Finger {
        for (self.fingers[0..self.len]) |*f| {
            if (f.device == device and f.id == id and !f.ended) return f;
        }

        return null;
    }

    pub fn down(self: *Touches, device: u64, id: u64, kind: TouchKind, window: u32, pos: [2]f32, pressure: f32, timestamp: u64, consumed: bool) void {
        if (self.len == max_fingers) return;
        self.fingers[self.len] = .{
            .id = id,
            .device = device,
            .kind = kind,
            .window = window,
            .pos = pos,
            .start = pos,
            .pressure = pressure,
            .consumed = consumed,
            .start_time = timestamp,
            .last_time = timestamp,
        };

        self.len += 1;
    }

    pub fn move(self: *Touches, device: u64, id: u64, pos: [2]f32, delta: [2]f32, pressure: f32, timestamp: u64) void {
        const f = self.find(device, id) orelse return;
        f.pos = pos;
        f.delta[0] += delta[0];
        f.delta[1] += delta[1];
        f.pressure = pressure;
        f.last_time = timestamp;
    }

    pub fn up(self: *Touches, device: u64, id: u64, timestamp: u64, cancelled: bool) void {
        const f = self.find(device, id) orelse return;
        f.ended = true;
        f.cancelled = cancelled;
        f.last_time = timestamp;
    }

    fn visible(f: Finger, device: ?u64) bool {
        if (f.consumed) return false;
        return if (device) |d| f.device == d else f.kind == .direct;
    }

    pub fn count(self: *Touches, device: ?u64) u8 {
        var n: u8 = 0;
        for (self.fingers[0..self.len]) |f| {
            if (visible(f, device)) n += 1;
        }

        return n;
    }

    pub fn get(self: *Touches, device: ?u64, index: u8) ?Finger {
        var n: u8 = 0;
        for (self.fingers[0..self.len]) |f| {
            if (!visible(f, device)) continue;
            if (n == index) return f;
            n += 1;
        }

        return null;
    }
};

pub fn ButtonEvent(comptime Code: type) type {
    return struct {
        // Seconds because it's easier to work with in Lua.
        timestamp: f64,
        device: u64,
        window: u32 = 0,
        consumed: bool = false,
        code: Code,
        phase: InputPhase,
    };
}

pub const TouchEvent = struct {
    timestamp: f64,
    device: u64,
    window: u32 = 0,
    consumed: bool = false,
    finger: u64,
    phase: TouchPhase,
};

pub fn Slots(comptime State: type) type {
    return struct {
        const Self = @This();

        ids: [max_devices]u64 = undefined,
        states: [max_devices]State = undefined,
        len: u8 = 0,
        any: State = .{},

        pub fn items(self: *Self) []State {
            return self.states[0..self.len];
        }

        pub fn find(self: *Self, id: ?u64) ?*State {
            const wanted = id orelse return &self.any;
            for (self.ids[0..self.len], 0..) |d, i| {
                if (d == wanted) return &self.states[i];
            }

            return null;
        }

        pub fn add(self: *Self, id: u64) !*State {
            if (self.find(id)) |existing| return existing;
            if (self.len == max_devices) return error.TooManyDevices;

            self.ids[self.len] = id;
            self.states[self.len] = .{};
            self.len += 1;
            return &self.states[self.len - 1];
        }

        pub fn remove(self: *Self, id: u64) void {
            for (self.ids[0..self.len], 0..) |d, i| {
                if (d != id) continue;
                self.len -= 1;
                self.ids[i] = self.ids[self.len];
                self.states[i] = self.states[self.len];
                return;
            }
        }

        pub fn beginFrame(self: *Self) void {
            for (self.items()) |*s| s.beginFrame();
            self.any.beginFrame();
        }
    };
}
