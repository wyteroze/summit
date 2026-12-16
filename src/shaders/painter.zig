// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const shared = @import("shared.zig");
const Vec2 = shared.Vec2;
const Vec4 = shared.Vec4;
const Mat4 = shared.Mat4;

pub const vs = shared.uniform(0, "vsParams", .uniform_buffer, .vertex_fragment, extern struct {
    ortho: Mat4,
    origin: Vec2,
    size: Vec2,
    scale: f32,
    clip_enabled: u32,
    antialiased: u32,
});

const VsIn = struct { pos: Vec2, uv: Vec2, color: Vec4 };
const Varyings = struct { color: Vec4, uv: Vec2, local_pos: Vec2 };

pub fn vertexMain() callconv(shared.vertex_callconv) void {
    const in = shared.loadInputs(VsIn);
    const p = vs.ptr;

    const local = in.pos.scale(p.scale);
    const world = p.origin.add(local);
    shared.setPosition(p.ortho.mulVec4(.new(world.x, world.y, 0, 1)));
    shared.storeOutputs(Varyings, .{ .color = in.color, .uv = in.uv, .local_pos = local });
}

pub fn fragmentMain() callconv(shared.fragment_callconv) void {
    const v = shared.loadInputs(Varyings);
    const p = vs.ptr;

    const aa = @max(shared.fwidth(v.uv.y), 0.0001);
    if (p.clip_enabled != 0) {
        const lp = v.local_pos;
        if (lp.x < 0.0 or lp.y < 0.0 or lp.x > p.size.x or lp.y > p.size.y) {
            shared.discardFragment();
            return;
        }
    }

    const half_width = v.uv.x;
    const d = @abs(v.uv.y);

    const alpha: f32 = if (p.antialiased != 0)
        shared.saturate((half_width - d) / aa + 0.5)
    else if (d <= half_width) 1.0 else 0.0;

    shared.setColor(.new(v.color.x, v.color.y, v.color.z, v.color.w * alpha));
}

pub const resources = shared.collectResources(@This());
comptime {
    shared.exportFns();
}
