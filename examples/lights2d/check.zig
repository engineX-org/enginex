//! The rendered check of the soft 2D lights (`--check`, needs a window and a GPU). Each scene is shown
//! for a few frames and saved as a PNG; then the pictures are measured against what the formulas of the
//! lights give. The floor is gray 0.5 with an ambient light of 0.2, so a pixel shows
//! `gray * (0.2 + sum of lights)`, in 1/255 steps.
//!
//! - falloff: the pixel at a distance d of a point light shows `gray * (0.2 + (1 - d / range) * intensity)`.
//! - shadow: behind a wall the pixel shows the ambient light only, and the edge of a hard shadow is
//!   sharp (3 px or less from lit to dark).
//! - soft shadows: along a line behind the wall the shadow goes from lit to dark over a width that is
//!   `1.6 * size * (receiver - blocker) / blocker` (the 10 % to 90 % width of the filter), for two light sizes
//!   whose widths differ by the ratio of the sizes.
//! - directional: the same for the angular size of a directional light, `1.6 * tan(size) * distance`.
//! - normal map: a dome lit from the right is brighter on its right half, by `max(N.L, 0)`.
//! - light masks: a sprite with light layers 1 is lit by the light with light mask 1 only, one with light layers 2 by the other,
//!   a sprite with mask 0 by both.
//! - series: with a light and an occluder moving, no 16 x 16 block of the picture changes by more than a
//!   bound from one frame to the next.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const Scenes = @import("Scenes.zig");

const gfx = e.gfx;
const Scene = Scenes.Scene;
const Vec2 = e.math.Vec2;

const dir = "zig-out/";
/// Frames a scene is shown, and the one that asks for its screenshot.
const per_scene = 14;
const shot_at = 8;
pub const series_n = 40;
/// A shot of a pixel is the mean of a 3 x 3 patch; values are 0 to 1.
const tol = 0.025;

const order = [_]Scene{ .falloff, .shadow, .soft_small, .soft_big, .dir_small, .dir_big, .normal, .masks };
const series_start: u32 = @intCast(order.len * per_scene);

fn scenePath(s: Scene) [:0]const u8 {
    return switch (s) {
        inline else => |t| dir ++ "lights2d_" ++ @tagName(t) ++ ".png",
    };
}

fn seriesPath(buf: []u8, i: usize) [:0]const u8 {
    return std.mem.printSentinel(buf, dir ++ "lights2d_series_{d:0>2}.png", .{i}, 0) catch @panic("print buffer too small");
}

pub const Check = struct {
    scenes: *Scenes,

    /// Called once per frame before the frame is recorded. Returns the exit code when the check is over.
    pub fn drive(c: *Check, gx: *gfx.Gfx, frame: u32) ?u8 {
        if (frame < series_start) {
            const k = frame / per_scene;
            const f = frame % per_scene;
            if (f == 0) c.scenes.setup(gx, order[k], .{});
            if (f == shot_at) gx.requestScreenshot(scenePath(order[k]));
            return null;
        }
        const i = frame - series_start;
        if (i == 0) c.scenes.setup(gx, .series, .{});
        if (i < series_n) {
            var b: [96]u8 = undefined;
            gx.requestScreenshot(seriesPath(&b, i));
            return null;
        }
        if (i < series_n + 4) return null;
        return evaluate(gx);
    }
};

/// The frame number the series animation is at.
pub fn seriesFrame(frame: u32) u32 {
    return if (frame >= series_start) frame - series_start else 0;
}

// ------------------------------------------------------------------------------ measuring

