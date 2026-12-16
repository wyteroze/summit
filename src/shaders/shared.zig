// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const builtin = @import("builtin");
const spirv = std.spirv;
const interface = @import("interface.zig");
const Resource = interface.Resource;

pub const is_spirv = switch (builtin.cpu.arch) {
    .spirv32, .spirv64 => true,
    else => false,
};

// We stub these out on non-spirv targets so we don't get compile errors when we access shaders from the engine.
pub const fragment_callconv: std.lang.CallingConvention = if (is_spirv) .{ .spirv_fragment = .{} } else .c;
pub const vertex_callconv: std.lang.CallingConvention = if (is_spirv) .spirv_vertex else .c;
pub const workgroup_addrspace: std.lang.AddressSpace = if (is_spirv) .shared else .generic;
pub fn computeCallconv(comptime x: u32, comptime y: u32, comptime z: u32) std.lang.CallingConvention {
    return if (is_spirv) .{ .spirv_kernel = .{ .x = x, .y = y, .z = z } } else .c;
}

fn isReadonly(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "readonly") and @field(T, "readonly");
}

inline fn doExtern(
    comptime addr_space: std.lang.AddressSpace,
    comptime T: type,
    comptime options: std.lang.ExternOptions,
) if (!is_spirv) *allowzero T else (if (isReadonly(T)) *addrspace(addr_space) const T else *addrspace(addr_space) T) {
    if (comptime !is_spirv) return @ptrFromInt(0);

    if (comptime isReadonly(T)) {
        return @extern(*addrspace(addr_space) const T, options);
    } else {
        return @extern(*addrspace(addr_space) T, options);
    }
}

fn spirvType(comptime options: std.lang.Type.Spirv) type {
    return if (is_spirv) @SpirvType(options) else void;
}

pub const Simd3U32 = @Vector(3, u32);

