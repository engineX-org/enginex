//! Rendered check of screen space indirect lighting (`--ssil-check`, and `--ssil-ref` for its reference shot; both
//! need a window and a GPU). `checks/ssil.scene` is a white floor under a sun, a red wall at the back, a metal slab
//! on the floor, and parts that are moved in and out of the picture: two white walls facing each other (the sun
//! lights one and not the other) and a narrow red pillar.
//!
//! - Off: with `Environment.ssil` off, or the stage off in the graph, the shot equals the one the default graph (no
//!   stage) takes in the `--ssil-ref` run, to the byte.
//! - Bleed: the floor near the red wall is redder with the light on, the floor beyond the radius is not, and in
//!   between it falls off.
//! - Panel: a white wall in the sun brightens the white wall that faces it in the shade.
//! - Steady: the light does not grow over 120 still frames.
//! - Sky: a floor with nothing but a bright coloured sky above it is as bright with the light on as off.
//! - Metal: a metal slab takes no bounce.
//! - Stable: a still camera gives a still picture without TAA.
//! - Moving: a camera that moves keeps the bounce (the picture of the last frame is moved to where it is now).
//! - Resets: `resetHistory` and a camera cut drop what the stage kept, and it comes back.
//! - Modes: half size, TAA, a render scale below 1 and FSR2 show the bounce too.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const r3d = e.r3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

pub const scene_text: [:0]const u8 = @embedFile("checks/ssil.scene");

const dir = "zig-out/";

const Shot = enum {
    ref,
    a_off,
    a_d10,
    a_d60,
    a_d120,
    stage_off,
    e_on,
    e_off,
    c_on,
    c_off,
    j_move,
    j_static,
    j_off,
    h_settled,
    h_reset,
    h_next,
    h_recovered,
    cut_reset,
    cut_settled,
    half_on,
    taa_on,
    taa_off,
    rs_on,
    rs_off,
    fsr_on,
    fsr_off,
};

fn path(comptime s: Shot) [:0]const u8 {
    return dir ++ "ssil_" ++ @tagName(s) ++ ".png";
}

const n_shots = std.enums.values(Shot).len;
const frames_n = 8;

fn stillPng(on: bool, i: usize) [:0]const u8 {
    const S = struct {
        var bufs: [2][frames_n][64:0]u8 = undefined;
    };
    const buf = &S.bufs[@intFromBool(on)][i];
    const text = std.fmt.bufPrint(buf, dir ++ "ssil_still_{s}_{d}.png", .{ if (on) "on" else "off", i }) catch unreachable;
    buf[text.len] = 0;
    return buf[0..text.len :0];
}

/// A floor point 0.65 m from the red wall (its face is at z = -4), one 1.8 m from it and one 5.2 m from it: the
/// radius of the scene's Environment is 2.5 m.
const near_at = Vec3.v(0, 0, -3.35);
const mid_at = Vec3.v(0, 0, -2.2);
const far_at = Vec3.v(0, 0, 1.2);
/// On the top of the metal slab.
const metal_at = Vec3.v(2.5, 0.04, -3.2);
/// On the face of the wall that the sun does not reach, 1.2 m up.
const dark_at = Vec3.v(-2.4, 1.2, -1.0);
/// The floor 0.6 m in front of the pillar (its front face is at z = -2.35).
const pillar_floor = Vec3.v(0, 0, -1.75);
const hidden_y: f32 = -100;

const settle = 45;
/// Frames in each part of the run; see `step`.
const T = struct {
    const a_off = 8;
    const on = a_off + 1;
    const d10 = on + 10;
    const d60 = on + 60;
    const d120 = on + 120;
    const still_on = d120 + 1;
    const off2 = still_on + frames_n;
    const still_off = off2 + 2;
    const stage_off = still_off + frames_n;
    const stage_off_shot = stage_off + 8;
    const e_set = stage_off_shot + 1;
    const e_on = e_set + settle;
    const e_off_set = e_on + 1;
    const e_off = e_off_set + 8;
    const c_set = e_off + 1;
    const c_on = c_set + settle + 15;
    const c_off_set = c_on + 1;
    const c_off = c_off_set + 8;
    const j_set = c_off + 1;
    const j_start = j_set + settle + 15;
    const j_steps = 10;
    const j_move = j_start + j_steps;
    const j_static = j_move + settle + 15;
    const j_off_set = j_static + 1;
    const j_off = j_off_set + 8;
    const h_set = j_off + 1;
    const h_settled = h_set + settle + 30;
    const h_next = h_settled + 1;
    const h_recovered = h_settled + 40;
    const cut_set = h_recovered + 1;
    const cut_reset = cut_set + 1;
    const cut_settled = cut_reset + 70;
    const half_set = cut_settled + 1;
    const half_on = half_set + settle + 15;
    const taa_set = half_on + 1;
    const taa_on = taa_set + 90;
    const taa_off_set = taa_on + 1;
    const taa_off = taa_off_set + 40;
    const rs_set = taa_off + 1;
    const rs_on = rs_set + 90;
    const rs_off_set = rs_on + 1;
    const rs_off = rs_off_set + 40;
    const fsr_set = rs_off + 1;
    const fsr_on = fsr_set + 100;
    const fsr_off_set = fsr_on + 1;
    const fsr_off = fsr_off_set + 40;
    const end = fsr_off + 1;
};

