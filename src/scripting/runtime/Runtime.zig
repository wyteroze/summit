// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const zlua = @import("zlua");
const Lua = zlua.Lua;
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

const PerfCategory = Perf.Category("scripting.Runtime");
const Runtime = @This();
state: *Lua,
binder: bind.Binder(bind.api),
scripts: std.AutoHashMap(Script.Instance, *Script),

pub fn init(alloc: std.mem.Allocator) !Runtime {
    const l: *Lua = try .init(alloc);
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
        self.releaseScript(s.*);
        self.allocator().destroy(s.*);
    }
    self.scripts.deinit();
    self.gcCollect();
    self.state.deinit();
}

/// Just runs the given bytecode. Unlike `loadScript` this doesn't register engine events.
pub fn run(self: *Runtime, asset: Assets.AssetHandle, globals: anytype) !void {
    const z = PerfCategory.beginZone(@src(), "Run plain script");
    defer PerfCategory.endZone(z);

    const bytecode: Assets.types.ScriptBytecode = try asset.cpuGet(.script);
    const l = self.state.newThread();
    l.sandboxThread();

    // Assign globals for this thread.
    l.pushGlobalTable();
    const names = comptime @typeInfo(@TypeOf(globals)).@"struct".field_names;
    inline for (names) |nm| {
        self.binder.pushValue(l, @field(globals, nm));
        l.setField(-2, nm);
    }
    l.pop(1);

    // Dummy script for luaErr. This can be considered a code smell.
    const s: Script = .{ .asset = asset, .ref = zlua.ref_nil, .thread_ref = zlua.ref_nil, .state = l };
    try l.loadBytecode(bytecode.chunk_name, bytecode.bytes);
    l.protectedCall(.{ .results = 1 }) catch {
        luaErr(&s);
        return error.ScriptInitFailed;
    };
}

pub fn loadScript(self: *Runtime, asset: Assets.AssetHandle, globals: anytype) !Script.Instance {
    const z = PerfCategory.beginZone(@src(), "Load script");
    defer PerfCategory.endZone(z);

    const key: Script.Instance = .{ .asset = asset, .world_id = globals.world.id };
    if (self.scripts.contains(key)) return key;

    const bytecode: Assets.types.ScriptBytecode = try asset.cpuGet(.script);
    const s = try self.allocator().create(Script);
    errdefer self.allocator().destroy(s);

    // Set up thread
    const l = self.state.newThread();
    const thread_ref = self.state.ref(-1);
    self.state.pop(1);
    l.sandboxThread();

    s.* = .{
        .asset = asset.cpuClone(),
        .state = l,
        .ref = zlua.ref_nil,
        .thread_ref = thread_ref,
    };
    errdefer self.releaseScript(s);

    // Assign globals for this thread.
    l.pushGlobalTable();
    const names = comptime @typeInfo(@TypeOf(globals)).@"struct".field_names;
    inline for (names) |nm| {
        self.binder.pushValue(l, @field(globals, nm));
        l.setField(-2, nm);
    }
    l.pop(1);

    // Execute script
    try l.loadBytecode(bytecode.chunk_name, bytecode.bytes);
    l.protectedCall(.{ .results = 1 }) catch {
        luaErr(s);
        return error.ScriptInitFailed;
    };
    if (!l.isTable(-1)) {
        _ = l.pushFString("Script must return a table; got %s instead", .{l.typeNameIndex(-1).ptr});
        luaErr(s);
        return error.ScriptMustReturnTable;
    }

    s.ref = l.ref(-1);
    l.setReadonly(-1, true);
    l.pop(1);

    try cacheRefs(s, Script.Lifecycle, &s.lifecycle_refs);
    try cacheRefs(s, Ecs.EventCallback.Tag, &s.event_refs);

    try self.scripts.put(key, s);
    return key;
}

pub fn getScript(self: *Runtime, instance: Script.Instance) !*Script {
    return self.scripts.get(instance) orelse error.InvalidId;
}

