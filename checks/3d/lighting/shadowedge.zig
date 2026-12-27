//! Rendered check of the edges of sun and spot shadows (`checks3d --check=shadowedge`, window and GPU), on the default graph
//! with TAA added. `scenes/shadowedge.scene` has four rigs far apart: a sun and a spot light at a grazing angle to a wall through
//! a slit (the edge cuts across the texels of the shadow map at a small angle), a plank above a long ground under a sun
//! (the edge runs across the seams of the cascades), and the same ground with a second plank a centimetre above it.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const dir = "zig-out/";

const Rig = enum { sun, spot, seam, contact, soft };
const Mode = enum { off_a, off_b, taa };
const n_rigs = 5;

fn path(comptime rig: Rig, comptime mode: Mode) [:0]const u8 {
    return dir ++ "shadowedge_" ++ @tagName(rig) ++ "_" ++ @tagName(mode) ++ ".png";
}

const View = struct { pos: Vec3, pitch: f32 };
const views = [_]View{
    .{ .pos = Vec3.v(0.2, 3.9, -1.5), .pitch = 0 },
    .{ .pos = Vec3.v(60.2, 3.9, -1.5), .pitch = 0 },
    .{ .pos = Vec3.v(120.125, 3, 6), .pitch = -0.3 },
    .{ .pos = Vec3.v(181, 3, 6), .pitch = -0.3 },
    .{ .pos = Vec3.v(181, 3, 6), .pitch = -0.3 },
};

const settle = 30;
const rig_frames = 4 + 2 + 2 + 1 + settle + 3;

/// The angular size the soft rig gives its sun, in degrees.
const soft_sun_deg: f32 = 5;

/// The largest rms of the brightness along a straight line at the middle of an edge, high-passed against a window of
/// 1/5 of the picture's width and in shares of the picture's contrast.
const max_teeth_sun: f32 = 0.082;
const max_teeth_spot: f32 = 0.074;
/// The most the width of an edge differs across a seam of the cascades, as a ratio of the wider to the narrower.
const max_seam_ratio: f32 = 1.35;
/// With the sun given a size, the edge of the ramp's shadow gets this much wider where the ramp is 1.8 m up, and what it
/// gains where the ramp is 0.5 m up is at most this share of what it gains there.
const min_far_ratio: f32 = 1.8;
const max_near_gain: f32 = 0.4;

