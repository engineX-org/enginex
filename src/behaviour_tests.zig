const anim = @import("anim/anim.zig");
const app = @import("app.zig");
const audio = @import("audio.zig");
const behaviour = @import("behaviour.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const input = @import("input.zig");
const log = @import("log.zig");
const math = @import("math.zig");
const physics2d = @import("physics2d/physics2d.zig");
const profile = @import("profile.zig");
const report = @import("report.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const timer = @import("timer.zig");
const transform = @import("transform.zig");
const physics3d = if (profile.has3d) @import("physics3d/physics3d.zig") else struct {};

pub const Dim = enum { @"2d", @"3d" };

const Layer = enum { mover, seed };

const Player = struct {};

const Puff = struct {};

pub fn Rules(comptime dim: Dim) type {
    return struct {
        const d = if (dim == .@"2d") "2D" else "3D";
        const unit: f32 = if (dim == .@"2d") 100 else 1;

        const Game = struct {
            pub const components = .{ if (dim == .@"2d") physics2d.Layers(Layer).Collider2D else physics3d.Layers(Layer).Collider3D, Player, Puff };

            pub fn install(ctx: *app.Ctx) void {
                var touch = physics2d.Layers(Layer).Matrix.none();
                touch.collide(.mover, .seed);
                if (dim == .@"2d") {
                    physics2d.install(ctx.world, .{ .layers = touch, .gravity = math.v2(0, 0) });
                } else {
                    physics3d.install(ctx.world, .{ .layers = touch, .gravity = physics3d.Vec3.zero, .workers = 1 });
                }
                behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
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
            return entity(id, x, ".layer = .seed, .is_trigger = true }, .Body" ++ d ++ " = .{ .kind = .static }, .OnTouch = .{ .rules = .{ " ++ rule ++ " } }");
        }

        fn mover(comptime id: u32, comptime x: f32, comptime more: []const u8) []const u8 {
            return entity(id, x, ".layer = .mover }, .Body" ++ d ++ " = .{ .kind = .kinematic, .velocity = " ++ vec(3) ++ " }" ++ more);
        }

        fn start(comptime entities: []const u8) !app.Harness(Game) {
            return app.Harness(Game).init(std.testing.allocator, .{
                .name = "behaviour-test",
                .files = &.{
                    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
                    .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{\n" ++ entities ++ "} }" },
                    .{ .path = "puff.scene", .bytes = ".{ .version = 1, .components = .{ .Transform" ++ d ++ " = .{ .pos = " ++ comptime vec(7) ++ " }, .Puff = .{} } }" },
                },
                .assets = false,
                .audio = false,
            });
        }

        fn at(w: *ecs.World, e: ecs.Entity) [2]f32 {
            if (dim == .@"2d") {
                const p = w.get(transform.Transform2D, e).?.pos;
                return .{ p.x / unit, p.y / unit };
            }
            const p = w.get(transform.Transform3D, e).?.pos;
            return .{ p.x / unit, p.y / unit };
        }

        pub fn spawning() !void {
            const rule = std.fmt.comptimePrint(".{{ .other_has = \"Player\", .actions = .{{ .{{ .spawn = .{{ .prefab = \"puff.scene\", .offset = .{{ 0, {d}, 0 }} }} }}, .{{ .spawn = .{{ .target = .other, .prefab = \"puff.scene\" }} }}, .{{ .destroy = .{{}} }} }} }}", .{0.5 * unit});
            var h = try start(comptime seed(1, 2, rule) ++ mover(4, 0, ", .Player = .{}"));
            defer h.deinit();
            const w = h.ctx.world;
            h.tick(60);
            try std.testing.expect(!alive(&h, 1));
            var above: usize = 0;
            var beside: usize = 0;
            var it = w.query(.{ecs.With(Puff)}).chunks();
            while (it.next()) |ch| for (ch.entities()) |e| {
                const p = at(w, e);
                if (p[1] == 0.5) {
                    above += 1;
                    try std.testing.expectEqual(@as(f32, 2), p[0]);
                } else {
                    beside += 1;
                    try std.testing.expectEqual(@as(f32, 0), p[1]);
                    try std.testing.expect(p[0] > 1.5 and p[0] < 2);
                }
                try std.testing.expect(w.get(transform.ChildOf, e) == null and w.get(scene.SceneId, e) == null);
                try std.testing.expectEqual(h.ctx.scenes.first().?.scope, w.get(scene.InScene, e).?.scope);
            };
            try std.testing.expectEqual(@as(usize, 1), above);
            try std.testing.expectEqual(@as(usize, 1), beside);
            try std.testing.expectEqual(@as(usize, 0), report.of(w).total);

            const saved = try h.saveScene(std.testing.allocator);
            defer std.testing.allocator.free(saved);
            try std.testing.expect(std.mem.find(u8, saved, "Puff") == null);
            _ = try h.ctx.scenes.change("main.scene", .{});
            try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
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
            var h = try start(comptime entity(1, 1, ".layer = .seed }, .Body" ++ d ++ " = .{ .kind = .static }, .OnTouch = .{ .rules = .{ .{ .actions = .{ .{ .destroy = .{ .target = .other } } } } } }") ++
                entity(2, 0, ".layer = .mover }, .Body" ++ d ++ " = .{ .velocity = " ++ vec(3) ++ " }"));
            defer h.deinit();
            h.tick(60);
            try std.testing.expect(alive(&h, 1) and !alive(&h, 2));
        }

        pub fn leaving() !void {
            const rules = std.fmt.comptimePrint(".{{ .other_has = \"Player\", .actions = .{{ .{{ .spawn = .{{ .prefab = \"puff.scene\", .offset = .{{ 0, {d}, 0 }} }} }} }} }}, " ++
                ".{{ .on = .exit, .other_has = \"Player\", .actions = .{{ .{{ .spawn = .{{ .target = .other, .prefab = \"puff.scene\" }} }} }} }}", .{0.5 * unit});
            var h = try start(comptime seed(1, 1, rules) ++ mover(2, 0, ", .Player = .{}") ++ mover(3, -1, ""));
            defer h.deinit();
            const w = h.ctx.world;
            var entered: usize = 0;
            var left: usize = 0;
            var first_exit: u32 = 0;
            for (1..121) |tick| {
                h.tick(1);
                entered = 0;
                left = 0;
                var it = w.query(.{ecs.With(Puff)}).chunks();
                while (it.next()) |ch| for (ch.entities()) |e| {
                    const p = at(w, e);
                    if (p[1] == 0.5) {
                        entered += 1;
                    } else {
                        left += 1;
                        try std.testing.expect(p[0] > 1.1 and p[0] < 1.4);
                    }
                };
                try std.testing.expect(left <= entered);
                if (left == 1 and first_exit == 0) first_exit = @intCast(tick);
            }
            try std.testing.expectEqual(@as(usize, 1), entered);
            try std.testing.expectEqual(@as(usize, 1), left);
            try std.testing.expect(first_exit > 20 and first_exit < 40);
            try std.testing.expect(at(w, h.ctx.scenes.first().?.find(3).?)[0] > 1.2);
            try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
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

        pub fn destroyedOther() !void {
            const rules = std.fmt.comptimePrint(".{{ .on = .exit, .actions = .{{ .{{ .spawn = .{{ .target = .other, .prefab = \"puff.scene\" }} }}, .{{ .spawn = .{{ .prefab = \"puff.scene\", .offset = .{{ 0, {d}, 0 }} }} }} }} }}", .{0.5 * unit});
            var h = try start(comptime seed(1, 0, rules) ++ entity(2, 0, ".layer = .mover }, .Body" ++ d ++ " = .{ .kind = .kinematic }"));
            defer h.deinit();
            const w = h.ctx.world;
            h.tick(5);
            try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
            w.destroy(h.ctx.scenes.first().?.find(2).?);
            h.tick(5);
            try std.testing.expectEqual(@as(usize, 1), w.query(.{ecs.With(Puff)}).count());
            var it = w.query(.{ecs.With(Puff)}).chunks();
            while (it.next()) |ch| for (ch.entities()) |e| try std.testing.expectEqual([2]f32{ 0, 0.5 }, at(w, e));
            try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
        }

        pub fn destroyedOtherHas() !void {
            const rules = ".{ .on = .exit, .other_has = \"Player\", .actions = .{ .{ .spawn = .{ .prefab = \"puff.scene\" } } } }";
            const still = ".layer = .mover }, .Body" ++ d ++ " = .{ .kind = .kinematic }";
            var h = try start(comptime seed(1, 0, rules) ++ entity(2, 0, still ++ ", .Player = .{}") ++ entity(3, 0, still));
            defer h.deinit();
            const w = h.ctx.world;
            h.tick(5);
            w.destroy(h.ctx.scenes.first().?.find(3).?);
            h.tick(5);
            try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
            w.destroy(h.ctx.scenes.first().?.find(2).?);
            h.tick(5);
            try std.testing.expectEqual(@as(usize, 1), w.query(.{ecs.With(Puff)}).count());
            try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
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

test "behaviour: 2D: a touch spawns a prefab at the rule's entity plus the offset and another where the other entity is; they have no parent, join the scene of the rule, are not saved and go when the scene changes" {
    try Rules(.@"2d").spawning();
}

test "behaviour: 2D: an exit rule runs once when the player stops touching the seed, after the enter rule, with the player as its other entity; an entity without the component runs neither" {
    try Rules(.@"2d").leaving();
}

test "behaviour: 2D: an exit rule runs when the other entity is destroyed; its action on the other entity is skipped with no report, and its action on its own entity runs" {
    try Rules(.@"2d").destroyedOther();
}

test "behaviour: 2D: an exit rule with other_has runs when the other entity that had the component is destroyed, and not when one that never had it is" {
    try Rules(.@"2d").destroyedOtherHas();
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

const Seed = struct { points: u32 = 1 };

const Seeds = struct {
    pub const components = .{ physics2d.Layers(Layer).Collider2D, Player, Seed };

    score: u32 = 0,
    eaten: u32 = 0,
    ready: u32 = 0,
    cursor: ecs.Events(behaviour.Signal).Cursor = .{},
    heard: u32 = 0,
    heard_gone: u32 = 0,
    heard_from_player: u32 = 0,

    pub fn install(ctx: *app.Ctx) void {
        var touch = physics2d.Layers(Layer).Matrix.none();
        touch.collide(.mover, .seed);
        physics2d.install(ctx.world, .{ .layers = touch, .gravity = math.v2(0, 0) });
        behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
        ctx.world.addSystemIn(.post_update, .react, "count", count);
    }

    pub fn tick(g: *Seeds, ctx: *app.Ctx, _: f32) void {
        const w = ctx.world;
        for (w.resource(ecs.Events(behaviour.Signal)).?.read(&g.cursor)) |s| {
            if (!std.mem.eql(u8, s.name, "seed_eaten")) continue;
            g.heard += 1;
            if (!w.isAlive(s.entity) and w.get(Seed, s.entity) == null) g.heard_gone += 1;
            if (w.has(Player, s.other.?)) g.heard_from_player += 1;
        }
    }

    fn count(in: ecs.EventReader(behaviour.Signal), seeds: ecs.Lookup(.{Seed}), game: ecs.ResMut(Seeds)) void {
        for (in.read()) |s| {
            if (std.mem.eql(u8, s.name, "ready")) {
                if (s.other == null) game.get().ready += 1;
                continue;
            }
            game.get().eaten += 1;
            game.get().score += seeds.get(Seed, s.entity).?.points;
        }
    }
};

test "behaviour: a touch sends seed_eaten once with the seed and the player, and a system of the same phase adds the points of the seed the rule destroys; a reader in the game's tick sees each signal once, the destroyed seed gone; a start rule sends with no other entity, and a send with no name is reported once" {
    const R = Rules(.@"2d");
    const seed = ".layer = .seed, .is_trigger = true }, .Body2D = .{ .kind = .static }, .Seed = .{ .points = ";
    var h = try app.Harness(Seeds).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{
            .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
            .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{\n" ++
                comptime R.entity(1, 1, seed ++ "5 }, .OnTouch = .{ .rules = .{ .{ .other_has = \"Player\", .actions = .{ .{ .send = .{ .name = \"seed_eaten\" } }, .{ .destroy = .{} } } } } }") ++
                    R.entity(2, 2, seed ++ "3 }, .OnTouch = .{ .rules = .{ .{ .other_has = \"Player\", .actions = .{ .{ .send = .{ .name = \"seed_eaten\" } } } } } }") ++
                    R.mover(3, 0, ", .Player = .{}") ++ R.mover(4, -1, "") ++
                    "    .{ .id = 5, .name = \"gate\", .components = .{ .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .send = .{ .name = \"ready\" } }, .{ .send = .{} } } } } } } },\n" ++ "} }" },
        },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const w = h.ctx.world;
    const loaded = h.ctx.scenes.first().?;
    h.tick(60);
    try std.testing.expect(!w.isAlive(loaded.find(1).?) and w.isAlive(loaded.find(2).?));
    try std.testing.expectEqual([3]u32{ 2, 8, 1 }, [3]u32{ h.game.eaten, h.game.score, h.game.ready });
    try std.testing.expectEqual([3]u32{ 2, 1, 2 }, [3]u32{ h.game.heard, h.game.heard_gone, h.game.heard_from_player });
    try std.testing.expectEqual(@as(usize, 1), report.of(w).total);
    try std.testing.expectEqualStrings("OnStart of 'gate': the send action does nothing: it has no name", h.ctx.lastReport().?);
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".actions = .{ .{ .send = .{ .name = \"seed_eaten\" } } }") != null);
}

const AddPoints = struct {
    points: u32 = 1,

    pub fn run(a: *const AddPoints, r: *behaviour.Run) void {
        const game = r.w.resource(Points).?;
        game.score += a.points;
        if (!r.other.isNull() and r.w.has(Player, r.other)) game.from_player += 1;
    }
};

const Points = struct {
    pub const components = .{ physics2d.Layers(Layer).Collider2D, Player };
    pub const actions = .{AddPoints};

    score: u32 = 0,
    from_player: u32 = 0,

    pub fn install(ctx: *app.Ctx) void {
        var touch = physics2d.Layers(Layer).Matrix.none();
        touch.collide(.mover, .seed);
        physics2d.install(ctx.world, .{ .layers = touch, .gravity = math.v2(0, 0) });
        behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
    }
};

test "behaviour: an action type of the game runs from a touch rule a scene file holds, with its fields and the other entity, before the destroy after it; a rule made in code runs it too, and the scene is saved with it" {
    const R = Rules(.@"2d");
    var h = try app.Harness(Points).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{
            .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
            .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{\n" ++
                comptime R.seed(1, 1, ".{ .other_has = \"Player\", .actions = .{ .{ .game = .{ .AddPoints = .{ .points = 5 } } }, .{ .destroy = .{} } } }") ++
                    R.seed(2, 2, ".{ .actions = .{ .{ .game = .{ .AddPoints = .{} } } } }") ++
                    R.mover(3, 0, ", .Player = .{}") ++ "} }" },
        },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const w = h.ctx.world;
    const loaded = h.ctx.scenes.first().?;
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".actions = .{ .{ .game = .{ .AddPoints = .{ .points = 5 } } }, .{ .destroy = .{ .target = .self, .entity = null } } }") != null);
    try std.testing.expect(std.mem.find(u8, saved, ".actions = .{ .{ .game = .{ .AddPoints = .{ .points = 1 } } } }") != null);
    h.tick(60);
    try std.testing.expect(!w.isAlive(loaded.find(1).?) and w.isAlive(loaded.find(2).?));
    try std.testing.expectEqual([2]u32{ 6, 2 }, [2]u32{ h.game.score, h.game.from_player });
    _ = w.spawn(.{behaviour.OnStart{ .rules = .init(&.{.{ .actions = .init(&.{.{ .game = .of(AddPoints, .{ .points = 20 }) }}) }}) }});
    h.tick(2);
    try std.testing.expectEqual([2]u32{ 26, 2 }, [2]u32{ h.game.score, h.game.from_player });
    try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
}

const unread_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "spikes",
    \\            .components = .{
    \\                .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .game = .{ .LoseLife = .{ .lives = 1, .why = "spikes", .at = .{ 2, 3 } } } }, .{ .game = .{ .AddPoints = .{ .points = 4 } } }, .{ .game = null } } } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "pit",
    \\            .prefab = "pit.scene",
    \\            .components = .{},
    \\        },
    \\    },
    \\}
    \\
