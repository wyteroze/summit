// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const shared = @import("shared.zig");
const Vec3 = shared.Vec3;
const Vec4 = shared.Vec4;
const Mat4 = shared.Mat4;

pub const vs = shared.uniform(0, "vsParams", .uniform_buffer, .vertex_fragment, extern struct { view: Mat4, proj: Mat4 });

const VsIn = struct { pos: Vec3, color: Vec4 };
const Varyings = struct { color: Vec4 };

pub fn vertexMain() callconv(shared.vertex_callconv) void {
    const in = shared.loadInputs(VsIn);
    shared.setPosition(vs.ptr.proj.mulVec4(vs.ptr.view.mulVec4(.fromVec3(in.pos, 1.0))));
    shared.storeOutputs(Varyings, .{ .color = in.color });
}

pub fn fragmentMain() callconv(shared.fragment_callconv) void {
    shared.setColor(shared.loadInputs(Varyings).color);
}

pub const resources = shared.collectResources(@This());
comptime {
    shared.exportFns();
}
