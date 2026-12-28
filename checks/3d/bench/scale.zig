const bench = @import("bench.zig");
const common = @import("../common.zig");
const crowd = @import("crowd.zig");
const e = @import("enginex");
const field = @import("field.zig");
const std = @import("std");
const sw = @import("../geometry/streaming_world.zig");

const ecs = e.ecs;
const render3d = e.render3d;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;

const Runs = struct {
    run: []const u8 = "",

    pub fn start(self: *Runs, run: []const u8, _: ?[]const u8) void {
        self.run = run;
    }
};

pub const distance = struct {
    pub const Check = struct {
        base: Runs = .{},

        pub fn start(self: *Check, run: []const u8, shots: ?[]const u8) void {
            self.base.start(run, shots);
        }

        pub fn ready(self: *Check, world: *ecs.World) void {
            const limited = bench.is(self.base.run, "limited");
            field.spawnField(world, .{ .n = 60, .draw_end = if (limited) 80 else 0, .fade = if (limited) 10 else 0, .shadow = if (limited) 40 else 0 });
        }
    };
};

pub const lod = struct {
    pub const Check = struct {
        base: Runs = .{},

        pub fn start(self: *Check, run: []const u8, shots: ?[]const u8) void {
            self.base.start(run, shots);
        }

        pub fn ready(self: *Check, world: *ecs.World) void {
            e.Assets.of(world).?.models.lod.enabled = bench.is(self.base.run, "on");
            field.spawnField(world, .{ .n = 60 });
        }
    };
};

pub const occlusion = struct {
    pub fn prepare(ctx: *e.app.Ctx, run: []const u8) void {
        ctx.gfx.r3d.settings.occlusion_culling = std.mem.startsWith(u8, run, "culled");
        ctx.gfx.r3d.settings.shadows = !std.mem.endsWith(u8, run, "noshadows");
    }

    pub const Check = struct {
        base: Runs = .{},

        pub fn start(self: *Check, run: []const u8, shots: ?[]const u8) void {
            self.base.start(run, shots);
        }

        pub fn ready(_: *Check, world: *ecs.World) void {
            field.spawnWall(world, 40);
        }

        pub fn step(_: *Check, world: *ecs.World, frames: u32, _: u32) ?u8 {
            if (frames != 300) return null;
            const st = e.gfx.Gfx.of(world).?.r3d.stats;
            e.log.debug("checks3d: occlusion: {d} meshes in view, {d} kept out by occlusion culling, {d} draws\n", .{ st.visible, st.occlusion_culled, st.draws });
            return null;
        }
    };
};

pub const skin = struct {
    pub const Check = struct {
        pub fn ready(_: *Check, world: *ecs.World) void {
            crowd.spawnCrowd(world, 200);
        }
    };
};

pub const decal = struct {
    pub const Check = struct {
        n: u32 = 0,

        pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
            if (bench.is(run, "ten")) self.n = 10;
            if (bench.is(run, "hundred")) self.n = 100;
        }

        pub fn ready(self: *Check, world: *ecs.World) void {
            const cols: u32 = @max(1, @as(u32, @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(@max(self.n, 1))) * 1.6)))));
            const rows: u32 = (self.n + cols - 1) / cols;
            for (0..self.n) |i| {
                const r: u32 = @intCast(i / cols);
                const c: u32 = @intCast(i % cols);
                const fx = (@as(f32, @floatFromInt(c)) + 0.5) / @as(f32, @floatFromInt(cols)) - 0.5;
                const fz = (@as(f32, @floatFromInt(r)) + 0.5) / @as(f32, @floatFromInt(rows)) - 0.5;
                _ = world.spawn(.{
                    tr.Transform3D{ .pos = Vec3.v(fx * 16, 0.05, 1.5 + fz * 8), .rot = Quat.axisAngle(Vec3.up, @as(f32, @floatFromInt(i)) * 0.7) },
                    render3d.Decal{ .size = Vec3.v(1.6, 1, 1.6), .texture_albedo = "decals/target.png", .texture_normal = "decals/target_n.png", .texture_orm = "decals/target_orm.png" },
                });
            }
        }
    };
};

pub const streaming = struct {
    pub const Check = struct {
        base: Runs = .{},
        ticks: u32 = 0,

        pub fn start(self: *Check, run: []const u8, shots: ?[]const u8) void {
            self.base.start(run, shots);
        }

        pub fn ready(self: *Check, world: *ecs.World) void {
            if (bench.is(self.base.run, "streaming")) e.Assets.of(world).?.streaming.settings = sw.settings(sw.default_budget_mb);
            var props: sw.Props = .{};
            sw.populate(world, &props);
        }

        pub fn tick(self: *Check, world: *ecs.World, _: u32, _: f32) void {
            self.ticks += 1;
            if (common.byName(world, "focus")) |ent| world.get(tr.Transform3D, ent).?.pos = Vec3.v(0, 1.6, sw.demoFocusZ(self.ticks));
        }

        pub fn step(_: *Check, world: *ecs.World, frames: u32, _: u32) ?u8 {
            if (frames % 120 != 0) return null;
            const st = e.Assets.of(world).?.streaming.stats;
            e.log.debug("checks3d: streaming: {d} models loaded ({d:.1} MB), {d} in flight, {d} loads, {d} unloads, {d} texture upgrades, main thread {d:.2} ms (longest {d:.2})\n", .{ st.loaded, @as(f64, @floatFromInt(st.resident_bytes)) / 1048576.0, st.in_flight, st.loads, st.unloads, st.upgrades, st.update_ms, st.update_ms_max });
            return null;
        }
    };
};
