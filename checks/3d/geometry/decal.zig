//! Rendered check of decals (`checks3d --check=decal`, needs a window and a GPU). `scenes/decal.scene` is a floor and two walls
//! under a sun, seen from 11 m at 29 degrees, with three decals: one on the floor (3 x 2 x 3 m), one on the back wall (a
//! quarter turn about x, so it projects along +z) and one beside a short wall that faces away from it. Every decal's
//! picture is `decals/target.png`, two rings of red and white spokes.
//!
//! Two decals far outside the view, always on, name every texture the check uses, so that the texture array is the same in
//! every shot (they are in the scene; a decal's textures load whether it is in view or not).
//!
//! - Off: no decal in view, a decal that is inert (opacity 0, albedo mix 0), a decal whose cull mask shares no bit with
//!   the floor's layers and one that is further than its distance fade, all give the shot of the scene without
//!   decals, to the byte. Giving the floor the layer the mask asks for brings the decal back, to the byte of the
//!   decal alone.
//! - Footprint: a decal on the floor changes the floor inside its box and not one pixel outside it, and how much it changes
//!   there is a number (the mean of the difference) within a band.
//! - Albedo mix: half the mix is about half the change.
//! - Fades: a floor 0.5 m below the box's centre gets what the lower fade gives, 0.5 m above what the upper fade gives (a
//!   steeper curve gives less), further away less, and a floor outside the box nothing.
//! - Normal fade: a wall at a right angle to the decal's up axis is painted by a decal with no normal fade and not
//!   at all, to the byte, by one with a normal fade of 0.5, while the floor of the same decal keeps its paint.
//! - Normal, ORM and emission: a normal map that tilts the painted floor towards the sun lights it more than a flat decal;
//!   a metal ORM texture takes the diffuse light of the paint away; an emission texture alone adds a blue-green glow where
//!   the floor was dark and leaves the rest alone.
//! - Fade: a floor that fades out with the distance (a dither) under the decal gets the decal's paint on every pixel the fade
//!   draws that the solid floor would get it on, and none on the pixels the fade drops.
//! - Series: the camera orbits the floor decal and the wall decal 0.23 degrees a frame (the wall decal moves 1.4 pixels a frame), without and with
//!   TAA, with the decals on and off. The decals show `decals/fine.png`, a checker of one texel, whose mean is flat grey
//!   where it is filtered well and which shimmers where it is not. In the blocks of 16 x 16 and of 4 x 4 pixels inside the
//!   decals, the mean of a block may not change its step from one frame to the next (a second difference) by more than a
//!   small bound, with the decals on or off.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;

const dir = "zig-out/";

const Decal = render3d.Decal;

const Setup = *const fn (*ecs.World) void;

const Shot = struct { name: []const u8, setup: Setup };

// ------------------------------------------------------------------------------ states

fn decalOf(world: *ecs.World, name: []const u8) *Decal {
    const ent = common.byName(world, name).?;
    return world.get(Decal, ent).?;
}

/// Puts the three meshes on `layers`. They stay one batch (and so one draw, in the order of distance) as long as they share
/// them.
fn setLayers(world: *ecs.World, layers: u32) void {
    inline for (.{ "floor", "wall", "fade wall" }) |n| world.get(render3d.Mesh3D, common.byName(world, n).?).?.layers = layers;
}

fn place(world: *ecs.World, name: []const u8, p: Vec3) void {
    const ent = common.byName(world, name).?;
    world.get(e.transform.Transform3D, ent).?.pos = p;
}

/// Everything the scene file says, with every decal off.
fn base(world: *ecs.World) void {
    inline for (.{ "floor decal", "wall decal", "fade decal" }) |n| {
        const d = decalOf(world, n);
        const keep = d.*;
        d.* = .{ .enabled = false, .size = keep.size, .texture_albedo = "decals/target.png" };
    }
    place(world, "floor decal", Vec3.v(0, 0, 0));
    setLayers(world, 1);
    const fm = world.get(render3d.Mesh3D, common.byName(world, "floor").?).?;
    fm.visible = true;
    fm.visibility_range_end = 0;
    fm.visibility_range_end_margin = 0;
    fm.visibility_range_fade_mode = .disabled;
}

/// The floor fades out with the distance to the camera (11 m): its range ends at 12 m over 2 m, so about half of it is drawn,
/// in a dither.
fn fadeFloor(world: *ecs.World) void {
    const fm = world.get(render3d.Mesh3D, common.byName(world, "floor").?).?;
    fm.visibility_range_end = 12;
    fm.visibility_range_end_margin = 2;
    fm.visibility_range_fade_mode = .self;
}

fn sFadeRef(world: *ecs.World) void {
    base(world);
    fadeFloor(world);
}

fn sFadeDecal(world: *ecs.World) void {
    sFloor(world);
    fadeFloor(world);
}

fn sHidden(world: *ecs.World) void {
    base(world);
    world.get(render3d.Mesh3D, common.byName(world, "floor").?).?.visible = false;
}

fn sRef(world: *ecs.World) void {
    base(world);
}

fn sInert(world: *ecs.World) void {
    base(world);
    const d = decalOf(world, "floor decal");
    d.enabled = true;
    d.albedo_mix = 0;
    d.modulate = .{ .r = 1, .g = 1, .b = 1, .a = 0 };
}

