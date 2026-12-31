//! Rendered check of `Terrain3D` (`checks3d --check=terrain`, needs a window and a GPU). `scenes/terrain.scene` has
//! a terrain of 128 x 128 m from `checks/terrain/heights.png` (`tools/make_terrain_check.py`): a ridge along z through
//! x = 0 on a floor, bumps on its far side that the coarser levels drop, and three layers the splat map gives by z
//! (blue to z = -24, green to z = 8, a red checker beyond). Its level 0 reaches the scene's `lod_distance`, 110 m; the
//! check takes that reach from the renderer. The check reads the grid through `render3d.terrain.Terrain` and shoots
//! six frames:
//!
//! - Top, from 140 m above: each layer shows where the splat map puts it, the checker's texture is bound, and on the
//!   blue layer the slope facing the sun, the floor and the slope facing away are lit in the order of their n.l.
//! - Side, from 120 m off the ridge, with and without the terrain: the ridge's outline against the sky is where the
//!   height grid puts the crest, to 2 pixels.
//! - Along the ridge, from 28 m up, 2 cm before and 2 cm after the farthest chunks change from level 0 to 1: the
//!   two frames differ in few pixels (no pop), and with the terrain hidden none of the pixels whose ray meets the
//!   bumps along the meeting line of the two levels shows the sky (no crack).
//!
//! `--run=turned` turns the terrain by pitch 10 and yaw 30 degrees and scales it by `turned_scale`, then checks the
//! top and side frames at the points of the grid moved with it: the drawn layers, light and outline are where
//! `Terrain.heightAt` puts the surface. It leaves out the frames along the ridge, which are placed for the grid as it
//! lies in the scene.
//!
//! `--run=nomorph` turns the vertices' sliding off (`Render3d.terrain_geomorph`): the chunks pop and crack, and the
//! check must fail.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const m3 = e.math3d;
const render3d = e.render3d;
const terrain = render3d.terrain;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;

const Shot = enum { top, side, side_sky, ridge_a, ridge_b, ridge_sky };
const shots = common.shotTags(Shot, 1, "zig-out/terrain_{s}{d}.png");

