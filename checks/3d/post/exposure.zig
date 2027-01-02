//! Rendered check of exposure, auto exposure and the tonemap curves (`checks3d --check=exposure`, and `--run=ref` for its
//! reference shot; both need a window and a GPU). `scenes/exposure.scene` is a black world with two big emissive walls: a
//! dark one (0.05) in front of the camera and a bright one (0.8) at its left. The orbit camera turns on the spot, so a
//! turn of 90 degrees takes the view from one wall to the other.
//!
//! - Off: with the stage in the graph and a camera that has the default exposure, or with the stage off and a camera that
//!   asks for auto exposure, the shot equals the one of the default graph (no stage) in the `--run=ref` run, to the byte.
//! - Multiplier: a camera multiplier of 2 and of 0.5 scale the wall's value by 2 and by 0.5.
//! - Curves: each tonemap curve (and white point) shows the value a reference implementation of the curve gives for a grey
//!   of 0.05 to 4, within 2 levels of the shot.
//! - Auto exposure: the wall at 0.05 and the one at 0.8 both settle to the same display value (`scale`, as read through the tonemap
//!   exposure); the first frame is already settled; a turn from the dark wall to the bright one starts bright and falls
//!   back smoothly (no reversal, no step beyond a bound, the way a cut would be) and the turn back does the same upward;
//!   a still camera does not change from frame to frame, without and with TAA.
//!
//! The tonemap runs the linear curve at an exposure of `texp`, saturation 1 and no vignette, so a shot level maps back to
//! the value the camera's exposure gave. The mean level of every frame and the largest 16 x 16 block step are written to
//! `zig-out/exposure_curve.csv`, for comparing with another renderer's adaptation.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;

const dir = "zig-out/";
const ref_png = dir ++ "exposure_ref.png";
const env_off_png = dir ++ "exposure_default.png";
const stage_off_png = dir ++ "exposure_stage_off.png";
const m2_png = dir ++ "exposure_m2.png";
const m05_png = dir ++ "exposure_m05.png";
const csv_path = dir ++ "exposure_curve.csv";

/// The tonemap's exposure for the auto exposure series.
const texp: f32 = 0.15;
const dark_e: f32 = 0.05;
const bright_e: f32 = 0.8;
const speed: f32 = 2;
const scale: f32 = 0.4;

const turn_n = 12;
const hold_n = 150;
const series_n = turn_n + hold_n;
const still_n = 40;

const Curve = struct { name: []const u8, index: f32, white: f32, which: render3d.environment.Tonemap };
const curves = [_]Curve{
    .{ .name = "aces_fit", .index = 0, .white = 0, .which = .aces_fit },
    .{ .name = "linear", .index = 1, .white = 0, .which = .linear },
    .{ .name = "reinhard", .index = 2, .white = 4, .which = .reinhard },
    .{ .name = "filmic", .index = 3, .white = 1, .which = .filmic },
    .{ .name = "aces", .index = 4, .white = 1, .which = .aces },
    .{ .name = "agx", .index = 5, .white = 0, .which = .agx },
};
const inputs = [_]f32{ 0.05, 0.18, 0.5, 1.0, 4.0 };

