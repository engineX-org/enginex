const anim = @import("anim.zig");
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const sprite_anim = @import("sprite_anim.zig");
const StateHash = @import("../det/statehash.zig").StateHash;
const std = @import("std");
const tr = @import("../transform.zig");

const alloc = std.testing.allocator;
const Entity = ecs.Entity;
const Sprite2D = sprite2d.Sprite2D;
const Animator3D = anim.SpriteAnimator2D;

const dt: f32 = 1.0 / 60.0;

const hero_sheet =
    \\.{
    \\    .version = 1,
    \\    .fps = 12,
    \\    .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 2, .margin = .{ 2, 3 }, .spacing = .{ 1, 1 } },
    \\    .clips = .{
    \\        .{ .name = "walk", .row = 0, .events = .{ .{ .frame = 1, .name = "step" }, .{ .frame = 3, .name = "step" } } },
    \\        .{ .name = "walk_left", .row = 0, .flip_x = true, .events = .{ .{ .frame = 1, .name = "step_left" } } },
    \\        .{ .name = "blink", .row = 0, .events = .{.{ .frame = 0, .name = "start" }} },
    \\        .{ .name = "hit", .row = 1, .count = 3, .mode = .once, .events = .{.{ .frame = 2, .name = "impact" }} },
    \\        .{ .name = "bob", .row = 1, .count = 3, .mode = .ping_pong, .events = .{.{ .frame = 0, .name = "bottom" }} },
    \\        .{ .name = "fast", .row = 0, .fps = 240, .events = .{ .{ .frame = 0, .name = "z" }, .{ .frame = 1, .name = "a" }, .{ .frame = 2, .name = "b" }, .{ .frame = 3, .name = "c" } } },
    \\        .{ .name = "list", .frames = .{ 5, 1, 1, 6 }, .fps = 6, .mode = .once },
    \\    },
    \\}
    \\
;

const free_sheet =
    \\.{ .version = 1, .texture = "art/free.png", .fps = 10, .regions = .{ .{ 0, 0, 8, 8 }, .{ 8, 0, 8, 12 }, .{ 20, 4, 5, 5 } }, .clips = .{ .{ .name = "all", .frames = .{ 0, 1, 2 } } } }
    \\
;

const pack_sheet =
    \\.{
    \\    .version = 1,
    \\    .fps = 10,
    \\    .atlas = ".enginex/pack.atlas",
    \\    .clips = .{
    \\        .{ .name = "walk", .names = .{ "w0", "w1" } },
    \\    },
    \\}
    \\
;

const pack_atlas =
    \\.{
    \\    .version = 1,
    \\    .image = ".enginex/pack.png",
    \\    .pivot = .{ 3, 20 },
    \\    .frames = .{
    \\        .{ .name = "w0", .rect = .{ 0, 0, 20, 40 } },
    \\        .{ .name = "w1", .rect = .{ 20, 0, 20, 40 } },
    \\    },
    \\}
    \\
;

const pack_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "hero", .components = .{
    \\            .Transform2D = .{},
    \\            .Sprite2D = .{ .texture = "stale.png", .lit = false },
    \\            .SpriteAnimator2D = .{ .sheet = "anim/pack.anim2d", .clip = "walk" },
    \\        } },
    \\    },
    \\}
    \\
;

