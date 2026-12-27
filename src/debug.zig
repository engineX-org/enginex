//! Debug drawing: lines, arrows, boxes, spheres, circles and crosses in 3D and in 2D world
//! coordinates, drawn over the game by the engine. A module or a game appends shapes during a tick
//! or a frame and writes no render code:
//!
//!     const dbg = e.debug.of(&world);
//!     dbg.line(a, b, .{ .color = .rgb(1, 0, 0) });
//!     dbg.box(bounds, .{ .depth_test = false, .ticks = 60 });
//!     dbg.circle2d(pos, 24, .{});
//!
//! Each world has its own list (a resource). The engine draws every list after the render graph's
//! last effect and before the screen-space layers of the present pass, so the colours are the ones
//! given: no tonemap, no glow, no temporal history.
//!
//! `-Ddebug-draw=false` (the default outside Debug builds) compiles every call to nothing.
//! `ctx.run.debug.enabled = false` turns it off at run time. A world draws into the shapes of the run that draws it
//! (`World.init` with `.draw = &ctx.run.draw`); a world with no draw list gets a handle whose calls are empty.
const build_options = @import("build_options");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const log = @import("log.zig");
const m = @import("math.zig");
const m3 = @import("math3d.zig");
const std = @import("std");

const no_value: void = {};

const Vec2 = m.Vec2;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Aabb = m3.Aabb;
const gpa = fileio.uncounted;

/// False in a build without debug drawing: `of` returns a handle whose calls are empty.
pub const compiled = build_options.debug_draw;

/// The debug shapes of a run, `ctx.run.debug`: the switch, the line width and the lists of the worlds the run
/// draws. A world finds it through its draw list (`ecs.RenderList.debug`), so a world with no draw list, or
/// with a list that has no shapes, gets a handle whose calls are empty.
pub const Shapes = struct {
    /// The run-time switch. While false nothing is appended and nothing is drawn.
    enabled: bool = true,
    /// Width of a line in points of the 1280 x 720 base canvas.
    line_width: f32 = 1.5,
    lists: std.ArrayList(*List) = .empty,
    tick_no: u32 = 0,
    in_tick: bool = false,
    warned: bool = false,
    frame_lines: std.ArrayList(Line) = .empty,

    /// The shapes of the run that draws `w`, or null when no run does.
    pub fn of(w: *const ecs.World) ?*Shapes {
        return (w.draw orelse return null).debug;
    }

    /// The lists of worlds that are still alive stop taking shapes.
    pub fn deinit(s: *Shapes) void {
        for (s.lists.items) |l| l.owner = null;
        s.lists.deinit(gpa);
        s.frame_lines.deinit(gpa);
        s.* = .{};
    }

    /// The app loop calls `beginTick` and `endTick` around every tick: lifetimes count them.
    pub fn beginTick(s: *Shapes) void {
        s.tick_no +%= 1;
        s.in_tick = true;
        for (s.lists.items) |l| {
            l.tick_no = s.tick_no;
            l.in_tick = true;
        }
    }

    pub fn endTick(s: *Shapes) void {
        s.in_tick = false;
        for (s.lists.items) |l| l.in_tick = false;
    }

    /// Merges every list and lays out what this frame draws. `gfx.endFrame` calls it; the slices are
    /// valid until the next call.
    pub fn collect(s: *Shapes) Frame {
        var f: Frame = .{ .line_width = s.line_width };
        if (!compiled) return f;
        s.frame_lines.clearRetainingCapacity();
        if (!s.enabled) return f;
        for (s.lists.items) |l| {
            l.merge();
            l.prune(.{ .frame_over = false });
        }
        for (0..2) |d| {
            f.first[d] = @intCast(s.frame_lines.items.len);
            for ([2]u8{ 0, 1 }) |scene| {
                for (s.lists.items) |l| for (l.kept[d].items) |ln| {
                    if ((ln.scene_only != 0) != (scene != 0)) continue;
                    s.frame_lines.append(gpa, ln) catch @panic("debug: out of memory");
                    if (d == 0 and ln.depth != 0) {
                        f.depth[1] = true;
                        if (scene == 0) f.depth[0] = true;
                    }
                };
                const n: u32 = @as(u32, @intCast(s.frame_lines.items.len)) - f.first[d];
                if (scene == 0) f.game[d] = n else f.all[d] = n;
            }
        }
        f.lines = s.frame_lines.items;
        return f;
    }

    /// Ends a frame: drops the shapes that lived for it and the ones whose ticks are over.
    pub fn frameDone(s: *Shapes) void {
        if (!compiled) return;
        for (s.lists.items) |l| {
            l.merge();
            l.prune(.{ .frame_over = true });
        }
    }
};

