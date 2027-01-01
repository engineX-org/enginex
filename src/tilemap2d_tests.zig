const app = @import("app.zig");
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

const FlagGame = struct {
    pub const components = .{physics2d.Layers(Layer).Collider2D};

    pub fn install(ctx: *app.Ctx) void {
        var matrix = physics2d.Layers(Layer).Matrix.none();
        matrix.collide(.player, .world);
        physics2d.install(ctx.world, .{ .layers = matrix, .gravity = math.Vec2{} });
    }
};

test "tilemap2d: a character jumps up through a one-way tile and lands on it, walks through trigger tiles that send one enter and one exit for the map and do not block it, gets no second enter when a cell is painted while it stands in one, and its exit when the trigger tiles are taken away" {
    var scratch = try test_scratch.Scratch.init();
    defer scratch.deinit();
    try scratch.write("flags.tileset",
        \\.{ .version = 1, .atlas = "tiles.png", .tile_size = .{ 8, 8 }, .tiles = .{
        \\    .{ .index = 1, .collision = .full },
        \\    .{ .index = 2, .one_way = true },
        \\    .{ .index = 3, .name = "spikes", .trigger = true },
        \\} }
    );
    var h = try app.Harness(FlagGame).init(alloc, .{
        .name = "tile-flags-test",
        .files = &.{
            .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
            .{ .path = "main.scene", .bytes =
            \\.{ .version = 1, .entities = .{
            \\    .{ .id = 1, .components = .{ .Transform2D = .{}, .TileMap2D = .{ .tile_set = "flags.tileset", .columns = 8, .rows = 6, .cells = ".*17 2*2 .*10 3 .*7 3*2 . 1*8" } } },
            \\    .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 12, 40 } }, .Body2D = .{ .kind = .character }, .CharacterState2D = .{}, .Collider2D = .{ .shape = .{ .box = .{ 2, 4 } }, .offset = .{ 0, -4 }, .layer = .player } } },
            \\} }
            },
        },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const w = h.ctx.world;
    h.ctx.assets.files.setRoot(scratch.path());
    h.ctx.assets.registerTexture("tiles.png", .{ .w = 32, .h = 8 });
    tilemap2d.TileSets.of(w).forget("flags.tileset");
    const find = struct {
        fn first(world: *ecs.World, T: type) ecs.Entity {
            var it = world.query(.{ecs.With(T)}).chunks();
            while (it.next()) |ch| if (ch.entities().len > 0) return ch.entities()[0];
            unreachable;
        }
    };
    const map_e = find.first(w, tilemap2d.TileMap2D);
    const hero = find.first(w, physics2d.CharacterState2D);
    const dt: f32 = 1.0 / 60.0;
    var enters: u32 = 0;
    var exits: u32 = 0;
    var cursor: ecs.Events(physics2d.Event).Cursor = .{};
    const Run = struct {
        fn step(hh: *app.Harness(FlagGame), e: ecs.Entity, vx: f32, step_dt: f32) math.Vec2 {
            const b = hh.ctx.world.get(physics2d.Body2D, e).?;
            b.velocity.x = vx;
            b.velocity.y += 900 * step_dt;
            hh.tick(1);
            return hh.ctx.world.get(tr.Transform2D, e).?.pos;
        }
    };

    for (0..10) |_| _ = Run.step(&h, hero, 0, dt);
    try std.testing.expect(w.get(physics2d.CharacterState2D, hero).?.on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 40), w.get(tr.Transform2D, hero).?.pos.y, 1);

    w.get(physics2d.Body2D, hero).?.velocity.y = -260;
    var highest: f32 = 1000;
    for (0..30) |_| highest = @min(highest, Run.step(&h, hero, 0, dt).y);
    try std.testing.expect(highest < 12);
    for (0..60) |_| _ = Run.step(&h, hero, 0, dt);
    try std.testing.expect(w.get(physics2d.CharacterState2D, hero).?.on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 16), w.get(tr.Transform2D, hero).?.pos.y, 1);

    var inside_spikes = false;
    for (0..200) |_| {
        const at = Run.step(&h, hero, if (w.get(tr.Transform2D, hero).?.pos.x < 60) 60 else 0, dt);
        for (w.resource(ecs.Events(physics2d.Event)).?.read(&cursor)) |ev| switch (ev.kind) {
            .trigger_enter => {
                enters += 1;
                try std.testing.expect(ev.a.eql(map_e) and ev.b.eql(hero));
            },
            .trigger_exit => exits += 1,
            .collision_enter, .collision_exit => {},
        };
        const map = tilemap2d.Map.of(w, map_e).?;
        if (map.tile(map.cellAt(math.v2(at.x, at.y - 1)).?)) |tile| {
            if (tile.trigger) {
                inside_spikes = true;
                try std.testing.expectEqualStrings("spikes", tile.name);
                try std.testing.expectEqual(@as(u32, 1), enters);
                try std.testing.expectEqual(@as(u32, 0), exits);
            }
        }
    }
    const end = w.get(tr.Transform2D, hero).?.pos;
    try std.testing.expect(end.x >= 60);
    try std.testing.expectApproxEqAbs(@as(f32, 40), end.y, 1);
    try std.testing.expect(inside_spikes);
    try std.testing.expectEqual(@as(u32, 1), enters);
    try std.testing.expectEqual(@as(u32, 1), exits);

    const Count = struct {
        fn read(world: *ecs.World, at: *ecs.Events(physics2d.Event).Cursor, in: *u32, out: *u32) void {
            for (world.resource(ecs.Events(physics2d.Event)).?.read(at)) |ev| switch (ev.kind) {
                .trigger_enter => in.* += 1,
                .trigger_exit => out.* += 1,
                .collision_enter, .collision_exit => {},
            };
        }
    };
    for (0..200) |_| {
        _ = Run.step(&h, hero, if (w.get(tr.Transform2D, hero).?.pos.x > 48) -60 else 0, dt);
        Count.read(w, &cursor, &enters, &exits);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 48), w.get(tr.Transform2D, hero).?.pos.x, 1.5);
    try std.testing.expectEqual(@as(u32, 2), enters);
    try std.testing.expectEqual(@as(u32, 1), exits);

    const shapes_before = w.resource(physics2d.Physics2D).?.shapeCount();
    tilemap2d.Map.of(w, map_e).?.set(0, 0, 1);
    for (0..5) |_| {
        _ = Run.step(&h, hero, 0, dt);
        Count.read(w, &cursor, &enters, &exits);
    }
    try std.testing.expectEqual(shapes_before + 1, w.resource(physics2d.Physics2D).?.shapeCount());
    try std.testing.expectEqual(@as(u32, 2), enters);
    try std.testing.expectEqual(@as(u32, 1), exits);

    const map = tilemap2d.Map.of(w, map_e).?;
    var cells: std.ArrayList(tilemap2d.Cell) = .empty;
    defer cells.deinit(alloc);
    const feet = w.get(tr.Transform2D, hero).?.pos;
    map.flagged(.{ .gpa = alloc, .flag = .trigger, .center = math.v2(feet.x, feet.y - 4), .half = math.v2(2, 4), .out = &cells });
    try std.testing.expectEqual(@as(usize, 2), cells.items.len);
    for (cells.items) |cell| {
        try std.testing.expectEqual(@as(i32, 4), cell.y);
        map.set(cell.x, cell.y, tilemap2d.empty);
    }
    map.set(5, 3, tilemap2d.empty);
    for (0..5) |_| {
        _ = Run.step(&h, hero, 0, dt);
        Count.read(w, &cursor, &enters, &exits);
    }
    try std.testing.expectEqual(@as(u32, 2), enters);
    try std.testing.expectEqual(@as(u32, 2), exits);
    map.flagged(.{ .gpa = alloc, .flag = .trigger, .center = math.v2(feet.x, feet.y - 4), .half = math.v2(2, 4), .out = &cells });
    try std.testing.expectEqual(@as(usize, 0), cells.items.len);
}
