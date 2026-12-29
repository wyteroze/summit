// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const bind = @import("../scripting/bind/bind.zig");
const Ecs = @import("../ecs/Ecs.zig");
const core = @import("../core/core.zig");
const math = @import("../core/math/math.zig");
const render = @import("../render/render.zig");
const Perf = @import("../perf/Perf.zig");
const reflow = @import("reflow.zig");
const tessellate = @import("tessellate.zig").tessellate;
const Windowing = @import("../windowing/Windowing.zig");
pub const Painter = @import("Painter.zig");
pub const collect = @import("collect.zig");
pub const types = @import("types.zig");

const u64_max = std.math.maxInt(u64);
pub const border_max = 100;

pub const Interactable = bool;
pub const PointerSignal = core.signal.Signal(.{math.Vec2});
pub const ElementSignals = struct {
    // Nullable until Lua access them.
    // We can't really know for certain what it does
    // with an event that it accesses (like, `_ = elem.Pressed` for some reason),
    // but it's uncommon for someone to just access a signal for no reason.
    // This behavior should be documented in the future.
    pointer_down: ?*PointerSignal = null,
    pointer_up: ?*PointerSignal = null,
    activated: ?*PointerSignal = null,
    pointer_entered: ?*PointerSignal = null,
    pointer_moved: ?*PointerSignal = null,
    pointer_left: ?*PointerSignal = null,

    pub fn deinit(self: *ElementSignals) void {
        const info = @typeInfo(ElementSignals).@"struct";
        inline for (info.field_names) |nm| if (@field(self, nm)) |s| s.retire();
    }
};

pub const ComponentIds = struct {
    position: Ecs.ComponentId,
    size: Ecs.ComponentId,
    layout: Ecs.ComponentId,
    color: Ecs.ComponentId,
    opacity: Ecs.ComponentId,
    text: Ecs.ComponentId,
    render_view: Ecs.ComponentId,
    computed_size: Ecs.ComponentId,
    computed_position: Ecs.ComponentId,
    computed_text_layout: Ecs.ComponentId,
    image: Ecs.ComponentId,
    corner_radii: Ecs.ComponentId,
    borders: Ecs.ComponentId,
    signals: Ecs.ComponentId,
    interactable: Ecs.ComponentId,
    window: Ecs.ComponentId,
    painter: Ecs.ComponentId,
};

const PerfCategory = Perf.Category("Ui");
const Ui = @This();
allocator: std.mem.Allocator,
frame_allocator: std.heap.ArenaAllocator,
component_ids: ComponentIds,
world: *Ecs.World,
changed: std.ArrayList(Ecs.Entity),
dispatcher: core.signal.Dispatcher,

pressed: ?Ecs.Entity = null,
hovered: ?Ecs.Entity = null,
pointer_pos: math.Vec2 = .zero,
roots: std.ArrayList(Ecs.Entity) = .empty,
painters: std.AutoHashMap(u64, *Painter.PainterState),