const Shot = struct {
    img: gfx.Rgba,
    /// Image pixels per world unit.
    kx: f32,
    ky: f32,

    fn load(path: [:0]const u8) ?Shot {
        const img = gfx.readImageFile(path) orelse {
            log.err("lights2d: FAIL cannot read {s} (a screenshot needs Metal, or a GL build)\n", .{path});
            return null;
        };
        const k = (gfx.ViewPolicy{}).fit(.{ .w = @intCast(img.w), .h = @intCast(img.h) }).scale;
        return .{ .img = img, .kx = k, .ky = k };
    }

    fn deinit(s: Shot) void {
        s.img.deinit();
    }

    /// The colour (0 to 1) of the 3 x 3 pixels around the world position.
    fn at(s: Shot, p: Vec2) [3]f32 {
        const cx: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(s.img.w)) * 0.5 + p.x * s.kx));
        const cy: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(s.img.h)) * 0.5 + p.y * s.ky));
        var sum = [3]f32{ 0, 0, 0 };
        var n: f32 = 0;
        var dy: i32 = -1;
        while (dy <= 1) : (dy += 1) {
            var dx: i32 = -1;
            while (dx <= 1) : (dx += 1) {
                const x = std.math.clamp(cx + dx, 0, @as(i32, @intCast(s.img.w)) - 1);
                const y = std.math.clamp(cy + dy, 0, @as(i32, @intCast(s.img.h)) - 1);
                const o = (@as(usize, @intCast(y)) * s.img.w + @as(usize, @intCast(x))) * 4;
                for (0..3) |c| sum[c] += @as(f32, @floatFromInt(s.img.px[o + c])) / 255.0;
                n += 1;
            }
        }
        return .{ sum[0] / n, sum[1] / n, sum[2] / n };
    }

    /// The first channel along the row of world y, one value per image pixel from world x0 to x1.
    fn row(s: Shot, y: f32, x0: f32, x1: f32, out: []f32) []f32 {
        const py: usize = @intCast(std.math.clamp(@as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(s.img.h)) * 0.5 + y * s.ky))), 0, @as(i32, @intCast(s.img.h)) - 1));
        const a: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(s.img.w)) * 0.5 + x0 * s.kx));
        const b: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(s.img.w)) * 0.5 + x1 * s.kx));
        var n: usize = 0;
        var x = a;
        while (x <= b and n < out.len) : (x += 1) {
            const xi: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(s.img.w)) - 1));
            out[n] = @as(f32, @floatFromInt(s.img.px[(py * s.img.w + xi) * 4])) / 255.0;
            n += 1;
        }
        return out[0..n];
    }

    fn edgeWidth(shot: Shot, o: struct { y: f32, lit_at: [2]f32, dark_at: [2]f32, x0: f32, x1: f32, mid: *f32 }) ?f32 {
        var buf: [1024]f32 = undefined;
        const prof = shot.row(o.y, o.x0, o.x1, &buf);
        const lit = mean(shot, o.y, o.lit_at);
        const dark = mean(shot, o.y, o.dark_at);
        if (lit - dark < 0.1) return null;
        var hi: ?f32 = null;
        var lo: ?f32 = null;
        var half: ?f32 = null;
        for (prof[1..], 1..) |v, i| {
            const f0 = (prof[i - 1] - dark) / (lit - dark);
            const f1 = (v - dark) / (lit - dark);
            const xa = o.x0 + @as(f32, @floatFromInt(i - 1)) / shot.kx;
            const step = 1.0 / shot.kx;
            if (hi == null and f0 >= 0.9 and f1 < 0.9) hi = xa + step * (f0 - 0.9) / (f0 - f1);
            if (half == null and f0 >= 0.5 and f1 < 0.5) half = xa + step * (f0 - 0.5) / (f0 - f1);
            if (lo == null and f0 >= 0.1 and f1 < 0.1) lo = xa + step * (f0 - 0.1) / (f0 - f1);
        }
        if (hi == null or lo == null or half == null) return null;
        o.mid.* = half.?;
        return lo.? - hi.?;
    }
};

const Report = struct {
    failed: bool = false,

    fn near(r: *Report, what: []const u8, got: f32, want: f32, t: f32) void {
        const ok = @abs(got - want) <= t;
        log.result(ok, "lights2d: {s} {s}: {d:.3} (wanted {d:.3} +- {d:.3})\n", .{ if (ok) "ok  " else "FAIL", what, got, want, t });
        if (!ok) r.failed = true;
    }

    fn range(r: *Report, what: []const u8, got: f32, lo: f32, hi: f32) void {
        const ok = got >= lo and got <= hi;
        log.result(ok, "lights2d: {s} {s}: {d:.3} (wanted {d:.3} to {d:.3})\n", .{ if (ok) "ok  " else "FAIL", what, got, lo, hi });
        if (!ok) r.failed = true;
    }
};

fn floor(light: f32) f32 {
    return Scenes.floor_gray * (Scenes.ambient + light);
}

