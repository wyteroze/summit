// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const ImportLocation = @import("importers.zig").ImportLocation;
const types = @import("../types.zig");
const zlua = @import("zlua");
const Summit = @import("root").Summit;

pub fn importScript(allocator: std.mem.Allocator, location: ImportLocation, format: enum { source, bytecode }) !types.ScriptBytecode {
    var arena_allocator: std.heap.ArenaAllocator = .init(allocator);
    defer arena_allocator.deinit();
    const arena = arena_allocator.allocator();

    const data = switch (location) {
        .path => |p| blk: {
            const filesystem = &Summit.singleton().filesystem;
            const uri = try arena.print("file://{s}", .{p});
            break :blk try filesystem.read(arena, uri);
        },
        .bytes => |b| b,
    };
    const bytecode = switch (format) {
        // TODO: Figure out a clean way to get the binder compile options to here.
        .source => try zlua.compile(arena, data, .{}),
        .bytecode => data,
    };

    const name = switch (location) {
        .path => |p| try arena.dupe(u8, p),
        .bytes => |b| blk: {
            const hash = std.hash.Wyhash.hash(1337, b);
            break :blk try arena.print("script-{d}", .{hash});
        },
    };

    if (bytecode.len == 0) return error.ScriptCompilationFailed;
    if (bytecode[0] == 0) {
        std.log.err("Failed to compile '{s}': {s}", .{ name, bytecode[1..] });
        return error.ScriptCompilationFailed;
    }

    const chunk_name = try allocator.printSentinel("={s}", .{name}, 0);
    errdefer allocator.free(chunk_name);
    return .{ .bytes = try allocator.dupe(u8, bytecode), .chunk_name = chunk_name };
}