pub fn releaseScript(self: *Runtime, s: *Script) void {
    const l = s.state;
    for (s.event_refs.values) |v| if (v) |r| l.unref(r);
    for (s.lifecycle_refs.values) |v| if (v) |r| l.unref(r);
    l.unref(s.ref);
    self.state.unref(s.thread_ref);
    s.asset.cpuRelease();
}

pub fn unloadWorld(self: *Runtime, world_id: u8) void {
    var it = self.scripts.iterator();
    while (it.next()) |entry| {
        if (entry.key_ptr.world_id != world_id) continue;
        self.releaseScript(entry.value_ptr.*);
        self.allocator().destroy(entry.value_ptr.*);
        self.scripts.removeByPtr(entry.key_ptr);
    }
}

/// Globals should be set before calling this.
pub fn instantiateSystem(self: *Runtime, instance: Script.Instance, world: *Ecs.World) !Ecs.SystemRegistry.SystemId {
    const script = try self.getScript(instance);
    const l = script.state;

    const top = l.getTop();
    defer l.setTop(top);

    _ = l.getIndexRaw(zlua.registry_index, script.ref);

    // Run it before processing the query so the system may create any components it needs to use.
    if (script.lifecycle_refs.get(.init)) |ref| self.call(script, ref, .{}) catch return error.SystemInitFailed;

    const alloc = self.allocator();
    // Duped by `registerSystem`
    var ids: std.ArrayList(Ecs.ComponentId) = .empty;
    defer ids.deinit(alloc);

    if (l.getField(-1, "query") != .table) {
        _ = l.pushFString("Systems must have a `query` table containing component names, even if empty.", .{});
        luaErr(script);
        return error.InvalidOrNoQuery;
    }

    l.pushNil();
    while (l.next(-2)) {
        const name = l.toString(-1) catch return error.InvalidOrNoQuery;
        const id = world.components.id(name) orelse {
            _ = l.pushFString("Unknown component '%s' in system query", .{name.ptr});
            luaErr(script);
            return error.UnknownComponentInQuery;
        };
        try ids.append(alloc, id);
        l.pop(1);
    }
    l.pop(1);

    return try world.registerSystem(
        ids.items,
        // No need for init fn, we just called it
        null,
        // Update function
        if (script.lifecycle_refs.get(.update) != null) struct {
            fn update(e: Ecs.Entity, dt: f32, ctx: *anyopaque) void {
                const s: *Script = @ptrCast(@alignCast(ctx));
                const runtime = &Summit.singleton().runtime;
                runtime.call(s, s.lifecycle_refs.get(.update).?, .{ e, dt }) catch {};
            }
        }.update else null,
        // Deinit function
        if (script.lifecycle_refs.get(.deinit) != null) struct {
            fn deinit(ctx: *anyopaque) void {
                const s: *Script = @ptrCast(@alignCast(ctx));
                const runtime = &Summit.singleton().runtime;
                runtime.call(s, s.lifecycle_refs.get(.deinit).?, .{}) catch {};
            }
        }.deinit else null,
        struct {
            fn event(e: Ecs.Entity, evt: Ecs.EventCallback, ctx: *anyopaque) void {
                const s: *Script = @ptrCast(@alignCast(ctx));
                const runtime = &Summit.singleton().runtime;
                runtime.dispatch(s, e, evt);
            }
        }.event,
        script.eventMask(),
        script,
    );
}

pub fn instantiateEntity(self: *Runtime, instance: Script.Instance, entity: Ecs.Entity) !void {
    const s = try self.getScript(instance);
    if (s.lifecycle_refs.get(.init)) |ref| try self.call(s, ref, .{entity});
}