;

test "behaviour: a scene and a prefab with an action this build has not registered load and are saved as they were read; the action is reported once when its rule runs, as is one that names none, and the actions after them run" {
    var h = try app.Harness(Points).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{
            .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
            .{ .path = "main.scene", .bytes = unread_scene },
            .{ .path = "pit.scene", .bytes = ".{ .version = 1, .components = .{ .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .game = .{ .Fall = .{ .depth = 3 } } }, .{ .game = .{ .AddPoints = .{} } } } } } } } }" },
        },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const w = h.ctx.world;
    {
        const saved = try h.saveScene(std.testing.allocator);
        defer std.testing.allocator.free(saved);
        try std.testing.expectEqualStrings(unread_scene, saved);
    }
    h.tick(3);
    try std.testing.expectEqual(@as(u32, 5), h.game.score);
    const r = report.of(w);
    try std.testing.expectEqual(@as(usize, 3), r.total);
    var buf: [3][]const u8 = undefined;
    for (&buf, 0..) |*line, i| line.* = r.at(i);
    const lines: []const []const u8 = &buf;
    try std.testing.expect(has(lines, "OnStart of 'spikes': the game action does nothing: this build has no action 'LoseLife'"));
    try std.testing.expect(has(lines, "OnStart of 'spikes': the game action does nothing: it names no action of the game"));
    try std.testing.expect(has(lines, "OnStart of 'pit': the game action does nothing: this build has no action 'Fall'"));
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".{ .game = .{ .LoseLife = .{ .lives = 1, .why = \"spikes\", .at = .{ 2, 3 } } } }") != null);
}

