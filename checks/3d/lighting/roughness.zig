//! Rendered check of the roughness limiter (`checks3d --check=roughness`, needs a window and a GPU), on the default graph
//! (4x MSAA, no TAA) and the limiter's defaults. `scenes/roughness.scene` is a floor of shiny metal rippled by a
//! normal map (`assets/3d/props/normal_floor.glb`, made by `tools/make_normal_floor.py`) under a low sun in front of
//! the camera, seen from above at an angle, with a flat plate of the same metal on it.
//!
//! - Shimmer: the camera moves a millimetre a frame; the floor's picture is taken every frame with the limiter off
//!   and on. A pixel that jumps by `pop_levels` or more from one frame to the next is a sparkle (a highlight narrower
//!   than a pixel crossing a pixel centre): its share of the floor must fall by `min_pop_drop`, and the largest
//!   change of the mean of a 16 x 16 block between two frames (averaged over the pairs of frames; the single
//!   largest is printed too) by `min_block_drop`, with the limiter on. The mean change of a pixel is
//!   printed too and is not asserted: the widened highlight is a gloss that moves with the camera, so it grows.
//! - Flat: where the normal does not vary (the plate) the limiter leaves the roughness alone: the plate's pixels
//!   are the same with it on and off, while the floor's are not.
//! - Amount 0: a limiter that widens by nothing draws what the limiter off draws, to `max_zero_diff` levels (the
//!   orbit camera has not quite stopped easing in the first frame of each series).
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const dir = "zig-out/";
const n_frames = 14;
/// Frames the orbit camera gets to ease to its place before a series.
const settle = 50;
/// The camera's step a frame, in metres: a fraction of a pixel of the floor.
const step_x: f32 = 0.001;
/// A jump of this many levels in a pixel between two frames is a sparkle.
const pop_levels = 24;

/// The least the floor's sparkle rate and its largest block step fall by with the limiter on (off over on).
const min_pop_drop: f32 = 10;
const min_block_drop: f32 = 1.3;
/// The floor must sparkle at least this much without the limiter, or the check measures nothing.
const min_pops_off: f32 = 0.0002;
/// The most a pixel of the flat plate may differ with the limiter on, in levels (mean), and the least the floor does.
const max_plate_diff: f32 = 0.05;
const min_floor_diff: f32 = 1.0;
const max_zero_diff: f32 = 0.01;

const Series = enum { off, on, zero };

