// zlinter-disable example_embed_file - backlog 135: the scene browser and its check load rigs and scenes from the binary
// zlinter-disable example_scene_source - backlog 135: the scene browser owns its worlds and builds their sources
const e = @import("enginex");
const std = @import("std");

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

const files = [_]scene.EmbeddedFile{
    .{ .path = "rig/hero.skel2d", .bytes = @embedFile("assets/rig/hero.skel2d") },
    .{ .path = "rig/hero.clips2d", .bytes = @embedFile("assets/rig/hero.clips2d") },
    .{ .path = "rig/hero.animgraph", .bytes = @embedFile("assets/rig/hero.animgraph") },
    .{ .path = "rig/plate.skel2d", .bytes = @embedFile("assets/rig/plate.skel2d") },
    .{ .path = "rig/plate.clips2d", .bytes = @embedFile("assets/rig/plate.clips2d") },
};

const Loaded = struct {
    world: ecs.World,
    prefabs: scene.Prefabs,
    result: scene.LoadResult,
};

const Scenes = @This();

source: scene.EmbeddedSource = .{ .files = &files },
disk: scene.DiskSource = .{ .root = "" },
disk_first: scene.LayeredSource = undefined,
project: scene.DiskSource = .{ .root = e.fileio.project_dir },
project_first: scene.LayeredSource = undefined,
edited: scene.LayeredSource = .{ .first = scene.Source.none, .second = scene.Source.none },
reg: scene.Registry,
current: ?*Loaded = null,
plain: ?*ecs.World = null,
link: *ecs.RunLink,
which: Scene = .hero,
ticks: u32 = 0,
hero: ecs.Entity = ecs.Entity.null_entity,
speed: f32 = 0,
wave: f32 = 0,
seam_up: [4][3]u32 = undefined,
seam_lo: [4][3]u32 = undefined,
seam_world: [4][3]Vec2 = undefined,
seams_found: bool = true,

pub const seam_names = [_][]const u8{ "leg_l", "leg_r", "arm_l", "arm_r" };

pub fn init(o: struct { link: *ecs.RunLink }) Scenes {
    return .{ .reg = scene.Registry.init(scene.builtin_components), .link = o.link };
}

fn worldPtr(sc: *Scenes) *ecs.World {
    return if (sc.current) |l| &l.world else sc.plain.?;
}

fn teardown(sc: *Scenes) void {
    if (sc.current) |l| {
        l.result.deinit();
        l.prefabs.deinit();
        l.world.deinit();
        e.fileio.alloc.destroy(l);
        sc.current = null;
    }
    if (sc.plain) |w| {
        w.deinit();
        e.fileio.alloc.destroy(w);
        sc.plain = null;
    }
}

pub fn deinit(sc: *Scenes) void {
    sc.teardown();
}

pub fn setSpeed(sc: *Scenes, s: f32) void {
    sc.speed = s;
}

pub fn setWave(sc: *Scenes, s: f32) void {
    sc.wave = s;
}

fn plateScene(sc: *Scenes, s: Scene) void {
    const gpa = e.fileio.alloc;
    const w = gpa.create(ecs.World) catch @panic("oom");
    w.* = ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = sc.link }) catch @panic("oom");
    anim.install(w, .{ .registry = &sc.reg, .source = sc.source.source() });
    skel2d.install(w, .{ .source = sc.source.source() });
    sc.plain = w;
    _ = w.spawn(.{e.lights2d.CanvasModulate{ .color = Color.rgb(ambient, ambient, ambient) }});
    _ = w.spawn(.{ tr.Transform2D{ .pos = plate_light }, tr.GlobalTransform2D{ .pos = plate_light }, e.lights2d.PointLight2D{ .range = plate_range, .height = plate_height } });
    const flip: Vec2 = if (s == .plate_mirror) v2(-1, 1) else v2(1, 1);
    sc.hero = w.spawn(.{
        tr.Transform2D{ .scale = flip },
        tr.GlobalTransform2D{ .scale = flip },
        skel2d.Skeleton2D{
            .rig = "rig/plate.skel2d",
            .clips = "rig/plate.clips2d",
            .art = "art/plate.png",
            .normal_art = if (s == .plate_ref) "art/plate_r.png" else "art/plate_l.png",
            .clip = if (s == .plate_turned) "half_turn" else "still",
        },
    });
}

fn findSeams(sc: *Scenes, l: *const skel2d.Loaded) void {
    for (seam_names, 0..) |n, i| {
        var up: ?skel2d.PartRange = null;
        var lo: ?skel2d.PartRange = null;
        for (l.rig.parts) |p| {
            var buf: [32]u8 = undefined;
            if (std.mem.eql(u8, p.name, std.mem.print(&buf, "{s}_up", .{n}) catch "")) up = p;
            if (std.mem.eql(u8, p.name, std.mem.print(&buf, "{s}_lo", .{n}) catch "")) lo = p;
        }
        for (0..3) |c| {
            sc.seam_up[i][c] = up.?.vertex_first + up.?.vertex_count - 3 + @as(u32, @intCast(c));
            sc.seam_lo[i][c] = lo.?.vertex_first + @as(u32, @intCast(c));
        }
    }
}