const SceneGame = struct {
    pub const components = .{Player};
};

const seed_prefab = ".{ .version = 1, .components = .{ .OnTouch = .{ .rules = .{ .{ .other_has = \"Player\", .actions = .{ .{ .destroy = .{} }, .{ .destroy = .{ .target = .other } } } } } } } }";

const rules_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "seed",
    \\            .components = .{
    \\                .OnTouch = .{ .rules = .{ .{ .on = .enter, .other_has = "Player", .actions = .{ .{ .destroy = .{ .target = .self, .entity = null } } } } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "trap",
    \\            .prefab = "seed.scene",
    \\            .components = .{
    \\                .OnTouch = .{ .rules = .{ .{ .on = .enter, .other_has = "Player", .actions = .{ .{ .destroy = .{ .target = .self, .entity = null } }, .{ .destroy = .{ .target = .self, .entity = null } } } } } },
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

test "behaviour: a scene with rules is saved as it was read, and a prefab instance that overrides one action saves its rules" {
    var h = try app.Harness(SceneGame).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = rules_scene }, .{ .path = "seed.scene", .bytes = seed_prefab } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const trap = h.ctx.world.get(behaviour.OnTouch, h.ctx.scenes.first().?.find(2).?).?.rules.slice()[0];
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
                behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
            }
        };

        fn plate(comptime id: u32, comptime x: f32, comptime actions: []const u8) []const u8 {
            return std.fmt.comptimePrint("    .{{ .id = {d}, .name = \"plate\", .components = .{{ .Transform2D = .{{ .pos = .{{ {d}, 0 }} }}, .Body2D = .{{ .kind = .static }}, .Collider2D = .{{ .shape = .{{ .circle = 10 }}, .layer = .seed, .is_trigger = true }}, " ++
                ".Sprite2D = .{{ .texture = \"art/plate.png\" }}, .SpriteAnimator2D = .{{ .sheet = \"anim/plate.anim2d\", .clip = \"idle\" }}, .OnTouch = .{{ .rules = .{{ .{{ .other_has = \"Player\", .actions = .{{ {s} }} }} }} }} }} }},\n", .{ id, x, actions });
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
    \\                .OnTouch = .{ .rules = .{ .{ .on = .enter, .other_has = "", .actions = .{ .{ .set = .{ .target = .other, .entity = null, .path = "Door.open", .to = .{ .@"bool" = true } } }, .{ .tween = .{ .target = .entity, .entity = 2, .path = "Door.height", .to = .{ .float = 3 }, .seconds = 0.5, .ease = .out_quad } }, .{ .play_timeline = .{ .target = .entity, .entity = 2 } }, .{ .play_clip = .{ .target = .self, .entity = null, .clip = "pressed" } } } } } },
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
    const rule = h.ctx.world.get(behaviour.OnTouch, D.find(&h, 1)).?.rules.slice()[0];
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

fn levelBytes(comptime frames: usize) [44 + frames * 2]u8 {
    @setEvalBranchQuota(1_000_000);
    var b: [44 + frames * 2]u8 = @splat(0);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], 36 + frames * 2, .little);
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 1, .little);
    std.mem.writeInt(u16, b[22..24], 1, .little);
    std.mem.writeInt(u32, b[24..28], audio.default_sample_rate, .little);
    std.mem.writeInt(u32, b[28..32], audio.default_sample_rate * 2, .little);
    std.mem.writeInt(u16, b[32..34], 2, .little);
    std.mem.writeInt(u16, b[34..36], 16, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], frames * 2, .little);
    for (0..frames) |i| std.mem.writeInt(i16, b[44 + i * 2 ..][0..2], 16384, .little);
    return b;
}