fn sAll(world: *ecs.World) void {
    base(world);
    inline for (.{ "floor decal", "wall decal", "fade decal" }) |n| decalOf(world, n).enabled = true;
}

fn sNormalFade(world: *ecs.World) void {
    sAll(world);
    decalOf(world, "fade decal").normal_fade = 0.5;
}

fn sFloor(world: *ecs.World) void {
    base(world);
    decalOf(world, "floor decal").enabled = true;
}

fn sMix(world: *ecs.World) void {
    sFloor(world);
    decalOf(world, "floor decal").albedo_mix = 0.5;
}

fn sAt(world: *ecs.World, y: f32, upper: f32, lower: f32) void {
    sFloor(world);
    place(world, "floor decal", Vec3.v(0, y, 0));
    const d = decalOf(world, "floor decal");
    d.upper_fade = upper;
    d.lower_fade = lower;
}

fn sBelow(world: *ecs.World) void {
    sAt(world, 0.5, 3, 0.3);
}

fn sAbove(world: *ecs.World) void {
    sAt(world, -0.5, 3, 0.3);
}

fn sBelowFar(world: *ecs.World) void {
    sAt(world, 0.9, 3, 0.3);
}

fn sOutside(world: *ecs.World) void {
    sAt(world, 1.2, 0.3, 0.3);
}

fn sNormal(world: *ecs.World) void {
    sFloor(world);
    decalOf(world, "floor decal").texture_normal = "decals/tilt_n.png";
}

fn sMetal(world: *ecs.World) void {
    sFloor(world);
    decalOf(world, "floor decal").texture_orm = "decals/metal_orm.png";
}

fn sEmission(world: *ecs.World) void {
    base(world);
    const d = decalOf(world, "floor decal");
    d.enabled = true;
    d.texture_albedo = "";
    d.texture_emission = "decals/target_glow.png";
}

fn sMaskOff(world: *ecs.World) void {
    sFloor(world);
    decalOf(world, "floor decal").mask = 2;
}

fn sMaskOn(world: *ecs.World) void {
    sMaskOff(world);
    setLayers(world, 3);
}

fn sDistance(world: *ecs.World) void {
    sFloor(world);
    const d = decalOf(world, "floor decal");
    d.distance_fade = true;
    d.distance_fade_begin = 2;
    d.distance_fade_length = 1;
}

/// The floor and the wall decal with the fine checker: the state of the series. The decals are 2.2 m wide, so that the
/// 512 texel checker has at least 2.5 texels to a pixel at the near edge: from there on the mip chain is flat grey, and any
/// shimmer comes from how the decal is sampled. (A checker of one texel at between 1 and 2 texels to a pixel shows moire
/// with any trilinear filter: that is the texture, not the decal.)
fn sFine(world: *ecs.World) void {
    base(world);
    inline for (.{ "floor decal", "wall decal" }) |n| {
        const d = decalOf(world, n);
        d.enabled = true;
        d.texture_albedo = "decals/fine.png";
        d.size.x = 2.2;
        d.size.z = 2.2;
    }
}

fn sFull(world: *ecs.World) void {
    sFloor(world);
    const d = decalOf(world, "floor decal");
    d.texture_normal = "decals/target_n.png";
    d.texture_orm = "decals/target_orm.png";
    d.texture_emission = "decals/target_glow.png";
    d.emission_energy = 1.5;
    decalOf(world, "wall decal").enabled = true;
    decalOf(world, "wall decal").texture_normal = "decals/target_n.png";
}

const shots = [_]Shot{
    .{ .name = "ref", .setup = sRef },
    .{ .name = "inert", .setup = sInert },
    .{ .name = "all", .setup = sAll },
    .{ .name = "normal fade", .setup = sNormalFade },
    .{ .name = "floor", .setup = sFloor },
    .{ .name = "mix", .setup = sMix },
    .{ .name = "below", .setup = sBelow },
    .{ .name = "above", .setup = sAbove },
    .{ .name = "below far", .setup = sBelowFar },
    .{ .name = "outside", .setup = sOutside },
    .{ .name = "normal", .setup = sNormal },
    .{ .name = "metal", .setup = sMetal },
    .{ .name = "emission", .setup = sEmission },
    .{ .name = "mask off", .setup = sMaskOff },
    .{ .name = "mask on", .setup = sMaskOn },
    .{ .name = "distance", .setup = sDistance },
    .{ .name = "full", .setup = sFull },
    .{ .name = "fade ref", .setup = sFadeRef },
    .{ .name = "fade decal", .setup = sFadeDecal },
    .{ .name = "hidden", .setup = sHidden },
};
const n_shots = shots.len;
const i_ref = 0;
const i_inert = 1;
const i_all = 2;
const i_nfade = 3;
const i_floor = 4;
const i_mix = 5;
const i_below = 6;
const i_above = 7;
const i_below_far = 8;
const i_outside = 9;
const i_normal = 10;
const i_metal = 11;
const i_emission = 12;
const i_mask_off = 13;
const i_mask_on = 14;
const i_distance = 15;
const i_full = 16;
const i_fade_ref = 17;
const i_fade_decal = 18;
const i_hidden = 19;

const gap = 8;
const t_shots = 6;

