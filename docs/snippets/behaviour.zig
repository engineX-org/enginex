const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const anim = e.anim;
const behaviour = e.behaviour;
const physics2d = e.physics2d;
const Transform2D = e.transform.Transform2D;

// ANCHOR: install
pub const Layer = enum { world, player, pickup };
const Collider2D = physics2d.Layers(Layer).Collider2D;

pub const Player = struct {};
pub const Door = struct { open: bool = false };

pub const Game = struct {
    pub const components = .{ Collider2D, Player, Door };

    pub fn install(ctx: *e.app.Ctx) !void {
        physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(Layer), .gravity = e.math.v2(0, 0) });
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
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
            .actions = .init(&.{.{ .destroy = .{} }}),
        },
    });
}
// ANCHOR_END: spawn

// ANCHOR: plate
fn spawnPlate(world: *e.ecs.World, door: e.ecs.Entity) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{},
        physics2d.Body2D{ .kind = .static },
        Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
        behaviour.OnTouch{
            .other_has = e.scene.nameOf(Player),
            .actions = .init(&.{
                .{ .tween = .{ .target = .entity, .entity = door, .path = "Transform2D.pos.y", .to = .of(-64), .seconds = 0.5, .ease = .out_quad } },
                .{ .set = .{ .target = .entity, .entity = door, .path = "Door.open", .to = .of(true) } },
            }),
        },
    });
}
// ANCHOR_END: plate

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\", .collisions = .{ .player = .{ .world, .pickup } } }" },
    .{ .path = "scenes/main.scene", .bytes = @embedFile("behaviour.scene") },
    .{ .path = "scenes/door.scene", .bytes = @embedFile("behaviour_door.scene") },
    .{ .path = "anim/plate.anim2d", .bytes = @embedFile("behaviour_plate.anim2d") },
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

test "rules: the plate of the page's scene opens the door by a tween and plays its clip, and a plate spawned in code opens a second door and sets its field" {
    var h = try e.app.Harness(Game).initScene(gpa, options, "scenes/door.scene");
    defer h.deinit();
    const w = h.ctx.world;
    const loaded = h.ctx.scenes.first().?;
    const door = loaded.find(2).?;
    const second = w.spawn(.{ Transform2D{}, Door{} });
    _ = spawnPlate(w, second);
    h.tick(15);
    const y = w.get(Transform2D, door).?.pos.y;
    try std.testing.expect(y < 0 and y > -64);
    try std.testing.expectEqualStrings("pressed", w.get(anim.SpriteAnimator2D, loaded.find(1).?).?.clip);
    try std.testing.expect(w.get(Door, second).?.open and !w.get(Door, door).?.open);
    h.tick(30);
    try std.testing.expectEqual(@as(f32, -64), w.get(Transform2D, door).?.pos.y);
    try std.testing.expectEqual(@as(f32, -64), w.get(Transform2D, second).?.pos.y);
    try std.testing.expectEqual(@as(usize, 0), e.report.of(w).total);
}
