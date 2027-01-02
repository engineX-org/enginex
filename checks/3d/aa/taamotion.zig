//! Rendered check of the motion that temporal antialiasing reprojects with (`checks3d --check=taamotion`, needs a window
//! and a GPU), on the default graph with TAA added. `scenes/taamotion.scene` is the TAA check's sky with a masked
//! leaf (`props/leaf.glb`, an alpha cut-out) and a masked skinned leaf instead of the blocks.
//!
//! - Masked surfaces: the leaf rests, settles and is photographed (the reference). Then it starts at the left,
//!   walks to the same place at 18 pixels a frame and is photographed in the frame it arrives. Pixels of that
//!   shot that differ from the reference by more than `smear_channel_levels` count as smear: with no velocity on the
//!   cut-out the history of the pixels around it comes from where it was not.
//! - Flicker: every frame of the walk and of the frames after it is photographed, and the mean brightness of
//!   each 16 x 16 block around the leaf is compared with the same block of the frame before. The largest step
//!   of any block is printed for the walk and for the rest after it. The rest must not flicker: the largest
//!   step stays within `rest_step_bound_levels` levels.
//! - Ticks between frames: the swaying skinned leaf is photographed in the velocity view at the same point of its
//!   cycle after one tick per frame and after two. The motion of its pixels, summed, must be about twice as long
//!   with two ticks: the previous palette is the one the last frame drew, not the one of the tick before. The
//!   ratio must stay within `ticks_ratio_bounds`.
//! - Pose reuse: a skinned model and a cube are spawned, drawn for some frames and destroyed, and in the same
//!   frame another one is spawned at another place. The world gives it the index of the one that went, so a
//!   renderer that keys the last frame's pose by index takes the old model's pose for the new one. In that
//!   first frame the velocity view must show the new model still (the largest motion of its pixels stays
//!   within `still_bound_screen_widths`, in fractions of the screen).
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");
const taa = @import("taa.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const ref_png = "zig-out/taa_motion_ref.png";
const vel_sk_png = "zig-out/taa_motion_vel_skinned.png";
const vel_st_png = "zig-out/taa_motion_vel_static.png";
const vel_leaf_png = "zig-out/taa_motion_vel_leaf.png";
const col_sk_png = "zig-out/taa_motion_skinned.png";
const col_st_png = "zig-out/taa_motion_static.png";
const vel_lf_png = "zig-out/taa_motion_vel_leaf_pose.png";
const col_lf_png = "zig-out/taa_motion_leaf_pose.png";
const sway1_png = "zig-out/taa_motion_sway_1tick.png";
const sway2_png = "zig-out/taa_motion_sway_2ticks.png";

const home = Vec3.v(3.5, 3.2, 0);
const start = Vec3.v(-3.0, 3.2, 0);
const walk = 26;
const rest = 18;
const walk_at = 48;
const frames_total = walk + 1 + rest;
const pose_at = walk_at + frames_total + 10;
const spot_a = Vec3.v(-1.0, 0, 0);
const spot_b = Vec3.v(1.2, 0, 0);
const blend_home = Vec3.v(-6.2, 1.0, 0);
const skinned_leaf = Vec3.v(7.5, 3.2, 0);
const rise_pixels: usize = 6000;
const sway_pixels: usize = 800;
const leaf_spot = Vec3.v(0.0, 1.5, 0);
const cube_a = Vec3.v(-1.0, 1.0, 0);
const cube_b = Vec3.v(1.2, 1.0, 0);

const sway_k1: u32 = 28;
const sway_k2: u32 = 36;
const sway_time: f32 = 0.5;
const sway_velocity_scale: f32 = 40;
const ticks_ratio_bounds = [2]f32{ 1.6, 2.4 };
const smear_channel_levels: i32 = 30;
const rest_step_bound_levels: f32 = 2.5;
const still_bound_screen_widths: f32 = 0.001;
const smear_bound: usize = 2000;
const velocity_scale: f32 = 10;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    vp0: m3.Mat4 = m3.Mat4.identity,
    model: ?e.ecs.Entity = null,
    model_index: u32 = 0,
    index_ok: bool = true,

    /// Call once per tick, before the game's own: the world the next frame draws. Edits made after the frame is
    /// built (in `step`) would show one frame late, and a destroyed model would still be in that frame's draw list.
    pub fn tick(self: *Check, world: *ecs.World, frames: u32, dt: f32) void {
        if (self.t0 == 0) return;
        const k = frames + 1 - self.t0;
        if (k >= walk_at and k < walk_at + frames_total) {
            const j = k - walk_at;
            place(world, if (j <= walk) start.lerp(home, @as(f32, @floatFromInt(j)) / walk) else home);
        }
        if (common.byName(world, "leaf blend")) |ent| {
            world.get(tr.Transform3D, ent).?.pos = blend_home.add(Vec3.v(0, 0.2 * @as(f32, @floatFromInt(std.math.clamp(@as(i32, @intCast(k)) - 12, 0, 10))), 0));
        }
        switch (k) {
            0 => place(world, home),
            walk_at - 4 => place(world, start),
            else => {},
        }
        if (k >= pose_at) self.poseWorld(world, k - pose_at);
        swayTicks(world, k, dt);
    }

    /// Call once per rendered frame. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames + 1;
            self.vp0 = gx.r3d.frame.vp_still;
            return null;
        }
        const k = frames - self.t0;
        if (k >= walk_at and k < walk_at + frames_total) {
            var buf: [64]u8 = undefined;
            gx.requestScreenshot(framePath(&buf, k - walk_at));
        }
        switch (k) {
            0 => {
                common.setPass(.{ .gfx = gx, .name = "taa", .on = true });
                common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false });
                setParam(gx, "materials/velocity_view.material", "scale", velocity_scale);
            },
            20 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true }),
            21 => gx.requestScreenshot(vel_leaf_png),
            22 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false }),
            sway_k1 - 2 => setParam(gx, "materials/velocity_view.material", "scale", sway_velocity_scale),
            sway_k1 - 1, sway_k2 - 1 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true }),
            sway_k2 + 2 => setParam(gx, "materials/velocity_view.material", "scale", velocity_scale),
            sway_k1 => gx.requestScreenshot(sway1_png),
            sway_k2 => gx.requestScreenshot(sway2_png),
            sway_k1 + 1, sway_k2 + 1 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false }),
            40 => gx.requestScreenshot(ref_png),
            else => {},
        }
        if (k >= pose_at) self.poseShots(gx, k - pose_at);
        if (k == pose_at + 80) return self.evaluate(gx);
        return null;
    }

    fn poseWorld(self: *Check, world: *ecs.World, p: u32) void {
        switch (p) {
            0 => self.swap(world, .skinned, spot_a),
            15 => self.swap(world, .skinned, spot_b),
            26 => self.swap(world, .cube, cube_a),
            41 => self.swap(world, .cube, cube_b),
            52 => self.swap(world, .leaf, leaf_spot),
            67 => self.swap(world, .leaf, leaf_spot),
            else => {},
        }
    }

    fn poseShots(_: *Check, gx: *gfx.Gfx, p: u32) void {
        switch (p) {
            14 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true }),
            15 => gx.requestScreenshot(vel_sk_png),
            16 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false }),
            24 => gx.requestScreenshot(col_sk_png),
            40 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true }),
            41 => gx.requestScreenshot(vel_st_png),
            42 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false }),
            50 => gx.requestScreenshot(col_st_png),
            66 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true }),
            67 => gx.requestScreenshot(vel_lf_png),
            68 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false }),
            76 => gx.requestScreenshot(col_lf_png),
            else => {},
        }
    }

    const Kind = enum { skinned, cube, leaf };

    fn swap(self: *Check, world: *ecs.World, kind: Kind, at: Vec3) void {
        const old_index = self.model_index;
        const had = self.model != null;
        if (self.model) |old| world.destroy(old);
        const ent = switch (kind) {
            .skinned => world.spawn(.{
                tr.Transform3D{ .pos = at },
                render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = false },
                render3d.Animator3D{ .clip = "Idle-loop" },
            }),
            .leaf => world.spawn(.{
                tr.Transform3D{ .pos = at },
                render3d.Mesh3D{ .mesh = "props/leaf_skinned.glb", .cast_shadows = false },
                render3d.Animator3D{ .clip = "Sway-loop" },
            }),
            .cube => world.spawn(.{
                tr.Transform3D{ .pos = at, .scale = Vec3.v(1.4, 1.4, 1.4) },
                render3d.Mesh3D{ .mesh = "builtin:cube", .cast_shadows = false },
            }),
        };
        if (had and ent.index != old_index) self.index_ok = false;
        self.model = ent;
        self.model_index = ent.index;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        if (!gx.r3d.frame.vp_still.approx(self.vp0, 1e-4)) {
            self.fail("the camera moved during the check", .{});
            return 1;
        }
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const vp = gx.r3d.frame.vp_still;

        const a = taa.pixelOf(vp, start.add(Vec3.v(-1.8, 1.8, 0)), ref);
        const b = taa.pixelOf(vp, home.add(Vec3.v(1.8, -1.8, 0)), ref);
        const x0: usize = @intCast(std.math.clamp(@divTrunc(a[0], 16) * 16, 0, @as(i32, @intCast(ref.w)) - 16));
        const y0: usize = @intCast(std.math.clamp(@divTrunc(a[1], 16) * 16, 0, @as(i32, @intCast(ref.h)) - 16));
        const x1: usize = @intCast(std.math.clamp(@divTrunc(b[0], 16) * 16, 0, @as(i32, @intCast(ref.w))));
        const y1: usize = @intCast(std.math.clamp(@divTrunc(b[1], 16) * 16, 0, @as(i32, @intCast(ref.h))));
        const bw = (x1 - x0) / 16;
        const bh = (y1 - y0) / 16;
        if (bw < 8 or bh < 4) {
            self.fail("the leaf's path is only {d} x {d} blocks in the picture", .{ bw, bh });
            return 1;
        }

        var prev_blocks: ?[]f32 = null;
        defer if (prev_blocks) |p| e.fileio.uncounted.free(p);
        var walk_step: f32 = 0;
        var rest_step: f32 = 0;
        var smear: usize = 0;
        var leaf_px: usize = 0;
        var j: u32 = 0;
        while (j < frames_total) : (j += 1) {
            var buf: [64]u8 = undefined;
            const img = gfx.readImageFile(framePathZ(&buf, j)) orelse return self.unreadable();
            defer img.deinit();
            if (img.w != ref.w or img.h != ref.h) {
                self.fail("the shots differ in size", .{});
                return 1;
            }
            const blocks = e.fileio.uncounted.alloc(f32, bw * bh) catch @panic("oom");
            blockLuma(.{ .img = img, .x0 = x0, .y0 = y0, .bw = bw, .bh = bh, .out = blocks });
            if (prev_blocks) |p| {
                var s: f32 = 0;
                for (blocks, p) |cur, last| s = @max(s, @abs(cur - last));
                if (j <= walk) walk_step = @max(walk_step, s) else if (j > walk + 8) rest_step = @max(rest_step, s);
                e.fileio.uncounted.free(p);
            }
            prev_blocks = blocks;
            if (j == walk) {
                var y = y0;
                while (y < y1) : (y += 1) {
                    var x = x0;
                    while (x < x1) : (x += 1) {
                        if (differs(img, ref, x, y, smear_channel_levels)) smear += 1;
                        if (isLeaf(ref, x, y)) leaf_px += 1;
                    }
                }
            }
        }
        log.debug("checks3d: taa motion check: masked leaf walking at 18 px a frame, arrived: {d} pixels differ from the settled picture by more than {d} levels (the leaf covers {d})\n", .{ smear, smear_channel_levels, leaf_px });
        log.debug("checks3d: taa motion check: largest 16 x 16 block step between frames: {d:.2} levels during the walk, {d:.2} at rest (more than 8 frames after it stopped)\n", .{ walk_step, rest_step });
        if (leaf_px < 8000) self.fail("only {d} pixels of the leaf in the reference, is it in view?", .{leaf_px});
        if (smear > smear_bound) self.fail("{d} pixels of the walking leaf are off by more than {d} levels, wanted at most {d}", .{ smear, smear_channel_levels, smear_bound });
        if (rest_step > rest_step_bound_levels) self.fail("a 16 x 16 block of the resting leaf's picture flickers by {d:.2} levels, wanted at most {d:.1}", .{ rest_step, rest_step_bound_levels });

        self.swaying(ref, vp);
        self.ticksBetweenFrames(ref, vp);
        self.rising(ref, vp);
        self.pose(.{ .ref = ref, .vp = vp, .vel_path = vel_sk_png, .col_path = col_sk_png, .center = spot_b.add(Vec3.v(0, 0.9, 0)), .what = "skinned model" });
        self.pose(.{ .ref = ref, .vp = vp, .vel_path = vel_st_png, .col_path = col_st_png, .center = cube_b, .what = "cube" });
        self.pose(.{ .ref = ref, .vp = vp, .vel_path = vel_lf_png, .col_path = col_lf_png, .center = leaf_spot, .what = "masked skinned leaf" });
        if (!self.index_ok) self.fail("the world did not give the new model the index of the one it destroyed: the check proves nothing", .{});
        if (!self.failed) log.debug("checks3d: taa motion check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn swaying(self: *Check, ref: gfx.Rgba, vp: m3.Mat4) void {
        const vel = gfx.readImageFile(vel_leaf_png) orelse return self.fail("cannot read {s}", .{vel_leaf_png});
        defer vel.deinit();
        const lo = taa.pixelOf(vp, skinned_leaf.add(Vec3.v(-1.2, 1.2, 0)), ref);
        const hi = taa.pixelOf(vp, skinned_leaf.add(Vec3.v(1.2, -1.2, 0)), ref);
        var moving: usize = 0;
        var y: i32 = lo[1];
        while (y < hi[1]) : (y += 1) {
            var x: i32 = lo[0];
            while (x < hi[0]) : (x += 1) {
                const ux: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(vel.w)) - 1));
                const uy: usize = @intCast(std.math.clamp(y, 0, @as(i32, @intCast(vel.h)) - 1));
                const o = (uy * vel.w + ux) * 4;
                const d = @max(@abs(@as(i32, vel.px[o]) * 2 - 255), @abs(@as(i32, vel.px[o + 1]) * 2 - 255));
                if (d >= 4) moving += 1;
            }
        }
        log.debug("checks3d: taa motion check: the masked skinned leaf swaying: {d} pixels of its region move in the velocity view (at least {d} wanted)\n", .{ moving, sway_pixels });
        if (moving < sway_pixels) self.fail("only {d} pixels of the swaying masked skinned leaf show motion in the velocity view, wanted at least {d}", .{ moving, sway_pixels });
    }

    fn ticksBetweenFrames(self: *Check, ref: gfx.Rgba, vp: m3.Mat4) void {
        const one = self.swayMotion(ref, vp, sway1_png) orelse return;
        const two = self.swayMotion(ref, vp, sway2_png) orelse return;
        const ratio = if (one > 0) two / one else 0;
        log.debug("checks3d: taa motion check: the swaying skinned leaf, summed motion in the velocity view: {d:.0} with one tick per frame, {d:.0} with two, ratio {d:.2} (wanted {d:.1} to {d:.1})\n", .{ one, two, ratio, ticks_ratio_bounds[0], ticks_ratio_bounds[1] });
        if (one < 1) return self.fail("the swaying skinned leaf shows no motion with one tick per frame", .{});
        if (ratio < ticks_ratio_bounds[0] or ratio > ticks_ratio_bounds[1]) self.fail("with two ticks per frame the motion of the swaying skinned leaf is {d:.2} times the motion with one, wanted {d:.1} to {d:.1}", .{ ratio, ticks_ratio_bounds[0], ticks_ratio_bounds[1] });
    }

    fn swayMotion(self: *Check, ref: gfx.Rgba, vp: m3.Mat4, path: [:0]const u8) ?f32 {
        const vel = gfx.readImageFile(path) orelse {
            self.fail("cannot read {s}", .{path});
            return null;
        };
        defer vel.deinit();
        const lo = taa.pixelOf(vp, skinned_leaf.add(Vec3.v(-1.2, 1.2, 0)), ref);
        const hi = taa.pixelOf(vp, skinned_leaf.add(Vec3.v(1.2, -1.2, 0)), ref);
        var sum: f32 = 0;
        var y: i32 = lo[1];
        while (y < hi[1]) : (y += 1) {
            var x: i32 = lo[0];
            while (x < hi[0]) : (x += 1) {
                const ux: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(vel.w)) - 1));
                const uy: usize = @intCast(std.math.clamp(y, 0, @as(i32, @intCast(vel.h)) - 1));
                const o = (uy * vel.w + ux) * 4;
                const dx = @abs(@as(i32, vel.px[o]) * 2 - 255);
                const dy = @abs(@as(i32, vel.px[o + 1]) * 2 - 255);
                sum += @floatFromInt(@max(dx, 1) - 1 + @max(dy, 1) - 1);
            }
        }
        return sum;
    }

    fn rising(self: *Check, ref: gfx.Rgba, vp: m3.Mat4) void {
        const vel = gfx.readImageFile(vel_leaf_png) orelse return self.fail("cannot read {s}", .{vel_leaf_png});
        defer vel.deinit();
        const at = blend_home.add(Vec3.v(0, 0.2 * 9, 0));
        const lo = taa.pixelOf(vp, at.add(Vec3.v(-1.2, 1.2, 0)), ref);
        const hi = taa.pixelOf(vp, at.add(Vec3.v(1.2, -1.2, 0)), ref);
        var up: usize = 0;
        var y: i32 = lo[1];
        while (y < hi[1]) : (y += 1) {
            var x: i32 = lo[0];
            while (x < hi[0]) : (x += 1) {
                const ux: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(vel.w)) - 1));
                const uy: usize = @intCast(std.math.clamp(y, 0, @as(i32, @intCast(vel.h)) - 1));
                if (vel.px[(uy * vel.w + ux) * 4 + 1] >= 150) up += 1;
            }
        }
        log.debug("checks3d: taa motion check: the blended leaf rising: {d} pixels of its region move up in the velocity view (at least {d} wanted)\n", .{ up, rise_pixels });
        if (up < rise_pixels) self.fail("only {d} pixels of the rising blended leaf show motion in the velocity view, wanted at least {d}", .{ up, rise_pixels });
    }

    fn pose(self: *Check, args: struct { ref: gfx.Rgba, vp: m3.Mat4, vel_path: [:0]const u8, col_path: [:0]const u8, center: Vec3, what: []const u8 }) void {
        const vel = gfx.readImageFile(args.vel_path) orelse return self.fail("cannot read {s}", .{args.vel_path});
        defer vel.deinit();
        const col = gfx.readImageFile(args.col_path) orelse return self.fail("cannot read {s}", .{args.col_path});
        defer col.deinit();
        const c = taa.pixelOf(args.vp, args.center, args.ref);
        var worst: f32 = 0;
        var seen: usize = 0;
        var y: i32 = c[1] - 90;
        while (y <= c[1] + 90) : (y += 1) {
            var x: i32 = c[0] - 70;
            while (x <= c[0] + 70) : (x += 1) {
                const ux: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(vel.w)) - 1));
                const uy: usize = @intCast(std.math.clamp(y, 0, @as(i32, @intCast(vel.h)) - 1));
                const o = (uy * vel.w + ux) * 4;
                const dr: f32 = @abs(@as(f32, @floatFromInt(vel.px[o])) - 127.5);
                const dg: f32 = @abs(@as(f32, @floatFromInt(vel.px[o + 1])) - 127.5);
                worst = @max(worst, @max(dr, dg) / 255.0 / velocity_scale);
                if (differs(col, args.ref, ux, uy, 40)) seen += 1;
            }
        }
        log.debug("checks3d: taa motion check: the {s} that took the index of a destroyed one: largest motion of its pixels in its first frame {d:.4} of the screen (bound {d:.4}); {d} pixels of it in the picture\n", .{ args.what, worst, still_bound_screen_widths, seen });
        if (seen < 1500) self.fail("the {s} shows on only {d} pixels, is it in view?", .{ args.what, seen });
        if (worst > still_bound_screen_widths) self.fail("the {s} moves by {d:.4} of the screen in its first frame, wanted at most {d:.4}: it took the pose of the one that had its index", .{ args.what, worst, still_bound_screen_widths });
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }
};