/// The focus entity's x at the start of the moving camera shot, and the step of each frame.
const j_x0: f32 = -3;
const j_dx: f32 = 0.45;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The reference run: the default graph, no stage.
    ref: bool = false,
    /// The view and projection of the frame a shot was asked in, for finding points in it.
    vps: [n_shots]m3.Mat4 = @splat(m3.Mat4.identity),
    can_fsr2: bool = true,
    can_taa: bool = true,

    fn shot(self: *Check, comptime s: Shot) void {
        self.vps[@backingInt(s)] = r3d.render.frame.vp_still;
        gfx.requestScreenshot(path(s));
    }

    /// Call once per rendered frame after `r3d.beginFrame`. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (self.ref) {
            switch (k) {
                0 => setSsil(sim, false),
                8 => self.shot(.ref),
                16 => return 0,
                else => {},
            }
            return null;
        }
        switch (k) {
            0 => setSsil(sim, false),
            T.a_off => self.shot(.a_off),
            T.on => setSsil(sim, true),
            T.d10 => self.shot(.a_d10),
            T.d60 => self.shot(.a_d60),
            T.d120 => self.shot(.a_d120),
            T.still_on...T.still_on + frames_n - 1 => gfx.requestScreenshot(stillPng(true, k - T.still_on)),
            T.off2 => setSsil(sim, false),
            T.still_off...T.still_off + frames_n - 1 => gfx.requestScreenshot(stillPng(false, k - T.still_off)),
            T.stage_off => {
                setSsil(sim, true);
                setPass("ssil", false);
            },
            T.stage_off_shot => self.shot(.stage_off),
            // Nothing but the floor, under the sky.
            T.e_set => {
                setPass("ssil", true);
                setSky(sim, .{ 0.3, 2.5, 2.5 });
                place(sim, "wall red", Vec3.v(0, hidden_y, -4.2));
                place(sim, "metal", Vec3.v(2.5, hidden_y, -3.2));
            },
            T.e_on => self.shot(.e_on),
            T.e_off_set => setSsil(sim, false),
            T.e_off => self.shot(.e_off),
            // Two white walls, one in the sun and one in the shade.
            T.c_set => {
                setSky(sim, null);
                setSsil(sim, true);
                setRadius(sim, 6);
                place(sim, "wall lit", Vec3.v(2.6, 0, -1));
                place(sim, "wall dark", Vec3.v(-2.6, 0, -1));
            },
            T.c_on => self.shot(.c_on),
            T.c_off_set => setSsil(sim, false),
            T.c_off => self.shot(.c_off),
            // A narrow red pillar, and a camera that starts to the left of it.
            T.j_set => {
                setSsil(sim, true);
                setRadius(sim, 2.5);
                place(sim, "wall lit", Vec3.v(2.6, hidden_y, -1));
                place(sim, "wall dark", Vec3.v(-2.6, hidden_y, -1));
                place(sim, "pillar red", Vec3.v(0, 0, -2.5));
                place(sim, "focus", Vec3.v(j_x0, 0.8, -3));
            },
            T.j_start...T.j_move - 1 => place(sim, "focus", Vec3.v(j_x0 + j_dx * @as(f32, @floatFromInt(k - T.j_start + 1)), 0.8, -3)),
            T.j_move => {
                place(sim, "focus", Vec3.v(j_x0 + j_dx * @as(f32, @floatFromInt(T.j_steps)), 0.8, -3));
                self.shot(.j_move);
            },
            T.j_static => self.shot(.j_static),
            T.j_off_set => setSsil(sim, false),
            T.j_off => self.shot(.j_off),
            // The red wall again, with the camera where it was: a reset of the history, then a camera cut.
            T.h_set => {
                setSsil(sim, true);
                place(sim, "pillar red", Vec3.v(0, hidden_y, -2.5));
                place(sim, "wall red", Vec3.v(0, 0, -4.2));
                place(sim, "metal", Vec3.v(2.5, 0.02, -3.2));
                place(sim, "focus", Vec3.v(0, 0.8, -3));
            },
            T.h_settled => self.shot(.h_settled),
            T.h_settled + 1 => {
                r3d.render.resetHistory();
                self.shot(.h_reset);
            },
            T.h_next + 1 => self.shot(.h_next),
            T.h_recovered => self.shot(.h_recovered),
            T.cut_set => sim.setFirstPerson(true),
            T.cut_reset => self.shot(.cut_reset),
            T.cut_settled => self.shot(.cut_settled),
            T.half_set => {
                sim.setFirstPerson(false);
                setHalf(sim, true);
            },
            else => {},
        }
        return self.stepModes(sim, k);
    }

    /// Half size, then TAA, a render scale and FSR2 on the same view. Each is measured with the light on and off.
    fn stepModes(self: *Check, sim: *game.Sim, k: u32) ?u8 {
        switch (k) {
            T.half_on => {
                self.shot(.half_on);
                setHalf(sim, false);
            },
            T.taa_set => {
                gfx.addToGraph(.taa) catch |err| self.fail("addToGraph(.taa): {s}", .{@errorName(err)});
                gfx.setAntialiasing(.taa) catch |err| {
                    self.can_taa = false;
                    self.fail("setAntialiasing(.taa): {s}", .{@errorName(err)});
                };
            },
            T.taa_on => self.shot(.taa_on),
            T.taa_off_set => setSsil(sim, false),
            T.taa_off => self.shot(.taa_off),
            T.rs_set => {
                setSsil(sim, true);
                gfx.addToGraph(.render_scale) catch |err| self.fail("addToGraph(.render_scale): {s}", .{@errorName(err)});
                gfx.setUpscaler(.{ .render_scale = 0.6 }) catch |err| self.fail("setUpscaler(0.6): {s}", .{@errorName(err)});
            },
            T.rs_on => self.shot(.rs_on),
            T.rs_off_set => setSsil(sim, false),
            T.rs_off => self.shot(.rs_off),
            T.fsr_set => {
                setSsil(sim, true);
                if (!gfx.computeAvailable()) {
                    self.can_fsr2 = false;
                } else {
                    gfx.addToGraph(.fsr2) catch |err| self.fail("addToGraph(.fsr2): {s}", .{@errorName(err)});
                    gfx.setUpscaler(.{ .fsr2 = .balanced }) catch |err| self.fail("setUpscaler(fsr2): {s}", .{@errorName(err)});
                }
            },
            T.fsr_on => self.shot(.fsr_on),
            T.fsr_off_set => setSsil(sim, false),
            T.fsr_off => self.shot(.fsr_off),
            T.end => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [n_shots]?gfx.Rgba = @splat(null);
        defer for (imgs) |maybe| if (maybe) |img| img.deinit();
        inline for (comptime std.enums.values(Shot)) |s| {
            if (!(s == .fsr_on or s == .fsr_off) or self.can_fsr2) {
                if (!(s == .taa_on or s == .taa_off) or self.can_taa) {
                    imgs[@backingInt(s)] = gfx.readImageFile(path(s)) orelse return self.unreadable();
                }
            }
        }
        const ref = imgs[@backingInt(Shot.ref)].?;
        for (imgs) |maybe| if (maybe) |img| if (img.w != ref.w or img.h != ref.h) {
            self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ img.w, img.h, ref.w, ref.h });
            return 1;
        };
        const a_off = imgs[@backingInt(Shot.a_off)].?;
        const a_on = imgs[@backingInt(Shot.a_d120)].?;
        const w = ref.w;
        const h = ref.h;
        const floor = floorRoi(a_on);
        const vp_a = self.vps[@backingInt(Shot.a_d120)];

        // Off: byte for byte what the graph without the stage draws.
        const stage_off = imgs[@backingInt(Shot.stage_off)].?;
        const same_env = std.mem.eql(u8, a_off.px, ref.px);
        const same_stage = std.mem.eql(u8, stage_off.px, ref.px);
        std.debug.print("hero3d: ssil check: off equals the graph without the stage: environment off {}, stage off {}\n", .{ same_env, same_stage });
        if (!same_env) self.fail("with Environment.ssil off the picture differs from the graph without the stage ({d:.3} levels)", .{meanAbs(a_off, ref)});
        if (!same_stage) self.fail("with the stage off the picture differs from the graph without the stage ({d:.3} levels)", .{meanAbs(stage_off, ref)});

        // Bleed: red near the wall, less farther, nothing beyond the radius.
        const near = pixelOf(vp_a, near_at, w, h);
        const mid = pixelOf(vp_a, mid_at, w, h);
        const far = pixelOf(vp_a, far_at, w, h);
        const gain_near = tint(rgbAround(a_on, near, 4)) - tint(rgbAround(a_off, near, 4));
        const gain_mid = tint(rgbAround(a_on, mid, 4)) - tint(rgbAround(a_off, mid, 4));
        const gain_far = tint(rgbAround(a_on, far, 4)) - tint(rgbAround(a_off, far, 4));
        std.debug.print("hero3d: ssil check: bleed: the floor is redder (red minus blue) by {d:.1} levels 0.65 m from the red wall, {d:.1} at 1.8 m and {d:.1} at 5.2 m (radius 2.5 m)\n", .{ gain_near, gain_mid, gain_far });
        if (gain_near < min_bleed) self.fail("the floor 0.65 m from the red wall is only {d:.1} levels redder, wanted {d:.0}", .{ gain_near, min_bleed });
        if (gain_mid > 0.6 * gain_near) self.fail("the bleed does not fall off: {d:.1} levels at 1.8 m against {d:.1} at 0.65 m", .{ gain_mid, gain_near });
        if (@abs(gain_far) > 3) self.fail("the floor beyond the radius changed by {d:.1} levels of red", .{gain_far});

        // Metal takes no bounce: the slab is where the floor is redder, and unchanged.
        const metal = pixelOf(vp_a, metal_at, w, h);
        const metal_diff = maxAbsAround(a_on, a_off, metal, 5);
        std.debug.print("hero3d: ssil check: metal: the slab differs by at most {d} levels with the light on and off\n", .{metal_diff});
        if (metal_diff > 2) self.fail("a metal slab changed by {d} levels with the indirect light on", .{metal_diff});

        // Steady: the picture does not keep growing.
        const d10 = imgs[@backingInt(Shot.a_d10)].?;
        const d60 = imgs[@backingInt(Shot.a_d60)].?;
        const lum10 = lumaAround(d10, near, 12);
        const lum60 = lumaAround(d60, near, 12);
        const lum120 = lumaAround(a_on, near, 12);
        const lum_off = lumaAround(a_off, near, 12);
        std.debug.print("hero3d: ssil check: steady: brightness near the wall {d:.2} at frame 10, {d:.2} at 60, {d:.2} at 120; {d:.2} with the light off\n", .{ lum10, lum60, lum120, lum_off });
        if (lum120 > 1.05 * lum10) self.fail("the picture near the wall grew from {d:.2} at frame 10 to {d:.2} at frame 120", .{ lum10, lum120 });
        if (lum120 > 1.03 * lum60) self.fail("the picture near the wall was still growing: {d:.2} at frame 60 and {d:.2} at frame 120", .{ lum60, lum120 });
        if (lum120 > 1.25 * lum_off) self.fail("the picture near the wall is {d:.2} with the light and {d:.2} without: the bounce is out of proportion", .{ lum120, lum_off });

        // Sky: a floor under nothing but the sky.
        const e_on = imgs[@backingInt(Shot.e_on)].?;
        const e_off = imgs[@backingInt(Shot.e_off)].?;
        const sky_mean = meanAbsIn(e_on, e_off, floor);
        const sky_max = maxAbsIn(e_on, e_off, floor);
        std.debug.print("hero3d: ssil check: sky: an open floor differs by {d:.4} levels on average and {d} at most with the light on and off\n", .{ sky_mean, sky_max });
        if (sky_mean > 0.05 or sky_max > 2) self.fail("a floor under only the sky changed by {d:.4} levels on average and {d} at most", .{ sky_mean, sky_max });

        // Panel: the white wall in the shade is brighter with the sun's wall opposite.
        const c_on = imgs[@backingInt(Shot.c_on)].?;
        const c_off = imgs[@backingInt(Shot.c_off)].?;
        const vp_c = self.vps[@backingInt(Shot.c_on)];
        const dark = pixelOf(vp_c, dark_at, w, h);
        const dark_on = lumaAround(c_on, dark, 6);
        const dark_off = lumaAround(c_off, dark, 6);
        std.debug.print("hero3d: ssil check: panel: the wall in the shade is {d:.1} bright with the light on and {d:.1} with it off ({d:.2}x)\n", .{ dark_on, dark_off, dark_on / @max(dark_off, 1e-3) });
        if (dark_on < dark_off * 1.05 or dark_on < dark_off + 3) self.fail("the wall in the shade is {d:.1} bright with the light on and {d:.1} off, wanted 5% more", .{ dark_on, dark_off });

        // Stable: a still camera.
        const still_on = still(true) orelse return self.unreadable();
        const still_off = still(false) orelse return self.unreadable();
        std.debug.print("hero3d: ssil check: still camera: change from frame to frame {d:.4} levels with the light on, {d:.4} off\n", .{ still_on, still_off });
        if (still_on > max_still) self.fail("a still picture changes by {d:.4} levels from one frame to the next with the light on, wanted at most {d:.2}", .{ still_on, max_still });

        // Moving: a camera on the move keeps the bounce.
        const j_move = imgs[@backingInt(Shot.j_move)].?;
        const j_static = imgs[@backingInt(Shot.j_static)].?;
        const j_off = imgs[@backingInt(Shot.j_off)].?;
        const pj = pixelOf(self.vps[@backingInt(Shot.j_static)], pillar_floor, w, h);
        const pj_move = pixelOf(self.vps[@backingInt(Shot.j_move)], pillar_floor, w, h);
        const base_j = tint(rgbAround(j_off, pj, 3));
        const gain_static = tint(rgbAround(j_static, pj, 3)) - base_j;
        const gain_move = tint(rgbAround(j_move, pj_move, 3)) - base_j;
        std.debug.print("hero3d: ssil check: moving camera: the floor in front of the red pillar is redder by {d:.1} levels while the camera moves {d:.1} m a frame and {d:.1} when it stands still\n", .{ gain_move, j_dx, gain_static });
        if (gain_static < min_bleed * 0.5) self.fail("the floor in front of the red pillar is only {d:.1} levels redder with the camera still", .{gain_static});
        if (gain_move < 0.6 * gain_static) self.fail("with the camera moving the bounce is {d:.1} levels of red against {d:.1} still: the picture of the last frame is not moved to where it is now", .{ gain_move, gain_static });

        // Resets.
        const h_settled = imgs[@backingInt(Shot.h_settled)].?;
        const h_reset = imgs[@backingInt(Shot.h_reset)].?;
        const h_recovered = imgs[@backingInt(Shot.h_recovered)].?;
        const h_next = imgs[@backingInt(Shot.h_next)].?;
        const hv = self.vps[@backingInt(Shot.h_settled)];
        const hn = pixelOf(hv, near_at, w, h);
        const base_h = tint(rgbAround(a_off, hn, 4));
        const g_settled = tint(rgbAround(h_settled, hn, 4)) - base_h;
        const g_reset = tint(rgbAround(h_reset, hn, 4)) - base_h;
        const g_next = tint(rgbAround(h_next, hn, 4)) - base_h;
        const g_recovered = tint(rgbAround(h_recovered, hn, 4)) - base_h;
        std.debug.print("hero3d: ssil check: resetHistory: the bounce is {d:.1} levels settled, {d:.1} in the frame of the reset, {d:.1} in the next and {d:.1} 40 frames on\n", .{ g_settled, g_reset, g_next, g_recovered });
        if (g_settled < min_bleed) self.fail("the bounce near the wall is only {d:.1} levels before the reset", .{g_settled});
        if (g_reset > 0.35 * g_settled) self.fail("the frame of resetHistory still has {d:.1} of the {d:.1} levels of bounce: the history was not dropped", .{ g_reset, g_settled });
        if (g_recovered < 0.8 * g_settled) self.fail("40 frames after the reset the bounce is {d:.1} levels, wanted {d:.1}", .{ g_recovered, 0.8 * g_settled });
        const cut_reset = imgs[@backingInt(Shot.cut_reset)].?;
        const cut_settled = imgs[@backingInt(Shot.cut_settled)].?;
        const cn = pixelOf(self.vps[@backingInt(Shot.cut_reset)], near_at, w, h);
        const cn2 = pixelOf(self.vps[@backingInt(Shot.cut_settled)], near_at, w, h);
        const g_cut = tint(rgbAround(cut_reset, cn, 4)) - base_h;
        const g_cut_settled = tint(rgbAround(cut_settled, cn2, 4)) - base_h;
        std.debug.print("hero3d: ssil check: camera cut: the bounce is {d:.1} levels in the first frame of the new view and {d:.1} when settled\n", .{ g_cut, g_cut_settled });
        if (g_cut_settled < 0.5 * g_settled) self.fail("after the cut the bounce settles at {d:.1} levels, wanted {d:.1}", .{ g_cut_settled, 0.5 * g_settled });
        if (g_cut > 0.35 * g_cut_settled) self.fail("the first frame after a camera cut has {d:.1} of the {d:.1} levels of bounce: the history was not dropped", .{ g_cut, g_cut_settled });

        // Modes.
        const half_on = imgs[@backingInt(Shot.half_on)].?;
        const g_half = tint(rgbAround(half_on, pixelOf(self.vps[@backingInt(Shot.half_on)], near_at, w, h), 4)) - base_h;
        std.debug.print("hero3d: ssil check: half size: the bounce is {d:.1} levels, {d:.1} at full size\n", .{ g_half, g_settled });
        if (g_half < 0.6 * g_settled) self.fail("at half size the bounce is {d:.1} levels, wanted at least {d:.1}", .{ g_half, 0.6 * g_settled });
        self.mode("TAA", self.can_taa, imgs[@backingInt(Shot.taa_on)], imgs[@backingInt(Shot.taa_off)], .taa_on, .taa_off, g_settled);
        self.mode("a render scale of 0.6", true, imgs[@backingInt(Shot.rs_on)], imgs[@backingInt(Shot.rs_off)], .rs_on, .rs_off, g_settled);
        self.mode("FSR2", self.can_fsr2, imgs[@backingInt(Shot.fsr_on)], imgs[@backingInt(Shot.fsr_off)], .fsr_on, .fsr_off, g_settled);

        if (!self.failed) std.debug.print("hero3d: ssil check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn mode(self: *Check, name: []const u8, available: bool, on: ?gfx.Rgba, off: ?gfx.Rgba, comptime s_on: Shot, comptime s_off: Shot, settled: f32) void {
        _ = s_off;
        if (!available) {
            std.debug.print("hero3d: ssil check: {s}: not available on this device, skipped\n", .{name});
            return;
        }
        const a = on orelse return;
        const b = off orelse return;
        const px = pixelOf(self.vps[@backingInt(s_on)], near_at, a.w, a.h);
        const g = tint(rgbAround(a, px, 6)) - tint(rgbAround(b, px, 6));
        std.debug.print("hero3d: ssil check: {s}: the floor near the wall is {d:.1} levels redder with the light on ({d:.1} in the plain picture)\n", .{ name, g, settled });
        if (g < 0.5 * settled) self.fail("with {s} the bounce is {d:.1} levels, wanted at least {d:.1}", .{ name, g, 0.5 * settled });
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --ssil-ref has to run first)", .{});
        return 1;
    }
};