const bad_sheets = [_]struct { path: []const u8, text: [:0]const u8, message: []const u8 }{
    .{ .path = "anim/b_name.anim2d", .text = ".{ .version = 1, .atlas = \".enginex/pack.atlas\", .clips = .{ .{ .name = \"a\", .names = .{\"nope\"} } } }", .message = "the atlas has no frame 'nope'" },
    .{ .path = "anim/b_image.anim2d", .text = ".{ .version = 1, .texture = \"art/pack.png\", .atlas = \".enginex/pack.atlas\", .clips = .{ .{ .name = \"a\", .names = .{\"w0\"} } } }", .message = "takes its image from it: drop .texture" },
    .{ .path = "anim/b_noatlas.anim2d", .text = ".{ .version = 1, .regions = .{.{ 0, 0, 4, 4 }}, .clips = .{ .{ .name = \"a\", .names = .{\"x\"} } } }", .message = "names frames, but the sheet has no .atlas" },
    .{ .path = "anim/b_none.anim2d", .text = ".{ .version = 1, .clips = .{ .{ .name = \"a\", .frames = .{0} } } }", .message = "neither .regions nor a .grid" },
    .{ .path = "anim/b_row.anim2d", .text = ".{ .version = 1, .grid = .{ .frame = .{ 8, 8 }, .columns = 2, .rows = 2 }, .clips = .{ .{ .name = \"a\", .row = 2 } } }", .message = "row 2 is outside the grid (2 rows)" },
    .{ .path = "anim/b_frame.anim2d", .text = ".{ .version = 1, .grid = .{ .frame = .{ 8, 8 }, .columns = 2, .rows = 2 }, .clips = .{ .{ .name = \"a\", .frames = .{ 0, 4 } } } }", .message = "frame 4 is outside the sheet, which has 4 frames" },
    .{ .path = "anim/b_event.anim2d", .text = ".{ .version = 1, .grid = .{ .frame = .{ 8, 8 }, .columns = 2, .rows = 2 }, .clips = .{ .{ .name = \"a\", .row = 0, .events = .{.{ .frame = 2, .name = \"x\" }} } } }", .message = "event 'x' is on frame 2, but the clip has 2 frames" },
    .{ .path = "anim/b_dup.anim2d", .text = ".{ .version = 1, .grid = .{ .frame = .{ 8, 8 }, .columns = 2, .rows = 2 }, .clips = .{ .{ .name = \"a\", .row = 0 }, .{ .name = \"a\", .row = 1 } } }", .message = "repeats the name of an earlier clip" },
    .{ .path = "anim/b_empty.anim2d", .text = ".{ .version = 1, .grid = .{ .frame = .{ 8, 8 }, .columns = 2, .rows = 2 }, .clips = .{.{ .name = \"a\" }} }", .message = "has no frames" },
    .{ .path = "anim/b_fps.anim2d", .text = ".{ .version = 1, .fps = 0, .grid = .{ .frame = .{ 8, 8 }, .columns = 2, .rows = 2 } }", .message = ".fps must be above 0" },
};

const embedded_files = blk: {
    var files: [4 + bad_sheets.len]scene.EmbeddedFile = undefined;
    files[0] = .{ .path = "anim/hero.anim2d", .bytes = hero_sheet };
    files[1] = .{ .path = "anim/free.anim2d", .bytes = free_sheet };
    files[2] = .{ .path = "anim/pack.anim2d", .bytes = pack_sheet };
    files[3] = .{ .path = ".enginex/pack.atlas", .bytes = pack_atlas };
    for (bad_sheets, 0..) |b, i| files[4 + i] = .{ .path = b.path, .bytes = b.text };
    break :blk files;
};
const embedded_source: scene.EmbeddedSource = .{ .files = &embedded_files };

fn embedded() *const scene.EmbeddedSource {
    return &embedded_source;
}

fn registry() scene.Registry {
    return scene.Registry.init(scene.builtin_components);
}

const hero_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "hero", .components = .{
    \\            .Transform2D = .{},
    \\            .Sprite2D = .{ .texture = "hero.png" },
    \\            .SpriteAnimator2D = .{ .sheet = "anim/hero.anim2d", .clip = "walk" },
    \\        } },
    \\    },
    \\}
    \\
;

