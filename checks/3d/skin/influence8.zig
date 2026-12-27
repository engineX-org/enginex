//! Rendered check of vertices with 8 joint influences: `checks3d --check=influence8 [--run=four]`, needs a window and a GPU.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;
const Mat4 = e.math3d.Mat4;
const Rows = render3d.anim.Rows;

pub const Mutation = enum { none, four };

const joints = 8;
const n_ent = 2;
const names = [n_ent][]const u8{ "ribbon1", "ribbon2" };
const xs = [n_ent]f32{ -4.5, 3.5 };
const ground_y: f32 = -2.5;
const png = struct {
    const bg = "zig-out/influence8_bg.png";
    const rest = "zig-out/influence8_rest.png";
    const spread = "zig-out/influence8_spread.png";
    const shadow = "zig-out/influence8_shadow.png";
    const vel_still = "zig-out/influence8_vel_still.png";
    const vel_move = "zig-out/influence8_vel_move.png";
};
const diff_min: i32 = 30;
const patch = 2;
const dt: f32 = 1.0 / 60.0;

const Px = [2]i32;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    done_at: u32 = 0,
    rest_pal: [joints]Rows = undefined,
    pal: [n_ent][joints]Rows = undefined,
    pal_move: [n_ent][joints]Rows = undefined,
    pal_prev: [n_ent][joints]Rows = undefined,
    rings: usize = 0,
    vp: Mat4 = Mat4.identity,
    light: Vec3 = Vec3.v(0, -0.866, -0.5),
    move_at: u32 = 0,
    mutation: Mutation = .none,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.mutation = std.meta.stringToEnum(Mutation, run) orelse .none;
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 10 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        const first = common.byName(world, names[0]) orelse return self.bail("the scene has no ribbon1");
        const mr0 = world.get(render3d.Mesh3D, first).?;
        if (mr0.rt.asset == render3d.assets.invalid) return if (k > 30) self.bail("the ribbon model did not load") else null;
        placeCamera(world);
        if (k == 0) {
            if (!self.setup(e.Assets.of(world).?, mr0)) return 1;
            if (self.mutation == .four) render3d.render.skin_influence_cap = 4;
            common.setPass(.{ .gfx = gx, .name = "taa", .on = false });
            common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false });
            showRibbons(.{ .world = world, .on = false });
        }
        switch (k) {
            4 => gx.requestScreenshot(png.bg),
            8 => showRibbons(.{ .world = world, .on = true }),
            12 => {
                self.vp = render3d.render.frame.vp;
                gx.requestScreenshot(png.rest);
            },
            16 => for (names) |n| animOf(world, n).playOnce("Spread", 0),
            else => {},
        }
        if (k > 16 and self.done_at == 0) {
            var all = true;
            for (names, 0..) |n, i| {
                const an = animOf(world, n);
                if (i % 2 == 1) {
                    if (an.cur.time >= 0.5) an.paused = true;
                    all = all and an.paused;
                } else all = all and an.finished();
            }
            if (all) self.done_at = k;
            if (k > 120 and !all) return self.bail("the clips Spread did not reach their ends");
        }
        if (self.done_at == 0) return null;
        const d = k - self.done_at;
        switch (d) {
            4 => {
                self.vp = render3d.render.frame.vp;
                self.palettes(world, &self.pal, null);
                gx.requestScreenshot(png.spread);
            },
            12 => setShadows(.{ .world = world, .on = true }),
            20 => gx.requestScreenshot(png.shadow),
            22 => {
                setShadows(.{ .world = world, .on = false });
                common.setPass(.{ .gfx = gx, .name = "taa", .on = true });
                common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true });
            },
            38 => gx.requestScreenshot(png.vel_still),
            40 => {
                const an = animOf(world, names[0]);
                an.playOnce("Spread", 0);
                an.speed = 3;
                self.move_at = k;
            },
            else => {},
        }
        if (d == 48) {
            self.vp = render3d.render.frame.vp;
            self.palettes(world, &self.pal_move, &self.pal_prev);
            gx.requestScreenshot(png.vel_move);
        }
        if (d == 50) {
            common.setPass(.{ .gfx = gx, .name = "taa", .on = false });
            common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false });
        }
        if (d == 62) return self.evaluate(world);
        return null;
    }

    fn bail(self: *Check, msg: []const u8) u8 {
        self.fail("{s}", .{msg});
        return 1;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn setup(self: *Check, loaded: *e.Assets, mr: *const render3d.Mesh3D) bool {
        const md = &loaded.models.get(mr.rt.asset).model;
        const sk = if (md.skeleton) |*s| s else {
            self.fail("the model has no skeleton", .{});
            return false;
        };
        if (sk.joints != joints) {
            self.fail("the model has {d} joints, wanted {d}", .{ sk.joints, joints });
            return false;
        }
        const mesh = &md.meshes[0];
        if (mesh.influences() != 8 or mesh.skin_vertices1.len != mesh.vertices.len) {
            self.fail("the model has {d} influences per vertex, wanted 8", .{mesh.influences()});
            return false;
        }
        if (md.clipIndex("Spread") == null) {
            self.fail("the model has no clip Spread", .{});
            return false;
        }
        self.rings = mesh.vertices.len / 2;
        var arena: render3d.anim.skeleton_pose.PoseArena = undefined;
        arena.reset();
        sk.palette(arena.pose(sk), &self.rest_pal);
        return true;
    }

    fn palettes(self: *Check, world: *ecs.World, now: *[n_ent][joints]Rows, before: ?*[n_ent][joints]Rows) void {
        _ = self;
        const mr = world.get(render3d.Mesh3D, common.byName(world, names[0]).?).?;
        const md = &e.Assets.of(world).?.models.get(mr.rt.asset).model;
        const sk = &md.skeleton.?;
        const clip = &md.clips[md.clipIndex("Spread").?];
        for (names, 0..) |n, i| {
            const an = animOf(world, n);
            var arena: render3d.anim.skeleton_pose.PoseArena = undefined;
            arena.reset();
            const pose = arena.pose(sk);
            clip.baked.sample(pose, if (an.finished()) clip.duration else an.cur.time);
            sk.palette(pose, &now[i]);
            if (before) |bp| {
                const prev_pose = arena.pose(sk);
                const t = if (an.paused or an.finished() and an.cur.time >= clip.duration) an.cur.time else @max(an.cur.time - dt * an.speed, 0);
                clip.baked.sample(prev_pose, t);
                sk.palette(prev_pose, &bp[i]);
            }
        }
    }

    const Use = enum { all8, first4 };

    fn vertex(mesh: *const render3d.model.Mesh, pal: *const [joints]Rows, v: usize, use: Use, x_off: f32) Vec3 {
        const p = mesh.vertices[v].pos;
        var acc = Vec3.zero;
        var sum: f32 = 0;
        const sets = [2][]const render3d.model.SkinVertex{ mesh.skin_vertices, mesh.skin_vertices1 };
        for (sets, 0..) |set, si| {
            if (use == .first4 and si == 1) break;
            for (set[v].joints, set[v].weights) |j, wt| {
                if (wt == 0) continue;
                const w = @as(f32, @floatFromInt(wt)) / 255.0;
                const r = pal[j];
                acc = acc.add(Vec3.v(
                    r[0] * p[0] + r[1] * p[1] + r[2] * p[2] + r[3],
                    r[4] * p[0] + r[5] * p[1] + r[6] * p[2] + r[7],
                    r[8] * p[0] + r[9] * p[1] + r[10] * p[2] + r[11],
                ).scale(w));
                sum += w;
            }
        }
        return Vec3.v(acc.x / sum + x_off, acc.y / sum, acc.z / sum);
    }

    fn ringCentre(self: *const Check, o: struct { mesh: *const render3d.model.Mesh, pal: *const [joints]Rows, ring: usize, use: Use, i: usize }) Vec3 {
        _ = self;
        const a = vertex(o.mesh, o.pal, 2 * o.ring, o.use, xs[o.i]);
        const b = vertex(o.mesh, o.pal, 2 * o.ring + 1, o.use, xs[o.i]);
        return a.add(b).scale(0.5);
    }

    fn place(self: *const Check, o: struct { mesh: *const render3d.model.Mesh, pal: *const [joints]Rows, i: usize, use: Use, img: gfx.Rgba, out: []Px }) void {
        for (0..self.rings) |r| o.out[r] = project(self.vp, o.img, self.ringCentre(.{ .mesh = o.mesh, .pal = o.pal, .ring = r, .use = o.use, .i = o.i }));
    }

    fn readAll(self: *Check, paths: []const [:0]const u8, out: []gfx.Rgba) bool {
        for (paths, 0..) |path, i| {
            out[i] = gfx.readImageFile(path) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path});
                for (out[0..i]) |im| im.deinit();
                return false;
            };
        }
        return true;
    }

    fn evaluate(self: *Check, world: *ecs.World) u8 {
        const paths = [_][:0]const u8{ png.bg, png.rest, png.spread, png.shadow, png.vel_still, png.vel_move };
        var imgs: [paths.len]gfx.Rgba = undefined;
        if (!self.readAll(&paths, &imgs)) return 1;
        defer for (imgs) |im| im.deinit();
        for (imgs[1..]) |im| if (im.w != imgs[0].w or im.h != imgs[0].h) {
            self.fail("the shots differ in size", .{});
            return 1;
        };
        const bg = imgs[0];
        const mr = world.get(render3d.Mesh3D, common.byName(world, names[0]).?).?;
        const mesh = &e.Assets.of(world).?.models.get(mr.rt.asset).model.meshes[0];
        var px8: [n_ent][max_rings]Px = undefined;
        var px4: [n_ent][max_rings]Px = undefined;
        var rest_px: [max_rings]Px = undefined;
        if (self.rings > max_rings) {
            self.fail("{d} rings, at most {d}", .{ self.rings, max_rings });
            return 1;
        }
        const n = self.rings;

        for (0..n_ent) |i| {
            self.place(.{ .mesh = mesh, .pal = &self.rest_pal, .i = i, .use = .all8, .img = bg, .out = &rest_px });
            const hit = hits(imgs[1], bg, rest_px[0..n]);
            log.debug("checks3d: influence8 check rest: ribbon {d}: {d} of {d} ring centres are on the ribbon\n", .{ i + 1, hit, n });
            if (hit < n * 98 / 100) self.fail("rest: ribbon {d}: only {d} of {d} ring centres are on the ribbon", .{ i + 1, hit, n });
        }

        for (0..n_ent) |i| {
            self.place(.{ .mesh = mesh, .pal = &self.pal[i], .i = i, .use = .all8, .img = bg, .out = &px8[i] });
            self.place(.{ .mesh = mesh, .pal = &self.pal[i], .i = i, .use = .first4, .img = bg, .out = &px4[i] });
            const hit = hits(imgs[2], bg, px8[i][0..n]);
            log.debug("checks3d: influence8 check spread: ribbon {d}: {d} of {d} ring centres are where the 8 weights put them\n", .{ i + 1, hit, n });
            if (hit < n * 98 / 100) self.fail("spread: ribbon {d}: only {d} of {d} ring centres are where the 8 weights put them", .{ i + 1, hit, n });
            var apart: u32 = 0;
            var empty: u32 = 0;
            for (0..n) |r| {
                apart += @intFromBool(@abs(px4[i][r][0] - px8[i][r][0]) + @abs(px4[i][r][1] - px8[i][r][1]) > 20);
                empty += @intFromBool(!covered(imgs[2], bg, px4[i][r][0], px4[i][r][1]));
            }
            log.debug("checks3d: influence8 check spread: ribbon {d}: with the first 4 weights {d} of {d} rings would be 20 pixels or more away, {d} of them on bare background\n", .{ i + 1, apart, n, empty });
            if (apart < n * 7 / 10) self.fail("ribbon {d}: the check cannot tell 4 influences from 8: only {d} of {d} rings would move", .{ i + 1, apart, n });
            if (empty < n * 6 / 10) self.fail("ribbon {d}: the shot has the ribbon where 4 influences would put the rings ({d} of {d} places are bare)", .{ i + 1, empty, n });
        }

        {
            var tested: u32 = 0;
            var dark: u32 = 0;
            for (0..n_ent) |i| {
                for (0..n) |r| {
                    if (r % 2 != 0) continue;
                    const w = self.ringCentre(.{ .mesh = mesh, .pal = &self.pal[i], .ring = r, .use = .all8, .i = i });
                    const t = (w.y - ground_y) / -self.light.y;
                    const g = Vec3.v(w.x + self.light.x * t, ground_y, w.z + self.light.z * t);
                    const p = project(self.vp, bg, g);
                    if (p[0] < 6 or p[1] < 6 or p[0] >= @as(i32, @intCast(bg.w)) - 6 or p[1] >= @as(i32, @intCast(bg.h)) - 6) continue;
                    if (near(imgs[2], bg, p[0], p[1], 8)) continue;
                    tested += 1;
                    if (luma(imgs[3], p[0], p[1]) < 0.85 * luma(imgs[2], p[0], p[1])) dark += 1;
                }
            }
            log.debug("checks3d: influence8 check shadow: the ground is darker with the sun's shadows on at {d} of {d} places where a ring shades it\n", .{ dark, tested });
            if (tested < 20) self.fail("shadow: only {d} places to test", .{tested});
            if (dark * 10 < tested * 8) self.fail("shadow: only {d} of {d} places under a ring are darker with shadows on", .{ dark, tested });
        }

        {
            var still_n: u32 = 0;
            var still_bad: u32 = 0;
            for (0..n_ent) |i| {
                for (px8[i][0..n]) |p| {
                    if (!inside(bg, p)) continue;
                    still_n += 1;
                    const o = (@as(usize, @intCast(p[1])) * imgs[4].w + @as(usize, @intCast(p[0]))) * 4;
                    if (@abs(@as(i32, imgs[4].px[o]) - 128) > 10 or @abs(@as(i32, imgs[4].px[o + 1]) - 128) > 10) still_bad += 1;
                }
            }
            log.debug("checks3d: influence8 check velocity: {d} of {d} ring centres of still ribbons show motion\n", .{ still_bad, still_n });
            if (still_n < 40) self.fail("velocity: only {d} ring centres to test", .{still_n});
            if (still_bad * 50 > still_n) self.fail("velocity: {d} of {d} ring centres of still ribbons show motion", .{ still_bad, still_n });

            var moving: u32 = 0;
            var agree: u32 = 0;
            var other_bad: u32 = 0;
            var other_n: u32 = 0;
            var now: [max_rings]Px = undefined;
            var before: [max_rings]Px = undefined;
            for (0..n_ent) |i| {
                self.place(.{ .mesh = mesh, .pal = &self.pal_move[i], .i = i, .use = .all8, .img = bg, .out = &now });
                self.place(.{ .mesh = mesh, .pal = &self.pal_prev[i], .i = i, .use = .all8, .img = bg, .out = &before });
                for (0..n) |r| {
                    if (!inside(bg, now[r])) continue;
                    const o = (@as(usize, @intCast(now[r][1])) * imgs[5].w + @as(usize, @intCast(now[r][0]))) * 4;
                    const vx = @as(i32, imgs[5].px[o]) - 128;
                    const vy = @as(i32, imgs[5].px[o + 1]) - 128;
                    if (i % 2 == 1) {
                        other_n += 1;
                        if (@abs(vx) > 10 or @abs(vy) > 10) other_bad += 1;
                        continue;
                    }
                    const dx = now[r][0] - before[r][0];
                    const dy = now[r][1] - before[r][1];
                    if (@abs(dx) < 3 and @abs(dy) < 3) continue;
                    moving += 1;
                    const ok_x = @abs(dx) < 3 or (dx > 0) == (vx > 0) and @abs(vx) > 3;
                    const ok_y = @abs(dy) < 3 or (dy > 0) == (vy < 0) and @abs(vy) > 3;
                    if (ok_x and ok_y) agree += 1;
                }
            }
            log.debug("checks3d: influence8 check velocity: {d} ring centres of the playing ribbon move 3 pixels or more in a frame, the velocity view has their direction at {d} of them; {d} of {d} ring centres of the paused ribbon show motion\n", .{ moving, agree, other_bad, other_n });
            if (moving < 20) self.fail("velocity: only {d} ring centres move in the frame", .{moving});
            if (agree * 10 < moving * 9) self.fail("velocity: the view has the direction of the motion at only {d} of {d} ring centres", .{ agree, moving });
            if (other_bad * 50 > other_n) self.fail("velocity: {d} of {d} ring centres of the paused ribbon show motion", .{ other_bad, other_n });
        }

        if (!self.failed) log.debug("checks3d: influence8 check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

const max_rings = 64;

fn animOf(world: *ecs.World, name: []const u8) *render3d.Animator3D {
    return world.get(render3d.Animator3D, common.byName(world, name).?).?;
}

fn showRibbons(o: struct { world: *ecs.World, on: bool }) void {
    for (names) |n| o.world.get(render3d.Mesh3D, common.byName(o.world, n).?).?.visible = o.on;
}

fn setShadows(o: struct { world: *ecs.World, on: bool }) void {
    for (names) |n| o.world.get(render3d.Mesh3D, common.byName(o.world, n).?).?.cast_shadows = o.on;
}

fn placeCamera(world: *ecs.World) void {
    const ent = common.byName(world, "check camera") orelse return;
    const t = world.get(e.transform.Transform3D, ent) orelse return;
    t.pos = Vec3.v(0.0, 1.6, 12.0);
}

fn project(vp: Mat4, img: gfx.Rgba, w: Vec3) Px {
    const clip = vp.transform4(w);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

fn inside(img: gfx.Rgba, p: Px) bool {
    return p[0] >= 0 and p[1] >= 0 and p[0] < @as(i32, @intCast(img.w)) and p[1] < @as(i32, @intCast(img.h));
}

fn hits(img: gfx.Rgba, bg: gfx.Rgba, px: []const Px) u32 {
    var n: u32 = 0;
    for (px) |p| n += @intFromBool(covered(img, bg, p[0], p[1]));
    return n;
}

fn luma(img: gfx.Rgba, x: i32, y: i32) f32 {
    var sum: f32 = 0;
    var j: i32 = -1;
    while (j <= 1) : (j += 1) {
        var i: i32 = -1;
        while (i <= 1) : (i += 1) {
            const o = (@as(usize, @intCast(y + j)) * img.w + @as(usize, @intCast(x + i))) * 4;
            sum += 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
        }
    }
    return @max(sum / 9, 1);
}

fn differs(img: gfx.Rgba, bg: gfx.Rgba, x: i32, y: i32) bool {
    if (x < 0 or y < 0 or x >= @as(i32, @intCast(img.w)) or y >= @as(i32, @intCast(img.h))) return false;
    const o = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
    for (0..3) |c| {
        const d = @as(i32, img.px[o + c]) - @as(i32, bg.px[o + c]);
        if (@abs(d) > diff_min) return true;
    }
    return false;
}

fn covered(img: gfx.Rgba, bg: gfx.Rgba, x: i32, y: i32) bool {
    var n: u32 = 0;
    var j: i32 = -patch;
    while (j <= patch) : (j += 1) {
        var i: i32 = -patch;
        while (i <= patch) : (i += 1) n += @intFromBool(differs(img, bg, x + i, y + j));
    }
    return n >= (2 * patch + 1) * (2 * patch + 1) * 6 / 10;
}

fn near(img: gfx.Rgba, bg: gfx.Rgba, x: i32, y: i32, r: i32) bool {
    var j: i32 = -r;
    while (j <= r) : (j += 1) {
        var i: i32 = -r;
        while (i <= r) : (i += 1) if (differs(img, bg, x + i, y + j)) return true;
    }
    return false;
}
