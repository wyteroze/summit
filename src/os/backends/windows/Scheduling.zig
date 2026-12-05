// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const Os = @import("../../Os.zig");

const Scheduling = @This();
proc_init: std.process.Init,

pub fn init(proc_init: std.process.Init) Scheduling {
    return .{ .proc_init = proc_init };
}

// ---- Win32 bindings ----------------------------------------------------

const BOOL = i32;
const HANDLE = *anyopaque;

const RelationProcessorCore: u32 = 0;
const ERROR_INSUFFICIENT_BUFFER: u32 = 122;

const THREAD_PRIORITY_IDLE: i32 = -15;
const THREAD_PRIORITY_LOWEST: i32 = -2;
const THREAD_PRIORITY_BELOW_NORMAL: i32 = -1;
const THREAD_PRIORITY_NORMAL: i32 = 0;
const THREAD_PRIORITY_ABOVE_NORMAL: i32 = 1;
const THREAD_PRIORITY_HIGHEST: i32 = 2;
const THREAD_PRIORITY_TIME_CRITICAL: i32 = 15;
const THREAD_MODE_BACKGROUND_BEGIN: i32 = 0x00010000;
const THREAD_MODE_BACKGROUND_END: i32 = 0x00020000;

const group_size = 64;

const GroupAffinity = extern struct {
    mask: usize,
    group: u16,
    reserved: [3]u16,
};

const ProcessorInfo = extern struct {
    relationship: u32,
    size: u32,
    flags: u8,
    efficiency_class: u8,
    reserved: [20]u8,
    group_count: u16,
    group_mask: [1]GroupAffinity,
};

extern "kernel32" fn GetLogicalProcessorInformationEx(
    relationship_type: u32,
    buffer: ?*anyopaque,
    returned_length: *u32,
) callconv(.winapi) BOOL;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn GetCurrentThread() callconv(.winapi) HANDLE;
extern "kernel32" fn SetThreadPriority(thread: HANDLE, priority: i32) callconv(.winapi) BOOL;

const InfoIterator = struct {
    buf: []align(8) const u8,
    offset: usize = 0,

    fn next(self: *InfoIterator) ?*const ProcessorInfo {
        while (self.offset + @sizeOf(u32) * 2 <= self.buf.len) {
            const info: *const ProcessorInfo = @ptrCast(@alignCast(self.buf.ptr + self.offset));
            if (info.size == 0) return null;
            self.offset += info.size;
            if (info.relationship == RelationProcessorCore) return info;
        }

        return null;
    }
};

pub fn getTopology(self: Scheduling, allocator: std.mem.Allocator) !Os.Scheduling.CoreTopology {
    _ = self;

    var length: u32 = 0;
    _ = GetLogicalProcessorInformationEx(RelationProcessorCore, null, &length);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER or length == 0) {
        std.log.warn("GetLogicalProcessorInformationEx failed to report size, assuming homogeneous cores", .{});
        return fallbackTopology(allocator);
    }

    const buf = try allocator.alignedAlloc(u8, .@"8", length);
    defer allocator.free(buf);

    if (GetLogicalProcessorInformationEx(RelationProcessorCore, buf.ptr, &length) == 0) {
        std.log.warn("GetLogicalProcessorInformationEx failed, assuming homogeneous cores", .{});
        return fallbackTopology(allocator);
    }

    var total: usize = 0;
    var min_class: u8 = std.math.maxInt(u8);
    var max_class: u8 = 0;
    {
        var it = InfoIterator{ .buf = buf[0..length] };
        while (it.next()) |info| {
            min_class = @min(min_class, info.efficiency_class);
            max_class = @max(max_class, info.efficiency_class);
            const masks: [*]const GroupAffinity = &info.group_mask;
            for (masks[0..info.group_count]) |ga| total += @popCount(ga.mask);
        }
    }

    if (total == 0) return fallbackTopology(allocator);

    const hybrid = max_class != min_class;

    const cores = try allocator.alloc(Os.Scheduling.Core, total);
    errdefer allocator.free(cores);

    var n: usize = 0;
    var perf_count: usize = 0;
    var eff_count: usize = 0;
    {
        var it = InfoIterator{ .buf = buf[0..length] };
        while (it.next()) |info| {
            const size: @TypeOf(cores[0].size) = if (!hybrid)
                .normal
            else if (info.efficiency_class == max_class)
                .big
            else
                .small;

            const masks: [*]const GroupAffinity = &info.group_mask;
            for (masks[0..info.group_count]) |ga| {
                var mask = ga.mask;
                while (mask != 0) {
                    const bit: usize = @ctz(mask);
                    mask &= mask - 1;
                    cores[n] = .{ .id = @as(usize, ga.group) * group_size + bit, .size = size };
                    n += 1;
                    switch (size) {
                        .big => perf_count += 1,
                        .small => eff_count += 1,
                        else => {},
                    }
                }
            }
        }
    }

    const perf_indices = try allocator.alloc(usize, perf_count);
    errdefer allocator.free(perf_indices);
    const eff_indices = try allocator.alloc(usize, eff_count);
    errdefer allocator.free(eff_indices);

    var p: usize = 0;
    var e: usize = 0;
    for (cores) |core| {
        switch (core.size) {
            .big => {
                perf_indices[p] = core.id;
                p += 1;
            },
            .small => {
                eff_indices[e] = core.id;
                e += 1;
            },
            else => {},
        }
    }

    return .{
        .cores = cores,
        .performance_cores = perf_indices,
        .efficiency_cores = eff_indices,
    };
}

fn fallbackTopology(allocator: std.mem.Allocator) !Os.Scheduling.CoreTopology {
    const total = std.Thread.getCpuCount() catch blk: {
        std.log.warn("failed to query std.Thread.getCpuCount(), defaulting to 1 (single-core)", .{});
        break :blk 1;
    };

    const cores = try allocator.alloc(Os.Scheduling.Core, total);
    errdefer allocator.free(cores);
    for (cores, 0..) |*core, idx| core.* = .{ .id = idx, .size = .normal };

    const perf_indices = try allocator.alloc(usize, 0);
    errdefer allocator.free(perf_indices);
    const eff_indices = try allocator.alloc(usize, 0);

    return .{
        .cores = cores,
        .performance_cores = perf_indices,
        .efficiency_cores = eff_indices,
    };
}

pub fn setThreadPriority(_: Scheduling, priority: Os.Scheduling.ThreadPriority) void {
    const thread = GetCurrentThread();
    _ = SetThreadPriority(thread, THREAD_MODE_BACKGROUND_END);

    switch (priority) {
        .critical => _ = SetThreadPriority(thread, THREAD_PRIORITY_TIME_CRITICAL),
        .high => _ = SetThreadPriority(thread, THREAD_PRIORITY_HIGHEST),
        .normal => _ = SetThreadPriority(thread, THREAD_PRIORITY_NORMAL),
        .low => _ = SetThreadPriority(thread, THREAD_PRIORITY_BELOW_NORMAL),
        .lowest => if (SetThreadPriority(thread, THREAD_MODE_BACKGROUND_BEGIN) == 0) {
            _ = SetThreadPriority(thread, THREAD_PRIORITY_IDLE);
        },
    }
}
