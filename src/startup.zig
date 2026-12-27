//! Where launch time goes. `Mark.begin` and `Mark.end` bracket a phase; `Table.report` prints the totals
//! (app.Config.report_startup). Phases may repeat (one per model or image); their times add up. Main thread only.
const log = @import("log.zig");
const std = @import("std");
const stm = @import("sokol").time;

const max = 24;

pub const Table = struct {
    names: [max][]const u8 = undefined,
    totals: [max]u64 = @splat(0),
    counts: [max]u32 = @splat(0),
    n: usize = 0,

    pub fn report(t: *const Table) void {
        for (0..t.n) |i| log.info("startup:   {s: <22} {d: >8.1} ms  x{d}\n", .{ t.names[i], stm.ms(t.totals[i]), t.counts[i] });
    }
};

pub const Mark = struct {
    table: ?*Table,
    id: usize,
    t: u64,

    /// Starts a phase of `table`. A null table measures nothing: a loader that no run times.
    pub fn begin(table: ?*Table, name: []const u8) Mark {
        const t = table orelse return .{ .table = null, .id = 0, .t = 0 };
        var id: usize = 0;
        while (id < t.n and !std.mem.eql(u8, t.names[id], name)) id += 1;
        if (id == t.n and t.n < max) {
            t.names[t.n] = name;
            t.n += 1;
        }
        if (id >= max) id = max - 1;
        return .{ .table = t, .id = id, .t = stm.now() };
    }

    /// Counts the time since `t0` (a `stm.now()` from earlier) instead of since `begin`.
    pub fn endAt(m: Mark, t0: u64) void {
        const t = m.table orelse return;
        t.totals[m.id] += stm.since(t0);
        t.counts[m.id] += 1;
    }

    pub fn end(m: Mark) void {
        m.endAt(m.t);
    }
};
