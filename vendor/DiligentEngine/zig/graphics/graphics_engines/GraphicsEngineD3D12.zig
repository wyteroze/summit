// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const c = @import("c");
const types = @import("types.zig");
const graphics = @import("../graphics.zig");
const primitives = @import("../../primitives/primitives.zig");
const platforms = @import("../../platforms/platforms.zig");
const helpers = @import("../../helpers.zig");

pub const CreateInfo = types.EngineD3D12CreateInfo;
pub const Factory = EngineFactoryD3D12;

pub const EngineFactoryD3D12 = struct {
    raw: *c.IEngineFactoryD3D12,

    /// Creates a render device and device contexts for D3D12 backend
    pub fn createDeviceAndContexts(
        self: EngineFactoryD3D12,
        create_info: CreateInfo,
    ) !struct { graphics.RenderDevice, graphics.DeviceContext } {
        var device: [*c]c.IRenderDevice = null;
        var contexts: [1]?*c.IDeviceContext = .{null};

        self.method("CreateDeviceAndContextsD3D12")(
            self.raw,
            @ptrCast(&create_info),
            &device,
            @ptrCast(&contexts),
        );

        if (device == null) return error.DeviceCreationFailed;
        const immediate = contexts[0] orelse return error.ContextsCreationFailed;

        return .{
            .{ .raw = device.? },
            .{ .raw = immediate },
        };
    }

    /// Creates a swap chain for D3D12-based engine implementation
    pub fn createSwapchain(
        self: EngineFactoryD3D12,
        device: graphics.RenderDevice,
        immediate_context: graphics.DeviceContext,
        swapchain_desc: types.SwapchainDesc,
        window: platforms.NativeWindow,
    ) !graphics.Swapchain {
        var swapchain: [*c]c.ISwapChain = null;

        self.method("CreateSwapChainD3D12")(
            self.raw,
            device.raw,
            immediate_context.raw,
            @ptrCast(&swapchain_desc),
            @ptrCast(&types.FullScreenModeDesc{}),
            @ptrCast(&window),
            &swapchain,
        );

        if (swapchain == null) return error.SwapchainCreationFailed;

        return .{ .raw = swapchain.? };
    }

    pub const method = helpers.methodHelper(@This(), "EngineFactoryD3D12");
    pub const asBase = helpers.baseHelper(EngineFactoryD3D12, graphics.EngineFactory);
    pub const fromBase = helpers.baseHelper(graphics.EngineFactory, EngineFactoryD3D12);
};

/// If an allocator is passed as the first argument, it will be set as the factory's allocator.
/// Note that the allocator must stay alive for the lifetime of the factory.
pub fn loadAndGetFactory(maybe_allocator: ?*primitives.MemoryAllocator.ZigAllocator) !EngineFactoryD3D12 {
    const f = c.Diligent_LoadAndGetEngineFactoryD3D12() orelse return error.FactoryUnavailable;
    if (maybe_allocator) |allocator| {
        (graphics.EngineFactory{ .raw = @ptrCast(f) }).setMemoryAllocator(allocator.memoryAllocator());
    }

    return .{ .raw = f };
}
