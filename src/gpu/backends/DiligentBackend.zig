// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const builtin = @import("builtin");
const Perf = @import("../../perf/Perf.zig");
const desc = @import("../desc.zig");
const types = @import("../types.zig");
const diligent = @import("diligent");
const graphics = diligent.graphics;
const engines = graphics.engines;
const primitives = diligent.primitives;
const build_opts = @import("build_options");

fn summitFilterToDiligent(filter: types.FilterType) graphics.types.FilterType {
    return switch (filter) {
        .linear => .linear,
        .nearest => .point,
    };
}

fn summitComparisonFuncToDiligent(func: types.ComparisonFunc) graphics.types.ComparisonFunction {
    return switch (func) {
        .less => .less,
        .less_equal => .less_equal,
        .greater => .greater,
        .greater_equal => .greater_equal,
        .always => .always,
        .never => .never,
        .equal => .equal,
        .not_equal => .not_equal,
    };
}

fn summitWrapToDiligent(wrap: types.WrapType) graphics.types.TextureAddressMode {
    return switch (wrap) {
        .clamp => .clamp,
        .repeat => .wrap,
    };
}

fn summitPixelFormatToDiligent(format: types.PixelFormat) graphics.types.TextureFormat {
    return switch (format) {
        .rgba8 => .rgba8_unorm_srgb,
        .rgba16f => .rgba16_float,
        .d24_s8 => .d24_unorm_s8_uint,
        .d32 => .d32_float,
        .r8_unorm => .r8_unorm,
        .bgra8 => .bgra8_unorm_srgb,
    };
}

fn summitVisibilityToDiligent(vis: desc.Resource.Visibility) graphics.types.ShaderType {
    return switch (vis) {
        .vertex => .{ .vertex = true },
        .fragment => .{ .pixel = true },
        .compute => .{ .compute = true },
        .vertex_fragment => .{ .vertex = true, .pixel = true },
    };
}

fn summitShaderStageToDiligent(stage: desc.ShaderStage) graphics.types.ShaderType {
    return switch (stage) {
        .vertex => .{ .vertex = true },
        .fragment => .{ .pixel = true },
        .compute => .{ .compute = true },
    };
}

fn summitDimensionToDiligent(dimension: types.Dimension) graphics.types.ResourceDimension {
    return switch (dimension) {
        .@"2d" => .tex_2d,
        .cube => .tex_cube,
    };
}

/// Caller owns the returned slice
fn buildResourceVars(
    allocator: std.mem.Allocator,
    resources: []const desc.Resource,
) ![]graphics.types.ShaderResourceVariableDesc {
    const vars = try allocator.alloc(graphics.types.ShaderResourceVariableDesc, resources.len);
    errdefer allocator.free(vars);

    for (resources, vars) |r, *v| v.* = .{
        .shader_stages = summitVisibilityToDiligent(r.visibility),
        .name = r.name.ptr,
        .type = .dynamic,
    };

    return vars;
}

// For ShaderHandle
const Shader = struct {
    vs: ?graphics.Shader = null,
    ps: ?graphics.Shader = null,
    cs: ?graphics.Shader = null,

    fn release(self: *Shader) void {
        if (self.vs) |s| s.release();
        if (self.ps) |s| s.release();
        if (self.cs) |s| s.release();
        self.* = .{};
    }

    fn fromHandle(h: types.ShaderHandle) *Shader {
        return @ptrCast(@alignCast(h));
    }
};

// For ComputePipelineHandle
const ComputePipeline = struct {
    pso: graphics.PipelineState,
    srb: graphics.ShaderResourceBinding,

    fn fromHandle(h: types.ComputePipelineHandle) *ComputePipeline {
        return @ptrCast(@alignCast(h));
    }
};

fn findVariable(
    srb: graphics.ShaderResourceBinding,
    stages: []const graphics.types.ShaderType,
    name: [:0]const u8,
) ?graphics.ShaderResourceVariable {
    var buf: [128]u8 = undefined;
    const suffixed = std.mem.printSentinel(&buf, "{s}_0", .{name}, 0) catch null;
    for (stages) |stage| {
        if (srb.getVariableByName(stage, name)) |v| return v;
        if (suffixed) |s| if (srb.getVariableByName(stage, s)) |v| return v;
    }

    return null;
}

