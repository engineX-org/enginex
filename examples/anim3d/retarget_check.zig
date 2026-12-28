//! Rendered check of retargeting: `--retarget-check [--retarget-mutation=own]`. The UE character and the MakeHuman
//! character stand side by side and play the same walk, the second through the library of the first (clips retargeted
//! at load). Shots at three phases of the walk are compared against a shot of the empty ground: the end effectors
//! (hands, feet, head) projected to pixels, relative to the hips and to the height of each figure, agree within a bound,
//! the pixels around them are covered by the figure, and the two silhouettes have the same proportions.
//! `--retarget-mutation=own` lets the second character play its own idle clip: the check must fail.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const game_mod = @import("game.zig");

const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;
const Mat4 = e.math3d.Mat4;
const Role = e.anim.humanoid.Role;
const Game = game_mod.Game;

pub const shot_size = e.math.Size{ .w = 1600, .h = 900 };

pub const Mutation = enum { none, own };

const library = [_][]const u8{"character_clips.glb"};
const clip = "Walk_Loop";
const phases = [_]u32{ 14, 30, 46 };
const bg_at = 6;
const place_at = 10;
const diff_min: i32 = 24;
const cover_radius: i32 = 14;
const hand_bound: f32 = 0.15;
const foot_head_bound: f32 = 0.12;
const size_bound: f32 = 0.15;
const x_a: f32 = -0.9;
const x_b: f32 = 0.9;
const far_x: f32 = 60;
const png_bg = "zig-out/retarget_bg.png";
const png_phase = [phases.len][:0]const u8{ "zig-out/retarget_0.png", "zig-out/retarget_1.png", "zig-out/retarget_2.png" };

const effectors = [_]Role{ .hand_l, .hand_r, .foot_l, .foot_r, .head };

const Sample = struct {
    vp: Mat4,
    px: [2][effectors.len + 1][2]f32,
};

