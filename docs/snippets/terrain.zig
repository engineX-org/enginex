const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const scene_files = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/island.scene\" }" }, .{ .path = "scenes/island.scene", .bytes = @embedFile("terrain.scene") } };

const Bare = struct {};

// ANCHOR: query
fn raiseHill(o: struct { world: *e.ecs.World, island: e.ecs.Entity, top: f32, x: f32, z: f32 }) ?f32 {
    const t = e.render3d.terrain.Terrain.of(o.world, o.island) orelse return null;
    const n = t.data.samples;
    for (0..n) |j| for (0..n) |i| {
        const p = t.localPos(@intCast(i), @intCast(j));
        const d = @sqrt(p.x * p.x + p.z * p.z);
        t.data.heights[j * n + i] = o.top * @max(0, 1 - d / 64);
    };
    t.data.changed(.{});
    return t.heightAt(.{ .x = o.x, .y = 0, .z = o.z });
}
// ANCHOR_END: query

test "terrain: the terrain of the page's scene loads flat, and a hill raised in its heights is what heightAt gives" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "terrain-doc", .files = &scene_files, .assets = false, .audio = false });
    defer h.deinit();
    var it = h.ctx.world.query(.{e.render3d.Terrain3D}).chunks();
    const ch = it.next().?;
    const island = ch.entities()[0];
    const t = e.render3d.terrain.Terrain.of(h.ctx.world, island).?;
    try std.testing.expectEqual(@as(u32, 129), t.data.samples);
    try std.testing.expectEqual(@as(f32, -2), t.heightAt(.{ .x = 10, .y = 0, .z = 10 }).?);
    try std.testing.expectApproxEqAbs(@as(f32, 30 - 2), raiseHill(.{ .world = h.ctx.world, .island = island, .top = 30, .x = 0, .z = 0 }).?, 1e-4);
    try std.testing.expectEqual(@as(?f32, null), t.heightAt(.{ .x = 200, .y = 0, .z = 0 }));
}
