const Assets = @import("../Assets.zig");
const assets = @import("assets.zig");
const cam3d = @import("../camera3d.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const render = @import("render.zig");
const std = @import("std");
const terrain = @import("terrain.zig");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const testing = std.testing;

const Rig = struct {
    gx: *gfx.Gfx,
    loaded: *Assets,
    link: ecs.RunLink,
    w: ecs.World,

    fn create(o: struct { gpa: std.mem.Allocator }) !*Rig {
        const r = try o.gpa.create(Rig);
        errdefer o.gpa.destroy(r);
        r.gx = try gfx.Gfx.create(.{ .gpa = o.gpa, .headless = true });
        r.loaded = try Assets.create(.{ .gpa = o.gpa });
        r.link = .{ .gpa = o.gpa, .gfx = r.gx, .assets = r.loaded };
        r.w = try ecs.World.init(.{ .gpa = o.gpa, .threads = 0, .link = &r.link });
        tr.install3D(&r.w);
        cam3d.install(&r.w);
        render.install(&r.w);
        return r;
    }

    fn destroy(r: *Rig) void {
        r.w.deinit();
        r.link.deinit();
        r.loaded.destroy();
        r.gx.destroy();
        testing.allocator.destroy(r);
    }
};

fn shape(t: terrain.Terrain) void {
    const d = t.data;
    for (0..d.samples) |j| for (0..d.samples) |i| {
        const p = t.localPos(@intCast(i), @intCast(j));
        d.heights[j * d.samples + i] = 4 - @abs(p.x) / 2 + p.z / 8 + @as(f32, @floatFromInt((i * 7 + j * 3) % 5)) * 0.1;
    };
    d.changed(.{});
}

fn expectSurface(t: terrain.Terrain) !void {
    const d = t.data;
    const u = t.up();
    for (0..d.samples) |j| for (0..d.samples) |i| {
        const p = t.samplePos(@intCast(i), @intCast(j));
        try testing.expectApproxEqAbs(p.dot(u), t.heightAt(p.add(u.scale(3))).?, 1e-3);
    };
    const a = t.samplePos(3, 5);
    const b = t.samplePos(4, 5);
    const c = t.samplePos(3, 6);
    const dd = t.samplePos(4, 6);
    for ([_][2]f32{ .{ 0.2, 0.7 }, .{ 0.7, 0.2 }, .{ 0.5, 0.5 }, .{ 0.05, 0.95 } }) |f| {
        const tri = if (f[1] >= f[0]) [3]Vec3{ a, c, dd } else [3]Vec3{ a, dd, b };
        const on = if (f[1] >= f[0]) a.add(c.sub(a).scale(f[1])).add(dd.sub(c).scale(f[0])) else a.add(dd.sub(b).scale(f[1])).add(b.sub(a).scale(f[0]));
        const above = on.add(u.scale(2.5));
        try testing.expectApproxEqAbs(on.dot(u), t.heightAt(above).?, 1e-3);
        const n = t.normalAt(above).?;
        const face = tri[1].sub(tri[0]).cross(tri[2].sub(tri[0])).normalized();
        try testing.expectApproxEqAbs(@as(f32, 1), n.dot(face), 1e-5);
        try testing.expect(n.dot(u) > 0);
        const hit = t.raycast(.{ .from = above.add(Vec3.v(0.3, 0, -0.2)), .dir = u.neg().add(Vec3.v(-0.3, 0, 0.2).scale(1.0 / 2.5)) }).?;
        try testing.expect(hit.point.sub(on).length() < 1e-2);
        try testing.expect(t.raycast(.{ .from = on.sub(u.scale(2)), .dir = u.neg() }) == null);
    }
    try testing.expectEqual(@as(?f32, null), t.heightAt(t.samplePos(0, 0).sub(t.at.rot.rotate(Vec3.v(1, 0, 0)))));
}

test "render3d: terrain: heightAt is the grid's samples at the samples and the triangle split from corner (i, j) to (i + 1, j + 1) between them" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const e = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(10, -2, 5) }, terrain.Terrain3D{ .resolution = 17, .size = .{ .x = 32, .y = 16 } } });
    r.w.update(1.0 / 60.0);
    const t = terrain.Terrain.of(&r.w, e).?;
    try testing.expectEqual(@as(u32, 17), t.data.samples);
    shape(t);
    try expectSurface(t);
    const d = t.data;
    try testing.expectEqual(Vec3.v(10 - 16, -2 + d.height(0, 0), 5 - 8), t.samplePos(0, 0));
    try testing.expectEqual(Vec3.v(10 + 16, -2 + d.height(16, 16), 5 + 8), t.samplePos(16, 16));
    const p = t.samplePos(7, 9);
    try testing.expectApproxEqAbs(p.y, t.heightAt(Vec3.v(p.x, 100, p.z)).?, 1e-4);
    try testing.expectEqual(@as(?f32, null), t.heightAt(Vec3.v(10 - 16.5, 0, 5)));
    try testing.expectEqual(@as(?f32, null), t.heightAt(Vec3.v(10, 0, 5 + 8.5)));
}

