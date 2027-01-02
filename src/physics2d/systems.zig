//! The physics systems. One tick, in `.post_update` (after game code and scripts ran in `.update`):
//!
//!   propagate        world transforms of this tick's starting state (`transform.propagate2D`)
//!   syncBodies       create Box2D bodies for new entities, destroy those that lost a component, apply
//!                    teleports, velocity writes, forces and impulses of game code
//!   moveCharacters   move_and_slide for every `.character` body, on all workers
//!   driveKinematics  integrate `.kinematic` bodies, hand the new place of kinematic and character
//!                    bodies to Box2D as a target
//!   stepWorld        b2World_Step (parallel on the ECS workers)
//!   writeBack        copy the new place and velocity of the bodies that moved into the ECS
//!   collectEvents    gather, order and dispatch collision and trigger events
//!   propagate        world transforms again, now that the bodies moved
//!
//! plus `transform.savePrev2D` in `.pre_update`. Everything runs on the thread that owns the ECS world except
//! the character moves, which only read the Box2D world.
const b2 = @import("box2d");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const events = @import("events.zig");
const layers = @import("layers.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const Mover = @import("mover.zig").Mover;
const prof = @import("../ecs/prof.zig");
const script = @import("../ecs/script.zig");
const std = @import("std");
const tilemap2d = @import("../tilemap2d.zig");
const tr = @import("../transform.zig");
const world_mod = @import("world.zig");

const Vec2 = m.Vec2;
const Entity = ecs.Entity;
const Transform2D = comps.Transform2D;
const Global = comps.GlobalTransform2D;
const PrevTransform2D = comps.PrevTransform2D;
const Body2D = comps.Body2D;
const CharacterState2D = comps.CharacterState2D;
const Physics2D = world_mod.Physics2D;
const ShapeInfo = world_mod.ShapeInfo;
const TouchKey = world_mod.TouchKey;
const Class = layers.Class;
const gpa = std.heap.c_allocator;

inline fn rotOf(angle: f32) b2.b2Rot {
    return .{ .c = m.det.cos(angle), .s = m.det.sin(angle) };
}

inline fn angleOf(q: b2.b2Rot) f32 {
    return m.det.atan2(q.s, q.c);
}

fn resourceOf(w: *ecs.World) *Physics2D {
    return w.resource(Physics2D) orelse @panic("physics2d: Physics2D is not installed (call physics2d.install)");
}

// ---------------------------------------------------------------------------------- pre_update

pub fn propagateBefore(w: *ecs.World) void {
    tr.propagate2D(w);
}

pub fn propagateAfter(w: *ecs.World) void {
    tr.propagate2D(w);
}

/// True when an ancestor of `e` is a dynamic or character body.
fn hasSimulatedAncestor(w: *ecs.World, e: Entity) bool {
    var cur = e;
    var n: u32 = 0;
    while (n < tr.max_depth) : (n += 1) {
        const c = w.get(tr.ChildOf, cur) orelse return false;
        if (c.parent.isNull()) return false;
        cur = c.parent;
        if (w.get(Body2D, cur)) |b| if (b.kind == .dynamic or b.kind == .character) return true;
    }
    return false;
}

/// The world transform of the parent of `e` as the last propagation left it; null for a root.
fn parentGlobal(w: *ecs.World, e: Entity) ?Global {
    const c = w.get(tr.ChildOf, e) orelse return null;
    if (c.parent.isNull()) return null;
    return (w.get(Global, c.parent) orelse return null).*;
}

/// Sets the place of a simulated body from a world position: the global directly, the local transform
/// relative to the parent.
fn setWorldPos(w: *ecs.World, e: Entity, t: *Transform2D, pos: Vec2) void {
    const g = w.get(Global, e) orelse {
        t.pos = pos;
        return;
    };
    g.pos = pos;
    t.pos = if (parentGlobal(w, e)) |pg| g.relativeTo(pg).pos else pos;
}

// ---------------------------------------------------------------------------------- bodies

fn moverCapsule(c: anytype) struct { c1: Vec2, c2: Vec2, radius: f32 } {
    return switch (c.shape) {
        .capsule => |cap| .{ .c1 = c.offset.add(cap.a), .c2 = c.offset.add(cap.b), .radius = cap.radius },
        .circle => |r| .{ .c1 = c.offset, .c2 = c.offset, .radius = r },
        .box => |h| if (h.y >= h.x)
            .{ .c1 = c.offset.add(.{ .x = 0, .y = -(h.y - h.x) }), .c2 = c.offset.add(.{ .x = 0, .y = h.y - h.x }), .radius = h.x }
        else
            .{ .c1 = c.offset.add(.{ .x = -(h.x - h.y), .y = 0 }), .c2 = c.offset.add(.{ .x = h.x - h.y, .y = 0 }), .radius = h.y },
    };
}

fn createBody(p: *Physics2D, e: Entity, t: Transform2D, b: *Body2D, c: anytype) void {
    const kind = b.kind;
    var bd = b2.b2DefaultBodyDef();
    bd.type = switch (kind) {
        .static => b2.b2_staticBody,
        .kinematic, .character => b2.b2_kinematicBody,
        .dynamic => b2.b2_dynamicBody,
    };
    bd.position = .{ .x = t.pos.x, .y = t.pos.y };
    bd.rotation = rotOf(t.rot);
    bd.enableSleep = b.can_sleep;
    if (kind == .dynamic) {
        bd.linearVelocity = .{ .x = b.velocity.x, .y = b.velocity.y };
        bd.angularVelocity = b.angular_velocity;
        bd.linearDamping = b.linear_damping;
        bd.angularDamping = b.angular_damping;
        bd.gravityScale = b.gravity_scale;
        bd.motionLocks = .{ .linearX = b.lock_translation.x, .linearY = b.lock_translation.y, .angularZ = b.lock_rotation.z };
        bd.isBullet = b.bullet;
    }
    const body = b2.b2CreateBody(p.id, &bd);
    p.setBody(body, e);

    const layer: u8 = @intCast(@backingInt(c.layer));
    const class: u64 = if (c.is_trigger) Class.all else if (c.one_way) Class.all | Class.solid else Class.all | Class.solid | Class.no_one_way;
    var sd = b2.b2DefaultShapeDef();
    sd.density = c.density;
    sd.material.friction = c.friction;
    sd.material.restitution = c.restitution;
    sd.filter.categoryBits = @as(u64, 1) << @as(u6, @intCast(layer));
    sd.filter.maskBits = p.masks[layer] | class;
    sd.isSensor = c.is_trigger;
    // A sensor sees shapes that opted in. Static shapes do not, or every trigger would report the walls.
    sd.enableSensorEvents = c.is_trigger or kind != .static;
    sd.enableContactEvents = kind != .static;

    const off: b2.b2Vec2 = .{ .x = c.offset.x, .y = c.offset.y };
    const shape = switch (c.shape) {
        .box => |h| blk: {
            const poly = b2.b2MakeOffsetBox(h.x, h.y, off, .{ .c = 1, .s = 0 });
            break :blk b2.b2CreatePolygonShape(body, &sd, &poly);
        },
        .circle => |r| blk: {
            const circle = b2.b2Circle{ .center = off, .radius = r };
            break :blk b2.b2CreateCircleShape(body, &sd, &circle);
        },
        .capsule => |cap| blk: {
            const capsule = b2.b2Capsule{
                .center1 = .{ .x = off.x + cap.a.x, .y = off.y + cap.a.y },
                .center2 = .{ .x = off.x + cap.b.x, .y = off.y + cap.b.y },
                .radius = cap.radius,
            };
            break :blk b2.b2CreateCapsuleShape(body, &sd, &capsule);
        },
    };

    var flags: u8 = 0;
    if (c.is_trigger) flags |= ShapeInfo.trigger else if (c.one_way) flags |= ShapeInfo.one_way;
    if (kind == .dynamic) flags |= ShapeInfo.dynamic;
    const top: f32 = c.offset.y + switch (c.shape) {
        .box => |h| -h.y,
        .circle => |r| -r,
        .capsule => |cp| @min(cp.a.y, cp.b.y) - cp.radius,
    };
    p.setShape(shape, .{ .entity = e, .flags = flags, .top = top });

    const cap = moverCapsule(c);
    b.rt = .{
        .alive = true,
        .layer = layer,
        .body = body,
        .shape = shape,
        .phys = p,
        .last_pos = t.pos,
        .last_rot = t.rot,
        .last_vel = b.velocity,
        .last_av = b.angular_velocity,
        .c1 = cap.c1,
        .c2 = cap.c2,
        .radius = cap.radius,
    };
    b.rebuild = false;
}

/// Systems that need the game's `Collider2D` type, so they are made per layer enum.
pub fn Pipeline(Layer: type) type {
    const Collider = comps.Collider2D(Layer);
    return struct {
        /// Body lifetime and the game-to-Box2D direction of the sync.
        pub fn syncBodies(w: *ecs.World) void {
            const z = prof.zone("physics2d.sync");
            defer z.end();
            const p = resourceOf(w);

            // A body whose collider was removed has no shape to keep.
            const q_orphan = w.query(.{ *Body2D, ecs.Without(Collider) });
            var it_orphan = q_orphan.chunks();
            while (it_orphan.next()) |ch| {
                for (ch.slice(Body2D)) |*b| b.dropBody(.{ .gone = true });
            }

            // A dynamic or character body is simulated in world space and may hang under a parent
            // (its local transform is derived from the world result), unless an ancestor is a
            // simulated body too: then it is made a root where it stands, and the log says so.
            var detach: std.ArrayList(Entity) = .empty;
            defer detach.deinit(gpa);
            const q_new = w.query(.{ *Body2D, Collider, Transform2D, ?Global });
            var it_new = q_new.chunks();
            while (it_new.next()) |ch| {
                const es = ch.entities();
                const gs = ch.slice(Global);
                for (es, ch.slice(Body2D), ch.slice(Collider), ch.slice(Transform2D), 0..) |e, *b, c, t, i| {
                    if (b.rebuild) {
                        if (b.kind != .character) if (w.get(CharacterState2D, e)) |cs| {
                            const out = &p.thread_events[ecs.jobs.thread_index];
                            for (cs.touching[0..cs.touching_count]) |y| out.append(gpa, .{ .kind = .collision_exit, .a = pairFirst(e, y), .b = pairSecond(e, y) }) catch @panic("physics2d: out of memory");
                            cs.touching_count = 0;
                        };
                        b.dropBody(.{ .gone = false });
                    }
                    if (b.rt.alive) continue;
                    const at: Transform2D = if (w.has(tr.ChildOf, e)) (tr.computeWorld2D(w, e) orelse Global.of(t)).local() else if (gs.len > 0) gs[i].local() else t;
                    if (b.kind == .dynamic or b.kind == .character) {
                        if (hasSimulatedAncestor(w, e)) detach.append(gpa, e) catch @panic("physics2d: out of memory");
                    }
                    createBody(p, e, at, b, c);
                }
            }
            for (detach.items) |e| {
                log.warn("physics2d: a {s} body cannot sit under another simulated body; entity {d} is now a root at its world transform\n", .{ @tagName(w.get(Body2D, e).?.kind), e.index });
                if (tr.computeWorld2D(w, e)) |g| w.get(Transform2D, e).?.* = g.local();
                w.get(tr.ChildOf, e).?.parent = Entity.null_entity;
                var cmd = w.commands();
                cmd.remove(e, tr.ChildOf);
            }

            const stepping = w.time().dt > 0;
            const q_sync = w.query(.{ Transform2D, ?Global, *Body2D });
            var it_sync = q_sync.chunks();
            while (it_sync.next()) |ch| {
                const gs = ch.slice(Global);
                for (ch.slice(Transform2D), ch.slice(Body2D), 0..) |t, *b, i| syncOne(.{ .t = if (gs.len > 0) gs[i].local() else t, .b = b, .stepping = stepping });
            }
        }

        pub fn syncTileMaps(w: *ecs.World) void {
            const z = prof.zone("physics2d.tilemaps");
            defer z.end();
            const p = resourceOf(w);
            if (w.resource(tilemap2d.Grids)) |g| g.sweep(w);
            var gone: std.ArrayList(Entity) = .empty;
            defer gone.deinit(gpa);
            var bodies = p.tile_bodies.valueIterator();
            while (bodies.next()) |tb| {
                const e = p.entityOfBody(tb.body) orelse continue;
                if (!w.isAlive(e) or !w.has(tilemap2d.TileMap2D, e)) gone.append(gpa, e) catch @panic("physics2d: out of memory");
            }
            for (gone.items) |e| p.dropTileBody(.{ .map = e, .gone = true });
            var rects: std.ArrayList(m.Rect) = .empty;
            defer rects.deinit(gpa);
            var maps: std.ArrayList(Entity) = .empty;
            defer maps.deinit(gpa);
            var it = w.query(.{ tilemap2d.TileMap2D, Global }).chunks();
            while (it.next()) |ch| maps.appendSlice(gpa, ch.entities()) catch @panic("physics2d: out of memory");
            const generation = tilemap2d.TileSets.of(w).generation;
            for (maps.items) |e| {
                const g = w.get(Global, e).?.*;
                const mp = tilemap2d.Map.of(w, e) orelse {
                    p.dropTileBody(.{ .map = e });
                    continue;
                };
                const layer = std.meta.stringToEnum(Layer, mp.map.collision_layer);
                const layer_bits: u8 = if (layer) |l| @intCast(@backingInt(l)) else 0;
                if (p.tile_bodies.get(e.toBits())) |tb| {
                    const same = tb.version == mp.grid.version and tb.generation == generation and tb.layer == layer_bits and
                        tb.at.pos.x == g.pos.x and tb.at.pos.y == g.pos.y and tb.at.rot == g.rot and tb.at.scale.x == g.scale.x and tb.at.scale.y == g.scale.y;
                    if (same) continue;
                }
                p.dropTileBody(.{ .map = e });
                if (layer == null) log.warn("physics2d: a TileMap2D of {s} has the collision layer \"{s}\", which is not a layer of the game; it has no colliders\n", .{ mp.map.tile_set, mp.map.collision_layer });
                var bd = b2.b2DefaultBodyDef();
                bd.type = b2.b2_staticBody;
                bd.position = .{ .x = g.pos.x, .y = g.pos.y };
                bd.rotation = rotOf(g.rot);
                var tb: world_mod.TileBody = .{ .body = b2.b2CreateBody(p.id, &bd), .version = mp.grid.version, .generation = generation, .at = g, .layer = layer_bits };
                p.setBody(tb.body, e);
                const cell = mp.tile_set.tileSize().mul(g.scale);
                for ([_]tilemap2d.Map.Blocking{ .bodies, .one_way, .triggers }) |what| {
                    rects.clearRetainingCapacity();
                    if (layer != null) mp.blocks(what, &rects);
                    var sd = b2.b2DefaultShapeDef();
                    sd.filter.categoryBits = @as(u64, 1) << @as(u6, @intCast(layer_bits));
                    sd.filter.maskBits = p.masks[layer_bits] | switch (what) {
                        .bodies => Class.all | Class.solid | Class.no_one_way,
                        .one_way => Class.all | Class.solid,
                        .triggers => Class.all,
                        .agents => unreachable,
                    };
                    sd.isSensor = what == .triggers;
                    sd.enableSensorEvents = what == .triggers;
                    sd.enableContactEvents = false;
                    const flags: u8 = switch (what) {
                        .bodies => 0,
                        .one_way => ShapeInfo.one_way,
                        .triggers => ShapeInfo.trigger,
                        .agents => unreachable,
                    };
                    for (rects.items) |r| {
                        const mid = r.center().mul(cell);
                        const half = r.size.mul(cell).scale(0.5);
                        const poly = b2.b2MakeOffsetBox(@abs(half.x), @abs(half.y), .{ .x = mid.x, .y = mid.y }, .{ .c = 1, .s = 0 });
                        const shape = b2.b2CreatePolygonShape(tb.body, &sd, &poly);
                        p.setShape(shape, .{ .entity = e, .flags = flags, .top = mid.y - @abs(half.y) });
                        tb.shapes.append(gpa, shape) catch @panic("physics2d: out of memory");
                    }
                }
                p.tile_bodies.put(gpa, e.toBits(), tb) catch @panic("physics2d: out of memory");
            }
        }
    };
}

fn syncOne(o: struct { t: Transform2D, b: *Body2D, stepping: bool }) void {
    const t = o.t;
    const b = o.b;
    const rt = &b.rt;
    if (!rt.alive) return;
    defer if (o.stepping or b.kind != .dynamic) {
        rt.pushes = .{};
    };
    switch (b.kind) {
        .static, .dynamic => {
            if (rt.teleport or t.pos.x != rt.last_pos.x or t.pos.y != rt.last_pos.y or t.rot != rt.last_rot) {
                b2.b2Body_SetTransform(rt.body, .{ .x = t.pos.x, .y = t.pos.y }, rotOf(t.rot));
                rt.last_pos = t.pos;
                rt.last_rot = t.rot;
                rt.teleport = false;
            }
            if (b.kind == .dynamic) {
                if (b.velocity.x != rt.last_vel.x or b.velocity.y != rt.last_vel.y) {
                    b2.b2Body_SetLinearVelocity(rt.body, .{ .x = b.velocity.x, .y = b.velocity.y });
                    rt.last_vel = b.velocity;
                }
                if (b.angular_velocity != rt.last_av) {
                    b2.b2Body_SetAngularVelocity(rt.body, b.angular_velocity);
                    rt.last_av = b.angular_velocity;
                }
                // Box2D applies a force in the coming step and clears it after.
                const pushes = rt.pushes;
                if (o.stepping) {
                    var torque = pushes.torque;
                    var angular: f32 = 0;
                    if (pushes.has_at) {
                        const com = b2.b2Body_GetWorldCenter(rt.body);
                        const lever = pushes.at_ref.sub(.{ .x = @floatCast(com.x), .y = @floatCast(com.y) });
                        torque += pushes.at_moment + lever.x * pushes.at_force.y - lever.y * pushes.at_force.x;
                        angular = pushes.at_angular + lever.x * pushes.at_impulse.y - lever.y * pushes.at_impulse.x;
                    }
                    const force = pushes.force.add(pushes.at_force);
                    const wake = true;
                    if (force.x != 0 or force.y != 0) b2.b2Body_ApplyForceToCenter(rt.body, .{ .x = force.x, .y = force.y }, wake);
                    if (torque != 0) b2.b2Body_ApplyTorque(rt.body, torque, wake);
                    const impulse = pushes.impulse.add(pushes.at_impulse);
                    if (impulse.x != 0 or impulse.y != 0) b2.b2Body_ApplyLinearImpulseToCenter(rt.body, .{ .x = impulse.x, .y = impulse.y }, wake);
                    if (angular != 0) b2.b2Body_ApplyAngularImpulse(rt.body, angular, wake);
                }
            }
        },
        // Kinematic and character bodies treat a write to `Transform2D` as motion (see
        // `driveKinematics`); only `physics2d.teleport` jumps.
        .kinematic, .character => if (rt.teleport) {
            b2.b2Body_SetTransform(rt.body, .{ .x = t.pos.x, .y = t.pos.y }, rotOf(t.rot));
            rt.last_pos = t.pos;
            rt.last_rot = t.rot;
            rt.teleport = false;
            rt.moving = false;
        },
    }
}

// ---------------------------------------------------------------------------------- characters

const OneWayScan = struct {
    p: *const Physics2D,
    feet: f32,
    pass: bool = false,
    solid: bool = false,
};

fn oneWayCb(shape: b2.b2ShapeId, ctx: ?*anyopaque) callconv(.c) bool {
    const s: *OneWayScan = @ptrCast(@alignCast(ctx.?));
    const info = s.p.shapeInfo(shape) orelse return true;
    if (info.flags & ShapeInfo.one_way == 0) return true;
    const top = b2.b2Body_GetPosition(b2.b2Shape_GetBody(shape)).y + info.top;
    if (s.feet > top + 1.0) s.pass = true else s.solid = true;
    return true;
}

/// A one-way platform blocks a mover only while its feet are on or above the platform's top edge.
/// This looks at the one-way platforms around the mover: if one is to be landed on, they all block;
/// if only ones to be passed are around, none does. (Box2D movers filter by category, so the
/// decision is made for the whole class. Platforms stacked closer than a
/// character is tall can therefore interfere with each other.)
fn passesOneWay(p: *const Physics2D, mv: *const Mover, layer: u8, dt: f32) bool {
    const feet = mv.pos.y + @max(mv.c1.y, mv.c2.y) + mv.radius;
    const head = mv.pos.y + @min(mv.c1.y, mv.c2.y) - mv.radius;
    const hw = @max(@abs(mv.c1.x), @abs(mv.c2.x)) + mv.radius;
    const dx = @abs(mv.velocity.x) * dt + 2;
    const dy = @abs(mv.velocity.y) * dt + 2;
    var scan: OneWayScan = .{ .p = p, .feet = feet };
    const box: b2.b2AABB = .{
        .lowerBound = .{ .x = mv.pos.x - hw - dx, .y = head - dy },
        .upperBound = .{ .x = mv.pos.x + hw + dx, .y = feet + dy },
    };
    _ = b2.b2World_OverlapAABB(p.id, .{ .x = 0, .y = 0 }, box, .{ .categoryBits = Class.solid, .maskBits = p.masks[layer] }, oneWayCb, &scan);
    return scan.pass and !scan.solid;
}

fn moveOne(e: Entity, t: *Transform2D, b: *Body2D, cs: *CharacterState2D, cmd: *ecs.Commands) void {
    if (b.kind != .character or !b.rt.alive) return;
    const w = cmd.world;
    const p = resourceOf(w);
    const dt = w.time().dt;
    const rt = &b.rt;
    const start = if (w.get(Global, e)) |g| g.pos else t.pos;
    var mv: Mover = .{
        .pos = start,
        .velocity = b.velocity,
        .c1 = rt.c1,
        .c2 = rt.c2,
        .radius = rt.radius,
        .floor_snap = cs.floor_snap,
        .on_floor = cs.on_floor,
        .on_wall = cs.on_wall,
        .on_ceiling = cs.on_ceiling,
        .wall_normal = cs.wall_normal,
    };
    var filter: b2.b2QueryFilter = .{ .categoryBits = Class.solid, .maskBits = p.masks[rt.layer] };
    if (p.one_way_count > 0 and passesOneWay(p, &mv, rt.layer, dt)) filter.categoryBits = Class.no_one_way;
    var touched: Mover.Touched = .{};
    mv.slide(p.id, .{ .filter = filter, .skip = rt.shape, .touched = &touched }, dt);
    setWorldPos(w, e, t, mv.pos);
    b.velocity = mv.velocity;
    cs.on_floor = mv.on_floor;
    cs.on_wall = mv.on_wall;
    cs.on_ceiling = mv.on_ceiling;
    cs.wall_normal = mv.wall_normal;

    // Contacts that Box2D does not raise itself (it makes none between kinematic and static or
    // kinematic bodies): the entities the character rests against now, against the ones it did.
    var now: [comps.max_character_contacts]Entity = undefined;
    var n: usize = 0;
    for (touched.shapes[0..touched.n]) |s| {
        const info = p.shapeInfo(s) orelse continue;
        if (info.flags & (ShapeInfo.trigger | ShapeInfo.dynamic) != 0) continue;
        if (info.entity.eql(e)) continue;
        var seen = false;
        for (now[0..n]) |x| seen = seen or x.eql(info.entity);
        if (seen or n == now.len) continue;
        now[n] = info.entity;
        n += 1;
    }
    const out = &p.thread_events[ecs.jobs.thread_index];
    for (now[0..n]) |x| {
        var had = false;
        for (cs.touching[0..cs.touching_count]) |y| had = had or x.eql(y);
        if (!had) out.append(gpa, .{ .kind = .collision_enter, .a = pairFirst(e, x), .b = pairSecond(e, x) }) catch @panic("physics2d: out of memory");
    }
    for (cs.touching[0..cs.touching_count]) |y| {
        var has = false;
        for (now[0..n]) |x| has = has or x.eql(y);
        if (!has) out.append(gpa, .{ .kind = .collision_exit, .a = pairFirst(e, y), .b = pairSecond(e, y) }) catch @panic("physics2d: out of memory");
    }
    @memcpy(cs.touching[0..n], now[0..n]);
    cs.touching_count = @intCast(n);
}

inline fn pairFirst(a: Entity, b: Entity) Entity {
    return if (a.toBits() < b.toBits()) a else b;
}

inline fn pairSecond(a: Entity, b: Entity) Entity {
    return if (a.toBits() < b.toBits()) b else a;
}

pub fn moveCharacters(w: *ecs.World) void {
    const z = prof.zone("physics2d.characters");
    defer z.end();
    const q = w.query(.{ *Transform2D, *Body2D, *CharacterState2D });
    // A move costs about a microsecond, so even a few hundred characters are worth splitting.
    q.parEachMin(moveOne, 16);

    // A character that was spawned without its state gets one now and moves from the next tick.
    const q_missing = w.query(.{ Body2D, ecs.Without(CharacterState2D) });
    var it = q_missing.chunks();
    var cmd = w.commands();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Body2D)) |e, b| {
            if (b.kind == .character) cmd.add(e, CharacterState2D{});
        }
    }
}