/// Binds each resource to the first stage in `stages` that has a variable with that name.
fn bindResources(
    srb: graphics.ShaderResourceBinding,
    stages: []const graphics.types.ShaderType,
    resources: []const desc.BoundResource,
) !void {
    for (resources) |res| {
        var found = false;
        var buf: [128]u8 = undefined;
        const suffixed = std.mem.printSentinel(&buf, "{s}_0", .{res.name}, 0) catch null;

        for (stages) |stage| {
            const vari = srb.getVariableByName(stage, res.name) orelse
                (if (suffixed) |s| srb.getVariableByName(stage, s) else null) orelse continue;
            found = true;
            try setVariable(vari, res.handle);
        }

        if (!found) std.log.warn("No variable named '{s}'", .{res.name});
    }
}

fn setVariable(vari: graphics.ShaderResourceVariable, handle: anytype) !void {
    switch (handle) {
        .uniform_buffer => |ub| {
            const buf: graphics.Buffer = .{ .raw = @ptrCast(@alignCast(ub)) };
            vari.set(buf.asDeviceObject(), .{});
        },
        .storage_buffer => |sb| {
            const buf: graphics.Buffer = .{ .raw = @ptrCast(@alignCast(sb)) };
            vari.set(buf.getDefaultView(.shader_resource).asDeviceObject(), .{});
        },
        .storage_buffer_rw => |sb| {
            const buf: graphics.Buffer = .{ .raw = @ptrCast(@alignCast(sb)) };
            vari.set(buf.getDefaultView(.unordered_access).asDeviceObject(), .{});
        },
        .texture => |tx| {
            const tex: graphics.Texture = .{ .raw = @ptrCast(@alignCast(tx)) };
            const view = tex.getDefaultView(.shader_resource) orelse
                return error.ImageNotShaderResource;

            vari.set(view.asDeviceObject(), .{});
        },
        .sampler => |sm| {
            const smp: graphics.Sampler = .{ .raw = @ptrCast(@alignCast(sm)) };
            vari.set(smp.asDeviceObject(), .{});
        },
    }
}

// For PipelineHandle
const Pipeline = struct {
    pso: graphics.PipelineState,
    srb: graphics.ShaderResourceBinding,
    index_type: graphics.types.ValueType,
    has_index_buffer: bool = false,

    fn fromHandle(h: types.PipelineHandle) *Pipeline {
        return @ptrCast(@alignCast(h));
    }
};

const candidates = .{
    .{ .name = "d3d12", .decl = "GraphicsEngineD3D12", .enabled = build_opts.backends.d3d12 },
    .{ .name = "d3d11", .decl = "GraphicsEngineD3D11", .enabled = build_opts.backends.d3d11 },
    .{ .name = "vulkan", .decl = "GraphicsEngineVulkan", .enabled = build_opts.backends.vulkan },
    .{ .name = "gl", .decl = "GraphicsEngineOpenGL", .enabled = build_opts.backends.gl },
};

fn tryBackend(
    comptime Engine: type,
    zig_alloc: *primitives.MemoryAllocator.ZigAllocator,
) !struct { graphics.EngineFactory, graphics.RenderDevice, graphics.DeviceContext } {
    const factory = try Engine.loadAndGetFactory(zig_alloc);
    const device, const context = try factory.createDeviceAndContexts(.{});

    return .{ factory.asBase(), device, context };
}

fn isEnabled(comptime b: desc.Backend) bool {
    return switch (b) {
        .d3d12 => build_opts.backends.d3d12,
        .d3d11 => build_opts.backends.d3d11,
        .vulkan => build_opts.backends.vulkan,
        .gl => build_opts.backends.gl,
    };
}

fn EngineOf(comptime b: desc.Backend) type {
    return switch (b) {
        .d3d12 => engines.GraphicsEngineD3D12,
        .d3d11 => engines.GraphicsEngineD3D11,
        .vulkan => engines.GraphicsEngineVulkan,
        .gl => engines.GraphicsEngineOpenGL,
    };
}

// I swear I've duplicated this enum like five times now
const PerfCategory = Perf.Category("Gpu.DiligentBackend");
const DiligentBackend = @This();
factory: graphics.EngineFactory,
device: graphics.RenderDevice,
context: graphics.DeviceContext,
alloc: *primitives.MemoryAllocator.ZigAllocator,
backend: desc.Backend,

