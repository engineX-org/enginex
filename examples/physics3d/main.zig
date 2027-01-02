// zlinter-disable example_flag_parser - a headless trace and bench with no runner: it reads its own arguments
//! 3D physics demo: Jolt through `physics3d`, headless, with a trace that is the same on every run.
//!
//!   zig build physics3d -- [--ticks=1500] [--every=60] [--workers=N] [--seed=1]
//!   zig build -Doptimize=ReleaseFast physics3d-bench -- [--boxes=10000] [--characters=100] [--workers-list=0,3]
//!
//! The world: a floor, five ramps of 10 to 70 degrees with a character walking up each (the ones
//! over 50 degrees stop at the foot), a stair case with a landing, a sensor zone on the landing, a
//! steep ramp behind it, a stack of boxes and a hero who walks the scripted path: up the stairs,
//! through the zone, into the steep ramp. The trace prints positions every N ticks, the events when
//! they happen and a hash of everything at the end, so two runs (or two worker counts) can be
//! compared with `diff`.
//!
//! There is no window: the 3D renderer is a separate piece of work, and a debug view of a 3D scene on the
//! 2D canvas would say less than the trace does.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const ecs = e.ecs;
const p3 = e.physics3d;
const stm = e.sokol.time;

const Vec3 = p3.Vec3;
const Entity = ecs.Entity;
const Transform3D = p3.Transform3D;
const Body3D = p3.Body3D;
const CharacterState3D = p3.CharacterState3D;

const Layer = enum { world, player, crate, zone };
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const L = p3.Layers(Layer);
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = L.Collider3D;

const dt: f32 = 1.0 / 60.0;
const gravity: f32 = 9.81;

fn matrix() L.Matrix {
    var m = L.Matrix.none();
    m.collide(.player, .world);
    m.collide(.crate, .world);
    m.collide(.crate, .crate);
    m.collide(.player, .crate);
    m.collide(.player, .zone);
    m.collide(.crate, .zone);
    return m;
}

// ---------------------------------------------------------------------------------- output

const gpa = e.fileio.uncounted;

const Out = struct {
    buf: std.ArrayList(u8) = .empty,
    io: std.Io,

    fn say(self: *Out, comptime f: []const u8, args: anytype) void {
        var line: [512]u8 = undefined;
        const s = std.mem.print(&line, f, args) catch return;
        self.buf.appendSlice(gpa, s) catch @panic("oom");
        self.buf.append(gpa, '\n') catch @panic("oom");
        if (self.buf.items.len > 64 * 1024) self.flush();
    }

    fn flush(self: *Out) void {
        std.Io.File.stdout().writeStreamingAll(self.io, self.buf.items) catch |err| @panic(@errorName(err));
        self.buf.clearRetainingCapacity();
    }
};

// ---------------------------------------------------------------------------------- scene

fn staticBox(w: *ecs.World, c: Vec3, half: Vec3, rot: p3.Quat, layer: Layer) Entity {
    return w.spawn(.{
        Transform3D{ .pos = c, .rot = rot },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = half }, .layer = layer },
    });
}

/// A slab whose top surface rises from (x0, y0, z) at `deg` degrees towards +x.
fn ramp(o: struct { w: *ecs.World, x0: f32, y0: f32, z: f32, deg: f32, len: f32 }) Entity {
    const th = std.math.degreesToRadians(o.deg);
    const half_t: f32 = 0.1;
    const c: Vec3 = .{ .x = o.x0 + e.math.det.cos(th) * o.len / 2 + e.math.det.sin(th) * half_t, .y = o.y0 + e.math.det.sin(th) * o.len / 2 - e.math.det.cos(th) * half_t, .z = o.z };
    return staticBox(o.w, c, .{ .x = o.len / 2, .y = half_t, .z = 1.5 }, p3.Quat.axisAngle(.{ .z = 1 }, th), .world);
}

fn hero(w: *ecs.World, x: f32, y: f32, z: f32) Entity {
    return w.spawn(.{
        Transform3D{ .pos = .{ .x = x, .y = y, .z = z } },
        Body3D{ .kind = .character },
        CharacterState3D{},
        Collider{ .shape = .{ .capsule = .{ .half_height = 0.5, .radius = 0.3 } }, .offset = .{ .y = 0.8 }, .layer = .player },
    });
}

fn crate(w: *ecs.World, x: f32, y: f32, z: f32, half: f32) Entity {
    return w.spawn(.{
        Transform3D{ .pos = .{ .x = x, .y = y, .z = z } },
        Body3D{},
        Collider{ .shape = .{ .box = .{ .x = half, .y = half, .z = half } }, .layer = .crate },
    });
}

