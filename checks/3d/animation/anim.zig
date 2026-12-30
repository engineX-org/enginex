const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");
const world_mod = @import("world.zig");

const ecs = e.ecs;
const anim = e.anim;
const tr = e.transform;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

const dt: f32 = 1.0 / 60.0;

const Result = struct {
    door_done: u32 = 0,
    door_y_at_done: u32 = 0,
    peak: u32 = 0,
    finished: u32 = 0,
    light_at_30: u32 = 0,
    light_at_60: u32 = 0,
    light_end: u32 = 0,
    color_end: [4]u32 = @splat(0),
    door_x_end: u32 = 0,
};

fn bits(x: f32) u32 {
    return @bitCast(x);
}

fn once(gpa: std.mem.Allocator, workers: ?u32) !Result {
    const sim = try world_mod.Sim.create(gpa, .{ .workers = workers });
    defer sim.destroy(gpa);
    const w = sim.world;
    const door = w.spawn(.{
        e.scene.Name{ .str = "Door" },
        tr.Transform3D{ .pos = Vec3.v(4, 0, 4) },
        anim.TimelinePlayer{ .asset = "anim/pulse.timeline" },
    });
    const lamp = w.spawn(.{
        e.scene.Name{ .str = "Lamp" },
        tr.ChildOf{ .parent = door },
        tr.Transform3D{ .pos = Vec3.v(0, 3, 0) },
        render3d.PointLight3D{ .intensity = 0 },
    });
    const an = w.resource(anim.Anim).?;
    var cmd = w.commands();
    try an.tween(.{ .cmd = &cmd, .target = door, .path = "Transform3D.pos.y", .to = .of(2.5), .seconds = 0.5, .ease = .out_quad, .tag = 7 });

    var r: Result = .{};
    var tick: u32 = 0;
    var cursor: ecs.Events(anim.Event).Cursor = .{};
    while (tick < 130) {
        sim.tick(dt);
        tick += 1;
        for (w.resource(ecs.Events(anim.Event)).?.read(&cursor)) |ev| switch (ev.kind) {
            .tween_done => {
                r.door_done = tick;
                r.door_y_at_done = bits(w.get(tr.Transform3D, door).?.pos.y);
            },
            .timeline_event => if (std.mem.eql(u8, ev.name, "peak")) {
                r.peak = tick;
            },
            .timeline_done => r.finished = tick,
            else => return error.UnexpectedEvent,
        };
        const light = w.get(render3d.PointLight3D, lamp).?;
        if (tick == 30) r.light_at_30 = bits(light.intensity);
        if (tick == 60) r.light_at_60 = bits(light.intensity);
    }
    const light = w.get(render3d.PointLight3D, lamp).?;
    r.light_end = bits(light.intensity);
    r.door_x_end = bits(w.get(tr.Transform3D, door).?.pos.x);
    r.color_end = .{ bits(light.color.r), bits(light.color.g), bits(light.color.b), bits(light.color.a) };
    return r;
}

fn expect(ok: *bool, cond: bool, comptime fmt: []const u8, args: anytype) void {
    if (cond) return;
    log.err("checks3d: anim check FAIL: " ++ fmt ++ "\n", args);
    ok.* = false;
}

pub fn run(gpa: std.mem.Allocator) u8 {
    var ok = true;
    var first: Result = .{};
    for ([_]?u32{ 0, null }, 0..) |workers, i| {
        const r = once(gpa, workers) catch |err| {
            log.err("checks3d: anim check FAIL: {s}\n", .{@errorName(err)});
            return 1;
        };
        if (i == 0) {
            first = r;
            expect(&ok, r.door_done == 30, "the door tween ended on tick {d}, not 30", .{r.door_done});
            expect(&ok, r.door_y_at_done == bits(2.5), "the door was at {d} on its last tick, not 2.5", .{@as(f32, @bitCast(r.door_y_at_done))});
            expect(&ok, @abs(@as(f32, @bitCast(r.light_at_30)) - 90.0) < 0.01, "the light was {d} on tick 30, not 90", .{@as(f32, @bitCast(r.light_at_30))});
            expect(&ok, r.peak == 60, "the peak event came on tick {d}, not 60", .{r.peak});
            expect(&ok, @abs(@as(f32, @bitCast(r.light_at_60)) - 120.0) < 0.01, "the light was {d} on tick 60, not 120", .{@as(f32, @bitCast(r.light_at_60))});
            expect(&ok, r.finished == 120, "the timeline ended on tick {d}, not 120", .{r.finished});
            expect(&ok, r.light_end == bits(40), "the light ended at {d}, not 40", .{@as(f32, @bitCast(r.light_end))});
            expect(&ok, r.door_x_end == bits(5), "the door slid to x = {d}, not 5", .{@as(f32, @bitCast(r.door_x_end))});
            expect(&ok, std.mem.eql(u32, &r.color_end, &.{ bits(1), bits(0.9), bits(0.7), bits(1) }), "the light colour did not end on the last key", .{});
            log.debug("checks3d: anim check: door done on tick {d}, peak on tick {d}, timeline done on tick {d}, light {d} at 30, {d} at 60, {d} at the end\n", .{
                r.door_done,
                r.peak,
                r.finished,
                @as(f32, @bitCast(r.light_at_30)),
                @as(f32, @bitCast(r.light_at_60)),
                @as(f32, @bitCast(r.light_end)),
            });
        } else {
            expect(&ok, std.meta.eql(r, first), "all workers gave other numbers than 0 workers", .{});
        }
    }
    if (ok) log.debug("checks3d: anim check passed\n", .{});
    return if (ok) 0 else 1;
}
