const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const materials = [_]e.rendergraph.host.EmbeddedFile{
    .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
    .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
};

const scene_files = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/particles.scene\" }" }, .{ .path = "scenes/particles.scene", .bytes = @embedFile("particles.scene") } };

// ANCHOR: enable
fn enableParticles(ctx: *e.app.Ctx) !void {
    try ctx.gfx.addToGraph(.particles);
    try ctx.gfx.setStage(.{ .s = .particles, .on = true });
}
// ANCHOR_END: enable

const Bare = struct {};

test "particles: the graph of the page has the stage off until it is switched on" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "particles-doc", .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("post.zon"), .materials = &materials }));
    try std.testing.expect(!h.ctx.gfx.stageEnabled(.particles));
    try enableParticles(h.ctx);
    try std.testing.expect(h.ctx.gfx.stageEnabled(.particles));
}

test "particles: the emitter and the trail of the page's scene hold the values the page gives" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "particles-doc", .files = &scene_files, .assets = false, .audio = false });
    defer h.deinit();
    var emitters = h.ctx.world.query(.{e.render3d.GpuParticles3D}).chunks();
    const p = emitters.next().?.slice(e.render3d.GpuParticles3D)[0];
    try std.testing.expectEqual(@as(u32, 400), p.amount);
    try std.testing.expectEqual(e.render3d.GpuParticles3D.Blend.additive, p.blend);
    try std.testing.expect(p.trail_enabled);
    try std.testing.expectEqual(@as(u8, 24), p.trail_points);
    var trails = h.ctx.world.query(.{e.render3d.Trail3D}).chunks();
    const t = trails.next().?.slice(e.render3d.Trail3D)[0];
    try std.testing.expectEqual(@as(f32, 0.4), t.lifetime);
    try std.testing.expectEqual(@as(u8, 4), t.smooth);
    try std.testing.expectEqual(e.render3d.trail.Look.Blend.additive, t.look.blend);
}

test "particles: the defaults are the values the page's tables give" {
    const p: e.render3d.GpuParticles3D = .{};
    try std.testing.expectEqual(@as(u32, 8), p.amount);
    try std.testing.expectEqual(@as(f32, 0.25), p.softness);
    try std.testing.expectEqual(@as(f32, 0.5), p.edge_softness);
    const t: e.render3d.Trail3D = .{};
    try std.testing.expectEqual(@as(f32, 0.5), t.lifetime);
    try std.testing.expectEqual(@as(u8, 3), t.smooth);
    try std.testing.expectEqual(@as(f32, 0.2), t.look.width);
}
