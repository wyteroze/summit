// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.
//! Holds the engine state of Summit.

const std = @import("std");
const builtin = @import("builtin");
const engine = @import("../root.zig");
const Memory = @import("Memory.zig");
const frame = @import("frame.zig");
const Platform = engine.Platform;
const gpu = engine.gpu;
const Ecs = engine.Ecs;
const math = engine.core.math;
const scripting = engine.scripting;
const Os = engine.Os;
const core = engine.core;
const toml = engine.toml;
const Scheduler = engine.Scheduler;
const render = engine.render;
const Input = engine.Input;
const Ui = engine.Ui;
const Audio = engine.Audio;
const Windowing = engine.Windowing;
const Assets = engine.Assets;
const World3D = engine.World3D;
const Filesystem = engine.Filesystem;
const Perf = engine.Perf;
const Packages = engine.Packages;

var instantiated: *Summit = undefined;
pub fn singleton() *Summit {
    return instantiated;
}

// TODO: This is editor-territory stuff, it should be moved there when possible.
pub const Dependency = union(enum) {
    path: []const u8,
    // Fetching packages isn't possible yet.
    // version: []const u8,
};

pub const ProjectManifest = struct {
    project: struct {
        name: []const u8,
        package: []const u8,
    },
    dependencies: ?toml.HashMap(Dependency) = null,
    runtime: struct {
        init: ?[]const u8 = null,
    },
};

const Summit = @This();
io: std.Io,
allocator: std.mem.Allocator,

running: bool,
last_frame: std.Io.Timestamp,
manifest: ProjectManifest,

gpu_device: gpu.GpuDevice,

// Subsystems
memory: Memory,
os: Os,
ui: Ui,
ecs: Ecs,
audio: Audio,
renderer: render.Renderer,
gizmos: render.Gizmos,
input: Input,
scheduler: Scheduler,
runtime: scripting.Runtime,
assets: Assets,
windowing: Windowing,
platform: Platform,
world_3d: World3D,
filesystem: Filesystem,
perf: Perf,
packages: Packages,