fn swayTicks(world: *ecs.World, k: u32, dt: f32) void {
    const two = k + 3 >= sway_k2 and k <= sway_k2 + 1;
    const one = k + 3 >= sway_k1 and k <= sway_k1 + 1;
    if (!one and !two) return;
    const ent = common.byName(world, "leaf skinned") orelse return;
    const an = world.get(render3d.Animator3D, ent) orelse return;
    const n: f32 = if (two) 2 else 1;
    const ks: f32 = @floatFromInt(if (two) sway_k2 else sway_k1);
    const after = sway_time + (@as(f32, @floatFromInt(k)) - ks) * n * dt;
    an.cur.time = after - n * dt;
    if (two) world.update(dt);
}

fn place(world: *ecs.World, at: Vec3) void {
    const ent = common.byName(world, "leaf") orelse return;
    world.get(tr.Transform3D, ent).?.pos = at;
}

fn framePath(buf: []u8, j: u32) []const u8 {
    return std.mem.print(buf, "zig-out/taa_motion_{d:0>2}.png", .{j}) catch @panic("print buffer too small");
}

fn framePathZ(buf: []u8, j: u32) [:0]const u8 {
    const s = framePath(buf[0 .. buf.len - 1], j);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

fn lumaAt(img: gfx.Rgba, x: usize, y: usize) f32 {
    const o = (y * img.w + x) * 4;
    return 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
}

fn blockLuma(o: struct { img: gfx.Rgba, x0: usize, y0: usize, bw: usize, bh: usize, out: []f32 }) void {
    for (0..o.bh) |by| for (0..o.bw) |bx| {
        var sum: f32 = 0;
        for (0..16) |dy| for (0..16) |dx| {
            sum += lumaAt(o.img, o.x0 + bx * 16 + dx, o.y0 + by * 16 + dy);
        };
        o.out[by * o.bw + bx] = sum / 256.0;
    };
}

fn differs(a: gfx.Rgba, b: gfx.Rgba, x: usize, y: usize, level: i32) bool {
    const o = (y * a.w + x) * 4;
    for (0..3) |c| {
        const d = @as(i32, a.px[o + c]) - @as(i32, b.px[o + c]);
        if (d > level or d < -level) return true;
    }
    return false;
}

fn isLeaf(img: gfx.Rgba, x: usize, y: usize) bool {
    const o = (y * img.w + x) * 4;
    return img.px[o + 1] > img.px[o + 2] + 20 and img.px[o + 1] > img.px[o] + 20;
}

fn setParam(gx: *gfx.Gfx, material: []const u8, field: []const u8, v: f32) void {
    const h = gx.graphHost() orelse return;
    _ = h.setMaterialParam(.{ .material = material, .field = field, .vals = &.{v} });
}
