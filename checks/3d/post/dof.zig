//! Rendered check of depth of field (`checks3d --check=dof`, and `--run=ref` for its reference shot; both need a window and a GPU).
//! `scenes/dof.scene` is a black world seen from 7 m with emissive slabs at known distances, each as many pixels wide as a
//! number below says (a 1600 x 900 shot, 55 degrees): a slab of 1.0 at 20 m, at 6 m and at 12.5 m (beyond, inside and
//! half way through the far transition of 10 m + 5 m); a slab of 1.0 at 1 m over one of 0.1 at 6 m (the near blur, 2 m
//! - 1 m); a dark slab (0.1) at 6 m in front of a bright wall (1.0) at 25 m and a bright one in front of a dark wall
//! (0.1), for what bleeds over what at a depth edge; a 3 pixel wide firefly of 20 at 20 m. The shots go through a tonemap
//! with an exposure of 1 and no vignette, so that a level maps back to a linear value.
//!
//! - Off: with the camera's blur off, or the stage off in the graph, the shot equals the one the default graph (no stage)
//!   takes in the `--run=ref` run, to the byte.
//! - Far: the slab beyond the far distance is blurred (its edge spreads over many pixels), the one inside the focus range is
//!   as sharp as without the stage, the one in the transition is in between.
//! - Near: the near slab is blurred and its silhouette is smooth, with no ring and no hard step where it meets the sharp wall.
//! - Bleed: a sharp slab does not spread over the blurred wall behind it, and the blurred wall does not seep into the
//!   slab (both ways, at 2 to 12 pixels from the edge).
//! - Shape and quality: box, hexagon and circle, and the four qualities, blur the far slab alike (within a bound).
//! - Prepass: with the ambient occlusion passes off, the stage is the only reader of the scene depth that the depth prepass
//!   starts and the opaque pass resolves. Switching the prepass off, then moving the camera, leaves it running (the editor's
//!   box would show it on) and the picture equals the one with the prepass on, to the byte; a prepass that stopped would
//!   leave the scene depth of the camera's old place under the opaque pass.
//! - Order: adding TAA to a graph that has the stage puts the temporal pass before it; the blur holds with TAA, with a
//!   render scale below 1 and with FSR2.
//! - Series: the camera slides 1.2 px a frame at the focus while the far distance falls 0.3 m a frame, without and
//!   with TAA, with and without the blur; no 16 x 16 block steps by more than a bound, nor changes its step by more than
//!   a bound (a flicker, where a smooth change has a steady step); the blur does not add more than a bound to the numbers
//!   of the same motion without it.
//! - Firefly: a 3 pixel wide point of 20 at 20 m that moves 0.37 pixels a frame keeps its blurred peak and energy within a
//!   bound of each other.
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
const ref_png = dir ++ "dof_ref.png";

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Dof = e.camera3d.DepthOfField;

const occlusion = [_][]const u8{ "ssao", "ssao_blur" };
const prepass_dx: f32 = 0.6;

/// The default settings with both sides on: far from 10 m over 5, near from 2 m over 1, amount 0.1, hexagon, quality low.
const defaults: Dof = .{ .far = true, .near = true };

/// A state the check shoots: a name, and what the camera and the graph do in it.
const Shot = struct {
    name: []const u8,
    dof: ?Dof,
    stage: bool = true,
};

fn withQ(q: e.camera3d.BokehQuality, shape: e.camera3d.BokehShape) Dof {
    var d = defaults;
    d.quality = q;
    d.shape = shape;
    return d;
}

const shots = [_]Shot{
    .{ .name = "cam_off", .dof = null },
    .{ .name = "stage_off", .dof = defaults, .stage = false },
    .{ .name = "q_low", .dof = withQ(.low, .hexagon) },
    .{ .name = "q_very_low", .dof = withQ(.very_low, .hexagon) },
    .{ .name = "q_medium", .dof = withQ(.medium, .hexagon) },
    .{ .name = "q_high", .dof = withQ(.high, .hexagon) },
    .{ .name = "box", .dof = withQ(.low, .box) },
    .{ .name = "circle", .dof = withQ(.low, .circle) },
    .{ .name = "box_medium", .dof = withQ(.medium, .box) },
    .{ .name = "circle_high", .dof = withQ(.high, .circle) },
};
const n_shots = shots.len;
const i_cam_off = 0;
const i_stage_off = 1;
const i_low = 2;
const i_very_low = 3;
const i_medium = 4;
const i_high = 5;
const i_box = 6;
const i_circle = 7;
const i_box_medium = 8;
const i_circle_high = 9;

