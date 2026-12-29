//! Rendered check of a file with two skins on one armature: `checks3d --check=twoskin`, needs a window and a GPU.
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

const joints = 4;
const meshes = 2;
const max_rings = 40;
const xs = [meshes]f32{ -0.4, 0.4 };
const ring_counts = [meshes]usize{ 30, 35 };
const top_joint = [meshes]usize{ 2, 3 };
const joint_names = [joints][]const u8{ "spine0", "spine1", "spine2", "spine3" };
const png = struct {
    const bg = "zig-out/twoskin_bg.png";
    const rest = "zig-out/twoskin_rest.png";
    const bent = "zig-out/twoskin_bent.png";
};
const diff_min: i32 = 30;
const patch = 2;

const Px = [2]i32;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    done_at: u32 = 0,
    spine: [joints]usize = undefined,
    bent_spine: [joints]Rows = undefined,
    rest_vp: Mat4 = Mat4.identity,
    bent_vp: Mat4 = Mat4.identity,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 10 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        const ent = common.byName(world, "ribbons") orelse return self.bail("the scene has no ribbons");
        const mr = world.get(render3d.Mesh3D, ent).?;
        if (mr.rt.asset == render3d.assets.invalid) return if (k > 30) self.bail("the two skin model did not load") else null;
        const md = &e.Assets.of(world).?.models.get(mr.rt.asset).model;
        const an = world.get(render3d.Animator3D, ent).?;
        placeCamera(world);
        if (k == 0) {
            const nj = if (md.skeleton) |sk| sk.joints else 0;
            if (nj != joints or md.meshes.len != meshes) {
                self.fail("the model has {d} joints and {d} meshes, wanted {d} and {d}", .{ nj, md.meshes.len, joints, meshes });
                return 1;
            }
            for (joint_names, &self.spine) |name, *out| {
                out.* = md.jointIndex(name) orelse return self.bail("the model has no joint of a spine name");
            }
            for (md.meshes, ring_counts) |mesh, n| if (mesh.vertices.len != 2 * n) return self.bail("a ribbon has another number of rings than the file was made with");
            mr.visible = false;
        }
        switch (k) {
            4 => gx.requestScreenshot(png.bg),
            8 => mr.visible = true,
            12 => {
                self.rest_vp = gx.r3d.frame.vp;
                gx.requestScreenshot(png.rest);
            },
            16 => an.playOnce("Bend", 0),
            else => {},
        }
        if (k > 16 and self.done_at == 0) {
            if (an.finished()) self.done_at = k;
            if (k > 120 and self.done_at == 0) return self.bail("the clip Bend did not reach its end");
        }
        if (self.done_at == 0) return null;
        const d = k - self.done_at;
        if (d == 4) {
            self.bent_vp = gx.r3d.frame.vp;
            for (self.spine, &self.bent_spine) |j, *out| out.* = render3d.anim.jointWorldLogic(an, md, j).?;
            gx.requestScreenshot(png.bent);
        }
        if (d == 10) return self.evaluate();
        return null;
    }

    fn bentAt(self: *const Check, p: Vec3, top: usize) Vec3 {
        const lo = @min(@as(usize, @intFromFloat(@floor(p.y))), top);
        const hi = @min(lo + 1, top);
        const f = if (hi == lo) 0 else p.y - @as(f32, @floatFromInt(lo));
        var acc = Vec3.zero;
        for ([2]usize{ lo, hi }, [2]f32{ 1 - f, f }) |j, w| {
            const r = self.bent_spine[j];
            const q = p.sub(Vec3.v(0, @floatFromInt(j), 0));
            acc = acc.add(Vec3.v(
                r[0] * q.x + r[1] * q.y + r[2] * q.z + r[3],
                r[4] * q.x + r[5] * q.y + r[6] * q.z + r[7],
                r[8] * q.x + r[9] * q.y + r[10] * q.z + r[11],
            ).scale(w));
        }
        return acc;
    }

    fn bail(self: *Check, msg: []const u8) u8 {
        self.fail("{s}", .{msg});
        return 1;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const paths = [_][:0]const u8{ png.bg, png.rest, png.bent };
        var imgs: [paths.len]gfx.Rgba = undefined;
        for (paths, 0..) |path, i| {
            imgs[i] = gfx.readImageFile(path) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path});
                for (imgs[0..i]) |im| im.deinit();
                return 1;
            };
        }
        defer for (imgs) |im| im.deinit();
        const bg = imgs[0];
        for (imgs[1..]) |im| if (im.w != bg.w or im.h != bg.h) return self.bail("the shots differ in size");
        for (0..meshes) |mi| {
            const rings = ring_counts[mi];
            var rest: [max_rings]Px = undefined;
            var bent: [max_rings]Px = undefined;
            for (0..rings) |r| {
                const p = Vec3.v(xs[mi], @as(f32, @floatFromInt(r)) / 10.0, 0);
                rest[r] = project(self.rest_vp, bg, p);
                bent[r] = project(self.bent_vp, bg, self.bentAt(p, top_joint[mi]));
            }
            const inner = rings - 2;
            const on_rest = hits(imgs[1], bg, rest[1 .. rings - 1]);
            const on_bent = hits(imgs[2], bg, bent[1 .. rings - 1]);
            var moved: u32 = 0;
            var left: u32 = 0;
            for (rest[1 .. rings - 1], bent[1 .. rings - 1]) |a, b| {
                if (@abs(a[0] - b[0]) + @abs(a[1] - b[1]) < 80) continue;
                moved += 1;
                left += @intFromBool(covered(imgs[2], imgs[1], a[0], a[1]));
            }
            log.debug("checks3d: twoskin check mesh {d}: {d} of {d} inner ring centres on the ribbon at rest, {d} bent; {d} rings moved 80 pixels or more, {d} of them look different at their rest place\n", .{ mi, on_rest, inner, on_bent, moved, left });
            if (on_rest < inner) self.fail("rest: mesh {d}: only {d} of {d} inner ring centres are on the ribbon", .{ mi, on_rest, inner });
            if (on_bent < inner) self.fail("bent: mesh {d}: only {d} of {d} inner ring centres are where the shared joints put them", .{ mi, on_bent, inner });
            if (moved < inner / 4) self.fail("bent: mesh {d}: only {d} of {d} rings moved, the clip does not bend it", .{ mi, moved, inner });
            if (left * 10 < moved * 8) self.fail("bent: mesh {d}: the shot is as it was at rest at {d} of the {d} rest places its rings left", .{ mi, moved - left, moved });
        }
        if (!self.failed) log.debug("checks3d: twoskin check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

fn placeCamera(world: *ecs.World) void {
    const ent = common.byName(world, "check camera") orelse return;
    const t = world.get(e.transform.Transform3D, ent) orelse return;
    t.pos = Vec3.v(-0.3, 1.5, 6.5);
}

fn project(vp: Mat4, img: gfx.Rgba, w: Vec3) Px {
    const clip = vp.transform4(w);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

fn hits(img: gfx.Rgba, bg: gfx.Rgba, px: []const Px) u32 {
    var n: u32 = 0;
    for (px) |p| n += @intFromBool(covered(img, bg, p[0], p[1]));
    return n;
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
