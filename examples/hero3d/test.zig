const autopilot = @import("autopilot.zig");
const e = @import("enginex");
const game = @import("game.zig");
const ids_check = @import("ids_check.zig");
const nav_check = @import("nav_check.zig");
const std = @import("std");
const test_env = @import("test_env.zig");

const c3 = e.camera3d;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

test "scene: hero3d.scene and its prefabs are canonical" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    try std.testing.expectEqual(@as(u32, 0), game.check(e.fileio.alloc));
}

test "editor: no two widgets of the example's components share an ID" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    try std.testing.expectEqual(@as(u8, 0), ids_check.run());
}

test "nav: the committed mesh is a fresh bake and the wolf reaches the hero around walls" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    try std.testing.expectEqual(@as(u8, 0), nav_check.run(e.fileio.alloc, guard.loaded));
}

test "autopilot: the same seed and every worker count give one trace" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    for ([_]struct { seed: u32, ticks: u32 }{ .{ .seed = 1, .ticks = 1500 }, .{ .seed = 7, .ticks = 900 } }) |c| {
        const gpa = e.fileio.alloc;
        const first = try autopilot.run(.{ .gpa = gpa, .assets = guard.loaded, .seed = c.seed, .ticks = c.ticks, .workers = 0, .scene_text = null, .tick_log = null });
        defer gpa.free(first.trace);
        try std.testing.expect(first.crystals >= 3);
        for ([_]?u32{ 0, null }) |workers| {
            const again = try autopilot.run(.{ .gpa = gpa, .assets = guard.loaded, .seed = c.seed, .ticks = c.ticks, .workers = workers, .scene_text = null, .tick_log = null });
            defer gpa.free(again.trace);
            try std.testing.expectEqual(first.hash, again.hash);
            try std.testing.expectEqual(first.state, again.state);
            try std.testing.expectEqualStrings(first.trace, again.trace);
        }
    }
}

fn newSim(o: struct { registry: *e.scene.Registry, link: *e.ecs.RunLink, scene_text: ?[:0]const u8 = null, editor: bool = false }) !*game.Sim {
    const sim = try game.Sim.create(e.fileio.alloc, .{ .registry = o.registry, .workers = null, .link = o.link, .scene_text = o.scene_text, .editor = o.editor });
    sim.world.update(0);
    c3.snap(&sim.world);
    return sim;
}

test "hero3d: the hero idles, runs, and the first frame shows what a steady one does" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    const alloc = e.fileio.alloc;
    const gx = try e.gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
    defer gx.destroy();
    var link: e.ecs.RunLink = .{ .gpa = alloc, .gfx = gx, .assets = guard.loaded };
    defer link.deinit();
    var registry = game.initRegistry();
    const sim = try newSim(.{ .registry = &registry, .link = &link });
    defer sim.destroy(alloc);

    render3d.Render3d.beginFrame(&sim.world, c3.current(&sim.world), 1);
    const first = gx.r3d.stats;

    const hero_anim = sim.world.get(render3d.Animator3D, sim.hero).?;
    const mr = sim.world.get(render3d.Mesh3D, sim.hero).?;
    for (0..90) |_| sim.tick(1.0 / 60.0);
    try std.testing.expect(mr.rt.asset != render3d.assets.invalid);
    const a = guard.loaded.models.get(mr.rt.asset);
    try std.testing.expect(a.model.meshes.len == 3 and a.model.skin != null and a.model.skin.?.joints.len == 45);
    try std.testing.expectEqualStrings("Idle-loop", hero_anim.currentName(&a.model));
    const hero_rows = render3d.anim.FramePalettes.of(&sim.world).current(hero_anim);
    try std.testing.expect(hero_rows != null);
    try std.testing.expect(!std.mem.eql(u8, std.mem.asBytes(&hero_rows.?[3]), std.mem.asBytes(&render3d.anim.identity_rows)));
    try std.testing.expect(sim.world.get(e.physics3d.CharacterState3D, sim.hero).?.on_floor);
    try std.testing.expect(bodyCount(sim) >= 20);

    sim.controls().move = Vec3.v(0, 0, -1);
    for (0..30) |_| sim.tick(1.0 / 60.0);
    try std.testing.expectEqualStrings("Run-loop", hero_anim.currentName(&a.model));
    render3d.Render3d.beginFrame(&sim.world, c3.current(&sim.world), 1);
    const s = gx.r3d.stats;
    try std.testing.expect(s.visible >= 10);
    try std.testing.expect(s.lights >= 15);
    var shadowed_points: u32 = 0;
    var pit = sim.world.query(.{render3d.PointLight3D}).chunks();
    while (pit.next()) |ch| for (ch.slice(render3d.PointLight3D)) |pl| {
        if (pl.cast_shadows) shadowed_points += 1;
    };
    try std.testing.expect(shadowed_points >= 1);
    try std.testing.expect(gx.r3d.frame.n_point_shadows <= render3d.lights.max_point_shadows);
    const sun = gx.r3d.frame.sun orelse return error.NoSun;
    try std.testing.expectEqual(@as(u32, 4), sun.cascades);

    try std.testing.expectEqual(s.entities, first.entities);
    const lo = s.visible -| s.visible / 5;
    try std.testing.expect(first.visible >= lo and first.visible <= s.visible + s.visible / 5);
}