pub fn init(self: *Summit, p_init: std.process.Init) !void {
    instantiated = self;

    self.running = true;
    self.memory = try .init(p_init.gpa);
    errdefer self.memory.deinit();

    const io = p_init.io;
    self.io = io;

    // TODO: This stuff should be moved to the editor. Runtime shouldn't have to do all this stuff.
    var project_path: []const u8 = undefined;
    const arena = p_init.arena.allocator();
    var args = try p_init.minimal.args.iterateAllocator(arena);
    var found: bool = false;
    while (args.next()) |a| {
        if (std.mem.eql(u8, "--project", a)) {
            const p = args.next() orelse {
                std.log.err("Please provide the project path, like '--project myproject/`", .{});
                return error.InvalidProjectPathArgument;
            };

            project_path = try arena.dupe(u8, p);
            found = true;
            break;
        }
    }
    if (!found) {
        std.log.err("Please provide a project path, like '--project myproject/'", .{});
        return error.ProjectPathNotProvided;
    }

    const manifest_path = try arena.print("{s}/Summit.toml", .{project_path});
    // Ensure it eixsts
    std.Io.Dir.cwd().access(io, manifest_path, .{}) catch |err| switch (err) {
        error.FileNotFound => {
            std.log.err("Manifest path not found; Summit.toml should exist under {s}", .{project_path});
            return err;
        },
        else => return err,
    };

    // Parse manifest
    var parser: toml.Parser(ProjectManifest) = .init(arena);
    parser.options.disallow_unknown_fields = true;

    const result = parser.parseFile(io, manifest_path) catch |err| {
        if (parser.error_info) |info| switch (info) {
            .parse => |pos| std.log.err("{s}: {t} at line {d}, position {d}", .{
                manifest_path, err, pos.line, pos.pos,
            }),
            .struct_mapping => |path| std.log.err("{s}: {t} in field '{s}'", .{
                manifest_path, err, try std.mem.join(arena, ".", path),
            }),
            .unknown_fields => |unknown| for (unknown.keys) |key| {
                std.log.err("{s}: unknown key '{s}' in table '{s}'", .{
                    manifest_path, key, try std.mem.join(arena, ".", unknown.path),
                });
            },
        };
        return err;
    };
    self.manifest = result.value;

    // Start initializing subsystems
    self.os = try .init(p_init, self.manifest.project.package);
    self.filesystem = .init(try self.getAlloc("Filesystem"));
    errdefer self.filesystem.deinit();
    try self.registerDefaultMounts(project_path);

    self.perf.init(io, try self.getAlloc("Perf"), &self.filesystem);
    errdefer self.perf.deinit();

    try self.scheduler.init(try self.getAlloc("Scheduler"), io, &self.os);
    errdefer self.scheduler.deinit();

    try self.platform.init(try self.getAlloc("Platform"), .initSdl());
    errdefer self.platform.deinit();

    try self.ecs.init(try self.getAlloc("Ecs"));
    errdefer self.ecs.deinit();

    self.ui = try .init(&self.ecs, try self.getAlloc("Ui"));
    errdefer self.ui.deinit();

    self.gpu_device = try .init(
        try self.getAlloc("Gpu"),
        // Uses the same memory allocator as the one above
        try .initDiligent(try self.getAlloc("Gpu")),
    );
    errdefer self.gpu_device.deinit();

    self.assets = try .init(try self.getAlloc("Assets"), io, &self.gpu_device, &self.filesystem);
    errdefer self.assets.deinit();

    // Skybox
    const skybox_cubemap = try self.assets.load("asset://images/skybox_island.png");
    try skybox_cubemap.upload(.{ .is_cubemap = true });

    self.renderer = try .init(try self.getAlloc("Renderer"), &self.gpu_device, try skybox_cubemap.gpuGet(.image));
    errdefer self.renderer.deinit();
    self.gizmos = .init(try self.getAlloc("Renderer.Gizmos"));
    errdefer self.gizmos.deinit();
    try self.windowing.init(try self.getAlloc("Windowing"), &self.platform, &self.renderer, &self.ui);
    errdefer self.windowing.deinit();

    try self.input.init(try self.getAlloc("Input"), &self.platform, &self.ui);

    // Create the world
    self.world_3d = undefined;
    try self.world_3d.init(
        io,
        try self.getAlloc("World3D"),
        try self.getAlloc("World3D.Physics"),
        &self.ecs,
    );
    errdefer self.world_3d.deinit();

    try self.audio.init(io, try self.getAlloc("Audio"), &self.platform);
    errdefer self.audio.deinit();

    self.packages = .init(try self.getAlloc("Packages"), &self.filesystem);
    errdefer self.packages.deinit();

    self.runtime = try .init(try self.getAlloc("LuaRuntime"));
    errdefer self.runtime.deinit();

    // We don't need the connection, we don't disconnect the event during engine lifetime.
    _ = try self.platform.platform_event.connect(onPlatformEvent, self);

    if (self.manifest.runtime.init) |path| {
        const s = self.assets.load(path) catch |e| {
            std.log.err("Failed to load script: {t}", .{e});
            return e;
        };

        // The actually relevant error already gets logged.
        try self.runtime.run(s);
    }
    try self.setupTestScene();
    self.last_frame = std.Io.Clock.awake.now(self.io);
}

pub fn deinit(self: *Summit) void {
    self.ecs.deinit();
    self.ui.deinit();
    self.audio.deinit();
    self.gizmos.deinit();
    self.renderer.deinit();
    self.world_3d.deinit();
    self.input.deinit();
    self.scheduler.deinit();
    self.runtime.deinit();
    self.packages.deinit();
    self.assets.deinit();
    self.gpu_device.deinit();
    self.windowing.deinit();
    self.platform.deinit();
    self.filesystem.deinit();
    self.perf.deinit();
    self.memory.deinit();
}

fn onPlatformEvent(self: *Summit, evt: Platform.desc.PlatformEvent) void {
    switch (evt.info) {
        .quit => self.running = false,
        .keyboard_key_down => |kb| {
            switch (kb.keycode) {
                .equals => self.memory.dumpCategories(),
                .minus => self.perf.dumpTrace("file://perfdump.json.gz") catch |e|
                    std.log.err("Failed to dump performance trace: {t}", .{e}),
                else => {},
            }
        },
        else => {},
    }
}

