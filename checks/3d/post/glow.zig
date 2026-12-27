//! Rendered check of glow (`checks3d --check=glow`, and `--run=ref` for its reference shot; both need a window and a GPU).
//! `scenes/glow.scene` is a black world with three emitters: a small cube that emits 20.0 (the dot), a slab that emits
//! 4.0 (over the threshold) and one that emits 0.98 (under it). The glow is read in the `replace` blend mode, where
//! the picture is the glow alone, through a tonemap with an exposure of 1 and no vignette, so that a shot level maps
//! back to a linear value.
//!
//! - Off: with the stage off in the graph, the shot equals the one the default graph (no stage)
//!   takes in the `--run=ref` run, to the byte.
//! - Threshold: the slab under the threshold adds nothing around it or to itself in the default (screen) blend, the one
//!   over it glows.
//! - Dot: the glow of the 20.0 dot, 7 pixels wide, has a peak and a radius within a band around the ones measured
//!   against a reference render of the same scene.
//! - Glint: a 300.0 glint on two pixels splashes almost nothing (the taps are compressed by their luma before the blur).
//! - Moving: the dot moves 1 pixel a frame; the peak and the energy of its glow stay within x1.2 of each other (a
//!   4 tap box downsample gives x1.28).
//! - Order: adding TAA to a graph that has the stage works, and puts the temporal pass before it.
//! - Still: with TAA on and a still camera, the glow does not change from frame to frame.
//! - Sliding: the dot and the slab slide 1.5 pixels a frame, without and with TAA; no 16 x 16 block of the glow
//!   steps by more than a bound, nor changes its step by more than a bound (a flicker, where a smooth motion has
//!   a steady step).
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
const ref_png = dir ++ "glow_ref.png";
const env_off_png = dir ++ "glow_env_off.png";
const stage_off_png = dir ++ "glow_stage_off.png";
const on_png = dir ++ "glow_on.png";
const rep_png = dir ++ "glow_replace.png";

/// The tonemap's exposure: the glow reads back as `hdrOf`.
const exposure: f32 = 1;
/// The dot's position, and the world distance of one pixel at the focus (a 55 degree view 7 m away, 900 pixels high).
const dot_at = Vec3.v(0, 0.8, 0);
const firefly_at = Vec3.v(-1.5, 0.8, 0);
const px_world: f32 = 2 * 7 * 0.52057 / 900.0;

const move_n = 16;
const still_n = 6;
const cam_n = 14;
const cam_dx: f32 = 0.012;

const t_off = 8;
const t_cam0 = t_off + 36;
const t_move = t_cam0 + cam_n + 14;
const t_taa = t_move + move_n + 10;
const t_still = t_taa + 40;
const t_cam = t_still + still_n + 6;
const t_end = t_cam + cam_n + 6;

