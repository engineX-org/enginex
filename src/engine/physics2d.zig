//! 2D physics on Box2D v3. The level is static boxes; characters are kinematic capsule
//! movers driven through Box2D's character-mover API (b2World_CollideMover + b2SolvePlanes
//! + b2World_CastMover), wrapped to behave like Godot's CharacterBody2D.move_and_slide().
//!
//! Units: b2SetLengthUnitsPerMeter(48) lets the whole engine stay in pixels (one tile = 1 m).
const std = @import("std");
const b2 = @import("box2d");
const m = @import("math.zig");
const Vec2 = m.Vec2;
const Rect = m.Rect;
const v2 = m.v2;

pub const CAT_SOLID: u64 = 1;
pub const CAT_ONE_WAY: u64 = 2;

pub const BodyId = b2.b2BodyId;

const OneWay = struct { rect: Rect, body: BodyId, alive: bool = true };

pub const World = struct {
    id: b2.b2WorldId = undefined,
    one_way: std.ArrayList(OneWay) = .empty,

    pub fn create() World {
        b2.b2SetLengthUnitsPerMeter(48.0);
        var def = b2.b2DefaultWorldDef();
        def.gravity = .{ .x = 0, .y = 0 }; // nothing here is simulated, only queried
        return .{ .id = b2.b2CreateWorld(&def) };
    }

    pub fn destroy(w: *World) void {
        b2.b2DestroyWorld(w.id);
        w.one_way.deinit(std.heap.c_allocator);
    }

    /// Adds a static box; one-way boxes only stop movers falling onto their top.
    pub fn addBox(w: *World, r: Rect, one_way: bool) BodyId {
        var bd = b2.b2DefaultBodyDef();
        bd.type = b2.b2_staticBody;
        const cen = r.center();
        bd.position = .{ .x = cen.x, .y = cen.y };
        const body = b2.b2CreateBody(w.id, &bd);
        var sd = b2.b2DefaultShapeDef();
        sd.filter.categoryBits = if (one_way) CAT_ONE_WAY else CAT_SOLID;
        sd.filter.maskBits = std.math.maxInt(u64);
        const poly = b2.b2MakeBox(r.size.x * 0.5, r.size.y * 0.5);
        _ = b2.b2CreatePolygonShape(body, &sd, &poly);
        if (one_way) w.one_way.append(std.heap.c_allocator, .{ .rect = r, .body = body }) catch @panic("oom");
        return body;
    }

    pub fn removeBody(w: *World, body: BodyId) void {
        for (w.one_way.items) |*o| {
            if (b2.B2_ID_EQUALS(o.body, body)) o.alive = false;
        }
        b2.b2DestroyBody(body);
    }

    /// Closest hit of a ray against solid and one-way geometry.
    pub fn raycast(w: *World, from: Vec2, to: Vec2) ?Vec2 {
        const filter = b2.b2QueryFilter{ .categoryBits = 0xffff, .maskBits = CAT_SOLID | CAT_ONE_WAY };
        const res = b2.b2World_CastRayClosest(w.id, .{ .x = from.x, .y = from.y }, .{ .x = to.x - from.x, .y = to.y - from.y }, filter);
        if (!res.hit) return null;
        return v2(@floatCast(res.point.x), @floatCast(res.point.y));
    }
};

