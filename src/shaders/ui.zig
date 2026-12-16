// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const shared = @import("shared.zig");
const interface = @import("interface.zig");
const Vec2 = shared.Vec2;
const Vec3 = shared.Vec3;
const Vec4 = shared.Vec4;
const Mat4 = shared.Mat4;

pub const vs = shared.uniform(0, "vsParams", .uniform_buffer, .vertex_fragment, extern struct {
    ortho: Mat4,
    pos: Vec2,
    size: Vec2,
    color: Vec4,
    uv_pos: Vec2,
    uv_size: Vec2,
    is_text: u32,
    is_rounded: u32,
    corner_radii: Vec4, // top left, top right, bottom left, bottom right
    border_widths: Vec4, // top, bottom, left, right
    border_color: Vec4,
});
pub const atlas = shared.texture(1, "atlasTexture", .texture, .fragment, shared.SampledImage(.@"2d"));

const VsIn = struct { pos: Vec3, normal: Vec3, uv: Vec2 };
const Varyings = struct { color: Vec4, uv: Vec2, local_pos: Vec2 };

inline fn roundBoxSDF(pos: Vec2, half_size: Vec2, radii: Vec4) f32 {
    const is_left = pos.x < 0;
    const is_top = pos.y < 0;

    // Choose the radius for this quadrant.
    const rounding = if (is_left)
        (if (is_top) radii.x else radii.z)
    else
        (if (is_top) radii.y else radii.w);

    const qx = @abs(pos.x) - half_size.x + rounding;
    const qy = @abs(pos.y) - half_size.y + rounding;
    const mx = @max(qx, 0.0);
    const my = @max(qy, 0.0);

    return @sqrt(mx * mx + my * my) + @min(@max(qx, qy), 0.0) - rounding;
}

inline fn outerEdgeSDF(pos: Vec2, half_size: Vec2, is_rounded: u32, radii: Vec4) f32 {
    if (is_rounded != 0) return roundBoxSDF(pos, half_size, radii);
    return @max(@abs(pos.x) - half_size.x, @abs(pos.y) - half_size.y);
}

inline fn innerBox(half_size: Vec2, widths: Vec4, radii: Vec4) struct { half_size: Vec2, center: Vec2, radii: Vec4 } {
    const w = widths;
    return .{
        .half_size = .new(
            @max(half_size.x - (w.z + w.w) * 0.5, 0.0), // left + right
            @max(half_size.y - (w.x + w.y) * 0.5, 0.0), // top + bottom
        ),
        .center = .new(
            (w.w - w.z) * 0.5,
            (w.y - w.x) * 0.5,
        ),
        .radii = .new(
            @max(radii.x - @min(w.x, w.z), 0.0), // top left
            @max(radii.y - @min(w.x, w.w), 0.0), // top right
            @max(radii.z - @min(w.y, w.z), 0.0), // bottom left
            @max(radii.w - @min(w.y, w.w), 0.0), // bottom right
        ),
    };
}

pub fn vertexMain() callconv(shared.vertex_callconv) void {
    const in = shared.loadInputs(VsIn);
    const p = vs.ptr;

    const unit: Vec2 = .new(in.pos.x, in.pos.y);
    const pixel = p.pos.add(unit.mul(p.size));
    shared.setPosition(p.ortho.mulVec4(.new(pixel.x, pixel.y, 0.0, 1.0)));
    shared.storeOutputs(Varyings, .{
        .color = p.color,
        .uv = p.uv_pos.add(in.uv.mul(p.uv_size)),
        .local_pos = Vec2.new(unit.x - 0.5, unit.y - 0.5).mul(p.size),
    });
}

pub fn fragmentMain() callconv(shared.fragment_callconv) void {
    const v = shared.loadInputs(Varyings);
    const p = vs.ptr;

    const sampled = shared.sample2D(atlas.ptr, v.uv);

    const fill: Vec4 = if (p.is_text != 0) blk: {
        const dist = sampled.x;
        const w = shared.fwidth(dist) * 0.5;
        const alpha = shared.smoothstep(0.5 - w, 0.5 + w, dist);
        break :blk .new(v.color.x, v.color.y, v.color.z, v.color.w * alpha);
    } else sampled.mul(v.color);

    const half_size = p.size.scale(0.5);
    const outer_dist = outerEdgeSDF(v.local_pos, half_size, p.is_rounded, p.corner_radii);

    var result = fill;

    const w = p.border_widths;
    if (w.x > 0.0 or w.y > 0.0 or w.z > 0.0 or w.w > 0.0) {
        const inner = innerBox(half_size, w, p.corner_radii);
        const inner_local = v.local_pos.sub(inner.center);
        const inner_dist = outerEdgeSDF(inner_local, inner.half_size, p.is_rounded, inner.radii);
        const inner_aa = shared.fwidth(inner_dist) * 0.5;
        const to_border = shared.smoothstep(-inner_aa, inner_aa, inner_dist);

        const t = to_border * p.border_color.w;
        result = fill.scale(1.0 - t).add(p.border_color.scale(t));
    }

    const outer_aa = shared.fwidth(outer_dist) * 0.5;
    const outer_alpha = 1.0 - shared.smoothstep(-outer_aa, outer_aa, outer_dist);
    result.w *= outer_alpha;

    shared.setColor(result);
}

pub const resources = shared.collectResources(@This());
comptime {
    shared.exportFns();
}
