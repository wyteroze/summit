// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const shared = @import("shared.zig");
const lighting = @import("lighting.zig");
const Vec3 = shared.Vec3;
const Vec4 = shared.Vec4;
const Mat4 = shared.Mat4;

pub const tile_size = 16;
pub const max_lights_per_tile = 64;

pub const params = shared.uniform(0, "cullParams", .uniform_buffer, .compute, extern struct {
    inv_proj: Mat4,
    view: Mat4,
    screen_size_x: u32,
    screen_size_y: u32,
    tile_count_x: u32,
    tile_count_y: u32,
    light_count: u32,
});
pub const depth_tex = shared.texture(1, "depthTexture", .texture, .compute, shared.Image(.@"2d"));
pub const lights = shared.storage(2, "lights", .storage_buffer, .compute, lighting.Light);
pub const light_grid = shared.storageRw(3, "lightGrid", .storage_buffer, .compute, extern struct { offset: u32, count: u32 });
pub const light_index_list = shared.storageRw(4, "lightIndexList", .storage_buffer, .compute, u32);

const group_min_depth = shared.workgroupVar(u32, "group_min_depth");
const group_max_depth = shared.workgroupVar(u32, "group_max_depth");
const group_light_count = shared.workgroupVar(u32, "group_light_count");
const group_light_indices = shared.workgroupVar([max_lights_per_tile]u32, "group_light_indices");
const group_frustum_planes = shared.workgroupVar([4]Vec4, "group_frustum_planes");

fn viewPosFromDepth(u: f32, v: f32, depth: f32) Vec3 {
    const clip: Vec4 = .new(u * 2.0 - 1.0, -(v * 2.0 - 1.0), depth, 1.0);
    const view_pos = params.ptr.inv_proj.mulVec4(clip);
    return view_pos.xyz().scale(1.0 / view_pos.w);
}

pub fn computeMain() callconv(shared.computeCallconv(tile_size, tile_size, 1)) void {
    const p = params.ptr;
    const group_id = shared.workgroupId();
    const local_id = shared.localInvocationId();
    const dispatch_id = shared.globalInvocationId();

    const tile_index = group_id[1] * p.tile_count_x + group_id[0];
    const thread_index = local_id[1] * tile_size + local_id[0];
    const threads_per_group: u32 = tile_size * tile_size;

    if (thread_index == 0) {
        group_min_depth.* = std.math.maxInt(u32);
        group_max_depth.* = 0;
        group_light_count.* = 0;
    }
    shared.workgroupBarrier();

    var depth: f32 = 0.0;
    if (dispatch_id[0] < p.screen_size_x and dispatch_id[1] < p.screen_size_y) {
        depth = shared.fetch2D(depth_tex.ptr, dispatch_id[0], dispatch_id[1]).x;
    }

    const depth_int: u32 = @bitCast(depth);
    const has_depth = depth > 0;
    _ = shared.atomicMinWorkgroup(group_min_depth, if (has_depth) depth_int else std.math.maxInt(u32));
    _ = shared.atomicMaxWorkgroup(group_max_depth, if (has_depth) depth_int else 0);
    shared.workgroupBarrier();

    var min_depth: f32 = @bitCast(group_min_depth.*);
    var max_depth: f32 = @bitCast(group_max_depth.*);
    if (group_min_depth.* > group_max_depth.*) {
        // Nothing rendered into this tile
        min_depth = 1.0;
        max_depth = 0.0;
    }

    // If we're the first thread, we build the frustrum planes and view depth bounds
    if (thread_index == 0) {
        const sx: f32 = @floatFromInt(p.screen_size_x);
        const sy: f32 = @floatFromInt(p.screen_size_y);
        const gx: f32 = @floatFromInt(group_id[0]);
        const gy: f32 = @floatFromInt(group_id[1]);
        const ts: f32 = tile_size;

        const min_u = gx * ts / sx;
        const min_v = gy * ts / sy;
        const max_u = (gx + 1) * ts / sx;
        const max_v = (gy + 1) * ts / sy;

        const c0 = viewPosFromDepth(min_u, min_v, 1.0);
        const c1 = viewPosFromDepth(max_u, min_v, 1.0);
        const c2 = viewPosFromDepth(min_u, max_v, 1.0);
        const c3 = viewPosFromDepth(max_u, max_v, 1.0);

        group_frustum_planes[0] = .fromVec3(c2.cross(c0).normalize(), 0.0); // Left
        group_frustum_planes[1] = .fromVec3(c1.cross(c3).normalize(), 0.0); // Right
        group_frustum_planes[2] = .fromVec3(c0.cross(c1).normalize(), 0.0); // Top
        group_frustum_planes[3] = .fromVec3(c3.cross(c2).normalize(), 0.0); // Bottom

        const center_u = (gx + 0.5) * ts / sx;
        const center_v = (gy + 0.5) * ts / sy;
        const min_view_z = viewPosFromDepth(center_u, center_v, min_depth).z;
        const max_view_z = viewPosFromDepth(center_u, center_v, max_depth).z;
        group_frustum_planes[3].w = @max(min_view_z, max_view_z);
        group_frustum_planes[2].w = @min(min_view_z, max_view_z);
    }
    shared.workgroupBarrier();

    const tile_near_z = group_frustum_planes[3].w;
    const tile_far_z = group_frustum_planes[2].w;

    var i = thread_index;
    while (i < p.light_count) : (i += threads_per_group) {
        const light = lights.ptr.data[i];

        var affects = light.kind == 1;
        if (!affects) {
            const view_pos = p.view.mulVec4(.fromVec3(light.pos_or_dir, 1.0)).xyz();
            const radius = light.radius;

            var inside = true;
            inline for (0..4) |pi| {
                inside = inside and (group_frustum_planes[pi].xyz().dot(view_pos) >= -radius);
            }

            affects = inside and
                (view_pos.z + radius >= tile_far_z) and
                (view_pos.z - radius <= tile_near_z);
        }

        if (affects) {
            const slot = shared.atomicAddWorkgroup(group_light_count, 1);
            if (slot < max_lights_per_tile) group_light_indices[slot] = i;
        }
    }
    shared.workgroupBarrier();

    const clamped_count = @min(group_light_count.*, max_lights_per_tile);
    const offset = tile_index * max_lights_per_tile;

    if (thread_index == 0) {
        light_grid.ptr.data[tile_index] = .{ .offset = offset, .count = clamped_count };
    }

    var j = thread_index;
    while (j < clamped_count) : (j += threads_per_group) {
        light_index_list.ptr.data[offset + j] = group_light_indices[j];
    }
}

pub const resources = shared.collectResources(@This());
comptime {
    shared.exportFns();
}