pub fn init(allocator: std.mem.Allocator) !DiligentBackend {
    const zig_alloc = try allocator.create(primitives.MemoryAllocator.ZigAllocator);
    errdefer allocator.destroy(zig_alloc);
    zig_alloc.* = .init(allocator);

    inline for (comptime std.meta.tags(desc.Backend)) |b| {
        if (comptime isEnabled(b)) {
            if (tryBackend(EngineOf(b), zig_alloc)) |r| {
                std.log.info("Using graphics backend '{s}'", .{@tagName(b)});
                return .{
                    .factory = r[0],
                    .device = r[1],
                    .context = r[2],
                    .alloc = zig_alloc,
                    .backend = b,
                };
            } else |err| {
                std.log.warn("Graphics backend '{s}' failed: {s}", .{ @tagName(b), @errorName(err) });
            }
        }
    }

    return error.NoGraphicsBackendAvailable;
}

pub fn deinit(self: *DiligentBackend) void {
    self.context.flush();
    self.context.waitForIdle();
    self.context.release();
    self.device.release();
    self.alloc.allocator.destroy(self.alloc);
}

// Buffer

pub fn createBuffer(self: *DiligentBackend, d: desc.BufferDesc) !types.BufferHandle {
    const z = PerfCategory.beginZone(@src(), "Create buffer");
    defer PerfCategory.endZone(z);

    if (d.type == .storage and d.stride == 0)
        return error.InvalidStride;

    const size = if (d.data) |data| data.len else d.size;

    const b = try self.device.createBuffer(.{
        .name = d.name,
        .size = size,
        .bind_flags = switch (d.type) {
            .index => .{ .index_buffer = true },
            .vertex => .{ .vertex_buffer = true },
            .uniform => .{ .uniform_buffer = true },
            .storage => .{ .shader_resource = true, .unordered_access = true },
        },
        .usage = switch (d.usage) {
            .default => .default,
            .immutable => .immutable,
            .dynamic, .stream => .dynamic,
            .readback => .staging,
        },
        .cpu_access_flags = switch (d.usage) {
            .default, .immutable => .{},
            .dynamic, .stream => .{ .write = true },
            .readback => .{ .read = true },
        },
        .element_byte_stride = d.stride,
        .buffer_mode = if (d.type == .storage) .structured else .undefined,
    }, if (d.data) |data| .{
        .data = data.ptr,
        .data_size = data.len,
    } else null);

    return @ptrCast(b.raw);
}

pub fn updateBuffer(self: *DiligentBackend, h: types.BufferHandle, data: []const u8) !void {
    const z = PerfCategory.beginZone(@src(), "Update buffer");
    defer PerfCategory.endZone(z);

    const buffer: graphics.Buffer = .{ .raw = @ptrCast(@alignCast(h)) };
    const d = buffer.getDesc();

    switch (d.usage) {
        .default => self.context.updateBuffer(buffer, 0, data, .transition),
        .dynamic => {
            const mapped = self.context.mapBuffer(buffer, .write, .{ .discard = true }) orelse return error.BufferMapFailed;
            defer self.context.unmapBuffer(buffer, .write);

            const dest: [*]u8 = @ptrCast(mapped);
            @memcpy(dest[0..data.len], data);
        },
        .staging => {
            if (!d.cpu_access_flags.write) return error.BufferNotWritable;

            const mapped = self.context.mapBuffer(buffer, .write, .{}) orelse return error.BufferMapFailed;
            defer self.context.unmapBuffer(buffer, .write);

            const dest: [*]u8 = @ptrCast(mapped);
            @memcpy(dest[0..data.len], data);
        },
        .immutable => return error.UnableToUpdateImmutableBuffer,
        .unified, .sparse => return error.UnsupportedBufferUsage,
    }
}

pub fn destroyBuffer(_: *DiligentBackend, h: types.BufferHandle) void {
    const z = PerfCategory.beginZone(@src(), "Destroy buffer");
    defer PerfCategory.endZone(z);
    const buffer: graphics.Buffer = .{ .raw = @ptrCast(@alignCast(h)) };
    buffer.release();
}

