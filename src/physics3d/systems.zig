//! The 3D physics systems. One tick, in `.post_update` (after game code and scripts ran in `.update`):
//!
//!   syncBodies       create Jolt bodies for new entities, destroy those that lost a component, apply
//!                    teleports, velocity writes, forces and impulses of game code
//!   syncTerrains     build the height field body of each `Terrain3D` with a collision layer, again when it changed
//!   moveCharacters   move_and_slide for every `.character` body (Jolt's CharacterVirtual)
//!   driveKinematics  integrate `.kinematic` bodies and hand their new place to Jolt as a target
//!   stepWorld        JPH_PhysicsSystem_Update, on the ECS workers
//!   writeBack        copy the new place and velocity of the bodies that moved into the ECS
//!   collectEvents    gather, order and dispatch collision and trigger events
//!
//! plus the 3D propagation of `transform.zig` before the sync and after the events, and `savePrev3D` in
//! `.pre_update` (`physics3d.install` registers them). Everything runs on the thread that owns the ECS world.
//! Characters are moved one after the other in ECS order: CharacterVirtual moves its inner body and
//! pushes bodies through the shared world, so a parallel move would make the result depend on thread
//! timing (see "Characters" in physics3d.zig).
const comps = @import("components.zig");
const det = @import("../det.zig");
const ecs = @import("../ecs/ecs.zig");
const events = @import("events.zig");
const jc = @import("joltc");
const log = @import("../log.zig");
const pose = @import("pose.zig");
const prof = @import("../ecs/prof.zig");
const script = @import("../ecs/script.zig");
const std = @import("std");
const world_mod = @import("world.zig");

const Vec3 = pose.Vec3;
const Quat = pose.Quat;
const Entity = ecs.Entity;
const Transform3D = pose.Transform3D;
const Global = pose.GlobalTransform3D;
const tr = @import("../transform.zig");
const Body3D = comps.Body3D;
const BodyKind = comps.BodyKind;
const CharacterState3D = comps.CharacterState3D;
const Physics3D = world_mod.Physics3D;
const gpa = std.heap.c_allocator;
const terrain = @import("../render3d/terrain.zig");
const no_body = std.math.maxInt(u32);

fn resourceOf(w: *ecs.World) *Physics3D {
    return w.resource(Physics3D) orelse @panic("physics3d: Physics3D is not installed (call physics3d.install)");
}

fn v3(v: Vec3) jc.JPH_Vec3 {
    return .{ .x = v.x, .y = v.y, .z = v.z };
}
fn fromJ(v: jc.JPH_Vec3) Vec3 {
    return .{ .x = v.x, .y = v.y, .z = v.z };
}
fn q4(q: Quat) jc.JPH_Quat {
    return .{ .x = q.x, .y = q.y, .z = q.z, .w = q.w };
}
fn fromQ(q: jc.JPH_Quat) Quat {
    return .{ .x = q.x, .y = q.y, .z = q.z, .w = q.w };
}
inline fn sameV(a: Vec3, b: Vec3) bool {
    return a.x == b.x and a.y == b.y and a.z == b.z;
}
inline fn sameQ(a: Quat, b: Quat) bool {
    return a.x == b.x and a.y == b.y and a.z == b.z and a.w == b.w;
}

// ---------------------------------------------------------------------------------- bodies

fn destroyBody(p: *Physics3D, b: *Body3D) void {
    if (!b.rt.alive) return;
    p.destroyBody(&b.rt);
    b.rt.alive = false;
    b.rt.phys = null;
}

