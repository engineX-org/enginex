//! Rendered check of SDFGI (`--sdfgi-check`, and `--sdfgi-ref` for its reference shot; both need a window and a GPU).
//! `checks/sdfgi.scene` is a closed room, 8 x 6 x 3 m, with a red wall on the left, a green wall with a window on the
//! right (the sun shines in through it and lights the red wall low down and the floor), a lamp that gives off light in
//! the far left corner behind a partition, a crate, and a cyan lamp (the beacon) that the check moves in and out.
//!
//! - Off: with `Environment.sdfgi` off, or the stage off in the graph, the shot equals the one the default graph (no
//!   stage) takes in the `--sdfgi-ref` run, to the byte.
//! - Bounce: the far wall is brighter with SDFGI than with the sky's ambient light alone, and redder where the red wall
//!   (out of the picture) is nearest.
//! - Feedback: more `sdfgi_bounce_feedback` gives the far wall more light.
//! - Emission: a lamp that gives off light lights the floor near it; the partition between it and the camera does not
//!   let that light through to its far face (with probe occlusion on).
//! - Reflection: a cyan lamp above the picture shows in a satin floor, only with SDFGI.
//! - Scroll: a camera that crosses the cascade boundaries does not change a static pixel by more than a bound from one
//!   frame to the next.
//! - Modes: a dynamic crate changes nothing, the same crate as a static mesh lights its surroundings, moved it takes
//!   that light with it, and a crate that is `.disabled` is lit as without SDFGI.
//! - Constant cost: the probes are traced in every frame, and a settled picture does not move at all. A static mesh moving
//!   every frame 60 m away, in the coarsest cascade only, leaves the picture of the room unchanged; a lamp put out leaves
//!   less than a tenth of its light on the far wall 60 frames later; a point light that moves in every frame moves the
//!   picture by block steps no larger than Godot's.
//! - Occlusion: the cells around a point say which probes see it, so a wall hides the light of a lamp behind it, the
//!   lamp lights the wall in a smooth pool (no rectangle of probes) and a corner stays dark but not black.
//! - Resets: `resetHistory` and a camera cut drop what the probes know, and it comes back.
//! - Screen space: the indirect light of the `ssil` stage on top does not darken or break the picture.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const r3d = e.r3d;
const tr = e.transform;
const m3 = e.math3d;
const c3 = r3d.camera3d;
const Vec3 = m3.Vec3;

pub const scene_text: [:0]const u8 = @embedFile("checks/sdfgi.scene");

const dir = "zig-out/";

const Shot = enum {
    ref,
    ref_late,
    a_off,
    stage_off,
    a_on,
    a_fb0,
    a_fb2,
    e_lamp,
    e_nolamp,
    e_lamp_off,
    b_vault,
    b_novault,
    b_vault_noocc,
    b_novault_noocc,
    d_none,
    d_beacon,
    d_beacon_off,
    d_off_none,
    f_hidden,
    f_dyn,
    f_static,
    f_moved,
    i_off,
    i_dis,
    g_settled,
    g_reset,
    g_next,
    g_recovered,
    cut_reset,
    cut_settled,
    j_off,
    j_on,
    w_wall,
    box_fb0,
    box_fb1,
    box_dark,
    l_lit,
    l_off,
    l_ref,
    warm_ref,
    tele_ref,
};

fn path(comptime s: Shot) [:0]const u8 {
    return dir ++ "sdfgi_" ++ @tagName(s) ++ ".png";
}

const n_shots = std.enums.values(Shot).len;
const scroll_n = 31;
/// The camera of the scroll shots starts at `scroll_x0` and moves `scroll_dx` a frame, 3 m over `scroll_n` frames.
const scroll_x0: f32 = -1.5;
const scroll_dx: f32 = 0.1;
const still_n = 8;
const far_n = 8;
/// Frames shot from the first one with SDFGI on, in a room and after a teleport.
const warm_n = 40;
/// Frames of the walk: 5 m/s for a second one way and a second back.
const walk_n = 120;
/// Frames shot while a point light moves in every frame, after `mov_lead` frames of moving it.
const mov_n = 60;
const mov_lead = 150;

fn stillPng(i: usize) [:0]const u8 {
    const S = struct {
        var bufs: [still_n][64:0]u8 = undefined;
    };
    const text = std.fmt.bufPrint(&S.bufs[i], dir ++ "sdfgi_still_{d}.png", .{i}) catch unreachable;
    S.bufs[i][text.len] = 0;
    return S.bufs[i][0..text.len :0];
}

fn warmPng(comptime tag: []const u8, i: usize) [:0]const u8 {
    std.debug.assert(i < walk_n);
    const S = struct {
        var bufs: [walk_n][64:0]u8 = undefined;
    };
    const text = std.fmt.bufPrint(&S.bufs[i], dir ++ "sdfgi_" ++ tag ++ "_{d:0>2}.png", .{i}) catch unreachable;
    S.bufs[i][text.len] = 0;
    return S.bufs[i][0..text.len :0];
}

fn farPng(i: usize) [:0]const u8 {
    const S = struct {
        var bufs: [far_n][64:0]u8 = undefined;
    };
    const text = std.fmt.bufPrint(&S.bufs[i], dir ++ "sdfgi_far_{d}.png", .{i}) catch unreachable;
    S.bufs[i][text.len] = 0;
    return S.bufs[i][0..text.len :0];
}

fn scrollPng(i: usize) [:0]const u8 {
    const S = struct {
        var bufs: [scroll_n][64:0]u8 = undefined;
    };
    const text = std.fmt.bufPrint(&S.bufs[i], dir ++ "sdfgi_scroll_{d:0>2}.png", .{i}) catch unreachable;
    S.bufs[i][text.len] = 0;
    return S.bufs[i][0..text.len :0];
}

/// A view: where the orbit camera looks from, as the focus entity, the angles and distance of the rig, and the field of
/// view.
const View = struct { focus: Vec3, yaw: f32 = 0, pitch: f32 = 0.04, distance: f32 = 3, fov: f32 = 30 };
/// Looking at the far wall; the red wall is out of the picture.
const view_a: View = .{ .focus = Vec3.v(0, 1.6, -5.4) };
const view_wide: View = .{ .focus = Vec3.v(0, 1.6, -5.4), .fov = 50 };
/// Looking at the partition and the far wall beyond it.
const view_b: View = .{ .focus = Vec3.v(-1.6, 1.6, -5.4), .pitch = 0.1 };
/// Looking down at the floor left of the middle; the red wall is out of the picture.
const view_f: View = .{ .focus = Vec3.v(-1.0, 0.0, -3.4), .pitch = 0.55 };
/// Looking down at the floor in front of the lamp.
const view_e: View = .{ .focus = Vec3.v(0, 1.6, -5.4), .pitch = 0.35 };
/// Looking down at the floor, with the far wall above the picture.
/// Looking down at the floor around the crate.
const view_g: View = .{ .focus = Vec3.v(-1.3, 0.0, -3.2), .pitch = 0.5, .fov = 50 };
/// From the front of the room as `--sdfgi` shows it.
const view_room: View = .{ .focus = Vec3.v(0.6, 1.84, -2.92), .pitch = 0.0, .distance = 3, .fov = 50 };
/// Inside the closed box, looking at its back wall.
const box_c = Vec3.v(300.07, 0.13, 300.11);
const view_dark: View = .{ .focus = Vec3.v(box_c.x, box_c.y, box_c.z - 2), .pitch = 0.0, .distance = 3.6, .fov = 75 };
const view_box: View = .{ .focus = Vec3.v(box_c.x, box_c.y + 0.3, box_c.z - 2), .pitch = 0.0, .distance = 3.6, .fov = 50 };
/// Where the camera is in the first frames after the jump into the box: at the distance of the view it came from, so that the rig
/// has no distance to recover (it takes a few frames at 6 m/s), and the picture moves with the light alone.
const view_tele: View = .{ .focus = Vec3.v(box_c.x, box_c.y + 0.3, box_c.z - 2), .pitch = 0.0, .distance = 3.0, .fov = 50 };
const view_c: View = .{ .focus = Vec3.v(0, 0.0, -4.2), .pitch = 0.55 };

/// The far wall, left of the middle.
const wall_l = Vec3.v(-1.0, 1.3, -6.0);
/// The floor nearer the red wall and farther from it.
const floor_l = Vec3.v(-1.9, 0.0, -3.5);
const floor_r = Vec3.v(0.1, 0.0, -3.5);
/// The face of the partition that the camera sees, and the floor beyond its end.
const partition_face = Vec3.v(-3.1, 1.0, -4.3);
const lamp_floor = Vec3.v(0.45, 0.0, -5.3);
const lamp_at = Vec3.v(1.4, 0, -5.5);
const vault_at = Vec3.v(-3.0, 0, -5.4);
/// The floor under the cyan lamp's reflection.
const refl_floor = Vec3.v(0, 0, -4.2);
const beacon_at = Vec3.v(0.4, 1.2, -5.5);
const hidden_y: f32 = -100;
const crate_at = Vec3.v(-2.6, 0, -3.2);
const crate_floor = Vec3.v(-1.7, 0.0, -3.2);
const crate_face = Vec3.v(-2.0, 0.6, -2.6);
/// The point on the far wall the scroll shots follow.
const scroll_wall = Vec3.v(-0.4, 1.2, -6.0);

const settle = 200;
/// Frames after a lamp goes out in which its bounce must have faded to `max_decay` of what it was.
const lamp_decay = 60;
/// Where a static crate moves each frame, in the coarsest cascade only: it is 60 m from the camera.
const far_at = Vec3.v(60, 0, -60);
/// The camera glides from the room to the closed box 300 m away in `glide_n` frames, a path far longer than the grids.
const glide_n = 120;
/// The exposure of `materials/tonemap.material`.
const tonemap_exposure: f32 = 1.1;
/// Frames for the light of a closed box to settle at full feedback: each frame spreads it one bounce.
const box_settle = 500;
/// Frames more for the bounce of a lamp that was put out in the closed box to be gone: each bounce takes about 30 frames to
/// come back from the history of the probes, and at full feedback half of it is left after each.
const dark_wait: u32 = 300;
/// What `sdfgi_bounce_feedback` the settled shots use; the physical value (all of the light bounces on) converges, more does not.
const feedback_full: f32 = 1;
/// The sky's energy in the check: low, so that the sky's ambient light alone leaves the room dark.
const check_energy: f32 = 0.03;
/// The radiance of the sun in the check, so that the bounce of its light beats what the sky's ambient light adds.
const check_sun: f32 = 60;
/// The sun and the sky of the room as `--sdfgi` shows it, for the shot of the smoothness of a wall.
const room_sun: f32 = 24;
const room_energy: f32 = 0.8;