// TODO: These are copied right from `core/math` instead of using them directly,
// because making it accessible from the shaders module is outstandingly annoying.
// In the future, maybe consider making each subsystem its own module?
pub const Vec2 = extern struct {
    pub const Simd2 = @Vector(2, f32);
    x: f32,
    y: f32,

    pub const zero: Vec2 = .{ .x = 0, .y = 0 };
    pub const one: Vec2 = .{ .x = 1, .y = 1 };

    pub fn new(x: f32, y: f32) Vec2 {
        return .{ .x = x, .y = y };
    }
    pub fn fromSimd(vec: Simd2) Vec2 {
        return .{ .x = vec[0], .y = vec[1] };
    }
    pub fn fromArr(array: [2]f32) Vec2 {
        return .{ .x = array[0], .y = array[1] };
    }
    pub fn simd(self: Vec2) Simd2 {
        return Simd2{ self.x, self.y };
    }
    pub fn arr(self: Vec2) [2]f32 {
        return .{ self.x, self.y };
    }

    pub fn eq(self: Vec2, other: Vec2) bool {
        return @reduce(.And, self.simd() == other.simd());
    }
    pub fn neq(self: Vec2, other: Vec2) bool {
        return @reduce(.Or, self.simd() != other.simd());
    }
    pub fn add(self: Vec2, other: Vec2) Vec2 {
        return .fromSimd(self.simd() + other.simd());
    }
    pub fn sub(self: Vec2, other: Vec2) Vec2 {
        return .fromSimd(self.simd() - other.simd());
    }
    pub fn mul(self: Vec2, other: Vec2) Vec2 {
        return .fromSimd(self.simd() * other.simd());
    }
    pub fn div(self: Vec2, other: Vec2) Vec2 {
        return .fromSimd(self.simd() / other.simd());
    }
    pub fn dot(self: Vec2, other: Vec2) f32 {
        return @reduce(.Add, self.simd() * other.simd());
    }
    pub fn lerp(self: Vec2, other: Vec2, t: f32) Vec2 {
        return self.add(other.sub(self).scale(t));
    }
    pub fn scale(self: Vec2, s: f32) Vec2 {
        return .fromSimd(self.simd() * @as(Simd2, @splat(s)));
    }
    pub fn length(self: Vec2) f32 {
        return @sqrt(self.dot(self));
    }

    pub fn toRadians(self: Vec2) Vec2 {
        return .fromSimd(self.simd() * @as(Simd2, @splat(std.math.pi / 180.0)));
    }
    pub fn toDegrees(self: Vec2) Vec2 {
        return .fromSimd(self.simd() * @as(Simd2, @splat(180.0 / std.math.pi)));
    }

    pub fn normalize(self: Vec2) Vec2 {
        const len = self.length();
        if (len < std.math.floatEps(f32)) return .zero;

        return self.scale(1.0 / len);
    }

    pub fn format(
        self: @This(),
        writer: *std.Io.Writer,
    ) std.Io.Writer.Error!void {
        try writer.print("Vec2({d:.2}, {d:.2})", .{ self.x, self.y });
    }
};
pub const Vec3 = extern struct {
    pub const Simd3 = @Vector(3, f32);
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,

    pub const zero: Vec3 = .{ .x = 0, .y = 0, .z = 0 };
    pub const one: Vec3 = .{ .x = 1, .y = 1, .z = 1 };
    pub const x_axis: Vec3 = .{ .x = 1, .y = 0, .z = 0 };
    pub const y_axis: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    pub const z_axis: Vec3 = .{ .x = 0, .y = 0, .z = 1 };

    pub fn new(x: f32, y: f32, z: f32) Vec3 {
        return .{ .x = x, .y = y, .z = z };
    }
    pub fn fromSimd(vec: Simd3) Vec3 {
        return .{ .x = vec[0], .y = vec[1], .z = vec[2] };
    }
    pub fn fromArr(array: [3]f32) Vec3 {
        return .{ .x = array[0], .y = array[1], .z = array[2] };
    }
    pub fn simd(self: Vec3) Simd3 {
        return Simd3{ self.x, self.y, self.z };
    }
    pub fn arr(self: Vec3) [3]f32 {
        return .{ self.x, self.y, self.z };
    }
    pub fn xy(self: Vec4) Vec2 {
        return .new(self.x, self.y);
    }

    pub fn eq(self: Vec3, other: Vec3) bool {
        return @reduce(.And, self.simd() == other.simd());
    }
    pub fn neq(self: Vec3, other: Vec3) bool {
        return @reduce(.Or, self.simd() != other.simd());
    }
    pub fn add(self: Vec3, other: Vec3) Vec3 {
        return .fromSimd(self.simd() + other.simd());
    }
    pub fn sub(self: Vec3, other: Vec3) Vec3 {
        return .fromSimd(self.simd() - other.simd());
    }
    pub fn mul(self: Vec3, other: Vec3) Vec3 {
        return .fromSimd(self.simd() * other.simd());
    }
    pub fn div(self: Vec3, other: Vec3) Vec3 {
        return .fromSimd(self.simd() / other.simd());
    }
    pub fn negate(self: Vec3) Vec3 {
        return .fromSimd(-self.simd());
    }
    pub fn dot(self: Vec3, other: Vec3) f32 {
        return @reduce(.Add, self.simd() * other.simd());
    }
    pub fn lerp(self: Vec3, other: Vec3, t: f32) Vec3 {
        return self.add(other.sub(self).scale(t));
    }
    pub fn scale(self: Vec3, s: f32) Vec3 {
        return .fromSimd(self.simd() * @as(Simd3, @splat(s)));
    }
    pub fn length(self: Vec3) f32 {
        return @sqrt(self.dot(self));
    }

    pub fn toRadians(self: Vec3) Vec3 {
        return .fromSimd(self.simd() * @as(Simd3, @splat(std.math.pi / 180.0)));
    }
    pub fn toDegrees(self: Vec3) Vec3 {
        return .fromSimd(self.simd() * @as(Simd3, @splat(180.0 / std.math.pi)));
    }

    pub fn cross(self: Vec3, other: Vec3) Vec3 {
        const a = self.simd();
        const b = other.simd();

        const a_yzx = Simd3{ a[1], a[2], a[0] };
        const a_zxy = Simd3{ a[2], a[0], a[1] };

        const b_yzx = Simd3{ b[1], b[2], b[0] };
        const b_zxy = Simd3{ b[2], b[0], b[1] };

        return fromSimd(a_yzx * b_zxy - a_zxy * b_yzx);
    }
    pub fn normalize(self: Vec3) Vec3 {
        const len = self.length();
        if (len < std.math.floatEps(f32)) return .zero;

        return self.scale(1.0 / len);
    }

    pub fn format(
        self: @This(),
        writer: *std.Io.Writer,
    ) std.Io.Writer.Error!void {
        try writer.print("Vec3({d:.2}, {d:.2}, {d:.2})", .{ self.x, self.y, self.z });
    }
};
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
        return .new(v[0], v[1], v[2], v[3]);
    }
    pub fn simd(self: Vec4) Simd4 {
        return .{ self.x, self.y, self.z, self.w };
    }
    pub fn fromVec3(v: Vec3, w: f32) Vec4 {
        return .new(v.x, v.y, v.z, w);
    }
    pub fn xyz(self: Vec4) Vec3 {
        return .new(self.x, self.y, self.z);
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
pub const Mat4 = extern struct {
    m: [4][4]f32,

    pub const identity: Mat4 = .{ .m = .{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 1 } } };

    pub fn mul(self: Mat4, other: Mat4) Mat4 {
        var result: Mat4 = undefined;
        inline for (0..4) |row| {
            inline for (0..4) |col| {
                var sum: f32 = 0;

                inline for (0..4) |k| sum += self.m[row][k] * other.m[k][col];
                result.m[row][col] = sum;
            }
        }

        return result;
    }

    pub fn transpose(self: Mat4) Mat4 {
        var result: Mat4 = undefined;
        inline for (0..4) |r| {
            inline for (0..4) |c| {
                result.m[c][r] = self.m[r][c];
            }
        }

        return result;
    }

    pub fn fromComponents(c: [16]f32) Mat4 {
        return .{ .m = @bitCast(c) };
    }

    pub fn fromTranslation(t: Vec3) Mat4 {
        var result = Mat4.identity;
        result.m[0][3] = t.x;
        result.m[1][3] = t.y;
        result.m[2][3] = t.z;

        return result;
    }

    pub fn fromScale(s: Vec3) Mat4 {
        var result = Mat4.identity;
        result.m[0][0] = s.x;
        result.m[1][1] = s.y;
        result.m[2][2] = s.z;

        return result;
    }

    // pub fn fromTRS(translation: Vec3, rotation: Quat, scale: Vec3) Mat4 {
    //     const t = Mat4.fromTranslation(translation);
    //     const r = rotation.toMat4();
    //     const s = Mat4.fromScale(scale);

    //     return t.mul(r).mul(s);
    // }

    pub fn ortho(left: f32, right: f32, bottom: f32, top: f32, near: f32, far: f32) Mat4 {
        var result = Mat4.identity;
        result.m[0][0] = 2.0 / (right - left);
        result.m[1][1] = 2.0 / (top - bottom);
        result.m[2][2] = -2.0 / (far - near);
        result.m[0][3] = -(right + left) / (right - left);
        result.m[1][3] = -(top + bottom) / (top - bottom);
        result.m[2][3] = -(far + near) / (far - near);

        return result;
    }

    pub fn perspective(fov_y_radians: f32, aspect: f32, near: f32, far: f32) Mat4 {
        const f = 1.0 / @tan(fov_y_radians * 0.5);

        return .{ .m = .{ .{ f / aspect, 0, 0, 0 }, .{ 0, f, 0, 0 }, .{ 0, 0, (far + near) / (near - far), (2 * far * near) / (near - far) }, .{ 0, 0, -1, 0 } } };
    }

    /// Inverse of matrix created by `perspective()`, and only valid for that.
    pub fn invertPerspective(self: Mat4) Mat4 {
        const a_over_f = 1.0 / self.m[0][0];
        const one_over_f = 1.0 / self.m[1][1];
        const c = self.m[2][3];
        const d = self.m[2][2];

        var result = Mat4.identity;
        result.m[0][0] = a_over_f;
        result.m[1][1] = one_over_f;
        result.m[2][2] = 0;
        result.m[2][3] = -1;
        result.m[3][2] = 1.0 / c;
        result.m[3][3] = d / c;

        return result;
    }

    pub fn perspectiveReversedZInf(fov_y_radians: f32, aspect: f32, near: f32) Mat4 {
        const f = 1.0 / @tan(fov_y_radians * 0.5);

        return .{ .m = .{
            .{ f / aspect, 0, 0, 0 },
            .{ 0, f, 0, 0 },
            .{ 0, 0, 0, near },
            .{ 0, 0, 1, 0 },
        } };
    }

    pub fn invertPerspectiveReversedZInf(self: Mat4) Mat4 {
        const a_over_f = 1.0 / self.m[0][0];
        const one_over_f = 1.0 / self.m[1][1];
        const near = self.m[2][3];

        var result = Mat4.identity;
        result.m[0][0] = a_over_f;
        result.m[1][1] = one_over_f;
        result.m[2][2] = 0;
        result.m[2][3] = 1;
        result.m[3][2] = 1.0 / near;
        result.m[3][3] = 0;

        return result;
    }

    pub fn lookAt(eye: Vec3, target: Vec3, up: Vec3) Mat4 {
        const f = target.sub(eye).normalize();
        const s = up.cross(f).normalize();
        const u = f.cross(s);

        return .{ .m = .{
            .{ s.x, s.y, s.z, -s.dot(eye) },
            .{ u.x, u.y, u.z, -u.dot(eye) },
            .{ f.x, f.y, f.z, -f.dot(eye) },
            .{ 0, 0, 0, 1 },
        } };
    }

    /// Inverse of rotation+translation matrix, no scale
    pub fn invertRT(self: Mat4) Mat4 {
        const tx = self.m[0][3];
        const ty = self.m[1][3];
        const tz = self.m[2][3];

        var result: Mat4 = .{ .m = .{ .{ self.m[0][0], self.m[1][0], self.m[2][0], 0 }, .{ self.m[0][1], self.m[1][1], self.m[2][1], 0 }, .{ self.m[0][2], self.m[1][2], self.m[2][2], 0 }, .{ 0, 0, 0, 1 } } };

        result.m[0][3] = -(self.m[0][0] * tx + self.m[1][0] * ty + self.m[2][0] * tz);
        result.m[1][3] = -(self.m[0][1] * tx + self.m[1][1] * ty + self.m[2][1] * tz);
        result.m[2][3] = -(self.m[0][2] * tx + self.m[1][2] * ty + self.m[2][2] * tz);

        return result;
    }

    pub fn transformDirection(self: Mat4, v: Vec3) Vec3 {
        return .{
            .x = self.m[0][0] * v.x + self.m[0][1] * v.y + self.m[0][2] * v.z,
            .y = self.m[1][0] * v.x + self.m[1][1] * v.y + self.m[1][2] * v.z,
            .z = self.m[2][0] * v.x + self.m[2][1] * v.y + self.m[2][2] * v.z,
        };
    }

    pub fn mulVec4(self: Mat4, v: Vec4) Vec4 {
        const s = v.simd();
        return .new(
            @reduce(.Add, @as(Vec4.Simd4, self.m[0]) * s),
            @reduce(.Add, @as(Vec4.Simd4, self.m[1]) * s),
            @reduce(.Add, @as(Vec4.Simd4, self.m[2]) * s),
            @reduce(.Add, @as(Vec4.Simd4, self.m[3]) * s),
        );
    }

    pub fn components(self: Mat4) [16]f32 {
        return @bitCast(self.m);
    }

    pub fn format(
        self: @This(),
        writer: *std.Io.Writer,
    ) std.Io.Writer.Error!void {
        const m = self.m;
        return writer.print(
            \\Mat4(
            \\    [{d:6.2}, {d:6.2}, {d:6.2}, {d:6.2}]
            \\    [{d:6.2}, {d:6.2}, {d:6.2}, {d:6.2}]
            \\    [{d:6.2}, {d:6.2}, {d:6.2}, {d:6.2}]
            \\    [{d:6.2}, {d:6.2}, {d:6.2}, {d:6.2}]
            \\)
        , .{
            m[0][0], m[0][1], m[0][2], m[0][3],
            m[1][0], m[1][1], m[1][2], m[1][3],
            m[2][0], m[2][1], m[2][2], m[2][3],
            m[3][0], m[3][1], m[3][2], m[3][3],
        });
    }
};