const level_wav = levelBytes(22050);
const level_path = "sfx/level.wav";

fn readSound(_: ?*anyopaque, rel: []const u8) ?[]u8 {
    if (!std.mem.eql(u8, rel, level_path)) return null;
    return fileio.alloc.dupe(u8, &level_wav) catch null;
}

fn sizeSound(_: ?*anyopaque, rel: []const u8) ?u64 {
    return if (std.mem.eql(u8, rel, level_path)) level_wav.len else null;
}

const sound_handle: u8 = 1;

fn openSound(_: ?*anyopaque, rel: []const u8) ?*anyopaque {
    return if (std.mem.eql(u8, rel, level_path)) @constCast(&sound_handle) else null;
}

fn readAtSound(_: ?*anyopaque, _: *anyopaque, offset: u64, out: []u8) usize {
    return fileio.copyAt(&level_wav, offset, out);
}

const Stage = struct {
    pub const components = .{ physics2d.Layers(Layer).Collider2D, Player, Puff };

    loads: u32 = 0,

    pub fn install(ctx: *app.Ctx) void {
        var touch = physics2d.Layers(Layer).Matrix.none();
        touch.collide(.mover, .seed);
        physics2d.install(ctx.world, .{ .layers = touch, .gravity = math.v2(0, 0) });
        behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
    }

    pub fn sceneLoaded(g: *Stage, _: *app.Ctx) void {
        g.loads += 1;
    }

    fn plate(comptime id: u32, comptime x: f32, comptime actions: []const u8) []const u8 {
        return std.fmt.comptimePrint("    .{{ .id = {d}, .name = \"plate\", .components = .{{ .Transform2D = .{{ .pos = .{{ {d}, 0 }} }}, .Body2D = .{{ .kind = .static }}, .Collider2D = .{{ .shape = .{{ .circle = 10 }}, .layer = .seed, .is_trigger = true }}, " ++
            ".OnTouch = .{{ .rules = .{{ .{{ .other_has = \"Player\", .actions = .{{ {s} }} }} }} }} }} }},\n", .{ id, x, actions });
    }

    const player = "    .{ .id = 9, .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .kinematic, .velocity = .{ 300, 0 } }, .Collider2D = .{ .shape = .{ .circle = 10 }, .layer = .mover }, .Player = .{} } },\n";

    fn start(comptime entities: []const u8) !app.Harness(Stage) {
        return app.Harness(Stage).init(std.testing.allocator, .{
            .name = "behaviour-test",
            .files = &.{
                .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
                .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{\n" ++ entities ++ player ++ "} }" },
                .{ .path = "two.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"two\", .components = .{} } } }" },
                .{ .path = "three.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"three\", .components = .{} } } }" },
                .{ .path = "puff.scene", .bytes = ".{ .version = 1, .components = .{ .Transform2D = .{}, .Puff = .{} } }" },
            },
            .assets = false,
            .asset_io = .{ .read = readSound, .size = sizeSound, .open = openSound, .readAt = readAtSound },
            .audio = false,
        });
    }

    fn heard(comptime ears_x: f32, comptime how: []const u8) ![2]f32 {
        var h = try start(comptime plate(1, 100, ".{ .play_sound = .{ .sound = \"" ++ level_path ++ "\"" ++ how ++ " } }, .{ .destroy = .{} }") ++
            std.fmt.comptimePrint("    .{{ .id = 2, .components = .{{ .Transform2D = .{{ .pos = .{{ {d}, 0 }} }}, .AudioListener = .{{}} }} }},\n", .{ears_x}));
        defer h.deinit();
        h.ctx.audio.open(.{ .on = true, .device = false });
        const plate_entity = h.ctx.scenes.first().?.find(1).?;
        var ticks: u32 = 0;
        while (h.ctx.audio.activeVoices() == 0 and ticks < 60) : (ticks += 1) h.tick(1);
        try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeVoices());
        try std.testing.expect(!h.ctx.world.isAlive(plate_entity));
        h.tick(5);
        try std.testing.expectEqual(@as(usize, 1), h.ctx.audio.activeVoices());
        try std.testing.expectEqual(@as(usize, 0), report.of(h.ctx.world).total);
        var out: [2048]f32 = undefined;
        for (0..2) |_| h.ctx.audio.mix(&out, 2);
        return .{ out[out.len - 2], out[out.len - 1] };
    }
};

