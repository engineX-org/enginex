//! The boids simulation on the ECS.
//!
//! Data: a boid is an entity with `Position` and `Velocity`. The world is sized from the boid
//! count so the density stays the same, which keeps the cost per boid flat as the count grows.
//!
//! One tick is four systems in `.update`, ordered by the scheduler from what each touches:
//!
//!   `resize`     spawn or destroy through `Commands`, rescale the world
//!   `buildGrid`  snapshot positions and velocities into the sorted grid
//!   `steer`      parEach: read the grid, write only the own `Velocity`
//!   `integrate`  parEach: write only the own `Position`
//!
//! Steering reads neighbours from the grid copy, never from the entity columns, so no worker
//! reads what another writes. Each system is timed by the scheduler (zones `sys.resize`,
//! `sys.grid`, `sys.steer`, `sys.integrate`).
const e = @import("enginex");
const grid_mod = @import("grid.zig");
const std = @import("std");

const ecs = e.ecs;
const m = e.math;
const Vec2 = m.Vec2;
const Grid = grid_mod.Grid;

pub const Position = struct { p: Vec2 };
pub const Velocity = struct { v: Vec2 };

/// Most boids the sim accepts. The renderer grows its vertex buffer to fit three vertices per boid.
pub const max_boids: u32 = 1_000_000;
pub const min_boids: u32 = 1_000;

pub const Params = struct {
    /// Perception radius, also the grid cell size.
    radius: f32 = 40,
    sep_radius: f32 = 13,
    min_speed: f32 = 45,
    max_speed: f32 = 100,
    k_sep: f32 = 9,
    k_align: f32 = 4.5,
    k_cohesion: f32 = 1.6,
    /// Distance from a wall where the push starts, and its strength at the wall (units/s^2).
    margin: f32 = 140,
    turn: f32 = 420,
    /// World area per boid (units^2). With radius 40 about 12 boids sit within the radius.
    area_per_boid: f32 = 520,
};

pub const Sim = struct {
    params: Params = .{},
    grid: Grid = .{},
    alloc: std.mem.Allocator,
    /// World size in units, from the live count.
    w: f32 = 0,
    h: f32 = 0,
    /// Count asked for, and the count after the last resize.
    target: u32,
    alive: u32 = 0,
    reset: bool = false,
    paused: bool = false,
    parallel_grid: bool = false,
    /// Set by `resize` when the world size changed; the app moves the camera and clears it.
    world_changed: bool = false,
    dt: f32 = 1.0 / 60.0,
    rng: m.Rng,
    seed: u64,

    pub fn deinit(s: *Sim) void {
        s.grid.deinit(s.alloc);
    }

    pub fn worldSize(p: Params, count: u32) Vec2 {
        const area = @as(f32, @floatFromInt(count)) * p.area_per_boid;
        const w = @sqrt(area * 16.0 / 9.0);
        return .{ .x = w, .y = w * 9.0 / 16.0 };
    }
};

// ------------------------------------------------------------------------------ resize

/// Brings the entity count to `target`: keeps the first rows, destroys the rest, spawns the
/// missing ones, and scales the survivors into the new world. All structure changes go through
/// `Commands` and land at the sync after the phase.
pub fn resize(q: ecs.Query(.{*Position}), sim: ecs.ResMut(Sim), cmd: *ecs.Commands) void {
    const s = sim.get();
    if (!s.reset and s.target == s.alive) return;
    const size = Sim.worldSize(s.params, s.target);
    const keep: u32 = if (s.reset) 0 else @min(s.alive, s.target);
    const k: Vec2 = if (s.w > 0) .{ .x = size.x / s.w, .y = size.y / s.h } else .{ .x = 1, .y = 1 };

    var row: u32 = 0;
    var it = q.chunks();
    while (it.next()) |ch| {
        const ps = ch.slice(Position);
        const es = ch.entities();
        for (ps, es) |*p, ent| {
            if (row >= keep) cmd.destroy(ent) else p.p = p.p.mul(k);
            row += 1;
        }
    }
    if (s.reset) s.rng = m.Rng.init(s.seed);
    var i: u32 = keep;
    const vr = s.params.max_speed - s.params.min_speed;
    while (i < s.target) : (i += 1) {
        const a = s.rng.randf() * m.tau;
        const sp = s.params.min_speed + s.rng.randf() * vr;
        _ = cmd.spawn(.{
            Position{ .p = .{ .x = s.rng.randf() * size.x, .y = s.rng.randf() * size.y } },
            Velocity{ .v = .{ .x = m.det.cos(a) * sp, .y = m.det.sin(a) * sp } },
        });
    }

    s.w = size.x;
    s.h = size.y;
    s.alive = s.target;
    s.reset = false;
    s.world_changed = true;
    grid_mod.configure(.{ .g = &s.grid, .alloc = s.alloc, .w = size.x, .h = size.y, .cell = s.params.radius, .max_bodies = max_boids }) catch @panic("boids: out of memory (grid)");
}

// ------------------------------------------------------------------------------ grid

fn countOne(g: *Grid, p: Position, _: Velocity) void {
    g.countAtomic(.{ p.p.x, p.p.y });
}

fn placeOne(g: *Grid, p: Position, v: Velocity) void {
    g.placeAtomic(.{ p.p.x, p.p.y }, .{ .px = p.p.x, .py = p.p.y, .vx = v.v.x, .vy = v.v.y });
}