/// Systems that need the game's `Collider3D` type, so they are made per layer enum.
pub fn Pipeline(Layer: type) type {
    const Collider = comps.Collider3D(Layer);
    return struct {
        fn describe(t: Transform3D, b: *const Body3D, c: Collider) Physics3D.BodyDesc {
            return .{
                .kind = b.kind,
                .shape = c.shape,
                .offset = c.offset,
                .layer = @intCast(@backingInt(c.layer)),
                .is_trigger = c.is_trigger and b.kind != .character,
                .friction = c.friction,
                .restitution = c.restitution,
                .density = c.density,
                .pos = t.pos,
                .rot = t.rot,
                .velocity = b.velocity,
                .angular_velocity = b.angular_velocity,
                .gravity_scale = b.gravity_scale,
                .linear_damping = b.linear_damping,
                .angular_damping = b.angular_damping,
                .lock_rotation = b.lock_rotation,
                .lock_translation = b.lock_translation,
                .bullet = b.bullet,
                .can_sleep = b.can_sleep,
            };
        }

        /// Body lifetime and the game-to-Jolt direction of the sync.
        pub fn syncBodies(w: *ecs.World) void {
            const z = prof.zone("physics3d.sync");
            defer z.end();
            const p = resourceOf(w);
            const edit = w.editing();

            // A body whose collider was removed has no shape to keep.
            const q_orphan = w.query(.{ *Body3D, ecs.Without(Collider) });
            var it_orphan = q_orphan.chunks();
            while (it_orphan.next()) |ch| {
                for (ch.slice(Body3D)) |*b| destroyBody(p, b);
            }

            // A dynamic or character body is simulated in world space and may hang under a parent (its
            // local transform is derived from the world result), unless an ancestor is a simulated body
            // too: then it is made a root where it stands, and the log says so.
            var detach: std.ArrayList(Entity) = .empty;
            defer detach.deinit(gpa);
            const q_new = w.query(.{ *Body3D, Collider, Transform3D, ?Global });
            var it_new = q_new.chunks();
            while (it_new.next()) |ch| {
                const es = ch.entities();
                const gs = ch.slice(Global);
                for (es, ch.slice(Body3D), ch.slice(Collider), ch.slice(Transform3D), 0..) |e, *b, c, t, i| {
                    var old: u32 = no_body;
                    if (b.rebuild) {
                        if (b.rt.alive) old = b.rt.body;
                        destroyBody(p, b);
                        b.rt.failed = false;
                        b.rebuild = false;
                    }
                    if (b.rt.alive or b.rt.failed) continue;
                    const at: Transform3D = if (w.has(tr.ChildOf, e)) (tr.computeWorld3D(w, e) orelse Global.of(t)).local() else if (gs.len > 0) gs[i].local() else t;
                    if (!edit and (b.kind == .dynamic or b.kind == .character)) {
                        if (pose.hasSimulatedAncestor(w, Body3D, e)) detach.append(gpa, e) catch @panic("physics3d: out of memory");
                    }
                    createOne(.{ .w = w, .p = p, .e = e, .t = at, .b = b, .c = c });
                    if (old != no_body and b.rt.alive) p.replaced_by.put(gpa, old, b.rt.body) catch @panic("physics3d: out of memory");
                }
            }
            for (detach.items) |e| {
                log.warn("physics3d: a {s} body cannot sit under another simulated body; entity {d} is now a root at its world transform\n", .{ @tagName(w.get(Body3D, e).?.kind), e.index });
                if (tr.computeWorld3D(w, e)) |g| w.get(Transform3D, e).?.* = g.local();
                w.get(tr.ChildOf, e).?.parent = Entity.null_entity;
                var cmd = w.commands();
                cmd.remove(e, tr.ChildOf);
            }

            const stepping = !edit and w.time().dt > 0;
            const q_sync = w.query(.{ Transform3D, ?Global, *Body3D, ?tr.ChildOf });
            var it_sync = q_sync.chunks();
            while (it_sync.next()) |ch| {
                const gs = ch.slice(Global);
                const cs = ch.slice(tr.ChildOf);
                for (ch.slice(Transform3D), ch.slice(Body3D), 0..) |t, *b, i| syncOne(.{ .p = p, .t = if (gs.len > 0) gs[i].local() else t, .b = b, .parented = cs.len > 0 and !cs[i].parent.isNull(), .edit = edit, .stepping = stepping });
            }
        }

        /// Gives each `Terrain3D` with a collision layer of the game a static height field body, and builds it
        /// again when its heights, world transform, size, layer or friction changed.
        pub fn syncTerrains(w: *ecs.World) void {
            const z = prof.zone("physics3d.terrains");
            defer z.end();
            const p = resourceOf(w);
            const grids = terrain.Grids.of(w);
            grids.sweep(w);
            var gone: std.ArrayList(u64) = .empty;
            defer gone.deinit(gpa);
            var bodies = p.terrain_bodies.iterator();
            while (bodies.next()) |kv| {
                const e = Entity.fromBits(@intCast(kv.key_ptr.*));
                const keep = w.isAlive(e) and if (w.get(terrain.Terrain3D, e)) |t| t.collision_layer.len > 0 else false;
                if (!keep) gone.append(gpa, kv.key_ptr.*) catch @panic("physics3d: out of memory");
            }
            for (gone.items) |k| {
                const b = p.terrain_bodies.fetchRemove(k).?.value.body;
                if (b != no_body) p.destroyHeightField(b);
            }
            var ents: std.ArrayList(Entity) = .empty;
            defer ents.deinit(gpa);
            var it = w.query(.{terrain.Terrain3D}).chunks();
            while (it.next()) |ch| ents.appendSlice(gpa, ch.entities()) catch @panic("physics3d: out of memory");
            for (ents.items) |e| {
                const t = w.get(terrain.Terrain3D, e).?;
                if (t.collision_layer.len == 0) continue;
                const layer = std.meta.stringToEnum(Layer, t.collision_layer);
                const layer_bits: u8 = if (layer) |l| @intCast(@backingInt(l)) else std.math.maxInt(u8);
                const tt = terrain.Terrain.of(w, e);
                const want: ?Physics3D.TerrainBody = if (tt) |x| .{ .body = 0, .version = x.data.version, .pos = x.at.pos, .rot = x.at.rot, .scale = x.at.scale, .size = .{ x.terrain.size.x, x.terrain.size.y }, .layer = layer_bits, .friction = t.friction } else null;
                var old: u32 = no_body;
                if (p.terrain_bodies.get(e.toBits())) |had| {
                    if (want) |wb| if (had.sameSource(wb)) continue;
                    old = had.body;
                    if (had.body != no_body) p.destroyHeightField(had.body);
                    _ = p.terrain_bodies.remove(e.toBits());
                }
                var made = want orelse continue;
                made.body = no_body;
                if (layer == null) {
                    log.warn("physics3d: a Terrain3D has the collision layer \"{s}\", which is not a layer of the game; it has no collider\n", .{t.collision_layer});
                } else {
                    const d = tt.?.data;
                    made.body = p.createHeightField(.{ .e = e, .samples = d.samples, .heights = d.heights, .size = made.size, .pos = made.pos, .rot = made.rot, .scale = made.scale, .layer = layer_bits, .friction = t.friction }) orelse blk: {
                        log.warn("physics3d: Jolt cannot build the height field of the Terrain3D of entity {d}\n", .{e.index});
                        break :blk no_body;
                    };
                }
                if (old != no_body and made.body != no_body) p.replaced_by.put(gpa, old, made.body) catch @panic("physics3d: out of memory");
                p.terrain_bodies.put(gpa, e.toBits(), made) catch @panic("physics3d: out of memory");
            }
        }

        fn createOne(o: struct { w: *ecs.World, p: *Physics3D, e: Entity, t: Transform3D, b: *Body3D, c: Collider }) void {
            const d = describe(o.t, o.b, o.c);
            if (o.b.kind == .character) {
                const state: CharacterState3D = if (o.w.get(CharacterState3D, o.e)) |s| s.* else .{};
                const made = o.p.createCharacter(o.e, d, state) orelse {
                    log.warn("physics3d: entity {d} has a character shape Jolt cannot build\n", .{o.e.index});
                    o.b.rt.failed = true;
                    return;
                };
                o.b.rt = .{ .alive = true, .phys = o.p, .layer = d.layer, .body = made.inner, .character = made.character, .last_pos = o.t.pos, .last_rot = o.t.rot, .last_vel = o.b.velocity, .last_av = o.b.angular_velocity };
                return;
            }
            if (d.kind == .dynamic and !d.is_trigger and world_mod.allowedDofs(d.lock_translation, d.lock_rotation) == 0) {
                log.err("physics3d: entity {d} is a dynamic body that locks every axis of translation and rotation; it is not built (unlock one axis, or make it static)\n", .{o.e.index});
                o.b.rt.failed = true;
                return;
            }
            const id = o.p.createBody(o.e, d) orelse {
                log.warn("physics3d: entity {d} has a shape Jolt cannot build (a hull needs 4 points that are not coplanar, a mesh needs triangles)\n", .{o.e.index});
                o.b.rt.failed = true;
                return;
            };
            o.b.rt = .{ .alive = true, .phys = o.p, .layer = d.layer, .body = id, .last_pos = o.t.pos, .last_rot = o.t.rot, .last_vel = o.b.velocity, .last_av = o.b.angular_velocity };
        }
    };
}