pub fn init(ecs: *Ecs, allocator: std.mem.Allocator) !Ui {
    var world = try ecs.createWorld();

    const position = try world.registerComponent(math.Vec2, "Position");
    const size = try world.registerComponent(types.SizeMode, "Size");
    const layout = try world.registerComponent(types.Layout, "Layout");
    const color = try world.registerComponent(core.Color, "Color");
    const opacity = try world.registerComponent(f32, "Opacity");
    const text = try world.registerComponent(types.Text, "Text");
    const render_view = try world.registerComponent(types.RenderViewOptions, "RenderView");
    const computed_size = try world.registerComponent(math.Vec2, "ComputedSize");
    const computed_position = try world.registerComponent(math.Vec2, "ComputedPosition");
    const computed_text_layout = try world.registerComponent(types.ComputedTextLayout, "ComputedTextLayout");
    const image = try world.registerComponent(types.Image, "Image");
    const corner_radii = try world.registerComponent(types.CornerRadii, "CornerRadii");
    const borders = try world.registerComponent(types.Borders, "Borders");
    const signals = try world.registerComponent(ElementSignals, "ElementSignals");
    const interactable = try world.registerComponent(Interactable, "Interactable");
    const window = try world.registerComponent(types.Window, "Window");
    const painter = try world.registerComponent(Painter, "Painter");

    return .{
        .allocator = allocator,
        .frame_allocator = .init(allocator),
        .world = world,
        .dispatcher = .init(allocator),
        .changed = .empty,
        .painters = .init(allocator),
        .component_ids = .{
            .position = position,
            .size = size,
            .layout = layout,
            .color = color,
            .corner_radii = corner_radii,
            .opacity = opacity,
            .text = text,
            .render_view = render_view,
            .computed_size = computed_size,
            .computed_position = computed_position,
            .computed_text_layout = computed_text_layout,
            .image = image,
            .borders = borders,
            .signals = signals,
            .interactable = interactable,
            .window = window,
            .painter = painter,
        },
    };
}

pub fn deinit(self: *Ui) void {
    var it = self.painters.valueIterator();
    while (it.next()) |s| {
        s.*.deinit(self.allocator);
        self.allocator.destroy(s.*);
    }
    self.painters.deinit();
    self.dispatcher.deinit();

    self.roots.deinit(self.allocator);
    self.frame_allocator.deinit();
}

pub fn update(self: *Ui) void {
    const z = PerfCategory.beginZone(@src(), "Update");
    defer PerfCategory.endZone(z);
    self.dispatcher.flush();

    const world = self.world;
    const changed = world.changedEntities();
    if (changed.len == 0) return;
    for (changed) |e| {
        if (!world.isEntityAlive(e) or world.getParentUnchecked(e) != null) continue;
        const known = for (self.roots.items) |r| {
            if (r.eql(e)) break true;
        } else false;

        if (!known) self.roots.append(self.allocator, e) catch @panic("Out of memory");
    }

    reflow.reflowUi(world, self.component_ids, changed, self.allocator, self.frame_allocator.allocator());
    _ = self.frame_allocator.reset(.retain_capacity);
    world.clearChanged();
}

pub fn paint(self: *Ui) void {
    const z = PerfCategory.beginZone(@src(), "Update painters");
    defer PerfCategory.endZone(z);
    const allocator = self.frame_allocator.allocator();
    const ids = self.component_ids;
    const w = self.world;

    {
        var dead: std.ArrayList(u64) = .empty;
        defer dead.deinit(self.allocator);
        var it = self.painters.iterator();
        while (it.next()) |kv| {
            const e = kv.value_ptr.*.entity;
            if (!w.isEntityAlive(e) or w.getComponentUnchecked(e, ids.painter, Painter) == null)
                dead.append(self.allocator, kv.key_ptr.*) catch {};
        }
        for (dead.items) |k| if (self.painters.fetchRemove(k)) |kv| {
            kv.value.deinit(self.allocator);
            self.allocator.destroy(kv.value);
        };
    }

    var paint_entities: std.ArrayList(Ecs.Entity) = .empty;
    var iter = self.world.queryUnchecked(&.{ids.painter}).iterator();
    while (iter.next()) |e| paint_entities.append(allocator, e) catch @panic("Out of memory");

    for (paint_entities.items) |e| {
        if (!w.isEntityAlive(e)) continue;
        const size = (w.getComponentUnchecked(e, ids.computed_size, math.Vec2) orelse continue).*;
        const st = self.painterState(e) catch continue;

        if (st.needs_paint or !size.eq(st.drawn_size)) {
            st.drawn_size = size;
            st.needs_paint = false;

            if (st.on_paint) |sig| {
                st.commands.clearRetainingCapacity();
                sig.fire(.{});
                self.dispatcher.flush();
            }
            st.dirty = true;
        }

        if (st.dirty) {
            tessellate(self.allocator, st.commands.items, &st.mesh) catch |err|
                std.log.err("Failed to tessellate: {s}", .{@errorName(err)});
            st.dirty = false;
        }
    }
}

