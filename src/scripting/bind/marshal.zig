// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const zlua = @import("zlua");
const names = @import("names.zig");
const types = @import("types.zig");
const signal = @import("signal.zig");
const Perf = @import("../../perf/Perf.zig");
const Ecs = @import("../../ecs/Ecs.zig");

const PerfCategory = Perf.Category("scripting.Marshal");
const max_exact = 1 << (std.math.floatMantissaBits(f64) + 1);

pub fn Marshal(comptime Reg: type) type {
    return struct {
        pub fn parse(comptime T: type, l: *zlua.Lua, idx: i32) T {
            const z = PerfCategory.beginZone(@src(), "Parse type " ++ @typeName(T) ++ " from Lua");
            defer PerfCategory.endZone(z);

            @setEvalBranchQuota(1_000_000);
            if (comptime ptrToValue(T)) |V| return parseValue(V, l, idx);
            if (comptime Reg.kindOf(T)) |k| switch (k) {
                .value => return parseValue(T, l, idx).*,
                .handle => return parseHandle(T, l, idx).*,
                .record => return parseRecord(T, l, idx),
                .variant => return parseUnion(T, shorthandOf(T), l, idx),
                .vector => return parseVector(T, l, idx),
                .object => @compileError("Objects are taken by pointer"),
                else => unreachable,
            };

            switch (@typeInfo(T)) {
                .bool => {
                    if (!l.isBoolean(idx)) l.typeError(idx, "boolean");
                    return l.toBoolean(idx);
                },
                .int => {
                    if (!l.isNumber(idx)) l.typeError(idx, "integer");
                    const d = l.toNumber(idx) catch l.typeError(idx, "integer");
                    if (d != @floor(d) or @abs(d) > max_exact) l.typeError(idx, "integer");
                    return std.math.cast(T, @as(i64, @intFromFloat(d))) orelse
                        l.typeError(idx, "integer out of range");
                },
                .float => {
                    if (!l.isNumber(idx)) l.typeError(idx, "number");
                    return @floatCast(l.toNumber(idx) catch unreachable);
                },
                .optional => |o| return if (l.isNoneOrNil(idx)) null else parse(o.child, l, idx),
                .@"enum" => return parseEnum(T, l, idx),
                .@"union" => return parseUnion(T, null, l, idx),
                .pointer => return parseString(T, l, idx),
                .@"struct" => return parseRecord(T, l, idx),
                else => @compileError(std.fmt.comptimePrint("Type {s} cannot be marshalled from Lua", .{@typeName(T)})),
            }
        }

        pub fn push(l: *zlua.Lua, v: anytype) void {
            const T = @TypeOf(v);
            const z = PerfCategory.beginZone(@src(), "Push type " ++ @typeName(T) ++ " to Lua");
            defer PerfCategory.endZone(z);

            @setEvalBranchQuota(1_000_000);

            if (comptime Reg.kindOf(T)) |k| {
                switch (k) {
                    .value => pushValue(l, v),
                    .handle => pushHandle(l, v),
                    .record => pushRecord(l, v),
                    .variant => pushUnion(l, v, if (Reg.recipeOf(T).push_shorthand) shorthandOf(T) else null),
                    .vector => pushVector(l, v),
                    else => unreachable,
                }
                return;
            }

            if (comptime signalOf(T)) |Sig| return pushHandle(l, signal.Handle(Sig){ .signal = v });
            switch (@typeInfo(T)) {
                .bool => l.pushBoolean(v),
                .int, .comptime_int => {
                    if (v > max_exact or v < -max_exact)
                        l.raiseErrorStr("Integer is too large to represent in lua", .{});
                    l.pushNumber(@floatFromInt(v));
                },
                .float, .comptime_float => l.pushNumber(@floatCast(v)),
                .optional => if (v) |x| push(l, x) else l.pushNil(),
                .@"enum" => switch (v) {
                    inline else => |t| _ = l.pushStringZ(comptime names.camel(@tagName(t))),
                },
                .@"union" => return pushUnion(l, v, null),
                .@"struct" => |s| {
                    l.createTable(0, s.field_names.len);
                    inline for (s.field_names) |nm| {
                        push(l, @field(v, nm));
                        l.setField(-2, comptime names.camel(nm));
                    }
                },

                .pointer => |p| {
                    if (p.size == .slice) {
                        // It's a string
                        if (T == []const u8) {
                            _ = l.pushString(v);
                            return;
                        }

                        // Not a string, push a table.
                        l.createTable(@intCast(v.len), 0);
                        for (v, 1..) |val, i| {
                            push(l, val);
                            l.setIndexRaw(-2, @intCast(i));
                        }
                    } else {
                        @compileError(std.fmt.comptimePrint("Cannot marshal non-slice pointers to Lua, but got type {s}", .{@typeName(T)}));
                    }
                },
                .array => |a| {
                    l.createTable(@intCast(a.len), 0);
                    for (v, 1..) |val, i| {
                        push(l, val);
                        l.setIndexRaw(-2, @intCast(i));
                    }
                },

                else => @compileError(std.fmt.comptimePrint("Type {s} cannot be marshalled to Lua", .{@typeName(T)})),
            }
        }

        fn pushValue(l: *zlua.Lua, v: anytype) void {
            const T = @TypeOf(v);
            const p = l.newUserdataTagged(T, @intCast(Reg.tagOf(T)));
            p.* = v;

            l.getUserdataMetatable(@intCast(Reg.tagOf(T)));
            _ = l.setMetatable(-2);
        }

        fn parseValue(comptime T: type, l: *zlua.Lua, idx: i32) *T {
            return l.toUserdataTagged(T, idx, @intCast(Reg.tagOf(T))) catch l.typeError(idx, names.shortTypeName(T));
        }

        fn ptrToValue(comptime T: type) ?type {
            const info = @typeInfo(T);
            if (info != .pointer or info.pointer.size != .one) return null;

            const C = info.pointer.child;
            return if (Reg.kindOf(C) == .value) C else null;
        }

        fn signalOf(comptime T: type) ?type {
            const info = @typeInfo(T);
            if (info != .pointer or info.pointer.size != .one) return null;

            const C = info.pointer.child;
            return if (@typeInfo(C) == .@"struct" and @hasDecl(C, "Args") and @hasDecl(C, "rawConnect")) C else null;
        }

        fn parseEnum(comptime T: type, l: *zlua.Lua, idx: i32) T {
            const map: std.StaticStringMap(T) = comptime blk: {
                const info = @typeInfo(T).@"enum";
                var kv: [info.field_names.len]struct { []const u8, T } = undefined;
                for (info.field_names, 0..) |nm, i| kv[i] = .{ names.camel(nm), @fromBackingInt(@intCast(info.field_values[i])) };

                break :blk .initComptime(kv);
            };
            if (l.typeOf(idx) != .string) l.raiseErrorStr("arg %d: expected %s (string), got %s", .{ idx, @typeName(T).ptr, @tagName(l.typeOf(idx)).ptr });

            const s = l.toString(idx) catch unreachable;
            return map.get(s) orelse l.raiseErrorStr("arg %d: '%s' is not a valid %s", .{ idx, s.ptr, @typeName(T).ptr });
        }

        fn shorthandOf(comptime T: type) ?[]const u8 {
            return if (Reg.recipeOf(T).number) |v| @tagName(v) else null;
        }

        fn parseUnion(comptime T: type, comptime number: ?[]const u8, l: *zlua.Lua, idx: i32) T {
            const info = @typeInfo(T).@"union";

            switch (l.typeOf(idx)) {
                .number => {
                    if (number) |nm| return @unionInit(T, nm, parse(@FieldType(T, nm), l, idx));
                    l.raiseErrorStr("arg %d: %s does not accept a bare number", .{ idx, @typeName(T).ptr });
                },
                .string => {
                    const s = l.toString(idx) catch unreachable;
                    inline for (info.field_names, 0..) |nm, i| {
                        if (info.field_types[i] == void and std.mem.eql(u8, s, comptime names.camel(nm)))
                            return @unionInit(T, nm, {});
                    }

                    l.raiseErrorStr("arg %d: '%s' is not a valid %s variant", .{ idx, s.ptr, @typeName(T).ptr });
                },
                .table => {
                    const abs = l.absIndex(idx);
                    var result: ?T = null;

                    inline for (info.field_names, 0..) |nm, i| {
                        if (info.field_types[i] != void) {
                            const name = comptime names.camel(nm);
                            if (l.getField(abs, name) != .nil) {
                                if (result != null)
                                    l.raiseErrorStr("arg %d: %s table must have exactly one variant key", .{ idx, @typeName(T).ptr });
                                result = @unionInit(T, nm, parse(info.field_types[i], l, -1));
                            }
                            l.pop(1);
                        }
                    }

                    return result orelse
                        l.raiseErrorStr("arg %d: table is not a valid %s (no known variant key)", .{ idx, @typeName(T).ptr });
                },
                else => l.raiseErrorStr("arg %d: expected %s (string or table), got %s", .{ idx, @typeName(T).ptr, @tagName(l.typeOf(idx)).ptr }),
            }
        }

        fn parseString(comptime T: type, l: *zlua.Lua, idx: i32) T {
            comptime {
                const p = @typeInfo(T).pointer;
                if (p.size != .slice or p.child != u8) @compileError("unsupported pointer type " ++ @typeName(T));
            }

            if (!l.isString(idx)) l.typeError(idx, @tagName(l.typeOf(idx)));
            return l.toString(idx) catch unreachable;
        }

        fn parseRecord(comptime T: type, l: *zlua.Lua, idx: i32) T {
            if (idx > 0 and idx > l.getTop()) return .{};

            var t = l.absIndex(idx);
            const top = l.getTop();
            defer l.setTop(top);

            if (l.typeOf(t) == .userdata) {
                const ref_tag = Reg.tagOf(Ecs.lua_components.ComponentRef);
                if (l.toUserdataTagged(Ecs.lua_components.ComponentRef, t, @intCast(ref_tag))) |r| {
                    _ = r.finalize(l) catch |e| l.raiseErrorStr("%s", .{@errorName(e).ptr});
                    t = l.getTop();
                } else |_| {}
            }
            if (l.typeOf(t) != .table) l.raiseErrorStr("expected a table for %s", .{@typeName(T).ptr});

            const info = @typeInfo(T).@"struct";

            var out: T = .{};
            inline for (info.field_names, 0..) |nm, i| {
                const key = comptime names.camel(nm);
                const ty = l.getField(t, key);
                defer l.pop(1);

                if (ty != .nil) @field(out, nm) = parse(info.field_types[i], l, -1);
            }

            l.pushNil();
            while (l.next(t)) {
                if (l.typeOf(-2) != .string) l.raiseErrorStr("%s: field names must be strings", .{@typeName(T).ptr});

                const key = l.toString(-2) catch unreachable;
                var known = false;
                inline for (info.field_names) |nm| {
                    if (std.mem.eql(u8, key, comptime names.camel(nm))) known = true;
                }

                if (!known)
                    l.raiseErrorStr("%s: unknown field '%s'", .{ @typeName(T).ptr, key.ptr });

                l.pop(1);
            }

            return out;
        }

        fn pushRecord(l: *zlua.Lua, v: anytype) void {
            const T = @TypeOf(v);
            l.newTable();

            const info = @typeInfo(T).@"struct";
            inline for (info.field_names) |nm| {
                push(l, @field(v, nm));
                l.setField(-2, comptime names.camel(nm));
            }
        }

        fn pushUnion(l: *zlua.Lua, v: anytype, comptime number: ?[]const u8) void {
            switch (v) {
                inline else => |payload, tag| {
                    const name = comptime names.camel(@tagName(tag));
                    if (number != null and comptime std.mem.eql(u8, @tagName(tag), number.?)) {
                        push(l, payload);
                    } else if (@TypeOf(payload) == void) {
                        _ = l.pushStringZ(name);
                    } else {
                        l.createTable(0, 1);
                        push(l, payload);
                        l.setField(-2, name);
                    }
                },
            }
        }

        fn parseHandle(comptime T: type, l: *zlua.Lua, idx: i32) *T {
            return l.toUserdataTagged(T, idx, @intCast(Reg.tagOf(T))) catch l.typeError(idx, names.shortTypeName(T));
        }

        fn pushHandle(l: *zlua.Lua, v: anytype) void {
            const T = @TypeOf(v);
            const tag = Reg.tagOf(T);
            const p = l.newUserdataTagged(T, @intCast(tag));
            p.* = v;

            l.getUserdataMetatable(@intCast(tag));
            _ = l.setMetatable(-2);
        }

        fn parseVector(comptime T: type, l: *zlua.Lua, idx: i32) T {
            const vec = l.toVector(idx) catch l.typeError(idx, names.shortTypeName(T));
            return .fromArr(vec);
        }

        fn pushVector(l: *zlua.Lua, v: anytype) void {
            const T = @TypeOf(v);
            if (@hasField(T, "w")) {
                l.pushVector(v.x, v.y, v.z, v.w);
            } else {
                l.pushVector(v.x, v.y, v.z);
            }
        }
    };
}
