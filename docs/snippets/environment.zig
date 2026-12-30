const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const Color = e.math.Color;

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

const sky_options: e.app.Options = .{
    .name = "environment-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("environment.scene") } },
    .assets = false,
    .audio = false,
};

const fog_options: e.app.Options = .{
    .name = "environment-fog-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("environment_fog.scene") } },
    .assets = false,
    .audio = false,
};

// ANCHOR: colours
const dusk = Color.hex("6e8bb3");
const grey_light = Color.fromLinear(0.2, 0.2, 0.2);
// ANCHOR_END: colours

// ANCHOR: ao_view
fn showOcclusion(ctx: *e.app.Ctx, on: bool) void {
    ctx.gfx.r3d.settings.debug = if (on) .ao else .none;
}
// ANCHOR_END: ao_view

fn environment(h: *e.app.Harness(Game), id: u32) *e.render3d.Environment {
    return h.ctx.world.get(e.render3d.Environment, h.ctx.scenes.first().?.find(id).?).?;
}

test "environment: a colour is stored as written and lights with its linear value" {
    try std.testing.expectApproxEqAbs(@as(f32, 0x6e) / 255.0, dusk.r, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.214), Color.rgb(0.5, 0.5, 0.5).toLinear().r, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), grey_light.toLinear().g, 1e-5);
    try std.testing.expectEqual(@as(f32, 0.25), Color.rgba(1, 1, 1, 0.25).toLinear().a);
}

test "environment: the sky's colours load as the scene writes them" {
    var h = try e.app.Harness(Game).init(gpa, sky_options);
    defer h.deinit();
    const env = environment(&h, 4);
    try std.testing.expectApproxEqAbs(@as(f32, 0x23) / 255.0, env.zenith.r, 1e-6);
    try std.testing.expectEqual(@as(f32, 0.3), env.curve);
    try std.testing.expectEqual(e.render3d.environment.SkyKind.procedural, env.sky);
    try std.testing.expect(!env.fog);
}

test "environment: the fog fields load and the fog is on" {
    var h = try e.app.Harness(Game).init(gpa, fog_options);
    defer h.deinit();
    const env = environment(&h, 2);
    try std.testing.expect(env.fog and env.fog_follow_sky);
    try std.testing.expectEqual(@as(f32, 0.012), env.fog_density);
    try std.testing.expectEqual(@as(f32, 8), env.fog_start);
}

test "environment: the graph with the sky and ambient occlusion checks clean, and the occlusion passes switch off" {
    var h = try e.app.Harness(Game).init(gpa, sky_options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("environment.zon"), .materials = &materials }));
    try std.testing.expectEqual(@as(usize, 0), h.ctx.gfx.graphHost().?.plan.warnings.len);
    try std.testing.expect(h.ctx.gfx.setPassEnabled(.{ .name = "ssao", .on = false }));
    try std.testing.expect(h.ctx.gfx.setPassEnabled(.{ .name = "ssao_blur", .on = false }));
    try std.testing.expectEqual(@as(?bool, false), h.ctx.gfx.passEnabled("ssao"));
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("ssao.radius"), &v)).len);
    try std.testing.expectEqual(@as(f32, 1), v[0]);
    showOcclusion(h.ctx, true);
    try std.testing.expectEqual(e.render3d.render.Debug.ao, h.ctx.gfx.r3d.settings.debug);
}
