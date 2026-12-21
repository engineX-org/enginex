const std = @import("std");
const e = @import("enginex");

const gfx = e.gfx;
const ecs = e.ecs;
const scene = e.scene;
const m = e.math;

pub const Scene = enum { lit, lit_flat, regions, regions_lit, order, shadow };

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

var empty_source: scene.EmbeddedSource = .{ .files = &.{} };
var reg_storage: scene.Registry = undefined;
var reg_ready = false;
var current: ?*Loaded = null;
pub var which: Scene = .lit;

fn reg() *const scene.Registry {
    if (!reg_ready) {
        reg_storage = scene.Registry.init(.{e.transform.Transform2D} ++ e.sprite2d.components);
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
    l.prefabs = scene.Prefabs.init(gpa, reg(), empty_source.source());
    var diag: scene.Diag = .{};
    l.result = scene.loadBytes(&l.world, &l.prefabs, @tagName(s), text(s), .{ .diag = &diag }) catch {
        std.debug.print("sprite2d: {s}\n", .{diag.message()});
        @panic("sprite2d: a scene does not load");
    };
    e.transform.settle(&l.world);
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

pub fn record(alpha: f32) void {
    gfx.setView(m.v2(0, 0), 1);
    if (current) |l| e.sprite2d.draw(&l.world, alpha);
}
