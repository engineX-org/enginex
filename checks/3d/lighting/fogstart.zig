//! Rendered check of the height of the fog density (`checks3d --check=fogstart`, needs a window and a GPU). Fog with a start
//! distance takes its height density where the fogged part of the ray begins, `start` metres along it. Like
//! `checks3d --check=sky` the shot holds linear radiance, `scenes/fogstart.scene` is a flat wall seen face on 100 m from a camera
//! at the fog's reference height, and the fog colour is black, so the radiance with the fog over the radiance without
//! it is `1 - amount`. The amount at the middle of the picture must match the optical depth integrated here from the
//! formula, within 2 %, for a ray 30 degrees up and one 30 degrees down, on the wall and on the sky behind it.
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
const tolerance = 0.02;
const fog_start: f32 = 40;
const falloff: f32 = 0.1;
const wall_dist: f64 = 100;
const far: f64 = 100.5;
const slope: f32 = 0.5;
const target_depth: f64 = 0.7;

const Shot = enum { wall_up_base, wall_up_fog, wall_down_base, wall_down_fog, sky_up_base, sky_up_fog, sky_down_base, sky_down_fog, zero_up, zero_down };

fn path(s: Shot) [:0]const u8 {
    return switch (s) {
        inline else => |t| dir ++ "fogstart_" ++ @tagName(t) ++ ".png",
    };
}

fn integral(dir_y: f64, start: f64, dist: f64) f64 {
    const k: f64 = falloff;
    if (k == 0 or dir_y == 0) return dist - start;
    return (@exp(-k * dir_y * start) - @exp(-k * dir_y * dist)) / (k * dir_y);
}

fn densityFor(dir_y: f64) f32 {
    return @floatCast(target_depth / integral(dir_y, fog_start, wall_dist));
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const n = frames - self.t0;
        const phase = n / 12;
        if (n % 12 == 0) self.setup(world, phase);
        if (n % 12 == 10 and phase < 10) gx.requestScreenshot(path(@fromBackingInt(@intCast(phase))));
        if (n == 12 * 10 + 4) return self.evaluate();
        return null;
    }

    fn setup(_: *Check, world: *ecs.World, phase: u32) void {
        const up = phase == 0 or phase == 1 or phase == 4 or phase == 5 or phase == 8;
        const dir_y: f32 = if (up) slope else -slope;
        const fwd = Vec3.v(0, dir_y, -@sqrt(1 - dir_y * dir_y));
        const on_wall = phase < 4 or phase >= 8;
        const cam = common.byName(world, "top camera") orelse return;
        const ct = world.get(e.transform.Transform3D, cam).?;
        ct.pos = Vec3.zero;
        ct.rot = m3.Quat.lookRotation(fwd, Vec3.up);
        const wall = common.byName(world, "wall") orelse return;
        const wt = world.get(e.transform.Transform3D, wall).?;
        wt.pos = if (on_wall) Vec3.v(fwd.x * 100, fwd.y * 100, fwd.z * 100) else Vec3.v(0, -5000, 0);
        wt.rot = ct.rot;
        const env = world.get(render3d.Environment, common.byName(world, "environment") orelse return) orelse return;
        const fog_on = phase == 1 or phase == 3 or phase == 5 or phase == 7 or phase >= 8;
        env.fog = fog_on;
        env.fog_color = Color.black;
        env.fog_density = densityFor(dir_y);
        env.fog_start = if (phase >= 8) 0 else fog_start;
        env.fog_height = 0;
        env.fog_height_falloff = falloff;
        env.fog_sky_affect = 1;
        env.fog_sun_scatter = 0;
        env.fog_follow_sky = false;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        self.compare(.{ .what = "wall, ray up", .base = .wall_up_base, .fogged = .wall_up_fog, .dir_y = slope, .dist = wall_dist });
        self.compare(.{ .what = "wall, ray down", .base = .wall_down_base, .fogged = .wall_down_fog, .dir_y = -slope, .dist = wall_dist });
        self.compare(.{ .what = "sky, ray up", .base = .sky_up_base, .fogged = .sky_up_fog, .dir_y = slope, .dist = far });
        self.compare(.{ .what = "sky, ray down", .base = .sky_down_base, .fogged = .sky_down_fog, .dir_y = -slope, .dist = far });
        if (!self.failed) log.debug("checks3d: fogstart check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn compare(self: *Check, o: struct { what: []const u8, base: Shot, fogged: Shot, dir_y: f64, dist: f64 }) void {
        const a = gfx.readImageFile(path(o.base)) orelse return self.unreadable(o.base);
        defer a.deinit();
        const b = gfx.readImageFile(path(o.fogged)) orelse return self.unreadable(o.fogged);
        defer b.deinit();
        const clear = radiance(a);
        const seen = radiance(b);
        const depth = densityFor(o.dir_y) * integral(o.dir_y, fog_start, o.dist);
        const want = 1 - @exp(-depth);
        const got = 1 - seen / clear;
        log.debug("checks3d: fogstart check: {s}: fog amount {d:.4}, wanted {d:.4} (radiance {d:.3} -> {d:.3})\n", .{ o.what, got, want, clear, seen });
        if (@abs(got / want - 1) > tolerance) self.fail("{s}: fog amount {d:.4}, wanted {d:.4} within {d:.0} %", .{ o.what, got, want, tolerance * 100 });
    }

    fn unreadable(self: *Check, s: Shot) void {
        self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path(s)});
    }
};

fn radiance(img: gfx.Rgba) f64 {
    var sum: f64 = 0;
    var n: f64 = 0;
    var j: usize = img.h / 2 - 4;
    while (j <= img.h / 2 + 4) : (j += 1) {
        var i: usize = img.w / 2 - 4;
        while (i <= img.w / 2 + 4) : (i += 1) {
            sum += @floatFromInt(img.px[(j * img.w + i) * 4 + 1]);
            n += 1;
        }
    }
    return sum / n / 255;
}