const T = struct {
    const a_off = 40;
    const stage_off_set = a_off + 1;
    const stage_off = stage_off_set + 8;
    const on_set = stage_off + 1;
    const a_on = on_set + settle;
    const fb0_set = a_on + 1;
    const a_fb0 = fb0_set + settle;
    const fb2_set = a_fb0 + 1;
    const a_fb2 = fb2_set + settle;
    const e_set = a_fb2 + 1;
    const e_lamp = e_set + settle;
    const e_nolamp_set = e_lamp + 1;
    const e_nolamp = e_nolamp_set + settle;
    const e_off_set = e_nolamp + 1;
    const e_lamp_off = e_off_set + 8;
    const b_set = e_lamp_off + 1;
    const b_vault = b_set + settle;
    const b_novault_set = b_vault + 1;
    const b_novault = b_novault_set + settle;
    const b_noocc_set = b_novault + 1;
    const b_vault_noocc = b_noocc_set + settle;
    const b_noocc_novault_set = b_vault_noocc + 1;
    const b_novault_noocc = b_noocc_novault_set + settle;
    const d_set = b_novault_noocc + 1;
    const d_none = d_set + settle;
    const d_beacon_set = d_none + 1;
    const d_beacon = d_beacon_set + settle;
    const d_off_set = d_beacon + 1;
    const d_beacon_off = d_off_set + 8;
    const d_off_none_set = d_beacon_off + 1;
    const d_off_none = d_off_none_set + 8;
    const scroll_set = d_off_none + 1;
    const scroll_first = scroll_set + settle + 90;
    const scroll_last = scroll_first + scroll_n - 1;
    const f_set = scroll_last + 1;
    const f_hidden = f_set + settle;
    const f_dyn_set = f_hidden + 1;
    const f_dyn = f_dyn_set + settle;
    const f_static_set = f_dyn + 1;
    const f_static = f_static_set + settle;
    const f_moved_set = f_static + 1;
    const f_moved = f_moved_set + settle;
    const i_off_set = f_moved + 1;
    const i_off = i_off_set + 8;
    const i_dis_set = i_off + 1;
    const i_dis = i_dis_set + settle;
    const g_set = i_dis + 1;
    const g_settled = g_set + settle + 30;
    const g_reset = g_settled + 1;
    const g_next = g_reset + 1;
    const g_recovered = g_reset + 300;
    const cut_set = g_recovered + 1;
    const cut_reset = cut_set + 1;
    const cut_settled = cut_reset + 70;
    const still_set = cut_settled + 1;
    const still_first = still_set + settle;
    const still_last = still_first + still_n - 1;
    const w_set = still_last + 1;
    const w_wall = w_set + settle + 120;
    const glide_first = w_wall + 1;
    const glide_last = glide_first + glide_n - 1;
    const box_set = glide_last + 1;
    const box_fb0 = box_set + settle;
    const box_fb1_set = box_fb0 + 1;
    const box_fb1 = box_fb1_set + box_settle;
    const dark_set = box_fb1 + 1;
    const box_dark = dark_set + settle + dark_wait;
    const lamp_set = box_dark + 1;
    const l_lit = lamp_set + settle + 60;
    const l_off_set = l_lit + 1;
    const l_off = l_off_set + lamp_decay;
    const l_ref = l_off + settle;
    const j_set = l_ref + 1;
    const j_off = j_set + settle;
    const j_on_set = j_off + 1;
    const j_on = j_on_set + settle;
    const far_set = j_on + 1;
    const far_first = far_set + settle + 60;
    const far_last = far_first + far_n - 1;
    const warm_set = far_last + 1;
    const warm_first = warm_set + 150;
    const warm_last = warm_first + warm_n - 1;
    const warm_ref = warm_last + 250;
    const tele_set = warm_ref + 1;
    const tele_first = tele_set + 150;
    const tele_last = tele_first + warm_n - 1;
    const tele_ref = tele_last + 250;
    const lon_set = tele_ref + 1;
    const lon_first = lon_set + 150;
    const lon_last = lon_first + warm_n - 1;
    const loff_first = lon_last + 150;
    const loff_last = loff_first + warm_n - 1;
    const walk_set = loff_last + 1;
    const walk_first = walk_set + 150;
    const walk_last = walk_first + walk_n - 1;
    const mov_set = walk_last + 1;
    const mov_first = mov_set + mov_lead;
    const mov_last = mov_first + mov_n - 1;
    const end = mov_last + 1;
};

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The reference run: the default graph, no stage.
    ref: bool = false,
    /// The view and projection of the frame a shot was asked in, for finding points in it.
    vps: [n_shots]m3.Mat4 = @splat(m3.Mat4.identity),
    scroll_vps: [scroll_n]m3.Mat4 = @splat(m3.Mat4.identity),
    warm_vps: [warm_n]m3.Mat4 = @splat(m3.Mat4.identity),
    can_ssil: bool = true,
    /// The point light of the moving light phase.
    mover: ?e.ecs.Entity = null,

    fn shot(self: *Check, comptime s: Shot) void {
        self.vps[@backingInt(s)] = r3d.render.frame.vp_still;
        gfx.requestScreenshot(path(s));
    }

    /// Call once per rendered frame after `r3d.beginFrame`. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (!self.ref and !gfx.computeAvailable()) return self.stepNoCompute(sim, k);
        if (self.ref) {
            switch (k) {
                0 => {
                    setView(sim, view_f);
                    setSdfgi(sim, false);
                    setEnergy(sim, check_energy);
                    setNoSsao();
                    hideLamps(sim);
                    setSunIntensity(sim, check_sun);
                },
                40 => self.shot(.ref),
                49 => self.shot(.ref_late),
                56 => return 0,
                else => {},
            }
            return null;
        }
        switch (k) {
            0 => {
                setView(sim, view_f);
                setSdfgi(sim, false);
                setEnergy(sim, check_energy);
                setNoSsao();
                hideLamps(sim);
                setSunIntensity(sim, check_sun);
            },
            T.a_off => self.shot(.a_off),
            T.stage_off_set => {
                setSdfgi(sim, true);
                setPass("sdfgi", false);
            },
            T.stage_off => self.shot(.stage_off),
            T.on_set => {
                setPass("sdfgi", true);
                setFeedback(sim, 0.5);
            },
            T.a_on => self.shot(.a_on),
            T.fb0_set => setFeedback(sim, 0),
            T.a_fb0 => self.shot(.a_fb0),
            T.fb2_set => setFeedback(sim, feedback_full),
            T.a_fb2 => self.shot(.a_fb2),
            // A lamp on the floor with only the sky for company.
            T.e_set => {
                setSun(sim, false);
                setFeedback(sim, 0.5);
                setView(sim, view_e);
                place(sim, "lamp", lamp_at);
                place(sim, "vault lamp", Vec3.v(vault_at.x, hidden_y, vault_at.z));
            },
            T.e_lamp => self.shot(.e_lamp),
            T.e_nolamp_set => place(sim, "lamp", Vec3.v(lamp_at.x, hidden_y, lamp_at.z)),
            T.e_nolamp => self.shot(.e_nolamp),
            T.e_off_set => {
                place(sim, "lamp", lamp_at);
                setSdfgi(sim, false);
            },
            T.e_lamp_off => self.shot(.e_lamp_off),
            // A lamp shut in a corner by the partition, whose outer face must stay dark.
            T.b_set => {
                setSdfgi(sim, true);
                if (envOf(sim)) |env| env.sdfgi_normal_bias = 0.5;
                place(sim, "lamp", Vec3.v(lamp_at.x, hidden_y, lamp_at.z));
                place(sim, "vault lamp", vault_at);
                setView(sim, view_b);
            },
            T.b_vault => self.shot(.b_vault),
            T.b_novault_set => place(sim, "vault lamp", Vec3.v(vault_at.x, hidden_y, vault_at.z)),
            T.b_novault => self.shot(.b_novault),
            T.b_noocc_set => {
                place(sim, "vault lamp", vault_at);
                setOcclusion(sim, false);
            },
            T.b_vault_noocc => self.shot(.b_vault_noocc),
            T.b_noocc_novault_set => place(sim, "vault lamp", Vec3.v(vault_at.x, hidden_y, vault_at.z)),
            T.b_novault_noocc => self.shot(.b_novault_noocc),
            // A cyan lamp above the picture, and a floor that reflects roughly.
            T.d_set => {
                setSun(sim, true);
                if (envOf(sim)) |env| env.sdfgi_normal_bias = (r3d.Environment{}).sdfgi_normal_bias;
                setOcclusion(sim, true);
                setView(sim, view_c);
            },
            T.d_none => self.shot(.d_none),
            T.d_beacon_set => place(sim, "beacon", beacon_at),
            T.d_beacon => self.shot(.d_beacon),
            T.d_off_set => setSdfgi(sim, false),
            T.d_beacon_off => self.shot(.d_beacon_off),
            T.d_off_none_set => place(sim, "beacon", Vec3.v(0.4, hidden_y, -5.5)),
            T.d_off_none => self.shot(.d_off_none),
            T.scroll_set => {
                setSdfgi(sim, true);
                place(sim, "beacon", Vec3.v(0.4, hidden_y, -5.5));
                // The probes keep what they know, so that only what the cascades do while they scroll shows.
                setView(sim, .{ .focus = Vec3.v(scroll_x0, 1.6, -5.4), .fov = 50 });
            },
            T.scroll_first...T.scroll_last => {
                const i = k - T.scroll_first;
                place(sim, "focus", Vec3.v(scroll_x0 + scroll_dx * @as(f32, @floatFromInt(i)), 1.6, -5.4));
                self.scroll_vps[i] = r3d.render.frame.vp_still;
                gfx.requestScreenshot(scrollPng(i));
            },
            // A crate as a dynamic mesh, as a static one, and moved.
            T.f_set => {
                setSun(sim, true);
                setView(sim, view_g);
                place(sim, "crate", Vec3.v(crate_at.x, hidden_y, crate_at.z));
            },
            T.f_hidden => self.shot(.f_hidden),
            T.f_dyn_set => {
                setGi(sim, "crate", .dynamic);
                place(sim, "crate", crate_at);
            },
            T.f_dyn => self.shot(.f_dyn),
            T.f_static_set => setGi(sim, "crate", .static),
            T.f_static => self.shot(.f_static),
            T.f_moved_set => place(sim, "crate", Vec3.v(3.2, 0, -5.2)),
            T.f_moved => self.shot(.f_moved),
            T.i_off_set => {
                place(sim, "crate", crate_at);
                setGi(sim, "crate", .disabled);
                setSdfgi(sim, false);
            },
            T.i_off => self.shot(.i_off),
            T.i_dis_set => setSdfgi(sim, true),
            T.i_dis => self.shot(.i_dis),
            T.g_set => {
                // Without the warm-up, which would settle the light again in the frame of the reset.
                if (envOf(sim)) |env| env.sdfgi_warmup_sweeps = 0;
                place(sim, "crate", Vec3.v(crate_at.x, hidden_y, crate_at.z));
                setGi(sim, "crate", .static);
                setView(sim, view_f);
                setFeedback(sim, feedback_full);
            },
            T.g_settled => self.shot(.g_settled),
            T.g_reset => {
                r3d.render.resetHistory();
                self.shot(.g_reset);
            },
            T.g_next => self.shot(.g_next),
            T.g_recovered => self.shot(.g_recovered),
            T.cut_set => sim.setFirstPerson(true),
            T.cut_reset => self.shot(.cut_reset),
            T.cut_settled => self.shot(.cut_settled),
            T.still_set => {
                if (envOf(sim)) |env| env.sdfgi_warmup_sweeps = (r3d.Environment{}).sdfgi_warmup_sweeps;
                sim.setFirstPerson(false);
                setFeedback(sim, 0.5);
                setView(sim, view_f);
            },
            T.still_first...T.still_last => gfx.requestScreenshot(stillPng(k - T.still_first)),
            // The far wall and its joint with the floor, lit by the probes alone.
            T.w_set => {
                sim.setFirstPerson(false);
                setView(sim, view_room);
                setSun(sim, true);
                setSunIntensity(sim, room_sun);
                setEnergy(sim, room_energy);
                place(sim, "lamp", lamp_at);
                setFeedback(sim, feedback_full);
            },
            T.w_wall => self.shot(.w_wall),
            T.glide_first...T.glide_last => {
                const t = @as(f32, @floatFromInt(k - T.glide_first + 1)) / glide_n;
                place(sim, "focus", Vec3.v(0.6 + (box_c.x - 0.6) * t, 1.84 + (box_c.y + 0.3 - 1.84) * t, -2.92 + (box_c.z - 2 + 2.92) * t));
            },
            // A closed box, white inside, with one lamp in it and no sky or sun.
            T.box_set => {
                place(sim, "lamp", Vec3.v(lamp_at.x, hidden_y, lamp_at.z));
                sim.setFirstPerson(false);
                setEnergy(sim, check_energy);
                setSun(sim, false);
                setFeedback(sim, 0);
                setView(sim, view_box);
                if (envOf(sim)) |env| env.sdfgi_read_sky_light = false;
            },
            T.box_fb0 => self.shot(.box_fb0),
            T.box_fb1_set => setFeedback(sim, 1),
            T.box_fb1 => self.shot(.box_fb1),
            // The same box without its lamp, under a bright sky and sun.
            T.dark_set => {
                setView(sim, view_dark);
                setSun(sim, true);
                setEnergy(sim, 1);
                place(sim, "box lamp", Vec3.v(box_c.x, hidden_y, box_c.z));
                if (envOf(sim)) |env| env.sdfgi_read_sky_light = true;
            },
            T.box_dark => self.shot(.box_dark),
            // The lamp of the room is the only light: put it out, and the light that bounced from it goes out with it.
            T.lamp_set => {
                setView(sim, view_room);
                setSun(sim, false);
                setEnergy(sim, check_energy);
                setFeedback(sim, feedback_full);
                place(sim, "lamp", lamp_at);
                if (envOf(sim)) |env| env.sdfgi_read_sky_light = true;
            },
            T.l_lit => self.shot(.l_lit),
            T.l_off_set => place(sim, "lamp", Vec3.v(lamp_at.x, hidden_y, lamp_at.z)),
            T.l_off => self.shot(.l_off),
            T.l_ref => self.shot(.l_ref),
            // A static mesh that moves every frame far from the camera keeps the light of the room still.
            T.far_set => {
                setSun(sim, true);
                setFeedback(sim, 0.5);
                setView(sim, view_f);
                setGi(sim, "crate", .static);
                place(sim, "crate", far_at);
            },
            T.far_first...T.far_last => {
                const i = k - T.far_first;
                place(sim, "crate", Vec3.v(far_at.x + 0.05 * @as(f32, @floatFromInt(i)), 0, far_at.z));
                gfx.requestScreenshot(farPng(i));
            },
            // The first frames with SDFGI on, at the default settings, and the first frames after a camera teleport.
            T.warm_set => {
                // No damping, so that the camera does not move while the light settles.
                sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.damping = .{ .exp_per_second = 1.0e6 };
                setView(sim, view_room);
                setSun(sim, true);
                setSunIntensity(sim, room_sun);
                setEnergy(sim, room_energy);
                setFeedback(sim, feedback_full);
                place(sim, "lamp", lamp_at);
                setSdfgi(sim, false);
            },
            T.warm_first...T.warm_last => {
                const i = k - T.warm_first;
                if (i == 0) setSdfgi(sim, true);
                self.warm_vps[i] = r3d.render.frame.vp_still;
                gfx.requestScreenshot(warmPng("warm", i));
            },
            T.warm_ref => self.shot(.warm_ref),
            T.tele_set => {
                // No damping: the camera is in the box in the frame after the jump.
                sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?.damping = .{ .exp_per_second = 1.0e6 };
                place(sim, "box lamp", Vec3.v(box_c.x, box_c.y - 1.5, box_c.z - 0.3));
                if (envOf(sim)) |env| env.sdfgi_read_sky_light = true;
            },
            T.tele_first...T.tele_last => {
                const i = k - T.tele_first;
                if (i == 0) setView(sim, view_tele);
                gfx.requestScreenshot(warmPng("tele", i));
            },
            T.tele_ref => self.shot(.tele_ref),
            // The lamp of the room switched on and off, and a camera that walks.
            T.lon_set, T.walk_set => {
                setView(sim, view_room);
                setSun(sim, true);
                setSunIntensity(sim, room_sun);
                setEnergy(sim, room_energy);
                setFeedback(sim, feedback_full);
                place(sim, "box lamp", Vec3.v(box_c.x, hidden_y, box_c.z));
                place(sim, "lamp", if (k == T.lon_set) Vec3.v(lamp_at.x, hidden_y, lamp_at.z) else lamp_at);
            },
            T.lon_first...T.lon_last => {
                const i = k - T.lon_first;
                if (i == 0) place(sim, "lamp", lamp_at);
                gfx.requestScreenshot(warmPng("lon", i));
            },
            T.loff_first...T.loff_last => {
                const i = k - T.loff_first;
                if (i == 0) place(sim, "lamp", Vec3.v(lamp_at.x, hidden_y, lamp_at.z));
                gfx.requestScreenshot(warmPng("loff", i));
            },
            T.walk_first...T.walk_last => {
                const i = k - T.walk_first;
                const t: f32 = @floatFromInt(if (i < walk_n / 2) i else walk_n - i);
                place(sim, "focus", Vec3.v(view_room.focus.x + 5.0 / 60.0 * t, view_room.focus.y, view_room.focus.z));
                gfx.requestScreenshot(warmPng("walk", i));
            },
            // A point light that moves in every frame, in the room: the only light that changes.
            T.mov_set => {
                setView(sim, view_room);
                setSun(sim, true);
                setSunIntensity(sim, room_sun);
                setEnergy(sim, room_energy);
                setFeedback(sim, feedback_full);
                place(sim, "box lamp", Vec3.v(box_c.x, hidden_y, box_c.z));
                place(sim, "lamp", lamp_at);
                self.mover = sim.world.spawn(.{
                    tr.Transform3D{ .pos = moverAt(mov_lead - 1) },
                    r3d.PointLight{ .color = e.math.Color.rgba(1, 0.78, 0.45, 1), .intensity = mover_intensity, .range = 7, .cast_shadows = false },
                });
            },
            T.mov_set + 1...T.mov_last => {
                const i = k - T.mov_set;
                if (self.mover) |ent| sim.world.get(tr.Transform3D, ent).?.pos = moverAt(@as(u32, @intCast(i)) + mov_lead - 1);
                if (k >= T.mov_first) gfx.requestScreenshot(warmPng("mov", k - T.mov_first));
            },
            T.j_set => {
                setSun(sim, true);
                setEnergy(sim, check_energy);
                place(sim, "box lamp", Vec3.v(box_c.x, box_c.y - 1.5, box_c.z - 0.3));
                if (envOf(sim)) |env| env.sdfgi_read_sky_light = true;
                setView(sim, view_f);
                sim.setFirstPerson(false);
                setFeedback(sim, 0.5);
                gfx.addToGraph(.ssil) catch |err| {
                    self.can_ssil = false;
                    self.fail("addToGraph(.ssil): {s}", .{@errorName(err)});
                };
            },
            T.j_off => self.shot(.j_off),
            T.j_on_set => {
                gfx.setScreenSpaceIndirectLighting(true) catch |err| {
                    self.can_ssil = false;
                    self.fail("setScreenSpaceIndirectLighting: {s}", .{@errorName(err)});
                };
                setSsil(sim, true);
                // The stage shows nothing until its history is reset (a camera cut does it): switching it on in a still view
                // needs the reset.
                r3d.render.resetHistory();
            },
            T.j_on => self.shot(.j_on),
            T.end => return self.evaluate(),
            else => {},
        }
        return null;
    }

    /// The plan on a device without compute shaders: the stage is on in the graph and does nothing.
    fn stepNoCompute(self: *Check, sim: *game.Sim, k: u32) ?u8 {
        switch (k) {
            0 => {
                setView(sim, view_f);
                setEnergy(sim, check_energy);
                setNoSsao();
                hideLamps(sim);
                setSunIntensity(sim, check_sun);
                setSdfgi(sim, true);
            },
            40 => self.shot(.a_on),
            41 => setPass("sdfgi", false),
            42 => setPass("sdfgi", true),
            49 => self.shot(.stage_off),
            57 => return self.evaluateNoCompute(),
            else => {},
        }
        return null;
    }

    fn evaluateNoCompute(self: *Check) u8 {
        const ref = gfx.readImageFile(path(.ref)) orelse return self.unreadable();
        defer ref.deinit();
        const first = gfx.readImageFile(path(.a_on)) orelse return self.unreadable();
        defer first.deinit();
        const again = gfx.readImageFile(path(.stage_off)) orelse return self.unreadable();
        defer again.deinit();
        const ref_late = gfx.readImageFile(path(.ref_late)) orelse return self.unreadable();
        defer ref_late.deinit();
        const why = gfx.sdfgiAvailability() orelse "";
        std.debug.print("hero3d: sdfgi check: no compute shaders: the stage says \"{s}\"; the picture equals the graph without the stage: {}, {}\n", .{ why, std.mem.eql(u8, first.px, ref.px), std.mem.eql(u8, again.px, ref_late.px) });
        if (std.mem.indexOf(u8, why, "compute shaders") == null) self.fail("the stage does not say it needs compute shaders", .{});
        if (gfx.sdfgi() and std.mem.indexOf(u8, why, "compute shaders") == null) self.fail("SDFGI reports it is on without compute shaders", .{});
        if (gfx.setSdfgi(true)) |_| self.fail("SDFGI can be switched on without compute shaders", .{}) else |_| {}
        if (!std.mem.eql(u8, first.px, ref.px)) self.fail("the picture with the stage skipped differs from the graph without it ({d:.3} levels)", .{meanAbs(first, ref)});
        if (!std.mem.eql(u8, again.px, ref_late.px)) self.fail("the picture differs from the graph without the stage after switching the stage ({d:.3} levels)", .{meanAbs(again, ref_late)});
        if (!self.failed) std.debug.print("hero3d: sdfgi check ok (sky ambient light fallback)\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [n_shots]?gfx.Rgba = @splat(null);
        defer for (imgs) |maybe| if (maybe) |img| img.deinit();
        inline for (comptime std.enums.values(Shot)) |s| {
            if (!(s == .j_off or s == .j_on) or self.can_ssil) {
                imgs[@backingInt(s)] = gfx.readImageFile(path(s)) orelse return self.unreadable();
            }
        }
        const ref = imgs[@backingInt(Shot.ref)].?;
        for (imgs) |maybe| if (maybe) |img| if (img.w != ref.w or img.h != ref.h) {
            self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ img.w, img.h, ref.w, ref.h });
            return 1;
        };
        const w = ref.w;
        const h = ref.h;
        const a_off = imgs[@backingInt(Shot.a_off)].?;
        const a_on = imgs[@backingInt(Shot.a_on)].?;
        const vp_a = self.vps[@backingInt(Shot.a_on)];

        // Off: byte for byte what the graph without the stage draws.
        const stage_off = imgs[@backingInt(Shot.stage_off)].?;
        const same_env = std.mem.eql(u8, a_off.px, ref.px);
        const ref_late = imgs[@backingInt(Shot.ref_late)].?;
        const same_stage = std.mem.eql(u8, stage_off.px, ref_late.px);
        std.debug.print("hero3d: sdfgi check: off equals the graph without the stage: environment off {}, stage off {}\n", .{ same_env, same_stage });
        if (!same_env) self.fail("with Environment.sdfgi off the picture differs from the graph without the stage ({d:.3} levels)", .{meanAbs(a_off, ref)});
        if (!same_stage) self.fail("with the stage off the picture differs from the graph without the stage ({d:.3} levels)", .{meanAbs(stage_off, ref_late)});

        // Bounce: more light on the floor than the sky's ambient light gives, and redder near the red wall.
        const pl = pixelOf(vp_a, floor_l, w, h);
        const pr = pixelOf(vp_a, floor_r, w, h);
        const red_wall = pixelOf(vp_a, Vec3.v(-3.95, 1.0, -3.0), w, h);
        if (red_wall[0] >= 0 and red_wall[0] < @as(i32, @intCast(w)) and red_wall[1] >= 0 and red_wall[1] < @as(i32, @intCast(h))) self.fail("the red wall is in the picture of the bounce shots, it is meant to be out of it", .{});
        const lum_on_l = lumaAround(a_on, pl, 10);
        const lum_off_l = lumaAround(a_off, pl, 10);
        const gain_l = lum_on_l / @max(lum_off_l, 1e-3);
        const red_l = redness(rgbAround(a_on, pl, 10)) - redness(rgbAround(a_off, pl, 10));
        const red_r = redness(rgbAround(a_on, pr, 10)) - redness(rgbAround(a_off, pr, 10));
        std.debug.print("hero3d: sdfgi check: bounce: the floor is {d:.1} bright with SDFGI and {d:.1} with the sky's ambient light alone ({d:.2}x); it is {d:.1} levels redder (red minus the mean of green and blue) next to the red wall that is out of the picture, {d:.1} farther from it\n", .{ lum_on_l, lum_off_l, gain_l, red_l, red_r });
        if (gain_l < min_gain) self.fail("the floor is only {d:.2}x as bright with SDFGI, wanted {d:.2}x", .{ gain_l, min_gain });
        if (red_l < min_bleed) self.fail("the floor is only {d:.1} levels redder with SDFGI, wanted {d:.0}, from a red wall that is out of the picture", .{ red_l, min_bleed });
        if (red_l < red_r + 3) self.fail("the floor next to the red wall is {d:.1} levels redder and farther from it {d:.1}: it should be redder near the red wall", .{ red_l, red_r });

        // Feedback.
        const a_fb0 = imgs[@backingInt(Shot.a_fb0)].?;
        const a_fb2 = imgs[@backingInt(Shot.a_fb2)].?;
        const lum_fb0 = lumaAround(a_fb0, pl, 10);
        const lum_fb1 = lum_on_l;
        const lum_fb2 = lumaAround(a_fb2, pl, 10);
        std.debug.print("hero3d: sdfgi check: feedback: the floor is {d:.1} bright with bounce_feedback 0, {d:.1} with 0.5 and {d:.1} with 1\n", .{ lum_fb0, lum_fb1, lum_fb2 });
        if (lum_fb2 < lum_fb0 * min_feedback) self.fail("bounce_feedback 1 gives the floor {d:.1} against {d:.1} with 0: wanted {d:.2}x", .{ lum_fb2, lum_fb0, min_feedback });
        if (lum_fb1 < lum_fb0 - 1.5 or lum_fb1 > lum_fb2 + 1.5) self.fail("bounce_feedback 0.5 gives {d:.1}, not between {d:.1} (0) and {d:.1} (1)", .{ lum_fb1, lum_fb0, lum_fb2 });

        // Emission: a lamp lights the floor beside it.
        const e_lamp = imgs[@backingInt(Shot.e_lamp)].?;
        const e_nolamp = imgs[@backingInt(Shot.e_nolamp)].?;
        const e_lamp_off = imgs[@backingInt(Shot.e_lamp_off)].?;
        const pf = pixelOf(self.vps[@backingInt(Shot.e_lamp)], lamp_floor, w, h);
        const floor_lamp = lumaAround(e_lamp, pf, 6);
        const floor_nolamp = lumaAround(e_nolamp, pf, 6);
        const floor_lamp_off = lumaAround(e_lamp_off, pf, 6);
        std.debug.print("hero3d: sdfgi check: emission: the floor near the lamp is {d:.1} bright with the lamp, {d:.1} without it and {d:.1} with the lamp and SDFGI off\n", .{ floor_lamp, floor_nolamp, floor_lamp_off });
        if (floor_lamp < floor_nolamp * min_emission + 10) self.fail("the lamp lights the floor beside it to {d:.1}, only {d:.2}x of {d:.1} without it", .{ floor_lamp, floor_lamp / @max(floor_nolamp, 1e-3), floor_nolamp });

        // Leak: a lamp shut in behind the partition does not light its outer face.
        const b_vault = imgs[@backingInt(Shot.b_vault)].?;
        const b_novault = imgs[@backingInt(Shot.b_novault)].?;
        const b_vault_noocc = imgs[@backingInt(Shot.b_vault_noocc)].?;
        const b_novault_noocc = imgs[@backingInt(Shot.b_novault_noocc)].?;
        const pp = pixelOf(self.vps[@backingInt(Shot.b_vault)], partition_face, w, h);
        const face_vault = lumaAround(b_vault, pp, 10);
        const face_novault = lumaAround(b_novault, pp, 10);
        const face_vault_noocc = lumaAround(b_vault_noocc, pp, 10);
        const face_novault_noocc = lumaAround(b_novault_noocc, pp, 10);
        const leak_on = face_vault - face_novault;
        const leak_off = face_vault_noocc - face_novault_noocc;
        std.debug.print("hero3d: sdfgi check: partition: its outer face is {d:.2} bright with a lamp shut in behind it and {d:.2} without (+{d:.2}); with probe occlusion off {d:.2} and {d:.2} (+{d:.2})\n", .{ face_vault, face_novault, leak_on, face_vault_noocc, face_novault_noocc, leak_off });
        if (leak_off < min_leak_seen) self.fail("without probe occlusion the lamp lights the outer face of the partition by only {d:.1} levels: the check does not see a leak, wanted {d:.0}", .{ leak_off, min_leak_seen });
        if (leak_on > max_leak * leak_off) self.fail("probe occlusion keeps {d:.0}% of the leak: the face is {d:.1} levels brighter with the lamp and {d:.1} without occlusion, wanted at most {d:.0}%", .{ 100 * leak_on / @max(leak_off, 1e-3), leak_on, leak_off, 100 * max_leak });

        // Reflection.
        const d_none = imgs[@backingInt(Shot.d_none)].?;
        const d_beacon = imgs[@backingInt(Shot.d_beacon)].?;
        const d_off = imgs[@backingInt(Shot.d_beacon_off)].?;
        const d_off_none = imgs[@backingInt(Shot.d_off_none)].?;
        const vp_d = self.vps[@backingInt(Shot.d_beacon)];
        const beacon_px = pixelOf(vp_d, beacon_at, w, h);
        if (beacon_px[1] >= 0 and beacon_px[1] < @as(i32, @intCast(h)) and beacon_px[0] >= 0 and beacon_px[0] < @as(i32, @intCast(w))) self.fail("the cyan lamp is in the picture of the reflection shots, it is meant to be above it", .{});
        const pd = pixelOf(vp_d, refl_floor, w, h);
        const cy_none = cyan(rgbAround(d_none, pd, 12));
        const cy_beacon = cyan(rgbAround(d_beacon, pd, 12));
        const cy_off = cyan(rgbAround(d_off, pd, 12));
        const cy_off_none = cyan(rgbAround(d_off_none, pd, 12));
        std.debug.print("hero3d: sdfgi check: reflection: the floor is {d:.1} levels cyan (green plus blue minus 2 red) without the lamp, {d:.1} with it; with SDFGI off {d:.1} without the lamp and {d:.1} with it\n", .{ cy_none, cy_beacon, cy_off_none, cy_off });
        if (cy_beacon < cy_none + min_reflection) self.fail("the cyan lamp above the picture adds only {d:.1} levels of cyan to the floor, wanted {d:.0}", .{ cy_beacon - cy_none, min_reflection });
        if (cy_off > cy_off_none + 3) self.fail("with SDFGI off the cyan lamp still changes the floor by {d:.1} levels of cyan", .{cy_off - cy_off_none});

        // Scroll: a static point of the far wall while the camera moves 3 m across the room.
        var scroll_lum: [scroll_n]f32 = undefined;
        for (0..scroll_n) |i| {
            const img = gfx.readImageFile(scrollPng(i)) orelse return self.unreadable();
            defer img.deinit();
            const px = pixelOf(self.scroll_vps[i], scroll_wall, w, h);
            scroll_lum[i] = lumaAround(img, px, 5);
        }
        var worst: f32 = 0;
        var worst_i: usize = 1;
        for (1..scroll_n) |i| {
            const d = @abs(scroll_lum[i] - scroll_lum[i - 1]);
            if (d > worst) {
                worst = d;
                worst_i = i;
            }
        }
        const lo = std.mem.min(f32, &scroll_lum);
        const hi = std.mem.max(f32, &scroll_lum);
        std.debug.print("hero3d: sdfgi check: scroll: a point of the far wall is {d:.1} to {d:.1} bright over {d} frames in which the camera moves 3 m; the largest change from one frame to the next is {d:.2} (between frames {d} and {d})\n", .{ lo, hi, scroll_n, worst, worst_i - 1, worst_i });
        for (scroll_lum, 0..) |v, i| std.debug.print("{d:.2}{s}", .{ v, if (i + 1 == scroll_n) "\n" else " " });
        if (worst > max_scroll_step) self.fail("a static point changes by {d:.2} between two frames while the cascades scroll, wanted at most {d:.1}", .{ worst, max_scroll_step });
        if (hi - lo > max_scroll_range * hi) self.fail("a static point varies from {d:.1} to {d:.1} while the camera moves: wanted within {d:.0}%", .{ lo, hi, max_scroll_range * 100 });

        // Modes.
        const f_hidden = imgs[@backingInt(Shot.f_hidden)].?;
        const f_dyn = imgs[@backingInt(Shot.f_dyn)].?;
        const f_static = imgs[@backingInt(Shot.f_static)].?;
        const f_moved = imgs[@backingInt(Shot.f_moved)].?;
        const vp_f = self.vps[@backingInt(Shot.f_hidden)];
        const pw = pixelOf(vp_f, crate_floor, w, h);
        const wl_hidden = lumaAround(f_hidden, pw, 12);
        const wl_dyn = lumaAround(f_dyn, pw, 12);
        const wl_static = lumaAround(f_static, pw, 12);
        const wl_moved = lumaAround(f_moved, pw, 12);
        std.debug.print("hero3d: sdfgi check: modes: the floor beside the crate is {d:.1} bright without the crate, {d:.1} with a dynamic crate, {d:.1} with a static one and {d:.1} after the static one moved away\n", .{ wl_hidden, wl_dyn, wl_static, wl_moved });
        const tol = @max(max_dynamic, 0.06 * wl_hidden);
        const min_change = @max(min_static, 0.1 * wl_hidden);
        if (@abs(wl_dyn - wl_hidden) > tol) self.fail("a dynamic crate changed the floor beside it from {d:.1} to {d:.1}: it is not in the field", .{ wl_hidden, wl_dyn });
        if (@abs(wl_static - wl_hidden) < min_change) self.fail("the static crate changes the floor beside it by only {d:.1} levels, wanted {d:.0}: the field did not get it", .{ @abs(wl_static - wl_hidden), min_change });
        if (@abs(wl_moved - wl_static) < min_change) self.fail("moving the static crate changed the floor beside it by only {d:.1} levels, wanted {d:.0}: the region was not baked again", .{ @abs(wl_moved - wl_static), min_change });
        // The lamp-like crate lights the floor of the whole room a little from its new place, so the floor does not go back to
        // what it was, but most of the light must have moved with the crate.
        if (wl_moved - wl_hidden > 0.5 * (wl_static - wl_hidden)) self.fail("after the static crate moved away the floor is {d:.1}, wanted less than {d:.1} (half way from {d:.1} without it to {d:.1} with it)", .{ wl_moved, wl_hidden + 0.5 * (wl_static - wl_hidden), wl_hidden, wl_static });
        const i_off = imgs[@backingInt(Shot.i_off)].?;
        const i_dis = imgs[@backingInt(Shot.i_dis)].?;
        const pc = pixelOf(self.vps[@backingInt(Shot.i_off)], crate_face, w, h);
        const crate_diff = maxAbsAround(i_off, i_dis, pc, 10);
        std.debug.print("hero3d: sdfgi check: disabled: a crate with gi_mode disabled differs by at most {d} levels from the same crate with SDFGI off\n", .{crate_diff});
        if (crate_diff > 2) self.fail("a crate with gi_mode disabled differs by {d} levels from the picture without SDFGI", .{crate_diff});

        // Resets.
        const g_settled = imgs[@backingInt(Shot.g_settled)].?;
        const g_reset = imgs[@backingInt(Shot.g_reset)].?;
        const g_next = imgs[@backingInt(Shot.g_next)].?;
        const g_recovered = imgs[@backingInt(Shot.g_recovered)].?;
        const pg = pixelOf(self.vps[@backingInt(Shot.g_settled)], floor_l, w, h);
        const l_settled = lumaAround(g_settled, pg, 8);
        const l_reset = lumaAround(g_reset, pg, 8);
        const l_next = lumaAround(g_next, pg, 8);
        const l_recovered = lumaAround(g_recovered, pg, 8);
        std.debug.print("hero3d: sdfgi check: resetHistory: the far wall is {d:.1} bright settled, {d:.1} in the frame of the reset, {d:.1} in the next and {d:.1} 150 frames on\n", .{ l_settled, l_reset, l_next, l_recovered });
        if (l_reset > l_settled * 0.9) self.fail("the frame of resetHistory is {d:.1} against {d:.1} settled: the probes kept what they knew", .{ l_reset, l_settled });
        if (l_recovered < l_settled * 0.95) self.fail("300 frames after the reset the wall is {d:.1}, wanted {d:.1}", .{ l_recovered, l_settled * 0.95 });
        const cut_reset = imgs[@backingInt(Shot.cut_reset)].?;
        const cut_settled = imgs[@backingInt(Shot.cut_settled)].?;
        const pcut = pixelOf(self.vps[@backingInt(Shot.cut_reset)], wall_l, w, h);
        const pcut2 = pixelOf(self.vps[@backingInt(Shot.cut_settled)], wall_l, w, h);
        const c_reset = lumaAround(cut_reset, pcut, 8);
        const c_settled = lumaAround(cut_settled, pcut2, 8);
        std.debug.print("hero3d: sdfgi check: camera cut: the far wall is {d:.1} bright in the first frame of the new view and {d:.1} when settled\n", .{ c_reset, c_settled });
        if (c_reset > c_settled * 0.9) self.fail("the first frame after a camera cut is {d:.1} against {d:.1} settled: the probes kept what they knew", .{ c_reset, c_settled });

        // Still: a camera that does not move sees a picture that does not flicker, with the probes at their default rate.
        var still_sum: f32 = 0;
        for (0..still_n - 1) |i| {
            const a = gfx.readImageFile(stillPng(i)) orelse return self.unreadable();
            defer a.deinit();
            const b = gfx.readImageFile(stillPng(i + 1)) orelse return self.unreadable();
            defer b.deinit();
            still_sum += meanAbs(a, b);
        }
        const still_mean = still_sum / (still_n - 1);
        std.debug.print("hero3d: sdfgi check: still camera: the picture changes by {d:.4} levels on average from one frame to the next\n", .{still_mean});
        if (still_mean > max_still) self.fail("a still picture changes by {d:.4} levels from one frame to the next, wanted at most {d:.2}", .{ still_mean, max_still });

        // Smooth: a flat wall that only the probes light has no cell or lattice pattern.
        const w_img = imgs[@backingInt(Shot.w_wall)].?;
        const vp_w = self.vps[@backingInt(Shot.w_wall)];
        const wa = pixelOf(vp_w, Vec3.v(-1.3, 2.4, -6.0), w, h);
        const wb = pixelOf(vp_w, Vec3.v(-0.1, 0.9, -6.0), w, h);
        const wall_blotch = blotchiness(w_img, wa, wb);
        std.debug.print("hero3d: sdfgi check: smooth: the far wall varies by {d:.2}% from block to block\n", .{wall_blotch});
        if (wall_blotch > max_blotch) self.fail("the far wall varies by {d:.2}% from block to block, wanted at most {d:.2}%", .{ wall_blotch, max_blotch });

        // Corners: where the far wall, the floor and a side wall meet, a corner darkens softly, never to black.
        const corner_pts = [_]Vec3{ Vec3.v(-3.93, 0.08, -5.93), Vec3.v(3.93, 0.08, -5.93), Vec3.v(-3.9, 0.3, -5.9), Vec3.v(3.9, 0.3, -5.9) };
        var corner_min: f32 = 255;
        for (corner_pts) |cp| corner_min = @min(corner_min, lumaAround(w_img, pixelOf(vp_w, cp, w, h), 1));
        // The bottom edge of the wall, block by block, from the end of the partition (which hides the left part) to the
        // right corner, except where the crate is in front.
        var xi: i32 = 50;
        while (xi <= 390) : (xi += 1) {
            const at = pixelOf(vp_w, Vec3.v(-3.9 + 0.02 * @as(f32, @floatFromInt(xi)), 0.1, -5.99), w, h);
            if (lumaAround(w_img, at, 4) > 200) continue;
            corner_min = @min(corner_min, lumaAround(w_img, at, 1));
        }
        const wall_mid = lumaAround(w_img, pixelOf(vp_w, Vec3.v(-1.0, 1.3, -6.0), w, h), 6);
        std.debug.print("hero3d: sdfgi check: corners: the darkest 3 x 3 pixels along the bottom edge of the far wall are {d:.1} bright, the wall {d:.1}\n", .{ corner_min, wall_mid });
        if (corner_min < min_corner_level or corner_min < min_corner_share * wall_mid) self.fail("a corner of the far wall is {d:.1} bright against {d:.1} for the wall: wanted at least {d:.0} and {d:.2} of it", .{ corner_min, wall_mid, min_corner_level, min_corner_share });

        // The joints at the right end of the far wall (the green wall, the far wall and the floor meet), as a share of the
        // nearby surface: the darkest 3 x 3 pixels on each joint. Godot 4.6.3 with the same camera: 0.92 and 0.83 on the
        // two sides of the vertical joint, 0.68 below the far wall, 0.94 along the foot of the green wall (measured against the wall above it), 0.73 at
        // the corner (tools/godot-sdfgi, `room=1 exposure=0.35`).
        const cpx = pixelOf(vp_w, Vec3.v(3.98, 0.0, -5.98), w, h);
        const jfar = regionLuma(w_img, cpx[0] - 140, cpx[0] - 90, cpx[1] - 182, cpx[1] - 42);
        const jgrn = regionLuma(w_img, cpx[0] + 60, cpx[0] + 160, cpx[1] - 182, cpx[1] - 42);
        const jflr = regionLuma(w_img, cpx[0] - 240, cpx[0] - 90, cpx[1] + 38, cpx[1] + 58);
        const joints = [_]f32{
            darkest3(w_img, cpx[0] - 30, cpx[0] - 2, cpx[1] - 222, cpx[1] - 20) / jfar,
            darkest3(w_img, cpx[0] + 2, cpx[0] + 30, cpx[1] - 222, cpx[1] - 20) / jgrn,
            darkest3(w_img, cpx[0] - 340, cpx[0] - 2, cpx[1] + 2, cpx[1] + 22) / jflr,
            greenJoint(w_img, vp_w, w, h),
            darkest3(w_img, cpx[0] - 12, cpx[0] + 12, cpx[1] - 12, cpx[1] + 12) / ((jfar + jgrn + jflr) / 3),
        };
        std.debug.print("hero3d: sdfgi check: joints: darkest 3 x 3 pixels as a share of the nearby surface: far wall beside the green wall {d:.2}, green wall beside the far wall {d:.2}, floor below the far wall {d:.2}, bottom of the green wall {d:.2}, the corner {d:.2}\n", .{ joints[0], joints[1], joints[2], joints[3], joints[4] });
        for (joints, min_joint) |v, jmin| if (v < jmin) self.fail("a joint at the corner of the far wall and the green wall is {d:.2} of the nearby surface, wanted at least {d:.2}", .{ v, jmin });

        // Lattice: the lamp lights the wall behind it in a smooth pool, not in a rectangle of probes.
        const pool = blotchStats(w_img, pixelOf(vp_w, Vec3.v(0.1, 1.9, -6.0), w, h), pixelOf(vp_w, Vec3.v(2.7, 0.6, -6.0), w, h));
        const pool_blotch = pool[0];
        std.debug.print("hero3d: sdfgi check: lattice: the wall around the lamp varies by {d:.2}% from block to block, by at most {d:.2}% at one block\n", .{ pool_blotch, pool[1] });
        if (pool[1] > max_pool_peak) self.fail("the wall around the lamp has a block that differs by {d:.2}% from its neighbours, wanted at most {d:.2}%: the lit probes show as a rectangle", .{ pool[1], max_pool_peak });
        if (pool_blotch > max_pool_blotch) self.fail("the wall around the lamp varies by {d:.2}% from block to block, wanted at most {d:.2}%", .{ pool_blotch, max_pool_blotch });

        // Lamp out: the bounce of its light, which feeds back through the probes, fades fast.
        const l_lit_img = imgs[@backingInt(Shot.l_lit)].?;
        const l_off_img = imgs[@backingInt(Shot.l_off)].?;
        const pl_lit = pixelOf(self.vps[@backingInt(Shot.l_lit)], wall_l, w, h);
        const pl_off = pixelOf(self.vps[@backingInt(Shot.l_off)], wall_l, w, h);
        const lin_lit = linearOfLevel(lumaAround(l_lit_img, pl_lit, 6));
        const lin_off = linearOfLevel(lumaAround(l_off_img, pl_off, 6));
        // What the room gives the wall without the lamp (the sky's light, which stays) is not part of the lamp's light.
        const l_ref_img = imgs[@backingInt(Shot.l_ref)].?;
        const pl_ref = pixelOf(self.vps[@backingInt(Shot.l_ref)], wall_l, w, h);
        const lin_ref = linearOfLevel(lumaAround(l_ref_img, pl_ref, 6));
        const left = (lin_off - lin_ref) / @max(lin_lit - lin_ref, 1e-6);
        std.debug.print("hero3d: sdfgi check: lamp out: the far wall has radiance {d:.4} with the lamp, {d:.4} {d} frames after it went out and {d:.4} long after; {d:.1}% of the lamp's light is left\n", .{ lin_lit, lin_off, lamp_decay, lin_ref, 100 * left });
        if (lin_lit - lin_ref < min_lamp_wall) self.fail("the lamp gives the far wall radiance {d:.4}, wanted at least {d:.3}", .{ lin_lit - lin_ref, min_lamp_wall });
        if (left > max_decay) self.fail("{d} frames after the lamp went out the far wall still has {d:.0}% of its light, wanted at most {d:.0}%", .{ lamp_decay, 100 * left, 100 * max_decay });

        // Far: a static mesh that moves each frame 60 m away, where only the coarsest cascade has it, does not stir the
        // light of the room.
        var far_sum: f32 = 0;
        for (0..far_n - 1) |i| {
            const a = gfx.readImageFile(farPng(i)) orelse return self.unreadable();
            defer a.deinit();
            const b = gfx.readImageFile(farPng(i + 1)) orelse return self.unreadable();
            defer b.deinit();
            far_sum += meanAbs(a, b);
        }
        const far_mean = far_sum / (far_n - 1);
        std.debug.print("hero3d: sdfgi check: far mover: with a static crate moving every frame 60 m away the picture changes by {d:.4} levels on average from one frame to the next\n", .{far_mean});
        if (far_mean > max_far) self.fail("a static mesh moving 60 m away makes the picture change by {d:.4} levels a frame, wanted at most {d:.4}", .{ far_mean, max_far });

        // Warm-up: from the first frame with SDFGI on, in the room and after a camera teleport, the picture is close to
        // the settled one and moves little from frame to frame.
        inline for (.{ "warm", "tele" }) |tag| {
            const ref_img = imgs[@backingInt(if (comptime std.mem.eql(u8, tag, "warm")) Shot.warm_ref else Shot.tele_ref)].?;
            // Frame 0 is the one in which SDFGI is switched on or the camera jumps: the picture of the frame is drawn before
            // the switch, so the first one with the new state is frame 1.
            var prev = gfx.readImageFile(warmPng(tag, 1)) orelse return self.unreadable();
            const first_gap = meanAbs(prev, ref_img);
            var worst_step: f32 = 0;
            var worst_at: usize = 0;
            for (2..warm_n) |i| {
                const cur = gfx.readImageFile(warmPng(tag, i)) orelse {
                    prev.deinit();
                    return self.unreadable();
                };
                const d = meanAbs(prev, cur);
                if (d > worst_step) {
                    worst_step = d;
                    worst_at = i;
                }
                prev.deinit();
                prev = cur;
            }
            prev.deinit();
            std.debug.print("hero3d: sdfgi check: {s}: the first frame is {d:.2} levels from the settled picture; the largest change from one frame to the next in the first {d} frames is {d:.2} (frame {d})\n", .{ tag, first_gap, warm_n, worst_step, worst_at });
            if (first_gap > max_first_gap) self.fail("{s}: the first frame is {d:.2} levels from the settled picture, wanted at most {d:.1}", .{ tag, first_gap, max_first_gap });
            if (worst_step > max_warm_step) self.fail("{s}: the picture changes by {d:.2} levels from one frame to the next while the light settles, wanted at most {d:.2}", .{ tag, worst_step, max_warm_step });
        }

        // Blocks: the largest change of the mean of a 16 x 16 block from one frame to the next, over all blocks, in each
        // situation. A group of probes that updates on its own while the rest of the room holds still shows here.
        inline for (.{ .{ "warm", warm_n, 2, max_block_start }, .{ "tele", warm_n, 2, max_block_start }, .{ "lon", warm_n, 1, max_block_lamp }, .{ "loff", warm_n, 1, max_block_lamp }, .{ "walk", walk_n, 0, max_block_walk }, .{ "mov", mov_n, 0, max_block_move } }) |sit| {
            const tag = sit[0];
            const n: usize = sit[1];
            const from: usize = sit[2];
            var prev = gfx.readImageFile(warmPng(tag, from)) orelse return self.unreadable();
            var blk_worst: f32 = 0;
            var blk_at: usize = 0;
            std.debug.print("hero3d: sdfgi check: blocks {s}:", .{tag});
            var last_step: f32 = std.math.inf(f32);
            var grew = false;
            for (from + 1..n) |i| {
                const cur = gfx.readImageFile(warmPng(tag, i)) orelse {
                    prev.deinit();
                    return self.unreadable();
                };
                const d = blockStep(prev, cur);
                std.debug.print(" {d:.1}", .{d});
                if (d > last_step * max_step_growth + 1) grew = true;
                last_step = d;
                if (d > blk_worst) {
                    blk_worst = d;
                    blk_at = i;
                }
                prev.deinit();
                prev = cur;
            }
            prev.deinit();
            std.debug.print("\nhero3d: sdfgi check: blocks {s}: the largest change of a 16 x 16 block between two frames is {d:.2} levels (frame {d}), wanted at most {d:.1}\n", .{ tag, blk_worst, blk_at, @as(f32, sit[3]) });
            if (grew and (comptime std.mem.eql(u8, tag, "lon") or std.mem.eql(u8, tag, "loff"))) self.fail("{s}: the change of a block from one frame to the next grows while the light fades: the probes do not move together", .{tag});
            if (blk_worst > sit[3]) self.fail("{s}: a 16 x 16 block changes by {d:.2} levels from one frame to the next, wanted at most {d:.1}", .{ tag, blk_worst, @as(f32, sit[3]) });
        }

        // A light that moves in every frame moves the picture (its own light on the surfaces, and the bounce that follows it).
        {
            const m0 = gfx.readImageFile(warmPng("mov", 0)) orelse return self.unreadable();
            defer m0.deinit();
            const m1 = gfx.readImageFile(warmPng("mov", mov_n - 1)) orelse return self.unreadable();
            defer m1.deinit();
            const moved = meanAbs(m0, m1);
            std.debug.print("hero3d: sdfgi check: moving light: the picture differs by {d:.2} levels on average between the first and the last of {d} frames\n", .{ moved, mov_n });
            if (moved < min_move_change) self.fail("a point light that moves through the room changes the picture by {d:.2} levels, wanted at least {d:.1}", .{ moved, min_move_change });
        }

        // Dark: a closed box with nothing in it stays dark under a bright sky and sun, at its joints too.
        const dark = imgs[@backingInt(Shot.box_dark)].?;
        const vp_dark = self.vps[@backingInt(Shot.box_dark)];
        const da = pixelOf(vp_dark, Vec3.v(box_c.x - 1.9, box_c.y + 1.6, box_c.z - 2), w, h);
        const db = pixelOf(vp_dark, Vec3.v(box_c.x + 1.9, box_c.y - 1.6, box_c.z - 2), w, h);
        const dark_level = 255 * std.math.pow(f32, linearIn(dark, da, db) * tonemap_exposure, 1.0 / 2.2);
        const djf = pixelOf(vp_dark, Vec3.v(box_c.x, box_c.y - 2, box_c.z - 1.85), w, h);
        const djw = pixelOf(vp_dark, Vec3.v(box_c.x, box_c.y - 1.85, box_c.z - 2), w, h);
        const dark_joint = @max(lumaAround(dark, djf, 3), lumaAround(dark, djw, 3));
        std.debug.print("hero3d: sdfgi check: dark: the back wall of the closed box is {d:.1} levels bright under a bright sky and sun, its joint with the floor (15 cm either side of it) {d:.1}\n", .{ dark_level, dark_joint });
        if (dark_level > max_dark or dark_joint > max_dark) self.fail("a closed box is {d:.1} levels bright inside ({d:.1} at the joint with the floor) under a bright sky, wanted at most {d:.0}: the sky or sun leaks in", .{ dark_level, dark_joint, max_dark });

        // Energy: in a closed box of albedo a with a lamp and nothing else, the light that bounced on is the
        // infinite series, a / (1 - a) times what the first bounce gave.
        const box_0 = imgs[@backingInt(Shot.box_fb0)].?;
        const box_1 = imgs[@backingInt(Shot.box_fb1)].?;
        const vp_box = self.vps[@backingInt(Shot.box_fb1)];
        const ba = pixelOf(vp_box, Vec3.v(box_c.x - 1.2, box_c.y + 1.2, box_c.z - 2), w, h);
        const bb = pixelOf(vp_box, Vec3.v(box_c.x + 1.2, box_c.y + 0.2, box_c.z - 2), w, h);
        const lin_0 = linearIn(box_0, ba, bb);
        const lin_1 = linearIn(box_1, ba, bb);
        var series: f32 = 0;
        for (box_albedo) |a| series += a * a / (1 - a) / 3;
        const first_bounce = series * box_lamp_radiance * box_lamp_area / box_wall_area;
        if (lin_0 < min_box_direct) self.fail("the closed box that the camera glided to over 300 m has a lamp and a wall of radiance {d:.4}, wanted at least {d:.2}: the grids did not follow the camera", .{ lin_0, min_box_direct });
        std.debug.print("hero3d: sdfgi check: energy: the back wall of the closed box has radiance {d:.4} without bounce and {d:.4} with it; the bounced share is {d:.4}, the series gives {d:.4} for a uniform box\n", .{ lin_0, lin_1, lin_1 - lin_0, first_bounce });
        if (lin_1 - lin_0 < (1 - box_tol) * first_bounce or lin_1 - lin_0 > (1 + box_tol) * first_bounce) self.fail("the bounced light on the box wall is {d:.4}, the closed form gives {d:.4} (within {d:.0}%)", .{ lin_1 - lin_0, first_bounce, 100 * box_tol });

        // Screen space indirect light on top. Where the probes reach, they replace the sky's ambient light, the only light
        // that the stage's openness darkens, so on top of SDFGI the stage adds the bounce of the screen alone: a little
        // (0.01 levels in this dark room). With the settled light being the same in both shots, the picture can only differ
        // by that; the earlier bound of 0.02 levels at least was met by the light settling again after the reset (3.2 levels).
        if (self.can_ssil) {
            const j_off = imgs[@backingInt(Shot.j_off)].?;
            const j_on = imgs[@backingInt(Shot.j_on)].?;
            const pj = pixelOf(self.vps[@backingInt(Shot.j_off)], floor_l, w, h);
            const lj_off = lumaAround(j_off, pj, 8);
            const lj_on = lumaAround(j_on, pj, 8);
            const dj = meanAbs(j_off, j_on);
            std.debug.print("hero3d: sdfgi check: ssil on top: the far wall is {d:.1} bright without it and {d:.1} with it; the pictures differ by {d:.2} levels on average\n", .{ lj_off, lj_on, dj });
            if (lj_on < 0.6 * lj_off or lj_on > 1.6 * lj_off) self.fail("with the ssil stage on top the far wall goes from {d:.1} to {d:.1}", .{ lj_off, lj_on });
            if (dj > max_ssil_change) self.fail("the ssil stage on top changes the picture by {d:.2} levels, wanted at most {d:.1}", .{ dj, max_ssil_change });
        }

        std.debug.print("hero3d: sdfgi check: memory: SDFGI keeps {d:.1} MB of images\n", .{@as(f64, @floatFromInt(r3d.render.sdfgiMemoryBytes())) / 1.0e6});
        if (!self.failed) std.debug.print("hero3d: sdfgi check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --sdfgi-ref has to run first)", .{});
        return 1;
    }
};

