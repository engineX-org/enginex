//! Rendered check of `Line3D` (`checks3d --check=line3d`, needs a window and a GPU). `scenes/line3d.scene` has
//! a green line across the view 8 m from the camera, with a wall standing in front of its middle, and a wide
//! green line 38 m away. The sun shines from behind the camera, so the near line's shadow falls on the ground
//! behind it. The check takes four shots: as the scene is, with the sun off, with the near line casting no
//! shadow, and with fog on.
//!
//! - Depth: the near line is green beside the wall and the wall's grey where the wall stands in front of it.
//! - Light: the near line is darker with the sun off.
//! - Shadow: the ground behind the near line is darker while the line casts a shadow.
//! - Fog: the far line takes the fog's orange; the near line, inside the fog's start distance, does not.
//!
//! The `motion` run adds temporal antialiasing and the velocity view. The near line's points rise every frame
//! while its entity stays where it is, then stop. The line must show upward motion while its points rise,
//! which only the motion of its vertices gives, and none once they have stopped.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const base_png = "zig-out/line3d_base.png";
const dark_png = "zig-out/line3d_dark.png";
const unshadowed_png = "zig-out/line3d_unshadowed.png";
const fog_png = "zig-out/line3d_fog.png";
const rising_png = "zig-out/line3d_rising.png";
const stopped_png = "zig-out/line3d_stopped.png";

const rise_per_frame: f32 = 0.05;
const rise_frames = 20;

