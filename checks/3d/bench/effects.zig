const bench = @import("bench.zig");
const common = @import("../common.zig");
const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;
const render3d = e.render3d;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;

pub const ssr = struct {
    pub const Check = bench.Staged(.ssr, struct {
        pub fn tune(run: []const u8, world: *ecs.World) void {
            const env = bench.environment(world) orelse return;
            if (bench.is(run, "half")) env.ssr_half_resolution = true;
            if (std.mem.startsWith(u8, run, "steps")) env.ssr_max_steps = std.fmt.parseInt(u32, run["steps".len..], 10) catch env.ssr_max_steps;
        }
    });
};

pub const ssil = struct {
    pub const Check = bench.Staged(.ssil, struct {
        pub fn tune(run: []const u8, world: *ecs.World) void {
            const env = bench.environment(world) orelse return;
            if (bench.is(run, "half")) env.ssil_half_resolution = true;
        }
    });
};

pub const glow = struct {
    pub const Check = bench.Staged(.glow, struct {});
};

pub const particles = struct {
    pub const Check = bench.Staged(.particles, struct {});
};

pub const fsr2 = struct {
    pub const Check = struct {
        pub fn ready(_: *Check, world: *e.ecs.World) void {
            const gx = e.gfx.Gfx.of(world).?;
            const h = gx.graphHost() orelse return;
            _ = h.setRenderScale(0.5);
            common.setPass(.{ .gfx = gx, .name = "fsr2", .on = true });
        }
    };
};

pub const volfog = struct {
    pub const Check = bench.Staged(.volumetric_fog, struct {});

    pub fn prepare(ctx: *e.app.Ctx, run: []const u8) void {
        if (bench.is(run, "grid96")) ctx.gfx.r3d.settings.volfog_grid = .{ .w = 96, .h = 54, .d = 48 };
        if (bench.is(run, "grid240")) ctx.gfx.r3d.settings.volfog_grid = .{ .w = 240, .h = 135, .d = 96 };
    }
};

pub const dof = struct {
    pub const Check = bench.Staged(.dof, struct {
        pub fn tune(run: []const u8, world: *ecs.World) void {
            if (bench.is(run, "cameraoff")) return;
            var d: e.camera3d.DepthOfField = .{ .far = true, .far_distance = 8, .far_transition = 12, .amount = 0.12 };
            if (bench.is(run, "very_low")) d.quality = .very_low;
            if (bench.is(run, "medium") or bench.is(run, "circle")) d.quality = .medium;
            if (bench.is(run, "high")) d.quality = .high;
            if (bench.is(run, "circle")) d.shape = .circle;
            var it = world.query(.{*e.camera3d.Camera3D}).chunks();
            while (it.next()) |ch| for (ch.slice(e.camera3d.Camera3D)) |*cam| {
                cam.dof = d;
            };
        }
    });
};

pub const exposure = struct {
    pub const Check = bench.Staged(.exposure, struct {
        pub fn tune(run: []const u8, world: *ecs.World) void {
            var it = world.query(.{*e.camera3d.Camera3D}).chunks();
            while (it.next()) |ch| for (ch.slice(e.camera3d.Camera3D)) |*cam| {
                cam.exposure.auto = !bench.is(run, "cameraoff");
            };
        }
    });
};

pub const sdfgi = struct {
    pub const Check = bench.Staged(.sdfgi, struct {
        pub const State = struct { light: ?ecs.Entity = null };

        pub fn tune(state: *State, run: []const u8, world: *ecs.World) void {
            state.light = null;
            if (bench.is(run, "moving")) state.light = world.spawn(.{
                tr.Transform3D{ .pos = Vec3.v(3, 1.2, -3) },
                render3d.PointLight3D{ .intensity = 40, .range = 6, .cast_shadows = false },
            });
        }

        pub fn frame(state: *State, run: []const u8, world: *ecs.World, frames: u32) void {
            if (state.light) |ent| {
                const t = @as(f32, @floatFromInt(frames)) * 0.05;
                world.get(tr.Transform3D, ent).?.pos = Vec3.v(3.0 * @cos(t), 1.2, -3.0 + 2.0 * @sin(t));
            }
            if (std.mem.endsWith(u8, run, "teleport") and frames == 40) {
                const orbit = world.get(e.camera3d.CameraSwingArm3D, common.byName(world, "orbit camera").?).?;
                orbit.position_lag = .{ .exp_per_second = 1.0e6 };
                orbit.yaw = 0;
                orbit.pitch = 0;
                orbit.length = 3.6;
                if (common.byName(world, "focus")) |ent| world.get(tr.Transform3D, ent).?.pos = Vec3.v(300.07, 0.43, 298.11);
            }
        }
    });
};
