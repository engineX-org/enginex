//! Fixed worker pool. A parallel job is an index range [0, count): the submitter publishes it in
//! one of a few slots, workers and the submitter claim indices with an atomic fetchAdd, and the
//! submitter returns once every index has finished. Nothing allocates per submission. Idle workers
//! spin briefly, then sleep on a condition variable until the next submit.
//!
//! Jobs may be submitted from inside a job (a system calling `parEach`): the submitter always
//! works on its own job and helps with other open jobs while it waits, so nesting cannot deadlock.
const std = @import("std");
const prof = @import("prof.zig");

const sync = @import("../platform/sync.zig");

const Atomic = std.atomic.Value;

pub const RunFn = *const fn (ctx: *anyopaque, index: u32, thread: u32) void;

const max_slots = 16;
const slot_free: u32 = 0;
const slot_preparing: u32 = 1;
const slot_open: u32 = 2;
const slot_closing: u32 = 3;
/// Idle iterations before a worker goes to sleep.
const spin_before_sleep = 40_000;

const Slot = struct {
    state: Atomic(u32) align(64) = .init(slot_free),
    users: Atomic(u32) = .init(0),
    count: u32 = 0,
    ctx: *anyopaque = undefined,
    f: RunFn = undefined,
    next: Atomic(u32) align(64) = .init(0),
    done: Atomic(u32) align(64) = .init(0),
};

pub const Pool = struct {
    alloc: std.mem.Allocator,
    threads: []std.Thread,
    n_workers: u32,
    slots: [max_slots]Slot align(64) = @splat(.{}),
    open_count: Atomic(u32) align(64) = .init(0),
    sleepers: Atomic(u32) = .init(0),
    stop: Atomic(bool) = .init(false),
    mutex: sync.Mutex = .{},
    cond: sync.Condition = .{},

    /// Spawns `n_workers` threads. Worker i has thread index i + 1; the calling thread is 0.
    pub fn create(alloc: std.mem.Allocator, n_workers: u32) !*Pool {
        const p = try alloc.create(Pool);
        errdefer alloc.destroy(p);
        p.* = .{ .alloc = alloc, .threads = &.{}, .n_workers = 0 };
        if (n_workers == 0) return p;
        p.threads = try alloc.alloc(std.Thread, n_workers);
        errdefer alloc.free(p.threads);
        var started: u32 = 0;
        errdefer p.shutdown(started);
        while (started < n_workers) : (started += 1) {
            p.threads[started] = try std.Thread.spawn(.{}, workerMain, .{ p, started + 1 });
        }
        p.n_workers = n_workers;
        return p;
    }

    pub fn destroy(p: *Pool) void {
        const alloc = p.alloc;
        p.shutdown(p.n_workers);
        if (p.threads.len > 0) alloc.free(p.threads);
        alloc.destroy(p);
    }

    fn shutdown(p: *Pool, n: u32) void {
        p.stop.store(true, .seq_cst);
        p.wake();
        for (p.threads[0..n]) |t| t.join();
    }

    fn wake(p: *Pool) void {
        p.mutex.lock();
        p.cond.broadcast();
        p.mutex.unlock();
    }

    fn workerMain(p: *Pool, index: u32) void {
        prof.thread_index = index;
        sync.setThreadHighPriority();
        var idle: u32 = 0;
        while (!p.stop.load(.acquire)) {
            if (p.helpOne(index)) {
                idle = 0;
                continue;
            }
            idle += 1;
            if (idle < spin_before_sleep) {
                std.atomic.spinLoopHint();
                continue;
            }
            p.mutex.lock();
            _ = p.sleepers.fetchAdd(1, .seq_cst);
            if (p.open_count.load(.seq_cst) == 0 and !p.stop.load(.seq_cst)) {
                p.cond.wait(&p.mutex);
            }
            _ = p.sleepers.fetchSub(1, .seq_cst);
            p.mutex.unlock();
            idle = 0;
        }
    }

    /// Runs indices of any open job. Returns true when it ran at least one.
    fn helpOne(p: *Pool, thread: u32) bool {
        if (p.open_count.load(.acquire) == 0) return false;
        var did = false;
        for (&p.slots) |*s| {
            if (s.state.load(.acquire) != slot_open) continue;
            _ = s.users.fetchAdd(1, .seq_cst);
            if (s.state.load(.seq_cst) == slot_open) {
                while (true) {
                    const i = s.next.fetchAdd(1, .monotonic);
                    if (i >= s.count) break;
                    s.f(s.ctx, i, thread);
                    _ = s.done.fetchAdd(1, .release);
                    did = true;
                }
            }
            _ = s.users.fetchSub(1, .release);
        }
        return did;
    }

    fn acquireSlot(p: *Pool) ?*Slot {
        for (&p.slots) |*s| {
            if (s.state.cmpxchgStrong(slot_free, slot_preparing, .acq_rel, .monotonic) == null) return s;
        }
        return null;
    }

    /// Calls `f(ctx, i, thread)` for every i in [0, count), spread over the workers and the calling
    /// thread, and returns when all calls finished.
    pub fn run(p: *Pool, count: u32, ctx: *anyopaque, f: RunFn) void {
        const thread = prof.thread_index;
        if (count == 0) return;
        const s = if (p.n_workers == 0 or count == 1) null else p.acquireSlot();
        if (s == null) {
            var i: u32 = 0;
            while (i < count) : (i += 1) f(ctx, i, thread);
            return;
        }
        const slot = s.?;
        slot.count = count;
        slot.ctx = ctx;
        slot.f = f;
        slot.next.store(0, .monotonic);
        slot.done.store(0, .monotonic);
        slot.state.store(slot_open, .seq_cst);
        _ = p.open_count.fetchAdd(1, .seq_cst);
        if (p.sleepers.load(.seq_cst) > 0) p.wake();

        while (true) {
            const i = slot.next.fetchAdd(1, .monotonic);
            if (i >= count) break;
            f(ctx, i, thread);
            _ = slot.done.fetchAdd(1, .release);
        }
        while (slot.done.load(.acquire) < count) {
            if (!p.helpOne(thread)) std.atomic.spinLoopHint();
        }
        slot.state.store(slot_closing, .seq_cst);
        _ = p.open_count.fetchSub(1, .seq_cst);
        while (slot.users.load(.seq_cst) != 0) std.atomic.spinLoopHint();
        slot.state.store(slot_free, .release);
    }
};