const series_n = 14;
const series_len = series_n + 4;
const series_gap = 6;
/// The orbit's step, in radians: the wall decal, 4.4 m from the pivot, moves 1.4 pixels a frame.
const orbit_step: f32 = 0.004;
/// The series: the fine checker with the decals on and off, then the target and its swim, without and with TAA.
const n_series = 6;
const fine_on = 0;
const fine_off = 1;
const swim_plain = 2;
const fine_on_taa = 3;
const fine_off_taa = 4;
const swim_taa = 5;
const t_series = t_shots + gap * n_shots + 4;
const t_taa = t_series + 3 * (series_len + series_gap) + 2;
const t_ser = [n_series]u32{
    t_series,
    t_series + (series_len + series_gap),
    t_series + 2 * (series_len + series_gap),
    t_taa + 50,
    t_taa + 50 + (series_len + series_gap),
    t_taa + 50 + 2 * (series_len + series_gap),
};
const t_end = t_ser[5] + series_len + 4;
/// The state each series starts from.
const series_setup = [n_series]Setup{ sFine, sRef, sAll, sFine, sRef, sAll };

// ------------------------------------------------------------------------------ the check

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    vp: Mat4 = Mat4.identity,
    region: [2]Quad = undefined,
    swim_vp: [2][series_n]Mat4 = undefined,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (k == 0) {
            grade(gx);
            setYaw(world, 0);
            sRef(world);
        }
        if (k == t_shots - 1) {
            self.vp = gx.r3d.frame.vp_still;
            self.region = self.regions();
        }
        if (k >= t_shots and k < t_shots + gap * n_shots) {
            const i = (k - t_shots) / gap;
            const ph = (k - t_shots) % gap;
            if (ph == 0) shots[i].setup(world);
            if (ph == 5) gx.requestScreenshot(self.shotPng(i));
        }
        inline for (0..n_series) |s| {
            if (k >= t_ser[s] and k < t_ser[s] + series_len) self.seriesFrame(world, s, k - t_ser[s]);
        }
        inline for (0..n_series) |s| {
            if (k == t_ser[s] - 2) {
                series_setup[s](world);
                setYaw(world, 0);
            }
        }
        if (k == t_taa) {
            gx.addToGraph(.taa) catch |err| self.fail("addToGraph(.taa): {s}", .{@errorName(err)});
            gx.setAntialiasing(.taa) catch |err| self.fail("setAntialiasing(.taa): {s}", .{@errorName(err)});
            sFine(world);
            setYaw(world, 0);
        }
        if (k == t_end) return self.evaluate();
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [n_shots]gfx.Rgba = undefined;
        var got: usize = 0;
        defer for (imgs[0..got]) |im| im.deinit();
        for (0..n_shots) |i| {
            imgs[i] = gfx.readImageFile(self.shotPng(i)) orelse return self.unreadable();
            got += 1;
        }
        const w = imgs[0].w;
        const h = imgs[0].h;
        const ref = imgs[i_ref];

        // Off.
        const d_inert = differing(ref, imgs[i_inert]);
        const d_mask = differing(ref, imgs[i_mask_off]);
        const d_dist = differing(ref, imgs[i_distance]);
        const d_back = differing(imgs[i_floor], imgs[i_mask_on]);
        log.debug("checks3d: decal check: off: {d} bytes differ from the scene without decals with an inert decal, {d} with a cull mask the floor does not share, {d} past the distance fade; {d} between the decal and the one a shared layer brings back\n", .{ d_inert, d_mask, d_dist, d_back });
        if (d_inert != 0) self.fail("an inert decal changes the picture ({d} bytes)", .{d_inert});
        if (d_mask != 0) self.fail("a decal whose cull mask the floor does not share changes the picture ({d} bytes)", .{d_mask});
        if (d_dist != 0) self.fail("a decal past its distance fade changes the picture ({d} bytes)", .{d_dist});
        if (d_back != 0) self.fail("the decal that a shared layer brings back is not the decal alone ({d} bytes)", .{d_back});

        // Footprint.
        const floor_quad = self.quad(.{ .w = w, .h = h, .origin = Vec3.v(-1.5, 0, -1.5), .du = Vec3.v(3, 0, 0), .dv = Vec3.v(0, 0, 3) });
        const fp = footprint(ref, imgs[i_floor], floor_quad, 3);
        log.debug("checks3d: decal check: footprint: {d} pixels changed inside the floor decal's box, {d} outside it (3 px margin), mean change {d:.2} levels over the box\n", .{ fp.inside, fp.outside, fp.mean });
        if (fp.outside != 0) self.fail("the decal changed {d} pixels outside its box", .{fp.outside});
        if (fp.inside < 8000) self.fail("the decal changed only {d} pixels inside its box, wanted at least 8000", .{fp.inside});
        if (fp.mean < 4 or fp.mean > 60) self.fail("the mean change inside the box is {d:.2} levels, wanted 4 to 60", .{fp.mean});

        // Albedo mix.
        const mx = footprint(ref, imgs[i_mix], floor_quad, 3);
        const ratio = mx.mean / @max(fp.mean, 1e-6);
        log.debug("checks3d: decal check: albedo mix 0.5: mean change {d:.2} against {d:.2} at 1 (x{d:.3})\n", .{ mx.mean, fp.mean, ratio });
        if (ratio < 0.4 or ratio > 0.6) self.fail("an albedo mix of 0.5 changes the floor by x{d:.3} of what a mix of 1 does, wanted 0.4 to 0.6", .{ratio});

        // Fades.
        const f_below = footprint(ref, imgs[i_below], floor_quad, 3).mean;
        const f_above = footprint(ref, imgs[i_above], floor_quad, 3).mean;
        const f_far = footprint(ref, imgs[i_below_far], floor_quad, 3).mean;
        const f_out = footprint(ref, imgs[i_outside], floor_quad, 3);
        log.debug("checks3d: decal check: fades: floor 0.5 m below the centre (lower fade 0.3) {d:.2}, 0.5 m above (upper fade 3) {d:.2}, 0.9 m below {d:.2}, outside the box {d} pixels changed (mean change at the centre {d:.2})\n", .{ f_below, f_above, f_far, f_out.inside + f_out.outside, fp.mean });
        if (f_above > 0.4 * f_below) self.fail("the upper fade of 3 gives {d:.2} against {d:.2} for the lower fade of 0.3 at the same distance, wanted under x0.4", .{ f_above, f_below });
        if (f_below > 0.95 * fp.mean or f_below < 0.5 * fp.mean) self.fail("the floor 0.5 m below the centre gets {d:.2} against {d:.2} at the centre, wanted x0.5 to x0.95", .{ f_below, fp.mean });
        if (f_far > 0.7 * f_below) self.fail("the floor 0.9 m below the centre gets {d:.2}, wanted under x0.7 of the {d:.2} at 0.5 m", .{ f_far, f_below });
        if (f_out.inside + f_out.outside != 0) self.fail("a floor outside the decal's box changed in {d} pixels", .{f_out.inside + f_out.outside});

        // Normal fade, on the face of the short wall that looks at the decal's box and away from its up axis.
        const wall = self.quad(.{ .w = w, .h = h, .origin = Vec3.v(6.5, 0.05, -1.4), .du = Vec3.v(0, 1.4, 0), .dv = Vec3.v(0, 0, 2.8) });
        const wall_on = inside(ref, imgs[i_all], wall, -3);
        const wall_off = inside(ref, imgs[i_nfade], wall, -3);
        log.debug("checks3d: decal check: normal fade: {d} pixels of the short wall's face changed without a normal fade, {d} with 0.5\n", .{ wall_on, wall_off });
        if (wall_on < 400) self.fail("the decal without a normal fade changed only {d} pixels of the wall at a right angle to it, wanted at least 400", .{wall_on});
        if (wall_off != 0) self.fail("a normal fade of 0.5 still paints the wall at a right angle to the decal ({d} pixels)", .{wall_off});
        const floor_nf = footprint(imgs[i_ref], imgs[i_nfade], self.quad(.{ .w = w, .h = h, .origin = Vec3.v(3.2, 0, -2), .du = Vec3.v(3.2, 0, 0), .dv = Vec3.v(0, 0, 4) }), 3);
        log.debug("checks3d: decal check: normal fade 0.5 keeps the paint on the floor of the same decal: {d} pixels\n", .{floor_nf.inside});
        if (floor_nf.inside < 3000) self.fail("a normal fade of 0.5 took the paint off the floor too ({d} pixels left)", .{floor_nf.inside});
        // The wall decal paints the back wall.
        const back = self.quad(.{ .w = w, .h = h, .origin = Vec3.v(-1.5, 0.05, -3.9), .du = Vec3.v(3, 0, 0), .dv = Vec3.v(0, 2.9, 0) });
        const back_n = inside(ref, imgs[i_all], back, -3);
        log.debug("checks3d: decal check: the wall decal changed {d} pixels of the back wall\n", .{back_n});
        if (back_n < 3000) self.fail("the decal on the wall changed only {d} pixels of it, wanted at least 3000", .{back_n});

        // Normal, ORM, emission: against the flat decal, on the pixels the paint covers.
        const painted = paintedMask(self.allocator(), ref, imgs[i_floor]) orelse return self.unreadable();
        defer self.allocator().free(painted);
        const l_flat = meanLuma(imgs[i_floor], painted);
        const l_tilt = meanLuma(imgs[i_normal], painted);
        const l_metal = meanLuma(imgs[i_metal], painted);
        log.debug("checks3d: decal check: painted pixels: mean luma {d:.2} flat, {d:.2} with a normal map tilted 30 degrees towards the sun (x{d:.3}), {d:.2} with a metal ORM texture (x{d:.3})\n", .{ l_flat, l_tilt, l_tilt / l_flat, l_metal, l_metal / l_flat });
        if (l_tilt < 1.015 * l_flat) self.fail("a normal map that tilts the paint towards the sun lights it x{d:.3}, wanted at least x1.015", .{l_tilt / l_flat});
        if (l_metal > 0.8 * l_flat) self.fail("a metal ORM texture leaves x{d:.3} of the paint's light, wanted under x0.8", .{l_metal / l_flat});
        const em = emissionStats(ref, imgs[i_emission], floor_quad);
        log.debug("checks3d: decal check: emission texture alone: {d} pixels of the floor got a blue-green glow, {d} others changed\n", .{ em.glow, em.other });
        if (em.glow < 800) self.fail("the emission texture lit only {d} pixels, wanted at least 800", .{em.glow});
        if (em.other != 0) self.fail("the emission texture changed {d} pixels outside the decal's box", .{em.other});

        // A fading floor under a decal: the decal fades with it.
        const fd = fadeHoles(.{ .ref = imgs[i_ref], .floor = imgs[i_floor], .fade_ref = imgs[i_fade_ref], .fade_decal = imgs[i_fade_decal], .hidden = imgs[i_hidden], .q = floor_quad });
        log.debug("checks3d: decal check: a floor fading out over a decal: {d} pixels of its box are drawn and {d} dithered away, the decal paints {d} of the drawn; {d} drawn pixels that the decal should paint are left bare, {d} dithered away ones got paint\n", .{ fd.kept, fd.dropped, fd.painted, fd.holes, fd.leaks });
        if (fd.kept < 3000 or fd.dropped < 2000) self.fail("the fading floor has {d} pixels drawn and {d} dropped in the decal's box, wanted a partial fade (at least 3000 and 2000)", .{ fd.kept, fd.dropped });
        if (fd.painted < 2000) self.fail("the decal paints only {d} pixels of the fading floor", .{fd.painted});
        if (fd.holes != 0) self.fail("{d} drawn pixels of the fading floor are left without the decal's paint", .{fd.holes});
        if (fd.leaks != 0) self.fail("the decal paints {d} pixels that the fade dithered away", .{fd.leaks});

        // The series: the fine checker, then the swim of the target.
        const labels = [_][]const u8{ "no TAA, decals on", "no TAA, decals off", "no TAA, target", "TAA, decals on", "TAA, decals off", "TAA, target" };
        var st: [n_series]SeriesStats = undefined;
        for ([_]usize{ fine_on, fine_off, fine_on_taa, fine_off_taa }) |s| st[s] = self.seriesStats(s) orelse return self.unreadable();
        for ([_]usize{ fine_on, fine_off, fine_on_taa, fine_off_taa }) |s| log.debug("checks3d: decal check: series, {s}: {d} blocks of 16 x 16 and {d} of 4 x 4 inside the decals; largest step of a block {d:.3} and {d:.3}, largest change of that step {d:.3} and {d:.3} (levels)\n", .{ labels[s], st[s].n16, st[s].n4, st[s].step16, st[s].step4, st[s].second16, st[s].second4 });
        if (st[fine_on].n16 < 20 or st[fine_on].n4 < 400) self.fail("only {d} blocks of 16 x 16 and {d} of 4 x 4 lie inside the decals, wanted at least 20 and 400", .{ st[fine_on].n16, st[fine_on].n4 });
        for ([_]usize{ fine_on, fine_on_taa }) |s| {
            if (st[s].second16 > max_second16) self.fail("{s}: a 16 x 16 block inside the decals changes its step by {d:.3} levels from one frame to the next, wanted at most {d:.2}", .{ labels[s], st[s].second16, max_second16 });
            if (st[s].second4 > max_second4) self.fail("{s}: a 4 x 4 block inside the decals changes its step by {d:.3} levels from one frame to the next, wanted at most {d:.2}", .{ labels[s], st[s].second4, max_second4 });
            if (st[s].step16 > max_step16) self.fail("{s}: a 16 x 16 block inside the decals steps by {d:.3} levels, wanted at most {d:.2}", .{ labels[s], st[s].step16, max_step16 });
        }
        // Swim: the red of the target keeps its place on the floor and on the wall as the camera orbits.
        inline for (.{ swim_plain, swim_taa }, 0..) |s, vi| {
            const floor_sw = self.redCentroidDrift(vi, s, self.regionsSwim(0), Vec3.v(0, 0, 0)) orelse return self.unreadable();
            const wall_sw = self.redCentroidDrift(vi, s, self.regionsSwim(1), Vec3.v(0, 1.5, -3.9)) orelse return self.unreadable();
            log.debug("checks3d: decal check: swim, {s}: the target's red moves against the floor by at most {d:.3} px, against the wall by {d:.3} px ({d:.0} px of motion)\n", .{ labels[s], floor_sw.dev, wall_sw.dev, wall_sw.travel });
            const bound: f32 = if (s == swim_taa) max_swim_taa else max_swim;
            if (floor_sw.dev > bound or wall_sw.dev > bound) self.fail("{s}: the decal swims against its surface by {d:.3} px on the floor and {d:.3} px on the wall, wanted at most {d:.2}", .{ labels[s], floor_sw.dev, wall_sw.dev, bound });
            if (wall_sw.travel < 8) self.fail("{s}: the camera moved the wall decal only {d:.1} px, the series does not move", .{ labels[s], wall_sw.travel });
        }

        if (!self.failed) log.debug("checks3d: decal check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn allocator(_: *Check) std.mem.Allocator {
        return e.fileio.uncounted;
    }

    /// The screen quad of the world rectangle `origin + s * du + t * dv`, s and t in 0..1, in pixels of a shot `w` x `h`.
    fn quad(self: *Check, o: struct { w: u32, h: u32, origin: Vec3, du: Vec3, dv: Vec3 }) Quad {
        return .{ .p = .{
            self.px(o.w, o.h, o.origin),
            self.px(o.w, o.h, o.origin.add(o.du)),
            self.px(o.w, o.h, o.origin.add(o.du).add(o.dv)),
            self.px(o.w, o.h, o.origin.add(o.dv)),
        } };
    }

    /// The two decals' boxes on screen (1600 x 900), for the blocks of the series.
    fn regions(self: *Check) [2]Quad {
        return .{
            self.quad(.{ .w = 1600, .h = 900, .origin = Vec3.v(-1.1, 0, -1.1), .du = Vec3.v(2.2, 0, 0), .dv = Vec3.v(0, 0, 2.2) }),
            self.quad(.{ .w = 1600, .h = 900, .origin = Vec3.v(-1.1, 0.4, -3.9), .du = Vec3.v(2.2, 0, 0), .dv = Vec3.v(0, 2.2, 0) }),
        };
    }

    /// The target on the floor (index 0) or the wall (1) at rest, where its red is looked for.
    fn regionsSwim(self: *Check, which: usize) Quad {
        return if (which == 0)
            self.quad(.{ .w = 1600, .h = 900, .origin = Vec3.v(-1.5, 0, -1.5), .du = Vec3.v(3, 0, 0), .dv = Vec3.v(0, 0, 3) })
        else
            self.quad(.{ .w = 1600, .h = 900, .origin = Vec3.v(-1.5, 0.05, -3.9), .du = Vec3.v(3, 0, 0), .dv = Vec3.v(0, 2.9, 0) });
    }

    fn px(self: *Check, w: u32, h: u32, p: Vec3) [2]f32 {
        const c = self.vp.transform4(p);
        return .{ (c.x / c.w * 0.5 + 0.5) * @as(f32, @floatFromInt(w)), (1 - (c.y / c.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(h)) };
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }

    fn shotPng(self: *const Check, i: usize) [:0]const u8 {
        _ = self;
        const names = comptime common.shotNames(n_shots, dir ++ "decal_shot_{d}.png", .{});
        return names[i];
    }

    fn seriesPng(self: *const Check, which: usize, i: usize) [:0]const u8 {
        _ = self;
        const names = comptime common.shotRows(n_series, series_len, dir ++ "decal_s{d}_{d}.png");
        return names[which][i];
    }

    fn seriesFrame(self: *Check, world: *ecs.World, s: usize, i: usize) void {
        const gx = gfx.Gfx.of(world).?;
        if (i < series_n) setYaw(world, orbit_step * @as(f32, @floatFromInt(i + 1)));
        if (i >= 2 and i - 2 < series_n) {
            gx.requestScreenshot(self.seriesPng(s, i - 2));
            if (s == swim_plain) self.swim_vp[0][i - 2] = gx.r3d.frame.vp_still;
            if (s == swim_taa) self.swim_vp[1][i - 2] = gx.r3d.frame.vp_still;
        }
        if (i == series_len - 1) setYaw(world, 0);
    }

    const swim_search_margin_px = 30;
    const swim_min_red_weight = 20000;
    const block_inset_px = 25;

    fn redCentroidDrift(self: *const Check, vi: usize, s: usize, q: Quad, world: Vec3) ?Swim {
        var res: [series_n][2]f32 = undefined;
        var first: [2]f32 = undefined;
        var last: [2]f32 = undefined;
        for (0..series_n) |i| {
            const img = gfx.readImageFile(self.seriesPng(s, i)) orelse return null;
            defer img.deinit();
            var sx: f64 = 0;
            var sy: f64 = 0;
            var n: f64 = 0;
            for (0..img.h) |y| for (0..img.w) |x| {
                if (!q.has(@floatFromInt(x), @floatFromInt(y), swim_search_margin_px)) continue;
                const o = (y * img.w + x) * 4;
                const r: i32 = img.px[o];
                const g: i32 = img.px[o + 1];
                if (r - g < 8) continue;
                const wgt: f64 = @floatFromInt(r - g);
                sx += wgt * @as(f64, @floatFromInt(x));
                sy += wgt * @as(f64, @floatFromInt(y));
                n += wgt;
            };
            if (n < swim_min_red_weight) return null;
            const c = self.swim_vp[vi][i].transform4(world);
            const pw = [2]f32{ (c.x / c.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w)), (1 - (c.y / c.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h)) };
            res[i] = .{ @as(f32, @floatCast(sx / n)) - pw[0], @as(f32, @floatCast(sy / n)) - pw[1] };
            if (i == 0) first = .{ @floatCast(sx / n), @floatCast(sy / n) };
            last = .{ @floatCast(sx / n), @floatCast(sy / n) };
        }
        return .{ .dev = maxSecondDifference(&res), .travel = @max(@abs(last[0] - first[0]), @abs(last[1] - first[1])) };
    }

    fn maxSecondDifference(res: *const [series_n][2]f32) f32 {
        var dev: f32 = 0;
        var t: usize = 1;
        while (t + 1 < series_n) : (t += 1) {
            for (0..2) |c| dev = @max(dev, @abs(res[t + 1][c] - 2 * res[t][c] + res[t - 1][c]));
        }
        return dev;
    }

    fn blockInside(self: *const Check, bx: usize, by: usize, size: usize) bool {
        const x0: f32 = @floatFromInt(bx);
        const y0: f32 = @floatFromInt(by);
        const x1: f32 = @floatFromInt(bx + size);
        const y1: f32 = @floatFromInt(by + size);
        for (self.region) |q| {
            if (q.has(x0, y0, -block_inset_px) and q.has(x1, y0, -block_inset_px) and q.has(x0, y1, -block_inset_px) and q.has(x1, y1, -block_inset_px)) return true;
        }
        return false;
    }

    fn seriesBlocks(self: *const Check, s: usize, size: usize, a: std.mem.Allocator) ?[][]f32 {
        const out = a.alloc([]f32, series_n) catch return null;
        var made: usize = 0;
        errdefer {
            for (out[0..made]) |o| a.free(o);
            a.free(out);
        }
        for (0..series_n) |i| {
            const img = gfx.readImageFile(self.seriesPng(s, i)) orelse return null;
            defer img.deinit();
            var list: std.ArrayList(f32) = .empty;
            errdefer list.deinit(a);
            var by: usize = 0;
            while (by + size <= img.h) : (by += size) {
                var bx: usize = 0;
                while (bx + size <= img.w) : (bx += size) {
                    if (self.blockInside(bx, by, size)) list.append(a, blockMean(img, bx, by, size)) catch return null;
                }
            }
            out[i] = list.toOwnedSlice(a) catch return null;
            made += 1;
        }
        return out;
    }

    fn seriesStats(self: *const Check, s: usize) ?SeriesStats {
        var r = SeriesStats{ .n16 = 0, .n4 = 0, .step16 = 0, .second16 = 0, .step4 = 0, .second4 = 0 };
        inline for (.{ 16, 4 }) |size| {
            const b = self.seriesBlocks(s, size, e.fileio.uncounted) orelse return null;
            defer freeBlocks(b);
            var worst_step: f32 = 0;
            var second: f32 = 0;
            var t: usize = 1;
            while (t + 1 < series_n) : (t += 1) {
                for (0..b[t].len) |j| {
                    worst_step = @max(worst_step, @abs(b[t + 1][j] - b[t][j]));
                    second = @max(second, @abs(b[t + 1][j] - 2 * b[t][j] + b[t - 1][j]));
                }
            }
            if (size == 16) {
                r.n16 = b[0].len;
                r.step16 = worst_step;
                r.second16 = second;
            } else {
                r.n4 = b[0].len;
                r.step4 = worst_step;
                r.second4 = second;
            }
        }
        return r;
    }
};

