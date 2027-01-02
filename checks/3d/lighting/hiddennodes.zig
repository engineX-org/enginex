//! Rendered check of `Mesh3D.hidden_nodes` (`checks3d --check=hiddennodes`, needs a window and a GPU, with SDFGI).
//!
//! - `checks/knight.glb` holds a sword and an axe in its right hand, and a shield and a glowing lantern in its left.
//!   The left knight shows them all. The right one hides `Axe` and `HandL`, so its shield and lantern go with the hand:
//!   in the first shot it has no green axe and no blue shield, and the wall by its left hand is darker than the wall
//!   by the left knight's lantern, whose light SDFGI bounces there.
//! - The right knight then shows every node again at run time: in the second shot it has its axe and shield, the wall
//!   by its lantern is brighter than while the lantern was hidden, and the camera pass has as many draws and the
//!   renderer as many pipelines as before. The shadow passes may draw more: the larger box of the shown knight can
//!   reach another cascade.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

const hidden_png = "zig-out/hiddennodes_hidden.png";
const shown_png = "zig-out/hiddennodes_shown.png";
const settle = 200;

const full_at = Vec3.v(-1.5, 0, 0);
const armed_at = Vec3.v(1.5, 0, 0);
const axe = Vec3.v(0.9, 1.25, 0.06);
const shield = Vec3.v(-0.55, 0.9, 0.19);
const by_lantern = Vec3.v(-0.9, 0.3, -0.59);

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    draws_before: u32 = 0,
    draws_after: u32 = 0,
    pipes: usize = 0,

    pub fn tick(self: *Check, world: *ecs.World, frames: u32, _: f32) void {
        if (self.t0 == 0) return;
        const batches: u32 = @intCast(gfx.Gfx.of(world).?.r3d.camera_opaque.batches.items.len);
        switch (frames - self.t0) {
            settle - 4 => self.draws_before = batches,
            2 * settle - 4 => self.draws_after = batches,
            else => {},
        }
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            settle => {
                gx.requestScreenshot(hidden_png);
                self.pipes = gx.r3d.pipes.items.len;
            },
            settle + 2 => {
                const ent = common.byName(world, "armed") orelse {
                    self.fail("the scene has no entity named armed", .{});
                    return 1;
                };
                world.get(render3d.Mesh3D, ent).?.hidden_nodes = &.{};
            },
            2 * settle => gx.requestScreenshot(shown_png),
            2 * settle + 4 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL hiddennodes: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const hidden = gfx.readImageFile(hidden_png) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{hidden_png});
            return 1;
        };
        defer hidden.deinit();
        const shown = gfx.readImageFile(shown_png) orelse {
            self.fail("cannot read {s}", .{shown_png});
            return 1;
        };
        defer shown.deinit();
        const vp = gx.r3d.frame.vp;
        const at = struct {
            fn colour(img: gfx.Rgba, m: e.math3d.Mat4, p: Vec3) [3]f32 {
                return common.mean(img, common.pixelOf(m, p, img));
            }
        };

        const Want = struct { img: gfx.Rgba, at: Vec3, ch: usize, there: bool, what: []const u8 };
        const wants = [_]Want{
            .{ .img = hidden, .at = full_at.add(axe), .ch = 1, .there = true, .what = "the left knight's axe is not green" },
            .{ .img = hidden, .at = full_at.add(shield), .ch = 2, .there = true, .what = "the left knight's shield is not blue" },
            .{ .img = hidden, .at = armed_at.add(axe), .ch = 1, .there = false, .what = "the right knight shows its hidden axe" },
            .{ .img = hidden, .at = armed_at.add(shield), .ch = 2, .there = false, .what = "the right knight shows the shield of its hidden hand" },
            .{ .img = shown, .at = armed_at.add(axe), .ch = 1, .there = true, .what = "the right knight's axe did not come back" },
            .{ .img = shown, .at = armed_at.add(shield), .ch = 2, .there = true, .what = "the right knight's shield did not come back" },
        };
        for (wants) |w| {
            const s = common.share(at.colour(w.img, vp, w.at), w.ch);
            if (w.there and !(s > 0.5)) self.fail("{s} (share {d:.2} of channel {d}, wanted above 0.5)", .{ w.what, s, w.ch });
            if (!w.there and !(s < 0.47)) self.fail("{s} (share {d:.2} of channel {d}, wanted below 0.47)", .{ w.what, s, w.ch });
        }

        const lit = common.luma(at.colour(hidden, vp, full_at.add(by_lantern)));
        const unlit = common.luma(at.colour(hidden, vp, armed_at.add(by_lantern)));
        const relit = common.luma(at.colour(shown, vp, armed_at.add(by_lantern)));
        log.debug("checks3d: hiddennodes: wall by the lantern {d:.1}, by the hidden one {d:.1}, {d:.1} once it shows\n", .{ lit, unlit, relit });
        if (!(lit > unlit + 6)) self.fail("the wall by the hidden lantern is {d:.1} against {d:.1} by the shown one: SDFGI still bounces the light of a hidden node", .{ unlit, lit });
        if (!(relit > unlit + 6)) self.fail("the wall by the lantern shown again is {d:.1}, {d:.1} while it was hidden: SDFGI did not bounce its light again", .{ relit, unlit });

        log.debug("checks3d: hiddennodes: {d} draws of the camera with the nodes hidden, {d} shown\n", .{ self.draws_before, self.draws_after });
        if (self.draws_after != self.draws_before) self.fail("{d} draws of the camera with the nodes hidden, {d} shown, wanted no change", .{ self.draws_before, self.draws_after });
        const pipes = gx.r3d.pipes.items.len;
        if (pipes != self.pipes) self.fail("{d} pipelines with the nodes hidden, {d} shown, wanted no change", .{ self.pipes, pipes });
        if (!self.failed) log.debug("checks3d: hiddennodes check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};