/// The closed box: albedo of its walls (the material's, per colour channel), the lamp's radiance and its surface (a cube of
/// 1 m, five cells: a lamp of two cells gives 49% more bounce than its surface should, one of four cells 23%, see the README),
/// the surface of the six walls inside.
const box_albedo = [3]f32{ 0.5, 0.483333, 0.466667 };
const box_lamp_radiance: f32 = 5;
const box_lamp_area: f32 = 6 * 1.0 * 1.0;
const box_wall_area: f32 = 6 * 4 * 4;
/// The wall is not uniformly lit (corners are darker, the wall behind the lamp brighter), so the region mean is only
/// within this share of the mean over all the walls (measured: 3% under).
const box_tol: f32 = 0.10;
/// Radiance of the box wall in the lamp's light alone, at least (0.14 measured).
const min_box_direct: f32 = 0.04;
/// The far wall varies by 0.35% with probes 1.6 m apart (0.20% with probes 0.8 m apart, bound 0.30% then).
const max_blotch: f32 = 0.4;
/// The darkest 3 x 3 pixels along the bottom edge of the far wall and in its lower corners: 82.9 against 111.5 for the
/// wall. Without the fix of the cells next to solid ones 31.7, and 0.0 without the fill.
const min_corner_level: f32 = 10;
const min_corner_share: f32 = 0.5;
/// The wall around the lamp, from 0.6 m to 1.9 m high, 0.16% and at most 1.22% at one block; the dense probes before
/// the occlusion volume gave 0.73% and 6.03%, a rectangle of lit probes.
const max_pool_blotch: f32 = 0.3;
const max_pool_peak: f32 = 2.5;
const max_dark: f32 = 6;

