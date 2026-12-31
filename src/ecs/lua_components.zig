// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const zlua = @import("zlua");
const Ecs = @import("Ecs.zig");
const Summit = @import("root").Summit;
const Assets = @import("../assets/Assets.zig");
const World3D = @import("../world3d/World3D.zig");
const scripting = @import("../scripting/scripting.zig");
const bind = @import("../scripting/bind/bind.zig");
pub const Pushed = @import("../scripting/bind/wrap.zig").Pushed;

pub const type_name = "lua.Value";

pub const LuaValue = struct { l: *zlua.Lua, ref: i32 };

pub fn freeLuaValue(_: std.mem.Allocator, bytes: []u8) void {
    const v: *LuaValue = @ptrCast(@alignCast(bytes.ptr));
    v.l.unref(v.ref);
}

pub fn write(e: Ecs.Entity, l: *zlua.Lua, name: []const u8, comptime mode: Ecs.World.WriteMode, ecs: *Ecs) !void {
    const world = try ecs.getWorld(e.world_id);
    if (!world.isEntityAlive(e)) return error.InvalidEntity;
    const id = world.componentId(name) orelse return error.UnknownComponent;
    const info = world.components.info(id);

    var buf: [Ecs.ComponentRegistry.max_component_size]u8 align(Ecs.ComponentRegistry.max_alignment) = undefined;
    const bytes = buf[0..info.size];

    var new_ref: ?i32 = null;
    var new_script: ?scripting.Script.Instance = null;
    errdefer if (new_ref) |r| l.unref(r);
    errdefer if (new_script) |*s| s.deinit();

    const world_3d = &Summit.singleton().world_3d;
    const runtime = &Summit.singleton().runtime;
    if (std.mem.eql(u8, info.type_name, type_name)) {
        const ref = l.ref(3);
        new_ref = ref;

        const v: LuaValue = .{ .l = l.mainThread(), .ref = ref };
        @memcpy(bytes, std.mem.asBytes(&v));
    } else if (id == world_3d.component_ids.script) {
        const asset = runtime.binder.parseValue(l, Assets.AssetHandle, 3);
        new_script = try runtime.loadScript(asset, .{ .world = World3D.Handle{ .id = e.world_id } });
        @memcpy(bytes, std.mem.asBytes(&new_script.?));
    } else {
        const c = Ecs.Codec.find(info.type_name) orelse return error.ComponentNotExposedToLua;
        c.read(l, 3, bytes);
    }

    try world.writeRawUnchecked(e, id, bytes, mode);
    if (new_script) |script| try runtime.instantiateEntity(script, e);
}

pub fn addComponent(e: Ecs.Entity, l: *zlua.Lua, name: []const u8, ecs: *Ecs) !void {
    return write(e, l, name, .add, ecs);
}

pub fn setComponent(e: Ecs.Entity, l: *zlua.Lua, name: []const u8, ecs: *Ecs) !void {
    return write(e, l, name, .upsert, ecs);
}

pub fn getComponent(e: Ecs.Entity, l: *zlua.Lua, name: []const u8, ecs: *Ecs) !Pushed {
    const world = try ecs.getWorld(e.world_id);
    const id = world.components.id(name) orelse return error.UnknownComponent;
    const info = world.components.info(id);

    // Returns nil if the component doesn't exist.
    const bytes = try world.getComponentRaw(e, id) orelse {
        l.pushNil();
        return .{ .n = 1 };
    };

    if (std.mem.eql(u8, info.type_name, type_name)) {
        const v: *LuaValue = @ptrCast(@alignCast(bytes.ptr));
        _ = l.getIndexRaw(zlua.registry_index, v.ref);
        return .{ .n = 1 };
    }

    const c = Ecs.Codec.find(info.type_name) orelse return error.ComponentNotExposedToLua;
    if (c.push_component) |pc| {
        pc(l, e, id, bytes);
        return .{ .n = 1 };
    }

    c.push(l, bytes);
    return .{ .n = 1 };
}