const Series = enum { move, still, cam0, cam };

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    ref: bool = false,
    vp: m3.Mat4 = m3.Mat4.identity,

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
                    setParam(gx, "materials/tonemap.material", "exposure", exposure);
                    setParam(gx, "materials/tonemap.material", "saturation", 1);
                    setParam(gx, "materials/tonemap.material", "vignette", 0);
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
                self.vp = render3d.render.frame.vp_still;
                setParam(gx, "materials/tonemap.material", "exposure", exposure);
                setParam(gx, "materials/tonemap.material", "saturation", 1);
                setParam(gx, "materials/tonemap.material", "vignette", 0);
                setGlow(.{ .world = world, .on = false, .mode = .screen });
            },
            t_off => gx.requestScreenshot(env_off_png),
            t_off + 1 => {
                setGlow(.{ .world = world, .on = true, .mode = .screen });
                _ = gx.setPassEnabled(.{ .name = "glow", .on = false });
            },
            t_off + 9 => gx.requestScreenshot(stage_off_png),
            t_off + 10 => _ = gx.setPassEnabled(.{ .name = "glow", .on = true }),
            t_off + 18 => gx.requestScreenshot(on_png),
            t_off + 19 => setGlow(.{ .world = world, .on = true, .mode = .replace }),
            t_off + 27 => gx.requestScreenshot(rep_png),
            t_taa + 2 => if (orderProblem(gx)) |why| self.fail("{s}", .{why}) else log.debug("checks3d: glow check: order: after addToGraph(.taa) the temporal pass comes before the glow stage, which reads what it wrote\n", .{}),
            t_taa => {
                gx.addToGraph(.taa) catch |err| self.fail("addToGraph(.taa) on a graph with the glow stage: {s}", .{@errorName(err)});
                gx.setAntialiasing(.taa) catch |err| self.fail("setAntialiasing(.taa): {s}", .{@errorName(err)});
                place(world, "dot", dot_at);
            },
            else => {},
        }
        if (k >= t_move and k < t_move + move_n + 2) {
            const i = k - t_move;
            if (i < move_n) place(world, "dot", dot_at.add(Vec3.v(px_world * @as(f32, @floatFromInt(i)), 0, 0)));
            if (i >= 2) gx.requestScreenshot(Check.seriesPng(.move, i - 2));
        }
        if (k >= t_cam0 and k < t_cam0 + cam_n + 2) {
            const i = k - t_cam0;
            if (i < cam_n) slide(world, cam_dx * @as(f32, @floatFromInt(i + 1)));
            if (i >= 2) gx.requestScreenshot(Check.seriesPng(.cam0, i - 2));
        }
        if (k == t_cam0 + cam_n + 6) slide(world, 0);
        if (k >= t_still and k < t_still + still_n) gx.requestScreenshot(Check.seriesPng(.still, k - t_still));
        if (k >= t_cam and k < t_cam + cam_n + 2) {
            const i = k - t_cam;
            if (i < cam_n) slide(world, cam_dx * @as(f32, @floatFromInt(i + 1)));
            if (i >= 2) gx.requestScreenshot(Check.seriesPng(.cam, i - 2));
        }
        if (k == t_end) return self.evaluate();
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const env_off = gfx.readImageFile(env_off_png) orelse return self.unreadable();
        defer env_off.deinit();
        const stage_off = gfx.readImageFile(stage_off_png) orelse return self.unreadable();
        defer stage_off.deinit();
        const on = gfx.readImageFile(on_png) orelse return self.unreadable();
        defer on.deinit();
        const rep = gfx.readImageFile(rep_png) orelse return self.unreadable();
        defer rep.deinit();

        // Off.
        const d_env = differing(ref, env_off);
        const d_stage = differing(ref, stage_off);
        log.debug("checks3d: glow check: off: {d} bytes differ from the default graph with the Environment off, {d} with the stage off\n", .{ d_env, d_stage });
        if (d_env != 0) self.fail("with the stage switched off the picture differs from the graph without the stage ({d} bytes)", .{d_env});
        if (d_stage != 0) self.fail("with the stage off the picture differs from the graph without the stage ({d} bytes)", .{d_stage});

        // Threshold and replace.
        const dot = pixelOf(self.vp, dot_at, rep);
        const over = pixelOf(self.vp, Vec3.v(3, 0.8, 0), rep);
        const under = pixelOf(self.vp, Vec3.v(-3, 0.8, 0), rep);
        const g_over = regionMax(rep, over, 30);
        const g_under_in = regionMax(rep, under, 40);
        const g_under_near = regionMax(rep, under, 120);
        const lit_under = regionMax(on, under, 30);
        log.debug("checks3d: glow check: threshold: glow of the slab at 4.0: {d:.3} on it and around it; at 0.98: {d:.4} on it, {d:.4} within 120 px of it; the slab itself (blend screen) reads {d:.2}\n", .{ g_over.inside, g_under_in.inside, g_under_near.inside, lit_under.inside });
        if (g_over.inside < 0.2) self.fail("the slab at 4.0 has a glow of {d:.3}, wanted at least 0.2", .{g_over.inside});
        if (g_under_near.inside > 0.004) self.fail("the slab at 0.98, under the threshold of 1, has a glow of {d:.4} around it, wanted none", .{g_under_near.inside});
        if (lit_under.inside < 0.85 * 0.98 or lit_under.inside > 1.02 * 0.98) self.fail("the slab at 0.98 reads {d:.2} with the glow on, wanted 0.98: the blend changed it", .{lit_under.inside});

        // Dot: peak, radius, energy.
        const s = dotStats(rep, dot);
        log.debug("checks3d: glow check: dot at 20.0 (7 pixels wide): peak glow {d:.4}, falls to a tenth at {d} px and to a hundredth at {d} px, energy {d:.1} (value times pixels)\n", .{ s.peak, s.r10, s.r100, s.energy });

        // Karis: a glint of 300.0 on two pixels splashes nothing.
        const fly = pixelOf(self.vp, firefly_at, rep);
        const glint = dotStats(rep, fly);
        log.debug("checks3d: glow check: glint at 300.0 on 2 pixels: peak glow {d:.4}\n", .{glint.peak});
        if (glint.peak > 0.05) self.fail("a glint of 300.0 on two pixels has a glow of {d:.4}, wanted under 0.05: the first downsample is not weighted against fireflies", .{glint.peak});
        // The dot moves a pixel a frame.
        var peaks: [move_n]f32 = undefined;
        var energies: [move_n]f32 = undefined;
        var xs: [move_n]f32 = undefined;
        for (0..move_n) |i| {
            const img = gfx.readImageFile(Check.seriesPng(.move, i)) orelse return self.unreadable();
            defer img.deinit();
            const st = dotStats(img, dot);
            peaks[i] = st.peak;
            energies[i] = st.energy;
            xs[i] = st.cx;
        }
        const peak_ratio = ratio(&peaks);
        const energy_ratio = ratio(&energies);
        log.debug("checks3d: glow check: moving dot (1 px a frame, {d} frames): peak glow {d:.4} to {d:.4} (x{d:.3}), energy {d:.2} to {d:.2} (x{d:.3}), centre moved {d:.2} px in {d} frames\n", .{ move_n, min(&peaks), max(&peaks), peak_ratio, min(&energies), max(&energies), energy_ratio, xs[move_n - 1] - xs[0], move_n - 1 });
        if (peak_ratio > 1.2) self.fail("the peak of the moving dot's glow varies by x{d:.3} between frames, wanted at most x1.2", .{peak_ratio});
        if (energy_ratio > 1.2) self.fail("the energy of the moving dot's glow varies by x{d:.3} between frames, wanted at most x1.2", .{energy_ratio});
        if (s.peak < 0.10 or s.peak > 0.22) self.fail("the dot at 20.0 has a glow of {d:.4} at its peak, wanted 0.10 to 0.22", .{s.peak});
        if (s.r10 < 12 or s.r10 > 35) self.fail("the glow of the dot falls to a tenth at {d} px, wanted 12 to 35", .{s.r10});
        if (@abs((xs[move_n - 1] - xs[0]) - @as(f32, move_n - 1)) > 1.5) self.fail("the dot's glow moved {d:.2} px in {d} frames, wanted {d}: the shots are not of consecutive frames", .{ xs[move_n - 1] - xs[0], move_n - 1, move_n - 1 });

        // Still with TAA.
        var still_change: f32 = 0;
        for (0..still_n - 1) |i| {
            const a = gfx.readImageFile(Check.seriesPng(.still, i)) orelse return self.unreadable();
            defer a.deinit();
            const b = gfx.readImageFile(Check.seriesPng(.still, i + 1)) orelse return self.unreadable();
            defer b.deinit();
            still_change = @max(still_change, meanAbs(a, b));
        }
        log.debug("checks3d: glow check: still camera with TAA: the glow changes by at most {d:.4} levels (mean over the picture) between frames\n", .{still_change});
        if (still_change > 0.05) self.fail("with TAA and a still camera the glow changes by {d:.4} levels between frames, wanted at most 0.05", .{still_change});

        // Moving: second difference of the mean of every 16 x 16 block, without and with TAA.
        const m0 = self.camSeries(.cam0) orelse return self.unreadable();
        const m1 = self.camSeries(.cam) orelse return self.unreadable();
        if (m0.step > 14 or m0.second > 12.5) self.fail("moving objects (without TAA): a 16 x 16 block of the glow steps {d:.2} levels and its step changes by {d:.2} (wanted at most 14 and 12.5)", .{ m0.step, m0.second });
        if (m1.step > 14 or m1.second > 12.5) self.fail("moving objects (with TAA): a 16 x 16 block of the glow steps {d:.2} levels and its step changes by {d:.2} (wanted at most 14 and 12.5)", .{ m1.step, m1.second });
        log.debug("checks3d: glow check: objects moving {d:.1} px a frame: largest 16 x 16 block step {d:.2} levels and second difference {d:.2} without TAA; {d:.2} and {d:.2} with TAA\n", .{ cam_dx / px_world, m0.step, m0.second, m1.step, m1.second });

        if (!self.failed) log.debug("checks3d: glow check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    const Steps = struct { step: f32, second: f32 };

    /// The largest block step and block second difference over a series of shots.
    fn camSeries(self: *Check, series: Series) ?Steps {
        _ = self;
        var imgs: [cam_n]gfx.Rgba = undefined;
        var got: usize = 0;
        defer for (imgs[0..got]) |im| im.deinit();
        for (0..cam_n) |i| {
            imgs[i] = gfx.readImageFile(Check.seriesPng(series, i)) orelse return null;
            got += 1;
        }
        var r = Steps{ .step = 0, .second = 0 };
        var i: usize = 1;
        while (i + 1 < cam_n) : (i += 1) {
            r.second = @max(r.second, blockSecond(imgs[i - 1], imgs[i], imgs[i + 1]));
            r.step = @max(r.step, blockStep(imgs[i], imgs[i + 1]));
        }
        return r;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }

    fn seriesPng(series: Series, i: usize) [:0]const u8 {
        const names = comptime common.shotTags(Series, 40, dir ++ "glow_{s}_{d}.png");
        return names[@backingInt(series)][i];
    }
};

