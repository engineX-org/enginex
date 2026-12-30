//! Rendered check of the depth resolve (`checks3d --check=depthresolve`, needs a window and a GPU). A white box is drawn
//! into a 4x multisampled colour and depth, and `depth_resolve` on the opaque pass resolves the depth.
//!
//! - Edges (`check`, `min`, `prepass`): over a black clear, a fullscreen pass (`shaders/depthresolve.glsl`) writes the
//!   resolved colour of each pixel, how much of it the box covers, to red and whether the depth read beside it is the
//!   box's to blue. A pixel the box covers in part takes the background's depth when the pass resolves to the farthest
//!   sample (`check`), the box's when it resolves to the nearest (`min`). The pixels the box covers have its depth,
//!   the others the far plane. The `prepass` run reads a single-sample depth that a second depth prepass drew, and the
//!   check must fail it.
//! - Water (`water`, `water_min`): behind the box stands water, a blue surface of the transparent pass that fades where
//!   the scene depth it reads is less than half a metre behind it (`shaders/depthresolve_water.glsl`), and a black
//!   seabed 2.5 m behind the water. The water reads the resolve of the depth it tests against. Resolved to the farthest
//!   sample, a pixel the box covers in part sees the seabed behind the water, and its uncovered part is blue: no
//!   fringe around the box. The `water_min` run resolves to the nearest sample, which puts the box behind the water
//!   on those pixels and fades the water to the black seabed, and the check must fail it.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;

const shot_png = "zig-out/depthresolve.png";
const min_edges = 100;

pub const Check = struct {
    water: bool = false,
    shot_at: u32 = 0,
    failed: bool = false,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.water = std.mem.startsWith(u8, run, "water");
    }

    pub fn ready(self: *Check, world: *ecs.World) void {
        if (self.water) return;
        for ([_][]const u8{ "water", "seabed" }) |name| world.get(render3d.Mesh3D, common.byName(world, name).?).?.visible = false;
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 10 or frames < 4) return null;
        if (self.shot_at == 0) {
            self.shot_at = frames;
            gx.requestScreenshot(shot_png);
        } else if (frames == self.shot_at + 8) return self.evaluate(gx);
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const img = gfx.readImageFile(shot_png) orelse {
            self.fail("cannot read {s}", .{shot_png});
            return 1;
        };
        defer img.deinit();
        const plan = &gx.graphHost().?.plan;
        var nearest = false;
        for (plan.steps) |st| if (st.data == .scene3d) if (st.data.scene3d.depth_resolve) |mode| {
            nearest = mode == .min;
        };
        var edges: u32 = 0;
        var wrong_edges: u32 = 0;
        var wrong_inside: u32 = 0;
        var wrong_outside: u32 = 0;
        for (0..img.h) |y| for (0..img.w) |x| {
            const p = img.px[(y * img.w + x) * 4 ..][0..4];
            const is_box_depth = p[2] > 127;
            const blue = p[2] > 230;
            if (p[0] > 242) {
                if (!self.water and !is_box_depth) wrong_inside += 1;
            } else if (p[0] < 13) {
                const wrong = if (self.water) !blue else is_box_depth;
                if (wrong) wrong_outside += 1;
            } else {
                edges += 1;
                const wrong = if (self.water) !blue else is_box_depth != nearest;
                if (wrong) wrong_edges += 1;
            }
        };
        log.debug("checks3d: depthresolve: {s}, {s}: {d} edge pixels, {d} wrong; {d} inside and {d} outside wrong\n", .{ if (self.water) "water" else "depth", if (nearest) "nearest" else "farthest", edges, wrong_edges, wrong_inside, wrong_outside });
        if (edges < min_edges) self.fail("{d} pixels the box covers in part, wanted {d}: the colour is not multisampled", .{ edges, min_edges });
        if (self.water) {
            if (wrong_edges > 0) self.fail("{d} of {d} pixels the box covers in part show no water where the box leaves them, wanted 0: the water fades into a fringe around the box", .{ wrong_edges, edges });
            if (wrong_outside > 0) self.fail("{d} pixels outside the box show no water, wanted 0", .{wrong_outside});
        } else {
            if (wrong_edges > 0) self.fail("{d} of {d} pixels the box covers in part read the depth of the {s}, wanted 0: the depth beside the resolved colour leaves a fringe", .{ wrong_edges, edges, if (nearest) "background" else "box" });
            if (wrong_inside > 0) self.fail("{d} pixels inside the box read the far plane, wanted 0", .{wrong_inside});
            if (wrong_outside > 0) self.fail("{d} pixels outside the box read a depth nearer than the far plane, wanted 0", .{wrong_outside});
        }
        return if (self.failed) 1 else 0;
    }
};