/// A parented body's world place is recomputed from local numbers every tick and may differ from what
/// Jolt gave in the last bits; only a real change counts.
inline fn movedFrom(t: Transform3D, rt: anytype, parented: bool) bool {
    if (!parented) return !sameV(t.pos, rt.last_pos) or !sameQ(t.rot, rt.last_rot);
    const eps: f32 = 1e-5;
    return @abs(t.pos.x - rt.last_pos.x) > eps or @abs(t.pos.y - rt.last_pos.y) > eps or @abs(t.pos.z - rt.last_pos.z) > eps or
        @abs(t.rot.x - rt.last_rot.x) > eps or @abs(t.rot.y - rt.last_rot.y) > eps or @abs(t.rot.z - rt.last_rot.z) > eps or @abs(t.rot.w - rt.last_rot.w) > eps;
}

/// `t` is the world transform of the body.
fn syncOne(o: struct { p: *Physics3D, t: Transform3D, b: *Body3D, parented: bool, edit: bool, stepping: bool }) void {
    const p = o.p;
    const t = o.t;
    const b = o.b;
    const rt = &b.rt;
    if (!rt.alive) return;
    defer if (o.stepping or o.edit or b.kind != .dynamic) {
        rt.pushes = .{};
    };
    const kind: BodyKind = if (o.edit and b.kind == .kinematic) .static else b.kind;
    switch (kind) {
        .static, .dynamic => {
            if (rt.teleport or movedFrom(t, rt, o.parented)) {
                const pos = v3(t.pos);
                const rot = q4(t.rot);
                jc.JPH_BodyInterface_SetPositionAndRotation(p.body_if_nolock, rt.body, &pos, &rot, jc.JPH_Activation_Activate);
                rt.last_pos = t.pos;
                rt.last_rot = t.rot;
                rt.teleport = false;
            }
            if (b.kind == .dynamic) {
                if (!sameV(b.velocity, rt.last_vel)) {
                    var v = v3(b.velocity);
                    jc.JPH_BodyInterface_SetLinearVelocity(p.body_if_nolock, rt.body, &v);
                    rt.last_vel = b.velocity;
                }
                if (!sameV(b.angular_velocity, rt.last_av)) {
                    var v = v3(b.angular_velocity);
                    jc.JPH_BodyInterface_SetAngularVelocity(p.body_if_nolock, rt.body, &v);
                    rt.last_av = b.angular_velocity;
                }
                // Jolt applies a force in the coming step and clears it after.
                const pushes = rt.pushes;
                if (o.stepping) {
                    var torque = pushes.torque;
                    var angular: Vec3 = .zero;
                    if (pushes.has_at) {
                        var com: jc.JPH_RVec3 = undefined;
                        jc.JPH_BodyInterface_GetCenterOfMassPosition(p.body_if_nolock, rt.body, &com);
                        const lever = pushes.at_ref.sub(.{ .x = @floatCast(com.x), .y = @floatCast(com.y), .z = @floatCast(com.z) });
                        torque = torque.add(pushes.at_moment).add(lever.cross(pushes.at_force));
                        angular = pushes.at_angular.add(lever.cross(pushes.at_impulse));
                    }
                    const force = pushes.force.add(pushes.at_force);
                    if (!sameV(force, .zero) or !sameV(torque, .zero)) {
                        var f = v3(force);
                        var tq = v3(torque);
                        jc.JPH_BodyInterface_AddForceAndTorque(p.body_if_nolock, rt.body, &f, &tq);
                    }
                    const impulse = pushes.impulse.add(pushes.at_impulse);
                    if (!sameV(impulse, .zero)) {
                        var i = v3(impulse);
                        jc.JPH_BodyInterface_AddImpulse(p.body_if_nolock, rt.body, &i);
                    }
                    if (!sameV(angular, .zero)) {
                        var a = v3(angular);
                        jc.JPH_BodyInterface_AddAngularImpulse(p.body_if_nolock, rt.body, &a);
                    }
                }
            }
        },
        // Kinematic and character bodies treat a write to `Transform3D` as motion (see
        // `driveKinematics` and `moveCharacters`); only `physics3d.teleport` jumps a kinematic body.
        .kinematic => if (rt.teleport) {
            const pos = v3(t.pos);
            const rot = q4(t.rot);
            jc.JPH_BodyInterface_SetPositionAndRotation(p.body_if_nolock, rt.body, &pos, &rot, jc.JPH_Activation_Activate);
            rt.last_pos = t.pos;
            rt.last_rot = t.rot;
            rt.teleport = false;
            rt.moving = false;
        },
        .character => if (o.edit and movedFrom(t, rt, o.parented)) {
            const ch: *jc.JPH_CharacterVirtual = @ptrCast(@alignCast(rt.character.?));
            const pos = v3(t.pos);
            const rot = q4(t.rot);
            jc.JPH_CharacterVirtual_SetPosition(ch, &pos);
            jc.JPH_CharacterVirtual_SetRotation(ch, &rot);
            rt.last_pos = t.pos;
            rt.last_rot = t.rot;
        },
    }
}