// Sampler

pub fn createSampler(self: *DiligentBackend, d: desc.SamplerDesc) !types.SamplerHandle {
    const z = PerfCategory.beginZone(@src(), "Create sampler");
    defer PerfCategory.endZone(z);

    const sampler = try self.device.createSampler(.{
        .min_filter = summitFilterToDiligent(d.min_filter),
        .mag_filter = summitFilterToDiligent(d.mag_filter),
        .mip_filter = summitFilterToDiligent(d.mip_filter),
        .address_u = summitWrapToDiligent(d.wrap_u),
        .address_v = summitWrapToDiligent(d.wrap_v),
    });

    return @ptrCast(sampler.raw);
}

pub fn destroySampler(_: *DiligentBackend, h: types.SamplerHandle) void {
    const sampler: graphics.Sampler = .{ .raw = @ptrCast(@alignCast(h)) };
    sampler.release();
}

pub fn setSampler(_: *DiligentBackend, i: types.ImageHandle, s: types.SamplerHandle) void {
    const tex: graphics.Texture = .{ .raw = @ptrCast(@alignCast(i)) };
    const sampler: graphics.Sampler = .{ .raw = @ptrCast(@alignCast(s)) };

    const view = tex.getDefaultView(.shader_resource) orelse return;
    view.setSampler(sampler);
}

// Image

pub fn createImage(self: *DiligentBackend, d: desc.ImageDesc) !types.ImageHandle {
    const z = PerfCategory.beginZone(@src(), "Create image");
    defer PerfCategory.endZone(z);

    const is_depth = switch (d.format) {
        .d24_s8, .d32 => true,
        else => false,
    };

    const stride: u64 = switch (d.format) {
        .bgra8, .rgba8, .d24_s8, .d32 => 4,
        .rgba16f => 8,
        .r8_unorm => 1,
    };

    const dynamic = is_depth or d.is_render_target;

    const tex_desc: graphics.types.TextureDesc = .{
        .name = d.name,
        .type = summitDimensionToDiligent(d.dimension),
        .array_size_or_depth = switch (d.dimension) {
            .@"2d" => .{ .array_size = 1 },
            .cube => .{ .array_size = 6 },
        },
        .width = d.width,
        .height = d.height,
        .mip_levels = 1,
        .format = summitPixelFormatToDiligent(d.format),
        .bind_flags = .{
            .shader_resource = true,
            .depth_stencil = is_depth,
            .render_target = d.is_render_target,
        },
        .usage = if (dynamic) .default else .immutable,
    };

    const row_stride = @as(u64, d.width) * stride;

    var subres: [6]graphics.types.TextureSubresData = undefined;

    const tex_data: ?graphics.types.TextureData = blk: {
        if (dynamic) break :blk null;
        const bytes = d.data orelse return error.MissingImageData;

        if (d.dimension == .cube) {
            const face_size = row_stride * d.height;
            if (bytes.len < face_size * 6) return error.ImageDataTooSmall;

            for (&subres, 0..) |*s, face| {
                s.* = .{
                    .data = bytes.ptr + face * face_size,
                    .stride = row_stride,
                };
            }

            break :blk .{
                .sub_resources = &subres,
                .num_subresources = 6,
            };
        } else {
            if (bytes.len < row_stride * d.height) return error.ImageDataTooSmall;

            subres[0] = .{ .data = bytes.ptr, .stride = row_stride };
            break :blk .{
                .sub_resources = &subres,
                .num_subresources = 1,
            };
        }
    };

    const image = try self.device.createTexture(tex_desc, tex_data);
    if (d.sampler) |s| blk: {
        const view = image.getDefaultView(.shader_resource) orelse break :blk;
        view.setSampler(.{ .raw = @ptrCast(@alignCast(s)) });
    }

    return @ptrCast(image.raw);
}

pub fn destroyImage(_: *DiligentBackend, h: types.ImageHandle) void {
    const z = PerfCategory.beginZone(@src(), "Destroy image");
    defer PerfCategory.endZone(z);

    const texture: graphics.Texture = .{ .raw = @ptrCast(@alignCast(h)) };
    texture.release();
}

// Pipeline