// Math helpers
pub fn saturate(x: f32) f32 {
    return @min(@max(x, 0.0), 1.0);
}
pub inline fn smoothstep(e0: f32, e1: f32, x: f32) f32 {
    const t = saturate((x - e0) / @max(e1 - e0, 0.000001));
    return t * t * (3.0 - 2.0 * t);
}

pub fn Buffer(comptime T: type) type {
    if (!is_spirv) return extern struct { data: [*]T };
    return extern struct { data: spirvType(.{ .runtime_array = T }) };
}

pub fn ReadonlyBuffer(comptime T: type) type {
    if (!is_spirv) return extern struct { data: [*]const T };
    return extern struct {
        data: spirvType(.{ .runtime_array = T }),
        pub const readonly = true;
    };
}

pub fn Image(comptime dim: std.lang.Type.Spirv.Image.Dimensionality) type {
    if (!is_spirv) return void;
    return spirvType(.{ .image = .{
        .usage = .{ .sampled = f32 },
        .format = .unknown,
        .dim = dim,
        .depth = .not_depth,
        .arrayed = false,
        .multisampled = false,
        .access = .unknown,
    } });
}

pub fn SampledImage(comptime dim: std.lang.Type.Spirv.Image.Dimensionality) type {
    if (!is_spirv) return void;

    const Img = spirvType(.{ .image = .{
        .usage = .{ .sampled = f32 },
        .format = .unknown,
        .dim = dim,
        .depth = .not_depth,
        .arrayed = false,
        .multisampled = false,
        .access = .unknown,
    } });

    return spirvType(.{ .sampled_image = Img });
}

