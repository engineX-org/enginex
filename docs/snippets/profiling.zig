const e = @import("enginex");
const std = @import("std");

// ANCHOR: zones
const profiler = e.profiler;

fn simulate(enemies: u32) void {
    const z = profiler.zone("simulate");
    defer z.end();
    profiler.counter("enemies", enemies);
    profiler.add("spawned", 3);
}
// ANCHOR_END: zones

// ANCHOR: stats
fn measure(gpa: std.mem.Allocator) !struct { simulate: profiler.Summary, enemies: f64 } {
    const stats = try profiler.Stats.create(.{ .gpa = gpa });
    defer stats.destroy();
    for (0..10) |_| {
        stats.frameBegin();
        simulate(12);
        stats.frameEnd();
    }
    return .{ .simulate = stats.recentZone("simulate"), .enemies = stats.counterLast("enemies") };
}
// ANCHOR_END: stats

test "profiling: a tool measures its own frames" {
    if (!profiler.enabled) return error.SkipZigTest;
    const s = try measure(std.testing.allocator);
    try std.testing.expect(s.simulate.max >= s.simulate.p50);
    try std.testing.expectEqual(@as(f64, 12), s.enemies);
}