pub fn createPipeline(self: *DiligentBackend, d: desc.PipelineDesc) !types.PipelineHandle {
    const z = PerfCategory.beginZone(@src(), "Create pipeline");
    defer PerfCategory.endZone(z);

    const allocator = self.alloc.allocator;
    if (d.index_type == .none) return error.InvalidIndexType;

    const shader: *Shader = .fromHandle(d.shader);

    var gp: graphics.types.GraphicsPipelineDesc = .{};
    gp.rasterizer_desc.cull_mode = switch (d.cull_mode) {
        .none => .none,
        .front => .front,
        .back => .back,
    };

    gp.blend_desc.render_targets[0].render_target_write_mask = .{
        .red = d.color_write_mask.red,
        .green = d.color_write_mask.green,
        .blue = d.color_write_mask.blue,
        .alpha = d.color_write_mask.alpha,
    };

    gp.depth_stencil_desc.depth_func = summitComparisonFuncToDiligent(d.comparison_func);

    if (d.depth_format) |df| {
        gp.dsv_format = summitPixelFormatToDiligent(df);
        gp.depth_stencil_desc.depth_enable = true;
        gp.depth_stencil_desc.depth_write_enable = d.depth_write;
    } else {
        gp.dsv_format = .unknown;
        gp.depth_stencil_desc.depth_enable = false;
        gp.depth_stencil_desc.depth_write_enable = false;
    }

    if (d.color_format) |cf| {
        gp.num_render_targets = 1;
        gp.rtv_formats[0] = summitPixelFormatToDiligent(cf);
    } else {
        gp.num_render_targets = 0;
        gp.rtv_formats[0] = .unknown;
    }

    if (d.alpha_blend_enabled) {
        const rt0 = &gp.blend_desc.render_targets[0];
        rt0.blend_enable = true;
        rt0.src_blend = .src_alpha;
        rt0.dest_blend = .inv_src_alpha;
        rt0.src_blend_alpha = .src_alpha;
        rt0.dest_blend_alpha = .inv_src_alpha;
    }

    // Input layout
    const layout_elems = try allocator.alloc(graphics.types.LayoutElement, d.layout.len);
    defer allocator.free(layout_elems);

    for (d.layout, layout_elems, 0..) |attr, *elem, i| {
        elem.* = .{
            .input_index = @intCast(i),
            .buffer_slot = 0,
            .num_components = switch (attr.format) {
                .float2 => 2,
                .float3 => 3,
                .float4, .ubyte4_norm => 4,
            },
            .value_type = if (attr.format == .ubyte4_norm) .uint8 else .float32,
            .is_normalized = attr.format == .ubyte4_norm,
            .relative_offset = @intCast(attr.offset),
        };
    }

    gp.input_layout = .{
        .layout_elements = layout_elems.ptr,
        .num_elements = @intCast(layout_elems.len),
    };

    gp.primitive_topology = switch (d.topology) {
        .tris => .triangle_list,
        .lines => .line_list,
    };

    // Resource layout
    const vars = try buildResourceVars(allocator, d.resources);
    defer allocator.free(vars);

    const pso = try self.device.createGraphicsPipelineState(.{
        .base = .{
            .pso_desc = .{
                .name = d.name,
                .pipeline_type = .graphics,
                .resource_layout = .{
                    .default_variable_type = .dynamic,
                    .variables = vars.ptr,
                    .num_variables = @intCast(vars.len),
                },
            },
        },
        .graphics_pipeline = gp,
        .vertex_shader = if (shader.vs) |s| s.raw else null,
        .pixel_shader = if (shader.ps) |s| s.raw else null,
    });
    errdefer pso.release();

    const srb = try pso.createShaderResourceBinding(true);
    errdefer srb.release();

    const pipeline = try allocator.create(Pipeline);
    pipeline.* = .{
        .pso = pso,
        .srb = srb,
        .index_type = switch (d.index_type) {
            .uint16 => .uint16,
            .uint32 => .uint32,
            .none => unreachable,
        },
    };

    return @ptrCast(pipeline);
}

pub fn destroyPipeline(self: *DiligentBackend, h: types.PipelineHandle) void {
    const z = PerfCategory.beginZone(@src(), "Destroy pipeline");
    defer PerfCategory.endZone(z);

    const pipeline: *Pipeline = .fromHandle(h);
    pipeline.srb.release();
    pipeline.pso.release();
    self.alloc.allocator.destroy(pipeline);
}

