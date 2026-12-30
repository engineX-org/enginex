const Assets = @import("Assets.zig");
const ecs = @import("ecs/ecs.zig");
const math = @import("math.zig");
const physics2d = @import("physics2d/physics2d.zig");
const std = @import("std");
const test_scratch = @import("test_scratch.zig");
const tilemap2d = @import("tilemap2d.zig");
const tr = @import("transform.zig");

const alloc = std.testing.allocator;
const Layer = enum { world, player };

const solid_tiles =
    \\.{ .version = 1, .atlas = "tiles.png", .tile_size = .{ 8, 8 }, .tiles = .{ .{ .index = 1, .collision = .full } } }
;
const open_tiles =
    \\.{ .version = 1, .atlas = "tiles.png", .tile_size = .{ 8, 8 }, .tiles = .{ .{ .index = 1, .name = "gate" } } }
;

const Fx = struct {
    scratch: test_scratch.Scratch,
    assets: *Assets,
    link: ecs.RunLink,
    world: ecs.World,

    fn create(o: struct { gpa: std.mem.Allocator }) !*Fx {
        const f = try o.gpa.create(Fx);
        errdefer o.gpa.destroy(f);
        f.scratch = try test_scratch.Scratch.init();
        errdefer f.scratch.deinit();
        try f.scratch.write("tiles.tileset", solid_tiles);
        f.assets = try Assets.create(.{ .gpa = alloc });
        errdefer f.assets.destroy();
        f.assets.files.setRoot(f.scratch.path());
        f.assets.registerTexture("tiles.png", .{ .w = 16, .h = 8 });
        f.link = .{ .gpa = alloc, .assets = f.assets };
        f.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &f.link });
        var matrix = physics2d.Layers(Layer).Matrix.none();
        matrix.collide(.player, .world);
        physics2d.install(&f.world, .{ .layers = matrix, .gravity = math.Vec2{} });
        return f;
    }

    fn destroy(f: *Fx) void {
        f.world.deinit();
        f.link.deinit();
        f.assets.destroy();
        f.scratch.deinit();
        alloc.destroy(f);
    }

    fn shapes(f: *Fx) usize {
        return f.world.resource(physics2d.Physics2D).?.shapeCount();
    }
};

test "tilemap2d: a changed tile set file is read again, and the map builds its colliders from the new one" {
    const f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    const e = f.world.spawn(.{ tr.Transform2D{}, tilemap2d.TileMap2D{ .tile_set = "tiles.tileset", .columns = 4, .rows = 1, .cells = "1*2 0 1" } });
    f.world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 2), f.shapes());

    const sets = tilemap2d.TileSets.of(&f.world);
    try std.testing.expect(!sets.reloadChanged());
    try f.scratch.write("tiles.tileset", open_tiles);
    try std.testing.expect(sets.reloadChanged());
    f.world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 0), f.shapes());
    try std.testing.expectEqualStrings("gate", tilemap2d.Map.of(&f.world, e).?.tile(.{ .x = 0, .y = 0 }).?.name);

    try f.scratch.write("tiles.tileset", solid_tiles);
    sets.forget("tiles.tileset");
    f.world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 2), f.shapes());
}

test "tilemap2d: a copy of a map's component spawned on another entity has the map's cells as they are, and its own from then on" {
    const f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    const a = f.world.spawn(.{ tr.Transform2D{}, tilemap2d.TileMap2D{ .tile_set = "tiles.tileset", .columns = 4, .rows = 1, .cells = "0*4" } });
    const first = tilemap2d.Map.of(&f.world, a).?;
    first.set(2, 0, 1);
    const copy = f.world.get(tilemap2d.TileMap2D, a).?.*;
    const b = f.world.spawn(.{ tr.Transform2D{ .pos = .{ .x = 100, .y = 0 } }, copy });
    try std.testing.expectEqual(@as(u16, 1), tilemap2d.Map.of(&f.world, b).?.get(2, 0));

    tilemap2d.Map.of(&f.world, b).?.set(0, 0, 1);
    tilemap2d.Map.of(&f.world, a).?.set(3, 0, 1);
    try std.testing.expectEqual(@as(u16, 0), tilemap2d.Map.of(&f.world, a).?.get(0, 0));
    try std.testing.expectEqual(@as(u16, 0), tilemap2d.Map.of(&f.world, b).?.get(3, 0));

    f.world.destroy(a);
    f.world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(u16, 1), tilemap2d.Map.of(&f.world, b).?.get(0, 0));
    try std.testing.expectEqual(@as(usize, 2), f.shapes());
}

test "tilemap2d: a map with a scale of 0 has no cell under any point" {
    const f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    const e = f.world.spawn(.{ tr.Transform2D{ .scale = .{ .x = 0, .y = 1 } }, tilemap2d.TileMap2D{ .tile_set = "tiles.tileset", .columns = 4, .rows = 1 } });
    const map = tilemap2d.Map.of(&f.world, e).?;
    try std.testing.expect(map.cellAt(.{ .x = 0, .y = 0 }) == null);
    try std.testing.expect(map.cellAt(.{ .x = 5, .y = 3 }) == null);
    f.world.get(tr.Transform2D, e).?.scale = .{ .x = 1, .y = 1 };
    f.world.update(1.0 / 60.0);
    try std.testing.expectEqual(tilemap2d.Cell{ .x = 0, .y = 0 }, tilemap2d.Map.of(&f.world, e).?.cellAt(.{ .x = 5, .y = 3 }).?);
}
