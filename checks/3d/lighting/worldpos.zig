//! Rendered check of the camera fields of a material (`checks3d --check=worldpos`, needs a window and a GPU).
//! `scenes/worldpos.scene` is a 1 m box on a floor whose top is at y = 0. `worldpos.zon` draws only their depth, and a
//! fullscreen pass with `materials/worldpos.material`, on the checks3d program `shaders/worldpos.glsl`, turns each depth
//! texel back into a world position with `sys_inv_view_proj` and writes it as a colour.
//!
//! - Position: the colours at points of the floor and of the top of the box decode to those points.
//! - Camera: with `mode` set to 1 through its handle, the colours give each point's distance to `sys_camera_pos`, its
//!   depth along the view of `sys_view`, and the height of `sys_sun_dir`, as the frame has them.
//! - Matrix: with the `mat4` parameter `shift` set to a translation through its handle, the decoded points move by it.
//! The material's `vec4 scales[2]` scales every colour, so the array parameter reaches the shader too.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const ecs = e.ecs;
const gfx = e.gfx;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const position_png = "zig-out/worldpos_position.png";
const camera_png = "zig-out/worldpos_camera.png";
const shifted_png = "zig-out/worldpos_shifted.png";

const points = [_]Vec3{ Vec3.v(2, 0, 1.5), Vec3.v(-2.5, 0, -1), Vec3.v(1.5, 0, -2.5), Vec3.v(0, 1, 0) };
const shift = Vec3.v(2, 0, 0);

const position_metres_per_colour = 10.0;
const distance_metres_per_colour = 20.0;
const sun_height_per_colour = 2.0;

const colour_step = 1.0 / 255.0;
const pixel_slack_metres = 0.05;
const position_tolerance = 2 * colour_step * position_metres_per_colour + pixel_slack_metres;
const distance_tolerance = 2 * colour_step * distance_metres_per_colour + pixel_slack_metres;
const sun_tolerance = 3 * colour_step * sun_height_per_colour;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    mode: gfx.Gfx.Uniform = undefined,
    shift: gfx.Gfx.Uniform = undefined,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 20 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            self.mode = gx.uniform("worldpos.mode") catch |err| return self.failNow("no uniform worldpos.mode: {s}", .{@errorName(err)});
            self.shift = gx.uniform("worldpos.shift") catch |err| return self.failNow("no uniform worldpos.shift: {s}", .{@errorName(err)});
        }
        switch (frames - self.t0) {
            4 => gx.requestScreenshot(position_png),
            8 => gx.setUniform(self.mode, 1) catch |err| return self.failNow("cannot set worldpos.mode: {s}", .{@errorName(err)}),
            12 => gx.requestScreenshot(camera_png),
            16 => {
                gx.setUniform(self.mode, 0) catch |err| return self.failNow("cannot set worldpos.mode: {s}", .{@errorName(err)});
                gx.setUniform(self.shift, m3.Mat4.translation(shift)) catch |err| return self.failNow("cannot set worldpos.shift: {s}", .{@errorName(err)});
            },
            20 => gx.requestScreenshot(shifted_png),
            28 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn failNow(self: *Check, comptime fmt: []const u8, args: anytype) u8 {
        self.fail(fmt, args);
        return 1;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL worldpos: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const position = gfx.readImageFile(position_png) orelse return self.failNow("cannot read the shots", .{});
        defer position.deinit();
        const camera = gfx.readImageFile(camera_png) orelse return self.failNow("cannot read the shots", .{});
        defer camera.deinit();
        const shifted = gfx.readImageFile(shifted_png) orelse return self.failNow("cannot read the shots", .{});
        defer shifted.deinit();

        var back: [16]f32 = undefined;
        const got = gx.getUniform(self.shift, &back) catch |err| return self.failNow("cannot read worldpos.shift back: {s}", .{@errorName(err)});
        if (!std.mem.eql(f32, got, &m3.Mat4.translation(shift).m)) self.fail("worldpos.shift reads back as {any}", .{got});

        const fr = &gx.r3d.frame;
        const sun = fr.sun orelse return self.failNow("the frame has no sun", .{});
        for (points) |pt| {
            const at = pixelOf(fr.vp, pt, position);
            const pos = decodePosition(texel(position, at));
            log.debug("checks3d: worldpos: {any} at pixel {any} decodes to {any}\n", .{ pt, at, pos });
            if (pos.sub(pt).length() > position_tolerance) self.fail("the pixel of {any} decodes to {any}: the depth does not turn back into the world position", .{ pt, pos });

            const moved = decodePosition(texel(shifted, at));
            if (moved.sub(pt.add(shift)).length() > position_tolerance) self.fail("with the shift, the pixel of {any} decodes to {any}, wanted {any}: the mat4 parameter does not reach the shader", .{ pt, moved, pt.add(shift) });

            const c = texel(camera, at);
            const dist = c[0] * distance_metres_per_colour;
            const want_dist = pt.sub(fr.view.pos).length();
            if (@abs(dist - want_dist) > distance_tolerance) self.fail("the pixel of {any} is {d:.2} m from sys_camera_pos, wanted {d:.2} m", .{ pt, dist, want_dist });
            const depth = c[1] * distance_metres_per_colour;
            const want_depth = -fr.view_m.transform4(pt).z;
            if (@abs(depth - want_depth) > distance_tolerance) self.fail("the pixel of {any} is {d:.2} m deep along sys_view, wanted {d:.2} m", .{ pt, depth, want_depth });
            const sun_y = (c[2] - 0.5) * sun_height_per_colour;
            if (@abs(sun_y - sun.to_sun.y) > sun_tolerance) self.fail("sys_sun_dir has the height {d:.3}, wanted {d:.3}", .{ sun_y, sun.to_sun.y });
        }
        return if (self.failed) 1 else 0;
    }
};

fn decodePosition(c: [3]f32) Vec3 {
    return Vec3.v((c[0] - 0.5) * position_metres_per_colour, (c[1] - 0.5) * position_metres_per_colour, (c[2] - 0.5) * position_metres_per_colour);
}

fn pixelOf(vp: m3.Mat4, at: Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

fn texel(img: gfx.Rgba, at: [2]i32) [3]f32 {
    const x: usize = @intCast(std.math.clamp(at[0], 0, @as(i32, @intCast(img.w)) - 1));
    const y: usize = @intCast(std.math.clamp(at[1], 0, @as(i32, @intCast(img.h)) - 1));
    const p = img.px[(y * img.w + x) * 4 ..][0..3];
    return .{ @as(f32, @floatFromInt(p[0])) / 255, @as(f32, @floatFromInt(p[1])) / 255, @as(f32, @floatFromInt(p[2])) / 255 };
}