fn ratio(v: []const f32) f32 {
    return max(v) / @max(min(v), 1e-9);
}

fn max(v: []const f32) f32 {
    var m: f32 = 0;
    for (v) |x| m = @max(m, x);
    return m;
}

fn min(v: []const f32) f32 {
    var m: f32 = 1e30;
    for (v) |x| m = @min(m, x);
    return m;
}

/// The HDR value a shot level stands for: the sRGB transfer function and the tonemap's curve undone.
fn hdrOf(level: u8) f32 {
    const c: f32 = @as(f32, @floatFromInt(level)) / 255.0;
    const lin: f32 = if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
    const qa = 2.51 - 2.43 * lin;
    const qb = 0.03 - 0.59 * lin;
    const qc = -0.14 * lin;
    const x = (-qb + @sqrt(@max(qb * qb - 4 * qa * qc, 0))) / (2 * qa);
    return x / exposure;
}

fn at(img: gfx.Rgba, x: i32, y: i32) f32 {
    const xx: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(img.w)) - 1));
    const yy: usize = @intCast(std.math.clamp(y, 0, @as(i32, @intCast(img.h)) - 1));
    return hdrOf(img.px[(yy * img.w + xx) * 4 + 1]);
}

const Region = struct { inside: f32 };

/// The largest value within `r` px of `c`.
fn regionMax(img: gfx.Rgba, c: [2]i32, r: i32) Region {
    var inside: f32 = 0;
    var y = c[1] - r;
    while (y <= c[1] + r) : (y += 1) {
        var x = c[0] - r;
        while (x <= c[0] + r) : (x += 1) inside = @max(inside, at(img, x, y));
    }
    return .{ .inside = inside };
}

