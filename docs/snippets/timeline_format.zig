const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const anim = e.anim;
const Transform3D = e.transform.Transform3D;
const PointLight3D = e.render3d.PointLight3D;

const Door = struct { open: bool = false, height: f32 = 0 };

const Game = struct {
    pub const components = .{Door};

    pub fn install(ctx: *e.app.Ctx) void {
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
    }
};

const out_of_order =
    \\.{ .version = 1, .tracks = .{ .{ .component = "Door", .field = "height", .keys = .{
    \\    .{ .t = 1, .value = .{ .float = 0 } },
    \\    .{ .t = 0.5, .value = .{ .float = 1 } },
    \\} } } }
;

const options: e.app.Options = .{
    .name = "timeline-doc",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
        .{ .path = "scenes/main.scene", .bytes = @embedFile("timeline_format.scene") },
        .{ .path = "anim/door.timeline", .bytes = @embedFile("timeline_format.timeline") },
        .{ .path = "anim/bad.timeline", .bytes = out_of_order },
    },
    .assets = false,
    .audio = false,
};

fn has(world: *e.ecs.World, cursor: *e.ecs.Events(anim.Event).Cursor, kind: anim.EventKind, name: []const u8) bool {
    for (world.resource(e.ecs.Events(anim.Event)).?.read(cursor)) |ev| {
        if (ev.kind == kind and std.mem.eql(u8, ev.name, name)) return true;
    }
    return false;
}

test "timeline format: the door timeline moves the door, a child's lamp and a named camera, and fires its event" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const door = h.ctx.scenes.first().?.find(1).?;
    const lamp = h.ctx.scenes.first().?.find(3).?;
    const camera = h.ctx.scenes.first().?.find(4).?;
    var cursor: e.ecs.Events(anim.Event).Cursor = .{};
    var opened = false;
    for (0..60) |_| {
        h.tick(1);
        opened = opened or has(w, &cursor, .timeline_event, "opened");
    }
    try std.testing.expect(opened);
    try std.testing.expect(w.get(Door, door).?.open);
    try std.testing.expectApproxEqAbs(@as(f32, 2), w.get(Transform3D, door).?.pos.y, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 40), w.get(PointLight3D, lamp).?.intensity, 1e-3);
    try std.testing.expect(w.get(Transform3D, camera).?.rot.y != 0);
    var done = false;
    for (0..60) |_| {
        h.tick(1);
        done = done or has(w, &cursor, .timeline_done, "");
    }
    try std.testing.expect(done);
    try std.testing.expectApproxEqAbs(@as(f32, 0), w.get(Transform3D, door).?.pos.y, 1e-4);
}

test "timeline format: paths find children and named entities, and a bad file names the track and the reason" {
    e.log.expectErr(.{});
    defer _ = e.log.endExpectedErr();
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const an = h.ctx.world.resource(anim.Anim).?;
    const door = h.ctx.scenes.first().?.find(1).?;
    try std.testing.expectEqual(h.ctx.scenes.first().?.find(3).?, try an.find(door, "Hinge/Lamp"));
    try std.testing.expectEqual(h.ctx.scenes.first().?.find(4).?, try an.find(door, "#Camera"));
    try std.testing.expectError(error.NotFound, an.find(door, "Hinge/Bulb"));
    try std.testing.expect(std.mem.find(u8, an.message(), "no child 'Bulb' under 'Hinge'") != null);
    try std.testing.expectError(error.InvalidTimeline, an.load("anim/bad.timeline"));
    try std.testing.expect(std.mem.find(u8, an.message(), "anim/bad.timeline") != null);
}