/// What the numbers above have to reach (see the measurements the check prints).
const min_gain: f32 = 2;
const min_bleed: f32 = 20;
const min_feedback: f32 = 1.1;
const min_emission: f32 = 1.2;
const max_leak: f32 = 0.5;
const min_leak_seen: f32 = 5;
const min_reflection: f32 = 6;
const max_scroll_step: f32 = 0.8;
const max_scroll_range: f32 = 0.15;
const max_dynamic: f32 = 3;
const min_static: f32 = 5;
const max_still: f32 = 0.3;
/// The lamp of the room lights the far wall to at least this radiance, and 60 frames after it is put out the wall has
/// at most this share left.
/// The picture of a settled room does not change at all (0.0000 measured; 0.0012 when a mover far away reset the probes).
const max_far: f32 = 0.0005;
/// Godot's shares times 0.9, for the five places of `joints` in the check.
const min_joint = [_]f32{ 0.83, 0.75, 0.61, 0.85, 0.66 };
/// The largest change of a 16 x 16 block between two frames. Godot 4.6.3 in the same room (tools/godot-sdfgi, `series=`):
/// after the first frame 108 at start (this code: 1), 214 walking at 5 m/s (this code: 203, almost all of it the motion of
/// the camera, bound at Godot's plus 20%). For a lamp Godot's numbers do not compare: its light is a real light that
/// lights the room at once, and only its bounce fades (steps of 0.1 to 0.4); here the lamp is a mesh that gives off light
/// and everything it does to the room fades in, from 30 levels in the first frame (a fifth of the change) down; switching
/// off, 13. The bound is what this code measures plus a margin, and the steps may not grow (see `max_step_growth`).
const max_block_start: f32 = 10;
const max_block_lamp: f32 = 40;
const max_block_walk: f32 = 257;
/// A point light that moves in every frame (x = 3 sin(0.03 k) m, 3.6 m/s at most): Godot 4.6.3 in the same room with an omni
/// light of the same colour and range gives at most 13.6 levels (`mode=moving`, almost all of it the light's own direct
/// light on the surfaces it passes); this code is bound by the same number (it measures 3.7).
const max_block_move: f32 = 13.6;
/// What a point light gives in `moverAt`, as the intensity of Godot's omni light of energy 8 (divided by pi there).
const mover_intensity: f32 = 8 * std.math.pi;
const min_move_change: f32 = 1;
const max_ssil_change: f32 = 1;
/// Over a lamp switching on or off the largest block step of a frame is at most this much (and 1 level) more than the one
/// before: a fade shrinks, while probes that update one group after another make it jump (the code before gave 117, 78, 0,
/// 89, 104, 0 ...).
const max_step_growth: f32 = 1.25;
/// The first frame with SDFGI on is within this many levels (mean over the picture) of the settled one, and no two
/// frames after it differ by more than the second.
/// Measured: the first frame 3.5 (room) and 1.5 (teleport) levels from the settled one, the largest step 0.1; the code
/// without the warm-up gives 44 and 29, and 15 and 14.
const max_first_gap: f32 = 8;
const max_warm_step: f32 = 2;
const min_lamp_wall: f32 = 0.02;
const max_decay: f32 = 0.1;

