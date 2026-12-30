const anim = @import("anim/anim.zig");
const app = @import("app.zig");
const behaviour = @import("behaviour.zig");
const ecs = @import("ecs/ecs.zig");
const math = @import("math.zig");
const physics2d = @import("physics2d/physics2d.zig");
const profile = @import("profile.zig");
const report = @import("report.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const transform = @import("transform.zig");
const physics3d = if (profile.has3d) @import("physics3d/physics3d.zig") else struct {};

pub const Dim = enum { @"2d", @"3d" };

const Layer = enum { mover, seed };

const Player = struct {};

pub fn Rules(comptime dim: Dim) type {
    return struct {
        const d = if (dim == .@"2d") "2D" else "3D";
        const unit: f32 = if (dim == .@"2d") 100 else 1;

        const Game = struct {
            pub const components = .{ if (dim == .@"2d") physics2d.Layers(Layer).Collider2D else physics3d.Layers(Layer).Collider3D, Player };

            pub fn install(ctx: *app.Ctx) void {
                var touch = physics2d.Layers(Layer).Matrix.none();
                touch.collide(.mover, .seed);
                if (dim == .@"2d") {
                    physics2d.install(ctx.world, .{ .layers = touch, .gravity = math.v2(0, 0) });
                } else {
                    physics3d.install(ctx.world, .{ .layers = touch, .gravity = physics3d.Vec3.zero, .workers = 1 });
                }
                behaviour.install(ctx.world, .{ .registry = ctx.registry });
            }
        };

        fn vec(comptime x: f32) []const u8 {
            return std.fmt.comptimePrint(".{{ {d}{s} }}", .{ x * unit, if (dim == .@"2d") ", 0" else ", 0, 0" });
        }

        fn entity(comptime id: u32, comptime x: f32, comptime more: []const u8) []const u8 {
            const shape = std.fmt.comptimePrint(if (dim == .@"2d") ".{{ .circle = {d} }}" else ".{{ .sphere = {d} }}", .{0.1 * unit});
            return std.fmt.comptimePrint("    .{{ .id = {d}, .components = .{{ .Transform" ++ d ++ " = .{{ .pos = {s} }}, .Collider" ++ d ++ " = .{{ .shape = {s}, {s} }} }},\n", .{ id, vec(x), shape, more });
        }

        fn seed(comptime id: u32, comptime x: f32, comptime rule: []const u8) []const u8 {
            return entity(id, x, ".layer = .seed, .is_trigger = true }, .Body" ++ d ++ " = .{ .kind = .static }, .OnTouch = " ++ rule);
        }

        fn mover(comptime id: u32, comptime x: f32, comptime more: []const u8) []const u8 {
            return entity(id, x, ".layer = .mover }, .Body" ++ d ++ " = .{ .kind = .kinematic, .velocity = " ++ vec(3) ++ " }" ++ more);
        }

        fn start(comptime entities: []const u8) !app.Harness(Game) {
            return app.Harness(Game).init(std.testing.allocator, .{
                .name = "behaviour-test",
                .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{\n" ++ entities ++ "} }" } },
                .assets = false,
                .audio = false,
            });
        }

        fn alive(h: *app.Harness(Game), id: u32) bool {
            return h.ctx.world.isAlive(h.ctx.scenes.first().?.find(id).?);
        }

        pub fn crossing() !void {
            const rule = ".{ .other_has = \"Player\", .actions = .{ .{ .destroy = .{} } } }";
            var h = try start(comptime seed(1, 1, rule) ++ seed(2, 2, rule) ++ seed(3, 4, rule) ++ mover(4, 0, ", .Player = .{}") ++ entity(5, 4, ".layer = .mover }, .Body" ++ d ++ " = .{ .kind = .kinematic }"));
            defer h.deinit();
            h.tick(60);
            try std.testing.expect(!alive(&h, 1) and !alive(&h, 2));
            try std.testing.expect(alive(&h, 3) and alive(&h, 4) and alive(&h, 5));
            try std.testing.expectEqual(@as(usize, 0), report.of(h.ctx.world).total);
        }

        pub fn collision() !void {
            var h = try start(comptime entity(1, 1, ".layer = .seed }, .Body" ++ d ++ " = .{ .kind = .static }, .OnTouch = .{ .actions = .{ .{ .destroy = .{ .target = .other } } } }") ++
                entity(2, 0, ".layer = .mover }, .Body" ++ d ++ " = .{ .velocity = " ++ vec(3) ++ " }"));
            defer h.deinit();
            h.tick(60);
            try std.testing.expect(alive(&h, 1) and !alive(&h, 2));
        }

        pub fn unknown() !void {
            const rule = ".{ .other_has = \"Plyer\", .actions = .{ .{ .destroy = .{} } } }";
            var h = try start(comptime seed(1, 1, rule) ++ seed(2, 2, rule) ++ mover(3, 0, ", .Player = .{}"));
            defer h.deinit();
            h.tick(60);
            try std.testing.expect(alive(&h, 1) and alive(&h, 2));
            try std.testing.expectEqual(@as(usize, 1), report.of(h.ctx.world).total);
            try std.testing.expectEqualStrings("OnTouch: the game has no component 'Plyer', so the rules whose .other_has names it never run", h.ctx.lastReport().?);
        }
    };
}

