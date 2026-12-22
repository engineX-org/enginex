const std = @import("std");
const e = @import("enginex");

const ecs = e.ecs;
const m = e.math;
const Vec2 = m.Vec2;
const Transform2D = e.physics.Transform2D;
const Body2D = e.physics.Body2D;
const Shape = e.physics.Shape;

pub const Layer = enum { world };
pub const L = e.physics.Layers(Layer);
pub const Collider2D = L.Collider2D;

const nav2d = e.nav2d;
pub const Obstacle = nav2d.Obstacle;
pub const Rect = nav2d.Rect;
const box = nav2d.geometry.box;
const circle = nav2d.geometry.circle;
const capsule = nav2d.geometry.capsule;
const wall = nav2d.geometry.wall;
pub const minSdf = nav2d.geometry.minSdf;

pub const Level = struct {
    width: f32,
    height: f32,
    obstacles: std.ArrayList(Obstacle) = .empty,

    pub fn deinit(l: *Level, gpa: std.mem.Allocator) void {
        l.obstacles.deinit(gpa);
    }

    pub fn bounds(l: *const Level) Rect {
        return .{ .min = .{}, .max = .{ .x = l.width, .y = l.height } };
    }

    fn add(l: *Level, gpa: std.mem.Allocator, o: Obstacle) void {
        l.obstacles.append(gpa, o) catch @panic("oom");
    }
};

pub const door = wall(450, 120, 470, 160);

pub const test_w: f32 = 1280;
pub const test_h: f32 = 720;

pub fn testMap(gpa: std.mem.Allocator) Level {
    var l: Level = .{ .width = test_w, .height = test_h };
    l.add(gpa, wall(0, 0, test_w, 20));
    l.add(gpa, wall(0, test_h - 20, test_w, test_h));
    l.add(gpa, wall(0, 0, 20, test_h));
    l.add(gpa, wall(test_w - 20, 0, test_w, test_h));
    l.add(gpa, wall(20, 290, 190, 310));
    l.add(gpa, wall(230, 290, 600, 310));
    l.add(gpa, wall(700, 290, 1000, 310));
    l.add(gpa, wall(1060, 290, test_w - 20, 310));
    l.add(gpa, wall(20, 410, 120, 430));
    l.add(gpa, wall(150, 410, 400, 430));
    l.add(gpa, wall(421, 410, 800, 430));
    l.add(gpa, wall(920, 410, test_w - 20, 430));
    l.add(gpa, wall(450, 20, 470, 120));
    l.add(gpa, wall(450, 160, 470, 290));
    l.add(gpa, wall(450, 430, 470, 560));
    l.add(gpa, wall(450, 620, 470, test_h - 20));
    l.add(gpa, circle(110, 100, 14));
    l.add(gpa, circle(300, 200, 14));
    l.add(gpa, capsule(150, 240, 260, 240, 10));
    l.add(gpa, box(330, 90, 20, 12, 0.5));
    l.add(gpa, circle(700, 150, 22));
    l.add(gpa, capsule(560, 100, 560, 200, 12));
    l.add(gpa, box(1000, 160, 30, 15, -0.4));
    l.add(gpa, circle(800, 230, 10));
    l.add(gpa, circle(850, 60, 10));
    l.add(gpa, circle(1100, 80, 10));
    l.add(gpa, capsule(1000, 250, 1150, 250, 8));
    l.add(gpa, circle(350, 360, 12));
    l.add(gpa, box(700, 350, 18, 18, 0.3));
    l.add(gpa, capsule(950, 340, 1010, 380, 9));
    l.add(gpa, circle(1180, 360, 16));
    l.add(gpa, circle(230, 560, 20));
    l.add(gpa, capsule(100, 500, 100, 640, 14));
    l.add(gpa, box(330, 600, 40, 10, 0.7));
    l.add(gpa, circle(600, 520, 30));
    l.add(gpa, circle(760, 600, 18));
    l.add(gpa, circle(900, 490, 24));
    l.add(gpa, circle(1050, 620, 36));
    l.add(gpa, circle(1180, 520, 14));
    l.add(gpa, capsule(850, 560, 950, 600, 12));
    l.add(gpa, capsule(550, 640, 640, 660, 10));
    l.add(gpa, box(1100, 500, 35, 20, 0.8));
    l.add(gpa, box(950, 650, 25, 25, 0.2));
    return l;
}

pub const Rng = struct {
    s: u64,

    pub fn next(r: *Rng) u64 {
        r.s +%= 0x9E3779B97F4A7C15;
        var z = r.s;
        z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }
    pub fn float(r: *Rng) f32 {
        return @as(f32, @floatFromInt(r.next() >> 40)) / 16777216.0;
    }
    pub fn range(r: *Rng, lo: f32, hi: f32) f32 {
        return lo + (hi - lo) * r.float();
    }
};

pub fn bigMap(gpa: std.mem.Allocator, size: f32, count: u32, seed: u64) Level {
    var l: Level = .{ .width = size, .height = size };
    var rng: Rng = .{ .s = seed };
    l.add(gpa, wall(0, 0, size, 20));
    l.add(gpa, wall(0, size - 20, size, size));
    l.add(gpa, wall(0, 0, 20, size));
    l.add(gpa, wall(size - 20, 0, size, size));
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const x = rng.range(60, size - 60);
        const y = rng.range(60, size - 60);
        const rot = rng.range(0, 3.14159);
        const pick = rng.float();
        if (i % 10 == 0) {
            l.add(gpa, box(x, y, rng.range(120, 320), rng.range(5, 10), rot));
        } else if (pick < 0.45) {
            l.add(gpa, circle(x, y, rng.range(10, 60)));
        } else if (pick < 0.7) {
            const len = rng.range(20, 90);
            const a = Vec2.fromAngle(rot).scale(len);
            l.add(gpa, capsule(x - a.x, y - a.y, x + a.x, y + a.y, rng.range(8, 22)));
        } else {
            l.add(gpa, box(x, y, rng.range(15, 80), rng.range(8, 40), rot));
        }
    }
    return l;
}

pub fn freePoint(l: *const Level, rng: *Rng, clearance: f32) Vec2 {
    while (true) {
        const p = Vec2{ .x = rng.range(0, l.width), .y = rng.range(0, l.height) };
        if (minSdf(l.obstacles.items, p) >= clearance) return p;
    }
}

pub fn spawnObstacle(w: *ecs.World, o: Obstacle) ecs.Entity {
    return w.spawn(.{ Transform2D{ .pos = o.pos, .rot = o.rot }, Body2D{ .kind = .static }, Collider2D{ .shape = o.shape, .layer = .world } });
}

pub fn spawnAll(w: *ecs.World, l: *const Level) void {
    for (l.obstacles.items) |o| _ = spawnObstacle(w, o);
}
