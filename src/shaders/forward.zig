// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const shared = @import("shared.zig");
const lighting = @import("lighting.zig");
const Vec2 = shared.Vec2;
const Vec3 = shared.Vec3;
const Vec4 = shared.Vec4;
const Mat4 = shared.Mat4;

pub const tile_size = 16;

pub const vs = shared.uniform(0, "vsParams", .uniform_buffer, .vertex_fragment, extern struct { model: Mat4, view: Mat4, proj: Mat4 });
pub const tex = shared.texture(1, "texture", .texture, .vertex_fragment, shared.SampledImage(.@"2d"));
pub const lp = shared.uniform(2, "lightParams", .uniform_buffer, .vertex_fragment, extern struct { ambient: Vec4, screen_size: [2]u32, tile_count: [2]u32 });
pub const lights = shared.storage(3, "lights", .storage_buffer, .fragment, lighting.Light);
pub const light_grid = shared.storage(4, "lightGrid", .storage_buffer, .fragment, extern struct { offset: u32, count: u32 });
pub const light_index_list = shared.storage(5, "lightIndexList", .storage_buffer, .fragment, u32);

const VsIn = struct { pos: Vec3, normal: Vec3, uv: Vec2 };
const Varyings = struct { normal: Vec3, uv: Vec2, world_pos: Vec3 };

pub fn vertexMain() callconv(shared.vertex_callconv) void {
    const in = shared.loadInputs(VsIn);
    const model = vs.ptr.model;
    const world = model.mulVec4(.fromVec3(in.pos, 1.0));
    shared.setPosition(vs.ptr.proj.mulVec4(vs.ptr.view.mulVec4(world)));
    shared.storeOutputs(Varyings, .{
        .normal = model.transformDirection(in.normal).normalize(),
        .uv = in.uv,
        .world_pos = world.xyz(),
    });
}

pub fn fragmentMain() callconv(shared.fragment_callconv) void {
    const v = shared.loadInputs(Varyings);
    const albedo = shared.sample2D(tex.ptr, v.uv).xyz();
    const n = v.normal.normalize();

    const frag = shared.fragCoord();
    const tile_x = @as(u32, @intFromFloat(frag.x)) / tile_size;
    const tile_y = @as(u32, @intFromFloat(frag.y)) / tile_size;
    const tile_index = tile_y * lp.ptr.tile_count[0] + tile_x;

    const result = albedo.mul(lp.ptr.ambient.xyz()).add(
        lighting.shadeLights(albedo, n, v.world_pos, lights.ptr, light_grid.ptr, light_index_list.ptr, tile_index),
    );

    shared.setColor(.fromVec3(result, 1.0));
    return;
}

pub const resources = shared.collectResources(@This());
comptime {
    shared.exportFns();
}
