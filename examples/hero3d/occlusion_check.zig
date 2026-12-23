//! Rendered check of occlusion culling (`--occlusion-check`, needs a window and a GPU). `checks/occlusion.scene` has a long
//! wall with props behind it, a prop that walks out from behind the wall's end, a second wall that slides away from in front
//! of three more props, and props behind the camera.
//!
//! One path is shot three times, a frame at a time: with culling off, off again, and on. The path:
//!   walk   the camera walks along the wall, so props come out past both of its ends
//!   turn   a fast turn on the spot, to the props behind and back
//!   cut    jumps to a place behind the wall, under the ground, against the wall, inside the wall and high above
//!   mover  a prop walks out from behind the wall's end, then 1.25 cm a frame across the place where it shows
//!   slide  a wall that hides three props slides away
//!
//! Every frame with culling on must equal the same frame with it off: in blocks of 16 x 16 pixels the average luma differs
//! by no more than `bound` levels. The second run with culling off bounds what the renderer does on its own. Draw counts must
//! drop where the wall hides props and must add up (drawn plus culled is what the run without culling draws).
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;

pub const scene_text: [:0]const u8 = @embedFile("checks/occlusion.scene");

const Pose = struct { pos: Vec3, yaw: f32 = 0, pitch: f32 = -0.05, mover: f32 = 0, slider: f32 = 7, name: []const u8 };

const walk_n = 48;
const turn_n = 14;
const cuts = [_]Pose{
    .{ .pos = Vec3.v(0, 2.5, -10), .yaw = std.math.pi, .name = "behind the wall, looking at its back" },
    .{ .pos = Vec3.v(3, -4, 10), .pitch = 0.5, .name = "under the ground" },
    .{ .pos = Vec3.v(0, 2, 1.3), .pitch = 0, .name = "against the wall" },
    .{ .pos = Vec3.v(0, 2, 0.2), .pitch = 0, .name = "inside the wall" },
    .{ .pos = Vec3.v(0, 45, 6), .pitch = -1.45, .name = "high above" },
    .{ .pos = Vec3.v(-10.5, 2.5, 3), .yaw = -0.5, .name = "at the wall's end, turned toward it" },
};
const cut_hold = 3;
const mover_n = 24;
const slide_n = 36;
const n_shots = walk_n + turn_n + cuts.len * cut_hold + mover_n + slide_n;

fn poseAt(i: usize) Pose {
    const home = Vec3.v(0, 2.5, 16);
    var k = i;
    if (k < walk_n) return .{ .pos = Vec3.v(-24 + @as(f32, @floatFromInt(k)), 2.5, 16), .name = "walk" };
    k -= walk_n;
    if (k < turn_n) {
        const j: f32 = @floatFromInt(@min(k, turn_n - 1 - k));
        return .{ .pos = home, .yaw = std.math.pi * j / 6.0, .name = "turn" };
    }
    k -= turn_n;
    if (k < cuts.len * cut_hold) return cuts[k / cut_hold];
    k -= cuts.len * cut_hold;
    if (k < mover_n) return .{ .pos = home, .mover = if (k == 0) 12 else 14.02 + 0.0125 * @as(f32, @floatFromInt(k - 1)), .slider = -40, .pitch = 0, .name = "mover" };
    k -= mover_n;
    return .{ .pos = home, .mover = 18, .slider = if (k == 0) 5 else 3.75 - 0.025 * @as(f32, @floatFromInt(k - 1)), .pitch = 0, .name = "slide" };
}

const Run = enum { off, off_again, on };
const runs = [_]Run{ .off, .off_again, .on };

/// Frames a run waits at its first place, and frames it shoots.
const settle = 6;
const per_run = settle + n_shots;
const total = runs.len * per_run;
const block = 16;
/// Levels of luma a block of a culled frame may differ from the same block of the frame without culling.
const bound: f32 = 0.1;

