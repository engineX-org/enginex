//! Transform hierarchy for the 2D world.
//!
//! `Transform2D` is local: relative to the entity's parent, or to the world when it has none.
//! `ChildOf` names the parent. The engine computes `GlobalTransform2D`, the world transform, once per
//! tick in `propagate2D`, and everything that cares about where an entity is in the world (drawing,
//! camera follow, picking, physics bodies) reads that.
//!
//!     const child = world.spawn(.{ Transform2D{ .pos = .{ .x = 10 } }, ChildOf{ .parent = parent } });
//!     // after a tick: GlobalTransform2D of child = parent's world transform applied to (10, 0)
//!
//! Composition: `pos = parent.pos + rotate(parent.rot, local.pos * parent.scale)`,
//! `rot = parent.rot + local.rot`, `scale = parent.scale * local.scale`.
//!
//! Propagation (`propagate2D`, an exclusive system; `install2D` or `physics2d.install` register it):
//!
//!   1. Every entity with `Transform2D` gets a `GlobalTransform2D` (added here when missing; the scene
//!      loader adds it at load, already holding the world transform) and every global starts as a copy
//!      of its local transform. That is the whole story for roots.
//!   2. Each `ChildOf` caches the parent it last saw and its depth in the tree (`ChildOf.rt`). When any
//!      parent link changed, depths are recomputed in one parallel pass; otherwise this costs one scan
//!      of the `ChildOf` column.
//!   3. Depth 1, 2, ... are resolved one after the other. Inside a level every child reads its
//!      parent's global (written by the level above) and writes only its own row, so a level runs in
//!      parallel on the ECS workers with no allocation and any order of rows. A child with a dead
//!      ancestor is destroyed in that tick. A cycle or a chain deeper than
//!      `max_depth` is left as roots.
//!
//! `PrevTransform2D` holds the world transform at the end of the last tick, for render interpolation. Draw
//! `GlobalTransform2D.interpolate(prev, global, alpha)`. A move written in `Game.tick`, before
//! `world.update` or in a system is drawn sliding from there; `teleport2D` moves without it.
//!
//! Physics rules (see `physics2d.zig`): static and kinematic bodies follow their parent's world
//! transform. Dynamic and character bodies are simulated in world space, and their local transform is
//! derived from the world result and the parent's world transform. One under another simulated body
//! is detached when its body is created, keeping its world transform, and the log says so.
const ecs = @import("ecs/ecs.zig");
const m = @import("math.zig");
const m3 = @import("math3d.zig");
const prof = @import("ecs/prof.zig");
const std = @import("std");

pub const Vec2 = m.Vec2;
pub const Entity = ecs.Entity;

/// Chains deeper than this, and cycles, are not resolved: such entities stay roots.
pub const max_depth = 32;

/// Where an entity is, relative to its parent (`ChildOf`), or to the world when it has no parent. In
/// pixels, y grows down, angles in radians. `scale` is visual only: collider sizes do not follow it.
/// The physics systems write it for dynamic, kinematic and character bodies, and read it for static
/// bodies. Game code moves a kinematic body by writing `Body2D.velocity`, and a teleport goes through
/// `transform.teleport2D`, or `physics2d.teleport` for a body.
///
/// Files write the angle in degrees as `rot_deg` and keep the number as written: `rot_deg` holds what the
/// file said (450 stays 450) while it agrees with `rot`, and a save derives it from `rot` once code changed `rot`.
pub const Transform2D = struct {
    pub const scene_dims = .@"2d";
    pub const scene_runtime = .{"rot"};
    /// The position in pixels, y down.
    pos: Vec2 = .{},
    rot: f32 = 0,
    /// The angle in degrees, the file's twin of `rot`. Positive turns clockwise on the screen, since y grows down.
    rot_deg: f32 = 0,
    scale: Vec2 = .one,

    /// The world transform of a child with local transform `self` under `parent`.
    pub fn under(self: Transform2D, parent: GlobalTransform2D) GlobalTransform2D {
        const cs = m.det.cos(parent.rot);
        const sn = m.det.sin(parent.rot);
        const o = self.pos.mul(parent.scale);
        return .{
            .pos = .{ .x = parent.pos.x + o.x * cs - o.y * sn, .y = parent.pos.y + o.x * sn + o.y * cs },
            .rot = parent.rot + self.rot,
            .scale = parent.scale.mul(self.scale),
        };
    }

    /// The transform to draw between two ticks, for a root: `Transform2D.interpolate(prev, cur, alpha)`
    /// where `alpha` is the fraction of the tick that has elapsed (the app loop's render alpha). The
    /// angle takes the short way around. For anything that may have a parent use
    /// `GlobalTransform2D.interpolate`.
    pub fn interpolate(prev: PrevTransform2D, cur: Transform2D, alpha: f32) Transform2D {
        if (!prev.valid) return cur;
        var d = cur.rot - prev.rot;
        d = d - m.tau * @round(d / m.tau);
        return .{
            .pos = prev.pos.lerp(cur.pos, alpha),
            .rot = prev.rot + d * alpha,
            .scale = prev.scale.lerp(cur.scale, alpha),
        };
    }

    /// Runtime-only derives of the scene loader: every entity with a transform has a world transform.
    pub const scene_derives = .{GlobalTransform2D};

    pub fn sceneDerive(w: *ecs.World, ents: []const Entity) void {
        for (ents) |e| {
            const g = w.get(GlobalTransform2D, e) orelse continue;
            g.* = computeWorld2D(w, e) orelse continue;
        }
    }
};

