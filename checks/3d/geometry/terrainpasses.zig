//! Rendered checks of a terrain in the passes besides its colour (needs a window and a GPU): the `ssr` stage's mesh
//! pass, the velocity of temporal antialiasing and SDFGI.
//!
//! `scenes/terrainpasses.scene` has a terrain of 32 x 32 m from `checks/terrain/grooves.png`
//! (`tools/make_terrain_check.py`), a sample every 0.25 m: a ridge along x with grooves 1 m deep down the samples of
//! odd x, which every coarser level of detail fills, so near the end of level 0 they slide up out of the ridge. A
//! mirror floor lies in front of it. The checks take the reach of level 0 from the renderer and work out where each
//! vertex of a groove has slid to as the terrain's documentation says: a vertex at distance `d` from the eye, of a
//! level that ends at `end`, slides the share `clamp((d - 3/4 end) / (1/4 end), 0, 1)` of the way.
//!
//! - `terrainssr`: the camera stands before the ridge where the crest's grooves have slid most of the way, and the
//!   crest shows in the mirror through the `ssr` stage. The check shoots the picture, then again with the sliding off.
//!   The stage blurs the image in the mirror, so each of nine grooves is measured in both shots: how many rows higher
//!   the sky starts in the groove than on the ridges beside it. Slid, the groove must be shallower than unslid by
//!   `ssr_share` of the rows the slide fills (worked out from the geometry): the stage's depth is the slid ridge.
//! - `terrainmotion`: with TAA and the velocity view, the camera backs away from the ridge, so the grooves slide up
//!   as it goes. Down the groove in the middle of the picture, the upward motion of each vertex of the groove less
//!   that of the two ridges beside it is what the slide gives, to `motion_share` of it.
//!
//! `--run=nomorph` of each turns the vertices' sliding off from the start (`Render3d.terrain_geomorph`): the depth
//! and the motion are those of the unslid grooves, and the check must fail.
//!
//! - `terraingi`: `scenes/terraingi.scene` is a flat terrain of a red layer and a blue one, its splat map all red,
//!   and a white wall standing on it, its face to the camera in the shade. With SDFGI the face is redder than once
//!   the terrain has moved away (the terrain bounces light), bluer once the splat map is all blue and `Data.changed`
//!   names it (the change reaches SDFGI), and the move is seen too (a transform change reaches it). `--run=nochange`
//!   changes the splat map without `changed`: the face keeps its red, and the check must fail.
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

const crest_row: u32 = 80;
const middle_groove: u32 = 65;
const ssr_slid: f32 = 0.6;
const eye_height: f32 = 1.5;
const ssr_least_rows = 12;
const ssr_resolved: f32 = 0.4;
const ssr_share: f32 = 0.4;
const motion_share: f32 = 0.35;
const motion_least: f32 = 12;
const motion_speed: f32 = 0.4;
const motion_frames: u32 = 24;
const gi_bounce: f32 = 0.05;
const gi_recolor: f32 = 0.08;

fn place(world: *ecs.World, pos: Vec3, look_at: Vec3) void {
    const cam = common.byName(world, "check camera") orelse return;
    const t = world.get(e.transform.Transform3D, cam) orelse return;
    t.pos = pos;
    t.rot = Quat.lookRotation(look_at.sub(pos).normalized(), Vec3.up);
}

fn worldOf(t: terrain.Terrain, local: Vec3) Vec3 {
    return t.at.pos.add(t.at.rot.rotate(local.mul(t.at.scale)));
}

fn dropOf(d: *const terrain.Data, i: u32, j: u32) f32 {
    const odd_x = i % 2 == 1;
    const odd_z = j % 2 == 1;
    const target = if (odd_x and odd_z)
        0.5 * (d.height(i - 1, j - 1) + d.height(i + 1, j + 1))
    else if (odd_x)
        0.5 * (d.height(i - 1, j) + d.height(i + 1, j))
    else if (odd_z)
        0.5 * (d.height(i, j - 1) + d.height(i, j + 1))
    else
        d.height(i, j);
    return target - d.height(i, j);
}

fn shareOf(t: terrain.Terrain, o: Slide) f32 {
    return std.math.clamp((t.samplePos(o.i, o.j).sub(o.eye).length() - 0.75 * o.end0) / (0.25 * o.end0), 0, 1);
}

const Slide = struct { end0: f32, eye: Vec3, i: u32, j: u32 };

fn slid(t: terrain.Terrain, o: Slide) Vec3 {
    const k = shareOf(t, o);
    var local = t.localPos(o.i, o.j);
    local.y += dropOf(t.data, o.i, o.j) * k;
    return worldOf(t, local);
}

