//! Rendered check of the draw distance and the shadow distance (`--distance-check`, needs a window and a GPU), on the
//! graph of `hero3d_aa.zon`. `checks/distance.scene` has a lit cube (the draw distance) and a pillar (the shadow
//! distance) on a wide ground. The camera backs away from both through the fade band, one frame at a time, and every
//! frame is saved.
//!
//! Each run is a series of frames along the same path, with the cube and the pillar set differently:
//!   ref     no limits
//!   hidden  the cube not drawn, the pillar casting no shadow
//!   fade    a range that ends at `limit` with a fade of `margin` metres, and a shadow distance the same
//!   cut     the same limits without a fade
//! Each is rendered without temporal antialiasing; ref, hidden and fade again with it.
//!
//! Frames are compared in blocks of 16 x 16 pixels. A block of the fade run must be the mix of the same block of ref and
//! hidden at the weight the fade has at that distance (the check works the weight out from the camera, not from the
//! engine), and from one frame to the next a block must not change by more than the weight's own step. The cut run
//! shows the pop a fade is there to avoid.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");
const taa_check = @import("taa_check.zig");

const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

pub const scene_text: [:0]const u8 = @embedFile("checks/distance.scene");

/// Where the cube and the pillar are (their bounds' centres), and the limits the fade and cut runs give them.
const cube_at = Vec3.v(-6, 2.5, 0);
const pillar_at = Vec3.v(7, 3.5, 0);
const limit: f32 = 40;
const margin: f32 = 10;

const Kind = enum { ref, hidden, fade, cut };
const Run = struct { kind: Kind, taa: bool };
const runs = [_]Run{
    .{ .kind = .ref, .taa = false },
    .{ .kind = .hidden, .taa = false },
    .{ .kind = .fade, .taa = false },
    .{ .kind = .cut, .taa = false },
    .{ .kind = .ref, .taa = true },
    .{ .kind = .hidden, .taa = true },
    .{ .kind = .fade, .taa = true },
};
const ref_off = 0;
const hidden_off = 1;
const fade_off = 2;
const cut_off = 3;
const ref_on = 4;
const hidden_on = 5;
const fade_on = 6;

/// Frames a run waits at its first place (for the temporal pass to settle), and frames it shoots.
const settle = 8;
const shots = 30;
const per_run = settle + shots;
const total = runs.len * per_run;
const start_z: f32 = 26;
const step_z: f32 = 0.6;

const block = 16;

