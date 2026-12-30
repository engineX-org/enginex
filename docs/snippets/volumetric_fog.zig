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
    .name = "volumetric-fog-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("volumetric_fog.scene") } },
    .assets = false,
    .audio = false,
};

// ANCHOR: switch
fn volumetricFog(ctx: *e.app.Ctx, on: bool) !void {
    if (ctx.gfx.stageAvailability(.volumetric_fog) != null) try ctx.gfx.addToGraph(.volumetric_fog);
    try ctx.gfx.setStage(.{ .s = .volumetric_fog, .on = on });
}
// ANCHOR_END: switch

test "volumetric fog: a graph with the stage checks clean and the stage runs" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("volumetric_fog.zon"), .materials = &materials }));
    try std.testing.expectEqual(@as(usize, 0), h.ctx.gfx.graphHost().?.plan.warnings.len);
    try std.testing.expect(h.ctx.gfx.stageEnabled(.volumetric_fog));
}

test "volumetric fog: the stage added to a graph is off until it is switched on" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("environment.zon"), .materials = &materials }));
    try std.testing.expect(h.ctx.gfx.stageAvailability(.volumetric_fog) != null);
    try volumetricFog(h.ctx, false);
    try std.testing.expectEqual(@as(?[]const u8, null), h.ctx.gfx.stageAvailability(.volumetric_fog));
    try std.testing.expect(!h.ctx.gfx.stageEnabled(.volumetric_fog));
    try volumetricFog(h.ctx, true);
    try std.testing.expect(h.ctx.gfx.stageEnabled(.volumetric_fog));
}

test "volumetric fog: the scene's fog and volume load, and the grid is 160 x 90 x 64 cells" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const env = h.ctx.world.get(e.render3d.Environment, h.ctx.scenes.first().?.find(3).?).?;
    try std.testing.expectEqual(@as(f32, 0.03), env.volumetric_fog_density);
    const vol = h.ctx.world.get(e.render3d.FogVolume, h.ctx.scenes.first().?.find(4).?).?;
    try std.testing.expectEqual(e.render3d.FogVolume.Shape.ellipsoid, vol.shape);
    try std.testing.expectEqual(@as(f32, 0.2), vol.edge_fade);
    const grid = h.ctx.gfx.r3d.settings.volfog_grid;
    try std.testing.expectEqual(@as(u32, 160), grid.w);
    try std.testing.expectEqual(@as(u32, 90), grid.h);
    try std.testing.expectEqual(@as(u32, 64), grid.d);
    try std.testing.expectEqual(@as(usize, 32), e.render3d.volfog.max_volumes);
}