/// The least red (red minus blue, in levels) the floor 0.65 m from the red wall takes from the bounce.
const min_bleed: f32 = 8;
/// The most a still picture may change from one frame to the next, in levels, without TAA.
const max_still: f32 = 0.05;

/// The mean change from frame to frame over the series, in levels.
fn still(on: bool) ?f32 {
    var sum: f32 = 0;
    var i: usize = 0;
    while (i + 1 < frames_n) : (i += 1) {
        const a = gfx.readImageFile(stillPng(on, i)) orelse return null;
        defer a.deinit();
        const b = gfx.readImageFile(stillPng(on, i + 1)) orelse return null;
        defer b.deinit();
        sum += meanAbsIn(a, b, floorRoi(a));
    }
    return sum / (frames_n - 1);
}

const Roi = struct { x0: usize, x1: usize, y0: usize, y1: usize };

/// The floor of the picture: the lower part, clear of the HUD.
fn floorRoi(img: gfx.Rgba) Roi {
    return .{ .x0 = img.w / 8, .x1 = img.w * 7 / 8, .y0 = img.h * 6 / 10, .y1 = img.h - 40 };
}

fn setHalf(sim: *game.Sim, on: bool) void {
    const ent = game.byName(&sim.world, "environment") orelse return;
    if (sim.world.get(r3d.Environment, ent)) |env| env.ssil_half_resolution = on;
}