const Fx = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    tick: u32 = 0,
    gpa: std.mem.Allocator,
    cursor: ecs.Events(anim.Event).Cursor = .{},
    last: []const anim.Event = &.{},

    fn createClip(clip: []const u8) !*Fx {
        const with = try alloc.print(".clip = \"{s}\"", .{clip});
        defer alloc.free(with);
        const text = try std.mem.replaceOwned(u8, alloc, hero_scene, ".clip = \"walk\"", with);
        defer alloc.free(text);
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        return create(.{ .gpa = alloc, .text = z });
    }

    fn create(o: struct { gpa: std.mem.Allocator, text: [:0]const u8 }) !*Fx {
        const f = try o.gpa.create(Fx);
        errdefer o.gpa.destroy(f);
        f.gpa = o.gpa;
        f.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
        f.reg = registry();
        f.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &f.reg, .source = embedded().source() });
        f.tick = 0;
        anim.install(&f.world, .{ .registry = &f.reg, .source = embedded().source() });
        var diag: scene.Diag = .{};
        f.loaded = scene.loadBytes(&f.world, &f.prefabs, "s.scene", o.text, .{ .diag = &diag }) catch |e| {
            log.err("{s}\n", .{diag.message()});
            return e;
        };
        return f;
    }

    fn destroy(f: *Fx) void {
        f.loaded.deinit();
        f.prefabs.deinit();
        f.world.deinit();
        f.gpa.destroy(f);
    }

    fn hero(f: *Fx) Entity {
        return f.loaded.find(1).?;
    }

    fn animator(f: *Fx) *Animator3D {
        return f.world.get(Animator3D, f.hero()).?;
    }

    fn sprite(f: *Fx) *Sprite2D {
        return f.world.get(Sprite2D, f.hero()).?;
    }

    fn events(f: *Fx) []const anim.Event {
        return f.last;
    }

    fn step(f: *Fx) void {
        f.world.update(dt);
        f.last = f.world.resource(ecs.Events(anim.Event)).?.read(&f.cursor);
        f.tick += 1;
    }

    fn frame(f: *Fx) u32 {
        return @intFromFloat(f.sprite().region.pos.x);
    }

    fn saved(f: *Fx) ![:0]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        try scene.save(&f.world, &f.prefabs, &out.writer, .{});
        const bytes = try out.toOwnedSlice();
        defer alloc.free(bytes);
        return scene.dupeZ(alloc, bytes);
    }

    fn run(f: *Fx, n: u32, eh: *StateHash) void {
        for (0..n) |_| {
            f.step();
            eh.update(f.tick);
            eh.update(worldHash(f));
            for (f.events()) |ev| {
                eh.update(f.tick);
                eh.update(ev.kind);
                eh.update(ev.tag);
                for (ev.name) |c| eh.update(c);
            }
        }
    }
};

const Seen = struct { tick: u32, kind: anim.EventKind, name: []const u8, tag: u32 };

fn collect(f: *Fx, n: u32, out: *std.ArrayList(Seen), frames: ?*std.ArrayList(u32)) !void {
    for (0..n) |_| {
        f.step();
        for (f.events()) |ev| try out.append(alloc, .{ .tick = f.tick, .kind = ev.kind, .name = ev.name, .tag = ev.tag });
        if (frames) |fr| try fr.append(alloc, f.frame());
    }
}

fn cellX(col: u32) u32 {
    return 2 + col * 17;
}

fn expectFrames(got: []const u32, comptime cols: []const u32) !void {
    var want: [cols.len]u32 = undefined;
    for (cols, &want) |c, *w| w.* = cellX(c);
    try std.testing.expectEqualSlices(u32, &want, got);
}

test "anim: a 12 fps clip at 60 Hz changes frame on ticks 5, 10 and 15, and a loop wraps" {
    const f = try Fx.createClip("walk");
    defer f.destroy();
    var frames: std.ArrayList(u32) = .empty;
    defer frames.deinit(alloc);
    var seen: std.ArrayList(Seen) = .empty;
    defer seen.deinit(alloc);
    try collect(f, 44, &seen, &frames);
    var want_x: [44]u32 = undefined;
    for (&want_x, 1..) |*w, t| w.* = cellX(@intCast((t / 5) % 4));
    try std.testing.expectEqualSlices(u32, &want_x, frames.items);
    try std.testing.expectEqual(@as(f32, 3), f.sprite().region.pos.y);
    try std.testing.expectEqual(@as(f32, 16), f.sprite().region.size.x);
    try std.testing.expectEqual(@as(f32, 16), f.sprite().region.size.y);
}

test "anim: a once clip holds its last frame and ends with sprite_clip_done on the tick its time is up" {
    const f = try Fx.createClip("hit");
    defer f.destroy();
    var frames: std.ArrayList(u32) = .empty;
    defer frames.deinit(alloc);
    var seen: std.ArrayList(Seen) = .empty;
    defer seen.deinit(alloc);
    try collect(f, 20, &seen, &frames);
    var want: [20]u32 = undefined;
    for (&want, 1..) |*w, t| w.* = cellX(@min((t / 5), 2));
    try std.testing.expectEqualSlices(u32, &want, frames.items);
    try std.testing.expectEqual(@as(f32, 20), f.sprite().region.pos.y);
    try std.testing.expectEqual(@as(usize, 2), seen.items.len);
    try std.testing.expectEqual(@as(u32, 10), seen.items[0].tick);
    try std.testing.expectEqual(anim.EventKind.sprite_frame_event, seen.items[0].kind);
    try std.testing.expectEqualStrings("impact", seen.items[0].name);
    try std.testing.expectEqual(@as(u32, 2), seen.items[0].tag);
    try std.testing.expectEqual(anim.EventKind.sprite_clip_done, seen.items[1].kind);
    try std.testing.expectEqual(@as(u32, 15), seen.items[1].tick);
    try std.testing.expectEqualStrings("hit", seen.items[1].name);
    try std.testing.expect(!f.animator().playing);
}

