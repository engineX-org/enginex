//! Rendered check of the colour model (`checks3d --check=sky`, needs a window and a GPU). Every `Color` is sRGB
//! as written; the renderer lights with `toLinear()` of it. `radiance.zon` copies the HDR target to
//! the window with no tonemap and no sRGB encode, so a shot holds the radiance the shaders wrote, in
//! 8 bits, and `scenes/sky.scene` is a white matte floor (albedo 1, roughness 1, metallic 0) seen from
//! straight above.
//!
//! - Sky: under a sky of one colour C and nothing else, the floor's radiance is toLinear(C) in every
//!   channel, for two colours. A sky that is not converted gives much more (for 6e8bb3 2.8x in red).
//! - Lights: with a black sky, a sun at N.L = 0.8, a point light and a spot light two metres above the
//!   floor each give toLinear(colour) * intensity * N.L / pi, with the colour written as sRGB.
//!
//! - Gradient: a procedural sky with a sky curve and a ground curve (a different colour at the horizon of
//!   the ground), a white floor seen from above and a white wall seen face on. Each radiance is the
//!   cosine weighted integral of the gradient over the sphere around the surface's normal, computed
//!   here numerically from the gradient's formula, which this file writes out on its own (so a change
//!   to the engine's sky function does not move the expected value). The floor sees the upper sky
//!   only; the wall sees both halves, so it needs the ground curve.
//!   The ambient light is 9 spherical harmonics coefficients, which blur a bright band at the horizon by
//!   a few percent, so the colours are chosen to keep that blur well inside the tolerance.
//!
//! All within 5 %. Bytes hold 1/255 steps, so the colours are bright enough for that step to be
//! about 1 %.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const Color = e.math.Color;

const dir = "zig-out/";
const tolerance = 0.05;

const Shot = enum { sky_a, sky_b, sun, point, spot, grad_floor, grad_wall };

fn path(s: Shot) [:0]const u8 {
    return switch (s) {
        .sky_a => dir ++ "sky_a.png",
        .sky_b => dir ++ "sky_b.png",
        .sun => dir ++ "sky_sun.png",
        .point => dir ++ "sky_point.png",
        .spot => dir ++ "sky_spot.png",
        .grad_floor => dir ++ "sky_grad_floor.png",
        .grad_wall => dir ++ "sky_grad_wall.png",
    };
}

