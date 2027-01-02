//! Rendered check of the `builtin:` meshes (`checks3d --check=builtins`, needs a window and a GPU).
//!
//! Each builtin stands in a row under the sun, seen from above and in front. It draws twice at one place: with
//! `materials/builtins.material`, whose normal map tilts every normal towards the tangent, and with the same material
//! without the map. The sphere, the cylinder and the capsule are turned half round, so the seam of their texture faces
//! the camera. Three shots: no mesh shown, the normal-mapped meshes, the plain ones.
//!
//! - Silhouette: points on each mesh differ from the empty shot and points beside it do not. The points tell the shapes
//!   apart, such as the bottom corner of the cube, which the sphere and the cylinder's side leave empty.
//! - Shading: the top of the sphere, the cylinder and the capsule is brighter than its bottom.
//! - Normal map: the plane and the quad are lit differently with the map than without it.
//! - Seam: across the seam of the sphere, the cylinder and the capsule, two pixels four apart differ by little more
//!   than two pixels four apart beside it. A tangent frame that turned at the seam would show a step there.
//! - Poles: a fourth shot draws the meshes with `materials/builtins_bump.material`, a bumpy normal map whose tilts
//!   cancel out. Around the top pole of the sphere and of the capsule it takes as much light from the plain shot as on
//!   the plane, which faces up as the poles do, within 4 levels. The tilt map is not used there: a map that tilts every normal one way turns round the pole, as the
//!   texture does.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const Quat = e.math3d.Quat;
const Vec3 = e.math3d.Vec3;

const empty_png = "zig-out/builtins_empty.png";
const mapped_png = "zig-out/builtins_mapped.png";
const plain_png = "zig-out/builtins_plain.png";
const bump_png = "zig-out/builtins_bump.png";

const Shape = struct {
    mesh: []const u8,
    lift: f32 = 0,
    turned: bool = false,
    inside: []const Vec3,
    outside: []const Vec3,
    top: ?Vec3 = null,
    bottom: ?Vec3 = null,
    seam: ?Vec3 = null,
    pole: ?Vec3 = null,
    mapped: ?Vec3 = null,
};

const shapes = [_]Shape{
    .{
        .mesh = "builtin:cube",
        .inside = &.{ Vec3.v(0, 0.5, 0.5), Vec3.v(0.42, 0.06, 0.5), Vec3.v(0, 1, 0) },
        .outside = &.{ Vec3.v(0.85, 0.5, 0), Vec3.v(-1, 0.5, 0) },
    },
    .{
        .mesh = "builtin:sphere",
        .turned = true,
        .inside = &.{ Vec3.v(0, 0.5, 0), Vec3.v(0.35, 0.5, 0) },
        .outside = &.{ Vec3.v(0.45, 0.03, 0.5), Vec3.v(-0.45, 0.03, 0.5), Vec3.v(0.75, 0.5, 0), Vec3.v(-0.75, 0.5, 0) },
        .top = Vec3.v(0, 0.9, 0.2),
        .bottom = Vec3.v(0, 0.2, 0.4),
        .seam = Vec3.v(0, 0.5, 0.5),
        .pole = Vec3.v(0, 1, 0),
    },
    .{
        .mesh = "builtin:cylinder",
        .turned = true,
        .inside = &.{ Vec3.v(0, 0.5, 0.5), Vec3.v(0.42, 0.1, 0.25), Vec3.v(0, 1, 0) },
        .outside = &.{ Vec3.v(0.8, 0.5, 0), Vec3.v(-0.8, 0.5, 0) },
        .top = Vec3.v(0, 1, 0),
        .bottom = Vec3.v(0, 0.3, 0.5),
        .seam = Vec3.v(0, 0.5, 0.5),
    },
    .{
        .mesh = "builtin:capsule",
        .turned = true,
        .inside = &.{ Vec3.v(0, 0.5, 0.25), Vec3.v(0.18, 0.5, 0) },
        .outside = &.{ Vec3.v(0.45, 0.5, 0), Vec3.v(-0.45, 0.5, 0), Vec3.v(0.22, 0.03, 0.25), Vec3.v(-0.22, 0.03, 0.25) },
        .top = Vec3.v(0, 0.95, 0.1),
        .bottom = Vec3.v(0, 0.08, 0.15),
        .seam = Vec3.v(0, 0.5, 0.25),
        .pole = Vec3.v(0, 1, 0),
    },
    .{
        .mesh = "builtin:plane",
        .inside = &.{ Vec3.v(0, 0, 0), Vec3.v(0.4, 0, 0.4), Vec3.v(-0.4, 0, -0.4) },
        .outside = &.{ Vec3.v(0, 0.45, 0), Vec3.v(0.7, 0, 0) },
        .mapped = Vec3.v(0, 0, 0),
    },
    .{
        .mesh = "builtin:quad",
        .lift = 0.5,
        .inside = &.{ Vec3.v(0, 0, 0), Vec3.v(0.42, 0.42, 0), Vec3.v(-0.42, -0.42, 0) },
        .outside = &.{ Vec3.v(0.65, 0, 0), Vec3.v(0, 0.65, 0) },
        .mapped = Vec3.v(0, 0, 0),
    },
    .{
        .mesh = "builtin:ground",
        .inside = &.{ Vec3.v(0, 0, 0), Vec3.v(0.9, 0, 0.9) },
        .outside = &.{Vec3.v(1.3, 0, 0)},
    },
};

