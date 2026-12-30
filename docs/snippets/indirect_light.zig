const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const materials = [_]e.rendergraph.host.EmbeddedFile{
    .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
    .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
    .{ .name = "materials/ssao.material", .text = @embedFile("materials/ssao.material") },
    .{ .name = "materials/ssao_blur.material", .text = @embedFile("materials/ssao_blur.material") },
};

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

const options: e.app.Options = .{
    .name = "indirect-light-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("indirect_light.scene") } },
    .assets = false,
    .audio = false,
};

// ANCHOR: switch
fn globalIllumination(ctx: *e.app.Ctx, on: bool) !void {
    if (ctx.gfx.stageAvailability(.sdfgi) != null) try ctx.gfx.addToGraph(.sdfgi);
    try ctx.gfx.setStage(.{ .s = .sdfgi, .on = on });
}
// ANCHOR_END: switch

test "indirect light: the graph with both stages checks clean and both run" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("indirect_light.zon"), .materials = &materials }));
    try std.testing.expectEqual(@as(usize, 0), h.ctx.gfx.graphHost().?.plan.warnings.len);
    try std.testing.expect(h.ctx.gfx.stageEnabled(.ssil));
    try std.testing.expect(h.ctx.gfx.stageEnabled(.sdfgi));
}

test "indirect light: added to a graph, ssil and sdfgi are off until they are switched on" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("environment.zon"), .materials = &materials }));
    try h.ctx.gfx.addToGraph(.ssil);
    try std.testing.expect(!h.ctx.gfx.stageEnabled(.ssil));
    try h.ctx.gfx.setStage(.{ .s = .ssil, .on = true });
    try std.testing.expect(h.ctx.gfx.stageEnabled(.ssil));
    try globalIllumination(h.ctx, false);
    try std.testing.expect(!h.ctx.gfx.stageEnabled(.sdfgi));
    try globalIllumination(h.ctx, true);
    try std.testing.expect(h.ctx.gfx.stageEnabled(.sdfgi));
}

test "indirect light: under OpenGL SDFGI cannot be switched on, and says why" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("environment.zon"), .materials = &materials }));
    h.ctx.gfx.graphHost().?.caps.sdfgi_unsupported = e.gfx.sdfgi_needs;
    try std.testing.expectEqualStrings("SDFGI needs Metal or Vulkan", h.ctx.gfx.stageAvailability(.sdfgi).?);
    try std.testing.expectError(error.Refused, globalIllumination(h.ctx, true));
    try std.testing.expect(!h.ctx.gfx.stageEnabled(.sdfgi));
}

test "indirect light: the settings and the meshes' part in the field load from the scene" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    try std.testing.expectEqual(@as(f32, 5), w.get(e.render3d.Environment, h.ctx.scenes.first().?.find(2).?).?.ssil_radius);
    try std.testing.expectEqual(@as(u32, 4), w.get(e.render3d.Environment, h.ctx.scenes.first().?.find(3).?).?.sdfgi_cascades);
    try std.testing.expectEqual(e.render3d.Mesh3D.GiMode.static, w.get(e.render3d.Mesh3D, h.ctx.scenes.first().?.find(4).?).?.gi_mode);
    try std.testing.expectEqual(e.render3d.Mesh3D.GiMode.dynamic, w.get(e.render3d.Mesh3D, h.ctx.scenes.first().?.find(5).?).?.gi_mode);
}
