const ecs = @import("../ecs/ecs.zig");
const m3 = @import("../math3d.zig");
const mesh = @import("mesh.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const world = @import("world.zig");

const Vec3 = m3.Vec3;
const gpa = std.heap.c_allocator;

pub const AgentState = enum {
    idle,
    moving,
    arrived,
    /// The target cannot be reached: the agent went to the nearest point it can, or there is no mesh
    /// or no polygon near the agent or the target.
    blocked,
};

/// Moves along a path found on the world's navigation mesh. Give it a `goal` in the scene or
/// with `setGoal`; read `desired_velocity` and `next_corner` after the nav system ran in `.update`.
/// The position is the `Transform3D` of the entity, which for a character is its feet. With a
/// `steering.SteerAgent`, `state` is `.arrived` also while avoidance holds the agent in a queue at a
/// target that is full.
pub const NavAgent3D = struct {
    pub const scene_group = "Navigation";
    pub const scene_needs = .{ .install = @import("nav3d.zig"), .call = "nav3d.install" };
    pub const scene_dims = .@"3d";
    /// Meters per second along the path.
    speed: f32 = 3.5,
    /// Meters from the goal, measured on x and z, at which the agent stops and `state` becomes `.arrived`.
    stopping_distance: f32 = 0.5,
    /// Meters on x and z from a corner of the path at which the agent heads for the next one. Within this
    /// distance of the last corner the agent has arrived.
    corner_reach: f32 = 0.2,
    /// Meters the goal may move away from the end of the path before the agent finds a new path.
    repath_distance: f32 = 0.5,
    /// The agent finds a new path at least this often, in ticks. 0 and 1 find one every tick.
    repath_ticks: u32 = 30,

    /// Where the agent goes. `.{ .point = p }` walks to a point, `.{ .entity = e }` follows the world
    /// position of an entity's `Transform3D`, and `.none` keeps the agent idle. When the entity is destroyed or
    /// has no `Transform3D`, the agent stops where it is and the goal becomes `.none`. A goal from a scene file or the Inspector
    /// starts the agent on its first tick with no game call. `setGoal` and `stop` change it at run time.
    goal: Goal = .none,
    /// Where the agent heads now: the point of `goal`, or the world position of its entity, set each tick.
    /// Not saved.
    target: Vec3 = .{},

    desired_velocity: Vec3 = .{},
    next_corner: Vec3 = .{},
    state: AgentState = .idle,

    rt: Runtime = .{},

    pub const scene_skip = .{ "target", "desired_velocity", "next_corner", "state", "rt" };

    pub const Goal = union(enum) {
        none,
        point: Vec3,
        entity: ecs.Entity,

        pub const scene_hints = .{ .entity = .{ .pick = .{ .entity_with = .{ .component = tr.Transform3D } } } };
    };

    pub fn sceneNotes(a: *const NavAgent3D, _: *ecs.World, _: ecs.Entity, out: *scene.Notes) void {
        if (a.goal != .none) return;
        out.info("no goal set, so no path preview", .{});
    }

    pub const Runtime = struct {
        path: mesh.Path = .{},
        has_path: bool = false,
        corner: u32 = 0,
        path_target: Vec3 = .{},
        ticks_since_path: u32 = 0,
    };

    pub fn setGoal(a: *NavAgent3D, g: Goal) void {
        a.goal = g;
    }

    pub fn stop(a: *NavAgent3D) void {
        a.goal = .none;
        a.rt.has_path = false;
        a.state = .idle;
        a.desired_velocity = .{};
    }

    /// The path the agent follows now, start first; empty without one.
    pub fn path(a: *const NavAgent3D) []const Vec3 {
        return if (a.rt.has_path) a.rt.path.slice() else &.{};
    }
};

fn horizontal(a: Vec3, b: Vec3) f32 {
    const dx = a.x - b.x;
    const dz = a.z - b.z;
    return @sqrt(dx * dx + dz * dz);
}

const Request = struct {
    agent: *NavAgent3D,
    start: Vec3,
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

/// The system `install` registers in `.update`.
pub fn system(w: *ecs.World) void {
    world.resolve(w);
    if (!world.ready(w)) {
        var it = w.query(.{*NavAgent3D}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(NavAgent3D)) |*a| {
                a.desired_velocity = .{};
                a.state = if (a.goal != .none) .blocked else .idle;
            }
        }
        return;
    }
    if (w.resource(Scratch) == null) w.insertResource(Scratch{});
    const sc = w.resource(Scratch).?;
    sc.requests.clearRetainingCapacity();

    var it = w.query(.{ *NavAgent3D, tr.Transform3D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(NavAgent3D), ch.slice(tr.Transform3D)) |*a, t| {
            switch (a.goal) {
                .none => {
                    a.desired_velocity = .{};
                    a.state = .idle;
                    a.rt.has_path = false;
                    continue;
                },
                .point => |p| a.target = p,
                .entity => |e| if (tr.computeWorld3D(w, e)) |g| {
                    a.target = g.pos;
                } else {
                    a.stop();
                    continue;
                },
            }
            a.rt.ticks_since_path +|= 1;
            const stale = !a.rt.has_path or a.rt.ticks_since_path >= a.repath_ticks or
                a.target.sub(a.rt.path_target).lengthSq() > a.repath_distance * a.repath_distance;
            if (!stale) continue;
            a.rt.path_target = a.target;
            a.rt.ticks_since_path = 0;
            a.rt.has_path = true;
            a.rt.corner = 1;
            sc.requests.append(gpa, .{ .agent = a, .start = t.pos }) catch @panic("nav3d: out of memory");
        }
    }

    var job: Job = .{ .w = w, .requests = sc.requests.items };
    w.pool.run(@intCast(sc.requests.items.len), &job, Job.run);

    var fit = w.query(.{ *NavAgent3D, tr.Transform3D }).chunks();
    while (fit.next()) |ch| {
        for (ch.slice(NavAgent3D), ch.slice(tr.Transform3D)) |*a, t| {
            if (a.goal != .none) follow(a, t.pos);
        }
    }
}

fn follow(a: *NavAgent3D, pos: Vec3) void {
    const p = &a.rt.path;
    a.desired_velocity = .{};
    if (p.status == .none or p.len == 0) {
        a.state = .blocked;
        a.next_corner = pos;
        return;
    }
    const last = p.len - 1;
    if (a.rt.corner > last) a.rt.corner = last;
    while (a.rt.corner < last and horizontal(pos, p.corners[a.rt.corner]) < a.corner_reach) a.rt.corner += 1;
    const goal = p.corners[last];
    a.next_corner = p.corners[a.rt.corner];

    const at_end = a.rt.corner == last and horizontal(pos, goal) <= a.corner_reach;
    if (p.status == .found and (horizontal(pos, a.target) <= @max(a.stopping_distance, a.corner_reach) or at_end)) {
        a.state = .arrived;
        return;
    }
    if (p.status == .partial and at_end) {
        a.state = .blocked;
        return;
    }
    const dx = a.next_corner.x - pos.x;
    const dz = a.next_corner.z - pos.z;
    const len = @sqrt(dx * dx + dz * dz);
    a.state = .moving;
    if (len > 1e-6) a.desired_velocity = .{ .x = dx / len * a.speed, .z = dz / len * a.speed };
}
