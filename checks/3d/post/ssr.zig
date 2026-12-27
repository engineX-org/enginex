//! Rendered check of screen space reflections (`checks3d --check=ssr`, and `--run=ref` for its reference shot; both need
//! a window and a GPU). `scenes/ssr.scene` is a mirror floor (white metal, roughness 0) beside a cube that
//! is bright orange, in front of a grey sky, with no light but the sky's. The cube's colour is not in the
//! environment, so the orange in the floor can only come from the picture.
//!
//! - Off: with the stage off in the graph, the shot equals the one the default graph
//!   (no stage) takes in the `--run=ref` run, to the byte.
//! - Position: with the reflections on, the floor under the cube is orange where the cube's image lies, and is
//!   not at a place where it does not.
//! - Rough: a floor rougher than the cutoff looks as it does with the reflections off.
//! - Off the screen: with the cube out of view, the floor equals the one without reflections.
//! - Energy: under a sky of one colour a white cube is nearly that colour, so its image in the floor is not
//!   brighter than the sky's (the reflection replaces the environment's, it does not add to it).
//! - Stable: a still camera gives the same picture every frame without TAA, and nearly so with it. The stage
//!   keeps no history of its own: TAA's is the one that resets on a cut.
//! - Cuts: with TAA the reflection is there too, and the first frame after a camera cut equals the settled one.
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
const ref_png = dir ++ "ssr_ref.png";
const off_png = dir ++ "ssr_off.png";
const on_png = dir ++ "ssr_on.png";
const stage_off_png = dir ++ "ssr_stage_off.png";
const nocube_on_png = dir ++ "ssr_nocube_on.png";
const nocube_off_png = dir ++ "ssr_nocube_off.png";
const rough_on_png = dir ++ "ssr_rough_on.png";
const rough_off_png = dir ++ "ssr_rough_off.png";
const same_on_png = dir ++ "ssr_same_on.png";
const same_off_png = dir ++ "ssr_same_off.png";
const edge_on_png = dir ++ "ssr_edge_on.png";
const edge_off_png = dir ++ "ssr_edge_off.png";
const jag_png = dir ++ "ssr_jag.png";
const jag_half_png = dir ++ "ssr_jag_half.png";
const taa_before_png = dir ++ "ssr_taa_before.png";
const taa_nocube_png = dir ++ "ssr_taa_nocube.png";
const taa_cut_png = dir ++ "ssr_taa_cut.png";
const taa_cut_settled_png = dir ++ "ssr_taa_cut_settled.png";
const frames_n = 8;

/// Where the cube sits, and where it is when it has moved out of the picture.
const cube_at = Vec3.v(0, 0, -3);
const cube_far = Vec3.v(60, 0, -3);
/// A tall pillar leaning 0.35 radians (`scenes/ssr.scene`), so that its silhouette crosses the pixel grid at a slant,
/// for the jaggedness of reflections.
const tall_at = Vec3.v(2.5, 0, -3);
const tall_tilt: f32 = 0.35;

/// The mirror image in the floor of the point `h` metres up the pillar's left back edge.
fn tallEdge(h: f32) Vec3 {
    const c = @cos(tall_tilt);
    const s = @sin(tall_tilt);
    return Vec3.v(tall_at.x - 0.4 * c - h * s, -(-0.4 * s + h * c), tall_at.z - 0.4);
}
/// Where the cube's middle is in clip space x when it stands at the left edge of the picture.
const edge_ndc = -0.85;
/// The middle of the cube's front face, and its mirror image in the floor.
const face_at = Vec3.v(0, 0.8, -2.2);
const image_at = Vec3.v(0, -0.8, -2.2);
/// A floor point the cube's image does not reach.
const aside_at = Vec3.v(-5, -0.8, -2.2);
/// The colour (linear) of the sky of the energy test, under which the white cube has it too.
const glow = [3]f32{ 1.5, 0.9, 0.5 };

