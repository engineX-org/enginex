const e = @import("enginex");
const std = @import("std");
const log = e.log;
const world_mod = @import("world.zig");

const tr = e.transform;
const render3d = e.render3d;
const lod = render3d.lod;
const Vec3 = e.math3d.Vec3;
const stm = e.sokol.time;

const dt: f32 = 1.0 / 60.0;

const Failure = struct { ok: bool = true };

fn failf(f: *Failure, cond: bool, comptime fmt: []const u8, args: anytype) void {
    if (cond) return;
    log.err("checks3d: lodsync check FAIL: " ++ fmt ++ "\n", args);
    f.ok = false;
}

pub fn run(gpa: std.mem.Allocator) u8 {
    return runInner(gpa) catch |err| {
        log.err("checks3d: lodsync check FAIL: {s}\n", .{@errorName(err)});
        return 1;
    };
}

fn trianglesAt(sim: *world_mod.Sim, ent: e.ecs.Entity, view: e.camera3d.View3D, dist: f32) u64 {
    const fwd = view.rot.rotate(Vec3.forward);
    sim.world.get(tr.Transform3D, ent).?.pos = Vec3.v(view.pos.x + fwd.x * dist, 0, view.pos.z + fwd.z * dist);
    sim.tick(dt);
    for (0..3) |_| render3d.Render3d.beginFrame(sim.world, view, 1);
    return sim.h.ctx.gfx.r3d.stats.triangles;
}

fn runInner(gpa: std.mem.Allocator) !u8 {
    var f: Failure = .{};
    e.clock.ensure();

    const sim = try world_mod.Sim.create(gpa, .{ .workers = 0 });
    defer sim.destroy(gpa);
    const models = &sim.h.ctx.assets.models;
    const settings = &models.lod;
    sim.tick(dt);
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    const ent = sim.world.spawn(.{
        tr.Transform3D{ .pos = view.pos.add(fwd.scale(3)) },
        render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = false },
        render3d.Animator3D{ .clip = "Idle-loop" },
    });
    sim.tick(dt);
    const md = &models.get(sim.world.get(render3d.Mesh3D, ent).?.rt.asset).model;

    const off_near = trianglesAt(sim, ent, view, 3);
    const off_far = trianglesAt(sim, ent, view, 150);
    failf(&f, md.lod_levels == 1, "the hero loaded with LOD off has {d} levels", .{md.lod_levels});

    settings.enabled = true;
    const t0 = stm.now();
    render3d.Render3d.beginFrame(sim.world, view, 1);
    const ms = stm.ms(stm.since(t0));
    const on_levels = md.lod_levels;
    failf(&f, on_levels > 1, "the loaded hero has {d} levels after LOD is turned on", .{on_levels});
    const on_near = trianglesAt(sim, ent, view, 3);
    const on_far = trianglesAt(sim, ent, view, 150);
    failf(&f, on_far < off_far, "the hero at 150 m draws {d} triangles with LOD turned on and {d} before", .{ on_far, off_far });
    failf(&f, on_near >= on_far, "the hero draws {d} triangles at 3 m and {d} at 150 m", .{ on_near, on_far });

    settings.levels = 1;
    render3d.Render3d.beginFrame(sim.world, view, 1);
    failf(&f, md.lod_levels == 2, "the hero has {d} levels after the setting asks for 1 coarser level", .{md.lod_levels});
    settings.levels = (lod.Settings{}).levels;

    settings.enabled = false;
    render3d.Render3d.beginFrame(sim.world, view, 1);
    failf(&f, md.lod_levels == 1, "the hero keeps {d} levels after LOD is turned off", .{md.lod_levels});
    const again_far = trianglesAt(sim, ent, view, 150);
    failf(&f, again_far == off_far, "the hero at 150 m draws {d} triangles with LOD turned off again, {d} the first time", .{ again_far, off_far });

    const handle = sim.world.get(render3d.Mesh3D, ent).?.rt.asset;
    const live_before = e.fileio.memStats().live;
    const bytes_before = models.get(handle).bytes;
    for (0..10) |_| {
        settings.enabled = true;
        render3d.Render3d.beginFrame(sim.world, view, 1);
        settings.enabled = false;
        render3d.Render3d.beginFrame(sim.world, view, 1);
    }
    failf(&f, md.lod_levels == 1, "the hero has {d} levels after ten on and off turns", .{md.lod_levels});
    failf(&f, e.fileio.memStats().live == live_before, "ten on and off turns changed the live memory from {d} to {d} bytes", .{ live_before, e.fileio.memStats().live });
    failf(&f, models.get(handle).bytes == bytes_before, "ten on and off turns changed the model's bytes from {d} to {d}", .{ bytes_before, models.get(handle).bytes });

    log.debug("checks3d: lodsync: hero {d} levels, {d} triangles at 150 m (off {d}, near {d}/{d}), levels built in one frame in {d:.2} ms\n", .{ on_levels, on_far, off_far, on_near, off_near, ms });
    return if (f.ok) 0 else 1;
}