pub const Style = struct {
    color: m.Color = .{ .r = 0.2, .g = 1, .b = 0.3 },
    /// 3D only: hidden behind the opaque meshes of the scene. False draws on top of them.
    depth_test: bool = true,
    /// How many ticks the shape stays. 0 is one frame: a shape appended during a tick stays until
    /// the next tick starts, a shape appended while recording a frame is drawn in that frame only.
    ticks: u32 = 0,
};

pub const Dim = enum(u1) { d3, d2 };

/// One segment as the list stores it. 2D segments have z = 0.
pub const Line = extern struct {
    a: [3]f32,
    b: [3]f32,
    color: [4]u8,
    /// 255 when the segment is depth tested.
    depth: u8,
    scene_only: u8,
    frame_only: u8,
    pad: u8 = 0,
    born: u32,
    ticks: u32,

    fn less(_: void, x: Line, y: Line) bool {
        return std.mem.order(u8, std.mem.asBytes(&x), std.mem.asBytes(&y)) == .lt;
    }
};

comptime {
    std.debug.assert(@offsetOf(Line, "born") == 32);
}

const circle_segments = 32;

const Buf = struct {
    pending: [2]std.ArrayList(Line) align(64) = .{ .empty, .empty },
    unordered: bool = false,
};

/// The list of a world. One buffer per thread of the world's pool takes the appends, so parallel
/// systems need no lock. `lines` and the frame merge them: buffers are joined in thread order and,
/// when a parallel job appended, the joined segments are sorted by their bytes, so the result is
/// the same for any worker count and any thread timing.
pub const List = struct {
    bufs: []Buf = &.{},
    kept: [2]std.ArrayList(Line) = .{ .empty, .empty },
    owner: ?*Shapes = null,
    tick_no: u32 = 0,
    in_tick: bool = false,
    /// Shapes appended while this is true are drawn by an editor's Scene view only. Set through
    /// `Draw.beginSceneView` and `endSceneView`.
    scene_view_only: bool = false,

    pub fn deinit(l: *List) void {
        if (l.owner) |s| for (s.lists.items, 0..) |p, i| if (p == l) {
            _ = s.lists.swapRemove(i);
            break;
        };
        for (l.bufs) |*b| for (&b.pending) |*p| p.deinit(gpa);
        if (l.bufs.len > 0) gpa.free(l.bufs);
        for (&l.kept) |*k| k.deinit(gpa);
        l.* = .{};
    }

    fn merge(l: *List) void {
        var unordered = false;
        for (l.bufs) |b| unordered = unordered or b.unordered;
        for (0..2) |d| {
            const start = l.kept[d].items.len;
            for (l.bufs) |*b| {
                l.kept[d].appendSlice(gpa, b.pending[d].items) catch @panic("debug: out of memory");
                b.pending[d].clearRetainingCapacity();
            }
            if (unordered) std.sort.pdq(Line, l.kept[d].items[start..], {}, Line.less);
        }
        for (l.bufs) |*b| b.unordered = false;
    }

    fn prune(l: *List, o: struct { frame_over: bool }) void {
        for (&l.kept) |*k| {
            var n: usize = 0;
            for (k.items) |ln| {
                const alive = if (ln.frame_only != 0) !o.frame_over else l.tick_no -% ln.born < @max(ln.ticks, 1);
                if (!alive) continue;
                k.items[n] = ln;
                n += 1;
            }
            k.shrinkRetainingCapacity(n);
        }
    }

    /// The handle for a system that takes `ecs.Res(debug.List)`, which lets it run beside other systems.
    pub fn from(l: *const List) Draw {
        if (!compiled) return .{};
        const s = l.owner orelse return .{ .list = null };
        return .{ .list = if (s.enabled) @constCast(l) else null, .unordered = true };
    }
};