pub fn uniform(comptime binding: u32, comptime name: [:0]const u8, comptime kind: Resource.Kind, comptime vis: Resource.Visibility, comptime T: type) type {
    return struct {
        pub const resource: Resource = .{ .binding = binding, .name = name, .kind = kind, .visibility = vis };
        pub const Data = T;
        pub const ptr = doExtern(.uniform, T, .{
            .name = name,
            .decoration = .{ .descriptor = .{ .set = 0, .binding = binding } },
        });
    };
}

pub fn storage(comptime binding: u32, comptime name: [:0]const u8, comptime kind: Resource.Kind, comptime vis: Resource.Visibility, comptime T: type) type {
    return struct {
        pub const resource: Resource = .{ .binding = binding, .name = name, .kind = kind, .visibility = vis };
        pub const Data = T;
        pub const ptr = doExtern(.storage_buffer, ReadonlyBuffer(T), .{
            .name = name,
            .decoration = .{ .descriptor = .{ .set = 0, .binding = binding } },
        });
    };
}

pub fn storageRw(comptime binding: u32, comptime name: [:0]const u8, comptime kind: Resource.Kind, comptime vis: Resource.Visibility, comptime T: type) type {
    return struct {
        pub const resource: Resource = .{ .binding = binding, .name = name, .kind = kind, .visibility = vis };
        pub const Data = T;
        pub const ptr = doExtern(.storage_buffer, Buffer(T), .{
            .name = name,
            .decoration = .{ .descriptor = .{ .set = 0, .binding = binding } },
        });
    };
}