fn reachOf(gx: *gfx.Gfx, ter: ecs.Entity) ?f32 {
    for (gx.r3d.terrains.entries.items) |en| if (en.entity.eql(ter)) return en.end0;
    return null;
}

fn pixel(img: gfx.Rgba, at: [2]i32) [3]f32 {
    const x: usize = @intCast(std.math.clamp(at[0], 0, @as(i32, @intCast(img.w)) - 1));
    const y: usize = @intCast(std.math.clamp(at[1], 0, @as(i32, @intCast(img.h)) - 1));
    const o = (y * img.w + x) * 4;
    return .{ @floatFromInt(img.px[o]), @floatFromInt(img.px[o + 1]), @floatFromInt(img.px[o + 2]) };
}

fn distance(a: [3]f32, b: [3]f32) f32 {
    return @sqrt((a[0] - b[0]) * (a[0] - b[0]) + (a[1] - b[1]) * (a[1] - b[1]) + (a[2] - b[2]) * (a[2] - b[2]));
}

pub const ssr = struct {
    const shot = "zig-out/terrainssr.png";
    const shot_flat = "zig-out/terrainssr_unslid.png";

    pub const Check = struct {
        t0: u32 = 0,
        failed: bool = false,
        no_morph: bool = false,
        end0: f32 = 0,
        eye: Vec3 = .{},
        vp: Mat4 = Mat4.identity,

        pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
            self.no_morph = std.mem.eql(u8, run, "nomorph");
        }

        pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
            const gx = gfx.Gfx.of(world).?;
            if (tick_count < 20 or frames < 4) return null;
            if (self.t0 == 0) {
                self.t0 = frames;
                gx.r3d.terrain_geomorph = !self.no_morph;
                const ter = common.byName(world, "terrain") orelse return self.stop("the scene has no terrain");
                const t = terrain.Terrain.of(world, ter) orelse return self.stop("the terrain's grid does not load");
                self.end0 = reachOf(gx, ter) orelse return self.stop("the renderer has no entry for the terrain");
                const crest = t.samplePos(middle_groove, crest_row);
                const d = (0.75 + 0.25 * ssr_slid) * self.end0;
                const rise = crest.y - eye_height;
                self.eye = Vec3.v(crest.x, eye_height, crest.z - @sqrt(d * d - rise * rise));
                place(world, self.eye, Vec3.v(crest.x, 0.2, crest.z));
            }
            switch (frames - self.t0) {
                10 => {
                    self.vp = gx.r3d.frame.vp;
                    gx.requestScreenshot(shot);
                },
                12 => gx.r3d.terrain_geomorph = false,
                20 => gx.requestScreenshot(shot_flat),
                24 => return self.evaluate(world),
                else => {},
            }
            return null;
        }

        fn stop(self: *Check, why: []const u8) u8 {
            self.fail("{s}", .{why});
            return 1;
        }

        fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
            log.err("checks3d: FAIL terrainssr: " ++ fmt ++ "\n", args);
            self.failed = true;
        }

        fn evaluate(self: *Check, world: *ecs.World) u8 {
            const img = gfx.readImageFile(shot) orelse return self.stop("cannot read " ++ shot ++ " (a screenshot needs Metal, or a GL build)");
            defer img.deinit();
            const flat_img = gfx.readImageFile(shot_flat) orelse return self.stop("cannot read " ++ shot_flat);
            defer flat_img.deinit();
            const t = terrain.Terrain.of(world, common.byName(world, "terrain").?).?;
            const vp = self.vp;
            const ridge = pixel(img, common.pixelOf(vp, mirrored(t.samplePos(middle_groove - 1, crest_row - 8)), img));
            const sky = pixel(img, common.pixelOf(vp, mirrored(t.samplePos(middle_groove, crest_row).add(Vec3.v(0, 1.5, 0))), img));
            log.debug("checks3d: terrainssr check: in the mirror the ridge is {d:.0},{d:.0},{d:.0}, the sky {d:.0},{d:.0},{d:.0}\n", .{ ridge[0], ridge[1], ridge[2], sky[0], sky[1], sky[2] });
            if (distance(ridge, sky) < 40) return self.stop("the ridge and the sky look alike in the mirror");
            var shown: usize = 0;
            var g: i32 = -4;
            while (g <= 4) : (g += 1) {
                const i: u32 = @intCast(@as(i32, middle_groove) + 2 * g);
                const drawn = slid(t, .{ .end0 = self.end0, .eye = self.eye, .i = i, .j = crest_row });
                const at_drawn = common.pixelOf(vp, mirrored(drawn), img);
                const at_flat = common.pixelOf(vp, mirrored(t.samplePos(i, crest_row)), img);
                const at_left = common.pixelOf(vp, mirrored(t.samplePos(i - 1, crest_row)), img);
                const at_right = common.pixelOf(vp, mirrored(t.samplePos(i + 1, crest_row)), img);
                const ridges: f32 = @floatFromInt(at_left[1] + at_right[1]);
                const want_drawn = 0.5 * ridges - @as(f32, @floatFromInt(at_drawn[1]));
                const want_flat = 0.5 * ridges - @as(f32, @floatFromInt(at_flat[1]));
                const scan: Scan = .{ .from = common.pixelOf(vp, Vec3.v(drawn.x, 0, drawn.z), img)[1], .to = @max(at_left[1], at_right[1]) + 40, .ridge = ridge, .sky = sky, .x = .{ at_left[0], at_drawn[0], at_right[0] } };
                const got = scan.depth(img);
                const got_flat = scan.depth(flat_img);
                log.debug("checks3d: terrainssr check: groove at column {d}: in the mirror {d:.1} rows deep, {d:.1} with the sliding off; the geometry gives {d:.1} slid and {d:.1} unslid\n", .{ i, got, got_flat, want_drawn, want_flat });
                if (want_flat - want_drawn < ssr_least_rows) {
                    self.fail("the groove at column {d} is {d:.1} rows deep in the mirror slid and {d:.1} unslid, wanted {d} rows between them: the view is off", .{ i, want_drawn, want_flat, ssr_least_rows });
                    continue;
                }
                if (!(got_flat > ssr_resolved * want_flat)) {
                    self.fail("with the sliding off the groove at column {d} is {d:.1} rows deep in the mirror, wanted more than {d:.0}% of {d:.1}: the reflection does not resolve it", .{ i, got_flat, ssr_resolved * 100, want_flat });
                    continue;
                }
                const least = ssr_share * (want_flat - want_drawn);
                if (got_flat - got >= least) shown += 1 else self.fail("in the mirror the groove at column {d} is {d:.1} rows deep, {d:.1} with the sliding off: wanted it at least {d:.1} rows shallower (the slide fills {d:.1} rows), so the ssr stage drew it unslid", .{ i, got, got_flat, least, want_flat - want_drawn });
            }
            log.debug("checks3d: terrainssr check: {d} of 9 grooves are shallower in the mirror when they slide\n", .{shown});
            if (!self.failed) log.debug("checks3d: terrainssr check ok\n", .{});
            return if (self.failed) 1 else 0;
        }
    };

    fn mirrored(p: Vec3) Vec3 {
        return Vec3.v(p.x, -p.y, p.z);
    }

    const Scan = struct {
        from: i32,
        to: i32,
        ridge: [3]f32,
        sky: [3]f32,
        x: [3]i32,

        fn depth(sc: Scan, img: gfx.Rgba) f32 {
            var rows: [3]f32 = undefined;
            for (sc.x, &rows) |x, *r| r.* = @floatFromInt(sc.edgeRow(img, x));
            return 0.5 * (rows[0] + rows[2]) - rows[1];
        }

        fn edgeRow(sc: Scan, img: gfx.Rgba, x: i32) i32 {
            var y = sc.from;
            while (y < sc.to) : (y += 1) {
                const c = pixel(img, .{ x, y });
                if (distance(c, sc.sky) < distance(c, sc.ridge)) return y;
            }
            return sc.to;
        }
    };
};