/// Gives `w` its list in the shapes of the run that draws it. `of` does this on first use outside systems, so
/// a call is needed only when the first shape is drawn from a system. A world no run draws gets no list.
pub fn install(w: *ecs.World) void {
    if (!compiled or w.resource(List) != null) return;
    const s = Shapes.of(w) orelse return;
    const bufs = gpa.alloc(Buf, w.workerCount() + 1) catch @panic("debug: out of memory");
    for (bufs) |*b| b.* = .{};
    w.insertResource(List{ .bufs = bufs, .owner = s, .tick_no = s.tick_no, .in_tick = s.in_tick });
    s.lists.append(gpa, w.resource(List).?) catch @panic("debug: out of memory");
}

/// The handle to draw into the list of `w`. Cheap: make one where you draw.
pub fn of(w: *ecs.World) Draw {
    if (!compiled) return .{};
    if (w.resource(List)) |l| {
        const s = l.owner orelse return .{ .list = null };
        if (!s.enabled) return .{ .list = null };
        return .{ .list = l, .unordered = ecs.jobs.thread_index != 0 or !w.structuralChangeAllowed() };
    }
    const s = Shapes.of(w) orelse return .{ .list = null };
    if (!s.enabled) return .{ .list = null };
    if (ecs.jobs.thread_index != 0 or !w.structuralChangeAllowed()) {
        if (!s.warned) log.warn("debug: a system drew into a world without a debug list; call debug.install(&world) once before the systems run\n", .{});
        s.warned = true;
        return .{ .list = null };
    }
    install(w);
    return .{ .list = w.resource(List).?, .unordered = false };
}

/// The segments `w` holds now, merged. Valid until the next append.
pub fn lines(w: *ecs.World, dim: Dim) []const Line {
    if (!compiled) return &.{};
    const l = w.resource(List) orelse return &.{};
    l.merge();
    l.prune(.{ .frame_over = false });
    return l.kept[@backingInt(dim)].items;
}

pub fn clear(w: *ecs.World) void {
    if (!compiled) return;
    const l = w.resource(List) orelse return;
    l.merge();
    for (&l.kept) |*k| k.clearRetainingCapacity();
}

/// What a frame draws, for the line pass and for tests. `lines` holds the 3D segments, then the 2D
/// ones; in each, the segments every view draws come before the ones of the Scene view.
pub const Frame = struct {
    lines: []const Line = &.{},
    first: [2]u32 = .{ 0, 0 },
    game: [2]u32 = .{ 0, 0 },
    all: [2]u32 = .{ 0, 0 },
    /// A depth tested 3D segment is among the game's, and among all.
    depth: [2]bool = .{ false, false },
    /// `Shapes.line_width` when the frame was collected.
    line_width: f32 = 1.5,

    /// The segments of `dim` a view draws. `scene_view` adds the ones only an editor's Scene view shows.
    pub fn of(f: Frame, o: struct { dim: Dim, scene_view: bool }) []const Line {
        const d = @backingInt(o.dim);
        return f.lines[f.first[d]..][0..if (o.scene_view) f.all[d] else f.game[d]];
    }
};

fn rgba8(c: m.Color) [4]u8 {
    const v = [4]f32{ c.r, c.g, c.b, c.a };
    var out: [4]u8 = undefined;
    for (v, &out) |x, *o| o.* = @intFromFloat(@round(std.math.clamp(x, 0, 1) * 255));
    return out;
}

fn perpendicular(d: Vec3) Vec3 {
    const other: Vec3 = if (@abs(d.y) < 0.9) Vec3.up else Vec3.right;
    return d.cross(other).normalized();
}