const ridge_eye = struct {
    const x: f32 = -16;
    const y: f32 = 28;
};
const nudge: f32 = 0.02;
const far_chunk = struct {
    const x0: u32 = 32;
    const z0: u32 = 96;
};
const meeting_z: f32 = 32;
const pop_limit = 250;
const pop_level = 24;
const turned_scale = Vec3.v(0.8, 1.1, 0.8);

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    no_morph: bool = false,
    turned: bool = false,
    vps: [shots.len]Mat4 = @splat(Mat4.identity),
    eyes: [shots.len]Vec3 = @splat(Vec3.v(0, 0, 0)),
    switch_z: f32 = 0,
    end0: f32 = 0,
    sun: [4]f32 = .{ 0, 0, 0, 0 },

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.no_morph = std.mem.eql(u8, run, "nomorph");
        self.turned = std.mem.eql(u8, run, "turned");
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 20 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            gx.r3d.terrain_geomorph = !self.no_morph;
            const ter = common.byName(world, "terrain") orelse return self.stop("the scene has no terrain");
            const t = terrain.Terrain.of(world, ter) orelse return self.stop("the terrain's grid does not load");
            self.end0 = for (gx.r3d.terrains.entries.items) |en| {
                if (en.entity.eql(ter)) break en.end0;
            } else return self.stop("the renderer has no entry for the terrain");
            self.switch_z = switchZ(t, self.end0);
            if (self.turned) {
                const tf = world.get(e.transform.Transform3D, ter).?;
                tf.rot = Quat.fromEuler(std.math.degreesToRadians(10), std.math.degreesToRadians(30), 0);
                tf.scale = turned_scale;
            }
        }
        const k = frames - self.t0;
        const per = 8;
        if (k < per * shots.len) {
            const s: Shot = @fromBackingInt(@intCast(k / per));
            if (k % per == 0) self.place(world, s);
            if (k % per == 6) {
                self.vps[@backingInt(s)] = gx.r3d.frame.vp;
                self.eyes[@backingInt(s)] = gx.r3d.frame.view.pos;
                self.sun = gx.r3d.sunDir();
                gx.requestScreenshot(shots[@backingInt(s)][0]);
            }
            return null;
        }
        if (k == per * shots.len + 4) return self.evaluate(world);
        return null;
    }

    fn stop(self: *Check, why: []const u8) u8 {
        self.fail("{s}", .{why});
        return 1;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL terrain: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn place(self: *Check, world: *ecs.World, s: Shot) void {
        const cam = common.byName(world, "check camera") orelse return;
        const t = world.get(e.transform.Transform3D, cam) orelse return;
        const ter = common.byName(world, "terrain") orelse return;
        world.get(terrain.Terrain3D, ter).?.visible = s != .side_sky and s != .ridge_sky;
        switch (s) {
            .top => {
                t.pos = Vec3.v(0, 140, 0);
                t.rot = Quat.lookRotation(Vec3.v(0, -1, 0), Vec3.v(0, 0, -1));
            },
            .side, .side_sky => {
                t.pos = Vec3.v(-120, 25, -35);
                t.rot = Quat.lookRotation(Vec3.v(1, -0.04, 0), Vec3.up);
            },
            .ridge_a, .ridge_b, .ridge_sky => {
                t.pos = Vec3.v(ridge_eye.x, ridge_eye.y, self.switch_z + if (s == .ridge_a) -nudge else nudge);
                t.rot = Quat.lookRotation(Vec3.v(0, -0.17, 1), Vec3.up);
            },
        }
    }

    fn evaluate(self: *Check, world: *ecs.World) u8 {
        var imgs: [shots.len]gfx.Rgba = undefined;
        var read: usize = 0;
        defer for (imgs[0..read]) |img| img.deinit();
        for (shots, 0..) |names, i| {
            imgs[i] = gfx.readImageFile(names[0]) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{names[0]});
                return 1;
            };
            read += 1;
            if (imgs[i].w != imgs[0].w or imgs[i].h != imgs[0].h) {
                self.fail("the shots differ in size", .{});
                return 1;
            }
        }
        const t = terrain.Terrain.of(world, common.byName(world, "terrain").?).?;
        self.checkTop(t, imgs[@backingInt(Shot.top)]);
        self.checkSide(t, imgs[@backingInt(Shot.side)], imgs[@backingInt(Shot.side_sky)]);
        if (!self.turned) self.checkRidge(t, imgs[@backingInt(Shot.ridge_a)], imgs[@backingInt(Shot.ridge_b)], imgs[@backingInt(Shot.ridge_sky)]);
        if (!self.failed) log.debug("checks3d: terrain check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn surface(t: terrain.Terrain, x: f32, z: f32) Vec3 {
        const p = t.at.pos.add(t.at.rot.rotate(Vec3.v(x, 0, z).mul(t.at.scale)));
        const up = t.up();
        return p.add(up.scale(t.heightAt(p).? - p.dot(up)));
    }

    fn checkTop(self: *Check, t: terrain.Terrain, img: gfx.Rgba) void {
        const vp = self.vps[@backingInt(Shot.top)];
        const Want = struct { x: f32, z: f32, ch: usize, what: []const u8 };
        const wants = [_]Want{
            .{ .x = -20, .z = -40, .ch = 2, .what = "the blue layer, z < -24" },
            .{ .x = 20, .z = -20, .ch = 1, .what = "the green layer, -24 < z < 8" },
            .{ .x = -20, .z = 40, .ch = 0, .what = "the red layer, z > 8" },
        };
        for (wants) |w| {
            const c = common.mean(img, common.pixelOf(vp, surface(t, w.x, w.z), img));
            const s = common.share(c, w.ch);
            log.debug("checks3d: terrain check: {s} at ({d}, {d}): {d:.0},{d:.0},{d:.0} share {d:.2}\n", .{ w.what, w.x, w.z, c[0], c[1], c[2], s });
            if (!(s > 0.42)) self.fail("{s} at x = {d}, z = {d} is not there: colour {d:.0},{d:.0},{d:.0}, share of its channel {d:.2}, wanted above 0.42", .{ w.what, w.x, w.z, c[0], c[1], c[2], s });
        }
        const checker = spread(img, common.pixelOf(vp, surface(t, -20, 40), img));
        const plain = spread(img, common.pixelOf(vp, surface(t, 20, -20), img));
        log.debug("checks3d: terrain check: luma spread on the checker layer {d:.2}, on a plain layer {d:.2}\n", .{ checker, plain });
        if (!(checker > 2 * plain + 3)) self.fail("the red layer's checker texture does not show: luma spread {d:.2}, the plain green layer's {d:.2}", .{ checker, plain });

        const to_sun = Vec3.v(self.sun[0], self.sun[1], self.sun[2]);
        const Lit = struct { x: f32, nl: f32 = 0, luma: f32 = 0 };
        var lit = [_]Lit{ .{ .x = -20 }, .{ .x = -52 }, .{ .x = 20 } };
        for (&lit) |*l| {
            const z: f32 = -40;
            l.nl = @max(t.normalAt(surface(t, l.x, z)).?.dot(to_sun), 0);
            l.luma = common.luma(common.mean(img, common.pixelOf(vp, surface(t, l.x, z), img)));
            log.debug("checks3d: terrain check: at x = {d} on the blue layer n.l {d:.3}, luma {d:.1}\n", .{ l.x, l.nl, l.luma });
        }
        std.sort.pdq(Lit, &lit, {}, struct {
            fn less(_: void, a: Lit, b: Lit) bool {
                return a.nl < b.nl;
            }
        }.less);
        for (lit[0 .. lit.len - 1], lit[1..]) |a, b| {
            if (b.nl - a.nl > 0.05 and !(b.luma > a.luma + 2)) self.fail("at x = {d} n.l is {d:.3} and the luma {d:.1}, at x = {d} n.l is {d:.3} and the luma {d:.1}: the light does not follow the slope", .{ a.x, a.nl, a.luma, b.x, b.nl, b.luma });
        }
        if (!(lit[2].luma - lit[0].luma > 15)) self.fail("the slopes of the ridge are lit alike: luma {d:.1} and {d:.1}", .{ lit[0].luma, lit[2].luma });
    }

    fn checkSide(self: *Check, t: terrain.Terrain, img: gfx.Rgba, sky: gfx.Rgba) void {
        const vp = self.vps[@backingInt(Shot.side)];
        for ([_]f32{ -50, -35, -20 }) |z| {
            const crest = surface(t, 0, z);
            const at = common.pixelOf(vp, crest, img);
            var row: ?i32 = null;
            var y = at[1] - 20;
            while (y <= at[1] + 20) : (y += 1) {
                if (differs(img, sky, .{ at[0], y }) > 12) {
                    row = y;
                    break;
                }
            }
            log.debug("checks3d: terrain check: the crest at z = {d}, {d:.2} m high, is at row {d} column {d}, the outline at row {?d}\n", .{ z, crest.y, at[1], at[0], row });
            const r = row orelse {
                self.fail("no outline of the ridge within 20 rows of its crest at z = {d} (row {d})", .{ z, at[1] });
                continue;
            };
            if (@abs(r - at[1]) > 2) self.fail("the outline of the ridge at z = {d} is at row {d}, its crest at row {d}: more than 2 rows apart", .{ z, r, at[1] });
        }
    }

    fn checkRidge(self: *Check, t: terrain.Terrain, a: gfx.Rgba, b: gfx.Rgba, sky: gfx.Rgba) void {
        const vp = self.vps[@backingInt(Shot.ridge_b)];
        const far_row = common.pixelOf(vp, surface(t, ridge_eye.x, 20), b)[1];
        var popped: usize = 0;
        for (0..@as(usize, @intCast(std.math.clamp(far_row, 0, @as(i32, @intCast(b.h)))))) |y| for (0..b.w) |x| {
            const at = [2]i32{ @intCast(x), @intCast(y) };
            if (differs(b, sky, at) > 8 and differs(a, b, at) > pop_level) popped += 1;
        };
        log.debug("checks3d: terrain check: {d} pixels differ by more than {d} levels between the two frames along the ridge ({d} cm apart, at z = {d:.2})\n", .{ popped, pop_level, nudge * 200, self.switch_z });
        if (popped > pop_limit) self.fail("{d} pixels change by more than {d} levels when the camera steps {d} cm across a change of level: a pop (at most {d})", .{ popped, pop_level, nudge * 200, pop_limit });

        const eye = self.eyes[@backingInt(Shot.ridge_b)];
        const inv = vp.inverse();
        var inside: usize = 0;
        var cracks: usize = 0;
        const w: i32 = @intCast(b.w);
        const h: i32 = @intCast(b.h);
        var rows = [2]i32{ h, 0 };
        var lx: f32 = -64;
        while (lx <= 64) : (lx += 4) {
            const r = common.pixelOf(vp, surface(t, lx, meeting_z), b)[1];
            rows = .{ @min(rows[0], r), @max(rows[1], r) };
        }
        const lift: f32 = 0.7;
        var y = @max(rows[0] - 30, 2);
        while (y < @min(rows[1] + 30, h - 2)) : (y += 1) {
            var x: i32 = 2;
            while (x < w - 2) : (x += 1) {
                const hit = rayHit(.{ .t = t, .inv = inv, .eye = eye, .w = w, .h = h, .x = x, .y = y, .lift = 0 }) orelse continue;
                if (hit.z < meeting_z - 6 or hit.z > meeting_z + 6) continue;
                const around = [_][2]i32{ .{ 0, 0 }, .{ -2, 0 }, .{ 2, 0 }, .{ 0, -2 }, .{ 0, 2 } };
                const all = for (around) |o| {
                    if (rayHit(.{ .t = t, .inv = inv, .eye = eye, .w = w, .h = h, .x = x + o[0], .y = y + o[1], .lift = lift }) == null) break false;
                } else true;
                if (!all) continue;
                inside += 1;
                if (differs(b, sky, .{ x, y }) < 8) cracks += 1;
            }
        }
        log.debug("checks3d: terrain check: {d} pixels see the bumps along the meeting line of levels 0 and 1, {d} of them the sky\n", .{ inside, cracks });
        if (inside < 500) self.fail("only {d} pixels see the meeting line of levels 0 and 1; the view along the ridge is off", .{inside});
        if (cracks > 0) self.fail("{d} of {d} pixels that see the meeting line of levels 0 and 1 show the sky: a crack", .{ cracks, inside });
    }
};

