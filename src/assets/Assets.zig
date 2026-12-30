// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const gpu = @import("../gpu/gpu.zig");
const Filesystem = @import("../filesystem/Filesystem.zig");
const bind = @import("../scripting/bind/bind.zig");
const Perf = @import("../perf/Perf.zig");

pub const ImageAsset = @import("ImageAsset.zig");
pub const AssetHandle = @import("AssetHandle.zig");
pub const AssetData = @import("AssetData.zig");
pub const types = @import("types.zig");

const purge_rate: std.Io.Duration = .fromMilliseconds(500);

pub const UploadOptions = union(AssetData.AssetType) {
    mesh: void,
    image: struct { dimension: gpu.types.Dimension = .@"2d" },
    font: void,
    audio: noreturn,
    script: noreturn,
};

// cpu_data = null and gpu_data = null is an invalid state
// cpu_data without cpu_data_refcount or gpu_data without gpu_data_refcount
// is also an invalid state
pub const AssetEntry = struct {
    cpu_data: ?AssetData.CpuAssetData,
    gpu_data: ?AssetData.GpuAssetData = null,
    cpu_data_refcount: ?u32,
    gpu_data_refcount: ?u32 = null,
    uri: []const u8,

    pub fn deinit(self: AssetEntry, allocator: std.mem.Allocator) void {
        if (self.cpu_data) |d| d.deinit(allocator);
        if (self.gpu_data) |d| d.deinit();
        allocator.free(self.uri);
    }
};

// Used for hash and rng
const seed = 1337;
const PerfCategory = Perf.Category("Assets");

const Assets = @This();
io: std.Io,
allocator: std.mem.Allocator,
gpu_device: *gpu.GpuDevice,
filesystem: *Filesystem,
slots: std.AutoHashMap(u64, AssetEntry),
last_purge: std.Io.Timestamp,
rng: std.Random.DefaultPrng,

pub fn init(allocator: std.mem.Allocator, io: std.Io, gpu_device: *gpu.GpuDevice, filesystem: *Filesystem) !Assets {
    return .{
        .io = io,
        .allocator = allocator,
        .gpu_device = gpu_device,
        .filesystem = filesystem,
        .slots = .init(allocator),
        .last_purge = .now(io, .awake),
        .rng = .init(seed),
    };
}

pub fn deinit(self: *Assets) void {
    var slots_iter = self.slots.iterator();
    while (slots_iter.next()) |s| s.value_ptr.deinit(self.allocator);
    self.slots.deinit();
}

pub fn load(self: *Assets, uri: []const u8) !AssetHandle {
    const z = PerfCategory.beginZone(@src(), "Load asset");
    defer PerfCategory.endZone(z);

    // TODO: Probably hash uri *and* stat, so if someone mounts a directory,
    // loads asset, then unmounts it and mounts a new directory ands loads a file with the same name,
    // it won't be incorrectly cached. Or something like that.
    const id = std.hash.Wyhash.hash(seed, uri);
    if (self.slots.getPtr(id)) |slot| if (slot.cpu_data != null) {
        slot.cpu_data_refcount.? += 1;
        return .{ .id = id };
    };

    std.log.debug("Loading asset '{s}'", .{uri});
    const bytes = try self.filesystem.read(self.allocator, uri);
    defer self.allocator.free(bytes);

    const data: AssetData.CpuAssetData = try .parse(self.allocator, self.io, uri, bytes);
    try self.slots.put(id, .{ .cpu_data = data, .cpu_data_refcount = 1, .uri = try self.allocator.dupe(u8, uri) });

    if (self.slots.getPtr(id)) |slot| {
        slot.cpu_data = data;
        slot.cpu_data_refcount = 1;
        return .{ .id = id };
    }

    return .{ .id = id };
}

