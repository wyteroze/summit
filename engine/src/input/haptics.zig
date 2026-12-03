// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
pub const Motor = enum { low, high, left_trigger, right_trigger };
pub const MotorLevels = [@typeInfo(Motor).@"enum".field_names.len]f32;

const motor_dirs: [4][3]f32 = blk: {
    // order: low, high, left trigger, right trigger
    const raw = [4][3]f32{ .{ -1, -0.3, 0 }, .{ 1, -0.3, 0 }, .{ -0.5, 0.5, 1 }, .{ 0.5, 0.5, 1 } };
    var out: [4][3]f32 = undefined;
    for (raw, 0..) |v, i| {
        const len = @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
        out[i] = .{ v[0] / len, v[1] / len, v[2] / len };
    }

    break :blk out;
};

pub fn weights(position: ?[3]f32, radius: f32, intensity: f32) MotorLevels {
    const p = position orelse return @splat(intensity);
    const len = @sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]);
    if (len < 0.001) return @splat(intensity);

    const n: [3]f32 = .{ p[0] / len, p[1] / len, p[2] / len };
    const dist = std.math.clamp(1 - len / @max(radius, 0.05), 0, 1);

    var out: MotorLevels = undefined;
    for (motor_dirs, 0..) |m, i| {
        const d = n[0] * m[0] + n[1] * m[1] + n[2] * m[2];
        out[i] = std.math.clamp(d * dist * intensity, 0, 1);
    }

    return out;
}

pub fn motorLevelsToU16(levels: MotorLevels) [levels.len]u16 {
    var out: [levels.len]u16 = undefined;
    for (levels, 0..) |lvl, i| {
        const clamped = std.math.clamp(lvl, 0.0, 1.0);
        out[i] = @trunc(@round(clamped * 65535.0));
    }

    return out;
}