const T = struct {
    const off0 = settle;
    const on_set = off0 + n_frames;
    const on0 = on_set + settle;
    const zero_set = on0 + n_frames;
    const zero0 = zero_set + settle;
    const end = zero0 + n_frames + 4;
};

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The view of the first frame of the first series, for finding the plate.
    vp: m3.Mat4 = m3.Mat4.identity,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        const gx = gfx.Gfx.of(world).?;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (k == 0) setLimiter(.{ .gfx = gx, .on = false, .amount = default_amount });
        if (k < T.off0) {
            place(world, 0);
        } else if (k < T.on_set) {
            self.series(world, .off, k - T.off0);
        } else if (k == T.on_set) {
            setLimiter(.{ .gfx = gx, .on = true, .amount = default_amount });
            place(world, 0);
        } else if (k < T.on0) {
            place(world, 0);
        } else if (k < T.zero_set) {
            self.series(world, .on, k - T.on0);
        } else if (k == T.zero_set) {
            setLimiter(.{ .gfx = gx, .on = true, .amount = 0 });
            place(world, 0);
        } else if (k < T.zero0) {
            place(world, 0);
        } else if (k < T.zero0 + n_frames) {
            self.series(world, .zero, k - T.zero0);
        } else if (k >= T.end) {
            setLimiter(.{ .gfx = gx, .on = false, .amount = default_amount });
            return self.evaluate();
        }
        return null;
    }

    fn series(self: *Check, world: *ecs.World, s: Series, i: u32) void {
        const gx = gfx.Gfx.of(world).?;
        if (s == .off and i == 0) self.vp = gx.r3d.frame.vp_still;
        place(world, step_x * @as(f32, @floatFromInt(i)));
        gx.requestScreenshot(Check.seriesPng(s, i));
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var shots: [3][n_frames]gfx.Rgba = undefined;
        var loaded: usize = 0;
        defer for (0..loaded) |j| shots[j / n_frames][j % n_frames].deinit();
        for (0..3) |s| for (0..n_frames) |i| {
            shots[s][i] = gfx.readImageFile(Check.seriesPng(@fromBackingInt(@intCast(s)), i)) orelse return self.unreadable();
            loaded += 1;
        };
        const w = shots[0][0].w;
        const h = shots[0][0].h;
        for (shots) |ser| for (ser) |img| if (img.w != w or img.h != h) {
            self.fail("the shots differ in size", .{});
            return 1;
        };

        const rois = [_]Roi{
            .{ .x0 = w / 16, .x1 = w * 5 / 16, .y0 = h * 35 / 100, .y1 = h - 40 },
            .{ .x0 = w * 11 / 16, .x1 = w * 15 / 16, .y0 = h * 35 / 100, .y1 = h - 40 },
        };
        const plate = self.plateRoi(w, h);

        var res: [3]Shimmer = undefined;
        for (0..3) |s| res[s] = shimmer(&shots[s], &rois);
        log.debug("checks3d: roughness check: floor, sparkles (pixels that jump {d} levels between two frames): off {d:.5}, on {d:.5}, amount 0 {d:.5} of the pixels\n", .{ pop_levels, res[0].pops, res[1].pops, res[2].pops });
        log.debug("checks3d: roughness check: floor, largest change of a 16 x 16 block between two frames, mean of the pairs (largest of all): off {d:.3} ({d:.3}), on {d:.3} ({d:.3}), amount 0 {d:.3} ({d:.3}) levels\n", .{ res[0].block, res[0].block_max, res[1].block, res[1].block_max, res[2].block, res[2].block_max });
        log.debug("checks3d: roughness check: floor, mean change of a pixel between two frames (not asserted): off {d:.3}, on {d:.3}, amount 0 {d:.3} levels\n", .{ res[0].mean, res[1].mean, res[2].mean });
        const pop_drop = res[0].pops / @max(res[1].pops, 1e-6);
        const block_drop = res[0].block / @max(res[1].block, 1e-6);
        log.debug("checks3d: roughness check: the limiter cuts the sparkles by {d:.1}x and the largest block step by {d:.2}x; wanted at least {d:.0}x and {d:.1}x\n", .{ pop_drop, block_drop, min_pop_drop, min_block_drop });
        if (res[0].pops < min_pops_off) self.fail("only {d:.5} of the floor's pixels sparkle without the limiter: the check measures nothing", .{res[0].pops});
        if (pop_drop < min_pop_drop) self.fail("the sparkles fell {d:.1}x, wanted at least {d:.0}x", .{ pop_drop, min_pop_drop });
        if (block_drop < min_block_drop) self.fail("the largest block step fell {d:.2}x, wanted at least {d:.1}x", .{ block_drop, min_block_drop });

        // Flat: the first frame of each series is the same view.
        const plate_diff = meanAbs(shots[0][0], shots[1][0], plate);
        const floor_diff = (meanAbs(shots[0][0], shots[1][0], rois[0]) + meanAbs(shots[0][0], shots[1][0], rois[1])) * 0.5;
        const plate_zero = meanAbs(shots[0][0], shots[2][0], plate);
        const floor_zero = (meanAbs(shots[0][0], shots[2][0], rois[0]) + meanAbs(shots[0][0], shots[2][0], rois[1])) * 0.5;
        log.debug("checks3d: roughness check: limiter on against off in the same view: plate {d:.3} levels, floor {d:.3}; at amount 0: plate {d:.4}, floor {d:.4}\n", .{ plate_diff, floor_diff, plate_zero, floor_zero });
        if (plate_diff > max_plate_diff) self.fail("the flat plate changes by {d:.3} levels with the limiter on, wanted at most {d:.2}: it blurs where the normal does not vary", .{ plate_diff, max_plate_diff });
        if (floor_diff < min_floor_diff) self.fail("the floor changes by only {d:.3} levels with the limiter on, wanted at least {d:.1}", .{ floor_diff, min_floor_diff });
        if (plate_zero > max_zero_diff or floor_zero > max_zero_diff) self.fail("amount 0 changes the picture (plate {d:.4}, floor {d:.4} levels, wanted at most {d})", .{ plate_zero, floor_zero, max_zero_diff });

        if (!self.failed) log.debug("checks3d: roughness check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    /// The middle of the plate's top face, as seen in the first shot.
    fn plateRoi(self: *Check, w: usize, h: usize) Roi {
        var lo = [2]i32{ 1 << 20, 1 << 20 };
        var hi = [2]i32{ -(1 << 20), -(1 << 20) };
        for ([_][2]f32{ .{ -1.5, -1.25 }, .{ 1.5, -1.25 }, .{ -1.5, 1.25 }, .{ 1.5, 1.25 } }) |c| {
            const clip = self.vp.transform4(Vec3.v(c[0], 0.04, c[1]));
            const p = [2]i32{
                @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(w))),
                @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(h))),
            };
            for (0..2) |a| {
                lo[a] = @min(lo[a], p[a]);
                hi[a] = @max(hi[a], p[a]);
            }
        }
        const mx = @divTrunc(hi[0] - lo[0], 5);
        const my = @divTrunc(hi[1] - lo[1], 5);
        const cl = struct {
            fn f(v: i32, max: usize) usize {
                return @intCast(std.math.clamp(v, 0, @as(i32, @intCast(max))));
            }
        }.f;
        return .{ .x0 = cl(lo[0] + mx, w), .x1 = cl(hi[0] - mx, w), .y0 = cl(lo[1] + my, h), .y1 = cl(hi[1] - my, h) };
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }

    fn seriesPng(s: Series, i: usize) [:0]const u8 {
        const names = comptime common.shotTags(Series, n_frames, dir ++ "roughness_{s}_{d}.png");
        return names[@backingInt(s)][i];
    }
};