pub fn applyPipeline(self: *DiligentBackend, h: types.PipelineHandle) void {
    const z = PerfCategory.beginZone(@src(), "Apply pipeline");
    defer PerfCategory.endZone(z);

    const pipeline: *Pipeline = .fromHandle(h);
    self.context.setPipelineState(pipeline.pso);
}

pub fn drawPipeline(self: *DiligentBackend, h: types.PipelineHandle, base: u32, count: u32, instances: u32) void {
    const z = PerfCategory.beginZone(@src(), "Draw pipeline");
    defer PerfCategory.endZone(z);

    const pipeline: *Pipeline = .fromHandle(h);

    if (pipeline.has_index_buffer) {
        self.context.drawIndexed(.{
            .index_type = pipeline.index_type,
            .num_indices = count,
            .first_index_location = base,
            .num_instances = instances,
            .flags = .verify_all,
        });
    } else {
        self.context.draw(.{
            .num_vertices = count,
            .start_vertex_location = base,
            .num_instances = instances,
            .flags = .verify_all,
        });
    }
}

pub fn applyPipelineBindings(self: *DiligentBackend, h: types.PipelineHandle, bindings: desc.Bindings) !void {
    const z = PerfCategory.beginZone(@src(), "Apply pipeline bindings");
    defer PerfCategory.endZone(z);

    const pipeline: *Pipeline = .fromHandle(h);

    var vbufs: [4]graphics.Buffer = undefined;
    var offsets: [4]u64 = @splat(0);
    var num_buffers: u32 = 0;

    for (bindings.vertex_buffers) |vb| {
        const ptr = vb orelse continue;
        vbufs[num_buffers] = .{ .raw = @ptrCast(@alignCast(ptr)) };
        num_buffers += 1;
    }

    self.context.setVertexBuffers(0, vbufs[0..num_buffers], offsets[0..num_buffers], .transition, .{ .reset = true });

    if (bindings.index_buffer) |index_buffer| {
        const ib: graphics.Buffer = .{ .raw = @ptrCast(@alignCast(index_buffer)) };
        self.context.setIndexBuffer(ib, 0, .transition);
        pipeline.has_index_buffer = true;
    } else {
        pipeline.has_index_buffer = false;
    }

    try bindResources(pipeline.srb, &.{ .{ .vertex = true }, .{ .pixel = true } }, bindings.resources);
    self.context.commitShaderResources(pipeline.srb, .transition);
}

// Compute pipeline

pub fn createComputePipeline(self: *DiligentBackend, d: desc.ComputePipelineDesc) !types.ComputePipelineHandle {
    const z = PerfCategory.beginZone(@src(), "Create compute pipeline");
    defer PerfCategory.endZone(z);

    const allocator = self.alloc.allocator;

    const shader: *Shader = .fromHandle(d.shader);
    const cs = shader.cs orelse return error.MissingComputeShader;

    const vars = try buildResourceVars(allocator, d.resources);
    defer allocator.free(vars);

    const pso = try self.device.createComputePipelineState(.{
        .base = .{
            .pso_desc = .{
                .name = d.name,
                .pipeline_type = .compute,
                .resource_layout = .{
                    .default_variable_type = .dynamic,
                    .variables = vars.ptr,
                    .num_variables = @intCast(vars.len),
                },
            },
        },
        .compute_shader = cs.raw,
    });
    errdefer pso.release();

    const srb = try pso.createShaderResourceBinding(true);
    errdefer srb.release();

    const pipeline = try allocator.create(ComputePipeline);
    pipeline.* = .{ .pso = pso, .srb = srb };

    return @ptrCast(pipeline);
}

pub fn destroyComputePipeline(self: *DiligentBackend, h: types.ComputePipelineHandle) void {
    const z = PerfCategory.beginZone(@src(), "Destroy compute pipeline");
    defer PerfCategory.endZone(z);

    const pipeline: *ComputePipeline = .fromHandle(h);
    pipeline.srb.release();
    pipeline.pso.release();
    self.alloc.allocator.destroy(pipeline);
}