const t_off = 8;
const t_mult = t_off + 32;
const t_curves = t_mult + 20;
const t_auto = t_curves + curves.len * inputs.len * 3 + 6;
const t_still = t_auto + 2;
const t_up = t_still + still_n + 20;
const t_down = t_up + series_n + 10;
const t_taa = t_down + series_n + 10;
const t_taa_still = t_taa + 40;
const t_end = t_taa_still + still_n + 6;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    ref: bool = false,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.ref = std.mem.eql(u8, run, "ref");
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (self.ref) {
            switch (k) {
                0 => {
                    setSsao(.{ .gfx = gx, .on = false });
                    setTonemap(gx, 1, 1, 0);
                    face(world, 0);
                },
                8 => gx.requestScreenshot(ref_png),
                16 => return 0,
                else => {},
            }
            return null;
        }
        switch (k) {
            0 => {
                setSsao(.{ .gfx = gx, .on = false });
                setTonemap(gx, 1, 1, 0);
                setCurve(world, .aces_fit, 0);
                face(world, 0);
                setCamera(world, .{});
            },
            t_off => gx.requestScreenshot(env_off_png),
            t_off + 1 => {
                setCamera(world, .{ .auto = true });
                _ = gx.setPassEnabled(.{ .name = "exposure", .on = false });
            },
            t_off + 9 => gx.requestScreenshot(stage_off_png),
            t_off + 10 => {
                _ = gx.setPassEnabled(.{ .name = "exposure", .on = true });
                setCamera(world, .{ .multiplier = 2 });
            },
            t_off + 18 => gx.requestScreenshot(m2_png),
            t_off + 19 => setCamera(world, .{ .multiplier = 0.5 }),
            t_off + 27 => gx.requestScreenshot(m05_png),
            t_mult => {
                setCamera(world, .{});
                face(world, 90);
            },
            t_auto => {
                setTonemap(gx, texp, 1, 0);
                setCurve(world, .linear, 0);
                face(world, 0);
                setCamera(world, .{ .auto = true, .speed = speed, .scale = scale });
            },
            t_taa => {
                gx.addToGraph(.taa) catch |err| self.fail("addToGraph(.taa) on a graph with the exposure stage: {s}", .{@errorName(err)});
                gx.setAntialiasing(.taa) catch |err| self.fail("setAntialiasing(.taa): {s}", .{@errorName(err)});
                face(world, 0);
            },
            t_taa + 2 => if (orderProblem(gx)) |why| self.fail("{s}", .{why}) else log.debug("checks3d: exposure check: order: after addToGraph(.taa) the temporal pass comes before the exposure stage, which reads what it wrote\n", .{}),
            else => {},
        }
        if (k >= t_curves and k < t_curves + curves.len * inputs.len * 3) {
            const i = (k - t_curves) / 3;
            const phase = (k - t_curves) % 3;
            const c = i / inputs.len;
            const j = i % inputs.len;
            if (phase == 0) {
                setTonemap(gx, inputs[j] / bright_e, 1, 0);
                setCurve(world, curves[c].which, curves[c].white);
                face(world, 90);
            }
            if (phase == 2) gx.requestScreenshot(Check.curveName(c, j));
        }
        // The auto exposure series: the turn to the bright wall (kind 1), and back (kind 2).
        if (k >= t_still and k < t_still + still_n) gx.requestScreenshot(Check.seriesName(0, k - t_still));
        if (k >= t_up and k < t_up + series_n) {
            const i = k - t_up;
            if (i <= turn_n) face(world, 90 * @as(f32, @floatFromInt(i)) / turn_n);
            gx.requestScreenshot(Check.seriesName(1, i));
        }
        if (k >= t_down and k < t_down + series_n) {
            const i = k - t_down;
            if (i <= turn_n) face(world, 90 - 90 * @as(f32, @floatFromInt(i)) / turn_n);
            gx.requestScreenshot(Check.seriesName(2, i));
        }
        if (k >= t_taa_still and k < t_taa_still + still_n) gx.requestScreenshot(Check.seriesName(3, k - t_taa_still));
        if (k == t_end) return self.evaluate();
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }

    fn evaluate(self: *Check) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const def = gfx.readImageFile(env_off_png) orelse return self.unreadable();
        defer def.deinit();
        const soff = gfx.readImageFile(stage_off_png) orelse return self.unreadable();
        defer soff.deinit();
        const m2 = gfx.readImageFile(m2_png) orelse return self.unreadable();
        defer m2.deinit();
        const m05 = gfx.readImageFile(m05_png) orelse return self.unreadable();
        defer m05.deinit();

        // Off.
        const d_def = differing(ref, def);
        const d_off = differing(ref, soff);
        log.debug("checks3d: exposure check: off: {d} bytes differ from the default graph with the default camera exposure, {d} with the stage off\n", .{ d_def, d_off });
        if (d_def != 0) self.fail("with the default camera exposure the picture differs from the graph without the stage ({d} bytes)", .{d_def});
        if (d_off != 0) self.fail("with the stage off the picture differs from the graph without the stage ({d} bytes)", .{d_off});

        // Multiplier: the dark wall (0.05) at an exposure of 1 reads 0.05.
        const base = centre(ref);
        const v2 = centre(m2);
        const v05 = centre(m05);
        log.debug("checks3d: exposure check: multiplier: the wall reads {d:.4} at 1 (wanted {d:.4}), {d:.4} at 2 (x{d:.3}), {d:.4} at 0.5 (x{d:.3})\n", .{ base, dark_e, v2, v2 / base, v05, v05 / base });
        if (@abs(base - dark_e) > 0.06 * dark_e) self.fail("the wall of {d} reads {d:.4} with no exposure", .{ dark_e, base });
        if (@abs(v2 / base - 2) > 0.1) self.fail("a camera multiplier of 2 scales the wall by x{d:.3}", .{v2 / base});
        if (@abs(v05 / base - 0.5) > 0.05) self.fail("a camera multiplier of 0.5 scales the wall by x{d:.3}", .{v05 / base});

        // Curves.
        for (curves, 0..) |cv, c| {
            var worst: i32 = 0;
            var line: [160]u8 = undefined;
            var n: usize = 0;
            for (inputs, 0..) |x, j| {
                const img = gfx.readImageFile(Check.curveName(c, j)) orelse return self.unreadable();
                defer img.deinit();
                const got = centreLevel(img);
                const want = referenceLevel(cv, x);
                worst = @max(worst, @as(i32, @intCast(@abs(@as(i32, got) - @as(i32, want)))));
                const t = std.mem.print(line[n..], "{d} ", .{got}) catch break;
                n += t.len;
            }
            log.debug("checks3d: exposure check: curve {s} (white {d}): levels at 0.05 0.18 0.5 1 4: {s}(worst {d} off the reference)\n", .{ cv.name, cv.white, line[0..n], worst });
            if (worst > 2) self.fail("the {s} curve is {d} levels off its reference", .{ cv.name, worst });
        }

        // Auto exposure series.
        var up: [series_n]Frame = undefined;
        var down: [series_n]Frame = undefined;
        var still: [still_n]Frame = undefined;
        var taa: [still_n]Frame = undefined;
        if (!loadSeries(1, &up) or !loadSeries(2, &down) or !loadSeries(0, &still) or !loadSeries(3, &taa)) return self.unreadable();
        self.writeCsv(&still, &up, &down);

        const want = scale;
        const first = linOf(still[0].mean);
        log.debug("checks3d: exposure check: start: the first frame of the dark wall reads {d:.4} (settled {d:.4}, wanted {d:.4}: a start is already settled)\n", .{ first, linOf(still[still_n - 1].mean), want });
        if (@abs(first - want) > 0.08 * want) self.fail("the dark wall reads {d:.4} in the first frame of auto exposure, wanted {d:.4}", .{ first, want });

        var still_change: f32 = 0;
        for (1..still_n) |i| still_change = @max(still_change, @abs(still[i].mean - still[i - 1].mean));
        var block_change: f32 = 0;
        for (1..still_n) |i| block_change = @max(block_change, still[i].block_prev);
        log.debug("checks3d: exposure check: still camera: the mean level changes by at most {d:.3} and a 16 x 16 block by at most {d:.3} levels between {d} frames\n", .{ still_change, block_change, still_n });
        if (still_change > 0.05 or block_change > 0.5) self.fail("a still camera's auto exposure changes the picture ({d:.3} levels mean, {d:.3} block)", .{ still_change, block_change });
        var taa_change: f32 = 0;
        for (1..still_n) |i| taa_change = @max(taa_change, taa[i].block_prev);
        log.debug("checks3d: exposure check: still camera with TAA: a 16 x 16 block changes by at most {d:.3} levels\n", .{taa_change});
        if (taa_change > 0.5) self.fail("with TAA and a still camera auto exposure changes the picture by {d:.3} levels", .{taa_change});

        self.series(.{ .name = "to the bright wall", .f = &up, .falling = true, .want = want });
        self.series(.{ .name = "back to the dark wall", .f = &down, .falling = false, .want = want });

        if (!self.failed) log.debug("checks3d: exposure check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    /// The numbers of one turn: where it starts, how it settles, how smooth it is.
    fn series(self: *Check, o: struct { name: []const u8, f: *const [series_n]Frame, falling: bool, want: f32 }) void {
        const a = turn_n + 2;
        const final = linOf(mean(o.f[series_n - 10 ..]));
        var peak = linOf(o.f[a].mean);
        var t_half: usize = 0;
        var t90: usize = 0;
        var mstep: f32 = 0;
        var second: f32 = 0;
        var block: f32 = 0;
        var reversal: f32 = 0;
        for (a..series_n) |i| {
            const v = linOf(o.f[i].mean);
            if (o.falling) peak = @max(peak, v) else peak = @min(peak, v);
            const half = (peak + final) / 2;
            const reached = if (o.falling) v <= half else v >= half;
            if (t_half == 0 and reached) t_half = i - turn_n;
            if (@abs(v - final) > 0.1 * final) t90 = i - turn_n + 1;
            if (i + 1 < series_n) {
                const d = o.f[i + 1].mean - o.f[i].mean;
                mstep = @max(mstep, @abs(d));
                reversal = @max(reversal, if (o.falling) d else -d);
                block = @max(block, o.f[i + 1].block_prev);
            }
            if (i >= a + 1 and i + 1 < series_n) second = @max(second, @abs(o.f[i + 1].mean - 2 * o.f[i].mean + o.f[i - 1].mean));
        }
        var lo: f32 = 255;
        var hi: f32 = 0;
        for (o.f[series_n - 30 ..]) |fr| {
            lo = @min(lo, fr.mean);
            hi = @max(hi, fr.mean);
        }
        log.debug("checks3d: exposure check: {s}: the turn ends reading {d:.4}, falls (or rises) halfway in {d} frames and within 10 % of {d:.4} in {d} frames; mean step at most {d:.2} levels, second difference {d:.2}, 16 x 16 block step {d:.2}, largest reversal {d:.2}, last 30 frames within {d:.2} levels\n", .{ o.name, linOf(o.f[a].mean), t_half, final, t90, mstep, second, block, reversal, hi - lo });
        if (@abs(final - o.want) > 0.06 * o.want) self.fail("{s}: settles at {d:.4}, wanted {d:.4}", .{ o.name, final, o.want });
        if (o.falling and linOf(o.f[a].mean) < 1.5 * o.want) self.fail("{s}: the frame after the turn reads {d:.4}, wanted at least {d:.4} (the exposure adapts, it does not jump)", .{ o.name, linOf(o.f[a].mean), 1.5 * o.want });
        if (t90 < 25 or t90 > 140) self.fail("{s}: settles within 10 % in {d} frames, wanted 25 to 140", .{ o.name, t90 });
        if (reversal > 1.0) self.fail("{s}: the mean level moves the wrong way by {d:.2} levels in a frame (hunting)", .{ o.name, reversal });
        if (hi - lo > 1.5) self.fail("{s}: the last 30 frames vary by {d:.2} levels", .{ o.name, hi - lo });
        if (mstep > 14 or block > 14) self.fail("{s}: a frame steps by {d:.2} levels (mean) and {d:.2} (a 16 x 16 block), wanted at most 14", .{ o.name, mstep, block });
        if (second > 6) self.fail("{s}: the step changes by {d:.2} levels from one frame to the next (wanted at most 6)", .{ o.name, second });
    }

    fn writeCsv(self: *Check, still: []const Frame, up: []const Frame, down: []const Frame) void {
        _ = self;
        var buf: [96 * 1024]u8 = undefined;
        var n: usize = 0;
        n += (std.mem.print(buf[n..], "series,frame,mean_level,block_step\n", .{}) catch return).len;
        const sets = [_]struct { name: []const u8, f: []const Frame }{ .{ .name = "still", .f = still }, .{ .name = "up", .f = up }, .{ .name = "down", .f = down } };
        for (sets) |s| for (s.f, 0..) |fr, i| {
            n += (std.mem.print(buf[n..], "{s},{d},{d:.3},{d:.3}\n", .{ s.name, i, fr.mean, fr.block_prev }) catch break).len;
        };
        if (!e.fileio.writeFile(csv_path, buf[0..n])) log.debug("checks3d: cannot write {s}\n", .{csv_path});
    }

    fn seriesName(kind: u8, i: usize) [:0]const u8 {
        const names = comptime common.shotRows(4, series_n + 2 * still_n, dir ++ "exposure_s{d}_{d}.png");
        return names[kind][i];
    }

    fn curveName(c: usize, i: usize) [:0]const u8 {
        const names = comptime common.shotRows(curves.len, inputs.len, dir ++ "exposure_c{d}_{d}.png");
        return names[c][i];
    }
};