/// The world transform, computed by `propagate2D`: the same as `Transform2D` for a root, the composition
/// with the ancestors for a child. Read-only for game code; it is not saved in scene files and it is
/// as old as the last `propagate2D` (the end of the previous tick, or the start of this one for physics),
/// or as the scene load that made the entity.
pub const GlobalTransform2D = struct {
    pos: Vec2 = .{},
    rot: f32 = 0,
    scale: Vec2 = .one,

    pub fn of(t: Transform2D) GlobalTransform2D {
        return .{ .pos = t.pos, .rot = t.rot, .scale = t.scale };
    }

    pub fn local(self: GlobalTransform2D) Transform2D {
        return .{ .pos = self.pos, .rot = self.rot, .scale = self.scale };
    }

    /// The local transform that places a child at world transform `self` under `parent`. The inverse
    /// of `Transform2D.under`. A parent with a zero scale axis gives zero on that axis.
    pub fn relativeTo(self: GlobalTransform2D, parent: GlobalTransform2D) Transform2D {
        const cs = m.det.cos(-parent.rot);
        const sn = m.det.sin(-parent.rot);
        const d = self.pos.sub(parent.pos);
        const r: Vec2 = .{ .x = d.x * cs - d.y * sn, .y = d.x * sn + d.y * cs };
        return .{
            .pos = .{ .x = if (parent.scale.x != 0) r.x / parent.scale.x else 0, .y = if (parent.scale.y != 0) r.y / parent.scale.y else 0 },
            .rot = self.rot - parent.rot,
            .scale = .{
                .x = if (parent.scale.x != 0) self.scale.x / parent.scale.x else 0,
                .y = if (parent.scale.y != 0) self.scale.y / parent.scale.y else 0,
            },
        };
    }

    /// Like `Transform2D.interpolate`, with the world transform of this tick as the end.
    pub fn interpolate(prev: PrevTransform2D, cur: GlobalTransform2D, alpha: f32) Transform2D {
        return Transform2D.interpolate(prev, cur.local(), alpha);
    }
};

/// The world transform at the end of the last tick (`savePrev2D`, `.pre_update`), for render
/// interpolation. Add it next to `Transform2D` on entities that are drawn between ticks. A new
/// `PrevTransform2D{}` is not valid yet and is drawn at the current transform until the next tick fills
/// it. `teleport2D` moves an entity and its children without interpolation.
pub const PrevTransform2D = struct {
    pos: Vec2 = .{},
    rot: f32 = 0,
    scale: Vec2 = .one,
    valid: bool = false,

    pub fn of(t: Transform2D) PrevTransform2D {
        return .{ .pos = t.pos, .rot = t.rot, .scale = t.scale, .valid = true };
    }

    pub fn ofGlobal(t: GlobalTransform2D) PrevTransform2D {
        return .{ .pos = t.pos, .rot = t.rot, .scale = t.scale, .valid = true };
    }
};

/// Makes the entity a child: its `Transform2D` is relative to `parent`.
///
/// A destroyed parent takes its children, and theirs, with it: they are destroyed at the end of the
/// next tick (the tick that finds the parent dead). A child whose `parent` is the null entity is a
/// root. Reparent with `setParent2D`, which also keeps the entity where it is when asked to.
pub const ChildOf = struct {
    /// The parent entity. Null makes the entity a root.
    parent: Entity = Entity.null_entity,
    /// Engine state: the parent seen by the last depth pass and the depth below the root.
    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};

    pub const Runtime = struct {
        seen: Entity = Entity.null_entity,
        /// 0 for a root, a cycle or a chain that is too deep; 1 for a child of a root, and so on.
        depth: u8 = 0,
    };
};

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ Transform2D, ChildOf };

/// State of the propagation. A resource, inserted by `install2D`.
pub const Stats = struct {
    /// Deepest chain found by the last depth pass.
    max_depth: u32 = 0,
    /// Children resolved by the last propagation.
    children: u32 = 0,
};

// ---------------------------------------------------------------------------------- systems

/// Registers `ensureGlobals2D` and `savePrev2D` (`.pre_update`), the propagation (`.post_update`) and the
/// resource, all in the set `.transform`. Calling it again does nothing; `physics2d.install` calls it.
pub fn install2D(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    if (w.resource(Stats) == null) w.insertResource(Stats{});
    w.addSystemIn(.pre_update, .transform, "transform.ensureGlobals2D", ensureGlobals2D);
    w.addSystemIn(.pre_update, .transform, "transform.savePrev2D", savePrev2D);
    w.addSystemIn(.post_update, .transform, "transform.propagate2D", propagateSystem2D);
}

pub fn propagateSystem2D(w: *ecs.World) void {
    propagate2D(w);
}

fn copyLocal(g: *GlobalTransform2D, t: Transform2D) void {
    g.* = GlobalTransform2D.of(t);
}

const Pass = struct {
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
    dirty: std.atomic.Value(bool) = .init(false),
    max: std.atomic.Value(u32) = .init(0),
};

fn checkParent(p: *Pass, c: ChildOf) void {
    // zlinter-disable-next-line no_literal_args - std.atomic.Value takes its bool positionally
    if (!c.parent.eql(c.rt.seen)) p.dirty.store(true, .monotonic);
}