const gap = 8;
const t_shots = 8;
const t_prepass = t_shots + gap * n_shots + 2;
const t_series = t_prepass + 2 * gap + 12;

const series_n = 14;
const series_len = series_n + 4;
const series_gap = 6;
const cam_dx: f32 = 0.01;
const far_start: f32 = 14;
const far_step: f32 = 0.3;

/// The series: without the temporal pass the blur on and off, the point moving, then with it the blur on and off.
const Series = enum { plain_on, plain_off, firefly, taa_on, taa_off };
const n_series = 5;

const t_ser = [n_series]u32{
    t_series,
    t_series + series_len + series_gap,
    t_series + 2 * (series_len + series_gap),
    t_series + 3 * (series_len + series_gap) + 40,
    t_series + 4 * (series_len + series_gap) + 40,
};
const t_taa_order = t_series + 3 * (series_len + series_gap) + 4;
const t_scale = t_ser[4] + series_len + series_gap;
const t_fsr2 = t_scale + 2 * gap + 10;
const t_end = t_fsr2 + 2 * gap + 50;

/// Bound on the second difference of what the blur adds to the motion of the series (linear value, mean of a 16 x 16 block).
const max_added: f32 = 0.25;

/// The mean of every 16 x 16 block of every shot of a series.
fn seriesBlocks(s: usize, a: std.mem.Allocator) ?[][]f32 {
    const out = a.alloc([]f32, series_n) catch return null;
    var made: usize = 0;
    errdefer {
        for (out[0..made]) |o| a.free(o);
        a.free(out);
    }
    for (0..series_n) |i| {
        const img = gfx.readImageFile(Check.seriesPng(s, i)) orelse return null;
        defer img.deinit();
        const bw = img.w / 16;
        const bh = img.h / 16;
        out[i] = a.alloc(f32, bw * bh) catch return null;
        made += 1;
        for (0..bh) |by| for (0..bw) |bx| {
            out[i][by * bw + bx] = blockMean(img, bx * 16, by * 16);
        };
    }
    return out;
}

