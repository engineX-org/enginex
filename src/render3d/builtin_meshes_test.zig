const Assets = @import("../Assets.zig");
const camera3d = @import("../camera3d.zig");
const collider = @import("collider.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const model = @import("model.zig");
const p3 = @import("../physics3d/physics3d.zig");
const render = @import("render.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Layer = enum { world };
const L = p3.Layers(Layer);

const Rig = struct {
    gx: *gfx.Gfx,
    loaded: *Assets,
    link: ecs.RunLink,
    w: ecs.World,

    fn open(r: *Rig) !void {
        r.gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
        r.loaded = try Assets.create(.{ .gpa = std.testing.allocator });
        r.link = .{ .gpa = std.testing.allocator, .gfx = r.gx, .assets = r.loaded };
        r.w = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 2, .link = &r.link });
        tr.install3D(&r.w);
        camera3d.install(&r.w);
        render.install(&r.w);
    }

    fn deinit(r: *Rig) void {
        r.w.deinit();
        r.link.deinit();
        r.loaded.destroy();
        r.gx.destroy();
    }

    fn physics(r: *Rig) void {
        var mx = L.Matrix.none();
        mx.collide(.world, .world);
        p3.install(&r.w, .{ .layers = mx, .max_bodies = 16, .workers = 1 });
        collider.install(&r.w, Layer);
    }

    fn drawn(r: *Rig, e: ecs.Entity) usize {
        r.w.update(1.0 / 60.0);
        render.Render3d.beginFrame(&r.w, camera3d.current(&r.w), 1);
        var n: usize = 0;
        for (r.gx.r3d.camera_opaque.items.items) |it| {
            if (it.id == e.index) n += 1;
        }
        return n;
    }
};

const Box = struct { min: [3]f32, max: [3]f32 };

const wanted = [_]struct { name: []const u8, box: Box }{
    .{ .name = "builtin:cube", .box = .{ .min = .{ -0.5, 0, -0.5 }, .max = .{ 0.5, 1, 0.5 } } },
    .{ .name = "builtin:sphere", .box = .{ .min = .{ -0.5, 0, -0.5 }, .max = .{ 0.5, 1, 0.5 } } },
    .{ .name = "builtin:cylinder", .box = .{ .min = .{ -0.5, 0, -0.5 }, .max = .{ 0.5, 1, 0.5 } } },
    .{ .name = "builtin:capsule", .box = .{ .min = .{ -0.25, 0, -0.25 }, .max = .{ 0.25, 1, 0.25 } } },
    .{ .name = "builtin:plane", .box = .{ .min = .{ -0.5, 0, -0.5 }, .max = .{ 0.5, 0, 0.5 } } },
    .{ .name = "builtin:quad", .box = .{ .min = .{ -0.5, -0.5, 0 }, .max = .{ 0.5, 0.5, 0 } } },
    .{ .name = "builtin:ground", .box = .{ .min = .{ -1, 0, -1 }, .max = .{ 1, 0, 1 } } },
};

fn expectBox(want: Box, got: m3.Aabb, name: []const u8) !void {
    const lo = [3]f32{ got.min.x, got.min.y, got.min.z };
    const hi = [3]f32{ got.max.x, got.max.y, got.max.z };
    for (0..3) |k| {
        if (@abs(lo[k] - want.min[k]) > 1e-4 or @abs(hi[k] - want.max[k]) > 1e-4) {
            log.err("{s}: box {any} .. {any}, wanted {any} .. {any}\n", .{ name, lo, hi, want.min, want.max });
            return error.TestUnexpectedResult;
        }
    }
}

test "render3d: each builtin mesh spawns with its documented box, draws, follows its transform, and hides by its one node" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    try std.testing.expectEqual(wanted.len, model.builtin_names.len);
    _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 2, 12) }, comps.Camera3D{ .far = 100 } });
    const at = Vec3.v(1, 0.5, -2);
    const scale = Vec3.v(2, 3, 4);
    for (wanted) |want| {
        const e = r.w.spawn(.{ tr.Transform3D{ .pos = at, .scale = scale }, comps.Mesh3D{ .mesh = want.name } });
        const b = render.modelBounds(.{ .w = &r.w, .e = e }) orelse return error.NoBounds;
        try expectBox(want.box, b.local, want.name);
        r.w.update(1.0 / 60.0);
        const world = render.modelBounds(.{ .w = &r.w, .e = e }).?.world;
        var placed: Box = undefined;
        for (0..3) |k| {
            const s = [3]f32{ scale.x, scale.y, scale.z };
            const p = [3]f32{ at.x, at.y, at.z };
            placed.min[k] = p[k] + want.box.min[k] * s[k];
            placed.max[k] = p[k] + want.box.max[k] * s[k];
        }
        try expectBox(placed, world, want.name);
        try std.testing.expect(r.drawn(e) == 1);
        r.w.get(comps.Mesh3D, e).?.hidden_nodes = &.{want.name};
        try std.testing.expectEqual(@as(usize, 0), r.drawn(e));
        try std.testing.expect(render.modelBounds(.{ .w = &r.w, .e = e }).?.local.isEmpty());
        r.w.destroy(e);
    }
}

test "render3d: a box collider made from a builtin mesh is the mesh's box" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    for (wanted) |want| {
        const made = collider.shapeFor(&r.w, .{ .source = want.name, .mode = .box, .scale = Vec3.one }) orelse return error.NoShape;
        const half = made.shape.box;
        const centre = made.offset;
        try expectBox(want.box, .{ .min = centre.sub(half), .max = centre.add(half) }, want.name);
    }
}

