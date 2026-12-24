const e = @import("enginex");

const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;

/// `--distance-field=<n>`: an n x n field of the heavy props of the example, 6 m apart, with a camera in the
/// middle looking along the rows. The limits come from `--draw-distance`, `--draw-fade` and
/// `--shadow-distance` (0 is none), so a benchmark can run the same field with and without them.
pub const Field = struct {
    n: u32,
    draw_end: f32 = 0,
    fade: f32 = 0,
    shadow: f32 = 0,
};

const field_meshes = [_][]const u8{ "props/boulder_moss.glb", "props/pillar_broken.glb", "props/crystal_cluster.glb", "props/root_tree.glb" };

pub fn spawnField(world: *e.ecs.World, o: Field) void {
    const tr = e.transform;
    const spacing: f32 = 6;
    const half = @as(f32, @floatFromInt(o.n)) * 0.5;
    var seed: u32 = 12345;
    for (0..o.n) |iz| for (0..o.n) |ix| {
        seed = seed *% 1664525 +% 1013904223;
        const pick = (seed >> 16) % field_meshes.len;
        const yaw = @as(f32, @floatFromInt((seed >> 8) & 255)) / 255.0 *
            6.2831853;
        const x = (@as(f32, @floatFromInt(ix)) - half) * spacing;
        const z = (@as(f32, @floatFromInt(iz)) - half) * spacing;
        if (@abs(x) < 8 and @abs(z) < 8) continue;
        _ = world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(x, 0, z), .rot = e.math3d.Quat.axisAngle(Vec3.up, yaw) },
            render3d.Mesh3D{
                .mesh = field_meshes[pick],
                .visibility_range_end = o.draw_end,
                .visibility_range_end_margin = o.fade,
                .visibility_range_fade_mode = if (o.fade > 0) .self else .disabled,
                .shadow_distance = o.shadow,
            },
        });
    };
    _ = world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 7, 0), .rot = e.math3d.Quat.axisAngle(Vec3.right, -0.12) },
        e.camera3d.Camera3D{ .fov_deg = 60, .far = 200, .priority = 10 },
    });
}

/// `--occlusion-wall=<n>`: a wall in front of an n x n field of the heavy props of the example, for timing. The camera is in
/// front of the wall; with `--occlusion-culling` the field is not drawn.
pub fn spawnWall(world: *e.ecs.World, n: u32) void {
    const tr = e.transform;
    const spacing: f32 = 6;
    const half = @as(f32, @floatFromInt(n)) * 0.5;
    const meshes = [_][]const u8{ "props/boulder_moss.glb", "props/pillar_broken.glb", "props/crystal_cluster.glb", "props/root_tree.glb" };
    var seed: u32 = 12345;
    for (0..n) |iz| for (0..n) |ix| {
        seed = seed *% 1664525 +% 1013904223;
        const pick = (seed >> 16) % meshes.len;
        const yaw = @as(f32, @floatFromInt((seed >> 8) & 255)) / 255.0 * 6.2831853;
        const x = (@as(f32, @floatFromInt(ix)) - half) * spacing;
        const z = -10 - @as(f32, @floatFromInt(iz)) * spacing;
        _ = world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(x, 0, z), .rot = Quat.axisAngle(Vec3.up, yaw) },
            render3d.Mesh3D{ .mesh = meshes[pick] },
        });
    };
    const width = @as(f32, @floatFromInt(n)) * spacing * 0.8;
    _ = world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 0, -2), .scale = Vec3.v(width, 16, 2) },
        render3d.Mesh3D{ .mesh = "builtin:cube" },
    });
    _ = world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 2.5, 12), .rot = Quat.fromEuler(-0.05, 0, 0) },
        e.camera3d.Camera3D{ .fov_deg = 60, .far = 400, .priority = 10 },
    });
}
