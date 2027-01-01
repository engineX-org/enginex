//! Rendered check of a `Mesh3D.tint` in SDFGI (`checks3d --check=tintgi`, needs a window and a GPU).
//! `scenes/tintgi.scene` has a pale static wall in the sun, the floor before it lit by the light it bounces.
//!
//! - Bounce: the wall is shot white, then tinted red and shot again once SDFGI has baked it. The floor next to the
//!   wall turns redder by more than `min_near_shift` of red share, and by more than the floor far from the wall does:
//!   the light the wall bounces has its tint.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

const white_png = "zig-out/tintgi_white.png";
const red_png = "zig-out/tintgi_red.png";

const near_floor = Vec3.v(0, 0, -1.4);
const far_floor = Vec3.v(0, 0, 3);
const settle_frames = 150;
const min_near_shift: f32 = 0.012;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            settle_frames => gx.requestScreenshot(white_png),
            settle_frames + 2 => {
                const ent = common.byName(world, "wall") orelse {
                    self.fail("the scene has no entity named wall", .{});
                    return 1;
                };
                world.get(render3d.Mesh3D, ent).?.tint = .rgb(1, 0.1, 0.1);
            },
            2 * settle_frames => gx.requestScreenshot(red_png),
            2 * settle_frames + 4 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL tintgi: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const white = gfx.readImageFile(white_png) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{white_png});
            return 1;
        };
        defer white.deinit();
        const red = gfx.readImageFile(red_png) orelse {
            self.fail("cannot read {s}", .{red_png});
            return 1;
        };
        defer red.deinit();
        const vp = gx.r3d.frame.vp;
        var shift: [2]f32 = undefined;
        for ([_]Vec3{ near_floor, far_floor }, &shift) |p, *s| {
            const before = common.share(common.mean(white, common.pixelOf(vp, p, white)), 0);
            const after = common.share(common.mean(red, common.pixelOf(vp, p, red)), 0);
            s.* = after - before;
            log.debug("checks3d: tintgi: floor at z = {d}: red share {d:.3} under the white wall, {d:.3} under the red one\n", .{ p.z, before, after });
        }
        if (!(shift[0] > min_near_shift)) self.fail("the floor next to the red wall is redder by {d:.3} of red share, wanted more than {d:.3}: the bounce has no tint", .{ shift[0], min_near_shift });
        if (!(shift[0] > shift[1] + 0.5 * min_near_shift)) self.fail("the floor next to the wall turned redder by {d:.3}, the floor far from it by {d:.3}: the red does not come from the wall", .{ shift[0], shift[1] });
        if (!self.failed) log.debug("checks3d: tintgi check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};
