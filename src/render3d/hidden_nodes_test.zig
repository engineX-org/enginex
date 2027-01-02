const Assets = @import("../Assets.zig");
const camera3d = @import("../camera3d.zig");
const collider = @import("collider.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const m3 = @import("../math3d.zig");
const render = @import("render.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;

const Rig = struct {
    gx: *gfx.Gfx,
    loaded: *Assets,
    link: ecs.RunLink,
    w: ecs.World,

    fn open(r: *Rig) !void {
        r.gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
        r.loaded = try Assets.create(.{ .gpa = std.testing.allocator });
        r.loaded.files.setRoot("assets/3d");
        r.link = .{ .gpa = std.testing.allocator, .gfx = r.gx, .assets = r.loaded };
        r.w = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 2, .link = &r.link });
        tr.install3D(&r.w);
        camera3d.install(&r.w);
        render.install(&r.w);
    }

    fn deinit(r: *Rig) void {
        r.gx.r3d.settings.occlusion_culling = false;
        r.w.deinit();
        r.link.deinit();
        r.loaded.destroy();
        r.gx.destroy();
    }

    fn frame(r: *Rig, e: ecs.Entity) usize {
        r.w.update(1.0 / 60.0);
        render.Render3d.beginFrame(&r.w, camera3d.current(&r.w), 1);
        var n: usize = 0;
        for (r.gx.r3d.camera_opaque.items.items) |it| {
            if (it.id == e.index) n += 1;
        }
        return n;
    }
};

test "render3d: hidden nodes leave the draw lists, the bounds and the occluders with the nodes below them, and come back without a reload" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 1, 2.2) }, comps.Camera3D{ .far = 100 } });
    const knight = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "checks/knight.glb" } });
    _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -6) }, comps.Mesh3D{ .mesh = "builtin:cube" } });
    r.gx.r3d.settings.occlusion_culling = true;

    const all = r.frame(knight);
    try std.testing.expectEqual(@as(usize, 6), all);
    const full = render.modelBounds(.{ .w = &r.w, .e = knight }).?.local;
    const all_tris = r.gx.r3d.stats.occluder_triangles;

    const mr = r.w.get(comps.Mesh3D, knight).?;
    const pipes = r.gx.r3d.pipes.items.len;
    mr.hidden_nodes = &.{"HandL"};
    try std.testing.expectEqual(@as(usize, 4), r.frame(knight));
    const without_left = render.modelBounds(.{ .w = &r.w, .e = knight }).?.local;
    try std.testing.expect(without_left.min.x > full.min.x + 0.2);
    try std.testing.expectEqual(full.max.x, without_left.max.x);
    try std.testing.expectEqual(all_tris - 24, r.gx.r3d.stats.occluder_triangles);

    mr.hidden_nodes = &.{ "HandL", "Axe" };
    try std.testing.expectEqual(@as(usize, 3), r.frame(knight));
    mr.hidden_nodes = &.{"Knight"};
    try std.testing.expectEqual(@as(usize, 0), r.frame(knight));
    try std.testing.expect(render.modelBounds(.{ .w = &r.w, .e = knight }).?.local.isEmpty());
    mr.hidden_nodes = &.{ "#7", "Gone" };
    try std.testing.expectEqual(@as(usize, 5), r.frame(knight));
    mr.hidden_nodes = &.{};
    try std.testing.expectEqual(all, r.frame(knight));
    try std.testing.expectEqual(pipes, r.gx.r3d.pipes.items.len);
}

test "render3d: hiding the mesh node of a skinned mesh hides that mesh, and hiding a joint leaves the skinned meshes it moves" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 1, 8) }, comps.Camera3D{ .far = 100 } });
    const ribbons = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "checks/twoskin.glb" } });
    const both = r.frame(ribbons);
    try std.testing.expect(both >= 2);
    const full = render.modelBounds(.{ .w = &r.w, .e = ribbons }).?.local;
    const mr = r.w.get(comps.Mesh3D, ribbons).?;
    mr.hidden_nodes = &.{"spine0"};
    try std.testing.expectEqual(both, r.frame(ribbons));
    mr.hidden_nodes = &.{"RibbonLeft"};
    try std.testing.expectEqual(both / 2, r.frame(ribbons));
    const right = render.modelBounds(.{ .w = &r.w, .e = ribbons }).?.local;
    try std.testing.expect(right.min.x > full.min.x + 0.1);
}

test "render3d: a collider made from a model leaves out its hidden nodes" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    const full = collider.shapeFor(&r.w, .{ .source = "checks/knight.glb", .mode = .box, .scale = Vec3.one }).?;
    const unarmed = collider.shapeFor(&r.w, .{ .source = "checks/knight.glb", .mode = .box, .scale = Vec3.one, .hidden = &.{ "HandL", "HandR" } }).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), unarmed.shape.box.x, 1e-4);
    try std.testing.expect(full.shape.box.x > 0.8);
}
