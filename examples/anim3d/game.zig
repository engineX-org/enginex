//! The anim3d game: one character on a flat ground, moved by hand and animated by an animation graph.
//! The world is the scene `scenes/main.scene`. Everything a game author does with a graph is here: load the
//! graph, resolve the parameter names to handles once, set them every tick from the character's motion,
//! read the weights and events back.
const std = @import("std");
const e = @import("enginex");

const ecs = e.ecs;
const m = e.math;
const r3d = e.r3d;
const tr = e.transform;
const anim = e.anim;
const graph = anim.graph;
const scene = e.scene;
const input = e.input;
const c3 = r3d.camera3d;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;

pub const graph_path = "anim/character.animgraph";
pub const scene_name = "scenes/main.scene";
pub const embedded_scene: [:0]const u8 = @embedFile("scenes/main.scene");

pub const Act = enum {
    kb_fwd,
    kb_back,
    kb_left,
    kb_right,
    st_fwd,
    st_back,
    st_left,
    st_right,
    run,
    jump,
    gesture,
    talk,
    cam_left,
    cam_right,
    cam_up,
    cam_down,
    lock_mouse,
    quit,
};

pub const Device = enum { none, keyboard, gamepad };

pub const human_idle_clip = "Idle_Loop";
pub const human_talk_clip = "Talk_Loop";

pub const walk_speed: f32 = 1.0;
pub const run_speed: f32 = 5.4;
const accel: f32 = 10;
const turn_rate: f32 = 12;
const jump_speed: f32 = 5.5;
const gravity: f32 = 11;
const gesture_time: f32 = 2.0;
const gesture_fade: f32 = 0.1;
const ground_half: f32 = 22;
const stick_deadzone: f32 = 0.12;

/// What the player asks for this tick.
pub const Controls = struct {
    /// Movement in world space. Its length is the share of `run_speed` to walk at: half a stick tilt
    /// walks, a full one runs.
    move: Vec3 = .{},
    jump: bool = false,
    gesture: bool = false,
};

/// The speed of a tilt of the stick or of the keys from 0 to 1: half a tilt is `walk_speed`, a full one `run_speed`.
pub fn tiltSpeed(tilt: f32) f32 {
    const t = std.math.clamp(tilt, 0, 1);
    if (t <= 0.5) return t * 2 * walk_speed;
    return walk_speed + (t - 0.5) * 2 * (run_speed - walk_speed);
}

pub const Walker = struct {
    pub const scene_dims = .@"3d";
    heading: f32 = std.math.pi,
    speed: f32 = 0,
    target: f32 = 0,
    y: f32 = 0,
    vy: f32 = 0,
    gesture_left: f32 = 0,
};

const Handles = struct {
    speed: graph.ParamHandle,
    jump: graph.ParamHandle,
    upper: graph.ParamHandle,
    grounded: graph.ParamHandle,
};

fn headingOf(d: Vec3) f32 {
    return m.det.atan2(d.x, d.z);
}

fn forwardOf(heading: f32) Vec3 {
    return .{ .x = m.det.sin(heading), .z = m.det.cos(heading) };
}

fn approach(cur: f32, target: f32, step: f32) f32 {
    if (cur < target) return @min(cur + step, target);
    return @max(cur - step, target);
}

/// World direction for stick input `(x, fwd)` seen from a camera with `yaw`.
pub fn moveFrom(yaw: f32, x: f32, fwd: f32) Vec3 {
    const f = Vec3.v(-m.det.sin(yaw), 0, -m.det.cos(yaw));
    const r = Vec3.v(m.det.cos(yaw), 0, -m.det.sin(yaw));
    var d = f.scale(fwd).add(r.scale(x));
    const l = d.length();
    if (l > 1) d = d.scale(1 / l);
    return d;
}