// ---------------------------------------------------------------------------------- characters

fn cosDeg(deg: f32) f32 {
    return det.cos(std.math.degreesToRadians(deg));
}

fn moveOne(o: struct { w: *ecs.World, p: *Physics3D, e: Entity, t: *Transform3D, b: *Body3D, cs: *CharacterState3D, dt: f32 }) void {
    if (o.b.kind != .character or !o.b.rt.alive) return;
    const rt = &o.b.rt;
    const ch: *jc.JPH_CharacterVirtual = @ptrCast(@alignCast(rt.character.?));
    // The character lives in world space: its place comes from the global transform.
    const wt: Transform3D = if (o.w.get(Global, o.e)) |g| g.local() else o.t.*;

    const parented = o.w.has(tr.ChildOf, o.e);
    const pos_moved = if (parented) @abs(wt.pos.x - rt.last_pos.x) > 1e-5 or @abs(wt.pos.y - rt.last_pos.y) > 1e-5 or @abs(wt.pos.z - rt.last_pos.z) > 1e-5 else !sameV(wt.pos, rt.last_pos);
    if (rt.teleport or pos_moved) {
        const pos = v3(wt.pos);
        jc.JPH_CharacterVirtual_SetPosition(ch, &pos);
        if (rt.teleport) {
            const zero = v3(.zero);
            jc.JPH_CharacterVirtual_SetLinearVelocity(ch, &zero);
            o.cs.air_time = 0;
        }
        rt.teleport = false;
    }
    if (!sameQ(wt.rot, rt.last_rot)) {
        const rot = q4(wt.rot);
        jc.JPH_CharacterVirtual_SetRotation(ch, &rot);
    }
    const settings_changed = false;
    _ = settings_changed;
    jc.JPH_CharacterBase_SetMaxSlopeAngle(@ptrCast(ch), std.math.degreesToRadians(o.cs.max_slope_deg));
    jc.JPH_CharacterVirtual_SetMass(ch, o.cs.mass);
    jc.JPH_CharacterVirtual_SetMaxStrength(ch, o.cs.push_strength);

    // The character rides what it stands on: the ground's velocity is added to the move
    // and left out of the velocity written back.
    const vel_in = o.b.velocity;
    const vin = v3(if (o.cs.on_floor) vel_in.add(o.cs.floor_velocity) else vel_in);
    jc.JPH_CharacterVirtual_SetLinearVelocity(ch, &vin);

    const ext: jc.JPH_ExtendedUpdateSettings = .{
        .stickToFloorStepDown = v3(.{ .y = -o.cs.floor_snap }),
        .walkStairsStepUp = v3(.{ .y = o.cs.step_height }),
        .walkStairsMinStepForward = 0.02,
        .walkStairsStepForwardTest = 0.15,
        .walkStairsCosAngleForwardContact = cosDeg(75),
        .walkStairsStepDownExtra = v3(.zero),
    };
    const layer = world_mod.ObjLayer.make(.{ .layer = rt.layer, .trigger = false, .moving = true });
    jc.JPH_CharacterVirtual_ExtendedUpdate(ch, o.dt, &ext, layer, o.p.system, null, null, o.p.thread_alloc[0]);

    var pos: jc.JPH_Vec3 = undefined;
    jc.JPH_CharacterVirtual_GetPosition(ch, &pos);
    const new_pos = fromJ(pos);
    pose.writePos(o.w, o.e, new_pos);
    rt.last_pos = new_pos;
    rt.last_rot = wt.rot;

    // Ground.
    const gs = jc.JPH_CharacterBase_GetGroundState(@ptrCast(ch));
    o.cs.ground = switch (gs) {
        jc.JPH_GroundState_OnGround => .on_ground,
        jc.JPH_GroundState_OnSteepGround => .on_steep_ground,
        jc.JPH_GroundState_NotSupported => .not_supported,
        else => .in_air,
    };
    o.cs.on_floor = o.cs.ground == .on_ground;
    if (o.cs.ground == .on_ground or o.cs.ground == .on_steep_ground) {
        var n: jc.JPH_Vec3 = undefined;
        jc.JPH_CharacterBase_GetGroundNormal(@ptrCast(ch), &n);
        o.cs.floor_normal = fromJ(n);
        var gv: jc.JPH_Vec3 = undefined;
        jc.JPH_CharacterBase_GetGroundVelocity(@ptrCast(ch), &gv);
        o.cs.floor_velocity = fromJ(gv);
        const gid = jc.JPH_CharacterBase_GetGroundBodyId(@ptrCast(ch));
        o.cs.floor_entity = o.p.entityOf(gid) orelse Entity.null_entity;
    } else {
        o.cs.floor_velocity = .zero;
        o.cs.floor_entity = Entity.null_entity;
    }
    o.cs.air_time = if (o.cs.on_floor) 0 else o.cs.air_time + o.dt;

    // Walls, ceilings and the velocity left after sliding. Walls and slopes that are too steep take
    // the horizontal part of the velocity that points into them; the vertical part is only cleared by
    // ground (falling) and ceilings (rising), so sliding never turns into an upward speed.
    const cos_slope = cosDeg(o.cs.max_slope_deg);
    var v = vel_in;
    o.cs.on_wall = false;
    o.cs.on_ceiling = false;
    const n_contacts = jc.JPH_CharacterVirtual_GetNumActiveContacts(ch);
    var i: u32 = 0;
    while (i < n_contacts) : (i += 1) {
        var c: jc.JPH_CharacterContact = undefined;
        jc.JPH_CharacterVirtual_GetActiveContact(ch, i, &c);
        if (!c.hadCollision or c.wasDiscarded or c.isSensorB) continue;
        const n = fromJ(c.surfaceNormal);
        if (n.y < -0.7) {
            o.cs.on_ceiling = true;
            if (v.y > 0) v.y = 0;
        } else if (n.y < cos_slope) {
            o.cs.on_wall = true;
            o.cs.wall_normal = n;
            const nh = (Vec3{ .x = n.x, .z = n.z }).normalized();
            const into = v.x * nh.x + v.z * nh.z;
            if (into < 0) {
                v.x -= nh.x * into;
                v.z -= nh.z * into;
            }
        }
    }
    if (o.cs.on_floor and v.y < 0) v.y = 0;
    o.b.velocity = v;
    rt.last_vel = v;
}

