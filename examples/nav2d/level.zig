const std = @import("std");
const e = @import("enginex");

const ecs = e.ecs;
const scene = e.scene;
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

pub const scene_path = "scenes/nav2d.scene";
pub const mesh_asset = "nav2d.navmesh2d";

pub const Look = struct { index: u8 = 0 };

const scene_types = .{ Transform2D, Body2D, Collider2D, Look } ++ nav2d.components ++ e.steering.components;
var registry: scene.Registry = undefined;
var registry_ready = false;

pub const Loaded = struct {
    prefabs: scene.Prefabs,
    result: scene.LoadResult,

    pub fn init(l: *Loaded, w: *ecs.World, source: scene.Source, text: ?[:0]const u8) !void {
        if (!registry_ready) {
            registry = scene.Registry.init(scene_types);
            registry_ready = true;
        }
        l.prefabs = scene.Prefabs.init(e.fileio.alloc, &registry, source);
        errdefer l.prefabs.deinit();
        var diag: scene.Diag = .{};
        l.result = (if (text) |t|
            scene.loadBytes(w, &l.prefabs, scene_path, t, .{ .diag = &diag })
        else
            scene.load(w, &l.prefabs, scene_path, .{ .diag = &diag })) catch |err| {
            std.debug.print("nav2d: cannot load the scene:\n{s}\n", .{diag.message()});
            return err;
        };
    }

    pub fn deinit(l: *Loaded) void {
        l.result.deinit();
        l.prefabs.deinit();
    }
};

/// `nav2d.sourceHash` work on `world`.
pub const Fresh = struct {
    world: ecs.World,
    loaded: Loaded,

    pub fn init(f: *Fresh, source: scene.Source, text: ?[:0]const u8) !void {
        f.world = try ecs.World.init(e.fileio.alloc, .{ .threads = 0 });
        errdefer f.world.deinit();
        nav2d.install(&f.world, .{});
        nav2d.bakeFrom(&f.world, Layer);
        try f.loaded.init(&f.world, source, text);
    }

    pub fn deinit(f: *Fresh) void {
        f.loaded.deinit();
        f.world.deinit();
    }
};

pub fn fromWorld(w: *ecs.World, gpa: std.mem.Allocator) !Level {
    var l: Level = .{ .width = 0, .height = 0 };
    errdefer l.deinit(gpa);
    try nav2d.geometry.collectStatic(w, Layer, gpa, &l.obstacles);
    if (nav2d.geometry.boundsOf(l.obstacles.items)) |r| {
        l.width = r.max.x;
        l.height = r.max.y;
    }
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