/// Gravity and a walking speed, as game code applies them before the tick.
fn drive(w: *ecs.World, h: Entity, vx: f32, vz: f32) void {
    const b = w.get(Body3D, h).?;
    b.velocity.x = vx;
    b.velocity.z = vz;
    b.velocity.y -= gravity * dt;
}

const Named = struct { e: Entity, name: []const u8 };

const Scene = struct {
    names: std.ArrayList(Named) = .empty,
    hero: Entity = undefined,
    walkers: [5]Entity = undefined,
    walker_deg: [5]f32 = .{ 10, 25, 40, 55, 70 },
    zone: Entity = undefined,
    stack: [10]Entity = undefined,
    sled: Entity = undefined,

    fn name(s: *const Scene, en: Entity) []const u8 {
        for (s.names.items) |n| if (n.e.eql(en)) return n.name;
        return "?";
    }

    fn label(s: *Scene, en: Entity, n: []const u8) void {
        s.names.append(gpa, .{ .e = en, .name = n }) catch @panic("oom");
    }
};

const walker_names = [_][]const u8{ "walker10", "walker25", "walker40", "walker55", "walker70" };
const stack_names = [_][]const u8{ "box0", "box1", "box2", "box3", "box4", "box5", "box6", "box7", "box8", "box9" };

fn build(w: *ecs.World, s: *Scene) void {
    const floor = staticBox(w, .{ .y = -0.5 }, .{ .x = 80, .y = 0.5, .z = 80 }, .identity, .world);
    s.label(floor, "floor");

    // Five ramp lanes along z, each 6 m long, from 10 to 70 degrees, a walker at the foot of each.
    for (s.walker_deg, 0..) |deg, i| {
        const z = -22.0 + @as(f32, @floatFromInt(i)) * 4.0;
        const r = ramp(.{ .w = w, .x0 = 2, .y0 = 0, .z = z, .deg = deg, .len = 6 });
        s.label(r, "ramp");
        s.walkers[i] = hero(w, 0, 0, z);
        s.label(s.walkers[i], walker_names[i]);
    }

    // The hero's lane at z = 0: eight stairs of 0.2 m, a landing with the sensor zone, a steep ramp.
    for (0..8) |i| {
        const f: f32 = @floatFromInt(i);
        const h = (f + 1) * 0.2;
        s.label(staticBox(w, .{ .x = 5.25 + f * 0.5, .y = h / 2, .z = 0 }, .{ .x = 0.25, .y = h / 2, .z = 2 }, .identity, .world), "step");
    }
    s.label(staticBox(w, .{ .x = 11, .y = 0.8, .z = 0 }, .{ .x = 3, .y = 0.8, .z = 2 }, .identity, .world), "landing"); // at 1.6 m, x 8 to 14
    s.zone = w.spawn(.{
        Transform3D{ .pos = .{ .x = 11, .y = 2.6, .z = 0 } },
        Body3D{ .kind = .static },
        Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 1, .z = 2 } }, .layer = .zone, .is_trigger = true },
    });
    s.label(s.zone, "zone");
    const steep = ramp(.{ .w = w, .x0 = 14, .y0 = 1.6, .z = 0, .deg = 65, .len = 6 });
    s.label(steep, "steep");
    s.hero = hero(w, 0, 0, 0);
    s.label(s.hero, "hero");

    // A stack of ten boxes beside the stairs, dropped a little apart so that it settles.
    for (&s.stack, 0..) |*b, i| {
        b.* = crate(w, 5, 0.5 + @as(f32, @floatFromInt(i)) * 1.05, 8, 0.5);
        s.label(b.*, stack_names[i]);
    }

    s.sled = w.spawn(.{
        Transform3D{ .pos = .{ .x = -10, .y = 0.5, .z = 12 } },
        Body3D{ .lock_rotation = .{ .x = true, .z = true } },
        Collider{ .shape = .{ .box = .{ .x = 0.5, .y = 0.5, .z = 0.5 } }, .layer = .crate },
    });
    s.label(s.sled, "sled");
}

// ---------------------------------------------------------------------------------- run

fn posOf(w: *ecs.World, en: Entity) Vec3 {
    return w.get(Transform3D, en).?.pos;
}

fn hashPositions(w: *ecs.World, s: *const Scene, h: *std.hash.Wyhash) void {
    var it = w.query(.{Transform3D}).chunks();
    _ = s;
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Transform3D)) |en, t| {
            h.update(std.mem.asBytes(&en.toBits()));
            h.update(std.mem.asBytes(&t.pos));
            h.update(std.mem.asBytes(&t.rot));
        }
    }
}

