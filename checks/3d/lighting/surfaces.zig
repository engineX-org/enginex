//! Rendered check of `Mesh3D.materials` (`checks3d --check=surfaces`, needs a window and a GPU).
//!
//! - `checks/two_surfaces.glb` is one mesh with the surfaces `Cloth` and `Trim`. The left model gives Cloth a red
//!   material and Trim a blue one. The right model has the blue `material`, names only Cloth, red, and has a grey
//!   tint. In the first shot both draw red Cloth and blue Trim, and the right one is darker.
//! - A third model with the left one's materials comes in: the frame has as many draws and the renderer as many
//!   pipelines as before, since its surfaces batch with the left one's.
//! - `Gfx.setUniform` then makes the red material green: in the second shot every Cloth is green and every Trim
//!   still blue.
//! - With occlusion culling on, a large model in front of the camera whose surfaces are all of a blended glass
//!   hides nothing. Once its Cloth and Trim take the opaque red and blue, it hides the three models behind it.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;

const first_png = "zig-out/surfaces_first.png";
const green_png = "zig-out/surfaces_green.png";
const red = "materials/surface_red.material";
const blue = "materials/surface_blue.material";
const glass = "materials/surface_glass.material";
const green = [4]f32{ 0.04, 0.8, 0.04, 1 };

const split_at = Vec3.v(-1.5, 0, 0);
const fallback_at = Vec3.v(1.5, 0, 0);
const copy_at = Vec3.v(-1.5, 1.3, -0.5);
const cloth = Vec3.v(-0.5, 0.5, 0.01);
const trim = Vec3.v(0.5, 0.5, 0.01);

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    draws_before: u32 = 0,
    draws_after: u32 = 0,
    pipes: usize = 0,
    culled_glass: u32 = 0,
    culled_opaque: u32 = 0,
    wall: ecs.Entity = ecs.Entity.null_entity,

    pub fn tick(self: *Check, world: *ecs.World, frames: u32, _: f32) void {
        if (self.t0 == 0) return;
        const st = gfx.Gfx.of(world).?.r3d.stats;
        switch (frames - self.t0) {
            6 => self.draws_before = st.draws,
            16 => self.draws_after = st.draws,
            32 => self.culled_glass = st.occlusion_culled,
            38 => self.culled_opaque = st.occlusion_culled,
            else => {},
        }
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            8 => gx.requestScreenshot(first_png),
            10 => {
                self.pipes = gx.r3d.pipes.items.len;
                _ = world.spawn(.{
                    tr.Transform3D{ .pos = copy_at },
                    render3d.Mesh3D{ .mesh = "checks/two_surfaces.glb", .materials = &.{
                        .{ .surface = "Cloth", .material = red },
                        .{ .surface = "Trim", .material = blue },
                    } },
                });
            },
            18 => {
                const pipes = gx.r3d.pipes.items.len;
                if (pipes != self.pipes) self.fail("{d} pipelines before the third model, {d} after, wanted no change", .{ self.pipes, pipes });
                const u = gx.uniform(red ++ ".base_color") catch |err| {
                    self.fail("uniform {s}.base_color: {s}", .{ red, @errorName(err) });
                    return 1;
                };
                gx.setUniform(u, green) catch |err| self.fail("setUniform {s}.base_color: {s}", .{ red, @errorName(err) });
            },
            26 => gx.requestScreenshot(green_png),
            28 => {
                gx.r3d.settings.occlusion_culling = true;
                self.wall = world.spawn(.{
                    tr.Transform3D{ .pos = Vec3.v(0, -1, 3), .scale = Vec3.v(6, 6, 6) },
                    render3d.Mesh3D{ .mesh = "checks/two_surfaces.glb", .material = glass, .materials = &.{
                        .{ .surface = "Cloth", .material = glass },
                        .{ .surface = "Trim", .material = glass },
                    } },
                });
            },
            34 => {
                world.get(render3d.Mesh3D, self.wall).?.materials = &.{
                    .{ .surface = "Cloth", .material = red },
                    .{ .surface = "Trim", .material = blue },
                };
            },
            40 => {
                gx.r3d.settings.occlusion_culling = false;
                return self.evaluate(gx);
            },
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL surfaces: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const first = gfx.readImageFile(first_png) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{first_png});
            return 1;
        };
        defer first.deinit();
        const greened = gfx.readImageFile(green_png) orelse {
            self.fail("cannot read {s}", .{green_png});
            return 1;
        };
        defer greened.deinit();
        const vp = gx.r3d.frame.vp;
        const at = struct {
            fn colour(img: gfx.Rgba, m: e.math3d.Mat4, p: Vec3) [3]f32 {
                return common.mean(img, common.pixelOf(m, p, img));
            }
        };

        const Want = struct { img: gfx.Rgba, at: Vec3, ch: usize, what: []const u8 };
        const wants = [_]Want{
            .{ .img = first, .at = split_at.add(cloth), .ch = 0, .what = "the left model's Cloth is not red" },
            .{ .img = first, .at = split_at.add(trim), .ch = 2, .what = "the left model's Trim is not blue" },
            .{ .img = first, .at = fallback_at.add(cloth), .ch = 0, .what = "the right model's Cloth is not red" },
            .{ .img = first, .at = fallback_at.add(trim), .ch = 2, .what = "the right model's Trim does not take its blue material" },
            .{ .img = greened, .at = split_at.add(cloth), .ch = 1, .what = "the left model's Cloth did not turn green" },
            .{ .img = greened, .at = fallback_at.add(cloth), .ch = 1, .what = "the right model's Cloth did not turn green" },
            .{ .img = greened, .at = copy_at.add(cloth), .ch = 1, .what = "the third model's Cloth is not green" },
            .{ .img = greened, .at = split_at.add(trim), .ch = 2, .what = "the left model's Trim is not blue after the red material changed" },
            .{ .img = greened, .at = copy_at.add(trim), .ch = 2, .what = "the third model's Trim is not blue" },
        };
        for (wants) |w| {
            const s = common.share(at.colour(w.img, vp, w.at), w.ch);
            if (!(s > 0.55)) self.fail("{s} (share {d:.2} of channel {d}, wanted above 0.55)", .{ w.what, s, w.ch });
        }
        const bright = common.luma(at.colour(first, vp, split_at.add(cloth)));
        const tinted = common.luma(at.colour(first, vp, fallback_at.add(cloth)));
        log.debug("checks3d: surfaces: Cloth luma {d:.1} untinted, {d:.1} with the grey tint\n", .{ bright, tinted });
        if (!(tinted < bright * 0.8)) self.fail("the grey tint does not darken the right model's Cloth: luma {d:.1} against {d:.1}", .{ tinted, bright });

        log.debug("checks3d: surfaces: {d} meshes hidden by the glass wall, {d} by the opaque one\n", .{ self.culled_glass, self.culled_opaque });
        if (self.culled_glass != 0) self.fail("a wall whose surfaces are blended hid {d} meshes, wanted none", .{self.culled_glass});
        if (self.culled_opaque < 3) self.fail("a wall whose surfaces have opaque materials hid {d} meshes, wanted the 3 models behind it", .{self.culled_opaque});
        log.debug("checks3d: surfaces: {d} draws before the third model, {d} after\n", .{ self.draws_before, self.draws_after });
        if (self.draws_after != self.draws_before) self.fail("{d} draws in a frame before the third model, {d} after, wanted no change", .{ self.draws_before, self.draws_after });
        if (!self.failed) log.debug("checks3d: surfaces check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};