const sky_a = Color.hex("6e8bb3");
const sky_b = Color.hex("b8c8e8");
const light_colour = Color.hex("ffe6c8");
/// The gradient sky of the last two shots: sRGB colours, and the curves as the exponent of the horizon
/// colour's share, `(1 - |y|)^exponent`, in the form the settings give (`curve = 1 / exponent`).
const grad_zenith = Color.hex("6e8bb3");
const grad_horizon = Color.hex("a0b4d0");
const grad_ground_horizon = Color.hex("a08868");
const grad_ground = Color.hex("302820");
const grad_sky_exponent: f64 = 4;
const grad_ground_exponent: f64 = 30;
/// N.L of the sun on the floor; the lamps stand 2 m above the point that is measured.
const sun_n_l: f32 = 0.8;
/// The scene's intensities make every light give 0.8 times its linear colour on the floor: the sun by
/// intensity pi at N.L 0.8, the lamps by 4 pi * 0.8 at 2 m.
const light_gain: f32 = 0.8;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The view projection of the camera in each position: the floor shots and the wall shot.
    vp_floor: m3.Mat4 = m3.Mat4.identity,
    vp_wall: m3.Mat4 = m3.Mat4.identity,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => {
                setSky(world, sky_a);
                self.vp_floor = render3d.render.frame.vp;
            },
            10 => gx.requestScreenshot(path(.sky_a)),
            12 => setSky(world, sky_b),
            22 => gx.requestScreenshot(path(.sky_b)),
            24 => {
                setSky(world, Color.black);
                light(.{ .world = world, .name = "sun", .on = true });
            },
            34 => gx.requestScreenshot(path(.sun)),
            36 => {
                light(.{ .world = world, .name = "sun", .on = false });
                light(.{ .world = world, .name = "point", .on = true });
            },
            46 => gx.requestScreenshot(path(.point)),
            48 => {
                light(.{ .world = world, .name = "point", .on = false });
                light(.{ .world = world, .name = "spot", .on = true });
            },
            58 => gx.requestScreenshot(path(.spot)),
            60 => {
                light(.{ .world = world, .name = "spot", .on = false });
                setGradient(world);
            },
            70 => gx.requestScreenshot(path(.grad_floor)),
            72 => setWallCamera(world),
            132 => {
                self.vp_wall = render3d.render.frame.vp;
                gx.requestScreenshot(path(.grad_wall));
            },
            146 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const lin_a = sky_a.toLinear();
        const lin_b = sky_b.toLinear();
        const lin_l = light_colour.toLinear();
        self.compare("sky 6e8bb3", .sky_a, .{ lin_a.r, lin_a.g, lin_a.b });
        self.compare("sky b8c8e8", .sky_b, .{ lin_b.r, lin_b.g, lin_b.b });
        const lights = [_]struct { name: []const u8, shot: Shot, k: f32 }{
            .{ .name = "sun", .shot = .sun, .k = light_gain },
            .{ .name = "point light", .shot = .point, .k = light_gain },
            .{ .name = "spot light", .shot = .spot, .k = light_gain },
        };
        for (lights) |l| self.compare(l.name, l.shot, .{ lin_l.r * l.k, lin_l.g * l.k, lin_l.b * l.k });
        self.compare("gradient floor", .grad_floor, gradientIrradiance(.{ 0, 1, 0 }));
        self.compareAt(.{ .what = "gradient wall", .shot = .grad_wall, .vp = self.vp_wall, .point = Vec3.v(0, 2, -19.9), .want = gradientIrradiance(.{ 0, 0, 1 }) });
        if (!self.failed) log.debug("checks3d: sky check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn compare(self: *Check, what: []const u8, shot: Shot, want: [3]f32) void {
        self.compareAt(.{ .what = what, .shot = shot, .vp = self.vp_floor, .point = Vec3.zero, .want = want });
    }

    fn compareAt(self: *Check, o: struct { what: []const u8, shot: Shot, vp: m3.Mat4, point: Vec3, want: [3]f32 }) void {
        const img = gfx.readImageFile(path(o.shot)) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path(o.shot)});
            return;
        };
        defer img.deinit();
        const at = pixelOf(o.vp, o.point, img);
        const got = radiance(img, at);
        log.debug("checks3d: sky check: {s}: floor radiance {d:.3} {d:.3} {d:.3}, wanted {d:.3} {d:.3} {d:.3} (ratio {d:.3} {d:.3} {d:.3})\n", .{
            o.what,             got[0],             got[1],    got[2],
            o.want[0],          o.want[1],          o.want[2], got[0] / o.want[0],
            got[1] / o.want[1], got[2] / o.want[2],
        });
        for (0..3) |c| {
            if (@abs(got[c] / o.want[c] - 1) > tolerance) self.fail("{s}: channel {d} is {d:.3}, wanted {d:.3} within {d:.0} %", .{ o.what, c, got[c], o.want[c], tolerance * 100 });
        }
    }
};

fn setSky(world: *ecs.World, col: Color) void {
    const ent = common.byName(world, "environment") orelse return;
    const env = world.get(render3d.Environment, ent) orelse return;
    env.zenith = col;
    env.horizon = col;
    env.ground = col;
}

