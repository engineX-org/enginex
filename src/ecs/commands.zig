//! Deferred structural changes. Every thread records into its own buffer (no locks). A record is
//! tagged with the system that was running and the job (chunk) that produced it. At a sync point
//! all records are applied ordered by (system, job, order of recording), which does not depend on
//! which thread ran what, so a run is reproducible for any worker count.
//!
//! The buffers use the C allocator: workers grow them, and the engine's counting allocator is not
//! thread-safe. Capacity is kept across frames, so steady state does not allocate.
const cfg = @import("config.zig");
const fileio = @import("../fileio.zig");
const std = @import("std");
const World = @import("world.zig").World;

const Entity = cfg.Entity;
const gpa = fileio.uncounted;

pub const ApplyFn = *const fn (*World, *anyopaque) void;

const Header = struct {
    apply: ApplyFn,
    len: u32,
    pad: u32 = 0,
};
const header_size = @sizeOf(Header);
comptime {
    std.debug.assert(header_size == 16);
}

pub const Segment = struct { sys: u32, job: u32, start: u32 };

pub const CmdBuf = struct {
    bytes: []align(16) u8 = &.{},
    len: u32 = 0,
    segs: std.ArrayList(Segment) = .empty,
    /// Key of the open segment; new records with another key open a new one.
    open: bool = false,
    cur_sys: u32 = 0,
    cur_job: u32 = 0,

    pub fn deinit(b: *CmdBuf) void {
        if (b.bytes.len > 0) gpa.free(b.bytes);
        b.segs.deinit(gpa);
        b.* = .{};
    }

    fn reserve(b: *CmdBuf, extra: usize) void {
        const need = b.len + extra;
        if (need <= b.bytes.len) return;
        var cap = @max(b.bytes.len * 2, 4096);
        while (cap < need) cap *= 2;
        const mem = gpa.alignedAlloc(u8, .@"16", cap) catch @panic("ecs: out of memory (command buffer)");
        @memcpy(mem[0..b.len], b.bytes[0..b.len]);
        if (b.bytes.len > 0) gpa.free(b.bytes);
        b.bytes = mem;
    }

    // zlinter-disable-next-line max_positional_args - the type parameter cannot move into an options struct
    pub fn record(b: *CmdBuf, sys: u32, job: u32, P: type, apply: ApplyFn, value: P) void {
        comptime if (@alignOf(P) > 16) @compileError("command payload is over-aligned");
        if (!b.open or b.cur_sys != sys or b.cur_job != job) {
            b.segs.append(gpa, .{ .sys = sys, .job = job, .start = b.len }) catch @panic("ecs: out of memory (command buffer)");
            b.open = true;
            b.cur_sys = sys;
            b.cur_job = job;
        }
        const payload = std.mem.alignForward(usize, @sizeOf(P), 16);
        b.reserve(header_size + payload);
        const h: *Header = @ptrCast(@alignCast(b.bytes.ptr + b.len));
        h.* = .{ .apply = apply, .len = @intCast(payload) };
        if (@sizeOf(P) > 0) {
            const dst: *P = @ptrCast(@alignCast(b.bytes.ptr + b.len + header_size));
            dst.* = value;
        }
        b.len += @intCast(header_size + payload);
    }
};

