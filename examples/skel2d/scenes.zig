// zlinter-disable example_embed_file - backlog 135: the scene browser and its check load rigs and scenes from the binary
// zlinter-disable example_scene_source - backlog 135: the scene browser owns its worlds and builds their sources
const std = @import("std");
const e = @import("enginex");

const gfx = e.gfx;
const ecs = e.ecs;
const scene = e.scene;
const tr = e.transform;
const skel2d = e.skel2d;
const anim = e.anim;
const m = e.math;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;

pub const Scene = enum { hero, still, seam, mixed, plate_rest, plate_turned, plate_ref, plate_mirror };

pub const plate_light = v2(260, -40);
pub const plate_height: f32 = 150;
pub const plate_range: f32 = 800;
pub const plate_gray: f32 = 0.6;
pub const ambient: f32 = 0.2;
pub const hero_scale: f32 = 3;
pub const background = Color.rgb(0, 1, 0);

var files = [_]scene.EmbeddedFile{
    .{ .path = "rig/hero.skel2d", .bytes = @embedFile("assets/rig/hero.skel2d") },
    .{ .path = "rig/hero.clips2d", .bytes = @embedFile("assets/rig/hero.clips2d") },
    .{ .path = "rig/hero.animgraph", .bytes = @embedFile("assets/rig/hero.animgraph") },
    .{ .path = "rig/plate.skel2d", .bytes = @embedFile("assets/rig/plate.skel2d") },
    .{ .path = "rig/plate.clips2d", .bytes = @embedFile("assets/rig/plate.clips2d") },
};
var source: scene.EmbeddedSource = .{ .files = &files };
var disk: scene.DiskSource = .{ .root = "" };
var disk_first: scene.LayeredSource = undefined;
var project: scene.DiskSource = .{ .root = e.fileio.project_dir };
var project_first: scene.LayeredSource = undefined;
var reg_storage: scene.Registry = undefined;
var reg_ready = false;

fn reg() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(scene.builtin_components);
        reg_ready = true;
    }
    return &reg_storage;
}

const Loaded = struct {
    world: ecs.World,
    prefabs: scene.Prefabs,
    result: scene.LoadResult,
};

var current: ?*Loaded = null;
var plain: ?*ecs.World = null;
pub var which: Scene = .hero;
pub var ticks: u32 = 0;
var hero: ecs.Entity = ecs.Entity.null_entity;
var speed: f32 = 0;
var wave: f32 = 0;

pub const seam_names = [_][]const u8{ "leg_l", "leg_r", "arm_l", "arm_r" };
pub var seam_up: [4][3]u32 = undefined;
pub var seam_lo: [4][3]u32 = undefined;
pub var seam_world: [4][3]Vec2 = undefined;

fn worldPtr() *ecs.World {
    return if (current) |l| &l.world else plain.?;
}

fn teardown() void {
    if (current) |l| {
        l.result.deinit();
        l.prefabs.deinit();
        l.world.deinit();
        e.fileio.alloc.destroy(l);
        current = null;
    }
    if (plain) |w| {
        w.deinit();
        e.fileio.alloc.destroy(w);
        plain = null;
    }
}

pub fn deinit() void {
    teardown();
}

pub fn setSpeed(s: f32) void {
    speed = s;
}

pub fn setWave(s: f32) void {
    wave = s;
}

fn plateScene(s: Scene) void {
    const gpa = e.fileio.alloc;
    const w = gpa.create(ecs.World) catch @panic("oom");
    w.* = ecs.World.init(gpa, .{ .threads = 0 }) catch @panic("oom");
    anim.install(w, .{ .registry = reg(), .source = source.source() });
    skel2d.install(w, .{ .source = source.source() });
    plain = w;
    _ = w.spawn(.{e.lights2d.CanvasModulate{ .color = Color.rgb(ambient, ambient, ambient) }});
    _ = w.spawn(.{ tr.Transform2D{ .pos = plate_light }, tr.GlobalTransform2D{ .pos = plate_light }, e.lights2d.PointLight2D{ .range = plate_range, .height = plate_height } });
    const sc: Vec2 = if (s == .plate_mirror) v2(-1, 1) else v2(1, 1);
    hero = w.spawn(.{
        tr.Transform2D{ .scale = sc },
        tr.GlobalTransform2D{ .scale = sc },
        skel2d.Skeleton2D{
            .rig = "rig/plate.skel2d",
            .clips = "rig/plate.clips2d",
            .art = "art/plate.png",
            .normal_art = if (s == .plate_ref) "art/plate_r.png" else "art/plate_l.png",
            .clip = if (s == .plate_turned) "half_turn" else "still",
        },
    });
}

fn findSeams(l: *const skel2d.Loaded) void {
    for (seam_names, 0..) |n, i| {
        var up: ?skel2d.PartRange = null;
        var lo: ?skel2d.PartRange = null;
        for (l.rig.parts) |p| {
            var buf: [32]u8 = undefined;
            if (std.mem.eql(u8, p.name, std.fmt.bufPrint(&buf, "{s}_up", .{n}) catch "")) up = p;
            if (std.mem.eql(u8, p.name, std.fmt.bufPrint(&buf, "{s}_lo", .{n}) catch "")) lo = p;
        }
        for (0..3) |c| {
            seam_up[i][c] = up.?.vertex_first + up.?.vertex_count - 3 + @as(u32, @intCast(c));
            seam_lo[i][c] = lo.?.vertex_first + @as(u32, @intCast(c));
        }
    }
}