const Cam = struct { view: m3.Mat4 = m3.Mat4.identity, vp: m3.Mat4 = m3.Mat4.identity, far: [4]f32 = @splat(0), texel: [4]f32 = @splat(0) };

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    cams: [n_rigs]Cam = @splat(.{}),

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 20 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        const rig_i = k / rig_frames;
        if (rig_i >= n_rigs) {
            if (k == n_rigs * rig_frames + 4) return self.evaluate();
            return null;
        }
        const j = k % rig_frames;
        const rig: Rig = @fromBackingInt(@intCast(rig_i));
        switch (j) {
            0 => {
                common.setPass(.{ .gfx = gx, .name = "taa", .on = false });
                setRig(world, rig);
            },
            6 => shot(rig, gx, "off_a"),
            8 => shot(rig, gx, "off_b"),
            9 => common.setPass(.{ .gfx = gx, .name = "taa", .on = true }),
            9 + settle => {
                const fr = render3d.render.frame;
                self.cams[rig_i] = .{ .view = fr.view_m, .vp = fr.vp_still };
                if (fr.sun) |sn| {
                    self.cams[rig_i].far = sn.far;
                    self.cams[rig_i].texel = sn.texel;
                }
                shot(rig, gx, "taa");
            },
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [n_rigs][3]gfx.Rgba = undefined;
        var have: usize = 0;
        defer for (0..have) |i| for (imgs[i]) |img| img.deinit();
        inline for (0..n_rigs) |i| {
            const rig: Rig = @fromBackingInt(@intCast(i));
            imgs[i] = .{
                gfx.readImageFile(path(rig, .off_a)) orelse return self.unreadable(),
                gfx.readImageFile(path(rig, .off_b)) orelse return self.unreadable(),
                gfx.readImageFile(path(rig, .taa)) orelse return self.unreadable(),
            };
            have += 1;
        }
        for (0..n_rigs) |i| {
            const rig: Rig = @fromBackingInt(@intCast(i));
            const a = imgs[i][0];
            const b = imgs[i][1];
            var diff: usize = 0;
            for (a.px, b.px) |x, y| diff += @intFromBool(x != y);
            log.debug("checks3d: shadowedge {s}: two frames with the camera still and no temporal pass differ in {d} bytes\n", .{ @tagName(rig), diff });
            if (diff != 0) self.fail("the {s} rig flickers: {d} bytes differ between two frames with the camera still and no temporal pass", .{ @tagName(rig), diff });
        }
        for ([_]usize{ @backingInt(Rig.sun), @backingInt(Rig.spot) }) |i| {
            for ([_]usize{ 0, 2 }) |m| {
                const t = teeth(imgs[i][m]) orelse {
                    self.fail("no strip in the {s} shot", .{@tagName(@as(Rig, @fromBackingInt(@intCast(i))))});
                    continue;
                };
                log.debug("checks3d: shadowedge {s} {s}: teeth along the two edges {d:.4} and {d:.4}\n", .{ @tagName(@as(Rig, @fromBackingInt(@intCast(i)))), if (m == 0) "no temporal pass" else "temporal pass", t[0], t[1] });
                const bound = if (i == @backingInt(Rig.sun)) max_teeth_sun else max_teeth_spot;
                if (t[0] > bound or t[1] > bound) self.fail("the {s} edge shows steps: {d:.4} and {d:.4}, wanted at most {d:.4}", .{ @tagName(@as(Rig, @fromBackingInt(@intCast(i)))), t[0], t[1], bound });
            }
        }
        self.seam(imgs[@backingInt(Rig.seam)][2], self.cams[@backingInt(Rig.seam)]);
        self.contact(imgs[@backingInt(Rig.contact)][2], imgs[@backingInt(Rig.soft)][2], self.cams[@backingInt(Rig.contact)]);
        if (!self.failed) log.debug("checks3d: shadowedge check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn seam(self: *Check, img: gfx.Rgba, cam: Cam) void {
        var measured: u32 = 0;
        log.debug("checks3d: shadowedge cascades end at {d:.1} {d:.1} {d:.1} {d:.1} m\n", .{ cam.far[0], cam.far[1], cam.far[2], cam.far[3] });
        for (0..3) |c| {
            const depth = cam.far[c];
            var widths: [2]f32 = undefined;
            var ok = true;
            for ([_]f32{ 0.96, 1.04 }, 0..) |k, s| {
                widths[s] = edgeWidthDepth(img, cam, depth * k, 0.6, 6) orelse {
                    ok = false;
                    break;
                };
            }
            if (!ok) continue;
            measured += 1;
            const ratio = @max(widths[0], widths[1]) / @min(widths[0], widths[1]);
            log.debug("checks3d: shadowedge seam at {d:.1} m: the edge is {d:.1} cm wide before it and {d:.1} cm after it (x{d:.2}); cascade texels {d:.1} and {d:.1} mm\n", .{ depth, widths[0] * 100, widths[1] * 100, ratio, cam.texel[c] * 1000, cam.texel[c + 1] * 1000 });
            if (ratio > max_seam_ratio) self.fail("the edge is {d:.2}x wider on one side of the seam at {d:.1} m than on the other, wanted at most {d:.2}", .{ ratio, depth, max_seam_ratio });
        }
        if (measured < 2) self.fail("only {d} seams of the cascades are in the picture, wanted 2", .{measured});
    }

    fn contact(self: *Check, hard: gfx.Rgba, soft: gfx.Rgba, cam: Cam) void {
        const near_h = rampEdge(hard, cam, 0.5, 0.25) orelse return self.fail("no edge where the ramp is 0.5 m up in the shot without a sun size", .{});
        const far_h = rampEdge(hard, cam, 1.8, 0.9) orelse return self.fail("no edge where the ramp is 1.8 m up in the shot without a sun size", .{});
        const near_s = rampEdge(soft, cam, 0.5, 0.25) orelse return self.fail("no edge where the ramp is 0.5 m up in the shot with a sun size", .{});
        const far_s = rampEdge(soft, cam, 1.8, 0.9) orelse return self.fail("no edge where the ramp is 1.8 m up in the shot with a sun size", .{});
        log.debug("checks3d: shadowedge contact: the edge of the ramp's shadow is {d:.1} cm wide where the ramp is 0.5 m up and {d:.1} cm where it is 1.8 m up; with a sun {d:.0} degrees wide {d:.1} cm and {d:.1} cm\n", .{ near_h * 100, far_h * 100, soft_sun_deg, near_s * 100, far_s * 100 });
        if (far_s / far_h < min_far_ratio) self.fail("a sun size widens the edge 1.8 m from the ramp {d:.2}x, wanted at least {d:.1}x", .{ far_s / far_h, min_far_ratio });
        const gain = (near_s - near_h) / @max(far_s - far_h, 1e-4);
        if (gain > max_near_gain) self.fail("the edge gains {d:.2} times as much width 0.5 m from the ramp as 1.8 m from it, wanted at most {d:.2}", .{ gain, max_near_gain });
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }
};