fn resolveDepth(p: *Pass, e: Entity, c: *ChildOf, cmd: *ecs.Commands) void {
    const w = cmd.world;
    c.rt.seen = c.parent;
    c.rt.depth = 0;
    if (c.parent.isNull()) return;
    var d: u32 = 1;
    var cur = c.parent;
    while (true) {
        if (!w.isAlive(cur)) {
            cmd.destroy(e);
            return;
        }
        const pc = w.get(ChildOf, cur) orelse break;
        if (pc.parent.isNull()) break;
        d += 1;
        if (d > max_depth or pc.parent.eql(e)) return;
        cur = pc.parent;
    }
    c.rt.depth = @intCast(d);
    _ = p.max.fetchMax(d, .monotonic);
}

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn resolveLevel(level: u32, e: Entity, c: ChildOf, t: Transform2D, g: *GlobalTransform2D, cmd: *ecs.Commands) void {
    if (c.rt.depth != level) return;
    const w = cmd.world;
    // A dead ancestor anywhere up the chain takes the whole subtree: the check costs `level` lookups.
    var cur = c.parent;
    var k: u32 = 0;
    while (k < level) : (k += 1) {
        if (!w.isAlive(cur)) {
            cmd.destroy(e);
            return;
        }
        cur = (w.get(ChildOf, cur) orelse break).parent;
    }
    const pg = w.get(GlobalTransform2D, c.parent) orelse return;
    g.* = t.under(pg.*);
}

/// Adds `GlobalTransform2D` to every entity with `Transform2D` that has none. Allocation-free: it
/// works through a fixed batch until none are left. A system in `.pre_update`, so what was spawned
/// before the tick has its global in time for the first propagation; `settle2D` and `setParent2D` call it
/// directly.
pub fn ensureGlobals2D(w: *ecs.World) void {
    var batch: [256]Entity = undefined;
    while (true) {
        var n: usize = 0;
        var it = w.query(.{ Transform2D, ecs.Without(GlobalTransform2D) }).chunks();
        outer: while (it.next()) |ch| {
            for (ch.entities()) |e| {
                if (n == batch.len) break :outer;
                batch[n] = e;
                n += 1;
            }
        }
        if (n == 0) return;
        // Inside a system the add is recorded and lands at the end of the phase; outside it is direct.
        const direct = w.structuralChangeAllowed();
        var cmd = w.commands();
        for (batch[0..n]) |e| {
            const t = w.get(Transform2D, e).?.*;
            if (direct) w.add(e, GlobalTransform2D.of(t)) else cmd.add(e, GlobalTransform2D.of(t));
        }
        if (n < batch.len or !direct) return;
    }
}

/// Computes `GlobalTransform2D` for every entity. See the head of this file.
pub fn propagate2D(w: *ecs.World) void {
    const z = prof.zone("transform.propagate2D");
    defer z.end();
    const stats = w.resource(Stats) orelse blk: {
        w.insertResource(Stats{});
        break :blk w.resource(Stats).?;
    };
    w.query(.{ *GlobalTransform2D, Transform2D }).parEach(copyLocal);

    var pass: Pass = .{};
    const qc = w.query(.{*ChildOf});
    const n_children = qc.count();
    stats.children = @intCast(n_children);
    if (n_children == 0) {
        stats.max_depth = 0;
        return;
    }
    w.query(.{ChildOf}).parEachCtx(&pass, checkParent);
    if (pass.dirty.load(.monotonic)) {
        w.query(.{*ChildOf}).parEachCtx(&pass, resolveDepth);
        stats.max_depth = pass.max.load(.monotonic);
    }
    var level: u32 = 1;
    const q = w.query(.{ ChildOf, Transform2D, *GlobalTransform2D });
    while (level <= stats.max_depth) : (level += 1) q.parEachCtx(level, resolveLevel);
}

fn copyPrev(p: *PrevTransform2D, g: GlobalTransform2D) void {
    p.* = PrevTransform2D.ofGlobal(g);
}

fn copyPrevRoot(p: *PrevTransform2D, t: Transform2D) void {
    p.* = PrevTransform2D.of(t);
}

fn copyPrevChild(p: *PrevTransform2D, g: GlobalTransform2D, _: ChildOf) void {
    p.* = PrevTransform2D.ofGlobal(g);
}

/// `.pre_update`: remembers where every interpolated entity was drawn at the end of the last tick, its
/// `GlobalTransform2D`, which no move of this tick has reached yet: game code writes `Transform2D`, and the
/// world transform follows at the next propagation. What propagates between ticks (a `sceneLoaded`, an edit
/// in the editor, `teleport2D`, `setParent2D`, `settle2D`) is therefore not interpolated. A root spawned
/// by code has no world transform yet and takes its `Transform2D`.
pub fn savePrev2D(w: *ecs.World) void {
    w.query(.{ *PrevTransform2D, GlobalTransform2D }).parEach(copyPrev);
    w.query(.{ *PrevTransform2D, Transform2D, ecs.Without(GlobalTransform2D), ecs.Without(ChildOf) }).parEach(copyPrevRoot);
}