pub const motion = struct {
    const shot = "zig-out/terrainmotion.png";

    pub const Check = struct {
        t0: u32 = 0,
        failed: bool = false,
        no_morph: bool = false,
        end0: f32 = 0,
        start_eye: Vec3 = .{},
        look: Vec3 = .{},
        cur_vp: Mat4 = Mat4.identity,
        prev_vp: Mat4 = Mat4.identity,
        eye: Vec3 = .{},
        prev_eye: Vec3 = .{},
        scale: f32 = 40,

        pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
            self.no_morph = std.mem.eql(u8, run, "nomorph");
        }

        pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
            const gx = gfx.Gfx.of(world).?;
            if (tick_count < 20 or frames < 4) return null;
            if (self.t0 == 0) {
                self.t0 = frames;
                gx.r3d.terrain_geomorph = !self.no_morph;
                const ter = common.byName(world, "terrain") orelse return self.stop("the scene has no terrain");
                const t = terrain.Terrain.of(world, ter) orelse return self.stop("the terrain's grid does not load");
                self.end0 = reachOf(gx, ter) orelse return self.stop("the renderer has no entry for the terrain");
                const face = t.samplePos(middle_groove, crest_row - 10);
                const d = 0.85 * self.end0 - motion_speed * @as(f32, @floatFromInt(motion_frames));
                self.start_eye = Vec3.v(face.x, face.y + 1.5, face.z - d);
                self.look = face;
            }
            const k = frames - self.t0;
            if (k == 0) {
                common.setPass(.{ .gfx = gx, .name = "taa", .on = true });
                common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true });
            }
            if (k <= motion_frames) place(world, self.start_eye.sub(Vec3.v(0, 0, motion_speed * @as(f32, @floatFromInt(k)))), self.look.sub(Vec3.v(0, 0, motion_speed * @as(f32, @floatFromInt(k)))));
            if (k == motion_frames - 1) gx.requestScreenshot(shot);
            if (k == motion_frames) {
                self.cur_vp = gx.r3d.taa.vp;
                self.prev_vp = gx.r3d.taa.prev_vp;
                self.eye = gx.r3d.taa.eye;
                self.prev_eye = gx.r3d.taa.prev_eye;
            }
            if (k == motion_frames + 4) return self.evaluate(world);
            return null;
        }

        fn stop(self: *Check, why: []const u8) u8 {
            self.fail("{s}", .{why});
            return 1;
        }

        fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
            log.err("checks3d: FAIL terrainmotion: " ++ fmt ++ "\n", args);
            self.failed = true;
        }

        fn levels(self: *const Check, now: Vec3, before: Vec3) f32 {
            const a = self.cur_vp.transform4(now);
            const b = self.prev_vp.transform4(before);
            return (a.y / a.w - b.y / b.w) * 0.5 * self.scale * 255;
        }

        fn evaluate(self: *Check, world: *ecs.World) u8 {
            const img = gfx.readImageFile(shot) orelse return self.stop("cannot read " ++ shot ++ " (a screenshot needs Metal, or a GL build)");
            defer img.deinit();
            const t = terrain.Terrain.of(world, common.byName(world, "terrain").?).?;
            var judged: usize = 0;
            var j: u32 = crest_row - 20;
            while (j <= crest_row - 2) : (j += 2) {
                var want: f32 = 0;
                var unslid: f32 = 0;
                var got: f32 = 0;
                for ([_]u32{ middle_groove, middle_groove - 1, middle_groove + 1 }, [_]f32{ 1, -0.5, -0.5 }) |i, wgt| {
                    const now = slid(t, .{ .end0 = self.end0, .eye = self.eye, .i = i, .j = j });
                    const before = slid(t, .{ .end0 = self.end0, .eye = self.prev_eye, .i = i, .j = j });
                    const stale = slid(t, .{ .end0 = self.end0, .eye = self.eye, .i = i, .j = j });
                    want += wgt * self.levels(now, before);
                    unslid += wgt * self.levels(now, stale);
                    got += wgt * (pixel(img, common.pixelOf(self.cur_vp, now, img))[1] - 127.5);
                }
                log.debug("checks3d: terrainmotion check: row {d}: the groove moves up {d:.1} levels more than the ridges beside it, the slide gives {d:.1}, without it {d:.1}\n", .{ j, got, want, unslid });
                const k_now = shareOf(t, .{ .end0 = self.end0, .eye = self.eye, .i = middle_groove, .j = j });
                const k_before = shareOf(t, .{ .end0 = self.end0, .eye = self.prev_eye, .i = middle_groove, .j = j });
                if (@abs(want - unslid) < motion_least or @min(k_now, k_before) < 0.05 or @max(k_now, k_before) > 0.95) continue;
                judged += 1;
                log.debug("checks3d: terrainmotion check: row {d}: off by {d:.0}% of the slide\n", .{ j, @abs(got - want) / @abs(want - unslid) * 100 });
                if (!(@abs(got - want) <= motion_share * @abs(want - unslid))) self.fail("at row {d} the groove moves up {d:.1} levels more than the ridges beside it, the slide gives {d:.1} (without it {d:.1}): more than {d:.0}% of the slide off", .{ j, got, want, unslid, motion_share * 100 });
            }
            log.debug("checks3d: terrainmotion check: {d} rows of the groove judged\n", .{judged});
            if (judged < 3) self.fail("only {d} rows of the groove slide by {d:.0} levels or more in the shot, wanted 3: the view is off", .{ judged, motion_least });
            if (!self.failed) log.debug("checks3d: terrainmotion check ok\n", .{});
            return if (self.failed) 1 else 0;
        }
    };
};

