//! ECS benchmark. Every scenario runs in its own profiler zone, one profiler frame per repetition,
//! and the report (the same format as an example's `--bench`) goes to the path in argv[1]
//! (default zig-out/bench/ecs.json). Run with `zig build -Doptimize=ReleaseFast ecs-bench`.
const builtin = @import("builtin");
const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;
const prof = e.profiler;
const fileio = e.fileio;

const Vec3 = struct { x: f32, y: f32, z: f32 };
const Position = struct { v: Vec3 };
const Velocity = struct { v: Vec3 };
const Tag = struct {};

const Rotor = struct {
    speed: f32,
    angle: f32 = 0,
    pub fn update(self: *Rotor, go: ecs.GameObject) void {
        self.angle += self.speed * go.dt();
    }
};

const physics2d = e.physics2d;
const transform = e.transform;

/// 100k entities in trees of three levels (1 root, 4 children, 16 grandchildren): the cost of
/// `transform.propagate2D` for the first pass (depths are worked out), a steady tick, and a tick where
/// every root moved. Printed in ms, and written to the report as zones.
fn benchTransforms(stats: *prof.Stats, alloc: std.mem.Allocator, comptime name: []const u8, threads: ?u32) !void {
    var world = try ecs.World.init(.{ .gpa = alloc, .threads = threads, .draw = null });
    defer world.deinit();
    const w = &world;
    transform.install2D(w);
    // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
    const T = transform.Transform2D;
    const trees = 4762;
    var roots: [trees]ecs.Entity = undefined;
    for (0..trees) |t| {
        const tf: f32 = @floatFromInt(t);
        const r = w.spawn(.{T{ .pos = .{ .x = tf, .y = 0 }, .rot = 0.1 }});
        roots[t] = r;
        for (0..4) |c| {
            const cf: f32 = @floatFromInt(c);
            const ch = w.spawn(.{ T{ .pos = .{ .x = cf * 10, .y = 5 }, .rot = 0.05 }, transform.ChildOf{ .parent = r } });
            for (0..4) |g| {
                const gf: f32 = @floatFromInt(g);
                _ = w.spawn(.{ T{ .pos = .{ .x = gf, .y = 2 }, .scale = .{ .x = 1.1, .y = 1.1 } }, transform.ChildOf{ .parent = ch } });
            }
        }
    }
    transform.ensureGlobals2D(w);
    w.sync();
    const n = w.entityCount();
    const t0 = nowMs();
    transform.propagate2D(w);
    const first = nowMs() - t0;
    for (0..5) |_| transform.propagate2D(w);
    const reps = 100;
    stats.frameBegin();
    const z = prof.zone(name);
    const t1 = nowMs();
    for (0..reps) |_| transform.propagate2D(w);
    const steady = (nowMs() - t1) / reps;
    z.end();
    stats.frameEnd();
    const t2 = nowMs();
    for (0..reps) |k| {
        const kf: f32 = @floatFromInt(k);
        for (roots) |r| w.get(T, r).?.pos.y = kf;
        transform.propagate2D(w);
    }
    const moving = (nowMs() - t2) / reps;
    const gtop = w.get(transform.GlobalTransform2D, roots[trees - 1]).?;
    if (!(gtop.pos.y == 99)) {
        e.log.err("ecs-bench: transform check failed ({d})\n", .{gtop.pos.y});
        std.process.exit(1);
    }
    e.log.out("ecs-bench: {s}: {d} entities, 3 levels: first pass {d:.2} ms, steady {d:.2} ms, every root moved {d:.2} ms\n", .{ name, n, first, steady, moving });
}

const build_name = switch (builtin.mode) {
    .Debug => "Debug",
    .ReleaseSafe => "ReleaseSafe",
    .ReleaseFast => "ReleaseFast",
    .ReleaseSmall => "ReleaseSmall",
};

const n_big = 1_000_000;
const n_tag = 100_000;
const n_scripts = 10_000;

