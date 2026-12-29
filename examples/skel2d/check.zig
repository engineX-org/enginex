//! The rendered check of 2D skeletal animation (`--check`, runs offscreen or in a window). Colours are 0 to 1, a
//! shot of a point is the mean of a 3 x 3 patch.
//!
//! - hero_walk: the character walking, lit, on tick 60 matches `golden/hero_walk.png` (the shot a reviewer
//!   looked at) on all but a sliver of pixels.
//! - plates: a gray plate whose normal map faces left, lit from the right, is dark; the same plate turned half
//!   way round by its bone, and the same plate mirrored by a negative scale, are as bright as a plate whose
//!   normal map faces right and that is not turned, and all four show `gray * (ambient + falloff * N.L)`.
//! - still: a pose that holds is the same picture on every frame.
//! - seam: over 24 frames of the walk cycle the vertices on the knee and elbow joints, where two parts meet,
//!   are drawn on the character and not on the background, along each edge.
//! - series: idle, a walk that starts, walks, stops and settles: in each phase no 16 x 16 block of the picture
//!   changes by more than the phase's limit from one frame to the next.
//! - mixed: a scene file with a sprite, a particle emitter and the character, and no drawing code in this game:
//!   all three are in the picture.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const Scenes = @import("Scenes.zig");

const gfx = e.gfx;
const Scene = Scenes.Scene;
const Vec2 = e.math.Vec2;
const v2 = e.math.v2;

const dir = "zig-out/";
const golden_path = "examples/skel2d/golden/hero_walk.png";
const plate_order = [_]Scene{ .plate_rest, .plate_turned, .plate_ref, .plate_mirror };
const hero_len = 64;
const plate_len = 14;
const still_len = 20;
const still_first = 4;
const still_n = 12;
const seam_n = 24;
const seam_first = 8;
const seam_every = 3;
const seam_len = seam_first + seam_n * seam_every + 4;
const series_n = 171;
const series_turn = 20;
const series_stop = 100;

const plates_at = hero_len;
const still_at = plates_at + plate_order.len * plate_len;
const seam_at = still_at + still_len;
const series_at = seam_at + seam_len;
const mixed_at = series_at + series_n + 4;
const mixed_shot = 8;
const end_at = mixed_at + mixed_shot + 4;

fn pathOf(buf: []u8, comptime name: []const u8, i: usize) [:0]const u8 {
    return std.mem.printSentinel(buf, dir ++ "skel2d_" ++ name ++ "_{d:0>2}.png", .{i}, 0) catch @panic("print buffer too small");
}

fn platePath(s: Scene) [:0]const u8 {
    return switch (s) {
        inline else => |t| dir ++ "skel2d_" ++ @tagName(t) ++ ".png",
    };
}

const Report = struct {
    failed: bool = false,
    snaps: [seam_n][4][3]Vec2 = undefined,

    fn is(r: *Report, what: []const u8, ok: bool, comptime fmt: []const u8, args: anytype) void {
        log.result(ok, "skel2d: {s} {s}: " ++ fmt ++ "\n", .{ if (ok) "ok  " else "FAIL", what } ++ args);
        if (!ok) r.failed = true;
    }

    fn fail(r: *Report, what: []const u8, comptime fmt: []const u8, args: anytype) void {
        log.err("skel2d: FAIL {s}: " ++ fmt ++ "\n", .{what} ++ args);
        r.failed = true;
    }
};