const t_noise = 100;
const t_taa = 125;
const t_taa_on = t_taa + 80;
const t_taa_off = t_taa_on + frames_n + 60;
const t_ghost = t_taa_off + frames_n + 80;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The reference run: the default graph, no stage.
    ref: bool = false,
    /// The view and projection of the first frame, for finding the points above in a shot.
    vp: m3.Mat4 = m3.Mat4.identity,
    image_px: [2]i32 = .{ 0, 0 },
    aside_px: [2]i32 = .{ 0, 0 },
    edge_px: [2]i32 = .{ 0, 0 },
    /// The world x that puts the cube at `edge_ndc`, whatever the shape of the window.
    edge_x: f32 = 0,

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
                0 => {
                    setAmbientOcclusion(.{ .gfx = gx, .on = false });
                    setSsr(.{ .world = world, .on = true });
                },
                8 => gx.requestScreenshot(ref_png),
                16 => return 0,
                else => {},
            }
            return null;
        }
        switch (k) {
            0 => {
                setAmbientOcclusion(.{ .gfx = gx, .on = false });
                setSsr(.{ .world = world, .on = false });
                self.vp = render3d.render.frame.vp_still;
                const a = self.vp.transform4(cube_at);
                const b = self.vp.transform4(cube_at.add(Vec3.v(1, 0, 0)));
                self.edge_x = cube_at.x + (edge_ndc - a.x / a.w) / (b.x / b.w - a.x / a.w);
            },
            8 => gx.requestScreenshot(off_png),
            9 => setSsr(.{ .world = world, .on = true }),
            17 => gx.requestScreenshot(on_png),
            18 => setPass(.{ .gfx = gx, .name = "ssr", .on = false }),
            26 => gx.requestScreenshot(stage_off_png),
            27 => {
                setPass(.{ .gfx = gx, .name = "ssr", .on = true });
                place(world, "cube", cube_far);
            },
            35 => gx.requestScreenshot(nocube_on_png),
            36 => setSsr(.{ .world = world, .on = false }),
            44 => gx.requestScreenshot(nocube_off_png),
            45 => {
                setSsr(.{ .world = world, .on = true });
                place(world, "cube", cube_at);
                place(world, "mirror", Vec3.v(0, -300.1, 0));
                place(world, "mirror rough", Vec3.v(0, -0.1, 0));
            },
            53 => gx.requestScreenshot(rough_on_png),
            54 => setSsr(.{ .world = world, .on = false }),
            62 => gx.requestScreenshot(rough_off_png),
            63 => {
                setSsr(.{ .world = world, .on = true });
                place(world, "mirror", Vec3.v(0, -0.1, 0));
                place(world, "mirror rough", Vec3.v(0, -200.1, 0));
                setSky(world, glow);
                place(world, "cube", Vec3.v(0, -100, -3));
                place(world, "cube white", cube_at);
            },
            71 => gx.requestScreenshot(same_on_png),
            72 => setSsr(.{ .world = world, .on = false }),
            80 => gx.requestScreenshot(same_off_png),
            81 => {
                setSsr(.{ .world = world, .on = true });
                setSky(world, null);
                place(world, "cube white", Vec3.v(0, -100, -3));
                place(world, "cube", Vec3.v(self.edge_x, cube_at.y, cube_at.z));
            },
            89 => gx.requestScreenshot(edge_on_png),
            90 => setSsr(.{ .world = world, .on = false }),
            98 => gx.requestScreenshot(edge_off_png),
            99 => {
                setSsr(.{ .world = world, .on = true });
                place(world, "cube", cube_at);
            },
            t_noise...t_noise + frames_n - 1 => gx.requestScreenshot(Check.framePng(.{ .taa = false, .on = true, .i = k - t_noise })),
            108 => {
                place(world, "cube", cube_far);
                place(world, "tall", tall_at);
            },
            114 => gx.requestScreenshot(jag_png),
            115 => setHalf(.{ .world = world, .on = true }),
            121 => gx.requestScreenshot(jag_half_png),
            122 => {
                setHalf(.{ .world = world, .on = false });
                place(world, "tall", Vec3.v(0, -100, -3));
                place(world, "cube", cube_at);
            },
            else => {},
        }
        return self.stepTaa(world, k);
    }

    fn stepTaa(self: *Check, world: *ecs.World, k: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        switch (k) {
            t_taa => {
                gx.addToGraph(.taa) catch |err| self.fail("addToGraph(.taa): {s}", .{@errorName(err)});
                gx.setAntialiasing(.taa) catch |err| self.fail("setAntialiasing(.taa): {s}", .{@errorName(err)});
            },
            t_taa_on...t_taa_on + frames_n - 1 => gx.requestScreenshot(Check.framePng(.{ .taa = true, .on = true, .i = k - t_taa_on })),
            t_taa_on + frames_n => setSsr(.{ .world = world, .on = false }),
            t_taa_off...t_taa_off + frames_n - 1 => gx.requestScreenshot(Check.framePng(.{ .taa = true, .on = false, .i = k - t_taa_off })),
            t_taa_off + frames_n => setSsr(.{ .world = world, .on = true }),
            t_ghost - 2 => gx.requestScreenshot(taa_before_png),
            t_ghost - 1 => place(world, "cube", cube_far),
            t_ghost + 60 => gx.requestScreenshot(taa_nocube_png),
            t_ghost + 61 => {
                place(world, "cube", cube_at);
                common.setFirstPerson(.{ .world = world, .on = true });
            },
            t_ghost + 62 => gx.requestScreenshot(taa_cut_png),
            t_ghost + 122 => gx.requestScreenshot(taa_cut_settled_png),
            t_ghost + 123 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const off = gfx.readImageFile(off_png) orelse return self.unreadable();
        defer off.deinit();
        const on = gfx.readImageFile(on_png) orelse return self.unreadable();
        defer on.deinit();
        const stage_off = gfx.readImageFile(stage_off_png) orelse return self.unreadable();
        defer stage_off.deinit();
        const nocube_on = gfx.readImageFile(nocube_on_png) orelse return self.unreadable();
        defer nocube_on.deinit();
        const nocube_off = gfx.readImageFile(nocube_off_png) orelse return self.unreadable();
        defer nocube_off.deinit();
        const rough_on = gfx.readImageFile(rough_on_png) orelse return self.unreadable();
        defer rough_on.deinit();
        const rough_off = gfx.readImageFile(rough_off_png) orelse return self.unreadable();
        defer rough_off.deinit();
        const same_on = gfx.readImageFile(same_on_png) orelse return self.unreadable();
        defer same_on.deinit();
        const same_off = gfx.readImageFile(same_off_png) orelse return self.unreadable();
        defer same_off.deinit();
        const edge_on = gfx.readImageFile(edge_on_png) orelse return self.unreadable();
        defer edge_on.deinit();
        const edge_off = gfx.readImageFile(edge_off_png) orelse return self.unreadable();
        defer edge_off.deinit();
        for ([_]gfx.Rgba{ off, on, stage_off, nocube_on, nocube_off, rough_on, rough_off, same_on, same_off, edge_on, edge_off }) |img| {
            if (img.w != ref.w or img.h != ref.h) {
                self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ img.w, img.h, ref.w, ref.h });
                return 1;
            }
        }
        const floor = floorRoi(on);
        const jag = gfx.readImageFile(jag_png) orelse return self.unreadable();
        defer jag.deinit();
        const jag_half = gfx.readImageFile(jag_half_png) orelse return self.unreadable();
        defer jag_half.deinit();
        const rms = silhouetteRms(self.vp, jag);
        const rms_half = silhouetteRms(self.vp, jag_half);
        log.debug("checks3d: ssr check: jaggedness: the left silhouette of a pillar's reflection deviates from a straight line by {d:.3} px RMS over {d} rows at full size, {d:.3} px over {d} rows at half size\n", .{ rms.rms, rms.rows, rms_half.rms, rms_half.rows });
        if (rms.rows < 60 or rms_half.rows < 60) self.fail("the pillar's reflection has only {d} and {d} rows to measure, wanted 60", .{ rms.rows, rms_half.rows });
        if (rms.rms > max_jag) self.fail("the silhouette of a reflection is jagged: {d:.3} px RMS from a straight line, wanted at most {d:.2}", .{ rms.rms, max_jag });
        if (rms_half.rms > max_jag_half) self.fail("the silhouette of a half size reflection is jagged: {d:.3} px RMS from a straight line, wanted at most {d:.2}", .{ rms_half.rms, max_jag_half });
        self.image_px = pixelOf(self.vp, image_at, on.w, on.h);
        self.aside_px = pixelOf(self.vp, aside_at, on.w, on.h);
        self.edge_px = pixelOf(self.vp, Vec3.v(self.edge_x + 0.5, -0.8, -2.2), on.w, on.h);

        // Off: byte for byte what the graph without the stage draws.
        const same_env = std.mem.eql(u8, off.px, ref.px);
        const same_stage = std.mem.eql(u8, stage_off.px, ref.px);
        log.debug("checks3d: ssr check: off equals the graph without the stage: environment off {}, stage off {}\n", .{ same_env, same_stage });
        if (!same_env) self.fail("with the stage switched off the picture differs from the graph without the stage ({d:.3} levels)", .{meanAbs(off, ref)});
        if (!same_stage) self.fail("with the stage off the picture differs from the graph without the stage ({d:.3} levels)", .{meanAbs(stage_off, ref)});

        // Position: orange under the cube's image, not beside it.
        const img_on = rgbAround(on, self.image_px, 6);
        const img_off = rgbAround(off, self.image_px, 6);
        const side_on = rgbAround(on, self.aside_px, 6);
        const side_off = rgbAround(off, self.aside_px, 6);
        const shift = tint(img_on) - tint(img_off);
        const shift_side = tint(side_on) - tint(side_off);
        log.debug("checks3d: ssr check: position: floor at the cube's image {d:.0}/{d:.0}/{d:.0} with, {d:.0}/{d:.0}/{d:.0} without (red minus blue {d:.0} levels more); beside it {d:.0}/{d:.0}/{d:.0} and {d:.0}/{d:.0}/{d:.0} ({d:.0} more)\n", .{ img_on[0], img_on[1], img_on[2], img_off[0], img_off[1], img_off[2], shift, side_on[0], side_on[1], side_on[2], side_off[0], side_off[1], side_off[2], shift_side });
        if (shift < 30) self.fail("the floor at the cube's image turned only {d:.0} levels more orange (red minus blue), wanted 30", .{shift});
        if (@abs(shift_side) > 4) self.fail("the floor beside the cube's image changed by {d:.0} levels of orange (red minus blue), wanted at most 4", .{shift_side});

        // Rough floor: the picture without reflections.
        const rough_diff = meanAbsIn(rough_on, rough_off, floor);
        const rough_max = maxAbsIn(rough_on, rough_off, floor);
        log.debug("checks3d: ssr check: rough floor: reflections on and off differ by {d:.4} levels on average, {d} at most\n", .{ rough_diff, rough_max });
        if (rough_diff > 0.05 or rough_max > 2) self.fail("a floor above the roughness cutoff changes by {d:.4} levels on average and {d} at most with the reflections on", .{ rough_diff, rough_max });

        // Cube out of the picture: the floor of the environment alone.
        const away_diff = meanAbsIn(nocube_on, nocube_off, floor);
        const away_dark = maxDarkerIn(nocube_on, nocube_off, floor);
        const away_low = minLumaRatioIn(nocube_on, nocube_off, floor);
        log.debug("checks3d: ssr check: cube out of view: reflections on and off differ by {d:.4} levels on average, no pixel darker by more than {d}, none under {d:.2} of its brightness\n", .{ away_diff, away_dark, away_low });
        if (away_diff > 0.1) self.fail("with nothing to reflect the floor changes by {d:.4} levels on average", .{away_diff});
        if (away_dark > 3 or away_low < 0.97) self.fail("with nothing to reflect a pixel of the floor is {d} levels darker (to {d:.2} of its brightness) than without reflections", .{ away_dark, away_low });

        // The cube at the edge of the picture: reflections fade, they do not cut off.
        const edge_diff = meanAbsIn(edge_on, edge_off, floor);
        const edge_low = minLumaRatioIn(edge_on, edge_off, floor);
        const edge_side = rgbAround(edge_on, self.edge_px, 10);
        const edge_base = rgbAround(edge_off, self.edge_px, 10);
        log.debug("checks3d: ssr check: cube at the edge: the floor in its image {d:.0}/{d:.0}/{d:.0} with, {d:.0}/{d:.0}/{d:.0} without; differ by {d:.4} levels on average, no pixel under {d:.2} of its brightness without\n", .{ edge_side[0], edge_side[1], edge_side[2], edge_base[0], edge_base[1], edge_base[2], edge_diff, edge_low });
        if (tint(edge_side) - tint(edge_base) < 8) self.fail("the cube at the edge of the picture does not show in the floor ({d:.0} levels of orange)", .{tint(edge_side) - tint(edge_base)});
        if (edge_low < 0.4) self.fail("with the cube at the edge a pixel of the floor is {d:.2} of its brightness without reflections", .{edge_low});

        // Energy: the sky is the cube's colour, so the floor reflects the same light either way.
        const lum_on = meanLumaIn(same_on, floor);
        const lum_off = meanLumaIn(same_off, floor);
        const spot_on = lumaAround(same_on, self.image_px, 20);
        const spot_off = lumaAround(same_off, self.image_px, 20);
        log.debug("checks3d: ssr check: energy: the floor is {d:.2} bright with the reflections and {d:.2} without ({d:.3}x); in the cube's image {d:.2} and {d:.2} ({d:.3}x)\n", .{ lum_on, lum_off, lum_on / @max(lum_off, 1e-3), spot_on, spot_off, spot_on / @max(spot_off, 1e-3) });
        if (lum_on > 1.04 * lum_off or lum_on < 0.96 * lum_off) self.fail("the floor is {d:.2} bright with reflections and {d:.2} without, wanted within 4%", .{ lum_on, lum_off });
        if (spot_on > 1.03 * spot_off or spot_on < 0.97 * spot_off) self.fail("the floor in the cube's image is {d:.2} bright with reflections and {d:.2} without, wanted between 0.97x and 1.03x: the white cube has the colour of the sky it stands against, and a reflection that adds to the environment's would be brighter", .{ spot_on, spot_off });

        // Still camera, without and with TAA.
        const noise_msaa = still(.{ .taa = false, .on = true }) orelse return self.unreadable();
        const noise_taa_on = still(.{ .taa = true, .on = true }) orelse return self.unreadable();
        const noise_taa_off = still(.{ .taa = true, .on = false }) orelse return self.unreadable();
        log.debug("checks3d: ssr check: still camera: change from frame to frame {d:.4} levels without TAA; with TAA {d:.4} with the reflections, {d:.4} without\n", .{ noise_msaa, noise_taa_on, noise_taa_off });
        if (noise_msaa > 0.01) self.fail("a still picture without TAA changes by {d:.4} levels from one frame to the next", .{noise_msaa});
        if (noise_taa_on > noise_taa_off + 0.25) self.fail("with TAA the reflections add {d:.4} levels of frame to frame change over the {d:.4} without them, wanted at most 0.25", .{ noise_taa_on - noise_taa_off, noise_taa_off });

        // Cuts.
        const before = gfx.readImageFile(taa_before_png) orelse return self.unreadable();
        defer before.deinit();
        const nocube_taa = gfx.readImageFile(taa_nocube_png) orelse return self.unreadable();
        defer nocube_taa.deinit();
        const cut = gfx.readImageFile(taa_cut_png) orelse return self.unreadable();
        defer cut.deinit();
        const settled = gfx.readImageFile(taa_cut_settled_png) orelse return self.unreadable();
        defer settled.deinit();
        const was = tint(rgbAround(before, self.image_px, 6));
        const base = tint(rgbAround(nocube_taa, self.image_px, 6));
        log.debug("checks3d: ssr check: with TAA: orange (red minus blue) in the cube's image {d:.0} with the cube, {d:.0} without\n", .{ was, base });
        if (was < base + 30) self.fail("with TAA the cube's image shows only {d:.0} levels of orange over the floor's {d:.0}", .{ was, base });
        const cut_diff = meanAbsIn(cut, settled, floor);
        log.debug("checks3d: ssr check: the first frame after a camera cut differs from the settled one by {d:.3} levels\n", .{cut_diff});
        if (cut_diff > 3) self.fail("the first frame after a camera cut differs from the settled one by {d:.3} levels: the history was not dropped", .{cut_diff});

        if (!self.failed) log.debug("checks3d: ssr check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --run=ref has to run first)", .{});
        return 1;
    }

    fn framePng(o: struct { taa: bool, on: bool, i: usize }) [:0]const u8 {
        const names = comptime common.shotGrid(frames_n, dir ++ "ssr_f_{s}_{s}_{d}.png", .{ .{ "msaa", "off" }, .{ "msaa", "on" }, .{ "taa", "off" }, .{ "taa", "on" } });
        return names[@as(usize, @intFromBool(o.taa)) * 2 + @intFromBool(o.on)][o.i];
    }
};

