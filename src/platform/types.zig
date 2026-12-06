// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

pub const LinuxNativeWindow = struct {
    window_id: u32 = 0,
    display: ?*anyopaque = null,
    wayland_surface: ?*anyopaque = null,
};

pub const NativeWindowHandle = union(enum) {
    generic: *anyopaque,
    linux: LinuxNativeWindow,
};

pub const SurfaceHandle = struct {
    id: u64,
    handle: NativeWindowHandle,
};
pub const AudioStreamHandle = struct { handle: *anyopaque };
pub const AudioDeviceHandle = struct { id: u32 };