fn shot(rig: Rig, gx: *gfx.Gfx, comptime mode: []const u8) void {
    switch (rig) {
        inline else => |r| gx.requestScreenshot(dir ++ "shadowedge_" ++ @tagName(r) ++ "_" ++ mode ++ ".png"),
    }
}

fn setRig(world: *ecs.World, rig: Rig) void {
    const cam = common.byName(world, "camera") orelse return;
    const v = views[@backingInt(rig)];
    const t = world.get(tr.Transform3D, cam).?;
    t.pos = v.pos;
    t.rot = m3.Quat.fromEuler(v.pitch, 0, 0);
    enable(world, "sun", rig == .sun);
    enable(world, "spot", rig == .spot);
    enable(world, "sun seam", rig == .seam or rig == .contact or rig == .soft);
    if (common.byName(world, "sun seam")) |ent| world.get(render3d.DirectionalLight3D, ent).?.angular_size_deg = if (rig == .soft) soft_sun_deg else 0;
}

fn enable(world: *ecs.World, name: []const u8, on: bool) void {
    const ent = common.byName(world, name) orelse return;
    if (world.get(render3d.DirectionalLight3D, ent)) |l| l.enabled = on;
    if (world.get(render3d.SpotLight3D, ent)) |l| l.enabled = on;
}

fn luma(img: gfx.Rgba, x: usize, y: usize) f32 {
    const o = (y * img.w + x) * 4;
    return 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
}

fn linear(v: f32) f32 {
    return std.math.pow(f32, v / 255, 2.2);
}

/// The rms of the brightness along a line at the middle of each of the two edges of the strip, as a share of the
/// picture's contrast, with a window of a fifth of the width taken out.
fn teeth(img: gfx.Rgba) ?[2]f32 {
    const w: usize = img.w;
    const h: usize = img.h;
    var lo: f32 = 255;
    var hi: f32 = 0;
    for (0..h) |y| for (0..w) |x| {
        const l = luma(img, x, y);
        lo = @min(lo, l);
        hi = @max(hi, l);
    };
    if (hi - lo < 20) return null;
    const thr = (lo + hi) / 2;
    var out: [2]f32 = undefined;
    var rows: [2]f32 = .{ 0, 0 };
    var n: f32 = 0;
    for (w / 4..3 * w / 4) |x| {
        var first: ?usize = null;
        var last: usize = 0;
        for (0..h - 1) |y| {
            if ((luma(img, x, y) < thr) != (luma(img, x, y + 1) < thr)) {
                if (first == null) first = y;
                last = y;
            }
        }
        if (first) |f| if (last > f) {
            rows[0] += @floatFromInt(f);
            rows[1] += @floatFromInt(last);
            n += 1;
        };
    }
    if (n < 10) return null;
    const win: usize = (w / 5) | 1;
    for (0..2) |k| {
        const y0: usize = @intFromFloat(@round(rows[k] / n));
        var line = e.fileio.uncounted.alloc(f32, w) catch return null;
        defer e.fileio.uncounted.free(line);
        for (0..w) |x| {
            var s: f32 = 0;
            for (0..5) |j| s += luma(img, x, y0 + j - 2);
            line[x] = s / 5;
        }
        var acc: f32 = 0;
        var cnt: f32 = 0;
        var run: f32 = 0;
        for (0..win) |x| run += line[x];
        var x = win / 2;
        while (x + win / 2 < w) : (x += 1) {
            if (x > win / 2) run += line[x + win / 2] - line[x - win / 2 - 1];
            const d = (line[x] - run / @as(f32, @floatFromInt(win))) / (hi - lo);
            acc += d * d;
            cnt += 1;
        }
        out[k] = @sqrt(acc / cnt);
    }
    return out;
}

