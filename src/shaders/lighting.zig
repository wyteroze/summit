// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const shared = @import("shared.zig");
const interface = @import("interface.zig");
const Vec3 = shared.Vec3;
const eps = 0.0001;

pub const DirectionalLight = struct { dir: Vec3, color: Vec3, ambient: Vec3 };
pub const PointLight = struct { pos: Vec3, color: Vec3, intensity: f32, radius: f32 };

pub const Light = extern struct {
    pos_or_dir: Vec3,
    kind: u32, // 0 = point, 1 = directional
    color: Vec3,
    intensity: f32,
    radius: f32,
    _: [7]u32 = @splat(0),

    comptime {
        interface.expectLayout(Light, 64, .{ .pos_or_dir = 0, .kind = 12, .color = 16, .intensity = 28, .radius = 32, ._ = 36 });
    }
};

pub inline fn shadeLambert(albedo: Vec3, n: Vec3, light: DirectionalLight) Vec3 {
    const l = light.dir.negate().normalize();
    const n_dot_l = @max(n.dot(l), 0.0);
    return albedo.mul(light.color).scale(n_dot_l).add(albedo.mul(light.ambient));
}

pub inline fn shadePointLight(albedo: Vec3, n: Vec3, world_pos: Vec3, light: PointLight) Vec3 {
    const to_light = light.pos.sub(world_pos);
    const dist = to_light.length();
    const l = to_light.scale(1 / @max(dist, eps));
    const falloff = shared.saturate(1 - dist / @max(light.radius, eps));
    const attenuation = falloff * falloff;
    const n_dot_l = @max(n.dot(l), 0.0);
    return albedo.mul(light.color).scale(light.intensity * n_dot_l * attenuation);
}

pub inline fn shadeLights(
    albedo: Vec3,
    n: Vec3,
    world_pos: Vec3,
    lights: anytype,
    grid: anytype,
    index_list: anytype,
    tile_index: u32,
) Vec3 {
    var result: Vec3 = .zero;

    const entry = grid.data[tile_index];
    const offset = entry.offset;
    const count = entry.count;

    for (0..count) |i| {
        const light = lights.data[index_list.data[offset + i]];

        if (light.kind == 0) // Point light
            result = result.add(shadePointLight(albedo, n, world_pos, .{
                .pos = light.pos_or_dir,
                .color = light.color,
                .intensity = light.intensity,
                .radius = light.radius,
            }))
        else // Directional light
            result = result.add(shadeLambert(albedo, n, .{
                .dir = light.pos_or_dir.negate(),
                .color = light.color.scale(light.intensity),
                .ambient = .zero,
            }));
    }

    return result;
}
