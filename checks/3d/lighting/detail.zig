//! Rendered check of the detail textures of `builtin:pbr` (`checks3d --check=detail`, needs a window and a GPU).
//! `scenes/detail.scene` is an 80 m plane seen from 1.8 m above it, four times over: the same 4 x 4 base texture
//! with a detail colour and normal that fade out from 6 to 12 m, with the detail normal alone, with no detail
//! textures, and with no detail textures and other detail parameters. One plane shows per shot.
//!
//! - Close: 3 m away the detail plane and the normal-only plane vary from pixel to pixel far more than the plane
//!   without detail, whose base is the same colour over many pixels.
//! - Fade: the detail colour is warmer than neutral grey, so its share shows as the red less the blue of a pixel over
//!   that of the plane without detail. The share falls from 4 to 16 m without a step between two samples a metre
//!   apart, and is gone past the end of the fade.
//! - Far: 20 m away the detail planes show the plane without detail.
//! - Unbound: a material without detail textures draws the same pixels whatever its detail parameters say.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

const Plane = enum { detail, normal, none, unbound };
const plane_names = [_][]const u8{ "detail", "detail normal", "no detail", "unbound detail" };
const shots = [_][:0]const u8{ "zig-out/detail_detail.png", "zig-out/detail_normal.png", "zig-out/detail_none.png", "zig-out/detail_unbound.png" };

