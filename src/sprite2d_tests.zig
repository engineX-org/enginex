const std = @import("std");
const ecs = @import("ecs/ecs.zig");
const scene = @import("scene/scene.zig");
const tr = @import("transform.zig");
const camera2d = @import("camera2d/camera2d.zig");
const gfx = @import("gfx.zig");
const m = @import("math.zig");
const sprite2d = @import("sprite2d.zig");

const alloc = std.testing.allocator;
const Vec2 = m.Vec2;
const dt: f32 = 1.0 / 60.0;

var reg_storage: scene.Registry = undefined;
var reg_ready = false;

fn registry() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(scene.builtin_components);
        reg_ready = true;
    }
    return &reg_storage;
}

const Fx = struct {
    world: ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    was_headless: bool,

    fn create(text: [:0]const u8) !*Fx {
        const f = try alloc.create(Fx);
        errdefer alloc.destroy(f);
        f.was_headless = gfx.headless;
        gfx.headless = true;
        errdefer gfx.headless = f.was_headless;
        f.world = try ecs.World.init(alloc, .{ .threads = 0 });
        errdefer f.world.deinit();
        f.prefabs = scene.Prefabs.init(alloc, registry(), scene.Source.none);
        errdefer f.prefabs.deinit();
        tr.install2D(&f.world);
        f.world.addSystem(.pre_update, tr.savePrev2D);
        camera2d.install(&f.world, .{});
        sprite2d.install(&f.world);
        var diag: scene.Diag = .{};
        f.loaded = scene.loadBytes(&f.world, &f.prefabs, "s.scene", text, .{ .diag = &diag }) catch |e| {
            std.debug.print("{s}\n", .{diag.message()});
            return e;
        };
        return f;
    }

    fn destroy(f: *Fx) void {
        f.loaded.deinit();
        f.prefabs.deinit();
        f.world.deinit();
        gfx.headless = f.was_headless;
        alloc.destroy(f);
    }

    fn moveCamera(f: *Fx, to: Vec2) void {
        f.world.get(tr.Transform2D, f.loaded.find(1).?).?.pos = to;
        f.world.update(dt);
        camera2d.snap(&f.world);
    }

    fn draw(f: *Fx) []const gfx.Vertex {
        f.world.update(dt);
        const cv = gfx.layer("world");
        cv.reset();
        ecs.runRenderHooks(1);
        return cv.verts.items;
    }
};

fn corners(verts: []const gfx.Vertex, quad: usize) struct { lo: Vec2, hi: Vec2 } {
    const a = verts[quad * 6];
    const c = verts[quad * 6 + 2];
    return .{ .lo = m.v2(a.x, a.y), .hi = m.v2(c.x, c.y) };
}

fn expectQuad(verts: []const gfx.Vertex, quad: usize, lo: Vec2, hi: Vec2) !void {
    const q = corners(verts, quad);
    try std.testing.expectApproxEqAbs(lo.x, q.lo.x, 1e-4);
    try std.testing.expectApproxEqAbs(lo.y, q.lo.y, 1e-4);
    try std.testing.expectApproxEqAbs(hi.x, q.hi.x, 1e-4);
    try std.testing.expectApproxEqAbs(hi.y, q.hi.y, 1e-4);
}

const pivot_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\        .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 8, 16 }, .pivot = .{ 0, 8 }, .lit = false } } },
    \\        .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 }, .scale = .{ 2, 2 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 8, 16 }, .pivot = .{ -4, -8 }, .lit = false } } },
    \\        .{ .id = 4, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 8, 16 }, .lit = false } } },
    \\    },
    \\}
    \\
;

test "sprite2d: a pivot in texels from the centre puts that texel of the sprite at the entity, scaled with it" {
    var f = try Fx.create(pivot_scene);
    defer f.destroy();
    const verts = f.draw();
    try std.testing.expectEqual(@as(usize, 18), verts.len);
    try expectQuad(verts, 0, m.v2(96, 34), m.v2(104, 50));
    try expectQuad(verts, 1, m.v2(100, 50), m.v2(116, 82));
    try expectQuad(verts, 2, m.v2(96, 42), m.v2(104, 58));
}

const order_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\        .{ .id = 5, .components = .{ .Transform2D = .{ .pos = .{ 10, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false } } },
    \\        .{ .id = 6, .components = .{ .Transform2D = .{ .pos = .{ 20, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false }, .Parallax2D = .{ .factor = .{ 1, 1 } } } },
    \\        .{ .id = 7, .components = .{ .Transform2D = .{ .pos = .{ 30, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false } } },
    \\        .{ .id = 8, .components = .{ .Transform2D = .{ .pos = .{ 40, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false }, .Parallax2D = .{ .factor = .{ 1, 1 } } } },
    \\        .{ .id = 9, .components = .{ .Transform2D = .{ .pos = .{ 50, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false } } },
    \\    },
    \\}
    \\
;

test "sprite2d: sprites with the same z draw in scene order, whatever archetype holds them" {
    var f = try Fx.create(order_scene);
    defer f.destroy();
    const verts = f.draw();
    try std.testing.expectEqual(@as(usize, 30), verts.len);
    for (0..5) |i| {
        const centre = corners(verts, i);
        const x: f32 = @floatFromInt(10 * (i + 1));
        try std.testing.expectApproxEqAbs(x - 2, centre.lo.x, 1e-4);
    }
}

const parallax_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\        .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 100, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false }, .Parallax2D = .{ .factor = .{ 0.5, 1 } } } },
    \\        .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 100, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false }, .Parallax2D = .{ .factor = .{ 1, 1 } } } },
    \\        .{ .id = 4, .components = .{ .Transform2D = .{ .pos = .{ 100, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false }, .Parallax2D = .{ .factor = .{ 0, 0 } } } },
    \\        .{ .id = 5, .components = .{ .Transform2D = .{ .pos = .{ 100, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false }, .Parallax2D = .{ .factor = .{ 0.5, 0.5 }, .origin = .{ 80, 40 } } } },
    \\    },
    \\}
    \\