/// Moves `e` so that its world position is `pos`, keeping its turn and scale. `e` and everything below it
/// are drawn at the new place from the next frame on, not sliding from the old one, and their
/// `GlobalTransform2D` holds it at once. Call it from `Game.tick` or a system; `physics2d.teleport`
/// also makes a body jump.
pub fn teleport2D(w: *ecs.World, e: Entity, pos: Vec2) void {
    const t = w.get(Transform2D, e) orelse return;
    var g = computeWorld2D(w, e).?;
    g.pos = pos;
    const parent: ?Entity = if (w.get(ChildOf, e)) |c| if (c.parent.isNull() or !w.isAlive(c.parent)) null else c.parent else null;
    t.pos = if (parent) |p| g.relativeTo(computeWorld2D(w, p) orelse .{}).pos else pos;
    snapPrev2D(w, e);
    var it = w.query(.{ChildOf}).chunks();
    while (it.next()) |ch| for (ch.entities()) |x| if (!x.eql(e) and isDescendantOf(w, x, e)) snapPrev2D(w, x);
}

fn snapPrev2D(w: *ecs.World, e: Entity) void {
    const g = computeWorld2D(w, e) orelse return;
    if (w.get(GlobalTransform2D, e)) |p| p.* = g;
    if (w.get(PrevTransform2D, e)) |p| p.* = PrevTransform2D.ofGlobal(g);
}

/// After a change to the whole world that must not be interpolated, such as a scene put in place by code:
/// recomputes the globals and makes every child's previous transform equal to its current one. To move one
/// entity, use `teleport2D`.
pub fn settle2D(w: *ecs.World) void {
    ensureGlobals2D(w);
    propagate2D(w);
    w.query(.{ *PrevTransform2D, GlobalTransform2D, ChildOf }).parEach(copyPrevChild);
}

// ---------------------------------------------------------------------------------- 3D

pub const Vec3 = m3.Vec3;
pub const Quat = m3.Quat;
pub const Mat4 = m3.Mat4;

/// Where a 3D entity is, relative to its parent (`ChildOf`), or to the world when it has none. Metres,
/// y up, -z forward, `rot` a unit quaternion. Composition has no shear: a child's
/// world position is `parent.pos + parent.rot * (local.pos * parent.scale)`, its rotation
/// `parent.rot * local.rot` and its scale `parent.scale * local.scale`.
///
/// Files write the rotation as `rot_deg = .{ pitch, yaw, roll }` in degrees, the angles of `Quat.fromEuler`: roll about
/// +z, then pitch about +x (positive looks up), then yaw about +y (positive turns left, seen from above). `rot_deg`
/// holds what the file said (270, -90 and 450 stay as written) while it agrees with `rot`; a save derives it from
/// `rot` once code changed `rot`. At pitch 90 or -90 the derived yaw is 0 and the roll carries the turn.
pub const Transform3D = struct {
    pub const scene_dims = .@"3d";
    pub const scene_runtime = .{"rot"};
    pub const scene_hints = .{ .rot_deg = .{ .step = 0.5 } };
    /// The position in metres, y up.
    pos: Vec3 = .{},
    rot: Quat = .{},
    /// Pitch, yaw and roll in degrees, the file's twin of `rot`.
    rot_deg: Vec3 = .{},
    scale: Vec3 = .one,

    pub fn matrix(self: Transform3D) Mat4 {
        return Mat4.compose(self.pos, self.rot, self.scale);
    }

    /// The world transform of a child with local transform `self` under `parent`.
    pub fn under(self: Transform3D, parent: GlobalTransform3D) GlobalTransform3D {
        return .{
            .pos = parent.pos.add(parent.rot.rotate(self.pos.mul(parent.scale))),
            .rot = parent.rot.mul(self.rot).normalized(),
            .scale = parent.scale.mul(self.scale),
        };
    }

    pub fn interpolate(prev: PrevTransform3D, cur: Transform3D, alpha: f32) Transform3D {
        if (!prev.valid) return cur;
        return .{
            .pos = prev.pos.lerp(cur.pos, alpha),
            .rot = Quat.slerp(prev.rot, cur.rot, alpha),
            .scale = prev.scale.lerp(cur.scale, alpha),
        };
    }

    pub const scene_derives = .{GlobalTransform3D};

    pub fn sceneDerive(w: *ecs.World, ents: []const Entity) void {
        for (ents) |e| {
            const g = w.get(GlobalTransform3D, e) orelse continue;
            g.* = computeWorld3D(w, e) orelse continue;
        }
    }
};

/// The world transform of a 3D entity, computed by `propagate3D`. Read-only for game code.
pub const GlobalTransform3D = struct {
    pos: Vec3 = .{},
    rot: Quat = .{},
    scale: Vec3 = .one,

    pub fn of(t: Transform3D) GlobalTransform3D {
        return .{ .pos = t.pos, .rot = t.rot, .scale = t.scale };
    }

    pub fn local(self: GlobalTransform3D) Transform3D {
        return .{ .pos = self.pos, .rot = self.rot, .scale = self.scale };
    }

    pub fn matrix(self: GlobalTransform3D) Mat4 {
        return Mat4.compose(self.pos, self.rot, self.scale);
    }

    /// The local transform that places a child at world transform `self` under `parent`.
    pub fn relativeTo(self: GlobalTransform3D, parent: GlobalTransform3D) Transform3D {
        const inv = parent.rot.conjugate();
        const d = inv.rotate(self.pos.sub(parent.pos));
        return .{
            .pos = .{ .x = div0(d.x, parent.scale.x), .y = div0(d.y, parent.scale.y), .z = div0(d.z, parent.scale.z) },
            .rot = inv.mul(self.rot).normalized(),
            .scale = .{ .x = div0(self.scale.x, parent.scale.x), .y = div0(self.scale.y, parent.scale.y), .z = div0(self.scale.z, parent.scale.z) },
        };
    }

    pub fn interpolate(prev: PrevTransform3D, cur: GlobalTransform3D, alpha: f32) Transform3D {
        return Transform3D.interpolate(prev, cur.local(), alpha);
    }
};