const Shot = struct {
    img: gfx.Rgba,
    kx: f32,
    ky: f32,

    fn load(path: [:0]const u8) ?Shot {
        const img = gfx.readImageFile(path) orelse {
            log.err("skel2d: FAIL cannot read {s}\n", .{path});
            return null;
        };
        const k = (gfx.ViewPolicy{}).fit(.{ .w = @intCast(img.w), .h = @intCast(img.h) }).scale;
        return .{ .img = img, .kx = k, .ky = k };
    }

    fn deinit(s: Shot) void {
        s.img.deinit();
    }

    fn pixel(s: Shot, p: Vec2) [3]f32 {
        const cx: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(s.img.w)) * 0.5 + p.x * s.kx));
        const cy: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(s.img.h)) * 0.5 + p.y * s.ky));
        const x = std.math.clamp(cx, 0, @as(i32, @intCast(s.img.w)) - 1);
        const y = std.math.clamp(cy, 0, @as(i32, @intCast(s.img.h)) - 1);
        const o = (@as(usize, @intCast(y)) * s.img.w + @as(usize, @intCast(x))) * 4;
        return .{ @as(f32, @floatFromInt(s.img.px[o])) / 255, @as(f32, @floatFromInt(s.img.px[o + 1])) / 255, @as(f32, @floatFromInt(s.img.px[o + 2])) / 255 };
    }

    fn at(s: Shot, p: Vec2) [3]f32 {
        var sum = [3]f32{ 0, 0, 0 };
        var dy: f32 = -1;
        while (dy <= 1) : (dy += 1) {
            var dx: f32 = -1;
            while (dx <= 1) : (dx += 1) {
                const c = s.pixel(v2(p.x + dx / s.kx, p.y + dy / s.ky));
                for (0..3) |k| sum[k] += c[k] / 9;
            }
        }
        return sum;
    }
};

fn falloff(d: f32, range: f32) f32 {
    return std.math.clamp(1 - d / range, 0, 1);
}

fn plateWant(nx: f32) f32 {
    const nz = @sqrt(1 - nx * nx);
    const lx = Scenes.plate_light.x;
    const ly = Scenes.plate_light.y;
    const h = Scenes.plate_height;
    const len = @sqrt(lx * lx + ly * ly + h * h);
    const facing = @max((nx * lx + nz * h) / len, 0);
    const d = std.math.hypot(lx, ly);
    return Scenes.plate_gray * (Scenes.ambient + falloff(d, Scenes.plate_range) * facing);
}

fn blockStep(a: Shot, b: Shot) f32 {
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + 16 <= a.img.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= a.img.w) : (bx += 16) {
            var sum: f32 = 0;
            for (0..16) |y| for (0..16) |x| {
                const o = ((by + y) * a.img.w + bx + x) * 4;
                for (0..3) |c| sum += @abs(@as(f32, @floatFromInt(a.img.px[o + c])) - @as(f32, @floatFromInt(b.img.px[o + c])));
            };
            worst = @max(worst, sum / (256 * 3 * 255));
        }
    }
    return worst;
}

fn isBackground(c: [3]f32) bool {
    return c[1] > 0.8 and c[0] < 0.25 and c[2] < 0.25;
}

fn golden(r: *Report) void {
    const a = Shot.load(dir ++ "skel2d_hero_walk.png") orelse return r.fail("hero_walk", "no shot", .{});
    defer a.deinit();
    const b = Shot.load(golden_path) orelse return r.fail("hero_walk", "no golden", .{});
    defer b.deinit();
    if (a.img.w != b.img.w or a.img.h != b.img.h) return r.fail("hero_walk", "the sizes differ", .{});
    var off: u64 = 0;
    var ink: u64 = 0;
    var worst: u8 = 0;
    for (0..a.img.w * a.img.h) |i| {
        var d: u8 = 0;
        for (0..3) |c| {
            const x = a.img.px[i * 4 + c];
            const y = b.img.px[i * 4 + c];
            d = @max(d, if (x > y) x - y else y - x);
        }
        worst = @max(worst, d);
        if (d > 24) off += 1;
        if (a.img.px[i * 4 + 1] != a.img.px[1] or a.img.px[i * 4] != a.img.px[0]) ink += 1;
    }
    const total = a.img.w * a.img.h;
    r.is("hero_walk", off * 500 <= total and ink * 20 > total, "{d} of {d} pixels differ by more than 24 from the golden (largest step {d}); {d:.1} % of the picture is not floor", .{ off, total, worst, @as(f64, @floatFromInt(ink)) * 100 / @as(f64, @floatFromInt(total)) });
}

