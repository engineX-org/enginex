//! hero3d: the 3D renderer on a small scene. A skinned hero (WASD on the ground plane, a placeholder
//! until real physics), a wolf, props of the user's art folder, a sun with four cascades, two
//! shadowing spot lights on the shrine and about a hundred floating crystals with a point light each.
//!
//!   zig build hero3d -- --assets=<art folder> [--res=1920x1080] [--shot=/abs/file.png] [--lockstep]
//!   zig build hero3d -- --headless --selftest            (extraction and animation checks, exit code)
//!   zig build -Doptimize=ReleaseFast hero3d -- --assets=<art> --bench=out.json --frames=600
//!
//! Keys: WASD / arrows move, R switches Idle and Run, F toggles first person, Tab captures the
//! mouse, G cycles debug views (cascades, light clusters, normals), F3 profiler, Esc quits.
//! Options: --view=orbit|fp  --yaw=<rad>  --pitch=<rad>  --distance=<m>  --run  --spin  --debug=<name>
//! --cluster=cpu|gpu  --no-shadows  --crystals=<n>  --scene=<file>  --graph=<file>
const std = @import("std");
const e = @import("engine");

const ecs = e.ecs;
const gfx = e.gfx;
const prof = e.profiler;
const m = e.math;
const m3 = e.math3d;
const r3d = e.r3d;
const tr = e.transform;
const scene = e.scene;
const c3 = r3d.camera3d;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;

const Act = enum { fwd, back, left, right, run, cam, debug, mouse, quit };

/// A floating crystal: bobs and spins around its base height.
const Crystal = struct {
    base_y: f32 = 1,
    phase: f32 = 0,
    spin: f32 = 0.5,
};

const registry_types = r3d.components.scene_components ++ .{ tr.ChildOf, Crystal };

var reg: scene.Registry = undefined;
var world: ecs.World = undefined;
var prefabs: scene.Prefabs = undefined;
var map: e.input.ActionMap(Act) = .{};

var hero: ecs.Entity = undefined;
var wolf: ecs.Entity = undefined;
var orbit_cam: ecs.Entity = undefined;
var fp_cam: ecs.Entity = undefined;
var running = false;
var first_person = false;
var mouse_captured = false;
var heading: f32 = std.math.pi;
var tick_count: u32 = 0;
var frames: u32 = 0;

var opt_spin = false;
var opt_crystals: u32 = 100;
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 60;
var selftest = false;
var self_failed = false;
var scene_override: ?[:0]const u8 = null;
var start_fp = false;

const scene_text: [:0]const u8 = @embedFile("hero3d.scene");

fn byName(name: []const u8) ?ecs.Entity {
    var it = world.query(.{scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    return null;
}

fn fail(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
    self_failed = true;
}

fn loadScene() void {
    var diag: scene.Diag = .{};
    var text: [:0]const u8 = scene_text;
    var owned: ?[]u8 = null;
    defer if (owned) |o| e.fileio.alloc.free(o);
    if (scene_override) |p| {
        if (e.fileio.readFile(p)) |bytes| {
            owned = bytes;
            text = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        } else std.debug.print("hero3d: cannot read {s}, using the built-in scene\n", .{p});
    }
    _ = scene.loadBytes(&world, &prefabs, "hero3d.scene", text, .{ .diag = &diag }) catch {
        std.debug.print("hero3d: cannot load the scene:\n{s}\n", .{diag.message()});
        std.process.exit(1);
    };
    hero = byName("hero") orelse @panic("scene has no hero");
    wolf = byName("wolf") orelse @panic("scene has no wolf");
    orbit_cam = byName("orbit camera") orelse @panic("scene has no orbit camera");
    fp_cam = byName("first person camera") orelse @panic("scene has no first person camera");
}

fn spawnCrystals() void {
    var rng = m.Rng.init(1234);
    const palette = [_]m.Color{ m.Color.hex("6fb7ff"), m.Color.hex("b58cff"), m.Color.hex("ffb066"), m.Color.hex("7fffd2"), m.Color.hex("ff7fa8") };
    for (0..opt_crystals) |i| {
        // A scatter over the ground, kept away from the middle so the hero's area stays readable.
        const ang = rng.randf() * m.TAU;
        const rad = 3.0 + rng.randf() * 11.0;
        const base_y = 0.4 + rng.randf() * 2.2;
        const s = 0.07 + rng.randf() * 0.09;
        const col = palette[i % palette.len];
        _ = world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(@cos(ang) * rad, base_y, @sin(ang) * rad - 1), .scale = Vec3.v(s, s, s) },
            r3d.MeshRenderer{ .mesh = "props/crystal_cluster.glb", .cast_shadows = false },
            r3d.PointLight{ .color = col, .intensity = 1.2 + rng.randf() * 2.0, .range = 2.6 },
            Crystal{ .base_y = base_y, .phase = rng.randf() * m.TAU, .spin = 0.3 + rng.randf() * 0.8 },
        });
    }
}