;

test "sprite2d: a parallax layer moves on the screen by its factor times the camera's motion" {
    var f = try Fx.create(parallax_scene);
    defer f.destroy();
    const at_origin = f.draw();
    try expectQuad(at_origin, 0, m.v2(98, -2), m.v2(102, 2));
    try expectQuad(at_origin, 3, m.v2(98 - 40, -2 - 20), m.v2(102 - 40, 2 - 20));

    f.moveCamera(m.v2(80, 40));
    const moved = f.draw();
    try expectQuad(moved, 0, m.v2(98 + 40, -2), m.v2(102 + 40, 2));
    try expectQuad(moved, 1, m.v2(98, -2), m.v2(102, 2));
    try expectQuad(moved, 2, m.v2(98 + 80, -2 + 40), m.v2(102 + 80, 2 + 40));
    try expectQuad(moved, 3, m.v2(98, -2), m.v2(102, 2));
}

const camera_only =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\    },
    \\}
    \\
;

fn spawnSprite(f: *Fx, x: f32) ecs.Entity {
    const pos = m.v2(x, 0);
    return f.world.spawn(.{ tr.Transform2D{ .pos = pos }, tr.GlobalTransform2D{ .pos = pos }, sprite2d.Sprite2D{ .texture = "a.png", .region = .{ .size = m.v2(4, 4) }, .lit = false } });
}

test "sprite2d: sprites made at run time with the same z draw in the order they were made, also after a slot is reused" {
    var f = try Fx.create(camera_only);
    defer f.destroy();
    const first = spawnSprite(f, 10);
    _ = spawnSprite(f, 20);
    _ = spawnSprite(f, 30);
    f.world.destroy(first);
    _ = spawnSprite(f, 40);
    _ = spawnSprite(f, 50);
    const verts = f.draw();
    try std.testing.expectEqual(@as(usize, 24), verts.len);
    for (0..4) |i| {
        const x: f32 = @floatFromInt(20 + 10 * i);
        try std.testing.expectApproxEqAbs(x - 2, corners(verts, i).lo.x, 1e-4);
    }
}

const repeat_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\        .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 30, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 100, 50 }, .lit = false }, .Parallax2D = .{ .factor = .{ 0.25, 1 }, .repeat = .{ 100, 0 } } } },
    \\    },
    \\}
    \\
;

fn expectCovers(verts: []const gfx.Vertex, from: f32, to: f32) !void {
    const n = verts.len / 6;
    var los: [64]f32 = undefined;
    try std.testing.expect(n <= los.len);
    for (0..n) |i| los[i] = corners(verts, i).lo.x;
    std.mem.sort(f32, los[0..n], {}, std.sort.asc(f32));
    try std.testing.expect(los[0] <= from);
    try std.testing.expect(los[n - 1] + 100 >= to);
    for (los[1..n], los[0 .. n - 1]) |b, a| try std.testing.expectApproxEqAbs(@as(f32, 100), b - a, 0.05);
}

test "sprite2d: a tiled parallax layer covers the view at any camera position" {
    var f = try Fx.create(repeat_scene);
    defer f.destroy();
    const half = gfx.view_w / 2;
    for ([_]f32{ 0, 37.5, -1234.5, 99999, -300 }) |x| {
        f.moveCamera(m.v2(x, 0));
        try expectCovers(f.draw(), x - half, x + half);
    }
}

const split_graph =
    \\.{
    \\    .layers = .{ .{ .name = "world", .per_output = true } },
    \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
    \\    .passes = .{
    \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "post", .inputs = .{.{ .slot = "screen", .target = "scene" }} } } },
    \\    },
    \\}
;

const split_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\        .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 200, 0 } }, .Camera2D = .{ .output = 1 } } },
    \\        .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 100, 0 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 4, 4 }, .lit = false }, .Parallax2D = .{ .factor = .{ 0.5, 1 } } } },
    \\    },
    \\}
    \\
;

test "sprite2d: two outputs each show a parallax layer at the offset of their own view" {
    try std.testing.expect(gfx.initHeadless(.{ .name = "split.zon", .embedded = split_graph }));
    defer gfx.deinitHeadless();
    var f = try Fx.create(split_scene);
    defer f.destroy();
    _ = f.world.resource(camera2d.CameraBrain2D).?.addOutput(m.Rect.r(0.5, 0, 0.5, 1)).?;
    f.world.update(dt);
    camera2d.snap(&f.world);
    f.world.update(dt);
    gfx.layerFor("world", 0).reset();
    gfx.layerFor("world", 1).reset();
    ecs.runRenderHooks(1);
    try std.testing.expectEqual(@as(u8, 2), gfx.outputCount());
    const left = gfx.layerFor("world", 0).verts.items;
    const right = gfx.layerFor("world", 1).verts.items;
    try std.testing.expectEqual(@as(usize, 6), left.len);
    try std.testing.expectEqual(@as(usize, 6), right.len);
    try expectQuad(left, 0, m.v2(98, -2), m.v2(102, 2));
    try expectQuad(right, 0, m.v2(198, -2), m.v2(202, 2));
}
