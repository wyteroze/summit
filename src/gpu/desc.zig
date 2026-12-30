// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const core = @import("../core/core.zig");
const types = @import("types.zig");
const platform_types = @import("../platform/types.zig");
const shaders = @import("../shaders/shaders.zig");

pub const Resource = shaders.interface.Resource;
pub const Backend = enum { gl, d3d11, d3d12, vulkan };

pub const BoundResource = struct {
    name: [:0]const u8,
    handle: union(Resource.Kind) {
        uniform_buffer: types.BufferHandle,
        texture: types.ImageHandle,
        sampler: types.SamplerHandle,
        storage_buffer: types.BufferHandle,
        storage_buffer_rw: types.BufferHandle,
    },
};

pub const BufferDesc = struct {
    name: [:0]const u8,
    type: types.BufferType = .vertex,
    usage: types.BufferUsage = .default,
    data: ?[]const u8 = null,
    size: u32 = 0,
    /// This usually isn't needed unless type == .storage, otherwise it's the byte size of one element.
    stride: u32 = 0,
};

pub const SamplerDesc = struct {
    wrap_u: types.WrapType = .repeat,
    wrap_v: types.WrapType = .repeat,
    mag_filter: types.FilterType = .linear,
    min_filter: types.FilterType = .linear,
    mip_filter: types.FilterType = .linear,
};

pub const ImageDesc = struct {
    name: [:0]const u8,
    width: u32,
    height: u32,
    format: types.PixelFormat,
    data: ?[]const u8 = null,
    dimension: types.Dimension = .@"2d",
    is_render_target: bool = false,
    sampler: ?types.SamplerHandle = null,
};

pub const VertexAttr = struct {
    offset: i32,
    format: VertexFormat,
};

pub const VertexFormat = enum { float2, float3, float4, ubyte4_norm };

pub const ColorWriteMask = packed struct {
    red: bool,
    green: bool,
    blue: bool,
    alpha: bool,

    pub fn all() ColorWriteMask {
        return .{ .red = true, .green = true, .blue = true, .alpha = true };
    }
    pub fn none() ColorWriteMask {
        return .{ .red = false, .green = false, .blue = false, .alpha = false };
    }
};

pub const PrimitiveTopology = enum { tris, lines };
pub const PipelineDesc = struct {
    name: [:0]const u8,
    shader: types.ShaderHandle,
    layout: []const VertexAttr,
    resources: []const Resource,
    topology: PrimitiveTopology = .tris,
    index_type: types.IndexType = .uint32,
    cull_mode: CullMode = .back,
    depth_write: bool = false,
    color_write_mask: ColorWriteMask = .all(),
    alpha_blend_enabled: bool = false,
    /// Null = no depth attachment
    depth_format: ?types.PixelFormat = .d32,
    /// Null = no color attachment
    color_format: ?types.PixelFormat = .bgra8,
    comparison_func: types.ComparisonFunc = .greater_equal,
};

pub const ComputePipelineDesc = struct {
    name: [:0]const u8,
    shader: types.ShaderHandle,
    resources: []const Resource,
};

pub const CullMode = enum { none, front, back };

pub const PassDesc = struct {
    width: u32,
    height: u32,
    clear_color: ?core.Color = null,
    clear_depth: ?f32 = null,
    depth_target: ?types.DepthTargetHandle = null,
    color_target: ?types.RenderTargetHandle = null,
};

// TODO: The [4] (or similar in other places) is a remnant
// of what SokolBackend required, they should be turned into regular
// []'s in the future.
pub const Bindings = struct {
    vertex_buffers: [4]?types.BufferHandle = @splat(null),
    index_buffer: ?types.BufferHandle = null,
    resources: []const BoundResource = &.{},
};

pub const ShaderStage = enum { vertex, fragment, compute };
pub const ShaderStageDesc = struct {
    name: [:0]const u8,
    stage: ShaderStage,
    source: [:0]const u8,
    entrypoint: [:0]const u8 = "main",
};

pub const ShaderDesc = struct { stages: []const ShaderStageDesc };

pub const SwapchainDesc = struct {
    surface_handle: platform_types.SurfaceHandle,
    size: [2]u32,
};
