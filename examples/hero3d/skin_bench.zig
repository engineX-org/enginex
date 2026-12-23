const std = @import("std");
const e = @import("enginex");

const anim = e.anim;
const graph = anim.graph;
const tr = e.transform;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

const asset = "anim/hero.animgraph";

pub const columns: u32 = 20;
pub const spacing: f32 = 1.6;

pub fn spawnCrowd(world: *e.ecs.World, n: u32) void {
    const c = world.resource(anim.Anim).?.loadGraph(asset) catch return;
    const speed = c.param("speed").?;
    const rows = (n + columns - 1) / columns;
    for (0..n) |i| {
        const col: f32 = @floatFromInt(i % columns);
        const row: f32 = @floatFromInt(i / columns);
        const x = (col - @as(f32, @floatFromInt(columns - 1)) * 0.5) * spacing;
        const z = (row - @as(f32, @floatFromInt(rows - 1)) * 0.5) * spacing - 6;
        const t: f32 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(@max(n, 1)));
        const ent = world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(x, 0, z) },
            render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = true },
            render3d.Animator3D{},
            graph.AnimGraph{ .asset = asset },
        });
        world.get(graph.AnimGraph, ent).?.setFloat(speed, 3.2 * t);
    }
}
