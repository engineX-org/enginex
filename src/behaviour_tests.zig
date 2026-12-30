const app = @import("app.zig");
const behaviour = @import("behaviour.zig");
const math = @import("math.zig");
const physics2d = @import("physics2d/physics2d.zig");
const profile = @import("profile.zig");
const report = @import("report.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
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
            const rule = ".{ .other_has = \"Player\", .actions = .{ .{ .destroy = .self } } }";
            var h = try start(comptime seed(1, 1, rule) ++ seed(2, 2, rule) ++ seed(3, 4, rule) ++ mover(4, 0, ", .Player = .{}") ++ entity(5, 4, ".layer = .mover }, .Body" ++ d ++ " = .{ .kind = .kinematic }"));
            defer h.deinit();
            h.tick(60);
            try std.testing.expect(!alive(&h, 1) and !alive(&h, 2));
            try std.testing.expect(alive(&h, 3) and alive(&h, 4) and alive(&h, 5));
            try std.testing.expectEqual(@as(usize, 0), report.of(h.ctx.world).total);
        }

        pub fn collision() !void {
            var h = try start(comptime entity(1, 1, ".layer = .seed }, .Body" ++ d ++ " = .{ .kind = .static }, .OnTouch = .{ .actions = .{ .{ .destroy = .other } } }") ++
                entity(2, 0, ".layer = .mover }, .Body" ++ d ++ " = .{ .velocity = " ++ vec(3) ++ " }"));
            defer h.deinit();
            h.tick(60);
            try std.testing.expect(alive(&h, 1) and !alive(&h, 2));
        }

        pub fn unknown() !void {
            const rule = ".{ .other_has = \"Plyer\", .actions = .{ .{ .destroy = .self } } }";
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
        entities = entities ++ comptime R.seed(i + 1, 1, std.fmt.comptimePrint(".{{ .other_has = \"Gone{d}\", .actions = .{{ .{{ .destroy = .self }} }} }}", .{i}));
    }
    var h = try R.start(entities);
    defer h.deinit();
    h.tick(10);
    try std.testing.expectEqual(@as(usize, 20), report.of(h.ctx.world).total);
}

const SceneGame = struct {
    pub const components = .{Player};
};

const seed_prefab = ".{ .version = 1, .components = .{ .OnTouch = .{ .other_has = \"Player\", .actions = .{ .{ .destroy = .self }, .{ .destroy = .other } } } } }";

const rules_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "seed",
    \\            .components = .{
    \\                .OnTouch = .{ .other_has = "Player", .actions = .{ .{ .destroy = .self } } },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "trap",
    \\            .prefab = "seed.scene",
    \\            .components = .{
    \\                .OnTouch = .{ .actions = .{ .{ .destroy = .self }, .{ .destroy = .self } } },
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
    try std.testing.expectEqualSlices(behaviour.Action, &.{ .{ .destroy = .self }, .{ .destroy = .self } }, trap.actions.slice());
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expectEqualStrings(rules_scene, saved);
}

test "behaviour: scene.nameOf gives the name a rule and a scene file use for a component type" {
    try std.testing.expectEqualStrings("Player", scene.nameOf(Player));
    try std.testing.expectEqualStrings("Collider2D", scene.nameOf(physics2d.Layers(Layer).Collider2D));
    try std.testing.expectEqualStrings("OnTouch", scene.nameOf(behaviour.OnTouch));
}