pub fn setup(sc: *Scenes, s: Scene) void {
    sc.teardown();
    sc.which = s;
    sc.ticks = 0;
    sc.speed = 0;
    sc.wave = 0;
    switch (s) {
        .hero, .still, .seam, .mixed => {
            const gpa = e.fileio.alloc;
            const l = gpa.create(Loaded) catch @panic("oom");
            l.world = ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = sc.link }) catch @panic("oom");
            l.prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &sc.reg, .source = sc.source.source(), .keep_unknown = false });
            anim.install(&l.world, .{ .registry = &sc.reg, .source = sc.source.source() });
            skel2d.install(&l.world, .{ .source = sc.source.source() });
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
            sc.current = l;
            sc.hero = l.result.find(3).?;
            const sk = l.world.get(skel2d.Skeleton2D, sc.hero).?;
            if (s == .still) {
                l.world.remove(sc.hero, anim.AnimGraph);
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
        .plate_rest, .plate_turned, .plate_ref, .plate_mirror => sc.plateScene(s),
    }
    const w = sc.worldPtr();
    tr.settle2D(w);
    const as = w.resource(skel2d.Assets).?;
    const sk = w.get(skel2d.Skeleton2D, sc.hero).?;
    const l = as.load(sk.rig, sk.clips) catch @panic("skel2d: the rig does not load");
    if (s == .hero or s == .still or s == .seam) sc.findSeams(l);
    sc.seams_found = true;
}

pub const scene_path = "scenes/hero.scene";

pub fn reload(sc: *Scenes, bytes: [:0]const u8) void {
    sc.teardown();
    sc.which = .hero;
    sc.ticks = 0;
    sc.speed = 0;
    sc.wave = 0;
    const gpa = e.fileio.alloc;
    const l = gpa.create(Loaded) catch @panic("oom");
    l.world = ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = sc.link }) catch @panic("oom");
    sc.disk = .{ .root = sc.link.assets.?.files.root() };
    sc.disk_first = .{ .first = sc.disk.source(), .second = sc.source.source() };
    const edited = sc.disk_first.source();
    sc.project_first = .{ .first = sc.project.source(), .second = sc.source.source() };
    sc.edited.second = sc.project_first.source();
    l.prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &sc.reg, .source = sc.edited.source(), .keep_unknown = true });
    anim.install(&l.world, .{ .registry = &sc.reg, .source = edited, .root = .assets });
    skel2d.install(&l.world, .{ .source = edited, .root = .assets });
    var diag: scene.Diag = .{};
    l.result = scene.loadBytes(&l.world, &l.prefabs, scene_path, bytes, .{ .diag = &diag }) catch {
        e.log.err("skel2d: {s}\n", .{diag.message()});
        @panic("skel2d: the scene does not load");
    };
    sc.current = l;
    sc.hero = l.result.find(3) orelse ecs.Entity.null_entity;
    sc.seams_found = false;
    if (sc.heroSkeleton()) |sk| {
        if (l.world.resource(skel2d.Assets).?.load(sk.rig, sk.clips)) |loaded| {
            if (std.mem.eql(u8, sk.rig, "rig/hero.skel2d")) {
                sc.findSeams(loaded);
                sc.seams_found = true;
            }
        } else |err| e.log.err("skel2d: cannot load {s}: {s}\n", .{ sk.rig, @errorName(err) });
    }
}

pub fn refs(sc: *const Scenes) e.editor.SceneRefs {
    return .{ .prefabs = &sc.current.?.prefabs, .loaded = &sc.current.?.result };
}

fn heroSkeleton(sc: *Scenes) ?*skel2d.Skeleton2D {
    if (sc.hero.isNull() or !sc.worldPtr().isAlive(sc.hero)) return null;
    return sc.worldPtr().get(skel2d.Skeleton2D, sc.hero);
}

fn applyParams(sc: *Scenes) void {
    if (sc.heroSkeleton() == null) return;
    const g = sc.worldPtr().get(anim.AnimGraph, sc.hero) orelse return;
    const c = g.rt.compiled orelse return;
    if (c.param("speed")) |h| g.setFloat(h, sc.speed);
    if (c.param("wave")) |h| g.setFloat(h, sc.wave);
}

pub fn tick(sc: *Scenes, dt: f32) void {
    if (sc.current == null and sc.plain == null) return;
    sc.applyParams();
    sc.worldPtr().update(dt);
    sc.ticks += 1;
}

pub fn heroWorld(sc: *Scenes) *ecs.World {
    return sc.worldPtr();
}

pub fn heroEntity(sc: *const Scenes) ecs.Entity {
    return sc.hero;
}

fn heroTransform(sc: *Scenes) gfx.Xform {
    const g = sc.worldPtr().get(tr.GlobalTransform2D, sc.hero).?;
    return gfx.Xform.make(g.pos, g.rot, g.scale);
}

fn recordSeams(sc: *Scenes, alpha: f32) void {
    if (sc.which != .hero and sc.which != .still and sc.which != .seam) return;
    if (!sc.seams_found or sc.heroSkeleton() == null) return;
    var d = (skel2d.deform(e.fileio.alloc, sc.worldPtr(), sc.hero, alpha) catch return) orelse return;
    defer d.deinit(e.fileio.alloc);
    const xf = sc.heroTransform();
    for (0..4) |i| for (0..3) |c| {
        sc.seam_world[i][c] = xf.apply(d.vertices[sc.seam_up[i][c]].pos);
    };
}

pub fn record(sc: *Scenes, gx: *gfx.Gfx, alpha: f32) void {
    gx.setView(v2(0, 0), 1);
    const w = gx.layer("world");
    w.lit = sc.which != .seam;
    w.light_layers = 0;
    w.z = -1000;
    switch (sc.which) {
        .hero, .still => w.rect(Rect.r(-800, -450, 1600, 900), Color.rgb(0.5, 0.5, 0.5)),
        .seam => w.rect(Rect.r(-800, -450, 1600, 900), background),
        .mixed, .plate_rest, .plate_turned, .plate_ref, .plate_mirror => {},
    }
    w.z = 0;
    sc.recordSeams(alpha);
    w.lit = false;
}
