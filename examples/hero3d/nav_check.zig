const e = @import("enginex");
const std = @import("std");
const log = e.log;
const game = @import("game.zig");

const nav3d = e.nav3d;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;
const stm = e.sokol.time;

const dt: f32 = 1.0 / 60.0;
pub const asset = "hero3d.navmesh";

fn fail(ok: *bool, comptime fmt: []const u8, args: anytype) void {
    log.err("hero3d: nav check FAIL: " ++ fmt ++ "\n", args);
    ok.* = false;
}

fn failf(ok: *bool, cond: bool, comptime fmt: []const u8, args: anytype) void {
    if (!cond) fail(ok, fmt, args);
}

fn ms(from: u64) f64 {
    return stm.ms(stm.since(from));
}

fn bakeLevel(gpa: std.mem.Allocator, loaded: *e.Assets, bake_ms: *f64, stamp: *u64) !nav3d.BakeResult {
    var registry = game.initRegistry();
    var link: e.ecs.RunLink = .{ .gpa = gpa, .assets = loaded };
    defer link.deinit();
    const sim = try game.Sim.create(gpa, .{ .registry = &registry, .workers = 0, .link = &link, .wolf_nav = false });
    defer sim.destroy(gpa);
    sim.world.update(0);
    stamp.* = nav3d.sourceHash(&sim.world).?;
    const t0 = stm.now();
    defer bake_ms.* = ms(t0);
    return nav3d.bakeWorld(&sim.world, game.Layer, gpa, null);
}

pub fn bake(gpa: std.mem.Allocator, loaded: *e.Assets, file: ?[]const u8) u8 {
    e.clock.ensure();
    var took: f64 = 0;
    var stamp: u64 = 0;
    const baked = bakeLevel(gpa, loaded, &took, &stamp) catch |err| {
        log.err("hero3d: cannot bake the level: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer gpa.free(baked.blob);
    var buf: [512]u8 = undefined;
    const path = if (file) |f| std.mem.printSentinel(&buf, "{s}", .{f}, 0) catch return 1 else loaded.files.path(&buf, asset);
    nav3d.save(path, baked.blob) catch |err| {
        log.err("hero3d: cannot write {s}: {s}\n", .{ path, @errorName(err) });
        return 1;
    };
    nav3d.saveStamp(path, stamp) catch |err| {
        log.err("hero3d: cannot write {s}{s}: {s}\n", .{ path, nav3d.stamp_ext, @errorName(err) });
        return 1;
    };
    log.debug("hero3d: baked {d} polygons, {d} bytes in {d:.1} ms to {s}\n", .{ baked.polygons, baked.blob.len, took, path });
    return 0;
}

const room_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "ground", .components = .{ .Transform3D = .{}, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 20, 0.5, 20 } }, .offset = .{ 0, -0.5, 0 }, .layer = .world } } },
    \\        .{ .id = 2, .name = "hero", .prefab = "prefabs/hero.scene", .components = .{ .Transform3D = .{ .pos = .{ 0, 0, -3 }, .rot_deg = .{ 0, 180, 0 } } } },
    \\        .{ .id = 3, .name = "wolf", .prefab = "prefabs/wolf.scene", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 3 } },
    \\            .Wolf = .{ .route = .{ .{ 0, 0, 3 }, .{ 0.5, 0, 3 }, .{ -0.5, 0, 3 } } },
    \\        } },
    \\        .{ .id = 4, .name = "wall north", .components = .{ .Transform3D = .{ .pos = .{ 0, 1.5, 0 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 4.3, 1.5, 0.3 } }, .layer = .world } } },
    \\        .{ .id = 5, .name = "wall west", .components = .{ .Transform3D = .{ .pos = .{ -4, 1.5, -3 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 0.3, 1.5, 3 } }, .layer = .world } } },
    \\        .{ .id = 6, .name = "wall east", .components = .{ .Transform3D = .{ .pos = .{ 4, 1.5, -3 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 0.3, 1.5, 3 } }, .layer = .world } } },
    \\        .{ .id = 7, .name = "wall south west", .components = .{ .Transform3D = .{ .pos = .{ -2.6, 1.5, -6 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 1.7, 1.5, 0.3 } }, .layer = .world } } },
    \\        .{ .id = 8, .name = "wall south east", .components = .{ .Transform3D = .{ .pos = .{ 2.6, 1.5, -6 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 1.7, 1.5, 0.3 } }, .layer = .world } } },
    \\        .{ .id = 9, .name = "orbit camera", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 3, 9 } },
    \\            .Camera3D = .{ .fov_deg = 55, .far = 160, .priority = 1 },
    \\            .ThirdPersonOrbit = .{ .target = 2, .pivot_offset = .{ 0, 0.7, 0 }, .pitch_deg = 18.335, .distance = 4.2, .collision_radius = 0.2 },
    \\        } },
    \\        .{ .id = 10, .name = "first person camera", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 1.6, 3 } },
    \\            .Camera3D = .{ .fov_deg = 75, .far = 160, .priority = 2, .enabled = false },
    \\            .FirstPerson = .{ .target = 2, .eye_offset = .{ 0, 0.85, 0 } },
    \\        } },
    \\        .{ .id = 11, .name = "navigation", .components = .{ .NavMesh3D = .{ .agent_height = 1.2, .max_climb = 0.3, .cell_size = 0.15 } } },
    \\    },
    \\}
    \\