fn setRadius(sim: *game.Sim, metres: f32) void {
    const ent = game.byName(&sim.world, "environment") orelse return;
    if (sim.world.get(r3d.Environment, ent)) |env| env.ssil_radius = metres;
}

fn setSsil(sim: *game.Sim, on: bool) void {
    const ent = game.byName(&sim.world, "environment") orelse return;
    if (sim.world.get(r3d.Environment, ent)) |env| env.ssil = on;
}

/// A sky of one colour (given in linear light, stored as sRGB), or the scene's own.
fn setSky(sim: *game.Sim, colour: ?[3]f32) void {
    const ent = game.byName(&sim.world, "environment") orelse return;
    const env = sim.world.get(r3d.Environment, ent) orelse return;
    if (colour) |c| {
        const col = e.math.Color.fromLinear(c[0], c[1], c[2]);
        env.zenith = col;
        env.horizon = col;
        env.ground = col;
    } else {
        env.zenith = e.math.Color.rgb(0.68820333, 0.76431364, 0.8553662);
        env.horizon = e.math.Color.rgb(0.7716357, 0.8205323, 0.8762218);
        env.ground = e.math.Color.rgb(0.5142316, 0.5263194, 0.5532369);
    }
}

fn setPass(name: []const u8, on: bool) void {
    _ = gfx.setPassEnabled(name, on);
}