test "behaviour: a touch plays a sound once in a headless run, and it plays on after the rule destroys its entity; a positional one is heard from the side its entity is on, at the level its distances give, and not at all from far away" {
    const plain = try Stage.heard(-5000, "");
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), plain[0], 2e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), plain[1], 2e-3);
    const beside = try Stage.heard(36, ", .positional = true");
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), beside[0], 2e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), beside[1], 2e-3);
    const far = try Stage.heard(-5000, ", .positional = true");
    try std.testing.expectEqual([2]f32{ 0, 0 }, far);
    const near = try Stage.heard(36, ", .positional = true, .min_distance = 32, .max_distance = 96, .rolloff = .linear");
    try std.testing.expectApproxEqAbs(@as(f32, 0), near[0], 2e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), near[1], 2e-3);
}

test "behaviour: a touch changes the scene once the tick's world update is over and sceneLoaded runs once; the prefab a rule spawned and an entity code put in the scene go with the scene, and an entity code spawned outside it stays" {
    var h = try Stage.start(comptime Stage.plate(1, 100, ".{ .spawn = .{ .prefab = \"puff.scene\" } }") ++ Stage.plate(2, 200, ".{ .change_scene = .{ .scene = \"two.scene\" } }"));
    defer h.deinit();
    const w = h.ctx.world;
    const scenes = h.ctx.scenes;
    const player = scenes.first().?.find(9).?;
    const joined = w.spawn(.{scene.InScene{ .scope = scenes.first().?.scope }});
    const loose = w.spawn(.{Player{}});
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);
    h.tick(25);
    try std.testing.expectEqual(@as(usize, 1), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expect(scenes.find("main.scene") != null);
    var ticks: u32 = 0;
    while (scenes.find("two.scene") == null and ticks < 60) : (ticks += 1) h.tick(1);
    try std.testing.expect(ticks > 5 and ticks < 60);
    try std.testing.expectEqual(@as(usize, 1), scenes.count());
    try std.testing.expectEqualStrings("two.scene", scenes.pathAt(0));
    try std.testing.expectEqualStrings("two", w.get(scene.Name, scenes.first().?.find(1).?).?.str);
    try std.testing.expect(!w.isAlive(player) and !w.isAlive(joined) and w.isAlive(loose));
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expectEqual(@as(usize, 2), w.entityCount());
    h.tick(30);
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
    try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
}

test "behaviour: when two rules change the scene in one tick the one that ran last wins, and the other scene is never loaded" {
    var h = try Stage.start(comptime Stage.plate(1, 100, ".{ .change_scene = .{ .scene = \"two.scene\" } }") ++ Stage.plate(2, 100, ".{ .change_scene = .{ .scene = \"three.scene\" } }"));
    defer h.deinit();
    const scenes = h.ctx.scenes;
    var ticks: u32 = 0;
    while (scenes.find("main.scene") != null and ticks < 60) : (ticks += 1) h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), scenes.count());
    try std.testing.expectEqualStrings("three.scene", scenes.pathAt(0));
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
}

test "behaviour: a spawn of a missing prefab, a missing sound and a change to a missing scene are each reported once however many rules ask, the scene stays, and the actions after them run" {
    const actions = ".{ .spawn = .{ .prefab = \"gone.scene\" } }, .{ .play_sound = .{ .sound = \"sfx/gone.wav\" } }, .{ .change_scene = .{ .scene = \"gone.scene\" } }, .{ .destroy = .{} }";
    var h = try Stage.start(comptime Stage.plate(1, 100, actions) ++ Stage.plate(2, 200, actions) ++ Stage.plate(3, 300, ".{ .spawn = .{} }, .{ .play_sound = .{} }, .{ .change_scene = .{} }, .{ .destroy = .{} }"));
    defer h.deinit();
    const w = h.ctx.world;
    const loaded = h.ctx.scenes.first().?;
    const plates = [_]ecs.Entity{ loaded.find(1).?, loaded.find(2).?, loaded.find(3).? };
    log.expectErr(.{ .contains = "audio: cannot load the sound sfx/gone.wav" });
    h.tick(90);
    try std.testing.expect(log.endExpectedErr());
    for (plates) |e| try std.testing.expect(!w.isAlive(e));
    try std.testing.expectEqualStrings("main.scene", h.ctx.scenes.pathAt(0));
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);
    try std.testing.expectEqual(@as(usize, 0), h.ctx.audio.activeVoices());
    const r = report.of(w);
    var buf: [8][]const u8 = undefined;
    for (0..r.len()) |i| buf[i] = r.at(i);
    const lines = buf[0..r.len()];
    try std.testing.expectEqual(@as(usize, 6), r.total);
    try std.testing.expect(has(lines, "OnTouch of 'plate': the spawn action does nothing: no prefab file 'gone.scene'"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the play_sound action does nothing: cannot load the sound file 'sfx/gone.wav'"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the change_scene action does nothing: gone.scene: error: scene file not found"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the spawn action does nothing: it names no prefab file"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the play_sound action does nothing: it names no sound file"));
    try std.testing.expect(has(lines, "OnTouch of 'plate': the change_scene action does nothing: it names no scene file"));
}

const world_actions_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "goal",
    \\            .components = .{
    \\                .OnTouch = .{ .rules = .{ .{ .on = .enter, .other_has = "", .actions = .{ .{ .spawn = .{ .target = .other, .entity = null, .prefab = "puff.scene", .offset = .{ 0, -16, 0 } } }, .{ .play_sound = .{ .target = .entity, .entity = 2, .sound = "sfx/level.wav", .volume_db = -6, .pitch = 1, .bus = .sfx, .positional = true, .min_distance = 64, .max_distance = null, .rolloff = .linear } }, .{ .change_scene = .{ .scene = "two.scene" } } } } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "bell",
    \\            .components = .{},
    \\        },
    \\    },
    \\}
    \\