pub fn setup(s: Scene) void {
    teardown();
    which = s;
    ticks = 0;
    speed = 0;
    wave = 0;
    switch (s) {
        .hero, .still, .seam, .mixed => {
            const gpa = e.fileio.alloc;
            const l = gpa.create(Loaded) catch @panic("oom");
            l.world = ecs.World.init(gpa, .{ .threads = 0 }) catch @panic("oom");
            l.prefabs = scene.Prefabs.init(gpa, reg(), source.source());
            anim.install(&l.world, .{ .registry = reg(), .source = source.source() });
            skel2d.install(&l.world, .{ .source = source.source() });
            if (s == .mixed) {
                e.sprite2d.install(&l.world);
                e.particles2d.install(&l.world);
            }
            var diag: scene.Diag = .{};
            const text = if (s == .mixed) @embedFile("scenes/mixed.scene") else @embedFile("scenes/hero.scene");
            l.result = scene.loadBytes(&l.world, &l.prefabs, "hero.scene", text, .{ .diag = &diag }) catch {
                e.log.err("skel2d: {s}\n", .{diag.message()});
                @panic("skel2d: the scene does not load");
            };
            current = l;
            hero = l.result.find(3).?;
            const sk = l.world.get(skel2d.Skeleton2D, hero).?;
            if (s == .still) {
                l.world.remove(hero, anim.AnimGraph);
                sk.clip = "idle";
                sk.time = 0.5;
                sk.playing = false;
            }
            if (s == .seam) {
                sk.normal_art = "";
                sk.lit = false;
                l.world.get(e.lights2d.CanvasModulate, l.result.find(1).?).?.color = .white;
            }
        },
        else => plateScene(s),
    }
    const w = worldPtr();
    tr.settle2D(w);
    const as = w.resource(skel2d.Assets).?;
    const sk = w.get(skel2d.Skeleton2D, hero).?;
    const l = as.load(sk.rig, sk.clips) catch @panic("skel2d: the rig does not load");
    if (s == .hero or s == .still or s == .seam) findSeams(l);
    seams_found = true;
}

pub const scene_path = "scenes/hero.scene";

pub fn reload(bytes: [:0]const u8) void {
    teardown();
    which = .hero;
    ticks = 0;
    speed = 0;
    wave = 0;
    const gpa = e.fileio.alloc;
    const l = gpa.create(Loaded) catch @panic("oom");
    l.world = ecs.World.init(gpa, .{ .threads = 0 }) catch @panic("oom");
    disk = .{ .root = e.fileio.assetRoot() };
    disk_first = .{ .first = disk.source(), .second = source.source() };
    const edited = disk_first.source();
    project_first = .{ .first = project.source(), .second = source.source() };
    l.prefabs = scene.Prefabs.init(gpa, reg(), project_first.source());
    anim.install(&l.world, .{ .registry = reg(), .source = edited, .root = .assets });
    skel2d.install(&l.world, .{ .source = edited, .root = .assets });
    var diag: scene.Diag = .{};
    l.result = scene.loadBytes(&l.world, &l.prefabs, scene_path, bytes, .{ .diag = &diag }) catch {
        e.log.err("skel2d: {s}\n", .{diag.message()});
        @panic("skel2d: the scene does not load");
    };
    current = l;
    hero = l.result.find(3) orelse ecs.Entity.null_entity;
    tr.settle2D(&l.world);
    seams_found = false;
    if (heroSkeleton()) |sk| {
        if (l.world.resource(skel2d.Assets).?.load(sk.rig, sk.clips)) |loaded| {
            if (std.mem.eql(u8, sk.rig, "rig/hero.skel2d")) {
                findSeams(loaded);
                seams_found = true;
            }
        } else |_| {}
    }
}

pub fn refs() e.editor.SceneRefs {
    return .{ .prefabs = &current.?.prefabs, .loaded = &current.?.result };
}

var seams_found = true;

fn heroSkeleton() ?*skel2d.Skeleton2D {
    if (hero.isNull() or !worldPtr().isAlive(hero)) return null;
    return worldPtr().get(skel2d.Skeleton2D, hero);
}

fn applyParams() void {
    if (heroSkeleton() == null) return;
    const g = worldPtr().get(anim.AnimGraph, hero) orelse return;
    const c = g.rt.compiled orelse return;
    if (c.param("speed")) |h| g.setFloat(h, speed);
    if (c.param("wave")) |h| g.setFloat(h, wave);
}

pub fn tick(dt: f32) void {
    if (current == null and plain == null) return;
    applyParams();
    worldPtr().update(dt);
    ticks += 1;
}

pub fn heroWorld() *ecs.World {
    return worldPtr();
}

pub fn heroEntity() ecs.Entity {
    return hero;
}

fn heroTransform() gfx.Xform {
    const g = worldPtr().get(tr.GlobalTransform2D, hero).?;
    return gfx.Xform.make(g.pos, g.rot, g.scale);
}

fn recordSeams(alpha: f32) void {
    if (which != .hero and which != .still and which != .seam) return;
    if (!seams_found or heroSkeleton() == null) return;
    var d = (skel2d.deform(e.fileio.alloc, worldPtr(), hero, alpha) catch return) orelse return;
    defer d.deinit(e.fileio.alloc);
    const xf = heroTransform();
    for (0..4) |i| for (0..3) |c| {
        seam_world[i][c] = xf.apply(d.vertices[seam_up[i][c]].pos);
    };
}

pub fn record(alpha: f32) void {
    gfx.setView(v2(0, 0), 1);
    const w = gfx.layer("world");
    w.lit = which != .seam;
    w.light_layers = 0;
    w.z = -1000;
    switch (which) {
        .hero, .still => w.rect(Rect.r(-800, -450, 1600, 900), Color.rgb(0.5, 0.5, 0.5)),
        .seam => w.rect(Rect.r(-800, -450, 1600, 900), background),
        else => {},
    }
    w.z = 0;
    recordSeams(alpha);
    w.lit = false;
}