fn baseOf(i: usize) Vec3 {
    return Vec3.v(-4.8 + 1.6 * @as(f32, @floatFromInt(i)), shapes[i].lift, 0);
}

fn worldOf(i: usize, p: Vec3) Vec3 {
    return baseOf(i).add(p);
}

fn lumaAt(img: gfx.Rgba, x: i32, y: i32) f32 {
    const xx: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(img.w)) - 1));
    const yy: usize = @intCast(std.math.clamp(y, 0, @as(i32, @intCast(img.h)) - 1));
    const o = (yy * img.w + xx) * 4;
    return common.luma(.{ @floatFromInt(img.px[o]), @floatFromInt(img.px[o + 1]), @floatFromInt(img.px[o + 2]) });
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    mapped: [shapes.len]ecs.Entity = undefined,
    plain: [shapes.len]ecs.Entity = undefined,
    bump: [shapes.len]ecs.Entity = undefined,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => for (shapes, 0..) |s, i| {
                const rot = if (s.turned) Quat.axisAngle(Vec3.up, std.math.pi) else Quat.identity;
                for ([_]*ecs.Entity{ &self.mapped[i], &self.plain[i], &self.bump[i] }, [_][]const u8{ "materials/builtins.material", "materials/builtins_flat.material", "materials/builtins_bump.material" }) |ent, material| {
                    ent.* = world.spawn(.{
                        tr.Transform3D{ .pos = baseOf(i), .rot = rot },
                        render3d.Mesh3D{ .mesh = s.mesh, .material = material, .visible = false, .cast_shadows = false },
                    });
                }
            },
            8 => gx.requestScreenshot(empty_png),
            10 => for (self.mapped) |ent| {
                world.get(render3d.Mesh3D, ent).?.visible = true;
            },
            18 => gx.requestScreenshot(mapped_png),
            20 => for (self.mapped, self.plain) |m, p| {
                world.get(render3d.Mesh3D, m).?.visible = false;
                world.get(render3d.Mesh3D, p).?.visible = true;
            },
            28 => gx.requestScreenshot(plain_png),
            30 => for (self.plain, self.bump) |p, b| {
                world.get(render3d.Mesh3D, p).?.visible = false;
                world.get(render3d.Mesh3D, b).?.visible = true;
            },
            38 => gx.requestScreenshot(bump_png),
            42 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL builtins: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        var imgs: [4]gfx.Rgba = undefined;
        for (&imgs, [_][:0]const u8{ empty_png, mapped_png, plain_png, bump_png }, 0..) |*img, path, k| {
            img.* = gfx.readImageFile(path) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path});
                for (imgs[0..k]) |done| done.deinit();
                return 1;
            };
        }
        defer for (imgs) |img| img.deinit();
        const empty, const mapped, const plain, const bump = imgs;
        const vp = gx.r3d.frame.vp;

        for (shapes, 0..) |s, i| {
            for ([_]gfx.Rgba{ mapped, plain }, [_][]const u8{ "normal-mapped", "plain" }) |img, how| {
                for (s.inside) |p| {
                    const px = common.pixelOf(vp, worldOf(i, p), img);
                    const d = @abs(common.luma(common.mean(img, px)) - common.luma(common.mean(empty, px)));
                    if (!(d > 6)) self.fail("the {s} {s} does not cover its point ({d}, {d}, {d}): luma {d:.1} from the empty shot, wanted above 6", .{ how, s.mesh, p.x, p.y, p.z, d });
                }
                for (s.outside) |p| {
                    const px = common.pixelOf(vp, worldOf(i, p), img);
                    const d = @abs(common.luma(common.mean(img, px)) - common.luma(common.mean(empty, px)));
                    if (!(d < 2)) self.fail("the {s} {s} covers the point ({d}, {d}, {d}) beside it: luma {d:.1} from the empty shot, wanted below 2 (pixel {d}, {d})", .{ how, s.mesh, p.x, p.y, p.z, d, px[0], px[1] });
                }
            }
            if (s.top) |top| {
                const lit = common.luma(common.mean(mapped, common.pixelOf(vp, worldOf(i, top), mapped)));
                const dark = common.luma(common.mean(mapped, common.pixelOf(vp, worldOf(i, s.bottom.?), mapped)));
                log.debug("checks3d: builtins: {s}: top {d:.1}, bottom {d:.1}\n", .{ s.mesh, lit, dark });
                if (!(lit > dark + 15)) self.fail("the top of the {s} is {d:.1} against {d:.1} at its bottom, wanted 15 brighter under the sun", .{ s.mesh, lit, dark });
            }
            if (s.mapped) |p| {
                const px = common.pixelOf(vp, worldOf(i, p), mapped);
                const with = common.luma(common.mean(mapped, px));
                const without = common.luma(common.mean(plain, px));
                log.debug("checks3d: builtins: {s}: {d:.1} with the normal map, {d:.1} without\n", .{ s.mesh, with, without });
                if (!(@abs(with - without) > 8)) self.fail("the normal map does not change the light of the {s}: {d:.1} with it, {d:.1} without, wanted 8 apart", .{ s.mesh, with, without });
            }
            if (s.seam) |p| {
                const px = common.pixelOf(vp, worldOf(i, p), mapped);
                const across = @abs(lumaAt(mapped, px[0] + 2, px[1]) - lumaAt(mapped, px[0] - 2, px[1]));
                const beside = @max(@abs(lumaAt(mapped, px[0] - 2, px[1]) - lumaAt(mapped, px[0] - 6, px[1])), @abs(lumaAt(mapped, px[0] + 6, px[1]) - lumaAt(mapped, px[0] + 2, px[1])));
                log.debug("checks3d: builtins: {s}: {d:.1} across the seam, {d:.1} beside it\n", .{ s.mesh, across, beside });
                if (!(across <= beside + 4)) self.fail("the seam of the {s} shows: luma changes {d:.1} across it, {d:.1} beside it, wanted at most 4 more", .{ s.mesh, across, beside });
            }
            if (s.pole) |p| {
                var drop: [2]f32 = undefined;
                const plane = comptime for (shapes, 0..) |sh, k| {
                    if (std.mem.eql(u8, sh.mesh, "builtin:plane")) break k;
                } else unreachable;
                for (&drop, [_]Vec3{ worldOf(i, p), worldOf(plane, Vec3.v(0, 0, 0)) }) |*d, at| {
                    const centre = common.pixelOf(vp, at, bump);
                    var sum: f32 = 0;
                    var n: f32 = 0;
                    var y: i32 = 0;
                    while (y <= 8) : (y += 1) {
                        var x: i32 = -4;
                        while (x <= 4) : (x += 1) {
                            const flat = lumaAt(plain, centre[0] + x, centre[1] + y);
                            if (!(@abs(flat - lumaAt(empty, centre[0] + x, centre[1] + y)) > 10)) continue;
                            sum += flat - lumaAt(bump, centre[0] + x, centre[1] + y);
                            n += 1;
                        }
                    }
                    if (!(n >= 20)) self.fail("only {d} pixels drawn around ({d}, {d}, {d}), wanted 20", .{ n, at.x, at.y, at.z });
                    d.* = sum / @max(n, 1);
                }
                log.debug("checks3d: builtins: {s}: the bump map takes {d:.1} levels of light at the pole, {d:.1} on the plane, which faces up too\n", .{ s.mesh, drop[0], drop[1] });
                if (!(@abs(drop[0] - drop[1]) <= 4)) self.fail("the pole of the {s} shows: the bump map takes {d:.1} levels of light there and {d:.1} on the plane, which faces up too, wanted at most 4 apart", .{ s.mesh, drop[0], drop[1] });
            }
        }
        if (!self.failed) log.debug("checks3d: builtins check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};