fn expectNear(want: f32, got: f32, what: []const u8) !void {
    if (@abs(want - got) <= 1e-4) return;
    log.err("{s}: {d}, wanted {d}\n", .{ what, got, want });
    return error.TestUnexpectedResult;
}

test "render3d: a hull collider of the round builtin meshes is the exact sphere, capsule or cylinder of the mesh, scaled, and a stretched one is the hull" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    r.physics();
    for ([_]struct { mesh: []const u8, scale: Vec3 }{
        .{ .mesh = "builtin:sphere", .scale = Vec3.v(2, 2, 2) },
        .{ .mesh = "builtin:sphere", .scale = Vec3.v(-0.5, 0.5, 0.5) },
        .{ .mesh = "builtin:capsule", .scale = Vec3.v(2, 3, 2) },
        .{ .mesh = "builtin:capsule", .scale = Vec3.v(1, 1, 1) },
        .{ .mesh = "builtin:cylinder", .scale = Vec3.v(2, 3, 2) },
    }) |case| {
        const hull = collider.shapeFor(&r.w, .{ .source = case.mesh, .mode = .hull, .scale = case.scale }) orelse return error.NoShape;
        const box = collider.shapeFor(&r.w, .{ .source = case.mesh, .mode = .box, .scale = case.scale }).?;
        try expectNear(box.offset.y, hull.offset.y, case.mesh);
        const half = box.shape.box;
        switch (hull.shape) {
            .sphere => |radius| {
                try std.testing.expectEqualStrings("builtin:sphere", case.mesh);
                try expectNear(half.x, radius, "sphere radius");
                try expectNear(half.y, radius, "sphere radius");
            },
            .capsule => |cap| {
                try std.testing.expectEqualStrings("builtin:capsule", case.mesh);
                try expectNear(half.x, cap.radius, "capsule radius");
                try expectNear(half.y, cap.half_height + cap.radius, "capsule half height");
            },
            .cylinder => |cyl| {
                try std.testing.expectEqualStrings("builtin:cylinder", case.mesh);
                try expectNear(half.x, cyl.radius, "cylinder radius");
                try expectNear(half.y, cyl.half_height, "cylinder half height");
            },
            else => {
                log.err("{s} at scale {any}: a {s} collider, wanted its round shape\n", .{ case.mesh, case.scale, @tagName(hull.shape) });
                return error.TestUnexpectedResult;
            },
        }
    }
    for ([_]struct { mesh: []const u8, scale: Vec3 }{
        .{ .mesh = "builtin:sphere", .scale = Vec3.v(1, 2, 1) },
        .{ .mesh = "builtin:capsule", .scale = Vec3.v(2, 0.5, 2) },
        .{ .mesh = "builtin:cylinder", .scale = Vec3.v(1, 1, 2) },
        .{ .mesh = "builtin:cube", .scale = Vec3.one },
    }) |case| {
        const made = collider.shapeFor(&r.w, .{ .source = case.mesh, .mode = .hull, .scale = case.scale }) orelse return error.NoShape;
        try std.testing.expect(made.shape == .convex_hull);
    }
}

test "render3d: a ball with a hull collider of builtin:sphere rolls down a slope on one point: its centre keeps its height above the slope and it turns as fast as it rolls" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    r.physics();
    const angle: f32 = 20.0 * std.math.pi / 180.0;
    const up = Vec3.v(-@sin(angle), @cos(angle), 0);
    _ = r.w.spawn(.{ tr.Transform3D{ .rot = m3.Quat.axisAngle(Vec3.v(0, 0, 1), angle) }, p3.Body3D{ .kind = .static }, L.Collider3D{ .shape = .{ .box = Vec3.v(20, 0.5, 4) }, .layer = .world } });
    const start = up.scale(1.01).sub(Vec3.v(0, 0.5, 0));
    const ball = r.w.spawn(.{ tr.Transform3D{ .pos = start }, p3.Body3D{ .can_sleep = false, .angular_damping = 0 }, collider.ModelCollider(Layer){ .source = "builtin:sphere", .mode = .hull, .layer = .world, .friction = 1 } });
    var lowest: f32 = std.math.inf(f32);
    var highest: f32 = -std.math.inf(f32);
    for (0..90) |tick| {
        r.w.update(1.0 / 60.0);
        if (tick < 30) continue;
        const t = r.w.get(tr.Transform3D, ball).?;
        const centre = t.pos.add(t.rot.rotate(Vec3.v(0, 0.5, 0)));
        const height = up.dot(centre) - 0.5;
        lowest = @min(lowest, height);
        highest = @max(highest, height);
    }
    try std.testing.expect(r.w.get(L.Collider3D, ball).?.shape == .sphere);
    const body = r.w.get(p3.Body3D, ball).?;
    const speed = body.velocity.length();
    const spin = body.angular_velocity.length();
    log.debug("render3d: rolling ball: centre {d:.4} to {d:.4} above the slope, {d:.3} m/s, {d:.3} rad/s\n", .{ lowest, highest, speed, spin });
    try std.testing.expect(speed > 1);
    try std.testing.expect(@abs(lowest - 0.5) < 0.02 and highest - lowest < 1e-3);
    try std.testing.expect(@abs(spin * 0.5 - speed) < 0.05 * speed);
}
