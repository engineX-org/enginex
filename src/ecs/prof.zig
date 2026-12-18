//! Profiler zones for the ECS. The engine profiler is main-thread only, so a zone opened on a
//! worker thread is a no-op. Zones are per call (iteration, sync, schedule build), never per entity.
const profiler = @import("../profiler.zig");

/// Index of the current thread inside its world: 0 for the thread that owns the world, 1..n for
/// pool workers. Also selects the command buffer.
pub threadlocal var thread_index: u32 = 0;
/// Key of the system running on this thread (0 outside systems). Commands recorded under it are
/// applied in this order.
pub threadlocal var current_sys: u32 = 0;

pub const Zone = struct {
    inner: profiler.Zone,
    active: bool,

    pub inline fn end(z: Zone) void {
        if (z.active) z.inner.end();
    }
};

pub const enabled = profiler.enabled;
pub const nowNs = profiler.nowNs;
pub const zoneIdFor = profiler.zoneIdFor;

/// Publishes the time a system spent on its thread. Call from the world's owner thread.
pub fn zoneAdd(id: u16, ns: u64) void {
    if (profiler.enabled and thread_index == 0) profiler.zoneAdd(id, ns);
}

pub inline fn zone(comptime name: []const u8) Zone {
    if (!profiler.enabled or thread_index != 0) return .{ .inner = undefined, .active = false };
    return .{ .inner = profiler.zone(name), .active = true };
}