const near_beside_wall = Vec3.v(-2.5, 1.45, 0);
const near_behind_wall = Vec3.v(0, 1.4, 0);
const far = Vec3.v(-6, 3, -30);

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    motion: bool = false,
    points: [3]Vec3 = undefined,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.motion = std.mem.eql(u8, run, "motion");
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        if (self.motion) return self.stepMotion(world, frames - self.t0);
        switch (frames - self.t0) {
            8 => gx.requestScreenshot(base_png),
            10 => sun(world).intensity = 0,
            18 => gx.requestScreenshot(dark_png),
            20 => {
                sun(world).intensity = 2;
                nearLine(world).cast_shadows = false;
            },
            28 => gx.requestScreenshot(unshadowed_png),
            30 => {
                nearLine(world).cast_shadows = true;
                const env_ent = common.byName(world, "environment").?;
                world.get(render3d.Environment, env_ent).?.fog = true;
            },
            38 => gx.requestScreenshot(fog_png),
            44 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn stepMotion(self: *Check, world: *ecs.World, k: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (k == 0) {
            common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true });
            @memcpy(&self.points, nearLine(world).points[0..3]);
            nearLine(world).points = &self.points;
        }
        if (k >= 1 and k <= rise_frames) {
            for (&self.points) |*p| p.y += rise_per_frame;
        }
        switch (k) {
            rise_frames - 4 => gx.requestScreenshot(rising_png),
            rise_frames + 8 => gx.requestScreenshot(stopped_png),
            rise_frames + 14 => return self.evaluateMotion(gx),
            else => {},
        }
        return null;
    }

    fn evaluateMotion(self: *Check, gx: *gfx.Gfx) u8 {
        const rising = gfx.readImageFile(rising_png) orelse return self.unreadable(rising_png);
        defer rising.deinit();
        const stopped = gfx.readImageFile(stopped_png) orelse return self.unreadable(stopped_png);
        defer stopped.deinit();
        const vp = gx.r3d.frame.vp;
        const up_then = common.mean(rising, common.pixelOf(vp, near_beside_wall.add(Vec3.v(0, rise_per_frame * (rise_frames - 4), 0)), rising))[1] - 127.5;
        const up_now = common.mean(stopped, common.pixelOf(vp, near_beside_wall.add(Vec3.v(0, rise_per_frame * rise_frames, 0)), stopped))[1] - 127.5;
        log.debug("checks3d: line3d check: upward motion of the near line in the velocity view: {d:.1} levels while its points rise, {d:.1} after they stop\n", .{ up_then, up_now });
        if (!(up_then > 10)) self.fail("the rising line shows {d:.1} levels of upward motion in the velocity view, wanted more than 10: its vertices have no motion", .{up_then});
        if (!(@abs(up_now) < 3)) self.fail("the line shows {d:.1} levels of motion after its points stopped, wanted less than 3", .{up_now});
        if (!self.failed) log.debug("checks3d: line3d check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check, name: []const u8) u8 {
        self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{name});
        return 1;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const shots = [_][:0]const u8{ base_png, dark_png, unshadowed_png, fog_png };
        var imgs: [4]gfx.Rgba = undefined;
        for (shots, &imgs, 0..) |name, *img, i| {
            img.* = gfx.readImageFile(name) orelse {
                for (imgs[0..i]) |done| done.deinit();
                return self.unreadable(name);
            };
        }
        defer for (imgs) |img| img.deinit();
        const base, const dark, const unshadowed, const fog = imgs;
        const vp = gx.r3d.frame.vp;

        const line = common.mean(base, common.pixelOf(vp, near_beside_wall, base));
        const wall = common.mean(base, common.pixelOf(vp, near_behind_wall, base));
        log.debug("checks3d: line3d check: the line beside the wall {d:.0},{d:.0},{d:.0}, behind it {d:.0},{d:.0},{d:.0}\n", .{ line[0], line[1], line[2], wall[0], wall[1], wall[2] });
        if (!(common.share(line, 1) > 0.55)) self.fail("the line beside the wall is not green (share {d:.2})", .{common.share(line, 1)});
        if (!(common.share(wall, 1) < 0.4)) self.fail("the line shows through the wall in front of it (green share {d:.2})", .{common.share(wall, 1)});

        const lit = common.luma(line) / @max(common.luma(common.mean(dark, common.pixelOf(vp, near_beside_wall, dark))), 1);
        log.debug("checks3d: line3d check: the sun makes the line {d:.2}x as bright\n", .{lit});
        if (!(lit > 1.5)) self.fail("the line is {d:.2}x as bright with the sun as without, wanted 1.5x", .{lit});

        const shade = groundShadowRatio(.{ .vp = vp, .shadowed = base, .unshadowed = unshadowed });
        log.debug("checks3d: line3d check: the line's shadow keeps {d:.2} of the light on the ground\n", .{shade});
        if (!(shade < 0.85)) self.fail("the line casts no shadow on the ground behind it (ratio {d:.2})", .{shade});

        const far_at = common.pixelOf(vp, far, base);
        const near_at = common.pixelOf(vp, near_beside_wall, base);
        const far_shift = orange(common.mean(fog, far_at)) - orange(common.mean(base, far_at));
        const near_shift = orange(common.mean(fog, near_at)) - orange(line);
        log.debug("checks3d: line3d check: fog moves the far line {d:.2} towards orange and the near line {d:.2}\n", .{ far_shift, near_shift });
        if (!(far_shift > 0.1)) self.fail("the far line did not take the fog colour (shift {d:.2})", .{far_shift});
        if (!(@abs(near_shift) < 0.03)) self.fail("the near line changed with fog on (shift {d:.2})", .{near_shift});
        if (!self.failed) log.debug("checks3d: line3d check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

fn groundShadowRatio(o: struct { vp: m3.Mat4, shadowed: gfx.Rgba, unshadowed: gfx.Rgba }) f32 {
    var shade: f32 = 1;
    for ([_]f32{ -1, -1.25, -1.5, -1.75, -2 }) |z| {
        const at = common.pixelOf(o.vp, Vec3.v(-2.5, 0, z), o.shadowed);
        shade = @min(shade, common.luma(common.mean(o.shadowed, at)) / @max(common.luma(common.mean(o.unshadowed, at)), 1));
    }
    return shade;
}

fn sun(world: *ecs.World) *render3d.DirectionalLight3D {
    return world.get(render3d.DirectionalLight3D, common.byName(world, "sun").?).?;
}

fn nearLine(world: *ecs.World) *render3d.Line3D {
    return world.get(render3d.Line3D, common.byName(world, "near line").?).?;
}

fn orange(c: [3]f32) f32 {
    return (c[0] - c[2]) / @max(c[0] + c[1] + c[2], 1e-3);
}