test "render3d: terrain: a turned and scaled terrain puts its samples through the entity's transform, and heightAt, normalAt and raycast follow" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const rot = m3.Quat.fromEuler(std.math.degreesToRadians(10), std.math.degreesToRadians(30), 0);
    const scale = Vec3.v(0.5, 1.5, 0.75);
    const e = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(4, 1, -3), .rot = rot, .scale = scale }, terrain.Terrain3D{ .resolution = 17, .size = .{ .x = 32, .y = 16 } } });
    r.w.update(1.0 / 60.0);
    const t = terrain.Terrain.of(&r.w, e).?;
    shape(t);
    const l = t.localPos(5, 11);
    try testing.expect(t.samplePos(5, 11).approx(Vec3.v(4, 1, -3).add(rot.rotate(l.mul(scale))), 1e-4));
    try testing.expect(t.up().approx(rot.rotate(Vec3.up), 1e-5));
    try expectSurface(t);
}

test "render3d: terrain: a grid of a size that is not one more than a power of two does not load and says why" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const e = r.w.spawn(.{ tr.Transform3D{}, terrain.Terrain3D{ .resolution = 20 } });
    log.expectErr(.{ .contains = "a resolution of 20 samples; a flat grid has one more than a power of two" });
    try testing.expect(terrain.Terrain.of(&r.w, e) == null);
    try testing.expect(log.endExpectedErr());
    r.w.get(terrain.Terrain3D, e).?.resolution = 33;
    try testing.expectEqual(@as(u32, 33), terrain.Terrain.of(&r.w, e).?.data.samples);
}

test "render3d: terrain: the renderer draws each chunk of a terrain from one model whose chunks share one list of indices, at the level of detail of its distance, and builds again only the chunks a change names" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const e = r.w.spawn(.{ tr.Transform3D{}, terrain.Terrain3D{ .resolution = 129, .size = .{ .x = 256, .y = 256 } } });
    _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-120, 10, -120) }, cam3d.Camera3D{ .far = 1000 } });
    r.w.update(1.0 / 60.0);
    render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    const set = &r.gx.r3d.terrains;
    try testing.expectEqual(@as(usize, 1), set.entries.items.len);
    const en = &set.entries.items[0];
    try testing.expectEqual(@as(usize, 16), en.chunks.len);
    const models = &r.loaded.models;
    const asset = models.get(en.pages.items[0].model);
    try testing.expectEqual(@as(usize, 16 * 33 * 33), asset.model.meshes[0].vertices.len);
    try testing.expectEqual(@as(u8, 6), asset.model.lod_levels);
    try testing.expectEqual(@as(u32, 32 * 32 * 6), asset.meshes[0].prims[0].range(0).index_count);
    try testing.expectEqual(@as(u32, 6), asset.meshes[0].prims[0].range(5).index_count);
    var all: usize = 0;
    for (0..6) |l| all += asset.meshes[0].prims[0].range(@intCast(l)).index_count;
    try testing.expectEqual(all, asset.model.meshes[0].indices.len);
    for (en.chunks, 0..) |ch, ci| try testing.expectEqual(@as(u32, @intCast(ci * 33 * 33)), ch.first_vertex);
    try testing.expectApproxEqAbs(@as(f32, 2 * 64 * std.math.sqrt2), en.end0, 1e-3);
    const near = m3.Aabb{ .min = Vec3.v(0, 0, 0), .max = Vec3.v(1, 1, 1) };
    try testing.expectEqual(@as(u8, 0), en.levelOf(Vec3.v(-10, 0, 0), near));
    try testing.expectEqual(@as(u8, 1), en.levelOf(Vec3.v(-en.end0, 0, 0), near));
    try testing.expectEqual(@as(u8, 5), en.levelOf(Vec3.v(-1e6, 0, 0), near));

    const t = terrain.Terrain.of(&r.w, e).?;
    const model_before = en.pages.items[0].model;
    const versions_before = [2]u32{ en.chunks[0].version, en.chunks[15].version };
    t.data.heights[0] = 3;
    t.data.changed(.{ .x0 = 0, .z0 = 0, .x1 = 0, .z1 = 0 });
    render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    try testing.expect(en.chunks[0].version != versions_before[0]);
    try testing.expectEqual(versions_before[1], en.chunks[15].version);
    try testing.expectEqual(model_before, en.pages.items[0].model);
    try testing.expectApproxEqAbs(@as(f32, 3), models.get(en.pages.items[0].model).model.meshes[0].vertices[0].pos[1], 1e-6);

    r.w.destroy(e);
    r.w.update(1.0 / 60.0);
    render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    try testing.expectEqual(@as(usize, 0), set.entries.items.len);
    try testing.expect(!models.alive(model_before));
}