/// Where the light of the moving light phase is in its `k`-th frame.
fn moverAt(k: u32) Vec3 {
    return Vec3.v(3.0 * @sin(0.03 * @as(f32, @floatFromInt(k))), 1.2, -3.0);
}

fn setView(sim: *game.Sim, v: View) void {
    place(sim, "focus", v.focus);
    const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
    orbit.yaw = v.yaw;
    orbit.pitch = v.pitch;
    orbit.distance = v.distance;
    sim.world.get(c3.Camera3D, sim.orbit_cam).?.fov_deg = v.fov;
}

fn envOf(sim: *game.Sim) ?*r3d.Environment {
    const ent = game.byName(&sim.world, "environment") orelse return null;
    return sim.world.get(r3d.Environment, ent);
}

fn setEnergy(sim: *game.Sim, k: f32) void {
    if (envOf(sim)) |env| env.energy = k;
}

fn setSdfgi(sim: *game.Sim, on: bool) void {
    if (envOf(sim)) |env| env.sdfgi = on;
}

fn setFeedback(sim: *game.Sim, k: f32) void {
    if (envOf(sim)) |env| env.sdfgi_bounce_feedback = k;
}

fn setOcclusion(sim: *game.Sim, on: bool) void {
    if (envOf(sim)) |env| env.sdfgi_use_occlusion = on;
}

