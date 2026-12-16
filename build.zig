// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const Translator = @import("translate_c").Translator;
const diligent_vendor = @import("diligent_engine");

// The newlines are needed for these headers so concatenating doesn't break them
const assimp_headers =
    \\#include "assimp/cimport.h"
    \\#include "assimp/scene.h"
    \\#include "assimp/postprocess.h"
    \\
;

const freetype_headers =
    \\#include "ft2build.h"
    \\#include FT_FREETYPE_H
    \\#include FT_MODULE_H
    \\
;

const dr_libs_headers =
    \\#include "dr_mp3.h"
    \\#include "dr_wav.h"
    \\
;

const dr_libs_impl =
    \\#define DR_MP3_IMPLEMENTATION
    \\#include "dr_mp3.h"
    \\#define DR_WAV_IMPLEMENTATION
    \\#include "dr_wav.h"
    \\
;

const spirv_cross_headers =
    \\#include "spirv_cross_c.h"
    \\
;

// These 3 following headers are specifically for
// implementations of each backend in os/backends/*os name*.
const windows_c_headers =
    \\
;

const darwin_c_headers =
    // Scheduling
    \\#include <sys/sysctl.h>
    \\#include <pthread.h>
    \\
;

const linux_c_headers =
    // Scheduling
    \\#include <sched.h>
    \\#include <sys/resource.h>
    \\#include <unistd.h>
    \\#include <sys/syscall.h>
    \\
;

// Shaders in `src/shaders` to compile
const shaders = [_][]const u8{ "depth_prepass", "forward", "gizmo", "skybox", "light_cull", "painter", "ui" };