pub fn painterState(self: *Ui, e: Ecs.Entity) !*Painter.PainterState {
    const gop = try self.painters.getOrPut(e.toU64());
    if (!gop.found_existing) {
        errdefer _ = self.painters.remove(e.toU64());
        const s = try self.allocator.create(Painter.PainterState);
        s.* = .{ .entity = e };
        gop.value_ptr.* = s;
    }

    return gop.value_ptr.*;
}

pub const CreateElementOptions = struct {
    parent: ?Element = null,
    size: ?types.SizeMode = null,
    position: ?math.Vec2 = null,
    layout: ?types.Layout = null,
    color: ?core.Color = null,
    opacity: ?f32 = null,
    text: ?types.Text = null,
    image: ?types.Image = null,
    corner_radii: ?types.CornerRadii = null,
    borders: ?types.Borders = null,
    interactable: ?Interactable = null,
    painter: ?Painter = null,
    render_view: ?types.RenderViewOptions = null,
};

pub fn createElement(self: *Ui, windowing: *Windowing, options: ?CreateElementOptions) !Element {
    const entity = try self.world.spawnEntity();
    errdefer self.world.destroyEntityUnchecked(entity);

    const opts = options orelse return .{ .entity = entity };
    const parent = if (opts.parent) |p|
        p.entity
    else if (windowing.main_window) |w|
        (try w.getElement()).entity
    else
        null;

    // This also checks if the parent is valid
    try self.world.setParent(entity, parent);
    try self.world.set(entity, self.component_ids.interactable, Interactable, if (opts.interactable) |i| i else false);
    try self.world.set(entity, self.component_ids.size, types.SizeMode, if (opts.size) |s| s else .{});
    try self.world.set(entity, self.component_ids.position, math.Vec2, if (opts.position) |p| p else .zero);
    try self.world.set(entity, self.component_ids.color, core.Color, if (opts.color) |c| c else .{});
    try self.world.set(entity, self.component_ids.opacity, f32, if (opts.opacity) |o| o else 1);
    try self.world.set(entity, self.component_ids.borders, types.Borders, if (opts.borders) |b| b else .{});
    try self.world.set(entity, self.component_ids.corner_radii, types.CornerRadii, if (opts.corner_radii) |c| c else .{});

    if (opts.layout) |l| try self.world.set(entity, self.component_ids.layout, types.Layout, l);
    if (opts.text) |*t| {
        try @constCast(t).own(self);
        try self.world.set(entity, self.component_ids.text, types.Text, t.*);
    }
    if (opts.image) |i| try self.world.set(entity, self.component_ids.image, types.Image, i);
    if (opts.painter) |p| try self.world.set(entity, self.component_ids.painter, Painter, p);
    if (opts.render_view) |rv| {
        if (rv.camera == Ecs.Entity.invalid or rv.scene == Ecs.Entity.invalid) {
            std.log.err("RenderViewOptions must have valid camera and scene entities.", .{});
            return error.InvalidRenderViewEntities;
        }

        try self.world.set(entity, self.component_ids.render_view, types.RenderViewOptions, rv);
    }

    return .{ .entity = entity };
}

pub fn getSignal(self: *Ui, e: Ecs.Entity, comptime field: []const u8) !*PointerSignal {
    const id = self.component_ids.signals;
    const w = self.world;

    const s = (try w.getComponent(e, id, ElementSignals)) orelse blk: {
        try w.set(e, id, ElementSignals, .{});
        break :blk w.getComponentUnchecked(e, id, ElementSignals).?;
    };

    if (@field(s, field) == null)
        @field(s, field) = try PointerSignal.create(self.allocator, &self.dispatcher);
    return @field(s, field).?;
}