/// Appends shapes to one world's list. Safe from parallel systems.
pub const Draw = struct {
    list: if (compiled) ?*List else void = if (compiled) null else no_value,
    unordered: if (compiled) bool else void = if (compiled) false else no_value,

    inline fn active(d: Draw) bool {
        return compiled and d.list != null;
    }

    /// From here to `endSceneView`, every shape appended to this world's list, through any handle, is drawn by an
    /// editor's Scene view only.
    pub fn beginSceneView(d: Draw) void {
        if (!compiled) return;
        if (d.list) |l| l.scene_view_only = true;
    }

    pub fn endSceneView(d: Draw) void {
        if (!compiled) return;
        if (d.list) |l| l.scene_view_only = false;
    }

    fn push(d: Draw, dim: Dim, a: Vec3, b: Vec3, s: Style) void {
        if (!compiled) return;
        const l = d.list orelse return;
        const t = ecs.jobs.thread_index;
        if (t >= l.bufs.len) return;
        const buf = &l.bufs[t];
        if (d.unordered or t != 0) buf.unordered = true;
        buf.pending[@backingInt(dim)].append(gpa, .{
            .a = .{ a.x, a.y, a.z },
            .b = .{ b.x, b.y, b.z },
            .color = rgba8(s.color),
            .depth = if (dim == .d3 and s.depth_test) 255 else 0,
            .scene_only = @intFromBool(l.scene_view_only),
            .frame_only = @intFromBool(!l.in_tick and s.ticks == 0),
            .born = l.tick_no,
            .ticks = s.ticks,
        }) catch @panic("debug: out of memory");
    }

    pub fn line(d: Draw, a: Vec3, b: Vec3, s: Style) void {
        d.push(.d3, a, b, s);
    }

    /// A line with a head at `to`, a fifth of its length.
    pub fn arrow(d: Draw, from_: Vec3, to: Vec3, s: Style) void {
        if (!d.active()) return;
        d.push(.d3, from_, to, s);
        const v = to.sub(from_);
        const len = v.length();
        if (len < 1e-6) return;
        const dir = v.scale(1 / len);
        const u = perpendicular(dir);
        const w = dir.cross(u);
        const back = to.sub(dir.scale(len * 0.2));
        const r = len * 0.07;
        for ([4]Vec3{ u, u.neg(), w, w.neg() }) |side| d.push(.d3, to, back.add(side.scale(r)), s);
    }

    pub fn box(d: Draw, b: Aabb, s: Style) void {
        d.orientedBox(b.center(), b.extents(), Quat.identity, s);
    }

    pub fn orientedBox(d: Draw, center: Vec3, half: Vec3, rot: Quat, s: Style) void {
        if (!d.active()) return;
        var cs: [8]Vec3 = undefined;
        for (0..8) |i| {
            const q = Vec3.v(if (i & 1 == 0) -half.x else half.x, if (i & 2 == 0) -half.y else half.y, if (i & 4 == 0) -half.z else half.z);
            cs[i] = center.add(rot.rotate(q));
        }
        const edges = [12][2]u3{ .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 6, 7 }, .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 }, .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 } };
        for (edges) |e| d.push(.d3, cs[e[0]], cs[e[1]], s);
    }

    /// A circle of radius `r` around `center`, in the plane `normal` stands on.
    pub fn circle(d: Draw, center: Vec3, normal: Vec3, r: f32, s: Style) void {
        if (!d.active()) return;
        const n = normal.normalized();
        const u = perpendicular(n);
        d.ring(.{ .center = center, .u = u, .v = n.cross(u), .r = r, .s = s });
    }

    fn ring(d: Draw, o: struct { center: Vec3, u: Vec3, v: Vec3, r: f32, s: Style }) void {
        var prev = o.center.add(o.u.scale(o.r));
        for (1..circle_segments + 1) |i| {
            const a = std.math.tau * @as(f32, @floatFromInt(i)) / circle_segments;
            const q = o.center.add(o.u.scale(@cos(a) * o.r)).add(o.v.scale(@sin(a) * o.r));
            d.push(.d3, prev, q, o.s);
            prev = q;
        }
    }

    pub fn sphere(d: Draw, center: Vec3, r: f32, s: Style) void {
        if (!d.active()) return;
        d.ring(.{ .center = center, .u = Vec3.right, .v = Vec3.up, .r = r, .s = s });
        d.ring(.{ .center = center, .u = Vec3.up, .v = .{ .z = 1 }, .r = r, .s = s });
        d.ring(.{ .center = center, .u = Vec3.right, .v = .{ .z = 1 }, .r = r, .s = s });
    }

    pub fn cross(d: Draw, p: Vec3, size: f32, s: Style) void {
        if (!d.active()) return;
        const h = size * 0.5;
        d.push(.d3, p.sub(Vec3.v(h, 0, 0)), p.add(Vec3.v(h, 0, 0)), s);
        d.push(.d3, p.sub(Vec3.v(0, h, 0)), p.add(Vec3.v(0, h, 0)), s);
        d.push(.d3, p.sub(Vec3.v(0, 0, h)), p.add(Vec3.v(0, 0, h)), s);
    }

    /// The points joined in order. `closed` joins the last to the first.
    pub fn polyline(d: Draw, o: struct { pts: []const Vec3, closed: bool, s: Style }) void {
        if (!d.active() or o.pts.len < 2) return;
        for (o.pts[0 .. o.pts.len - 1], o.pts[1..]) |a, b| d.push(.d3, a, b, o.s);
        if (o.closed) d.push(.d3, o.pts[o.pts.len - 1], o.pts[0], o.s);
    }

    fn push2(d: Draw, a: Vec2, b: Vec2, s: Style) void {
        d.push(.d2, .{ .x = a.x, .y = a.y }, .{ .x = b.x, .y = b.y }, s);
    }

    pub fn line2d(d: Draw, a: Vec2, b: Vec2, s: Style) void {
        d.push2(a, b, s);
    }

    pub fn arrow2d(d: Draw, from_: Vec2, to: Vec2, s: Style) void {
        if (!d.active()) return;
        d.push2(from_, to, s);
        const v = to.sub(from_);
        const len = v.length();
        if (len < 1e-6) return;
        const dir = v.scale(1 / len);
        const back = to.sub(dir.scale(len * 0.2));
        const side = dir.orthogonal().scale(len * 0.07);
        d.push2(to, back.add(side), s);
        d.push2(to, back.sub(side), s);
    }

    pub fn rect2d(d: Draw, r: m.Rect, s: Style) void {
        d.orientedRect2d(r.center(), r.size.scale(0.5), 0, s);
    }

    /// A rectangle with half sizes `half`, turned by `angle` radians about `center`.
    pub fn orientedRect2d(d: Draw, center: Vec2, half: Vec2, angle: f32, s: Style) void {
        if (!d.active()) return;
        const ax = Vec2.fromAngle(angle);
        const ay = ax.orthogonal();
        const x = ax.scale(half.x);
        const y = ay.scale(half.y);
        const cs = [4]Vec2{ center.sub(x).sub(y), center.add(x).sub(y), center.add(x).add(y), center.sub(x).add(y) };
        for (0..4) |i| d.push2(cs[i], cs[(i + 1) % 4], s);
    }

    pub fn circle2d(d: Draw, center: Vec2, r: f32, s: Style) void {
        if (!d.active()) return;
        var prev = center.add(m.v2(r, 0));
        for (1..circle_segments + 1) |i| {
            const a = std.math.tau * @as(f32, @floatFromInt(i)) / circle_segments;
            const q = center.add(m.v2(@cos(a) * r, @sin(a) * r));
            d.push2(prev, q, s);
            prev = q;
        }
    }

    pub fn cross2d(d: Draw, p: Vec2, size: f32, s: Style) void {
        if (!d.active()) return;
        const h = size * 0.5;
        d.push2(p.sub(m.v2(h, 0)), p.add(m.v2(h, 0)), s);
        d.push2(p.sub(m.v2(0, h)), p.add(m.v2(0, h)), s);
    }

    pub fn polyline2d(d: Draw, o: struct { pts: []const Vec2, closed: bool, s: Style }) void {
        if (!d.active() or o.pts.len < 2) return;
        for (o.pts[0 .. o.pts.len - 1], o.pts[1..]) |a, b| d.push2(a, b, o.s);
        if (o.closed) d.push2(o.pts[o.pts.len - 1], o.pts[0], o.s);
    }
};