// ---------------------------------------------------------------------------------- kinematics

/// Kinematic bodies integrate their velocity here; kinematic and character bodies then hand their new
/// transform to Box2D as a target, so Box2D moves them with the velocity that reaches it this step
/// and pushes dynamic bodies out of the way.
pub fn driveKinematics(w: *ecs.World) void {
    const z = prof.zone("physics2d.kinematics");
    defer z.end();
    const dt = w.time().dt;
    if (dt <= 0) return;
    const q = w.query(.{ *Transform2D, *Body2D });
    var it = q.chunks();
    while (it.next()) |ch| {
        const es = ch.entities();
        for (es, ch.slice(Transform2D), ch.slice(Body2D)) |e, *lt, *b| {
            const rt = &b.rt;
            if (!rt.alive) continue;
            switch (b.kind) {
                .kinematic => {
                    lt.pos = lt.pos.add(b.velocity.scale(dt));
                    lt.rot += b.angular_velocity * dt;
                },
                .character => {},
                else => continue,
            }
            // A kinematic body under a parent moves in the parent's space; Box2D gets the world place.
            var wt = lt.*;
            if (b.kind == .kinematic) {
                if (w.get(tr.ChildOf, e)) |co| {
                    if (!co.parent.isNull()) wt = tr.computeWorld2D(w, e).?.local();
                }
            } else if (w.get(Global, e)) |g| wt.pos = g.pos;
            const moved = wt.pos.x != rt.last_pos.x or wt.pos.y != rt.last_pos.y or wt.rot != rt.last_rot;
            if (moved or rt.moving) {
                b2.b2Body_SetTargetTransform(rt.body, .{ .p = .{ .x = wt.pos.x, .y = wt.pos.y }, .q = rotOf(wt.rot) }, dt, moved);
                rt.moving = moved;
                rt.last_pos = wt.pos;
                rt.last_rot = wt.rot;
            }
        }
    }
}

