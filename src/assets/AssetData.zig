// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const types = @import("types.zig");
const gpu = @import("../gpu/gpu.zig");
const Assets = @import("Assets.zig");
const importers = @import("importers/importers.zig");
const render = @import("../render/render.zig");

const eql = std.mem.eql;

pub const AssetResidency = enum { cpu, gpu };
pub const AssetType = enum {
    mesh,
    image,
    font,
    audio,
    script,

    pub fn uploadable(self: AssetType) bool {
        return switch (self) {
            .mesh, .image, .font => true,
            else => false,
        };
    }
};

pub const AssetData = union(AssetResidency) {
    cpu: CpuAssetData,
    gpu: GpuAssetData,
};

pub const CpuAssetData = union(AssetType) {
    mesh: types.Mesh,
    image: types.Image,
    font: types.Font,
    audio: types.AudioStream,
    script: types.ScriptBytecode,

    pub fn deinit(self: CpuAssetData, allocator: std.mem.Allocator) void {
        switch (self) {
            inline else => |a| a.deinit(allocator),
        }
    }

    /// Note that `bytes` will be freed shortly after this function, so duplicate it if you need it for longer.
    pub fn parse(allocator: std.mem.Allocator, io: std.Io, path: []const u8, bytes: []const u8) !CpuAssetData {
        const ext = std.Io.Dir.path.extension(path);

        if (eql(u8, ext, ".obj") or
            eql(u8, ext, ".glb") or
            eql(u8, ext, ".gltf") or
            eql(u8, ext, ".stl") or
            eql(u8, ext, ".fbx"))
        {
            return .{ .mesh = try importers.mesh_assimp.importMesh(allocator, .{ .bytes = bytes }) };
        }

        if (eql(u8, ext, ".png") or
            eql(u8, ext, ".bmp") or
            eql(u8, ext, ".jpg") or
            eql(u8, ext, ".jpeg") or
            eql(u8, ext, ".tiff") or
            eql(u8, ext, ".png"))
        {
            return .{ .image = try importers.image_zigimg.importImage(allocator, io, .{ .bytes = bytes }) };
        }

        if (eql(u8, ext, ".ttf")) {
            return .{ .font = try importers.font_freetype.importFont(allocator, .{ .bytes = bytes }, .{}) };
        }

        if (eql(u8, ext, ".mp3")) {
            return .{ .audio = try importers.audio_dr.importAudio(allocator, .{ .bytes = bytes }, .{ .format = .mp3 }) };
        }
        if (eql(u8, ext, ".wav")) {
            return .{ .audio = try importers.audio_dr.importAudio(allocator, .{ .bytes = bytes }, .{ .format = .wav }) };
        }

        if (eql(u8, ext, ".luau") or
            eql(u8, ext, ".lua"))
        {
            return .{ .script = try importers.script_luau.importScript(allocator, path, .{ .bytes = bytes }, .source) };
        }
        if (eql(u8, ext, ".luauc") or
            eql(u8, ext, ".luac"))
        {
            return .{ .script = try importers.script_luau.importScript(allocator, path, .{ .bytes = bytes }, .bytecode) };
        }

        std.log.err("unknown file type '{s}'", .{ext});
        return error.UnknownFileType;
    }
};

pub const GpuAssetData = union(AssetType) {
    mesh: gpu.types.GpuMesh,
    image: gpu.GpuDevice.GpuImage,
    font: render.text.FontAtlas,

    // Not supported
    audio: noreturn,
    script: noreturn,

    pub fn fromCpuData(from: CpuAssetData, name: []const u8, allocator: std.mem.Allocator, gpu_device: *gpu.GpuDevice, opts: Assets.UploadOptions) !GpuAssetData {
        switch (from) {
            .mesh => |m| {
                const vbuf_name = try std.mem.concatWithSentinel(allocator, u8, &.{ "'", name, "'", " Vertex Buffer" }, 0);
                const ibuf_name = try std.mem.concatWithSentinel(allocator, u8, &.{ "'", name, "'", " Index Buffer" }, 0);
                defer allocator.free(vbuf_name);
                defer allocator.free(ibuf_name);

                return .{ .mesh = .{
                    .vertex_buffer = try gpu_device.createBuffer(.{ .name = vbuf_name, .type = .vertex, .data = std.mem.sliceAsBytes(m.vertices) }),
                    .index_buffer = try gpu_device.createBuffer(.{ .name = ibuf_name, .type = .index, .data = std.mem.sliceAsBytes(m.indices) }),
                    .vertex_count = @intCast(m.vertices.len),
                    .index_count = @intCast(m.indices.len),
                } };
            },
            .image => |i| {
                const is_cube = opts.image.dimension == .cube;
                if (is_cube and @as(u64, i.height) != @as(u64, i.width) * 6)
                    return error.InvalidCubemapStrip;

                const img_name = try std.mem.concatWithSentinel(allocator, u8, &.{ "'", name, "'", " Image" }, 0);
                defer allocator.free(img_name);

                return .{ .image = try gpu_device.createImage(.{
                    .name = img_name,
                    .width = @intCast(i.width),
                    .height = @intCast(if (is_cube) i.width else i.height),
                    .data = std.mem.sliceAsBytes(i.data),
                    .format = i.format,
                    .dimension = opts.image.dimension,
                }) };
            },
            .font => |f| {
                const font_name = try std.mem.concatWithSentinel(allocator, u8, &.{ "'", name, "'", " Font" }, 0);
                defer allocator.free(font_name);

                return .{ .font = try .bake(allocator, font_name, gpu_device, f) };
            },

            else => unreachable,
        }
    }

    pub fn deinit(self: GpuAssetData) void {
        switch (self) {
            inline else => |a| a.deinit(),
        }
    }
};
