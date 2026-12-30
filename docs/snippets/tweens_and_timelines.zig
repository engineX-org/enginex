const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const anim = e.anim;
const Transform3D = e.transform.Transform3D;

// ANCHOR: components
const Door = struct { open: bool = false, height: f32 = 0 };
const Fade = struct { alpha: f32 = 0 };
// ANCHOR_END: components

// ANCHOR: install
const Game = struct {
    pub const components = .{ Door, Fade };

    pub fn install(ctx: *e.app.Ctx) void {
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        ctx.world.insertResource(Seen{});
        ctx.world.addSystemIn(.update, .react, "doors.react", react);
    }
};
// ANCHOR_END: install

// ANCHOR: tween
fn raise(world: *e.ecs.World, door: e.ecs.Entity) !void {
    const an = world.resource(anim.Anim).?;
    var cmd = world.commands();
    try an.tween(.{ .cmd = &cmd, .target = door, .path = "Transform3D.pos.y", .to = .of(3.0), .seconds = 0.5, .ease = .out_quad, .tag = door_tag });
}
// ANCHOR_END: tween

const door_tag = 7;

// ANCHOR: set
fn drop(world: *e.ecs.World, door: e.ecs.Entity) !void {
    try world.resource(anim.Anim).?.set(.{ .target = door, .path = "Transform3D.pos.y", .to = .of(0) });
}
// ANCHOR_END: set

// ANCHOR: sequence
fn raiseAndTurn(world: *e.ecs.World, door: e.ecs.Entity, turned: e.math3d.Quat) !u32 {
    const an = world.resource(anim.Anim).?;
    var cmd = world.commands();
    var seq = an.sequence(&cmd);
    try seq.tween(.{ .target = door, .path = "Transform3D.pos.y", .to = .of(3.0), .seconds = 0.5 });
    seq.wait(0.25);
    try seq.tween(.{ .target = door, .path = "Transform3D.rot", .to = .of(turned), .seconds = 0.25, .ease = .smooth });
    return seq.id;
}
// ANCHOR_END: sequence

// ANCHOR: fade
fn fadeOut(world: *e.ecs.World, any_entity: e.ecs.Entity) !void {
    const an = world.resource(anim.Anim).?;
    var cmd = world.commands();
    try an.tween(.{ .cmd = &cmd, .target = any_entity, .path = "#Screen.Fade.alpha", .to = .of(1.0), .seconds = 0.5 });
}
// ANCHOR_END: fade

const Action = enum(u32) { respawn = 1 };

// ANCHOR: after
fn respawnLater(world: *e.ecs.World) u32 {
    const an = world.resource(anim.Anim).?;
    var cmd = world.commands();
    return an.after(&cmd, 1.2, .{ .tag = @backingInt(Action.respawn) });
}

fn keepPlaying(world: *e.ecs.World, call: u32) void {
    world.resource(anim.Anim).?.cancelCall(call);
}
// ANCHOR_END: after

const Seen = struct { opened: u32 = 0, groups: u32 = 0, respawns: u32 = 0, keys: u32 = 0 };

// ANCHOR: events
fn react(in: e.ecs.EventReader(anim.Event), out: e.ecs.ResMut(Seen)) void {
    const seen = out.get();
    for (in.read()) |ev| switch (ev.kind) {
        .tween_done => if (ev.tag == door_tag) {
            seen.opened += 1;
        },
        .group_done => seen.groups += 1,
        .call_done => if (ev.tag == @backingInt(Action.respawn)) {
            seen.respawns += 1;
        },
        .timeline_event => if (std.mem.eql(u8, ev.name, "opened")) {
            seen.keys += 1;
        },
        else => {},
    };
}
// ANCHOR_END: events

const gate_timeline =
    \\.{ .version = 1, .duration = 1, .tracks = .{
    \\    .{ .component = "Door", .field = "height", .keys = .{ .{ .t = 0, .value = .{ .float = 0 } }, .{ .t = 1, .value = .{ .float = 2 } } } },
    \\}, .events = .{ .{ .t = 0.5, .name = "opened" } } }
;

const options: e.app.Options = .{
    .name = "tweens-doc",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
        .{ .path = "scenes/main.scene", .bytes = @embedFile("tweens_and_timelines.scene") },
        .{ .path = "anim/gate.timeline", .bytes = gate_timeline },
    },
    .assets = false,
    .audio = false,
};

