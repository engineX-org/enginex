//! Rendered check of skins with more than 64 joints: `checks3d --check=skin256 [--run=clamp]`, needs a window and a GPU.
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

pub const Mutation = enum { none, clamp };

const joints = 256;
const old_limit = 64;
const n_ent = 4;
const names = [n_ent][]const u8{ "chain1", "chain2", "chain3", "chain4" };
const xs = [n_ent]f32{ -5.5, -2.0, 1.5, 5.0 };
const ground_y: f32 = -2.5;
const png = struct {
    const bg = "zig-out/skin256_bg.png";
    const rest = "zig-out/skin256_rest.png";
    const curl = "zig-out/skin256_curl.png";
    const reload = "zig-out/skin256_reload.png";
    const shadow = "zig-out/skin256_shadow.png";
    const vel_still = "zig-out/skin256_vel_still.png";
    const vel_move = "zig-out/skin256_vel_move.png";
};
const probes = [_]usize{ 1, 32, 63, 64, 65, 80, 100, 128, 160, 192, 224, 250 };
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
    rest_pts: [joints]Vec3 = undefined,
    duration: f32 = 1,
    vp: Mat4 = Mat4.identity,
    light: Vec3 = Vec3.v(0, -0.866, -0.5),
    mutation: Mutation = .none,
    can_reload: bool = false,
    move_at: u32 = 0,
    reloaded: bool = false,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.mutation = std.meta.stringToEnum(Mutation, run) orelse .none;
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 10 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        const first = common.byName(world, names[0]) orelse return self.bail("the scene has no chain1");
        const mr0 = world.get(render3d.Mesh3D, first).?;
        if (mr0.rt.asset == render3d.assets.invalid) return if (k > 30) self.bail("the chain model did not load") else null;
        placeCamera(world);
        if (k == 0) {
            if (!self.setup(e.Assets.of(world).?, mr0)) return 1;
            self.can_reload = @import("builtin").mode == .debug;
            common.setPass(.{ .gfx = gx, .name = "taa", .on = false });
            common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false });
            showChains(.{ .world = world, .on = false });
        }
        if (self.mutation == .clamp and self.done_at != 0) for (names) |n| clampPalette(world, animOf(world, n));
        switch (k) {
            4 => gx.requestScreenshot(png.bg),
            8 => showChains(.{ .world = world, .on = true }),
            12 => {
                self.vp = gx.r3d.frame.vp;
                gx.requestScreenshot(png.rest);
            },
            16 => for (names) |n| animOf(world, n).playOnce("Curl", 0),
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
            if (k > 120 and !all) return self.bail("the clips Curl did not reach their ends");
        }
        if (self.done_at == 0) return null;
        const d = k - self.done_at;
        switch (d) {
            4 => {
                self.vp = gx.r3d.frame.vp;
                self.palettes(world, &self.pal, null);
                gx.requestScreenshot(png.curl);
            },
            10 => if (self.can_reload) {
                self.reloaded = e.Assets.of(world).?.hot.reloadEngineFile(gx, "pbr.glsl");
            },
            18 => gx.requestScreenshot(png.reload),
            20 => setShadows(.{ .world = world, .on = true }),
            28 => gx.requestScreenshot(png.shadow),
            30 => {
                setShadows(.{ .world = world, .on = false });
                common.setPass(.{ .gfx = gx, .name = "taa", .on = true });
                common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true });
            },
            46 => gx.requestScreenshot(png.vel_still),
            48 => {
                for ([_]usize{ 0, 2 }) |i| animOf(world, names[i]).playOnce("Curl", 0);
                self.move_at = k;
            },
            else => {},
        }
        if (d == 8 or d == 60 or d == 72) {
            const fp = render3d.anim.FramePalettes.of(world);
            const want: u32 = if (d != 60) 256 + fp.used[fp.cur] else 256 + fp.used[fp.cur] + fp.used[fp.cur ^ 1];
            const got = gx.r3d.last_stats.palette_slots;
            if (got != want) self.fail("{d} palette slots were written, wanted {d} (temporal antialiasing {s})", .{ got, want, if (d != 60) "off" else "on" });
        }
        if (d == 62) {
            self.vp = gx.r3d.frame.vp;
            self.palettes(world, &self.pal_move, &self.pal_prev);
            gx.requestScreenshot(png.vel_move);
        }
        if (d == 64) {
            common.setPass(.{ .gfx = gx, .name = "taa", .on = false });
            common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false });
        }
        if (d == 76) return self.evaluate();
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
        const skin = md.skin.?;
        if (sk.joints != joints or skin.joints.len != joints) {
            self.fail("the model has {d} joints, wanted {d}", .{ sk.joints, joints });
            return false;
        }
        const ci = md.clipIndex("Curl") orelse {
            self.fail("the model has no clip Curl", .{});
            return false;
        };
        self.duration = md.clips[ci].duration;
        var arena: render3d.anim.skeleton_pose.PoseArena = undefined;
        arena.reset();
        sk.palette(arena.pose(sk), &self.rest_pal);
        for (0..joints) |j| {
            const ib = skin.inverse_bind[j];
            self.rest_pts[j] = Vec3.v(-ib.m[12], -ib.m[13], -ib.m[14]);
        }
        return true;
    }

    fn palettes(self: *Check, world: *ecs.World, now: *[n_ent][joints]Rows, before: ?*[n_ent][joints]Rows) void {
        _ = self;
        const mr = world.get(render3d.Mesh3D, common.byName(world, names[0]).?).?;
        const md = &e.Assets.of(world).?.models.get(mr.rt.asset).model;
        const sk = &md.skeleton.?;
        const clip = &md.clips[md.clipIndex("Curl").?];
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

    fn place(self: *const Check, pal: *const [joints]Rows, i: usize, img: gfx.Rgba) [joints]Px {
        var out: [joints]Px = undefined;
        for (0..joints) |j| out[j] = project(self.vp, img, self.ringWorld(pal, i, j));
        return out;
    }

    fn ringWorld(self: *const Check, pal: *const [joints]Rows, i: usize, j: usize) Vec3 {
        const p = self.rest_pts[j];
        const r = pal[j];
        return Vec3.v(
            r[0] * p.x + r[1] * p.y + r[2] * p.z + r[3] + xs[i],
            r[4] * p.x + r[5] * p.y + r[6] * p.z + r[7],
            r[8] * p.x + r[9] * p.y + r[10] * p.z + r[11],
        );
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

    fn evaluate(self: *Check) u8 {
        const paths = [_][:0]const u8{ png.bg, png.rest, png.curl, png.reload, png.shadow, png.vel_still, png.vel_move };
        var imgs: [paths.len]gfx.Rgba = undefined;
        if (!self.readAll(&paths, &imgs)) return 1;
        defer for (imgs) |im| im.deinit();
        for (imgs[1..]) |im| if (im.w != imgs[0].w or im.h != imgs[0].h) {
            self.fail("the shots differ in size", .{});
            return 1;
        };
        const bg = imgs[0];

        for (0..n_ent) |i| {
            const px = self.place(&self.rest_pal, i, bg);
            const hit = hits(imgs[1], bg, &px, 0, joints);
            log.debug("checks3d: skin256 check rest: chain {d}: {d} of {d} ring centres are on the ribbon\n", .{ i + 1, hit, joints });
            if (hit < joints * 98 / 100) self.fail("rest: chain {d}: only {d} of {d} ring centres are on the ribbon", .{ i + 1, hit, joints });
        }

        var curl_mask: u32 = 0;
        for (0..n_ent) |i| {
            const px = self.place(&self.pal[i], i, bg);
            const hit_low = hits(imgs[2], bg, &px, 0, old_limit);
            const hit_high = hits(imgs[2], bg, &px, old_limit, joints);
            const rest_px = self.place(&self.rest_pal, i, bg);
            log.debug("checks3d: skin256 check curl: chain {d}: {d} of {d} ring centres of joints 0 to 63 and {d} of {d} of joints 64 to 255 are on the ribbon\n", .{ i + 1, hit_low, old_limit, hit_high, joints - old_limit });
            if (hit_low < old_limit * 98 / 100) self.fail("curl: chain {d}: only {d} of {d} ring centres of joints 0 to 63 are on the ribbon", .{ i + 1, hit_low, old_limit });
            if (hit_high < (joints - old_limit) * 98 / 100) self.fail("curl: chain {d}: only {d} of {d} ring centres of joints 64 to 255 are on the ribbon", .{ i + 1, hit_high, joints - old_limit });
            for (probes) |j| {
                const p = px[j];
                if (!covered(imgs[2], bg, p[0], p[1])) self.fail("curl: chain {d}: the ring of joint {d} is not at pixel ({d}, {d})", .{ i + 1, j, p[0], p[1] });
                if (j >= old_limit and i % 2 == 0) {
                    const r = rest_px[j];
                    const moved = @abs(p[0] - r[0]) + @abs(p[1] - r[1]);
                    if (moved < 40) self.fail("curl: chain {d}: the ring of joint {d} moves only {d} pixels from its rest place", .{ i + 1, j, moved });
                }
            }
            var clamped = self.pal[i];
            for (old_limit..joints) |j| clamped[j] = clamped[old_limit - 1];
            const cpx = self.place(&clamped, i, bg);
            var apart: u32 = 0;
            var empty: u32 = 0;
            var tested: u32 = 0;
            for (100..joints) |j| {
                tested += 1;
                apart += @intFromBool(@abs(cpx[j][0] - px[j][0]) + @abs(cpx[j][1] - px[j][1]) > 20);
                empty += @intFromBool(!covered(imgs[2], bg, cpx[j][0], cpx[j][1]));
            }
            if (i == 0) log.debug("checks3d: skin256 check curl: if the palette stopped at joint 63, {d} of {d} rings from joint 100 would be 20 pixels or more from where they are, and {d} of them would land on bare background\n", .{ apart, tested, empty });
            if (apart < tested * 9 / 10 and i % 2 == 0) self.fail("chain {d}: the check cannot tell a palette of 64 joints: only {d} of {d} rings would move", .{ i + 1, apart, tested });
            if (i % 2 == 0 and empty < tested * 8 / 10) self.fail("chain {d}: the shot has the ribbon where a palette of 64 joints would put the rings of joints 100 and up ({d} of {d} places are bare)", .{ i + 1, empty, tested });
        }
        curl_mask = maskCount(imgs[2], bg);

        if (self.can_reload) {
            if (!self.reloaded) self.fail("the hot reload of pbr.glsl was refused (the message is above)", .{});
            const mask = maskCount(imgs[3], bg);
            var low_hits: u32 = 0;
            var high_hits: u32 = 0;
            for (0..n_ent) |i| {
                const px = self.place(&self.pal[i], i, bg);
                low_hits += hits(imgs[3], bg, &px, 0, old_limit);
                high_hits += hits(imgs[3], bg, &px, old_limit, joints);
            }
            log.debug("checks3d: skin256 check reload: after reloading pbr.glsl the ribbons cover {d} pixels (before {d}), {d} of {d} ring centres of joints 0 to 63 and {d} of {d} of joints 64 to 255 are on them\n", .{ mask, curl_mask, low_hits, n_ent * old_limit, high_hits, n_ent * (joints - old_limit) });
            const changed = changedPixels(imgs[2], imgs[3]);
            log.debug("checks3d: skin256 check reload: {d} pixels differ from the shot before the reload\n", .{changed});
            if (changed * 500 > curl_mask) self.fail("after the hot reload of pbr.glsl {d} pixels differ from the shot before it ({d} are the ribbons')", .{ changed, curl_mask });
            if (low_hits < n_ent * old_limit * 98 / 100 or high_hits < n_ent * (joints - old_limit) * 98 / 100) self.fail("after the hot reload of pbr.glsl the rings are not where the palette puts them", .{});
        }

        {
            var tested: u32 = 0;
            var dark: u32 = 0;
            for (0..n_ent) |i| {
                var j: usize = old_limit;
                while (j < joints) : (j += 3) {
                    const w = self.ringWorld(&self.pal[i], i, j);
                    const t = (w.y - ground_y) / -self.light.y;
                    const g = Vec3.v(w.x + self.light.x * t, ground_y, w.z + self.light.z * t);
                    const p = project(self.vp, bg, g);
                    if (p[0] < 6 or p[1] < 6 or p[0] >= @as(i32, @intCast(bg.w)) - 6 or p[1] >= @as(i32, @intCast(bg.h)) - 6) continue;
                    if (near(imgs[2], bg, p[0], p[1], 8)) continue;
                    tested += 1;
                    if (luma(imgs[4], p[0], p[1]) < 0.85 * luma(imgs[2], p[0], p[1])) dark += 1;
                }
            }
            log.debug("checks3d: skin256 check shadow: the ground is darker with the sun's shadows on at {d} of {d} places where a ring above joint 63 shades it\n", .{ dark, tested });
            if (tested < 60) self.fail("shadow: only {d} places to test", .{tested});
            if (dark * 10 < tested * 8) self.fail("shadow: only {d} of {d} places under a ring above joint 63 are darker with shadows on", .{ dark, tested });
        }

        {
            var still_n: u32 = 0;
            var still_bad: u32 = 0;
            for (0..n_ent) |i| {
                const px = self.place(&self.pal[i], i, bg);
                for (old_limit..joints) |j| {
                    if (!inside(bg, px[j])) continue;
                    still_n += 1;
                    const o = (@as(usize, @intCast(px[j][1])) * imgs[5].w + @as(usize, @intCast(px[j][0]))) * 4;
                    if (@abs(@as(i32, imgs[5].px[o]) - 128) > 10 or @abs(@as(i32, imgs[5].px[o + 1]) - 128) > 10) still_bad += 1;
                }
            }
            log.debug("checks3d: skin256 check velocity: {d} of {d} ring centres of joints 64 to 255 of still chains show motion\n", .{ still_bad, still_n });
            if (still_bad * 50 > still_n) self.fail("velocity: {d} of {d} ring centres of still chains show motion", .{ still_bad, still_n });

            var moving: u32 = 0;
            var agree: u32 = 0;
            var other_bad: u32 = 0;
            var other_n: u32 = 0;
            for (0..n_ent) |i| {
                const now = self.place(&self.pal_move[i], i, bg);
                const before = self.place(&self.pal_prev[i], i, bg);
                for (old_limit..joints) |j| {
                    if (!inside(bg, now[j])) continue;
                    const o = (@as(usize, @intCast(now[j][1])) * imgs[6].w + @as(usize, @intCast(now[j][0]))) * 4;
                    const vx = @as(i32, imgs[6].px[o]) - 128;
                    const vy = @as(i32, imgs[6].px[o + 1]) - 128;
                    if (i % 2 == 1) {
                        other_n += 1;
                        if (@abs(vx) > 10 or @abs(vy) > 10) other_bad += 1;
                        continue;
                    }
                    const dx = now[j][0] - before[j][0];
                    const dy = now[j][1] - before[j][1];
                    if (@abs(dx) < 1 and @abs(dy) < 1) continue;
                    moving += 1;
                    const ok_x = @abs(dx) < 1 or (dx > 0) == (vx > 0) and @abs(vx) > 3;
                    const ok_y = @abs(dy) < 1 or (dy > 0) == (vy < 0) and @abs(vy) > 3;
                    if (ok_x and ok_y) agree += 1;
                }
            }
            log.debug("checks3d: skin256 check velocity: {d} ring centres of the playing chains move 1 pixel or more in a frame, the velocity view has their direction at {d} of them; {d} of {d} ring centres of the paused chains show motion\n", .{ moving, agree, other_bad, other_n });
            if (moving < 100) self.fail("velocity: only {d} ring centres move in the frame", .{moving});
            if (agree * 10 < moving * 9) self.fail("velocity: the view has the direction of the motion at only {d} of {d} ring centres", .{ agree, moving });
            if (other_bad * 50 > other_n) self.fail("velocity: {d} of {d} ring centres of the paused chains show motion", .{ other_bad, other_n });
        }

        if (!self.failed) log.debug("checks3d: skin256 check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

fn animOf(world: *ecs.World, name: []const u8) *render3d.Animator3D {
    return world.get(render3d.Animator3D, common.byName(world, name).?).?;
}

fn showChains(o: struct { world: *ecs.World, on: bool }) void {
    for (names) |n| o.world.get(render3d.Mesh3D, common.byName(o.world, n).?).?.visible = o.on;
}

fn setShadows(o: struct { world: *ecs.World, on: bool }) void {
    for (names) |n| o.world.get(render3d.Mesh3D, common.byName(o.world, n).?).?.cast_shadows = o.on;
}

fn placeCamera(world: *ecs.World) void {
    const ent = common.byName(world, "check camera") orelse return;
    const t = world.get(e.transform.Transform3D, ent) orelse return;
    t.pos = Vec3.v(-1.2, 2.2, 10.5);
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

fn hits(img: gfx.Rgba, bg: gfx.Rgba, px: *const [joints]Px, from: usize, to: usize) u32 {
    var n: u32 = 0;
    for (px[from..to]) |p| n += @intFromBool(covered(img, bg, p[0], p[1]));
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

fn changedPixels(a: gfx.Rgba, b: gfx.Rgba) u32 {
    var n: u32 = 0;
    var o: usize = 0;
    while (o < a.w * a.h * 4) : (o += 4) {
        for (0..3) |c| if (@abs(@as(i32, a.px[o + c]) - @as(i32, b.px[o + c])) > 2) {
            n += 1;
            break;
        };
    }
    return n;
}

fn maskCount(img: gfx.Rgba, bg: gfx.Rgba) u32 {
    var n: u32 = 0;
    var y: i32 = 0;
    while (y < @as(i32, @intCast(img.h))) : (y += 1) {
        var x: i32 = 0;
        while (x < @as(i32, @intCast(img.w))) : (x += 1) n += @intFromBool(differs(img, bg, x, y));
    }
    return n;
}

fn clampPalette(world: *ecs.World, an: *const render3d.Animator3D) void {
    const fp = render3d.anim.FramePalettes.of(world);
    if (an.pal_n <= old_limit or an.pal_tick != fp.epoch) return;
    const rows = fp.bufs[fp.cur][an.pal_off..][0..an.pal_n];
    for (old_limit..rows.len) |j| rows[j] = rows[old_limit - 1];
}