const DotStats = struct { peak: f32, energy: f32, cx: f32, r10: i32, r100: i32 };

/// The glow of the dot within 90 px: the peak, the sum, the centre of mass along x, and the distances along its row at
/// which the value falls below a tenth and a hundredth of the peak.
fn dotStats(img: gfx.Rgba, c: [2]i32) DotStats {
    var s = DotStats{ .peak = 0, .energy = 0, .cx = 0, .r10 = 0, .r100 = 0 };
    var py: i32 = c[1];
    var y = c[1] - 90;
    while (y <= c[1] + 90) : (y += 1) {
        var x = c[0] - 90;
        while (x <= c[0] + 90) : (x += 1) {
            const v = at(img, x, y);
            s.energy += v;
            s.cx += v * @as(f32, @floatFromInt(x));
            if (v > s.peak) {
                s.peak = v;
                py = y;
            }
        }
    }
    s.cx = s.cx / @max(s.energy, 1e-9);
    var r: i32 = 0;
    while (r < 250) : (r += 1) {
        const v = at(img, c[0] + r, py);
        if (v >= 0.1 * s.peak) s.r10 = r;
        if (v >= 0.01 * s.peak) s.r100 = r;
    }
    return s;
}

fn pixelOf(vp: m3.Mat4, p: Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(p);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

fn differing(a: gfx.Rgba, b: gfx.Rgba) usize {
    if (a.w != b.w or a.h != b.h) return a.px.len;
    var n: usize = 0;
    for (a.px, b.px) |x, y| {
        if (x != y) n += 1;
    }
    return n;
}

/// The mean absolute change of the HDR value over the picture, in levels of the shot.
fn meanAbs(a: gfx.Rgba, b: gfx.Rgba) f32 {
    var sum: f64 = 0;
    var o: usize = 1;
    while (o < a.px.len) : (o += 4) sum += @abs(@as(f64, @floatFromInt(a.px[o])) - @as(f64, @floatFromInt(b.px[o])));
    return @floatCast(sum / @as(f64, @floatFromInt(a.px.len / 4)));
}

/// The mean of the green level of a 16 x 16 block.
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

/// The largest `|m(t+1) - 2 m(t) + m(t-1)|` of the mean of a 16 x 16 block: how much a block's change from frame to
/// frame itself changes, which a halo that moves smoothly keeps small and a flicker does not.
fn blockSecond(a: gfx.Rgba, b: gfx.Rgba, c: gfx.Rgba) f32 {
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + 16 <= a.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= a.w) : (bx += 16) worst = @max(worst, @abs(blockMean(a, bx, by) - 2 * blockMean(b, bx, by) + blockMean(c, bx, by)));
    }
    return worst;
}