pub fn moveCharacters(w: *ecs.World) void {
    const z = prof.zone("physics3d.characters");
    defer z.end();
    const p = resourceOf(w);
    const dt = w.time().dt;
    if (dt > 0) {
        const q = w.query(.{ *Transform3D, *Body3D, *CharacterState3D });
        var it = q.chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(Transform3D), ch.slice(Body3D), ch.slice(CharacterState3D)) |e, *t, *b, *cs| moveOne(.{ .w = w, .p = p, .e = e, .t = t, .b = b, .cs = cs, .dt = dt });
        }
    }

    // A character that was spawned without its state gets one now.
    const q_missing = w.query(.{ Body3D, ecs.Without(CharacterState3D) });
    var it = q_missing.chunks();
    var cmd = w.commands();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Body3D)) |e, b| {
            if (b.kind == .character) cmd.add(e, CharacterState3D{});
        }
    }
}

// ---------------------------------------------------------------------------------- kinematics

/// Integrates a rotation by an angular velocity (world axes) over `dt`.
fn integrate(q: Quat, w: Vec3, dt: f32) Quat {
    const wq: Quat = .{ .x = w.x, .y = w.y, .z = w.z, .w = 0 };
    const d = wq.mul(q);
    return (Quat{ .x = q.x + 0.5 * dt * d.x, .y = q.y + 0.5 * dt * d.y, .z = q.z + 0.5 * dt * d.z, .w = q.w + 0.5 * dt * d.w }).normalized();
}