/// The largest `|d(t+1) - 2 d(t) + d(t-1)|` of the difference `d` of the mean of a block of series `on` and series `off`.
fn diffSecond(on: usize, off: usize) ?f32 {
    const a = e.fileio.uncounted;
    const bon = seriesBlocks(on, a) orelse return null;
    defer {
        for (bon) |b| a.free(b);
        a.free(bon);
    }
    const boff = seriesBlocks(off, a) orelse return null;
    defer {
        for (boff) |b| a.free(b);
        a.free(boff);
    }
    var worst: f32 = 0;
    var t: usize = 1;
    while (t + 1 < series_n) : (t += 1) {
        for (0..bon[t].len) |j| {
            const d1 = bon[t + 1][j] - boff[t + 1][j];
            const d0 = bon[t][j] - boff[t][j];
            const dm = bon[t - 1][j] - boff[t - 1][j];
            worst = @max(worst, @abs(d1 - 2 * d0 + dm));
        }
    }
    return worst;
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    ref: bool = false,
    /// The extra shots after the series: TAA with the stage, a render scale, FSR2.
    extra: [4]bool = @splat(false),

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
                0 => grade(gx),
                8 => gx.requestScreenshot(ref_png),
                16 => return 0,
                else => {},
            }
            return null;
        }
        if (k == 0) {
            grade(gx);
            setDof(world, null);
        }
        // The static states.
        if (k >= t_shots and k < t_shots + gap * n_shots) {
            const i = (k - t_shots) / gap;
            const ph = (k - t_shots) % gap;
            if (ph == 0) {
                setDof(world, shots[i].dof);
                _ = gx.setPassEnabled(.{ .name = "dof", .on = shots[i].stage });
            }
            if (ph == 6) gx.requestScreenshot(Check.shotPng(i));
        }
        if (k == t_prepass) {
            for (occlusion) |n| common.setPass(.{ .gfx = gx, .name = n, .on = false });
            setDof(world, defaults);
            place(world, "focus", Vec3.v(prepass_dx, 0.8, 0));
        }
        if (k == t_prepass + 4) {
            _ = gx.setPassEnabled(.{ .name = "depth_prepass", .on = false });
            place(world, "focus", Vec3.v(0, 0.8, 0));
            if (gx.passEnabled("depth_prepass") != true) self.fail("the depth prepass stopped while the dof stage reads it", .{});
        }
        if (k == t_prepass + 4 + 6) gx.requestScreenshot(Check.shotPng(n_shots + 2));
        if (k == t_prepass + 4 + gap) _ = gx.setPassEnabled(.{ .name = "depth_prepass", .on = true });
        if (k == t_prepass + 4 + gap + 6) gx.requestScreenshot(Check.shotPng(n_shots + 3));
        if (k == t_prepass + 4 + gap + 8) for (occlusion) |n| common.setPass(.{ .gfx = gx, .name = n, .on = true });
        // The series.
        inline for (0..n_series) |s| {
            if (k >= t_ser[s] and k < t_ser[s] + series_len) self.seriesFrame(world, s, k - t_ser[s]);
        }
        if (k == t_ser[0] - 2) {
            setDof(world, defaults);
            _ = gx.setPassEnabled(.{ .name = "dof", .on = true });
        }
        if (k == t_ser[1] - 2) setDof(world, null);
        if (k == t_ser[2] - 2) setDof(world, defaults);
        if (k == t_taa_order - 2) {
            gx.addToGraph(.taa) catch |err| self.fail("addToGraph(.taa) on a graph with the dof stage: {s}", .{@errorName(err)});
            gx.setAntialiasing(.taa) catch |err| self.fail("setAntialiasing(.taa): {s}", .{@errorName(err)});
            setDof(world, defaults);
            place(world, "focus", Vec3.v(0, 0.8, 0));
        }
        if (k == t_taa_order) {
            if (orderProblem(gx, "taa")) |why| self.fail("{s}", .{why}) else log.debug("checks3d: dof check: order: after addToGraph(.taa) the temporal pass comes before the dof stage, which reads what it wrote\n", .{});
        }
        if (k == t_ser[3] - 2) setDof(world, defaults);
        if (k == t_ser[4] - 2) setDof(world, null);
        // TAA, then a render scale, then FSR2: the blur holds.
        if (k == t_scale) {
            setDof(world, defaults);
            place(world, "focus", Vec3.v(0, 0.8, 0));
            gx.addToGraph(.render_scale) catch |err| self.fail("addToGraph(.render_scale): {s}", .{@errorName(err)});
            gx.setUpscaler(.{ .render_scale = 0.5 }) catch |err| self.fail("setUpscaler(render_scale 0.5): {s}", .{@errorName(err)});
        }
        if (k == t_scale + gap + 6) gx.requestScreenshot(Check.shotPng(n_shots));
        if (k == t_fsr2) {
            gx.addToGraph(.fsr2) catch |err| self.fail("addToGraph(.fsr2): {s}", .{@errorName(err)});
            gx.setUpscaler(.{ .fsr2 = .balanced }) catch |err| self.fail("setUpscaler(fsr2): {s}", .{@errorName(err)});
        }
        if (k == t_fsr2 + 40) {
            if (orderProblem(gx, "fsr2")) |why| self.fail("{s}", .{why}) else log.debug("checks3d: dof check: order: after addToGraph(.fsr2) FSR2 comes before the dof stage, which reads what it wrote\n", .{});
        }
        if (k == t_fsr2 + 42) gx.requestScreenshot(Check.shotPng(n_shots + 1));
        if (k == t_end) return self.evaluate();
        return null;
    }

    /// One frame of a series: set the state of frame `i`, ask for the shot of the state two frames ago.
    fn seriesFrame(self: *Check, world: *ecs.World, s: usize, i: usize) void {
        const gx = gfx.Gfx.of(world).?;
        _ = self;
        if (i < series_n) {
            const f: f32 = @floatFromInt(i + 1);
            if (s == @backingInt(Series.firefly)) {
                place(world, "firefly", fire_at.add(Vec3.v(px_world20 * fire_px * @as(f32, @floatFromInt(i)), 0, 0)));
            } else {
                place(world, "focus", Vec3.v(cam_dx * f, 0.8, 0));
                if (s != @backingInt(Series.plain_off) and s != @backingInt(Series.taa_off)) setFar(world, far_start - far_step * f);
            }
        }
        if (i >= 2 and i - 2 < series_n) gx.requestScreenshot(Check.seriesPng(s, i - 2));
        if (i == series_len - 1) {
            place(world, "focus", Vec3.v(0, 0.8, 0));
            place(world, "firefly", fire_at);
            setFar(world, 10);
        }
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        var imgs: [n_shots + 4]gfx.Rgba = undefined;
        var got: usize = 0;
        defer for (imgs[0..got]) |im| im.deinit();
        for (0..n_shots + 4) |i| {
            imgs[i] = gfx.readImageFile(Check.shotPng(i)) orelse return self.unreadable();
            got += 1;
        }

        // Off.
        const d_cam = differing(ref, imgs[i_cam_off]);
        const d_stage = differing(ref, imgs[i_stage_off]);
        log.debug("checks3d: dof check: off: {d} bytes differ from the default graph with the camera's blur off, {d} with the stage off\n", .{ d_cam, d_stage });
        if (d_cam != 0) self.fail("with the camera's blur off the picture differs from the graph without the stage ({d} bytes)", .{d_cam});
        if (d_stage != 0) self.fail("with the stage off the picture differs from the graph without the stage ({d} bytes)", .{d_stage});

        const d_prepass = differing(imgs[n_shots + 2], imgs[n_shots + 3]);
        log.debug("checks3d: dof check: prepass: {d} bytes differ between the prepass switched off while the stage reads it and on\n", .{d_prepass});
        if (d_prepass != 0) self.fail("with the depth prepass switched off while the dof stage is on the picture differs from the one with it on ({d} bytes): the stage read a stale depth", .{d_prepass});

        // The reference picture has the sharp edges of every slab.
        const sharp = measure(ref);
        log.debug("checks3d: dof check: without blur: edge widths (10 to 90 percent, px): far {d:.2}, focus {d:.2}, mid {d:.2}, near {d:.2}\n", .{ sharp.far.w, sharp.focus.w, sharp.mid.w, sharp.near.w });

        // The four qualities, hexagon, and the other shapes.
        const names = [_][]const u8{ "low", "very low", "medium", "high", "box", "circle", "box medium", "circle high" };
        const idx = [_]usize{ i_low, i_very_low, i_medium, i_high, i_box, i_circle, i_box_medium, i_circle_high };
        var res: [idx.len]Measure = undefined;
        for (idx, 0..) |si, j| {
            res[j] = measure(imgs[si]);
            const r = res[j];
            log.debug("checks3d: dof check: {s}: far {d:.2} focus {d:.2} mid {d:.2} near {d:.2} (px, 10 to 90 percent); near profile {d:.3} to {d:.3}, largest step {d:.3}; sharp slab over a blurred wall: edge {d:.2}, wall {d:.3} to {d:.3} (1.0), slab {d:.3} to {d:.3} (0.1); blurred wall of 0.1: edge {d:.2}, wall {d:.4} to {d:.4} (0.1), slab {d:.3} to {d:.3} (1.0)\n", .{ names[j], r.far.w, r.focus.w, r.mid.w, r.near.w, r.near.lo, r.near.hi, r.near.step, r.a.edge.w, r.a.wall_lo, r.a.wall_hi, r.a.slab_lo, r.a.slab_hi, r.b.edge.w, r.b.wall_lo, r.b.wall_hi, r.b.slab_lo, r.b.slab_hi });
        }
        for (idx, 0..) |_, j| {
            const r = res[j];
            // Far: blurred, in focus sharp, the middle in between.
            if (r.far.w < 6) self.fail("{s}: the slab at 20 m has an edge {d:.2} px wide, wanted at least 6: it is not blurred", .{ names[j], r.far.w });
            if (r.focus.w > sharp.focus.w + 0.6) self.fail("{s}: the slab at 6 m has an edge {d:.2} px wide against {d:.2} without the stage: the focus range is blurred", .{ names[j], r.focus.w, sharp.focus.w });
            if (r.mid.w < sharp.mid.w + 1.5 or r.mid.w > r.far.w) self.fail("{s}: the slab half way through the transition has an edge {d:.2} px wide, wanted between {d:.2} and {d:.2}", .{ names[j], r.mid.w, sharp.mid.w + 1.5, r.far.w });
            // Near.
            if (r.near.w < 3.5) self.fail("{s}: the slab at 1 m has an edge {d:.2} px wide, wanted at least 3.5: it is not blurred", .{ names[j], r.near.w });
            if (r.near.lo < -0.03 or r.near.hi > 1.03) self.fail("{s}: the near slab's edge overshoots: its profile runs from {d:.3} to {d:.3}, wanted within 0 to 1", .{ names[j], r.near.lo, r.near.hi });
            // The circle at its lowest settings takes three samples on a spiral, which is coarse by design.
            const max_step: f32 = if (idx[j] == i_circle) 0.55 else 0.35;
            if (r.near.step > max_step) self.fail("{s}: the near slab's edge has a step of {d:.3} of its contrast between two pixels, wanted at most {d:.2}: a hard silhouette", .{ names[j], r.near.step, max_step });
            // Bleed.
            if (r.a.edge.w > 2.5) self.fail("{s}: a sharp slab over a blurred wall has an edge {d:.2} px wide, wanted at most 2.5", .{ names[j], r.a.edge.w });
            if (r.a.wall_lo < 0.97) self.fail("{s}: the sharp dark slab darkens the blurred wall next to it (down to {d:.3} of 1.0)", .{ names[j], r.a.wall_lo });
            if (r.a.slab_hi > 0.1 * 1.05 or r.a.slab_lo < 0.1 * 0.95) self.fail("{s}: the blurred wall seeps into the sharp dark slab ({d:.3} to {d:.3}, the slab is 0.1)", .{ names[j], r.a.slab_lo, r.a.slab_hi });
            if (r.b.edge.w > 2.5) self.fail("{s}: a sharp slab over a blurred dark wall has an edge {d:.2} px wide, wanted at most 2.5", .{ names[j], r.b.edge.w });
            if (r.b.wall_hi > 0.1 * 1.5) self.fail("{s}: the sharp bright slab spreads over the blurred wall next to it (up to {d:.4}, the wall is 0.1)", .{ names[j], r.b.wall_hi });
            if (r.b.slab_lo < 0.97) self.fail("{s}: the blurred wall seeps into the sharp bright slab (down to {d:.3} of 1.0)", .{ names[j], r.b.slab_lo });
        }
        // The shapes and qualities blur the far slab alike.
        var wmin: f32 = 1e9;
        var wmax: f32 = 0;
        for (res) |r| {
            wmin = @min(wmin, r.far.w);
            wmax = @max(wmax, r.far.w);
        }
        log.debug("checks3d: dof check: far slab edge over every shape and quality: {d:.2} to {d:.2} px\n", .{ wmin, wmax });
        if (wmax > 1.35 * wmin) self.fail("the far slab's edge is {d:.2} to {d:.2} px wide over the shapes and qualities, wanted within x1.35", .{ wmin, wmax });

        // TAA, render scale, FSR2: the blur holds.
        const sc = measure(imgs[n_shots]);
        log.debug("checks3d: dof check: render scale 0.5 (with TAA): far {d:.2} focus {d:.2} px\n", .{ sc.far.w, sc.focus.w });
        if (sc.far.w < 6) self.fail("with a render scale of 0.5 the slab at 20 m has an edge {d:.2} px wide, wanted at least 6", .{sc.far.w});
        {
            const fs = measure(imgs[n_shots + 1]);
            log.debug("checks3d: dof check: FSR2 (balanced): far {d:.2} focus {d:.2} px\n", .{ fs.far.w, fs.focus.w });
            if (fs.far.w < 6) self.fail("with FSR2 the slab at 20 m has an edge {d:.2} px wide, wanted at least 6", .{fs.far.w});
        }

        // The series.
        var st: [n_series]SeriesStats = undefined;
        for (0..n_series) |s| st[s] = self.seriesStats(s) orelse return self.unreadable();
        const labels = [_][]const u8{ "no TAA, blur on", "no TAA, blur off", "firefly", "TAA, blur on", "TAA, blur off" };
        for ([_]usize{ 0, 1, 3, 4 }) |s| log.debug("checks3d: dof check: series, {s}: largest 16 x 16 block step {d:.4}, second difference {d:.4} (linear)\n", .{ labels[s], st[s].step, st[s].second });
        for ([_][2]usize{ .{ 0, 1 }, .{ 3, 4 } }) |p| {
            // The blur may add to what the motion does by itself, but not by much.
            if (st[p[0]].step > 1.25 * st[p[1]].step + 0.01) self.fail("{s}: a 16 x 16 block steps by {d:.4}, against {d:.4} without the blur (wanted at most x1.25 + 0.01)", .{ labels[p[0]], st[p[0]].step, st[p[1]].step });
            if (st[p[0]].second > 1.25 * st[p[1]].second + 0.01) self.fail("{s}: the step of a 16 x 16 block changes by {d:.4}, against {d:.4} without the blur (wanted at most x1.25 + 0.01)", .{ labels[p[0]], st[p[0]].second, st[p[1]].second });
        }
        // What the blur adds to the same motion: the second difference of the difference of the two series.
        for ([_][2]usize{ .{ 0, 1 }, .{ 3, 4 } }) |p| {
            const added = diffSecond(p[0], p[1]) orelse return self.unreadable();
            log.debug("checks3d: dof check: series, {s}: second difference of what the blur adds to the motion {d:.4}\n", .{ labels[p[0]], added });
            if (added > max_added) self.fail("{s}: what the blur adds to the motion changes by {d:.4} between frames in a 16 x 16 block, wanted at most {d:.2}", .{ labels[p[0]], added, max_added });
        }
        const fire = st[@backingInt(Series.firefly)];
        log.debug("checks3d: dof check: firefly (3 px, 20.0, 20 m, 0.37 px a frame): blurred peak {d:.4} to {d:.4} (x{d:.3}), energy {d:.3} to {d:.3} (x{d:.3})\n", .{ fire.peak_min, fire.peak_max, fire.peak_max / @max(fire.peak_min, 1e-9), fire.energy_min, fire.energy_max, fire.energy_max / @max(fire.energy_min, 1e-9) });
        if (fire.peak_max / @max(fire.peak_min, 1e-9) > 1.25) self.fail("the blurred peak of the firefly varies by x{d:.2} between frames, wanted at most x1.25", .{fire.peak_max / @max(fire.peak_min, 1e-9)});
        if (fire.energy_max / @max(fire.energy_min, 1e-9) > 1.25) self.fail("the blurred energy of the firefly varies by x{d:.2} between frames, wanted at most x1.25", .{fire.energy_max / @max(fire.energy_min, 1e-9)});

        if (!self.failed) log.debug("checks3d: dof check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    const SeriesStats = struct { step: f32, second: f32, peak_min: f32, peak_max: f32, energy_min: f32, energy_max: f32 };

    fn seriesStats(self: *Check, s: usize) ?SeriesStats {
        _ = self;
        var imgs: [series_n]gfx.Rgba = undefined;
        var got: usize = 0;
        defer for (imgs[0..got]) |im| im.deinit();
        for (0..series_n) |i| {
            imgs[i] = gfx.readImageFile(Check.seriesPng(s, i)) orelse return null;
            got += 1;
        }
        var r = SeriesStats{ .step = 0, .second = 0, .peak_min = 1e9, .peak_max = 0, .energy_min = 1e9, .energy_max = 0 };
        var i: usize = 1;
        while (i + 1 < series_n) : (i += 1) {
            r.second = @max(r.second, blockSecond(imgs[i - 1], imgs[i], imgs[i + 1]));
            r.step = @max(r.step, blockStep(imgs[i], imgs[i + 1]));
        }
        if (s == @backingInt(Series.firefly)) {
            for (imgs[1 .. series_n - 1]) |im| {
                const f = fireStats(im);
                r.peak_min = @min(r.peak_min, f.peak);
                r.peak_max = @max(r.peak_max, f.peak);
                r.energy_min = @min(r.energy_min, f.energy);
                r.energy_max = @max(r.energy_max, f.energy);
            }
        }
        return r;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }

    fn seriesPng(which: usize, i: usize) [:0]const u8 {
        const names = comptime common.shotRows(n_series, series_len, dir ++ "dof_s{d}_{d}.png");
        return names[which][i];
    }

    fn shotPng(i: usize) [:0]const u8 {
        const names = comptime common.shotNames(n_shots + 4, dir ++ "dof_shot_{d}.png", .{});
        return names[i];
    }
};

// ------------------------------------------------------------------------------ scene

const t_tan: f32 = 0.520567;
const px_world20: f32 = 2 * 20 * t_tan / 900.0;
/// The firefly moves this many pixels a frame: not a whole number, so that it lands between pixels.
const fire_px: f32 = 0.37;
/// Where the firefly starts: at 20 m, 1500 px from the left and 450 from the top.
const fire_at = Vec3.v((1500.0 - 800.0) / 450.0 * 20 * t_tan, 0.8 - 0.0, 7.0 - 20.0 - 0.025);

fn grade(gx: *gfx.Gfx) void {
    setParam(gx, "materials/tonemap.material", "exposure", 1);
    setParam(gx, "materials/tonemap.material", "saturation", 1);
    setParam(gx, "materials/tonemap.material", "vignette", 0);
}

fn setParam(gx: *gfx.Gfx, material: []const u8, field: []const u8, v: f32) void {
    const h = gx.graphHost() orelse return;
    _ = h.setMaterialParam(.{ .material = material, .field = field, .vals = &.{v} });
}

fn setDof(world: *ecs.World, d: ?Dof) void {
    const ent = common.byName(world, "orbit camera") orelse return;
    if (world.get(e.camera3d.Camera3D, ent)) |cam| cam.dof = d orelse .{};
}

fn setFar(world: *ecs.World, far: f32) void {
    const ent = common.byName(world, "orbit camera") orelse return;
    if (world.get(e.camera3d.Camera3D, ent)) |cam| cam.dof.far_distance = far;
}

fn place(world: *ecs.World, name: []const u8, p: Vec3) void {
    const ent = common.byName(world, name) orelse return;
    const t = world.get(tr.Transform3D, ent).?;
    if (std.mem.eql(u8, name, "focus")) {
        t.pos = p;
    } else if (std.mem.eql(u8, name, "firefly")) {
        t.pos = Vec3.v(p.x, p.y - 1.5 * px_world20, p.z);
    }
}

/// Null when the graph has the temporal pass (`taa` or `fsr2`), then the dof stage that reads its target, then something that
/// reads what the stage wrote.
fn orderProblem(gx: *gfx.Gfx, temporal: []const u8) ?[]const u8 {
    const h = gx.graphHost() orelse return "no graph";
    const passes = h.parsed.graph.passes;
    var t_i: ?usize = null;
    var d_i: ?usize = null;
    for (passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, temporal)) t_i = i;
        if (p.kind == .scene3d and p.kind.scene3d.stage == .dof) d_i = i;
    }
    const ti = t_i orelse return "adding the temporal pass did not add a pass of its name";
    const di = d_i orelse return "the graph lost its dof stage";
    if (ti > di) return "the temporal pass is after the dof stage";
    if (!std.mem.eql(u8, passes[di].kind.scene3d.reads[0], passes[ti].kind.fullscreen.target)) return "the dof stage does not read what the temporal pass wrote";
    var read_back = false;
    for (passes) |p| {
        if (p.kind == .fullscreen) for (p.kind.fullscreen.inputs) |inp| {
            if (std.mem.eql(u8, inp.target, passes[di].kind.scene3d.color)) read_back = true;
        };
        if (p.kind == .scene3d and p.kind.scene3d.stage == .glow and std.mem.eql(u8, p.kind.scene3d.reads[0], passes[di].kind.scene3d.color)) read_back = true;
    }
    if (!read_back) return "nothing reads what the dof stage wrote";
    return null;
}