pub const Check = struct {
    mutation: Mutation = .none,
    t0: u32 = 0,
    failed: bool = false,
    ready: bool = false,
    a: e.ecs.Entity = e.ecs.Entity.null_entity,
    mapped: bool = false,
    joints: [2][effectors.len + 1]usize = undefined,
    samples: [phases.len]Sample = undefined,
    height_a: f32 = 0,

    pub fn step(self: *Check, gx: *gfx.Gfx, g: *Game, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 5 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (g.human.isNull()) return self.bail("the scene has no human");
        if (!self.ready) {
            if (!self.setup(g)) return 1;
            self.ready = true;
        }
        const mr_a = g.world.get(render3d.Mesh3D, self.a).?;
        const mr_b = g.world.get(render3d.Mesh3D, g.human).?;
        if (mr_a.rt.asset == render3d.assets.invalid or mr_b.rt.asset == render3d.assets.invalid) return if (k > 90) self.bail("a model did not load") else null;
        if (k == bg_at) gx.requestScreenshot(png_bg);
        if (k == place_at) self.place(g);
        for (phases, 0..) |p, i| {
            if (k == place_at + p) {
                self.samples[i] = self.sample(gx, g);
                gx.requestScreenshot(png_phase[i]);
            }
        }
        if (k == place_at + phases[phases.len - 1] + 12) return self.evaluate();
        return null;
    }

    fn bail(self: *Check, msg: []const u8) u8 {
        self.fail("{s}", .{msg});
        return 1;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("anim3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn setup(self: *Check, g: *Game) bool {
        const w = g.world;
        g.world.get(e.transform.Transform3D, g.hero).?.pos = .{ .x = -2 * far_x };
        g.talking = false;
        const xf = w.get(e.transform.Transform3D, g.human).?;
        xf.pos = .{ .x = far_x };
        xf.rot = e.math3d.Quat.identity;
        const an = w.get(render3d.Animator3D, g.human).?;
        if (self.mutation == .none) an.libraries = &library;
        an.playLoop(if (self.mutation == .none) clip else game_mod.human_idle_clip, 0);
        self.a = w.spawn(.{
            e.transform.Transform3D{ .pos = .{ .x = -far_x } },
            e.transform.PrevTransform3D{},
            render3d.Mesh3D{ .mesh = "character.glb", .cast_shadows = false },
            render3d.Animator3D{ .clip = clip, .libraries = &library },
        });
        w.get(render3d.Mesh3D, g.human).?.cast_shadows = false;
        const pivot = w.spawn(.{ e.transform.Transform3D{}, e.transform.PrevTransform3D{} });
        const orbit = g.orbit();
        orbit.target = pivot;
        orbit.pivot_offset = .{ .y = 0.9 };
        orbit.distance = 4.2;
        orbit.min_distance = 2;
        orbit.pitch = 0.1;
        orbit.yaw = 0;
        return true;
    }

    fn place(self: *Check, g: *Game) void {
        const w = g.world;
        w.get(e.transform.Transform3D, self.a).?.pos = .{ .x = x_a };
        w.get(e.transform.Transform3D, g.human).?.pos = .{ .x = x_b };
        const an_a = w.get(render3d.Animator3D, self.a).?;
        an_a.playLoop(clip, 0);
        const an_b = w.get(render3d.Animator3D, g.human).?;
        an_b.playLoop(if (self.mutation == .none) clip else game_mod.human_idle_clip, 0);
    }

    fn jointsOf(self: *Check, g: *Game, which: usize, ent: e.ecs.Entity, out: *[effectors.len + 1]Vec3) void {
        const mr = g.world.get(render3d.Mesh3D, ent).?;
        const md = &e.Assets.of(g.world).?.models.get(mr.rt.asset).model;
        const an = g.world.get(render3d.Animator3D, ent).?;
        const rows = render3d.anim.FramePalettes.of(g.world).current(an) orelse return;
        const xf = g.world.get(e.transform.Transform3D, ent).?;
        for (self.joints[which], 0..) |j, k| {
            const bind = render3d.attach.invertRows(md.skeleton.?.inverse_bind[j]);
            const m = mul(rows[j], bind);
            out[k] = xf.pos.add(Vec3.v(m[3], m[7], m[11]));
        }
    }

    fn sample(self: *Check, gx: *gfx.Gfx, g: *Game) Sample {
        var s: Sample = .{ .vp = gx.r3d.frame.vp, .px = undefined };
        if (!self.mapped) self.mapJoints(g);
        var world: [2][effectors.len + 1]Vec3 = undefined;
        self.jointsOf(g, 0, self.a, &world[0]);
        self.jointsOf(g, 1, g.human, &world[1]);
        for (0..2) |r| for (0..effectors.len + 1) |k| {
            const c = s.vp.transform4(world[r][k]);
            s.px[r][k] = .{ c.x / c.w * 0.5 + 0.5, 1 - (c.y / c.w * 0.5 + 0.5) };
        };
        return s;
    }

    fn mapJoints(self: *Check, g: *Game) void {
        self.mapped = true;
        const ents = [2]e.ecs.Entity{ self.a, g.human };
        const loaded = e.Assets.of(g.world).?;
        for (ents, 0..) |ent, r| {
            const mr = g.world.get(render3d.Mesh3D, ent).?;
            const md = &loaded.models.get(mr.rt.asset).model;
            var arena = std.heap.ArenaAllocator.init(e.fileio.alloc);
            defer arena.deinit();
            const view = render3d.retarget.mappingOf(arena.allocator(), &loaded.files, md) orelse return;
            for (effectors, 0..) |role, k| self.joints[r][k] = view.current.map.joint(role) orelse 0;
            self.joints[r][effectors.len] = view.current.map.joint(.hips) orelse 0;
        }
    }

    fn evaluate(self: *Check) u8 {
        var bg = gfx.readImageFile(png_bg) orelse {
            self.fail("cannot read {s}", .{png_bg});
            return 1;
        };
        defer bg.deinit();
        var worst_hand: f32 = 0;
        var worst_other: f32 = 0;
        var worst_size: f32 = 0;
        for (png_phase, 0..) |path, i| {
            var im = gfx.readImageFile(path) orelse {
                self.fail("cannot read {s}", .{path});
                return 1;
            };
            defer im.deinit();
            if (im.w != bg.w or im.h != bg.h) {
                self.fail("the shots differ in size", .{});
                return 1;
            }
            const s = self.samples[i];
            const w: f32 = @floatFromInt(im.w);
            const h: f32 = @floatFromInt(im.h);
            var rel: [2][effectors.len][2]f32 = undefined;
            for (0..2) |r| {
                const hips = s.px[r][effectors.len];
                const head = s.px[r][4];
                const foot_y = (s.px[r][2][1] + s.px[r][3][1]) / 2;
                const fig_h = @abs(foot_y - head[1]) * h;
                for (0..effectors.len) |k| {
                    rel[r][k] = .{ (s.px[r][k][0] - hips[0]) * w / fig_h, (s.px[r][k][1] - hips[1]) * h / fig_h };
                    if (!covered(bg, im, s.px[r][k][0] * w, s.px[r][k][1] * h)) {
                        self.fail("phase {d}: nothing is drawn within {d} pixels of the {s} of character {d}", .{ i, cover_radius, @tagName(effectors[k]), r });
                    }
                }
            }
            for (0..effectors.len) |k| {
                const d = std.math.hypot(rel[0][k][0] - rel[1][k][0], rel[0][k][1] - rel[1][k][1]);
                if (k < 2) worst_hand = @max(worst_hand, d) else worst_other = @max(worst_other, d);
            }
            const box_a = silhouette(bg, im, 0, im.w / 2);
            const box_b = silhouette(bg, im, im.w / 2, im.w);
            if (box_a.h == 0 or box_b.h == 0) {
                self.fail("phase {d}: a character is not in the picture", .{i});
                continue;
            }
            const ar_a = @as(f32, @floatFromInt(box_a.w)) / @as(f32, @floatFromInt(box_a.h));
            const ar_b = @as(f32, @floatFromInt(box_b.w)) / @as(f32, @floatFromInt(box_b.h));
            const hr = @as(f32, @floatFromInt(box_a.h)) / @as(f32, @floatFromInt(box_b.h));
            worst_size = @max(worst_size, @max(@abs(ar_a - ar_b), @abs(hr - 1)));
            log.debug("anim3d: retarget check: phase {d}: silhouettes {d}x{d} and {d}x{d}\n", .{ i, box_a.w, box_a.h, box_b.w, box_b.h });
        }
        log.debug("anim3d: retarget check: worst hand offset {d:.3}, worst foot and head offset {d:.3}, worst silhouette difference {d:.3} (bounds {d}, {d}, {d})\n", .{ worst_hand, worst_other, worst_size, hand_bound, foot_head_bound, size_bound });
        if (worst_hand > hand_bound) self.fail("a hand is {d:.3} of the figure height from where the source puts it (at most {d})", .{ worst_hand, hand_bound });
        if (worst_other > foot_head_bound) self.fail("a foot or the head is {d:.3} of the figure height off (at most {d})", .{ worst_other, foot_head_bound });
        if (worst_size > size_bound) self.fail("the silhouettes differ by {d:.3} (at most {d})", .{ worst_size, size_bound });
        return if (self.failed) 1 else 0;
    }
};

fn mul(a: [12]f32, b: [12]f32) [12]f32 {
    var c: [12]f32 = undefined;
    for (0..3) |i| for (0..4) |j| {
        const v = a[i * 4] * b[j] + a[i * 4 + 1] * b[4 + j] + a[i * 4 + 2] * b[8 + j];
        c[i * 4 + j] = if (j == 3) v + a[i * 4 + 3] else v;
    };
    return c;
}

fn differs(bg: gfx.Rgba, im: gfx.Rgba, x: usize, y: usize) bool {
    const o = (y * im.w + x) * 4;
    var d: i32 = 0;
    for (0..3) |ch| d += @intCast(@abs(@as(i32, bg.px[o + ch]) - @as(i32, im.px[o + ch])));
    return d >= diff_min;
}

fn covered(bg: gfx.Rgba, im: gfx.Rgba, cx: f32, cy: f32) bool {
    const x0: i32 = @intFromFloat(cx);
    const y0: i32 = @intFromFloat(cy);
    var y = y0 - cover_radius;
    while (y <= y0 + cover_radius) : (y += 1) {
        var x = x0 - cover_radius;
        while (x <= x0 + cover_radius) : (x += 1) {
            if (x < 0 or y < 0 or x >= @as(i32, @intCast(im.w)) or y >= @as(i32, @intCast(im.h))) continue;
            if (differs(bg, im, @intCast(x), @intCast(y))) return true;
        }
    }
    return false;
}

const Box = struct { w: usize = 0, h: usize = 0 };

fn silhouette(bg: gfx.Rgba, im: gfx.Rgba, x_from: usize, x_to: usize) Box {
    var x0: usize = std.math.maxInt(usize);
    var x1: usize = 0;
    var y0: usize = std.math.maxInt(usize);
    var y1: usize = 0;
    var any = false;
    for (0..im.h) |y| for (x_from..x_to) |x| {
        if (!differs(bg, im, x, y)) continue;
        any = true;
        x0 = @min(x0, x);
        x1 = @max(x1, x);
        y0 = @min(y0, y);
        y1 = @max(y1, y);
    };
    if (!any) return .{};
    return .{ .w = x1 - x0 + 1, .h = y1 - y0 + 1 };
}