/// Kinematic bodies integrate their velocity here and hand their new transform to Jolt as a target,
/// so Jolt moves them with the velocity that reaches it this step and pushes dynamic bodies out of
/// the way.
pub fn driveKinematics(w: *ecs.World) void {
    const z = prof.zone("physics3d.kinematics");
    defer z.end();
    const dt = w.time().dt;
    if (dt <= 0) return;
    const p = resourceOf(w);
    const q = w.query(.{ *Transform3D, *Body3D });
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Transform3D), ch.slice(Body3D)) |e, *t, *b| {
            const rt = &b.rt;
            if (!rt.alive or b.kind != .kinematic) continue;
            // The velocity is in the parent's space; Jolt gets the world place.
            t.pos = t.pos.add(b.velocity.scale(dt));
            if (b.angular_velocity.x != 0 or b.angular_velocity.y != 0 or b.angular_velocity.z != 0) t.rot = integrate(t.rot, b.angular_velocity, dt);
            var wt = t.*;
            const parented = if (w.get(tr.ChildOf, e)) |co| !co.parent.isNull() else false;
            if (parented) wt = (tr.computeWorld3D(w, e) orelse Global.of(t.*)).local();
            const moved = movedFrom(wt, rt, parented);
            if (moved or rt.moving) {
                var pos = v3(wt.pos);
                var rot = q4(wt.rot);
                jc.JPH_BodyInterface_MoveKinematic(p.body_if_nolock, rt.body, &pos, &rot, dt);
                rt.moving = moved;
                rt.last_pos = wt.pos;
                rt.last_rot = wt.rot;
            }
        }
    }
}

