const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const anim = e.anim;
const Sprite2D = e.sprite2d.Sprite2D;

// ANCHOR: install
const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
    }
};
// ANCHOR_END: install

// ANCHOR: play
fn hit(world: *e.ecs.World, hero: e.ecs.Entity) void {
    world.get(anim.SpriteAnimator2D, hero).?.play("hit");
}
// ANCHOR_END: play

const options: e.app.Options = .{
    .name = "sprite-animation-doc",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
        .{ .path = "scenes/main.scene", .bytes = @embedFile("sprite_animation.scene") },
        .{ .path = "anim/hero.anim2d", .bytes = @embedFile("sprite_animation.anim2d") },
    },
    .assets = false,
    .audio = false,
};

const AnimEvents = e.ecs.Events(anim.Event);

fn count(events: []const anim.Event, kind: anim.EventKind, name: []const u8) u32 {
    var n: u32 = 0;
    for (events) |ev| {
        if (ev.kind == kind and std.mem.eql(u8, ev.name, name)) n += 1;
    }
    return n;
}

test "sprite animation: 12 fps at 60 Hz changes frame every 5 ticks, plays the left variant flipped, and a variant change keeps the time" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const hero = h.ctx.scenes.first().?.find(2).?;
    var cursor: AnimEvents.Cursor = .{};
    var steps: u32 = 0;
    h.tick(1);
    const sp = w.get(Sprite2D, hero).?;
    try std.testing.expectEqual(@as(f32, 0), sp.region.pos.x);
    try std.testing.expectEqual(@as(f32, 16), sp.region.size.x);
    try std.testing.expect(sp.flip_x);
    w.get(anim.SpriteAnimator2D, hero).?.variant = "";
    for (0..3) |_| {
        h.tick(1);
        const evs = w.resource(AnimEvents).?.read(&cursor);
        steps += count(evs, .sprite_frame_event, "step");
    }
    try std.testing.expectEqual(@as(f32, 0), w.get(Sprite2D, hero).?.region.pos.x);
    try std.testing.expect(!w.get(Sprite2D, hero).?.flip_x);
    try std.testing.expectEqual(@as(u32, 0), steps);
    h.tick(1);
    const evs = w.resource(AnimEvents).?.read(&cursor);
    steps += count(evs, .sprite_frame_event, "step");
    try std.testing.expectEqual(@as(f32, 16), w.get(Sprite2D, hero).?.region.pos.x);
    try std.testing.expectEqual(@as(u32, 1), steps);
}

test "sprite animation: a once clip raises its event and sprite_clip_done, then stops on its last frame" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const hero = h.ctx.scenes.first().?.find(2).?;
    h.tick(1);
    hit(w, hero);
    var cursor: AnimEvents.Cursor = .{};
    var impacts: u32 = 0;
    var done: u32 = 0;
    for (0..30) |_| {
        h.tick(1);
        const evs = w.resource(AnimEvents).?.read(&cursor);
        impacts += count(evs, .sprite_frame_event, "impact");
        done += count(evs, .sprite_clip_done, "hit");
    }
    try std.testing.expectEqual(@as(u32, 1), impacts);
    try std.testing.expectEqual(@as(u32, 1), done);
    const a = w.get(anim.SpriteAnimator2D, hero).?;
    try std.testing.expect(!a.playing);
    try std.testing.expectEqual(@as(f32, 32), w.get(Sprite2D, hero).?.region.pos.x);
    try std.testing.expectEqual(@as(f32, 16), w.get(Sprite2D, hero).?.region.pos.y);
}

test "sprite animation: loadSheet checks a sheet and reports a missing one" {
    e.log.expectErr(.{});
    defer _ = e.log.endExpectedErr();
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const an = h.ctx.world.resource(anim.Anim).?;
    _ = try an.loadSheet("anim/hero.anim2d");
    try std.testing.expectError(error.FileNotFound, an.loadSheet("anim/none.anim2d"));
}