// For Apple platforms
const SdkPaths = struct {
    frameworks: []const u8,
    includes: []const u8,
    libs: []const u8,

    fn resolve(b: *std.Build, sdk_path: ?[]const u8) ?SdkPaths {
        const path = sdk_path orelse return null;
        return .{ .frameworks = b.pathJoin(&.{ path, "System", "Library", "Frameworks" }), .includes = b.pathJoin(&.{ path, "usr", "include" }), .libs = b.pathJoin(&.{ "/", "usr", "lib" }) };
    }

    fn applyToTranslator(self: SdkPaths, translator: Translator) void {
        translator.addIncludePath(.{ .cwd_relative = self.includes });
        translator.addFrameworkPath(.{ .cwd_relative = self.frameworks });
    }

    fn applyToModule(self: SdkPaths, module: *std.Build.Module) void {
        module.addFrameworkPath(.{ .cwd_relative = self.frameworks });
        module.addIncludePath(.{ .cwd_relative = self.includes });
        module.addLibraryPath(.{ .cwd_relative = self.libs });
    }
};

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const sdk_path = b.option([]const u8, "sdk", "Path to macOS SDK (looks something like MacOSX26.5.sdk)") orelse std.zig.system.darwin.getSdk(b.allocator, b.graph.io, &target.result);
    const sdk: ?SdkPaths = .resolve(b, sdk_path);

    const dep_sdl3 = b.dependency("sdl3", .{ .target = target, .optimize = optimize, .ext_mixer = true });
    const dep_zlua = b.dependency("zlua", .{ .target = target, .optimize = optimize, .lang = .luau });
    const dep_toml = b.dependency("toml", .{ .target = target, .optimize = optimize });
    const dep_zigimg = b.dependency("zigimg", .{ .target = target, .optimize = optimize });
    const dep_translate_c = b.dependency("translate_c", .{});
    const dep_diligent = b.dependency("diligent_engine", .{ .target = target, .optimize = optimize });
    const dep_freetype = b.dependency("freetype", .{ .target = target, .optimize = optimize });
    const dep_dr_libs = b.dependency("dr_libs", .{});
    const dep_assimp = b.dependency("zig_assimp", .{ .target = target, .optimize = optimize, .formats = "STL,Obj,FBX,glTF,glTF2", .double = false, .zlib = false });
    const dep_zphysics = b.dependency("zphysics", .{ .target = target, .optimize = optimize });
    const dep_zlib = b.dependency("zlib", .{ .target = target, .optimize = optimize });
    const dep_spirv_cross = b.dependency("spirv_cross", .{});

    const os_headers = switch (target.result.os.tag) {
        .windows => windows_c_headers,
        .macos, .ios, .tvos, .watchos, .visionos, .maccatalyst => darwin_c_headers,
        .linux => linux_c_headers,

        else => @panic("This platform is not supported by any existing backends."),
    };

    const c_src = b.addWriteFiles();
    const assimp_h = c_src.add("assimp.h", assimp_headers);
    const freetype_h = c_src.add("freetype.h", freetype_headers);
    const wrapper_h = c_src.add("wrapper.h", os_headers);
    const dr_libs_h = c_src.add("dr_libs.h", dr_libs_headers);
    const dr_libs_c = c_src.add("dr_libs_impl.c", dr_libs_impl);
    const spirv_cross_h = c_src.add("spirv_cross.h", spirv_cross_headers);

    const translator: Translator =
        .init(dep_translate_c, .{
            .name = "Translate system headers",
            .c_source_file = wrapper_h,
            .target = target,
            .optimize = optimize,
        });
    const assimp_translator: Translator =
        .init(dep_translate_c, .{
            .name = "Translate assimp",
            .c_source_file = assimp_h,
            .target = target,
            .optimize = optimize,
        });
    const freetype_translator: Translator =
        .init(dep_translate_c, .{
            .name = "Translate freetype",
            .c_source_file = freetype_h,
            .target = target,
            .optimize = optimize,
        });
    const dr_libs_translator: Translator =
        .init(dep_translate_c, .{
            .name = "Translate dr_libs",
            .c_source_file = dr_libs_h,
            .target = target,
            .optimize = optimize,
        });
    const spirv_cross_translator: Translator =
        .init(dep_translate_c, .{
            .name = "Translate spirv_cross",
            .c_source_file = spirv_cross_h,
            .target = target,
            .optimize = optimize,
        });

    // Options exposed to the engine
    const engine_options = b.addOptions();
    engine_options.addOption(diligent_vendor.Backends, "backends", .forOs(target.result.os.tag));

    const engine_mod = b.addModule("engine", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "sdl3", .module = dep_sdl3.module("sdl3") },
            .{ .name = "zlua", .module = dep_zlua.module("zlua") },
            .{ .name = "toml", .module = dep_toml.module("toml") },
            .{ .name = "zigimg", .module = dep_zigimg.module("zigimg") },
            .{ .name = "zphysics", .module = dep_zphysics.module("root") },
            .{ .name = "c", .module = translator.mod },
            .{ .name = "assimp", .module = assimp_translator.mod },
            .{ .name = "freetype", .module = freetype_translator.mod },
            .{ .name = "dr_libs", .module = dr_libs_translator.mod },
            .{ .name = "diligent", .module = dep_diligent.module("diligent") },
            .{ .name = "spirv_cross", .module = spirv_cross_translator.mod },
        },
    });
    engine_mod.addOptions("build_options", engine_options);

    const engine_lib = b.addLibrary(.{
        .name = "engine",
        .root_module = engine_mod,
        .linkage = .static,
    });

    // Build shaders
    const spirv_target = b.resolveTargetQuery(.{
        .cpu_arch = .spirv64,
        .os_tag = .vulkan,
        .ofmt = .spirv,
        .cpu_model = .{ .explicit = &std.Target.spirv.cpu.vulkan_v1_2 },
        .cpu_features_add = std.Target.spirv.featureSet(&.{ .int64, .mesh_shading_ext }),
    });

    for (shaders) |s| {
        const mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/shaders/{s}.zig", .{s})),
            .target = spirv_target,
            .optimize = optimize,
        });

        const obj = b.addObject(.{
            .name = s,
            .root_module = mod,
            .use_llvm = false,
            .use_lld = false,
        });

        // Validate bytecode
        const validate = b.addSystemCommand(&.{ "spirv-val", "-" });
        validate.addFileArg2(obj.getEmittedBin(), .{});
        validate.expectExitCode(0);

        engine_mod.addAnonymousImport(b.fmt("{s}_spv", .{s}), .{ .root_source_file = obj.getEmittedBin() });
        const install = b.addInstallBinFile(obj.getEmittedBin(), b.fmt("shaders/{s}.spv", .{s}));
        b.getInstallStep().dependOn(&install.step);
    }

    // Assimp
    const lib_assimp = dep_assimp.artifact("assimp");
    lib_assimp.root_module.linkLibrary(dep_zlib.artifact("z"));
    engine_mod.linkLibrary(lib_assimp);
    assimp_translator.addIncludePath(lib_assimp.getEmittedIncludeTree());

    // Freetype
    const lib_freetype = dep_freetype.artifact("freetype");
    engine_mod.linkLibrary(lib_freetype);
    freetype_translator.addIncludePath(lib_freetype.getEmittedIncludeTree());

    // dr_libs
    dr_libs_translator.addIncludePath(dep_dr_libs.path(""));
    engine_mod.addCSourceFile(.{ .file = dr_libs_c, .language = .c });
    engine_mod.addIncludePath(dep_dr_libs.path(""));

    // zphysics
    engine_mod.linkLibrary(dep_zphysics.artifact("joltc"));

    // spirv_tools
    spirv_cross_translator.addIncludePath(dep_spirv_cross.path(""));
    engine_mod.addCSourceFiles(.{
        .root = dep_spirv_cross.path(""),
        .flags = &.{
            "-DSPIRV_CROSS_NAMESPACE_OVERRIDE=summit_spirv_cross",
            "-DSPIRV_CROSS_C_API_GLSL",
            "-DSPIRV_CROSS_C_API_HLSL",
            "-DSPIRV_CROSS_C_API_CPP",
            "-DSPIRV_CROSS_C_API_REFLECT",
        },
        .files = &.{
            "spirv_cfg.cpp",
            "spirv_cpp.cpp",
            "spirv_cross.cpp",
            "spirv_cross_c.cpp",
            "spirv_cross_parsed_ir.cpp",
            "spirv_cross_util.cpp",
            "spirv_glsl.cpp",
            "spirv_hlsl.cpp",
            "spirv_parser.cpp",
            "spirv_reflect.cpp",
        },
    });

    // Executable
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "engine", .module = engine_mod },
        },
        .link_libc = true,
    });
    exe_mod.linkLibrary(engine_lib);

    const exe = b.addExecutable(.{
        .name = "summit",
        .root_module = exe_mod,
    });

    if (target.result.os.tag == .macos and sdk != null) {
        sdk.?.applyToTranslator(translator);
        sdk.?.applyToTranslator(assimp_translator);
        sdk.?.applyToTranslator(freetype_translator);
        sdk.?.applyToModule(engine_mod);
        sdk.?.applyToModule(exe_mod);

        engine_mod.linkFramework("CoreVideo", .{});
        engine_mod.linkFramework("Cocoa", .{});
        engine_mod.linkFramework("OpenGL", .{});
        engine_mod.linkFramework("IOKit", .{});
        engine_mod.linkFramework("CoreServices", .{});
        engine_mod.linkFramework("CoreGraphics", .{});
        engine_mod.linkFramework("CoreText", .{});

        // Link zlib for assimp
        lib_assimp.root_module.addFrameworkPath(.{ .cwd_relative = sdk.?.frameworks });
        lib_assimp.root_module.addLibraryPath(.{ .cwd_relative = sdk.?.libs });
        lib_assimp.root_module.linkSystemLibrary("z", .{});
    }

    b.installArtifact(engine_lib);
    b.installArtifact(exe);

    // Run
    const run_step = b.step("run", "Run the app");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    // Test (engine + executable)
    const test_step = b.step("test", "Test the engine and app");

    const engine_test = b.addTest(.{ .root_module = engine_mod });
    const run_engine_test = b.addRunArtifact(engine_test);
    run_engine_test.step.dependOn(b.getInstallStep());
    test_step.dependOn(&run_engine_test.step);

    const exe_test = b.addTest(.{ .root_module = exe_mod });
    const run_exe_test = b.addRunArtifact(exe_test);
    test_step.dependOn(&run_exe_test.step);

    // Docs
    const docs_mod = b.addModule("docs", .{
        .root_source_file = b.path("src/doc/gen.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "engine", .module = engine_mod },
        },
    });
    const docs_exe = b.addExecutable(.{
        .name = "docs",
        .root_module = docs_mod,
    });

    const run_docs_cmd = b.addRunArtifact(docs_exe);
    run_docs_cmd.addPassthruArgs();
    const docs_step = b.step("docs", "Generate docs");
    docs_step.dependOn(&run_docs_cmd.step);
}
