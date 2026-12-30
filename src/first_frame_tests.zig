const app = @import("app.zig");
const camera2d = @import("camera2d/camera2d.zig");
const ecs = @import("ecs/ecs.zig");
const scene = @import("scene/scene.zig");
const sprite2d = @import("sprite2d.zig");
const std = @import("std");
const transform = @import("transform.zig");

const Act = enum { none, reload, change, instance };

pub fn Game(installFn: fn (w: *ecs.World) void, placeFn: fn (ctx: *app.Ctx) void) type {
    return struct {
        const G = @This();
        pub const Flags = struct { act: Act = .none, start: []const u8 = "scenes/a.scene", place: bool = false };
        gpa: std.mem.Allocator,
        act: Act,
        place: bool,

        pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *app.Ctx, flags: Flags }) !*G {
            const g = try o.gpa.create(G);
            g.* = .{ .gpa = o.gpa, .act = o.flags.act, .place = o.flags.place };
            return g;
        }

        pub fn destroy(g: *G) void {
            g.gpa.destroy(g);
        }

        pub fn install(ctx: *app.Ctx) void {
            ctx.assets.registerTexture("a.png", .{ .w = 1, .h = 1 });
            installFn(ctx.world);
        }

        pub fn sceneName(_: *app.Ctx, flags: Flags) ?[]const u8 {
            return flags.start;
        }

        pub fn sceneLoaded(g: *G, ctx: *app.Ctx) void {
            if (g.place) placeFn(ctx);
        }

        pub fn tick(g: *G, ctx: *app.Ctx, _: f32) void {
            defer g.act = .none;
            switch (g.act) {
                .none => {},
                .reload => ctx.reloadScene(),
                .change => _ = ctx.scenes.change("scenes/b.scene", .{}) catch |err| std.debug.panic("change: {s}", .{@errorName(err)}),
                .instance => _ = scene.instantiate(ctx.world, ctx.prefabs, "prefabs/lamp.scene", .{}) catch |err| std.debug.panic("instantiate: {s}", .{@errorName(err)}),
            }
        }
    };
}

fn install2d(w: *ecs.World) void {
    transform.install2D(w);
    camera2d.install(w, .{});
    sprite2d.install(w);
}

fn place2d(ctx: *app.Ctx) void {
    const parent = ctx.scenes.first().?.find(2).?;
    ctx.world.get(transform.Transform2D, parent).?.pos.x += 50;
}

const Game2 = Game(install2d, place2d);

const scene_a: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\    .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } } } },
    \\    .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 20, 0 } }, .ChildOf = .{ .parent = 2 }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 16, 16 }, .lit = false } } },
    \\} }
    \\
;
const scene_b: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\    .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 200, 50 } } } },
    \\    .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 20, 0 } }, .ChildOf = .{ .parent = 2 }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 16, 16 }, .lit = false } } },
    \\} }
    \\
;
const camera_only: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } } } }";
const lamp_prefab: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .local = 1, .components = .{ .Transform2D = .{ .pos = .{ 300, 80 } } } },
    \\    .{ .local = 2, .components = .{ .Transform2D = .{ .pos = .{ 20, 0 } }, .ChildOf = .{ .parent = 1 }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 16, 16 }, .lit = false } } },
    \\} }
    \\
;

const options: app.Options = .{
    .name = "first-frame-2d",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/a.scene\" }" },
        .{ .path = "scenes/a.scene", .bytes = scene_a },
        .{ .path = "scenes/b.scene", .bytes = scene_b },
        .{ .path = "scenes/camera.scene", .bytes = camera_only },
        .{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab },
    },
    .assets = false,
    .audio = false,
};

fn expectSpriteAt(h: *app.Harness(Game2), alpha: f32, centre: [2]f32) !void {
    const cv = h.ctx.gfx.layer("world");
    cv.reset();
    h.ctx.world.runRenderHooks(alpha);
    const v = cv.verts.items;
    try std.testing.expectEqual(@as(usize, 6), v.len);
    try std.testing.expectApproxEqAbs(centre[0] - 8, v[0].x, 1e-3);
    try std.testing.expectApproxEqAbs(centre[1] - 8, v[0].y, 1e-3);
}

test "scene: 2d: a scene's child sprite is drawn at its place before the first tick" {
    var h = try app.Harness(Game2).initFlags(std.testing.allocator, options, 0, .{});
    defer h.deinit();
    try expectSpriteAt(&h, 1, .{ 120, 50 });
    try expectSpriteAt(&h, 0.5, .{ 120, 50 });
}

test "scene: 2d: the frame after a sceneLoaded that moves a parent draws its child where it went" {
    var h = try app.Harness(Game2).initFlags(std.testing.allocator, options, 0, .{ .place = true });
    defer h.deinit();
    try expectSpriteAt(&h, 0.5, .{ 170, 50 });
    h.reload(scene_b);
    try expectSpriteAt(&h, 0.5, .{ 270, 50 });
}

test "scene: 2d: the frame after ctx.reloadScene draws the child at its place" {
    var h = try app.Harness(Game2).initFlags(std.testing.allocator, options, 0, .{ .act = .reload });
    defer h.deinit();
    h.tick(1);
    try expectSpriteAt(&h, 0.5, .{ 120, 50 });
}

test "scene: 2d: the frame after an editor rebuild draws the child at its place" {
    var h = try app.Harness(Game2).initFlags(std.testing.allocator, options, 0, .{});
    defer h.deinit();
    h.reload(scene_b);
    try expectSpriteAt(&h, 0.5, .{ 220, 50 });
}

test "scene: 2d: the frame after a tick that changes the scene draws the new child at its place" {
    var h = try app.Harness(Game2).initFlags(std.testing.allocator, options, 0, .{ .act = .change });
    defer h.deinit();
    h.tick(1);
    try expectSpriteAt(&h, 0.5, .{ 220, 50 });
}

test "scene: 2d: a prefab instanced in a tick draws its child at its place in the next frame" {
    var h = try app.Harness(Game2).initFlags(std.testing.allocator, options, 0, .{ .act = .instance, .start = "scenes/camera.scene" });
    defer h.deinit();
    h.tick(1);
    try expectSpriteAt(&h, 0.5, .{ 320, 80 });
}
