// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const gpu = @import("../gpu/gpu.zig");
const Filesystem = @import("../filesystem/Filesystem.zig");
const bind = @import("../scripting/bind/bind.zig");
const render = @import("../render/render.zig");
const Uri = @import("../core/Uri.zig");
const Perf = @import("../perf/Perf.zig");
const Summit = @import("root").Summit;
pub const AssetData = @import("AssetData.zig");
pub const types = @import("types.zig");

const purge_rate: std.Io.Duration = .fromMilliseconds(500);

pub const UploadContext = struct {
    /// For images only
    is_cubemap: bool = false,
};

pub const AssetHandle = struct {
    id: u64,

    fn getAssets() *Assets {
        return &Summit.singleton().assets;
    }

    pub fn hasCpuData(self: AssetHandle) bool {
        return if (getAssets().getCpuData(self.id)) |_| true else |_| false;
    }

    pub fn hasGpuData(self: AssetHandle) bool {
        return if (getAssets().getGpuData(self.id)) |_| true else |_| false;
    }

    // handling functions for these errors at every call site would be
    // annoying, it's better to handle it here instead of bubbling it up to the caller
    pub fn cpuClone(self: AssetHandle) AssetHandle {
        getAssets().cpuRef(self.id) catch {
            std.log.warn("attempt to clone cpu data when none exists", .{});
        };
        return self;
    }

    pub fn cpuRelease(self: AssetHandle) void {
        getAssets().cpuDeref(self.id) catch {
            std.log.warn("attempt to release cpu data when none exists", .{});
        };
    }

    pub fn gpuClone(self: AssetHandle) AssetHandle {
        getAssets().gpuRef(self.id) catch {
            std.log.warn("attempt to clone gpu data when none exists", .{});
        };
        return self;
    }

    pub fn gpuRelease(self: AssetHandle) void {
        getAssets().gpuDeref(self.id) catch {
            std.log.warn("attempt to release gpu data when none exists", .{});
        };
    }

    pub fn cpuGet(self: AssetHandle, comptime asset_type: AssetData.AssetType) !switch (asset_type) {
        .mesh => types.Mesh,
        .image => types.Image,
        .font => types.Font,
        .audio => types.AudioStream,
        .script => types.ScriptBytecode,
    } {
        const data = try getAssets().getCpuData(self.id);
        const a_type = @as(AssetData.AssetType, data);
        if (a_type != asset_type) return error.WrongAssetKind;

        return @field(data, @tagName(asset_type));
    }

    pub fn gpuGet(self: AssetHandle, comptime asset_type: AssetData.AssetType) !switch (asset_type) {
        .mesh => gpu.types.GpuMesh,
        .image => gpu.GpuDevice.GpuImage,
        .font => render.text.FontAtlas,
        else => unreachable,
    } {
        const data = try getAssets().getGpuData(self.id);
        const a_type = @as(AssetData.AssetType, data);
        if (a_type != asset_type) return error.WrongAssetKind;
        if (!a_type.uploadable()) return error.UnuploadableAssetKind;

        return @field(data, @tagName(asset_type));
    }

    pub fn ensureGpuGet(self: AssetHandle, comptime asset_type: AssetData.AssetType, upload_ctx: UploadContext) !switch (asset_type) {
        .mesh => gpu.types.GpuMesh,
        .image => gpu.GpuDevice.GpuImage,
        .font => render.text.FontAtlas,
        else => unreachable,
    } {
        if (!self.hasGpuData()) try self.upload(upload_ctx);
        return self.gpuGet(asset_type);
    }

    /// THIS DECREMENTS REFCOUNT OF CPU DATA
    /// Make sure to ref your cpu data if needed
    pub fn upload(self: AssetHandle, upload_ctx: UploadContext) !void {
        try getAssets().upload(self, upload_ctx);
        self.cpuRelease();
    }

    pub fn eql(self: AssetHandle, other: AssetHandle) bool {
        return self.id == other.id;
    }

    pub fn format(
        self: @This(),
        writer: *std.Io.Writer,
    ) std.Io.Writer.Error!void {
        try writer.print("Asset {d}", .{self.id});
    }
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

const hash_seed = 1337;
const PerfCategory = Perf.Category("Assets");

const Assets = @This();
io: std.Io,
allocator: std.mem.Allocator,
gpu_device: *gpu.GpuDevice,
filesystem: *Filesystem,
slots: std.AutoHashMap(u64, AssetEntry),
last_purge: std.Io.Timestamp,

pub fn init(allocator: std.mem.Allocator, io: std.Io, gpu_device: *gpu.GpuDevice, filesystem: *Filesystem) !Assets {
    return .{
        .io = io,
        .allocator = allocator,
        .gpu_device = gpu_device,
        .filesystem = filesystem,
        .slots = .init(allocator),
        .last_purge = .now(io, .awake),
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
    const id = std.hash.Wyhash.hash(hash_seed, uri);
    if (self.slots.getPtr(id)) |slot| if (slot.cpu_data != null) {
        slot.cpu_data_refcount.? += 1;
        return .{ .id = id };
    };

    std.log.debug("Loading asset '{s}'", .{uri});
    const bytes = try self.filesystem.read(self.allocator, uri);
    defer self.allocator.free(bytes);

    const data: AssetData.CpuAssetData = try .parse(self.allocator, self.io, uri, bytes);
    try self.slots.put(id, .{ .cpu_data = data, .cpu_data_refcount = 1, .uri = try self.allocator.dupe(u8, uri) });

    return .{ .id = id };
}

pub fn upload(self: *Assets, handle: AssetHandle, upload_ctx: UploadContext) !void {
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
        try .fromCpuData(entry.cpu_data.?, entry.uri, self.allocator, self.gpu_device, upload_ctx);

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
        bind.func("load", Assets.load),
        bind.handle(AssetHandle, .{
            .release = bind.func("release", AssetHandle.cpuRelease),
            .ops = .{ .eq = .{ .member = bind.func("eq", AssetHandle.eql) }, .tostring = .auto },
        }),
    },
});
