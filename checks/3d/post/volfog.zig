//! Rendered check of volumetric fog (`checks3d --check=volfog`, and `--run=ref` for its reference shots; both
//! need a window and a GPU). `scenes/volfog.scene` is a black room: a wall that covers the left half of the
//! view, a sun behind it shining at the camera, a sky of pure black, a fog volume and a lamp that start
//! switched off, and an `Environment` with volumetric fog. The fog is the only thing that makes light in
//! the picture, so a pixel is a measure of the fog along its ray.
//!
//! - Off: with the stage off, the shot equals the one the default graph (no stage)
//!   takes in the `--run=ref` run, to the byte.
//! - Light shafts: the sun is behind the wall. The air in front of the wall is in its shadow and the air
//!   beside it is lit, so the left of the picture is much darker than the right; with the wall taken away
//!   the two halves match.
//! - Fog volume: a lamp inside a fog volume lights the air around it; without the lamp the volume is dark.
//! - Temporal: the sun is turned so that the edge of the wall's shadow slants across the view rays. Where a
//!   ray crosses that edge, the jitter of the sample positions moves the edge along the ray and makes the
//!   picture noisy. Without reprojection the samples stay put and a still camera's pictures are identical; with
//!   it a frame holds less noise and the wall's shadowed air stays at its level, steady.
//! - Cuts: after a change of the fog, the next frame still shows most of the old fog (the history), unless
//!   the camera cut or the game reset the history.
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
const ref_png = dir ++ "volfog_ref.png";
const ref_env_png = dir ++ "volfog_ref_env.png";
const off_png = dir ++ "volfog_off.png";
const stage_off_png = dir ++ "volfog_stage_off.png";
const on_png = dir ++ "volfog_on.png";
const nowall_png = dir ++ "volfog_nowall.png";
const lamp_on_png = dir ++ "volfog_lamp_on.png";
const lamp_off_png = dir ++ "volfog_lamp_off.png";
const before_png = dir ++ "volfog_before.png";
const nocut_png = dir ++ "volfog_nocut.png";
const cut_png = dir ++ "volfog_cut.png";
const reset_png = dir ++ "volfog_reset.png";
const frames_n = 8;
const t_shafts = 60;
const t_noise = t_shafts + 220;
const t_pan = t_noise + 70;
const t_lamp = t_noise + 100;
const t_hist = t_lamp + 261;

const noise_yaw = 0.5;
const pan_step = 0.02;

/// Fog density that leaves the volume in place but with next to nothing in it.
const thin = 0.0005;
const thick = 0.03;

