const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;
const timer = e.timer;
const Transform2D = e.transform.Transform2D;

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
    .{
        .path = "scenes/main.scene",
        .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "boat", .components = .{ .Transform2D = .{}, .Drift = .{} } },
        \\} }
        ,
    },
};

// ANCHOR: time
pub const Drift = struct { speed: f32 = 60 };

fn drift(q: ecs.Query(.{ *Transform2D, Drift }), time: ecs.Res(ecs.Time)) void {
    q.eachCtx(time.get().dt, struct {
        fn f(dt: f32, t: *Transform2D, d: Drift) void {
            t.pos.x += d.speed * dt;
        }
    }.f);
}
// ANCHOR_END: time

// ANCHOR: game
const Wave = enum(u32) { spawn = 1, blink = 2 };

pub const Game = struct {
    pub const components = .{Drift};

    gpa: std.mem.Allocator,
    waves: u32 = 0,
    blinks: u32 = 0,
    menu_open: bool = false,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        ctx.world.addSystem(.update, drift);
        ctx.world.addSystemIn(.update, .ui, "game.timers", onTimer);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .gpa = o.gpa };
        const timers = o.ctx.world.resource(timer.Timers).?;
        _ = timers.after(.{ .seconds = 2, .times = 0, .tag = @backingInt(Wave.spawn) });
        _ = timers.after(.{ .seconds = 0.5, .times = 0, .clock = .unscaled, .tag = @backingInt(Wave.blink) });
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    fn onTimer(in: ecs.EventReader(timer.Fired), game: ecs.ResMut(Game)) void {
        for (in.read()) |f| switch (@as(Wave, @fromBackingInt(@intCast(f.tag)))) {
            .spawn => game.get().waves += 1,
            .blink => game.get().blinks += 1,
        };
    }

    pub fn openMenu(g: *Game, ctx: *e.app.Ctx) void {
        g.menu_open = true;
        ctx.world.pause(&.{ .game, .anim, .physics, .nav, .steering });
    }

    pub fn closeMenu(g: *Game, ctx: *e.app.Ctx) void {
        g.menu_open = false;
        ctx.world.unpause();
    }
};
// ANCHOR_END: game

pub const options: e.app.Options = .{
    .name = "time-doc",
    .files = &files,
    .assets = false,
    .audio = false,
};

fn boatX(h: *e.app.Harness(Game)) f32 {
    return h.ctx.world.get(Transform2D, h.ctx.scenes.first().?.find(1).?).?.pos.x;
}

test "time: a system moves by the scaled time of the tick, and repeating timers fire on scaled and on unscaled time" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.tick(60);
    try std.testing.expectApproxEqAbs(@as(f32, 60), boatX(&h), 1e-3);
    h.tick(60);
    try std.testing.expectEqual(@as(u32, 1), h.game.waves);
    try std.testing.expectEqual(@as(u32, 4), h.game.blinks);
}

test "time: the menu pauses the boat and the scaled timer, and the unscaled timer keeps blinking" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.tick(60);
    h.game.openMenu(h.ctx);
    h.tick(120);
    try std.testing.expectApproxEqAbs(@as(f32, 60), boatX(&h), 1e-3);
    try std.testing.expectEqual(@as(u32, 0), h.game.waves);
    try std.testing.expectEqual(@as(u32, 6), h.game.blinks);
    h.game.closeMenu(h.ctx);
    h.tick(60);
    try std.testing.expectApproxEqAbs(@as(f32, 120), boatX(&h), 1e-3);
    try std.testing.expectEqual(@as(u32, 1), h.game.waves);
}