test "anim: a ping-pong clip shows each end once per pass" {
    const f = try Fx.createClip("bob");
    defer f.destroy();
    var frames: std.ArrayList(u32) = .empty;
    defer frames.deinit(alloc);
    var seen: std.ArrayList(Seen) = .empty;
    defer seen.deinit(alloc);
    try collect(f, 60, &seen, &frames);
    const order = [_]u32{ 0, 1, 2, 1 };
    for (frames.items, 1..) |x, t| try std.testing.expectEqual(cellX(order[(t / 5) % 4]), x);
    var ticks: [4]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 4), seen.items.len);
    for (seen.items, &ticks) |s, *t| t.* = s.tick;
    try std.testing.expectEqualSlices(u32, &.{ 1, 20, 40, 60 }, &ticks);
}

test "anim: an event fires once on each frame entered, again after a wrap, and not on the ticks in between" {
    const f = try Fx.createClip("walk");
    defer f.destroy();
    var seen: std.ArrayList(Seen) = .empty;
    defer seen.deinit(alloc);
    try collect(f, 60, &seen, null);
    var ticks: [6]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 6), seen.items.len);
    for (seen.items, &ticks, 0..) |s, *t, i| {
        t.* = s.tick;
        try std.testing.expectEqualStrings("step", s.name);
        try std.testing.expectEqual(anim.EventKind.sprite_frame_event, s.kind);
        try std.testing.expectEqual(@as(u32, if (i % 2 == 0) 1 else 3), s.tag);
    }
    try std.testing.expectEqualSlices(u32, &.{ 5, 15, 25, 35, 45, 55 }, &ticks);

    const g = try Fx.createClip("blink");
    defer g.destroy();
    var starts: std.ArrayList(Seen) = .empty;
    defer starts.deinit(alloc);
    try collect(g, 60, &starts, null);
    var st: [4]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 4), starts.items.len);
    for (starts.items, &st) |s, *t| t.* = s.tick;
    try std.testing.expectEqualSlices(u32, &.{ 1, 20, 40, 60 }, &st);
}

test "anim: a clip faster than the tick rate raises the events of every frame it crossed, in order, on that tick" {
    const f = try Fx.createClip("fast");
    defer f.destroy();
    var seen: std.ArrayList(Seen) = .empty;
    defer seen.deinit(alloc);
    try collect(f, 2, &seen, null);
    var names: [9][]const u8 = undefined;
    try std.testing.expectEqual(@as(usize, 9), seen.items.len);
    for (seen.items, &names) |s, *n| n.* = s.name;
    const want = [_][]const u8{ "z", "a", "b", "c", "z", "a", "b", "c", "z" };
    for (want, names) |w, n| try std.testing.expectEqualStrings(w, n);
    for (seen.items[0..5]) |s| try std.testing.expectEqual(@as(u32, 1), s.tick);
    for (seen.items[5..]) |s| try std.testing.expectEqual(@as(u32, 2), s.tick);
    try std.testing.expectEqual(cellX(0), f.frame());
}

test "anim: a variant plays <clip>_<variant> and falls back to the clip, flips combine, and a turn keeps the time" {
    const f = try Fx.createClip("walk");
    defer f.destroy();
    for (0..7) |_| f.step();
    try std.testing.expectEqual(cellX(1), f.frame());
    try std.testing.expect(!f.sprite().flip_x);

    f.animator().variant = "left";
    f.step();
    try std.testing.expectEqual(cellX(1), f.frame());
    try std.testing.expect(f.sprite().flip_x);
    try std.testing.expect(!f.sprite().flip_y);
    for (0..2) |_| f.step();
    try std.testing.expectEqual(cellX(2), f.frame());

    f.animator().flip_x = true;
    f.animator().flip_y = true;
    f.step();
    try std.testing.expect(!f.sprite().flip_x);
    try std.testing.expect(f.sprite().flip_y);

    f.animator().variant = "up";
    f.step();
    try std.testing.expect(f.sprite().flip_x);
    try std.testing.expectEqual(cellX(2), f.frame());
}

