//! Rendered check of materials on the engine's own meshes (`checks3d --check=material`, needs a window and a GPU).
//! `scenes/material.scene` is a row of `builtin:cube`s under a sun that lights their tops and not their
//! fronts, in a sky of one colour above and blue below. Every cube has a material, except the bare one.
//!
//! - Metal: a metallic 1, roughness 0.1 cube shows the colour of the sky on its top and has no diffuse
//!   term, so the colour follows the sky and the white sun does not show in it.
//! - Matte: a metallic 0, roughness 1 cube shows the sun, whatever the sky; a roughness 1 metal cube is
//!   blurred by the ground below the horizon and does not show the sky's colour as clearly as a smooth one.
//! - Emission: the matte cube with an emissive colour is brighter than the matte cube on its front, which
//!   the sun does not reach, and has the colour of the emission.
//! - Bare: a cube without a material looks as a builtin cube always did (reference pixels), and as a
//!   material with the old factors does.
//! The thresholds are about colour shares and ratios, so they hold across the tonemap and the backends.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const red_png = "zig-out/material_red.png";
const green_png = "zig-out/material_green.png";

const Cube = enum(usize) { metal, metal_rough, matte, glow, bare, grey };
const cube_x = [_]f32{ -5, -3, -1, 1, 3, 5 };
const cube_size: f32 = 1.4;

const Face = enum { top, front };

/// The pixels (0..255) of a cube without a material, per face and sky (red, green), taken on Metal.
const reference = [2][2][3]f32{
    .{ .{ 211, 144, 143 }, .{ 143, 209, 140 } },
    .{ .{ 172, 0, 80 }, .{ 0, 168, 75 } },
};
const reference_tolerance: f32 = 4;

fn facePoint(c: Cube, face: Face) Vec3 {
    const x = cube_x[@backingInt(c)];
    return switch (face) {
        .top => Vec3.v(x, cube_size, 0),
        .front => Vec3.v(x, cube_size * 0.5, cube_size * 0.5),
    };
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => setSky(world, .{ 1, 0, 0 }),
            8 => gx.requestScreenshot(red_png),
            12 => setSky(world, .{ 0, 1, 0 }),
            20 => gx.requestScreenshot(green_png),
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
        const red = gfx.readImageFile(red_png) orelse return self.unreadable();
        defer red.deinit();
        const green = gfx.readImageFile(green_png) orelse return self.unreadable();
        defer green.deinit();
        if (red.w != green.w or red.h != green.h) {
            self.fail("the two shots differ in size", .{});
            return 1;
        }
        const vp = gx.r3d.frame.vp;
        var px: [6][2][2][3]f32 = undefined;
        for (std.enums.values(Cube)) |c| {
            for (std.enums.values(Face)) |f| {
                const at = pixelOf(vp, facePoint(c, f), red);
                px[@backingInt(c)][@backingInt(f)] = .{ rgb(red, at), rgb(green, at) };
                const v = px[@backingInt(c)][@backingInt(f)];
                log.debug("checks3d: material check: {s} {s}: red sky {d:.0},{d:.0},{d:.0} green sky {d:.0},{d:.0},{d:.0}\n", .{ @tagName(c), @tagName(f), v[0][0], v[0][1], v[0][2], v[1][0], v[1][1], v[1][2] });
            }
        }
        const metal = px[@backingInt(Cube.metal)][@backingInt(Face.top)];
        const rough = px[@backingInt(Cube.metal_rough)][@backingInt(Face.top)];
        const matte = px[@backingInt(Cube.matte)][@backingInt(Face.top)];

        // Smooth metal: the colour of the sky, whichever it is, and none of the sun's white.
        if (!(metal[0][0] > 60 and chroma(metal[0], 0) > 0.9)) self.fail("the smooth metal cube is not the red of the sky (red share {d:.2})", .{chroma(metal[0], 0)});
        if (!(metal[1][1] > 60 and chroma(metal[1], 1) > 0.7)) self.fail("the smooth metal cube does not turn green with the sky (green share {d:.2})", .{chroma(metal[1], 1)});
        // Matte: the sun's white shows in it under either sky.
        if (chroma(matte[0], 0) > 0.5) self.fail("the matte cube is as red as the sky (red share {d:.2})", .{chroma(matte[0], 0)});
        if (chroma(matte[1], 1) > 0.5) self.fail("the matte cube is as green as the sky (green share {d:.2})", .{chroma(matte[1], 1)});
        // Roughness 1: the sky is blurred, the ground below the horizon and the sun's light show in it.
        if (chroma(rough[0], 0) > 0.6) self.fail("the rough metal cube is still the red of the sky (red share {d:.2})", .{chroma(rough[0], 0)});
        if (chroma(rough[1], 1) > 0.6) self.fail("the rough metal cube is still the green of the sky (green share {d:.2})", .{chroma(rough[1], 1)});
        // Emission: the front of the cube, where the sun does not reach, is brighter than the matte one's and orange.
        const glow_front = px[@backingInt(Cube.glow)][@backingInt(Face.front)][0];
        const matte_front = px[@backingInt(Cube.matte)][@backingInt(Face.front)][0];
        const glow_ratio = luma(glow_front) / @max(luma(matte_front), 1);
        if (glow_ratio < 2.5) self.fail("the emissive cube is {d:.2}x as bright as the matte one on its front, wanted 2.5x", .{glow_ratio});
        if (!(glow_front[1] > matte_front[1] + 100)) self.fail("the emissive cube shows no emitted green on its front ({d:.0} against {d:.0})", .{ glow_front[1], matte_front[1] });
        // Bare: the grey of a builtin cube, as it was, and as a material with those factors makes it.
        for (std.enums.values(Face)) |f| for (0..2) |sky| {
            const v = px[@backingInt(Cube.bare)][@backingInt(f)][sky];
            const want = reference[@backingInt(f)][sky];
            const with_material = px[@backingInt(Cube.grey)][@backingInt(f)][sky];
            for (0..3) |c| {
                if (@abs(v[c] - want[c]) > reference_tolerance) self.fail("the bare cube's {s} is {d:.0},{d:.0},{d:.0} under sky {d}, the reference is {d:.0},{d:.0},{d:.0}", .{ @tagName(f), v[0], v[1], v[2], sky, want[0], want[1], want[2] });
                if (@abs(v[c] - with_material[c]) > 3) self.fail("the bare cube's {s} is {d:.0},{d:.0},{d:.0} under sky {d}, with its factors as a material {d:.0},{d:.0},{d:.0}", .{ @tagName(f), v[0], v[1], v[2], sky, with_material[0], with_material[1], with_material[2] });
            }
        };
        if (!self.failed) log.debug("checks3d: material check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read {s} and {s} (a screenshot needs Metal, or a GL build)", .{ red_png, green_png });
        return 1;
    }
};

/// A sky of one colour (given in linear light, stored as sRGB) above the horizon, the ground below it as the scene has it.
fn setSky(world: *ecs.World, colour: [3]f32) void {
    const ent = common.byName(world, "environment") orelse return;
    const env = world.get(render3d.Environment, ent) orelse return;
    const col = e.math.Color.fromLinear(colour[0], colour[1], colour[2]);
    env.zenith = col;
    env.horizon = col;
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

fn luma(c: [3]f32) f32 {
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

/// The share of channel `ch` in the colour.
fn chroma(c: [3]f32, ch: usize) f32 {
    return c[ch] / @max(c[0] + c[1] + c[2], 1e-3);
}