/// Handle for recording structural changes from a system or a script. Obtained as a system
/// parameter (`cmd: *ecs.Commands`) or from `world.commands()`. Not thread-safe by itself: each
/// thread gets its own.
pub const Commands = struct {
    world: *World,
    buf: *CmdBuf,
    sys: u32,
    job: u32 = 0,

    /// Queues a spawn of an entity with the given components (a tuple). The new entity has no
    /// handle until the command is applied.
    pub fn spawn(self: *Commands, comps: anytype) void {
        const B = @TypeOf(comps);
        const Thunk = struct {
            fn run(w: *World, p: *anyopaque) void {
                const b: *B = @ptrCast(@alignCast(p));
                _ = w.spawnUnchecked(b.*);
            }
        };
        self.buf.record(self.sys, self.job, B, Thunk.run, comps);
    }

    pub fn destroy(self: *Commands, e: Entity) void {
        const Thunk = struct {
            fn run(w: *World, p: *anyopaque) void {
                const ent: *Entity = @ptrCast(@alignCast(p));
                w.destroyUnchecked(ent.*);
            }
        };
        self.buf.record(self.sys, self.job, Entity, Thunk.run, e);
    }

    pub fn add(self: *Commands, e: Entity, comp: anytype) void {
        const C = @TypeOf(comp);
        const P = struct { e: Entity, c: C };
        const Thunk = struct {
            fn run(w: *World, p: *anyopaque) void {
                const pl: *P = @ptrCast(@alignCast(p));
                w.addUnchecked(pl.e, pl.c);
            }
        };
        self.buf.record(self.sys, self.job, P, Thunk.run, .{ .e = e, .c = comp });
    }

    pub fn remove(self: *Commands, e: Entity, T: type) void {
        const Thunk = struct {
            fn run(w: *World, p: *anyopaque) void {
                const ent: *Entity = @ptrCast(@alignCast(p));
                w.removeUnchecked(ent.*, T);
            }
        };
        self.buf.record(self.sys, self.job, Entity, Thunk.run, e);
    }
};

pub const Pending = struct { sys: u32, job: u32, thread: u32, start: u32, end: u32 };

pub fn pendingLess(_: void, a: Pending, b: Pending) bool {
    if (a.sys != b.sys) return a.sys < b.sys;
    if (a.job != b.job) return a.job < b.job;
    if (a.thread != b.thread) return a.thread < b.thread;
    return a.start < b.start;
}

/// Applies every recorded command in deterministic order and empties the buffers. Commands that
/// hooks record while this runs stay queued for the next sync.
pub fn applyAll(w: *World, bufs: []CmdBuf, scratch: *std.ArrayList(Pending)) void {
    scratch.clearRetainingCapacity();
    var snap: [max_threads]struct { len: u32, segs: u32 } = undefined;
    std.debug.assert(bufs.len <= max_threads);
    for (bufs, 0..) |*b, t| {
        snap[t] = .{ .len = b.len, .segs = @intCast(b.segs.items.len) };
        b.open = false;
        for (b.segs.items, 0..) |s, i| {
            const end = if (i + 1 < b.segs.items.len) b.segs.items[i + 1].start else b.len;
            scratch.append(w.alloc, .{ .sys = s.sys, .job = s.job, .thread = @intCast(t), .start = s.start, .end = end }) catch @panic("ecs: out of memory (sync)");
        }
    }
    if (scratch.items.len == 0) return;
    std.mem.sort(Pending, scratch.items, {}, pendingLess);
    for (scratch.items) |p| {
        const b = &bufs[p.thread];
        var off: u32 = p.start;
        while (off < p.end) {
            const h: *const Header = @ptrCast(@alignCast(b.bytes.ptr + off));
            const apply = h.apply;
            const len = h.len;
            apply(w, @ptrCast(b.bytes.ptr + off + header_size));
            off += @intCast(header_size + len);
        }
    }
    for (bufs, 0..) |*b, t| {
        const s = snap[t];
        if (b.len == s.len) {
            b.len = 0;
            b.segs.clearRetainingCapacity();
            continue;
        }
        const rest = b.len - s.len;
        std.mem.copyForwards(u8, b.bytes[0..rest], b.bytes[s.len..b.len]);
        b.len = rest;
        const keep = b.segs.items[s.segs..];
        for (keep) |*k| k.start -= s.len;
        std.mem.copyForwards(Segment, b.segs.items[0..keep.len], keep);
        b.segs.shrinkRetainingCapacity(keep.len);
    }
}

pub const max_threads = 256;