// ---------------------------------------------------------------------------------- step

pub fn stepWorld(w: *ecs.World) void {
    const z = prof.zone("physics3d.step");
    defer z.end();
    if (w.time().dt <= 0) return;
    resourceOf(w).step(w.time().dt);
}

/// Dynamic bodies that are awake: their new place and velocity go back to the ECS. Sleeping bodies
/// cost nothing here.
pub fn writeBack(w: *ecs.World) void {
    const z = prof.zone("physics3d.writeback");
    defer z.end();
    const p = resourceOf(w);

    // Bodies that woke or fell asleep, in a fixed order. A body that fell asleep rests: its velocity is
    // zero.
    var acts: std.ArrayList(world_mod.ActEvent) = .empty;
    defer acts.deinit(gpa);
    for (p.acts) |*list| {
        acts.appendSlice(gpa, list.items) catch @panic("physics3d: out of memory");
        list.clearRetainingCapacity();
    }
    std.mem.sort(world_mod.ActEvent, acts.items, {}, world_mod.ActEvent.lessThan);
    for (acts.items) |ev| {
        if (p.infoMut(ev.id)) |info| info.awake = ev.awake;
        if (ev.awake or ev.ud == 0) continue;
        const e = Entity.fromBits(@intCast(ev.ud - 1));
        if (!w.isAlive(e)) continue;
        const b = w.get(Body3D, e) orelse continue;
        if (b.kind != .dynamic) continue;
        b.velocity = .zero;
        b.angular_velocity = .zero;
        b.rt.last_vel = .zero;
        b.rt.last_av = .zero;
    }

    const n = jc.JPH_PhysicsSystem_GetNumActiveBodies(p.system, jc.JPH_BodyType_Rigid);
    const ids = jc.JPH_PhysicsSystem_GetActiveBodiesUnsafe(p.system, jc.JPH_BodyType_Rigid);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const id = ids[i];
        const info = p.infoOf(id) orelse continue;
        if (info.flags & world_mod.BodyInfo.dynamic == 0) continue;
        const e = info.entity;
        const b = w.get(Body3D, e) orelse continue;
        if (w.get(Transform3D, e) == null) continue;
        if (!b.rt.alive) continue;
        var pos: jc.JPH_Vec3 = undefined;
        var rot: jc.JPH_Quat = undefined;
        jc.JPH_BodyInterface_GetPositionAndRotation(p.body_if_nolock, id, &pos, &rot);
        var lv: jc.JPH_Vec3 = undefined;
        var av: jc.JPH_Vec3 = undefined;
        jc.JPH_BodyInterface_GetLinearAndAngularVelocity(p.body_if_nolock, id, &lv, &av);
        const wp = fromJ(pos);
        const wr = fromQ(rot);
        pose.write(w, e, .{ .pos = wp, .rot = wr });
        b.velocity = fromJ(lv);
        b.angular_velocity = fromJ(av);
        b.rt.last_pos = wp;
        b.rt.last_rot = wr;
        b.rt.last_vel = b.velocity;
        b.rt.last_av = b.angular_velocity;
    }
}

// ---------------------------------------------------------------------------------- events

inline fn pairFirst(a: Entity, b: Entity) Entity {
    return if (a.toBits() < b.toBits()) a else b;
}

inline fn pairSecond(a: Entity, b: Entity) Entity {
    return if (a.toBits() < b.toBits()) b else a;
}

fn push(list: *std.ArrayList(events.Event), kind: events.EventKind, a: Entity, b: Entity) void {
    if (a.eql(b)) return;
    list.append(gpa, .{ .kind = kind, .a = a, .b = b }) catch @panic("physics3d: out of memory");
}

