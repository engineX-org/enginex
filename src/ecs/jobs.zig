//! Fixed worker pool. A parallel job is an index range [0, count): the submitter publishes it in
//! one of a few slots, workers and the submitter claim indices with an atomic fetchAdd, and the
//! submitter returns once every index has finished. Nothing allocates per submission. Idle workers
//! spin briefly, then sleep on a condition variable until the next submit.
//!
//! Jobs may be submitted from inside a job (a system calling `parEach`): the submitter always
//! works on its own job and helps with other open jobs while it waits, so nesting cannot deadlock.
const cfg = @import("config.zig");
const std = @import("std");

const sync = @import("../platform/sync.zig");

const Atomic = std.atomic.Value;

pub const RunFn = *const fn (ctx: *anyopaque, index: u32, thread: u32) void;

/// Index of the current thread inside its world: 0 for the thread that owns the world, 1..n for
/// pool workers. Also selects the command buffer.
// zlinter-disable-next-line no_global_vars - per thread by definition: which worker of its pool the thread is
pub threadlocal var thread_index: u32 = 0;

const max_slots = 16;
const slot_free: u32 = 0;
const slot_preparing: u32 = 1;
const slot_open: u32 = 2;
const slot_closing: u32 = 3;
/// Idle iterations before a worker goes to sleep.
const spin_before_sleep = 40_000;

const task_cap = 64;
/// Only the newest tasks are looked at when searching for work; no more than this can be open.
const task_window = 32;
const task_free: u32 = 0;
const task_pending: u32 = 1;
const task_claimed: u32 = 2;
const task_done: u32 = 3;

const bg_cap = 16;
const bg_free: u32 = 0;
const bg_preparing: u32 = 1;
const bg_pending: u32 = 2;
const bg_claimed: u32 = 3;

const BgSlot = struct {
    status: Atomic(u32) align(64) = .init(bg_free),
    f: RunFn = undefined,
    ctx: *anyopaque = undefined,
};

