const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;

pub const scene_text: [:0]const u8 = @embedFile("checks/sun.scene");

const sun_png = "zig-out/sky_shape_sun.png";
const zenith_png = "zig-out/sky_shape_zenith.png";

const sun_fov_deg: f32 = 15;
const zenith_fov_deg: f32 = 60;
const sun_radius_deg: f32 = 1.2;
const max_white_run = 4;
const rise_tolerance = 3;
const min_drop = 6;
const pole_ring_px = 6;
const ring_deg = 25;
const max_pole_ratio = 0.35;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            10 => gfx.requestScreenshot(sun_png),
            12 => lookUp(sim),
            30 => gfx.requestScreenshot(zenith_png),
            40 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const sun = gfx.readImageFile(sun_png) orelse return self.unreadable();
        defer sun.deinit();
        const zen = gfx.readImageFile(zenith_png) orelse return self.unreadable();
        defer zen.deinit();
        self.checkSun(sun);
        self.checkZenith(zen);
        if (!self.failed) std.debug.print("hero3d: sky shape check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn checkSun(self: *Check, img: gfx.Rgba) void {
        const f = focal(img, sun_fov_deg);
        const radius: usize = @intFromFloat(f * @tan(std.math.degreesToRadians(sun_radius_deg)));
        const cx = img.w / 2;
        const cy = img.h / 2;
        var lum = std.ArrayList(f32).empty;
        defer lum.deinit(std.heap.page_allocator);
        var run: usize = 0;
        var longest: usize = 0;
        for (cx - radius * 2..cx + radius * 2 + 1) |x| {
            var l: f32 = 0;
            var white = true;
            for (cy - 2..cy + 3) |y| {
                const p = pixel(img, x, y);
                l += luma(p) / 5;
                if (@min(p[0], @min(p[1], p[2])) < 250) white = false;
            }
            lum.append(std.heap.page_allocator, l) catch @panic("oom");
            run = if (white) run + 1 else 0;
            longest = @max(longest, run);
        }
        const centre = lum.items[radius * 2];
        const limb = lum.items[radius * 2 + radius * 95 / 100];
        std.debug.print("hero3d: sky shape: sun disc radius {d} px, centre luma {d:.1}, 95 % luma {d:.1}, longest white run {d}\n", .{ radius, centre, limb, longest });
        if (longest > max_white_run) self.fail("the sun disc has a run of {d} white pixels (at most {d})", .{ longest, max_white_run });
        var i: usize = radius * 2;
        while (i < radius * 2 + radius * 95 / 100) : (i += 1) {
            if (lum.items[i + 1] > lum.items[i] + rise_tolerance) {
                self.fail("the sun disc gets brighter going outwards at {d} px from the centre ({d:.1} to {d:.1})", .{ i - radius * 2, lum.items[i], lum.items[i + 1] });
                break;
            }
        }
        if (centre - limb < min_drop) self.fail("the sun disc is flat: luma {d:.1} at the centre, {d:.1} near the limb (at least {d} apart)", .{ centre, limb, min_drop });
    }

    fn checkZenith(self: *Check, img: gfx.Rgba) void {
        const f = focal(img, zenith_fov_deg);
        const ref_px = f * @tan(std.math.degreesToRadians(@as(f32, ring_deg)));
        const pole = ringSpread(img, pole_ring_px);
        const ref = ringSpread(img, ref_px);
        std.debug.print("hero3d: sky shape: zenith ring spread {d:.1} at {d} px, {d:.1} at {d:.0} px ({d} degrees)\n", .{ pole, pole_ring_px, ref, ref_px, ring_deg });
        if (ref < 40) self.fail("the stripes do not show {d} degrees from the zenith (spread {d:.1})", .{ ring_deg, ref });
        if (pole > max_pole_ratio * ref) self.fail("the sky pinches at the zenith: the ring {d} px from it has spread {d:.1}, the reference ring {d:.1} (at most {d:.0} %)", .{ pole_ring_px, pole, ref, max_pole_ratio * 100 });
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read {s} and {s} (a screenshot needs Metal, or a GL build)", .{ sun_png, zenith_png });
        return 1;
    }
};

fn lookUp(sim: *game.Sim) void {
    const ent = game.byName(&sim.world, "sky camera") orelse return;
    const t = sim.world.get(e.transform.Transform3D, ent).?;
    t.rot = .{ .x = 0.70710678, .y = 0, .z = 0, .w = 0.70710678 };
    sim.world.get(e.camera3d.Camera3D, ent).?.fov_deg = zenith_fov_deg;
    const env_ent = game.byName(&sim.world, "environment") orelse return;
    const env = sim.world.get(render3d.Environment, env_ent).?;
    env.sky = .panorama;
    env.panorama = "checks/meridians.png";
}

fn focal(img: gfx.Rgba, fov_deg: f32) f32 {
    return @as(f32, @floatFromInt(img.h)) / 2 / @tan(std.math.degreesToRadians(fov_deg) / 2);
}

fn pixel(img: gfx.Rgba, x: usize, y: usize) [3]u8 {
    const o = (y * img.w + x) * 4;
    return .{ img.px[o], img.px[o + 1], img.px[o + 2] };
}

fn luma(p: [3]u8) f32 {
    return 0.2126 * @as(f32, @floatFromInt(p[0])) + 0.7152 * @as(f32, @floatFromInt(p[1])) + 0.0722 * @as(f32, @floatFromInt(p[2]));
}

fn ringSpread(img: gfx.Rgba, radius: f32) f32 {
    const cx = @as(f32, @floatFromInt(img.w)) / 2;
    const cy = @as(f32, @floatFromInt(img.h)) / 2;
    var sum: f64 = 0;
    var sum2: f64 = 0;
    const n = 720;
    for (0..n) |i| {
        const a = @as(f32, @floatFromInt(i)) / n * 2 * std.math.pi;
        const x: usize = @intFromFloat(@round(cx + radius * @cos(a)));
        const y: usize = @intFromFloat(@round(cy + radius * @sin(a)));
        const l: f64 = luma(pixel(img, x, y));
        sum += l;
        sum2 += l * l;
    }
    const mean = sum / n;
    return @floatCast(@sqrt(@max(sum2 / n - mean * mean, 0)));
}