const Series = enum { off, on, pan };

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The reference run: the default graph, no stage.
    ref: bool = false,
    sun_rot: ?m3.Quat = null,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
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
                0 => setEnv(.{ .world = world, .volumetric = false, .analytic = true, .density = thick }),
                8 => gx.requestScreenshot(ref_png),
                9 => setEnv(.{ .world = world, .analytic = true, .density = thick }),
                17 => gx.requestScreenshot(ref_env_png),
                24 => return 0,
                else => {},
            }
            return null;
        }
        // The plan of the check, in frames. A change made in a frame shows from the next. A frame of the
        // history stays 0.9 of the way into the next, so a change needs about 100 frames to be gone.
        switch (k) {
            0 => setEnv(.{ .world = world, .volumetric = false, .analytic = true, .density = thick }),
            8 => gx.requestScreenshot(off_png),
            9 => {
                setEnv(.{ .world = world, .analytic = true, .density = thick });
                setPass(.{ .gfx = gx, .name = "volumetric_fog", .on = false });
            },
            17 => gx.requestScreenshot(stage_off_png),
            18 => {
                setPass(.{ .gfx = gx, .name = "volumetric_fog", .on = true });
                setEnv(.{ .world = world, .analytic = false, .density = thick });
            },
            t_shafts => gx.requestScreenshot(on_png),
            t_shafts + 1 => place(world, "wall", Vec3.v(-20, -200, -4)),
            t_shafts + 100 => gx.requestScreenshot(nowall_png),
            t_shafts + 101 => place(world, "wall", Vec3.v(-20, -5, -4)),
            t_shafts + 110 => self.turnSun(.{ .world = world, .turned = true }),
            // Noise of a still camera, with the history and without it.
            t_noise...t_noise + frames_n - 1 => gx.requestScreenshot(Check.framePng(.on, k - t_noise)),
            t_noise + frames_n => setTemporal(.{ .world = world, .on = false }),
            t_noise + 40...t_noise + 40 + frames_n - 1 => gx.requestScreenshot(Check.framePng(.off, k - t_noise - 40)),
            t_noise + 40 + frames_n => setTemporal(.{ .world = world, .on = true }),
            t_pan...t_pan + frames_n - 1 => {
                gx.requestScreenshot(Check.framePng(.pan, k - t_pan));
                moveFocus(world, pan_step * @as(f32, @floatFromInt(k - t_pan + 1)));
            },
            t_pan + frames_n => {
                moveFocus(world, 0);
                self.turnSun(.{ .world = world, .turned = false });
            },
            // A lamp in a fog volume, with nothing else in the air.
            t_lamp => {
                setEnv(.{ .world = world, .analytic = false, .density = thin });
                sun(.{ .world = world, .on = false });
                enable(.{ .world = world, .name = "fog volume", .on = true });
                enable(.{ .world = world, .name = "lamp", .on = true });
            },
            t_lamp + 60 => gx.requestScreenshot(lamp_on_png),
            t_lamp + 61 => enable(.{ .world = world, .name = "lamp", .on = false }),
            t_lamp + 160 => gx.requestScreenshot(lamp_off_png),
            // The history: the fog is thick, then thin; the next frame still shows it unless cut.
            t_lamp + 161 => {
                enable(.{ .world = world, .name = "fog volume", .on = false });
                sun(.{ .world = world, .on = true });
                setEnv(.{ .world = world, .analytic = false, .density = thick });
            },
            t_hist => gx.requestScreenshot(before_png),
            t_hist + 1 => setEnv(.{ .world = world, .analytic = false, .density = thin }),
            t_hist + 2 => gx.requestScreenshot(nocut_png),
            t_hist + 3 => setEnv(.{ .world = world, .analytic = false, .density = thick }),
            t_hist + 100 => {
                setEnv(.{ .world = world, .analytic = false, .density = thin });
                common.setFirstPerson(.{ .world = world, .on = true });
            },
            t_hist + 101 => gx.requestScreenshot(cut_png),
            t_hist + 102 => {
                common.setFirstPerson(.{ .world = world, .on = false });
                setEnv(.{ .world = world, .analytic = false, .density = thick });
            },
            t_hist + 200 => setEnv(.{ .world = world, .analytic = false, .density = thin }),
            t_hist + 201 => render3d.render.resetHistory(),
            t_hist + 202 => gx.requestScreenshot(reset_png),
            t_hist + 210 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn turnSun(self: *Check, o: struct { world: *ecs.World, turned: bool }) void {
        const ent = common.byName(o.world, "sun") orelse return;
        const t = o.world.get(tr.Transform3D, ent) orelse return;
        if (self.sun_rot == null) self.sun_rot = t.rot;
        const rot = self.sun_rot.?;
        t.rot = if (o.turned) m3.Quat.axisAngle(Vec3.up, noise_yaw).mul(rot) else rot;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const ref_env = gfx.readImageFile(ref_env_png) orelse return self.unreadable();
        defer ref_env.deinit();
        const off = gfx.readImageFile(off_png) orelse return self.unreadable();
        defer off.deinit();
        const stage_off = gfx.readImageFile(stage_off_png) orelse return self.unreadable();
        defer stage_off.deinit();
        const on = gfx.readImageFile(on_png) orelse return self.unreadable();
        defer on.deinit();
        const nowall = gfx.readImageFile(nowall_png) orelse return self.unreadable();
        defer nowall.deinit();
        const lamp_on = gfx.readImageFile(lamp_on_png) orelse return self.unreadable();
        defer lamp_on.deinit();
        const lamp_off = gfx.readImageFile(lamp_off_png) orelse return self.unreadable();
        defer lamp_off.deinit();
        const before = gfx.readImageFile(before_png) orelse return self.unreadable();
        defer before.deinit();
        const nocut = gfx.readImageFile(nocut_png) orelse return self.unreadable();
        defer nocut.deinit();
        const cut = gfx.readImageFile(cut_png) orelse return self.unreadable();
        defer cut.deinit();
        const reset = gfx.readImageFile(reset_png) orelse return self.unreadable();
        defer reset.deinit();
        for ([_]gfx.Rgba{ ref_env, off, stage_off, on, nowall, lamp_on, lamp_off, before, nocut, cut, reset }) |img| {
            if (img.w != ref.w or img.h != ref.h) {
                self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ img.w, img.h, ref.w, ref.h });
                return 1;
            }
        }

        // Off: byte for byte what the graph without the stage draws.
        const same_off = std.mem.eql(u8, off.px, ref.px);
        const same_stage = std.mem.eql(u8, stage_off.px, ref.px);
        const same_env = std.mem.eql(u8, ref_env.px, ref.px);
        log.debug("checks3d: volfog check: off equals the graph without the stage: environment off {}, stage off {}, graph without the stage ignores the environment {}\n", .{ same_off, same_stage, same_env });
        if (!same_off) self.fail("with volumetric_fog off the picture differs from the graph without the stage ({d} levels)", .{meanAbs(off, ref)});
        if (!same_stage) self.fail("with the stage off the picture differs from the graph without the stage ({d} levels)", .{meanAbs(stage_off, ref)});
        if (!same_env) self.fail("the graph without the stage draws differently when the environment asks for volumetric fog", .{});

        // Light shafts: left of the wall's edge the air is in its shadow.
        const left = [2]i32{ @intCast(on.w / 4), @intCast(on.h / 2) };
        const right = [2]i32{ @intCast(on.w * 3 / 4), @intCast(on.h / 2) };
        const l_on = luma(on, left);
        const r_on = luma(on, right);
        const l_free = luma(nowall, left);
        const r_free = luma(nowall, right);
        log.debug("checks3d: volfog check: shafts: with the wall the shadowed air is {d:.1} and the lit air {d:.1} (ratio {d:.3}); without it {d:.1} and {d:.1} (ratio {d:.3})\n", .{ l_on, r_on, l_on / @max(r_on, 1e-3), l_free, r_free, l_free / @max(r_free, 1e-3) });
        if (r_on < 40) self.fail("the lit air shows only {d:.1} levels of fog, wanted at least 40", .{r_on});
        if (l_on > 0.3 * r_on) self.fail("the air in the wall's shadow is {d:.1} levels, more than 0.3 of the lit air's {d:.1}", .{ l_on, r_on });
        if (l_free < 0.7 * r_free or l_free > 1.3 * r_free) self.fail("without the wall the two sides differ: {d:.1} and {d:.1}", .{ l_free, r_free });

        // A lamp in a fog volume.
        const lamp_at = pixelOf(render3d.render.frame.vp_still, Vec3.v(0, 2, 0), on);
        const near_lamp = luma(lamp_on, lamp_at);
        const dark_lamp = luma(lamp_off, lamp_at);
        log.debug("checks3d: volfog check: lamp in a fog volume: air around the lamp {d:.1} with it, {d:.1} without\n", .{ near_lamp, dark_lamp });
        if (near_lamp < 40) self.fail("the air around the lamp shows only {d:.1} levels", .{near_lamp});
        if (dark_lamp > 0.25 * near_lamp) self.fail("the fog volume is {d:.1} levels without the lamp, wanted less than 0.25 of {d:.1}", .{ dark_lamp, near_lamp });

        const roi = Roi{ .x0 = on.w / 2, .x1 = on.w * 3 / 4, .y0 = on.h / 4, .y1 = on.h * 3 / 4 };
        const still_on = self.seriesStats(.on, roi) orelse return self.unreadable();
        const still_off = self.seriesStats(.off, roi) orelse return self.unreadable();
        const panning = self.seriesStats(.pan, roi) orelse return self.unreadable();
        log.debug("checks3d: volfog check: temporal: still camera, frame to frame change in the fog: {d:.3} levels with reprojection, {d:.3} without; largest 16 x 16 block step {d:.3} with, {d:.3} without; panning with reprojection: change {d:.3}, block step {d:.3}\n", .{ still_on.change, still_off.change, still_on.block, still_off.block, panning.change, panning.block });
        log.debug("checks3d: volfog check: shadowed air: level {d:.4} with reprojection, {d:.4} without; frame to frame change {d:.4} with, {d:.4} without\n", .{ still_on.shade_level, still_off.shade_level, still_on.shade_change, still_off.shade_change });
        log.debug("checks3d: volfog check: temporal: noise of a frame (its distance from its 3 x 3 mean) {d:.3} levels with reprojection, {d:.3} without\n", .{ still_on.noise, still_off.noise });
        if (still_off.change != 0 or still_off.block != 0) self.fail("without reprojection a still camera's fog changes from frame to frame ({d:.3} levels, block step {d:.3}): the samples move", .{ still_off.change, still_off.block });
        if (still_on.noise > 0.8 * still_off.noise) self.fail("reprojection leaves {d:.3} levels of noise in a frame against {d:.3} without it, wanted under 0.8", .{ still_on.noise, still_off.noise });
        if (still_on.block > 0.5) self.fail("with reprojection a 16 x 16 block of a still camera steps by {d:.3} levels between frames, wanted under 0.5", .{still_on.block});
        if (still_on.shade_change != 0) self.fail("with reprojection the air in the wall's shadow changes by {d:.4} levels from frame to frame, wanted 0", .{still_on.shade_change});
        if (@abs(still_on.shade_level - still_off.shade_level) > 1) self.fail("with reprojection the air in the wall's shadow is {d:.3} levels against {d:.3} without it, wanted within 1", .{ still_on.shade_level, still_off.shade_level });

        // The history: one frame after the fog thinned out, most of the old picture is still there; after a
        // camera cut or a reset it is gone.
        const full = luma(before, right);
        const kept = luma(nocut, right);
        const after_cut = luma(cut, right);
        const after_reset = luma(reset, right);
        log.debug("checks3d: volfog check: cuts: fog {d:.1}; a frame after it thinned out {d:.1} (kept), after a camera cut {d:.1}, after a reset {d:.1}\n", .{ full, kept, after_cut, after_reset });
        if (full < 40) self.fail("the fog before the change shows only {d:.1} levels", .{full});
        if (kept < 0.8 * full) self.fail("one frame after the fog thinned out only {d:.1} of {d:.1} levels are left: no history", .{ kept, full });
        if (after_cut > 0.25 * full) self.fail("after a camera cut the picture still shows {d:.1} of the old {d:.1} levels: the history was not dropped", .{ after_cut, full });
        if (after_reset > 0.25 * full) self.fail("after a reset the picture still shows {d:.1} of the old {d:.1} levels: the history was not dropped", .{ after_reset, full });

        if (!self.failed) log.debug("checks3d: volfog check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    const SeriesStats = struct { change: f32, block: f32, noise: f32, shade_change: f32, shade_level: f32 };

    fn seriesStats(self: *Check, series: Series, roi: Roi) ?SeriesStats {
        _ = self;
        var st = SeriesStats{ .change = 0, .block = 0, .noise = 0, .shade_change = 0, .shade_level = 0 };
        const shade = Roi{ .x0 = 100, .x1 = 700, .y0 = 150, .y1 = 800 };
        var i: usize = 0;
        while (i < frames_n) : (i += 1) {
            const a = gfx.readImageFile(Check.framePng(series, i)) orelse return null;
            defer a.deinit();
            st.noise += noiseIn(a, roi);
            st.shade_level += meanLevelIn(a, shade);
            if (i + 1 == frames_n) break;
            const b = gfx.readImageFile(Check.framePng(series, i + 1)) orelse return null;
            defer b.deinit();
            st.change += meanAbsIn(a, b, roi);
            st.shade_change += meanAbsIn(a, b, shade);
            st.block = @max(st.block, blockStep(a, b));
        }
        st.change /= frames_n - 1;
        st.noise /= frames_n;
        st.shade_level /= frames_n;
        st.shade_change /= frames_n - 1;
        return st;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --run=ref has to run first)", .{});
        return 1;
    }

    fn framePng(series: Series, i: usize) [:0]const u8 {
        const names = comptime common.shotTags(Series, frames_n, dir ++ "volfog_t_{s}_{d}.png");
        return names[@backingInt(series)][i];
    }
};

