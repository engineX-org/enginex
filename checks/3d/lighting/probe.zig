//! Rendered check of reflection probes (`checks3d --check=probe`, needs a window and a GPU). `scenes/probe.scene` has
//! a sky of pure blue and no lights. A mirror floor runs along a wall that glows red, with a green one just behind it
//! that the camera does not see. A closed room of white matte walls stands apart, with a camera inside it.
//!
//! - Room: with a probe around the floor and the wall, the floor reflects the red wall where it reflected the blue sky
//!   without one.
//! - Blend: two probes whose boxes overlap by their blend distance of 2 m, one capturing only the red wall and one only
//!   the green (their cull masks), give the floor across the overlap a red share that falls from all to none in small
//!   steps, and no blue: the sky does not show through the seam.
//! - Interior: in the closed room the floor is lit by the blue sky's ambient light without a probe; an interior probe
//!   that takes its ambient light from its capture (no sky, no lights) leaves it dark, and one with an orange ambient
//!   colour makes it orange.
//! - Shadows: a third room, behind a camera that looks away from it, has a window in its roof under a sun straight
//!   above, a lamp and a pillar. Its interior probe captures with shadow maps of its own: four mirrors in front of the
//!   camera, inside the probe's box, are turned to reflect the floor under the window, the floor beside it, the floor
//!   in the pillar's shadow from the lamp and the floor the lamp lights. The sun lights only the patch under the window,
//!   and the pillar's shadow is dark. The camera's own shadow maps cover none of that room.
//!
//! The `seam` run takes the blend distance of the two blended probes away, and the check must fail it.
//!
//! The camera looks down so that the part of the wall the floor reflects where it is measured is above the picture.
//! The `ssr` run adds the screen space reflections, whose rays leave the picture there and fall back to the probes:
//! the same holds.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;

const Shot = enum { room_off, room_on, blend, closed_off, closed_on, closed_color, window };

const window_probe = Vec3.v(-60, 1.5, 0);
const window_targets = [_]Vec3{ Vec3.v(-60, 0, 0), Vec3.v(-60, 0, -1.6), Vec3.v(-61.5, 0, -2), Vec3.v(-60.2, 0, -2.3) };
const mirrors = [_][]const u8{ "mirror 1", "mirror 2", "mirror 3", "mirror 4" };
const pngs = common.shotTags(Shot, 1, "zig-out/probe_{s}_{d}.png");
const n_shots = @typeInfo(Shot).@"enum".field_names.len;

const spacing = 10;

const blend_samples = 41;
const blend_max_step = 0.12;

