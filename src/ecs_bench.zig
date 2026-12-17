//! ECS benchmark. Every scenario runs in its own profiler zone, one profiler frame per repetition,
//! and the report (the same format as `courier --bench`) goes to the path in argv[1]
//! (default zig-out/bench/ecs.json). Run with `zig build -Doptimize=ReleaseFast ecs-bench`.
const std = @import("std");
const builtin = @import("builtin");
const engine = @import("engine");

const ecs = engine.ecs;
const prof = engine.profiler;
const fileio = engine.fileio;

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

const build_name = switch (builtin.mode) {
    .Debug => "Debug",
    .ReleaseSafe => "ReleaseSafe",
    .ReleaseFast => "ReleaseFast",
    .ReleaseSmall => "ReleaseSmall",
};

const n_big = 1_000_000;
const n_tag = 100_000;
const n_scripts = 10_000;

var dt: f32 = 1.0 / 60.0; // runtime value so the compiler cannot fold the update away

fn step(p: *Position, v: Velocity) void {
    p.v.x += v.v.x * dt;
    p.v.y += v.v.y * dt;
    p.v.z += v.v.z * dt;
}

fn spawnAll(w: *ecs.World, out: []ecs.Entity) void {
    for (out, 0..) |*e, i| {
        const f: f32 = @floatFromInt(i & 1023);
        e.* = w.spawn(.{ Position{ .v = .{ .x = f, .y = 0, .z = 0 } }, Velocity{ .v = .{ .x = 1, .y = 0.5, .z = 0.25 } } });
    }
}

fn frame(comptime name: []const u8, comptime body: anytype, args: anytype) void {
    prof.frameBegin();
    const z = prof.zone(name);
    @call(.auto, body, args);
    z.end();
    prof.frameEnd();
}

