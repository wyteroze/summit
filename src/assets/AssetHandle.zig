// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const zlua = @import("zlua");
const Assets = @import("Assets.zig");
const AssetData = Assets.AssetData;
const types = Assets.types;
const gpu = @import("../gpu/gpu.zig");
const render = @import("../render/render.zig");
const Summit = @import("root").Summit;

// TODO: I really don't like how Lua and Zig have two almost completely different APIs for asset handles.
// I think the Lua one is nicer to use, but Lua doesn't need to handle GPU assets, unlike Zig.
// That needs to be kept in mind when deciding if the API will work fine for Zig.

const AssetHandle = @This();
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

pub fn ensureGpuGet(self: AssetHandle, comptime opts: Assets.UploadOptions) !switch (opts) {
    .mesh => gpu.types.GpuMesh,
    .image => gpu.GpuDevice.GpuImage,
    .font => render.text.FontAtlas,
    else => unreachable,
} {
    if (!self.hasGpuData()) try self.upload(opts);
    return self.gpuGet(std.meta.activeTag(opts));
}

/// THIS DECREMENTS REFCOUNT OF CPU DATA
/// Make sure to ref your cpu data if needed
pub fn upload(self: AssetHandle, opts: Assets.UploadOptions) !void {
    try getAssets().upload(self, opts);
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

// Lua API

fn kind(self: AssetHandle) !AssetData.AssetType {
    return std.meta.activeTag(try getAssets().getCpuData(self.id));
}

fn pushAsset(self: AssetHandle, asset_type: AssetData.AssetType, l: *zlua.Lua) !bind.Pushed {
    const runtime = &Summit.singleton().runtime;

    switch (asset_type) {
        .image => runtime.binder.pushValue(l, try Assets.ImageAsset.init(self)),
        else => return error.UnsupportedAssetType,
    }
    return .{ .n = 1 };
}

const bind = @import("../scripting/bind/bind.zig");
pub const sub_api = bind.handle(AssetHandle, .{
    .release = bind.func("release", AssetHandle.cpuRelease),
    .methods = &.{
        bind.func("get", struct {
            fn c(self: AssetHandle, l: *zlua.Lua) !bind.Pushed {
                return self.pushAsset(try self.kind(), l);
            }
        }.c),
        bind.func("expect", struct {
            fn c(self: AssetHandle, expected: AssetData.AssetType, l: *zlua.Lua) !bind.Pushed {
                if (try self.kind() != expected) return error.WrongAssetKind;
                return self.pushAsset(expected, l);
            }
        }.c),
        bind.func("as", struct {
            fn c(self: AssetHandle, expected: AssetData.AssetType, l: *zlua.Lua) !bind.Pushed {
                if (try self.kind() != expected) {
                    l.pushNil();
                    return .{ .n = 1 };
                }
                return self.pushAsset(expected, l);
            }
        }.c),
    },
    .ops = .{
        .eq = .{ .member = bind.func("eq", AssetHandle.eql) },
        .tostring = .auto,
    },
});
