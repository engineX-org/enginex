//! Rendered check of volumetric fog (`--volfog-check`, and `--volfog-ref` for its reference shots; both
//! need a window and a GPU). `checks/volfog.scene` is a black room: a wall that covers the left half of the
//! view, a sun behind it shining at the camera, a sky of pure black, a fog volume and a lamp that start
//! switched off, and an `Environment` with volumetric fog. The fog is the only thing that makes light in
//! the picture, so a pixel is a measure of the fog along its ray.
//!
//! - Off: with `volumetric_fog` off, or the stage off, the shot equals the one the default graph (no stage)
//!   takes in the `--volfog-ref` run, to the byte.
//! - Light shafts: the sun is behind the wall. The air in front of the wall is in its shadow and the air
//!   beside it is lit, so the left of the picture is much darker than the right; with the wall taken away
//!   the two halves match.
//! - Fog volume: a lamp inside a fog volume lights the air around it; without the lamp the volume is dark.
//! - Temporal: the sun is turned so that the edge of the wall's shadow slants across the view rays. Where a
//!   ray crosses that edge, the jitter of the sample positions moves the edge along the ray and makes the
//!   picture noisy; with reprojection on, the pictures of a still camera change less from one frame to the
//!   next than without it.
//! - Cuts: after a change of the fog, the next frame still shows most of the old fog (the history), unless
//!   the camera cut or the game reset the history.
//!
//! Without compute shaders (OpenGL 4.1) the stage is skipped with a warning: the check then only asks that the
//! stage cannot be switched on, that it says why, and that the picture stays the one of the distance fog.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const r3d = e.r3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

pub const scene_text: [:0]const u8 = @embedFile("checks/volfog.scene");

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
const t_lamp = t_noise + 100;
const t_hist = t_lamp + 261;

const noise_yaw = 0.5;

/// Fog density that leaves the volume in place but with next to nothing in it.
const thin = 0.0005;
const thick = 0.03;