fn plates(r: *Report) void {
    var got: [4]f32 = undefined;
    for (plate_order, 0..) |s, i| {
        const sh = Shot.load(platePath(s)) orelse return r.fail(@tagName(s), "no shot", .{});
        defer sh.deinit();
        got[i] = sh.at(v2(0, 0))[0];
    }
    const lit = plateWant(0.6);
    const dark = plateWant(-0.6);
    r.is("plate_rest: normal faces away from the light", @abs(got[0] - dark) < 0.04, "{d:.3}, wanted {d:.3}", .{ got[0], dark });
    r.is("plate_ref: normal faces the light", @abs(got[2] - lit) < 0.04, "{d:.3}, wanted {d:.3}", .{ got[2], lit });
    r.is("plate_turned: a half turn of the bone flips the lit side", @abs(got[1] - lit) < 0.04 and @abs(got[1] - got[2]) < 0.015, "{d:.3}, wanted {d:.3}", .{ got[1], lit });
    r.is("plate_mirror: a negative scale flips the lit side", @abs(got[3] - lit) < 0.04 and @abs(got[3] - got[2]) < 0.015, "{d:.3}, wanted {d:.3}", .{ got[3], lit });
    r.is("plates: lit side is brighter by", got[2] - got[0] > 0.15, "{d:.3}", .{got[2] - got[0]});
}

fn still(r: *Report) void {
    var prev: ?Shot = null;
    var worst: f32 = 0;
    for (0..still_n) |i| {
        var b: [96]u8 = undefined;
        const sh = Shot.load(pathOf(&b, "still", i)) orelse return r.fail("still", "no shot", .{});
        if (prev) |p| {
            worst = @max(worst, blockStep(p, sh));
            p.deinit();
        }
        prev = sh;
    }
    if (prev) |p| p.deinit();
    r.is("still: a held pose does not change", worst == 0, "largest 16 x 16 block step {d:.4}", .{worst});
}

fn seams(r: *Report) void {
    var bad: u32 = 0;
    var tested: u32 = 0;
    var moved: f32 = 0;
    for (0..seam_n) |k| {
        var b: [96]u8 = undefined;
        const sh = Shot.load(pathOf(&b, "seam", k)) orelse return r.fail("seam", "no shot", .{});
        defer sh.deinit();
        for (0..4) |i| {
            const pts = r.snaps[k][i];
            moved = @max(moved, std.math.hypot(pts[1].x - r.snaps[0][i][1].x, pts[1].y - r.snaps[0][i][1].y));
            for (0..2) |seg| {
                var s: f32 = 0.2;
                while (s <= 0.81) : (s += 0.1) {
                    const p = v2(pts[seg].x + (pts[seg + 1].x - pts[seg].x) * s, pts[seg].y + (pts[seg + 1].y - pts[seg].y) * s);
                    tested += 1;
                    if (isBackground(sh.pixel(p))) bad += 1;
                }
            }
        }
    }
    r.is("seam: the joints are drawn, along the whole edge", bad == 0 and tested > 1000, "{d} of {d} points on the knee and elbow edges show the background", .{ bad, tested });
    r.is("seam: the joints moved during the clip", moved > 8, "by up to {d:.1} px", .{moved});
}

const Phase = struct { name: []const u8, first: usize, last: usize, limit: f32 };

pub const phases = [_]Phase{
    .{ .name = "idle held", .first = 1, .last = 20, .limit = 0.032 },
    .{ .name = "walk start", .first = 21, .last = 45, .limit = 0.285 },
    .{ .name = "walking", .first = 46, .last = 100, .limit = 0.295 },
    .{ .name = "walk stop", .first = 101, .last = 125, .limit = 0.276 },
    .{ .name = "settling", .first = 126, .last = 170, .limit = 0.016 },
};

fn series(r: *Report) void {
    var worst: [phases.len]f32 = @splat(0);
    var prev: ?Shot = null;
    for (0..series_n) |i| {
        var b: [96]u8 = undefined;
        const sh = Shot.load(pathOf(&b, "series", i)) orelse return r.fail("series", "no shot", .{});
        if (prev) |p| {
            const st = blockStep(p, sh);
            for (phases, 0..) |ph, k| {
                if (i >= ph.first and i <= ph.last) worst[k] = @max(worst[k], st);
            }
            p.deinit();
        }
        prev = sh;
    }
    if (prev) |p| p.deinit();
    for (phases, 0..) |ph, k| {
        r.is(ph.name, worst[k] <= ph.limit, "largest 16 x 16 block step {d:.3}, limit {d:.3}", .{ worst[k], ph.limit });
    }
}

