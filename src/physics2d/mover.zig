//! The kinematic character mover of the 2D physics: a capsule moved through Box2D's character-mover
//! API (b2World_CollideMover, b2SolvePlanes, b2World_CastMover).
const b2 = @import("box2d");
const m = @import("../math.zig");
const std = @import("std");

const Vec2 = m.Vec2;
const v2 = m.v2;

/// A kinematic character. `pos` is the body origin; the capsule is given relative to it.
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

    fn collide(mv: *const Mover, o: struct { wid: b2.b2WorldId, at: Vec2, grow: f32, filter: b2.b2QueryFilter, set: *PlaneSet }) void {
        o.set.n = 0;
        const cap = b2.b2Capsule{ .center1 = .{ .x = mv.c1.x, .y = mv.c1.y }, .center2 = .{ .x = mv.c2.x, .y = mv.c2.y }, .radius = mv.radius + o.grow };
        b2.b2World_CollideMover(o.wid, .{ .x = o.at.x, .y = o.at.y }, &cap, o.filter, planeCb, o.set);
    }

    fn cast(mv: *const Mover, wid: b2.b2WorldId, from: Vec2, delta: Vec2, filter: b2.b2QueryFilter) f32 {
        const cap = b2.b2Capsule{ .center1 = .{ .x = mv.c1.x, .y = mv.c1.y }, .center2 = .{ .x = mv.c2.x, .y = mv.c2.y }, .radius = mv.radius };
        return b2.b2World_CastMover(wid, .{ .x = from.x, .y = from.y }, &cap, .{ .x = delta.x, .y = delta.y }, filter);
    }

    /// Shapes the mover rests against after a move (within a 1.5 unit skin).
    pub const Touched = struct {
        shapes: [16]b2.b2ShapeId = undefined,
        n: usize = 0,
    };

    pub const SlideOptions = struct {
        /// Which shapes block the mover.
        filter: b2.b2QueryFilter,
        /// A shape that must not block the mover, normally its own collider.
        skip: ?b2.b2ShapeId = null,
        /// Receives the shapes touched at the end of the move.
        touched: ?*Touched = null,
    };

    /// Moves by velocity * dt, slides along contacts, clips the velocity and refreshes `on_floor`,
    /// `on_wall` and `on_ceiling`. It only reads the Box2D world, so movers may run on several threads at once.
    pub fn slide(mv: *Mover, wid: b2.b2WorldId, opt: SlideOptions, dt: f32) void {
        const was_on_floor = mv.on_floor;
        const vel_in = mv.velocity;
        const filter = opt.filter;
        var set = PlaneSet{ .skip = opt.skip };
        var all = PlaneSet{};
        const target = mv.pos.add(mv.velocity.scale(dt));
        var it: usize = 0;
        while (it < 5) : (it += 1) {
            mv.collide(.{ .wid = wid, .at = mv.pos, .grow = 0, .filter = filter, .set = &set });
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

        mv.collide(.{ .wid = wid, .at = mv.pos, .grow = 1.5, .filter = filter, .set = &set });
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

        if (!mv.on_floor and was_on_floor and mv.velocity.y >= 0 and mv.floor_snap > 0) {
            const down = v2(0, mv.floor_snap);
            const frac = mv.cast(wid, mv.pos, down, filter);
            if (frac < 1.0) {
                mv.pos = mv.pos.add(down.scale(frac));
                mv.on_floor = true;
            }
        }

        var clipped = mv.velocity;
        for (all.planes[0..all.n]) |p| {
            const n = v2(p.plane.normal.x, p.plane.normal.y);
            const d = clipped.dot(n);
            if (d < 0) clipped = clipped.sub(n.scale(d));
        }
        mv.velocity = clipped;
    }
};