pub fn upload(self: *Assets, handle: AssetHandle, opts: UploadOptions) !void {
    const z = PerfCategory.beginZone(@src(), "Upload asset to GPU");
    defer PerfCategory.endZone(z);

    const entry = self.slots.getPtr(handle.id) orelse return error.InvalidHandle;
    if (entry.gpu_data != null) {
        entry.gpu_data_refcount.? += 1;
        return;
    }

    if (entry.cpu_data == null) return error.NoCpuData;
    const asset_type = std.meta.activeTag(entry.cpu_data.?);
    if (!asset_type.uploadable()) return error.IncompatibleAssetType;

    const gpu_data: AssetData.GpuAssetData =
        try .fromCpuData(entry.cpu_data.?, entry.uri, self.allocator, self.gpu_device, opts);

    entry.gpu_data = gpu_data;
    entry.gpu_data_refcount = 1;
}

pub fn tick(self: *Assets, now: std.Io.Timestamp) void {
    const z = PerfCategory.beginZone(@src(), "Asset tick");
    defer PerfCategory.endZone(z);

    if (self.last_purge.addDuration(purge_rate).compare(.gt, now)) return;

    var it = self.slots.iterator();
    while (it.next()) |e| {
        const entry = e.value_ptr;
        if (entry.cpu_data) |data| if (entry.cpu_data_refcount == 0) {
            data.deinit(self.allocator);
            entry.cpu_data = null;
        };

        if (entry.gpu_data) |data| if (entry.gpu_data_refcount == 0) {
            data.deinit();
            entry.gpu_data = null;
        };

        if (entry.cpu_data == null and entry.gpu_data == null) {
            e.value_ptr.deinit(self.allocator);
            _ = self.slots.remove(e.key_ptr.*);
        }
    }
}

// Creators

pub fn createImage(self: *Assets, width: u32, height: u32, format: []const u8) !AssetHandle {
    const f = std.meta.stringToEnum(types.Image.Format, format) orelse return error.InvalidFormat;
    var image: types.Image = .{ .width = width, .height = height, .format = f, .data = &.{} };

    const len = try std.math.mul(usize, @as(usize, width) * height, try image.bytesPerPixel());
    image.data = try self.allocator.alloc(u8, len);
    errdefer self.allocator.free(image.data);
    @memset(image.data, 0);

    const uri = try self.allocator.print("mem://asset-{d}", .{self.rng.next()});
    errdefer self.allocator.free(uri);

    const id = std.hash.Wyhash.hash(seed, uri);
    try self.slots.put(id, .{ .cpu_data = .{ .image = image }, .cpu_data_refcount = 1, .uri = uri });
    return .{ .id = id };
}

pub fn cpuRef(self: *Assets, id: u64) !void {
    std.debug.assert(self.slots.capacity() != 0);
    (self.slots.getPtr(id).?.cpu_data_refcount orelse return error.NoCpuData) +|= 1;
}

pub fn cpuDeref(self: *Assets, id: u64) !void {
    std.debug.assert(self.slots.capacity() != 0);
    (self.slots.getPtr(id).?.cpu_data_refcount orelse return error.NoCpuData) -|= 1;
}

pub fn gpuRef(self: *Assets, id: u64) !void {
    std.debug.assert(self.slots.capacity() != 0);
    (self.slots.getPtr(id).?.gpu_data_refcount orelse return error.NoGpuData) +|= 1;
}

pub fn gpuDeref(self: *Assets, id: u64) !void {
    std.debug.assert(self.slots.capacity() != 0);
    (self.slots.getPtr(id).?.gpu_data_refcount orelse return error.NoGpuData) -|= 1;
}

pub fn getCpuData(self: *Assets, id: u64) !AssetData.CpuAssetData {
    return (self.slots.get(id) orelse return error.NoAsset).cpu_data orelse return error.NoCpuData;
}

pub fn getGpuData(self: *Assets, id: u64) !AssetData.GpuAssetData {
    return (self.slots.get(id) orelse return error.NoAsset).gpu_data orelse return error.NoGpuData;
}

pub const api = bind.module("assets", .{
    .kind = .{ .singleton = Assets },
    .members = &.{
        bind.func("load", load),
        bind.func("createImage", createImage),
        AssetHandle.sub_api,
        ImageAsset.sub_api,
    },
});
