const e = @import("enginex");
const std = @import("std");

const Transform2D = e.transform.Transform2D;

const files = [_]e.scene.EmbeddedFile{.{
    .path = "scenes/main.scene",
    .bytes =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .name = "crate", .components = .{ .Transform2D = .{}, .Mover = .{} } },
    \\} }
    ,
}};

// ANCHOR: game
pub const Mover = struct { speed: f32 = 120 };

pub const Game = struct {
    pub const components = .{Mover};
    pub const Flags = struct { fast: bool = false };

    gpa: std.mem.Allocator,
    speed_scale: f32,
    ticks: u32 = 0,

    pub fn install(ctx: *e.app.Ctx, _: Flags) void {
        e.installDefaults(ctx.world);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .gpa = o.gpa, .speed_scale = if (o.flags.fast) 2 else 1 };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.ticks += 1;
        var it = ctx.world.query(.{ *Transform2D, Mover }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(Mover)) |*t, mv| t.pos.x += mv.speed * g.speed_scale * dt;
        }
    }

    pub fn render(_: *Game, _: *e.app.Ctx, _: f32) void {}
};

pub const options: e.app.Options = .{
    .name = "my_game",
    .scene = "scenes/main.scene",
    .files = &files,
    .assets = false,
    .audio = false,
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, options);
}
// ANCHOR_END: game

test "app loop: the game ticks at 60 Hz and moves its crate" {
    _ = &main;
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.tick(60);
    try std.testing.expectEqual(@as(u32, 60), h.game.ticks);
    var q = h.ctx.world.query(.{ Transform2D, Mover }).chunks();
    const ch = q.next().?;
    try std.testing.expectApproxEqAbs(@as(f32, 120), ch.slice(Transform2D)[0].pos.x, 0.01);
    try std.testing.expectEqual(@as(f64, 1.0 / 60.0), e.app.tick_seconds);
}

test "app loop: a game flag reaches create" {
    var h = try e.app.Harness(Game).initFlags(std.testing.allocator, options, 0, .{ .fast = true });
    defer h.deinit();
    try std.testing.expectEqual(@as(f32, 2), h.game.speed_scale);
}