fn traceLine(out: *Out, w: *ecs.World, s: *const Scene, tick_n: u32) void {
    const h = posOf(w, s.hero);
    const hs = w.get(CharacterState3D, s.hero).?;
    out.say("t={d:0>5} hero ({d:.3}, {d:.3}, {d:.3}) ground={s} air={d:.2} wall={}", .{ tick_n, h.x, h.y, h.z, @tagName(hs.ground), hs.air_time, hs.on_wall });
    var buf: [200]u8 = undefined;
    var n: usize = 0;
    for (s.walkers, 0..) |wk, i| {
        const p = posOf(w, wk);
        const part = std.mem.print(buf[n..], " {d:.0}deg=({d:.2},{d:.2})", .{ s.walker_deg[i], p.x, p.y }) catch break;
        n += part.len;
    }
    out.say("        walkers{s}", .{buf[0..n]});
    const top = posOf(w, s.stack[s.stack.len - 1]);
    const p = w.resource(p3.Physics3D).?;
    out.say("        stack top y={d:.3}  awake bodies={d}/{d}", .{ top.y, p.awakeBodyCount(), p.bodyCount() });
    const sled = w.get(Transform3D, s.sled).?;
    out.say("        sled ({d:.3}, {d:.3}, {d:.3}) up.y={d:.4}", .{ sled.pos.x, sled.pos.y, sled.pos.z, sled.rot.rotate(.up).y });
}

fn argValue(args: []const [:0]const u8, name: []const u8) ?[:0]const u8 {
    for (args[1..]) |a| {
        if (a.len > name.len + 3 and std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a[2 + name.len] == '=') return a[3 + name.len ..];
    }
    return null;
}

fn argInt(args: []const [:0]const u8, name: []const u8, default: u32) u32 {
    const v = argValue(args, name) orelse return default;
    return std.fmt.parseInt(u32, v, 10) catch default;
}

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

fn runDemo(out: *Out, args: []const [:0]const u8) !void {
    const ticks = argInt(args, "ticks", 1500);
    const every = @max(1, argInt(args, "every", 60));
    const threads: ?u32 = if (argValue(args, "workers")) |v| (std.fmt.parseInt(u32, v, 10) catch null) else null;
    var w = try ecs.World.init(.{ .gpa = gpa, .threads = threads, .link = null });
    defer w.deinit();
    p3.install(&w, .{ .layers = matrix() });
    var s: Scene = .{};
    build(&w, &s);

    out.say("physics3d demo: {d} ticks of 1/60 s", .{ticks});
    log.info("physics3d demo: {d} Jolt thread(s)\n", .{w.resource(p3.Physics3D).?.workers});
    var hash = std.hash.Wyhash.init(0);
    var i: u32 = 0;
    var stopped_since: ?u32 = null;
    var peak: [5]f32 = @splat(0);
    var collisions: ecs.Events(p3.Event).Cursor = .{};
    while (i < ticks) : (i += 1) {
        // The hero's script: walk +x. It climbs the stairs, crosses the zone and stops at the steep ramp.
        drive(&w, s.hero, 3, 0);
        for (s.walkers) |wk| drive(&w, wk, 3, 0);
        if (i < 120) {
            const sled = w.get(Body3D, s.sled).?;
            sled.addForceAt(.{ .force = .{ .x = -12000 }, .point = posOf(&w, s.sled).add(.{ .y = 0.5 }) });
            sled.addTorque(.{ .y = 8000 });
        }
        const before = posOf(&w, s.hero).x;
        defer for (s.walkers, 0..) |wk, k| {
            peak[k] = @max(peak[k], posOf(&w, wk).y);
        };
        w.update(dt);
        if (@abs(posOf(&w, s.hero).x - before) < 0.001) {
            if (stopped_since == null) stopped_since = i;
        } else stopped_since = null;

        for (w.resource(ecs.Events(p3.Event)).?.read(&collisions)) |ev| {
            out.say("t={d:0>5} {s} {s} {s}", .{ i, @tagName(ev.kind), s.name(ev.a), s.name(ev.b) });
        }
        if (i % every == 0) traceLine(out, &w, &s, i);
        if (i % 10 == 0) hashPositions(&w, &s, &hash);
    }
    traceLine(out, &w, &s, ticks);
    const hp = posOf(&w, s.hero);
    out.say("hero stopped at x={d:.3} y={d:.3} since t={d}", .{ hp.x, hp.y, stopped_since orelse ticks });
    for (s.walkers, 0..) |wk, k| {
        const p = posOf(&w, wk);
        out.say("walker {d:.0} deg: highest y={d:.3} final x={d:.3} {s}", .{ s.walker_deg[k], peak[k], p.x, if (peak[k] > 0.3) "climbed the ramp" else "stopped at the foot" });
    }
    const sled = w.get(Transform3D, s.sled).?;
    if (sled.rot.rotate(.up).y < 0.999) {
        log.err("physics3d: the sled tipped over: its up axis has y {d:.4}, want at least 0.999\n", .{sled.rot.rotate(.up).y});
        return error.SledTipped;
    }
    out.say("done ticks={d} hash=0x{x:0>16}", .{ ticks, hash.final() });
}

