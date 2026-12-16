// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const Perf = @import("../perf/Perf.zig");
const c = @import("spirv_cross");

const success = c.SPVC_SUCCESS;

pub const TargetKind = enum {
    hlsl_5_0, // D3D11
    hlsl_5_1, // D3D12
    glsl,
    spirv,
};

pub const CompileResult = struct {
    /// Valid until `deinit`.
    code: [:0]const u8,

    pub fn deinit(self: *const CompileResult, allocator: std.mem.Allocator) void {
        allocator.free(self.code);
    }
};

fn errorCallback(_: ?*anyopaque, err: [*c]const u8) callconv(.c) void {
    std.log.err("SPVC error: {s}", .{err});
}

const PerfCategory = Perf.Category("Gpu.ShaderCompiler");
const SpirvCrossCompiler = @This();
context: *c.struct_spvc_context_s,

pub fn init() !SpirvCrossCompiler {
    var context = std.mem.zeroes(c.spvc_context);
    if (c.spvc_context_create(&context) != success) return error.ContextCreateFailed;
    context.?.spvc_context_set_error_callback(errorCallback, undefined);

    return .{ .context = context.? };
}

pub fn deinit(self: *SpirvCrossCompiler) void {
    self.context.destroy();
}

pub fn compileStage(
    self: SpirvCrossCompiler,
    allocator: std.mem.Allocator,
    source: [:0]const u8,
    entrypoint: [:0]const u8,
    target: TargetKind,
) !CompileResult {
    if (target == .spirv) return .{ .code = try allocator.dupeSentinel(u8, source, 0) };
    var ir = std.mem.zeroes(c.spvc_parsed_ir);

    if (source.len % 4 != 0) return error.InvalidSpirvLength;
    const words = try allocator.alloc(u32, source.len / 4);
    defer allocator.free(words);
    @memcpy(std.mem.sliceAsBytes(words), source);

    try wrapError(self.context.spvc_context_parse_spirv(words.ptr, words.len, &ir), error.ParseSpirvFailed);

    var compiler = std.mem.zeroes(c.spvc_compiler);
    try wrapError(self.context.spvc_context_create_compiler(switch (target) {
        .hlsl_5_0, .hlsl_5_1 => c.SPVC_BACKEND_HLSL,
        .glsl => c.SPVC_BACKEND_GLSL,
        .spirv => c.SPVC_BACKEND_NONE,
    }, ir, c.SPVC_CAPTURE_MODE_TAKE_OWNERSHIP, &compiler), error.CreateCompilerFailed);

    var entrypoints: [*c]const c.spvc_entry_point = undefined;
    var num_entrypoints: usize = 0;

    try wrapError(compiler.?.spvc_compiler_get_entry_points(&entrypoints, &num_entrypoints), error.GetEntrypointsFailed);
    var found: bool = false;
    for (0..num_entrypoints) |i| {
        const e = &entrypoints[i];
        if (std.mem.eql(u8, std.mem.span(e.name), entrypoint)) {
            try wrapError(compiler.?.spvc_compiler_set_entry_point(e.name, e.execution_model), error.SetEntrypointFailed);
            found = true;
            break;
        }
    }
    if (!found) return error.EntrypointNotFound;

    var options = std.mem.zeroes(c.spvc_compiler_options);
    try wrapError(compiler.?.spvc_compiler_create_compiler_options(&options), error.CreateCompilerOptionsFailed);
    try wrapError(switch (target) {
        .hlsl_5_0 => options.?.spvc_compiler_options_set_uint(c.SPVC_COMPILER_OPTION_HLSL_SHADER_MODEL, 50),
        .hlsl_5_1 => options.?.spvc_compiler_options_set_uint(c.SPVC_COMPILER_OPTION_HLSL_SHADER_MODEL, 51),
        else => success,
    }, error.SetCompilerOptionFailed);
    try wrapError(compiler.?.spvc_compiler_install_compiler_options(options), error.InstallCompilerOptionsFailed);

    var output: [*c]const u8 = undefined;
    try wrapError(compiler.?.compile(&output), error.CompileFailed);

    const dupe = try allocator.dupeSentinel(u8, std.mem.span(output), 0);
    self.context.spvc_context_release_allocations();

    return .{ .code = dupe };
}

fn wrapError(res: c.spvc_result, err: anyerror) !void {
    if (res != success) return err;
}