fn registerDefaultMounts(self: *Summit, project_path: []const u8) !void {
    const alloc = try self.getAlloc("Filesystem");

    // `asset://` (game `assets` directory)
    const assets_path = try std.Io.Dir.path.join(alloc, &.{ project_path, "assets" });
    defer alloc.free(assets_path);
    var assets = try Filesystem.Directory.open(self.io, alloc, std.Io.Dir.cwd(), assets_path, .{ .writable = false });
    try self.filesystem.mount("asset", assets.backend(), .{ .reserved = true });

    // `persist://` (directory in OS appdata directory named after project id)
    const persist_path = try self.os.filesystem().getPersistPath(alloc);
    defer alloc.free(persist_path);
    var persist = try Filesystem.Directory.open(self.io, alloc, std.Io.Dir.cwd(), persist_path, .{ .writable = true, .create = true });
    try self.filesystem.mount("persist", persist.backend(), .{ .reserved = true });

    // `cache://` (OS cache directory)
    const cache_path = try self.os.filesystem().getCachePath(alloc);
    defer alloc.free(cache_path);
    var cache = try Filesystem.Directory.open(self.io, alloc, std.Io.Dir.cwd(), cache_path, .{ .writable = true, .create = true });
    try self.filesystem.mount("cache", cache.backend(), .{ .reserved = true });

    // `file://` (OS file path)
    var file = try Filesystem.Directory.open(self.io, alloc, std.Io.Dir.cwd(), ".", .{ .writable = true });
    try self.filesystem.mount("file", file.backend(), .{ .scoped = false });
}

const PerfCategory = Perf.Category("Summit.update");
pub fn update(self: *Summit) void {
    const f = self.perf.beginFrame();
    defer self.perf.endFrame(f);

    const p = self.memory.pushMemoryPool();
    defer self.memory.popMemoryPool(p);

    const start = std.Io.Clock.awake.now(self.io);
    const dt = self.last_frame.durationTo(start);
    const dt_seconds: f32 = @floatCast(@as(f32, @floatFromInt(dt.toNanoseconds())) / std.time.ns_per_s);
    self.last_frame = start;

    const z = PerfCategory.beginZone(@src(), "Dispatch contacts");
    for (self.world_3d.getContacts()) |ct| {
        self.dispatchContact(ct);
        self.dispatchContact(ct.flipped());
    }
    PerfCategory.endZone(z);

    self.input.beginFrame();
    self.platform.poll();
    self.audio.tick();
    self.world_3d.update(dt_seconds);
    self.windowing.update();
    self.ui.update();
    self.ui.paint();
    frame.renderFrame(self) catch |e| std.log.err("Failed to render frame: {t}", .{e});
    frame.submitAudio(self);
    self.assets.tick(start);
    self.runtime.gcCollect();
}