fn switchZ(t: terrain.Terrain, end0: f32) f32 {
    var top: f32 = -std.math.inf(f32);
    for (far_chunk.z0..far_chunk.z0 + 33) |j| for (far_chunk.x0..far_chunk.x0 + 33) |i| {
        top = @max(top, t.samplePos(@intCast(i), @intCast(j)).y);
    };
    const near_z = t.samplePos(0, far_chunk.z0).z;
    const up = @max(ridge_eye.y - top, 0);
    return near_z - @sqrt(end0 * end0 - up * up);
}

fn rayHit(o: struct { t: terrain.Terrain, inv: Mat4, eye: Vec3, w: i32, h: i32, x: i32, y: i32, lift: f32 }) ?Vec3 {
    const nx = (@as(f32, @floatFromInt(o.x)) + 0.5) / @as(f32, @floatFromInt(o.w)) * 2 - 1;
    const ny = 1 - (@as(f32, @floatFromInt(o.y)) + 0.5) / @as(f32, @floatFromInt(o.h)) * 2;
    const q = o.inv.transform4(Vec3.v(nx, ny, 0.5));
    const dir = Vec3.v(q.x / q.w, q.y / q.w, q.z / q.w).sub(o.eye).normalized();
    var d: f32 = 20;
    while (d < 260) : (d += 0.1) {
        const p = o.eye.add(dir.scale(d)).add(Vec3.v(0, o.lift, 0));
        const hgt = o.t.heightAt(p) orelse continue;
        if (p.y <= hgt) return p;
    }
    return null;
}