fn runEach(q: Q) void {
    q.each(step);
}
noinline fn runChunks(q: Q) void {
    const dtv = dt;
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
fn runParEach(q: Q) void {
    q.parEach(step);
}
noinline fn runSoa(pos: []Vec3, vel: []const Vec3) void {
    const dtv = dt;
    for (pos, vel) |*p, v| {
        p.x += v.x * dtv;
        p.y += v.y * dtv;
        p.z += v.z * dtv;
    }
}
const Lanes = struct { px: []f32, py: []f32, pz: []f32, vx: []f32, vy: []f32, vz: []f32 };
noinline fn runLanes(l: Lanes) void {
    const dtv = dt;
    for (l.px, l.py, l.pz, l.vx, l.vy, l.vz) |*x, *y, *z, vx, vy, vz| {
        x.* += vx * dtv;
        y.* += vy * dtv;
        z.* += vz * dtv;
    }
}
fn destroyAll(w: *ecs.World, es: []const ecs.Entity) void {
    for (es) |e| w.destroy(e);
}
fn addTags(w: *ecs.World, es: []const ecs.Entity) void {
    for (es) |e| w.add(e, Tag{});
}
fn removeTags(w: *ecs.World, es: []const ecs.Entity) void {
    for (es) |e| w.remove(e, Tag);
}
fn runScripts(w: *ecs.World) void {
    w.runPhase(.update, dt);
}

const Q = ecs.Query(.{ *Position, Velocity });

fn warm(n: usize, comptime body: anytype, args: anytype) void {
    for (0..n) |_| @call(.auto, body, args);
}

pub fn main(init: std.process.Init) !void {
    engine.sokol.time.setup();
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const out_path: []const u8 = if (args.len > 1) args[1] else "zig-out/bench/ecs.json";
    const alloc = fileio.alloc;

    var world = try ecs.World.init(alloc, .{ .threads = null });
    defer world.deinit();
    const w = &world;
    std.debug.print("ecs-bench: {s}, {d} workers, entity {d} bit, chunk {d} KiB\n", .{ build_name, w.workerCount(), @bitSizeOf(ecs.Entity), ecs.config.chunk_size / 1024 });

    const es = try alloc.alloc(ecs.Entity, n_big);
    defer alloc.free(es);

    // Spawn and destroy 1M entities.
    warm(1, spawnAll, .{ w, es });
    warm(1, destroyAll, .{ w, es });
    for (0..8) |_| {
        frame("spawn_1m", spawnAll, .{ w, es });
        frame("destroy_1m", destroyAll, .{ w, es });
    }

    // Iterate 1M entities.
    spawnAll(w, es);
    const q = w.query(.{ *Position, Velocity });
    warm(3, runEach, .{q});
    warm(3, runParEach, .{q});
    for (0..40) |_| frame("iterate_each_1t", runEach, .{q});
    for (0..40) |_| frame("iterate_chunks_1t", runChunks, .{q});
    for (0..40) |_| frame("iterate_parEach", runParEach, .{q});

    // Baselines: the same update on plain arrays.
    const pos = try alloc.alloc(Vec3, n_big);
    defer alloc.free(pos);
    const vel = try alloc.alloc(Vec3, n_big);
    defer alloc.free(vel);
    for (pos, vel, 0..) |*p, *v, i| {
        p.* = .{ .x = @floatFromInt(i & 1023), .y = 0, .z = 0 };
        v.* = .{ .x = 1, .y = 0.5, .z = 0.25 };
    }
    warm(3, runSoa, .{ pos, vel });
    for (0..40) |_| frame("baseline_arrays_1t", runSoa, .{ pos, vel });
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
    warm(3, runLanes, .{lanes});
    for (0..40) |_| frame("baseline_lanes_1t", runLanes, .{lanes});

    // Position.x started at (i & 1023) and every pass adds 1 * dt.
    const probe = w.get(Position, es[1]).?.v.x;
    if (!(probe > 1.5)) {
        std.debug.print("ecs-bench: iteration check failed ({d})\n", .{probe});
        std.process.exit(1);
    }
    destroyAll(w, es);

    // Archetype moves: add and remove a tag on 100k entities.
    const small = es[0..n_tag];
    spawnAll(w, small);
    warm(1, addTags, .{ w, small });
    warm(1, removeTags, .{ w, small });
    for (0..10) |_| {
        frame("tag_add_100k", addTags, .{ w, small });
        frame("tag_remove_100k", removeTags, .{ w, small });
    }
    destroyAll(w, small);

    // 10k scripts with an update hook.
    for (0..n_scripts) |i| _ = w.spawn(.{Rotor{ .speed = @floatFromInt(i & 7) }});
    warm(3, runScripts, .{w});
    for (0..100) |_| frame("scripts_update_10k", runScripts, .{w});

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
                std.debug.print("ecs-bench: script check failed (angle {d}, want {d})\n", .{ r.angle, want });
                std.process.exit(1);
            }
            angle_sum += r.angle;
            checked += 1;
        }
    }
    if (checked != n_scripts) {
        std.debug.print("ecs-bench: script check failed ({d} of {d})\n", .{ checked, n_scripts });
        std.process.exit(1);
    }
    std.debug.print("ecs-bench: script check ok, {d} hooks ran {d:.0} times each, total angle {d:.1}\n", .{ checked, updates, angle_sum });

    const buf = try alloc.alloc(u8, 256 * 1024);
    defer alloc.free(buf);
    var wr = std.Io.Writer.fixed(buf);
    try prof.writeReport(&wr, .{
        .build = build_name,
        .backend = "ecs",
        .resolution = .{ 0, 0 },
        .truncated = false,
    });
    var path_buf: [1024]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}", .{out_path}, 0);
    fileio.makeParentDirs(path);
    if (!fileio.writeFile(path, wr.buffered())) {
        std.debug.print("ecs-bench: cannot write {s}\n", .{out_path});
        std.process.exit(1);
    }
    std.debug.print("ecs-bench: wrote {s}\n", .{out_path});
}