;

test "behaviour: a scene with a spawn, a play_sound and a change_scene action is saved as it was read, and its entity reference reaches the entity" {
    var h = try app.Harness(Stage).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = world_actions_scene } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const loaded = h.ctx.scenes.first().?;
    const actions = h.ctx.world.get(behaviour.OnTouch, loaded.find(1).?).?.rules.slice()[0].actions.slice();
    try std.testing.expectEqual(behaviour.Target.other, actions[0].spawn.target);
    try std.testing.expectEqual(@as(f32, -16), actions[0].spawn.offset.y);
    try std.testing.expect(actions[1].play_sound.entity.eql(loaded.find(2).?));
    try std.testing.expectEqualStrings("two.scene", actions[2].change_scene.scene);
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expectEqualStrings(world_actions_scene, saved);
}

const Act = enum { use, jump };

const steps_sheet = ".{ .version = 1, .texture = \"art/plate.png\", .fps = 12, .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 2 }, .clips = .{ " ++
    ".{ .name = \"walk\", .row = 0, .mode = .once, .events = .{ .{ .frame = 1, .name = \"step\" }, .{ .frame = 2, .name = \"lift\" } } }, .{ .name = \"run\", .row = 1, .events = .{ .{ .frame = 0, .name = \"step\" } } } } }";

const swing = ".{ .version = 1, .duration = 0.5, .tracks = .{ .{ .component = \"Door\", .field = \"height\", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 0.5, .value = .{ .float = 10 } } } } }, " ++
    ".events = .{ .{ .t = 0.1, .name = \"creak\" }, .{ .t = 0.3, .name = \"half\" } } }";

const Wake = enum(u32) { respawn, blink };

const Heard = struct {
    respawn: u32 = 0,
    blink: u32 = 0,

    fn hear(heard: ecs.ResMut(Heard), in: ecs.EventReader(timer.Fired)) void {
        for (in.read()) |f| switch (@as(Wake, @fromBackingInt(@intCast(f.tag)))) {
            .respawn => heard.get().respawn += 1,
            .blink => heard.get().blink += 1,
        };
    }
};

const Triggers = struct {
    pub const components = .{ physics2d.Layers(Layer).Collider2D, Player, Puff, Door };

    controls: input.ActionMap(Act) = .{},

    pub fn install(ctx: *app.Ctx) void {
        var touch = physics2d.Layers(Layer).Matrix.none();
        touch.collide(.mover, .seed);
        physics2d.install(ctx.world, .{ .layers = touch, .gravity = math.v2(0, 0) });
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        behaviour.install(ctx.world, .{ .prefabs = ctx.prefabs });
        ctx.world.insertResource(Heard{});
        ctx.world.addSystemIn(.update, .game, "hear", Heard.hear);
    }

    const puff = ".{ .spawn = .{ .prefab = \"puff.scene\" } }";

    fn start(comptime entities: []const u8) !app.Harness(Triggers) {
        return app.Harness(Triggers).init(std.testing.allocator, .{
            .name = "behaviour-test",
            .files = &.{
                .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\", .actions = .{ .use = .{ .{ .key = .E } }, .jump = .{ .{ .key = .SPACE } } } }" },
                .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{\n" ++ entities ++ "} }" },
                .{ .path = "puff.scene", .bytes = ".{ .version = 1, .components = .{ .Transform2D = .{}, .Puff = .{} } }" },
                .{ .path = "bud.scene", .bytes = ".{ .version = 1, .components = .{ .Transform2D = .{}, .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .spawn = .{ .prefab = \"puff.scene\", .offset = .{ 0, 50, 0 } } } } } } } } }" },
                .{ .path = "anim/steps.anim2d", .bytes = steps_sheet },
                .{ .path = "anim/swing.timeline", .bytes = swing },
            },
            .assets = false,
            .audio = false,
        });
    }

    fn puffsAt(h: *app.Harness(Triggers), x: f32) usize {
        var n: usize = 0;
        var it = h.ctx.world.query(.{ transform.Transform2D, ecs.With(Puff) }).chunks();
        while (it.next()) |ch| for (ch.slice(transform.Transform2D)) |t| {
            if (@abs(t.pos.x - x) < 10) n += 1;
        };
        return n;
    }
};

test "behaviour: a pressed input action runs its rule once and a held one does not run it again; a second press runs it again, a second rule of the entity runs only on its own action, and a rule that names an action the game lacks or the other entity is reported once" {
    var h = try Triggers.start("    .{ .id = 1, .name = \"lever\", .components = .{ .Transform2D = .{}, .OnAction = .{ .rules = .{ " ++
        ".{ .action = \"use\", .actions = .{ " ++ Triggers.puff ++ " } }, " ++
        ".{ .action = \"jump\", .actions = .{ .{ .spawn = .{ .prefab = \"puff.scene\", .offset = .{ 200, 0, 0 } } } } }, " ++
        ".{ .action = \"fly\", .actions = .{ " ++ Triggers.puff ++ " } }, " ++
        ".{ .action = \"jump\", .actions = .{ .{ .spawn = .{ .target = .other, .prefab = \"puff.scene\" } } } } } } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    h.tick(5);
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
    try h.press(.{ .action = .{ .controls = .use } });
    h.tick(1);
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 0));
    h.tick(30);
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 0));
    try h.release(.{ .action = .{ .controls = .use } });
    h.tick(5);
    try h.tap(.{ .target = .{ .action = .{ .controls = .use } } });
    h.tick(5);
    try std.testing.expectEqual(@as(usize, 2), Triggers.puffsAt(&h, 0));
    try std.testing.expectEqual(@as(usize, 2), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expectEqual(@as(usize, 1), report.of(w).total);
    try std.testing.expectEqualStrings("OnAction: the game has no input action 'fly', so the rules that name it never run", h.ctx.lastReport().?);
    try h.tap(.{ .target = .{ .action = .{ .controls = .jump } } });
    h.tick(5);
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 200));
    try std.testing.expectEqual(@as(usize, 2), Triggers.puffsAt(&h, 0));
    try std.testing.expectEqual(@as(usize, 3), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expectEqual(@as(usize, 2), report.of(w).total);
    try std.testing.expectEqualStrings("OnAction of 'lever': the spawn action does nothing: the rule has no other entity", h.ctx.lastReport().?);
}