/// Bounds on the mean of a block inside the decals (levels of the picture, a checker of black and white that averages to
/// about 188): how far it steps between frames, and how much that step changes.
const max_step16: f32 = 0.5;
const max_second16: f32 = 0.5;
const max_second4: f32 = 1.5;
/// How far the target's red may depart from the straight line it follows against the point it is painted around, in
/// pixels: the temporal pass moves it by a fraction of a pixel with its jitter.
const max_swim: f32 = 0.1;
const max_swim_taa: f32 = 0.5;

fn grade(gx: *gfx.Gfx) void {
    const h = gx.graphHost() orelse return;
    _ = h.setMaterialParam(.{ .material = "materials/tonemap.material", .field = "exposure", .vals = &.{1} });
    _ = h.setMaterialParam(.{ .material = "materials/tonemap.material", .field = "vignette", .vals = &.{0} });
}

fn setYaw(world: *ecs.World, yaw: f32) void {
    const ent = common.byName(world, "orbit camera") orelse return;
    if (world.get(e.camera3d.CameraSwingArm3D, ent)) |o| o.yaw = yaw;
}

// ------------------------------------------------------------------------------ measuring

const Quad = struct {
    p: [4][2]f32,

    /// Whether (x, y) is inside the quad, or within `margin` pixels of it (negative: that far inside).
    fn has(q: Quad, x: f32, y: f32, margin: f32) bool {
        var sign: f32 = 0;
        for (0..4) |i| {
            const a = q.p[i];
            const b = q.p[(i + 1) % 4];
            const ex = b[0] - a[0];
            const ey = b[1] - a[1];
            const len = @sqrt(ex * ex + ey * ey);
            const cross = (ex * (y - a[1]) - ey * (x - a[0])) / @max(len, 1e-6);
            if (sign == 0) sign = if (cross >= 0) 1 else -1;
            if (cross * sign < -margin) return false;
        }
        return true;
    }
};