// ------------------------------------------------------------------------------ measuring

/// The HDR value a shot level stands for: the sRGB transfer function and the tonemap's curve undone (exposure 1).
fn hdrOf(level: u8) f32 {
    const table = comptime blk: {
        @setEvalBranchQuota(100_000);
        var t: [256]f32 = undefined;
        for (0..256) |l| {
            const c: f32 = @as(f32, @floatFromInt(l)) / 255.0;
            const lin: f32 = if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
            const qa = 2.51 - 2.43 * lin;
            const qb = 0.03 - 0.59 * lin;
            const qc = -0.14 * lin;
            t[l] = (-qb + @sqrt(@max(qb * qb - 4 * qa * qc, 0))) / (2 * qa);
        }
        break :blk t;
    };
    return table[level];
}

fn at(img: gfx.Rgba, x: i32, y: i32) f32 {
    const xx: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(img.w)) - 1));
    const yy: usize = @intCast(std.math.clamp(y, 0, @as(i32, @intCast(img.h)) - 1));
    return hdrOf(img.px[(yy * img.w + xx) * 4 + 1]);
}

const Edge = struct { w: f32, lo: f32, hi: f32, step: f32 };

/// The profile along row `y` across a vertical edge at `ex`, bright on the left, as a fraction of the contrast: the width
/// from 90 to 10 percent, the lowest and the highest value, and the largest step between two pixels.
fn edge(img: gfx.Rgba, ex: i32, y: i32) Edge {
    const inside = at(img, ex - 60, y);
    const outside = at(img, ex + 60, y);
    const c = inside - outside;
    var prev: f32 = 0;
    var x90: f32 = -1;
    var x10: f32 = -1;
    var r = Edge{ .w = 0, .lo = 1e9, .hi = -1e9, .step = 0 };
    var i: i32 = 0;
    while (i <= 120) : (i += 1) {
        const v = (at(img, ex - 60 + i, y) - outside) / c;
        r.lo = @min(r.lo, v);
        r.hi = @max(r.hi, v);
        if (i > 0) {
            r.step = @max(r.step, @abs(v - prev));
            const fi: f32 = @floatFromInt(i);
            if (x90 < 0 and prev >= 0.9 and v < 0.9) x90 = fi - 1 + (prev - 0.9) / (prev - v);
            if (x10 < 0 and prev >= 0.1 and v < 0.1) x10 = fi - 1 + (prev - 0.1) / (prev - v);
        }
        prev = v;
    }
    r.w = x10 - x90;
    return r;
}

