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
    .name = "ssr-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("screen_space_reflections.scene") } },
    .assets = false,
    .audio = false,
};

const graph: [:0]const u8 = @embedFile("screen_space_reflections.zon");

fn warnings(h: *e.app.Harness(Game)) []const []const u8 {
    return h.ctx.gfx.graphHost().?.plan.warnings;
}

test "screen-space reflections: the graph with the stage checks clean and the scene's fields load" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = graph, .materials = &materials }));
    try std.testing.expectEqual(@as(usize, 0), warnings(&h).len);
    try std.testing.expect(h.ctx.gfx.stageEnabled(.ssr));
    const env = h.ctx.world.get(e.render3d.Environment, h.ctx.scenes.first().?.find(2).?).?;
    try std.testing.expectEqual(@as(u32, 64), env.ssr_max_steps);
    try std.testing.expectEqual(@as(f32, 0.5), env.ssr_roughness_cutoff);
}

test "screen-space reflections: without a sky stage the plan warns and the stage copies the scene" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const sky =
        \\        .{
        \\            .name = "sky",
        \\            .kind = .{ .scene3d = .{ .stage = .sky, .color = "hdr", .depth = "depth" } },
        \\        },
        \\
    ;
    const no_sky = try std.mem.replaceOwned(u8, gpa, graph, sky, "");
    defer gpa.free(no_sky);
    try std.testing.expect(no_sky.len < graph.len);
    const z = try gpa.dupeSentinel(u8, no_sky, 0);
    defer gpa.free(z);
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = z, .materials = &materials }));
    try std.testing.expectEqual(@as(usize, 1), warnings(&h).len);
    try std.testing.expect(std.mem.startsWith(u8, warnings(&h)[0], "pass 'ssr': screen space reflections replace the environment's specular light, and the graph has no sky stage"));
}

test "screen-space reflections: added to a graph, the stage is off and the tonemap reads its target" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("environment.zon"), .materials = &materials }));
    try h.ctx.gfx.addToGraph(.ssr);
    try std.testing.expect(!h.ctx.gfx.stageEnabled(.ssr));
    try h.ctx.gfx.setStage(.{ .s = .ssr, .on = true });
    try std.testing.expect(h.ctx.gfx.stageEnabled(.ssr));
    try std.testing.expectEqual(@as(usize, 0), warnings(&h).len);
}
