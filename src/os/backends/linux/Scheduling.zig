// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const Os = @import("../../Os.zig");
const linux = std.os.linux;

const Scheduling = @This();
proc_init: std.process.Init,

pub fn init(proc_init: std.process.Init) Scheduling {
    return .{ .proc_init = proc_init };
}

const max_cpus = 1024;
const CpuSet = std.StaticBitSet(max_cpus);

const sys_cpu = "/sys/devices/system/cpu";

fn readSmallFile(path: [:0]const u8, buf: []u8) ?[]const u8 {
    const open_rc = linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(open_rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(open_rc);
    defer _ = linux.close(fd);

    const read_rc = linux.read(fd, buf.ptr, buf.len);
    if (linux.errno(read_rc) != .SUCCESS) return null;

    const text = std.mem.trim(u8, buf[0..read_rc], " \t\r\n");
    if (text.len == 0) return null;
    return text;
}

fn parseCpuList(text: []const u8) CpuSet {
    var set: CpuSet = .empty;
    var parts = std.mem.splitScalar(u8, text, ',');
    while (parts.next()) |part| {
        const trimmed = std.mem.trim(u8, part, " \t\r\n");
        if (trimmed.len == 0) continue;

        var lo: usize = undefined;
        var hi: usize = undefined;
        if (std.mem.indexOfScalar(u8, trimmed, '-')) |dash| {
            lo = std.fmt.parseInt(usize, trimmed[0..dash], 10) catch continue;
            hi = std.fmt.parseInt(usize, trimmed[dash + 1 ..], 10) catch continue;
        } else {
            lo = std.fmt.parseInt(usize, trimmed, 10) catch continue;
            hi = lo;
        }

        var i = lo;
        while (i <= hi and i < max_cpus) : (i += 1) set.set(i);
    }
    return set;
}

fn readCpuList(path: [:0]const u8) CpuSet {
    var buf: [512]u8 = undefined;
    const text = readSmallFile(path, &buf) orelse return .empty;
    return parseCpuList(text);
}

fn readCpuCapacity(id: usize) ?u32 {
    var path_buf: [96]u8 = undefined;
    const path = std.mem.printSentinel(&path_buf, sys_cpu ++ "/cpu{d}/cpu_capacity", .{id}, 0) catch return null;
    var buf: [32]u8 = undefined;
    const text = readSmallFile(path, &buf) orelse return null;
    return std.fmt.parseInt(u32, text, 10) catch null;
}

pub fn getTopology(self: Scheduling, allocator: std.mem.Allocator) !Os.Scheduling.CoreTopology {
    _ = self;

    var online = readCpuList(sys_cpu ++ "/online");
    if (online.count() == 0) {
        std.log.warn("failed to read {s}/online, using std.Thread.getCpuCount() instead", .{sys_cpu});
        const n = std.Thread.getCpuCount() catch blk: {
            std.log.warn("std.Thread.getCpuCount() failed, defaulting to 1 core", .{});
            break :blk 1;
        };
        var i: usize = 0;
        while (i < @min(n, max_cpus)) : (i += 1) online.set(i);
    }

    const intel_core = readCpuList(sys_cpu ++ "/cpu_core/cpus");
    const intel_atom = readCpuList(sys_cpu ++ "/cpu_atom/cpus");
    const intel_hybrid = intel_core.count() > 0 and intel_atom.count() > 0;

    var capacity: [max_cpus]u32 = @splat(0);
    var min_cap: u32 = std.math.maxInt(u32);
    var max_cap: u32 = 0;
    var have_cap = false;
    if (!intel_hybrid) {
        var it = online.iterator(.{});
        while (it.next()) |id| {
            const cap = readCpuCapacity(id) orelse continue;
            capacity[id] = cap;
            min_cap = @min(min_cap, cap);
            max_cap = @max(max_cap, cap);
            have_cap = true;
        }
    }
    const capacity_hybrid = have_cap and max_cap != min_cap;
    const cap_threshold: u32 = if (capacity_hybrid) (min_cap + max_cap + 1) / 2 else 0;

    const total = online.count();
    const cores = try allocator.alloc(Os.Scheduling.Core, total);
    errdefer allocator.free(cores);

    var perf_count: usize = 0;
    var eff_count: usize = 0;
    var n: usize = 0;
    {
        var it = online.iterator(.{});
        while (it.next()) |id| {
            const size: @TypeOf(cores[0].size) = if (intel_hybrid)
                (if (intel_core.isSet(id)) .big else if (intel_atom.isSet(id)) .small else .normal)
            else if (capacity_hybrid and capacity[id] != 0)
                (if (capacity[id] >= cap_threshold) .big else .small)
            else
                .normal;

            cores[n] = .{ .id = id, .size = size };
            n += 1;
            switch (size) {
                .big => perf_count += 1,
                .small => eff_count += 1,
                else => {},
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

const SCHED_OTHER: usize = 0;
const SCHED_IDLE: usize = 5;
const PRIO_PROCESS: usize = 0;

const SchedParam = extern struct { sched_priority: i32 };

fn setNice(nice: i32) void {
    const arg: usize = @bitCast(@as(isize, nice));
    _ = linux.syscall3(.setpriority, PRIO_PROCESS, 0, arg);
}

fn setPolicy(policy: usize) bool {
    const param = SchedParam{ .sched_priority = 0 };
    const rc = linux.syscall3(.sched_setscheduler, 0, policy, @intFromPtr(&param));
    return linux.errno(rc) == .SUCCESS;
}

pub fn setThreadPriority(self: Scheduling, priority: Os.Scheduling.ThreadPriority) void {
    _ = self;

    _ = setPolicy(SCHED_OTHER);

    switch (priority) {
        .critical => setNice(-10),
        .high => setNice(-5),
        .normal => setNice(0),
        .low => setNice(5),
        .lowest => {
            setNice(19);
            _ = setPolicy(SCHED_IDLE);
        },
    }
}