const camera_height: f32 = 1.8;
const camera_z: f32 = 30;
const near_m: f32 = 3;
const far_m: f32 = 20;
const fade_from_m: u32 = 4;
const fade_to_m: u32 = 16;
const near_half = [2]i32{ 20, 20 };
const strip_half = [2]i32{ 60, 2 };

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 20 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const t = frames - self.t0;
        const per = 8;
        if (t < per * shots.len) {
            const k = t / per;
            if (t % per == 0) show(world, @fromBackingInt(@intCast(k)));
            if (t % per == 4) gx.requestScreenshot(shots[k]);
            return null;
        }
        if (t == per * shots.len + 4) return self.evaluate(gx);
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL detail: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        var imgs: [shots.len]gfx.Rgba = undefined;
        var read: usize = 0;
        defer for (imgs[0..read]) |img| img.deinit();
        for (shots, 0..) |path, i| {
            imgs[i] = gfx.readImageFile(path) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path});
                return 1;
            };
            read += 1;
            if (imgs[i].w != imgs[0].w or imgs[i].h != imgs[0].h) {
                self.fail("the shots differ in size", .{});
                return 1;
            }
        }
        const vp = gx.r3d.frame.vp;
        const detail = imgs[@backingInt(Plane.detail)];
        const normal = imgs[@backingInt(Plane.normal)];
        const none = imgs[@backingInt(Plane.none)];
        const unbound = imgs[@backingInt(Plane.unbound)];

        const near_at = common.pixelOf(vp, groundAt(near_m), none);
        const spread = [3]f32{ patch(detail, none, near_at, near_half).spread, patch(normal, none, near_at, near_half).spread, patch(none, none, near_at, near_half).spread };
        log.debug("checks3d: detail check: luma spread {d} m away: detail {d:.2}, normal alone {d:.2}, none {d:.2}\n", .{ near_m, spread[0], spread[1], spread[2] });
        if (!(spread[0] > 6 and spread[0] > 3 * spread[2])) self.fail("{d} m away the detail plane's luma spreads {d:.2} levels, the plane without detail {d:.2}; wanted over 6 and 3x", .{ near_m, spread[0], spread[2] });
        if (!(spread[1] > 3 and spread[1] > 2 * spread[2])) self.fail("{d} m away the plane with the detail normal alone spreads {d:.2} levels, the plane without detail {d:.2}; wanted over 3 and 2x", .{ near_m, spread[1], spread[2] });

        const near_share = warmth(detail, none, near_at);
        if (near_share < 10) self.fail("{d} m away the detail colour warms the plane by {d:.2} levels; wanted over 10", .{ near_m, near_share });
        var prev = near_share;
        var largest_step: f32 = 0;
        var m = fade_from_m;
        while (m <= fade_to_m) : (m += 1) {
            const at = common.pixelOf(vp, groundAt(@floatFromInt(m)), none);
            const share = warmth(detail, none, at);
            log.debug("checks3d: detail check: {d} m away the detail colour warms the plane by {d:.2} levels\n", .{ m, share });
            if (share > prev + 1) self.fail("the detail colour's share grows from {d:.2} to {d:.2} levels at {d} m; it must only fade", .{ prev, share, m });
            largest_step = @max(largest_step, prev - share);
            prev = share;
        }
        if (prev > 1) self.fail("{d} m away, past the fade, the detail colour still warms the plane by {d:.2} levels", .{ fade_to_m, prev });
        if (largest_step > 0.4 * near_share) self.fail("the detail colour's share drops by {d:.2} levels between two samples a metre apart, of {d:.2}: a visible line", .{ largest_step, near_share });

        const far_at = common.pixelOf(vp, groundAt(far_m), none);
        for ([_]Plane{ .detail, .normal }) |p| {
            const diff = patch(imgs[@backingInt(p)], none, far_at, strip_half).off;
            log.debug("checks3d: detail check: {d} m away the {s} plane is {d:.3} levels off the plane without detail\n", .{ far_m, plane_names[@backingInt(p)], diff });
            if (diff > 0.5) self.fail("{d} m away the {s} plane is {d:.3} levels off the plane without detail; wanted the base alone", .{ far_m, plane_names[@backingInt(p)], diff });
        }

        var worst: u8 = 0;
        for (unbound.px, none.px) |a, b| worst = @max(worst, @max(a, b) - @min(a, b));
        if (worst != 0) self.fail("the material without detail textures and other detail parameters is {d} levels off the one without detail", .{worst});

        if (!self.failed) log.debug("checks3d: detail check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

fn show(world: *ecs.World, plane: Plane) void {
    for (plane_names, 0..) |name, i| {
        const ent = common.byName(world, name) orelse continue;
        world.get(render3d.Mesh3D, ent).?.visible = i == @backingInt(plane);
    }
}

fn groundAt(dist: f32) Vec3 {
    return Vec3.v(0, 0, camera_z - @sqrt(dist * dist - camera_height * camera_height));
}

const Patch = struct { rgb: [3]f32, spread: f32, off: f32 };

fn patch(img: gfx.Rgba, base: gfx.Rgba, at: [2]i32, half: [2]i32) Patch {
    var sum = [3]f32{ 0, 0, 0 };
    var l_sum: f32 = 0;
    var l_sq: f32 = 0;
    var off: f32 = 0;
    var n: f32 = 0;
    var j: i32 = -half[1];
    while (j <= half[1]) : (j += 1) {
        var i: i32 = -half[0];
        while (i <= half[0]) : (i += 1) {
            const xx: usize = @intCast(std.math.clamp(at[0] + i, 0, @as(i32, @intCast(img.w)) - 1));
            const yy: usize = @intCast(std.math.clamp(at[1] + j, 0, @as(i32, @intCast(img.h)) - 1));
            const o = (yy * img.w + xx) * 4;
            var c: [3]f32 = undefined;
            for (0..3) |k| {
                c[k] = @floatFromInt(img.px[o + k]);
                sum[k] += c[k];
                off += @abs(c[k] - @as(f32, @floatFromInt(base.px[o + k])));
            }
            const l = common.luma(c);
            l_sum += l;
            l_sq += l * l;
            n += 1;
        }
    }
    const l_mean = l_sum / n;
    return .{ .rgb = .{ sum[0] / n, sum[1] / n, sum[2] / n }, .spread = @sqrt(@max(l_sq / n - l_mean * l_mean, 0)), .off = off / (3 * n) };
}

fn warmth(img: gfx.Rgba, base: gfx.Rgba, at: [2]i32) f32 {
    const a = patch(img, base, at, strip_half).rgb;
    const b = patch(base, base, at, strip_half).rgb;
    return (a[0] - a[2]) - (b[0] - b[2]);
}
