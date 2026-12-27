const e = @import("enginex");
const std = @import("std");

const render3d = e.render3d;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;

pub const stations = 10;
pub const spacing: f32 = 90;
/// Metres the camera moves in a frame: 30 m/s.
pub const step_m: f32 = 0.5;
/// The far plane of the camera of the scene.
pub const far: f32 = 80;
pub const props_per_station = 5;

pub const models = [_][]const u8{
    "props/arch.glb",
    "props/boulder_moss.glb",
    "props/crystal_cluster.glb",
    "props/lantern_shrine.glb",
    "props/mirror_cube.glb",
    "props/pillar_broken.glb",
    "props/root_tree.glb",
    "props/training_dummy.glb",
};

pub const load_radius_m: f32 = 130;

/// The streaming settings of the demo and the check.
pub fn settings(budget_mb: f32) render3d.streaming.Settings {
    return .{ .enabled = true, .memory_budget_mb = budget_mb, .load_radius = load_radius_m, .unload_radius = 170, .max_jobs = 2 };
}

pub const default_budget_mb: f32 = 200;

pub const Prop = struct { ent: e.ecs.Entity, path: []const u8, pos: Vec3, radius: f32, was_there: bool = false, was_wanted: bool = false };
pub const Props = struct {
    items: [stations * props_per_station]Prop = undefined,
    n: usize = 0,
};

/// Spawns the stations. A prop is a model in a spot; the same model stands in several stations, so the world has
/// 50 props of 8 models.
pub fn populate(world: *e.ecs.World, props: *Props) void {
    const files = &e.Assets.of(world).?.files;
    var radius: [models.len]f32 = undefined;
    for (models, 0..) |path, i| {
        radius[i] = 4;
        if (render3d.model.Model.load(.{ .gpa = e.fileio.alloc, .files = files, .path = path })) |md| {
            var m = md;
            radius[i] = m.bounds.extents().length();
            m.deinit();
        } else |err| @panic(@errorName(err));
    }
    const length = spacing * @as(f32, @floatFromInt(stations)) + 160;
    var gz: f32 = 40;
    while (gz > -length) : (gz -= 80) {
        _ = world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(0, 0, gz), .scale = Vec3.v(40, 1, 40) },
            render3d.Mesh3D{ .mesh = "builtin:ground", .cast_shadows = false },
        });
    }
    var rng = std.Random.DefaultPrng.init(7);
    const rnd = rng.random();
    props.n = 0;
    for (0..stations) |s| {
        const kind = s % models.len;
        const z0 = -60 - spacing * @as(f32, @floatFromInt(s));
        for (0..props_per_station) |k| {
            const side: f32 = if (k % 2 == 0) -1 else 1;
            const x = side * (5 + rnd.float(f32) * 11);
            const z = z0 + (rnd.float(f32) - 0.5) * 30;
            const scale = 0.9 + rnd.float(f32) * 0.5;
            const pos = Vec3.v(x, 0, z);
            const ent = world.spawn(.{
                tr.Transform3D{ .pos = pos, .rot = Quat.axisAngle(Vec3.up, rnd.float(f32) * 6.2831853), .scale = Vec3.v(scale, scale, scale) },
                render3d.Mesh3D{ .mesh = models[kind] },
            });
            props.items[props.n] = .{ .ent = ent, .path = models[kind], .pos = pos.add(Vec3.v(0, radius[kind] * scale * 0.5, 0)), .radius = radius[kind] * scale };
            props.n += 1;
        }
    }
}

/// The demo walks the focus down the road, looping at its end.
pub fn demoFocusZ(tick: u32) f32 {
    const len = spacing * @as(f32, @floatFromInt(stations));
    return -@mod(@as(f32, @floatFromInt(tick)) * step_m, len);
}