fn falloff(d: f32, range: f32, power: f32) f32 {
    return power * std.math.clamp(1 - d / range, 0, 1);
}

fn mean(shot: Shot, y: f32, span: [2]f32) f32 {
    var buf: [512]f32 = undefined;
    const p = shot.row(y, span[0], span[1], &buf);
    var s: f32 = 0;
    for (p) |v| s += v;
    return s / @as(f32, @floatFromInt(@max(p.len, 1)));
}

/// Blocks are 12.8 world px square: 16 px of a 1600 x 900 shot, the same part of the picture at any window size.
fn blockStep(a: gfx.Rgba, b: gfx.Rgba, k: f32) f32 {
    const bs: usize = @max(4, @as(usize, @intFromFloat(@round(12.8 * k))));
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + bs <= a.h) : (by += bs) {
        var bx: usize = 0;
        while (bx + bs <= a.w) : (bx += bs) {
            var da: f32 = 0;
            var db: f32 = 0;
            for (0..bs) |y| for (0..bs) |x| {
                const o = ((by + y) * a.w + bx + x) * 4;
                da += @as(f32, @floatFromInt(@as(u32, a.px[o]) + a.px[o + 1] + a.px[o + 2]));
                db += @as(f32, @floatFromInt(@as(u32, b.px[o]) + b.px[o + 1] + b.px[o + 2]));
            };
            worst = @max(worst, @abs(db - da) / @as(f32, @floatFromInt(bs * bs * 3)));
        }
    }
    return worst;
}

/// The largest change of a 16 x 16 block (mean of the three channels, in levels of 255) from one frame of the
/// moving light and occluder to the next. A shadow edge of 90 levels crossing a block at 3 px a frame moves its mean
/// by 90 * 3 / 16 = 17 at most, a soft one by less. Measured: 6 to 14.
const max_block_step: f32 = 16;

// ------------------------------------------------------------------------------ the check

