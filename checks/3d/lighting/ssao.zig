//! Rendered check of ambient occlusion (`checks3d --check=ssao`, needs a window and a GPU). `scenes/ssao.scene` is a white
//! room corner with a 1 m box and a 0.5 m box on it, steps, a slab floating above the floor, an 8 cm pole 11 cm from the
//! wall and a pillar well in front of the wall, under a sky and a sun. Every number below is read from the occlusion
//! view (`Debug.ao`), which shows the map as it is, from two camera pitches.
//!
//! - Debug view: occlusion 1 is white 255, in the sky and at the corners of the picture (no tonemap, vignette or sky),
//!   and on an open floor.
//! - Open: the floor and the wall away from anything stay at 1.
//! - Thin: the pole, and the 0.5 m box on the 1 m box, darken what is beside them, within a factor of what the
//!   reference renderer darkens (`ref_*`, measured on the same scene, camera and settings).
//! - Creases: the wall and floor joint, the room corner and the contact band under the 1 m box likewise.
//! - Switched off: with the passes off the lit picture of an open floor is the same.
//! - Moving: the camera turns slowly; the largest change of the mean of a 16 x 16 block from one frame to the next,
//!   with the occlusion on and off, and what the occlusion adds to it.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const c3 = e.camera3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const dir = "zig-out/";

const Pitch = enum { a, b };
const pitches = [_]f32{ 0.3, 0.06 };

const Shot = enum { a_ao, b_ao, a_on, a_off, b_on, b_off };

fn path(comptime s: Shot) [:0]const u8 {
    return dir ++ "ssao_" ++ @tagName(s) ++ ".png";
}

const n_shots = std.enums.values(Shot).len;
/// Frames of the moving camera, and how far it turns in each (radians).
pub const series_n = 32;
const dyaw: f32 = 0.002;

/// A box of world space, sampled on a grid of cell centres. An axis with equal ends is a plane.
const Patch = struct {
    x: [2]f32,
    y: [2]f32,
    z: [2]f32,
    nx: u8 = 1,
    ny: u8 = 1,
    nz: u8 = 1,

    fn at(lo: f32, hi: f32, n: u8, i: u8) f32 {
        if (lo == hi) return lo;
        return lo + (hi - lo) * (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(n));
    }
};

/// What the reference renderer's occlusion map holds in the region at each pitch (mean, 1 is open), and the range of
/// the ratio of the two engines' darkening (1 - occlusion) that the check accepts.
const Region = struct {
    name: []const u8,
    patches: []const Patch,
    ref: [2]f32,
    lo: f32,
    hi: f32,
};

const regions = [_]Region{
    .{ .name = "open floor", .patches = &.{.{ .x = .{ -1, 3 }, .y = .{ 0, 0 }, .z = .{ -1.5, -0.5 }, .nx = 20, .nz = 8 }}, .ref = .{ 0.997, 0.996 }, .lo = 0, .hi = 0 },
    .{ .name = "open back wall", .patches = &.{.{ .x = .{ 2.2, 4 }, .y = .{ 1.5, 3.2 }, .z = .{ -8, -8 }, .nx = 12, .ny = 12 }}, .ref = .{ 1.0, 1.0 }, .lo = 0, .hi = 0 },
    .{ .name = "pole", .patches = &.{
        .{ .x = .{ 1.25, 1.43 }, .y = .{ 0.7, 2.0 }, .z = .{ -8, -8 }, .nx = 4, .ny = 16 },
        .{ .x = .{ 1.57, 1.75 }, .y = .{ 0.7, 2.0 }, .z = .{ -8, -8 }, .nx = 4, .ny = 16 },
    }, .ref = .{ 0.947, 0.958 }, .lo = 0.8, .hi = 1.25 },
    // The top of the 1 m box is a few pixels high at pitch 0.06 and its value moves by a few percent between backends.
    .{ .name = "stacked box", .patches = &.{
        .{ .x = .{ -1, 0 }, .y = .{ 1, 1 }, .z = .{ -4.35, -4 }, .nx = 20, .nz = 7 },
        .{ .x = .{ -1, -0.6 }, .y = .{ 1, 1 }, .z = .{ -5, -4.35 }, .nx = 8, .nz = 13 },
    }, .ref = .{ 0.886, 0.907 }, .lo = 0.75, .hi = 1.3 },
    .{ .name = "contact band 0-50 cm", .patches = &.{
        .{ .x = .{ -1, 0 }, .y = .{ 0, 0 }, .z = .{ -4, -3.9 }, .nx = 16, .nz = 3 },
        .{ .x = .{ -1, 0 }, .y = .{ 0, 0 }, .z = .{ -3.9, -3.75 }, .nx = 16, .nz = 3 },
        .{ .x = .{ -1, 0 }, .y = .{ 0, 0 }, .z = .{ -3.75, -3.5 }, .nx = 16, .nz = 4 },
    }, .ref = .{ 0.769, 0.742 }, .lo = 0.8, .hi = 1.25 },
    .{ .name = "wall and floor joint", .patches = &.{
        .{ .x = .{ -2, 0 }, .y = .{ 0, 0 }, .z = .{ -8, -7.75 }, .nx = 12, .nz = 4 },
        .{ .x = .{ -2, 0 }, .y = .{ 0, 0.25 }, .z = .{ -8, -8 }, .nx = 12, .ny = 4 },
    }, .ref = .{ 0.820, 0.932 }, .lo = 0.75, .hi = 1.25 },
    .{ .name = "room corner", .patches = &.{
        .{ .x = .{ -4, -3.7 }, .y = .{ 1.2, 3.5 }, .z = .{ -8, -8 }, .nx = 6, .ny = 10 },
        .{ .x = .{ -4, -4 }, .y = .{ 1.2, 3.5 }, .z = .{ -8, -7.7 }, .ny = 10, .nz = 6 },
    }, .ref = .{ 0.762, 0.775 }, .lo = 0.8, .hi = 1.25 },
};

