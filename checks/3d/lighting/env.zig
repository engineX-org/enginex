//! Rendered check of the environment (`checks3d --check=env`, needs a window and a GPU).
//! `scenes/env.scene` has a sky of pure colours (red zenith, black horizon, blue ground), two thin
//! mirror plates and no lights. The check turns each plate so that it reflects straight up or
//! straight down, takes a screenshot with the `Environment` on and one with it off, and compares
//! pixels: a plate that reflects the zenith is red with the environment and not without, one that
//! reflects the ground is blue, the up-facing floor takes the red of the sky as ambient light, and the
//! top of the picture shows the sky instead of the clear colour. The thresholds are about colour
//! (which channel dominates), so they hold across the tonemap and the backends.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const on_png = "zig-out/env_on.png";
const off_png = "zig-out/env_off.png";

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => {
                aim(world, "mirror up", Vec3.up);
                aim(world, "mirror down", Vec3.up.neg());
                setEnabled(.{ .world = world, .on = true });
            },
            8 => gx.requestScreenshot(on_png),
            12 => setEnabled(.{ .world = world, .on = false }),
            20 => gx.requestScreenshot(off_png),
            30 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const on = gfx.readImageFile(on_png) orelse return self.unreadable();
        defer on.deinit();
        const off = gfx.readImageFile(off_png) orelse return self.unreadable();
        defer off.deinit();
        if (on.w != off.w or on.h != off.h) {
            self.fail("the two shots differ in size", .{});
            return 1;
        }
        const vp = gx.r3d.frame.vp;
        const up_at = pixelOf(vp, Vec3.v(1.6, 1.3, 2), on);
        const down_at = pixelOf(vp, Vec3.v(4.4, 1.3, 2), on);
        // The floor in front of the hero, and the top row of the picture.
        const floor_at = pixelOf(vp, Vec3.v(3, 0, 6), on);
        const sky_at = [2]i32{ @intCast(on.w / 2), 8 };

        const up_on = rgb(on, up_at);
        const up_off = rgb(off, up_at);
        const down_on = rgb(on, down_at);
        const down_off = rgb(off, down_at);
        const floor_on = rgb(on, floor_at);
        const floor_off = rgb(off, floor_at);
        const sky_on = rgb(on, sky_at);
        const sky_off = rgb(off, sky_at);
        log.debug("checks3d: env check: plate facing the zenith on {d:.0},{d:.0},{d:.0} off {d:.0},{d:.0},{d:.0}\n", .{ up_on[0], up_on[1], up_on[2], up_off[0], up_off[1], up_off[2] });
        log.debug("checks3d: env check: plate facing the ground on {d:.0},{d:.0},{d:.0} off {d:.0},{d:.0},{d:.0}\n", .{ down_on[0], down_on[1], down_on[2], down_off[0], down_off[1], down_off[2] });
        log.debug("checks3d: env check: floor on {d:.0},{d:.0},{d:.0} off {d:.0},{d:.0},{d:.0}\n", .{ floor_on[0], floor_on[1], floor_on[2], floor_off[0], floor_off[1], floor_off[2] });
        log.debug("checks3d: env check: sky on {d:.0},{d:.0},{d:.0} off {d:.0},{d:.0},{d:.0}\n", .{ sky_on[0], sky_on[1], sky_on[2], sky_off[0], sky_off[1], sky_off[2] });

        // A smooth metal plate shows the sky colour it faces, and not without the environment.
        if (!(up_on[0] > 80 and up_on[0] > 2 * (up_on[1] + up_on[2]))) self.fail("the plate that faces the zenith is not red with the environment on", .{});
        if (up_off[0] > 2 * (up_off[1] + up_off[2]) and up_off[0] > 80) self.fail("the plate that faces the zenith is red with the environment off", .{});
        if (!(down_on[2] > 80 and down_on[2] > 2 * (down_on[0] + down_on[1]))) self.fail("the plate that faces the ground is not blue with the environment on", .{});
        if (down_off[2] > 2 * (down_off[0] + down_off[1])) self.fail("the plate that faces the ground is blue with the environment off", .{});
        // A matte floor facing up takes the red of the sky as ambient light.
        if (chroma(floor_on, 0) < 0.5) self.fail("the floor is not tinted red by the sky ambient light (red share {d:.2})", .{chroma(floor_on, 0)});
        if (chroma(floor_off, 0) > 0.4) self.fail("the floor is red with the environment off (red share {d:.2})", .{chroma(floor_off, 0)});
        // The sky replaces the clear colour.
        if (!(sky_on[0] > 100 and sky_on[0] > 2 * (sky_on[1] + sky_on[2]))) self.fail("the top of the picture does not show the red sky", .{});
        if (sky_off[0] > 2 * (sky_off[1] + sky_off[2])) self.fail("the top of the picture is red with the environment off", .{});
        if (!self.failed) log.debug("checks3d: env check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read {s} and {s} (a screenshot needs Metal, or a GL build)", .{ on_png, off_png });
        return 1;
    }
};

/// Turns the plate `name` so that a camera at the view position sees `dir` in it.
fn aim(world: *ecs.World, name: []const u8, dir: Vec3) void {
    const ent = common.byName(world, name) orelse return;
    const t = world.get(e.transform.Transform3D, ent).?;
    const to_eye = gfx.Gfx.of(world).?.r3d.frame.view.pos.sub(t.pos).normalized();
    const normal = to_eye.add(dir).normalized();
    t.rot = m3.Quat.lookRotation(normal.neg(), Vec3.up);
}

fn setEnabled(o: struct { world: *ecs.World, on: bool }) void {
    const ent = common.byName(o.world, "environment") orelse return;
    o.world.get(render3d.Environment, ent).?.enabled = o.on;
}

fn pixelOf(vp: m3.Mat4, at: Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

/// Mean colour (0..255) of the 9 x 9 pixels around `at`.
fn rgb(img: gfx.Rgba, at: [2]i32) [3]f32 {
    var sum = [3]f32{ 0, 0, 0 };
    var n: f32 = 0;
    var j: i32 = -4;
    while (j <= 4) : (j += 1) {
        var i: i32 = -4;
        while (i <= 4) : (i += 1) {
            const xx = std.math.clamp(at[0] + i, 0, @as(i32, @intCast(img.w)) - 1);
            const yy = std.math.clamp(at[1] + j, 0, @as(i32, @intCast(img.h)) - 1);
            const o = (@as(usize, @intCast(yy)) * img.w + @as(usize, @intCast(xx))) * 4;
            for (0..3) |c| sum[c] += @floatFromInt(img.px[o + c]);
            n += 1;
        }
    }
    return .{ sum[0] / n, sum[1] / n, sum[2] / n };
}

/// The share of channel `ch` in the colour.
fn chroma(c: [3]f32, ch: usize) f32 {
    return c[ch] / @max(c[0] + c[1] + c[2], 1e-3);
}
