const anim = @import("anim/anim.zig");
const Assets = @import("Assets.zig");
const camera2d = @import("camera2d/camera2d.zig");
const ecs = @import("ecs/ecs.zig");
const gfx = @import("gfx.zig");
const log = @import("log.zig");
const m = @import("math.zig");
const scene = @import("scene/scene.zig");
const sprite2d = @import("sprite2d.zig");
const std = @import("std");
const tr = @import("transform.zig");

const alloc = std.testing.allocator;
const Vec2 = m.Vec2;
const dt: f32 = 1.0 / 60.0;

fn registry() scene.Registry {
    return scene.Registry.init(scene.builtin_components);
}

const Fx = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    gx: *gfx.Gfx,
    run_assets: *Assets,
    link: ecs.RunLink,
    gpa: std.mem.Allocator,

    fn create(o: struct { gpa: std.mem.Allocator, text: [:0]const u8, source: scene.Source = scene.Source.none }) !*Fx {
        const f = try o.gpa.create(Fx);
        errdefer o.gpa.destroy(f);
        f.gpa = o.gpa;
        f.gx = try gfx.Gfx.create(.{ .gpa = o.gpa, .headless = true });
        errdefer f.gx.destroy();
        f.run_assets = try Assets.create(.{ .gpa = o.gpa });
        errdefer f.run_assets.destroy();
        f.run_assets.registerTexture("a.png", .{ .w = 1, .h = 1 });
        f.link = .{ .gpa = o.gpa, .gfx = f.gx, .assets = f.run_assets };
        errdefer f.link.deinit();
        f.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &f.link });
        errdefer f.world.deinit();
        f.reg = registry();
        f.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &f.reg, .source = scene.Source.none });
        errdefer f.prefabs.deinit();
        tr.install2D(&f.world);
        camera2d.install(&f.world, .{});
        sprite2d.install(&f.world);
        anim.install(&f.world, .{ .registry = &f.reg, .source = o.source });
        var diag: scene.Diag = .{};
        f.loaded = scene.loadBytes(&f.world, &f.prefabs, "s.scene", o.text, .{ .diag = &diag }) catch |e| {
            log.err("{s}\n", .{diag.message()});
            return e;
        };
        return f;
    }

    fn destroy(f: *Fx) void {
        f.loaded.deinit();
        f.prefabs.deinit();
        f.world.deinit();
        f.link.deinit();
        f.run_assets.destroy();
        f.gx.destroy();
        f.gpa.destroy(f);
    }

    fn moveCamera(f: *Fx, to: Vec2) void {
        f.world.get(tr.Transform2D, f.loaded.find(1).?).?.pos = to;
        f.world.update(dt);
        camera2d.snap(&f.world);
    }

    fn draw(f: *Fx) []const gfx.Vertex {
        f.world.update(dt);
        const cv = f.gx.layer("world");
        cv.reset();
        f.world.runRenderHooks(1);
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
    var f = try Fx.create(.{ .gpa = alloc, .text = pivot_scene });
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
    var f = try Fx.create(.{ .gpa = alloc, .text = order_scene });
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
    var f = try Fx.create(.{ .gpa = alloc, .text = parallax_scene });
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
    return f.world.spawn(.{ tr.Transform2D{ .pos = pos }, sprite2d.Sprite2D{ .texture = "a.png", .region = .{ .size = m.v2(4, 4) }, .lit = false } });
}