/// Calls the Lua callback for `evt` as callback(entity, ...payload).
/// Does nothing if the callback is not implemented.
pub fn dispatch(self: *Runtime, script: *const Script, entity: Ecs.Entity, evt: Ecs.EventCallback) void {
    const ref = script.event_refs.get(std.meta.activeTag(evt)) orelse return;
    const l = script.state;
    const top = l.getTop();
    defer l.setTop(top);

    const handler_idx = pushMsgHandler(script);
    _ = l.getIndexRaw(zlua.registry_index, ref);
    self.binder.pushValue(l, entity);

    var nargs: i32 = 1;
    switch (evt) {
        inline else => |payload| inline for (comptime fieldNames(@TypeOf(payload))) |nm| {
            self.binder.pushValue(l, @field(payload, nm));
            nargs += 1;
        },
    }

    l.protectedCall(.{ .args = nargs, .msg_handler = handler_idx }) catch luaErr(script);
}

pub fn call(self: *Runtime, s: *Script, ref: i32, args: anytype) !void {
    const l = s.state;
    const top = l.getTop();
    defer l.setTop(top);

    const handler = pushMsgHandler(s);
    _ = l.getIndexRaw(zlua.registry_index, ref);
    inline for (args) |a| self.binder.pushValue(l, a);

    l.protectedCall(.{ .args = args.len, .msg_handler = handler }) catch {
        luaErr(s);
        return error.FunctionCallFailed;
    };
}

fn pushMsgHandler(script: *const Script) i32 {
    script.state.pushFunction(zlua.wrap(struct {
        fn c(l: *Lua) i32 {
            const msg = l.toString(-1) catch "unknown error";
            l.traceback(l, msg, 1);
            return 1;
        }
    }.c), "msgHandler");

    return script.state.getTop();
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
    self.state.traceback(self.state, null, 0);
    defer self.state.pop(1);

    return self.state.toString(-1) catch "<failed to get traceback>";
}

pub fn codecs(self: *const Runtime) []const Ecs.Codec {
    return self.binder.codecs;
}

// These two functions suck. I know.

pub fn updateScripts(self: *Runtime, world: *Ecs.World, dt: f32) void {
    const s_id = world.componentId("Script") orelse return;
    var iter = world.queryUnchecked(&.{s_id}).iterator();
    while (iter.next()) |e| {
        const inst = world.getComponentUnchecked(e, s_id, Script.Instance) orelse continue;
        var s = self.getScript(inst.*) catch continue;
        if (s.lifecycle_refs.get(.update)) |ref| self.call(s, ref, .{ e, dt }) catch continue;
    }
}

pub fn deinitScripts(self: *Runtime, world: *Ecs.World) void {
    const s_id = world.componentId("Script") orelse return;
    var iter = world.queryUnchecked(&.{s_id}).iterator();
    while (iter.next()) |e| {
        const inst = world.getComponentUnchecked(e, s_id, Script.Instance) orelse continue;
        var s = self.getScript(inst.*) catch continue;
        if (s.lifecycle_refs.get(.deinit)) |ref| self.call(s, ref, .{e}) catch continue;
    }
}

fn cacheRefs(script: *Script, comptime E: type, refs: *std.enums.EnumArray(E, ?i32)) !void {
    const l = script.state;
    const top = l.getTop();
    defer l.setTop(top);

    _ = l.getIndexRaw(zlua.registry_index, script.ref);
    const field_names = comptime fieldNames(E);

    inline for (field_names) |nm| {
        switch (l.getField(-1, nm)) {
            .function => refs.set(@field(E, nm), l.ref(-1)),
            .nil => {},
            else => {
                _ = l.pushFString("%s must be a function or nil", .{nm.ptr});
                luaErr(script);
                return error.EventCallbackMustBeFunctionOrNil;
            },
        }
        l.pop(1);
    }
}

fn fieldNames(comptime E: type) []const [:0]const u8 {
    return switch (@typeInfo(E)) {
        .@"union" => |u| u.field_names,
        .@"enum" => |e| e.field_names,
        .@"struct" => |s| s.field_names,
        else => @compileError("expected a union or enum or struct"),
    };
}

fn luaErr(script: *const Script) void {
    defer script.state.pop(1);
    const chunk_name = if (script.asset.cpuGet(.script)) |a| a.chunk_name else |_| null;
    bind.errors.log(script.state.toString(-1) catch "unknown error", chunk_name);
}