const Roi = struct { x0: usize, x1: usize, y0: usize, y1: usize };

/// What a series of shots shows: the mean change of a pixel from frame to frame (levels), the share of the pixels
/// that jump by `pop_levels` or more, and the largest change of the mean of a 16 x 16 block between two frames
/// (levels): averaged over the pairs of frames, and the largest of all.
const Shimmer = struct { mean: f32, pops: f32, block: f32, block_max: f32 };

fn shimmer(series: []const gfx.Rgba, rois: []const Roi) Shimmer {
    var mean: f64 = 0;
    var pops: f64 = 0;
    var block: f64 = 0;
    var block_max: f32 = 0;
    for (0..series.len - 1) |i| {
        var pair: f32 = 0;
        for (rois) |r| {
            mean += meanAbs(series[i], series[i + 1], r);
            pops += popRate(series[i], series[i + 1], r);
            pair = @max(pair, blockStep(series[i], series[i + 1], r));
        }
        block += pair;
        block_max = @max(block_max, pair);
    }
    const n: f64 = @floatFromInt((series.len - 1) * rois.len);
    const pairs: f64 = @floatFromInt(series.len - 1);
    return .{ .mean = @floatCast(mean / n), .pops = @floatCast(pops / n), .block = @floatCast(block / pairs), .block_max = block_max };
}

fn meanAbs(a: gfx.Rgba, b: gfx.Rgba, r: Roi) f32 {
    var sum: f64 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * a.w + x) * 4;
            for (0..3) |ch| sum += @abs(@as(f64, @floatFromInt(a.px[o + ch])) - @as(f64, @floatFromInt(b.px[o + ch])));
        }
    }
    const n = (r.x1 - r.x0) * (r.y1 - r.y0) * 3;
    return if (n == 0) 0 else @floatCast(sum / @as(f64, @floatFromInt(n)));
}

/// The share of the pixels of the region whose brightest channel changes by `pop_levels` or more.
fn popRate(a: gfx.Rgba, b: gfx.Rgba, r: Roi) f64 {
    var n: f64 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * a.w + x) * 4;
            var d: u32 = 0;
            for (0..3) |ch| d = @max(d, @abs(@as(i32, a.px[o + ch]) - @as(i32, b.px[o + ch])));
            if (d >= pop_levels) n += 1;
        }
    }
    return n / @as(f64, @floatFromInt((r.x1 - r.x0) * (r.y1 - r.y0)));
}

/// The largest change of the mean of a 16 x 16 block of the region, in levels.
fn blockStep(a: gfx.Rgba, b: gfx.Rgba, r: Roi) f32 {
    var worst: f32 = 0;
    var by = r.y0;
    while (by + 16 <= r.y1) : (by += 16) {
        var bx = r.x0;
        while (bx + 16 <= r.x1) : (bx += 16) {
            var sa: f64 = 0;
            var sb: f64 = 0;
            for (by..by + 16) |y| for (bx..bx + 16) |x| {
                const o = (y * a.w + x) * 4;
                for (0..3) |ch| {
                    sa += @floatFromInt(a.px[o + ch]);
                    sb += @floatFromInt(b.px[o + ch]);
                }
            };
            worst = @max(worst, @as(f32, @floatCast(@abs(sa - sb) / (256 * 3))));
        }
    }
    return worst;
}

const default_amount = (render3d.render.Settings{}).roughness_limiter_amount;

fn setLimiter(o: struct { gfx: *gfx.Gfx, on: bool, amount: f32 }) void {
    o.gfx.r3d.settings.roughness_limiter = o.on;
    o.gfx.r3d.settings.roughness_limiter_amount = o.amount;
}

/// The camera follows the focus entity: `dx` is how far the focus is from where the series start.
fn place(world: *ecs.World, dx: f32) void {
    const ent = common.byName(world, "focus") orelse return;
    world.get(tr.Transform3D, ent).?.pos = Vec3.v(dx, 0.8, 0);
}