fn step(dt: f32, p: *Position, v: Velocity) void {
    p.v.x += v.v.x * dt;
    p.v.y += v.v.y * dt;
    p.v.z += v.v.z * dt;
}

fn spawnAll(w: *ecs.World, out: []ecs.Entity) void {
    for (out, 0..) |*ent, i| {
        const f: f32 = @floatFromInt(i & 1023);
        ent.* = w.spawn(.{ Position{ .v = .{ .x = f, .y = 0, .z = 0 } }, Velocity{ .v = .{ .x = 1, .y = 0.5, .z = 0.25 } } });
    }
}

fn frame(stats: *prof.Stats, comptime name: []const u8, comptime body: anytype, args: anytype) void {
    stats.frameBegin();
    const z = prof.zone(name);
    @call(.auto, body, args);
    z.end();
    stats.frameEnd();
}

fn runEach(q: Q, dt: f32) void {
    q.eachCtx(dt, step);
}
noinline fn runChunks(q: Q, dtv: f32) void {
    var it = q.chunks();
    while (it.next()) |ch| {
        const ps = ch.slice(Position);
        const vs = ch.slice(Velocity);
        for (ps, vs) |*p, v| {
            p.v.x += v.v.x * dtv;
            p.v.y += v.v.y * dtv;
            p.v.z += v.v.z * dtv;
        }
    }
}
fn runParEach(q: Q, dt: f32) void {
    q.parEachCtx(dt, step);
}
noinline fn runSoa(pos: []Vec3, vel: []const Vec3, dtv: f32) void {
    for (pos, vel) |*p, v| {
        p.x += v.x * dtv;
        p.y += v.y * dtv;
        p.z += v.z * dtv;
    }
}
const Lanes = struct { px: []f32, py: []f32, pz: []f32, vx: []f32, vy: []f32, vz: []f32 };
noinline fn runLanes(l: Lanes, dtv: f32) void {
    for (l.px, l.py, l.pz, l.vx, l.vy, l.vz) |*x, *y, *z, vx, vy, vz| {
        x.* += vx * dtv;
        y.* += vy * dtv;
        z.* += vz * dtv;
    }
}
fn destroyAll(w: *ecs.World, es: []const ecs.Entity) void {
    for (es) |ent| w.destroy(ent);
}
fn addTags(w: *ecs.World, es: []const ecs.Entity) void {
    for (es) |ent| w.add(ent, Tag{});
}
fn removeTags(w: *ecs.World, es: []const ecs.Entity) void {
    for (es) |ent| w.remove(ent, Tag);
}
fn runScripts(w: *ecs.World, dt: f32) void {
    w.runPhase(.update, dt);
}

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Q = ecs.Query(.{ *Position, Velocity });

fn warm(n: usize, comptime body: anytype, args: anytype) void {
    for (0..n) |_| @call(.auto, body, args);
}

// ---------------------------------------------------------------------------------- physics

const BenchLayer = enum { world, body };
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const BL = physics2d.Layers(BenchLayer);
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const BenchCollider = BL.Collider2D;
const Walker = struct { dir: f32, dt: f32 };

fn benchMatrix() BL.Matrix {
    var mx = BL.Matrix.none();
    mx.collide(.body, .world);
    return mx;
}

/// Game-side logic of the character scenario: gravity, walking, turning at walls.
fn walk(b: *physics2d.Body2D, cs: physics2d.CharacterState2D, wk: *Walker) void {
    if (cs.on_wall) wk.dir = -wk.dir;
    b.velocity.x = wk.dir * 90;
    b.velocity.y += 900 * wk.dt;
}

fn tickWorld(w: *ecs.World, dt: f32) void {
    w.update(dt);
}

fn nowMs() f64 {
    return e.sokol.time.ms(e.sokol.time.now());
}

