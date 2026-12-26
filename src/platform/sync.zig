//! Threading primitives the engine needs, one backend per OS family. Nothing outside this file
//! calls pthreads or Win32 directly. A console port adds a backend here.
//!
//! `Mutex` and `Condition` must not move while in use. Both start in their unlocked, empty state.
const builtin = @import("builtin");
const std = @import("std");

const posix_oses = [_]std.Target.Os.Tag{ .macos, .ios, .tvos, .watchos, .visionos, .linux, .freebsd, .netbsd, .openbsd, .dragonfly };

fn isPosix() bool {
    inline for (posix_oses) |os| if (builtin.os.tag == os) return true;
    return false;
}

pub const Mutex = if (isPosix()) PosixMutex else if (builtin.os.tag == .windows) WindowsMutex else Unsupported();
pub const Condition = if (isPosix()) PosixCondition else if (builtin.os.tag == .windows) WindowsCondition else Unsupported();

fn Unsupported() type {
    @compileError("platform/sync.zig has no backend for " ++ @tagName(builtin.os.tag) ++ ": add a backend in platform/sync.zig (Mutex, Condition, setThreadHighPriority)");
}

/// Asks the scheduler to run the calling thread as one of the fastest and least preempted.
/// Best effort; failures are ignored.
pub fn setThreadHighPriority() void {
    switch (builtin.os.tag) {
        .macos, .ios, .tvos, .watchos, .visionos => {
            // Default-priority threads land on efficiency cores and are preempted readily.
            const qos_user_interactive: c_uint = 0x21;
            _ = pthread_set_qos_class_self_np(qos_user_interactive, 0);
        },
        .windows => {
            const thread_priority_highest: c_int = 2;
            _ = SetThreadPriority(GetCurrentThread(), thread_priority_highest);
        },
        else => {},
    }
}

// ---------------------------------------------------------------------------------- POSIX

const PosixMutex = struct {
    inner: std.c.pthread_mutex_t = .{},

    pub fn lock(m: *PosixMutex) void {
        _ = std.c.pthread_mutex_lock(&m.inner);
    }
    pub fn unlock(m: *PosixMutex) void {
        _ = std.c.pthread_mutex_unlock(&m.inner);
    }
};

const PosixCondition = struct {
    inner: std.c.pthread_cond_t = .{},

    /// Atomically releases `m` and sleeps. Returns with `m` held; may wake spuriously.
    pub fn wait(c: *PosixCondition, m: *PosixMutex) void {
        _ = std.c.pthread_cond_wait(&c.inner, &m.inner);
    }
    pub fn signal(c: *PosixCondition) void {
        _ = std.c.pthread_cond_signal(&c.inner);
    }
    pub fn broadcast(c: *PosixCondition) void {
        _ = std.c.pthread_cond_broadcast(&c.inner);
    }
};

extern "c" fn pthread_set_qos_class_self_np(qos: c_uint, relative_priority: c_int) c_int;

// ---------------------------------------------------------------------------------- Windows

const SRWLOCK = extern struct { ptr: ?*anyopaque = null };
const CONDITION_VARIABLE = extern struct { ptr: ?*anyopaque = null };

extern "kernel32" fn AcquireSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) void;
extern "kernel32" fn ReleaseSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) void;
extern "kernel32" fn SleepConditionVariableSRW(cv: *CONDITION_VARIABLE, lock: *SRWLOCK, ms: u32, flags: u32) callconv(.winapi) c_int;
extern "kernel32" fn WakeConditionVariable(cv: *CONDITION_VARIABLE) callconv(.winapi) void;
extern "kernel32" fn WakeAllConditionVariable(cv: *CONDITION_VARIABLE) callconv(.winapi) void;
extern "kernel32" fn GetCurrentThread() callconv(.winapi) ?*anyopaque;
extern "kernel32" fn SetThreadPriority(thread: ?*anyopaque, priority: c_int) callconv(.winapi) c_int;

const WindowsMutex = struct {
    inner: SRWLOCK = .{},

    pub fn lock(m: *WindowsMutex) void {
        AcquireSRWLockExclusive(&m.inner);
    }
    pub fn unlock(m: *WindowsMutex) void {
        ReleaseSRWLockExclusive(&m.inner);
    }
};

const WindowsCondition = struct {
    inner: CONDITION_VARIABLE = .{},

    pub fn wait(c: *WindowsCondition, m: *WindowsMutex) void {
        const infinite: u32 = 0xFFFFFFFF;
        _ = SleepConditionVariableSRW(&c.inner, &m.inner, infinite, 0);
    }
    pub fn signal(c: *WindowsCondition) void {
        WakeConditionVariable(&c.inner);
    }
    pub fn broadcast(c: *WindowsCondition) void {
        WakeAllConditionVariable(&c.inner);
    }
};

test "ecs: mutex and condition wake a waiter" {
    const S = struct {
        m: Mutex = .{},
        c: Condition = .{},
        ready: bool = false,
        fn waiter(s: *@This()) void {
            s.m.lock();
            while (!s.ready) s.c.wait(&s.m);
            s.m.unlock();
        }
    };
    var s: S = .{};
    const t = try std.Thread.spawn(.{}, S.waiter, .{&s});
    s.m.lock();
    s.ready = true;
    s.c.broadcast();
    s.m.unlock();
    t.join();
}