/// What a frame of a series reads: the mean of the green level over the picture, and the largest change of the mean of
/// a 16 x 16 block since the frame before it.
const Frame = struct { mean: f32, block_prev: f32 };

fn loadSeries(kind: u8, out: []Frame) bool {
    var prev: ?gfx.Rgba = null;
    defer if (prev) |p| p.deinit();
    for (out, 0..) |*fr, i| {
        const img = gfx.readImageFile(Check.seriesName(kind, i)) orelse return false;
        fr.mean = meanLevel(img);
        fr.block_prev = if (prev) |p| blockStep(p, img) else 0;
        if (prev) |p| p.deinit();
        prev = img;
    }
    return true;
}

fn mean(f: []const Frame) f32 {
    var s: f32 = 0;
    for (f) |x| s += x.mean;
    return s / @as(f32, @floatFromInt(f.len));
}

/// The linear value a shot level stands for (the linear curve at the tonemap exposure `texp`, undone).
fn linOf(level: f32) f32 {
    const c = level / 255.0;
    const lin: f32 = if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
    return lin / texp;
}

fn centreLevel(img: gfx.Rgba) u8 {
    return img.px[((img.h / 2) * img.w + img.w / 2) * 4 + 1];
}

/// The value at the middle of a shot taken at the tonemap exposure of 1 with the linear curve (the shot is of the wall).
fn centre(img: gfx.Rgba) f32 {
    const c: f32 = @as(f32, @floatFromInt(centreLevel(img))) / 255.0;
    // The default tonemap curve (the fit of ACES) is what the shot has: undo it.
    const lin: f32 = if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
    const qa = 2.51 - 2.43 * lin;
    const qb = 0.03 - 0.59 * lin;
    const qc = -0.14 * lin;
    return (-qb + @sqrt(@max(qb * qb - 4 * qa * qc, 0))) / (2 * qa);
}