const Roi = struct { x0: usize, x1: usize, y0: usize, y1: usize };

fn envOf(world: *ecs.World) ?*render3d.Environment {
    const ent = common.byName(world, "environment") orelse return null;
    return world.get(render3d.Environment, ent);
}

/// `volumetric` and `analytic` switch the two kinds of fog, `density` is the volumetric one's.
fn setEnv(o: struct { world: *ecs.World, volumetric: bool = true, analytic: bool, density: f32 }) void {
    const gx = gfx.Gfx.of(o.world).?;
    const env = envOf(o.world) orelse return;
    if (gx.stageEnabled(.volumetric_fog) != o.volumetric) gx.setStage(.{ .s = .volumetric_fog, .on = o.volumetric }) catch |err| if (err != error.Unavailable) @panic(@errorName(err));
    env.fog = o.analytic;
    env.volumetric_fog_density = o.density;
}

fn moveFocus(world: *ecs.World, x: f32) void {
    const ent = common.byName(world, "focus") orelse return;
    world.get(tr.Transform3D, ent).?.pos = Vec3.v(x, 2, 0);
}

fn setTemporal(o: struct { world: *ecs.World, on: bool }) void {
    const env = envOf(o.world) orelse return;
    env.volumetric_fog_reprojection = o.on;
}