// ---------------------------------------------------------------------------------- step

pub fn stepWorld(w: *ecs.World) void {
    const z = prof.zone("physics2d.step");
    defer z.end();
    if (w.time().dt <= 0) return;
    const p = resourceOf(w);
    if (p.ring) |r| r.pool.hold();
    b2.b2World_Step(p.id, w.time().dt, p.substeps);
    if (p.ring) |r| r.pool.release();
}

/// Dynamic bodies that moved: their new place and velocity go back to the ECS. Sleeping bodies cost
/// nothing here, Box2D only reports the ones that moved.
pub fn writeBack(w: *ecs.World) void {
    const z = prof.zone("physics2d.writeback");
    defer z.end();
    const p = resourceOf(w);
    const ev = b2.b2World_GetBodyEvents(p.id);
    var i: usize = 0;
    while (i < @as(usize, @intCast(ev.moveCount))) : (i += 1) {
        const me = ev.moveEvents[i];
        if (b2.b2Body_GetType(me.bodyId) != b2.b2_dynamicBody) continue;
        const e = p.entityOfBody(me.bodyId) orelse continue;
        const b = w.get(Body2D, e) orelse continue;
        const t = w.get(Transform2D, e) orelse continue;
        if (!b.rt.alive) continue;
        const wp: Vec2 = .{ .x = me.transform.p.x, .y = me.transform.p.y };
        const g = w.get(Global, e);
        // Keep the angle continuous instead of jumping by a turn when it passes pi.
        const old_rot = if (g) |gg| gg.rot else t.rot;
        var d = angleOf(me.transform.q) - old_rot;
        d -= m.tau * @round(d / m.tau);
        const wrot = old_rot + d;
        if (g) |gg| {
            gg.pos = wp;
            gg.rot = wrot;
            const loc = if (parentGlobal(w, e)) |pg| gg.relativeTo(pg) else gg.local();
            t.pos = loc.pos;
            t.rot = loc.rot;
        } else {
            t.pos = wp;
            t.rot = wrot;
        }
        if (me.fellAsleep) {
            b.velocity = .{};
            b.angular_velocity = 0;
        } else {
            const v = b2.b2Body_GetLinearVelocity(me.bodyId);
            b.velocity = .{ .x = v.x, .y = v.y };
            b.angular_velocity = b2.b2Body_GetAngularVelocity(me.bodyId);
        }
        b.rt.last_pos = wp;
        b.rt.last_rot = wrot;
        b.rt.last_vel = b.velocity;
        b.rt.last_av = b.angular_velocity;
    }
}