/// The mean of the green level over the picture without the rows the HUD text is in.
fn meanLevel(img: gfx.Rgba) f32 {
    var sum: f64 = 0;
    var n: f64 = 0;
    for (@min(150, img.h / 4)..img.h - @min(150, img.h / 4)) |y| for (0..img.w) |x| {
        sum += @floatFromInt(img.px[(y * img.w + x) * 4 + 1]);
        n += 1;
    };
    return @floatCast(sum / n);
}

fn differing(a: gfx.Rgba, b: gfx.Rgba) usize {
    if (a.w != b.w or a.h != b.h) return a.px.len;
    var n: usize = 0;
    for (a.px, b.px) |x, y| {
        if (x != y) n += 1;
    }
    return n;
}

fn blockMean(img: gfx.Rgba, bx: usize, by: usize) f32 {
    var sum: f32 = 0;
    for (by..by + 16) |y| for (bx..bx + 16) |x| {
        sum += @floatFromInt(img.px[(y * img.w + x) * 4 + 1]);
    };
    return sum / 256;
}

fn blockStep(a: gfx.Rgba, b: gfx.Rgba) f32 {
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + 16 <= a.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= a.w) : (bx += 16) worst = @max(worst, @abs(blockMean(a, bx, by) - blockMean(b, bx, by)));
    }
    return worst;
}

