// zlinter-disable example_scene_source - backlog 135: the scene browser owns its worlds and builds their sources
const e = @import("enginex");
const std = @import("std");

const gfx = e.gfx;
const ecs = e.ecs;
const scene = e.scene;
const m = e.math;

pub const Scene = enum { lit, lit_flat, regions, regions_lit, order, shadow, anim, anim_lit, turned_lit, specular, specular_moved, overlap_lit, specular_mesh };

pub fn text(s: Scene) [:0]const u8 {
    return switch (s) {
        inline else => |t| @embedFile("scenes/" ++ @tagName(t) ++ ".scene"),
    };
}

const Loaded = struct {
    world: ecs.World,
    prefabs: scene.Prefabs,
    result: scene.LoadResult,
};

const sheet_files = [_]scene.EmbeddedFile{
    .{ .path = "anim/walk.anim2d", .bytes = @embedFile("assets/anim/walk.anim2d") },
};

const Scenes = @This();

sheet_source: scene.EmbeddedSource,
project: scene.DiskSource = .{ .root = e.fileio.project_dir },
project_first: scene.LayeredSource = undefined,
edited: scene.LayeredSource = .{ .first = scene.Source.none, .second = scene.Source.none },
reg: scene.Registry,
current: ?*Loaded,
link: *ecs.RunLink,

pub fn init(o: struct { link: *ecs.RunLink }) Scenes {
    return .{
        .sheet_source = .{ .files = &sheet_files },
        .reg = scene.Registry.init(scene.builtin_components),
        .current = null,
        .link = o.link,
    };
}

/// Replaces the world by the one `s` loads. Call it between frames.
pub fn setup(sc: *Scenes, s: Scene) void {
    sc.build(.{ .name = @tagName(s), .text = text(s), .prefabs = sc.sheet_source.source() });
}

pub const editor_scene = "scenes/placed.scene";

/// Replaces the world by the one the scene text `bytes` loads; the editor calls it to rebuild. Prefab
/// files are looked up in the files the editor serves (`edited.first`), then the project folder, then
/// the embedded sheets. Call it between frames.
pub fn reload(sc: *Scenes, bytes: [:0]const u8) void {
    sc.project_first = .{ .first = sc.project.source(), .second = sc.sheet_source.source() };
    sc.edited.second = sc.project_first.source();
    sc.build(.{ .name = editor_scene, .text = bytes, .prefabs = sc.edited.source() });
}

fn build(sc: *Scenes, o: struct { name: []const u8, text: [:0]const u8, prefabs: scene.Source }) void {
    sc.teardown();
    const gpa = e.fileio.alloc;
    const l = gpa.create(Loaded) catch @panic("oom");
    l.world = ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = sc.link }) catch @panic("oom");
    l.prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &sc.reg, .source = o.prefabs });
    e.anim.install(&l.world, .{ .registry = &sc.reg, .source = sc.sheet_source.source() });
    e.sprite2d.install(&l.world);
    var diag: scene.Diag = .{};
    l.result = scene.loadBytes(&l.world, &l.prefabs, o.name, o.text, .{ .diag = &diag }) catch {
        e.log.err("sprite2d: {s}\n", .{diag.message()});
        @panic("sprite2d: a scene does not load");
    };
    sc.current = l;
}

pub fn world(sc: *Scenes) *ecs.World {
    return &sc.current.?.world;
}

pub fn refs(sc: *const Scenes) e.editor.SceneRefs {
    return .{ .prefabs = &sc.current.?.prefabs, .loaded = &sc.current.?.result };
}

fn teardown(sc: *Scenes) void {
    const l = sc.current orelse return;
    l.result.deinit();
    l.prefabs.deinit();
    l.world.deinit();
    e.fileio.alloc.destroy(l);
    sc.current = null;
}

pub fn deinit(sc: *Scenes) void {
    sc.teardown();
}

pub fn tick(sc: *Scenes, dt: f32) void {
    if (sc.current) |l| l.world.update(dt);
}

pub fn spriteOf(sc: *const Scenes, id: u32) ?e.sprite2d.Sprite2D {
    const l = sc.current orelse return null;
    const en = l.result.find(id) orelse return null;
    const sp = l.world.get(e.sprite2d.Sprite2D, en) orelse return null;
    return sp.*;
}

pub fn record(sc: *const Scenes, gx: *gfx.Gfx) void {
    gx.setView(m.v2(0, 0), 1);
    if (sc.current) |l| e.mesh2d.draw(.{ .world = &l.world, .assets = sc.link.assets.?, .cv = gx.layer("world"), .normals = gx.tryLayer("normals", 0), .speculars = gx.tryLayer("speculars", 0), .alpha = 1 });
}