pub fn texture(comptime binding: u32, comptime name: [:0]const u8, comptime kind: Resource.Kind, comptime vis: Resource.Visibility, comptime Tex: type) type {
    return struct {
        pub const resource: Resource = .{ .binding = binding, .name = name, .kind = kind, .visibility = vis };
        pub const Data = Tex;
        pub const ptr = doExtern(.constant, Tex, .{
            .name = name,
            .decoration = .{ .descriptor = .{ .set = 0, .binding = binding } },
        });
    };
}

pub inline fn workgroupVar(comptime T: type, comptime name: [:0]const u8) @TypeOf(doExtern(workgroup_addrspace, T, .{ .name = name })) {
    return doExtern(workgroup_addrspace, T, .{ .name = name });
}

pub fn fetch2D(tex: anytype, x: u32, y: u32) Vec4 {
    if (!is_spirv) return .zero;

    const coord = @Vector(2, i32){ @intCast(x), @intCast(y) };
    return .fromSimd(asm volatile (
        \\%ret_ty = OpTypeVector %f32 4
        \\%ret = OpImageFetch %ret_ty %tex %coord
        : [ret] "" (-> Vec4.Simd4),
        : [tex] "" (tex.*),
          [coord] "" (coord.simd()),
    ));
}
pub fn sample2D(tex: anytype, uv: Vec2) Vec4 {
    return if (is_spirv) .fromSimd(spirv.imageSampleImplicitLod(tex, uv.simd())) else .zero;
}
pub fn sampleCube(tex: anytype, dir: Vec3) Vec4 {
    return if (is_spirv) .fromSimd(spirv.imageSampleImplicitLod(tex, dir.simd())) else .zero;
}

