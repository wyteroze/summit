// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
pub const desc = @import("desc.zig");
pub const types = @import("types.zig");
pub const Backend = @import("Backend.zig").Backend;
const signal = @import("../core/signal.zig");

pub const PlatformEvent = signal.Signal(.{desc.PlatformEvent});

const Platform = @This();
backend: Backend,
dispatcher: signal.Dispatcher,
platform_event: PlatformEvent,

pub fn init(self: *Platform, allocator: std.mem.Allocator, b: Backend) !void {
    switch (b) {
        inline else => |bk| bk.init(),
    }

    self.backend = b;
    self.dispatcher = .init(allocator);
    self.platform_event = .init(allocator, &self.dispatcher);
}

pub fn deinit(self: *Platform) void {
    switch (self.backend) {
        inline else => |*b| b.deinit(),
    }
    self.platform_event.deinit();
    self.dispatcher.deinit();
}

pub fn createSurface(self: *Platform, d: desc.SurfaceDesc) !types.SurfaceHandle {
    return switch (self.backend) {
        inline else => |*b| b.createSurface(d),
    };
}

pub fn getSurfacePixelSize(self: *Platform, h: types.SurfaceHandle) ![2]u32 {
    return switch (self.backend) {
        inline else => |*b| b.getSurfacePixelSize(h),
    };
}

pub fn getSurfaceLogicalSize(self: *Platform, h: types.SurfaceHandle) ![2]u32 {
    return switch (self.backend) {
        inline else => |*b| b.getSurfaceLogicalSize(h),
    };
}

pub fn getSurfaceScale(self: *Platform, h: types.SurfaceHandle) !f32 {
    return switch (self.backend) {
        inline else => |*b| try b.getSurfaceScale(h),
    };
}

pub fn setSurfaceSize(self: *Platform, h: types.SurfaceHandle, size: [2]u32) !void {
    return switch (self.backend) {
        inline else => |*b| try b.setSurfaceSize(h, size),
    };
}

pub fn setSurfaceFullscreen(self: *Platform, h: types.SurfaceHandle, enabled: bool) !void {
    switch (self.backend) {
        inline else => |*b| try b.setSurfaceFullscreen(h, enabled),
    }
}

pub fn maximizeSurface(self: *Platform, h: types.SurfaceHandle) !void {
    switch (self.backend) {
        inline else => |*b| try b.maximizeSurface(h),
    }
}

pub fn minimizeSurface(self: *Platform, h: types.SurfaceHandle) !void {
    switch (self.backend) {
        inline else => |*b| try b.minimizeSurface(h),
    }
}

pub fn restoreSurface(self: *Platform, h: types.SurfaceHandle) !void {
    switch (self.backend) {
        inline else => |*b| try b.restoreSurface(h),
    }
}

pub fn getSurfaceFocused(self: *Platform, h: types.SurfaceHandle) !bool {
    return switch (self.backend) {
        inline else => |*b| b.getSurfaceFocused(h),
    };
}

pub fn focusSurface(self: *Platform, h: types.SurfaceHandle) !void {
    switch (self.backend) {
        inline else => |*b| try b.focusSurface(h),
    }
}

pub fn destroySurface(self: *Platform, h: types.SurfaceHandle) void {
    switch (self.backend) {
        inline else => |*b| b.destroySurface(h),
    }
}

pub fn poll(self: *Platform) void {
    self.pumpEvents();
    while (switch (self.backend) {
        inline else => |*b| b.pollEvent(),
    }) |e| {
        self.platform_event.fire(.{e});
    }

    self.dispatcher.flush();
}

pub fn pumpEvents(self: Platform) void {
    switch (self.backend) {
        inline else => |*b| b.pumpEvents(),
    }
}

pub fn getPressedKeys(self: Platform, allocator: std.mem.Allocator) ![]const desc.Keycode {
    return switch (self.backend) {
        inline else => |*b| b.getPressedKeys(allocator),
    };
}

pub fn getKeyboardName(self: Platform, id: u32) ?[]const u8 {
    return switch (self.backend) {
        inline else => |*b| b.getKeyboardName(id),
    };
}

pub fn getMouseName(self: Platform, id: u32) ?[]const u8 {
    return switch (self.backend) {
        inline else => |*b| b.getMouseName(id),
    };
}