pub fn setupTestScene(self: *Summit) !void {
    const window = try self.windowing.createWindow(.{ .title = "summit", .size = .new(1280, 720) });
    self.windowing.main_window = window;
    try window.focus();

    const world = self.world_3d.world;
    var ui = &self.ui;

    // Create a scene inside of the world
    const scene = try world.spawnEntity();

    const pos_id = world.components.id("Position").?;
    const rot_id = world.components.id("Rotation").?;
    const scale_id = world.components.id("Scale").?;
    const listener_id = world.components.id("AudioListener").?;
    const camera_id = world.components.id("Camera").?;
    const script_id = world.components.id("Script").?;
    const scene_id = world.components.id("Scene").?;
    const light_id = world.components.id("Light").?;

    const w3d_handle = self.world_3d.asHandle();
    // Systems
    {
        const a = try self.assets.load("asset://systems/fly_cam.luau");
        defer a.cpuRelease();
        const script = try self.runtime.loadScript(a, .{ .world = w3d_handle });
        _ = self.runtime.instantiateSystem(script, world) catch |e| std.log.err("Failed to instantiate fly system: {t}", .{e});
    }
    {
        const a = try self.assets.load("asset://systems/spin.luau");
        defer a.cpuRelease();
        const script = try self.runtime.loadScript(a, .{ .world = w3d_handle });
        _ = self.runtime.instantiateSystem(script, world) catch |e| std.log.err("Failed to instantiate spin system: {t}", .{e});
    }

    // Make a camera for the scene
    const camera = try world.spawnEntity();
    try world.set(camera, pos_id, math.Vec3, .new(0, 0, 0));
    try world.set(camera, rot_id, math.Quat, .identity);
    try world.set(camera, scale_id, math.Vec3, .new(1, 1, 1));
    try world.set(camera, listener_id, Audio.types.AudioListener, .{});
    try world.set(camera, camera_id, World3D.types.Camera, .{});

    const camera_2 = try world.spawnEntity();
    try world.set(camera_2, pos_id, math.Vec3, .new(0, 0, 0));
    try world.set(camera_2, rot_id, math.Quat, .identity);
    try world.set(camera_2, scale_id, math.Vec3, .new(1, 1, 1));
    try world.set(camera_2, camera_id, World3D.types.Camera, .{});

    try world.set(scene, scene_id, World3D.types.Scene, .{});

    // Spawn a new entity
    const entity = try world.spawnEntity();

    const floor = try world.spawnEntity();

    const light = try world.spawnEntity();
    try world.set(light, light_id, render.types.Light, .{
        .color = .fromRgbFloat(1.0, 1.0, 1.0, 1.0),
        .intensity = 5,
        .kind = .{ .point = .{ .radius = 10 } },
    });
    try world.set(light, pos_id, math.Vec3, .zero);
    try world.setParent(light, scene);

    // Parent the component under the scene
    try world.setParent(entity, scene);

    // Scripts
    {
        const a = try self.assets.load("asset://scripts/camera.luau");
        const script = try self.runtime.loadScript(a, .{ .world = w3d_handle });
        try world.set(camera, script_id, scripting.Script.Instance, script);
        self.runtime.instantiateEntity(script, camera) catch |e| std.log.err("Failed to instantiate camera script: {t}", .{e});
    }
    {
        const a = try self.assets.load("asset://scripts/floor.luau");
        const script = try self.runtime.loadScript(a, .{ .world = w3d_handle });
        try world.set(floor, script_id, scripting.Script.Instance, script);
        self.runtime.instantiateEntity(script, floor) catch |e| std.log.err("Failed to instantiate floor script: {t}", .{e});
    }

    // Render at logical size for 3D, while UI renders at pixel size to stay crisp.
    const view_entity = try ui.world.spawnEntity();
    try ui.world.set(view_entity, ui.component_ids.render_view, Ui.types.RenderViewOptions, .{ .camera = camera, .scene = scene });
    try ui.world.set(view_entity, ui.component_ids.position, math.Vec2, .new(0, 0));
    try ui.world.set(view_entity, ui.component_ids.size, Ui.types.SizeMode, .{ .width = .fill, .height = .fill });
    try ui.world.setParent(view_entity, (try window.getElement()).entity);
}

fn getAlloc(self: *Summit, category: []const u8) !std.mem.Allocator {
    return self.memory.ensureGetCategoryAllocator(category);
}

fn dispatchEvent(self: *Summit, entity: Ecs.Entity, evt: Ecs.EventCallback) void {
    const world = self.ecs.getWorld(entity.world_id) catch return;
    if (!world.isEntityAlive(entity)) return;

    const script_id = self.world_3d.component_ids.script;

    // First, the entity's own script
    if (world.getComponent(entity, script_id, scripting.Script.Instance) catch null) |inst| blk: {
        const s = self.runtime.getScript(inst.*) catch break :blk;
        self.runtime.dispatch(s, entity, evt);
    }

    // Then systems whose query matches
    world.systems.dispatchEvent(world, entity, evt);
}

fn dispatchContact(self: *Summit, c: World3D.Physics.Contact) void {
    const evt: Ecs.EventCallback = switch (c.kind) {
        .began => if (c.sensor)
            .{ .sensorEntered = .{ .other = c.other } }
        else
            .{ .contactBegan = .{ .other = c.other, .contact = c } },
        .ended => if (c.sensor)
            .{ .sensorExited = .{ .other = c.other } }
        else
            .{ .contactEnded = .{ .other = c.other } },
    };
    self.dispatchEvent(c.entity, evt);
}
