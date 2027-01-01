const app = @import("app.zig");
const Assets = @import("Assets.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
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

test "tilemap2d: a one-way tile turned by two quarter turns holds a character at the top of its cell where the plain one holds it at the middle, and a wall rect flipped left to right stops a character at the right half of its cell" {
    var scratch = try test_scratch.Scratch.init();
    defer scratch.deinit();
    try scratch.write("turned.tileset",
        \\.{ .version = 1, .atlas = "tiles.png", .tile_size = .{ 8, 8 }, .tiles = .{
        \\    .{ .index = 1, .collision = .full },
        \\    .{ .index = 2, .collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } }, .one_way = true },
        \\    .{ .index = 3, .collision = .{ .rect = .{ 0, 0, 0.5, 1 } } },
        \\} }
    );
    var h = try app.Harness(FlagGame).init(alloc, .{
        .name = "tile-orient-test",
        .files = &.{
            .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
            .{ .path = "main.scene", .bytes =
            \\.{ .version = 1, .entities = .{
            \\    .{ .id = 1, .components = .{ .Transform2D = .{}, .TileMap2D = .{ .tile_set = "turned.tileset", .columns = 8, .rows = 6, .cells = ".*17 2 .*3 2r2 .*13 3h .*4 1*8" } } },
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
    tilemap2d.TileSets.of(w).forget("turned.tileset");
    const scope = h.ctx.scenes.first().?;
    const map_e = scope.find(1).?;
    const hero = scope.find(2).?;
    const dt: f32 = 1.0 / 60.0;
    const Run = struct {
        fn jump(hh: *app.Harness(FlagGame), e: ecs.Entity, from: math.Vec2, step_dt: f32) f32 {
            const world = hh.ctx.world;
            physics2d.teleport(world, e, from);
            world.get(physics2d.Body2D, e).?.velocity = .{};
            for (0..10) |_| walk(hh, e, 0, step_dt);
            world.get(physics2d.Body2D, e).?.velocity.y = -260;
            for (0..90) |_| walk(hh, e, 0, step_dt);
            std.testing.expect(world.get(physics2d.CharacterState2D, e).?.on_floor) catch return -1;
            return world.get(tr.Transform2D, e).?.pos.y;
        }

        fn walk(hh: *app.Harness(FlagGame), e: ecs.Entity, vx: f32, step_dt: f32) void {
            const b = hh.ctx.world.get(physics2d.Body2D, e).?;
            b.velocity.x = vx;
            b.velocity.y += 900 * step_dt;
            hh.tick(1);
        }
    };

    const map = tilemap2d.Map.of(w, map_e).?;
    try std.testing.expectEqual(tilemap2d.Orient{ .turns = 2 }, map.orient(5, 2));
    try std.testing.expectEqual(tilemap2d.Orient{ .flip = true }, map.orient(3, 4));
    try std.testing.expectApproxEqAbs(@as(f32, 20), Run.jump(&h, hero, math.v2(12, 40), dt), 1);
    try std.testing.expectApproxEqAbs(@as(f32, 16), Run.jump(&h, hero, math.v2(44, 40), dt), 1);

    physics2d.teleport(w, hero, math.v2(12, 40));
    for (0..120) |_| Run.walk(&h, hero, 60, dt);
    try std.testing.expectApproxEqAbs(@as(f32, 26), w.get(tr.Transform2D, hero).?.pos.x, 1);

    map.put(.{ .x = 3, .y = 4, .tile = 3 });
    physics2d.teleport(w, hero, math.v2(12, 40));
    for (0..120) |_| Run.walk(&h, hero, 60, dt);
    try std.testing.expectApproxEqAbs(@as(f32, 22), w.get(tr.Transform2D, hero).?.pos.x, 1);
}

test "tilemap2d: the collision rect of a cell turned by a quarter turn is turned and stretched with a tile that is not square" {
    const f = try Fx.create(.{ .gpa = alloc });
    defer f.destroy();
    try f.scratch.write("wide.tileset", ".{ .version = 1, .atlas = \"wide.png\", .tile_size = .{ 16, 8 }, .tiles = .{ .{ .index = 0, .collision = .{ .rect = .{ 0, 0, 0.25, 1 } } } } }");
    f.assets.registerTexture("wide.png", .{ .w = 32, .h = 8 });
    const e = f.world.spawn(.{ tr.Transform2D{}, tilemap2d.TileMap2D{ .tile_set = "wide.tileset", .columns = 3, .rows = 1, .cells = "0 0r 0hr2" } });
    const map = tilemap2d.Map.of(&f.world, e).?;
    var rects: std.ArrayList(math.Rect) = .empty;
    defer rects.deinit(fileio.alloc);
    map.blocks(.bodies, &rects);
    try std.testing.expectEqual(@as(usize, 3), rects.items.len);
    try std.testing.expect(rects.items[0].eql(math.Rect.r(0, 0, 0.25, 1)));
    try std.testing.expect(rects.items[1].eql(math.Rect.r(1, 0, 1, 0.25)));
    try std.testing.expect(rects.items[2].eql(math.Rect.r(2, 0, 0.25, 1)));

    f.world.update(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 3), f.shapes());
    const phys = f.world.resource(physics2d.Physics2D).?;
    try std.testing.expect(phys.raycast(math.v2(30, -4), math.v2(30, 12), physics2d.Layers(Layer).mask(&.{.world}), .{}) != null);
    try std.testing.expectApproxEqAbs(@as(f32, 2), phys.raycast(math.v2(30, 12), math.v2(30, -4), physics2d.Layers(Layer).mask(&.{.world}), .{}).?.point.y, 0.05);
    try std.testing.expect(phys.raycast(math.v2(12, -4), math.v2(12, 12), physics2d.Layers(Layer).mask(&.{.world}), .{}) == null);
}