fn setPass(o: struct { gfx: *gfx.Gfx, name: []const u8, on: bool }) void {
    const gx = o.gfx;
    _ = gx.setPassEnabled(.{ .name = o.name, .on = o.on });
}

fn place(world: *ecs.World, name: []const u8, at: Vec3) void {
    const ent = common.byName(world, name) orelse return;
    world.get(tr.Transform3D, ent).?.pos = at;
}

fn enable(o: struct { world: *ecs.World, name: []const u8, on: bool }) void {
    const ent = common.byName(o.world, o.name) orelse return;
    if (o.world.get(render3d.PointLight3D, ent)) |l| l.enabled = o.on;
    if (o.world.get(render3d.FogVolume, ent)) |v| v.enabled = o.on;
}

fn sun(o: struct { world: *ecs.World, on: bool }) void {
    const ent = common.byName(o.world, "sun") orelse return;
    o.world.get(render3d.DirectionalLight3D, ent).?.enabled = o.on;
}

fn pixelOf(vp: m3.Mat4, at: Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

/// Mean brightness (0..255) of the 21 x 21 pixels around `at`.
fn luma(img: gfx.Rgba, at: [2]i32) f32 {
    var sum: f32 = 0;
    var n: f32 = 0;
    var j: i32 = -10;
    while (j <= 10) : (j += 1) {
        var i: i32 = -10;
        while (i <= 10) : (i += 1) {
            const xx = std.math.clamp(at[0] + i, 0, @as(i32, @intCast(img.w)) - 1);
            const yy = std.math.clamp(at[1] + j, 0, @as(i32, @intCast(img.h)) - 1);
            const o = (@as(usize, @intCast(yy)) * img.w + @as(usize, @intCast(xx))) * 4;
            sum += 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
            n += 1;
        }
    }
    return sum / n;
}

/// The mean absolute difference of two whole images, in levels.
fn meanAbs(a: gfx.Rgba, b: gfx.Rgba) f32 {
    return meanAbsIn(a, b, .{ .x0 = 0, .x1 = a.w, .y0 = 0, .y1 = a.h });
}

fn blockStep(a: gfx.Rgba, b: gfx.Rgba) f32 {
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + 16 <= a.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= a.w) : (bx += 16) {
            var sum: f32 = 0;
            for (0..16) |y| for (0..16) |x| {
                const o = ((by + y) * a.w + bx + x) * 4;
                for (0..3) |c| sum += @abs(@as(f32, @floatFromInt(a.px[o + c])) - @as(f32, @floatFromInt(b.px[o + c])));
            };
            worst = @max(worst, sum / (256 * 3));
        }
    }
    return worst;
}