fn div0(a: f32, b: f32) f32 {
    return if (b != 0) a / b else 0;
}

/// The world transform at the start of the tick, for render interpolation (see `PrevTransform2D`).
pub const PrevTransform3D = struct {
    pos: Vec3 = .{},
    rot: Quat = .{},
    scale: Vec3 = .one,
    valid: bool = false,

    pub fn ofGlobal(t: GlobalTransform3D) PrevTransform3D {
        return .{ .pos = t.pos, .rot = t.rot, .scale = t.scale, .valid = true };
    }
};

/// Marks a world that has the 3D propagation, so `install3D` (also called by `physics3d.install`) runs once.
pub const Installed3D = struct {};

/// Registers the 3D propagation: `ensureGlobals3D` and `savePrev3D` in `.pre_update`, `propagate3D`
/// in `.post_update`, all in the set `.transform`. Calling it again does nothing. Works next to `install2D` (2D) in one world. A 3D entity may be a child
/// (`ChildOf`) only of a 3D entity.
pub fn install3D(w: *ecs.World) void {
    if (w.resource(Installed3D) != null) return;
    w.insertResource(Installed3D{});
    if (w.resource(Stats) == null) w.insertResource(Stats{});
    w.addSystemIn(.pre_update, .transform, "transform.ensureGlobals3D", ensureGlobals3D);
    w.addSystemIn(.pre_update, .transform, "transform.savePrev3D", savePrev3D);
    w.addSystemIn(.post_update, .transform, "transform.propagate3D", propagateSystem3D);
}

pub fn propagateSystem3D(w: *ecs.World) void {
    propagate3D(w);
}

/// A function the world calls at the end of every `propagate3D`. The 3D renderer inserts it to place the entities that
/// follow a joint (`render3d.JointAttachment`) and their descendants; no other code should.
pub const AfterPropagate3D = struct { f: *const fn (w: *ecs.World) void };

fn copyLocal3(g: *GlobalTransform3D, t: Transform3D) void {
    g.* = GlobalTransform3D.of(t);
}

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn resolveLevel3(level: u32, e: Entity, c: ChildOf, t: Transform3D, g: *GlobalTransform3D, cmd: *ecs.Commands) void {
    if (c.rt.depth != level) return;
    const w = cmd.world;
    var cur = c.parent;
    var k: u32 = 0;
    while (k < level) : (k += 1) {
        if (!w.isAlive(cur)) {
            cmd.destroy(e);
            return;
        }
        cur = (w.get(ChildOf, cur) orelse break).parent;
    }
    const pg = w.get(GlobalTransform3D, c.parent) orelse return;
    g.* = t.under(pg.*);
}

/// Adds `GlobalTransform3D` to every entity with `Transform3D` that has none (allocation free).
pub fn ensureGlobals3D(w: *ecs.World) void {
    var batch: [256]Entity = undefined;
    while (true) {
        var n: usize = 0;
        var it = w.query(.{ Transform3D, ecs.Without(GlobalTransform3D) }).chunks();
        outer: while (it.next()) |ch| {
            for (ch.entities()) |e| {
                if (n == batch.len) break :outer;
                batch[n] = e;
                n += 1;
            }
        }
        if (n == 0) return;
        const direct = w.structuralChangeAllowed();
        var cmd = w.commands();
        for (batch[0..n]) |e| {
            const t = w.get(Transform3D, e).?.*;
            if (direct) w.add(e, GlobalTransform3D.of(t)) else cmd.add(e, GlobalTransform3D.of(t));
        }
        if (n < batch.len or !direct) return;
    }
}

/// Computes `GlobalTransform3D` for every entity with a `Transform3D`, in the same levels as
/// `propagate2D`: roots copy their local transform, depth 1, 2, ... run one after the other, each in
/// parallel. Refreshes the cached depths of `ChildOf` when a parent link changed.
pub fn propagate3D(w: *ecs.World) void {
    const z = prof.zone("transform.propagate3d");
    defer z.end();
    const stats = w.resource(Stats) orelse blk: {
        w.insertResource(Stats{});
        break :blk w.resource(Stats).?;
    };
    w.query(.{ *GlobalTransform3D, Transform3D }).parEach(copyLocal3);
    defer if (w.resource(AfterPropagate3D)) |hook| hook.f(w);
    if (w.query(.{*ChildOf}).count() == 0) return;
    var pass: Pass = .{};
    w.query(.{ChildOf}).parEachCtx(&pass, checkParent);
    if (pass.dirty.load(.monotonic)) {
        w.query(.{*ChildOf}).parEachCtx(&pass, resolveDepth);
        stats.max_depth = pass.max.load(.monotonic);
    }
    var level: u32 = 1;
    const q = w.query(.{ ChildOf, Transform3D, *GlobalTransform3D });
    while (level <= stats.max_depth) : (level += 1) q.parEachCtx(level, resolveLevel3);
}

fn copyPrev3(p: *PrevTransform3D, g: GlobalTransform3D) void {
    p.* = PrevTransform3D.ofGlobal(g);
}

