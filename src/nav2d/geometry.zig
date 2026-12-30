//! The static shapes a 2D bake reads: box, circle and capsule in world space (pixels, y down).
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const phys = @import("../physics2d/components.zig");
const std = @import("std");
const tilemap2d = @import("../tilemap2d.zig");

const Vec2 = m.Vec2;
pub const Shape = phys.Shape;
const Transform2D = phys.Transform2D;
const Body2D = phys.Body2D;

pub const Rect = struct {
    min: Vec2,
    max: Vec2,

    pub fn size(r: Rect) Vec2 {
        return r.max.sub(r.min);
    }
    pub fn grow(r: Rect, d: f32) Rect {
        return .{ .min = .{ .x = r.min.x - d, .y = r.min.y - d }, .max = .{ .x = r.max.x + d, .y = r.max.y + d } };
    }
    pub fn overlaps(a: Rect, b: Rect) bool {
        return a.min.x < b.max.x and a.max.x > b.min.x and a.min.y < b.max.y and a.max.y > b.min.y;
    }
    pub fn merge(a: Rect, b: Rect) Rect {
        return .{
            .min = .{ .x = @min(a.min.x, b.min.x), .y = @min(a.min.y, b.min.y) },
            .max = .{ .x = @max(a.max.x, b.max.x), .y = @max(a.max.y, b.max.y) },
        };
    }
};

/// A static collider in world space. `pos` is the center of the shape; the collider offset is applied.
pub const Obstacle = struct {
    pos: Vec2,
    rot: f32 = 0,
    shape: Shape,
    c: f32 = 1,
    s: f32 = 0,

    pub fn init(pos: Vec2, rot: f32, shape: Shape) Obstacle {
        return .{ .pos = pos, .rot = rot, .shape = shape, .c = m.det.cos(rot), .s = m.det.sin(rot) };
    }

    pub fn toWorld(o: *const Obstacle, p: Vec2) Vec2 {
        return .{ .x = o.pos.x + p.x * o.c - p.y * o.s, .y = o.pos.y + p.x * o.s + p.y * o.c };
    }

    /// Signed distance from `p` to the shape: negative inside.
    pub fn sdf(o: *const Obstacle, p: Vec2) f32 {
        const d = p.sub(o.pos);
        const lx = d.x * o.c + d.y * o.s;
        const ly = -d.x * o.s + d.y * o.c;
        switch (o.shape) {
            .box => |h| {
                const qx = @abs(lx) - h.x;
                const qy = @abs(ly) - h.y;
                const ox = @max(qx, 0);
                const oy = @max(qy, 0);
                return @sqrt(ox * ox + oy * oy) + @min(@max(qx, qy), 0);
            },
            .circle => |r| return @sqrt(lx * lx + ly * ly) - r,
            .capsule => |cp| {
                const px = lx - cp.a.x;
                const py = ly - cp.a.y;
                const bx = cp.b.x - cp.a.x;
                const by = cp.b.y - cp.a.y;
                const bb = bx * bx + by * by;
                const h = if (bb > 0) std.math.clamp((px * bx + py * by) / bb, 0, 1) else 0;
                const dx = px - bx * h;
                const dy = py - by * h;
                return @sqrt(dx * dx + dy * dy) - cp.radius;
            },
        }
    }

    pub fn aabb(o: *const Obstacle) Rect {
        switch (o.shape) {
            .box => |h| {
                const ex = @abs(o.c) * h.x + @abs(o.s) * h.y;
                const ey = @abs(o.s) * h.x + @abs(o.c) * h.y;
                return .{ .min = .{ .x = o.pos.x - ex, .y = o.pos.y - ey }, .max = .{ .x = o.pos.x + ex, .y = o.pos.y + ey } };
            },
            .circle => |r| return .{ .min = .{ .x = o.pos.x - r, .y = o.pos.y - r }, .max = .{ .x = o.pos.x + r, .y = o.pos.y + r } },
            .capsule => |cp| {
                const a = o.toWorld(cp.a);
                const b = o.toWorld(cp.b);
                return .{
                    .min = .{ .x = @min(a.x, b.x) - cp.radius, .y = @min(a.y, b.y) - cp.radius },
                    .max = .{ .x = @max(a.x, b.x) + cp.radius, .y = @max(a.y, b.y) + cp.radius },
                };
            },
        }
    }
};

