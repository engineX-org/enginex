//! Rendered check of mesh levels of detail (`checks3d --check=lod`, needs a window and a GPU), on the default graph with TAA added.
//! `scenes/lod.scene` has one detailed prop on a wide ground. The camera backs away from it along a fixed path, one
//! frame at a time, so the prop crosses the thresholds between its levels, and every frame is saved.
//!
//! Each run is a series of frames along the same path:
//!   ref     level of detail off: level 0 always
//!   hidden  the prop not drawn (the contrast of every block: what the prop changes in it)
//!   on      level of detail on at its defaults
//! with and without temporal antialiasing. Two more runs only read the engine's counters:
//!   wobble  the camera sways back and forth across the first threshold: hysteresis keeps the level from flipping
//!   hook    `Asset.finest_lod` raised: the level can be no finer than the file the streamer has so far
//!
//! Frames are compared in blocks of 16 x 16 pixels. Against ref, a block of the on run may differ a little (the
//! levels' error is a pixel at most), and from one frame to the next it may change no more than ref does by the
//! camera's motion, within a bound: a level switch is not a visible pop. The same check with a far too coarse level, or
//! without hysteresis (`--run=coarse|hysteresis`), must fail.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const lod = render3d.lod;
const Vec3 = e.math3d.Vec3;

const Kind = enum { ref, hidden, on, wobble, hook };
const Run = struct { kind: Kind, taa: bool };
const runs = [_]Run{
    .{ .kind = .ref, .taa = false },
    .{ .kind = .hidden, .taa = false },
    .{ .kind = .on, .taa = false },
    .{ .kind = .ref, .taa = true },
    .{ .kind = .hidden, .taa = true },
    .{ .kind = .on, .taa = true },
    .{ .kind = .wobble, .taa = false },
    .{ .kind = .hook, .taa = false },
};
const ref_off = 0;
const hidden_off = 1;
const on_off = 2;
const ref_on = 3;
const hidden_on = 4;
const on_on = 5;
const wobble_run = 6;
const hook_run = 7;

/// Frames a run waits at its first place (for the temporal pass to settle), and frames it shoots.
const settle = 8;
const shots = 48;
const per_run = settle + shots;
const total = runs.len * per_run;
const start_z: f32 = 3.5;
const end_z: f32 = 75;
/// The check holds the levels to twice the default error (the default is 1 px), so all of the prop's levels come within a path
/// along which it still covers a few blocks, and a switch is a larger step than the default would make.
const check_threshold_px: f32 = 2;
const block = 16;

/// What the check allows, as a fraction of a block's contrast (what the prop changes in it).
const step_bound = [2]f32{ 0.30, 0.20 };
/// The same, in the frames where a level changes (the camera's or the shadow's).
const switch_bound = [2]f32{ 0.20, 0.15 };
const static_bound: f32 = 0.50;
/// Level changes a camera swaying over a threshold may cause.
const max_wobble_switches = 2;

pub const Mutation = enum { none, coarse, hysteresis };

const Sample = struct {
    cam: Vec3 = Vec3.v(0, 0, 0),
    level: u8 = 0,
    shadow_level: u8 = 0,
    triangles: u64 = 0,
    shadow_triangles: u64 = 0,
};