test "behaviour: 2D: a player crosses two of three trigger seeds and exactly those two are destroyed; a seed touched by an entity without the component stays" {
    try Rules(.@"2d").crossing();
}

test "behaviour: 2D: a rule that names no component runs on a collision with any entity and destroys the other" {
    try Rules(.@"2d").collision();
}

test "behaviour: 2D: a rule that names a component the game lacks never runs and is reported once" {
    try Rules(.@"2d").unknown();
}

test "behaviour: twenty rules that each name another missing component are reported once each, however long they touch" {
    const R = Rules(.@"2d");
    comptime var entities: []const u8 = R.entity(100, 1, ".layer = .mover }, .Body2D = .{ .kind = .kinematic }");
    inline for (0..20) |i| {
        entities = entities ++ comptime R.seed(i + 1, 1, std.fmt.comptimePrint(".{{ .other_has = \"Gone{d}\", .actions = .{{ .{{ .destroy = .{{}} }} }} }}", .{i}));
    }
    var h = try R.start(entities);
    defer h.deinit();
    h.tick(10);
    try std.testing.expectEqual(@as(usize, 20), report.of(h.ctx.world).total);
}

const SceneGame = struct {
    pub const components = .{Player};
};

const seed_prefab = ".{ .version = 1, .components = .{ .OnTouch = .{ .other_has = \"Player\", .actions = .{ .{ .destroy = .{} }, .{ .destroy = .{ .target = .other } } } } } }";

