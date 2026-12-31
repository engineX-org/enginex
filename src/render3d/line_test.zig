const app = @import("../app.zig");
const Assets = @import("../Assets.zig");
const assets = @import("assets.zig");
const cam3d = @import("../camera3d.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const math = @import("../math.zig");
const render = @import("render.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const testing = std.testing;
const alloc = testing.allocator;

const Rig = struct {
    gx: *gfx.Gfx,
    loaded: *Assets,
    link: ecs.RunLink,
    w: ecs.World,

    fn open(r: *Rig) !void {
        r.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        r.loaded = try Assets.create(.{ .gpa = alloc });
        r.link = .{ .gpa = alloc, .gfx = r.gx, .assets = r.loaded };
        r.w = try ecs.World.init(.{ .gpa = alloc, .threads = 2, .link = &r.link });
        tr.install3D(&r.w);
        cam3d.install(&r.w);
        render.install(&r.w);
        _ = r.w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 100 } });
    }

    fn deinit(r: *Rig) void {
        r.w.deinit();
        r.link.deinit();
        r.loaded.destroy();
        r.gx.destroy();
    }

    fn frame(r: *Rig) void {
        r.w.update(1.0 / 60.0);
        render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    }
};

const tri_indices = [_]u32{ 0, 1, 2 };

fn triangleAt(z: f32) [3]Vec3 {
    return .{ Vec3.v(-1, 0, z), Vec3.v(1, 0, z), Vec3.v(0, 1, z) };
}

test "render3d: a model from fromVertices draws through a Mesh3D, and new vertices move its bounds and its draws" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    const models = &r.loaded.models;
    const ent = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "runtime:sail" } });
    r.frame();
    try testing.expectEqual(@as(u32, 0), r.gx.r3d.stats.visible);
    try testing.expect(!r.w.get(comps.Mesh3D, ent).?.rt.failed);

    const front = triangleAt(-5);
    const h = try models.fromVertices(.{ .name = "runtime:sail", .positions = &front, .indices = &tri_indices, .material = .{ .base_color = .{ 1, 0, 0, 1 } } });
    r.frame();
    try testing.expectEqual(@as(u32, 1), r.gx.r3d.stats.visible);
    try testing.expectEqual(h, r.w.get(comps.Mesh3D, ent).?.rt.asset);
    const md = &models.get(h).model;
    for (md.meshes[0].vertices) |v| try testing.expect(v.normal[2] > 0.99);
    try testing.expectEqual(@as(f32, -5), md.bounds.max.z);

    const behind = triangleAt(5);
    try testing.expectEqual(h, try models.fromVertices(.{ .name = "runtime:sail", .positions = &behind, .indices = &tri_indices }));
    r.frame();
    try testing.expectEqual(@as(u32, 0), r.gx.r3d.stats.visible);
    try testing.expectEqual(@as(f32, 5), md.bounds.min.z);

    const quad = [_]Vec3{ Vec3.v(-1, 0, -4), Vec3.v(1, 0, -4), Vec3.v(1, 1, -4), Vec3.v(-1, 1, -4) };
    _ = try models.fromVertices(.{ .name = "runtime:sail", .positions = &quad, .indices = &.{ 0, 1, 2, 0, 2, 3 } });
    r.frame();
    try testing.expectEqual(@as(u32, 1), r.gx.r3d.stats.visible);
    try testing.expectEqual(@as(usize, 6), md.meshes[0].indices.len);

    const uvs = [_]math.Vec2{ .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 }, .{ .x = 0, .y = 1 } };
    const uvs1 = [_]math.Vec2{ .{ .x = 0.5, .y = 0.25 }, .{ .x = 0.75, .y = 0.5 }, .{ .x = 1, .y = 1 } };
    _ = try models.fromVertices(.{ .name = "runtime:sail", .positions = &front, .uvs = &uvs, .uvs1 = &uvs1, .colors = &.{ .{ 1, 0, 0, 1 }, .{ 0, 1, 0, 0.5 }, .{ 0, 0, 1, 0 } }, .indices = &tri_indices });
    r.frame();
    try testing.expectEqual(@as(u32, 1), r.gx.r3d.stats.visible);
    const v = md.meshes[0].vertices;
    try testing.expectEqual([2]f32{ 0.75, 0.5 }, v[1].uv1);
    try testing.expectEqual([4]u16{ 0, 65535, 0, 32768 }, v[1].color);
    _ = try models.fromVertices(.{ .name = "runtime:sail", .positions = &front, .uvs = &uvs, .indices = &tri_indices });
    try testing.expectEqual([2]f32{ 1, 0 }, md.meshes[0].vertices[1].uv1);
    try testing.expectEqual([4]u16{ 65535, 65535, 65535, 65535 }, md.meshes[0].vertices[1].color);
}