pub fn Native(comptime T: type) type {
    return if (@typeInfo(T) == .@"struct") @TypeOf(@as(T, undefined).simd()) else T;
}
fn fromNative(comptime T: type, v: Native(T)) T {
    return if (@typeInfo(T) == .@"struct") T.fromSimd(v) else v;
}
fn toNative(v: anytype) Native(@TypeOf(v)) {
    return if (@typeInfo(@TypeOf(v)) == .@"struct") v.simd() else v;
}

pub fn loadInputs(comptime S: type) S {
    var out: S = undefined;

    const info = @typeInfo(S).@"struct";
    const s_name = @typeName(S);
    const last = comptime std.mem.findLast(u8, s_name, ".").?;
    const extern_name = comptime s_name[last + 1 ..];

    inline for (info.field_names, info.field_types, 0..) |name, T, i| {
        const p = comptime doExtern(.input, Native(T), .{
            .name = extern_name ++ "_in_" ++ name,
            .decoration = .{ .location = i },
        });

        @field(out, name) = fromNative(T, p.*);
    }

    return out;
}
pub fn storeOutputs(comptime S: type, v: S) void {
    const info = @typeInfo(S).@"struct";
    const s_name = @typeName(S);
    const last = comptime std.mem.findLast(u8, s_name, ".").?;
    const extern_name = comptime s_name[last + 1 ..];

    inline for (info.field_names, info.field_types, 0..) |name, T, i| {
        const p = comptime doExtern(.output, Native(T), .{
            .name = extern_name ++ "_out_" ++ name,
            .decoration = .{ .location = i },
        });

        p.* = toNative(@field(v, name));
    }
}

const position_out = doExtern(.output, Vec4.Simd4, .{ .name = "position" });
const frag_coord_in = doExtern(.input, Vec4.Simd4, .{ .name = "frag_coord" });
const vertex_index_in = doExtern(.input, u32, .{ .name = "vertex_index" });
const color_out = doExtern(.output, Vec4.Simd4, .{ .name = "color", .decoration = .{ .location = 0 } });
const global_invocation_id_in = doExtern(.input, Simd3U32, .{ .name = "global_invocation_id" });
const workgroup_id_in = doExtern(.input, Simd3U32, .{ .name = "workgroup_id" });
const local_invocation_id_in = doExtern(.input, Simd3U32, .{ .name = "local_invocation_id" });