fn mixed(r: *Report) void {
    const sh = Shot.load(dir ++ "skel2d_mixed.png") orelse return r.fail("mixed", "no shot", .{});
    defer sh.deinit();
    const crate = sh.at(v2(-450, 250));
    r.is("mixed: the sprite is orange from its modulate", crate[0] > crate[1] * 1.5 and crate[1] > crate[2] * 1.3, "({d:.2}, {d:.2}, {d:.2})", .{ crate[0], crate[1], crate[2] });
    const sparks = sh.at(v2(450, 250));
    r.is("mixed: the emitter's particle is green from its modulate", sparks[1] > sparks[0] * 2 and sparks[1] > sparks[2] * 1.5, "({d:.2}, {d:.2}, {d:.2})", .{ sparks[0], sparks[1], sparks[2] });
    const clear = sh.at(v2(-700, -400));
    var ink: u32 = 0;
    var total: u32 = 0;
    var y: f32 = -100;
    while (y <= 200) : (y += 4) {
        var x: f32 = -100;
        while (x <= 100) : (x += 4) {
            const c = sh.pixel(v2(x, y));
            total += 1;
            if (@abs(c[0] - clear[0]) + @abs(c[1] - clear[1]) + @abs(c[2] - clear[2]) > 0.06) ink += 1;
        }
    }
    r.is("mixed: the character stands where its entity is", ink * 100 >= total * 15, "{d} of {d} samples differ from the background", .{ ink, total });
}

pub const Check = struct {
    scenes: *Scenes,
    report: Report = .{},
    pending: ?usize = null,

    pub fn drive(c: *Check, gx: *gfx.Gfx, frame: u32) ?u8 {
        if (c.pending) |k| {
            c.report.snaps[k] = c.scenes.seam_world;
            c.pending = null;
        }
        if (frame < plates_at) {
            if (frame == 0) {
                c.scenes.setup(.hero);
                c.scenes.setSpeed(1);
            }
            if (frame == hero_len - 4) gx.requestScreenshot(dir ++ "skel2d_hero_walk.png");
            return null;
        }
        if (frame < still_at) {
            const k = (frame - plates_at) / plate_len;
            const f = (frame - plates_at) % plate_len;
            if (f == 0) c.scenes.setup(plate_order[k]);
            if (f == 6) gx.requestScreenshot(platePath(plate_order[k]));
            return null;
        }
        if (frame < seam_at) {
            const f = frame - still_at;
            if (f == 0) c.scenes.setup(.still);
            if (f >= still_first and f < still_first + still_n) {
                var b: [96]u8 = undefined;
                gx.requestScreenshot(pathOf(&b, "still", f - still_first));
            }
            return null;
        }
        if (frame < series_at) {
            const f = frame - seam_at;
            if (f == 0) {
                c.scenes.setup(.seam);
                c.scenes.setSpeed(1);
            }
            if (f >= seam_first and (f - seam_first) % seam_every == 0 and (f - seam_first) / seam_every < seam_n) {
                const k = (f - seam_first) / seam_every;
                var b: [96]u8 = undefined;
                gx.requestScreenshot(pathOf(&b, "seam", k));
                c.pending = k;
            }
            return null;
        }
        if (frame < mixed_at) {
            const f = frame - series_at;
            if (f == 0) c.scenes.setup(.hero);
            if (f == series_turn) c.scenes.setSpeed(1);
            if (f == series_stop) c.scenes.setSpeed(0);
            if (f < series_n) {
                var b: [96]u8 = undefined;
                gx.requestScreenshot(pathOf(&b, "series", f));
            }
            return null;
        }
        if (frame < end_at) {
            const f = frame - mixed_at;
            if (f == 0) c.scenes.setup(.mixed);
            if (f == mixed_shot) gx.requestScreenshot(dir ++ "skel2d_mixed.png");
            return null;
        }
        return c.evaluate();
    }

    fn evaluate(c: *Check) u8 {
        const r = &c.report;
        golden(r);
        plates(r);
        still(r);
        seams(r);
        series(r);
        mixed(r);
        return if (r.failed) 1 else 0;
    }
};
