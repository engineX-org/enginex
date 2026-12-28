const draw = @import("draw.zig");
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const mesh = @import("mesh.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const world = @import("world.zig");

const Vec2 = m.Vec2;
const gpa = std.heap.c_allocator;

pub const AgentState = enum {
    idle,
    moving,
    arrived,
    /// The target cannot be reached: the agent went to the nearest point it can, or there is no mesh
    /// or no point of it near the agent or the target.
    blocked,
};

/// Moves along a path found on the world's 2D navigation mesh; the same fields and calls as
/// `nav3d.NavAgent3D`, in pixels. Set a target with `setTarget` or `setTargetEntity`; read
/// `desired_velocity` and `next_corner` after the nav system ran in `.update`. The position is the
/// `Transform2D` of the entity (no parent). An agent that also has `steering.SteerAgent` hands its
/// `desired_velocity` to avoidance, which sets `state` to `.arrived` while the agent waits in a queue at a
/// target that is full; without one, set `Body2D.velocity` from it.
pub const NavAgent2D = struct {
    pub const scene_dims = .@"2d";
    /// Pixels per second along the path.
    speed: f32 = 100,
    /// Pixels from `target` at which the agent stops and `state` becomes `.arrived`.
    stopping_distance: f32 = 12,
    /// Pixels from a corner of the path at which the agent heads for the next one. Within this distance of
    /// the last corner the agent has arrived.
    corner_reach: f32 = 4,
    /// Pixels `target` may move away from the end of the path before the agent finds a new path.
    repath_distance: f32 = 12,
    /// The agent finds a new path at least this often, in ticks. 0 and 1 find one every tick.
    repath_ticks: u32 = 30,

    /// The agent goes to `target`, or to the position of `target_entity` when that is alive.
    target: Vec2 = .{},
    /// An entity to follow. Each tick its `Transform2D` position is copied into `target`. Null means the
    /// agent goes to `target` as it is. `setTargetEntity` sets it.
    target_entity: ecs.Entity = ecs.Entity.null_entity,
    active: bool = false,

    desired_velocity: Vec2 = .{},
    next_corner: Vec2 = .{},
    state: AgentState = .idle,

    rt: Runtime = .{},

    pub const scene_skip = .{ "active", "desired_velocity", "next_corner", "state", "rt" };
    pub const scene_hints = .{ .target_entity = .{ .pick = .{ .entity_with = .{ .component = tr.Transform2D } } } };

    pub fn sceneNotes(a: *const NavAgent2D, w: *ecs.World, e: ecs.Entity, out: *scene.Notes) void {
        _ = e;
        if (a.active or draw.hasAuthoredTarget(w, a)) return;
        out.info("no target set, so no path preview", .{});
    }

    pub const Runtime = struct {
        path: mesh.Path = .{},
        has_path: bool = false,
        corner: u32 = 0,
        path_target: Vec2 = .{},
        ticks_since_path: u32 = 0,
    };

    pub fn setTarget(a: *NavAgent2D, p: Vec2) void {
        a.target = p;
        a.target_entity = ecs.Entity.null_entity;
        a.active = true;
    }

    pub fn setTargetEntity(a: *NavAgent2D, e: ecs.Entity) void {
        a.target_entity = e;
        a.active = true;
    }

    pub fn stop(a: *NavAgent2D) void {
        a.active = false;
        a.rt.has_path = false;
        a.state = .idle;
        a.desired_velocity = .{};
    }

    /// The path the agent follows now, start first; empty without one.
    pub fn path(a: *const NavAgent2D) []const Vec2 {
        return if (a.rt.has_path) a.rt.path.slice() else &.{};
    }
};

const Request = struct {
    agent: *NavAgent2D,
    start: Vec2,
};

const Scratch = struct {
    requests: std.ArrayList(Request) = .empty,

    pub fn deinit(s: *Scratch) void {
        s.requests.deinit(gpa);
    }
};

const Job = struct {
    w: *ecs.World,
    requests: []Request,

    fn run(ctx: *anyopaque, index: u32, thread: u32) void {
        _ = thread;
        const job: *Job = @ptrCast(@alignCast(ctx));
        const r = job.requests[index];
        _ = world.findPath(job.w, r.start, r.agent.rt.path_target, &r.agent.rt.path);
    }
};

pub fn system(w: *ecs.World) void {
    world.resolve(w);
    if (!world.ready(w)) {
        var it = w.query(.{*NavAgent2D}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(NavAgent2D)) |*a| {
                a.desired_velocity = .{};
                a.state = if (a.active) .blocked else .idle;
            }
        }
        return;
    }
    if (w.resource(Scratch) == null) w.insertResource(Scratch{});
    const sc = w.resource(Scratch).?;
    sc.requests.clearRetainingCapacity();

    var it = w.query(.{ *NavAgent2D, tr.Transform2D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(NavAgent2D), ch.slice(tr.Transform2D)) |*a, t| {
            if (!a.active) {
                a.desired_velocity = .{};
                a.state = .idle;
                a.rt.has_path = false;
                continue;
            }
            if (!a.target_entity.isNull()) {
                if (w.get(tr.Transform2D, a.target_entity)) |tt| a.target = tt.pos;
            }
            a.rt.ticks_since_path +|= 1;
            const stale = !a.rt.has_path or a.rt.ticks_since_path >= a.repath_ticks or
                a.target.sub(a.rt.path_target).lengthSq() > a.repath_distance * a.repath_distance;
            if (!stale) continue;
            a.rt.path_target = a.target;
            a.rt.ticks_since_path = 0;
            a.rt.has_path = true;
            a.rt.corner = 1;
            sc.requests.append(gpa, .{ .agent = a, .start = t.pos }) catch @panic("nav2d: out of memory");
        }
    }

    var job: Job = .{ .w = w, .requests = sc.requests.items };
    w.pool.run(@intCast(sc.requests.items.len), &job, Job.run);

    var fit = w.query(.{ *NavAgent2D, tr.Transform2D }).chunks();
    while (fit.next()) |ch| {
        for (ch.slice(NavAgent2D), ch.slice(tr.Transform2D)) |*a, t| {
            if (a.active) follow(a, t.pos);
        }
    }
    if (world.debugDraw(w)) draw.drawAll(w);
}

fn follow(a: *NavAgent2D, pos: Vec2) void {
    const p = &a.rt.path;
    a.desired_velocity = .{};
    if (p.status == .none or p.len == 0) {
        a.state = .blocked;
        a.next_corner = pos;
        return;
    }
    const last = p.len - 1;
    if (a.rt.corner > last) a.rt.corner = last;
    while (a.rt.corner < last and pos.dist(p.corners[a.rt.corner]) < a.corner_reach) a.rt.corner += 1;
    const goal = p.corners[last];
    a.next_corner = p.corners[a.rt.corner];

    const at_end = a.rt.corner == last and pos.dist(goal) <= a.corner_reach;
    if (p.status == .found and (pos.dist(a.target) <= @max(a.stopping_distance, a.corner_reach) or at_end)) {
        a.state = .arrived;
        return;
    }
    if (p.status == .partial and at_end) {
        a.state = .blocked;
        return;
    }
    const d = a.next_corner.sub(pos);
    const len = d.length();
    a.state = .moving;
    if (len > 1e-6) a.desired_velocity = d.scale(a.speed / len);
}