pub fn buildGrid(q: ecs.Query(.{ Position, Velocity }), sim: ecs.ResMut(Sim)) void {
    const s = sim.get();
    if (s.paused) return;
    const g = &s.grid;
    g.begin();
    if (s.parallel_grid) {
        q.parEachCtx(g, countOne);
        g.finishCount();
        q.parEachCtx(g, placeOne);
    } else {
        var it = q.chunks();
        while (it.next()) |ch| {
            for (ch.slice(Position)) |p| g.count(.{ p.p.x, p.p.y });
        }
        g.finishCount();
        it = q.chunks();
        while (it.next()) |ch| {
            for (ch.slice(Position), ch.slice(Velocity)) |p, v| g.place(.{ p.p.x, p.p.y }, .{ .px = p.p.x, .py = p.p.y, .vx = v.v.x, .vy = v.v.y });
        }
    }
}

// ------------------------------------------------------------------------------ steer

const V4 = @Vector(4, f32);

const Shared = struct {
    grid: *const Grid,
    p: Params,
    dt: f32,
    w: f32,
    h: f32,
};

fn steerOne(sh: *const Shared, p: Position, v: *Velocity) void {
    const prm = &sh.p;
    const g = sh.grid;
    const px = p.p.x;
    const py = p.p.y;
    const r2 = prm.radius * prm.radius;
    const rs2 = prm.sep_radius * prm.sep_radius;
    const origin: V4 = .{ px, py, 0, 0 };

    // sum = (offsets x, y of the neighbours, their velocities x, y)
    var sum: V4 = @splat(0);
    var cnt: f32 = 0;
    var sepx: f32 = 0;
    var sepy: f32 = 0;
    for (g.ranges(.{ px, py })) |r| {
        for (g.items[r.lo..r.hi]) |b| {
            const rel = V4{ b.px, b.py, b.vx, b.vy } - origin;
            const d2 = rel[0] * rel[0] + rel[1] * rel[1];
            if (d2 < r2 and d2 > 1e-6) {
                sum += rel;
                cnt += 1;
                if (d2 < rs2) {
                    const k = rs2 / @max(d2, 0.25) - 1;
                    sepx -= rel[0] * k;
                    sepy -= rel[1] * k;
                }
            }
        }
    }

    var vx = v.v.x;
    var vy = v.v.y;
    var ax = sepx * prm.k_sep;
    var ay = sepy * prm.k_sep;
    if (cnt > 0) {
        const inv = 1.0 / cnt;
        ax += (sum[2] * inv - vx) * prm.k_align + sum[0] * inv * prm.k_cohesion;
        ay += (sum[3] * inv - vy) * prm.k_align + sum[1] * inv * prm.k_cohesion;
    }
    // Soft walls.
    const mg = prm.margin;
    const wall = prm.turn / mg;
    if (px < mg) ax += (mg - px) * wall else if (px > sh.w - mg) ax -= (px - (sh.w - mg)) * wall;
    if (py < mg) ay += (mg - py) * wall else if (py > sh.h - mg) ay -= (py - (sh.h - mg)) * wall;

    vx += ax * sh.dt;
    vy += ay * sh.dt;
    const sp2 = vx * vx + vy * vy;
    if (sp2 > prm.max_speed * prm.max_speed) {
        const k = prm.max_speed / @sqrt(sp2);
        vx *= k;
        vy *= k;
    } else if (sp2 < prm.min_speed * prm.min_speed) {
        if (sp2 < 1e-6) {
            vx = prm.min_speed;
        } else {
            const k = prm.min_speed / @sqrt(sp2);
            vx *= k;
            vy *= k;
        }
    }
    v.v = .{ .x = vx, .y = vy };
}

pub fn steer(q: ecs.Query(.{ Position, *Velocity }), sim: ecs.Res(Sim)) void {
    const s = sim.get();
    if (s.paused) return;
    const sh: Shared = .{ .grid = &s.grid, .p = s.params, .dt = s.dt, .w = s.w, .h = s.h };
    q.parEachCtx(&sh, steerOne);
}

// ------------------------------------------------------------------------------ integrate

const Bounds = struct { dt: f32, w: f32, h: f32 };

fn integrateOne(b: *const Bounds, p: *Position, v: Velocity) void {
    p.p.x = std.math.clamp(p.p.x + v.v.x * b.dt, 0, b.w);
    p.p.y = std.math.clamp(p.p.y + v.v.y * b.dt, 0, b.h);
}

pub fn integrate(q: ecs.Query(.{ *Position, Velocity }), sim: ecs.Res(Sim)) void {
    const s = sim.get();
    if (s.paused) return;
    const b: Bounds = .{ .dt = s.dt, .w = s.w, .h = s.h };
    q.parEachCtx(&b, integrateOne);
}

/// All four systems sit in `.update`. The scheduler orders them by what they touch: `resize` writes
/// `Position`, `buildGrid` reads it and writes the grid, `steer` reads the grid and writes
/// `Velocity`, `integrate` reads `Velocity` and writes `Position`, so they run in this order.
pub fn install(w: *ecs.World, sim: Sim) void {
    w.insertResource(sim);
    w.addSystemNamed(.update, "resize", resize);
    w.addSystemNamed(.update, "grid", buildGrid);
    w.addSystemNamed(.update, "steer", steer);
    w.addSystemNamed(.update, "integrate", integrate);
}
