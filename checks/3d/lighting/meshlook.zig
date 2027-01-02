//! Rendered check of the values a `Mesh3D` gives its shader (`checks3d --check=meshlook`, needs a window and a GPU).
//!
//! - 100 cubes of one model and one material, each with its own `tint`: the red of a cube grows with its column and
//!   the green with its row, and the frame draws them in fewer than 100 draws, so different tints still batch.
//! - Two red cubes drawn with a game's shader (`shaders/bend.glsl`), which leans a mesh along x by `params[0]` and
//!   makes it glow green by `params[1]`. Both stand upright in the first shot. Then the right one gets `params` of 1.2 and
//!   2: in the second shot its top half has moved right, it glows green where the left one does not, and the renderer made
//!   no new pipeline for it.
//! - `Gfx.setUniform` then sets the `rim` of `materials/bend.material` by its path: in the third shot both cubes, which
//!   share the material, are bluer, the frame has as many draws as before, `getUniform` reads the value back, and the
//!   material's file keeps its own.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;

const upright_png = "zig-out/meshlook_upright.png";
const lean_png = "zig-out/meshlook_lean.png";
const rim_png = "zig-out/meshlook_rim.png";
const bend_material = "materials/bend.material";
const rim = [3]f32{ 0, 0, 0.25 };

const side = 10;
const cube_scale: f32 = 0.3;
const spacing: f32 = 0.45;
const grid_y: f32 = 2.6;
const lean: f32 = 1.2;
const glow: f32 = 2;

fn cubeAt(i: usize, j: usize) Vec3 {
    const fi: f32 = @floatFromInt(i);
    const fj: f32 = @floatFromInt(j);
    return Vec3.v((fi - (side - 1) * 0.5) * spacing, grid_y + fj * spacing, 0);
}

