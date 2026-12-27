//! Rendered check of screen space indirect lighting (`checks3d --check=ssil`, and `--run=ref` for its reference shot; both
//! need a window and a GPU). `scenes/ssil.scene` is a white floor under a sun, a red wall at the back, a metal slab
//! on the floor, and parts that are moved in and out of the picture: two white walls facing each other (the sun
//! lights one and not the other) and a narrow red pillar.
//!
//! - Off: with the stage off in the graph, the shot equals the one the default graph (no
//!   stage) takes in the `--run=ref` run, to the byte.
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
//! - Fade in: with the light switched on in a settled still view (the stage enabled in the graph),
//!   the picture adds light from the first frames on, is within a bound of the picture of a history that started
//!   fresh (a reset, what a camera cut does) after the frames that history needs to converge plus the fade, and no
//!   16 x 16 block changes by more between two frames than it does in a camera cut. A resize (half size) starts
//!   fresh the same way.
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
    fade_ref,
};

fn path(comptime s: Shot) [:0]const u8 {
    return dir ++ "ssil_" ++ @tagName(s) ++ ".png";
}

const n_shots = std.enums.values(Shot).len;
const frames_n = 8;

/// The frames of a fade series: the shot of every frame from the one in which the light is switched on (or its history reset).
const fade_n = 41;
const FadeStart = enum { stage_switched_on, pass_switched_on, history_reset, half_size };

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
    const fade_settle = 30;
    const fade_env = still_off + frames_n + fade_settle;
    const fade_stage_off = fade_env + fade_n + 60;
    const fade_stage = fade_stage_off + fade_settle;
    const fade_reset = fade_stage + fade_n + 60;
    const fade_ref = fade_reset + fade_n + 100;
    const fade_half = fade_ref + 2;
    const fade_half_end = fade_half + fade_n + 1;
    const stage_off = fade_half_end + 1;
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
    can_taa: bool = true,

    fn shot(self: *Check, gx: *gfx.Gfx, comptime s: Shot) void {
        self.vps[@backingInt(s)] = render3d.render.frame.vp_still;
        gx.requestScreenshot(path(s));
    }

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
                0 => setSsil(.{ .world = world, .on = false }),
                8 => self.shot(gx, .ref),
                16 => return 0,
                else => {},
            }
            return null;
        }
        switch (k) {
            0 => setSsil(.{ .world = world, .on = false }),
            T.a_off => self.shot(gx, .a_off),
            T.on => setSsil(.{ .world = world, .on = true }),
            T.d10 => self.shot(gx, .a_d10),
            T.d60 => self.shot(gx, .a_d60),
            T.d120 => self.shot(gx, .a_d120),
            T.still_on...T.still_on + frames_n - 1 => gx.requestScreenshot(Check.stillPng(.{ .on = true, .i = k - T.still_on })),
            T.off2 => setSsil(.{ .world = world, .on = false }),
            T.still_off...T.still_off + frames_n - 1 => gx.requestScreenshot(Check.stillPng(.{ .on = false, .i = k - T.still_off })),
            T.fade_env => setSsil(.{ .world = world, .on = true }),
            T.fade_stage_off => setPass(.{ .gfx = gx, .name = "ssil", .on = false }),
            T.fade_stage => setPass(.{ .gfx = gx, .name = "ssil", .on = true }),
            T.fade_reset => render3d.render.resetHistory(),
            T.fade_ref => self.shot(gx, .fade_ref),
            T.fade_half => setHalf(.{ .world = world, .on = true }),
            T.fade_half_end => setHalf(.{ .world = world, .on = false }),
            T.stage_off => {
                setSsil(.{ .world = world, .on = true });
                setPass(.{ .gfx = gx, .name = "ssil", .on = false });
            },
            T.stage_off_shot => self.shot(gx, .stage_off),
            // Nothing but the floor, under the sky.
            T.e_set => {
                setPass(.{ .gfx = gx, .name = "ssil", .on = true });
                setSky(world, .{ 0.3, 2.5, 2.5 });
                place(world, "wall red", Vec3.v(0, hidden_y, -4.2));
                place(world, "metal", Vec3.v(2.5, hidden_y, -3.2));
            },
            T.e_on => self.shot(gx, .e_on),
            T.e_off_set => setSsil(.{ .world = world, .on = false }),
            T.e_off => self.shot(gx, .e_off),
            // Two white walls, one in the sun and one in the shade.
            T.c_set => {
                setSky(world, null);
                setSsil(.{ .world = world, .on = true });
                setRadius(world, 6);
                place(world, "wall lit", Vec3.v(2.6, 0, -1));
                place(world, "wall dark", Vec3.v(-2.6, 0, -1));
            },
            T.c_on => self.shot(gx, .c_on),
            T.c_off_set => setSsil(.{ .world = world, .on = false }),
            T.c_off => self.shot(gx, .c_off),
            // A narrow red pillar, and a camera that starts to the left of it.
            T.j_set => {
                setSsil(.{ .world = world, .on = true });
                setRadius(world, 2.5);
                place(world, "wall lit", Vec3.v(2.6, hidden_y, -1));
                place(world, "wall dark", Vec3.v(-2.6, hidden_y, -1));
                place(world, "pillar red", Vec3.v(0, 0, -2.5));
                place(world, "focus", Vec3.v(j_x0, 0.8, -3));
            },
            T.j_start...T.j_move - 1 => place(world, "focus", Vec3.v(j_x0 + j_dx * @as(f32, @floatFromInt(k - T.j_start + 1)), 0.8, -3)),
            T.j_move => {
                place(world, "focus", Vec3.v(j_x0 + j_dx * @as(f32, @floatFromInt(T.j_steps)), 0.8, -3));
                self.shot(gx, .j_move);
            },
            T.j_static => self.shot(gx, .j_static),
            T.j_off_set => setSsil(.{ .world = world, .on = false }),
            T.j_off => self.shot(gx, .j_off),
            // The red wall again, with the camera where it was: a reset of the history, then a camera cut.
            T.h_set => {
                setSsil(.{ .world = world, .on = true });
                place(world, "pillar red", Vec3.v(0, hidden_y, -2.5));
                place(world, "wall red", Vec3.v(0, 0, -4.2));
                place(world, "metal", Vec3.v(2.5, 0.02, -3.2));
                place(world, "focus", Vec3.v(0, 0.8, -3));
            },
            T.h_settled => self.shot(gx, .h_settled),
            T.h_settled + 1 => {
                render3d.render.resetHistory();
                self.shot(gx, .h_reset);
            },
            T.h_next + 1 => self.shot(gx, .h_next),
            T.h_recovered => self.shot(gx, .h_recovered),
            T.cut_set => common.setFirstPerson(.{ .world = world, .on = true }),
            T.cut_reset => self.shot(gx, .cut_reset),
            T.cut_settled => self.shot(gx, .cut_settled),
            T.half_set => {
                common.setFirstPerson(.{ .world = world, .on = false });
                setHalf(.{ .world = world, .on = true });
            },
            else => {},
        }
        if (k + 1 >= T.fade_env and k + 1 < T.fade_env + fade_n) gx.requestScreenshot(Check.fadePng(.stage_switched_on, k + 1 - T.fade_env));
        if (k + 1 >= T.fade_stage and k + 1 < T.fade_stage + fade_n) gx.requestScreenshot(Check.fadePng(.pass_switched_on, k + 1 - T.fade_stage));
        if (k + 1 >= T.fade_reset and k + 1 < T.fade_reset + fade_n) gx.requestScreenshot(Check.fadePng(.history_reset, k + 1 - T.fade_reset));
        if (k + 1 >= T.fade_half and k + 1 < T.fade_half + fade_n) gx.requestScreenshot(Check.fadePng(.half_size, k + 1 - T.fade_half));
        return self.stepModes(world, k);
    }

    /// Half size, then TAA, a render scale and FSR2 on the same view. Each is measured with the light on and off.
    fn stepModes(self: *Check, world: *ecs.World, k: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        switch (k) {
            T.half_on => {
                self.shot(gx, .half_on);
                setHalf(.{ .world = world, .on = false });
            },
            T.taa_set => {
                gx.addToGraph(.taa) catch |err| self.fail("addToGraph(.taa): {s}", .{@errorName(err)});
                gx.setAntialiasing(.taa) catch |err| {
                    self.can_taa = false;
                    self.fail("setAntialiasing(.taa): {s}", .{@errorName(err)});
                };
            },
            T.taa_on => self.shot(gx, .taa_on),
            T.taa_off_set => setSsil(.{ .world = world, .on = false }),
            T.taa_off => self.shot(gx, .taa_off),
            T.rs_set => {
                setSsil(.{ .world = world, .on = true });
                gx.addToGraph(.render_scale) catch |err| self.fail("addToGraph(.render_scale): {s}", .{@errorName(err)});
                gx.setUpscaler(.{ .render_scale = 0.6 }) catch |err| self.fail("setUpscaler(0.6): {s}", .{@errorName(err)});
            },
            T.rs_on => self.shot(gx, .rs_on),
            T.rs_off_set => setSsil(.{ .world = world, .on = false }),
            T.rs_off => self.shot(gx, .rs_off),
            T.fsr_set => {
                setSsil(.{ .world = world, .on = true });
                gx.addToGraph(.fsr2) catch |err| self.fail("addToGraph(.fsr2): {s}", .{@errorName(err)});
                gx.setUpscaler(.{ .fsr2 = .balanced }) catch |err| self.fail("setUpscaler(fsr2): {s}", .{@errorName(err)});
            },
            T.fsr_on => self.shot(gx, .fsr_on),
            T.fsr_off_set => setSsil(.{ .world = world, .on = false }),
            T.fsr_off => self.shot(gx, .fsr_off),
            T.end => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [n_shots]?gfx.Rgba = @splat(null);
        defer for (imgs) |maybe| if (maybe) |img| img.deinit();
        inline for (comptime std.enums.values(Shot)) |s| {
            if (!(s == .taa_on or s == .taa_off) or self.can_taa) {
                imgs[@backingInt(s)] = gfx.readImageFile(path(s)) orelse return self.unreadable();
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
        log.debug("checks3d: ssil check: off equals the graph without the stage: environment off {}, stage off {}\n", .{ same_env, same_stage });
        if (!same_env) self.fail("with the stage switched off the picture differs from the graph without the stage ({d:.3} levels)", .{meanAbs(a_off, ref)});
        if (!same_stage) self.fail("with the stage off the picture differs from the graph without the stage ({d:.3} levels)", .{meanAbs(stage_off, ref)});

        // Bleed: red near the wall, less farther, nothing beyond the radius.
        const near = pixelOf(vp_a, near_at, w, h);
        const mid = pixelOf(vp_a, mid_at, w, h);
        const far = pixelOf(vp_a, far_at, w, h);
        const gain_near = tint(rgbAround(a_on, near, 4)) - tint(rgbAround(a_off, near, 4));
        const gain_mid = tint(rgbAround(a_on, mid, 4)) - tint(rgbAround(a_off, mid, 4));
        const gain_far = tint(rgbAround(a_on, far, 4)) - tint(rgbAround(a_off, far, 4));
        log.debug("checks3d: ssil check: bleed: the floor is redder (red minus blue) by {d:.1} levels 0.65 m from the red wall, {d:.1} at 1.8 m and {d:.1} at 5.2 m (radius 2.5 m)\n", .{ gain_near, gain_mid, gain_far });
        if (gain_near < min_bleed) self.fail("the floor 0.65 m from the red wall is only {d:.1} levels redder, wanted {d:.0}", .{ gain_near, min_bleed });
        if (gain_mid > 0.6 * gain_near) self.fail("the bleed does not fall off: {d:.1} levels at 1.8 m against {d:.1} at 0.65 m", .{ gain_mid, gain_near });
        if (@abs(gain_far) > 3) self.fail("the floor beyond the radius changed by {d:.1} levels of red", .{gain_far});

        // Metal takes no bounce: the slab is where the floor is redder, and unchanged.
        const metal = pixelOf(vp_a, metal_at, w, h);
        const metal_diff = maxAbsAround(a_on, a_off, metal, 5);
        log.debug("checks3d: ssil check: metal: the slab differs by at most {d} levels with the light on and off\n", .{metal_diff});
        if (metal_diff > 2) self.fail("a metal slab changed by {d} levels with the indirect light on", .{metal_diff});

        // Steady: the picture does not keep growing.
        const d10 = imgs[@backingInt(Shot.a_d10)].?;
        const d60 = imgs[@backingInt(Shot.a_d60)].?;
        const lum10 = lumaAround(d10, near, 12);
        const lum60 = lumaAround(d60, near, 12);
        const lum120 = lumaAround(a_on, near, 12);
        const lum_off = lumaAround(a_off, near, 12);
        log.debug("checks3d: ssil check: steady: brightness near the wall {d:.2} at frame 10, {d:.2} at 60, {d:.2} at 120; {d:.2} with the light off\n", .{ lum10, lum60, lum120, lum_off });
        if (lum120 > 1.05 * lum10) self.fail("the picture near the wall grew from {d:.2} at frame 10 to {d:.2} at frame 120", .{ lum10, lum120 });
        if (lum120 > 1.03 * lum60) self.fail("the picture near the wall was still growing: {d:.2} at frame 60 and {d:.2} at frame 120", .{ lum60, lum120 });
        if (lum120 > 1.25 * lum_off) self.fail("the picture near the wall is {d:.2} with the light and {d:.2} without: the bounce is out of proportion", .{ lum120, lum_off });

        // Sky: a floor under nothing but the sky.
        const e_on = imgs[@backingInt(Shot.e_on)].?;
        const e_off = imgs[@backingInt(Shot.e_off)].?;
        const sky_mean = meanAbsIn(e_on, e_off, floor);
        const sky_max = maxAbsIn(e_on, e_off, floor);
        log.debug("checks3d: ssil check: sky: an open floor differs by {d:.4} levels on average and {d} at most with the light on and off\n", .{ sky_mean, sky_max });
        if (sky_mean > 0.05 or sky_max > 2) self.fail("a floor under only the sky changed by {d:.4} levels on average and {d} at most", .{ sky_mean, sky_max });

        // Panel: the white wall in the shade is brighter with the sun's wall opposite.
        const c_on = imgs[@backingInt(Shot.c_on)].?;
        const c_off = imgs[@backingInt(Shot.c_off)].?;
        const vp_c = self.vps[@backingInt(Shot.c_on)];
        const dark = pixelOf(vp_c, dark_at, w, h);
        const dark_on = lumaAround(c_on, dark, 6);
        const dark_off = lumaAround(c_off, dark, 6);
        log.debug("checks3d: ssil check: panel: the wall in the shade is {d:.1} bright with the light on and {d:.1} with it off ({d:.2}x)\n", .{ dark_on, dark_off, dark_on / @max(dark_off, 1e-3) });
        if (dark_on < dark_off * 1.05 or dark_on < dark_off + 3) self.fail("the wall in the shade is {d:.1} bright with the light on and {d:.1} off, wanted 5% more", .{ dark_on, dark_off });

        // Stable: a still camera.
        const still_on = still(.{ .on = true }) orelse return self.unreadable();
        const still_off = still(.{ .on = false }) orelse return self.unreadable();
        log.debug("checks3d: ssil check: still camera: change from frame to frame {d:.4} levels with the light on, {d:.4} off\n", .{ still_on, still_off });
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
        log.debug("checks3d: ssil check: moving camera: the floor in front of the red pillar is redder by {d:.1} levels while the camera moves {d:.1} m a frame and {d:.1} when it stands still\n", .{ gain_move, j_dx, gain_static });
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
        log.debug("checks3d: ssil check: resetHistory: the bounce is {d:.1} levels settled, {d:.1} in the frame of the reset, {d:.1} in the next and {d:.1} 40 frames on\n", .{ g_settled, g_reset, g_next, g_recovered });
        if (g_settled < min_bleed) self.fail("the bounce near the wall is only {d:.1} levels before the reset", .{g_settled});
        if (g_reset > 0.35 * g_settled) self.fail("the frame of resetHistory still has {d:.1} of the {d:.1} levels of bounce: the history was not dropped", .{ g_reset, g_settled });
        if (g_recovered < 0.8 * g_settled) self.fail("40 frames after the reset the bounce is {d:.1} levels, wanted {d:.1}", .{ g_recovered, 0.8 * g_settled });
        const cut_reset = imgs[@backingInt(Shot.cut_reset)].?;
        const cut_settled = imgs[@backingInt(Shot.cut_settled)].?;
        const cn = pixelOf(self.vps[@backingInt(Shot.cut_reset)], near_at, w, h);
        const cn2 = pixelOf(self.vps[@backingInt(Shot.cut_settled)], near_at, w, h);
        const g_cut = tint(rgbAround(cut_reset, cn, 4)) - base_h;
        const g_cut_settled = tint(rgbAround(cut_settled, cn2, 4)) - base_h;
        log.debug("checks3d: ssil check: camera cut: the bounce is {d:.1} levels in the first frame of the new view and {d:.1} when settled\n", .{ g_cut, g_cut_settled });
        if (g_cut_settled < 0.5 * g_settled) self.fail("after the cut the bounce settles at {d:.1} levels, wanted {d:.1}", .{ g_cut_settled, 0.5 * g_settled });
        if (g_cut > 0.35 * g_cut_settled) self.fail("the first frame after a camera cut has {d:.1} of the {d:.1} levels of bounce: the history was not dropped", .{ g_cut, g_cut_settled });

        // Modes.
        const half_on = imgs[@backingInt(Shot.half_on)].?;
        const g_half = tint(rgbAround(half_on, pixelOf(self.vps[@backingInt(Shot.half_on)], near_at, w, h), 4)) - base_h;
        log.debug("checks3d: ssil check: half size: the bounce is {d:.1} levels, {d:.1} at full size\n", .{ g_half, g_settled });
        if (g_half < 0.6 * g_settled) self.fail("at half size the bounce is {d:.1} levels, wanted at least {d:.1}", .{ g_half, 0.6 * g_settled });
        self.mode(.{ .name = "TAA", .available = self.can_taa, .imgs = &imgs, .on = .taa_on, .off = .taa_off, .settled = g_settled });
        self.mode(.{ .name = "a render scale of 0.6", .imgs = &imgs, .on = .rs_on, .off = .rs_off, .settled = g_settled });
        self.mode(.{ .name = "FSR2", .imgs = &imgs, .on = .fsr_on, .off = .fsr_off, .settled = g_settled });

        self.evalFade(.{ .settled = imgs[@backingInt(Shot.fade_ref)].?, .a_on = a_on, .off = a_off, .near = near, .g_settled = g_settled }) orelse return self.unreadable();

        if (!self.failed) log.debug("checks3d: ssil check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    /// The fade-in series (see the header): `settled` is the picture a history that started fresh converges to, `a_on` an
    /// earlier settled picture of the same view, `off` the picture without the light and `g_settled` its bounce.
    fn evalFade(self: *Check, o: struct { settled: gfx.Rgba, a_on: gfx.Rgba, off: gfx.Rgba, near: [2]i32, g_settled: f32 }) ?void {
        const base = tint(rgbAround(o.off, o.near, 4));
        // The bound: two settled pictures of one view, 100 frames apart, differ by `floor` from the noise of the trace and the
        // slow growth of the bounce; the fade-in must come within three times that. The effect it fades in is `effect`.
        const floor = meanAbs(o.a_on, o.settled);
        const effect = meanAbs(o.settled, o.off);
        const bound = 3 * floor;
        log.debug("checks3d: ssil check: fade in: the light changes the picture by {d:.3} levels; two settled pictures differ by {d:.4}, the bound is {d:.4}\n", .{ effect, floor, bound });
        var st: [4]FadeStats = undefined;
        inline for (.{ FadeStart.stage_switched_on, FadeStart.pass_switched_on, FadeStart.history_reset, FadeStart.half_size }, 0..) |kind, n| {
            st[n] = self.fadeSeries(kind, o.settled, o.off, o.near, base) orelse return null;
        }
        const reset = st[@backingInt(FadeStart.history_reset)];
        // The frames the history of a fresh start needs to come within the bound, and stay there.
        const n_hist = reset.converged(1, bound);
        const cut_step = reset.max_step;
        log.debug("checks3d: ssil check: fade in: a history that starts fresh (a reset) is within the bound {d} frames after it starts; its largest 16 x 16 block step between frames is {d:.2} levels\n", .{ n_hist, cut_step });
        if (n_hist > 24) self.fail("a fresh history needs {d} frames to come within {d:.4} of the settled picture", .{ n_hist, bound });
        for ([_]FadeStart{ .stage_switched_on, .pass_switched_on }) |kind| {
            const f = st[@backingInt(kind)];
            const n_fade = f.converged(f.first_on, bound);
            const limit = n_hist + ssil_fade_frames + 2;
            log.debug("checks3d: ssil check: fade in ({s}): the picture first differs from the one without light at frame {d}; the bounce is {d:.1} levels 2 frames on ({d:.1} settled), within the bound after {d} frames (limit {d}); largest block step {d:.2} levels (a cut: {d:.2})\n", .{ @tagName(kind), f.first_on, f.gain[f.first_on + 2], o.g_settled, n_fade, limit, f.max_step, cut_step });
            if (f.first_on + 2 >= fade_n or f.gain[f.first_on + 2] < 0.15 * o.g_settled) self.fail("switching the light on ({s}) adds only {d:.1} of the {d:.1} levels of bounce 2 frames after it shows", .{ @tagName(kind), f.gain[@min(f.first_on + 2, fade_n - 1)], o.g_settled });
            var i = f.first_on;
            while (i + 1 < fade_n and i < f.first_on + ssil_fade_frames) : (i += 1) {
                if (f.d_off[i + 1] < f.d_off[i] - 0.005) self.fail("switching the light on ({s}): the picture moves back towards the one without light at frame {d} ({d:.3} then {d:.3} levels)", .{ @tagName(kind), i + 1, f.d_off[i], f.d_off[i + 1] });
            }
            if (n_fade > limit) self.fail("switching the light on ({s}) needs {d} frames to come within {d:.4} of the settled picture, wanted at most {d}", .{ @tagName(kind), n_fade, bound, limit });
            if (f.max_step > cut_step) self.fail("switching the light on ({s}) changes a 16 x 16 block by {d:.2} levels between two frames, a camera cut by {d:.2}", .{ @tagName(kind), f.max_step, cut_step });
        }
        const half = st[@backingInt(FadeStart.half_size)];
        log.debug("checks3d: ssil check: fade in (half size switched on in a settled view): largest block step {d:.2} levels (a cut: {d:.2}), bounce {d:.1} levels 12 frames on\n", .{ half.max_step, cut_step, half.gain[14] });
        if (half.max_step > 1.25 * cut_step) self.fail("a resize changes a 16 x 16 block by {d:.2} levels between two frames, a camera cut by {d:.2}", .{ half.max_step, cut_step });
        if (half.gain[14] < 0.6 * o.g_settled) self.fail("12 frames after a resize the bounce is {d:.1} levels, wanted {d:.1}", .{ half.gain[14], 0.6 * o.g_settled });
    }

    // zlinter-disable-next-line max_positional_args - the comptime kind cannot move into an options struct
    fn fadeSeries(self: *Check, comptime kind: FadeStart, settled: gfx.Rgba, off: gfx.Rgba, near: [2]i32, base: f32) ?FadeStats {
        _ = self;
        var st: FadeStats = .{};
        var prev: ?gfx.Rgba = null;
        for (0..fade_n) |i| {
            const img = gfx.readImageFile(Check.fadePng(kind, i)) orelse return null;
            st.gain[i] = tint(rgbAround(img, near, 4)) - base;
            st.d_set[i] = meanAbs(img, settled);
            st.d_off[i] = meanAbs(img, off);
            if (prev) |p| {
                st.step[i] = blockStep(p, img);
                st.max_step = @max(st.max_step, st.step[i]);
                p.deinit();
            }
            prev = img;
        }
        if (prev) |p| p.deinit();
        while (st.first_on < fade_n - 1 and st.d_off[st.first_on] < 0.002) st.first_on += 1;
        return st;
    }

    fn mode(self: *Check, o: struct { name: []const u8, available: bool = true, imgs: []const ?gfx.Rgba, on: Shot, off: Shot, settled: f32 }) void {
        if (!o.available) {
            log.debug("checks3d: ssil check: {s}: not available on this device, skipped\n", .{o.name});
            return;
        }
        const a = o.imgs[@backingInt(o.on)] orelse return;
        const b = o.imgs[@backingInt(o.off)] orelse return;
        const px = pixelOf(self.vps[@backingInt(o.on)], near_at, a.w, a.h);
        const g = tint(rgbAround(a, px, 6)) - tint(rgbAround(b, px, 6));
        log.debug("checks3d: ssil check: {s}: the floor near the wall is {d:.1} levels redder with the light on ({d:.1} in the plain picture)\n", .{ o.name, g, o.settled });
        if (g < 0.5 * o.settled) self.fail("with {s} the bounce is {d:.1} levels, wanted at least {d:.1}", .{ o.name, g, 0.5 * o.settled });
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --run=ref has to run first)", .{});
        return 1;
    }

    fn fadePng(kind: FadeStart, i: usize) [:0]const u8 {
        const names = comptime common.shotTags(FadeStart, fade_n, dir ++ "ssil_fade_{s}_{d}.png");
        return names[@backingInt(kind)][i];
    }

    fn stillPng(o: struct { on: bool, i: usize }) [:0]const u8 {
        const names = comptime common.shotGrid(frames_n, dir ++ "ssil_still_{s}_{d}.png", .{ .{"off"}, .{"on"} });
        return names[@intFromBool(o.on)][o.i];
    }
};

/// The least red (red minus blue, in levels) the floor 0.65 m from the red wall takes from the bounce.
const min_bleed: f32 = 8;
/// The most a still picture may change from one frame to the next, in levels, without TAA.
const max_still: f32 = 0.05;

const ssil_fade_frames = render3d.render.ssil_fade_frames;

/// What one fade series measured, per frame: the bounce near the wall, the distance to the settled picture and to the
/// picture without the light, and the largest 16 x 16 block change since the frame before.
const FadeStats = struct {
    gain: [fade_n]f32 = @splat(0),
    d_set: [fade_n]f32 = @splat(0),
    d_off: [fade_n]f32 = @splat(0),
    step: [fade_n]f32 = @splat(0),
    max_step: f32 = 0,
    /// The first frame whose picture differs from the one without light.
    first_on: usize = 0,

    /// The frames after `from` until the picture is within `bound` of the settled one for the rest of the series.
    fn converged(f: FadeStats, from: usize, bound: f32) usize {
        var last_out: usize = from;
        for (from..fade_n) |i| if (f.d_set[i] > bound) {
            last_out = i + 1;
        };
        return last_out - from;
    }
};

/// The largest change of the mean luma of a 16 x 16 block between two pictures, in levels.
fn blockStep(a: gfx.Rgba, b: gfx.Rgba) f32 {
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + 16 <= a.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= a.w) : (bx += 16) {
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

/// The mean change from frame to frame over the series, in levels.
fn still(o: struct { on: bool }) ?f32 {
    var sum: f32 = 0;
    var i: usize = 0;
    while (i + 1 < frames_n) : (i += 1) {
        const a = gfx.readImageFile(Check.stillPng(.{ .on = o.on, .i = i })) orelse return null;
        defer a.deinit();
        const b = gfx.readImageFile(Check.stillPng(.{ .on = o.on, .i = i + 1 })) orelse return null;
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

fn setHalf(o: struct { world: *ecs.World, on: bool }) void {
    const ent = common.byName(o.world, "environment") orelse return;
    if (o.world.get(render3d.Environment, ent)) |env| env.ssil_half_resolution = o.on;
}

fn setRadius(world: *ecs.World, metres: f32) void {
    const ent = common.byName(world, "environment") orelse return;
    if (world.get(render3d.Environment, ent)) |env| env.ssil_radius = metres;
}

fn setSsil(o: struct { world: *ecs.World, on: bool }) void {
    const gx = gfx.Gfx.of(o.world).?;
    _ = o.world;
    if (gx.stageEnabled(.ssil) != o.on) gx.setStage(.{ .s = .ssil, .on = o.on }) catch |err| if (err != error.Unavailable) @panic(@errorName(err));
}

/// A sky of one colour (given in linear light, stored as sRGB), or the scene's own.
fn setSky(world: *ecs.World, colour: ?[3]f32) void {
    const ent = common.byName(world, "environment") orelse return;
    const env = world.get(render3d.Environment, ent) orelse return;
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

fn setPass(o: struct { gfx: *gfx.Gfx, name: []const u8, on: bool }) void {
    const gx = o.gfx;
    _ = gx.setPassEnabled(.{ .name = o.name, .on = o.on });
}

fn place(world: *ecs.World, name: []const u8, at: Vec3) void {
    const ent = common.byName(world, name) orelse return;
    world.get(tr.Transform3D, ent).?.pos = at;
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