/// The mean change from frame to frame over the series, in levels.
fn still(o: struct { taa: bool, on: bool }) ?f32 {
    var sum: f32 = 0;
    var i: usize = 0;
    while (i + 1 < frames_n) : (i += 1) {
        const a = gfx.readImageFile(Check.framePng(.{ .taa = o.taa, .on = o.on, .i = i })) orelse return null;
        defer a.deinit();
        const b = gfx.readImageFile(Check.framePng(.{ .taa = o.taa, .on = o.on, .i = i + 1 })) orelse return null;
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
    if (o.world.get(render3d.Environment, ent)) |env| env.ssr_half_resolution = o.on;
}

fn setSsr(o: struct { world: *ecs.World, on: bool }) void {
    const gx = gfx.Gfx.of(o.world).?;
    _ = o.world;
    if (gx.stageEnabled(.ssr) != o.on) gx.setStage(.{ .s = .ssr, .on = o.on }) catch |err| if (err != error.Unavailable) @panic(@errorName(err));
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
        env.zenith = e.math.Color.fromLinear(0.155, 0.258, 0.451);
        env.horizon = e.math.Color.fromLinear(0.27, 0.366, 0.51);
        env.ground = e.math.Color.fromLinear(0.042, 0.047, 0.058);
    }
}