test "behaviour: an input action rule with touching runs only while an entity with its component touches the rule's entity, once per press, and that entity is the other of its actions" {
    var h = try Triggers.start("    .{ .id = 1, .components = .{ .Transform2D = .{ .pos = .{ 100, 0 } }, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .circle = 10 }, .layer = .seed, .is_trigger = true }, " ++
        ".OnAction = .{ .rules = .{ .{ .action = \"use\", .touching = true, .other_has = \"Player\", .actions = .{ .{ .spawn = .{ .target = .other, .prefab = \"puff.scene\", .offset = .{ 0, 300, 0 } } } } } } } } },\n" ++
        "    .{ .id = 2, .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .kinematic, .velocity = .{ 60, 0 } }, .Collider2D = .{ .shape = .{ .circle = 10 }, .layer = .mover }, .Player = .{} } },\n" ++
        "    .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 100, 0 } }, .Body2D = .{ .kind = .kinematic }, .Collider2D = .{ .shape = .{ .circle = 10 }, .layer = .mover } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    const player = h.ctx.scenes.first().?.find(2).?;
    h.tick(20);
    try h.tap(.{ .target = .{ .action = .{ .controls = .use } } });
    h.tick(5);
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
    h.tick(75);
    const x = w.get(transform.Transform2D, player).?.pos.x;
    try std.testing.expect(x > 90 and x < 115);
    try h.press(.{ .action = .{ .controls = .use } });
    h.tick(5);
    try h.release(.{ .action = .{ .controls = .use } });
    try std.testing.expectEqual(@as(usize, 1), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, x));
    h.tick(100);
    try h.tap(.{ .target = .{ .action = .{ .controls = .use } } });
    h.tick(5);
    try std.testing.expectEqual(@as(usize, 1), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
}

test "behaviour: two event rules on a sprite animator each run once on their own frame event, and a timeline event runs its rule once; the other events run nothing, a rule on an entity that sends none does not run, and a rule with no event is reported once" {
    var h = try Triggers.start("    .{ .id = 1, .components = .{ .Transform2D = .{}, .Sprite2D = .{ .texture = \"art/plate.png\" }, .SpriteAnimator2D = .{ .sheet = \"anim/steps.anim2d\", .clip = \"walk\" }, " ++
        ".OnAnimEvent = .{ .rules = .{ .{ .event = \"step\", .actions = .{ " ++ Triggers.puff ++ " } }, .{ .event = \"lift\", .actions = .{ .{ .spawn = .{ .prefab = \"puff.scene\", .offset = .{ 100, 0, 0 } } } } } } } } },\n" ++
        "    .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 400, 0 } }, .Door = .{}, .TimelinePlayer = .{ .asset = \"anim/swing.timeline\" }, " ++
        ".OnAnimEvent = .{ .rules = .{ .{ .event = \"half\", .actions = .{ " ++ Triggers.puff ++ ", .{ .set = .{ .path = \"Door.open\", .to = .{ .bool = true } } } } } } } } },\n" ++
        "    .{ .id = 3, .name = \"idle\", .components = .{ .Transform2D = .{ .pos = .{ 600, 0 } }, .OnAnimEvent = .{ .rules = .{ .{ .event = \"step\", .actions = .{ " ++ Triggers.puff ++ " } }, .{ .actions = .{ " ++ Triggers.puff ++ " } } } } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    const door = w.get(Door, h.ctx.scenes.first().?.find(2).?).?;
    h.tick(3);
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expect(!door.open);
    h.tick(5);
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 0));
    try std.testing.expectEqual(@as(usize, 0), Triggers.puffsAt(&h, 100));
    h.tick(5);
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 100));
    try std.testing.expectEqual(@as(usize, 0), Triggers.puffsAt(&h, 400));
    h.tick(12);
    try std.testing.expect(door.open);
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 400));
    h.tick(60);
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 0));
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 100));
    try std.testing.expectEqual(@as(usize, 1), Triggers.puffsAt(&h, 400));
    try std.testing.expectEqual(@as(usize, 3), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expectEqual(@as(usize, 1), report.of(w).total);
    try std.testing.expectEqualStrings("OnAnimEvent of 'idle': a rule names no event, so it never runs", h.ctx.lastReport().?);
}

const triggers_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "door",
    \\            .components = .{
    \\                .OnAction = .{ .rules = .{ .{ .action = "use", .touching = true, .other_has = "Player", .actions = .{ .{ .play_timeline = .{ .target = .self, .entity = null } } } }, .{ .action = "jump", .touching = false, .other_has = "", .actions = .{} } } },
    \\                .OnAnimEvent = .{ .rules = .{ .{ .event = "half", .actions = .{ .{ .destroy = .{ .target = .entity, .entity = 2 } } } } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "bolt",
    \\            .components = .{},
    \\        },
    \\    },
    \\}
    \\
;

test "behaviour: a scene with input action rules and an animation event rule is saved as it was read, and its entity reference reaches the entity" {
    var h = try app.Harness(Triggers).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = triggers_scene } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const loaded = h.ctx.scenes.first().?;
    const rules = h.ctx.world.get(behaviour.OnAction, loaded.find(1).?).?.rules.slice();
    try std.testing.expectEqual(@as(usize, 2), rules.len);
    try std.testing.expectEqualStrings("use", rules[0].action);
    try std.testing.expect(rules[0].touching and !rules[1].touching);
    try std.testing.expect(h.ctx.world.get(behaviour.OnAnimEvent, loaded.find(1).?).?.rules.slice()[0].actions.slice()[0].destroy.entity.eql(loaded.find(2).?));
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expectEqualStrings(triggers_scene, saved);
}

