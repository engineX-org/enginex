const std = @import("std");
const e = @import("enginex");

const ecs = e.ecs;
const gfx = e.gfx;

pub fn byName(world: *ecs.World, name: []const u8) ?ecs.Entity {
    var it = world.query(.{e.scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(e.scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    return null;
}

pub fn setPass(name: []const u8, on: bool) void {
    const h = gfx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, name)) _ = h.setEnabled(i, on);
    }
}

pub fn setAntialiasing(samples: ?u8, fxaa: ?bool) void {
    const h = gfx.graphHost() orelse return;
    if (samples) |n| for (h.parsed.graph.targets, 0..) |t, i| {
        if (std.mem.eql(u8, t.name, "hdr") or std.mem.eql(u8, t.name, "depth")) {
            if (!h.setSamples(i, n)) std.debug.print("checks3d: {d} samples: {s}", .{ n, h.diag.message() });
        }
    };
    if (fxaa) |on| setPass("fxaa", on);
}

pub fn setSmaa(on: bool, preset: f32, threshold: f32) void {
    const h = gfx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (!std.mem.eql(u8, p.name, "smaa")) continue;
        _ = h.setConstant(i, "preset", &.{preset});
        _ = h.setConstant(i, "edge_threshold", &.{threshold});
        _ = h.setEnabled(i, on);
    }
}

pub fn setFirstPerson(world: *ecs.World, on: bool) void {
    if (byName(world, "first person camera")) |ent| world.get(e.camera3d.Camera3D, ent).?.enabled = on;
    if (byName(world, "hero")) |ent| if (world.get(e.render3d.Mesh3D, ent)) |mesh| {
        mesh.visible = !on;
    };
}