fn benchPile(stats: *prof.Stats, alloc: std.mem.Allocator, comptime name: []const u8, threads: ?u32, dt: f32) !void {
    var world = try ecs.World.init(.{ .gpa = alloc, .threads = threads, .draw = null });
    defer world.deinit();
    const w = &world;
    physics2d.install(w, .{ .layers = benchMatrix() });
    const cols = 100;
    const rows = 100;
    const pitch = 13.0;
    _ = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = 650, .y = 1700 } }, physics2d.Body2D{ .kind = .static }, BenchCollider{ .shape = .{ .box = .{ .x = 700, .y = 10 } }, .layer = .world } });
    _ = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = -10, .y = 900 } }, physics2d.Body2D{ .kind = .static }, BenchCollider{ .shape = .{ .box = .{ .x = 10, .y = 900 } }, .layer = .world } });
    _ = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = 1320, .y = 900 } }, physics2d.Body2D{ .kind = .static }, BenchCollider{ .shape = .{ .box = .{ .x = 10, .y = 900 } }, .layer = .world } });
    for (0..rows) |r| {
        for (0..cols) |c| {
            _ = w.spawn(.{
                physics2d.Transform2D{ .pos = .{ .x = 6 + @as(f32, @floatFromInt(c)) * pitch + @as(f32, @floatFromInt((r * 7) % 5)), .y = 1550 - @as(f32, @floatFromInt(r)) * pitch } },
                physics2d.Body2D{ .kind = .dynamic, .can_sleep = false },
                BenchCollider{ .shape = .{ .box = .{ .x = 5, .y = 5 } }, .layer = .body },
            });
        }
    }
    const p = w.resource(physics2d.Physics2D).?;
    // Let the boxes fall and pile up. Bodies never sleep here, so the last ticks measure a settled
    // pile that is still fully simulated, the worst case.
    for (0..30) |_| w.update(dt);
    const measured = 120;
    const t0 = nowMs();
    for (0..measured) |_| frame(stats, name, tickWorld, .{ w, dt });
    const avg = (nowMs() - t0) / measured;
    e.log.out("ecs-bench: {s}: {d} bodies, {d} awake, box2d workers {d}, avg tick {d:.3} ms over the last {d} ticks\n", .{ name, p.bodyCount(), p.awakeBodyCount(), p.box2d_workers, avg, measured });
}