const rules_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "seed",
    \\            .components = .{
    \\                .OnTouch = .{ .other_has = "Player", .actions = .{ .{ .destroy = .{ .target = .self, .entity = null } } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "trap",
    \\            .prefab = "seed.scene",
    \\            .components = .{
    \\                .OnTouch = .{ .actions = .{ .{ .destroy = .{ .target = .self, .entity = null } }, .{ .destroy = .{ .target = .self, .entity = null } } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 3,
    \\            .name = "plain",
    \\            .prefab = "seed.scene",
    \\            .components = .{},
    \\        },
    \\    },
    \\}
    \\
;

test "behaviour: a scene with rules is saved as it was read, and a prefab instance that overrides one action saves only its actions" {
    var h = try app.Harness(SceneGame).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = rules_scene }, .{ .path = "seed.scene", .bytes = seed_prefab } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const trap = h.ctx.world.get(behaviour.OnTouch, h.ctx.scenes.first().?.find(2).?).?;
    try std.testing.expectEqualStrings("Player", trap.other_has);
    try std.testing.expectEqualSlices(behaviour.Action, &.{ .{ .destroy = .{} }, .{ .destroy = .{} } }, trap.actions.slice());
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expectEqualStrings(rules_scene, saved);
}

test "behaviour: scene.nameOf gives the name a rule and a scene file use for a component type" {
    try std.testing.expectEqualStrings("Player", scene.nameOf(Player));
    try std.testing.expectEqualStrings("Collider2D", scene.nameOf(physics2d.Layers(Layer).Collider2D));
    try std.testing.expectEqualStrings("OnTouch", scene.nameOf(behaviour.OnTouch));
}

const Door = struct {
    open: bool = false,
    height: f32 = 0,
    width: f32 = 0,
};

const sheet = ".{ .version = 1, .texture = \"art/plate.png\", .fps = 12, .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 2 }, .clips = .{ .{ .name = \"idle\", .row = 0 }, .{ .name = \"pressed\", .row = 1, .count = 3, .mode = .once } } }";

const rise = ".{ .version = 1, .duration = 0.5, .tracks = .{ .{ .component = \"Door\", .field = \"height\", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 0.5, .value = .{ .float = 10 } } } } } }";

fn Doors(comptime with_anim: bool) type {
    return struct {
        const Game = struct {
            pub const components = .{ physics2d.Layers(Layer).Collider2D, Player, Door };

            pub fn install(ctx: *app.Ctx) void {
                var touch = physics2d.Layers(Layer).Matrix.none();
                touch.collide(.mover, .seed);
                physics2d.install(ctx.world, .{ .layers = touch, .gravity = math.v2(0, 0) });
                if (with_anim) anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
                behaviour.install(ctx.world, .{ .registry = ctx.registry });
            }
        };

        fn plate(comptime id: u32, comptime x: f32, comptime actions: []const u8) []const u8 {
            return std.fmt.comptimePrint("    .{{ .id = {d}, .name = \"plate\", .components = .{{ .Transform2D = .{{ .pos = .{{ {d}, 0 }} }}, .Body2D = .{{ .kind = .static }}, .Collider2D = .{{ .shape = .{{ .circle = 10 }}, .layer = .seed, .is_trigger = true }}, " ++
                ".Sprite2D = .{{ .texture = \"art/plate.png\" }}, .SpriteAnimator2D = .{{ .sheet = \"anim/plate.anim2d\", .clip = \"idle\" }}, .OnTouch = .{{ .other_has = \"Player\", .actions = .{{ {s} }} }} }} }},\n", .{ id, x, actions });
        }

        const player = "    .{ .id = 9, .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .kinematic, .velocity = .{ 300, 0 } }, .Collider2D = .{ .shape = .{ .circle = 10 }, .layer = .mover }, .Player = .{}, .Door = .{} } },\n";

        fn start(comptime entities: []const u8) !app.Harness(Game) {
            return app.Harness(Game).init(std.testing.allocator, .{
                .name = "behaviour-test",
                .files = &.{
                    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
                    .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{\n" ++ entities ++ player ++ "} }" },
                    .{ .path = "anim/plate.anim2d", .bytes = sheet },
                    .{ .path = "anim/rise.timeline", .bytes = rise },
                },
                .assets = false,
                .audio = false,
            });
        }

        fn find(h: *app.Harness(Game), id: u32) ecs.Entity {
            return h.ctx.scenes.first().?.find(id).?;
        }
    };
}

test "behaviour: a touch opens a door of the scene by a tween that ends exactly on its value, and plays a clip on the plate" {
    const D = Doors(true);
    var h = try D.start(comptime D.plate(1, 100, ".{ .tween = .{ .target = .entity, .entity = 2, .path = \"Transform2D.pos.y\", .to = .{ .float = -64 }, .seconds = 0.5, .ease = .out_quad } }, .{ .play_clip = .{ .clip = \"pressed\" } }") ++
        "    .{ .id = 2, .name = \"door\", .components = .{ .Transform2D = .{ .pos = .{ 500, 0 } } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    const door = w.get(transform.Transform2D, D.find(&h, 2)).?;
    h.tick(10);
    try std.testing.expectEqual(@as(f32, 0), door.pos.y);
    try std.testing.expectEqualStrings("idle", w.get(anim.SpriteAnimator2D, D.find(&h, 1)).?.clip);
    h.tick(20);
    try std.testing.expect(door.pos.y < 0 and door.pos.y > -64);
    try std.testing.expectEqualStrings("pressed", w.get(anim.SpriteAnimator2D, D.find(&h, 1)).?.clip);
    h.tick(60);
    try std.testing.expectEqual(@as(f32, -64), door.pos.y);
    try std.testing.expectEqual(@as(f32, 500), door.pos.x);
    try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
}

test "behaviour: a tween action on a field another rule's tween drives replaces it, and the field ends on the newer value" {
    const D = Doors(true);
    var h = try D.start(comptime D.plate(1, 100, ".{ .tween = .{ .target = .entity, .entity = 2, .path = \"Door.height\", .to = .{ .float = 100 }, .seconds = 2 } }") ++
        D.plate(3, 250, ".{ .tween = .{ .target = .entity, .entity = 2, .path = \"Door.height\", .to = .{ .float = -64 }, .seconds = 0.5 } }") ++
        "    .{ .id = 2, .components = .{ .Door = .{} } },\n");
    defer h.deinit();
    const door = h.ctx.world.get(Door, D.find(&h, 2)).?;
    h.tick(40);
    const before = door.height;
    try std.testing.expect(before > 0 and before < 100);
    h.tick(20);
    try std.testing.expect(door.height < before);
    h.tick(120);
    try std.testing.expectEqual(@as(f32, -64), door.height);
}

test "behaviour: set writes a bool and an int into fields of a scene entity and of the other entity, stops a tween on the field, and a tween action after it runs from the new value" {
    const D = Doors(true);
    var h = try D.start(comptime D.plate(1, 100, ".{ .set = .{ .target = .entity, .entity = 2, .path = \"Door.open\", .to = .{ .bool = true } } }, .{ .set = .{ .target = .entity, .entity = 2, .path = \"Door.height\", .to = .{ .int = 7 } } }, " ++
        ".{ .set = .{ .target = .other, .path = \"Door.width\", .to = .{ .float = 7 } } }, .{ .tween = .{ .target = .other, .path = \"Door.width\", .to = .{ .float = 9 }, .seconds = 0.5 } }") ++
        "    .{ .id = 2, .components = .{ .Door = .{} } },\n" ++
        "    .{ .id = 3, .components = .{ .Tween = .{ .target = 2, .path = \"Door.height\", .to = .{ .float = 50 }, .duration = 10 } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    const door = w.get(Door, D.find(&h, 2)).?;
    h.tick(10);
    try std.testing.expect(!door.open and door.height > 0 and door.height < 7);
    h.tick(8);
    try std.testing.expect(door.open);
    try std.testing.expectEqual(@as(f32, 7), door.height);
    const width = w.get(Door, D.find(&h, 9)).?.width;
    try std.testing.expect(width >= 7 and width < 9);
    h.tick(60);
    try std.testing.expectEqual(@as(f32, 7), door.height);
    try std.testing.expectEqual(@as(f32, 9), w.get(Door, D.find(&h, 9)).?.width);
    try std.testing.expect(!w.isAlive(D.find(&h, 3)));
    try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
}

test "behaviour: play_timeline starts the paused timeline of a scene entity from its start" {
    const D = Doors(true);
    var h = try D.start(comptime D.plate(1, 100, ".{ .play_timeline = .{ .target = .entity, .entity = 2 } }") ++
        "    .{ .id = 2, .components = .{ .Door = .{}, .TimelinePlayer = .{ .asset = \"anim/rise.timeline\", .playing = false } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    const door = D.find(&h, 2);
    h.tick(10);
    try std.testing.expect(!w.get(anim.TimelinePlayer, door).?.playing);
    try std.testing.expectEqual(@as(f32, 0), w.get(Door, door).?.height);
    h.tick(20);
    const height = w.get(Door, door).?.height;
    try std.testing.expect(height > 0 and height < 10);
    h.tick(60);
    try std.testing.expectEqual(@as(f32, 10), w.get(Door, door).?.height);
    try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
}

test "behaviour: an action whose entity is gone, was never picked, lacks the component or names no field is reported once and skipped, and the actions after it run" {
    const D = Doors(true);
    var h = try D.start(comptime D.plate(1, 100, ".{ .tween = .{ .target = .entity, .entity = 2, .path = \"Door.height\", .to = .{ .float = 1 }, .seconds = 1 } }, .{ .play_timeline = .{ .target = .entity } }, " ++
        ".{ .set = .{ .path = \"Door.nope\", .to = .{ .float = 1 } } }, .{ .set = .{ .target = .other, .path = \"Door.open\", .to = .{ .bool = true } } }") ++
        D.plate(4, 100, ".{ .play_clip = .{ .target = .other } }, .{ .play_timeline = .{} }, .{ .set = .{ .path = \"Door.open\", .to = .{ .bool = true } } }, .{ .destroy = .{} }") ++
        "    .{ .id = 2, .components = .{ .Door = .{} } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    w.destroy(D.find(&h, 2));
    h.tick(60);
    const r = report.of(w);
    var buf: [8][]const u8 = undefined;
    for (0..r.len()) |i| buf[i] = r.at(i);
    const lines = buf[0..r.len()];
    try std.testing.expectEqual(@as(usize, 6), r.total);
    try std.testing.expect(has(lines, "OnTouch of 'plate': the tween action does nothing: the entity it names is gone"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the play_timeline action does nothing: the entity it names is gone"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the set action does nothing: anim: 'Door.nope': Door has no field 'nope' (fields: open, height, width)"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the play_clip action does nothing: the entity has no SpriteAnimator2D"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the play_timeline action does nothing: the entity has no TimelinePlayer"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the set action does nothing: anim: 'Door.open': the entity has no Door"));
    try std.testing.expect(w.get(Door, D.find(&h, 9)).?.open);
    try std.testing.expect(w.isAlive(D.find(&h, 1)) and !w.isAlive(D.find(&h, 4)));
}

fn has(lines: []const []const u8, want: []const u8) bool {
    for (lines) |l| if (std.mem.eql(u8, l, want)) return true;
    return false;
}

test "behaviour: a game without anim.install reports the tween action once and still runs the actions after it" {
    const D = Doors(false);
    var h = try D.start(comptime D.plate(1, 100, ".{ .tween = .{ .path = \"Transform2D.pos.y\", .to = .{ .float = 1 }, .seconds = 1 } }, .{ .destroy = .{} }"));
    defer h.deinit();
    h.tick(60);
    try std.testing.expect(!h.ctx.world.isAlive(D.find(&h, 1)));
    try std.testing.expectEqual(@as(usize, 1), report.of(h.ctx.world).total);
    try std.testing.expectEqualStrings("OnTouch of 'plate': the tween action does nothing: the game does not call anim.install", h.ctx.lastReport().?);
}

const actions_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "plate",
    \\            .components = .{
    \\                .OnTouch = .{ .actions = .{ .{ .set = .{ .target = .other, .entity = null, .path = "Door.open", .to = .{ .@"bool" = true } } }, .{ .tween = .{ .target = .entity, .entity = 2, .path = "Door.height", .to = .{ .float = 3 }, .seconds = 0.5, .ease = .out_quad } }, .{ .play_timeline = .{ .target = .entity, .entity = 2 } }, .{ .play_clip = .{ .target = .self, .entity = null, .clip = "pressed" } } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "door",
    \\            .components = .{
    \\                .Door = .{},
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "behaviour: a scene with every field and animation action is saved as it was read, and its entity references reach the entity" {
    const D = Doors(true);
    var h = try app.Harness(D.Game).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = actions_scene } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const rule = h.ctx.world.get(behaviour.OnTouch, D.find(&h, 1)).?;
    try std.testing.expect(rule.actions.slice()[1].tween.entity.eql(D.find(&h, 2)));
    try std.testing.expect(rule.actions.slice()[2].play_timeline.entity.eql(D.find(&h, 2)));
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expectEqualStrings(actions_scene, saved);
}

test "behaviour: destroy takes an entity of the scene; a second rule that names it after it is gone, and a tween whose target lacks the component, are reported once" {
    const D = Doors(true);
    var h = try D.start(comptime D.plate(1, 100, ".{ .destroy = .{ .target = .entity, .entity = 2 } }, .{ .tween = .{ .path = \"Door.height\", .to = .{ .float = 1 }, .seconds = 1 } }") ++
        D.plate(3, 250, ".{ .destroy = .{ .target = .entity, .entity = 2 } }") ++
        "    .{ .id = 2, .name = \"door\", .components = .{ .Door = .{} } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    const door = D.find(&h, 2);
    h.tick(30);
    try std.testing.expect(!w.isAlive(door) and w.isAlive(D.find(&h, 1)) and w.isAlive(D.find(&h, 9)));
    try std.testing.expectEqual(@as(usize, 1), report.of(w).total);
    try std.testing.expectEqualStrings("OnTouch of 'plate': the tween action does nothing: anim: 'Door.height': the entity has no Door", h.ctx.lastReport().?);
    try std.testing.expectEqual(@as(usize, 0), w.query(.{anim.Tween}).count());
    h.tick(60);
    try std.testing.expectEqual(@as(usize, 2), report.of(w).total);
    try std.testing.expectEqualStrings("OnTouch of 'plate': the destroy action does nothing: the entity it names is gone", h.ctx.lastReport().?);
}

test "anim: set before the first step ends a tween the scene loaded with a creation number of its own, and the tween does not write over the value" {
    const D = Doors(true);
    var h = try D.start("    .{ .id = 2, .components = .{ .Door = .{} } },\n" ++
        "    .{ .id = 3, .components = .{ .Tween = .{ .target = 2, .path = \"Door.height\", .to = .{ .float = 50 }, .duration = 10, .seq = 40, .state = .running, .elapsed = 1 } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    const door = w.get(Door, D.find(&h, 2)).?;
    try w.resource(anim.Anim).?.set(.{ .target = D.find(&h, 2), .path = "Door.height", .to = .of(7) });
    h.tick(1);
    try std.testing.expectEqual(@as(f32, 7), door.height);
    try std.testing.expect(!w.isAlive(D.find(&h, 3)));
    h.tick(30);
    try std.testing.expectEqual(@as(f32, 7), door.height);
}