fn meanLevelIn(a: gfx.Rgba, r: Roi) f32 {
    var sum: f64 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            for (0..3) |ch| sum += @floatFromInt(a.px[(y * a.w + x) * 4 + ch]);
        }
    }
    return @floatCast(sum / @as(f64, @floatFromInt((r.x1 - r.x0) * (r.y1 - r.y0) * 3)));
}

fn noiseIn(a: gfx.Rgba, r: Roi) f32 {
    var sum: f64 = 0;
    var y = r.y0 + 1;
    while (y + 1 < r.y1) : (y += 1) {
        var x = r.x0 + 1;
        while (x + 1 < r.x1) : (x += 1) {
            for (0..3) |ch| {
                var mean: f64 = 0;
                for (0..3) |dy| for (0..3) |dx| {
                    mean += @floatFromInt(a.px[((y + dy - 1) * a.w + x + dx - 1) * 4 + ch]);
                };
                sum += @abs(@as(f64, @floatFromInt(a.px[(y * a.w + x) * 4 + ch])) - mean / 9);
            }
        }
    }
    return @floatCast(sum / @as(f64, @floatFromInt((r.x1 - r.x0 - 2) * (r.y1 - r.y0 - 2) * 3)));
}

fn meanAbsIn(a: gfx.Rgba, b: gfx.Rgba, r: Roi) f32 {
    var sum: f64 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * a.w + x) * 4;
            for (0..3) |ch| sum += @abs(@as(f64, @floatFromInt(a.px[o + ch])) - @as(f64, @floatFromInt(b.px[o + ch])));
        }
    }
    return @floatCast(sum / @as(f64, @floatFromInt((r.x1 - r.x0) * (r.y1 - r.y0) * 3)));
}