// ------------------------------------------------------------------------------ the curves, as a reference

fn srgbLevel(v: f64) u8 {
    const c = std.math.clamp(v, 0, 1);
    const s = if (c <= 0.0031308) c * 12.92 else 1.055 * std.math.pow(f64, c, 1.0 / 2.4) - 0.055;
    return @intFromFloat(@round(s * 255.0));
}

fn referenceLevel(cv: Curve, x: f32) u8 {
    const v: f64 = x;
    const out: f64 = switch (@as(u32, @intFromFloat(cv.index))) {
        0 => std.math.clamp((v * (2.51 * v + 0.03)) / (v * (2.43 * v + 0.59) + 0.14), 0, 1),
        1 => v,
        2 => blk: {
            const w = @max(cv.white, 1);
            break :blk v * (1 + v / (w * w)) / (1 + v);
        },
        3 => blk: {
            const w = @max(cv.white, 1);
            break :blk hable(v) / hable(w);
        },
        4 => blk: {
            const w = @max(cv.white, 1);
            break :blk acesGreen(v) / acesRrt(w * 1.8);
        },
        else => agxGreen(v, if (cv.white > 0) @max(cv.white, 2) else 16.29),
    };
    return srgbLevel(out);
}

fn hable(x: f64) f64 {
    const a = 0.88;
    const b = 0.6;
    const c = 0.1;
    const d = 0.2;
    const ee = 0.01;
    const f = 0.3;
    return ((x * (a * x + c * b) + d * ee) / (x * (a * x + b) + d * f)) - ee / f;
}

