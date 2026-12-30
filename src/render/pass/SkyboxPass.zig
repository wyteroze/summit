// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const gpu = @import("../../gpu/gpu.zig");
const RenderGraph = @import("../RenderGraph.zig");
const resource = @import("../resource.zig");
const pass = @import("pass.zig");
const core = @import("../../core/core.zig");
const Perf = @import("../../perf/Perf.zig");
const math = core.math;
const skybox_shader = @import("../../shaders/skybox.zig");

const PerfCategory = Perf.Category("Renderer.SkyboxPass");
const SkyboxPass = @This();
pipeline: gpu.GpuDevice.GpuPipeline,
shader: gpu.GpuDevice.GpuShader,
sampler: gpu.GpuDevice.GpuSampler,
view_ubo: gpu.GpuDevice.GpuBuffer,

pub fn init(device: *gpu.GpuDevice, shader: gpu.GpuDevice.GpuShader) !SkyboxPass {
    const pipeline = try device.createPipeline(.{
        .name = "Skybox pipeline",
        .shader = shader.handle,
        .cull_mode = .front,
        .layout = &.{},
        .resources = skybox_shader.resources,
    });

    return .{
        .pipeline = pipeline,
        .shader = shader,
        .sampler = try device.createSampler(.{}),
        .view_ubo = try device.createBuffer(.{
            .name = "Skybox view uniforms",
            .type = .uniform,
            .usage = .dynamic,
            .size = @sizeOf(math.Mat4),
        }),
    };
}

pub fn deinit(self: *SkyboxPass, allocator: std.mem.Allocator) void {
    self.pipeline.deinit();
    self.shader.deinit();
    self.sampler.deinit();
    self.view_ubo.deinit();
    allocator.destroy(self);
}

fn execute(self: *SkyboxPass, ctx: pass.PassContext) void {
    const z = PerfCategory.beginZone(@src(), "Execute");
    defer PerfCategory.endZone(z);

    const img = ctx.scene.skybox orelse return;

    const depth_handle = ctx.resources.get(resource.depth_buffer, .depth_target) orelse @panic("depth_buffer resource missing!");
    const color_handle = ctx.resources.get(resource.color_target, .render_target);
    ctx.device.beginPass(.{
        .clear_color = ctx.scene.clear_color,
        .width = ctx.view.viewport_size[0],
        .height = ctx.view.viewport_size[1],
        .depth_target = depth_handle,
        .color_target = color_handle,
    });

    var rotation_only_view = ctx.view.view_matrix;
    rotation_only_view.m[0][3] = 0;
    rotation_only_view.m[1][3] = 0;
    rotation_only_view.m[2][3] = 0;

    const inv_view = rotation_only_view.invertRT();
    const inv_proj = ctx.view.proj_matrix.invertPerspectiveReversedZInf();
    const inv_view_proj = inv_view.mul(inv_proj);
    self.view_ubo.update(std.mem.asBytes(&inv_view_proj)) catch |e| std.log.err("{t}", .{e});

    const tex: gpu.GpuDevice.GpuImage = .{ .handle = img, .backend = ctx.device.backend, .width = undefined, .height = undefined };
    tex.setSampler(.{ .handle = self.sampler.handle, .backend = ctx.device.backend });

    self.pipeline.apply();
    self.pipeline.applyBindings(.{
        .resources = &.{
            .{ .name = "vsParams", .handle = .{ .uniform_buffer = self.view_ubo.handle } },
            .{ .name = "skyboxTexture", .handle = .{ .texture = img } },
        },
    }) catch |e| std.log.err("Failed to apply pipeline bindings: {t}", .{e});
    self.pipeline.draw(0, 3, 1);
}

pub fn node(self: *SkyboxPass) pass.PassNode {
    return .{
        .name = "SkyboxPass",
        .reads = &.{ resource.depth_buffer, resource.color_target },
        .writes = &.{},
        .ptr = self,
        .execute_fn = struct {
            fn c(ptr: *anyopaque, ctx: pass.PassContext) void {
                execute(@ptrCast(@alignCast(ptr)), ctx);
            }
        }.c,
        .deinit_fn = struct {
            fn c(ptr: *anyopaque, allocator: std.mem.Allocator) void {
                deinit(@ptrCast(@alignCast(ptr)), allocator);
            }
        }.c,
    };
}
