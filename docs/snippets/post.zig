const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const materials = [_]e.rendergraph.host.EmbeddedFile{
    .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
    .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
};

const scene_files = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/post.scene\" }" }, .{ .path = "scenes/post.scene", .bytes = @embedFile("post.scene") } };

// ANCHOR: enable
fn enableGlow(ctx: *e.app.Ctx) !void {
    try ctx.gfx.addToGraph(.glow);
    try ctx.gfx.setStage(.{ .s = .glow, .on = true });
}
// ANCHOR_END: enable

const Bare = struct {};

test "post effects: a graph without glow gets the stage from addToGraph and turns it on" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "post-doc", .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("post-base.zon"), .materials = &materials }));
    try std.testing.expect(h.ctx.gfx.stageAvailability(.glow) != null);
    try enableGlow(h.ctx);
    try std.testing.expect(h.ctx.gfx.stageAvailability(.glow) == null);
    try std.testing.expect(h.ctx.gfx.stageEnabled(.glow));
}

test "post effects: the stages of the page's graph are in it, and depth of field and exposure are off by default" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "post-doc", .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("post.zon"), .materials = &materials }));
    for ([_]e.gfx.Stage{ .dof, .exposure, .glow }) |s| {
        try std.testing.expect(h.ctx.gfx.stageAvailability(s) == null);
        try std.testing.expect(h.ctx.gfx.stageEnabled(s));
    }
    try h.ctx.gfx.setStage(.{ .s = .dof, .on = false });
    try std.testing.expect(!h.ctx.gfx.stageEnabled(.dof));
}

test "post effects: a graph without a stage says why it cannot switch it on" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "post-doc", .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("post-base.zon"), .materials = &materials }));
    const why = h.ctx.gfx.stageAvailability(.exposure) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.find(u8, why, "exposure") != null);
}

test "post effects: the camera and the environment of a scene hold the values the page gives" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "post-doc", .files = &scene_files, .assets = false, .audio = false });
    defer h.deinit();
    var cams = h.ctx.world.query(.{e.camera3d.Camera3D}).chunks();
    const cam = cams.next().?.slice(e.camera3d.Camera3D)[0];
    try std.testing.expect(cam.dof.far);
    try std.testing.expectEqual(@as(f32, 8), cam.dof.far_distance);
    try std.testing.expectEqual(@as(f32, 12), cam.dof.far_transition);
    try std.testing.expectEqual(@as(f32, 0.12), cam.dof.amount);
    try std.testing.expect(cam.exposure.auto);
    try std.testing.expectEqual(@as(f32, 800), cam.exposure.max_sensitivity);
    var envs = h.ctx.world.query(.{e.render3d.Environment}).chunks();
    const env = envs.next().?.slice(e.render3d.Environment)[0];
    try std.testing.expectEqual(@as(f32, 0.3), env.glow_intensity);
    try std.testing.expectEqual(e.render3d.environment.GlowBlend.screen, env.glow_blend_mode);
    try std.testing.expectEqual(e.render3d.environment.Tonemap.filmic, env.tonemap);
    try std.testing.expectEqual(@as(f32, 4), env.tonemap_white);
}

test "post effects: the defaults are the values the page's tables give" {
    const glow: e.render3d.Environment = .{};
    try std.testing.expectEqual(@as(f32, 0.8), glow.glow_level_2);
    try std.testing.expectEqual(@as(f32, 0.3), glow.glow_intensity);
    try std.testing.expectEqual(@as(f32, 1.0), glow.glow_hdr_threshold);
    try std.testing.expectEqual(e.render3d.environment.Tonemap.aces_fit, glow.tonemap);
    const dof: e.camera3d.DepthOfField = .{};
    try std.testing.expectEqual(@as(f32, 10), dof.far_distance);
    try std.testing.expectEqual(@as(f32, 2), dof.near_distance);
    try std.testing.expectEqual(e.camera3d.BokehShape.hexagon, dof.shape);
    const exposure: e.camera3d.Exposure = .{};
    try std.testing.expectEqual(@as(f32, 1), exposure.multiplier);
    try std.testing.expectEqual(@as(f32, 800), exposure.max_sensitivity);
}
