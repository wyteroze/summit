// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const zlua = @import("zlua");
const Summit = @import("root").Summit;
const Assets = @import("../../assets/Assets.zig");
const Ecs = @import("../../ecs/Ecs.zig");
const Lua = zlua.Lua;

pub const Lifecycle = enum { init, update, deinit };
pub const Instance = struct {
    asset: Assets.AssetHandle,
    world_id: u8,

    pub fn deinit(self: *Instance) void {
        const runtime = &Summit.singleton().runtime;
        const s = runtime.getScript(self.*) catch return;
        runtime.releaseScript(s);
    }
};

const Script = @This();
asset: Assets.AssetHandle,
state: *Lua,
thread_ref: i32,
ref: i32,
lifecycle_refs: std.enums.EnumArray(Lifecycle, ?i32) = .initFill(null),
event_refs: std.enums.EnumArray(Ecs.EventCallback.Tag, ?i32) = .initFill(null),

/// Returns which events this script implements.
pub fn eventMask(self: *Script) Ecs.EventCallback.Set {
    var mask: Ecs.EventCallback.Set = .empty;
    var it = self.event_refs.iterator();
    while (it.next()) |e| if (e.value.* != null) mask.insert(e.key);
    return mask;
}