test "tweens: a tween of 0.5 s ends on tick 30 exactly on its value and raises tween_done that tick" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const door = h.ctx.scenes.first().?.find(1).?;
    try raise(w, door);
    const seen = h.ctx.world.resource(Seen).?;
    h.tick(29);
    try std.testing.expectEqual(@as(u32, 0), seen.opened);
    try std.testing.expect(w.get(Transform3D, door).?.pos.y < 3);
    h.tick(1);
    try std.testing.expectEqual(@as(u32, 1), seen.opened);
    try std.testing.expectEqual(@as(f32, 3), w.get(Transform3D, door).?.pos.y);
}

test "tweens: a sequence ends with one group_done after the sum of its steps" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const door = h.ctx.scenes.first().?.find(1).?;
    _ = try raiseAndTurn(w, door, e.math3d.Quat.axisAngle(.{ .x = 0, .y = 1, .z = 0 }, 1));
    const seen = h.ctx.world.resource(Seen).?;
    h.tick(59);
    try std.testing.expectEqual(@as(u32, 0), seen.groups);
    h.tick(1);
    try std.testing.expectEqual(@as(u32, 1), seen.groups);
}

test "tweens: a named entity's field is reached from any entity, and a delayed call fires or is cancelled" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const door = h.ctx.scenes.first().?.find(1).?;
    try fadeOut(w, door);
    const first = respawnLater(w);
    const second = respawnLater(w);
    keepPlaying(w, second);
    _ = first;
    const seen = h.ctx.world.resource(Seen).?;
    h.tick(72);
    try std.testing.expectEqual(@as(f32, 1), w.get(Fade, h.ctx.scenes.first().?.find(2).?).?.alpha);
    try std.testing.expectEqual(@as(u32, 1), seen.respawns);
}

test "tweens: a looping timeline player fires its event keys once a lap" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const seen = h.ctx.world.resource(Seen).?;
    h.tick(120);
    try std.testing.expectEqual(@as(u32, 2), seen.keys);
}

test "tweens: a path that names nothing, or a value of the wrong kind, is an error with the reason" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const an = w.resource(anim.Anim).?;
    var cmd = w.commands();
    const door = h.ctx.scenes.first().?.find(1).?;
    try std.testing.expectError(error.UnknownField, an.tween(.{ .cmd = &cmd, .target = door, .path = "Door.speed", .to = .of(1.0), .seconds = 1 }));
    try std.testing.expectEqualStrings("anim: 'Door.speed': Door has no field 'speed' (fields: open, height)", an.message());
    try std.testing.expectError(error.KindMismatch, an.tween(.{ .cmd = &cmd, .target = door, .path = "Door.open", .to = .of(1.0), .seconds = 1 }));
    try std.testing.expectEqualStrings("anim: 'Door.open' is a bool field, but the value is a float", an.message());
}

test "tweens: set writes the field at once and ends the tween that ran on it, and a tween made after it runs from the new value" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const door = h.ctx.scenes.first().?.find(1).?;
    try raise(w, door);
    h.tick(10);
    try drop(w, door);
    try std.testing.expectEqual(@as(f32, 0), w.get(Transform3D, door).?.pos.y);
    const seen = w.resource(Seen).?;
    const queue = w.resource(e.ecs.Events(anim.Event)).?;
    var cursor: e.ecs.Events(anim.Event).Cursor = .{};
    _ = queue.read(&cursor);
    h.tick(1);
    var cancelled: u32 = 0;
    for (queue.read(&cursor)) |ev| cancelled += @intFromBool(ev.kind == .tween_cancelled);
    try std.testing.expectEqual(@as(u32, 1), cancelled);
    h.tick(30);
    try std.testing.expectEqual(@as(f32, 0), w.get(Transform3D, door).?.pos.y);
    try drop(w, door);
    try raise(w, door);
    h.tick(30);
    try std.testing.expectEqual(@as(u32, 1), seen.opened);
    try std.testing.expectEqual(@as(f32, 3), w.get(Transform3D, door).?.pos.y);
    const an = w.resource(anim.Anim).?;
    try std.testing.expectError(error.NoComponent, an.set(.{ .target = door, .path = "Fade.alpha", .to = .of(1) }));
    try std.testing.expectEqualStrings("anim: 'Fade.alpha': the entity has no Fade", an.message());
}