// Used by `Input`

pub fn pointerPressed(self: *Ui, win_id: u32, pos: math.Vec2) bool {
    _ = win_id;

    self.updateHover(pos);
    const t = self.hitTestRoots(pos) orelse return false;

    self.pressed = t;
    self.bubble("pointer_down", t, pos);

    return true;
}

pub fn pointerReleased(self: *Ui, win_id: u32, pos: math.Vec2) bool {
    _ = win_id;
    const pressed = self.pressed orelse return false;
    defer self.pressed = null;

    if (!self.world.isEntityAlive(pressed)) return true;
    if (self.hitTestRoots(pos)) |hit| {
        self.bubble("pointer_up", hit, pos);
        if (selfOrAncestor(self.world, pressed, hit))
            self.bubble("activated", pressed, pos);
    }

    return true;
}

pub fn pointerMoved(self: *Ui, win_id: u32, pos: math.Vec2) bool {
    _ = win_id;
    self.updateHover(pos);
    return self.pressed != null;
}

fn selfOrAncestor(world: *Ecs.World, maybe_ancestor: Ecs.Entity, e: Ecs.Entity) bool {
    var cur: ?Ecs.Entity = e;
    while (cur) |c| : (cur = world.getParentUnchecked(c)) if (c.eql(maybe_ancestor)) return true;
    return false;
}

fn bubble(self: *Ui, comptime field: []const u8, target: Ecs.Entity, pos: math.Vec2) void {
    const w = self.world;
    var cur: ?Ecs.Entity = target;
    while (cur) |e| : (cur = w.getParentUnchecked(e)) {
        const s = w.getComponentUnchecked(e, self.component_ids.signals, ElementSignals) orelse continue;
        if (@field(s, field)) |sig| sig.fire(.{pos});
    }
}

fn isInteractive(self: *Ui, e: Ecs.Entity) bool {
    const w = self.world;
    if (w.getComponentUnchecked(e, self.component_ids.interactable, Interactable)) |i| return i.*;
    return w.getComponentUnchecked(e, self.component_ids.signals, ElementSignals) != null;
}

fn hitTest(self: *Ui, e: Ecs.Entity, p: math.Vec2) ?Ecs.Entity {
    const z = PerfCategory.beginZone(@src(), "Hit test");
    defer PerfCategory.endZone(z);

    const w = self.world;
    const pos = w.getComponentUnchecked(e, self.component_ids.computed_position, math.Vec2) orelse return null;
    const size = w.getComponentUnchecked(e, self.component_ids.computed_size, math.Vec2) orelse return null;

    if (p.x < pos.x or p.y < pos.y or p.x >= pos.x + size.x or p.y >= pos.y + size.y) return null;

    const children = w.getChildrenUnchecked(e);
    var i = children.len;
    while (i > 0) {
        i -= 1;
        if (self.hitTest(children[i], p)) |hit|
            return hit;
    }

    return if (self.isInteractive(e)) e else null;
}

fn hitTestRoots(self: *Ui, p: math.Vec2) ?Ecs.Entity {
    const w = self.world;
    var i = self.roots.items.len;
    while (i > 0) {
        i -= 1;

        const r = self.roots.items[i];
        if (!w.isEntityAlive(r) or w.getParentUnchecked(r) != null) {
            _ = self.roots.orderedRemove(i);
            continue;
        }
        if (self.hitTest(r, p)) |hit| return hit;
    }

    return null;
}

fn fireOwn(self: *Ui, comptime field: []const u8, e: Ecs.Entity, pos: math.Vec2) void {
    const s = self.world.getComponentUnchecked(e, self.component_ids.signals, ElementSignals) orelse return;
    if (@field(s, field)) |sig| sig.fire(.{pos});
}