fn place(sim: *game.Sim, name: []const u8, at: Vec3) void {
    const ent = game.byName(&sim.world, name) orelse return;
    sim.world.get(tr.Transform3D, ent).?.pos = at;
}

fn pixelOf(vp: m3.Mat4, at: Vec3, w: usize, h: usize) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(h))),
    };
}

/// Mean colour (0..255) of the square of side 2 * `r` + 1 around `at`.
fn rgbAround(img: gfx.Rgba, at: [2]i32, r: i32) [3]f32 {
    var sum = [3]f32{ 0, 0, 0 };
    var n: f32 = 0;
    var j: i32 = -r;
    while (j <= r) : (j += 1) {
        var i: i32 = -r;
        while (i <= r) : (i += 1) {
            const xx = std.math.clamp(at[0] + i, 0, @as(i32, @intCast(img.w)) - 1);
            const yy = std.math.clamp(at[1] + j, 0, @as(i32, @intCast(img.h)) - 1);
            const o = (@as(usize, @intCast(yy)) * img.w + @as(usize, @intCast(xx))) * 4;
            for (0..3) |ch| sum[ch] += @floatFromInt(img.px[o + ch]);
            n += 1;
        }
    }
    return .{ sum[0] / n, sum[1] / n, sum[2] / n };
}