fn evaluate(gx: *gfx.Gfx) u8 {
    var r = Report{};
    const gray = Scenes.floor_gray;
    // falloff
    if (Shot.load(scenePath(.falloff))) |s| {
        defer s.deinit();
        inline for (.{ 0, 100, 200, 280, 400 }) |d| {
            var nm: [48]u8 = undefined;
            const name = std.mem.print(&nm, "falloff at {d} px", .{d}) catch "falloff";
            const got = s.at(.{ .x = Scenes.falloff_light.x + d, .y = Scenes.falloff_light.y })[0];
            r.near(name, got, floor(falloff(d, Scenes.falloff_range, Scenes.falloff_energy)), tol);
        }
    } else r.failed = true;

    // a hard shadow
    if (Shot.load(scenePath(.shadow))) |s| {
        defer s.deinit();
        const l = Scenes.shadow_light;
        const range = Scenes.shadow_range;
        const lit1 = Vec2{ .x = -150, .y = 100 };
        const lit2 = Vec2{ .x = 150, .y = -150 };
        r.near("shadow: behind the wall", s.at(.{ .x = 150, .y = 100 })[0], floor(0), tol);
        r.near("shadow: far behind the wall", s.at(.{ .x = 450, .y = 100 })[0], floor(0), tol);
        r.near("shadow: beside the wall", s.at(lit1)[0], floor(falloff(std.math.hypot(lit1.x - l.x, lit1.y - l.y), range, 1)), tol);
        r.near("shadow: between the light and the wall", s.at(lit2)[0], floor(falloff(std.math.hypot(lit2.x - l.x, lit2.y - l.y), range, 1)), tol);
        var mid: f32 = 0;
        if (s.edgeWidth(.{ .y = Scenes.shadow_line_y, .lit_at = .{ -72, -48 }, .dark_at = .{ 48, 72 }, .x0 = -90, .x1 = 90, .mid = &mid })) |w| {
            r.range("shadow: hard edge, width from 90 % to 10 % (px)", w, 0, 3);
            r.range("shadow: hard edge, position (px)", mid, -2.5, 2.5);
        } else {
            log.err("lights2d: FAIL shadow: no edge found on the line\n", .{});
            r.failed = true;
        }
    } else r.failed = true;

    // soft shadows: the penumbra of a point light widens with its size
    var widths: [2]f32 = .{ 0, 0 };
    inline for (.{ .{ Scene.soft_small, Scenes.soft_small_size }, .{ Scene.soft_big, Scenes.soft_big_size } }, 0..) |c, k| {
        if (Shot.load(scenePath(c[0]))) |s| {
            defer s.deinit();
            const dr: f32 = Scenes.shadow_line_y - Scenes.shadow_light.y;
            const db: f32 = -100 - Scenes.shadow_light.y;
            const want = 1.6 * c[1] * (dr - db) / db;
            var mid: f32 = 0;
            if (s.edgeWidth(.{ .y = Scenes.shadow_line_y, .lit_at = .{ -72, -48 }, .dark_at = .{ 48, 72 }, .x0 = -90, .x1 = 90, .mid = &mid })) |w| {
                widths[k] = w;
                var nm: [64]u8 = undefined;
                r.near(std.mem.print(&nm, "soft: penumbra of a light of size {d} (px)", .{c[1]}) catch "soft", w, want, want * 0.25 + 1.5);
                r.range("soft: edge position (px)", mid, -3, 3);
            } else {
                log.err("lights2d: FAIL soft: no edge found for size {d}\n", .{c[1]});
                r.failed = true;
            }
        } else r.failed = true;
    }
    if (widths[0] > 0) r.range("soft: width of the big light over the small one", widths[1] / widths[0], 3.2, 4.8);

    // a directional light: the penumbra grows with the angle
    var dwidths: [2]f32 = .{ 0, 0 };
    inline for (.{ .{ Scene.dir_small, Scenes.dir_small_size }, .{ Scene.dir_big, Scenes.dir_big_size } }, 0..) |c, k| {
        if (Shot.load(scenePath(c[0]))) |s| {
            defer s.deinit();
            const lit = gray * (Scenes.ambient + Scenes.dir_energy);
            r.near("directional: lit", s.at(.{ .x = -100, .y = Scenes.dir_line_y })[0], lit, tol);
            r.near("directional: behind the block", s.at(.{ .x = 100, .y = Scenes.dir_line_y })[0], floor(0), tol);
            const want = 1.6 * @tan(c[1] * std.math.pi / 180.0) * (Scenes.dir_line_y - (-150));
            var mid: f32 = 0;
            if (s.edgeWidth(.{ .y = Scenes.dir_line_y, .lit_at = .{ -60, -35 }, .dark_at = .{ 35, 60 }, .x0 = -80, .x1 = 80, .mid = &mid })) |w| {
                dwidths[k] = w;
                var nm: [64]u8 = undefined;
                r.near(std.mem.print(&nm, "directional: penumbra of {d} degrees (px)", .{c[1]}) catch "dir", w, want, want * 0.25 + 1.5);
                r.range("directional: edge position (px)", mid, -3, 3);
            } else {
                log.err("lights2d: FAIL directional: no edge found for {d} degrees\n", .{c[1]});
                r.failed = true;
            }
        } else r.failed = true;
    }
    if (dwidths[0] > 0) r.range("directional: width of the big angle over the small one", dwidths[1] / dwidths[0], 3.2, 4.8);

    // a normal map
    if (Shot.load(scenePath(.normal))) |s| {
        defer s.deinit();
        const lp = Scenes.normal_light;
        const flat = Vec2{ .x = Scenes.flat_center.x, .y = Scenes.flat_center.y };
        const d_flat = std.math.hypot(flat.x - lp.x, flat.y - lp.y);
        r.near("normal: a sprite without a normal map", s.at(flat)[0], Scenes.sprite_gray * (Scenes.ambient + falloff(d_flat, Scenes.normal_range, Scenes.normal_energy)), tol);
        var right_v: f32 = 0;
        var left_v: f32 = 0;
        inline for (.{ 50, -50 }) |off| {
            const p = Vec2{ .x = Scenes.dome_center.x + off, .y = Scenes.dome_center.y };
            const dx: f32 = off / Scenes.dome_radius;
            const n = normalize3(.{ dx, 0, @sqrt(1 - dx * dx) });
            const l = normalize3(.{ lp.x - p.x, lp.y - p.y, Scenes.normal_height });
            const facing = @max(n[0] * l[0] + n[1] * l[1] + n[2] * l[2], 0);
            const d = std.math.hypot(p.x - lp.x, p.y - lp.y);
            const want = Scenes.sprite_gray * (Scenes.ambient + falloff(d, Scenes.normal_range, Scenes.normal_energy) * facing);
            const got = s.at(p)[0];
            if (off > 0) right_v = got else left_v = got;
            var nm: [64]u8 = undefined;
            r.near(std.mem.print(&nm, "normal: dome {s} of the centre", .{if (off > 0) "right" else "left"}) catch "dome", got, want, 0.04);
        }
        r.range("normal: the side facing the light is brighter by", right_v - left_v, 0.25, 1);
    } else r.failed = true;

    // light masks
    if (Shot.load(scenePath(.masks))) |s| {
        defer s.deinit();
        const a = s.at(Scenes.mask_a);
        const b = s.at(Scenes.mask_b);
        const c = s.at(Scenes.mask_c);
        const g = Scenes.sprite_gray;
        const amb = g * Scenes.ambient;
        const near_l = g * (Scenes.ambient + falloff(170, Scenes.mask_range, 1));
        const far_d = std.math.hypot(Scenes.mask_c.x - Scenes.mask_light_a.x, Scenes.mask_c.y - Scenes.mask_light_a.y);
        const both = g * (Scenes.ambient + falloff(far_d, Scenes.mask_range, 1));
        r.near("masks: sprite 1, red from the light of mask 1", a[0], near_l, tol);
        r.near("masks: sprite 1, no green from the light of mask 2", a[1], amb, tol);
        r.near("masks: sprite 2, no red from the light of mask 1", b[0], amb, tol);
        r.near("masks: sprite 2, green from the light of mask 2", b[1], near_l, tol);
        r.near("masks: sprite of every mask, red", c[0], both, tol);
        r.near("masks: sprite of every mask, green", c[1], both, tol);
        r.near("masks: sprite of every mask, blue", c[2], amb, tol);
    } else r.failed = true;

    // frames of a moving light and occluder
    {
        const kx = @as(f32, @floatFromInt(prevW())) / gx.frame.canvas.x;
        var worst: f32 = 0;
        var worst_at: usize = 0;
        var moved: f32 = 0;
        var steps: [series_n]f32 = undefined;
        var n_steps: usize = 0;
        var b0: [96]u8 = undefined;
        var prev = gfx.readImageFile(seriesPath(&b0, 2)) orelse {
            log.err("lights2d: FAIL cannot read the series\n", .{});
            return 1;
        };
        const first = gfx.readImageFile(seriesPath(&b0, 2)) orelse return 1;
        defer first.deinit();
        log.debug("lights2d: block steps between frames:", .{});
        for (3..series_n) |i| {
            var b: [96]u8 = undefined;
            const cur = gfx.readImageFile(seriesPath(&b, i)) orelse {
                prev.deinit();
                log.err("\nlights2d: FAIL cannot read frame {d} of the series\n", .{i});
                return 1;
            };
            const d = blockStep(prev, cur, kx);
            log.debug(" {d:.1}", .{d});
            steps[n_steps] = d;
            n_steps += 1;
            if (d > worst) {
                worst = d;
                worst_at = i;
            }
            moved = blockStep(first, cur, kx);
            prev.deinit();
            prev = cur;
        }
        prev.deinit();
        log.debug("\n", .{});
        r.range("series: the largest change of a 16 x 16 block between two frames (levels)", worst, 0, max_block_step);
        std.mem.sort(f32, steps[0..n_steps], {}, std.sort.asc(f32));
        const median = steps[n_steps / 2];
        r.range("series: the largest step over the median step (a flicker is a spike)", worst, 0, median * 2 + 1);
        r.range("series: the picture does move over the series (levels, first to last)", moved, 3, 255);
        log.debug("lights2d: the largest block step is between frames {d} and {d}\n", .{ worst_at - 1, worst_at });
    }

    if (r.failed) {
        log.err("lights2d: check FAILED\n", .{});
        return 1;
    }
    log.debug("lights2d: check passed\n", .{});
    return 0;
}

fn prevW() u32 {
    var b: [96]u8 = undefined;
    const img = gfx.readImageFile(seriesPath(&b, 2)) orelse return 1;
    defer img.deinit();
    return img.w;
}

fn normalize3(v: [3]f32) [3]f32 {
    const l = @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    return .{ v[0] / l, v[1] / l, v[2] / l };
}