fn setHover(self: *Ui, new: ?Ecs.Entity, pos: math.Vec2) void {
    const w = self.world;
    var old = self.hovered;
    if (old) |o| if (!w.isEntityAlive(o)) {
        old = null;
    };

    const same = if (old != null and new != null)
        old.?.eql(new.?)
    else
        old == null and new == null;
    if (same) return;
    self.hovered = new;

    var cur = old;
    while (cur) |e| : (cur = w.getParentUnchecked(e)) {
        if (new) |n| if (selfOrAncestor(w, e, n)) break;
        self.fireOwn("pointer_left", e, pos);
    }

    var chain: [32]Ecs.Entity = undefined;
    var len: usize = 0;
    cur = new;

    while (cur) |e| : (cur = w.getParentUnchecked(e)) {
        if (old) |o| if (selfOrAncestor(w, e, o)) break;
        if (len == chain.len) break;
        chain[len] = e;
        len += 1;
    }

    while (len > 0) {
        len -= 1;
        self.fireOwn("pointer_entered", chain[len], pos);
    }
}

fn updateHover(self: *Ui, pos: math.Vec2) void {
    self.pointer_pos = pos;
    const hit = self.hitTestRoots(pos);
    self.setHover(hit, pos);

    const target = self.pressed orelse hit orelse return;
    if (self.world.isEntityAlive(target)) self.bubble("pointer_moved", target, pos);
}

pub const api = bind.module("ui", .{
    .kind = .{ .singleton = Ui },
    .members = &.{
        bind.record(types.Padding, .{}),
        bind.record(types.CornerRadii, .{}),
        bind.record(types.SizeMode, .{}),
        bind.record(types.Text, .{}),
        bind.record(types.Crop, .{}),
        bind.record(types.Image, .{}),
        bind.record(types.Borders, .{}),
        bind.record(types.GridLayout, .{}),
        bind.variant(types.SizeAxis, .{ .number = .fixed }),
        bind.variant(types.GridAxis, .{ .number = .fixed }),
        bind.func("createElement", Ui.createElement),
        Element.sub_api,
        Painter.PainterHandle.sub_api,
    },
});

pub const Element = struct {
    entity: Ecs.Entity,

    const ToEntity = bind.Via(Element, Ecs.Entity, struct {
        fn f(e: Element) Ecs.Entity {
            return e.entity;
        }
    }.f);

    pub const sub_api = bind.handle(Element, .{
        .alive = bind.func("isAlive", struct {
            fn c(self: Element, ui: *Ui) bool {
                return ui.world.isEntityAlive(self.entity);
            }
        }.c),
        .inherit = bind.inherit(Element.ToEntity, Ecs.lua_entity.sub_api),
        .signals = &.{
            // `ui` argument is provided by marshaller
            bind.signal("pointerDown", struct {
                fn c(self: Element, ui: *Ui) !*PointerSignal {
                    return ui.getSignal(self.entity, "pointer_down");
                }
            }.c),
            bind.signal("pointerUp", struct {
                fn c(self: Element, ui: *Ui) !*PointerSignal {
                    return ui.getSignal(self.entity, "pointer_up");
                }
            }.c),
            bind.signal("activated", struct {
                fn c(self: Element, ui: *Ui) !*PointerSignal {
                    return ui.getSignal(self.entity, "activated");
                }
            }.c),
            bind.signal("pointerEntered", struct {
                fn c(self: Element, ui: *Ui) !*PointerSignal {
                    return ui.getSignal(self.entity, "pointer_entered");
                }
            }.c),
            bind.signal("pointerMoved", struct {
                fn c(self: Element, ui: *Ui) !*PointerSignal {
                    return ui.getSignal(self.entity, "pointer_moved");
                }
            }.c),
            bind.signal("pointerLeft", struct {
                fn c(self: Element, ui: *Ui) !*PointerSignal {
                    return ui.getSignal(self.entity, "pointer_left");
                }
            }.c),
        },
    });
};
