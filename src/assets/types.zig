// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const gpu = @import("../gpu/gpu.zig");
const math = @import("../core/math/math.zig");
const text = @import("../render/text/text.zig");

pub const Mesh = struct {
    vertices: []const gpu.types.Vertex,
    indices: []const u32,

    pub fn deinit(self: *const Mesh, allocator: std.mem.Allocator) void {
        allocator.free(self.vertices);
        allocator.free(self.indices);
    }
};

pub const Image = struct {
    pub const Format = gpu.types.PixelFormat;

    width: usize,
    height: usize,
    format: gpu.types.PixelFormat,
    data: []u8,

    pub fn bytesPerPixel(self: Image) !usize {
        return switch (self.format) {
            .rgba8, .bgra8, .d24_s8, .d32 => 4,
            .rgba16f => 8,
            else => error.UnsupportedImageFormat,
        };
    }

    pub fn blit(dst: Image, src: Image, src_x: usize, src_y: usize, w: usize, h: usize, dst_x: usize, dst_y: usize) !void {
        if (dst.format != src.format) return error.FormatMismatch;
        if (dst.data.ptr == src.data.ptr) return error.SameImage;
        if (src_x + w > src.width or src_y + h > src.height or
            dst_x + w > dst.width or dst_y + h > dst.height) return error.OutOfBounds;

        const bpp = try src.bytesPerPixel();
        const row_bytes = w * bpp;
        for (0..h) |y| {
            const s = ((src_y + y) * src.width + src_x) * bpp;
            const d = ((dst_y + y) * dst.width + dst_x) * bpp;
            @memcpy(dst.data[d..][0..row_bytes], src.data[s..][0..row_bytes]);
        }
    }

    pub fn bytes(self: *const Image, comptime T: type) []T {
        return std.mem.bytesAsSlice(T, self.data);
    }

    pub fn deinit(self: *const Image, allocator: std.mem.Allocator) void {
        allocator.free(self.data);
    }
};

pub const Glyph = struct {
    codepoint: u32,
    size: [2]u32,
    bearing: [2]i32,
    advance: f32,
    pixels: []const u8,
};

pub const Font = struct {
    glyphs: []const Glyph,
    ascent: f32,
    descent: f32,
    line_gap: f32,

    pub fn deinit(self: *const Font, allocator: std.mem.Allocator) void {
        for (self.glyphs) |g| allocator.free(g.pixels);
        allocator.free(self.glyphs);
    }
};

pub const ScriptBytecode = struct {
    // Sentinel terminated because other apis expect it to be so.
    chunk_name: [:0]const u8,
    bytes: []const u8,

    pub fn deinit(self: *const ScriptBytecode, allocator: std.mem.Allocator) void {
        allocator.free(self.chunk_name);
        allocator.free(self.bytes);
    }
};

pub const AudioFormat = enum { mp3, wav };

pub const AudioStream = struct {
    pub const Source = union(enum) {
        decoded: []const f32,
        streamed: StreamSource,
    };

    pub const StreamSource = struct {
        format: AudioFormat,
        bytes: []const u8,
        total_frames: u64,
    };

    source: Source,
    sample_rate: u32,
    channels: u8,
    duration: f64,

    pub fn frameCount(self: *const AudioStream) usize {
        return switch (self.source) {
            .decoded => |s| s.len / self.channels,
            .streamed => |s| @intCast(s.total_frames),
        };
    }

    pub fn deinit(self: *const AudioStream, allocator: std.mem.Allocator) void {
        switch (self.source) {
            .decoded => |s| allocator.free(s),
            .streamed => |s| allocator.free(s.bytes),
        }
    }
};
