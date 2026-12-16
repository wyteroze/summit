// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const shared = @import("shared.zig");
const Vec2 = shared.Vec2;
const Vec3 = shared.Vec3;
const Vec4 = shared.Vec4;
const Mat4 = shared.Mat4;

pub const vs = shared.uniform(0, "vsParams", .uniform_buffer, .vertex_fragment, extern struct { inv_view_proj: Mat4 });
pub const sky = shared.texture(0, "skyboxTexture", .texture, .vertex_fragment, shared.SampledImage(.cube));

const Varyings = struct { view_dir: Vec3 };

pub fn vertexMain() callconv(shared.vertex_callconv) void {
    const id = shared.vertexIndex();
    const uv: Vec2 = .new(@floatFromInt((id << 1) & 2), @floatFromInt(id & 2));
    const clip = uv.scale(2).sub(.one);

    shared.setPosition(.new(clip.x, clip.y, 0.0, 1.0));
    shared.storeOutputs(Varyings, .{
        .view_dir = vs.ptr.inv_view_proj.mulVec4(.new(clip.x, clip.y, 0.0, 1.0)).xyz(),
    });
}

pub fn fragmentMain() callconv(shared.fragment_callconv) void {
    shared.setColor(shared.sampleCube(sky.ptr, shared.loadInputs(Varyings).view_dir.normalize()));
}

pub const resources = shared.collectResources(@This());
comptime {
    shared.exportFns();
}
