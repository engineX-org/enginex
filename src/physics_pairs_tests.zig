//! The enter and exit events of a pair whose body is built again or destroyed, for the 2D and the 3D
//! physics, through a game run by the harness: its event queue and its script hooks.
const app = @import("app.zig");
const ecs = @import("ecs/ecs.zig");
const math = @import("math.zig");
const physics2d = @import("physics2d/physics2d.zig");
const profile = @import("profile.zig");
const std = @import("std");
const physics3d = if (profile.has3d) @import("physics3d/physics3d.zig") else struct {};

const Layer = enum { solid, zone };

const HookCounts = struct {
    trigger_enter: u32 = 0,
    trigger_exit: u32 = 0,
    collision_enter: u32 = 0,
    collision_exit: u32 = 0,

    pub fn onTriggerEnter(self: *HookCounts, _: ecs.GameObject) void {
        self.trigger_enter += 1;
    }
    pub fn onTriggerExit(self: *HookCounts, _: ecs.GameObject) void {
        self.trigger_exit += 1;
    }
    pub fn onCollisionEnter(self: *HookCounts, _: ecs.GameObject) void {
        self.collision_enter += 1;
    }
    pub fn onCollisionExit(self: *HookCounts, _: ecs.GameObject) void {
        self.collision_exit += 1;
    }
};

const Kind = enum { static, kinematic, dynamic };