;

const Chase = struct {
    reached: ?u32,
    closest: f32,
    wolf: Vec3,
    hero: Vec3,
};

fn horizontal(a: Vec3, b: Vec3) f32 {
    return @sqrt((a.x - b.x) * (a.x - b.x) + (a.z - b.z) * (a.z - b.z));
}

fn chase(o: struct { gpa: std.mem.Allocator, assets: *e.Assets, workers: ?u32, wolf_nav: bool = true, ticks: u32 }) !Chase {
    var registry = game.initRegistry();
    var link: e.ecs.RunLink = .{ .gpa = o.gpa, .assets = o.assets };
    defer link.deinit();
    const sim = try game.Sim.create(o.gpa, .{ .registry = &registry, .workers = o.workers, .link = &link, .scene_text = room_scene, .wolf_nav = o.wolf_nav });
    defer sim.destroy(o.gpa);
    sim.world.update(0);
    const baked = try nav3d.bakeWorld(&sim.world, game.Layer, o.gpa, null);
    defer o.gpa.free(baked.blob);
    try nav3d.setBlob(&sim.world, baked.blob);
    e.camera3d.snap(&sim.world);
    const wolf = game.byName(&sim.world, "wolf").?;
    var out: Chase = .{ .reached = null, .closest = std.math.floatMax(f32), .wolf = .{}, .hero = .{} };
    for (0..o.ticks) |tick| {
        sim.tick(dt);
        const wp = sim.world.get(tr.Transform3D, wolf).?.pos;
        const hp = sim.heroPos();
        const d = horizontal(wp, hp);
        out.closest = @min(out.closest, d);
        out.wolf = wp;
        out.hero = hp;
        if (d < 1.5 and out.reached == null) {
            out.reached = @intCast(tick);
            break;
        }
    }
    return out;
}

