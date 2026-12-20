//! Rendered check of the colour model (`--sky-check`, needs a window and a GPU). Every `Color` is sRGB
//! as written; the renderer lights with `toLinear()` of it. `hero3d_sky.zon` copies the HDR target to
//! the window with no tonemap and no sRGB encode, so a shot holds the radiance the shaders wrote, in
//! 8 bits, and `checks/sky.scene` is a white matte floor (albedo 1, roughness 1, metallic 0) seen from
//! straight above.
//!
//! - Sky: under a sky of one colour C and nothing else, the floor's radiance is toLinear(C) in every
//!   channel, for two colours. A sky that is not converted gives much more (for 6e8bb3 2.8x in red).
//! - Lights: with a black sky, a sun at N.L = 0.8, a point light and a spot light two metres above the
//!   floor each give toLinear(colour) * intensity * N.L / pi, with the colour written as sRGB.
//!
//! All within 5 %. Bytes hold 1/255 steps, so the colours are bright enough for that step to be
//! about 1 %.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const r3d = e.r3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const Color = e.math.Color;

pub const scene_text: [:0]const u8 = @embedFile("checks/sky.scene");

const dir = "zig-out/";
const tolerance = 0.05;

const Shot = enum { sky_a, sky_b, sun, point, spot };

fn path(s: Shot) [:0]const u8 {
    return switch (s) {
        .sky_a => dir ++ "sky_a.png",
        .sky_b => dir ++ "sky_b.png",
        .sun => dir ++ "sky_sun.png",
        .point => dir ++ "sky_point.png",
        .spot => dir ++ "sky_spot.png",
    };
}

const sky_a = Color.hex("6e8bb3");
const sky_b = Color.hex("b8c8e8");
const light_colour = Color.hex("ffe6c8");
/// N.L of the sun on the floor; the lamps stand 2 m above the point that is measured.
const sun_n_l: f32 = 0.8;
/// The scene's intensities make every light give 0.8 times its linear colour on the floor: the sun by
/// intensity pi at N.L 0.8, the lamps by 4 pi * 0.8 at 2 m.
const light_gain: f32 = 0.8;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    /// Call once per rendered frame after `r3d.beginFrame`. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => setSky(sim, sky_a),
            10 => gfx.requestScreenshot(path(.sky_a)),
            12 => setSky(sim, sky_b),
            22 => gfx.requestScreenshot(path(.sky_b)),
            24 => {
                setSky(sim, Color.black);
                light(sim, "sun", true);
            },
            34 => gfx.requestScreenshot(path(.sun)),
            36 => {
                light(sim, "sun", false);
                light(sim, "point", true);
            },
            46 => gfx.requestScreenshot(path(.point)),
            48 => {
                light(sim, "point", false);
                light(sim, "spot", true);
            },
            58 => gfx.requestScreenshot(path(.spot)),
            70 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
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
        if (!self.failed) std.debug.print("hero3d: sky check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn compare(self: *Check, what: []const u8, shot: Shot, want: [3]f32) void {
        const img = gfx.readImageFile(path(shot)) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path(shot)});
            return;
        };
        defer img.deinit();
        const at = pixelOf(r3d.render.frame.vp, Vec3.zero, img);
        const got = radiance(img, at);
        std.debug.print("hero3d: sky check: {s}: floor radiance {d:.3} {d:.3} {d:.3}, wanted {d:.3} {d:.3} {d:.3} (ratio {d:.3} {d:.3} {d:.3})\n", .{
            what,          got[0],         got[1],         got[2],
            want[0],       want[1],        want[2],        got[0] / want[0],
            got[1] / want[1], got[2] / want[2],
        });
        for (0..3) |c| {
            if (@abs(got[c] / want[c] - 1) > tolerance) self.fail("{s}: channel {d} is {d:.3}, wanted {d:.3} within {d:.0} %", .{ what, c, got[c], want[c], tolerance * 100 });
        }
    }
};

fn setSky(sim: *game.Sim, col: Color) void {
    const ent = game.byName(&sim.world, "environment") orelse return;
    const env = sim.world.get(r3d.Environment, ent) orelse return;
    env.zenith = col;
    env.horizon = col;
    env.ground = col;
}

/// Turns the light `name` on or off. A lit one gets the check's colour and, for the sun, a direction that
/// makes N.L on the floor `sun_n_l`.
fn light(sim: *game.Sim, name: []const u8, on: bool) void {
    const ent = game.byName(&sim.world, name) orelse return;
    if (sim.world.get(r3d.DirectionalLight, ent)) |l| {
        l.enabled = on;
        l.color = light_colour;
        const t = sim.world.get(e.transform.Transform3D, ent).?;
        const shine = Vec3.v(@sqrt(1 - sun_n_l * sun_n_l), -sun_n_l, 0);
        t.rot = m3.Quat.lookRotation(shine, Vec3.up);
    }
    if (sim.world.get(r3d.PointLight, ent)) |l| {
        l.enabled = on;
        l.color = light_colour;
    }
    if (sim.world.get(r3d.SpotLight, ent)) |l| {
        l.enabled = on;
        l.color = light_colour;
    }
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