const Sample = struct { visible: u32 = 0, culled: u32 = 0, occluders: u32 = 0, tris: u32 = 0, draws: u32 = 0, instances: u32 = 0 };

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    pending: ?struct { run: usize, shot: usize } = null,
    /// The shot whose frame was built last step: its draw counts are complete in `last_stats` this step.
    counting: ?struct { run: usize, shot: usize } = null,
    samples: [runs.len][n_shots]Sample = @splat(@splat(.{})),

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 30 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (self.counting) |p| {
            self.samples[p.run][p.shot].draws = render3d.render.last_stats.draws;
            self.samples[p.run][p.shot].instances = render3d.render.last_stats.instances;
            self.counting = null;
        }
        if (self.pending) |p| {
            self.counting = .{ .run = p.run, .shot = p.shot };
            const st = render3d.render.stats;
            self.samples[p.run][p.shot] = .{ .visible = st.visible, .culled = st.occlusion_culled, .occluders = st.occluders, .tris = st.occluder_triangles };
            self.pending = null;
        }
        if (k + 1 < total) {
            const next = k + 1;
            const run = next / per_run;
            const j = next % per_run;
            if (j == 0) render3d.settings.occlusion_culling = runs[run] == .on;
            const shot: usize = if (j < settle) 0 else j - settle;
            place(sim, poseAt(shot));
            if (j >= settle) {
                var buf: [64]u8 = undefined;
                gfx.requestScreenshot(shotName(&buf, run, shot));
                self.pending = .{ .run = run, .shot = shot };
            }
        }
        if (k == total + 6) return self.evaluate();
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        render3d.settings.occlusion_culling = false;
        const alloc = e.fileio.alloc;
        var lum: [runs.len][n_shots][]f32 = undefined;
        var have: usize = 0;
        var grid: [2]usize = .{ 0, 0 };
        var ok = true;
        outer: for (0..runs.len) |r| for (0..n_shots) |s| {
            var buf: [64]u8 = undefined;
            const name = shotName(&buf, r, s);
            const img = gfx.readImageFile(name) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{name});
                ok = false;
                break :outer;
            };
            defer img.deinit();
            if (have == 0) grid = .{ img.w / block, img.h / block };
            if (img.w / block != grid[0] or img.h / block != grid[1]) {
                self.fail("{s} differs in size", .{name});
                ok = false;
                break :outer;
            }
            lum[r][s] = blockLuma(alloc, img, grid);
            have += 1;
        };
        defer for (0..have) |i| alloc.free(lum[i / n_shots][i % n_shots]);
        if (!ok) return 1;
        const nb = grid[0] * grid[1];

        // Frames against the same frames without culling, block by block.
        var worst_on: f32 = 0;
        var worst_on_at: usize = 0;
        var worst_rep: f32 = 0;
        var differing: usize = 0;
        for (0..n_shots) |s| {
            var d_on: f32 = 0;
            var d_rep: f32 = 0;
            for (0..nb) |b| {
                d_on = @max(d_on, @abs(lum[2][s][b] - lum[0][s][b]));
                d_rep = @max(d_rep, @abs(lum[1][s][b] - lum[0][s][b]));
            }
            if (d_on > worst_on) {
                worst_on = d_on;
                worst_on_at = s;
            }
            worst_rep = @max(worst_rep, d_rep);
            if (d_on > bound) {
                differing += 1;
                std.debug.print("hero3d: occlusion check: shot {d} ({s}): a block is off by {d:.2} levels\n", .{ s, poseAt(s).name, d_on });
            }
        }
        std.debug.print("hero3d: occlusion check: {d} shots of {d}x{d} blocks; with culling against without: worst block off by {d:.3} levels (shot {d}, {s}), bound {d:.2}; the run without culling against itself {d:.3}\n", .{ n_shots, grid[0], grid[1], worst_on, worst_on_at, poseAt(worst_on_at).name, bound, worst_rep });
        if (worst_rep > bound) self.fail("two runs without culling differ by {d:.3} levels: the check cannot tell", .{worst_rep});
        if (differing > 0) self.fail("{d} shots differ from the run without culling by more than {d:.2} levels (the worst by {d:.2}): an object that shows is missing", .{ differing, bound, worst_on });

        // What the engine says it drew.
        var most: u32 = 0;
        var phase_min: [5]u32 = @splat(std.math.maxInt(u32));
        var phase_max: [5]u32 = @splat(0);
        for (0..n_shots) |s| {
            const off = self.samples[0][s];
            const on = self.samples[2][s];
            if (self.samples[1][s].culled != 0 or off.culled != 0) self.fail("shot {d}: culling off culled {d} meshes", .{ s, off.culled });
            if (on.visible + on.culled != off.visible) self.fail("shot {d}: {d} drawn and {d} culled with culling, {d} drawn without", .{ s, on.visible, on.culled, off.visible });
            most = @max(most, on.culled);
            const ph: usize = if (s < walk_n) 0 else if (s < walk_n + turn_n) 1 else if (s < walk_n + turn_n + cuts.len * cut_hold) 2 else if (s < n_shots - slide_n) 3 else 4;
            phase_min[ph] = @min(phase_min[ph], on.culled);
            phase_max[ph] = @max(phase_max[ph], on.culled);
        }
        std.debug.print("hero3d: occlusion check: meshes culled per shot, least and most: walk {d} to {d}, turn {d} to {d}, cut {d} to {d}, mover {d} to {d}, slide {d} to {d}; {d} occluders, {d} triangles in the first shot\n", .{ phase_min[0], phase_max[0], phase_min[1], phase_max[1], phase_min[2], phase_max[2], phase_min[3], phase_max[3], phase_min[4], phase_max[4], self.samples[2][0].occluders, self.samples[2][0].tris });
        // Behind the wall most props are out of the draw list, and where nothing hides anything none are.
        const mid = self.samples[2][walk_n / 2];
        if (mid.culled < 15) self.fail("walking past the middle of the wall culls {d} meshes, want 15 or more", .{mid.culled});
        // A prop that walks out from behind the wall is culled until it shows.
        const m0 = self.samples[2][n_shots - slide_n - mover_n];
        const m1 = self.samples[2][n_shots - slide_n - 1];
        if (m0.culled <= m1.culled) self.fail("the prop walking out from behind the wall does not come back into the draw list ({d} culled at first, {d} after)", .{ m0.culled, m1.culled });
        // The wall that slides away uncovers props.
        const s0 = self.samples[2][n_shots - slide_n];
        const s1 = self.samples[2][n_shots - 1];
        if (s0.culled < s1.culled + 2) self.fail("the sliding wall uncovers {d} props, want 2 or more", .{s0.culled -| s1.culled});
        // The cuts to the wall's inside and to a place under the ground must not cull what they can see.
        const cut_first = walk_n + turn_n;
        const inside = self.samples[2][cut_first + 3 * cut_hold];
        const off_inside = self.samples[0][cut_first + 3 * cut_hold];
        if (inside.culled != 0) self.fail("inside the wall {d} meshes are culled ({d} drawn, {d} without culling): a wall seen from inside hides nothing", .{ inside.culled, inside.visible, off_inside.visible });
        const under = self.samples[2][cut_first + 1 * cut_hold];
        if (under.culled != 0) self.fail("under the ground {d} meshes are culled: a one-sided ground seen from below hides nothing", .{under.culled});
        // Behind the wall the draws go: against the wall nothing else is in view, and every mesh the wall hides is a draw less.
        const against = cut_first + 2 * cut_hold;
        const d_off = self.samples[0][against];
        const d_on = self.samples[2][against];
        const w_off = self.samples[0][walk_n / 2];
        const w_on = self.samples[2][walk_n / 2];
        std.debug.print("hero3d: occlusion check: draws and instances with culling against without: against the wall {d} and {d} against {d} and {d}; walking past its middle {d} and {d} against {d} and {d}\n", .{ d_on.draws, d_on.instances, d_off.draws, d_off.instances, w_on.draws, w_on.instances, w_off.draws, w_off.instances });
        if (d_on.draws + 5 > d_off.draws) self.fail("against the wall {d} draws with culling and {d} without: want at least 5 fewer", .{ d_on.draws, d_off.draws });
        if (d_on.instances + 15 > d_off.instances) self.fail("against the wall {d} instances with culling and {d} without: want at least 15 fewer", .{ d_on.instances, d_off.instances });
        for (0..n_shots) |s| if (self.samples[2][s].draws > self.samples[0][s].draws or self.samples[2][s].instances > self.samples[0][s].instances) {
            self.fail("shot {d}: culling draws more than no culling ({d} draws and {d} instances against {d} and {d})", .{ s, self.samples[2][s].draws, self.samples[2][s].instances, self.samples[0][s].draws, self.samples[0][s].instances });
            break;
        };
        if (!self.failed) std.debug.print("hero3d: occlusion check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

fn shotName(buf: *[64]u8, run: usize, shot: usize) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "zig-out/occlusion_{d}_{d:0>3}.png", .{ run, shot }, 0) catch unreachable;
}