test "render3d: a handle to an unloaded model is refused once another model takes its slot, and a Mesh3D that holds it draws nothing" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    const models = &r.loaded.models;
    const front = triangleAt(-5);
    const ent = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "runtime:old" } });
    const old = try models.fromVertices(.{ .name = "runtime:old", .positions = &front, .indices = &tri_indices });
    r.frame();
    try testing.expectEqual(@as(u32, 1), r.gx.r3d.stats.visible);
    try testing.expectEqual(old, r.w.get(comps.Mesh3D, ent).?.rt.asset);

    models.unload(old);
    const new = try models.fromVertices(.{ .name = "runtime:new", .positions = &front, .indices = &tri_indices });
    try testing.expectEqual(old.index, new.index);
    try testing.expect(new != old);
    try testing.expect(!models.alive(old));
    try testing.expect(models.alive(new));
    try testing.expect(!models.madeByGame(old));
    try testing.expect(models.find("runtime:old") == null);
    models.unload(old);
    try testing.expect(models.alive(new));

    r.frame();
    try testing.expectEqual(@as(u32, 0), r.gx.r3d.stats.visible);
    try testing.expectEqual(assets.invalid, r.w.get(comps.Mesh3D, ent).?.rt.asset);

    models.unloadAll();
    const after = try models.fromVertices(.{ .name = "runtime:after", .positions = &front, .indices = &tri_indices });
    try testing.expectEqual(new.index, after.index);
    try testing.expect(!models.alive(new));
    try testing.expect(models.alive(after));
}

test "render3d: fromVertices refuses a name without the prefix and triangles that do not fit their positions" {
    const loaded = try Assets.create(.{ .gpa = alloc });
    defer loaded.destroy();
    const models = &loaded.models;
    const tri = triangleAt(0);
    log.expectErr(.{ .contains = "fromVertices" });
    try testing.expectError(error.Invalid, models.fromVertices(.{ .name = "sail", .positions = &tri, .indices = &tri_indices }));
    try testing.expectError(error.Invalid, models.fromVertices(.{ .name = "runtime:sail", .positions = &tri, .indices = &.{ 0, 1, 3 } }));
    try testing.expectError(error.Invalid, models.fromVertices(.{ .name = "runtime:sail", .positions = &tri, .indices = &.{ 0, 1 } }));
    try testing.expectError(error.Invalid, models.fromVertices(.{ .name = "runtime:sail", .positions = &tri, .normals = &.{Vec3.up}, .indices = &tri_indices }));
    try testing.expectError(error.Invalid, models.fromVertices(.{ .name = "runtime:sail", .positions = &tri, .uvs1 = &.{.{ .x = 0, .y = 0 }}, .indices = &tri_indices }));
    try testing.expectError(error.Invalid, models.fromVertices(.{ .name = "runtime:sail", .positions = &tri, .colors = &.{.{ 1, 0, 0, 1 }}, .indices = &tri_indices }));
    try testing.expectEqual(@as(u32, 6), log.expectedErrCount());
    _ = log.endExpectedErr();
    try testing.expect(models.find("runtime:sail") == null);
}

test "render3d: a Line3D draws a camera facing ribbon through its points, follows them and frees its model with the entity" {
    var r: Rig = undefined;
    try r.open();
    defer r.deinit();
    const models = &r.loaded.models;
    const pts = [_]Vec3{ Vec3.v(-2, 0, -6), Vec3.v(0, 0.5, -6), Vec3.v(2, 0, -6) };
    const ent = r.w.spawn(.{ tr.Transform3D{}, comps.Line3D{ .points = &pts, .width = 0.2 } });
    r.frame();
    const mr = r.w.get(comps.Mesh3D, ent).?;
    try testing.expectEqual(@as(u32, 1), r.gx.r3d.stats.visible);
    const h = mr.rt.asset;
    const mesh = &models.get(h).model.meshes[0];
    try testing.expectEqual(@as(usize, 6), mesh.vertices.len);
    try testing.expectEqual(@as(usize, 12), mesh.indices.len);
    for (0..3) |i| {
        const a = mesh.vertices[2 * i];
        const b = mesh.vertices[2 * i + 1];
        const gap = Vec3.v(a.pos[0] - b.pos[0], a.pos[1] - b.pos[1], a.pos[2] - b.pos[2]).length();
        try testing.expectApproxEqAbs(@as(f32, 0.2), gap, 1e-4);
        const to_eye = Vec3.v(-a.pos[0], -a.pos[1], -a.pos[2]).normalized();
        try testing.expect(Vec3.v(a.normal[0], a.normal[1], a.normal[2]).dot(to_eye) > 0.9);
    }
    try testing.expectEqual(comps.Mesh3D.GiMode.dynamic, mr.gi_mode);

    const moved = [_]Vec3{ Vec3.v(-2, 3, -6), Vec3.v(2, 3, -6) };
    r.w.get(comps.Line3D, ent).?.points = &moved;
    r.frame();
    try testing.expectEqual(h, r.w.get(comps.Mesh3D, ent).?.rt.asset);
    try testing.expectEqual(@as(usize, 4), models.get(h).model.meshes[0].vertices.len);
    try testing.expect(models.get(h).model.bounds.min.y > 2.8);

    r.w.get(comps.Line3D, ent).?.points = moved[0..1];
    r.frame();
    try testing.expectEqual(@as(u32, 0), r.gx.r3d.stats.visible);

    r.w.destroy(ent);
    r.frame();
    try testing.expect(!models.alive(h));
}