fn walkerSystem(w: *ecs.World) void {
    const ctl = w.resource(Controls).?.*;
    const h = w.resource(Handles).?.*;
    const dt = w.dt;
    var it = w.query(.{ *Walker, *tr.Transform3D, *graph.AnimGraph }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Walker), ch.slice(tr.Transform3D), ch.slice(graph.AnimGraph)) |*wk, *t, *g| {
            const len = ctl.move.length();
            wk.target = @min(len, 1) * run_speed;
            wk.speed = approach(wk.speed, wk.target, accel * dt);
            if (len > 0.05) wk.heading = m.lerpAngle(wk.heading, headingOf(ctl.move), @min(1, dt * turn_rate));
            const step = forwardOf(wk.heading).scale(wk.speed * dt);
            t.pos.x = std.math.clamp(t.pos.x + step.x, -ground_half, ground_half);
            t.pos.z = std.math.clamp(t.pos.z + step.z, -ground_half, ground_half);

            const grounded = wk.y <= 0 and wk.vy <= 0;
            if (ctl.jump and grounded) {
                wk.vy = jump_speed;
                g.trigger(h.jump);
            }
            wk.vy -= gravity * dt;
            wk.y = @max(0, wk.y + wk.vy * dt);
            if (wk.y == 0) wk.vy = 0;
            t.pos.y = wk.y;
            t.rot = Quat.axisAngle(Vec3.up, wk.heading);

            if (ctl.gesture and wk.gesture_left <= 0) wk.gesture_left = gesture_time;
            var upper: f32 = 0;
            if (wk.gesture_left > 0) {
                wk.gesture_left -= dt;
                const elapsed = gesture_time - wk.gesture_left;
                upper = std.math.clamp(@min(elapsed, wk.gesture_left) / gesture_fade, 0, 1);
            }
            g.setFloat(h.speed, wk.speed);
            g.setBool(h.grounded, wk.y == 0);
            g.setFloat(h.upper, upper);
        }
    }
}

const anim_files = [_]scene.EmbeddedFile{
    .{ .path = graph_path, .bytes = @embedFile("anim/character.animgraph") },
    .{ .path = "anim/idle_only.animgraph", .bytes = @embedFile("anim/idle_only.animgraph") },
};
const anim_embedded: scene.EmbeddedSource = .{ .files = &anim_files };

pub const scene_types = r3d.components.scene_components ++ anim.components ++ .{Walker};

var registry: scene.Registry = undefined;
var registry_ready = false;

fn sharedRegistry() *scene.Registry {
    if (!registry_ready) {
        registry = scene.Registry.init(scene_types);
        registry_ready = true;
    }
    return &registry;
}