pub fn box(x: f32, y: f32, hx: f32, hy: f32, rot: f32) Obstacle {
    return Obstacle.init(.{ .x = x, .y = y }, rot, .{ .box = .{ .x = hx, .y = hy } });
}

pub fn circle(x: f32, y: f32, r: f32) Obstacle {
    return Obstacle.init(.{ .x = x, .y = y }, 0, .{ .circle = r });
}

pub fn capsule(ax: f32, ay: f32, bx: f32, by: f32, r: f32) Obstacle {
    const mid = Vec2{ .x = (ax + bx) * 0.5, .y = (ay + by) * 0.5 };
    return Obstacle.init(mid, 0, .{ .capsule = .{ .a = .{ .x = ax - mid.x, .y = ay - mid.y }, .b = .{ .x = bx - mid.x, .y = by - mid.y }, .radius = r } });
}

/// An axis aligned box from corner to corner.
pub fn wall(x0: f32, y0: f32, x1: f32, y1: f32) Obstacle {
    return box((x0 + x1) * 0.5, (y0 + y1) * 0.5, (x1 - x0) * 0.5, (y1 - y0) * 0.5, 0);
}

pub fn minSdf(obstacles: []const Obstacle, p: Vec2) f32 {
    var best: f32 = std.math.inf(f32);
    for (obstacles) |*o| best = @min(best, o.sdf(p));
    return best;
}

/// The bounds of all shapes, or null without shapes.
pub fn boundsOf(obstacles: []const Obstacle) ?Rect {
    if (obstacles.len == 0) return null;
    var r = obstacles[0].aabb();
    for (obstacles[1..]) |*o| r = r.merge(o.aabb());
    return r;
}

/// The static, non trigger colliders of the world as obstacles, in query order, then a box for each
/// rectangle of each `TileMap2D` that agents may not cross (`tilemap2d.Map.blocks`: tiles that are full or not
/// walkable). A collider of a body that is not static is not part of the level. Run one `update` first when the
/// colliders come from a scene that has not run yet; the components alone are read, not the physics bodies.
pub fn collectStatic(w: *ecs.World, Layer: type, gpa: std.mem.Allocator, out: *std.ArrayList(Obstacle)) !void {
    const Collider = phys.Collider2D(Layer);
    var it = w.query(.{ Transform2D, Body2D, Collider }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(Body2D), ch.slice(Collider)) |t, b, c| {
            if (b.kind != .static or c.is_trigger) continue;
            const at = Obstacle.init(t.pos, t.rot, c.shape);
            try out.append(gpa, Obstacle.init(at.toWorld(c.offset), t.rot, c.shape));
        }
    }
    var maps: std.ArrayList(ecs.Entity) = .empty;
    defer maps.deinit(gpa);
    var mit = w.query(.{tilemap2d.TileMap2D}).chunks();
    while (mit.next()) |ch| try maps.appendSlice(gpa, ch.entities());
    var rects: std.ArrayList(m.Rect) = .empty;
    defer rects.deinit(gpa);
    for (maps.items) |e| {
        const map = tilemap2d.Map.of(w, e) orelse continue;
        map.blocks(.agents, &rects);
        const cell = map.tile_set.tileSize().mul(map.at.scale);
        for (rects.items) |r| {
            const half = r.size.mul(cell).scale(0.5);
            try out.append(gpa, Obstacle.init(map.toWorld(r.center()), map.at.rot, .{ .box = .{ .x = @abs(half.x), .y = @abs(half.y) } }));
        }
    }
}

/// A hash of the shapes that does not depend on their order, with the settings that shape a bake.
pub fn sourceHash(obstacles: []const Obstacle, radius: f32, arc_error: f32) u64 {
    var sum: u64 = 0;
    for (obstacles) |o| {
        var h = std.hash.Wyhash.init(1);
        h.update(std.mem.asBytes(&o.pos));
        h.update(std.mem.asBytes(&o.rot));
        switch (o.shape) {
            .box => |v| h.update(std.mem.asBytes(&v)),
            .circle => |v| h.update(std.mem.asBytes(&v)),
            .capsule => |v| h.update(std.mem.asBytes(&v)),
        }
        h.update(&.{@backingInt(o.shape)});
        sum +%= h.final();
    }
    var h = std.hash.Wyhash.init(2);
    h.update(std.mem.asBytes(&sum));
    h.update(std.mem.asBytes(&radius));
    h.update(std.mem.asBytes(&arc_error));
    h.update(std.mem.asBytes(&obstacles.len));
    return h.final();
}