const Holes = struct { kept: usize, dropped: usize, painted: usize, holes: usize, leaks: usize };

/// For a floor that fades out (`fade_ref` without the decal, `fade_decal` with it, `hidden` with no floor at all) and the same
/// floor and decal when it does not fade (`ref`, `floor`): in the box, the pixels the fade draws, how many of them the decal
/// paints, those the decal paints on the solid floor but not on the fading one (holes), and the pixels the fade drops that
/// the decal changed all the same (leaks).
fn fadeHoles(o: struct { ref: gfx.Rgba, floor: gfx.Rgba, fade_ref: gfx.Rgba, fade_decal: gfx.Rgba, hidden: gfx.Rgba, q: Quad }) Holes {
    var r = Holes{ .kept = 0, .dropped = 0, .painted = 0, .holes = 0, .leaks = 0 };
    for (0..o.ref.h) |y| for (0..o.ref.w) |x| {
        if (!o.q.has(@floatFromInt(x), @floatFromInt(y), -3)) continue;
        const i = (y * o.ref.w + x) * 4;
        const kept = diffAt(o.fade_ref, o.hidden, i) != 0;
        const solid_paint = diffAt(o.ref, o.floor, i) > 6;
        const fade_paint = diffAt(o.fade_ref, o.fade_decal, i) != 0;
        if (kept) {
            r.kept += 1;
            if (fade_paint) r.painted += 1;
            if (solid_paint and !fade_paint) r.holes += 1;
        } else {
            r.dropped += 1;
            if (diffAt(o.hidden, o.fade_decal, i) != 0) r.leaks += 1;
        }
    };
    return r;
}