const Band = struct { lo: f32, hi: f32 };

/// The lowest and highest value from `a` to `b` pixels beyond `ex` (negative: inside).
fn band(img: gfx.Rgba, ex: i32, y: i32, a: i32, b: i32) Band {
    var r = Band{ .lo = 1e9, .hi = -1e9 };
    var x = ex + a;
    while (x <= ex + b) : (x += 1) {
        const v = at(img, x, y);
        r.lo = @min(r.lo, v);
        r.hi = @max(r.hi, v);
    }
    return r;
}

const Bleed = struct { edge: Edge, wall_lo: f32, wall_hi: f32, slab_lo: f32, slab_hi: f32 };

fn bleed(img: gfx.Rgba, ex: i32, y: i32) Bleed {
    const w = band(img, ex, y, 2, 12);
    const s = band(img, ex, y, -12, -2);
    return .{ .edge = edge(img, ex, y), .wall_lo = w.lo, .wall_hi = w.hi, .slab_lo = s.lo, .slab_hi = s.hi };
}

const Measure = struct {
    far: Edge,
    focus: Edge,
    mid: Edge,
    near: Edge,
    a: Bleed,
    b: Bleed,
};

/// Where a nominal point of the 1600 x 900 picture is in a shot of another size: the scene is laid out from the height of
/// the picture, so a point keeps its place relative to the middle, scaled by the height.
fn scaled(o: struct { img: gfx.Rgba, nominal: i32, vertical: bool }) i32 {
    const s: f32 = @as(f32, @floatFromInt(o.img.h)) / 900.0;
    const mid: f32 = if (o.vertical) 450 else 800;
    const centre: f32 = if (o.vertical) @as(f32, @floatFromInt(o.img.h)) / 2 else @as(f32, @floatFromInt(o.img.w)) / 2;
    return @intFromFloat(@round(centre + (@as(f32, @floatFromInt(o.nominal)) - mid) * s));
}

