//! Profiler benchmark: the cost of a zone, a counter write and a frame of bookkeeping.
//!
//!   zig build -Doptimize=ReleaseFast profiler-bench
//!
//! Each number is the best of `rounds` rounds. A zone pair is one `zone` and its `end`, nested one deep. A frame is
//! `frameBegin` and `frameEnd` with `frame_zones` zones that each ran once.
const e = @import("enginex");
const std = @import("std");

const prof = e.profiler;
const stm = e.sokol.time;

const rounds = 5;
const zone_pairs = 5_000_000;
const counter_writes = 50_000_000;
const frames = 200_000;
const frame_zones = 60;

noinline fn zonePair() void {
    const outer = prof.zone("bench.outer");
    const inner = prof.zone("bench.inner");
    inner.end();
    outer.end();
}

noinline fn counterWrite(v: u64) void {
    prof.counter("bench.counter", v);
}

pub fn main() !void {
    e.clock.ensure();
    const stats = try prof.Stats.create(.{ .gpa = e.fileio.alloc });
    defer stats.destroy();
    var ids: [frame_zones]u16 = @splat(0);
    for (&ids, 0..) |*id, i| {
        var buf: [32]u8 = undefined;
        id.* = prof.zoneIdFor(try std.mem.print(&buf, "bench.frame{d}", .{i}));
    }
    var best_zone: f64 = std.math.inf(f64);
    var best_counter: f64 = std.math.inf(f64);
    var best_frame: f64 = std.math.inf(f64);
    for (0..rounds) |_| {
        stats.frameBegin();
        var t0 = stm.now();
        for (0..zone_pairs) |_| zonePair();
        best_zone = @min(best_zone, stm.ns(stm.since(t0)) / (2.0 * zone_pairs));
        t0 = stm.now();
        for (0..counter_writes) |i| counterWrite(i);
        best_counter = @min(best_counter, stm.ns(stm.since(t0)) / counter_writes);
        stats.frameEnd();
        t0 = stm.now();
        for (0..frames) |_| {
            stats.frameBegin();
            for (ids, 0..) |id, i| prof.zoneAdd(id, 1000 + i);
            stats.frameEnd();
        }
        best_frame = @min(best_frame, stm.ns(stm.since(t0)) / frames);
    }
    e.log.out("profiler-bench: zone pair {d:.2} ns per zone, counter {d:.3} ns per write, frame with {d} zones {d:.1} ns\n", .{ best_zone, best_counter, frame_zones, best_frame });
}