test "sprite2d: sprites made at run time with the same z draw in the order they were made, also after a slot is reused" {
    var f = try Fx.create(.{ .gpa = alloc, .text = camera_only });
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
    var f = try Fx.create(.{ .gpa = alloc, .text = repeat_scene });
    defer f.destroy();
    const half = f.gx.frame.canvas.x / 2;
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
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "scene" }} } } },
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
    var f = try Fx.create(.{ .gpa = alloc, .text = split_scene });
    defer f.destroy();
    try std.testing.expect(f.gx.setupHeadless(.{ .name = "split.zon", .embedded = split_graph }));
    _ = f.world.resource(camera2d.CameraBrain2D).?.addOutput(m.Rect.r(0.5, 0, 0.5, 1)).?;
    f.world.update(dt);
    camera2d.snap(&f.world);
    f.world.update(dt);
    f.gx.layerFor("world", 0).reset();
    f.gx.layerFor("world", 1).reset();
    f.world.runRenderHooks(1);
    try std.testing.expectEqual(@as(u8, 2), f.gx.outputCount());
    const left = f.gx.layerFor("world", 0).verts.items;
    const right = f.gx.layerFor("world", 1).verts.items;
    try std.testing.expectEqual(@as(usize, 6), left.len);
    try std.testing.expectEqual(@as(usize, 6), right.len);
    try expectQuad(left, 0, m.v2(98, -2), m.v2(102, 2));
    try expectQuad(right, 0, m.v2(198, -2), m.v2(202, 2));
}

const flip_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\        .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 8, 16 }, .pivot = .{ 3, 8 }, .lit = false } } },
    \\        .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 8, 16 }, .pivot = .{ 3, 8 }, .flip_x = true, .lit = false } } },
    \\        .{ .id = 4, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } }, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 8, 16 }, .pivot = .{ 3, 8 }, .flip_y = true, .lit = false } } },
    \\    },
    \\}
    \\
;

test "sprite2d: a flip mirrors the pivot with the texels, so the same point of the image stays at the entity" {
    var f = try Fx.create(.{ .gpa = alloc, .text = flip_scene });
    defer f.destroy();
    const verts = f.draw();
    try std.testing.expectEqual(@as(usize, 18), verts.len);
    try expectQuad(verts, 0, m.v2(93, 34), m.v2(101, 50));
    try expectQuad(verts, 1, m.v2(99, 34), m.v2(107, 50));
    try expectQuad(verts, 2, m.v2(93, 50), m.v2(101, 66));
}

const cover_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\        .{ .id = 2, .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 100, 800 }, .lit = false }, .Parallax2D = .{ .factor = .{ 1, 0.5 }, .cover_y = .low } } },
    \\        .{ .id = 3, .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 100, 600 }, .lit = false }, .Parallax2D = .{ .factor = .{ 1, 0.5 }, .cover_y = .low } } },
    \\        .{ .id = 4, .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = "a.png", .region = .{ 0, 0, 100, 800 }, .lit = false }, .Parallax2D = .{ .factor = .{ 1, 0.5 }, .cover_y = .high } } },
    \\    },
    \\}
    \\
;

test "sprite2d: a covering parallax layer never leaves a gap at the view's edge, and a smaller sprite is left alone" {
    var f = try Fx.create(.{ .gpa = alloc, .text = cover_scene });
    defer f.destroy();
    f.moveCamera(m.v2(0, -300));
    const up = f.draw();
    try expectQuad(up, 0, m.v2(-50, -660), m.v2(50, 140));
    try expectQuad(up, 1, m.v2(-50, -450), m.v2(50, 150));
    try expectQuad(up, 2, m.v2(-50, -550), m.v2(50, 250));
    f.moveCamera(m.v2(0, 300));
    const down = f.draw();
    try expectQuad(down, 0, m.v2(-50, -250), m.v2(50, 550));
    try expectQuad(down, 1, m.v2(-50, -150), m.v2(50, 450));
    try expectQuad(down, 2, m.v2(-50, -140), m.v2(50, 660));
}