fn blockLuma(alloc: std.mem.Allocator, img: gfx.Rgba, grid: [2]usize) []f32 {
    const out = alloc.alloc(f32, grid[0] * grid[1]) catch @panic("oom");
    for (0..grid[1]) |by| for (0..grid[0]) |bx| {
        var sum: f32 = 0;
        for (0..block) |y| for (0..block) |x| {
            const o = ((by * block + y) * img.w + bx * block + x) * 4;
            sum += 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
        };
        out[by * grid[0] + bx] = sum / (block * block);
    };
    return out;
}

fn place(sim: *game.Sim, p: Pose) void {
    if (game.byName(&sim.world, "check camera")) |ent| if (sim.world.get(e.transform.Transform3D, ent)) |t| {
        t.pos = p.pos;
        t.rot = Quat.fromEuler(p.pitch, p.yaw, 0);
    };
    if (game.byName(&sim.world, "mover")) |ent| if (sim.world.get(e.transform.Transform3D, ent)) |t| {
        t.pos = Vec3.v(p.mover, 0, -3);
    };
    if (game.byName(&sim.world, "slider")) |ent| if (sim.world.get(e.transform.Transform3D, ent)) |t| {
        t.pos = Vec3.v(p.slider, 0, 8);
    };
}

/// `--occlusion-wall=<n>`: a wall in front of an n x n field of the heavy props of the example, for timing. The camera is in
/// front of the wall; with `--occlusion-culling` the field is not drawn.
pub fn spawnWall(world: *e.ecs.World, n: u32) void {
    const tr = e.transform;
    const spacing: f32 = 6;
    const half = @as(f32, @floatFromInt(n)) * 0.5;
    const meshes = [_][]const u8{ "props/boulder_moss.glb", "props/pillar_broken.glb", "props/crystal_cluster.glb", "props/root_tree.glb" };
    var seed: u32 = 12345;
    for (0..n) |iz| for (0..n) |ix| {
        seed = seed *% 1664525 +% 1013904223;
        const pick = (seed >> 16) % meshes.len;
        const yaw = @as(f32, @floatFromInt((seed >> 8) & 255)) / 255.0 * 6.2831853;
        const x = (@as(f32, @floatFromInt(ix)) - half) * spacing;
        const z = -10 - @as(f32, @floatFromInt(iz)) * spacing;
        _ = world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(x, 0, z), .rot = Quat.axisAngle(Vec3.up, yaw) },
            render3d.Mesh3D{ .mesh = meshes[pick] },
        });
    };
    const width = @as(f32, @floatFromInt(n)) * spacing * 0.8;
    _ = world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 0, -2), .scale = Vec3.v(width, 16, 2) },
        render3d.Mesh3D{ .mesh = "builtin:cube" },
    });
    _ = world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 2.5, 12), .rot = Quat.fromEuler(-0.05, 0, 0) },
        e.camera3d.Camera3D{ .fov_deg = 60, .far = 400, .priority = 10 },
    });
}