pub const Check = struct {
    t0: u32 = 0,
    seam: bool = false,
    failed: bool = false,
    vp: [n_shots]Mat4 = @splat(Mat4.identity),
    mirror_at: [mirrors.len]Vec3 = undefined,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.seam = std.mem.eql(u8, run, "seam");
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 20 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const t = frames - self.t0;
        if (t % spacing == 0) {
            const k = t / spacing;
            if (k < n_shots) setUp(.{ .world = world, .shot = @fromBackingInt(@intCast(k)), .seam = self.seam });
            if (k == @backingInt(Shot.window)) self.aimMirrors(world);
            if (k == n_shots + 1) return self.evaluate();
        } else if (t % spacing == spacing - 2 and t / spacing < n_shots) {
            const k = t / spacing;
            gx.requestScreenshot(pngs[k][0]);
            self.vp[k] = gx.r3d.frame.vp;
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL probe: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [n_shots]gfx.Rgba = undefined;
        var loaded: usize = 0;
        defer for (imgs[0..loaded]) |img| img.deinit();
        for (0..n_shots) |k| {
            imgs[k] = gfx.readImageFile(pngs[k][0]) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{pngs[k][0]});
                return 1;
            };
            loaded += 1;
        }

        const room_at = Vec3.v(0, 0, 2);
        const off = common.mean(imgs[@backingInt(Shot.room_off)], common.pixelOf(self.vp[@backingInt(Shot.room_off)], room_at, imgs[0]));
        const on = common.mean(imgs[@backingInt(Shot.room_on)], common.pixelOf(self.vp[@backingInt(Shot.room_on)], room_at, imgs[0]));
        log.debug("checks3d: probe: floor without a probe {d:.0},{d:.0},{d:.0}, with one {d:.0},{d:.0},{d:.0}\n", .{ off[0], off[1], off[2], on[0], on[1], on[2] });
        if (common.share(off, 2) < 0.6) self.fail("the floor does not reflect the blue sky without a probe (blue share {d:.2})", .{common.share(off, 2)});
        if (common.share(on, 0) < 0.6 or on[0] < 80) self.fail("the floor does not reflect the red wall with a probe (red share {d:.2}, red {d:.0})", .{ common.share(on, 0), on[0] });

        const bi = @backingInt(Shot.blend);
        var prev: ?f32 = null;
        var worst_step: f32 = 0;
        var worst_blue: f32 = 0;
        var first: f32 = 0;
        var last: f32 = 0;
        for (0..blend_samples) |i| {
            const x = -2.5 + 5 * @as(f32, @floatFromInt(i)) / @as(f32, blend_samples - 1);
            const c = small(imgs[bi], common.pixelOf(self.vp[bi], Vec3.v(x, 0, 0.5), imgs[bi]));
            const r = linear(c[0]);
            const g = linear(c[1]);
            const b = linear(c[2]);
            const red = r / @max(r + g, 1e-4);
            worst_blue = @max(worst_blue, b / @max(r + g + b, 1e-4));
            if (prev) |p| worst_step = @max(worst_step, @abs(red - p));
            if (i == 0) first = red;
            last = red;
            prev = red;
        }
        log.debug("checks3d: probe: blend red share {d:.2} to {d:.2}, largest step {d:.3}, most blue {d:.2}\n", .{ first, last, worst_step, worst_blue });
        if (first < 0.9) self.fail("the floor in the red probe alone is not red (red share {d:.2})", .{first});
        if (last > 0.1) self.fail("the floor in the green probe alone is not green (red share {d:.2})", .{last});
        if (worst_step > blend_max_step) self.fail("the blend of the two probes has a seam: the red share changes by {d:.3} between samples 0.125 m apart (at most {d:.2})", .{ worst_step, blend_max_step });
        if (worst_blue > 0.1) self.fail("the sky shows between the two probes (blue share in linear light {d:.2})", .{worst_blue});

        const floor_at = Vec3.v(40, 0, -0.5);
        const amb: [3][3]f32 = .{
            self.at(imgs, .closed_off, floor_at),
            self.at(imgs, .closed_on, floor_at),
            self.at(imgs, .closed_color, floor_at),
        };
        log.debug("checks3d: probe: closed floor with the sky's ambient {d:.0},{d:.0},{d:.0}, the captured {d:.0},{d:.0},{d:.0}, orange {d:.0},{d:.0},{d:.0}\n", .{ amb[0][0], amb[0][1], amb[0][2], amb[1][0], amb[1][1], amb[1][2], amb[2][0], amb[2][1], amb[2][2] });
        const lit = amb[0][0] + amb[0][1] + amb[0][2];
        const dark = amb[1][0] + amb[1][1] + amb[1][2];
        if (lit < 120 or common.share(amb[0], 2) < 0.6) self.fail("the closed room's floor is not lit blue by the sky's ambient light without a probe (sum {d:.0})", .{lit});
        if (dark > 0.25 * lit) self.fail("the interior probe does not darken the closed room: the floor sums to {d:.0}, {d:.0} without it", .{ dark, lit });
        if (common.share(amb[2], 0) < 0.5 or common.share(amb[2], 2) > 0.2) self.fail("the interior probe's orange ambient does not tint the floor (red share {d:.2}, blue {d:.2})", .{ common.share(amb[2], 0), common.share(amb[2], 2) });
        const wi = @backingInt(Shot.window);
        var seen: [mirrors.len]f32 = undefined;
        for (self.mirror_at, &seen) |at_mirror, *v| {
            const c = common.mean(imgs[wi], common.pixelOf(self.vp[wi], at_mirror, imgs[wi]));
            v.* = 0.2126 * linear(c[0]) + 0.7152 * linear(c[1]) + 0.0722 * linear(c[2]);
        }
        log.debug("checks3d: probe: window room in linear light: under the window {d:.3}, beside it {d:.3}, in the pillar's shadow {d:.3}, lit by the lamp {d:.3}\n", .{ seen[0], seen[1], seen[2], seen[3] });
        if (seen[0] < 2 * seen[1]) self.fail("the capture does not show the sun's patch under the window: {d:.3} under it, {d:.3} beside it (the sun must not light through the roof)", .{ seen[0], seen[1] });
        if (seen[3] < 0.01 or seen[2] > 0.3 * seen[3]) self.fail("the capture does not show the pillar's shadow from the lamp: {d:.3} in it, {d:.3} beside it", .{ seen[2], seen[3] });
        if (!self.failed) log.debug("checks3d: probe check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn aimMirrors(self: *Check, world: *ecs.World) void {
        const cam = world.get(e.transform.Transform3D, common.byName(world, "window camera").?).?.pos;
        for (mirrors, window_targets, &self.mirror_at) |name, target, *at_mirror| {
            const t = world.get(e.transform.Transform3D, common.byName(world, name).?).?;
            const normal = cam.sub(t.pos).normalized().add(target.sub(window_probe).normalized()).normalized();
            t.rot = m3.Quat.lookRotation(normal.neg(), Vec3.up);
            at_mirror.* = t.pos;
        }
    }

    fn at(self: *const Check, imgs: [n_shots]gfx.Rgba, s: Shot, p: Vec3) [3]f32 {
        const img = imgs[@backingInt(s)];
        return common.mean(img, common.pixelOf(self.vp[@backingInt(s)], p, img));
    }
};