test "sprite2d: a game's own draw list sorted by orderKey is in the order the engine draws sprites of one z" {
    var f = try Fx.create(.{ .gpa = alloc, .text = order_scene });
    defer f.destroy();
    const first = spawnSprite(f, 60);
    _ = spawnSprite(f, 70);
    f.world.destroy(first);
    _ = spawnSprite(f, 80);
    var list: sprite2d.DrawList(f32) = .{};
    defer list.list.deinit(std.heap.c_allocator);
    var it = f.world.query(.{ tr.Transform2D, sprite2d.Sprite2D, ?scene.SceneId }).chunks();
    while (it.next()) |ch| {
        const ids = ch.slice(scene.SceneId);
        for (ch.entities(), ch.slice(tr.Transform2D), 0..) |ent, t, i| {
            list.add(sprite2d.orderKey(&f.world, ent, if (ids.len > 0) ids[i].id else null), t.pos.x);
        }
    }
    const items = list.sorted();
    const verts = f.draw();
    try std.testing.expectEqual(@as(usize, 7), items.len);
    try std.testing.expectEqual(@as(usize, 42), verts.len);
    for (items, 0..) |item, i| try std.testing.expectApproxEqAbs(item.p - 2, corners(verts, i).lo.x, 1e-4);
}

fn tileResidues(f: *Fx, view_w: f32, cam_x: f32) !struct { lo: f32, hi: f32, off: f32 } {
    f.gx.frame.canvas.x = view_w;
    f.moveCamera(m.v2(cam_x, 0));
    const verts = f.draw();
    const n = verts.len / 6;
    var lo: f32 = std.math.inf(f32);
    var hi: f32 = -std.math.inf(f32);
    var off: f32 = 0;
    for (0..n) |i| {
        const x = corners(verts, i).lo.x;
        lo = @min(lo, x);
        hi = @max(hi, x + 100);
        off = @mod(x, 100);
    }
    return .{ .lo = lo, .hi = hi, .off = off };
}

test "sprite2d: a tiled parallax layer has the same tiling relative to the world at any aspect ratio" {
    var f = try Fx.create(.{ .gpa = alloc, .text = repeat_scene });
    defer f.destroy();
    const narrow = try tileResidues(f, 1280, 137.5);
    const wide = try tileResidues(f, 2200, 137.5);
    try std.testing.expectApproxEqAbs(narrow.off, wide.off, 0.05);
    try std.testing.expect(narrow.lo <= 137.5 - 640 and narrow.hi >= 137.5 + 640);
    try std.testing.expect(wide.lo <= 137.5 - 1100 and wide.hi >= 137.5 + 1100);
    try std.testing.expect(wide.hi - wide.lo > narrow.hi - narrow.lo);
}

const walk_files = [_]scene.EmbeddedFile{.{
    .path = "anim/walk.anim2d",
    .bytes = ".{ .version = 1, .fps = 12, .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 1, .margin = .{ 2, 3 }, .spacing = .{ 1, 1 } }, .clips = .{.{ .name = \"walk\", .row = 0 }} }",
}};
const walk_source: scene.EmbeddedSource = .{ .files = &walk_files };

const walker_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .components = .{ .Transform2D = .{}, .Camera2D = .{} } },
    \\        .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 100, 50 }, .rot_deg = 90, .scale = .{ 2, 2 } } } },
    \\        .{ .id = 3, .components = .{
    \\            .Transform2D = .{ .pos = .{ 10, 0 } },
    \\            .ChildOf = .{ .parent = 2 },
    \\            .Sprite2D = .{ .texture = "walk.png", .lit = false },
    \\            .SpriteAnimator2D = .{ .sheet = "anim/walk.anim2d", .clip = "walk" },
    \\        } },
    \\    },
    \\}
    \\
;

fn expectSameComponent(T: type, w: *ecs.World, a: ecs.Entity, b: ecs.Entity) !void {
    const x = w.get(T, a) orelse return error.TestExpectedEqual;
    const y = w.get(T, b) orelse return error.TestExpectedEqual;
    try std.testing.expectEqualDeep(x.*, y.*);
}

