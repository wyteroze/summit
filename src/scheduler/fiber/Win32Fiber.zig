// Copyright 2026 wyteroze. Licensed under the Apache-2.0 license.

const std = @import("std");
const Scheduler = @import("../Scheduler.zig");
const Job = Scheduler.Job;

const HANDLE = *anyopaque;
const BOOL = i32;
const ERROR_ALREADY_FIBER: u32 = 1280;

const FiberProc = *const fn (?*anyopaque) callconv(.winapi) void;

extern "kernel32" fn CreateFiberEx(
    commit_size: usize,
    reserve_size: usize,
    flags: u32,
    start_address: FiberProc,
    parameter: ?*anyopaque,
) callconv(.winapi) ?HANDLE;
extern "kernel32" fn ConvertThreadToFiber(parameter: ?*anyopaque) callconv(.winapi) ?HANDLE;
extern "kernel32" fn ConvertFiberToThread() callconv(.winapi) BOOL;
extern "kernel32" fn DeleteFiber(fiber: HANDLE) callconv(.winapi) void;
extern "kernel32" fn SwitchToFiber(fiber: HANDLE) callconv(.winapi) void;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;

pub const State = enum { idle, running, parked, finished };
pub const EntryArg = *anyopaque;
pub const EntryFn = *const fn (EntryArg) void;

const Fiber = @This();
stack: []align(std.heap.page_size_min) u8 = &.{},
stack_size: usize = 0,
handle: ?HANDLE = null,
bound_to: ?*Fiber = null,
is_home: bool = false,
state: State = .idle,
entry_fn: EntryFn = undefined,
entry_arg: EntryArg = undefined,
job: ?Job = null,
next_waiter: ?*Fiber = null,

pub fn init(stack_size: usize) !Fiber {
    return .{ .stack_size = stack_size };
}

pub fn deinit(self: *Fiber) void {
    const handle = self.handle orelse return;
    self.handle = null;
    self.bound_to = null;

    if (self.is_home) {
        _ = ConvertFiberToThread();
    } else {
        DeleteFiber(handle);
    }
}

pub fn initHome(self: *Fiber) void {
    self.is_home = true;

    if (ConvertThreadToFiber(null)) |h| {
        self.handle = h;
        return;
    }

    if (GetLastError() == ERROR_ALREADY_FIBER) {
        self.handle = std.os.windows.teb().NtTib.DUMMYUNIONNAME.FiberData;
        self.is_home = false;
        return;
    }

    @panic("ConvertThreadToFiber failed");
}

pub fn reset(self: *Fiber, entry_fn: EntryFn, entry_arg: EntryArg) void {
    self.entry_fn = entry_fn;
    self.entry_arg = entry_arg;
    self.state = .idle;
    self.next_waiter = null;

    if (self.handle != null and self.bound_to == self) return;

    if (self.handle) |old| DeleteFiber(old);

    self.handle = CreateFiberEx(0, self.stack_size, 0, &fiberProc, self) orelse
        @panic("CreateFiberEx failed");
    self.bound_to = self;
}

fn fiberProc(param: ?*anyopaque) callconv(.winapi) void {
    const self: *Fiber = @ptrCast(@alignCast(param.?));

    while (true) {
        Scheduler.afterSwitch();

        self.state = .running;
        self.entry_fn(self.entry_arg);
        self.state = .finished;

        const home = Scheduler.currentHomeFiber();
        SwitchToFiber(home.handle.?);
    }
}

pub fn switchTo(self: *Fiber, target: *Fiber) void {
    _ = self;
    SwitchToFiber(target.handle.?);
    Scheduler.afterSwitch();
}