pub fn collectEvents(w: *ecs.World) void {
    const z = prof.zone("physics3d.events");
    defer z.end();
    const p = resourceOf(w);
    const queue = w.resource(ecs.Events(events.Event)) orelse @panic("physics3d: the queue of collision events is not installed");
    const list = &p.tick_events;
    list.clearRetainingCapacity();

    // Contact changes arrive from any thread in any order. Sorted, they update the pair table the
    // same way for every worker count: an enter when the first contact of a pair appears, an exit
    // when the last one goes.
    var all: std.ArrayList(world_mod.RawEvent) = .empty;
    defer all.deinit(gpa);
    for (p.raw) |*l| {
        all.appendSlice(gpa, l.items) catch @panic("physics3d: out of memory");
        l.clearRetainingCapacity();
    }
    std.mem.sort(world_mod.RawEvent, all.items, {}, world_mod.RawEvent.lessThan);

    // The pairs of a destroyed body start again from no contact, under the body built in its place. Jolt
    // ends the contacts of the old body, but under its id, which no pair has any more.
    const Carried = struct { key: world_mod.PairKey, gone: bool };
    var carried: std.ArrayList(Carried) = .empty;
    defer carried.deinit(gpa);
    if (p.replaced_by.count() > 0) {
        var it = p.pairs.iterator();
        while (it.next()) |kv| {
            const ra = p.replaced_by.get(kv.value_ptr.ida);
            const rb = p.replaced_by.get(kv.value_ptr.idb);
            if (ra == null and rb == null) continue;
            const gone = (ra != null and ra.? == null) or (rb != null and rb.? == null);
            carried.append(gpa, .{ .key = kv.key_ptr.*, .gone = gone }) catch @panic("physics3d: out of memory");
        }
        for (carried.items) |*c| {
            var pi = p.pairs.fetchRemove(c.key).?.value;
            if (p.replaced_by.get(pi.ida)) |r| if (r) |n| {
                pi.ida = n;
            };
            if (p.replaced_by.get(pi.idb)) |r| if (r) |n| {
                pi.idb = n;
            };
            pi.count = 0;
            pi.carried = true;
            pi.dormant = false;
            pi.listed = false;
            pi.grace = 0;
            c.key = world_mod.pairKey(pi.ida, pi.idb);
            p.pairs.put(gpa, c.key, pi) catch @panic("physics3d: out of memory");
        }
        p.replaced_by.clearRetainingCapacity();
    }

    for (all.items) |ev| {
        const key = world_mod.pairKey(ev.a, ev.b);
        if (ev.kind == 0) {
            const gop = p.pairs.getOrPut(gpa, key) catch @panic("physics3d: out of memory");
            if (gop.found_existing) {
                // A pair that slept and wakes gets its contacts again: no new enter.
                gop.value_ptr.dormant = false;
                gop.value_ptr.count += 1;
                continue;
            }
            const trigger = ev.a_trigger or ev.b_trigger;
            // The trigger is `a` of a trigger event.
            const swap = trigger and ev.b_trigger;
            gop.value_ptr.* = .{
                .count = 1,
                .ea = if (swap) ev.eb else ev.ea,
                .eb = if (swap) ev.ea else ev.eb,
                .ida = if (swap) ev.b else ev.a,
                .idb = if (swap) ev.a else ev.b,
                .trigger = trigger,
                .char_pair = ev.from_char,
            };
            const pi = gop.value_ptr.*;
            if (pi.trigger) push(list, .trigger_enter, pi.ea, pi.eb) else push(list, .collision_enter, pairFirst(pi.ea, pi.eb), pairSecond(pi.ea, pi.eb));
        } else if (p.pairs.getPtr(key)) |pi| {
            if (pi.count > 0) pi.count -= 1;
            if (pi.count > 0 or pi.carried) continue;
            p.lastContactEnded(key);
        }
    }
    for (carried.items) |c| {
        const pi = p.pairs.getPtr(c.key) orelse continue;
        pi.carried = false;
        if (pi.count > 0) continue;
        if (c.gone) p.endPair(c.key) else p.lastContactEnded(c.key);
    }
    // A dormant pair ends when nothing sleeps any more and no contact came back.
    var keep: usize = 0;
    for (p.dormant.items) |key| {
        const pi = p.pairs.getPtr(key) orelse continue;
        if (!pi.dormant or pi.count > 0) {
            pi.listed = false;
            continue;
        }
        if (p.sleeping(pi.*)) {
            p.dormant.items[keep] = key;
            keep += 1;
        } else if (pi.grace > 0) {
            pi.grace -= 1;
            p.dormant.items[keep] = key;
            keep += 1;
        } else p.endPair(key);
    }
    p.dormant.shrinkRetainingCapacity(keep);

    std.mem.sort(events.Event, list.items, {}, events.Event.lessThan);

    for (list.items) |ev| queue.send(ev);
    for (list.items) |ev| {
        if (w.isAlive(ev.a)) script.runEventHooks(w, ev.kind, ev.a, ev.b);
        if (w.isAlive(ev.b)) script.runEventHooks(w, ev.kind, ev.b, ev.a);
    }
}