const TestPos = struct { p: Vec3 };

fn testDrawOne(d: Draw, pos: *const TestPos) void {
    d.sphere(pos.p, 0.5, .{});
    d.arrow(pos.p, pos.p.add(Vec3.v(0, 1, 0)), .{ .depth_test = false });
    d.circle2d(m.v2(pos.p.x, pos.p.z), 3, .{ .ticks = 4 });
}

fn testSystem(q: ecs.Query(.{TestPos}), list: ecs.Res(List)) void {
    q.parEachCtx((list.get()).from(), testDrawOne);
}

fn testFill(alloc: std.mem.Allocator, threads: u32, out: *[2]std.ArrayList(Line)) !void {
    var shapes: Shapes = .{};
    defer shapes.deinit();
    var list: ecs.RenderList = .{ .gpa = alloc, .debug = &shapes };
    defer list.deinit();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = threads, .draw = &list });
    defer w.deinit();
    install(&w);
    for (0..6000) |i| {
        const f: f32 = @floatFromInt(i);
        _ = w.spawn(.{TestPos{ .p = Vec3.v(f, @mod(f, 7), -f * 0.5) }});
    }
    w.addSystem(.update, testSystem);
    of(&w).box(.{ .min = Vec3.v(0, 0, 0), .max = Vec3.v(1, 2, 3) }, .{});
    w.update(1.0 / 60.0);
    of(&w).cross(Vec3.v(1, 1, 1), 2, .{});
    for (0..2) |d| try out[d].appendSlice(alloc, lines(&w, @fromBackingInt(@intCast(d))));
}