/// Null when the graph has a temporal pass, then the glow stage that reads its target, then the tonemap that reads the glow.
fn orderProblem(gx: *gfx.Gfx) ?[]const u8 {
    const h = gx.graphHost() orelse return "no graph";
    const passes = h.parsed.graph.passes;
    var taa_i: ?usize = null;
    var glow_i: ?usize = null;
    for (passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, "taa")) taa_i = i;
        if (p.kind == .scene3d and p.kind.scene3d.stage == .glow) glow_i = i;
    }
    const ti = taa_i orelse return "addToGraph(.taa) did not add a pass called taa";
    const gi = glow_i orelse return "the graph lost its glow stage";
    if (ti > gi) return "the temporal pass is after the glow stage";
    if (!std.mem.eql(u8, passes[gi].kind.scene3d.reads[0], passes[ti].kind.fullscreen.target)) return "the glow stage does not read what the temporal pass wrote";
    for (passes) |p| if (p.kind == .fullscreen) for (p.kind.fullscreen.inputs) |inp| {
        if (std.mem.eql(u8, inp.slot, "hdr") and !std.mem.eql(u8, inp.target, passes[gi].kind.scene3d.color)) return "the tonemap does not read what the glow stage wrote";
    };
    return null;
}

fn setGlow(o: struct { world: *ecs.World, on: bool, mode: render3d.environment.GlowBlend }) void {
    const gx = gfx.Gfx.of(o.world).?;
    const ent = common.byName(o.world, "environment") orelse return;
    if (o.world.get(render3d.Environment, ent)) |env| env.glow_blend_mode = o.mode;
    if (gx.stageEnabled(.glow) != o.on) gx.setStage(.{ .s = .glow, .on = o.on }) catch |err| if (err != error.Unavailable) @panic(@errorName(err));
}

fn setSsao(o: struct { gfx: *gfx.Gfx, on: bool }) void {
    const gx = o.gfx;
    for ([_][]const u8{ "ssao_depth", "ssao", "ssao_blur" }) |name| _ = gx.setPassEnabled(.{ .name = name, .on = o.on });
}

fn setParam(gx: *gfx.Gfx, material: []const u8, field: []const u8, v: f32) void {
    const h = gx.graphHost() orelse return;
    _ = e.rendergraph.host.setMaterialParam(h, material, field, &.{v});
}

/// The dot and the slab that emits 4.0, `dx` metres to the right of where they start: a constant speed on the screen.
fn slide(world: *ecs.World, dx: f32) void {
    place(world, "dot", dot_at.add(Vec3.v(dx, 0, 0)));
    place(world, "over", Vec3.v(3 + dx, 0.8, 0));
}

fn place(world: *ecs.World, name: []const u8, p: Vec3) void {
    const ent = common.byName(world, name) orelse return;
    world.get(tr.Transform3D, ent).?.pos = p;
}
