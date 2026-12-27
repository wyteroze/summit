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
    width: usize,
    height: usize,
    format: gpu.types.PixelFormat,
    data: []const u8,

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