fn bodyCount(sim: *game.Sim) u32 {
    var bodies: u32 = 0;
    var bit = sim.world.query(.{e.physics3d.Body3D}).chunks();
    while (bit.next()) |ch| bodies += @intCast(ch.entities().len);
    return bodies;
}

test "hero3d: the wolf and the props are what the art folder promises" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    const gpa = e.fileio.alloc;
    const Model = render3d.model.Model;
    var wolf = try Model.load(.{ .gpa = gpa, .files = &guard.loaded.files, .path = "wolf.glb" });
    defer wolf.deinit();
    try std.testing.expect(wolf.meshes.len == 1 and wolf.skin != null and wolf.skin.?.joints.len == 36 and wolf.images.len == 3);
    for ([_][]const u8{ "Idle-loop", "Run-loop", "Leap", "Bite", "Emerge" }) |clip| {
        try std.testing.expect(wolf.clipIndex(clip) != null);
    }
    for ([_][]const u8{ "arch", "boulder_moss", "crystal_cluster", "lantern_shrine", "pillar_broken", "root_tree", "training_dummy" }) |prop| {
        var nb: [64]u8 = undefined;
        const name = try std.mem.print(&nb, "props/{s}.glb", .{prop});
        var md = try Model.load(.{ .gpa = gpa, .files = &guard.loaded.files, .path = name });
        defer md.deinit();
        const mt = md.materials[md.meshes[0].primitives[0].material];
        const none = render3d.model.none;
        try std.testing.expect(md.images.len == 3 and mt.base_color_image != none and mt.orm_image != none and mt.normal_image != none);
        try std.testing.expect(!md.bounds.isEmpty());
    }
}

test "scene: the saved world loads again with its shapes and bodies" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    const p3 = e.physics3d;
    const alloc = e.fileio.alloc;
    const gx = try e.gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
    defer gx.destroy();
    var link: e.ecs.RunLink = .{ .gpa = alloc, .gfx = gx, .assets = guard.loaded };
    defer link.deinit();
    var registry = game.initRegistry();
    const sim = try newSim(.{ .registry = &registry, .link = &link });
    defer sim.destroy(alloc);
    for (0..90) |_| sim.tick(1.0 / 60.0);
    try std.testing.expectEqual(@as(u32, 0), p3.unbuiltShapes(&sim.world));
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var diag: e.scene.Diag = .{};
    try e.scene.save(&sim.world, &sim.prefabs, &out.writer, .{ .diag = &diag });
    const saved = try e.scene.dupeZ(alloc, out.written());
    defer alloc.free(saved);
    var again_link: e.ecs.RunLink = .{ .gpa = alloc, .assets = guard.loaded };
    defer again_link.deinit();
    const again = try game.Sim.create(alloc, .{ .registry = &registry, .workers = null, .link = &again_link, .scene_text = saved });
    defer again.destroy(alloc);
    for (0..3) |_| again.tick(1.0 / 60.0);
    try std.testing.expectEqual(@as(u32, 0), p3.unbuiltShapes(&again.world));
    try std.testing.expect(bodyCount(again) >= 20);
}

test "hero3d: the tufts of the meadow are made in the editor's edit update, follow the Meadow, and the saved scene holds none" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    const alloc = e.fileio.alloc;
    const gx = try e.gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
    defer gx.destroy();
    var link: e.ecs.RunLink = .{ .gpa = alloc, .gfx = gx, .assets = guard.loaded };
    defer link.deinit();
    var registry = game.initRegistry();
    const sim = try newSim(.{ .registry = &registry, .link = &link, .editor = true });
    defer sim.destroy(alloc);
    const w = &sim.world;
    const ticks = w.resource(game.Stats).?.ticks;
    w.updateEdit(1.0 / 60.0);
    w.updateEdit(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 300), w.query(.{game.GeneratedTuft}).count());
    try std.testing.expectEqual(ticks, w.resource(game.Stats).?.ticks);

    var meadows = w.query(.{*game.Meadow}).chunks();
    meadows.next().?.slice(game.Meadow)[0].tufts = 40;
    w.updateEdit(1.0 / 60.0);
    w.updateEdit(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 40), w.query(.{game.GeneratedTuft}).count());

    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    var diag: e.scene.Diag = .{};
    try e.scene.save(w, &sim.prefabs, &out.writer, .{ .diag = &diag });
    try std.testing.expect(std.mem.find(u8, out.written(), "\"tuft\"") == null);
    try std.testing.expect(std.mem.find(u8, out.written(), ".Meadow = .{ .tufts = 40 }") != null);
}

test "hero3d: a tab without the hero is not playable and still draws" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    const alloc = e.fileio.alloc;
    const tab_text: [:0]const u8 = ".{\n    .version = 1,\n    .entities = .{\n        .{ .id = 1, .prefab = \"prefabs/crystal.scene\" },\n    },\n}\n";
    const gx = try e.gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
    defer gx.destroy();
    var link: e.ecs.RunLink = .{ .gpa = alloc, .gfx = gx, .assets = guard.loaded };
    defer link.deinit();
    var registry = game.initRegistry();
    const sim = try newSim(.{ .registry = &registry, .link = &link, .scene_text = tab_text, .editor = true });
    defer sim.destroy(alloc);
    try std.testing.expect(!sim.playable());
    for (0..3) |_| render3d.Render3d.beginFrame(&sim.world, c3.viewAt(&sim.world, 1), 1);
    try std.testing.expect(gx.r3d.stats.entities != 0);
}
