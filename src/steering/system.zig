const comps = @import("components.zig");
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const grid_mod = @import("grid.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const NavAgent2D = @import("../nav2d/agent.zig").NavAgent2D;
const orca = @import("orca.zig");
const phys2 = @import("../physics2d/components.zig");
const profile = @import("../profile.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec2 = m.Vec2;
const Vec3 = m3.Vec3;
const SteerAgent = comps.SteerAgent;
const SteerGoal = comps.SteerGoal;
const Body2D = phys2.Body2D;
const Transform2D = tr.Transform2D;
const Transform3D = tr.Transform3D;
const gpa = std.heap.c_allocator;

const Body3D = if (profile.has3d) @import("../physics3d/physics3d.zig").Body3D else struct {
    velocity: Vec3 = .{},
};
const NavAgent3D = if (profile.has3d) @import("../nav3d/nav3d.zig").NavAgent3D else struct {
    goal: union(enum) { none } = .none,
    desired_velocity: Vec3 = .{},
    state: enum { arrived } = .arrived,
};

pub const Item = extern struct {
    px: f32,
    py: f32,
    vx: f32,
    vy: f32,
    radius: f32,
    priority: f32,
    layers: u32,
    mask: u32,
    y: f32,
    height: f32,
    slot: u32,
};

pub const AgentGrid = grid_mod.Grid(2, Item);

pub const Steering = struct {
    seed: u64 = 0,
    tick: u32 = 0,
    debug_draw: bool = false,
    grid: AgentGrid = .{},
    agents: u32 = 0,
    neighbors: u64 = 0,

    pub fn deinit(s: *Steering) void {
        s.grid.deinit(gpa);
    }
};

fn mix(x0: u64) u64 {
    var x = x0;
    x ^= x >> 30;
    x *%= 0xBF58476D1CE4E5B9;
    x ^= x >> 27;
    x *%= 0x94D049BB133111EB;
    x ^= x >> 31;
    return x;
}

/// A number in [-1, 1) that depends only on the three inputs.
pub fn noise(seed: u64, e: ecs.Entity, tick: u32) f32 {
    const h = mix(mix(seed ^ (@as(u64, e.index) *% 0x9E3779B97F4A7C15)) ^ (@as(u64, tick) *% 0xD6E8FEB86659FD93));
    return @as(f32, @floatFromInt(h >> 40)) / 8388608.0 - 1.0;
}

const work_rows = 64;

const Prepare = struct {
    w: *ecs.World,
    seed: u64,
    tick: u32,
    dt: f32,
};

fn targetPoint(c: *const Prepare, g: *const SteerGoal) ?Vec2 {
    if (!g.target.isNull() and c.w.isAlive(g.target)) {
        if (c.w.get(Transform2D, g.target)) |t| return t.pos;
        if (c.w.get(Transform3D, g.target)) |t| return .{ .x = t.pos.x, .y = t.pos.z };
    }
    return g.point;
}

fn goalVelocity(c: *const Prepare, e: ecs.Entity, a: *const SteerAgent, g: *SteerGoal, pos: Vec2) Vec2 {
    switch (g.kind) {
        .idle => return .{},
        .wander => {
            if (!g.rt.heading_set) {
                g.rt.heading = noise(c.seed ^ 0xA5A5A5A5A5A5A5A5, e, 0) * m.pi;
                g.rt.heading_set = true;
            }
            g.rt.heading += noise(c.seed, e, c.tick) * g.wander_turn * c.dt;
            if (g.rt.heading > m.pi) g.rt.heading -= m.tau;
            if (g.rt.heading < -m.pi) g.rt.heading += m.tau;
            return Vec2.fromAngle(g.rt.heading).scale(a.max_speed * g.wander_speed);
        },
        .seek, .arrive, .flee => {},
    }
    const target = targetPoint(c, g) orelse return .{};
    const to = target.sub(pos);
    const d = to.length();
    switch (g.kind) {
        .seek => return if (d > 1e-4) to.scale(a.max_speed / d) else .{},
        .flee => {
            if (g.flee_distance > 0 and d > g.flee_distance) return .{};
            const away: Vec2 = if (d > 1e-4) to.scale(-1.0 / d) else .{ .x = 1 };
            return away.scale(a.max_speed);
        },
        .arrive => {
            const stop = @max(g.stopping_distance, 0);
            const slow = @max(g.slowing_radius, stop + 1e-3);
            if (g.rt.arrived) {
                if (d <= stop + @max(stop, 0.25 * (slow - stop))) return .{};
                g.rt.arrived = false;
            }
            if (d <= stop) {
                g.rt.arrived = true;
                return .{};
            }
            const aim = 0.5 * stop;
            const f = std.math.clamp((d - aim) / (slow - aim), 0, 1);
            return to.scale(a.max_speed * f / d);
        },
        .idle, .wander => unreachable,
    }
}

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn prepareOne(c: *const Prepare, e: ecs.Entity, a: *SteerAgent, goal: ?*SteerGoal, t2: ?*const Transform2D, t3: ?*const Transform3D, b2: ?*const Body2D, b3: ?*const Body3D, nav: ?*NavAgent3D, nav2: ?*NavAgent2D) void {
    const r = &a.rt;
    r.active = false;
    if (t2) |t| {
        r.pos = .{ .x = t.pos.x, .y = t.pos.y };
        r.y = 0;
        r.is3d = false;
    } else if (t3) |t| {
        r.pos = .{ .x = t.pos.x, .y = t.pos.z };
        r.y = t.pos.y;
        r.is3d = true;
    } else return;
    if (!std.math.isFinite(r.pos.x) or !std.math.isFinite(r.pos.y)) return;
    r.active = true;
    r.vel = if (b2) |b| b.velocity else if (b3) |b| .{ .x = b.velocity.x, .y = b.velocity.z } else r.out;

    var pref: Vec2 = a.desired;
    var navigated = false;
    r.arriving = true;
    if (nav) |n| {
        if (n.goal != .none) {
            pref = .{ .x = n.desired_velocity.x, .y = n.desired_velocity.z };
            navigated = true;
            if (r.queued) n.state = .arrived;
        }
    }
    if (nav2) |n| {
        if (n.goal != .none) {
            pref = n.desired_velocity;
            navigated = true;
            if (r.queued) n.state = .arrived;
        }
    }
    if (!navigated) {
        if (goal) |g| {
            if (g.kind != .idle) {
                const arrive = g.kind == .arrive;
                r.arriving = arrive;
                if (arrive and g.rt.queued) {
                    g.rt.queued = false;
                    g.rt.arrived = false;
                }
                pref = goalVelocity(c, e, a, g, r.pos);
                if (arrive and r.queued) {
                    g.rt.queued = true;
                    g.rt.arrived = true;
                }
            }
        }
    }
    r.wanted = pref.limitLength(a.max_speed);
    r.preferred = if (r.queued) .{} else r.wanted;
}

const rest_speed: f32 = 1e-3;
const queue_contact: f32 = 1;
const queue_speed: f32 = 0.25;

const Cand = struct {
    d2: f32,
    slot: u32,
    idx: u32,

    fn before(c: Cand, o: Cand) bool {
        return c.d2 < o.d2 or (c.d2 == o.d2 and c.slot < o.slot);
    }
};

fn shareOf(a: *const SteerAgent, it: *const Item) f32 {
    if ((it.mask & a.layers) == 0) return 1;
    const sum = a.priority + it.priority;
    return if (sum > 1e-6) it.priority / sum else 0.5;
}

fn breakSymmetry(pref: Vec2, vel: Vec2, nbs: []const orca.Neighbor, radius: f32) Vec2 {
    const len = pref.length();
    if (len < 1e-6) return pref;
    const dir = pref.scale(1.0 / len);
    for (nbs) |nb| {
        const d = nb.rel_pos.length();
        if (d < 1e-6) continue;
        const ahead = nb.rel_pos.dot(dir);
        const side = @abs(nb.rel_pos.x * dir.y - nb.rel_pos.y * dir.x);
        const closing = vel.sub(nb.velocity).dot(nb.rel_pos) > 0;
        if (ahead > 0 and closing and side < 0.25 * (radius + nb.radius)) {
            return pref.add(dir.orthogonal().scale(0.5 * nb.share * len));
        }
    }
    return pref;
}

const Solve = struct {
    grid: *const AgentGrid,
    dt: f32,
};

fn solveOne(c: *const Solve, a: *SteerAgent) void {
    const r = &a.rt;
    r.neighbors = 0;
    if (!r.active) return;
    if (!a.avoid) {
        r.safe = r.preferred;
        r.queued = false;
        r.pressed = 0;
        return;
    }
    const k: usize = std.math.clamp(@as(usize, a.max_neighbors), 1, orca.max_neighbors);
    const reach = a.range();
    const reach2 = reach * reach;
    var best: [orca.max_neighbors]Cand = undefined;
    var n: usize = 0;
    const g = c.grid;
    for (g.ranges(.{ r.pos.x, r.pos.y })) |rg| {
        for (g.items[rg.lo..rg.hi], rg.lo..) |*it, idx| {
            if (it.slot == r.slot) continue;
            if ((a.mask & it.layers) == 0) continue;
            if (@abs(it.y - r.y) > @min(a.height, it.height)) continue;
            const dx = it.px - r.pos.x;
            const dy = it.py - r.pos.y;
            const d2 = dx * dx + dy * dy;
            if (d2 >= reach2) continue;
            const cand: Cand = .{ .d2 = d2, .slot = it.slot, .idx = @intCast(idx) };
            if (n == k and !cand.before(best[k - 1])) continue;
            var at = @min(n, k - 1);
            while (at > 0 and cand.before(best[at - 1])) : (at -= 1) best[at] = best[at - 1];
            best[at] = cand;
            n = @min(n + 1, k);
        }
    }
    var nbs: [orca.max_neighbors]orca.Neighbor = undefined;
    for (best[0..n], 0..) |cand, i| {
        const it = &g.items[cand.idx];
        nbs[i] = .{
            .rel_pos = .{ .x = it.px - r.pos.x, .y = it.py - r.pos.y },
            .velocity = .{ .x = it.vx, .y = it.vy },
            .radius = it.radius,
            .share = shareOf(a, it),
        };
    }
    r.neighbors = @intCast(n);
    const pref = breakSymmetry(r.preferred, r.vel, nbs[0..n], a.radius);
    r.safe = orca.solve(.{ .vel = r.vel, .radius = a.radius, .preferred = pref, .max_speed = a.max_speed, .neighbors = nbs[0..n], .time_horizon = a.time_horizon, .dt = c.dt });
    updateQueue(a, g, best[0..n], c.dt);
}

fn updateQueue(a: *SteerAgent, g: *const AgentGrid, near: []const Cand, dt: f32) void {
    const r = &a.rt;
    const want = r.wanted.length();
    var blocked = false;
    if (r.arriving and want > rest_speed * a.max_speed) {
        for (near) |cand| {
            const it = &g.items[cand.idx];
            if (@sqrt(cand.d2) - a.radius - it.radius > queue_contact * a.radius) continue;
            const ahead = (it.px - r.pos.x) * r.wanted.x + (it.py - r.pos.y) * r.wanted.y;
            if (ahead > 0) {
                blocked = true;
                break;
            }
        }
    }
    if (r.queued) {
        if (blocked) {
            r.pressed = a.release_after;
        } else {
            r.pressed -= dt;
            if (r.pressed <= 0) {
                r.queued = false;
                r.pressed = 0;
            }
        }
    } else if (blocked and r.safe.length() < queue_speed * want) {
        r.pressed += dt;
        if (r.pressed >= a.queue_after) r.queued = true;
    } else r.pressed = 0;
}

const Apply = struct { dt: f32 };

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn applyOne(c: *const Apply, a: *SteerAgent, t2: ?*Transform2D, t3: ?*Transform3D, b2: ?*Body2D, b3: ?*Body3D) void {
    const r = &a.rt;
    if (!r.active) return;
    var out = r.safe;
    if (a.max_acceleration > 0) {
        out = r.vel.add(r.safe.sub(r.vel).limitLength(a.max_acceleration * c.dt));
    }
    r.out = out;
    if (t2) |t| {
        if (b2) |b| b.velocity = out else t.pos = t.pos.add(out.scale(c.dt));
    } else if (t3) |t| {
        if (b3) |b| {
            b.velocity.x = out.x;
            b.velocity.z = out.y;
        } else {
            t.pos.x += out.x * c.dt;
            t.pos.z += out.y * c.dt;
        }
    }
}

fn buildGrid(w: *ecs.World, s: *Steering) void {
    var lo = [2]f32{ std.math.inf(f32), std.math.inf(f32) };
    var hi = [2]f32{ -std.math.inf(f32), -std.math.inf(f32) };
    var cell: f32 = 0;
    var n: u32 = 0;
    var it = w.query(.{*const SteerAgent}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(SteerAgent)) |*a| {
            if (!a.rt.active) continue;
            lo[0] = @min(lo[0], a.rt.pos.x);
            lo[1] = @min(lo[1], a.rt.pos.y);
            hi[0] = @max(hi[0], a.rt.pos.x);
            hi[1] = @max(hi[1], a.rt.pos.y);
            cell = @max(cell, a.range());
            n += 1;
        }
    }
    s.agents = n;
    s.grid.n = 0;
    if (n == 0) return;
    const want = @max(@as(usize, n) * 4, 64);
    s.grid.configure(gpa, want, n) catch @panic("steering: out of memory");
    s.grid.fit(lo, hi, @max(cell, 1e-3));
    s.grid.begin();
    var pass = w.query(.{*const SteerAgent}).chunks();
    while (pass.next()) |ch| {
        for (ch.slice(SteerAgent)) |*a| {
            if (a.rt.active) s.grid.count(.{ a.rt.pos.x, a.rt.pos.y });
        }
    }
    s.grid.finishCount();
    var slot: u32 = 0;
    var place = w.query(.{*SteerAgent}).chunks();
    while (place.next()) |ch| {
        for (ch.slice(SteerAgent)) |*a| {
            if (!a.rt.active) continue;
            a.rt.slot = slot;
            slot += 1;
            s.grid.place(.{ a.rt.pos.x, a.rt.pos.y }, .{
                .px = a.rt.pos.x,
                .py = a.rt.pos.y,
                .vx = a.rt.vel.x,
                .vy = a.rt.vel.y,
                .radius = a.radius,
                .priority = a.priority,
                .layers = a.layers,
                .mask = if (a.avoid) a.mask else 0,
                .y = a.rt.y,
                .height = a.height,
                .slot = a.rt.slot,
            });
        }
    }
}

pub const radius_color: m.Color = .{ .r = 1, .g = 0.85, .b = 0.2 };
pub const range_color: m.Color = .{ .r = 0.6, .g = 0.6, .b = 0.6 };
pub const preferred_color: m.Color = .{ .r = 0.3, .g = 0.6, .b = 1 };
pub const safe_color: m.Color = .{ .r = 0.2, .g = 1, .b = 0.3 };
const lift: f32 = 0.05;

/// Draws the radius, the neighbour range and the preferred and safe velocities of one agent. The
/// arrows are the velocities in units per second, drawn as one second of travel.
pub fn drawOne(o: struct { d: debug.Draw, a: *const SteerAgent, pos: Vec2, y: f32, is3d: bool, with_velocities: bool }) void {
    const rs: debug.Style = .{ .color = radius_color, .depth_test = false };
    const gs: debug.Style = .{ .color = range_color, .depth_test = false };
    const ps: debug.Style = .{ .color = preferred_color, .depth_test = false };
    const ss: debug.Style = .{ .color = safe_color, .depth_test = false };
    if (o.is3d) {
        const c = Vec3.v(o.pos.x, o.y + lift, o.pos.y);
        o.d.circle(c, Vec3.up, o.a.radius, rs);
        o.d.circle(c, Vec3.up, o.a.range(), gs);
        if (o.with_velocities) {
            o.d.arrow(c, c.add(Vec3.v(o.a.rt.preferred.x, 0, o.a.rt.preferred.y)), ps);
            o.d.arrow(c, c.add(Vec3.v(o.a.rt.out.x, 0, o.a.rt.out.y)), ss);
        }
    } else {
        o.d.circle2d(o.pos, o.a.radius, rs);
        o.d.circle2d(o.pos, o.a.range(), gs);
        if (o.with_velocities) {
            o.d.arrow2d(o.pos, o.pos.add(o.a.rt.preferred), ps);
            o.d.arrow2d(o.pos, o.pos.add(o.a.rt.out), ss);
        }
    }
}

/// Draws one entity's agent the way `Steering.debug_draw` draws all of them. The editor calls it for
/// the selected entity. Nothing is drawn for an entity without an `SteerAgent` and a transform. The
/// velocity arrows show once the system has run for the entity.
pub fn drawAgent(w: *ecs.World, d: debug.Draw, e: ecs.Entity) void {
    const a = w.get(SteerAgent, e) orelse return;
    if (w.get(Transform2D, e)) |t| return drawOne(.{ .d = d, .a = a, .pos = t.pos, .y = 0, .is3d = false, .with_velocities = a.rt.active });
    if (w.get(Transform3D, e)) |t| drawOne(.{ .d = d, .a = a, .pos = .{ .x = t.pos.x, .y = t.pos.z }, .y = t.pos.y, .is3d = true, .with_velocities = a.rt.active });
}

fn drawAll(w: *ecs.World) void {
    const d = debug.of(w);
    var it = w.query(.{*const SteerAgent}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(SteerAgent)) |*a| {
            if (a.rt.active) drawOne(.{ .d = d, .a = a, .pos = a.rt.pos, .y = a.rt.y, .is3d = a.rt.is3d, .with_velocities = true });
        }
    }
}

pub fn system(w: *ecs.World) void {
    const s = w.resource(Steering) orelse return;
    const dt = w.time().dt;
    if (!(dt > 0)) return;
    s.tick +%= 1;

    const prep: Prepare = .{ .w = w, .seed = s.seed, .tick = s.tick, .dt = dt };
    w.query(.{ *SteerAgent, ?*SteerGoal, ?*const Transform2D, ?*const Transform3D, ?*const Body2D, ?*const Body3D, ?*NavAgent3D, ?*NavAgent2D }).parEachCtxMin(&prep, prepareOne, work_rows);

    buildGrid(w, s);

    const solve: Solve = .{ .grid = &s.grid, .dt = dt };
    w.query(.{*SteerAgent}).parEachCtxMin(&solve, solveOne, work_rows);

    const apply: Apply = .{ .dt = dt };
    w.query(.{ *SteerAgent, ?*Transform2D, ?*Transform3D, ?*Body2D, ?*Body3D }).parEachCtxMin(&apply, applyOne, work_rows);

    var total: u64 = 0;
    var it = w.query(.{*const SteerAgent}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(SteerAgent)) |*a| total += a.rt.neighbors;
    }
    s.neighbors = total;
    if (s.debug_draw) drawAll(w);
}
