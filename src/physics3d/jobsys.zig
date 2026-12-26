//! Jolt's job system on the ECS worker pool.
//!
//! Jolt hands its work over as jobs: `queueJob(fn, arg)`. A job system has to run each one on some
//! thread, and the thread that waits for a barrier also runs the jobs of that barrier itself (Jolt
//! executes a job at most once, so a job that two threads race for is safe). This file implements the
//! job system joltc calls "callback": jobs go into a bounded lock-free queue and, while a step runs,
//! one pool task per helper thread (`begin` .. `end`) takes jobs from it.
//!
//! The helpers are tasks of the ECS `jobs.Pool` (the same one Box2D and the systems use), so Jolt and
//! the ECS share one set of threads instead of Jolt starting its own. With no helpers every job runs
//! on the calling thread, inside `queueJob`.
const jc = @import("joltc");
const jobs = @import("../ecs/jobs.zig");
const std = @import("std");

const Atomic = std.atomic.Value;

/// Most helper threads: the pool keeps `max_tasks` tasks open at most, and a few stay free for Box2D.
pub const max_workers: u32 = jobs.Pool.max_tasks - 4;

const JobFn = *const fn (?*anyopaque) callconv(.c) void;

const queue_size = 4096;
const Item = struct { f: JobFn, arg: ?*anyopaque };

/// Bounded multi-producer multi-consumer queue (Vyukov's), one cell per job.
const Queue = struct {
    const Cell = struct {
        seq: Atomic(usize) align(64),
        f: JobFn = undefined,
        arg: ?*anyopaque = null,
    };
    gpa: std.mem.Allocator,
    cells: [queue_size]Cell,
    head: Atomic(usize) align(64) = .init(0),
    tail: Atomic(usize) align(64) = .init(0),

    fn create(o: struct { gpa: std.mem.Allocator }) !*Queue {
        const q = try o.gpa.create(Queue);
        q.* = .{ .gpa = o.gpa, .cells = undefined };
        for (&q.cells, 0..) |*c, i| c.* = .{ .seq = .init(i) };
        return q;
    }

    fn destroy(q: *Queue) void {
        q.gpa.destroy(q);
    }

    fn push(q: *Queue, f: JobFn, arg: ?*anyopaque) bool {
        var pos = q.tail.load(.monotonic);
        while (true) {
            const cell = &q.cells[pos % queue_size];
            const seq = cell.seq.load(.acquire);
            const diff = @as(isize, @bitCast(seq)) - @as(isize, @bitCast(pos));
            if (diff == 0) {
                if (q.tail.cmpxchgWeak(pos, pos + 1, .monotonic, .monotonic)) |p| {
                    pos = p;
                    continue;
                }
                cell.f = f;
                cell.arg = arg;
                cell.seq.store(pos + 1, .release);
                return true;
            } else if (diff < 0) {
                return false;
            } else {
                pos = q.tail.load(.monotonic);
            }
        }
    }

    fn pop(q: *Queue) ?Item {
        var pos = q.head.load(.monotonic);
        while (true) {
            const cell = &q.cells[pos % queue_size];
            const seq = cell.seq.load(.acquire);
            const diff = @as(isize, @bitCast(seq)) - @as(isize, @bitCast(pos + 1));
            if (diff == 0) {
                if (q.head.cmpxchgWeak(pos, pos + 1, .monotonic, .monotonic)) |p| {
                    pos = p;
                    continue;
                }
                const r: Item = .{ .f = cell.f, .arg = cell.arg };
                cell.seq.store(pos + queue_size, .release);
                return r;
            } else if (diff < 0) {
                return null;
            } else {
                pos = q.head.load(.monotonic);
            }
        }
    }
};

pub const Jobs = struct {
    gpa: std.mem.Allocator,
    pool: *jobs.Pool,
    jolt: *jc.JPH_JobSystem,
    queue: *Queue,
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
    stop: Atomic(bool) = .init(true),
    /// Helper threads wanted per step.
    helpers: u32,
    tasks: [max_workers]jobs.Pool.Task = undefined,
    started: u32 = 0,

    pub fn create(o: struct { gpa: std.mem.Allocator, pool: *jobs.Pool, helpers: u32 }) *Jobs {
        const self = o.gpa.create(Jobs) catch @panic("physics3d: out of memory");
        self.* = .{ .gpa = o.gpa, .pool = o.pool, .jolt = undefined, .queue = Queue.create(.{ .gpa = o.gpa }) catch @panic("physics3d: out of memory"), .helpers = @min(o.helpers, max_workers) };
        const config: jc.JPH_JobSystemConfig = .{
            .context = self,
            .queueJob = @ptrCast(&queueJob),
            .queueJobs = @ptrCast(&queueJobs),
            .maxConcurrency = self.helpers + 1,
            .maxBarriers = 0,
        };
        self.jolt = jc.JPH_JobSystemCallback_Create(&config).?;
        return self;
    }

    pub fn destroy(self: *Jobs) void {
        jc.JPH_JobSystem_Destroy(self.jolt);
        self.queue.destroy();
        self.gpa.destroy(self);
    }

    /// Starts the helper threads. Call before `JPH_PhysicsSystem_Update`.
    pub fn begin(self: *Jobs) void {
        if (self.helpers == 0) return;
        // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
        self.stop.store(false, .release);
        self.pool.hold();
        self.started = 0;
        var i: u32 = 0;
        while (i < self.helpers) : (i += 1) {
            const t = self.pool.spawn(self, serviceRun) orelse break;
            self.tasks[self.started] = t;
            self.started += 1;
        }
    }

    /// Stops the helpers and runs what is left in the queue (jobs that already ran; Jolt only has
    /// to drop its reference).
    pub fn end(self: *Jobs) void {
        if (self.helpers == 0) return;
        // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
        self.stop.store(true, .release);
        for (self.tasks[0..self.started]) |t| self.pool.join(t);
        self.started = 0;
        self.pool.release();
        while (self.queue.pop()) |it| it.f(it.arg);
    }

    fn serviceRun(ctx: *anyopaque, _: u32, _: u32) void {
        const self: *Jobs = @ptrCast(@alignCast(ctx));
        while (!self.stop.load(.acquire)) {
            if (self.queue.pop()) |it| {
                it.f(it.arg);
            } else {
                std.atomic.spinLoopHint();
            }
        }
    }

    fn enqueue(self: *Jobs, f: JobFn, arg: ?*anyopaque) void {
        if (self.stop.load(.acquire) or !self.queue.push(f, arg)) f(arg);
    }
};

fn queueJob(ctx: ?*anyopaque, f: ?JobFn, arg: ?*anyopaque) callconv(.c) void {
    const self: *Jobs = @ptrCast(@alignCast(ctx.?));
    self.enqueue(f.?, arg);
}

fn queueJobs(ctx: ?*anyopaque, f: ?JobFn, args: [*c]?*anyopaque, count: u32) callconv(.c) void {
    const self: *Jobs = @ptrCast(@alignCast(ctx.?));
    var i: u32 = 0;
    while (i < count) : (i += 1) self.enqueue(f.?, args[i]);
}
