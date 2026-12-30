const e = @import("enginex");
const std = @import("std");

const Transform2D = e.transform.Transform2D;

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
    .{
        .path = "scenes/main.scene",
        .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "crate", .components = .{ .Transform2D = .{}, .Mover = .{} } },
        \\} }
        ,
    },
};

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

const arcade_files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/run.scene\" }" },
    .{
        .path = "scenes/run.scene",
        .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "runner", .components = .{ .Transform2D = .{}, .Runner = .{} } },
        \\    .{ .id = 2, .components = .{ .Transform2D = .{ .pos = .{ 10, 0 } }, .Coin = .{} } },
        \\    .{ .id = 3, .components = .{ .Transform2D = .{ .pos = .{ 20, 0 } }, .Coin = .{} } },
        \\    .{ .id = 4, .components = .{ .Transform2D = .{ .pos = .{ 30, 0 } }, .Coin = .{ .value = 2 } } },
        \\} }
        ,
    },
};

// ANCHOR: layout
pub const Runner = struct { speed: f32 = 600 };
pub const Coin = struct { value: u32 = 1 };
pub const Collected = struct { value: u32 };

pub const Arcade = struct {
    pub const components = .{ Runner, Coin };

    score: u32 = 0,
    goal: u32 = 4,
    rounds: u32 = 0,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        ctx.world.addEvents(Collected);
        ctx.world.addSystem(.update, run);
        ctx.world.addSystem(.update, collect);
        ctx.world.addSystem(.update, count);
    }

    pub fn tick(g: *Arcade, ctx: *e.app.Ctx, _: f32) void {
        if (g.score < g.goal) return;
        g.rounds += 1;
        g.score = 0;
        ctx.reloadScene();
    }

    fn run(q: e.ecs.Query(.{ *Transform2D, Runner }), time: e.ecs.Res(e.ecs.Time)) void {
        q.eachCtx(time.get().dt, struct {
            fn f(dt: f32, t: *Transform2D, r: Runner) void {
                t.pos.x += r.speed * dt;
            }
        }.f);
    }

    fn collect(
        runners: e.ecs.Query(.{ Transform2D, e.ecs.With(Runner) }),
        coins: e.ecs.Query(.{ Transform2D, Coin }),
        out: e.ecs.EventWriter(Collected),
        cmd: *e.ecs.Commands,
    ) void {
        var rs = runners.chunks();
        while (rs.next()) |rch| for (rch.slice(Transform2D)) |r| {
            var cs = coins.chunks();
            while (cs.next()) |cch| for (cch.entities(), cch.slice(Transform2D), cch.slice(Coin)) |ent, t, coin| {
                if (@abs(t.pos.x - r.pos.x) > 5) continue;
                out.send(.{ .value = coin.value });
                cmd.destroy(ent);
            };
        };
    }

    fn count(in: e.ecs.EventReader(Collected), game: e.ecs.ResMut(Arcade)) void {
        for (in.read()) |c| game.get().score += c.value;
    }
};
// ANCHOR_END: layout

pub const arcade_options: e.app.Options = .{
    .name = "arcade",
    .files = &arcade_files,
    .assets = false,
    .audio = false,
};

test "app loop: systems pick up the coins, the game counts them through an event and restarts the round at its goal" {
    var h = try e.app.Harness(Arcade).init(std.testing.allocator, arcade_options);
    defer h.deinit();
    h.tick(2);
    try std.testing.expectEqual(@as(u32, 2), h.game.score);
    h.tick(1);
    try std.testing.expectEqual(@as(u32, 4), h.game.score);
    try std.testing.expectEqual(@as(usize, 0), h.ctx.world.query(.{Coin}).count());
    h.tick(2);
    try std.testing.expectEqual(@as(u32, 1), h.game.rounds);
    try std.testing.expectEqual(@as(u32, 1), h.game.score);
    try std.testing.expectEqual(@as(usize, 2), h.ctx.world.query(.{Coin}).count());
}

// ANCHOR: report
const Door = struct { key: ?[]const u8 = null };

fn checkDoors(world: *e.ecs.World) void {
    var it = world.query(.{Door}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Door)) |ent, d| {
            if (d.key == null) e.report.add(world, "level: door {d} has no key", .{ent.index});
        }
    }
}
// ANCHOR_END: report

test "app loop: a report is a line in the world's reports, and a test reads the last one" {
    var world = try e.ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    const door = world.spawn(.{Door{}});
    _ = world.spawn(.{Door{ .key = "red" }});
    checkDoors(&world);
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&buf, "level: door {d} has no key", .{door.index}), e.report.last(&world).?);
    try std.testing.expectEqual(@as(usize, 1), e.report.of(&world).len());
}

// ANCHOR: time
fn timeMs(work: *const fn () void) f64 {
    e.clock.ensure();
    const t0 = e.sokol.time.now();
    work();
    return e.sokol.time.ms(e.sokol.time.since(t0));
}
// ANCHOR_END: time

// ANCHOR: png
fn writePng(out: *std.ArrayList(u8), gpa: std.mem.Allocator, w: c_int, h: c_int, rgba: []const u8) bool {
    const Sink = struct {
        list: *std.ArrayList(u8),
        gpa: std.mem.Allocator,
        failed: bool = false,

        fn write(ctx: ?*anyopaque, data: ?*anyopaque, size: c_int) callconv(.c) void {
            const s: *@This() = @ptrCast(@alignCast(ctx.?));
            const bytes: [*]const u8 = @ptrCast(data.?);
            s.list.appendSlice(s.gpa, bytes[0..@intCast(size)]) catch {
                s.failed = true;
            };
        }
    };
    var sink: Sink = .{ .list = out, .gpa = gpa };
    const ok = e.c.stbi_write_png_to_func(Sink.write, &sink, w, h, 4, rgba.ptr, w * 4);
    return ok != 0 and !sink.failed;
}
// ANCHOR_END: png

fn spin() void {
    var x: u64 = 0;
    for (0..1000) |i| x +%= i;
    std.mem.doNotOptimizeAway(x);
}

test "app loop: sokol_time measures outside a run once the clock is ensured" {
    try std.testing.expect(timeMs(spin) >= 0);
}

test "app loop: the C libraries write a PNG that stb_image reads back" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    const px: [24]u8 = @splat(255);
    try std.testing.expect(writePng(&out, std.testing.allocator, 2, 3, &px));
    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    try std.testing.expect(e.c.stbi_info_from_memory(out.items.ptr, @intCast(out.items.len), &w, &h, &comp) != 0);
    try std.testing.expectEqual(@as(c_int, 2), w);
    try std.testing.expectEqual(@as(c_int, 3), h);
}