fn copyPrevRoot3(p: *PrevTransform3D, t: Transform3D) void {
    p.* = PrevTransform3D.ofGlobal(GlobalTransform3D.of(t));
}

/// `.pre_update`: remembers where every interpolated 3D entity was drawn at the end of the last tick, its
/// `GlobalTransform3D` (see `savePrev2D`).
pub fn savePrev3D(w: *ecs.World) void {
    w.query(.{ *PrevTransform3D, GlobalTransform3D }).parEach(copyPrev3);
    w.query(.{ *PrevTransform3D, Transform3D, ecs.Without(GlobalTransform3D), ecs.Without(ChildOf) }).parEach(copyPrevRoot3);
}

/// Moves `e` so that its world position is `pos` and, when `rot` is given, its world rotation is `rot`.
/// `e` and everything below it are drawn at the new place from the next frame on, not sliding from the
/// old one, and their `GlobalTransform3D` holds it at once (see `teleport2D`). `physics3d.teleport` also
/// makes a body jump.
pub fn teleport3D(w: *ecs.World, e: Entity, pos: Vec3, rot: ?Quat) void {
    const t = w.get(Transform3D, e) orelse return;
    var g = computeWorld3D(w, e).?;
    g.pos = pos;
    if (rot) |r| g.rot = r;
    const parent: ?Entity = if (w.get(ChildOf, e)) |c| if (c.parent.isNull() or !w.isAlive(c.parent)) null else c.parent else null;
    const local = if (parent) |p| g.relativeTo(computeWorld3D(w, p) orelse .{}) else g.local();
    t.pos = local.pos;
    if (rot != null) t.rot = local.rot;
    snapPrev3D(w, e);
    var it = w.query(.{ChildOf}).chunks();
    while (it.next()) |ch| for (ch.entities()) |x| if (!x.eql(e) and isDescendantOf(w, x, e)) snapPrev3D(w, x);
}

fn snapPrev3D(w: *ecs.World, e: Entity) void {
    const g = computeWorld3D(w, e) orelse return;
    if (w.get(GlobalTransform3D, e)) |p| p.* = g;
    if (w.get(PrevTransform3D, e)) |p| p.* = PrevTransform3D.ofGlobal(g);
}

/// The world transform of `e` from the local transforms up the chain (right before a propagation).
pub fn computeWorld3D(w: *ecs.World, e: Entity) ?GlobalTransform3D {
    const t = w.get(Transform3D, e) orelse return null;
    const c = w.get(ChildOf, e) orelse return GlobalTransform3D.of(t.*);
    return computeUnder3(w, t.*, c.parent, 0);
}

fn computeUnder3(w: *ecs.World, t: Transform3D, parent: Entity, depth: u32) GlobalTransform3D {
    if (parent.isNull() or depth >= max_depth or !w.isAlive(parent)) return GlobalTransform3D.of(t);
    const pt = w.get(Transform3D, parent) orelse return GlobalTransform3D.of(t);
    const pg: GlobalTransform3D = if (w.get(ChildOf, parent)) |pc| computeUnder3(w, pt.*, pc.parent, depth + 1) else GlobalTransform3D.of(pt.*);
    return t.under(pg);
}

/// The world transform as `propagate3D` left it, or the local one for an entity without a global.
pub fn world3D(w: *ecs.World, e: Entity) ?GlobalTransform3D {
    if (w.get(GlobalTransform3D, e)) |g| return g.*;
    const t = w.get(Transform3D, e) orelse return null;
    return GlobalTransform3D.of(t.*);
}

/// 3D counterpart of `setParent2D`.
pub fn setParent3D(w: *ecs.World, e: Entity, parent: ?Entity, keep: Keep) ParentError!void {
    if (!w.isAlive(e)) return error.Dead;
    if (w.get(Transform3D, e) == null) return error.NoTransform;
    const par: Entity = parent orelse Entity.null_entity;
    if (!par.isNull()) {
        if (!w.isAlive(par)) return error.Dead;
        if (w.get(Transform3D, par) == null) return error.NoTransform;
        if (isDescendantOf(w, par, e)) return error.Cycle;
    }
    const old_world = computeWorld3D(w, e).?;
    defer {
        ensureGlobals3D(w);
        propagate3D(w);
    }
    if (par.isNull()) {
        if (w.has(ChildOf, e)) w.remove(e, ChildOf);
        if (keep == .world) w.get(Transform3D, e).?.* = old_world.local();
    } else {
        if (w.get(ChildOf, e)) |c| {
            c.parent = par;
        } else {
            w.add(e, ChildOf{ .parent = par });
        }
        if (keep == .world) w.get(Transform3D, e).?.* = old_world.relativeTo(computeWorld3D(w, par).?);
    }
}

// ---------------------------------------------------------------------------------- helpers

/// Brings every world transform up to date outside a tick: adds the missing globals and propagates the 2D
/// tree, and the 3D tree when `install3D` ran.
pub fn propagateAll(w: *ecs.World) void {
    ensureGlobals2D(w);
    propagate2D(w);
    if (w.resource(Installed3D) == null) return;
    ensureGlobals3D(w);
    propagate3D(w);
}

