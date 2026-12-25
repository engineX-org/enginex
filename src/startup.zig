//! Where launch time goes. `begin`/`end` bracket a phase; `report` prints the totals (app.Config.report_startup).
//! Phases may repeat (one per model or image); their times add up. Main thread only.
const std = @import("std");
const log = @import("log.zig");
const stm = @import("sokol").time;

const max = 24;
var names: [max][]const u8 = undefined;
var totals: [max]u64 = @splat(0);
var counts: [max]u32 = @splat(0);
var n: usize = 0;

pub const Mark = struct {
    id: usize,
    t: u64,
    /// Counts the time since `t0` (a `stm.now()` from earlier) instead of since `begin`.
    pub fn endAt(m: Mark, t0: u64) void {
        totals[m.id] += stm.since(t0);
        counts[m.id] += 1;
    }
    pub fn end(m: Mark) void {
        totals[m.id] += stm.since(m.t);
        counts[m.id] += 1;
    }
};

pub fn begin(name: []const u8) Mark {
    var id: usize = 0;
    while (id < n and !std.mem.eql(u8, names[id], name)) id += 1;
    if (id == n and n < max) {
        names[n] = name;
        n += 1;
    }
    if (id >= max) id = max - 1;
    return .{ .id = id, .t = stm.now() };
}

pub fn report() void {
    for (0..n) |i| log.info("startup:   {s: <22} {d: >8.1} ms  x{d}\n", .{ names[i], stm.ms(totals[i]), counts[i] });
}