test "anim: play restarts a clip and does nothing for the one already playing; an empty clip is the first" {
    const f = try Fx.createClip("walk");
    defer f.destroy();
    for (0..12) |_| f.step();
    try std.testing.expectEqual(cellX(2), f.frame());
    f.animator().play("walk");
    f.step();
    try std.testing.expectEqual(cellX(2), f.frame());
    f.animator().play("hit");
    f.step();
    try std.testing.expectEqual(@as(f32, 20), f.sprite().region.pos.y);
    try std.testing.expectEqual(cellX(0), f.frame());
    f.animator().clip = "";
    f.step();
    try std.testing.expectEqual(@as(f32, 3), f.sprite().region.pos.y);
}

test "anim: frames from a list and from explicit regions, in a sheet that names its texture" {
    const f = try Fx.createClip("list");
    defer f.destroy();
    var frames: std.ArrayList(u32) = .empty;
    defer frames.deinit(alloc);
    var ys: std.ArrayList(u32) = .empty;
    defer ys.deinit(alloc);
    var seen: std.ArrayList(Seen) = .empty;
    defer seen.deinit(alloc);
    for (0..40) |_| {
        f.step();
        try frames.append(alloc, f.frame());
        try ys.append(alloc, @intFromFloat(f.sprite().region.pos.y));
    }
    try std.testing.expectEqual(cellX(1), frames.items[0]);
    try std.testing.expectEqual(@as(u32, 20), ys.items[0]);
    try std.testing.expectEqual(cellX(1), frames.items[10]);
    try std.testing.expectEqual(@as(u32, 3), ys.items[10]);
    try std.testing.expectEqual(cellX(2), frames.items[30]);
    try std.testing.expectEqual(cellX(2), frames.items[39]);

    f.animator().sheet = "anim/free.anim2d";
    f.animator().clip = "all";
    f.animator().restart();
    var got: [3]Sprite2dRect = undefined;
    for (0..25) |i| {
        f.step();
        if (i == 0) got[0] = rectOf(f);
        if (i == 6) got[1] = rectOf(f);
        if (i == 12) got[2] = rectOf(f);
    }
    try std.testing.expectEqual(Sprite2dRect{ 0, 0, 8, 8 }, got[0]);
    try std.testing.expectEqual(Sprite2dRect{ 8, 0, 8, 12 }, got[1]);
    try std.testing.expectEqual(Sprite2dRect{ 20, 4, 5, 5 }, got[2]);
}

const Sprite2dRect = [4]f32;

fn rectOf(f: *Fx) Sprite2dRect {
    const r = f.sprite().region;
    return .{ r.pos.x, r.pos.y, r.size.x, r.size.y };
}

test "anim: a paused animator and a speed of 0 hold the frame, and speed 2 doubles the rate" {
    const f = try Fx.createClip("walk");
    defer f.destroy();
    for (0..6) |_| f.step();
    f.animator().playing = false;
    for (0..30) |_| f.step();
    try std.testing.expectEqual(cellX(1), f.frame());
    f.animator().playing = true;
    f.animator().speed = 0;
    for (0..30) |_| f.step();
    try std.testing.expectEqual(cellX(1), f.frame());
    f.animator().speed = 2;
    for (0..3) |_| f.step();
    try std.testing.expectEqual(cellX(2), f.frame());
    for (0..3) |_| f.step();
    try std.testing.expectEqual(cellX(3), f.frame());
}

fn worldHash(f: *Fx) u64 {
    var h: StateHash = .{};
    var q = f.world.query(.{ Animator3D, Sprite2D }).chunks();
    while (q.next()) |ch| for (ch.slice(Animator3D), ch.slice(Sprite2D)) |a, sp| {
        h.update(a.time);
        h.update(a.begun);
        h.update(a.playing);
        h.update(sp.region);
        h.update(sp.flip_x);
        h.update(sp.flip_y);
    };
    return h.final();
}