pub fn getGamepadName(self: Platform, id: u32) ?[]const u8 {
    return switch (self.backend) {
        inline else => |*b| b.getGamepadName(id),
    };
}

pub fn getGamepadType(self: Platform, id: u32) !desc.GamepadType {
    return switch (self.backend) {
        inline else => |*b| b.getGamepadType(id),
    };
}

pub fn rumbleGamepad(self: Platform, id: u32, low_freq: u16, high_freq: u16, duration_ms: u32) void {
    return switch (self.backend) {
        inline else => |*b| b.rumbleGamepad(id, low_freq, high_freq, duration_ms),
    };
}

pub fn rumbleGamepadTriggers(self: Platform, id: u32, low_freq: u16, high_freq: u16, duration_ms: u32) void {
    return switch (self.backend) {
        inline else => |*b| b.rumbleGamepadTriggers(id, low_freq, high_freq, duration_ms),
    };
}

pub fn deinitGamepad(self: Platform, id: u32) void {
    return switch (self.backend) {
        inline else => |*b| b.deinitGamepad(id),
    };
}

pub fn getTouchName(self: Platform, id: u64) ?[]const u8 {
    return switch (self.backend) {
        inline else => |*b| b.getTouchName(id),
    };
}

pub fn delay(self: Platform, ms: u32) void {
    switch (self.backend) {
        inline else => |*b| b.delay(ms),
    }
}

pub fn setCursorLocked(self: Platform, mode: bool) void {
    switch (self.backend) {
        inline else => |*b| b.setCursorLocked(mode),
    }
}

pub fn getCursorLocked(self: Platform) bool {
    return switch (self.backend) {
        inline else => |*b| b.getCursorLocked(),
    };
}

pub fn setCursorVisible(self: Platform, mode: bool) void {
    switch (self.backend) {
        inline else => |*b| b.setCursorVisible(mode),
    }
}

pub fn getCursorVisible(self: Platform) bool {
    return switch (self.backend) {
        inline else => |*b| b.getCursorVisible(),
    };
}

pub fn getGamepadCapabilities(self: Platform, id: u32) !desc.GamepadCapabilities {
    return switch (self.backend) {
        inline else => |*b| b.getGamepadCapabilities(id),
    };
}

pub fn openAudioDevice(self: Platform, d: desc.AudioSpec) !types.AudioDeviceHandle {
    return switch (self.backend) {
        inline else => |*b| b.openAudioDevice(d),
    };
}

pub fn closeAudioDevice(self: Platform, h: types.AudioDeviceHandle) void {
    return switch (self.backend) {
        inline else => |*b| b.closeAudioDevice(h),
    };
}

pub fn audioDeviceCreateStream(
    self: Platform,
    h: types.AudioDeviceHandle,
    d: desc.AudioSpec,
    comptime Userdata: type,
    comptime callback: ?*const fn (?*Userdata, types.AudioStreamHandle, usize, usize) void,
    user_data: ?*Userdata,
) !types.AudioStreamHandle {
    return switch (self.backend) {
        inline else => |*b| b.audioDeviceCreateStream(h, d, Userdata, callback, user_data),
    };
}

pub fn deinitStream(self: Platform, h: types.AudioStreamHandle) void {
    switch (self.backend) {
        inline else => |*b| b.deinitStream(h),
    }
}

pub fn pauseAudioStream(self: Platform, h: types.AudioStreamHandle) void {
    return switch (self.backend) {
        inline else => |*b| b.pauseAudioStream(h),
    };
}

pub fn resumeAudioStream(self: Platform, h: types.AudioStreamHandle) void {
    return switch (self.backend) {
        inline else => |*b| b.resumeAudioStream(h),
    };
}

pub fn setAudioStreamGain(self: Platform, h: types.AudioStreamHandle, gain: f32) void {
    switch (self.backend) {
        inline else => |*b| b.setAudioStreamGain(h, gain),
    }
}

pub fn getAudioStreamGain(self: Platform, h: types.AudioStreamHandle) f32 {
    return switch (self.backend) {
        inline else => |*b| b.getAudioStreamGain(h),
    };
}

pub fn putAudioStreamData(self: Platform, h: types.AudioStreamHandle, data: []const u8) !void {
    switch (self.backend) {
        inline else => |*b| try b.putAudioStreamData(h, data),
    }
}