const line_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "fishing line",
    \\            .components = .{
    \\                .Transform3D = .{},
    \\                .Line3D = .{ .points = .{ .{ 0, 2, 0 }, .{ 1, 1.5, -2 }, .{ 2, 0, -4 } }, .width = 0.01, .facing = .up, .up = .{ 0, 0, 1 } },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "render3d: a Line3D loads from a scene with its points, gets its Mesh3D, and saves without it" {
    const reg = scene.Registry.init(scene.builtin_components);
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = scene.loadBytes(&w, &prefabs, "line.scene", line_text, .{ .diag = &diag }) catch |e| {
        log.err("{s}\n", .{diag.message()});
        return e;
    };
    defer loaded.deinit();
    var it = w.query(.{comps.Line3D}).chunks();
    const ch = it.next().?;
    const ent = ch.entities()[0];
    const line = w.get(comps.Line3D, ent).?;
    try testing.expectEqual(@as(usize, 3), line.points.len);
    try testing.expect(line.points[1].eql(Vec3.v(1, 1.5, -2)));
    try testing.expectEqual(comps.Line3D.Facing.up, line.facing);
    try testing.expect(w.get(comps.Mesh3D, ent) != null);
    try testing.expect(w.get(tr.PrevTransform3D, ent) != null);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{});
    try testing.expectEqualStrings(line_text, out.written());
}

const Rising = struct {
    gpa: std.mem.Allocator,
    points: [2]Vec3 = .{ Vec3.v(-1, 0, -5), Vec3.v(1, 0, -5) },

    pub fn install(ctx: *app.Ctx) void {
        tr.install3D(ctx.world);
        cam3d.install(ctx.world);
        render.install(ctx.world);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *app.Ctx }) !*Rising {
        const g = try o.gpa.create(Rising);
        g.* = .{ .gpa = o.gpa };
        return g;
    }

    pub fn destroy(g: *Rising) void {
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Rising, ctx: *app.Ctx, _: f32) void {
        for (&g.points) |*p| p.y += 1;
        var it = ctx.world.query(.{*comps.Line3D}).chunks();
        while (it.next()) |ch| for (ch.slice(comps.Line3D)) |*line| {
            line.points = &g.points;
        };
    }
};

test "render3d: a headless run builds the model of a Line3D every tick, and its bounds follow the points" {
    const line_scene: [:0]const u8 =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Transform3D = .{}, .Camera3D = .{} } },
        \\    .{ .id = 2, .components = .{ .Transform3D = .{}, .Line3D = .{ .width = 0.5 } } },
        \\} }
        \\
    ;
    var h = try app.Harness(Rising).init(alloc, .{
        .name = "line-headless",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/line.scene\" }" }, .{ .path = "scenes/line.scene", .bytes = line_scene } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const ent = h.ctx.scenes.first().?.find(2).?;
    const models = &h.ctx.assets.models;
    h.tick(1);
    const mr = h.ctx.world.get(comps.Mesh3D, ent).?;
    try testing.expect(models.madeByGame(mr.rt.asset));
    const h0 = mr.rt.asset;
    var b = models.get(h0).model.bounds;
    try testing.expectApproxEqAbs(@as(f32, -1), b.min.x, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 1), b.center().y, 0.3);
    h.tick(2);
    try testing.expectEqual(h0, h.ctx.world.get(comps.Mesh3D, ent).?.rt.asset);
    b = models.get(h0).model.bounds;
    try testing.expectApproxEqAbs(@as(f32, 3), b.center().y, 0.3);
    try testing.expectEqual(@as(usize, 4), models.get(h0).model.meshes[0].vertices.len);
}
