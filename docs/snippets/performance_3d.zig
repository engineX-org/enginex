const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

const options: e.app.Options = .{
    .name = "performance-3d-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("performance_3d.scene") } },
    .assets = false,
    .audio = false,
};

// ANCHOR: lod
fn levelsOfDetail(ctx: *e.app.Ctx) void {
    const lod = &ctx.assets.models.lod;
    lod.enabled = true;
    lod.threshold_px = 1;
}
// ANCHOR_END: lod

// ANCHOR: occlusion
fn occlusionCulling(ctx: *e.app.Ctx) void {
    ctx.gfx.r3d.settings.occlusion_culling = true;
}
// ANCHOR_END: occlusion

// ANCHOR: streaming
fn streamTheWorld(ctx: *e.app.Ctx) void {
    ctx.assets.streaming.settings = .{ .enabled = true, .memory_budget_mb = 512, .load_radius = 150, .unload_radius = 200 };
}
// ANCHOR_END: streaming

test "3D performance: a mesh past its draw distance is left out and one in the margin fades" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.ctx.world.runRenderHooks(1);
    const s = h.ctx.gfx.r3d.stats;
    try std.testing.expectEqual(@as(u32, 1), s.range_culled);
    try std.testing.expectEqual(@as(u32, 1), s.faded);
    try std.testing.expectEqual(@as(u32, 3), s.visible);
    try std.testing.expect(s.shadow_culled >= 1);
}

test "3D performance: level of detail is off until a game turns it on" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(!h.ctx.assets.models.lod.enabled);
    levelsOfDetail(h.ctx);
    h.ctx.world.runRenderHooks(1);
    try std.testing.expect(h.ctx.assets.models.lod.enabled);
    try std.testing.expectEqual(@as(f32, 0.5), h.ctx.world.get(e.render3d.Mesh3D, h.ctx.scenes.first().?.find(5).?).?.lod_bias);
}

test "3D performance: occlusion culling leaves out what a wall hides, and only once it is on" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    _ = w.spawn(.{ e.transform.Transform3D{ .pos = .{ .y = -2, .z = -8 }, .scale = .{ .x = 30, .y = 8, .z = 1 } }, e.render3d.Mesh3D{ .mesh = "builtin:cube" } });
    h.tick(1);
    h.ctx.world.runRenderHooks(1);
    try std.testing.expectEqual(@as(u32, 0), h.ctx.gfx.r3d.stats.occlusion_culled);
    occlusionCulling(h.ctx);
    h.ctx.world.runRenderHooks(1);
    try std.testing.expect(h.ctx.gfx.r3d.stats.occluders >= 1);
    try std.testing.expectEqual(@as(u32, 3), h.ctx.gfx.r3d.stats.occlusion_culled);
}

test "3D performance: streaming takes the model files and leaves the built-in meshes alone" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const st = &h.ctx.assets.streaming;
    try std.testing.expect(!st.holds("props/rock.glb"));
    streamTheWorld(h.ctx);
    try std.testing.expect(st.holds("props/rock.glb"));
    try std.testing.expect(!st.holds("builtin:cube"));
    st.setFocus(.{ .x = 100 });
    st.setFocus(null);
}