/// The place near `ex` where row `y` crosses half way between its levels `60 px` either side, which an edge keeps however
/// much it is blurred (and a shot a pixel or two off the nominal position does not move).
fn locate(img: gfx.Rgba, ex: i32, y: i32) i32 {
    const inside = at(img, ex - 60, y);
    const outside = at(img, ex + 60, y);
    const half = (inside + outside) / 2;
    const best = ex;
    var d: i32 = 0;
    while (d <= 12) : (d += 1) {
        inline for ([_]i32{ 1, -1 }) |sign| {
            const x = ex + sign * d;
            if (at(img, x - 1, y) >= half and at(img, x, y) < half) return x;
        }
    }
    return best;
}

fn edgeAt(img: gfx.Rgba, ex: i32, ey: i32) struct { x: i32, y: i32 } {
    const x = scaled(.{ .img = img, .nominal = ex, .vertical = false });
    const y = scaled(.{ .img = img, .nominal = ey, .vertical = true });
    return .{ .x = locate(img, x, y), .y = y };
}

fn measure(img: gfx.Rgba) Measure {
    const far = edgeAt(img, 400, 300);
    const focus = edgeAt(img, 900, 300);
    const mid = edgeAt(img, 1400, 300);
    const near = edgeAt(img, 400, 700);
    const a = edgeAt(img, 860, 700);
    const b = edgeAt(img, 1360, 700);
    return .{
        .far = edge(img, far.x, far.y),
        .focus = edge(img, focus.x, focus.y),
        .mid = edge(img, mid.x, mid.y),
        .near = edge(img, near.x, near.y),
        .a = bleed(img, a.x, a.y),
        .b = bleed(img, b.x, b.y),
    };
}

