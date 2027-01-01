//! Deferred structural changes. Every thread records into its own buffer (no locks). A record is
//! tagged with the system that was running and the job (chunk) that produced it. At a sync point
//! all records are applied ordered by (system, job, order of recording), which does not depend on
//! which thread ran what, so a run is reproducible for any worker count.
//!
//! A spawn gives a `Pending`, not an entity: the entity is made at the sync, in the same order for any
//! worker count, so its handle cannot exist before. The later records of the same `Commands` name it through
//! the `Pending`, and the sync turns each into the entity it made.
//!
//! The buffers use the C allocator: workers grow them, and the engine's counting allocator is not
//! thread-safe. Capacity is kept across frames, so steady state does not allocate.
const cfg = @import("config.zig");
const fileio = @import("../fileio.zig");
const jobs = @import("jobs.zig");
const report = @import("../report.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const transform = @import("../transform.zig");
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

const SpawnCount = struct { sys: u32, job: u32, n: u32 };

pub const CmdBuf = struct {
    bytes: []align(16) u8 = &.{},
    len: u32 = 0,
    segs: std.ArrayList(Segment) = .empty,
    /// Key of the open segment; new records with another key open a new one.
    open: bool = false,
    cur_sys: u32 = 0,
    cur_job: u32 = 0,
    last: u32 = 0,
    spawns: std.ArrayList(SpawnCount) = .empty,

    pub fn deinit(b: *CmdBuf) void {
        if (b.bytes.len > 0) gpa.free(b.bytes);
        b.segs.deinit(gpa);
        b.spawns.deinit(gpa);
        b.* = .{};
    }

    fn nextSpawn(b: *CmdBuf, sys: u32, job: u32) u32 {
        for (b.spawns.items) |*c| {
            if (c.sys != sys or c.job != job) continue;
            c.n += 1;
            return c.n - 1;
        }
        b.spawns.append(gpa, .{ .sys = sys, .job = job, .n = 1 }) catch @panic("ecs: out of memory (command buffer)");
        return 0;
    }

    fn appendToLast(b: *CmdBuf, tail: []const u8) void {
        const extra = std.mem.alignForward(usize, tail.len, 16);
        b.reserve(extra);
        @memcpy(b.bytes[b.len..][0..tail.len], tail);
        const h: *Header = @ptrCast(@alignCast(b.bytes.ptr + b.last));
        h.len += @intCast(extra);
        b.len += @intCast(extra);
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
        b.last = b.len;
        const h: *Header = @ptrCast(@alignCast(b.bytes.ptr + b.len));
        h.* = .{ .apply = apply, .len = @intCast(payload) };
        if (@sizeOf(P) > 0) {
            const dst: *P = @ptrCast(@alignCast(b.bytes.ptr + b.len + header_size));
            dst.* = value;
        }
        b.len += @intCast(header_size + payload);
    }
};

/// An entity that a `Commands` will make at the next sync. Its methods record with the `Commands` that made it,
/// right after its spawn: adding and removing components, and spawning or adopting children whose `ChildOf`
/// names it. It is no `Entity` and does not turn into one. A method called on another thread than the one that
/// made it, or after the sync, panics.
pub const Pending = struct {
    world: *World,
    thread: u32,
    sys: u32,
    job: u32,
    epoch: u32,
    index: u32,

    fn owner(p: Pending) Commands {
        if (p.world.cmd_epoch != p.epoch) @panic("ecs: a Pending was used after the sync that made its entity");
        if (jobs.thread_index != p.thread) @panic("ecs: a Pending was used on another thread than the one that recorded it");
        return .{ .world = p.world, .buf = &p.world.cmd_bufs[p.thread], .sys = p.sys, .job = p.job };
    }

    /// Adds `comp` to the entity, or overwrites it, as `Commands.add` does.
    pub fn add(p: Pending, comp: anytype) void {
        const c = p.owner();
        const C = @TypeOf(comp);
        const P = struct { index: u32, c: C };
        const Thunk = struct {
            fn run(w: *World, ptr: *anyopaque) void {
                const pl: *P = @ptrCast(@alignCast(ptr));
                const e = w.cmd_made.items[pl.index];
                if (w.isAlive(e)) w.addUnchecked(e, pl.c);
            }
        };
        c.buf.record(c.sys, c.job, P, Thunk.run, .{ .index = p.index, .c = comp });
    }

    pub fn remove(p: Pending, T: type) void {
        const c = p.owner();
        const Thunk = struct {
            fn run(w: *World, ptr: *anyopaque) void {
                const index: *u32 = @ptrCast(@alignCast(ptr));
                w.removeUnchecked(w.cmd_made.items[index.*], T);
            }
        };
        c.buf.record(c.sys, c.job, u32, Thunk.run, p.index);
    }

    /// Adds to `child`, an entity that is alive, a `ChildOf` that names this one. As with any `ChildOf`, the
    /// transform of `child` is then relative to this entity.
    pub fn adopt(p: Pending, child: Entity) void {
        const c = p.owner();
        const P = struct { parent: u32, child: Entity };
        const Thunk = struct {
            fn run(w: *World, ptr: *anyopaque) void {
                const pl: *P = @ptrCast(@alignCast(ptr));
                if (w.isAlive(pl.child)) w.addUnchecked(pl.child, transform.ChildOf{ .parent = w.cmd_made.items[pl.parent] });
            }
        };
        c.buf.record(c.sys, c.job, P, Thunk.run, .{ .parent = p.index, .child = child });
    }

    /// Spawns an entity with the components of `comps` and a `ChildOf` that names this one.
    pub fn spawnChild(p: Pending, comps: anytype) Pending {
        var c = p.owner();
        const B = @TypeOf(comps);
        const P = struct { parent: u32, b: B };
        const Thunk = struct {
            fn run(w: *World, ptr: *anyopaque) void {
                const pl: *P = @ptrCast(@alignCast(ptr));
                const e = w.spawnUnchecked(pl.b);
                w.addUnchecked(e, transform.ChildOf{ .parent = w.cmd_made.items[pl.parent] });
                w.cmd_made.append(w.alloc, e) catch @panic("ecs: out of memory (sync)");
            }
        };
        c.buf.record(c.sys, c.job, P, Thunk.run, .{ .parent = p.index, .b = comps });
        return c.made();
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

    fn made(self: *Commands) Pending {
        return .{ .world = self.world, .thread = jobs.thread_index, .sys = self.sys, .job = self.job, .epoch = self.world.cmd_epoch, .index = self.buf.nextSpawn(self.sys, self.job) };
    }

    /// Queues a spawn of an entity with the given components (a tuple), as `World.spawn` makes it.
    pub fn spawn(self: *Commands, comps: anytype) Pending {
        const B = @TypeOf(comps);
        const Thunk = struct {
            fn run(w: *World, p: *anyopaque) void {
                const b: *B = @ptrCast(@alignCast(p));
                const e = w.spawnUnchecked(b.*);
                w.cmd_made.append(w.alloc, e) catch @panic("ecs: out of memory (sync)");
            }
        };
        self.buf.record(self.sys, self.job, B, Thunk.run, comps);
        return self.made();
    }

    /// Queues `scene.instantiate` of the prefab file at `path` with the `scene.Prefabs` resource of the world,
    /// which the game runner borrows into every world it makes. The `Pending` is the root of the prefab; override
    /// its components with `add`. A prefab that does not load is a line in the world's `report.Reports`, and
    /// makes no entity.
    pub fn instantiate(self: *Commands, path: []const u8) Pending {
        if (self.world.resource(scene.Prefabs) == null) @panic("ecs: Commands.instantiate needs the resource scene.Prefabs; a game that makes its own world borrows it with World.borrowResource");
        const P = struct { len: u32 };
        const Thunk = struct {
            fn run(w: *World, p: *anyopaque) void {
                const pl: *P = @ptrCast(@alignCast(p));
                const bytes: [*]const u8 = @ptrCast(p);
                const path_of = bytes[std.mem.alignForward(usize, @sizeOf(P), 16)..][0..pl.len];
                var diag: scene.Diag = .{};
                const e = scene.instantiate(w, w.resource(scene.Prefabs).?, path_of, .{ .diag = &diag }) catch |err| blk: {
                    report.add(w, "ecs: Commands.instantiate could not make '{s}': {s}", .{ path_of, if (diag.len > 0) diag.message() else @errorName(err) });
                    break :blk Entity.null_entity;
                };
                w.cmd_made.append(w.alloc, e) catch @panic("ecs: out of memory (sync)");
            }
        };
        self.buf.record(self.sys, self.job, P, Thunk.run, .{ .len = @intCast(path.len) });
        self.buf.appendToLast(path);
        return self.made();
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

pub const Span = struct { sys: u32, job: u32, thread: u32, start: u32, end: u32 };

pub fn spanLess(_: void, a: Span, b: Span) bool {
    if (a.sys != b.sys) return a.sys < b.sys;
    if (a.job != b.job) return a.job < b.job;
    if (a.thread != b.thread) return a.thread < b.thread;
    return a.start < b.start;
}

/// Applies every recorded command in deterministic order and empties the buffers. Commands that
/// hooks record while this runs stay queued for the next sync.
pub fn applyAll(w: *World, bufs: []CmdBuf, scratch: *std.ArrayList(Span)) void {
    scratch.clearRetainingCapacity();
    w.cmd_epoch +%= 1;
    var snap: [max_threads]struct { len: u32, segs: u32 } = undefined;
    std.debug.assert(bufs.len <= max_threads);
    for (bufs, 0..) |*b, t| {
        snap[t] = .{ .len = b.len, .segs = @intCast(b.segs.items.len) };
        b.open = false;
        b.spawns.clearRetainingCapacity();
        for (b.segs.items, 0..) |s, i| {
            const end = if (i + 1 < b.segs.items.len) b.segs.items[i + 1].start else b.len;
            scratch.append(w.alloc, .{ .sys = s.sys, .job = s.job, .thread = @intCast(t), .start = s.start, .end = end }) catch @panic("ecs: out of memory (sync)");
        }
    }
    if (scratch.items.len == 0) return;
    std.mem.sort(Span, scratch.items, {}, spanLess);
    w.cmd_made.clearRetainingCapacity();
    for (scratch.items, 0..) |p, i| {
        if (i > 0) {
            const q = scratch.items[i - 1];
            if (q.sys != p.sys or q.job != p.job or q.thread != p.thread) w.cmd_made.clearRetainingCapacity();
        }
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