pub const Game = struct {
    gpa: std.mem.Allocator,
    world: ecs.World,
    prefabs: scene.Prefabs,
    disk: scene.DiskSource,
    layered: scene.LayeredSource,
    loaded: scene.LoadResult,
    hero: ecs.Entity,
    cam: ecs.Entity,
    human: ecs.Entity = ecs.Entity.null_entity,
    talking: bool = true,
    map: input.ActionMap(Act) = .{},
    ctl: Controls = .{},
    device: Device = .none,
    stick: m.Vec2 = .{},
    gestures: u32 = 0,
    mouse_locked: bool = false,

    /// Heap allocated: the world points into itself. The world is `scene_text`, or the embedded scene.
    /// A scene the editor edited may lack the character or the camera: `playable` says so.
    pub fn create(gpa: std.mem.Allocator, workers: ?u32, scene_text: ?[:0]const u8) !*Game {
        const g = try gpa.create(Game);
        errdefer gpa.destroy(g);
        g.gpa = gpa;
        g.world = try ecs.World.init(gpa, .{ .threads = workers });
        errdefer g.world.deinit();
        g.disk = .{ .root = e.fileio.project_dir };
        g.layered = .{ .first = g.disk.source(), .second = anim_embedded.source() };
        g.map = .{};
        g.ctl = .{};
        g.device = .none;
        g.stick = .{};
        g.gestures = 0;
        g.mouse_locked = false;
        g.prefabs = scene.Prefabs.init(gpa, sharedRegistry(), g.layered.source());
        errdefer g.prefabs.deinit();
        const w = &g.world;
        tr.install3D(w);
        c3.install(w);
        w.addSystem(.update, walkerSystem);
        r3d.install(w);
        anim.install(w, .{ .registry = sharedRegistry(), .source = g.layered.source() });
        w.insertResource(Controls{});
        const asset = try w.resource(anim.Anim).?.loadGraph(graph_path);
        w.insertResource(Handles{ .speed = asset.param("speed").?, .jump = asset.param("jump").?, .upper = asset.param("upper").?, .grounded = asset.param("grounded").? });

        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(w, &g.prefabs, scene_name, scene_text orelse embedded_scene, .{ .diag = &diag }) catch |err| {
            std.debug.print("anim3d: cannot load the scene:\n{s}\n", .{diag.message()});
            return err;
        };
        g.hero = byName(w, "character") orelse ecs.Entity.null_entity;
        g.cam = byName(w, "camera") orelse ecs.Entity.null_entity;
        g.human = byName(w, "human") orelse ecs.Entity.null_entity;
        g.talking = true;
        g.bindInput();
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.loaded.deinit();
        g.prefabs.deinit();
        g.world.deinit();
        g.gpa.destroy(g);
    }

    /// The scene has the character and the camera, so the game can run.
    pub fn playable(g: *const Game) bool {
        return !g.hero.isNull() and !g.cam.isNull();
    }

    fn bindInput(g: *Game) void {
        const map = &g.map;
        map.bind(.kb_fwd, &.{ .{ .key = .W }, .{ .key = .UP } });
        map.bind(.kb_back, &.{ .{ .key = .S }, .{ .key = .DOWN } });
        map.bind(.kb_left, &.{ .{ .key = .A }, .{ .key = .LEFT } });
        map.bind(.kb_right, &.{ .{ .key = .D }, .{ .key = .RIGHT } });
        map.bind(.st_fwd, &.{.{ .axis = .{ .axis = .left_y, .dir = -1 } }});
        map.bind(.st_back, &.{.{ .axis = .{ .axis = .left_y, .dir = 1 } }});
        map.bind(.st_left, &.{.{ .axis = .{ .axis = .left_x, .dir = -1 } }});
        map.bind(.st_right, &.{.{ .axis = .{ .axis = .left_x, .dir = 1 } }});
        for ([_]Act{ .st_fwd, .st_back, .st_left, .st_right }) |a| map.setDeadzone(a, stick_deadzone);
        map.bind(.run, &.{ .{ .key = .LEFT_SHIFT }, .{ .key = .RIGHT_SHIFT }, .{ .axis = .{ .axis = .rt, .dir = 1 } }, .{ .button = .b } });
        map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
        map.bind(.gesture, &.{ .{ .key = .F }, .{ .button = .x }, .{ .button = .y } });
        map.bind(.talk, &.{ .{ .key = .T }, .{ .button = .lb } });
        map.bind(.cam_left, &.{ .{ .key = .Q }, .{ .axis = .{ .axis = .right_x, .dir = -1 } } });
        map.bind(.cam_right, &.{ .{ .key = .E }, .{ .axis = .{ .axis = .right_x, .dir = 1 } } });
        map.bind(.cam_up, &.{.{ .axis = .{ .axis = .right_y, .dir = -1 } }});
        map.bind(.cam_down, &.{.{ .axis = .{ .axis = .right_y, .dir = 1 } }});
        for ([_]Act{ .cam_left, .cam_right, .cam_up, .cam_down }) |a| map.setDeadzone(a, 0.15);
        map.bind(.lock_mouse, &.{.{ .key = .TAB }});
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    fn byName(w: *ecs.World, name: []const u8) ?ecs.Entity {
        var it = w.query(.{scene.Name}).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
        }
        return null;
    }

    pub fn setTalking(g: *Game, on: bool) void {
        g.talking = on;
        if (g.human.isNull()) return;
        const an = g.world.get(r3d.Animator, g.human) orelse return;
        an.playLoop(if (on) human_talk_clip else human_idle_clip, 0.3);
    }

    pub fn orbit(g: *Game) *c3.ThirdPersonOrbit {
        return g.world.get(c3.ThirdPersonOrbit, g.cam).?;
    }

    pub fn walker(g: *Game) *Walker {
        return g.world.get(Walker, g.hero).?;
    }

    pub fn animGraph(g: *Game) *graph.AnimGraph {
        return g.world.get(graph.AnimGraph, g.hero).?;
    }

    pub fn compiled(g: *Game) *const graph.Compiled {
        return g.world.resource(anim.Anim).?.loadGraph(graph_path) catch unreachable;
    }

    fn readControls(g: *Game, dt: f32) void {
        const map = &g.map;
        map.update();
        const run = map.pressed(.run);
        const key = m.v2(map.axis(.kb_left, .kb_right), map.axis(.kb_back, .kb_fwd));
        g.stick = m.v2(map.axis(.st_left, .st_right), map.axis(.st_back, .st_fwd));
        const stick_len = @sqrt(g.stick.x * g.stick.x + g.stick.y * g.stick.y);
        if (key.x != 0 or key.y != 0) g.device = .keyboard;
        if (stick_len > 0) g.device = .gamepad;

        var x = key.x * (if (run) @as(f32, 1) else 0.5);
        var fwd = key.y * (if (run) @as(f32, 1) else 0.5);
        if (stick_len > 0) {
            const stick_scale: f32 = if (run) 1 / stick_len else 1;
            x += g.stick.x * stick_scale;
            fwd += g.stick.y * stick_scale;
        }
        const len = @sqrt(x * x + fwd * fwd);
        if (len > 1) {
            x /= len;
            fwd /= len;
        }
        var move = moveFrom(g.orbit().yaw, x, fwd);
        const tilt = move.length();
        if (tilt > 0) move = move.scale(tiltSpeed(tilt) / run_speed / tilt);
        var ctl: Controls = .{ .move = move };
        ctl.jump = map.justPressed(.jump);
        ctl.gesture = map.justPressed(.gesture);
        if (map.justPressed(.talk)) g.setTalking(!g.talking);
        if (ctl.jump or ctl.gesture) g.device = if (input.keyJustPressed(.SPACE) or input.keyJustPressed(.F)) .keyboard else .gamepad;
        g.ctl = ctl;
        g.world.resource(Controls).?.* = ctl;

        var look = m.v2(map.axis(.cam_left, .cam_right) * 2.2 * dt, map.axis(.cam_up, .cam_down) * 1.6 * dt);
        if (g.mouse_locked) look = look.add(input.mouseDelta().scale(0.0025));
        g.orbit().look(look);
    }

    /// One tick. `scripted` replaces what the controls ask for (a demo or a test).
    pub fn tick(g: *Game, dt: f32, scripted: ?Controls) void {
        g.readControls(dt);
        if (scripted) |ctl| {
            g.ctl = ctl;
            g.world.resource(Controls).?.* = ctl;
        }
        g.world.update(dt);
        for (g.world.resource(anim.AnimEvents).?.all()) |ev| {
            if (ev.kind == .graph_event and std.mem.eql(u8, ev.name, "gesture")) g.gestures += 1;
        }
    }

    pub fn statePath(g: *Game, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        g.animGraph().statePath(g.compiled(), &w) catch {};
        return w.buffered();
    }

    pub fn clipWeight(g: *Game, id: u32) f32 {
        const c = g.compiled();
        return g.animGraph().view.leaf[c.leafOfClip(id).?];
    }
};

