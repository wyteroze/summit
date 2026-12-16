// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");

pub const Resource = struct {
    pub const Kind = enum { uniform_buffer, texture, sampler, storage_buffer, storage_buffer_rw };
    pub const Visibility = enum { vertex, fragment, vertex_fragment, compute };

    name: [:0]const u8,
    kind: Kind,
    visibility: Visibility,
    binding: u32 = 0,
};

pub fn descs(comptime Desc: type, comptime list: []const Resource) [list.len]Desc {
    var out: [list.len]Desc = undefined;
    for (list, 0..) |r, i| out[i] = .{
        .name = r.name,
        .kind = @field(@FieldType(Desc, "kind"), @tagName(r.kind)),
        .visibility = @field(@FieldType(Desc, "visibility"), @tagName(r.visibility)),
    };

    return out;
}

pub fn expectLayout(comptime T: type, comptime size: usize, comptime offsets: anytype) void {
    comptime {
        if (@sizeOf(T) != size) @compileError(std.fmt.comptimePrint("{s}: size mismatch between {d} and {d}", .{ @typeName(T), @sizeOf(T), size }));
        for (@typeInfo(@TypeOf(offsets)).@"struct".field_names) |n| {
            if (@offsetOf(T, n) != @field(offsets, n))
                @compileError(std.fmt.comptimePrint("{s}.{s}: offset mismatch between {d} and {d}", .{ @typeName(T), n, @offsetOf(T, n), @field(offsets, n) }));
        }
    }
}