pub fn prepare(ctx: *e.app.Ctx, _: []const u8) void {
    ctx.assets.models.lod.enabled = true;
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    pending: ?struct { run: usize, shot: usize } = null,
    samples: [runs.len][shots]Sample = @splat(@splat(.{})),
    base: lod.Settings = .{},
    /// The camera's z where the on run first left level 0, for the wobble run.
    cross_z: f32 = 30,
    mutation: Mutation = .none,
    prop_errors: ?[lod.max_levels]f32 = null,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.mutation = std.meta.stringToEnum(Mutation, run) orelse .none;
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 30 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            self.base = e.Assets.of(world).?.models.lod;
            self.configure(world, runs[0]);
        }
        const k = frames - self.t0;
        if (self.pending) |p| {
            const st = render3d.render.stats;
            const mr = prop(world);
            self.samples[p.run][p.shot] = .{
                .cam = render3d.render.frame.view.pos,
                .level = if (mr) |m| m.rt.lod else 0,
                .shadow_level = if (mr) |m| m.rt.shadow_lod else 0,
                .triangles = st.triangles,
                .shadow_triangles = st.shadow_triangles,
            };
            self.pending = null;
        }
        if (k + 1 < total) {
            const next = k + 1;
            const run = next / per_run;
            const j = next % per_run;
            if (j == 0) self.configure(world, runs[run]);
            placeCamera(world, self.cameraZ(runs[run], if (j < settle) 0 else j - settle));
            if (j >= settle) {
                if (runs[run].kind == .ref or runs[run].kind == .hidden or runs[run].kind == .on) {
                    var buf: [64]u8 = undefined;
                    gx.requestScreenshot(shotName(&buf, run, j - settle));
                }
                self.pending = .{ .run = run, .shot = j - settle };
            }
        }
        if (k == total + 6) return self.evaluate();
        return null;
    }

    fn cameraZ(self: *const Check, run: Run, shot: usize) f32 {
        const t = @as(f32, @floatFromInt(shot)) / @as(f32, @floatFromInt(shots - 1));
        return switch (run.kind) {
            .wobble => self.cross_z * (1 + 0.04 * @sin(@as(f32, @floatFromInt(shot)) * 0.9)),
            .hook => start_z,
            .ref, .hidden, .on => start_z * std.math.pow(f32, end_z / start_z, t),
        };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn configure(self: *Check, world: *ecs.World, run: Run) void {
        const gx = gfx.Gfx.of(world).?;
        common.setPass(.{ .gfx = gx, .name = "taa", .on = run.taa });
        const mr = prop(world) orelse return;
        const models = &e.Assets.of(world).?.models;
        const settings = &models.lod;
        settings.* = self.base;
        settings.enabled = run.kind == .on or run.kind == .wobble or run.kind == .hook;
        settings.threshold_px = check_threshold_px;
        if (settings.enabled) switch (self.mutation) {
            .none => {},
            .coarse => settings.threshold_px = 30,
            .hysteresis => settings.hysteresis = 0,
        };
        mr.visible = run.kind != .hidden;
        mr.rt.lod = lod.unknown;
        mr.rt.shadow_lod = lod.unknown;
        self.prop_errors = models.get(mr.rt.asset).model.lod_error;
        models.get(mr.rt.asset).finest_lod = if (run.kind == .hook) 0xfe else 0;
        if (run.kind == .wobble) {
            // The first place the on run left level 0.
            for (self.samples[on_off]) |s| if (s.level > 0 and s.level != lod.unknown) {
                self.cross_z = s.cam.z;
                break;
            };
        }
    }

    fn evaluate(self: *Check) u8 {
        const alloc = e.fileio.alloc;
        var lum: [6][shots][]f32 = undefined;
        var have: usize = 0;
        var grid: [2]usize = .{ 0, 0 };
        var ok = true;
        outer: for (0..6) |r| for (0..shots) |s| {
            var buf: [64]u8 = undefined;
            const name = shotName(&buf, r, s);
            const img = gfx.readImageFile(name) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{name});
                ok = false;
                break :outer;
            };
            defer img.deinit();
            if (have == 0) grid = .{ img.w / block, img.h / block };
            if (img.w / block != grid[0] or img.h / block != grid[1]) {
                self.fail("{s} differs in size", .{name});
                ok = false;
                break :outer;
            }
            lum[r][s] = blockLuma(alloc, img, grid);
            have += 1;
        };
        defer for (0..have) |i| alloc.free(lum[i / shots][i % shots]);
        if (!ok) return 1;
        const nb = grid[0] * grid[1];

        // Every run of a group is shot from the same places.
        for ([_]usize{ hidden_off, on_off, ref_on, hidden_on, on_on }) |r| for (0..shots) |s| {
            const d = self.samples[r][s].cam.sub(self.samples[ref_off][s].cam).length();
            if (d > 1e-3) {
                self.fail("run {d} shot {d}: the camera is {d:.4} m from where the ref run had it", .{ r, s, d });
                return 1;
            }
        };

        if (self.prop_errors) |er| log.debug("checks3d: lod check: the prop's levels have errors {any} m and the draw ranges follow from them\n", .{er});
        // The levels the engine chose along the path.
        for ([_]usize{ on_off, on_on }) |r| {
            const smp = &self.samples[r];
            var distinct: u32 = 0;
            var seen: [lod.max_levels]bool = @splat(false);
            var monotone = true;
            var prev: u8 = 0;
            for (smp, 0..) |sm, s| {
                if (sm.level < lod.max_levels and !seen[sm.level]) {
                    seen[sm.level] = true;
                    distinct += 1;
                }
                if (sm.level < prev) monotone = false;
                prev = sm.level;
                _ = s;
            }
            const rf = if (r == on_off) &self.samples[ref_off] else &self.samples[ref_on];
            log.debug("checks3d: lod check run {d}: {d} levels used, level {d} to {d}, triangles {d} to {d} (ref {d}), shadow triangles {d} to {d} (ref {d})\n", .{ r, distinct, smp[0].level, smp[shots - 1].level, smp[0].triangles, smp[shots - 1].triangles, rf[shots - 1].triangles, smp[0].shadow_triangles, smp[shots - 1].shadow_triangles, rf[shots - 1].shadow_triangles });
            if (smp[0].level != 0 or smp[0].triangles != rf[0].triangles) self.fail("run {d}: the prop is not at level 0 up close ({d} triangles, ref {d})", .{ r, smp[0].triangles, rf[0].triangles });
            if (distinct < 3) self.fail("run {d}: only {d} levels are used along the path", .{ r, distinct });
            if (!monotone) self.fail("run {d}: the level goes back to a finer one as the camera backs away", .{r});
            if (smp[shots - 1].triangles * 4 > rf[shots - 1].triangles) self.fail("run {d}: far away the prop still has {d} of {d} triangles", .{ r, smp[shots - 1].triangles, rf[shots - 1].triangles });
            if (smp[shots - 1].shadow_triangles >= smp[shots - 1].triangles * 2 or smp[shots - 1].shadow_triangles >= rf[shots - 1].shadow_triangles) self.fail("run {d}: the shadow map does not use a coarser level", .{r});
            for (self.samples[r], 0..) |sm, s| if (sm.shadow_level < sm.level) self.fail("run {d} shot {d}: the shadow level {d} is finer than the camera's {d}", .{ r, s, sm.shadow_level, sm.level });
        }
        for ([_]usize{ ref_off, ref_on }) |r| for (self.samples[r]) |sm| {
            if (sm.triangles != self.samples[r][0].triangles) {
                self.fail("run {d}: the ref run's triangle count changes", .{r});
                break;
            }
        };

        // The contrast of every block: what the prop changes in it.
        const contrast = alloc.alloc(f32, 2 * shots * nb) catch return 1;
        defer alloc.free(contrast);
        var best_contrast: f32 = 0;
        const refs = [2]usize{ ref_off, ref_on };
        const hids = [2]usize{ hidden_off, hidden_on };
        const ons = [2]usize{ on_off, on_on };
        for (0..2) |g| for (0..shots) |s| for (0..nb) |b| {
            const c = @abs(lum[refs[g]][s][b] - lum[hids[g]][s][b]);
            contrast[(g * shots + s) * nb + b] = c;
            best_contrast = @max(best_contrast, c);
        };
        if (best_contrast < 40) self.fail("the prop changes no block by 40 levels ({d:.1}): the check would see nothing", .{best_contrast});

        // Departures: from ref in a block, and in how a block changes from one frame to the next.
        for (0..2) |g| {
            var worst_static: f32 = 0;
            var worst_step: f32 = 0;
            var counted: u32 = 0;
            var at = [2]usize{ 0, 0 };
            var worst_switch: f32 = 0;
            var switch_steps: u32 = 0;
            var at_static = [2]usize{ 0, 0 };
            var at_switch = [2]usize{ 0, 0 };
            for (0..shots) |s| for (0..nb) |b| {
                const c = contrast[(g * shots + s) * nb + b];
                if (c < 24) continue;
                const off_ref = @abs(lum[ons[g]][s][b] - lum[refs[g]][s][b]) / c;
                if (off_ref > worst_static) at_static = .{ s, b };
                worst_static = @max(worst_static, off_ref);
                if (s == 0) continue;
                const c0 = contrast[(g * shots + s - 1) * nb + b];
                const cc = @max(c, c0);
                const d_on = lum[ons[g]][s][b] - lum[ons[g]][s - 1][b];
                const d_ref = lum[refs[g]][s][b] - lum[refs[g]][s - 1][b];
                if (@abs(d_on - d_ref) / cc > worst_step) at = .{ s, b };
                worst_step = @max(worst_step, @abs(d_on - d_ref) / cc);
                const sm0 = self.samples[ons[g]][s - 1];
                const sm1 = self.samples[ons[g]][s];
                if (sm0.level != sm1.level or sm0.shadow_level != sm1.shadow_level) {
                    if (@abs(d_on - d_ref) / cc > worst_switch) at_switch = .{ s, b };
                    worst_switch = @max(worst_switch, @abs(d_on - d_ref) / cc);
                    switch_steps += 1;
                }
                counted += 1;
            };
            log.debug("checks3d: lod check {s}: a block differs from ref by at most {d:.3} of its contrast (limit {d:.2}), and departs from ref's own change by at most {d:.3} in one frame (limit {d:.2}); {d} block steps counted\n", .{ if (g == 0) "without temporal antialiasing" else "with temporal antialiasing", worst_static, static_bound, worst_step, step_bound[g], counted });
            log.debug("checks3d: lod check: the largest step is at shot {d}, block {d},{d}: level {d} to {d}\n", .{ at[0], at[1] % grid[0], at[1] / grid[0], self.samples[ons[g]][at[0] -| 1].level, self.samples[ons[g]][at[0]].level });
            log.debug("checks3d: lod check: across the {d} block steps where the camera or shadow level changes, a block departs by at most {d:.3} (limit {d:.2})\n", .{ switch_steps, worst_switch, switch_bound[g] });
            if (switch_steps < 20) self.fail("only {d} block steps cross a level change", .{switch_steps});
            if (worst_switch > switch_bound[g]) self.fail("a level change pops: a block departs by {d:.3} of its contrast in the frame it happens (limit {d:.2}), at shot {d}, block {d},{d} {s}", .{ worst_switch, switch_bound[g], at_switch[0], at_switch[1] % grid[0], at_switch[1] / grid[0], if (g == 0) "without temporal antialiasing" else "with temporal antialiasing" });
            if (counted < 200) self.fail("only {d} block steps have a contrast to measure against", .{counted});
            if (worst_static > static_bound) self.fail("the levels differ from level 0 by {d:.3} of a block's contrast (limit {d:.2}), at shot {d}, block {d},{d} {s}", .{ worst_static, static_bound, at_static[0], at_static[1] % grid[0], at_static[1] / grid[0], if (g == 0) "without temporal antialiasing" else "with temporal antialiasing" });
            if (worst_step > step_bound[g]) self.fail("a level switch pops: a block departs from ref's change by {d:.3} of its contrast in one frame (limit {d:.2}), at shot {d}, block {d},{d} {s}", .{ worst_step, step_bound[g], at[0], at[1] % grid[0], at[1] / grid[0], if (g == 0) "without temporal antialiasing" else "with temporal antialiasing" });
        }

        // Hysteresis: a camera swaying over a threshold flips the level at most a couple of times.
        var switches: u32 = 0;
        for (1..shots) |s| {
            if (self.samples[wobble_run][s].level != self.samples[wobble_run][s - 1].level) switches += 1;
        }
        log.debug("checks3d: lod check wobble: the level changes {d} times while the camera sways over a threshold (limit {d})\n", .{ switches, max_wobble_switches });
        if (switches > max_wobble_switches) self.fail("the level flips {d} times while the camera sways over a threshold", .{switches});

        // The hook: no level finer than `finest_lod`.
        const hk = self.samples[hook_run][shots - 1];
        const rf0 = self.samples[ref_off][0];
        log.debug("checks3d: lod check hook: with finest_lod raised the prop up close draws level {d}, {d} triangles (ref {d})\n", .{ hk.level, hk.triangles, rf0.triangles });
        if (hk.level == 0 or hk.triangles >= rf0.triangles) self.fail("finest_lod does not hold the prop to a coarser level up close", .{});

        if (!self.failed) log.debug("checks3d: lod check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

fn prop(world: *ecs.World) ?*render3d.Mesh3D {
    const ent = common.byName(world, "lod prop") orelse return null;
    return world.get(render3d.Mesh3D, ent);
}

fn shotName(buf: *[64]u8, run: usize, shot: usize) [:0]const u8 {
    return std.mem.printSentinel(buf, "zig-out/lod_{d}_{d:0>2}.png", .{ run, shot }, 0) catch @panic("print buffer too small");
}

fn blockLuma(alloc: std.mem.Allocator, img: gfx.Rgba, grid: [2]usize) []f32 {
    const out = alloc.alloc(f32, grid[0] * grid[1]) catch @panic("oom");
    for (0..grid[1]) |by| for (0..grid[0]) |bx| {
        var sum: f32 = 0;
        for (0..block) |y| for (0..block) |x| {
            const o = ((by * block + y) * img.w + bx * block + x) * 4;
            sum += 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
        };
        out[by * grid[0] + bx] = sum / (block * block);
    };
    return out;
}

fn placeCamera(world: *ecs.World, z: f32) void {
    const ent = common.byName(world, "check camera") orelse return;
    const t = world.get(e.transform.Transform3D, ent) orelse return;
    t.pos = Vec3.v(0, 1.8, z);
}