fn rampEdge(img: gfx.Rgba, cam: Cam, h: f32, reach: f32) ?f32 {
    const z = -h / 0.2;
    return edgeWidthAt(.{ .img = img, .cam = cam, .x = 183 + 0.75 * (h + 0.098), .z = z, .reach = reach, .band = 4 });
}

fn edgeWidthDepth(img: gfx.Rgba, cam: Cam, depth: f32, reach: f32, band: usize) ?f32 {
    const vm = cam.view.m;
    var z_lo: f32 = -80;
    var z_hi: f32 = 8;
    for (0..40) |_| {
        const z = 0.5 * (z_lo + z_hi);
        const d = -(vm[2] * 120.2 + vm[10] * z + vm[14]);
        if (d > depth) z_lo = z else z_hi = z;
    }
    return edgeWidthAt(.{ .img = img, .cam = cam, .x = 120.2, .z = 0.5 * (z_lo + z_hi), .reach = reach, .band = band });
}

/// The width in metres of the edge on the ground at world (`x`, `z`), between 10 and 90 percent of the way from one side
/// to the other (in light), over `band` rows each side of its row.
fn edgeWidthAt(o: struct { img: gfx.Rgba, cam: Cam, x: f32, z: f32, reach: f32, band: usize }) ?f32 {
    const p0 = o.cam.vp.transform4(Vec3.v(o.x, 0, o.z));
    const p1 = o.cam.vp.transform4(Vec3.v(o.x + 1, 0, o.z));
    const fw: f32 = @floatFromInt(o.img.w);
    const fh: f32 = @floatFromInt(o.img.h);
    const cx = (p0.x / p0.w * 0.5 + 0.5) * fw;
    const cy = (1 - (p0.y / p0.w * 0.5 + 0.5)) * fh;
    const ppm = @abs((p1.x / p1.w - p0.x / p0.w) * 0.5 * fw);
    if (cx < ppm or cy < @as(f32, @floatFromInt(o.band)) + 2 or cy > fh - @as(f32, @floatFromInt(o.band)) - 2 or ppm < 5) return null;
    const xs: usize = @intFromFloat(@max(0, cx - o.reach * ppm));
    const xe: usize = @min(o.img.w - 1, @as(usize, @intFromFloat(cx + o.reach * ppm)));
    const row: usize = @intFromFloat(cy);
    var prof: [4096]f32 = undefined;
    if (xe - xs >= prof.len) return null;
    for (xs..xe + 1) |px| {
        var s: f32 = 0;
        for (row - o.band..row + o.band + 1) |y| s += linear(luma(o.img, px, y));
        prof[px - xs] = s / @as(f32, @floatFromInt(2 * o.band + 1));
    }
    const n = xe - xs + 1;
    var imin: usize = 0;
    var lo_v: f32 = prof[0];
    var hi_v: f32 = prof[0];
    for (0..n) |i| {
        if (prof[i] < lo_v) {
            lo_v = prof[i];
            imin = i;
        }
        hi_v = @max(hi_v, prof[i]);
    }
    const span = hi_v - lo_v;
    if (span < 0.02) return null;
    var x10: ?f32 = null;
    var x90: ?f32 = null;
    for (@max(imin, 1)..n) |i| {
        const f0 = (prof[i - 1] - lo_v) / span;
        const f1 = (prof[i] - lo_v) / span;
        if (x10 == null and f0 < 0.1 and f1 >= 0.1) x10 = @as(f32, @floatFromInt(i - 1)) + (0.1 - f0) / (f1 - f0);
        if (x90 == null and f0 < 0.9 and f1 >= 0.9) x90 = @as(f32, @floatFromInt(i - 1)) + (0.9 - f0) / (f1 - f0);
    }
    if (x10 == null or x90 == null) return null;
    return (x90.? - x10.?) / ppm;
}