const T = struct {
    const ready = 6;
    const a_ao = ready;
    const a_on_set = a_ao + 1;
    const a_on = a_on_set + 6;
    const a_off_set = a_on + 1;
    const a_off = a_off_set + 6;
    const b_set = a_off + 1;
    const b_ao = b_set + 6;
    const b_on_set = b_ao + 1;
    const b_on = b_on_set + 6;
    const b_off_set = b_on + 1;
    const b_off = b_off_set + 6;
    const m_set = b_off + 1;
    const m_on = m_set + 8;
    const m_off_set = m_on + series_n;
    const m_off = m_off_set + 8;
    const end = m_off + series_n + 1;
};

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    vps: [n_shots]m3.Mat4 = @splat(m3.Mat4.identity),

    fn shot(self: *Check, gx: *gfx.Gfx, comptime s: Shot) void {
        self.vps[@backingInt(s)] = render3d.render.frame.vp_still;
        gx.requestScreenshot(path(s));
    }

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 60 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        switch (k) {
            0 => {
                setPitch(world, pitches[0]);
                render3d.settings.debug = .ao;
            },
            T.a_ao => self.shot(gx, .a_ao),
            T.a_on_set => render3d.settings.debug = .none,
            T.a_on => self.shot(gx, .a_on),
            T.a_off_set => setPasses(.{ .gfx = gx, .on = false }),
            T.a_off => self.shot(gx, .a_off),
            T.b_set => {
                setPasses(.{ .gfx = gx, .on = true });
                setPitch(world, pitches[1]);
                render3d.settings.debug = .ao;
            },
            T.b_ao => self.shot(gx, .b_ao),
            T.b_on_set => render3d.settings.debug = .none,
            T.b_on => self.shot(gx, .b_on),
            T.b_off_set => setPasses(.{ .gfx = gx, .on = false }),
            T.b_off => self.shot(gx, .b_off),
            T.m_set => {
                setPasses(.{ .gfx = gx, .on = true });
                setPitch(world, pitches[0]);
            },
            T.m_off_set => {
                setPasses(.{ .gfx = gx, .on = false });
                setPitch(world, pitches[0]);
            },
            T.end => return self.evaluate(),
            else => {},
        }
        // The moving camera: one picture per frame, the camera turned a little more each time.
        if (k >= T.m_on and k < T.m_on + series_n) {
            const i = k - T.m_on;
            gx.requestScreenshot(Check.seriesPng(.{ .on = true, .i = i }));
            setYaw(world, dyaw * @as(f32, @floatFromInt(i + 1)));
        }
        if (k >= T.m_off_set and k < T.m_off) setYaw(world, 0);
        if (k >= T.m_off and k < T.m_off + series_n) {
            const i = k - T.m_off;
            gx.requestScreenshot(Check.seriesPng(.{ .on = false, .i = i }));
            setYaw(world, dyaw * @as(f32, @floatFromInt(i + 1)));
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [n_shots]?gfx.Rgba = @splat(null);
        defer for (imgs) |maybe| if (maybe) |img| img.deinit();
        inline for (comptime std.enums.values(Shot)) |s| imgs[@backingInt(s)] = gfx.readImageFile(path(s)) orelse return self.unreadable();
        const a_ao = imgs[@backingInt(Shot.a_ao)].?;
        for (imgs) |maybe| if (maybe) |img| if (img.w != a_ao.w or img.h != a_ao.h) {
            self.fail("the shots differ in size", .{});
            return 1;
        };

        // Debug view: the map as it is.
        const w = a_ao.w;
        const h = a_ao.h;
        var sky_min: u8 = 255;
        for ([_][2]usize{ .{ w - 3, 3 }, .{ w / 2, 3 }, .{ w * 3 / 4, 3 } }) |p| {
            sky_min = @min(sky_min, a_ao.px[(p[1] * w + p[0]) * 4]);
        }
        // The open floor at the screen's bottom corners and edges: no vignette, no darker border.
        var floor_min: u8 = 255;
        for ([_][2]usize{ .{ 3, h - 3 }, .{ w - 3, h - 3 }, .{ w / 2, h - 3 }, .{ 1, h * 3 / 4 }, .{ w - 2, h * 3 / 4 } }) |p| {
            floor_min = @min(floor_min, a_ao.px[(p[1] * w + p[0]) * 4]);
        }
        log.debug("checks3d: ssao check: debug view: the sky reads {d} and the open floor at the border of the picture {d} (255 is occlusion 1)\n", .{ sky_min, floor_min });
        if (sky_min != 255) self.fail("the occlusion view shows {d} in the sky, wanted 255: something is still applied to it (tonemap, vignette, sky)", .{sky_min});
        if (floor_min < 253) self.fail("the occlusion view shows {d} on the open floor at the border of the picture, wanted 253 or more", .{floor_min});

        // Regions, from both pitches.
        for (regions) |r| {
            var ratio: [2]f32 = undefined;
            var mean: [2]f32 = undefined;
            for ([_]Pitch{ .a, .b }, 0..) |p, pi| {
                const img = imgs[@backingInt(if (p == .a) Shot.a_ao else Shot.b_ao)].?;
                const vp = self.vps[@backingInt(if (p == .a) Shot.a_ao else Shot.b_ao)];
                mean[pi] = regionMean(img, vp, r.patches);
                ratio[pi] = (1 - mean[pi]) / @max(1 - r.ref[pi], 1e-3);
            }
            const open = r.hi == 0;
            log.debug("checks3d: ssao check: {s}: occlusion {d:.3} (reference {d:.3}) at pitch {d:.2}, {d:.3} ({d:.3}) at pitch {d:.2}", .{ r.name, mean[0], r.ref[0], pitches[0], mean[1], r.ref[1], pitches[1] });
            if (open) {
                log.debug("\n", .{});
                for (mean, 0..) |mv, pi| if (mv < open_min) self.fail("{s} is {d:.3} bright in the occlusion view at pitch {d:.2}, wanted at least {d:.3}: a flat surface occludes itself", .{ r.name, mv, pitches[pi], open_min });
            } else {
                log.debug(", darkening {d:.2}x and {d:.2}x of the reference\n", .{ ratio[0], ratio[1] });
                for (ratio, 0..) |rv, pi| if (rv < r.lo or rv > r.hi) self.fail("{s} darkens {d:.2}x what the reference does at pitch {d:.2}, wanted {d:.2} to {d:.2}", .{ r.name, rv, pitches[pi], r.lo, r.hi });
            }
        }

        // Switched off: the lit picture of an open floor is what it is with the occlusion on (nothing occludes it).
        const open_floor = regions[0].patches;
        const on_a = lumaMean(imgs[@backingInt(Shot.a_on)].?, self.vps[@backingInt(Shot.a_on)], open_floor);
        const off_a = lumaMean(imgs[@backingInt(Shot.a_off)].?, self.vps[@backingInt(Shot.a_off)], open_floor);
        const on_b = lumaMean(imgs[@backingInt(Shot.b_on)].?, self.vps[@backingInt(Shot.b_on)], open_floor);
        const off_b = lumaMean(imgs[@backingInt(Shot.b_off)].?, self.vps[@backingInt(Shot.b_off)], open_floor);
        log.debug("checks3d: ssao check: an open floor is {d:.2} levels bright with the occlusion on and {d:.2} off at pitch {d:.2}, {d:.2} and {d:.2} at pitch {d:.2}\n", .{ on_a, off_a, pitches[0], on_b, off_b, pitches[1] });
        if (@abs(on_a - off_a) > open_levels or @abs(on_b - off_b) > open_levels) self.fail("the occlusion changes the open floor by {d:.2} and {d:.2} levels, wanted at most {d:.2}", .{ @abs(on_a - off_a), @abs(on_b - off_b), open_levels });
        const dark_a = lumaMean(imgs[@backingInt(Shot.a_on)].?, self.vps[@backingInt(Shot.a_on)], regions[4].patches);
        const dark_off = lumaMean(imgs[@backingInt(Shot.a_off)].?, self.vps[@backingInt(Shot.a_off)], regions[4].patches);
        log.debug("checks3d: ssao check: the floor beside the 1 m box is {d:.1} levels bright with the occlusion on, {d:.1} off\n", .{ dark_a, dark_off });
        if (dark_a > dark_off - 3) self.fail("the occlusion does not darken the floor at the foot of the box: {d:.1} on, {d:.1} off", .{ dark_a, dark_off });

        // Moving: the largest change of a block between two frames.
        const steps = blockSteps(.{ .on = true }) orelse return self.unreadable();
        const steps_off = blockSteps(.{ .on = false }) orelse return self.unreadable();
        const diff = blockStepsDiff() orelse return self.unreadable();
        log.debug("checks3d: ssao check: moving camera ({d:.3} rad a frame): the largest change of a 16 x 16 block between two frames is {d:.2} levels with the occlusion on, {d:.2} off, and {d:.2} for what it adds\n", .{ dyaw, steps, steps_off, diff });
        if (diff > max_block_step) self.fail("the occlusion adds a change of {d:.2} levels to a 16 x 16 block between two frames of a slow camera move, wanted at most {d:.2}", .{ diff, max_block_step });

        if (!self.failed) log.debug("checks3d: ssao check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }

    fn seriesPng(o: struct { on: bool, i: usize }) [:0]const u8 {
        const names = comptime common.shotGrid(series_n, dir ++ "ssao_move_{s}_{d}.png", .{ .{"off"}, .{"on"} });
        return names[@intFromBool(o.on)][o.i];
    }
};

/// The least a flat surface may read in the occlusion view (1 is open).
const open_min: f32 = 0.99;
/// The most the occlusion may change the lit picture of an open floor, in levels.
const open_levels: f32 = 1.0;
/// The most a 16 x 16 block may change between two frames because of the occlusion alone, in levels. The reference
/// renderer, with the same camera move on this scene, gives 2.28.
const max_block_step: f32 = 2.3;

fn setPitch(world: *ecs.World, pitch: f32) void {
    world.get(c3.ThirdPersonOrbit, common.byName(world, "orbit camera").?).?.pitch = pitch;
}

fn setYaw(world: *ecs.World, yaw: f32) void {
    world.get(c3.ThirdPersonOrbit, common.byName(world, "orbit camera").?).?.yaw = yaw;
}

fn setPasses(o: struct { gfx: *gfx.Gfx, on: bool }) void {
    const gx = o.gfx;
    for ([_][]const u8{ "ssao_depth", "ssao", "ssao_blur" }) |n| _ = gx.setPassEnabled(.{ .name = n, .on = o.on });
}

fn pixelOf(vp: m3.Mat4, at: Vec3, w: usize, h: usize) ?[2]usize {
    const clip = vp.transform4(at);
    if (clip.w <= 0) return null;
    const x = (clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(w));
    const y = (1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(h));
    if (x < 0 or y < 0 or x >= @as(f32, @floatFromInt(w)) or y >= @as(f32, @floatFromInt(h))) return null;
    return .{ @intFromFloat(x), @intFromFloat(y) };
}

/// The mean of the red channel (0 to 1) over the grid points of the patches that are in the picture.
fn regionMean(img: gfx.Rgba, vp: m3.Mat4, patches: []const Patch) f32 {
    return channelMean(.{ .img = img, .vp = vp, .patches = patches, .luma = false }) / 255;
}

fn lumaMean(img: gfx.Rgba, vp: m3.Mat4, patches: []const Patch) f32 {
    return channelMean(.{ .img = img, .vp = vp, .patches = patches, .luma = true });
}

fn channelMean(o: struct { img: gfx.Rgba, vp: m3.Mat4, patches: []const Patch, luma: bool }) f32 {
    var sum: f64 = 0;
    var n: f64 = 0;
    for (o.patches) |p| {
        var i: u8 = 0;
        while (i < p.nx) : (i += 1) {
            var j: u8 = 0;
            while (j < p.ny) : (j += 1) {
                var l: u8 = 0;
                while (l < p.nz) : (l += 1) {
                    const at = Vec3.v(Patch.at(p.x[0], p.x[1], p.nx, i), Patch.at(p.y[0], p.y[1], p.ny, j), Patch.at(p.z[0], p.z[1], p.nz, l));
                    const px = pixelOf(o.vp, at, o.img.w, o.img.h) orelse continue;
                    const base = (px[1] * o.img.w + px[0]) * 4;
                    sum += if (o.luma) 0.2126 * @as(f64, @floatFromInt(o.img.px[base])) + 0.7152 * @as(f64, @floatFromInt(o.img.px[base + 1])) + 0.0722 * @as(f64, @floatFromInt(o.img.px[base + 2])) else @floatFromInt(o.img.px[base]);
                    n += 1;
                }
            }
        }
    }
    return @floatCast(sum / @max(n, 1));
}

const Blocks = struct {
    const bs = 16;
    v: []f32,

    fn of(img: gfx.Rgba) ?Blocks {
        const nx = img.w / bs;
        const ny = img.h / bs;
        const v = e.fileio.uncounted.alloc(f32, nx * ny) catch return null;
        for (0..ny) |by| {
            for (0..nx) |bx| {
                var s: f32 = 0;
                var y = by * bs;
                while (y < by * bs + bs) : (y += 2) {
                    var x = bx * bs;
                    while (x < bx * bs + bs) : (x += 2) {
                        const o = (y * img.w + x) * 4;
                        s += 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
                    }
                }
                v[by * nx + bx] = s / 64.0;
            }
        }
        return .{ .v = v };
    }

    fn deinit(self: Blocks) void {
        e.fileio.uncounted.free(self.v);
    }
};

fn blocksAt(o: struct { on: bool, i: usize }) ?Blocks {
    const img = gfx.readImageFile(Check.seriesPng(.{ .on = o.on, .i = o.i })) orelse return null;
    defer img.deinit();
    return Blocks.of(img);
}

/// The largest change of a block between two frames of the series.
fn blockSteps(o: struct { on: bool }) ?f32 {
    var worst: f32 = 0;
    var prev = blocksAt(.{ .on = o.on, .i = 0 }) orelse return null;
    for (1..series_n) |i| {
        const cur = blocksAt(.{ .on = o.on, .i = i }) orelse {
            prev.deinit();
            return null;
        };
        for (cur.v, prev.v) |a, b| worst = @max(worst, @abs(a - b));
        prev.deinit();
        prev = cur;
    }
    prev.deinit();
    return worst;
}

/// The same for what the occlusion adds: the block of the picture with it minus the block without it.
fn blockStepsDiff() ?f32 {
    var worst: f32 = 0;
    var po = blocksAt(.{ .on = true, .i = 0 }) orelse return null;
    var pf = blocksAt(.{ .on = false, .i = 0 }) orelse return null;
    for (1..series_n) |i| {
        const co = blocksAt(.{ .on = true, .i = i }) orelse return null;
        const cf = blocksAt(.{ .on = false, .i = i }) orelse return null;
        for (co.v, cf.v, po.v, pf.v) |a, b, c, d| worst = @max(worst, @abs((a - b) - (c - d)));
        po.deinit();
        pf.deinit();
        po = co;
        pf = cf;
    }
    po.deinit();
    pf.deinit();
    return worst;
}