test "anim: a saved scene keeps the animator's state and the run from it replays byte for byte" {
    var eh_a: StateHash = .{};
    const a = try Fx.createClip("hit");
    defer a.destroy();
    var scratch: StateHash = .{};
    (a).run(7, &scratch);
    const mid = try a.saved();
    defer alloc.free(mid);
    try std.testing.expect(std.mem.find(u8, mid, "SpriteAnimator2D") != null);
    try std.testing.expect(std.mem.find(u8, mid, "anim/hero.anim2d") != null);
    try std.testing.expect(std.mem.find(u8, mid, ".clip = \"hit\"") != null);
    try std.testing.expect(std.mem.find(u8, mid, ".time = ") != null);
    (a).run(60, &eh_a);

    const b = try Fx.create(.{ .gpa = alloc, .text = mid });
    defer b.destroy();
    var eh_b: StateHash = .{};
    b.tick = 7;
    (b).run(60, &eh_b);
    try std.testing.expectEqual(worldHash(a), worldHash(b));
    try std.testing.expectEqual(eh_a.final(), eh_b.final());

    const text_a = try a.saved();
    defer alloc.free(text_a);
    const text_b = try b.saved();
    defer alloc.free(text_b);
    try std.testing.expectEqualStrings(text_a, text_b);

    var eh_c: StateHash = .{};
    const c = try Fx.createClip("hit");
    defer c.destroy();
    (c).run(7, &scratch);
    (c).run(60, &eh_c);
    try std.testing.expectEqual(eh_a.final(), eh_c.final());
}

test "anim: a loaded scene shows the frame of its saved time on the first tick" {
    const f = try Fx.createClip("walk");
    defer f.destroy();
    for (0..27) |_| f.step();
    const text = try f.saved();
    defer alloc.free(text);
    const g = try Fx.create(.{ .gpa = alloc, .text = text });
    defer g.destroy();
    try std.testing.expectEqual(f.animator().time, g.animator().time);
    g.step();
    f.step();
    try std.testing.expectEqual(f.frame(), g.frame());
    try std.testing.expectEqual(f.animator().time, g.animator().time);
}

test "anim: a sheet that does not fit says which clip and why, and an animator with it stops with sprite_failed" {
    log.expectErr(.{});
    defer _ = log.endExpectedErr();
    const f = try Fx.createClip("walk");
    defer f.destroy();
    for (bad_sheets) |b| {
        const an = f.world.resource(anim.Anim).?;
        try std.testing.expectError(error.InvalidSheet, an.loadSheet(b.path));
        try std.testing.expect(std.mem.find(u8, an.message(), b.message) != null);
        try std.testing.expect(std.mem.find(u8, an.message(), b.path) != null);
    }
    try std.testing.expectError(error.FileNotFound, f.world.resource(anim.Anim).?.loadSheet("anim/none.anim2d"));

    f.animator().sheet = "anim/b_row.anim2d";
    f.step();
    try std.testing.expectEqual(@as(usize, 1), f.events().len);
    try std.testing.expectEqual(anim.EventKind.sprite_failed, f.events()[0].kind);
    try std.testing.expect(std.mem.find(u8, f.events()[0].name, "outside the grid") != null);
    try std.testing.expect(!f.animator().playing);
    f.step();
    try std.testing.expectEqual(@as(usize, 0), f.events().len);
}

test "anim: a sheet that is missing logs one error that names the file until the failures are forgotten" {
    const f = try Fx.createClip("walk");
    defer f.destroy();
    log.expectErr(.{ .contains = "anim/gone.anim2d: error: file not found" });
    defer _ = log.endExpectedErr();
    f.animator().sheet = "anim/gone.anim2d";
    for (0..5) |_| {
        f.animator().playing = true;
        f.step();
        try std.testing.expectEqual(@as(usize, 1), f.events().len);
        try std.testing.expectEqual(anim.EventKind.sprite_failed, f.events()[0].kind);
    }
    try std.testing.expectEqual(@as(u32, 1), log.expectedErrCount());
    f.world.resource(anim.Anim).?.forgetFailures();
    f.animator().playing = true;
    f.step();
    try std.testing.expectEqual(@as(u32, 2), log.expectedErrCount());
}

