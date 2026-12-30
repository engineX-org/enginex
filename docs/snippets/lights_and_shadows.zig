const e = @import("enginex");
const std = @import("std");

// ANCHOR: limiter
fn tuneLimiter(ctx: *e.app.Ctx, sparkle: bool) void {
    const s = &ctx.gfx.r3d.settings;
    s.roughness_limiter = !sparkle;
    s.roughness_limiter_amount = 0.5;
    s.roughness_limiter_limit = 0.1;
}
// ANCHOR_END: limiter

const Bare = struct {};

const gpa = std.testing.allocator;

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

const options: e.app.Options = .{
    .name = "lights-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("lights_and_shadows.scene") } },
    .assets = false,
    .audio = false,
};

// ANCHOR: budget
fn lampsWithoutShadows(ctx: *e.app.Ctx) void {
    ctx.gfx.r3d.settings.point_shadows = false;
}
// ANCHOR_END: budget

test "lights and shadows: the point and spot lights of the scene light the frame, the sun apart" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.ctx.world.runRenderHooks(1);
    try std.testing.expectEqual(@as(u32, 2), h.ctx.gfx.r3d.stats.lights);
    try std.testing.expectEqual(@as(u32, 0), h.ctx.gfx.r3d.stats.point_lights);
}

test "lights and shadows: at most four point lights get shadows, and the setting turns them off" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    for (0..6) |i| _ = h.ctx.world.spawn(.{
        e.transform.Transform3D{ .pos = .{ .x = @as(f32, @floatFromInt(i)) - 3, .y = 1, .z = 0 } },
        e.render3d.PointLight3D{ .range = 6 },
    });
    h.tick(1);
    h.ctx.world.runRenderHooks(1);
    try std.testing.expectEqual(@as(u32, 8), h.ctx.gfx.r3d.stats.lights);
    try std.testing.expectEqual(@as(u32, e.render3d.lights.max_point_shadows), h.ctx.gfx.r3d.stats.point_lights);
    try std.testing.expectEqual(@as(u32, 4), h.ctx.gfx.r3d.stats.point_lights);
    lampsWithoutShadows(h.ctx);
    h.ctx.world.runRenderHooks(1);
    try std.testing.expectEqual(@as(u32, 0), h.ctx.gfx.r3d.stats.point_lights);
}

test "lights and shadows: the roughness limiter is on by default and is a setting of the run" {
    var h = try e.app.Harness(Bare).init(std.testing.allocator, .{ .name = "limiter-doc", .assets = false, .audio = false });
    defer h.deinit();
    const s = &h.ctx.gfx.r3d.settings;
    try std.testing.expect(s.roughness_limiter);
    try std.testing.expectEqual(@as(f32, 0.25), s.roughness_limiter_amount);
    try std.testing.expectEqual(@as(f32, 0.18), s.roughness_limiter_limit);
    tuneLimiter(h.ctx, true);
    try std.testing.expect(!s.roughness_limiter);
    try std.testing.expectEqual(@as(f32, 0.5), s.roughness_limiter_amount);
}
