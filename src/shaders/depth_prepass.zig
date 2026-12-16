// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const shared = @import("shared.zig");
const Vec2 = shared.Vec2;
const Vec3 = shared.Vec3;
const Mat4 = shared.Mat4;

pub const vs = shared.uniform(0, "vsParams", .uniform_buffer, .vertex_fragment, extern struct { model: Mat4, view: Mat4, proj: Mat4 });

pub const VsIn = struct { pos: Vec3, normal: Vec3, uv: Vec2 };

pub fn vertexMain() callconv(shared.vertex_callconv) void {
    const in = shared.loadInputs(VsIn);
    const world = vs.ptr.model.mulVec4(.fromVec3(in.pos, 1));
    shared.setPosition(vs.ptr.proj.mulVec4(vs.ptr.view.mulVec4(world)));
}

pub const resources = shared.collectResources(@This());
comptime {
    shared.exportFns();
}
