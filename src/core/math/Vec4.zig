// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const Vec3 = @import("Vec3.zig").Vec3;

pub const Vec4 = extern struct {
    pub const Simd4 = @Vector(4, f32);
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
    w: f32 = 0,

    pub const zero: Vec4 = .{ .x = 0, .y = 0, .z = 0, .w = 0 };
    pub const one: Vec4 = .{ .x = 1, .y = 1, .z = 1, .w = 0 };
    pub const x_axis: Vec4 = .{ .x = 1, .y = 0, .z = 0, .w = 0 };
    pub const y_axis: Vec4 = .{ .x = 0, .y = 1, .z = 0, .w = 0 };
    pub const z_axis: Vec4 = .{ .x = 0, .y = 0, .z = 1, .w = 0 };
    pub const w_axis: Vec4 = .{ .x = 0, .y = 0, .z = 0, .w = 1 };

    pub fn new(x: f32, y: f32, z: f32, w: f32) Vec4 {
        return .{ .x = x, .y = y, .z = z, .w = w };
    }
    pub fn fromSimd(v: Simd4) Vec4 {
        return .{ .x = v[0], .y = v[1], .z = v[2], .w = v[3] };
    }
    pub fn simd(self: Vec4) Simd4 {
        return .{ self.x, self.y, self.z, self.w };
    }
    pub fn fromVec3(v: Vec3, w: f32) Vec4 {
        return .{ .x = v.x, .y = v.y, .z = v.z, .w = w };
    }
    pub fn xyz(self: Vec4) Vec3 {
        return .{ .x = self.x, .y = self.y, .z = self.z };
    }
    pub fn add(a: Vec4, b: Vec4) Vec4 {
        return .fromSimd(a.simd() + b.simd());
    }
    pub fn mul(a: Vec4, b: Vec4) Vec4 {
        return .fromSimd(a.simd() * b.simd());
    }
    pub fn scale(a: Vec4, s: f32) Vec4 {
        return .fromSimd(a.simd() * @as(Simd4, @splat(s)));
    }
    pub fn dot(a: Vec4, b: Vec4) f32 {
        return @reduce(.Add, a.simd() * b.simd());
    }
};