pub fn run(gpa: std.mem.Allocator, loaded: *e.Assets) u8 {
    e.clock.ensure();
    var ok = true;

    var took: f64 = 0;
    var stamp: u64 = 0;
    const fresh = bakeLevel(gpa, loaded, &took, &stamp) catch |err| {
        log.err("hero3d: nav check FAIL: cannot bake the level: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer gpa.free(fresh.blob);
    log.debug("hero3d: baked the level: {d} polygons, {d} bytes, {d:.1} ms\n", .{ fresh.polygons, fresh.blob.len, took });
    if (loaded.files.read(asset)) |committed| {
        defer e.fileio.alloc.free(committed);
        failf(&ok, std.mem.eql(u8, committed, fresh.blob), "{s} is not what a fresh bake makes ({d} bytes against {d}); run `zig build hero3d-nav-bake`", .{ asset, committed.len, fresh.blob.len });
    } else fail(&ok, "{s} is missing; run `zig build hero3d-nav-bake`", .{asset});
    failf(&ok, fresh.polygons > 50, "the level has {d} polygons", .{fresh.polygons});
    failf(&ok, nav3d.readStamp(&loaded.files, asset) == stamp, "{s}{s} holds {?x}, the level's static colliders and bake settings give {x}; run `zig build hero3d-nav-bake`", .{ asset, nav3d.stamp_ext, nav3d.readStamp(&loaded.files, asset), stamp });

    {
        var registry = game.initRegistry();
        var link: e.ecs.RunLink = .{ .gpa = gpa, .assets = loaded };
        defer link.deinit();
        const sim = game.Sim.create(gpa, .{ .registry = &registry, .workers = 0, .link = &link }) catch |err| {
            log.err("hero3d: nav check FAIL: no sim: {s}\n", .{@errorName(err)});
            return 1;
        };
        defer sim.destroy(gpa);
        sim.world.update(0);
        sim.world.update(dt);
        failf(&ok, nav3d.ready(&sim.world), "the scene's NavMesh3D did not load {s}", .{asset});
        failf(&ok, nav3d.loadedStamp(&sim.world) == nav3d.sourceHash(&sim.world), "the loaded mesh counts as stale in a freshly loaded level", .{});
        if (nav3d.ready(&sim.world)) {
            const wolf = game.byName(&sim.world, "wolf").?;
            const route = sim.world.get(game.Wolf, wolf).?.route;
            var path: nav3d.Path = .{};
            for (route) |p| {
                _ = nav3d.findPath(&sim.world, sim.heroPos(), p, &path);
                failf(&ok, path.status == .found, "no path from the hero's start to the wolf's route point ({d:.1}, {d:.1})", .{ p.x, p.z });
            }
            const t1 = stm.now();
            var found: u32 = 0;
            const queries = 2000;
            for (0..queries) |i| {
                const f: f32 = @floatFromInt(i % 40);
                _ = nav3d.findPath(&sim.world, Vec3.v(-20 + f, 0, -18), Vec3.v(20 - f, 0, 18), &path);
                found += @intFromBool(path.status == .found);
            }
            log.debug("hero3d: {d} path queries across the level: {d:.1} us each, {d} found\n", .{ queries, ms(t1) * 1000 / queries, found });
            failf(&ok, found == queries, "{d} of {d} crossings of the level found no path", .{ queries - found, queries });
        }
    }

    const around = chase(.{ .gpa = gpa, .assets = loaded, .workers = 0, .ticks = 1500 }) catch |err| {
        log.err("hero3d: nav check FAIL: chase: {s}\n", .{@errorName(err)});
        return 1;
    };
    const straight = chase(.{ .gpa = gpa, .assets = loaded, .workers = 0, .wolf_nav = false, .ticks = 1500 }) catch |err| {
        log.err("hero3d: nav check FAIL: straight chase: {s}\n", .{@errorName(err)});
        return 1;
    };
    log.debug("hero3d: along the mesh the wolf reached the hero at tick {?d}; the straight chase came as close as {d:.2} m\n", .{ around.reached, straight.closest });
    failf(&ok, around.reached != null, "the wolf following the path never came within 1.5 m of the hero (closest {d:.2} m)", .{around.closest});
    failf(&ok, straight.reached == null and straight.closest > 3.0, "the straight chase was expected to stay outside the room (closest {d:.2} m)", .{straight.closest});

    const all = chase(.{ .gpa = gpa, .assets = loaded, .workers = null, .ticks = 1500 }) catch return 1;
    const four = chase(.{ .gpa = gpa, .assets = loaded, .workers = 4, .ticks = 1500 }) catch return 1;
    for ([_]Chase{ all, four }) |c| {
        failf(&ok, c.reached == around.reached and @as(u32, @bitCast(c.wolf.x)) == @as(u32, @bitCast(around.wolf.x)) and @as(u32, @bitCast(c.wolf.z)) == @as(u32, @bitCast(around.wolf.z)), "a chase with more workers ended at tick {?d}, ({d:.4}, {d:.4}), not tick {?d}, ({d:.4}, {d:.4})", .{ c.reached, c.wolf.x, c.wolf.z, around.reached, around.wolf.x, around.wolf.z });
    }
    if (ok) log.debug("hero3d: nav check ok\n", .{});
    return if (ok) 0 else 1;
}