pub fn applyComputePipeline(self: *DiligentBackend, h: types.ComputePipelineHandle) void {
    const z = PerfCategory.beginZone(@src(), "Apply compute pipeline");
    defer PerfCategory.endZone(z);

    const pipeline: *ComputePipeline = .fromHandle(h);
    self.context.setPipelineState(pipeline.pso);
}

pub fn applyComputeBindings(self: *DiligentBackend, h: types.ComputePipelineHandle, bindings: desc.Bindings) !void {
    const z = PerfCategory.beginZone(@src(), "Apply compute pipeline bindings");
    defer PerfCategory.endZone(z);

    const pipeline: *ComputePipeline = .fromHandle(h);
    try bindResources(pipeline.srb, &.{.{ .compute = true }}, bindings.resources);
    self.context.commitShaderResources(pipeline.srb, .transition);
}

pub fn dispatchCompute(self: *DiligentBackend, _: types.ComputePipelineHandle, groups_x: u32, groups_y: u32, groups_z: u32) void {
    const z = PerfCategory.beginZone(@src(), "Dispatch compute pipeline");
    defer PerfCategory.endZone(z);

    self.context.dispatchCompute(.{
        .thread_group_count_x = groups_x,
        .thread_group_count_y = groups_y,
        .thread_group_count_z = groups_z,
    });
}

// Shader

pub fn createShader(self: *DiligentBackend, d: desc.ShaderDesc) !types.ShaderHandle {
    const z = PerfCategory.beginZone(@src(), "Create shader");
    defer PerfCategory.endZone(z);

    const shader = try self.alloc.allocator.create(Shader);
    errdefer self.alloc.allocator.destroy(shader);
    shader.* = .{};
    errdefer shader.release();

    for (d.stages) |stage| {
        const stage_type = summitShaderStageToDiligent(stage.stage);

        const created, const output = try self.device.createShader(.{
            .desc = .{
                .name = stage.name,
                .shader_type = stage_type,
                .use_combined_texture_samplers = false,
            },
            .source_language = .bytecode,
            .entry_point = stage.entrypoint,
            .byte_code = stage.source.ptr,
            .byte_code_size_or_source_length = .{ .byte_code_size = stage.source.len },
        });
        if (output) |o| o.release();

        if (stage_type.vertex) {
            if (shader.vs) |old| old.release();
            shader.vs = created;
        } else if (stage_type.pixel) {
            if (shader.ps) |old| old.release();
            shader.ps = created;
        } else if (stage_type.compute) {
            if (shader.cs) |old| old.release();
            shader.cs = created;
        } else {
            created.release();
            return error.UnsupportedShaderStage;
        }
    }

    return @ptrCast(shader);
}

pub fn destroyShader(self: *DiligentBackend, h: types.ShaderHandle) void {
    const z = PerfCategory.beginZone(@src(), "Destroy shader");
    defer PerfCategory.endZone(z);

    const shader: *Shader = .fromHandle(h);
    shader.release();
    self.alloc.allocator.destroy(shader);
}

// Pass

pub fn beginPass(self: *DiligentBackend, d: desc.PassDesc) void {
    const z = PerfCategory.beginZone(@src(), "Begin pass");
    defer PerfCategory.endZone(z);

    const rtv: ?graphics.TextureView = if (d.color_target) |ct| .{ .raw = @ptrCast(@alignCast(ct)) } else null;
    const dsv: ?graphics.TextureView = if (d.depth_target) |dt| .{ .raw = @ptrCast(@alignCast(dt)) } else null;

    self.context.setRenderTargets(
        if (rtv) |r| &.{r} else &.{},
        dsv,
        .transition,
    );

    // `clear_color` is set to null when the pass doesn't want to clear.
    r_blk: {
        const render_view = rtv orelse break :r_blk;
        const rgba = if (d.clear_color) |cc| &cc.toArr() else break :r_blk;

        self.context.clearRenderTarget(render_view, rgba, .transition);
    }

    d_blk: {
        const depth_view = dsv orelse break :d_blk;
        const depth = d.clear_depth orelse break :d_blk;
        self.context.clearDepthStencil(depth_view, .{ .depth = true, .stencil = true }, depth, 0, .transition);
    }

    self.context.setViewports(&.{.{
        .width = @floatFromInt(d.width),
        .height = @floatFromInt(d.height),
    }}, d.width, d.height);
}

