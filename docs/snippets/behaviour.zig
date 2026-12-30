const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const behaviour = e.behaviour;
const physics2d = e.physics2d;
const Transform2D = e.transform.Transform2D;

// ANCHOR: install
pub const Layer = enum { world, player, pickup };
const Collider2D = physics2d.Layers(Layer).Collider2D;

pub const Player = struct {};

pub const Game = struct {
    pub const components = .{ Collider2D, Player };

    pub fn install(ctx: *e.app.Ctx) !void {
        physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer), .gravity = e.math.v2(0, 0) });
        behaviour.install(ctx.world, .{ .registry = ctx.registry });
    }
};
// ANCHOR_END: install

// ANCHOR: spawn
fn spawnSeed(world: *e.ecs.World, at: e.math.Vec2) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{ .pos = at },
        physics2d.Body2D{ .kind = .static },
        Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
        behaviour.OnTouch{
            .other_has = e.scene.nameOf(Player),
            .actions = .init(&.{.{ .destroy = .self }}),
        },
    });
}
// ANCHOR_END: spawn

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\", .collisions = .{ .player = .{ .world, .pickup } } }" },
    .{ .path = "scenes/main.scene", .bytes = @embedFile("behaviour.scene") },
};

const options: e.app.Options = .{ .name = "seeds", .files = &files, .assets = false, .audio = false };

test "rules: the seed of the page's scene and a seed spawned in code are destroyed when the player touches them, and a seed out of reach stays" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const from_file = h.ctx.scenes.first().?.find(1).?;
    const from_code = spawnSeed(w, e.math.v2(30, 0));
    const far = spawnSeed(w, e.math.v2(900, 0));
    h.tick(3);
    try std.testing.expect(!w.isAlive(from_file) and !w.isAlive(from_code));
    try std.testing.expect(w.isAlive(far) and w.isAlive(h.ctx.scenes.first().?.find(2).?));
}
