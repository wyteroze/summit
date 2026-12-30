// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const math = @import("../core/math/math.zig");
const zlua = @import("zlua");
const bind = @import("../scripting/bind/bind.zig");
const Assets = @import("Assets.zig");

const ImageAsset = @This();
handle: Assets.AssetHandle,

pub fn init(handle: Assets.AssetHandle) !ImageAsset {
    // Make sure it's actually an image
    _ = try handle.cpuGet(.image);
    return .{ .handle = handle };
}

pub fn release(self: ImageAsset) void {
    self.handle.cpuRelease();
}

pub fn get(self: ImageAsset) !Assets.types.Image {
    return self.handle.cpuGet(.image);
}

pub fn blit(self: ImageAsset, src: ImageAsset, src_x: u32, src_y: u32, w: u32, h: u32, dst_x: u32, dst_y: u32) !void {
    if (self.handle.hasGpuData()) return error.AlreadyUploaded;
    const dst = try self.get();
    try dst.blit(try src.get(), src_x, src_y, w, h, dst_x, dst_y);
}

pub fn size(self: ImageAsset) ![2]usize {
    const img = try self.get();
    return .{ img.width, img.height };
}

pub fn format(self: ImageAsset) !Assets.types.Image.Format {
    const img = try self.get();
    return img.format;
}

pub const sub_api = bind.handle(ImageAsset, .{
    .release = bind.func("release", release),
    .props = &.{
        bind.readonly("size", size),
        bind.readonly("format", format),
    },
    .methods = &.{
        bind.func("blit", blit),
        bind.func("release", release),
    },
});