fn spawnWalker(w: *ecs.World) void {
    var cmd = w.commands();
    _ = cmd.spawn(.{
        tr.Transform2D{ .pos = m.v2(100, 70), .rot = std.math.pi / 2.0, .scale = m.v2(2, 2) },
        sprite2d.Sprite2D{ .texture = "walk.png", .lit = false },
        anim.SpriteAnimator2D{ .sheet = "anim/walk.anim2d", .clip = "walk" },
    });
}

test "sprite2d: a sprite spawned from code gets the components of the same sprite loaded from a scene, and draws the same first frame" {
    var f = try Fx.create(.{ .gpa = alloc, .text = walker_scene, .source = walk_source.source() });
    defer f.destroy();
    const parent = f.loaded.find(2).?;
    const loaded = f.loaded.find(3).?;
    const spawned = f.world.spawn(.{
        tr.Transform2D{ .pos = m.v2(10, 0) },
        tr.ChildOf{ .parent = parent },
        sprite2d.Sprite2D{ .texture = "walk.png", .lit = false },
        anim.SpriteAnimator2D{ .sheet = "anim/walk.anim2d", .clip = "walk" },
    });

    inline for (.{ tr.Transform2D, tr.GlobalTransform2D, tr.PrevTransform2D, tr.ChildOf, sprite2d.Sprite2D, anim.SpriteAnimator2D }) |T| try expectSameComponent(T, &f.world, loaded, spawned);
    const g = f.world.get(tr.GlobalTransform2D, spawned).?.*;
    try std.testing.expectApproxEqAbs(@as(f32, 100), g.pos.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 70), g.pos.y, 1e-4);

    f.world.addSystemIn(.post_update, .game, "spawn_walker", spawnWalker);
    const verts = f.draw();
    try std.testing.expectEqual(@as(usize, 18), verts.len);
    try std.testing.expectEqualSlices(gfx.Vertex, verts[0..6], verts[6..12]);
    for (verts[0..6], verts[12..18]) |want, got| {
        try std.testing.expectApproxEqAbs(want.x, got.x, 1e-3);
        try std.testing.expectApproxEqAbs(want.y, got.y, 1e-3);
        try std.testing.expectEqual(want.u, got.u);
        try std.testing.expectEqual(want.v, got.v);
    }
    const first: m.Rect = .{ .pos = m.v2(2, 3), .size = m.v2(16, 16) };
    try std.testing.expectEqual(first, f.world.get(sprite2d.Sprite2D, spawned).?.region);
    inline for (.{ tr.GlobalTransform2D, tr.PrevTransform2D, sprite2d.Sprite2D, anim.SpriteAnimator2D }) |T| try expectSameComponent(T, &f.world, loaded, spawned);
}

test "sprite2d: a sprite built from code with World.add and Commands.add gets the components of the same sprite loaded from a scene" {
    var f = try Fx.create(.{ .gpa = alloc, .text = walker_scene, .source = walk_source.source() });
    defer f.destroy();
    const parent = f.loaded.find(2).?;
    const loaded = f.loaded.find(3).?;
    const built = f.world.spawn(.{tr.ChildOf{ .parent = parent }});
    f.world.add(built, tr.Transform2D{ .pos = m.v2(10, 0) });
    f.world.add(built, sprite2d.Sprite2D{ .texture = "walk.png", .lit = false });
    var cmd = f.world.commands();
    cmd.add(built, anim.SpriteAnimator2D{ .sheet = "anim/walk.anim2d", .clip = "walk" });
    f.world.sync();
    inline for (.{ tr.Transform2D, tr.GlobalTransform2D, tr.PrevTransform2D, tr.ChildOf, sprite2d.Sprite2D, anim.SpriteAnimator2D }) |T| try expectSameComponent(T, &f.world, loaded, built);
    const verts = f.draw();
    try std.testing.expectEqual(@as(usize, 12), verts.len);
    try std.testing.expectEqualSlices(gfx.Vertex, verts[0..6], verts[6..12]);
}
