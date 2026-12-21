//! Rendered check of the motion that temporal antialiasing reprojects with (`--taa-motion-check`, needs a window
//! and a GPU), on the graph of `hero3d_aa.zon`. `checks/taa_motion.scene` is the TAA check's sky without the blocks.
//!
//! - Pose reuse: a skinned model and a cube are spawned, drawn for some frames and destroyed, and in the same
//!   frame another one is spawned at another place. The world gives it the index of the one that went, so a
//!   renderer that keys the last frame's pose by index takes the old model's pose for the new one. In that
//!   first frame the velocity view must show the new model still (the largest motion of its pixels stays
//!   within `still_bound_screen_widths`, in fractions of the screen).
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");
const taa = @import("taa_check.zig");

const gfx = e.gfx;
const r3d = e.r3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

pub const scene_text: [:0]const u8 = @embedFile("checks/taa_motion.scene");

const ref_png = "zig-out/taa_motion_ref.png";
const vel_sk_png = "zig-out/taa_motion_vel_skinned.png";
const vel_st_png = "zig-out/taa_motion_vel_static.png";
const col_sk_png = "zig-out/taa_motion_skinned.png";
const col_st_png = "zig-out/taa_motion_static.png";

const pose_at = 60;
const spot_a = Vec3.v(-1.0, 0, 0);
const spot_b = Vec3.v(1.2, 0, 0);
const cube_a = Vec3.v(-1.0, 1.0, 0);
const cube_b = Vec3.v(1.2, 1.0, 0);

const still_bound_screen_widths: f32 = 0.001;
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
    pub fn tick(self: *Check, sim: *game.Sim, frames: u32) void {
        if (self.t0 == 0) return;
        const k = frames + 1 - self.t0;
        if (k >= pose_at) self.poseWorld(sim, k - pose_at);
    }

    /// Call once per rendered frame. Returns the exit code when done.
    pub fn step(self: *Check, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames + 1;
            self.vp0 = r3d.render.frame.vp_still;
            return null;
        }
        const k = frames - self.t0;
        switch (k) {
            0 => {
                taa.setPass("taa", true);
                taa.setPass("velocity_view", false);
                setParam("materials/velocity_view.material", "scale", velocity_scale);
            },
            40 => gfx.requestScreenshot(ref_png),
            else => {},
        }
        if (k >= pose_at) self.poseShots(k - pose_at);
        if (k == pose_at + 56) return self.evaluate();
        return null;
    }

    fn poseWorld(self: *Check, sim: *game.Sim, p: u32) void {
        switch (p) {
            0 => self.swap(sim, .skinned, spot_a),
            15 => self.swap(sim, .skinned, spot_b),
            26 => self.swap(sim, .cube, cube_a),
            41 => self.swap(sim, .cube, cube_b),
            else => {},
        }
    }

    fn poseShots(_: *Check, p: u32) void {
        switch (p) {
            14 => taa.setPass("velocity_view", true),
            15 => gfx.requestScreenshot(vel_sk_png),
            16 => taa.setPass("velocity_view", false),
            24 => gfx.requestScreenshot(col_sk_png),
            40 => taa.setPass("velocity_view", true),
            41 => gfx.requestScreenshot(vel_st_png),
            42 => taa.setPass("velocity_view", false),
            50 => gfx.requestScreenshot(col_st_png),
            else => {},
        }
    }

    const Kind = enum { skinned, cube };

    fn swap(self: *Check, sim: *game.Sim, kind: Kind, at: Vec3) void {
        const old_index = self.model_index;
        const had = self.model != null;
        if (self.model) |old| sim.world.destroy(old);
        const ent = switch (kind) {
            .skinned => sim.world.spawn(.{
                tr.Transform3D{ .pos = at },
                r3d.MeshRenderer{ .mesh = "hero.glb", .cast_shadows = false },
                r3d.Animator{ .clip = "Idle-loop" },
            }),
            .cube => sim.world.spawn(.{
                tr.Transform3D{ .pos = at, .scale = Vec3.v(1.4, 1.4, 1.4) },
                r3d.MeshRenderer{ .mesh = "builtin:cube", .cast_shadows = false },
            }),
        };
        if (had and ent.index != old_index) self.index_ok = false;
        self.model = ent;
        self.model_index = ent.index;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        if (!r3d.render.frame.vp_still.approx(self.vp0, 1e-4)) {
            self.fail("the camera moved during the check", .{});
            return 1;
        }
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const vp = r3d.render.frame.vp_still;
        self.pose(ref, vp, vel_sk_png, col_sk_png, spot_b.add(Vec3.v(0, 0.9, 0)), "skinned model");
        self.pose(ref, vp, vel_st_png, col_st_png, cube_b, "cube");
        if (!self.index_ok) self.fail("the world did not give the new model the index of the one it destroyed: the check proves nothing", .{});
        if (!self.failed) std.debug.print("hero3d: taa motion check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn pose(self: *Check, ref: gfx.Rgba, vp: m3.Mat4, vel_path: [:0]const u8, col_path: [:0]const u8, center: Vec3, what: []const u8) void {
        const vel = gfx.readImageFile(vel_path) orelse return self.fail("cannot read {s}", .{vel_path});
        defer vel.deinit();
        const col = gfx.readImageFile(col_path) orelse return self.fail("cannot read {s}", .{col_path});
        defer col.deinit();
        const c = taa.pixelOf(vp, center, ref);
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
                if (differs(col, ref, ux, uy, 40)) seen += 1;
            }
        }
        std.debug.print("hero3d: taa motion check: the {s} that took the index of a destroyed one: largest motion of its pixels in its first frame {d:.4} of the screen (bound {d:.4}); {d} pixels of it in the picture\n", .{ what, worst, still_bound_screen_widths, seen });
        if (seen < 1500) self.fail("the {s} shows on only {d} pixels, is it in view?", .{ what, seen });
        if (worst > still_bound_screen_widths) self.fail("the {s} moves by {d:.4} of the screen in its first frame, wanted at most {d:.4}: it took the pose of the one that had its index", .{ what, worst, still_bound_screen_widths });
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }
};

fn differs(a: gfx.Rgba, b: gfx.Rgba, x: usize, y: usize, level: i32) bool {
    const o = (y * a.w + x) * 4;
    for (0..3) |c| {
        const d = @as(i32, a.px[o + c]) - @as(i32, b.px[o + c]);
        if (d > level or d < -level) return true;
    }
    return false;
}

fn setParam(material: []const u8, field: []const u8, v: f32) void {
    const h = gfx.graphHost() orelse return;
    _ = e.rendergraph.host.setMaterialParam(h, material, field, &.{v});
}