// ---------------------------------------------------------------------------------- bench

const BenchResult = struct { avg: f64, p50: f64, p95: f64, max: f64, bodies: usize };

fn benchOnce(boxes: u32, characters: u32, workers: u32, ticks: u32) !BenchResult {
    var w = try ecs.World.init(.{ .gpa = gpa, .threads = workers, .link = null });
    defer w.deinit();
    p3.install(&w, .{ .layers = matrix(), .max_bodies = boxes + characters * 2 + 64 });
    _ = staticBox(&w, .{ .y = -0.5 }, .{ .x = 300, .y = 0.5, .z = 300 }, .identity, .world);
    // Boxes in towers: columns of 25 that topple and pile up.
    var rng = std.Random.DefaultPrng.init(1);
    const r = rng.random();
    const per_col: u32 = 25;
    const cols = (boxes + per_col - 1) / per_col;
    const side: u32 = @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(cols)))));
    var n: u32 = 0;
    while (n < boxes) : (n += 1) {
        const col = n / per_col;
        const k = n % per_col;
        const cx: f32 = @floatFromInt(col % side);
        const cz: f32 = @floatFromInt(col / side);
        _ = crate(&w, cx * 1.6 - 60 + (r.float(f32) - 0.5) * 0.08, 0.5 + @as(f32, @floatFromInt(k)) * 1.02, cz * 1.6 - 60 + (r.float(f32) - 0.5) * 0.08, 0.5);
    }
    // Characters on an open patch, each walking in its own circle.
    var chars: std.ArrayList(Entity) = .empty;
    defer chars.deinit(gpa);
    var c: u32 = 0;
    while (c < characters) : (c += 1) {
        const x: f32 = @floatFromInt(c % 10);
        const z: f32 = @floatFromInt(c / 10);
        try chars.append(gpa, hero(&w, 70 + x * 3, 0, -20 + z * 3));
    }
    const steps_total = ticks + 30;
    var times = try gpa.alloc(f64, ticks);
    defer gpa.free(times);
    var tk: u32 = 0;
    while (tk < steps_total) : (tk += 1) {
        const ang = @as(f32, @floatFromInt(tk)) * 0.03;
        for (chars.items, 0..) |ch, k| {
            const ph = ang + @as(f32, @floatFromInt(k));
            drive(&w, ch, e.math.det.cos(ph) * 2, e.math.det.sin(ph) * 2);
        }
        const t0 = stm.now();
        w.update(dt);
        const ms = stm.ms(stm.since(t0));
        if (tk >= 30) times[tk - 30] = ms;
    }
    std.mem.sort(f64, times, {}, std.sort.asc(f64));
    var sum: f64 = 0;
    for (times) |t| sum += t;
    return .{
        .avg = sum / @as(f64, @floatFromInt(ticks)),
        .p50 = times[ticks / 2],
        .p95 = times[ticks * 95 / 100],
        .max = times[ticks - 1],
        .bodies = w.resource(p3.Physics3D).?.bodyCount(),
    };
}

fn runBench(out: *Out, args: []const [:0]const u8) !void {
    const boxes = argInt(args, "boxes", 10_000);
    const characters = argInt(args, "characters", 100);
    const ticks = argInt(args, "ticks", 300);
    const list = argValue(args, "workers-list") orelse "0,3";
    out.say("physics3d bench: {d} dynamic boxes (towers of 25), {d} characters, {d} ticks after a 30 tick warmup", .{ boxes, characters, ticks });
    out.say("{s:>8} {s:>8} {s:>9} {s:>9} {s:>9} {s:>9} {s:>8}", .{ "workers", "threads", "avg ms", "p50 ms", "p95 ms", "max ms", "bodies" });
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |tok| {
        const wk = std.fmt.parseInt(u32, tok, 10) catch continue;
        const res = try benchOnce(boxes, characters, wk, ticks);
        out.say("{d:>8} {d:>8} {d:>9.3} {d:>9.3} {d:>9.3} {d:>9.3} {d:>8}", .{ wk, wk + 1, res.avg, res.p50, res.p95, res.max, res.bodies });
        out.flush();
    }
}

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    var out: Out = .{ .io = init_.io };
    e.clock.ensure();
    if (hasFlag(args, "bench")) try runBench(&out, args) else try runDemo(&out, args);
    out.flush();
}