test "behaviour: a timer rule runs on the tick its wait ends and a repeating one the times it names; a scene reload keeps the waits; in a pause a scaled rule waits and an unscaled one runs; the rules stop with their entity; a game system that switches on the tag of timer.Fired hears its own timer and none of the rules'" {
    var h = try Triggers.start("    .{ .id = 1, .components = .{ .Transform2D = .{}, .OnTimer = .{ .rules = .{ " ++
        ".{ .seconds = 0.5, .actions = .{ " ++ Triggers.puff ++ " } }, " ++
        ".{ .seconds = 0.25, .times = 3, .actions = .{ .{ .spawn = .{ .prefab = \"puff.scene\", .offset = .{ 100, 0, 0 } } } } }, " ++
        ".{ .seconds = 0.25, .times = 0, .clock = .unscaled, .actions = .{ .{ .spawn = .{ .prefab = \"puff.scene\", .offset = .{ 200, 0, 0 } } } } }, " ++
        ".{ .seconds = 0.25, .times = 0, .actions = .{ .{ .spawn = .{ .prefab = \"puff.scene\", .offset = .{ 300, 0, 0 } } } } } } } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    _ = w.resource(timer.Timers).?.after(.{ .seconds = 0.25, .tag = @backingInt(Wake.respawn) });
    h.tick(14);
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
    h.tick(1);
    try std.testing.expectEqual([4]usize{ 0, 1, 1, 1 }, [4]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100), Triggers.puffsAt(&h, 200), Triggers.puffsAt(&h, 300) });
    h.tick(5);
    try scene.reload(w, h.ctx.prefabs, h.ctx.scenes.first().?, "main.scene", .{});
    h.tick(9);
    try std.testing.expectEqual([4]usize{ 0, 1, 1, 1 }, [4]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100), Triggers.puffsAt(&h, 200), Triggers.puffsAt(&h, 300) });
    h.tick(1);
    try std.testing.expectEqual([4]usize{ 1, 2, 2, 2 }, [4]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100), Triggers.puffsAt(&h, 200), Triggers.puffsAt(&h, 300) });
    h.tick(15);
    try std.testing.expectEqual([4]usize{ 1, 3, 3, 3 }, [4]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100), Triggers.puffsAt(&h, 200), Triggers.puffsAt(&h, 300) });

    w.pause(&.{ .game, .anim, .physics });
    h.tick(30);
    try std.testing.expectEqual([4]usize{ 1, 3, 5, 3 }, [4]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100), Triggers.puffsAt(&h, 200), Triggers.puffsAt(&h, 300) });
    w.unpause();
    h.tick(14);
    try std.testing.expectEqual(@as(usize, 3), Triggers.puffsAt(&h, 300));
    h.tick(1);
    try std.testing.expectEqual([4]usize{ 1, 3, 6, 4 }, [4]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100), Triggers.puffsAt(&h, 200), Triggers.puffsAt(&h, 300) });

    w.destroy(h.ctx.scenes.first().?.find(1).?);
    h.tick(60);
    try std.testing.expectEqual(@as(usize, 14), w.query(.{ecs.With(Puff)}).count());
    try std.testing.expectEqual(Heard{ .respawn = 1 }, w.resource(Heard).?.*);
    try std.testing.expectEqual(@as(usize, 0), w.query(.{timer.Timer}).count());
    try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
}

test "behaviour: a start rule runs once in the first tick of a loaded scene and once for each prefab a rule spawns, not again on a scene reload, and again when the scene is loaded anew" {
    var h = try Triggers.start("    .{ .id = 1, .components = .{ .Transform2D = .{}, .OnStart = .{ .rules = .{ .{ .actions = .{ " ++ Triggers.puff ++ " } }, .{ .actions = .{ .{ .spawn = .{ .prefab = \"puff.scene\", .offset = .{ 100, 0, 0 } } } } } } } } },\n" ++
        "    .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 400, 0 } }, .OnTimer = .{ .rules = .{ .{ .seconds = 0.1, .times = 2, .actions = .{ .{ .spawn = .{ .prefab = \"bud.scene\" } } } } } } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
    h.tick(1);
    try std.testing.expectEqual([2]usize{ 1, 1 }, [2]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100) });
    h.tick(59);
    try std.testing.expectEqual(@as(usize, 2), w.query(.{behaviour.OnStart}).count() - 1);
    try std.testing.expectEqual([3]usize{ 1, 1, 2 }, [3]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100), Triggers.puffsAt(&h, 400) });
    try scene.reload(w, h.ctx.prefabs, h.ctx.scenes.first().?, "main.scene", .{});
    h.tick(30);
    try std.testing.expectEqual([3]usize{ 1, 1, 2 }, [3]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100), Triggers.puffsAt(&h, 400) });
    try std.testing.expectEqual(@as(usize, 4), w.query(.{ecs.With(Puff)}).count());

    _ = try h.ctx.scenes.change("main.scene", .{});
    try std.testing.expectEqual(@as(usize, 0), w.query(.{ecs.With(Puff)}).count());
    h.tick(1);
    try std.testing.expectEqual([2]usize{ 1, 1 }, [2]usize{ Triggers.puffsAt(&h, 0), Triggers.puffsAt(&h, 100) });
    try std.testing.expectEqual(@as(usize, 0), report.of(w).total);
}

const time_rules_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "spawner",
    \\            .components = .{
    \\                .OnTouch = .{ .rules = .{ .{ .on = .exit, .other_has = "Player", .actions = .{ .{ .destroy = .{ .target = .other, .entity = null } } } } } },
    \\                .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .destroy = .{ .target = .entity, .entity = 2 } } } } } },
    \\                .OnTimer = .{ .rules = .{ .{ .seconds = 0.5, .times = 0, .clock = .unscaled, .actions = .{} }, .{ .seconds = 2, .times = 1, .clock = .scaled, .actions = .{ .{ .destroy = .{ .target = .self, .entity = null } } } } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "bolt",
    \\            .components = .{},
    \\        },
    \\    },
    \\}
    \\
;

test "behaviour: a scene with an exit rule, a start rule and timer rules is saved as it was read; saved while it runs it holds that the start rule ran and how often each timer rule did" {
    var h = try app.Harness(Triggers).init(std.testing.allocator, .{
        .name = "behaviour-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = time_rules_scene } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    const loaded = h.ctx.scenes.first().?;
    const rules = h.ctx.world.get(behaviour.OnTimer, loaded.find(1).?).?.rules.slice();
    try std.testing.expectEqual(@as(usize, 2), rules.len);
    try std.testing.expectEqual(timer.Clock.unscaled, rules[0].clock);
    try std.testing.expectEqual(behaviour.OnTouch.On.exit, h.ctx.world.get(behaviour.OnTouch, loaded.find(1).?).?.rules.slice()[0].on);
    {
        const saved = try h.saveScene(std.testing.allocator);
        defer std.testing.allocator.free(saved);
        try std.testing.expectEqualStrings(time_rules_scene, saved);
    }
    h.tick(30);
    try std.testing.expect(!h.ctx.world.isAlive(loaded.find(2).?));
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".ran = true") != null);
    try std.testing.expect(std.mem.find(u8, saved, ".timers = .{ 1, 2, 0, 0 }, .runs = .{ 1, 0, 0, 0 }") != null);
}
