// zlinter-disable example_scene_source - backlog 135: the scene browser owns its worlds and builds their sources
const std = @import("std");
const e = @import("enginex");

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

var sheet_files = [_]scene.EmbeddedFile{
    .{ .path = "anim/walk.anim2d", .bytes = @embedFile("assets/anim/walk.anim2d") },
};
var sheet_source: scene.EmbeddedSource = .{ .files = &sheet_files };
var reg_storage: scene.Registry = undefined;
var reg_ready = false;
var current: ?*Loaded = null;
pub var which: Scene = .lit;

fn reg() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(scene.builtin_components);
        reg_ready = true;
    }
    return &reg_storage;
}

/// Replaces the world by the one `s` loads. Call it between frames.
pub fn setup(s: Scene) void {
    teardown();
    const gpa = e.fileio.alloc;
    const l = gpa.create(Loaded) catch @panic("oom");
    l.world = ecs.World.init(gpa, .{ .threads = 0 }) catch @panic("oom");
    l.prefabs = scene.Prefabs.init(gpa, reg(), sheet_source.source());
    e.anim.install(&l.world, .{ .registry = reg(), .source = sheet_source.source() });
    e.sprite2d.install(&l.world);
    var diag: scene.Diag = .{};
    l.result = scene.loadBytes(&l.world, &l.prefabs, @tagName(s), text(s), .{ .diag = &diag }) catch {
        e.log.err("sprite2d: {s}\n", .{diag.message()});
        @panic("sprite2d: a scene does not load");
    };
    e.transform.settle2D(&l.world);
    current = l;
    which = s;
}

fn teardown() void {
    const l = current orelse return;
    l.result.deinit();
    l.prefabs.deinit();
    l.world.deinit();
    e.fileio.alloc.destroy(l);
    current = null;
}

pub fn deinit() void {
    teardown();
}

pub fn tick(dt: f32) void {
    if (current) |l| l.world.update(dt);
}

pub fn spriteOf(id: u32) ?e.sprite2d.Sprite2D {
    const l = current orelse return null;
    const en = l.result.find(id) orelse return null;
    const sp = l.world.get(e.sprite2d.Sprite2D, en) orelse return null;
    return sp.*;
}

pub fn record() void {
    gfx.setView(m.v2(0, 0), 1);
    if (current) |l| e.mesh2d.draw(&l.world, gfx.layer("world"), gfx.tryLayer("normals", 0), gfx.tryLayer("speculars", 0), 1);
}