pub const ComponentRef = struct {
    const max_path = 512;

    entity: Ecs.Entity,
    id: Ecs.ComponentId,
    path: [max_path]u8 = undefined,
    path_len: u8 = 0,

    pub fn init(entity: Ecs.Entity, id: Ecs.ComponentId) ComponentRef {
        return .{ .entity = entity, .id = id };
    }

    const Resolved = struct { world: *Ecs.World, codec: *const Ecs.Codec, bytes: []u8 };

    fn resolve(self: ComponentRef, ecs: *Ecs) !Resolved {
        const w = try ecs.getWorld(self.entity.world_id);
        const bytes = try w.getComponentRaw(self.entity, self.id) orelse return error.ComponentMissing;

        const info = w.components.info(self.id);
        const c = Ecs.Codec.find(info.type_name) orelse return error.ComponentNotExposedToLua;

        return .{ .world = w, .codec = c, .bytes = bytes };
    }

    fn child(self: ComponentRef, key: []const u8) !ComponentRef {
        const sep = if (self.path.len == 0) 0 else 1;
        const end = self.path_len + sep + key.len;
        if (end > max_path) return error.ComponentPathTooLong;

        var out = self;
        if (sep == 1) out.path[self.path_len] = '.';
        @memcpy(out.path[self.path_len + sep .. end], key);
        out.path_len = @intCast(end);
        return out;
    }

    fn walk(self: ComponentRef, l: *zlua.Lua) void {
        var iter = std.mem.tokenizeScalar(u8, self.path[0..self.path_len], '.');
        while (iter.next()) |s| {
            _ = l.pushString(s);
            _ = l.getTable(-2);
            l.remove(-2);
            if (l.typeOf(-1) != .table) l.raiseErrorStr("component field no longer exists", .{});
        }
    }

    pub fn finalize(self: ComponentRef, l: *zlua.Lua) !Pushed {
        const ecs = &Summit.singleton().ecs;
        const r = try self.resolve(ecs);
        r.codec.push(l, r.bytes);
        self.walk(l);

        return .{ .n = 1 };
    }

    pub fn index(self: ComponentRef, l: *zlua.Lua, key: []const u8, ecs: *Ecs) !Pushed {
        const r = try self.resolve(ecs);
        r.codec.push(l, r.bytes);
        self.walk(l);
        _ = l.pushString(key);
        _ = l.getTable(-2);
        l.remove(-2);

        if (l.typeOf(-1) == .table) {
            l.pop(1);
            const runtime = &Summit.singleton().runtime;
            runtime.binder.pushValue(l, try self.child(key));
        }

        return .{ .n = 1 };
    }

    pub fn newindex(self: ComponentRef, l: *zlua.Lua, key: []const u8, ecs: *Ecs) !void {
        const r = try self.resolve(ecs);

        r.codec.push(l, r.bytes);
        const root = l.getTop();

        l.pushValue(root);
        self.walk(l);
        _ = l.pushString(key);
        l.pushValue(3);
        l.setTable(-3);
        l.pop(1);

        var buf: [Ecs.ComponentRegistry.max_component_size]u8 align(Ecs.ComponentRegistry.max_alignment) = undefined;
        const out = buf[0..r.bytes.len];
        r.codec.read(l, root, out);
        l.pop(1);

        try r.world.writeRaw(self.entity, self.id, out, .set);
    }

    // TODO: While this works at face value, it's inherently funky
    // because it wraps the real value of the component. While tostring() works,
    // stuff like typeof, iterators, etc. don't. Either find a solution that eliminates
    // the need for even having this, or make all needed metamethods fall back to the
    // underlying type's implementation of it. `ComponentRef` shouldn't even be a concept to Lua.
    pub const api = bind.value(ComponentRef, .{
        .name = "ComponentRef",
        .methods = &.{bind.func("finalize", finalize)},
        .ops = .{
            .index = .{ .member = bind.func("index", index) },
            .newindex = .{ .member = bind.func("newindex", newindex) },
            // Make the metamethods of the referenced type still work. Honestly finnicky.
            .tostring = .{ .member = bind.func("tostring", struct {
                fn c(self: ComponentRef, l: *zlua.Lua) !Pushed {
                    _ = try self.finalize(l);
                    _ = l.toStringEx(-1);
                    l.remove(-2);

                    return .{ .n = 1 };
                }
            }.c) },
        },
    });
};
