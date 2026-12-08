// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const zlua = @import("zlua");
const core = @import("../../core/core.zig");
const bind = @import("../bind/bind.zig");
const Ecs = @import("../../ecs/Ecs.zig");
const Assets = @import("../../assets/Assets.zig");
const Input = @import("../../input/Input.zig");
const Ui = @import("../../ui/Ui.zig");
const Audio = @import("../../audio/Audio.zig");
const Perf = @import("../../perf/Perf.zig");
const Summit = @import("root").Summit;
pub const Script = @import("Script.zig");

pub const ScriptHandle = struct { id: u64 };

const PerfCategory = Perf.Category("scripting.Runtime");
const Runtime = @This();
state: *zlua.Lua,
binder: bind.Binder(bind.api),
scripts: std.AutoHashMap(u64, Script),
next_script_id: u64 = 0,

pub fn init(alloc: std.mem.Allocator) !Runtime {
    const l: *zlua.Lua = try .init(alloc);
    l.openLibs();

    var binder: bind.Binder(bind.api) = .init(l);
    binder.install();

    return .{
        .state = l,
        .binder = binder,
        .scripts = .init(alloc),
    };
}

pub fn deinit(self: *Runtime) void {
    var iter = self.scripts.valueIterator();
    while (iter.next()) |s| {
        s.deinit();
    }
    self.scripts.deinit();
    self.gcCollect();
    self.state.deinit();
}

pub fn loadScript(self: *Runtime, uri: []const u8) !ScriptHandle {
    const z = PerfCategory.beginZone(@src(), "Load script");
    defer PerfCategory.endZone(z);

    const filesystem = &Summit.singleton().filesystem;
    const src = try filesystem.read(self.allocator(), uri);
    defer self.allocator().free(src);

    const thread = self.state.newThread();
    thread.sandboxThread();

    const thread_ref = self.state.ref(-1);
    errdefer self.state.unref(thread_ref);
    self.state.pop(1);

    const id = self.next_script_id;
    self.next_script_id +%= 1;

    try self.scripts.put(id, try .init(uri, self.state, thread, thread_ref, src, .source, self.binder));

    return .{ .id = id };
}

pub fn getScript(self: *Runtime, handle: ScriptHandle) !*Script {
    return self.scripts.getPtr(handle.id) orelse return error.InvalidId;
}

pub fn instantiateSystem(self: *Runtime, handle: ScriptHandle, world: *Ecs.World) !Ecs.SystemRegistry.SystemHandle {
    const z = PerfCategory.beginZone(@src(), "Instantiate system script");
    defer PerfCategory.endZone(z);
    return (try self.getScript(handle)).instantiateSystem(world);
}

pub fn instantiateEntity(self: *Runtime, handle: ScriptHandle, entity: Ecs.Entity) !void {
    const z = PerfCategory.beginZone(@src(), "Instantiate entity script");
    defer PerfCategory.endZone(z);
    try (try self.getScript(handle)).instantiateEntity(entity);
}

pub fn setGlobal(self: *Runtime, handle: ScriptHandle, name: [:0]const u8, val: anytype) !void {
    const z = PerfCategory.beginZone(@src(), "Set Lua global");
    defer PerfCategory.endZone(z);
    (try self.getScript(handle)).setGlobal(name, val);
}

pub fn callFunction(self: *Runtime, handle: ScriptHandle, name: [:0]const u8, comptime ResultTypes: []const type, args: anytype) !@Tuple(ResultTypes) {
    const z = PerfCategory.beginZone(@src(), "Call Lua function");
    defer PerfCategory.endZone(z);
    return (try self.getScript(handle)).callFunction(name, ResultTypes, args);
}

pub fn allocator(self: Runtime) std.mem.Allocator {
    return self.state.allocator();
}

pub fn gcCollect(self: Runtime) void {
    const z = PerfCategory.beginZone(@src(), "Forced garbage collection cycle");
    defer PerfCategory.endZone(z);
    return self.state.gcCollect();
}

pub fn gcCount(self: Runtime) i32 {
    return self.state.gcCount();
}

pub fn allocationRate(self: Runtime) ?i64 {
    return self.state.allocationRate();
}

pub fn traceback(self: *Runtime) [:0]const u8 {
    const z = PerfCategory.beginZone(@src(), "Generate traceback");
    defer PerfCategory.endZone(z);

    self.state.traceback(self.state, null, 0);
    defer self.state.pop(1);

    return self.state.toString(-1) catch "<failed to get traceback>";
}

pub fn codecs(self: *const Runtime) []const Ecs.Codec {
    return self.binder.codecs;
}