test "render3d: terrain: a terrain larger than one upload splits its chunks over several models, each small enough for a frame's upload, and a change rebuilds only the model of its chunk" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const e = r.w.spawn(.{ tr.Transform3D{}, terrain.Terrain3D{ .resolution = 1025, .size = .{ .x = 512, .y = 512 } } });
    _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 300, 0) }, cam3d.Camera3D{ .far = 2000 } });
    r.w.update(1.0 / 60.0);
    render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    const en = &r.gx.r3d.terrains.entries.items[0];
    const models = &r.loaded.models;
    try testing.expectEqual(@as(usize, 32 * 32), en.chunks.len);
    try testing.expect(en.pages.items.len > 1);
    var covered: u32 = 0;
    for (en.pages.items) |pg| {
        try testing.expectEqual(covered, pg.first_chunk);
        covered += pg.chunks;
        const mesh = models.get(pg.model).model.meshes[0];
        try testing.expectEqual(@as(usize, pg.chunks) * 33 * 33, mesh.vertices.len);
        try testing.expect(2 * mesh.vertices.len * @sizeOf(assets.Vertex) + mesh.indices.len * 4 <= assets.upload_per_frame);
    }
    try testing.expectEqual(@as(u32, 32 * 32), covered);
    for (en.chunks, 0..) |ch, ci| {
        const pg = en.pages.items[ch.page];
        try testing.expect(ci >= pg.first_chunk and ci < pg.first_chunk + pg.chunks);
        try testing.expectEqual(@as(u32, @intCast(ci - pg.first_chunk)) * 33 * 33, ch.page_vertex);
    }

    const last = en.chunks.len - 1;
    const page = en.chunks[last].page;
    const built = en.chunks[0].built_frame;
    const t = terrain.Terrain.of(&r.w, e).?;
    t.data.heights[t.data.heights.len - 1] = 5;
    t.data.changed(.{ .x0 = 1024, .z0 = 1024, .x1 = 1024, .z1 = 1024 });
    render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    try testing.expectEqual(built, en.chunks[0].built_frame);
    const mesh = models.get(en.pages.items[page].model).model.meshes[0];
    try testing.expectApproxEqAbs(@as(f32, 5), mesh.vertices[en.chunks[last].page_vertex + 33 * 33 - 1].pos[1], 1e-6);
}

test "render3d: terrain: a terrain whose model was unloaded builds a model of its own again and leaves the model that took the slot alone" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    _ = r.w.spawn(.{ tr.Transform3D{}, terrain.Terrain3D{ .resolution = 33, .size = .{ .x = 32, .y = 32 } } });
    _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 10, 20) }, cam3d.Camera3D{ .far = 1000 } });
    r.w.update(1.0 / 60.0);
    render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    const models = &r.loaded.models;
    const en = &r.gx.r3d.terrains.entries.items[0];
    const first = en.pages.items[0].model;
    try testing.expect(models.alive(first));

    models.unload(first);
    const tri = [_]Vec3{ Vec3.v(-1, 0, 0), Vec3.v(1, 0, 0), Vec3.v(0, 1, 0) };
    const stranger = try models.fromVertices(.{ .name = "runtime:stranger", .positions = &tri, .indices = &.{ 0, 1, 2 } });
    try testing.expectEqual(first.index, stranger.index);

    render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    try testing.expect(models.alive(stranger));
    try testing.expectEqual(@as(usize, 3), models.get(stranger).model.meshes[0].vertices.len);
    try testing.expect(en.pages.items[0].model != stranger);
    try testing.expect(models.alive(en.pages.items[0].model));
    try testing.expectEqual(@as(usize, 33 * 33), models.get(en.pages.items[0].model).model.meshes[0].vertices.len);
}