fn setSsil(sim: *game.Sim, on: bool) void {
    if (envOf(sim)) |env| env.ssil = on;
}

fn setGi(sim: *game.Sim, name: []const u8, mode: r3d.MeshRenderer.GiMode) void {
    const ent = game.byName(&sim.world, name) orelse return;
    sim.world.get(r3d.MeshRenderer, ent).?.gi_mode = mode;
}

/// Ambient occlusion of the screen darkens a pixel next to a dynamic mesh; the check looks at the light of SDFGI alone.
fn setNoSsao() void {
    for ([_][]const u8{ "ssao_depth", "ssao", "ssao_blur" }) |n| _ = gfx.setPassEnabled(n, false);
}

fn hideLamps(sim: *game.Sim) void {
    place(sim, "lamp", Vec3.v(lamp_at.x, hidden_y, lamp_at.z));
    place(sim, "vault lamp", Vec3.v(vault_at.x, hidden_y, vault_at.z));
}

fn setSunIntensity(sim: *game.Sim, k: f32) void {
    const ent = game.byName(&sim.world, "sun") orelse return;
    sim.world.get(r3d.DirectionalLight, ent).?.intensity = k;
}

fn setSun(sim: *game.Sim, on: bool) void {
    const ent = game.byName(&sim.world, "sun") orelse return;
    sim.world.get(r3d.DirectionalLight, ent).?.enabled = on;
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

/// How red a colour is: red minus the mean of green and blue, in levels.
fn redness(c: [3]f32) f32 {
    return c[0] - 0.5 * (c[1] + c[2]);
}

/// How cyan: green plus blue minus twice red.
fn cyan(c: [3]f32) f32 {
    return c[1] + c[2] - 2 * c[0];
}

fn lumaOf(c: [3]f32) f32 {
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

/// The radiance (linear, before exposure) that a level of the tonemapped, sRGB encoded picture stands for.
fn linearOfLevel(level: f32) f32 {
    const c = level / 255;
    const lin = if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
    const y = std.math.clamp(lin, 0, 0.999);
    const a = 2.43 * y - 2.51;
    const b = 0.59 * y - 0.03;
    const d = 0.14 * y;
    const x = (-b - @sqrt(@max(b * b - 4 * a * d, 0))) / (2 * a);
    return x / tonemap_exposure;
}

/// Mean radiance of the pixels in the rectangle with corners `a` and `b`, over the three channels.
fn linearIn(img: gfx.Rgba, a: [2]i32, b: [2]i32) f32 {
    const x0 = std.math.clamp(@min(a[0], b[0]), 0, @as(i32, @intCast(img.w)));
    const x1 = std.math.clamp(@max(a[0], b[0]), 0, @as(i32, @intCast(img.w)));
    const y0 = std.math.clamp(@min(a[1], b[1]), 0, @as(i32, @intCast(img.h)));
    const y1 = std.math.clamp(@max(a[1], b[1]), 0, @as(i32, @intCast(img.h)));
    var sum: f64 = 0;
    var n: f64 = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const o = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
            for (0..3) |ch| sum += linearOfLevel(@floatFromInt(img.px[o + ch]));
            n += 3;
        }
    }
    return @floatCast(sum / n);
}

