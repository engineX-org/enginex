const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const tilemap2d = e.tilemap2d;

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

// ANCHOR: spawn
fn spawnRoom(world: *e.ecs.World) e.ecs.Entity {
    const room = world.spawn(.{
        e.transform.Transform2D{ .scale = .{ .x = 4, .y = 4 } },
        tilemap2d.TileMap2D{ .tile_set = "tiles/tiles.tileset", .columns = 12, .rows = 8 },
    });
    const map = tilemap2d.Map.of(world, room).?;
    map.fillRect(.{ .x = 0, .y = 0, .w = 12, .h = 8, .tile = 1 });
    map.fillRect(.{ .x = 1, .y = 1, .w = 10, .h = 6, .tile = 0 });
    map.set(5, 4, 4);
    return room;
}
// ANCHOR_END: spawn

// ANCHOR: read
fn onSpikes(world: *e.ecs.World, room: e.ecs.Entity, at: e.math.Vec2) bool {
    const grid = tilemap2d.Map.of(world, room) orelse return false;
    const cell = grid.cellAt(at) orelse return false;
    const tile = grid.tile(cell) orelse return false;
    return std.mem.eql(u8, tile.name, "spikes");
}
// ANCHOR_END: read

// ANCHOR: trigger
fn touchesSpikes(world: *e.ecs.World, ev: e.physics2d.Event, half: e.math.Vec2) bool {
    if (ev.kind != .trigger_enter) return false;
    const grid = tilemap2d.Map.of(world, ev.a) orelse return false;
    var cells: std.ArrayList(tilemap2d.Cell) = .empty;
    defer cells.deinit(gpa);
    grid.flagged(.{ .gpa = gpa, .flag = .trigger, .center = world.get(e.transform.Transform2D, ev.b).?.pos, .half = half, .out = &cells });
    for (cells.items) |cell| {
        if (std.mem.eql(u8, grid.tile(cell).?.name, "spikes")) return true;
    }
    return false;
}
// ANCHOR_END: trigger

const options: e.app.Options = .{
    .name = "tile-maps-doc",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
        .{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } } } }" },
    },
    .assets = false,
    .audio = false,
};

test "tile maps: a room made from code holds its cells, and a world point finds the tile under it" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.ctx.assets.files.setRoot("examples/tiles2d/assets");
    const room = spawnRoom(h.ctx.world);
    const grid = tilemap2d.Map.of(h.ctx.world, room).?;
    try std.testing.expectEqual(@as(u16, 1), grid.get(0, 3));
    try std.testing.expectEqual(@as(u16, 0), grid.get(3, 3));
    try std.testing.expect(onSpikes(h.ctx.world, room, grid.worldOf(.{ .x = 5, .y = 4 })));
    try std.testing.expect(!onSpikes(h.ctx.world, room, grid.worldOf(.{ .x = 4, .y = 4 })));
    try std.testing.expect(!grid.walkable(.{ .x = 0, .y = 0 }));

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [96]u8 = undefined;
    const root = try std.mem.print(&root_buf, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    var path_buf: [128]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, "{s}/traps.tileset", .{root}, 0);
    try std.testing.expect(e.fileio.writeFile(path, ".{ .version = 1, .atlas = \"traps.png\", .tile_size = .{ 8, 8 }, .tiles = .{ .{ .index = 1, .name = \"spikes\", .trigger = true } } }"));
    h.ctx.assets.files.setRoot(root);
    h.ctx.assets.registerTexture("traps.png", .{ .w = 16, .h = 8 });
    const pit = h.ctx.world.spawn(.{
        e.transform.Transform2D{ .pos = .{ .x = 100, .y = 0 }, .rot = std.math.pi / 2.0, .scale = .{ .x = 2, .y = 2 } },
        tilemap2d.TileMap2D{ .tile_set = "traps.tileset", .columns = 4, .rows = 1, .cells = "0*3 1" },
    });
    const traps = tilemap2d.Map.of(h.ctx.world, pit).?;
    const hero = h.ctx.world.spawn(.{e.transform.Transform2D{ .pos = traps.worldOf(.{ .x = 2, .y = 0 }) }});
    const enter: e.physics2d.Event = .{ .kind = .trigger_enter, .a = pit, .b = hero };
    try std.testing.expect(touchesSpikes(h.ctx.world, enter, .{ .x = 4, .y = 9 }));
    try std.testing.expect(!touchesSpikes(h.ctx.world, enter, .{ .x = 4, .y = 6 }));
    try std.testing.expect(!touchesSpikes(h.ctx.world, .{ .kind = .trigger_exit, .a = pit, .b = hero }, .{ .x = 4, .y = 9 }));
}