/// How red a colour is: red minus blue, in levels.
fn tint(c: [3]f32) f32 {
    return c[0] - c[2];
}

fn lumaAround(img: gfx.Rgba, at: [2]i32, r: i32) f32 {
    const c = rgbAround(img, at, r);
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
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

fn maxAbsIn(a: gfx.Rgba, b: gfx.Rgba, r: Roi) i32 {
    var most: i32 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * a.w + x) * 4;
            for (0..3) |ch| most = @max(most, @as(i32, @intCast(@abs(@as(i32, a.px[o + ch]) - @as(i32, b.px[o + ch])))));
        }
    }
    return most;
}

/// The most the two images differ in the square around `at`.
fn maxAbsAround(a: gfx.Rgba, b: gfx.Rgba, at: [2]i32, r: i32) i32 {
    const x0: usize = @intCast(std.math.clamp(at[0] - r, 0, @as(i32, @intCast(a.w)) - 1));
    const x1: usize = @intCast(std.math.clamp(at[0] + r + 1, 1, @as(i32, @intCast(a.w))));
    const y0: usize = @intCast(std.math.clamp(at[1] - r, 0, @as(i32, @intCast(a.h)) - 1));
    const y1: usize = @intCast(std.math.clamp(at[1] + r + 1, 1, @as(i32, @intCast(a.h))));
    return maxAbsIn(a, b, .{ .x0 = x0, .x1 = x1, .y0 = y0, .y1 = y1 });
}