/// The blurred firefly: the peak and the sum of the values within 60 px of where it is half way along its path.
fn fireStats(img: gfx.Rgba) struct { peak: f32, energy: f32 } {
    var peak: f32 = 0;
    var energy: f32 = 0;
    const cy = scaled(.{ .img = img, .nominal = 450, .vertical = true });
    const cx = scaled(.{ .img = img, .nominal = 1500, .vertical = false });
    var y: i32 = cy - 60;
    while (y <= cy + 60) : (y += 1) {
        var x: i32 = cx + 7 - 60;
        while (x <= cx + 7 + 60) : (x += 1) {
            const v = at(img, x, y);
            peak = @max(peak, v);
            energy += v;
        }
    }
    return .{ .peak = peak, .energy = energy };
}

fn differing(a: gfx.Rgba, b: gfx.Rgba) usize {
    if (a.w != b.w or a.h != b.h) return a.px.len;
    var n: usize = 0;
    for (a.px, b.px) |x, y| {
        if (x != y) n += 1;
    }
    return n;
}

/// The mean of the linear value of a 16 x 16 block.
fn blockMean(img: gfx.Rgba, bx: usize, by: usize) f32 {
    var sum: f32 = 0;
    for (by..by + 16) |y| for (bx..bx + 16) |x| {
        sum += hdrOf(img.px[(y * img.w + x) * 4 + 1]);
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

/// The largest `|m(t+1) - 2 m(t) + m(t-1)|` of the mean of a 16 x 16 block.
fn blockSecond(a: gfx.Rgba, b: gfx.Rgba, c: gfx.Rgba) f32 {
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + 16 <= a.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= a.w) : (bx += 16) worst = @max(worst, @abs(blockMean(a, bx, by) - 2 * blockMean(b, bx, by) + blockMean(c, bx, by)));
    }
    return worst;
}