fn differs(a: gfx.Rgba, b: gfx.Rgba, at: [2]i32) u8 {
    const o = (@as(usize, @intCast(at[1])) * a.w + @as(usize, @intCast(at[0]))) * 4;
    var d: u8 = 0;
    for (0..3) |ch| d = @max(d, @max(a.px[o + ch], b.px[o + ch]) - @min(a.px[o + ch], b.px[o + ch]));
    return d;
}

fn spread(img: gfx.Rgba, at: [2]i32) f32 {
    var sum: f32 = 0;
    var sq: f32 = 0;
    var n: f32 = 0;
    var j: i32 = -10;
    while (j <= 10) : (j += 1) {
        var i: i32 = -10;
        while (i <= 10) : (i += 1) {
            const xx: usize = @intCast(std.math.clamp(at[0] + i, 0, @as(i32, @intCast(img.w)) - 1));
            const yy: usize = @intCast(std.math.clamp(at[1] + j, 0, @as(i32, @intCast(img.h)) - 1));
            const o = (yy * img.w + xx) * 4;
            const l = common.luma(.{ @floatFromInt(img.px[o]), @floatFromInt(img.px[o + 1]), @floatFromInt(img.px[o + 2]) });
            sum += l;
            sq += l * l;
            n += 1;
        }
    }
    const mean = sum / n;
    return @sqrt(@max(sq / n - mean * mean, 0));
}