test "debug: shapes appended from 0 and from 4 workers give the same list" {
    if (!compiled) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var one: [2]std.ArrayList(Line) = .{ .empty, .empty };
    var many: [2]std.ArrayList(Line) = .{ .empty, .empty };
    defer for (0..2) |d| {
        one[d].deinit(alloc);
        many[d].deinit(alloc);
    };
    try testFill(alloc, 0, &one);
    try testFill(alloc, 4, &many);
    try std.testing.expectEqual(@as(usize, 12 + 6000 * (96 + 5) + 3), one[0].items.len);
    try std.testing.expectEqual(@as(usize, 6000 * 32), one[1].items.len);
    for (0..2) |d| try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(one[d].items), std.mem.sliceAsBytes(many[d].items));
}

test "debug: a shape lives for a frame or for its ticks, and the Scene view's shapes stay out of the game's" {
    if (!compiled) return error.SkipZigTest;
    var shapes: Shapes = .{};
    defer shapes.deinit();
    var list: ecs.RenderList = .{ .gpa = std.testing.allocator, .debug = &shapes };
    defer list.deinit();
    var w = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .draw = &list });
    defer w.deinit();
    const d = of(&w);
    d.line(Vec3.v(0, 0, 0), Vec3.v(1, 0, 0), .{});
    d.line(Vec3.v(0, 0, 0), Vec3.v(0, 1, 0), .{ .ticks = 2, .depth_test = false });
    d.beginSceneView();
    d.line(Vec3.v(0, 0, 0), Vec3.v(0, 0, 1), .{});
    d.line2d(m.v2(0, 0), m.v2(4, 4), .{});
    d.endSceneView();

    var f = shapes.collect();
    try std.testing.expectEqual(@as(usize, 2), f.of(.{ .dim = .d3, .scene_view = false }).len);
    try std.testing.expectEqual(@as(usize, 3), f.of(.{ .dim = .d3, .scene_view = true }).len);
    try std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d2, .scene_view = false }).len);
    try std.testing.expectEqual(@as(usize, 1), f.of(.{ .dim = .d2, .scene_view = true }).len);
    try std.testing.expectEqual([2]bool{ true, true }, f.depth);
    shapes.frameDone();
    try std.testing.expectEqual(@as(usize, 1), lines(&w, .d3).len);

    shapes.beginTick();
    d.line(Vec3.v(0, 0, 0), Vec3.v(2, 0, 0), .{});
    shapes.endTick();
    shapes.frameDone();
    try std.testing.expectEqual(@as(usize, 2), lines(&w, .d3).len);
    shapes.frameDone();
    try std.testing.expectEqual(@as(usize, 2), lines(&w, .d3).len);
    shapes.beginTick();
    shapes.endTick();
    f = shapes.collect();
    try std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d3, .scene_view = true }).len);
    try std.testing.expectEqual([2]bool{ false, false }, f.depth);

    shapes.enabled = false;
    of(&w).line(Vec3.v(0, 0, 0), Vec3.v(3, 0, 0), .{});
    shapes.enabled = true;
    try std.testing.expectEqual(@as(usize, 0), lines(&w, .d3).len);
}