/// The ambient occlusion darkens the cube's own image, which the energy check compares with the sky's.
fn setAmbientOcclusion(o: struct { gfx: *gfx.Gfx, on: bool }) void {
    const gx = o.gfx;
    for ([_][]const u8{ "ssao_depth", "ssao", "ssao_blur" }) |name| setPass(.{ .gfx = gx, .name = name, .on = o.on });
}

fn setPass(o: struct { gfx: *gfx.Gfx, name: []const u8, on: bool }) void {
    const gx = o.gfx;
    _ = gx.setPassEnabled(.{ .name = o.name, .on = o.on });
}

fn place(world: *ecs.World, name: []const u8, at: Vec3) void {
    const ent = common.byName(world, name) orelse return;
    world.get(tr.Transform3D, ent).?.pos = at;
}

fn pixelOf(vp: m3.Mat4, at: Vec3, w: u32, h: u32) [2]i32 {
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

/// The most a silhouette may deviate from a straight line, in pixels RMS, at full and half size.
const max_jag: f32 = 0.4;
const max_jag_half: f32 = 0.6;

const Silhouette = struct { rms: f32, rows: usize };

/// The left silhouette of the reflection of the tall pillar, found per row as the sub-pixel position where the
/// orange (red minus blue) crosses halfway between the floor beside it and the pillar's image, and its RMS
/// distance from the least squares line through those positions.
fn silhouetteRms(vp: m3.Mat4, img: gfx.Rgba) Silhouette {
    const a = pixelOf(vp, tallEdge(0.2), img.w, img.h);
    const b = pixelOf(vp, tallEdge(3.2), img.w, img.h);
    var ys: [512]f64 = undefined;
    var xs: [512]f64 = undefined;
    var n: usize = 0;
    var y = a[1] + 6;
    while (y < b[1] and n < ys.len) : (y += 1) {
        const t = @as(f32, @floatFromInt(y - a[1])) / @as(f32, @floatFromInt(@max(b[1] - a[1], 1)));
        const ex = @as(f32, @floatFromInt(a[0])) + t * @as(f32, @floatFromInt(b[0] - a[0]));
        const x0: i32 = @as(i32, @intFromFloat(ex)) - 40;
        const x1: i32 = @as(i32, @intFromFloat(ex)) + 40;
        const outside = tint(rgbAround(img, .{ x0, y }, 0));
        const inside = tint(rgbAround(img, .{ x1, y }, 0));
        if (inside - outside < 12) continue;
        const mid = 0.5 * (inside + outside);
        var x = x0;
        while (x < x1) : (x += 1) {
            const p0 = tint(rgbAround(img, .{ x, y }, 0));
            const p1 = tint(rgbAround(img, .{ x + 1, y }, 0));
            if (p0 < mid and p1 >= mid) {
                xs[n] = @as(f64, @floatFromInt(x)) + @as(f64, (mid - p0) / @max(p1 - p0, 1e-3));
                ys[n] = @floatFromInt(y);
                n += 1;
                break;
            }
        }
    }
    if (n < 3) return .{ .rms = 0, .rows = n };
    var sy: f64 = 0;
    var sx: f64 = 0;
    var syy: f64 = 0;
    var sxy: f64 = 0;
    for (ys[0..n], xs[0..n]) |yy, xx| {
        sy += yy;
        sx += xx;
        syy += yy * yy;
        sxy += yy * xx;
    }
    const nf: f64 = @floatFromInt(n);
    const slope = (nf * sxy - sy * sx) / (nf * syy - sy * sy);
    const icpt = (sx - slope * sy) / nf;
    var sum: f64 = 0;
    for (ys[0..n], xs[0..n]) |yy, xx| {
        const r = xx - (icpt + slope * yy);
        sum += r * r;
    }
    return .{ .rms = @floatCast(@sqrt(sum / nf)), .rows = n };
}

/// How orange a colour is: red minus blue, in levels.
fn tint(c: [3]f32) f32 {
    return c[0] - c[2];
}

fn lumaAround(img: gfx.Rgba, at: [2]i32, r: i32) f32 {
    const c = rgbAround(img, at, r);
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

/// The lowest brightness of a pixel of `a` as a share of the same pixel of `b`, over pixels `b` shows.
fn minLumaRatioIn(a: gfx.Rgba, b: gfx.Rgba, r: Roi) f32 {
    var lowest: f32 = 1;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * a.w + x) * 4;
            const la = 0.2126 * @as(f32, @floatFromInt(a.px[o])) + 0.7152 * @as(f32, @floatFromInt(a.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(a.px[o + 2]));
            const lb = 0.2126 * @as(f32, @floatFromInt(b.px[o])) + 0.7152 * @as(f32, @floatFromInt(b.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(b.px[o + 2]));
            if (lb > 8) lowest = @min(lowest, la / lb);
        }
    }
    return lowest;
}

fn meanLumaIn(img: gfx.Rgba, r: Roi) f32 {
    var sum: f64 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * img.w + x) * 4;
            sum += 0.2126 * @as(f64, @floatFromInt(img.px[o])) + 0.7152 * @as(f64, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f64, @floatFromInt(img.px[o + 2]));
        }
    }
    return @floatCast(sum / @as(f64, @floatFromInt((r.x1 - r.x0) * (r.y1 - r.y0))));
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

/// The most levels by which a pixel of `a` is darker than the same pixel of `b`.
fn maxDarkerIn(a: gfx.Rgba, b: gfx.Rgba, r: Roi) i32 {
    var most: i32 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * a.w + x) * 4;
            for (0..3) |ch| most = @max(most, @as(i32, b.px[o + ch]) - @as(i32, a.px[o + ch]));
        }
    }
    return most;
}