test "anim: the inspector notes list the clips, mark the one playing and say what is missing" {
    log.expectErr(.{});
    defer _ = log.endExpectedErr();
    const reg = registry();
    const f = try Fx.createClip("hit");
    defer f.destroy();
    const en = &reg.entries[reg.find("SpriteAnimator2D").?];
    var notes: scene.Notes = .{};
    en.notes.?(&f.world, f.hero(), &notes);
    try std.testing.expectEqual(@as(usize, 7), notes.len);
    try std.testing.expectEqualStrings("  walk: 4 frames, 12 fps, loop", notes.all()[0].message());
    try std.testing.expectEqualStrings("  walk_left: 4 frames, 12 fps, loop, flipped", notes.all()[1].message());
    try std.testing.expectEqualStrings("> hit: 3 frames, 12 fps, once", notes.all()[3].message());
    for (notes.all()) |n| try std.testing.expect(n.ok);

    f.animator().clip = "nope";
    var bad: scene.Notes = .{};
    en.notes.?(&f.world, f.hero(), &bad);
    try std.testing.expect(!bad.all()[0].ok);
    try std.testing.expectEqualStrings("no clip 'nope' in this sheet", bad.all()[0].message());

    f.animator().sheet = "anim/b_dup.anim2d";
    var broken: scene.Notes = .{};
    en.notes.?(&f.world, f.hero(), &broken);
    try std.testing.expectEqual(@as(usize, 1), broken.len);
    try std.testing.expect(!broken.all()[0].ok);
}

test "anim: the editor preview plays the clip on the sprite, leaves the saved scene as it was and starts a once clip again" {
    const f = try Fx.createClip("walk");
    defer f.destroy();
    const before = try f.saved();
    defer alloc.free(before);

    var seen = std.AutoHashMap(u32, void).init(alloc);
    defer seen.deinit();
    for (0..40) |_| {
        sprite_anim.previewBegin(&f.world, 1.0 / 60.0);
        try seen.put(f.frame(), {});
        sprite_anim.previewEnd(&f.world);
        try std.testing.expectEqual(@as(f32, 0), f.sprite().region.size.x);
    }
    try std.testing.expectEqual(@as(usize, 4), seen.count());
    const after = try f.saved();
    defer alloc.free(after);
    try std.testing.expectEqualStrings(before, after);
    try std.testing.expectEqual(@as(f64, 0), f.animator().time);

    f.animator().clip = "hit";
    var frames: std.ArrayList(u32) = .empty;
    defer frames.deinit(alloc);
    for (0..40) |_| {
        sprite_anim.previewBegin(&f.world, 1.0 / 60.0);
        try frames.append(alloc, f.frame());
        sprite_anim.previewEnd(&f.world);
    }
    var restarts: u32 = 0;
    for (frames.items[1..], 0..) |x, i| {
        if (x < frames.items[i]) restarts += 1;
    }
    try std.testing.expect(restarts >= 1);
    for (frames.items) |x| try std.testing.expect(x == cellX(0) or x == cellX(1) or x == cellX(2));
}

test "anim: a sheet that names the frames of an atlas sets the texture, the region and the pivot of the sprite" {
    var f = try Fx.create(.{ .gpa = alloc, .text = pack_scene });
    defer f.destroy();
    f.step();
    try std.testing.expectEqualStrings(".enginex/pack.png", f.sprite().texture);
    try std.testing.expectEqual(@as(f32, 3), f.sprite().pivot.x);
    try std.testing.expectEqual(@as(f32, 20), f.sprite().pivot.y);
    try std.testing.expectEqual(@as(f32, 0), f.sprite().region.pos.x);
    for (0..6) |_| f.step();
    try std.testing.expectEqual(@as(f32, 20), f.sprite().region.pos.x);
    try std.testing.expectEqual(@as(f32, 40), f.sprite().region.size.y);
}

test "anim: pose shows the frame an animator holds at its time, without stepping or events" {
    var f = try Fx.create(.{ .gpa = alloc, .text = pack_scene });
    defer f.destroy();
    const a = f.world.get(Animator3D, f.hero()).?;
    a.time = 0.1;
    try std.testing.expect(sprite_anim.pose(f.world.resource(anim.Anim).?, a, f.sprite()));
    try std.testing.expectEqualStrings(".enginex/pack.png", f.sprite().texture);
    try std.testing.expectEqual(@as(f32, 20), f.sprite().region.pos.x);
    try std.testing.expectEqual(@as(f64, 0.1), a.time);
    a.clip = "nope";
    try std.testing.expect(!sprite_anim.pose(f.world.resource(anim.Anim).?, a, f.sprite()));
}