/// Turns the light `name` on or off. A lit one gets the check's colour and, for the sun, a direction that
/// makes N.L on the floor `sun_n_l`.
fn light(o: struct { world: *ecs.World, name: []const u8, on: bool }) void {
    const ent = common.byName(o.world, o.name) orelse return;
    if (o.world.get(render3d.DirectionalLight3D, ent)) |l| {
        l.enabled = o.on;
        l.color = light_colour;
        const t = o.world.get(e.transform.Transform3D, ent).?;
        const shine = Vec3.v(@sqrt(1 - sun_n_l * sun_n_l), -sun_n_l, 0);
        t.rot = m3.Quat.lookRotation(shine, Vec3.up);
    }
    if (o.world.get(render3d.PointLight3D, ent)) |l| {
        l.enabled = o.on;
        l.color = light_colour;
    }
    if (o.world.get(render3d.SpotLight3D, ent)) |l| {
        l.enabled = o.on;
        l.color = light_colour;
    }
}

fn setGradient(world: *ecs.World) void {
    const ent = common.byName(world, "environment") orelse return;
    const env = world.get(render3d.Environment, ent) orelse return;
    env.zenith = grad_zenith;
    env.horizon = grad_horizon;
    env.ground = grad_ground;
    env.curve = @floatCast(1 / grad_sky_exponent);
    env.ground_follow_horizon = false;
    env.ground_horizon = grad_ground_horizon;
    env.ground_curve = @floatCast(1 / grad_ground_exponent);
}

/// Moves the top camera to face the wall from 10 m away.
fn setWallCamera(world: *ecs.World) void {
    const ent = common.byName(world, "top camera") orelse return;
    const t = world.get(e.transform.Transform3D, ent) orelse return;
    t.pos = Vec3.v(0, 2, -10);
    t.rot = m3.Quat.identity;
}

/// Radiance of the gradient at height `y_in` (the sine of the elevation), in linear light, from its own
/// formula: the sky above the horizon runs from the horizon to the zenith colour and the ground below
/// from its horizon colour to its bottom colour, the near colour's share falling as `(1 - |y|)^exponent`.
fn gradientRadiance(y_in: f64) [3]f64 {
    const y = std.math.clamp(y_in, -1, 1);
    const up = y >= 0;
    const near = if (up) grad_horizon.toLinear() else grad_ground_horizon.toLinear();
    const far = if (up) grad_zenith.toLinear() else grad_ground.toLinear();
    const exponent: f64 = if (up) grad_sky_exponent else grad_ground_exponent;
    const w = std.math.pow(f64, 1 - @abs(y), exponent);
    return .{
        near.r * w + far.r * (1 - w),
        near.g * w + far.g * (1 - w),
        near.b * w + far.b * (1 - w),
    };
}

/// The radiance a white matte surface with unit normal `n` (albedo 1) gives back under the gradient:
/// the integral of the sky radiance times the cosine over the sphere, divided by pi. Midpoint rule on
/// 2000 x 720 cells of polar angle (from +Y) and azimuth.
fn gradientIrradiance(n: [3]f64) [3]f32 {
    const steps_t: f64 = 2000;
    const steps_p: f64 = 720;
    var sum = [3]f64{ 0, 0, 0 };
    for (0..2000) |i| {
        const th = (@as(f64, @floatFromInt(i)) + 0.5) / steps_t * std.math.pi;
        const y = @cos(th);
        const l = gradientRadiance(y);
        for (0..720) |j| {
            const ph = (@as(f64, @floatFromInt(j)) + 0.5) / steps_p * 2 * std.math.pi;
            const cosine = @sin(th) * @cos(ph) * n[0] + y * n[1] + @sin(th) * @sin(ph) * n[2];
            if (cosine <= 0) continue;
            const dw = @sin(th) * (std.math.pi / steps_t) * (2 * std.math.pi / steps_p);
            for (0..3) |c| sum[c] += l[c] * cosine * dw;
        }
    }
    return .{ @floatCast(sum[0] / std.math.pi), @floatCast(sum[1] / std.math.pi), @floatCast(sum[2] / std.math.pi) };
}

fn pixelOf(vp: m3.Mat4, at: Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

/// Mean radiance (0 to 1) of the 9 x 9 pixels around `at`: the window holds linear values.
fn radiance(img: gfx.Rgba, at: [2]i32) [3]f32 {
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
    return .{ sum[0] / n / 255, sum[1] / n / 255, sum[2] / n / 255 };
}