// ---------------------------------------------------------------------------------- events

pub fn collectEvents(w: *ecs.World) void {
    const z = prof.zone("physics2d.events");
    defer z.end();
    const p = resourceOf(w);
    const queue = w.resource(ecs.Events(events.Event)) orelse @panic("physics2d: the queue of collision events is not installed");
    const list = &p.tick_events;
    list.clearRetainingCapacity();

    // The pairs of a destroyed body start again from no shape pair. Box2D ends the pairs of its shapes,
    // but those end events name shapes that are no longer valid and are skipped below.
    var carried: std.ArrayList(TouchKey) = .empty;
    defer carried.deinit(gpa);
    if (p.dropped.count() > 0) {
        var it = p.touches.iterator();
        while (it.next()) |kv| {
            const k = kv.key_ptr.*;
            const da = p.dropped.get(k.a);
            const db = p.dropped.get(k.b);
            if (da == null and db == null) continue;
            const rebuilt_only = da != .gone and db != .gone;
            if (k.kind == .mover and rebuilt_only) continue;
            kv.value_ptr.* = .{ .carried = true };
            carried.append(gpa, k) catch @panic("physics2d: out of memory");
        }
        p.dropped.clearRetainingCapacity();
    }

    for (p.thread_events) |*l| {
        for (l.items) |ev| {
            const key: TouchKey = .{ .a = ev.a.toBits(), .b = ev.b.toBits(), .kind = .mover };
            if (ev.kind == .collision_enter) p.began(key) else p.ended(key);
        }
        l.clearRetainingCapacity();
    }

    const ce = b2.b2World_GetContactEvents(p.id);
    var i: usize = 0;
    while (i < @as(usize, @intCast(ce.beginCount))) : (i += 1) {
        const ev = ce.beginEvents[i];
        const a = p.entityOf(ev.shapeIdA) orelse continue;
        const b = p.entityOf(ev.shapeIdB) orelse continue;
        p.began(.{ .a = pairFirst(a, b).toBits(), .b = pairSecond(a, b).toBits(), .kind = .contact });
    }
    i = 0;
    while (i < @as(usize, @intCast(ce.endCount))) : (i += 1) {
        const ev = ce.endEvents[i];
        if (!b2.b2Shape_IsValid(ev.shapeIdA) or !b2.b2Shape_IsValid(ev.shapeIdB)) continue;
        const a = p.entityOf(ev.shapeIdA) orelse continue;
        const b = p.entityOf(ev.shapeIdB) orelse continue;
        p.ended(.{ .a = pairFirst(a, b).toBits(), .b = pairSecond(a, b).toBits(), .kind = .contact });
    }

    const se = b2.b2World_GetSensorEvents(p.id);
    i = 0;
    while (i < @as(usize, @intCast(se.beginCount))) : (i += 1) {
        const ev = se.beginEvents[i];
        const a = p.entityOf(ev.sensorShapeId) orelse continue;
        const b = p.entityOf(ev.visitorShapeId) orelse continue;
        p.began(.{ .a = a.toBits(), .b = b.toBits(), .kind = .trigger });
    }
    i = 0;
    while (i < @as(usize, @intCast(se.endCount))) : (i += 1) {
        const ev = se.endEvents[i];
        if (!b2.b2Shape_IsValid(ev.sensorShapeId) or !b2.b2Shape_IsValid(ev.visitorShapeId)) continue;
        const a = p.entityOf(ev.sensorShapeId) orelse continue;
        const b = p.entityOf(ev.visitorShapeId) orelse continue;
        p.ended(.{ .a = a.toBits(), .b = b.toBits(), .kind = .trigger });
    }

    for (carried.items) |k| {
        const t = p.touches.getPtr(k) orelse continue;
        t.carried = false;
        if (t.count > 0) continue;
        _ = p.touches.remove(k);
        p.pushPair(k, if (k.kind == .trigger) .trigger_exit else .collision_exit);
    }

    // Box2D reports in the order its internal arrays hold things; sorting makes the order depend on
    // the entities only, so scripts see the same sequence for any worker count.
    std.mem.sort(events.Event, list.items, {}, events.Event.lessThan);

    for (list.items) |ev| queue.send(ev);
    for (list.items) |ev| {
        if (w.isAlive(ev.a)) script.runEventHooks(w, ev.kind, ev.a, ev.b);
        if (w.isAlive(ev.b)) script.runEventHooks(w, ev.kind, ev.b, ev.a);
    }
}