/// How much the brightness of a flat area changes from block to block: the mean absolute Laplacian of the mean luma
/// of 8 pixel blocks, in percent of the mean luma. A smooth gradient scores 0.
fn blotchiness(img: gfx.Rgba, a: [2]i32, b: [2]i32) f32 {
    return blotchStats(img, a, b)[0];
}

/// The mean absolute Laplacian of `blotchiness` and the largest one, both in percent of the mean luma: an edge, such
/// as the border of a rectangle of lit probes, scores high in the second even when the first is small.
fn blotchStats(img: gfx.Rgba, a: [2]i32, b: [2]i32) [2]f32 {
    const bs = 8;
    const x0 = @min(a[0], b[0]);
    const y0 = @min(a[1], b[1]);
    const gx: usize = @intCast(@divTrunc(@max(a[0], b[0]) - x0, bs));
    const gy: usize = @intCast(@divTrunc(@max(a[1], b[1]) - y0, bs));
    if (gx < 3 or gy < 3) return .{ 0, 0 };
    var cells: [64][128]f32 = undefined;
    const nx: usize = @min(gx, 128);
    const ny: usize = @min(gy, 64);
    var mean: f64 = 0;
    for (0..ny) |j| {
        for (0..nx) |i| {
            const c = rgbAround(img, .{ x0 + @as(i32, @intCast(i * bs + bs / 2)), y0 + @as(i32, @intCast(j * bs + bs / 2)) }, bs / 2 - 1);
            cells[j][i] = lumaOf(c);
            mean += cells[j][i];
        }
    }
    mean /= @floatFromInt(nx * ny);
    var sum: f64 = 0;
    var peak: f64 = 0;
    for (1..ny - 1) |j| {
        for (1..nx - 1) |i| {
            const lap = @abs(4 * cells[j][i] - cells[j - 1][i] - cells[j + 1][i] - cells[j][i - 1] - cells[j][i + 1]);
            sum += lap;
            peak = @max(peak, lap);
        }
    }
    return .{ @floatCast(sum / @as(f64, @floatFromInt((nx - 2) * (ny - 2))) / mean * 100), @floatCast(peak / mean * 100) };
}

