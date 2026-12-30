const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;

const Host = struct {
    pub fn install(ctx: *e.app.Ctx) !void {
        const w = ctx.world;
        e.transform.install3D(w);
        e.camera3d.install(w);
        e.render3d.install(w);
        e.anim.install(w, .{ .registry = ctx.registry, .source = ctx.source });
    }

    pub fn sceneName(_: *e.app.Ctx) ?[]const u8 {
        return "scenes/animtest.scene";
    }
};

const options: e.app.Options = .{ .name = "anim-test", .audio = false };

pub const Options = struct {
    workers: ?u32 = 0,
    scene_text: ?[:0]const u8 = null,
};

/// A plain world with the camera, the render and the animation systems and a camera entity, run headless by the
/// runner's test harness.
pub const Sim = struct {
    h: e.app.Harness(Host),
    world: *ecs.World,
    prefabs: *e.scene.Prefabs,

    pub fn create(gpa: std.mem.Allocator, o: Options) !*Sim {
        const s = try gpa.create(Sim);
        errdefer gpa.destroy(s);
        s.h = try e.app.Harness(Host).initWorkers(gpa, options, o.workers);
        errdefer s.h.deinit();
        if (o.scene_text) |text| s.h.reload(text);
        s.world = s.h.ctx.world;
        s.prefabs = s.h.ctx.prefabs;
        return s;
    }

    pub fn destroy(s: *Sim, gpa: std.mem.Allocator) void {
        s.h.deinit();
        gpa.destroy(s);
    }

    pub fn tick(s: *Sim, _: f32) void {
        s.h.tick(1);
    }
};