/// The world transform of `e` computed from the local transforms up the chain, so it is right even
/// before `propagate2D` ran for a new or edited entity. Null when `e` has no `Transform2D`. A parent
/// that is dead or missing a transform counts as the identity.
pub fn computeWorld2D(w: *ecs.World, e: Entity) ?GlobalTransform2D {
    const t = w.get(Transform2D, e) orelse return null;
    const c = w.get(ChildOf, e) orelse return GlobalTransform2D.of(t.*);
    return computeUnder(w, t.*, c.parent, 0);
}

fn computeUnder(w: *ecs.World, t: Transform2D, parent: Entity, depth: u32) GlobalTransform2D {
    if (parent.isNull() or depth >= max_depth or !w.isAlive(parent)) return GlobalTransform2D.of(t);
    const pt = w.get(Transform2D, parent) orelse return GlobalTransform2D.of(t);
    const pg: GlobalTransform2D = if (w.get(ChildOf, parent)) |pc| computeUnder(w, pt.*, pc.parent, depth + 1) else GlobalTransform2D.of(pt.*);
    return t.under(pg);
}

/// The world transform as `propagate2D` left it, or the transform itself for an entity that has no
/// global yet. Null for an entity without `Transform2D`.
pub fn world2D(w: *ecs.World, e: Entity) ?GlobalTransform2D {
    if (w.get(GlobalTransform2D, e)) |g| return g.*;
    const t = w.get(Transform2D, e) orelse return null;
    return GlobalTransform2D.of(t.*);
}

/// The world position of `e`, or zero for an entity without a transform.
pub fn worldPos2D(w: *ecs.World, e: Entity) Vec2 {
    return (world2D(w, e) orelse return .{}).pos;
}

/// True when `e` is `ancestor` or below it.
pub fn isDescendantOf(w: *ecs.World, e: Entity, ancestor: Entity) bool {
    var cur = e;
    var n: u32 = 0;
    while (n <= max_depth) : (n += 1) {
        if (cur.eql(ancestor)) return true;
        const c = w.get(ChildOf, cur) orelse return false;
        if (c.parent.isNull()) return false;
        cur = c.parent;
    }
    return false;
}

pub const Keep = enum {
    /// The entity stays where it is in the world: its local transform is recomputed.
    world,
    /// The local transform stays, so the entity moves with its new parent.
    local,
};

pub const ParentError = error{ NoTransform, Cycle, Dead };

/// Makes `parent` the parent of `e` (null: a root). `keep` says whether the world transform or the
/// local transform survives. Adds or removes `ChildOf`. A parent that is `e` or below it is
/// `error.Cycle`. The globals are brought up to date before returning.
pub fn setParent2D(w: *ecs.World, e: Entity, parent: ?Entity, keep: Keep) ParentError!void {
    if (!w.isAlive(e)) return error.Dead;
    if (w.get(Transform2D, e) == null) return error.NoTransform;
    const par: Entity = parent orelse Entity.null_entity;
    if (!par.isNull()) {
        if (!w.isAlive(par)) return error.Dead;
        if (w.get(Transform2D, par) == null) return error.NoTransform;
        if (isDescendantOf(w, par, e)) return error.Cycle;
    }
    const old_world = computeWorld2D(w, e).?;
    defer {
        ensureGlobals2D(w);
        propagate2D(w);
    }
    if (par.isNull()) {
        if (w.has(ChildOf, e)) w.remove(e, ChildOf);
        // Structural changes move the entity's row: take the pointer afterwards.
        if (keep == .world) w.get(Transform2D, e).?.* = old_world.local();
    } else {
        if (w.get(ChildOf, e)) |c| {
            c.parent = par;
        } else {
            w.add(e, ChildOf{ .parent = par });
        }
        if (keep == .world) w.get(Transform2D, e).?.* = old_world.relativeTo(computeWorld2D(w, par).?);
    }
}

// ---------------------------------------------------------------------------------- tests

const testing = std.testing;

fn testWorld() !ecs.World {
    return ecs.World.init(.{ .gpa = testing.allocator, .threads = 2, .link = null });
}

fn approx(a: f32, b: f32) !void {
    try testing.expectApproxEqAbs(a, b, 1e-3);
}

test "transform: a child's global is the parent's global applied to its local" {
    var w = try testWorld();
    defer w.deinit();
    install2D(&w);
    const p = w.spawn(.{Transform2D{ .pos = .{ .x = 100, .y = 50 }, .rot = std.math.pi / 2.0, .scale = .{ .x = 2, .y = 2 } }});
    const c = w.spawn(.{ Transform2D{ .pos = .{ .x = 10, .y = 0 }, .rot = 0.5 }, ChildOf{ .parent = p } });
    const g = w.spawn(.{ Transform2D{ .pos = .{ .x = 1, .y = 0 } }, ChildOf{ .parent = c } });
    w.update(1.0 / 60.0);
    const gc = world2D(&w, c).?;
    // (10, 0) * 2 rotated a quarter turn is (0, 20).
    try approx(gc.pos.x, 100);
    try approx(gc.pos.y, 70);
    try approx(gc.rot, std.math.pi / 2.0 + 0.5);
    try approx(gc.scale.x, 2);
    const gg = world2D(&w, g).?;
    const expect = (Transform2D{ .pos = .{ .x = 1, .y = 0 } }).under(gc);
    try approx(gg.pos.x, expect.pos.x);
    try approx(gg.pos.y, expect.pos.y);
    try testing.expectEqual(@as(u32, 2), w.resource(Stats).?.max_depth);
}