pub fn Pairs(comptime dim: enum { @"2d", @"3d" }) type {
    return struct {
        const is2d = dim == .@"2d";
        const P = if (is2d) physics2d else physics3d;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        const Body = if (is2d) physics2d.Body2D else physics3d.Body3D;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        const Transform = if (is2d) physics2d.Transform2D else physics3d.Transform3D;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        const Collider = if (is2d) physics2d.Layers(Layer).Collider2D else physics3d.Layers(Layer).Collider3D;
        const unit: f32 = if (is2d) 32 else 1;
        const gravity_sign_y: f32 = if (is2d) 1 else -1;

        const Game = struct {
            pub const components = .{ Collider, HookCounts };

            pub fn install(ctx: *app.Ctx) void {
                var mx = physics2d.Layers(Layer).Matrix.none();
                mx.collide(.solid, .solid);
                mx.collide(.solid, .zone);
                if (is2d) {
                    physics2d.install(ctx.world, .{ .layers = mx, .gravity = math.v2(0, 10 * unit) });
                } else {
                    physics3d.install(ctx.world, .{ .layers = mx, .gravity = physics3d.Vec3{ .y = -10 }, .workers = 1 });
                }
            }
        };

        fn start() !app.Harness(Game) {
            return app.Harness(Game).init(std.testing.allocator, .{
                .name = "physics-pairs-test",
                .files = &.{
                    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
                    .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{} }" },
                },
                .assets = false,
                .audio = false,
            });
        }

        fn shape(half: f32) @FieldType(Collider, "shape") {
            const h = half * unit;
            return if (is2d) .{ .box = .{ .x = h, .y = h } } else .{ .box = .{ .x = h, .y = h, .z = h } };
        }

        fn offset(dx: f32) @FieldType(Collider, "offset") {
            return .{ .x = dx * unit };
        }

        fn spawn(w: *ecs.World, o: struct { kind: Kind, x: f32 = 0, y: f32 = 0, half: f32, trigger: bool = false }) ecs.Entity {
            const at: @FieldType(Transform, "pos") = .{ .x = o.x * unit, .y = o.y * unit * gravity_sign_y };
            return w.spawn(.{
                Transform{ .pos = at },
                Body{ .kind = switch (o.kind) {
                    .static => .static,
                    .kinematic => .kinematic,
                    .dynamic => .dynamic,
                }, .can_sleep = false },
                Collider{ .shape = shape(o.half), .layer = if (o.trigger) .zone else .solid, .is_trigger = o.trigger },
                HookCounts{},
            });
        }

        fn resizeAndRebuild(o: struct { w: *ecs.World, e: ecs.Entity, half: f32, dx: f32 = 0 }) void {
            const c = o.w.get(Collider, o.e).?;
            c.shape = shape(o.half);
            c.offset = offset(o.dx);
            o.w.get(Body, o.e).?.rebuild = true;
        }

        const Seen = struct { enter: u32 = 0, exit: u32 = 0 };
        const Pair = struct { trigger: bool, a: ecs.Entity, b: ecs.Entity };

        const Log = struct {
            cursor: ecs.Events(P.Event).Cursor = .{},
            seen: std.ArrayList(P.Event) = .empty,

            fn deinit(l: *Log) void {
                l.seen.deinit(std.testing.allocator);
            }

            fn run(l: *Log, h: *app.Harness(Game), n: u32) !void {
                for (0..n) |_| {
                    h.tick(1);
                    try l.seen.appendSlice(std.testing.allocator, h.ctx.world.resource(ecs.Events(P.Event)).?.read(&l.cursor));
                }
            }

            fn take(l: *Log, o: Pair) Seen {
                var seen: Seen = .{};
                for (l.seen.items) |ev| {
                    const pair = (ev.a.eql(o.a) and ev.b.eql(o.b)) or (!o.trigger and ev.a.eql(o.b) and ev.b.eql(o.a));
                    if (!pair) continue;
                    switch (ev.kind) {
                        .trigger_enter => if (o.trigger) {
                            seen.enter += 1;
                        },
                        .trigger_exit => if (o.trigger) {
                            seen.exit += 1;
                        },
                        .collision_enter => if (!o.trigger) {
                            seen.enter += 1;
                        },
                        .collision_exit => if (!o.trigger) {
                            seen.exit += 1;
                        },
                    }
                }
                l.seen.clearRetainingCapacity();
                return seen;
            }
        };

        fn expectHooks(o: struct { w: *ecs.World, e: ecs.Entity, trigger: bool, enter: u32, exit: u32 }) !void {
            const r = o.w.get(HookCounts, o.e).?;
            try std.testing.expectEqual(o.enter, if (o.trigger) r.trigger_enter else r.collision_enter);
            try std.testing.expectEqual(o.exit, if (o.trigger) r.trigger_exit else r.collision_exit);
        }

        pub fn rebuiltTrigger() !void {
            var h = try start();
            defer h.deinit();
            const w = h.ctx.world;
            const zone = spawn(w, .{ .kind = .static, .half = 1, .trigger = true });
            const body = spawn(w, .{ .kind = .kinematic, .half = 0.25 });
            var log: Log = .{};
            defer log.deinit();
            const pair: Pair = .{ .trigger = true, .a = zone, .b = body };

            try log.run(&h, 3);
            try std.testing.expectEqual(Seen{ .enter = 1 }, log.take(pair));
            try expectHooks(.{ .w = w, .e = zone, .trigger = true, .enter = 1, .exit = 0 });
            try expectHooks(.{ .w = w, .e = body, .trigger = true, .enter = 1, .exit = 0 });

            resizeAndRebuild(.{ .w = w, .e = zone, .half = 2 });
            try log.run(&h, 5);
            try std.testing.expectEqual(Seen{}, log.take(pair));
            try expectHooks(.{ .w = w, .e = zone, .trigger = true, .enter = 1, .exit = 0 });
            try expectHooks(.{ .w = w, .e = body, .trigger = true, .enter = 1, .exit = 0 });

            resizeAndRebuild(.{ .w = w, .e = zone, .half = 0.5, .dx = 3 });
            try log.run(&h, 1);
            try std.testing.expectEqual(Seen{ .exit = 1 }, log.take(pair));
            try expectHooks(.{ .w = w, .e = zone, .trigger = true, .enter = 1, .exit = 1 });
            try expectHooks(.{ .w = w, .e = body, .trigger = true, .enter = 1, .exit = 1 });
            try log.run(&h, 5);
            try std.testing.expectEqual(Seen{}, log.take(pair));
        }

        pub fn rebuiltVisitor() !void {
            var h = try start();
            defer h.deinit();
            const w = h.ctx.world;
            const zone = spawn(w, .{ .kind = .static, .half = 1, .trigger = true });
            const body = spawn(w, .{ .kind = .kinematic, .half = 0.25 });
            var log: Log = .{};
            defer log.deinit();
            const pair: Pair = .{ .trigger = true, .a = zone, .b = body };

            try log.run(&h, 3);
            try std.testing.expectEqual(Seen{ .enter = 1 }, log.take(pair));
            resizeAndRebuild(.{ .w = w, .e = body, .half = 0.5 });
            try log.run(&h, 5);
            try std.testing.expectEqual(Seen{}, log.take(pair));
            try expectHooks(.{ .w = w, .e = zone, .trigger = true, .enter = 1, .exit = 0 });

            resizeAndRebuild(.{ .w = w, .e = body, .half = 0.25, .dx = 3 });
            try log.run(&h, 1);
            try std.testing.expectEqual(Seen{ .exit = 1 }, log.take(pair));
            try expectHooks(.{ .w = w, .e = zone, .trigger = true, .enter = 1, .exit = 1 });
            try expectHooks(.{ .w = w, .e = body, .trigger = true, .enter = 1, .exit = 1 });
        }

        pub fn rebuiltContact() !void {
            var h = try start();
            defer h.deinit();
            const w = h.ctx.world;
            const floor = spawn(w, .{ .kind = .static, .y = 1, .half = 1 });
            const crate = spawn(w, .{ .kind = .dynamic, .y = -0.5, .half = 0.25 });
            var log: Log = .{};
            defer log.deinit();
            const pair: Pair = .{ .trigger = false, .a = floor, .b = crate };

            try log.run(&h, 60);
            try std.testing.expectEqual(Seen{ .enter = 1 }, log.take(pair));
            resizeAndRebuild(.{ .w = w, .e = crate, .half = 0.25 });
            try log.run(&h, 5);
            resizeAndRebuild(.{ .w = w, .e = floor, .half = 1 });
            try log.run(&h, 5);
            try std.testing.expectEqual(Seen{}, log.take(pair));
            try expectHooks(.{ .w = w, .e = floor, .trigger = false, .enter = 1, .exit = 0 });
            try expectHooks(.{ .w = w, .e = crate, .trigger = false, .enter = 1, .exit = 0 });

            resizeAndRebuild(.{ .w = w, .e = floor, .half = 1, .dx = 5 });
            try log.run(&h, 1);
            try std.testing.expectEqual(Seen{ .exit = 1 }, log.take(pair));
            try expectHooks(.{ .w = w, .e = floor, .trigger = false, .enter = 1, .exit = 1 });
            try expectHooks(.{ .w = w, .e = crate, .trigger = false, .enter = 1, .exit = 1 });
        }

        pub fn destroyed() !void {
            var h = try start();
            defer h.deinit();
            const w = h.ctx.world;
            const zone = spawn(w, .{ .kind = .static, .half = 1, .trigger = true });
            const visitor = spawn(w, .{ .kind = .kinematic, .half = 0.25 });
            const far_zone = spawn(w, .{ .kind = .static, .x = 10, .half = 1, .trigger = true });
            const far_visitor = spawn(w, .{ .kind = .kinematic, .x = 10, .half = 0.25 });
            const floor = spawn(w, .{ .kind = .static, .x = 20, .y = 1, .half = 1 });
            const crate = spawn(w, .{ .kind = .dynamic, .x = 20, .y = -0.5, .half = 0.25 });
            var log: Log = .{};
            defer log.deinit();
            try log.run(&h, 60);
            try std.testing.expectEqual(@as(usize, 3), log.seen.items.len);
            log.seen.clearRetainingCapacity();

            w.destroy(visitor);
            w.destroy(far_zone);
            w.destroy(crate);
            try log.run(&h, 1);
            try std.testing.expectEqual(@as(usize, 3), log.seen.items.len);
            var trigger_exits: u32 = 0;
            var collision_exits: u32 = 0;
            for (log.seen.items) |ev| switch (ev.kind) {
                .trigger_exit => {
                    trigger_exits += 1;
                    try std.testing.expect((ev.a.eql(zone) and ev.b.eql(visitor)) or (ev.a.eql(far_zone) and ev.b.eql(far_visitor)));
                },
                .collision_exit => {
                    collision_exits += 1;
                    try std.testing.expect(ev.a.eql(floor) or ev.b.eql(floor));
                },
                else => return error.TestUnexpectedResult,
            };
            try std.testing.expectEqual(@as(u32, 2), trigger_exits);
            try std.testing.expectEqual(@as(u32, 1), collision_exits);
            try expectHooks(.{ .w = w, .e = zone, .trigger = true, .enter = 1, .exit = 1 });
            try expectHooks(.{ .w = w, .e = far_visitor, .trigger = true, .enter = 1, .exit = 1 });
            try expectHooks(.{ .w = w, .e = floor, .trigger = false, .enter = 1, .exit = 1 });
            log.seen.clearRetainingCapacity();
            try log.run(&h, 5);
            try std.testing.expectEqual(@as(usize, 0), log.seen.items.len);
        }
    };
}

test "ecs: physics a trigger built again around a body inside it sends no second enter, and its exit in the tick it shrinks away from the body" {
    try Pairs(.@"2d").rebuiltTrigger();
}

test "ecs: physics a body built again inside a trigger sends no second enter, and its exit in the tick it is built outside" {
    try Pairs(.@"2d").rebuiltVisitor();
}

test "ecs: physics a crate or the floor it rests on built again sends no second collision enter, and the exit in the tick the floor is built away from the crate" {
    try Pairs(.@"2d").rebuiltContact();
}

test "ecs: physics a destroyed visitor, trigger or crate sends the exits of its pairs, and the entity that is left gets the hook" {
    try Pairs(.@"2d").destroyed();
}
