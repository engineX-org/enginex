//! The check and the bench of steering2d. Agents cross an arena in opposite directions: by tick 1500 they must
//! have arrived, never overlapped by more than 1.5 units, and `--expect-state` pins the hash of all positions.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const game = @import("main.zig");

const ecs = e.ecs;
const m = e.math;
const steering = e.steering;
const Vec2 = m.Vec2;
const Transform2D = e.physics2d.Transform2D;
const Look = game.Look;

pub const Check = struct {
    min_gap: f32 = std.math.inf(f32),
    hash: m.det.StateHash = .{},
    expect_state: ?u64 = null,

    pub fn expect(c: *Check, text: ?[:0]const u8) void {
        const v = text orelse return;
        c.expect_state = std.fmt.parseInt(u64, std.mem.trimStart(u8, v, "0x"), 16) catch {
            log.err("steering2d: --expect-state needs a hex number\n", .{});
            std.process.exit(2);
        };
    }

    pub fn tick(c: *Check, g: *game.Game) void {
        c.trackGaps(g);
        if (g.ticks == 1500) c.finishCheck(g);
    }

    fn trackGaps(c: *Check, g: *game.Game) void {
        const Rec = struct { p: Vec2, r: f32 };
        var recs: [512]Rec = undefined;
        var n: usize = 0;
        var it = g.world.query(.{ Transform2D, steering.SteerAgent }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(steering.SteerAgent)) |t, a| {
                if (n < recs.len) {
                    recs[n] = .{ .p = t.pos, .r = a.radius };
                    n += 1;
                }
                c.hash.update(t.pos);
            }
        }
        for (recs[0..n], 0..) |a, i| {
            for (recs[i + 1 .. n]) |b| c.min_gap = @min(c.min_gap, a.p.dist(b.p) - a.r - b.r);
        }
    }

    fn finishCheck(c: *Check, g: *game.Game) void {
        var arrived: u32 = 0;
        var want: u32 = 0;
        var by_group: [4]u32 = .{ 0, 0, 0, 0 };
        var it = g.world.query(.{ steering.SteerGoal, Look }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(steering.SteerGoal), ch.slice(Look)) |goal, l| {
                if (l.group == 2) continue;
                want += 1;
                arrived += @intFromBool(goal.arrived());
                by_group[l.group] += @intFromBool(goal.arrived());
            }
        }
        log.debug("steering2d: arrived per group {any}\n", .{by_group});
        const state = c.hash.final();
        const ok = arrived == want and c.min_gap >= -1.5 and (c.expect_state == null or c.expect_state.? == state);
        if (c.expect_state) |want_state| if (want_state != state) log.err("steering2d: FAIL the state is 0x{x:0>16}, the run expects 0x{x:0>16}\n", .{ state, want_state });
        if (arrived != want) log.err("steering2d: FAIL {d} of {d} agents arrived\n", .{ arrived, want });
        if (c.min_gap < -1.5) log.err("steering2d: FAIL the smallest gap between agents is {d:.3} (limit -1.5)\n", .{c.min_gap});
        log.result(ok, "steering2d: ticks={d} agents_arrived={d}/{d} min_gap={d:.3} state=0x{x:0>16} {s}\n", .{ g.ticks, arrived, want, c.min_gap, state, if (ok) "ok" else "FAILED" });
        g.run.requestQuit(if (ok) 0 else 1);
    }
};

pub fn bench(count: u32, threads: ?u32, range: f32) !void {
    var w = try ecs.World.init(.{ .gpa = e.fileio.alloc, .threads = threads, .draw = null });
    defer w.deinit();
    steering.install(&w, .{ .seed = 1 });
    const side: u32 = @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(count)))));
    const spacing: f32 = 40;
    const extent = @as(f32, @floatFromInt(side)) * spacing;
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const x = @as(f32, @floatFromInt(i % side)) * spacing;
        const y = @as(f32, @floatFromInt(i / side)) * spacing;
        _ = w.spawn(.{
            Transform2D{ .pos = .{ .x = x, .y = y } },
            steering.SteerAgent{ .radius = game.radius, .max_speed = 110, .max_acceleration = 500, .max_neighbors = 16, .neighbor_distance = range },
            steering.SteerGoal{ .kind = .arrive, .point = .{ .x = extent - x, .y = extent - y } },
        });
    }
    e.sokol.time.setup();
    const warm = 20;
    const measured = 100;
    var times: [measured]f64 = undefined;
    var k: u32 = 0;
    while (k < warm) : (k += 1) w.update(1.0 / 60.0);
    k = 0;
    while (k < measured) : (k += 1) {
        const t0 = e.sokol.time.now();
        w.update(1.0 / 60.0);
        times[k] = e.sokol.time.ms(e.sokol.time.diff(e.sokol.time.now(), t0));
    }
    std.mem.sort(f64, &times, {}, std.sort.asc(f64));
    const ms = times[measured / 2];
    const s = w.resource(steering.Steering).?;
    log.debug("steering-bench: agents={d} workers={d} range={d} median_ms_per_tick={d:.3} agents_per_ms={d:.0} neighbors_per_agent={d:.1}\n", .{
        count, w.workerCount(), range, ms, @as(f64, @floatFromInt(count)) / ms, @as(f64, @floatFromInt(s.neighbors)) / @as(f64, @floatFromInt(count)),
    });
}