/// The largest difference of the mean luma of a 16 x 16 block between two pictures of the same size.
fn blockStep(a: gfx.Rgba, b: gfx.Rgba) f32 {
    const bs = 16;
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + bs <= a.h) : (by += bs) {
        var bx: usize = 0;
        while (bx + bs <= a.w) : (bx += bs) {
            var sa: f32 = 0;
            var sb: f32 = 0;
            var y: usize = by;
            while (y < by + bs) : (y += 2) {
                var x: usize = bx;
                while (x < bx + bs) : (x += 2) {
                    const o = (y * a.w + x) * 4;
                    sa += 0.2126 * @as(f32, @floatFromInt(a.px[o])) + 0.7152 * @as(f32, @floatFromInt(a.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(a.px[o + 2]));
                    sb += 0.2126 * @as(f32, @floatFromInt(b.px[o])) + 0.7152 * @as(f32, @floatFromInt(b.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(b.px[o + 2]));
                }
            }
            worst = @max(worst, @abs(sa - sb) / 64.0);
        }
    }
    return worst;
}

/// The darkest 3 x 3 pixels along the foot of the green wall (6 cm up), as a share of the wall 1.3 m up at the same place,
/// for the stretch of it that is in the picture, from the far wall to 2 m in front of it.
fn greenJoint(img: gfx.Rgba, vp: m3.Mat4, w: usize, h: usize) f32 {
    var best: f32 = 10;
    var z: f32 = -5.9;
    while (z < -3.9) : (z += 0.2) {
        const lo = pixelOf(vp, Vec3.v(3.97, 0.06, z), w, h);
        const up = pixelOf(vp, Vec3.v(3.97, 1.3, z), w, h);
        if (lo[0] < 4 or lo[0] >= @as(i32, @intCast(w)) - 4 or lo[1] < 4 or lo[1] >= @as(i32, @intCast(h)) - 4 or up[0] < 4 or up[0] >= @as(i32, @intCast(w)) - 4) continue;
        best = @min(best, lumaAround(img, lo, 1) / @max(lumaAround(img, up, 1), 1e-3));
    }
    return best;
}

fn regionLuma(img: gfx.Rgba, x0: i32, x1: i32, y0: i32, y1: i32) f32 {
    var sum: f32 = 0;
    var n: f32 = 0;
    var y = y0;
    while (y < y1) : (y += 2) {
        var x = x0;
        while (x < x1) : (x += 2) {
            sum += lumaAround(img, .{ x, y }, 0);
            n += 1;
        }
    }
    return sum / @max(n, 1);
}

/// The darkest mean of 3 x 3 pixels with their centre in the rectangle.
fn darkest3(img: gfx.Rgba, x0: i32, x1: i32, y0: i32, y1: i32) f32 {
    var best: f32 = 255;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) best = @min(best, lumaAround(img, .{ x, y }, 1));
    }
    return best;
}

fn lumaAround(img: gfx.Rgba, at: [2]i32, r: i32) f32 {
    const c = rgbAround(img, at, r);
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

/// The mean absolute difference of two whole images, in levels.
fn meanAbs(a: gfx.Rgba, b: gfx.Rgba) f32 {
    var sum: f64 = 0;
    for (a.px, b.px) |x, y| sum += @abs(@as(f64, @floatFromInt(x)) - @as(f64, @floatFromInt(y)));
    return @floatCast(sum / @as(f64, @floatFromInt(a.px.len)));
}

/// The most the two images differ in the square around `at`.
fn maxAbsAround(a: gfx.Rgba, b: gfx.Rgba, at: [2]i32, r: i32) i32 {
    var most: i32 = 0;
    var j: i32 = -r;
    while (j <= r) : (j += 1) {
        var i: i32 = -r;
        while (i <= r) : (i += 1) {
            const xx = std.math.clamp(at[0] + i, 0, @as(i32, @intCast(a.w)) - 1);
            const yy = std.math.clamp(at[1] + j, 0, @as(i32, @intCast(a.h)) - 1);
            const o = (@as(usize, @intCast(yy)) * a.w + @as(usize, @intCast(xx))) * 4;
            for (0..3) |ch| most = @max(most, @as(i32, @intCast(@abs(@as(i32, a.px[o + ch]) - @as(i32, b.px[o + ch])))));
        }
    }
    return most;
}
