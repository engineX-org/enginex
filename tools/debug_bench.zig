//! Debug drawing benchmark: the cost of a handle, of a segment and of a frame's merge.
//!
//!   zig build -Doptimize=ReleaseFast debug-bench
//!
//! A round takes `handles` handles with `debug.of`, appends `segments` segments to one world, merges them into
//! the frame with `collect` and drops them with `frameDone`. Each number is the best and the median of `rounds` rounds.
const e = @import("enginex");
const std = @import("std");

const debug = e.debug;
const ecs = e.ecs;
const stm = e.sokol.time;

const rounds = 9;
const handles = 2_000_000;
const segments = 1_000_000;

const Times = struct {
    v: [rounds]f64 = @splat(0),

    fn best(t: *Times) f64 {
        std.mem.sort(f64, &t.v, {}, std.sort.asc(f64));
        return t.v[0];
    }

    fn median(t: *Times) f64 {
        std.mem.sort(f64, &t.v, {}, std.sort.asc(f64));
        return t.v[rounds / 2];
    }
};

pub fn main() !void {
    if (!debug.compiled) return error.DebugDrawCompiledOut;
    e.clock.ensure();
    var shapes: debug.Shapes = .{};
    defer shapes.deinit();
    var list: ecs.RenderList = .{ .gpa = e.fileio.alloc, .debug = &shapes };
    defer list.deinit();
    var world = try ecs.World.init(.{ .gpa = e.fileio.alloc, .threads = 0, .draw = &list });
    defer world.deinit();
    debug.install(&world);
    var of_ns: Times = .{};
    var append_ns: Times = .{};
    var collect_ns: Times = .{};
    var done_ns: Times = .{};
    var kept: usize = 0;
    for (0..rounds) |r| {
        var t0 = stm.now();
        for (0..handles) |_| {
            const d = debug.of(&world);
            std.mem.doNotOptimizeAway(d);
        }
        of_ns.v[r] = stm.ns(stm.since(t0)) / handles;
        const d = debug.of(&world);
        t0 = stm.now();
        for (0..segments) |i| {
            const x: f32 = @floatFromInt(i & 1023);
            d.line2d(.{ .x = x, .y = 0 }, .{ .x = x, .y = 8 }, .{});
        }
        append_ns.v[r] = stm.ns(stm.since(t0)) / segments;
        t0 = stm.now();
        const f = shapes.collect();
        collect_ns.v[r] = stm.ns(stm.since(t0)) / segments;
        kept = f.lines.len;
        t0 = stm.now();
        shapes.frameDone();
        done_ns.v[r] = stm.ns(stm.since(t0)) / segments;
    }
    if (kept != segments) return error.SegmentsLost;
    e.log.out("debug-bench: handle {d:.2} / {d:.2} ns, segment {d:.2} / {d:.2} ns, merge {d:.2} / {d:.2} ns per segment, drop {d:.2} / {d:.2} ns per segment (best / median)\n", .{
        of_ns.best(),      of_ns.median(),
        append_ns.best(),  append_ns.median(),
        collect_ns.best(), collect_ns.median(),
        done_ns.best(),    done_ns.median(),
    });
}