test "transform: moving a parent moves its children, a destroyed parent takes them" {
    var w = try testWorld();
    defer w.deinit();
    install2D(&w);
    const p = w.spawn(.{Transform2D{}});
    const c = w.spawn(.{ Transform2D{ .pos = .{ .x = 5, .y = 5 } }, ChildOf{ .parent = p } });
    w.update(1.0 / 60.0);
    w.get(Transform2D, p).?.pos = .{ .x = 40, .y = -10 };
    w.update(1.0 / 60.0);
    try approx(world2D(&w, c).?.pos.x, 45);
    try approx(world2D(&w, c).?.pos.y, -5);
    w.destroy(p);
    w.update(1.0 / 60.0);
    try testing.expect(!w.isAlive(c));
}

test "transform: reparent keeps the world position or the local one" {
    var w = try testWorld();
    defer w.deinit();
    install2D(&w);
    const a = w.spawn(.{Transform2D{ .pos = .{ .x = 100, .y = 0 } }});
    const b = w.spawn(.{Transform2D{ .pos = .{ .x = 0, .y = 200 }, .rot = 0.3, .scale = .{ .x = 2, .y = 2 } }});
    const c = w.spawn(.{ Transform2D{ .pos = .{ .x = 7, .y = 3 } }, ChildOf{ .parent = a } });
    w.update(1.0 / 60.0);
    const before = world2D(&w, c).?;
    try setParent2D(&w, c, b, .world);
    const after = world2D(&w, c).?;
    try approx(before.pos.x, after.pos.x);
    try approx(before.pos.y, after.pos.y);
    try approx(before.rot, after.rot);
    try approx(before.scale.x, after.scale.x);
    try testing.expect(w.get(ChildOf, c).?.parent.eql(b));
    // keep local: the local numbers stay, the world position changes
    const local = w.get(Transform2D, c).?.*;
    try setParent2D(&w, c, a, .local);
    try approx(w.get(Transform2D, c).?.pos.x, local.pos.x);
    try approx(world2D(&w, c).?.pos.x, 100 + local.pos.x);
    // to a root: the world position stays
    const w0 = world2D(&w, c).?;
    try setParent2D(&w, c, null, .world);
    try testing.expect(!w.has(ChildOf, c));
    try approx(w.get(Transform2D, c).?.pos.x, w0.pos.x);
    // a cycle is refused
    try setParent2D(&w, c, a, .world);
    try testing.expectError(error.Cycle, setParent2D(&w, a, c, .world));
    try testing.expectError(error.Cycle, setParent2D(&w, a, a, .world));
}

test "transform: a cycle and a chain that is too deep stay roots" {
    var w = try testWorld();
    defer w.deinit();
    install2D(&w);
    const a = w.spawn(.{Transform2D{ .pos = .{ .x = 1 } }});
    const b = w.spawn(.{ Transform2D{ .pos = .{ .x = 2 } }, ChildOf{ .parent = a } });
    w.add(a, ChildOf{ .parent = b });
    w.update(1.0 / 60.0);
    try approx(world2D(&w, a).?.pos.x, 1);
    var prev = w.spawn(.{Transform2D{ .pos = .{ .x = 1 } }});
    var last = prev;
    for (0..max_depth + 4) |_| {
        last = w.spawn(.{ Transform2D{ .pos = .{ .x = 1 } }, ChildOf{ .parent = prev } });
        prev = last;
    }
    w.update(1.0 / 60.0);
    try approx(world2D(&w, last).?.pos.x, 1);
}

test "transform3d: a child's global is the parent's applied to its local, reparent keeps the world" {
    var w = try testWorld();
    defer w.deinit();
    install3D(&w);
    const q = Quat.axisAngle(Vec3.up, std.math.pi / 2.0);
    const p = w.spawn(.{Transform3D{ .pos = Vec3.v(10, 0, 0), .rot = q, .scale = Vec3.v(2, 2, 2) }});
    const c = w.spawn(.{ Transform3D{ .pos = Vec3.v(1, 0, 0) }, ChildOf{ .parent = p } });
    const g = w.spawn(.{ Transform3D{ .pos = Vec3.v(0, 1, 0) }, ChildOf{ .parent = c } });
    w.update(1.0 / 60.0);
    const gc = world3D(&w, c).?;
    // (1,0,0) scaled by 2 and turned a quarter about y is (0,0,-2).
    try testing.expect(gc.pos.approx(Vec3.v(10, 0, -2), 1e-4));
    try testing.expect(world3D(&w, g).?.pos.approx(Vec3.v(10, 2, -2), 1e-4));
    w.get(Transform3D, p).?.pos = Vec3.v(0, 5, 0);
    w.update(1.0 / 60.0);
    try testing.expect(world3D(&w, c).?.pos.approx(Vec3.v(0, 5, -2), 1e-4));
    const before = world3D(&w, c).?;
    const other = w.spawn(.{Transform3D{ .pos = Vec3.v(-3, 1, 2), .rot = Quat.axisAngle(Vec3.right, 0.4) }});
    w.update(1.0 / 60.0);
    try setParent3D(&w, c, other, .world);
    const after = world3D(&w, c).?;
    try testing.expect(before.pos.approx(after.pos, 1e-3));
    try testing.expect(before.rot.approx(after.rot, 1e-4));
    try testing.expectError(error.Cycle, setParent3D(&w, other, g, .world));
    w.destroy(other);
    w.update(1.0 / 60.0);
    try testing.expect(!w.isAlive(c));
}