const TaskSlot = struct {
    status: Atomic(u32) align(64) = .init(task_free),
    f: RunFn = undefined,
    ctx: *anyopaque = undefined,
};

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
    /// While above 0, idle workers keep spinning instead of sleeping (see `hold`).
    hot: Atomic(u32) = .init(0),
    /// One-off tasks started with `spawn`.
    tq_slots: [task_cap]TaskSlot align(64) = @splat(.{}),
    tq_tail: Atomic(u32) align(64) = .init(0),
    tq_pending: Atomic(u32) align(64) = .init(0),
    /// Background tasks started with `spawnBackground`; only worker threads run them.
    bg_slots: [bg_cap]BgSlot align(64) = @splat(.{}),
    bg_waiting: Atomic(u32) align(64) = .init(0),
    bg_running: Atomic(u32) = .init(0),
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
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
        // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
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
        thread_index = index;
        sync.setThreadHighPriority();
        var idle: u32 = 0;
        while (!p.stop.load(.acquire)) {
            if (p.helpOne(index)) {
                idle = 0;
                continue;
            }
            idle += 1;
            if (idle < spin_before_sleep or p.hot.load(.acquire) != 0) {
                std.atomic.spinLoopHint();
                continue;
            }
            p.mutex.lock();
            _ = p.sleepers.fetchAdd(1, .seq_cst);
            if (p.open_count.load(.seq_cst) == 0 and p.bg_waiting.load(.seq_cst) == 0 and !p.stop.load(.seq_cst)) {
                p.cond.wait(&p.mutex);
            }
            _ = p.sleepers.fetchSub(1, .seq_cst);
            p.mutex.unlock();
            idle = 0;
        }
    }

    /// Runs indices of any open job. Returns true when it ran at least one.
    fn helpOne(p: *Pool, thread: u32) align(cfg.hot_fn_align) bool {
        if (p.helpTask(thread)) return true;
        if (thread != 0 and p.helpBackground(thread)) return true;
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
    pub fn run(p: *Pool, count: u32, ctx: *anyopaque, f: RunFn) align(cfg.hot_fn_align) void {
        const thread = thread_index;
        if (count == 0) return;
        const s = if (p.n_workers == 0 or count == 1) null else p.acquireSlot();
        if (s == null) {
            var i: u32 = 0;
            while (i < count) : (i += 1) f(ctx, i, thread);
            return;
        }
        const slot = s.?;
        p.open(slot, count, ctx, f);
        p.finish(slot, count);
    }

    fn open(p: *Pool, slot: *Slot, count: u32, ctx: *anyopaque, f: RunFn) void {
        slot.count = count;
        slot.ctx = ctx;
        slot.f = f;
        slot.next.store(0, .monotonic);
        slot.done.store(0, .monotonic);
        slot.state.store(slot_open, .seq_cst);
        _ = p.open_count.fetchAdd(1, .seq_cst);
        if (p.sleepers.load(.seq_cst) > 0) p.wake();
    }

    /// Works on the job, helps with others until every index finished, then frees the slot.
    fn finish(p: *Pool, slot: *Slot, count: u32) void {
        const thread = thread_index;
        while (true) {
            const i = slot.next.fetchAdd(1, .monotonic);
            if (i >= count) break;
            slot.f(slot.ctx, i, thread);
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

    /// A task started with `spawn` and not yet joined.
    pub const Task = struct {
        idx: u32,
    };

    /// Starts `f(ctx, 0, thread)` on another thread and returns at once. The call may run on any
    /// worker, or on the thread that calls `join`. Returns null when the pool has no workers or its
    /// task ring is full; the caller then has to run the work itself. Every task must be joined.
    /// Starting and joining cost a few atomic operations, so it suits many small tasks.
    pub fn spawn(p: *Pool, ctx: *anyopaque, f: RunFn) ?Task {
        if (p.n_workers == 0) return null;
        const idx = p.tq_tail.fetchAdd(1, .monotonic) % task_cap;
        const s = &p.tq_slots[idx];
        if (s.status.load(.acquire) != task_free) return null;
        s.f = f;
        s.ctx = ctx;
        _ = p.tq_pending.fetchAdd(1, .monotonic);
        s.status.store(task_pending, .release);
        if (p.hot.load(.monotonic) == 0 and p.sleepers.load(.seq_cst) > 0) p.wake();
        return .{ .idx = idx };
    }

    fn runTask(p: *Pool, s: *TaskSlot, thread: u32) void {
        _ = p.tq_pending.fetchSub(1, .monotonic);
        s.f(s.ctx, 0, thread);
        s.status.store(task_done, .release);
    }

    /// Runs the oldest unclaimed task among the newest few.
    fn helpTask(p: *Pool, thread: u32) bool {
        if (p.tq_pending.load(.acquire) == 0) return false;
        const tail = p.tq_tail.load(.acquire);
        var i: u32 = @min(tail, task_window);
        while (i > 0) {
            i -= 1;
            const s = &p.tq_slots[(tail -% 1 -% i) % task_cap];
            if (s.status.load(.acquire) != task_pending) continue;
            if (s.status.cmpxchgStrong(task_pending, task_claimed, .acquire, .monotonic) != null) continue;
            p.runTask(s, thread);
            return true;
        }
        return false;
    }

    /// Waits for a task from `spawn`, running it on this thread when no worker has started it, and
    /// runs other tasks while it waits.
    pub fn join(p: *Pool, task: Task) void {
        const thread = thread_index;
        const s = &p.tq_slots[task.idx];
        if (s.status.cmpxchgStrong(task_pending, task_claimed, .acquire, .monotonic) == null) p.runTask(s, thread);
        while (s.status.load(.acquire) != task_done) {
            if (!p.helpOne(thread)) std.atomic.spinLoopHint();
        }
        s.status.store(task_free, .release);
    }

    /// Starts `f(ctx, 0, thread)` on a worker thread and returns at once; nobody joins it. The call
    /// runs on a worker only, never on the thread that owns the pool, so a long task (reading and
    /// decoding a file) cannot stall a frame. The task signals its own completion (an atomic in `ctx`).
    /// Returns false when the pool has no workers or all slots are in use; the caller then runs the
    /// work itself or tries again later. Only one thread may call this.
    pub fn spawnBackground(p: *Pool, ctx: *anyopaque, f: RunFn) bool {
        if (p.n_workers == 0) return false;
        for (&p.bg_slots) |*s| {
            if (s.status.cmpxchgStrong(bg_free, bg_preparing, .acq_rel, .monotonic) != null) continue;
            s.f = f;
            s.ctx = ctx;
            _ = p.bg_waiting.fetchAdd(1, .seq_cst);
            s.status.store(bg_pending, .release);
            if (p.sleepers.load(.seq_cst) > 0) p.wake();
            return true;
        }
        return false;
    }

    /// Background tasks that started and did not finish.
    pub fn backgroundBusy(p: *Pool) u32 {
        return p.bg_waiting.load(.acquire) + p.bg_running.load(.acquire);
    }

    fn helpBackground(p: *Pool, thread: u32) bool {
        if (p.bg_waiting.load(.acquire) == 0) return false;
        for (&p.bg_slots) |*s| {
            if (s.status.load(.acquire) != bg_pending) continue;
            if (s.status.cmpxchgStrong(bg_pending, bg_claimed, .acquire, .monotonic) != null) continue;
            _ = p.bg_running.fetchAdd(1, .seq_cst);
            _ = p.bg_waiting.fetchSub(1, .seq_cst);
            s.f(s.ctx, 0, thread);
            _ = p.bg_running.fetchSub(1, .seq_cst);
            s.status.store(bg_free, .release);
            return true;
        }
        return false;
    }

    /// Wakes every sleeping worker and keeps them spinning until the matching `release`, so a burst of
    /// small tasks (a physics step) does not pay a wake-up per task. Costs a core per worker while
    /// held; hold it for a millisecond, not a frame.
    pub fn hold(p: *Pool) void {
        if (p.n_workers == 0) return;
        _ = p.hot.fetchAdd(1, .seq_cst);
        if (p.sleepers.load(.seq_cst) > 0) p.wake();
    }

    pub fn release(p: *Pool) void {
        if (p.n_workers == 0) return;
        _ = p.hot.fetchSub(1, .seq_cst);
    }

    /// Most tasks `spawn` can have open at once.
    pub const max_tasks = task_window;
};

test "pool: a background task runs on a worker, not on the caller, and a parallel job does not wait for it" {
    const pool = try Pool.create(std.testing.allocator, 2);
    defer pool.destroy();
    const Slow = struct {
        release: Atomic(u32) = .init(0),
        done: Atomic(u32) = .init(0),
        thread: Atomic(u32) = .init(99),
        fn run(ctx: *anyopaque, _: u32, thread: u32) void {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            s.thread.store(thread, .monotonic);
            while (s.release.load(.acquire) == 0) std.Thread.yield() catch {};
            s.done.store(1, .release);
        }
    };
    var slow: Slow = .{};
    defer slow.release.store(1, .release);
    try std.testing.expect(pool.spawnBackground(&slow, Slow.run));
    const Count = struct {
        n: Atomic(u32) = .init(0),
        fn run(ctx: *anyopaque, _: u32, _: u32) void {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            _ = c.n.fetchAdd(1, .monotonic);
        }
    };
    var count: Count = .{};
    pool.run(200, &count, Count.run);
    try std.testing.expectEqual(@as(u32, 200), count.n.load(.monotonic));
    try std.testing.expectEqual(@as(u32, 0), slow.done.load(.acquire));
    slow.release.store(1, .release);
    while (slow.done.load(.acquire) == 0) std.Thread.yield() catch {};
    try std.testing.expect(slow.thread.load(.monotonic) != 0);
    while (pool.backgroundBusy() != 0) std.Thread.yield() catch {};

    const none = try Pool.create(std.testing.allocator, 0);
    defer none.destroy();
    try std.testing.expect(!none.spawnBackground(&slow, Slow.run));
}