const Foot = struct { inside: usize, outside: usize, mean: f32 };

/// The pixels that differ between `ref` and `img`: those inside `q` (with `margin` px of slack), those outside it, and the
/// mean over the quad of the absolute difference of the three channels (levels).
fn footprint(ref: gfx.Rgba, img: gfx.Rgba, q: Quad, margin: f32) Foot {
    var r = Foot{ .inside = 0, .outside = 0, .mean = 0 };
    var sum: f64 = 0;
    var n: usize = 0;
    for (0..img.h) |y| for (0..img.w) |x| {
        const i = (y * img.w + x) * 4;
        const d = diffAt(ref, img, i);
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        if (q.has(fx, fy, 0)) {
            sum += d;
            n += 1;
        }
        if (d == 0) continue;
        if (q.has(fx, fy, margin)) r.inside += 1 else r.outside += 1;
    };
    r.mean = @floatCast(sum / @as(f64, @floatFromInt(@max(n, 1))) / 3.0);
    return r;
}

/// Pixels inside `q` (shrunk by -margin) that differ.
fn inside(ref: gfx.Rgba, img: gfx.Rgba, q: Quad, margin: f32) usize {
    var n: usize = 0;
    for (0..img.h) |y| for (0..img.w) |x| {
        if (diffAt(ref, img, (y * img.w + x) * 4) == 0) continue;
        if (q.has(@floatFromInt(x), @floatFromInt(y), margin)) n += 1;
    };
    return n;
}