fn acesRrt(v: f64) f64 {
    return (v * (v + 0.0245786) - 0.000090537) / (v * (0.983729 * v + 0.432951) + 0.238081);
}

/// The green of a grey `x` through the reference rendering and output transform (the rows of the matrices sum for a grey).
fn acesGreen(x: f64) f64 {
    // Grey in: every channel of the transformed input is x times a row sum of the input matrix, scaled by 1.8.
    const r = x * 1.8 * (0.59719 + 0.35458 + 0.04823);
    const g = x * 1.8 * (0.07600 + 0.90834 + 0.01566);
    const b = x * 1.8 * (0.02840 + 0.13383 + 0.83777);
    const rr = acesRrt(r);
    const rg = acesRrt(g);
    const rb = acesRrt(b);
    return rr * -0.10208 + rg * 1.10813 + rb * -0.00605;
}

fn agxGreen(x: f64, white: f64) f64 {
    // The inset matrix on a grey, then the curve per channel, the outset matrix on the result.
    const ins = [3][3]f64{
        .{ 0.544814746488245, 0.373787398372697, 0.0813978551390581 },
        .{ 0.140416948464053, 0.754137554567394, 0.105445496968552 },
        .{ 0.0888104196149096, 0.178871756420858, 0.732317823964232 },
    };
    const outs = [3][3]f64{
        .{ 1.96488741169489, -0.855988495690215, -0.108898916004672 },
        .{ -0.299313364904742, 1.32639796461980, -0.0270845997150571 },
        .{ -0.164352742528393, -0.238183969428088, 1.40253671195648 },
    };
    var c: [3]f64 = undefined;
    for (0..3) |i| c[i] = awp(x * (ins[i][0] + ins[i][1] + ins[i][2]), 1.25, white);
    for (&c) |*v| v.* = @min(v.*, 1);
    return outs[1][0] * c[0] + outs[1][1] * c[1] + outs[1][2] * c[2];
}