fn init(_: *anyopaque) void {
    map.bind(.fwd, &.{ .{ .key = .W }, .{ .key = .UP }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
    map.bind(.back, &.{ .{ .key = .S }, .{ .key = .DOWN }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
    map.bind(.left, &.{ .{ .key = .A }, .{ .key = .LEFT }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.right, &.{ .{ .key = .D }, .{ .key = .RIGHT }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
    map.bind(.run, &.{ .{ .key = .R }, .{ .button = .a } });
    map.bind(.cam, &.{ .{ .key = .F }, .{ .button = .y } });
    map.bind(.debug, &.{.{ .key = .G }});
    map.bind(.mouse, &.{.{ .key = .TAB }});
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
    if (start_fp) setFirstPerson(true);
    if (!gfx.headless and !selftest) {
        // Mouse look needs the pointer; a screenshot run does not.
        if (shot_path == null) setMouse(true);
    }
}

fn setMouse(on: bool) void {
    mouse_captured = on;
    e.input.lockMouse(on);
}

fn setFirstPerson(on: bool) void {
    first_person = on;
    world.get(c3.Camera3D, fp_cam).?.enabled = on;
    if (world.get(r3d.MeshRenderer, hero)) |mr| mr.visible = !on;
}

fn shutdown(_: *anyopaque) void {
    r3d.render.shutdown();
}

fn camYaw() f32 {
    if (first_person) return world.get(c3.FirstPerson, fp_cam).?.yaw;
    return world.get(c3.ThirdPersonOrbit, orbit_cam).?.yaw;
}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    tick_count += 1;
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (map.justPressed(.cam)) setFirstPerson(!first_person);
    if (map.justPressed(.run)) running = !running;
    if (map.justPressed(.mouse) and !gfx.headless) setMouse(!mouse_captured);
    if (map.justPressed(.debug)) {
        const n = @typeInfo(r3d.render.Debug).@"enum".field_names.len;
        r3d.env.debug = @enumFromInt((@intFromEnum(r3d.env.debug) + 1) % n);
    }

    // The camera rigs take the mouse and the right stick.
    const look = c3.pollLook(dt);
    if (first_person) {
        world.get(c3.FirstPerson, fp_cam).?.look(.{ .x = look.x, .y = -look.y });
    } else {
        const orbit = world.get(c3.ThirdPersonOrbit, orbit_cam).?;
        orbit.look(look);
        orbit.zoom(-e.input.mouseScroll() * 0.4);
        if (opt_spin) orbit.yaw += dt * 0.35;
    }

    // Kinematic movement on the ground plane, relative to where the camera looks.
    const ix = map.axis(.left, .right);
    const iz = map.axis(.fwd, .back);
    const yaw = camYaw();
    const fwd = Vec3.v(-@sin(yaw), 0, -@cos(yaw));
    const right = Vec3.v(@cos(yaw), 0, -@sin(yaw));
    var dir = fwd.scale(-iz).add(right.scale(ix));
    const xf = world.get(tr.Transform3D, hero).?;
    const moving = dir.lengthSq() > 0.01;
    if (moving) {
        dir = dir.normalized();
        const speed: f32 = 2.6;
        xf.pos = xf.pos.add(dir.scale(speed * dt));
        xf.pos.x = std.math.clamp(xf.pos.x, -22, 22);
        xf.pos.z = std.math.clamp(xf.pos.z, -22, 22);
        const want = std.math.atan2(dir.x, dir.z);
        heading = m.lerpAngle(heading, want, @min(1.0, dt * 12.0));
        xf.rot = Quat.axisAngle(Vec3.up, heading);
    }
    const anim = world.get(r3d.Animator, hero).?;
    anim.play(if (moving or running) "Run-loop" else "Idle-loop", 0.2);

    // Crystals float.
    const t: f32 = @as(f32, @floatFromInt(tick_count)) / 60.0;
    var it = world.query(.{ *tr.Transform3D, Crystal }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(tr.Transform3D), ch.slice(Crystal)) |*x, cr| {
            x.pos.y = cr.base_y + @sin(t * 0.9 + cr.phase) * 0.18;
            x.rot = Quat.axisAngle(Vec3.up, t * cr.spin + cr.phase);
        }
    }
    world.update(dt);
    if (selftest) selfCheck();
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    frames += 1;
    const view = c3.viewForRender(&world, alpha);
    r3d.beginFrame(&world, view, alpha);
    if (prof.enabled) {
        const s = r3d.render.last_stats;
        prof.counter("r3d.draws", s.draws);
        prof.counter("r3d.instances", s.instances);
        prof.counter("r3d.visible", s.visible);
        prof.counter("r3d.lights", s.lights);
        prof.counter("r3d.shadow_draws", s.shadow_draws);
        prof.counter("r3d.cluster_overflow", s.cluster_overflow);
    }
    if (shot_path) |p| {
        if (frames == shot_frame) {
            gfx.requestScreenshot(p);
            const st = r3d.render.last_stats;
            std.debug.print("hero3d: shot: {d} entities, {d} visible, {d} draws ({d} instances), {d} shadow draws, {d} lights, {s} binning, overflow {d}\n", .{ st.entities, st.visible, st.draws, st.instances, st.shadow_draws, st.lights, if (st.cluster_gpu) "gpu" else "cpu", st.cluster_overflow });
        }
        if (frames == shot_frame + 8) e.app.requestQuit(0);
    }
}

/// Headless checks of the whole path: scene, animation, extraction. Exits non-zero on a failure.
fn selfCheck() void {
    const hero_anim = world.get(r3d.Animator, hero).?;
    if (tick_count == 90) {
        const mr = world.get(r3d.MeshRenderer, hero).?;
        if (mr.rt.asset == r3d.assets.invalid) fail("the hero's model was not loaded", .{});
        const a = r3d.assets.get(mr.rt.asset);
        if (a.model.meshes.len != 3 or a.model.skin == null or a.model.skin.?.joints.len != 45) fail("hero.glb is not what the art folder promises", .{});
        if (!std.mem.eql(u8, hero_anim.currentName(&a.model), "Idle-loop")) fail("the hero is not idling: '{s}'", .{hero_anim.currentName(&a.model)});
        const palette_moved = !std.mem.eql(u8, std.mem.asBytes(&hero_anim.palette[3]), std.mem.asBytes(&r3d.anim.Animator.identity_rows));
        if (!palette_moved) fail("the hero's pose never left the bind pose", .{});
        running = true;
    }
    if (tick_count == 120) {
        const mr = world.get(r3d.MeshRenderer, hero).?;
        const a = r3d.assets.get(mr.rt.asset);
        if (!std.mem.eql(u8, hero_anim.currentName(&a.model), "Run-loop")) fail("play(Run-loop) did not switch the clip", .{});
        const view = c3.current(&world);
        r3d.beginFrame(&world, view, 1);
        const s = r3d.render.stats;
        if (s.visible < 10) fail("only {d} entities visible", .{s.visible});
        if (s.lights < 20) fail("only {d} lights in view", .{s.lights});
        const sun = r3d.render.frame.sun orelse return fail("no sun", .{});
        if (sun.cascades != 4) fail("the sun has {d} cascades", .{sun.cascades});
        if (!self_failed) std.debug.print("hero3d: selftest ok ({d} entities, {d} visible, {d} lights)\n", .{ s.entities, s.visible, s.lights });
        e.app.requestQuit(if (self_failed) 1 else 0);
    }
}

fn argValue(args: []const [:0]const u8, name: []const u8) ?[:0]const u8 {
    for (args[1..]) |a| {
        if (a.len > name.len + 3 and std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a[2 + name.len] == '=') return a[3 + name.len ..];
    }
    return null;
}

fn argInt(args: []const [:0]const u8, name: []const u8, default: u32) u32 {
    const v = argValue(args, name) orelse return default;
    return std.fmt.parseInt(u32, v, 10) catch default;
}

fn argFloat(args: []const [:0]const u8, name: []const u8) ?f32 {
    const v = argValue(args, name) orelse return null;
    return std.fmt.parseFloat(f32, v) catch null;
}

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

const default_art = "/Users/talha/sandbox/sculta/poc_demo/godot/art";

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    e.sokol.time.setup();
    const headless = hasFlag(args, "headless");
    gfx.headless = headless;
    selftest = hasFlag(args, "selftest");
    e.fileio.setAssetRoot(argValue(args, "assets") orelse default_art);
    if (selftest and !e.fileio.assetExists("hero.glb")) {
        std.debug.print("hero3d: selftest skipped, no art folder (give --assets=<dir with hero.glb>)\n", .{});
        return;
    }
    opt_spin = hasFlag(args, "spin");
    opt_crystals = argInt(args, "crystals", 100);
    shot_path = argValue(args, "shot");
    shot_frame = argInt(args, "shot-frame", 60);
    scene_override = argValue(args, "scene");
    start_fp = if (argValue(args, "view")) |v| std.mem.eql(u8, v, "fp") else false;
    running = hasFlag(args, "run");
    if (argValue(args, "debug")) |d| r3d.env.debug = std.meta.stringToEnum(r3d.render.Debug, d) orelse .none;
    if (argValue(args, "cluster")) |cm| r3d.env.cluster_mode = std.meta.stringToEnum(r3d.render.ClusterMode, cm) orelse .auto;
    if (hasFlag(args, "no-shadows")) r3d.env.shadows = false;
    if (argInt(args, "texture-size", 0) != 0) r3d.assets.max_texture_size = argInt(args, "texture-size", 2048);
    var width: i32 = 1600;
    var height: i32 = 900;
    if (argValue(args, "res")) |r| {
        var it = std.mem.splitScalar(u8, r, 'x');
        width = std.fmt.parseInt(i32, it.next() orelse "1600", 10) catch 1600;
        height = std.fmt.parseInt(i32, it.next() orelse "900", 10) catch 900;
    }

    world = try ecs.World.init(e.fileio.alloc, .{ .threads = null });
    defer world.deinit();
    reg = scene.Registry.init(registry_types);
    prefabs = scene.Prefabs.init(e.fileio.alloc, &reg, scene.Source.none);
    defer prefabs.deinit();
    tr.install3D(&world);
    c3.install(&world);
    r3d.install(&world);
    loadScene();
    spawnCrystals();
    if (argFloat(args, "yaw")) |y| world.get(c3.ThirdPersonOrbit, orbit_cam).?.yaw = y;
    if (argFloat(args, "pitch")) |p| world.get(c3.ThirdPersonOrbit, orbit_cam).?.pitch = p;
    if (argFloat(args, "distance")) |d| world.get(c3.ThirdPersonOrbit, orbit_cam).?.distance = d;
    // Models load and the first view exists before anything is drawn. A windowed run has no GPU
    // yet at this point, so its models load on the first tick instead.
    if (headless) {
        world.update(0);
        c3.snap(&world);
    }

    var bench: ?e.app.Bench = null;
    if (argValue(args, "bench")) |out| bench = .{ .frames = argInt(args, "frames", 600), .warmup = argInt(args, "warmup", 120), .out_path = out };
    if (selftest and !headless) {
        std.debug.print("hero3d: --selftest needs --headless\n", .{});
        std.process.exit(2);
    }

    var dummy: u8 = 0;
    const code = e.app.run(.{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown }, .{
        .title = "hero3d",
        .app_name = "Hero3D",
        .audio = false,
        .headless = headless,
        .bench = bench,
        .lockstep = hasFlag(args, "lockstep"),
        .width = width,
        .height = height,
        .high_dpi = false,
        .vsync = !hasFlag(args, "no-vsync"),
        .render_graph = .{
            .name = "hero3d.zon",
            .embedded = @embedFile("hero3d.zon"),
            .materials = &.{
                .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
                .{ .name = "materials/pbr_skinned.material", .text = @embedFile("materials/pbr_skinned.material") },
                .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
            },
            .path = if (argValue(args, "graph")) |g| g else "src/examples/hero3d/hero3d.zon",
        },
    });
    std.process.exit(code);
}