/// Godot CharacterBody2D equivalent. `pos` is the body origin (the feet line for every
/// character in this game); the capsule is given relative to it.
pub const Mover = struct {
    pos: Vec2 = .{},
    velocity: Vec2 = .{},
    c1: Vec2 = .{},
    c2: Vec2 = .{},
    radius: f32 = 10,
    floor_snap: f32 = 1,
    on_floor: bool = false,
    on_wall: bool = false,
    on_ceiling: bool = false,
    wall_normal: Vec2 = .{},

    pub fn capsule(radius: f32, top: f32, bottom: f32) Mover {
        // top/bottom are y extents of the full shape relative to the origin (negative = up).
        return .{ .radius = radius, .c1 = v2(0, top + radius), .c2 = v2(0, bottom - radius) };
    }

    pub fn wideCapsule(half_w: f32, top: f32, bottom: f32) Mover {
        const r = (bottom - top) * 0.5;
        return .{ .radius = r, .c1 = v2(-half_w + r, top + r), .c2 = v2(half_w - r, top + r) };
    }

    fn feetY(mv: *const Mover) f32 {
        return mv.pos.y + @max(mv.c1.y, mv.c2.y) + mv.radius;
    }

    fn halfWidth(mv: *const Mover) f32 {
        return @max(@abs(mv.c1.x), @abs(mv.c2.x)) + mv.radius;
    }

    /// One-way platforms count only while the feet are on or above their top edge.
    fn filterFor(mv: *const Mover, w: *World, start_feet: f32) b2.b2QueryFilter {
        var mask: u64 = CAT_SOLID | CAT_ONE_WAY;
        const hw = mv.halfWidth();
        for (w.one_way.items) |o| {
            if (!o.alive) continue;
            if (mv.pos.x + hw < o.rect.pos.x or mv.pos.x - hw > o.rect.end().x) continue;
            if (start_feet > o.rect.pos.y + 1.0 and start_feet < o.rect.end().y + 120.0) mask &= ~CAT_ONE_WAY;
        }
        return .{ .categoryBits = 0x8000, .maskBits = mask };
    }

    const PlaneSet = struct {
        planes: [16]b2.b2CollisionPlane = undefined,
        shapes: [16]b2.b2ShapeId = undefined,
        n: usize = 0,
        /// A shape that never produces planes (the mover's own collider).
        skip: ?b2.b2ShapeId = null,
    };

    fn planeCb(shape: b2.b2ShapeId, res: [*c]const b2.b2PlaneResult, ctx: ?*anyopaque) callconv(.c) bool {
        const set: *PlaneSet = @ptrCast(@alignCast(ctx.?));
        if (!res.*.hit) return true;
        if (set.skip) |s| {
            if (b2.B2_ID_EQUALS(s, shape)) return true;
        }
        if (set.n < set.planes.len) {
            set.planes[set.n] = .{ .plane = res.*.plane, .pushLimit = std.math.floatMax(f32), .push = 0, .clipVelocity = true };
            set.shapes[set.n] = shape;
            set.n += 1;
        }
        return true;
    }

    fn collide(mv: *const Mover, wid: b2.b2WorldId, at: Vec2, grow: f32, filter: b2.b2QueryFilter, set: *PlaneSet) void {
        set.n = 0;
        const cap = b2.b2Capsule{ .center1 = .{ .x = mv.c1.x, .y = mv.c1.y }, .center2 = .{ .x = mv.c2.x, .y = mv.c2.y }, .radius = mv.radius + grow };
        b2.b2World_CollideMover(wid, .{ .x = at.x, .y = at.y }, &cap, filter, planeCb, set);
    }

    fn cast(mv: *const Mover, wid: b2.b2WorldId, from: Vec2, delta: Vec2, filter: b2.b2QueryFilter) f32 {
        const cap = b2.b2Capsule{ .center1 = .{ .x = mv.c1.x, .y = mv.c1.y }, .center2 = .{ .x = mv.c2.x, .y = mv.c2.y }, .radius = mv.radius };
        return b2.b2World_CastMover(wid, .{ .x = from.x, .y = from.y }, &cap, .{ .x = delta.x, .y = delta.y }, filter);
    }

    /// move_and_slide(): moves by velocity * dt, slides along contacts, clips the velocity
    /// and refreshes on_floor / on_wall / on_ceiling.
    pub fn moveAndSlide(mv: *Mover, w: *World, dt: f32) void {
        const filter = mv.filterFor(w, mv.feetY());
        mv.slide(w.id, .{ .filter = filter }, dt);
    }

    /// Shapes the mover rests against after a move (within a 1.5 unit skin).
    pub const Touched = struct {
        shapes: [16]b2.b2ShapeId = undefined,
        n: usize = 0,
    };

    pub const SlideOptions = struct {
        /// Which shapes block the mover. `moveAndSlide` builds it from the one-way platform rule;
        /// the ECS layer builds it from the collision layer matrix.
        filter: b2.b2QueryFilter,
        /// A shape that must not block the mover, normally its own collider.
        skip: ?b2.b2ShapeId = null,
        /// Receives the shapes touched at the end of the move.
        touched: ?*Touched = null,
    };

    /// The algorithm behind `moveAndSlide`, shared with `src/engine/physics`. It only reads the
    /// Box2D world, so movers may run on several threads at once.
    pub fn slide(mv: *Mover, wid: b2.b2WorldId, opt: SlideOptions, dt: f32) void {
        const was_on_floor = mv.on_floor;
        const vel_in = mv.velocity;
        const filter = opt.filter;
        var set = PlaneSet{ .skip = opt.skip };
        var all = PlaneSet{};
        const target = mv.pos.add(mv.velocity.scale(dt));
        var it: usize = 0;
        while (it < 5) : (it += 1) {
            mv.collide(wid, mv.pos, 0, filter, &set);
            for (set.planes[0..set.n]) |p| {
                if (all.n < all.planes.len) {
                    all.planes[all.n] = p;
                    all.n += 1;
                }
            }
            const want = target.sub(mv.pos);
            const res = b2.b2SolvePlanes(.{ .x = want.x, .y = want.y }, &set.planes, @intCast(set.n));
            const delta = v2(res.delta.x, res.delta.y);
            const frac = mv.cast(wid, mv.pos, delta, filter);
            const step = delta.scale(frac);
            mv.pos = mv.pos.add(step);
            if (step.lengthSq() < 0.01 * 0.01) break;
        }

        // Contacts after the move, with a small skin so resting contact still registers.
        mv.collide(wid, mv.pos, 1.5, filter, &set);
        if (opt.touched) |t| {
            t.n = set.n;
            @memcpy(t.shapes[0..set.n], set.shapes[0..set.n]);
        }
        mv.on_floor = false;
        mv.on_wall = false;
        mv.on_ceiling = false;
        for (set.planes[0..set.n]) |p| {
            const n = v2(p.plane.normal.x, p.plane.normal.y);
            if (n.y < -0.7) {
                if (vel_in.y >= 0) mv.on_floor = true;
            } else if (n.y > 0.7) {
                if (vel_in.y < 0) mv.on_ceiling = true;
            } else if (@abs(n.x) > 0.7) {
                if (vel_in.x * n.x < 0) {
                    mv.on_wall = true;
                    mv.wall_normal = n;
                }
            }
            if (all.n < all.planes.len) {
                all.planes[all.n] = p;
                all.n += 1;
            }
        }

        // Floor snap: stay glued to the ground over small steps when not moving up.
        if (!mv.on_floor and was_on_floor and mv.velocity.y >= 0 and mv.floor_snap > 0) {
            const down = v2(0, mv.floor_snap);
            const frac = mv.cast(wid, mv.pos, down, filter);
            if (frac < 1.0) {
                mv.pos = mv.pos.add(down.scale(frac));
                mv.on_floor = true;
            }
        }

        // Clip the velocity against what we touched (landing zeroes the fall, walls stop the run).
        var clipped = mv.velocity;
        for (all.planes[0..all.n]) |p| {
            const n = v2(p.plane.normal.x, p.plane.normal.y);
            const d = clipped.dot(n);
            if (d < 0) clipped = clipped.sub(n.scale(d));
        }
        mv.velocity = clipped;
    }
};