const Sample = struct {
    cam: Vec3 = Vec3.v(0, 0, 0),
    visible: u32 = 0,
    range_culled: u32 = 0,
    faded: u32 = 0,
    shadow_culled: u32 = 0,
};

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The shot asked for in the last step: run and shot index.
    pending: ?struct { run: usize, shot: usize } = null,
    samples: [runs.len][shots]Sample = @splat(@splat(.{})),

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 30 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (self.pending) |p| {
            const st = render3d.render.stats;
            self.samples[p.run][p.shot] = .{ .cam = render3d.render.frame.view.pos, .visible = st.visible, .range_culled = st.range_culled, .faded = st.faded, .shadow_culled = st.shadow_culled };
            self.pending = null;
        }
        if (k + 1 < total) {
            const next = k + 1;
            const run = next / per_run;
            const j = next % per_run;
            if (j == 0) configure(sim, runs[run]);
            const z = if (j < settle) start_z else start_z + @as(f32, @floatFromInt(j - settle)) * step_z;
            placeCamera(sim, z);
            if (j >= settle) {
                var buf: [64]u8 = undefined;
                const name = shotName(&buf, run, j - settle);
                gfx.requestScreenshot(name);
                self.pending = .{ .run = run, .shot = j - settle };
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
        const alloc = e.fileio.alloc;
        var lum: [runs.len][shots][]f32 = undefined;
        var have: usize = 0;
        var grid: [2]usize = .{ 0, 0 };
        var ok = true;
        outer: for (0..runs.len) |r| for (0..shots) |s| {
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
        defer for (0..have) |i| alloc.free(lum[i / shots][i % shots]);
        if (!ok) return 1;
        const nb = grid[0] * grid[1];

        // The weights the fade gives the cube and the pillar in every shot, from where the camera was.
        var wd: [shots]f32 = undefined;
        var ws: [shots]f32 = undefined;
        var cd: [shots]f32 = undefined;
        for (0..shots) |s| {
            const cam = self.samples[fade_off][s].cam;
            wd[s] = std.math.clamp((limit - cam.sub(cube_at).length()) / margin, 0, 1);
            ws[s] = std.math.clamp((limit - cam.sub(pillar_at).length()) / margin, 0, 1);
            cd[s] = if (cam.sub(cube_at).length() < limit) 1 else 0;
        }
        // Every run of a group must have been shot from the same places.
        for ([_]usize{ hidden_off, cut_off, ref_on, hidden_on, fade_on }) |r| for (0..shots) |s| {
            const d = self.samples[r][s].cam.sub(self.samples[fade_off][s].cam).length();
            if (d > 1e-3) {
                self.fail("run {d} shot {d}: the camera is {d:.4} m from where the fade run had it", .{ r, s, d });
                return 1;
            }
        };
        const wmin = std.mem.min(f32, &wd);
        const smin = std.mem.min(f32, &ws);
        std.debug.print("hero3d: distance check: {d} shots a run, the camera from z {d:.1} to {d:.1}, cube weight {d:.2} to {d:.2}, pillar shadow weight {d:.2} to {d:.2}\n", .{ shots, start_z, start_z + step_z * (shots - 1), wd[0], wd[shots - 1], ws[0], ws[shots - 1] });
        if (wd[0] < 0.99 or wmin > 0.01 or ws[0] < 0.99 or smin > 0.01) self.fail("the camera path does not cross both fades", .{});

        // What the engine says it drew.
        for (0..shots) |s| {
            const f = self.samples[fade_off][s];
            const r = self.samples[ref_off][s];
            const want_culled: u32 = if (wd[s] <= 0) 1 else 0;
            if (f.range_culled != want_culled or r.range_culled != 0) self.fail("shot {d}: {d} meshes past their range, want {d} (ref {d})", .{ s, f.range_culled, want_culled, r.range_culled });
            if (f.visible + want_culled != r.visible) self.fail("shot {d}: {d} meshes drawn with the range, {d} without, want {d} fewer", .{ s, f.visible, r.visible, want_culled });
            const want_faded: u32 = if (wd[s] > 0 and wd[s] < 1) 1 else 0;
            if (f.faded != want_faded) self.fail("shot {d}: {d} meshes fading, want {d}", .{ s, f.faded, want_faded });
            const want_shadow: u32 = if (ws[s] <= 0) 1 else 0;
            if (f.shadow_culled != want_shadow) self.fail("shot {d}: {d} shadows dropped, want {d}", .{ s, f.shadow_culled, want_shadow });
            const c = self.samples[cut_off][s];
            if (c.range_culled != 1 - @as(u32, @intFromFloat(cd[s]))) self.fail("shot {d}: cut run has {d} meshes past their range", .{ s, c.range_culled });
            if (c.faded != 0) self.fail("shot {d}: cut run fades {d} meshes", .{ s, c.faded });
        }

        // Contrast of the two fades, in levels, per block: how much the cube and the shadow change the block.
        const contrast = alloc.alloc(f32, shots * nb) catch return 1;
        defer alloc.free(contrast);
        var cube_contrast: f32 = 0;
        var shadow_contrast: f32 = 0;
        for (0..shots) |s| for (0..nb) |b| {
            const c = @abs(lum[ref_off][s][b] - lum[hidden_off][s][b]);
            contrast[s * nb + b] = c;
            if (b % grid[0] < grid[0] / 2) cube_contrast = @max(cube_contrast, c) else shadow_contrast = @max(shadow_contrast, c);
        };
        std.debug.print("hero3d: distance check: largest change of a block by the cube {d:.1} levels, by the shadow {d:.1}\n", .{ cube_contrast, shadow_contrast });
        if (cube_contrast < 40) self.fail("the cube changes no block by 40 levels ({d:.1}): the check would see nothing", .{cube_contrast});
        if (shadow_contrast < 30) self.fail("the shadow changes no block by 30 levels ({d:.1}): the check would see nothing", .{shadow_contrast});

        // The fade is the mix of ref and hidden at the weight.
        var worst_blend: f32 = 0;
        var worst_blend_rel: f32 = 0;
        for (0..shots) |s| for (0..nb) |b| {
            const w = if (b % grid[0] < grid[0] / 2) wd[s] else ws[s];
            const want = w * lum[ref_off][s][b] + (1 - w) * lum[hidden_off][s][b];
            const err = @abs(lum[fade_off][s][b] - want);
            worst_blend = @max(worst_blend, err);
            worst_blend_rel = @max(worst_blend_rel, err / @max(contrast[s * nb + b], 24));
        };
        std.debug.print("hero3d: distance check: fade against the mix of ref and hidden: worst block off by {d:.1} levels ({d:.2} of its contrast)\n", .{ worst_blend, worst_blend_rel });
        if (worst_blend_rel > 0.3) self.fail("the fade is not the mix of the two at the weight: a block is off by {d:.2} of its contrast", .{worst_blend_rel});

        // Pops. A block's change from one frame to the next, beyond the change the mix of ref and hidden has (the camera's motion
        // and the fade's own step), in units of the block's contrast: a fade tracks its mix, a cut jumps by the whole contrast.
        var max_w_step: f32 = 0;
        for (1..shots) |s| max_w_step = @max(max_w_step, @max(@abs(wd[s] - wd[s - 1]), @abs(ws[s] - ws[s - 1])));
        const sets = [_][3]usize{ .{ fade_off, ref_off, hidden_off }, .{ fade_on, ref_on, hidden_on } };
        const names = [_][]const u8{ "fade", "fade with temporal antialiasing" };
        const limits = [_]f32{ 0.25, 0.30 };
        for (sets, names, limits) |set, name, bound| {
            var worst: f32 = 0;
            var counted = [2]u32{ 0, 0 };
            for (1..shots) |s| for (0..nb) |b| {
                const c = @max(contrast[s * nb + b], contrast[(s - 1) * nb + b]);
                const left = b % grid[0] < grid[0] / 2;
                if (c < (if (left) @as(f32, 24) else 10)) continue;
                counted[@intFromBool(left)] += 1;
                const w1 = if (left) wd[s] else ws[s];
                const w0 = if (left) wd[s - 1] else ws[s - 1];
                const mix1 = w1 * lum[set[1]][s][b] + (1 - w1) * lum[set[2]][s][b];
                const mix0 = w0 * lum[set[1]][s - 1][b] + (1 - w0) * lum[set[2]][s - 1][b];
                const df = lum[set[0]][s][b] - lum[set[0]][s - 1][b];
                worst = @max(worst, @abs(df - (mix1 - mix0)) / c);
            };
            std.debug.print("hero3d: distance check: {s}: a block departs from its mix by at most {d:.3} of its contrast in one frame (limit {d:.2}); the weight's step is {d:.3}; {d} block steps of the cube and {d} of the shadow counted\n", .{ name, worst, bound, max_w_step, counted[1], counted[0] });
            if (counted[0] < 100) self.fail("{s}: only {d} block steps of the shadow have a contrast to measure against", .{ name, counted[0] });
            if (worst > bound) self.fail("{s} pops: a block departs from its mix by {d:.3} of its contrast in one frame, limit {d:.2}", .{ name, worst, bound });
        }
        // The cut shows what the fade avoids: a block jumps by about its whole contrast in the frame the limit is crossed.
        var cut_pop: f32 = 0;
        for (1..shots) |s| for (0..nb) |b| {
            const c = @max(contrast[s * nb + b], contrast[(s - 1) * nb + b]);
            if (c < 24) continue;
            const dc = lum[cut_off][s][b] - lum[cut_off][s - 1][b];
            const dr = lum[ref_off][s][b] - lum[ref_off][s - 1][b];
            cut_pop = @max(cut_pop, @abs(dc - dr) / c);
        };
        std.debug.print("hero3d: distance check: cut: a block jumps by {d:.3} of its contrast in one frame\n", .{cut_pop});
        if (cut_pop < 0.5) self.fail("the cut run shows no pop ({d:.3} of the contrast): the check cannot see one", .{cut_pop});

        if (!self.failed) std.debug.print("hero3d: distance check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

fn shotName(buf: *[64]u8, run: usize, shot: usize) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "zig-out/distance_{d}_{d:0>2}.png", .{ run, shot }, 0) catch unreachable;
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

fn placeCamera(sim: *game.Sim, z: f32) void {
    const ent = game.byName(&sim.world, "check camera") orelse return;
    const t = sim.world.get(e.transform.Transform3D, ent) orelse return;
    t.pos = Vec3.v(0, 4, z);
}

/// Sets the cube and the pillar for a run, and the temporal pass.
fn configure(sim: *game.Sim, run: Run) void {
    taa_check.setPass("taa", run.taa);
    const cube = sim.world.get(render3d.Mesh3D, game.byName(&sim.world, "draw prop") orelse return) orelse return;
    const pillar = sim.world.get(render3d.Mesh3D, game.byName(&sim.world, "shadow prop") orelse return) orelse return;
    inline for (.{ cube, pillar }) |mr| {
        mr.visible = true;
        mr.visibility_range_begin = 0;
        mr.visibility_range_begin_margin = 0;
        mr.visibility_range_end = 0;
        mr.visibility_range_end_margin = 0;
        mr.visibility_range_fade_mode = .disabled;
        mr.shadow_distance = 0;
    }
    cube.cast_shadows = false;
    pillar.cast_shadows = true;
    switch (run.kind) {
        .ref => {},
        .hidden => {
            cube.visible = false;
            pillar.cast_shadows = false;
        },
        .fade => {
            cube.visibility_range_end = limit;
            cube.visibility_range_end_margin = margin;
            cube.visibility_range_fade_mode = .self;
            pillar.shadow_distance = limit;
            pillar.shadow_distance_margin = margin;
        },
        .cut => {
            cube.visibility_range_end = limit;
            pillar.shadow_distance = limit;
            pillar.shadow_distance_margin = 0;
        },
    }
}

/// `--distance-field=<n>`: an n x n field of the heavy props of the example, 6
//m apart, with a camera in the middle looking along
/// the rows. The limits come from `--draw-distance`, `--draw-fade` and
//`--shadow-distance` (0 is none), so a benchmark can run
/// the same field with and without them.
pub const Field = struct {
    n: u32,
    draw_end: f32 = 0,
    fade: f32 = 0,
    shadow: f32 = 0,
};

const field_meshes = [_][]const u8{ "props/boulder_moss.glb", "props/pillar_broken.glb", "props/crystal_cluster.glb", "props/root_tree.glb" };

pub fn spawnField(world: *e.ecs.World, o: Field) void {
    const tr = e.transform;
    const spacing: f32 = 6;
    const half = @as(f32, @floatFromInt(o.n)) * 0.5;
    var seed: u32 = 12345;
    for (0..o.n) |iz| for (0..o.n) |ix| {
        seed = seed *% 1664525 +% 1013904223;
        const pick = (seed >> 16) % field_meshes.len;
        const yaw = @as(f32, @floatFromInt((seed >> 8) & 255)) / 255.0 *
            6.2831853;
        const x = (@as(f32, @floatFromInt(ix)) - half) * spacing;
        const z = (@as(f32, @floatFromInt(iz)) - half) * spacing;
        if (@abs(x) < 8 and @abs(z) < 8) continue;
        _ = world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(x, 0, z), .rot = e.math3d.Quat.axisAngle(Vec3.up, yaw) },
            render3d.Mesh3D{
                .mesh = field_meshes[pick],
                .visibility_range_end = o.draw_end,
                .visibility_range_end_margin = o.fade,
                .visibility_range_fade_mode = if (o.fade > 0) .self else .disabled,
                .shadow_distance = o.shadow,
            },
        });
    };
    _ = world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 7, 0), .rot = e.math3d.Quat.axisAngle(Vec3.right, -0.12) },
        e.camera3d.Camera3D{ .fov_deg = 60, .far = 200, .priority = 10 },
    });
}