pub const clip_idle = 1;
pub const clip_walk = 2;
pub const clip_run = 3;
pub const clip_jump_start = 6;
pub const clip_jump_air = 8;
pub const clip_jump_land = 10;
pub const clip_gesture = 14;

/// The text the editor saves for `bytes`, a scene of this example: it saves the world of the game, with
/// the animation graph loaded.
pub fn canonical(gpa: std.mem.Allocator, bytes: [:0]const u8) ![]u8 {
    const g = try Game.create(gpa, 0, bytes);
    defer g.destroy();
    var diag: scene.Diag = .{};
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try scene.save(&g.world, &g.prefabs, &out.writer, .{ .diag = &diag });
    return out.toOwnedSlice();
}

/// `--scene-fmt=<file>`: rewrites a scene of this example in canonical form.
pub fn format(gpa: std.mem.Allocator, path: []const u8) !void {
    var z_path_buf: [512]u8 = undefined;
    const zp = try std.fmt.bufPrintSentinel(&z_path_buf, "{s}", .{path}, 0);
    const text0 = e.fileio.readFile(zp) orelse return error.FileNotFound;
    defer e.fileio.alloc.free(text0);
    const bytes = try scene.loader_dupeZ(gpa, text0);
    defer gpa.free(bytes);
    const out = try canonical(gpa, bytes);
    defer gpa.free(out);
    if (!e.fileio.writeFile(zp, out)) return error.WriteFailed;
}