pub const gi = struct {
    const Shot = enum { red, blue, away };
    const shots = common.shotTags(Shot, 1, "zig-out/terraingi_{s}{d}.png");
    const settle = 90;
    const face_point = Vec3.v(0, 0.5, -0.16);

    pub const Check = struct {
        t0: u32 = 0,
        failed: bool = false,
        no_change: bool = false,
        vp: Mat4 = Mat4.identity,

        pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
            self.no_change = std.mem.eql(u8, run, "nochange");
        }

        pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
            const gx = gfx.Gfx.of(world).?;
            if (tick_count < 20 or frames < 4) return null;
            if (self.t0 == 0) {
                self.t0 = frames;
                place(world, Vec3.v(0, 1.4, -5), Vec3.v(0, 0.8, 0));
            }
            const ter = common.byName(world, "terrain") orelse return self.stop("the scene has no terrain");
            const k = frames - self.t0;
            switch (k) {
                settle => {
                    self.vp = gx.r3d.frame.vp;
                    gx.requestScreenshot(shots[@backingInt(Shot.red)][0]);
                },
                settle + 2 => {
                    const t = terrain.Terrain.of(world, ter) orelse return self.stop("the terrain's grid does not load");
                    var px = t.data.splat;
                    while (px.len >= 4) : (px = px[4..]) px[0..4].* = .{ 0, 255, 0, 0 };
                    if (!self.no_change) t.data.changed(.{});
                },
                2 * settle => gx.requestScreenshot(shots[@backingInt(Shot.blue)][0]),
                2 * settle + 2 => world.get(e.transform.Transform3D, ter).?.pos.y = -300,
                3 * settle => gx.requestScreenshot(shots[@backingInt(Shot.away)][0]),
                3 * settle + 4 => return self.evaluate(),
                else => {},
            }
            return null;
        }

        fn stop(self: *Check, why: []const u8) u8 {
            self.fail("{s}", .{why});
            return 1;
        }

        fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
            log.err("checks3d: FAIL terraingi: " ++ fmt ++ "\n", args);
            self.failed = true;
        }

        fn evaluate(self: *Check) u8 {
            var c: [shots.len][3]f32 = undefined;
            for (shots, &c) |names, *col| {
                const img = gfx.readImageFile(names[0]) orelse return self.stop("cannot read a shot (a screenshot needs Metal, or a GL build)");
                defer img.deinit();
                col.* = common.mean(img, common.pixelOf(self.vp, face_point, img));
            }
            for (std.enums.values(Shot), c) |s, col| log.debug("checks3d: terraingi check: the face of the wall, {t}: {d:.1},{d:.1},{d:.1}\n", .{ s, col[0], col[1], col[2] });
            const red = c[@backingInt(Shot.red)];
            const blue = c[@backingInt(Shot.blue)];
            const away = c[@backingInt(Shot.away)];
            const bounce = common.share(red, 0) - common.share(away, 0);
            log.debug("checks3d: terraingi check: the share of red on the face is {d:.3} more over the red terrain than with the terrain away\n", .{bounce});
            if (!(bounce > gi_bounce)) self.fail("the face of the wall is {d:.3} more red over the red terrain than with the terrain away, wanted more than {d:.2}: SDFGI does not bounce the terrain's light", .{ bounce, gi_bounce });
            const recolor = common.share(red, 0) - common.share(blue, 0);
            log.debug("checks3d: terraingi check: the share of red on the face is {d:.3} less once the splat map is blue\n", .{recolor});
            if (!(recolor > gi_recolor)) self.fail("the face of the wall is {d:.3} less red once the splat map is all blue, wanted more than {d:.2}: the change of the splat map did not reach SDFGI", .{ recolor, gi_recolor });
            const moved = common.share(blue, 2) - common.share(away, 2);
            log.debug("checks3d: terraingi check: the share of blue on the face is {d:.3} more over the blue terrain than with the terrain away\n", .{moved});
            if (!(moved > gi_bounce)) self.fail("the face of the wall is {d:.3} more blue over the blue terrain than with the terrain moved away, wanted more than {d:.2}: the move of the terrain did not reach SDFGI, or the blue did not", .{ moved, gi_bounce });
            if (!self.failed) log.debug("checks3d: terraingi check ok\n", .{});
            return if (self.failed) 1 else 0;
        }
    };
};
