//! Profiler zones for the ECS. The engine profiler is main-thread only, so a zone opened on a
//! worker thread is a no-op. Zones are per call (iteration, sync, schedule build), never per entity.
const jobs = @import("jobs.zig");
const profiler = @import("../profiler.zig");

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
    if (profiler.enabled and jobs.thread_index == 0) profiler.zoneAdd(id, ns);
}

pub inline fn zone(comptime name: []const u8) Zone {
    if (!profiler.enabled or jobs.thread_index != 0) return .{ .inner = undefined, .active = false };
    return .{ .inner = profiler.zone(name), .active = true };
}