pub fn endPass(self: *DiligentBackend) void {
    const z = PerfCategory.beginZone(@src(), "End pass");
    defer PerfCategory.endZone(z);

    // "Calling with an empty render_targets and a null depth_stencil,
    // using RESOURCE_STATE_TRANSITION_MODE_NONE, explicitly ends the current render pass."
    self.context.setRenderTargets(&.{}, null, .none);
}

// Swapchain

pub fn createSwapchain(self: *DiligentBackend, d: desc.SwapchainDesc) !types.SwapchainHandle {
    const z = PerfCategory.beginZone(@src(), "Create swapchain");
    defer PerfCategory.endZone(z);

    switch (self.backend) {
        inline else => |b| {
            if (comptime !isEnabled(b)) unreachable;

            const Engine = EngineOf(b);
            const factory: Engine.Factory = .fromBase(self.factory);

            const window: diligent.platforms.NativeWindow = switch (comptime builtin.target.os.tag) {
                .linux => switch (d.surface_handle.handle) {
                    .linux => |l| .{
                        .window_id = l.window_id,
                        .display = l.display,
                        .wayland_surface = l.wayland_surface,
                    },
                    .generic => return error.InvalidNativeHandle,
                },
                else => switch (d.surface_handle.handle) {
                    .generic => |p| .init(p),
                    .linux => return error.InvalidNativeHandle,
                },
            };

            const swapchain = try factory.createSwapchain(self.device, self.context, .{
                .color_buffer_format = .bgra8_unorm_srgb,
                .depth_buffer_format = .unknown,
                .width = d.size[0],
                .height = d.size[1],
            }, window);

            return @ptrCast(swapchain.raw);
        },
    }
}

pub fn resizeSwapchain(self: *DiligentBackend, h: types.SwapchainHandle, size: [2]u32) !void {
    const z = PerfCategory.beginZone(@src(), "Resize swapchain");
    defer PerfCategory.endZone(z);

    if (size[0] == 0 or size[1] == 0) return error.InvalidSwapchainSize;
    self.context.setRenderTargets(&.{}, null, .none);

    const swapchain: graphics.Swapchain = .{ .raw = @ptrCast(@alignCast(h)) };
    swapchain.resize(size[0], size[1], .optimal);
}

pub fn presentSwapchain(_: *DiligentBackend, h: types.SwapchainHandle, vsync: bool) void {
    const z = PerfCategory.beginZone(@src(), "Present swapchain");
    defer PerfCategory.endZone(z);

    const swapchain: graphics.Swapchain = .{ .raw = @ptrCast(@alignCast(h)) };
    swapchain.present(if (vsync) 1 else 0);
}

pub fn getSwapchainBackbuffer(_: *DiligentBackend, h: types.SwapchainHandle) types.RenderTargetHandle {
    const z = PerfCategory.beginZone(@src(), "Get swapchain backbuffer");
    defer PerfCategory.endZone(z);

    const swapchain: graphics.Swapchain = .{ .raw = @ptrCast(@alignCast(h)) };
    const backbuffer = swapchain.getCurrentBackBufferRTV();
    return @ptrCast(backbuffer.raw);
}

pub fn destroySwapchain(_: *DiligentBackend, h: types.SwapchainHandle) void {
    const z = PerfCategory.beginZone(@src(), "Destroy swapchain");
    defer PerfCategory.endZone(z);

    const swapchain: graphics.Swapchain = .{ .raw = @ptrCast(@alignCast(h)) };
    swapchain.release();
}

// Misc

pub fn imageGetRtv(_: *DiligentBackend, h: types.ImageHandle) ?types.RenderTargetHandle {
    const tex: graphics.Texture = .{ .raw = @ptrCast(@alignCast(h)) };
    const view = tex.getDefaultView(.render_target) orelse return null;

    return @ptrCast(view.raw);
}

pub fn imageGetDsv(_: *DiligentBackend, h: types.ImageHandle) ?types.DepthTargetHandle {
    const tex: graphics.Texture = .{ .raw = @ptrCast(@alignCast(h)) };
    const view = tex.getDefaultView(.depth_stencil) orelse return null;

    return @ptrCast(view.raw);
}

pub fn queryBackend(self: *DiligentBackend) desc.Backend {
    return self.backend;
}