/// The file of frame `i` of the series with the history (`on`) or without it.
fn framePng(on: bool, i: usize) [:0]const u8 {
    const S = struct {
        var bufs: [2][frames_n][64:0]u8 = undefined;
    };
    const buf = &S.bufs[@intFromBool(on)][i];
    const text = std.fmt.bufPrint(buf, dir ++ "volfog_t_{s}_{d}.png", .{ if (on) "on" else "off", i }) catch unreachable;
    buf[text.len] = 0;
    return buf[0..text.len :0];
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The reference run: the default graph, no stage.
    ref: bool = false,
    sun_rot: ?m3.Quat = null,

    /// Call once per rendered frame after `r3d.beginFrame`. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (!self.ref and !gfx.computeAvailable()) return self.stepNoCompute(sim, k);
        if (self.ref) {
            switch (k) {
                0 => setEnv(sim, false, true, thick),
                8 => gfx.requestScreenshot(ref_png),
                9 => setEnv(sim, true, true, thick),
                17 => gfx.requestScreenshot(ref_env_png),
                24 => return 0,
                else => {},
            }
            return null;
        }
        // The plan of the check, in frames. A change made in a frame shows from the next. A frame of the
        // history stays 0.9 of the way into the next, so a change needs about 100 frames to be gone.
        switch (k) {
            0 => setEnv(sim, false, true, thick),
            8 => gfx.requestScreenshot(off_png),
            9 => {
                setEnv(sim, true, true, thick);
                setPass("volumetric_fog", false);
            },
            17 => gfx.requestScreenshot(stage_off_png),
            18 => {
                setPass("volumetric_fog", true);
                setEnv(sim, true, false, thick);
            },
            t_shafts => gfx.requestScreenshot(on_png),
            t_shafts + 1 => place(sim, "wall", Vec3.v(-20, -200, -4)),
            t_shafts + 100 => gfx.requestScreenshot(nowall_png),
            t_shafts + 101 => place(sim, "wall", Vec3.v(-20, -5, -4)),
            t_shafts + 110 => self.turnSun(sim, true),
            // Noise of a still camera, with the history and without it.
            t_noise...t_noise + frames_n - 1 => gfx.requestScreenshot(framePng(true, k - t_noise)),
            t_noise + frames_n => setTemporal(sim, false),
            t_noise + 40...t_noise + 40 + frames_n - 1 => gfx.requestScreenshot(framePng(false, k - t_noise - 40)),
            t_noise + 40 + frames_n => {
                setTemporal(sim, true);
                self.turnSun(sim, false);
            },
            // A lamp in a fog volume, with nothing else in the air.
            t_lamp => {
                setEnv(sim, true, false, thin);
                sun(sim, false);
                enable(sim, "fog volume", true);
                enable(sim, "lamp", true);
            },
            t_lamp + 60 => gfx.requestScreenshot(lamp_on_png),
            t_lamp + 61 => enable(sim, "lamp", false),
            t_lamp + 160 => gfx.requestScreenshot(lamp_off_png),
            // The history: the fog is thick, then thin; the next frame still shows it unless cut.
            t_lamp + 161 => {
                enable(sim, "fog volume", false);
                sun(sim, true);
                setEnv(sim, true, false, thick);
            },
            t_hist => gfx.requestScreenshot(before_png),
            t_hist + 1 => setEnv(sim, true, false, thin),
            t_hist + 2 => gfx.requestScreenshot(nocut_png),
            t_hist + 3 => setEnv(sim, true, false, thick),
            t_hist + 100 => {
                setEnv(sim, true, false, thin);
                sim.setFirstPerson(true);
            },
            t_hist + 101 => gfx.requestScreenshot(cut_png),
            t_hist + 102 => {
                sim.setFirstPerson(false);
                setEnv(sim, true, false, thick);
            },
            t_hist + 200 => setEnv(sim, true, false, thin),
            t_hist + 201 => r3d.render.resetHistory(),
            t_hist + 202 => gfx.requestScreenshot(reset_png),
            t_hist + 210 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn turnSun(self: *Check, sim: *game.Sim, turned: bool) void {
        const ent = game.byName(&sim.world, "sun") orelse return;
        const t = sim.world.get(tr.Transform3D, ent) orelse return;
        if (self.sun_rot == null) self.sun_rot = t.rot;
        const rot = self.sun_rot.?;
        t.rot = if (turned) m3.Quat.axisAngle(Vec3.up, noise_yaw).mul(rot) else rot;
    }

    /// The plan on a device without compute shaders: the stage is on in the graph and does nothing.
    fn stepNoCompute(self: *Check, sim: *game.Sim, k: u32) ?u8 {
        switch (k) {
            0 => setEnv(sim, true, true, thick),
            8 => gfx.requestScreenshot(stage_off_png),
            9 => setPass("volumetric_fog", false),
            10 => setPass("volumetric_fog", true),
            18 => gfx.requestScreenshot(on_png),
            26 => return self.evaluateNoCompute(),
            else => {},
        }
        return null;
    }

    fn evaluateNoCompute(self: *Check) u8 {
        const ref_env = gfx.readImageFile(ref_env_png) orelse return self.unreadable();
        defer ref_env.deinit();
        const first = gfx.readImageFile(stage_off_png) orelse return self.unreadable();
        defer first.deinit();
        const again = gfx.readImageFile(on_png) orelse return self.unreadable();
        defer again.deinit();
        const why = gfx.volumetricFogAvailability() orelse "";
        std.debug.print("hero3d: volfog check: no compute shaders: the stage says \"{s}\"; the picture equals the graph without the stage: {}, {}\n", .{ why, std.mem.eql(u8, first.px, ref_env.px), std.mem.eql(u8, again.px, ref_env.px) });
        if (std.mem.indexOf(u8, why, "compute shaders") == null) self.fail("the stage does not say it needs compute shaders", .{});
        if (gfx.volumetricFog() and std.mem.indexOf(u8, why, "compute shaders") == null) self.fail("volumetric fog reports it is on without compute shaders", .{});
        if (gfx.setVolumetricFog(true)) |_| self.fail("volumetric fog can be switched on without compute shaders", .{}) else |_| {}
        if (!std.mem.eql(u8, first.px, ref_env.px)) self.fail("the picture with the stage skipped differs from the graph without it ({d:.3} levels)", .{meanAbs(first, ref_env)});
        if (!std.mem.eql(u8, again.px, ref_env.px)) self.fail("the picture differs from the graph without the stage after switching the stage ({d:.3} levels)", .{meanAbs(again, ref_env)});
        if (!self.failed) std.debug.print("hero3d: volfog check ok (distance fog fallback)\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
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
        std.debug.print("hero3d: volfog check: off equals the graph without the stage: environment off {}, stage off {}, graph without the stage ignores the environment {}\n", .{ same_off, same_stage, same_env });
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
        std.debug.print("hero3d: volfog check: shafts: with the wall the shadowed air is {d:.1} and the lit air {d:.1} (ratio {d:.3}); without it {d:.1} and {d:.1} (ratio {d:.3})\n", .{ l_on, r_on, l_on / @max(r_on, 1e-3), l_free, r_free, l_free / @max(r_free, 1e-3) });
        if (r_on < 40) self.fail("the lit air shows only {d:.1} levels of fog, wanted at least 40", .{r_on});
        if (l_on > 0.3 * r_on) self.fail("the air in the wall's shadow is {d:.1} levels, more than 0.3 of the lit air's {d:.1}", .{ l_on, r_on });
        if (l_free < 0.7 * r_free or l_free > 1.3 * r_free) self.fail("without the wall the two sides differ: {d:.1} and {d:.1}", .{ l_free, r_free });

        // A lamp in a fog volume.
        const lamp_at = pixelOf(r3d.render.frame.vp_still, Vec3.v(0, 2, 0), on);
        const near_lamp = luma(lamp_on, lamp_at);
        const dark_lamp = luma(lamp_off, lamp_at);
        std.debug.print("hero3d: volfog check: lamp in a fog volume: air around the lamp {d:.1} with it, {d:.1} without\n", .{ near_lamp, dark_lamp });
        if (near_lamp < 40) self.fail("the air around the lamp shows only {d:.1} levels", .{near_lamp});
        if (dark_lamp > 0.25 * near_lamp) self.fail("the fog volume is {d:.1} levels without the lamp, wanted less than 0.25 of {d:.1}", .{ dark_lamp, near_lamp });

        const roi = Roi{ .x0 = on.w / 2, .x1 = on.w * 3 / 4, .y0 = on.h / 4, .y1 = on.h * 3 / 4 };
        var with_hist: f32 = 0;
        var without: f32 = 0;
        var i: usize = 0;
        while (i + 1 < frames_n) : (i += 1) {
            const a = gfx.readImageFile(framePng(true, i)) orelse return self.unreadable();
            defer a.deinit();
            const b = gfx.readImageFile(framePng(true, i + 1)) orelse return self.unreadable();
            defer b.deinit();
            with_hist += meanAbsIn(a, b, roi);
            const c = gfx.readImageFile(framePng(false, i)) orelse return self.unreadable();
            defer c.deinit();
            const d = gfx.readImageFile(framePng(false, i + 1)) orelse return self.unreadable();
            defer d.deinit();
            without += meanAbsIn(c, d, roi);
        }
        with_hist /= frames_n - 1;
        without /= frames_n - 1;
        std.debug.print("hero3d: volfog check: temporal: change from one frame to the next of a still camera {d:.3} levels with reprojection, {d:.3} without\n", .{ with_hist, without });
        if (without < 0.05) self.fail("without reprojection the still pictures change by only {d:.3} levels: nothing to remove", .{without});
        if (with_hist > 0.6 * without) self.fail("reprojection leaves {d:.3} levels of frame to frame change against {d:.3} without it, wanted under 0.6", .{ with_hist, without });

        // The history: one frame after the fog thinned out, most of the old picture is still there; after a
        // camera cut or a reset it is gone.
        const full = luma(before, right);
        const kept = luma(nocut, right);
        const after_cut = luma(cut, right);
        const after_reset = luma(reset, right);
        std.debug.print("hero3d: volfog check: cuts: fog {d:.1}; a frame after it thinned out {d:.1} (kept), after a camera cut {d:.1}, after a reset {d:.1}\n", .{ full, kept, after_cut, after_reset });
        if (full < 40) self.fail("the fog before the change shows only {d:.1} levels", .{full});
        if (kept < 0.8 * full) self.fail("one frame after the fog thinned out only {d:.1} of {d:.1} levels are left: no history", .{ kept, full });
        if (after_cut > 0.25 * full) self.fail("after a camera cut the picture still shows {d:.1} of the old {d:.1} levels: the history was not dropped", .{ after_cut, full });
        if (after_reset > 0.25 * full) self.fail("after a reset the picture still shows {d:.1} of the old {d:.1} levels: the history was not dropped", .{ after_reset, full });

        if (!self.failed) std.debug.print("hero3d: volfog check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --volfog-ref has to run first)", .{});
        return 1;
    }
};

const Roi = struct { x0: usize, x1: usize, y0: usize, y1: usize };

fn envOf(sim: *game.Sim) ?*r3d.Environment {
    const ent = game.byName(&sim.world, "environment") orelse return null;
    return sim.world.get(r3d.Environment, ent);
}

/// `volumetric` and `analytic` switch the two kinds of fog, `density` is the volumetric one's.
fn setEnv(sim: *game.Sim, volumetric: bool, analytic: bool, density: f32) void {
    const env = envOf(sim) orelse return;
    env.volumetric_fog = volumetric;
    env.fog = analytic;
    env.volumetric_fog_density = density;
}

fn setTemporal(sim: *game.Sim, on: bool) void {
    const env = envOf(sim) orelse return;
    env.volumetric_fog_temporal_reprojection = on;
}

fn setPass(name: []const u8, on: bool) void {
    _ = gfx.setPassEnabled(name, on);
}

fn place(sim: *game.Sim, name: []const u8, at: Vec3) void {
    const ent = game.byName(&sim.world, name) orelse return;
    sim.world.get(tr.Transform3D, ent).?.pos = at;
}

fn enable(sim: *game.Sim, name: []const u8, on: bool) void {
    const ent = game.byName(&sim.world, name) orelse return;
    if (sim.world.get(r3d.PointLight, ent)) |l| l.enabled = on;
    if (sim.world.get(r3d.FogVolume, ent)) |v| v.enabled = on;
}

fn sun(sim: *game.Sim, on: bool) void {
    const ent = game.byName(&sim.world, "sun") orelse return;
    sim.world.get(r3d.DirectionalLight, ent).?.enabled = on;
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