pub fn setPosition(v: Vec4) void {
    if (is_spirv) position_out.* = v.simd();
}
pub fn fragCoord() Vec4 {
    return if (is_spirv) .fromSimd(frag_coord_in.*) else .{};
}
pub fn vertexIndex() u32 {
    return if (is_spirv) vertex_index_in.* else 0;
}
pub fn setColor(v: Vec4) void {
    if (is_spirv) color_out.* = v.simd();
}
pub fn globalInvocationId() Simd3U32 {
    return if (is_spirv) global_invocation_id_in.* else .{ 0, 0, 0 };
}
pub fn workgroupId() Simd3U32 {
    return if (is_spirv) workgroup_id_in.* else .{ 0, 0, 0 };
}
pub fn localInvocationId() Simd3U32 {
    return if (is_spirv) local_invocation_id_in.* else .{ 0, 0, 0 };
}

pub fn workgroupBarrier() void {
    if (!is_spirv) return;

    asm volatile (
        \\OpMemoryBarrier %mem %sem
        :
        : [mem] "" (@as(u32, 2)),
          [sem] "" (@as(u32, 0x108)),
    );
}

inline fn atomicU32(comptime op: []const u8, ptr: *allowzero addrspace(workgroup_addrspace) u32, value: u32) u32 {
    return asm volatile ("%u32 = OpTypeInt 32 0\n%ret = " ++ op ++ " %u32 %ptr %scope %sem %value"
        : [ret] "" (-> u32),
        : [ptr] "" (ptr),
          [scope] "c" (@as(u32, 2)),
          [sem] "c" (@as(u32, 0)),
          [value] "" (value),
    );
}

pub fn atomicMinWorkgroup(ptr: *allowzero addrspace(workgroup_addrspace) u32, value: u32) u32 {
    if (!is_spirv) return 0;
    return atomicU32("OpAtomicUMin", ptr, value);
}
pub fn atomicMaxWorkgroup(ptr: *allowzero addrspace(workgroup_addrspace) u32, value: u32) u32 {
    if (!is_spirv) return 0;
    return atomicU32("OpAtomicUMax", ptr, value);
}
pub fn atomicAddWorkgroup(ptr: *allowzero addrspace(workgroup_addrspace) u32, value: u32) u32 {
    if (!is_spirv) return 0;
    return atomicU32("OpAtomicIAdd", ptr, value);
}

pub fn discardFragment() void {
    if (!is_spirv) return;
    asm volatile ("OpDemoteToHelperInvocation");
}
pub fn fwidth(v: f32) f32 {
    if (!is_spirv) return 0;
    return asm volatile (
        \\%ty = OpTypeFloat 32
        \\%ret = OpFwidth %ty %v
        : [ret] "" (-> f32),
        : [v] "" (v),
    );
}

pub fn collectResources(comptime T: type) []const Resource {
    comptime {
        var result: []const Resource = &.{};

        const info = @typeInfo(T).@"struct";
        for (info.decl_names) |nm| {
            if (std.mem.eql(u8, nm, "resources")) continue;

            const v = @field(T, nm);
            const Type = @TypeOf(v);
            switch (@typeInfo(Type)) {
                .@"struct", .@"union", .@"enum", .@"opaque" => {},
                else => continue,
            }

            if (!@hasDecl(v, "resource")) continue;
            result = result ++ .{v.resource};
        }

        return result;
    }
}

// BS fix, we do this instead of exporting them in collectResources because it gets optimized out.
pub fn exportFns() void {
    comptime {
        if (!is_spirv) return;
        const shader = @import("root");

        const info = @typeInfo(shader).@"struct";
        for (info.decl_names) |nm| {
            const v = @field(shader, nm);

            switch (@typeInfo(@TypeOf(v))) {
                .@"fn" => {
                    if (std.mem.eql(u8, nm, "vertexMain") or
                        std.mem.eql(u8, nm, "fragmentMain") or
                        std.mem.eql(u8, nm, "computeMain")) @export(&v, .{ .name = nm });
                    continue;
                },
                else => {},
            }
        }
    }
}
