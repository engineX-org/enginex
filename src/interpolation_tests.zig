const app = @import("app.zig");
const camera2d = @import("camera2d/camera2d.zig");
const ecs = @import("ecs/ecs.zig");
const sprite2d = @import("sprite2d.zig");
const std = @import("std");
const transform = @import("transform.zig");

pub const Move = enum { walk, teleport };

pub fn Game(installFn: fn (w: *ecs.World) void, moveFn: fn (ctx: *app.Ctx, move: Move) void) type {
    return struct {
        const G = @This();
        pub const Flags = struct { move: Move = .walk };
        gpa: std.mem.Allocator,
        move: Move,

        pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *app.Ctx, flags: Flags }) !*G {
            const g = try o.gpa.create(G);
            g.* = .{ .gpa = o.gpa, .move = o.flags.move };
            return g;
        }

        pub fn destroy(g: *G) void {
            g.gpa.destroy(g);
        }

        pub fn install(ctx: *app.Ctx) void {
            installFn(ctx.world);
        }

        pub fn tick(g: *G, ctx: *app.Ctx, _: f32) void {
            moveFn(ctx, g.move);
        }
    };
}

fn install2d(w: *ecs.World) void {
    transform.install2D(w);
    camera2d.install(w, .{});
    sprite2d.install(w);
}

fn move2d(ctx: *app.Ctx, move: Move) void {
    const crate = ctx.scenes.first().?.find(2).?;
    const t = ctx.world.get(transform.Transform2D, crate).?;
    switch (move) {
        .walk => t.pos.x += 10,
        .teleport => transform.teleport2D(ctx.world, crate, t.pos.add(.{ .x = 100 })),
    }
}

const Game2 = Game(install2d, move2d);

const crate_scene: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\    .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 16, 16 }, .lit = false } } },
    \\    .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 0, 40 } }, .ChildOf = .{ .parent = 2 }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 16, 16 }, .lit = false } } },
    \\} }
    \\
;

const options: app.Options = .{
    .name = "interpolation-2d",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/crate.scene\" }" }, .{ .path = "scenes/crate.scene", .bytes = crate_scene } },
    .assets = false,
    .audio = false,
};

fn expectSpritesAt(h: *app.Harness(Game2), alpha: f32, x: f32) !void {
    const cv = h.ctx.gfx.layer("world");
    cv.reset();
    h.ctx.world.runRenderHooks(alpha);
    const v = cv.verts.items;
    try std.testing.expectEqual(@as(usize, 12), v.len);
    var ys: [2]f32 = undefined;
    for (0..2) |i| {
        try std.testing.expectApproxEqAbs(x - 8, v[i * 6].x, 1e-3);
        ys[i] = v[i * 6].y + 8;
    }
    std.mem.sort(f32, &ys, {}, std.sort.asc(f32));
    try std.testing.expectApproxEqAbs(@as(f32, 50), ys[0], 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 90), ys[1], 1e-3);
}

test "scene: 2d: a sprite moved in Game.tick and its child are drawn between the two tick positions" {
    var h = try app.Harness(Game2).initFlags(std.testing.allocator, options, 0, .{});
    defer h.deinit();
    h.tick(1);
    try expectSpritesAt(&h, 0.5, 105);
    try expectSpritesAt(&h, 1, 110);
    h.tick(1);
    try expectSpritesAt(&h, 0.25, 112.5);
}

test "scene: 2d: a sprite teleported with transform.teleport2D and its child are drawn at the new place at once" {
    var h = try app.Harness(Game2).initFlags(std.testing.allocator, options, 0, .{ .move = .teleport });
    defer h.deinit();
    h.tick(1);
    try expectSpritesAt(&h, 0.5, 200);
    h.tick(1);
    try expectSpritesAt(&h, 0, 300);
}