fn benchCharacters(stats: *prof.Stats, alloc: std.mem.Allocator, comptime name: []const u8, threads: ?u32, dt: f32) !void {
    var world = try ecs.World.init(.{ .gpa = alloc, .threads = threads, .draw = null });
    defer world.deinit();
    const w = &world;
    physics2d.install(w, .{ .layers = benchMatrix() });
    w.addSystem(.update, struct {
        fn run(q: ecs.Query(.{ *physics2d.Body2D, physics2d.CharacterState2D, *Walker })) void {
            q.each(walk);
        }
    }.run);
    const width = 2000.0;
    _ = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = width / 2, .y = 110 } }, physics2d.Body2D{ .kind = .static }, BenchCollider{ .shape = .{ .box = .{ .x = width / 2 + 20, .y = 10 } }, .layer = .world } });
    _ = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = -10, .y = 0 } }, physics2d.Body2D{ .kind = .static }, BenchCollider{ .shape = .{ .box = .{ .x = 10, .y = 200 } }, .layer = .world } });
    _ = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = width + 10, .y = 0 } }, physics2d.Body2D{ .kind = .static }, BenchCollider{ .shape = .{ .box = .{ .x = 10, .y = 200 } }, .layer = .world } });
    for (0..20) |i| {
        _ = w.spawn(.{ physics2d.Transform2D{ .pos = .{ .x = 50 + @as(f32, @floatFromInt(i)) * 95, .y = 90 } }, physics2d.Body2D{ .kind = .static }, BenchCollider{ .shape = .{ .box = .{ .x = 6, .y = 12 } }, .layer = .world } });
    }
    for (0..1000) |i| {
        _ = w.spawn(.{
            physics2d.Transform2D{ .pos = .{ .x = 10 + @as(f32, @floatFromInt(i)) * 1.99, .y = 60 } },
            physics2d.Body2D{ .kind = .character },
            physics2d.CharacterState2D{},
            BenchCollider{ .shape = .{ .capsule = .{ .a = .{ .y = -8 }, .b = .{ .y = 8 }, .radius = 6 } }, .offset = .{ .y = -14 }, .layer = .body },
            Walker{ .dir = if (i % 2 == 0) 1 else -1, .dt = dt },
        });
    }
    for (0..180) |_| w.update(dt);
    const measured = 240;
    const t0 = nowMs();
    for (0..measured) |_| frame(stats, name, tickWorld, .{ w, dt });
    const avg = (nowMs() - t0) / measured;
    var floor_n: usize = 0;
    var cq = w.query(.{physics2d.CharacterState2D});
    var it = cq.chunks();
    while (it.next()) |ch| {
        for (ch.slice(physics2d.CharacterState2D)) |cs| floor_n += @intFromBool(cs.on_floor);
    }
    if (floor_n < 900) {
        e.log.err("ecs-bench: character check failed ({d} of 1000 on the floor)\n", .{floor_n});
        std.process.exit(1);
    }
    e.log.out("ecs-bench: {s}: 1000 characters ({d} on the floor), {d} workers, avg tick {d:.3} ms over the last {d} ticks\n", .{ name, floor_n, w.workerCount(), avg, measured });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const out_path: []const u8 = if (args.len > 1) args[1] else "zig-out/bench/ecs.json";
    const alloc = fileio.alloc;
    const stats = try prof.Stats.create(.{ .gpa = alloc });
    defer stats.destroy();
    var dt: f32 = 1.0 / 60.0;
    std.mem.doNotOptimizeAway(&dt);

    var world = try ecs.World.init(.{ .gpa = alloc, .threads = null, .draw = null });
    defer world.deinit();
    const w = &world;
    e.log.out("ecs-bench: {s}, {d} workers, entity {d} bit, chunk {d} KiB\n", .{ build_name, w.workerCount(), @bitSizeOf(ecs.Entity), ecs.config.chunk_size / 1024 });

    const es = try alloc.alloc(ecs.Entity, n_big);
    defer alloc.free(es);

    // Spawn and destroy 1M entities.
    warm(1, spawnAll, .{ w, es });
    warm(1, destroyAll, .{ w, es });
    for (0..8) |_| {
        frame(stats, "spawn_1m", spawnAll, .{ w, es });
        frame(stats, "destroy_1m", destroyAll, .{ w, es });
    }

    // Iterate 1M entities.
    spawnAll(w, es);
    const q = w.query(.{ *Position, Velocity });
    warm(3, runEach, .{ q, dt });
    warm(3, runParEach, .{ q, dt });
    for (0..40) |_| frame(stats, "iterate_each_1t", runEach, .{ q, dt });
    for (0..40) |_| frame(stats, "iterate_chunks_1t", runChunks, .{ q, dt });
    for (0..40) |_| frame(stats, "iterate_parEach", runParEach, .{ q, dt });

    // Baselines: the same update on plain arrays.
    const pos = try alloc.alloc(Vec3, n_big);
    defer alloc.free(pos);
    const vel = try alloc.alloc(Vec3, n_big);
    defer alloc.free(vel);
    for (pos, vel, 0..) |*p, *v, i| {
        p.* = .{ .x = @floatFromInt(i & 1023), .y = 0, .z = 0 };
        v.* = .{ .x = 1, .y = 0.5, .z = 0.25 };
    }
    warm(3, runSoa, .{ pos, vel, dt });
    for (0..40) |_| frame(stats, "baseline_arrays_1t", runSoa, .{ pos, vel, dt });
    const lane_mem = try alloc.alloc(f32, 6 * n_big);
    defer alloc.free(lane_mem);
    @memset(lane_mem, 1);
    const lanes: Lanes = .{
        .px = lane_mem[0 * n_big ..][0..n_big],
        .py = lane_mem[1 * n_big ..][0..n_big],
        .pz = lane_mem[2 * n_big ..][0..n_big],
        .vx = lane_mem[3 * n_big ..][0..n_big],
        .vy = lane_mem[4 * n_big ..][0..n_big],
        .vz = lane_mem[5 * n_big ..][0..n_big],
    };
    warm(3, runLanes, .{ lanes, dt });
    for (0..40) |_| frame(stats, "baseline_lanes_1t", runLanes, .{ lanes, dt });

    // Position.x started at (i & 1023) and every pass adds 1 * dt.
    const probe = w.get(Position, es[1]).?.v.x;
    if (!(probe > 1.5)) {
        e.log.err("ecs-bench: iteration check failed ({d})\n", .{probe});
        std.process.exit(1);
    }
    destroyAll(w, es);

    // Archetype moves: add and remove a tag on 100k entities.
    const small = es[0..n_tag];
    spawnAll(w, small);
    warm(1, addTags, .{ w, small });
    warm(1, removeTags, .{ w, small });
    for (0..10) |_| {
        frame(stats, "tag_add_100k", addTags, .{ w, small });
        frame(stats, "tag_remove_100k", removeTags, .{ w, small });
    }
    destroyAll(w, small);

    // 10k scripts with an update hook.
    for (0..n_scripts) |i| _ = w.spawn(.{Rotor{ .speed = @floatFromInt(i & 7) }});
    warm(3, runScripts, .{ w, dt });
    for (0..100) |_| frame(stats, "scripts_update_10k", runScripts, .{ w, dt });

    // Sanity: the loops above really did the work.
    const rq = w.query(.{Rotor});
    // 3 warmup + 100 measured update phases, each adds speed * dt.
    const updates: f32 = 103;
    var checked: usize = 0;
    var angle_sum: f64 = 0;
    var it = rq.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Rotor)) |r| {
            const want = r.speed * dt * updates;
            if (@abs(r.angle - want) > want * 1e-3 + 1e-6) {
                e.log.err("ecs-bench: script check failed (angle {d}, want {d})\n", .{ r.angle, want });
                std.process.exit(1);
            }
            angle_sum += r.angle;
            checked += 1;
        }
    }
    if (checked != n_scripts) {
        e.log.err("ecs-bench: script check failed ({d} of {d})\n", .{ checked, n_scripts });
        std.process.exit(1);
    }
    e.log.out("ecs-bench: script check ok, {d} hooks ran {d:.0} times each, total angle {d:.1}\n", .{ checked, updates, angle_sum });

    // Physics: a pile of 10k dynamic boxes and 1000 character bodies, without and with workers.
    try benchPile(stats, alloc, "physics_pile_10k_0w", 0, dt);
    try benchPile(stats, alloc, "physics_pile_10k_nw", null, dt);
    try benchCharacters(stats, alloc, "physics_characters_1000_0w", 0, dt);
    try benchCharacters(stats, alloc, "physics_characters_1000_nw", null, dt);

    try benchTransforms(stats, alloc, "transform_100k_0w", 0);
    try benchTransforms(stats, alloc, "transform_100k_nw", null);

    const buf = try alloc.alloc(u8, 256 * 1024);
    defer alloc.free(buf);
    var wr = std.Io.Writer.fixed(buf);
    try stats.writeReport(&wr, .{
        .build = build_name,
        .backend = "ecs",
        .resolution = .{ .w = 0, .h = 0 },
        .truncated = false,
    });
    var path_buf: [1024]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, "{s}", .{out_path}, 0);
    fileio.makeParentDirs(path);
    if (!fileio.writeFile(path, wr.buffered())) {
        e.log.err("ecs-bench: cannot write {s}\n", .{out_path});
        std.process.exit(1);
    }
    e.log.out("ecs-bench: wrote {s}\n", .{out_path});
}