fn linear(v: f32) f32 {
    return std.math.pow(f32, v / 255, 2.2);
}

fn small(img: gfx.Rgba, p: [2]i32) [3]f32 {
    var sum = [3]f32{ 0, 0, 0 };
    var j: i32 = -1;
    while (j <= 1) : (j += 1) {
        var i: i32 = -1;
        while (i <= 1) : (i += 1) {
            const xx: usize = @intCast(std.math.clamp(p[0] + i, 0, @as(i32, @intCast(img.w)) - 1));
            const yy: usize = @intCast(std.math.clamp(p[1] + j, 0, @as(i32, @intCast(img.h)) - 1));
            for (0..3) |c| sum[c] += @floatFromInt(img.px[(yy * img.w + xx) * 4 + c]);
        }
    }
    return .{ sum[0] / 9, sum[1] / 9, sum[2] / 9 };
}

fn probeOf(world: *ecs.World, name: []const u8) *render3d.ReflectionProbe3D {
    return world.get(render3d.ReflectionProbe3D, common.byName(world, name).?).?;
}

fn setUp(o: struct { world: *ecs.World, shot: Shot, seam: bool }) void {
    const world = o.world;
    const s = o.shot;
    inline for (.{ "room probe", "red probe", "green probe", "closed probe", "window probe" }) |n| probeOf(world, n).enabled = false;
    const closed = s == .closed_off or s == .closed_on or s == .closed_color;
    world.get(e.camera3d.Camera3D, common.byName(world, "closed camera").?).?.enabled = closed;
    world.get(e.camera3d.Camera3D, common.byName(world, "window camera").?).?.enabled = s == .window;
    world.get(render3d.DirectionalLight3D, common.byName(world, "sun").?).?.enabled = s == .window;
    world.get(render3d.PointLight3D, common.byName(world, "window lamp").?).?.enabled = s == .window;
    switch (s) {
        .room_off, .closed_off => {},
        .room_on => probeOf(world, "room probe").enabled = true,
        .blend => {
            inline for (.{ "red probe", "green probe" }) |n| {
                const p = probeOf(world, n);
                p.enabled = true;
                p.blend_distance = if (o.seam) 0 else 2;
            }
        },
        .closed_on => {
            const p = probeOf(world, "closed probe");
            p.enabled = true;
            p.ambient = .captured;
        },
        .closed_color => {
            const p = probeOf(world, "closed probe");
            p.enabled = true;
            p.ambient = .color;
            p.ambient_color = .{ .r = 1, .g = 0.5, .b = 0, .a = 1 };
        },
        .window => probeOf(world, "window probe").enabled = true,
    }
}