fn diffAt(a: gfx.Rgba, b: gfx.Rgba, i: usize) f32 {
    var d: f32 = 0;
    for (0..3) |c| d += @abs(@as(f32, @floatFromInt(a.px[i + c])) - @as(f32, @floatFromInt(b.px[i + c])));
    return d;
}

fn differing(a: gfx.Rgba, b: gfx.Rgba) usize {
    if (a.w != b.w or a.h != b.h) return a.px.len;
    var n: usize = 0;
    for (a.px, b.px) |x, y| {
        if (x != y) n += 1;
    }
    return n;
}

/// The pixels the flat decal painted by more than 6 levels.
fn paintedMask(a: std.mem.Allocator, ref: gfx.Rgba, img: gfx.Rgba) ?[]bool {
    const m = a.alloc(bool, img.w * img.h) catch return null;
    for (0..img.w * img.h) |p| m[p] = diffAt(ref, img, p * 4) > 6;
    return m;
}

fn luma(img: gfx.Rgba, i: usize) f32 {
    return 0.2126 * @as(f32, @floatFromInt(img.px[i])) + 0.7152 * @as(f32, @floatFromInt(img.px[i + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[i + 2]));
}

fn meanLuma(img: gfx.Rgba, mask: []const bool) f32 {
    var sum: f64 = 0;
    var n: usize = 0;
    for (mask, 0..) |m, p| if (m) {
        sum += luma(img, p * 4);
        n += 1;
    };
    return @floatCast(sum / @as(f64, @floatFromInt(@max(n, 1))));
}

/// Pixels inside the floor quad where blue rose by 20 levels or more and green by 10 or more (the glow), and pixels that changed
/// otherwise.
fn emissionStats(ref: gfx.Rgba, img: gfx.Rgba, q: Quad) struct { glow: usize, other: usize } {
    var glow: usize = 0;
    var other: usize = 0;
    for (0..img.h) |y| for (0..img.w) |x| {
        const i = (y * img.w + x) * 4;
        if (diffAt(ref, img, i) == 0) continue;
        const db = @as(i32, img.px[i + 2]) - @as(i32, ref.px[i + 2]);
        const dg = @as(i32, img.px[i + 1]) - @as(i32, ref.px[i + 1]);
        const dr = @as(i32, img.px[i]) - @as(i32, ref.px[i]);
        const in_q = q.has(@floatFromInt(x), @floatFromInt(y), 3);
        if (in_q) {
            if (db >= 20 and dg >= 10 and db >= dr) glow += 1;
        } else other += 1;
    };
    return .{ .glow = glow, .other = other };
}

const Swim = struct { dev: f32, travel: f32 };

const SeriesStats = struct { n16: usize, n4: usize, step16: f32, second16: f32, step4: f32, second4: f32 };

fn blockMean(img: gfx.Rgba, bx: usize, by: usize, size: usize) f32 {
    var sum: f32 = 0;
    for (by..by + size) |y| for (bx..bx + size) |x| {
        sum += luma(img, (y * img.w + x) * 4);
    };
    return sum / @as(f32, @floatFromInt(size * size));
}

fn freeBlocks(b: [][]f32) void {
    const a = e.fileio.uncounted;
    for (b) |x| a.free(x);
    a.free(b);
}