fn tintOf(i: usize, j: usize) e.math.Color {
    const fi: f32 = @floatFromInt(i);
    const fj: f32 = @floatFromInt(j);
    return .rgb(0.1 + 0.9 * fi / (side - 1), 0.1 + 0.9 * fj / (side - 1), 0.15);
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    draws: u32 = 0,
    instances: u32 = 0,
    pipes: usize = 0,
    draws_before_rim: u32 = 0,
    draws_after_rim: u32 = 0,
    rim: ?gfx.Gfx.Uniform = null,

    /// A tick runs between frames, so the renderer's counts are those of the whole last frame.
    pub fn tick(self: *Check, world: *ecs.World, frames: u32, _: f32) void {
        if (self.t0 == 0) return;
        const st = gfx.Gfx.of(world).?.r3d.stats;
        switch (frames - self.t0) {
            6 => {
                self.draws = st.draws;
                self.instances = st.instances;
            },
            22 => self.draws_before_rim = st.draws,
            30 => self.draws_after_rim = st.draws,
            else => {},
        }
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => for (0..side) |j| for (0..side) |i| {
                _ = world.spawn(.{
                    tr.Transform3D{ .pos = cubeAt(i, j), .scale = Vec3.v(cube_scale, cube_scale, cube_scale) },
                    render3d.Mesh3D{ .mesh = "builtin:cube", .tint = tintOf(i, j) },
                });
            },
            8 => gx.requestScreenshot(upright_png),
            12 => {
                self.pipes = gx.r3d.pipes.items.len;
                const ent = common.byName(world, "lean") orelse {
                    self.fail("the scene has no entity named lean", .{});
                    return 1;
                };
                world.get(render3d.Mesh3D, ent).?.params = .{ lean, glow, 0, 0 };
            },
            20 => gx.requestScreenshot(lean_png),
            24 => {
                const u = gx.uniform(bend_material ++ ".rim") catch |err| {
                    self.fail("uniform {s}.rim: {s}", .{ bend_material, @errorName(err) });
                    return 1;
                };
                self.rim = u;
                gx.setUniform(u, rim) catch |err| self.fail("setUniform {s}.rim: {s}", .{ bend_material, @errorName(err) });
            },
            32 => gx.requestScreenshot(rim_png),
            36 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL meshlook: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const upright = gfx.readImageFile(upright_png) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{upright_png});
            return 1;
        };
        defer upright.deinit();
        const leaned = gfx.readImageFile(lean_png) orelse {
            self.fail("cannot read {s}", .{lean_png});
            return 1;
        };
        defer leaned.deinit();
        const rimmed = gfx.readImageFile(rim_png) orelse {
            self.fail("cannot read {s}", .{rim_png});
            return 1;
        };
        defer rimmed.deinit();
        const vp = gx.r3d.frame.vp;
        const front = Vec3.v(0, cube_scale * 0.5, cube_scale * 0.5);
        const at = struct {
            fn colour(img: gfx.Rgba, m: e.math3d.Mat4, p: Vec3) [3]f32 {
                return common.mean(img, common.pixelOf(m, p, img));
            }
        };

        log.debug("checks3d: meshlook: {d} draws for {d} instances in a frame\n", .{ self.draws, self.instances });
        if (self.instances < side * side) self.fail("{d} instances drawn, wanted the {d} tinted cubes at least", .{ self.instances, side * side });
        if (self.draws >= side * side) self.fail("{d} draws in a frame: the {d} cubes of different tints did not batch", .{ self.draws, side * side });
        for (0..side) |k| {
            const lo_r = common.share(at.colour(upright, vp, cubeAt(0, k).add(front)), 0);
            const hi_r = common.share(at.colour(upright, vp, cubeAt(side - 1, k).add(front)), 0);
            if (!(hi_r > lo_r + 0.2)) self.fail("row {d}: red share {d:.2} in the last column, {d:.2} in the first, wanted 0.2 more", .{ k, hi_r, lo_r });
            const lo_g = common.share(at.colour(upright, vp, cubeAt(k, 0).add(front)), 1);
            const hi_g = common.share(at.colour(upright, vp, cubeAt(k, side - 1).add(front)), 1);
            if (!(hi_g > lo_g + 0.2)) self.fail("column {d}: green share {d:.2} in the top row, {d:.2} in the bottom one, wanted 0.2 more", .{ k, hi_g, lo_g });
        }

        const Want = struct { img: gfx.Rgba, at: Vec3, red: bool, what: []const u8 };
        const wants = [_]Want{
            .{ .img = upright, .at = Vec3.v(2.5, 0.15, 0.5), .red = true, .what = "the upright cube's foot is not red" },
            .{ .img = upright, .at = Vec3.v(2.2, 0.85, 0.5), .red = true, .what = "the upright cube's top is not red" },
            .{ .img = upright, .at = Vec3.v(3.5, 0.85, 0.5), .red = false, .what = "red right of the upright cube's top" },
            .{ .img = leaned, .at = Vec3.v(2.5, 0.15, 0.5), .red = true, .what = "the leaning cube's foot is not red" },
            .{ .img = leaned, .at = Vec3.v(3.5, 0.85, 0.5), .red = true, .what = "the leaning cube's top did not move right" },
            .{ .img = leaned, .at = Vec3.v(2.2, 0.85, 0.5), .red = false, .what = "the leaning cube's top is still where it stood" },
            .{ .img = leaned, .at = Vec3.v(-3, 0.5, 0.5), .red = true, .what = "the left cube is not red" },
        };
        for (wants) |w| {
            const s = common.share(at.colour(w.img, vp, w.at), 0);
            if (w.red and !(s > 0.55)) self.fail("{s} (red share {d:.2}, wanted above 0.55)", .{ w.what, s });
            if (!w.red and !(s < 0.45)) self.fail("{s} (red share {d:.2}, wanted below 0.45)", .{ w.what, s });
        }
        const dim = at.colour(leaned, vp, Vec3.v(-3, 0.3, 0.5))[1];
        const bright = at.colour(leaned, vp, Vec3.v(2.6, 0.3, 0.5))[1];
        log.debug("checks3d: meshlook: green {d:.1} without glow, {d:.1} with params[1] = {d}\n", .{ dim, bright, glow });
        if (!(bright > dim + 20)) self.fail("the cube with params[1] = {d} does not glow green: green {d:.1} against {d:.1}, wanted 20 more", .{ glow, bright, dim });
        for ([_]Vec3{ Vec3.v(-3, 0.3, 0.5), Vec3.v(2.6, 0.3, 0.5) }) |p| {
            const before = at.colour(leaned, vp, p)[2];
            const after = at.colour(rimmed, vp, p)[2];
            log.debug("checks3d: meshlook: blue {d:.1} before the rim, {d:.1} after\n", .{ before, after });
            if (!(after > before + 20)) self.fail("the cube at x = {d} did not take the material's rim: blue {d:.1} against {d:.1}, wanted 20 more", .{ p.x, after, before });
        }
        var back: [4]f32 = undefined;
        const got = gx.getUniform(self.rim.?, &back) catch |err| blk: {
            self.fail("getUniform {s}.rim: {s}", .{ bend_material, @errorName(err) });
            break :blk back[0..0];
        };
        if (!std.mem.eql(f32, got, &rim)) self.fail("getUniform gave {any} for the rim, wanted {any}", .{ got, rim });
        const file = gx.graphHost().?.findMaterial(bend_material).?.get("rim").?;
        if (!std.mem.eql(f32, file, &.{ 0, 0, 0 })) self.fail("the material's file value became {any}; setUniform must leave it", .{file});
        const pipes = gx.r3d.pipes.items.len;
        if (pipes != self.pipes) self.fail("{d} pipelines before the new params and rim, {d} after, wanted no change", .{ self.pipes, pipes });
        log.debug("checks3d: meshlook: {d} draws before the rim, {d} after\n", .{ self.draws_before_rim, self.draws_after_rim });
        if (self.draws_after_rim != self.draws_before_rim) self.fail("{d} draws in a frame before the rim, {d} after, wanted no change", .{ self.draws_before_rim, self.draws_after_rim });
        if (!self.failed) log.debug("checks3d: meshlook check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};