fn awp(x: f64, contrast: f64, white: f64) f64 {
    const cross = 0.18;
    const shoulder_max = 1.0 - cross;
    const toe_a = (1.0 / cross - 1.0) * std.math.pow(f64, cross, contrast);
    const denom = std.math.pow(f64, cross, contrast) + toe_a;
    const slope = contrast * std.math.pow(f64, cross, contrast - 1.0) * toe_a / (denom * denom);
    const w = ((white - cross) * (white - cross) / shoulder_max) * slope;
    if (x < cross) {
        const t = std.math.pow(f64, @max(x, 0), contrast);
        return t / (t + toe_a);
    }
    const s = x - cross;
    const ss = slope * s;
    return ss * (1 + s / w) / (1 + ss / shoulder_max) + cross;
}

// ------------------------------------------------------------------------------ the scene

/// Null when the graph has a temporal pass, then the exposure stage that reads its target, then the tonemap that reads it.
fn orderProblem(gx: *gfx.Gfx) ?[]const u8 {
    const h = gx.graphHost() orelse return "no graph";
    const passes = h.parsed.graph.passes;
    var taa_i: ?usize = null;
    var ex_i: ?usize = null;
    for (passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, "taa")) taa_i = i;
        if (p.kind == .scene3d and p.kind.scene3d.stage == .exposure) ex_i = i;
    }
    const ti = taa_i orelse return "addToGraph(.taa) did not add a pass called taa";
    const xi = ex_i orelse return "the graph lost its exposure stage";
    if (ti > xi) return "the temporal pass is after the exposure stage";
    if (!std.mem.eql(u8, passes[xi].kind.scene3d.reads[0], passes[ti].kind.fullscreen.target)) return "the exposure stage does not read what the temporal pass wrote";
    for (passes) |p| if (p.kind == .fullscreen) for (p.kind.fullscreen.inputs) |inp| {
        if (std.mem.eql(u8, inp.slot, "hdr") and !std.mem.eql(u8, inp.target, passes[xi].kind.scene3d.color)) return "the tonemap does not read what the exposure stage wrote";
    };
    return null;
}

fn setCamera(world: *ecs.World, x: e.camera3d.Exposure) void {
    const ent = common.byName(world, "orbit camera") orelse return;
    if (world.get(e.camera3d.Camera3D, ent)) |cam| cam.exposure = x;
}

/// Turns the orbit camera to `deg` degrees from the dark wall toward the bright one.
fn face(world: *ecs.World, deg: f32) void {
    const ent = common.byName(world, "orbit camera") orelse return;
    if (world.get(e.camera3d.CameraSwingArm3D, ent)) |o| o.yaw = std.math.degreesToRadians(deg);
}

fn setSsao(o: struct { gfx: *gfx.Gfx, on: bool }) void {
    const gx = o.gfx;
    for ([_][]const u8{ "ssao", "ssao_blur" }) |name| _ = gx.setPassEnabled(.{ .name = name, .on = o.on });
}

fn setParam(gx: *gfx.Gfx, field: []const u8, v: f32) void {
    const h = gx.graphHost() orelse return;
    _ = h.setMaterialParam(.{ .material = "materials/tonemap.material", .field = field, .vals = &.{v} });
}

fn setCurve(world: *ecs.World, which: render3d.environment.Tonemap, white: f32) void {
    const ent = common.byName(world, "environment") orelse return;
    if (world.get(render3d.Environment, ent)) |env| {
        env.tonemap = which;
        env.tonemap_white = white;
    }
}

fn setTonemap(gx: *gfx.Gfx, exposure: f32, saturation: f32, vignette: f32) void {
    setParam(gx, "exposure", exposure);
    setParam(gx, "saturation", saturation);
    setParam(gx, "vignette", vignette);
}
