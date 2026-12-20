//! Rendered check of trails (`--trails-check`, with `--trails-ref` for its reference shot and `--trails-repeat` for the
//! second run; all need a window and a GPU). `checks/trails.scene` is a black room with a still camera and a set of
//! trails that start switched off: the ribbons are the only thing that lights a pixel, so the picture is a direct
//! measure of where they are.
//!
//! - No trail: with nothing recording, or the stage switched off with a trail recording, the shot equals the one the
//!   default graph (no stage) takes in the `--trails-ref` run, to the byte; and again once a trail has run out.
//! - The path: an entity that moves in a line leaves a ribbon from where it is to where it was `lifetime` seconds ago,
//!   as wide as asked; on a circle every place it recorded in the last `lifetime` is lit, and a place just outside the
//!   ribbon, or one it left earlier, is dark.
//! - Over the length: the ribbon narrows and fades towards its tail as its curve and ramp say.
//! - A fast swing: the trail of an entity that turns 0.35 rad per tick is the same picture when the frames come every
//!   tick and when they come every fourth tick (the history is made of ticks, not frames), and every place of the arc
//!   it swept is lit.
//! - A new start does not join the old path: where the entity jumped over while it did not record stays dark.
//! - Soft edges: a wide ribbon that cuts into the ground fades out towards it, so the largest step of brightness along the
//!   line where it meets the ground stays below a bound; with the fade off it is a hard edge.
//! - Particle trails: one particle's ribbon follows the positions the CPU reference gives for the last `trail_lifetime`
//!   and not those from before, and a burst's picture is the same on the CPU simulation as on the device.
//! - Smoothness: a trail that starts, moves, and stops never changes a 16 x 16 block of the picture by more than its
//!   steady motion does from one frame to the next, without and with TAA.
//! - Temporal antialiasing and FSR2: the energy that a moving ribbon leaves where it was ten frames later (a ghost) is a
//!   small share of its own, under TAA, as without it, and the ribbons are drawn into the velocity target.
//! - Repeatable: `--trails-repeat` takes the circle and the burst again in a second process and they are the same files,
//!   byte for byte.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const r3d = e.r3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const particles = r3d.particles;
const trail = r3d.trail;

pub const scene_text: [:0]const u8 = @embedFile("checks/trails.scene");

const dir = "zig-out/";
const ref_png = dir ++ "trails_ref.png";
const empty_png = dir ++ "trails_empty.png";
const stage_off_png = dir ++ "trails_stage_off.png";
const line_png = dir ++ "trails_line.png";
const taper_png = dir ++ "trails_taper.png";
const circle_png = dir ++ "trails_circle.png";
const circle_repeat_png = dir ++ "trails_circle_repeat.png";
const swing_a_png = dir ++ "trails_swing_a.png";
const swing_b_png = dir ++ "trails_swing_b.png";
const gap_png = dir ++ "trails_gap.png";
const soft_on_png = dir ++ "trails_soft_on.png";
const soft_off_png = dir ++ "trails_soft_off.png";
const probe_png = dir ++ "trails_probe.png";
const cloud_gpu_png = dir ++ "trails_cloud_gpu.png";
const cloud_cpu_png = dir ++ "trails_cloud_cpu.png";
const cloud_repeat_png = dir ++ "trails_cloud_repeat.png";
const end_png = dir ++ "trails_end.png";
const ghost_pngs = [3][3][:0]const u8{
    .{ dir ++ "trails_ghost0_a.png", dir ++ "trails_ghost0_b.png", dir ++ "trails_ghost0_c.png" },
    .{ dir ++ "trails_ghost1_a.png", dir ++ "trails_ghost1_b.png", dir ++ "trails_ghost1_c.png" },
    .{ dir ++ "trails_ghost2_a.png", dir ++ "trails_ghost2_b.png", dir ++ "trails_ghost2_c.png" },
};
const ghost_names = [3][]const u8{ "no antialiasing", "TAA", "FSR2" };
const series_names = [3][:0]const u8{ dir ++ "trails_s0.png", dir ++ "trails_s1.png", dir ++ "trails_s2.png" };

const series_frames = 40;
const probe_steps = 40;
const cloud_steps = 40;

/// Blocks of the smoothness measure.
const block = 16;
const max_blocks = 128 * 72;

/// A pixel is lit when it is this many levels above the empty room.
const lit_thresh: f32 = 30;

const Phase = enum {
    empty,
    line,
    taper,
    circle,
    swing_pre,
    swing_a,
    swing_wait,
    swing_b,
    gap,
    soft_on,
    soft_off,
    probe,
    cloud_gpu,
    cloud_cpu,
    series_start,
    series_steady,
    series_stop,
    drain,
    end_shot,
    ghost,
    aa_setup,
    aa_wait,
    evaluate,
};

/// What a series of frames measured.
const Series = struct {
    name: []const u8,
    frames: u32 = 0,
    max_step: f32 = 0,
    at: u32 = 0,
    prev: [max_blocks]f32 = undefined,
    have_prev: bool = false,
    calls: u32 = 0,
    sum_step: f64 = 0,
    /// The largest mean over all blocks of the step between two frames.
    peak_tv: f32 = 0,
};

// Where the entities go.
const line_speed: f32 = 0.05;
const line_from: f32 = -6;
const circle_r: f32 = 1.2;
const circle_w: f32 = 0.06;
const swing_r: f32 = 2.4;
const swing_w: f32 = 0.35;
const swing_t0: f32 = -1.3;
const swing_n = 11;
const ghost_speed: f32 = 0.1;

fn circlePos(k: f32) Vec3 {
    return Vec3.v(circle_r * @cos(circle_w * k), 1.5 + circle_r * @sin(circle_w * k), 0);
}

fn swingPos(k: f32) Vec3 {
    const a = swing_t0 + swing_w * k;
    return Vec3.v(swing_r * @cos(a) - 1, 1.5 + swing_r * @sin(a), 0);
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The reference run: the default graph, no stage.
    ref: bool = false,
    /// The second run: the circle and the burst again, compared byte for byte with the first run's.
    repeat: bool = false,
    phase: Phase = .empty,
    pk: u32 = 0,
    line_vp: m3.Mat4 = m3.Mat4.identity,
    line_head: f32 = 0,
    taper_vp: m3.Mat4 = m3.Mat4.identity,
    taper_head: f32 = 0,
    circle_vp: m3.Mat4 = m3.Mat4.identity,
    circle_j: f32 = 0,
    swing_vp: m3.Mat4 = m3.Mat4.identity,
    gap_vp: m3.Mat4 = m3.Mat4.identity,
    gap_mid: f32 = 0,
    soft_vp: m3.Mat4 = m3.Mat4.identity,
    soft_n: u32 = 0,
    probe_n: u32 = 0,
    probe_dt: f32 = 0,
    probe_vp: m3.Mat4 = m3.Mat4.identity,
    cloud_n: u32 = 0,
    cloud_n_cpu: u32 = 0,
    cloud_cpu_same: bool = false,
    serie: [8]Series = undefined,
    fx: f32 = 0,
    aa: usize = 0,
    ghost_n: u32 = 0,
    ghost_pk: u32 = 0,
    ghost_x: f32 = 0,
    ghost_vp: m3.Mat4 = m3.Mat4.identity,
    vel_draws: [3]u32 = @splat(0),
    vel_ribbons: [3]u32 = @splat(0),

    /// Call once per rendered frame after `r3d.beginFrame`. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            for (&self.serie, [_][]const u8{ "start", "steady", "stop", "-", "start (TAA)", "steady (TAA)", "stop (TAA)", "-" }) |*s, n| s.* = .{ .name = n };
            if (self.repeat) self.phase = .circle;
        }
        if (frames - self.t0 > 9000) {
            self.fail("the check did not finish: stuck in phase {s}", .{@tagName(self.phase)});
            return 1;
        }
        if (self.ref) return self.stepRef(sim);
        self.pk += 1;
        switch (self.phase) {
            .empty => {
                if (self.pk == 3) gfx.requestScreenshot(empty_png);
                if (self.pk >= 8 and self.pk < 36) {
                    if (self.pk == 8) {
                        setStage(false);
                        emit(sim, "line", true);
                    }
                    place(sim, "line", Vec3.v(line_from + line_speed * @as(f32, @floatFromInt(self.pk)), 1.5, 0));
                }
                if (self.pk == 40) gfx.requestScreenshot(stage_off_png);
                if (self.pk == 44) {
                    setStage(true);
                    emit(sim, "line", false);
                    reset(sim, "line");
                    place(sim, "line", Vec3.v(line_from, 1.5, 0));
                    self.go(.line);
                }
            },
            .line => {
                if (self.pk == 1) emit(sim, "line", true);
                if (self.pk <= 80) place(sim, "line", Vec3.v(line_from + line_speed * @as(f32, @floatFromInt(self.pk)), 1.5, 0));
                if (self.pk == 70) {
                    self.line_head = line_from + line_speed * 69;
                    self.line_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(line_png);
                }
                if (self.pk == 76) {
                    emit(sim, "line", false);
                    self.go(.taper);
                }
            },
            .taper => {
                if (self.pk == 1) emit(sim, "taper", true);
                place(sim, "taper", Vec3.v(line_from + line_speed * @as(f32, @floatFromInt(self.pk)), 0.5, 0));
                if (self.pk == 100) {
                    self.taper_head = line_from + line_speed * 99;
                    self.taper_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(taper_png);
                }
                if (self.pk == 106) {
                    emit(sim, "taper", false);
                    self.go(.circle);
                }
            },
            .circle => {
                if (self.pk == 1) emit(sim, "circle", true);
                if (self.pk <= 100) place(sim, "circle", circlePos(@floatFromInt(self.pk)));
                if (self.pk == 60) {
                    self.circle_j = 59;
                    self.circle_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(if (self.repeat) circle_repeat_png else circle_png);
                }
                if (self.pk == 66) {
                    emit(sim, "circle", false);
                    if (self.repeat) {
                        start(sim, "cloud");
                        self.go(.cloud_gpu);
                    } else self.go(.swing_pre);
                }
            },
            .swing_pre => if (self.pk == 50) self.go(.swing_a),
            .swing_a => {
                // One tick a frame: the sample made by the next tick is number `pk`.
                if (self.pk == 1) {
                    reset(sim, "swing");
                    emit(sim, "swing", true);
                }
                if (self.pk <= swing_n + 1) place(sim, "swing", swingPos(@floatFromInt(self.pk)));
                if (self.pk == swing_n + 1) {
                    self.swing_vp = r3d.render.frame.vp_still;
                    if (trail.info(entity(sim, "swing").?)) |i| std.debug.print("hero3d: trails check: swing A: {d} samples, clock {d:.6}\n", .{ i.samples, i.time });
                    gfx.requestScreenshot(swing_a_png);
                }
                if (self.pk == swing_n + 8) {
                    emit(sim, "swing", false);
                    self.go(.swing_wait);
                }
            },
            .swing_wait => if (self.pk == 50) self.go(.swing_b),
            .swing_b => {
                // Four ticks to a frame: three of them made here, the fourth by the world. Frame 3 has the same eleven
                // samples as frame 12 of the run above.
                if (self.pk <= 3) {
                    if (self.pk == 1) {
                        reset(sim, "swing");
                        emit(sim, "swing", true);
                    }
                    const base: f32 = @floatFromInt(4 * (self.pk - 1));
                    for (1..4) |s| {
                        const at = swingPos(base + @as(f32, @floatFromInt(s)));
                        place(sim, "swing", at);
                        setGlobal(sim, "swing", at);
                        trail.advance(&sim.world, sim.world.dt);
                    }
                    place(sim, "swing", swingPos(base + 4));
                }
                if (self.pk == 3) {
                    if (trail.info(entity(sim, "swing").?)) |i| std.debug.print("hero3d: trails check: swing B: {d} samples, clock {d:.6}\n", .{ i.samples, i.time });
                    gfx.requestScreenshot(swing_b_png);
                }
                if (self.pk == 12) {
                    emit(sim, "swing", false);
                    self.go(.gap);
                }
            },
            .gap => {
                // Records for 20 ticks, stops for 8 while it goes on moving, records again.
                if (self.pk == 40) {
                    reset(sim, "swing");
                    emit(sim, "swing", false);
                }
                const k: u32 = if (self.pk >= 40) self.pk - 40 else 0;
                if (self.pk >= 40) {
                    if (k == 1) emit(sim, "swing", true);
                    if (k == 21) emit(sim, "swing", false);
                    if (k == 29) emit(sim, "swing", true);
                    place(sim, "swing", Vec3.v(line_from + 0.08 * @as(f32, @floatFromInt(k)), 3, 0));
                    if (k == 40) {
                        self.gap_vp = r3d.render.frame.vp_still;
                        self.gap_mid = line_from + 0.08 * 24.5;
                        gfx.requestScreenshot(gap_png);
                    }
                    if (k == 46) {
                        emit(sim, "swing", false);
                        self.soft_n = 0;
                        self.go(.soft_on);
                    }
                }
            },
            .soft_on, .soft_off => {
                const on = self.phase == .soft_on;
                if (self.pk == 1) {
                    reset(sim, "soft");
                    if (sim.world.get(r3d.Trail3D, entity(sim, "soft") orelse return null)) |t| t.look.softness = if (on) 3 else 0;
                    emit(sim, "soft", true);
                }
                place(sim, "soft", Vec3.v(2.5 + 0.06 * @as(f32, @floatFromInt(self.pk)), 0.2, 0));
                if (self.pk == 60) {
                    self.soft_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(if (on) soft_on_png else soft_off_png);
                }
                if (self.pk == 66) {
                    emit(sim, "soft", false);
                    if (on) {
                        self.go(.soft_off);
                    } else {
                        start(sim, "probe");
                        self.go(.probe);
                    }
                }
            },
            .probe => {
                const info = particles.info(entity(sim, "probe") orelse return null) orelse return null;
                if (info.steps == probe_steps and self.probe_n == 0) {
                    self.probe_n = info.steps;
                    self.probe_dt = info.time / @as(f32, @floatFromInt(info.steps));
                    self.probe_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(probe_png);
                }
                if (self.probe_n != 0 and self.pk > 8 + probe_steps) {
                    enableParticles(sim, "probe", false);
                    start(sim, "cloud");
                    self.go(.cloud_gpu);
                }
            },
            .cloud_gpu => {
                const info = particles.info(entity(sim, "cloud") orelse return null) orelse return null;
                if (info.steps == cloud_steps and self.cloud_n == 0) {
                    self.cloud_n = info.steps;
                    gfx.requestScreenshot(if (self.repeat) cloud_repeat_png else cloud_gpu_png);
                }
                if (self.cloud_n != 0 and self.pk > 10 + cloud_steps) {
                    if (self.repeat) return self.evaluateRepeat();
                    if (!info.on_gpu) {
                        self.cloud_cpu_same = true;
                        self.cloud_n_cpu = self.cloud_n;
                        self.afterCloud(sim);
                        return null;
                    }
                    particles.force_cpu = true;
                    self.go(.cloud_cpu);
                }
            },
            .cloud_cpu => {
                const info = particles.info(entity(sim, "cloud") orelse return null) orelse return null;
                if (info.steps == cloud_steps and self.cloud_n_cpu == 0 and !info.on_gpu) {
                    self.cloud_n_cpu = info.steps;
                    gfx.requestScreenshot(cloud_cpu_png);
                }
                if (self.cloud_n_cpu != 0 and self.pk > 10 + cloud_steps) {
                    particles.force_cpu = false;
                    self.afterCloud(sim);
                }
            },
            .series_start => {
                const s = self.sr(0);
                if (self.pk == 1) {
                    reset(sim, "flick");
                    self.fx = -5;
                    emit(sim, "flick", true);
                }
                self.moveFlick(sim);
                self.sample(s);
                if (done(s)) self.go(.series_steady);
            },
            .series_steady => {
                const s = self.sr(1);
                self.moveFlick(sim);
                self.sample(s);
                if (done(s)) self.go(.series_stop);
            },
            .series_stop => {
                const s = self.sr(2);
                if (self.pk == 1) emit(sim, "flick", false);
                self.moveFlick(sim);
                self.sample(s);
                if (done(s)) self.go(.drain);
            },
            .drain => if (self.pk == 60) self.go(if (self.aa == 0) .end_shot else .ghost),
            .end_shot => {
                if (self.pk == 10) gfx.requestScreenshot(end_png);
                if (self.pk == 16) self.go(.ghost);
            },
            .aa_setup => {
                if (self.aa == 1) {
                    gfx.addToGraph(.taa) catch |err| self.fail("cannot add TAA to the graph: {s}", .{@errorName(err)});
                    gfx.setAntialiasing(.taa) catch |err| self.fail("cannot switch TAA on: {s}", .{@errorName(err)});
                } else {
                    gfx.addToGraph(.fsr2) catch |err| self.fail("cannot add FSR2 to the graph: {s}", .{@errorName(err)});
                    gfx.setUpscaler(.{ .fsr2 = .quality }) catch |err| self.fail("cannot switch FSR2 on: {s}", .{@errorName(err)});
                }
                if (self.failed) return 1;
                self.go(.aa_wait);
            },
            .aa_wait => if (self.pk == 40) {
                if (self.aa == 1) {
                    self.go(.series_start);
                } else {
                    self.go(.ghost);
                }
            },
            .ghost => {
                const ent = entity(sim, "ghost") orelse return null;
                if (self.pk == 1) {
                    // The ribbon moves in front of a field of fine static dots: a neighbourhood with light in it, in which the
                    // temporal pass cannot tell an old image of the ribbon from the field.
                    start(sim, "noise");
                    self.ghost_n = 0;
                    return null;
                }
                if (self.pk < 60) return null;
                if (self.pk == 60) {
                    reset(sim, "ghost");
                    emit(sim, "ghost", true);
                    self.ghost_x = -3;
                }
                if (self.pk > 66) {
                    self.vel_draws[self.aa] = @max(self.vel_draws[self.aa], particles.velocity_draws);
                    self.vel_ribbons[self.aa] = @max(self.vel_ribbons[self.aa], trail.velocity_ribbons);
                }
                if (self.ghost_n < 3) {
                    self.ghost_x += ghost_speed;
                    place(sim, "ghost", Vec3.v(self.ghost_x, 1.5, 0));
                }
                _ = ent;
                if (self.pk == 60 + 24 and self.ghost_n == 0) {
                    self.ghost_n = 1;
                    self.ghost_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(ghost_pngs[self.aa][0]);
                }
                if (self.pk == 60 + 34 and self.ghost_n == 1) {
                    self.ghost_n = 2;
                    gfx.requestScreenshot(ghost_pngs[self.aa][1]);
                }
                if (self.pk == 60 + 40 and self.ghost_n == 2) {
                    emit(sim, "ghost", false);
                    self.ghost_n = 3;
                    self.ghost_pk = self.pk;
                }
                if (self.ghost_n == 3 and self.pk == self.ghost_pk + 40) {
                    self.ghost_n = 4;
                    gfx.requestScreenshot(ghost_pngs[self.aa][2]);
                }
                if (self.ghost_n == 4 and self.pk == self.ghost_pk + 48) {
                    enableParticles(sim, "noise", false);
                    if (self.aa == 2 or (self.aa == 1 and !gfx.computeAvailable())) {
                        self.go(.evaluate);
                    } else {
                        self.aa += 1;
                        self.go(.aa_setup);
                    }
                }
            },
            .evaluate => return self.evaluate(sim),
        }
        return null;
    }

    fn afterCloud(self: *Check, sim: *game.Sim) void {
        enableParticles(sim, "cloud", false);
        self.fx = -5;
        self.go(.series_start);
    }

    fn moveFlick(self: *Check, sim: *game.Sim) void {
        self.fx += 0.04;
        place(sim, "flick", Vec3.v(self.fx, 1.5, 0));
    }

    /// Series `i` of the run under the current antialiasing.
    fn sr(self: *Check, i: usize) *Series {
        return &self.serie[(if (self.aa == 1) @as(usize, 4) else 0) + i];
    }

    fn go(self: *Check, p: Phase) void {
        self.phase = p;
        self.pk = 0;
    }

    /// The reference run: the default graph has no stage, so trails that record draw nothing.
    fn stepRef(self: *Check, sim: *game.Sim) ?u8 {
        self.pk += 1;
        switch (self.pk) {
            1 => {
                emit(sim, "line", true);
                start(sim, "probe");
                start(sim, "cloud");
            },
            2...39 => place(sim, "line", Vec3.v(line_from + line_speed * @as(f32, @floatFromInt(self.pk)), 1.5, 0)),
            40 => gfx.requestScreenshot(ref_png),
            48 => return 0,
            else => {},
        }
        return null;
    }

    /// One call per frame: asks for the shot of this frame and reads the one of two frames ago, comparing it with the one before.
    fn sample(self: *Check, s: *Series) void {
        _ = self;
        const call = s.calls;
        s.calls += 1;
        if (call < series_frames) gfx.requestScreenshot(series_names[call % 3]);
        if (call >= 2 and call - 2 < series_frames) {
            const idx = call - 2;
            const path = series_names[idx % 3];
            if (gfx.readImageFile(path)) |img| {
                defer img.deinit();
                var cur: [max_blocks]f32 = undefined;
                const n = blockMeans(img, &cur);
                if (s.have_prev) {
                    var mx: f32 = 0;
                    var tv: f32 = 0;
                    for (0..n) |b| {
                        mx = @max(mx, @abs(cur[b] - s.prev[b]));
                        tv += @abs(cur[b] - s.prev[b]);
                    }
                    s.peak_tv = @max(s.peak_tv, tv / @as(f32, @floatFromInt(n)));
                    s.sum_step += mx;
                    if (mx > s.max_step) {
                        s.max_step = mx;
                        s.at = idx;
                    }
                    s.frames += 1;
                }
                @memcpy(s.prev[0..n], cur[0..n]);
                s.have_prev = true;
            }
        }
    }

    fn done(s: *const Series) bool {
        return s.calls >= series_frames + 2;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --trails-ref has to run first)", .{});
        return 1;
    }

    fn evaluateRepeat(self: *Check) u8 {
        for ([_][2][:0]const u8{ .{ circle_png, circle_repeat_png }, .{ cloud_gpu_png, cloud_repeat_png } }, [_][]const u8{ "the circle", "the burst" }) |pair, name| {
            const a = gfx.readImageFile(pair[0]) orelse return self.unreadable();
            defer a.deinit();
            const b = gfx.readImageFile(pair[1]) orelse return self.unreadable();
            defer b.deinit();
            const same = a.w == b.w and a.h == b.h and std.mem.eql(u8, a.px, b.px);
            std.debug.print("hero3d: trails check: repeat: {s} of a second run equals the first run's to the byte: {}\n", .{ name, same });
            if (!same and (a.w != b.w or a.h != b.h)) {
                self.fail("{s} of the second run is {d} x {d}, the first run's {d} x {d}", .{ name, b.w, b.h, a.w, a.h });
            } else if (!same) self.fail("{s} of the second run differs from the first run's ({d:.4} levels)", .{ name, meanAbs(a, b) });
        }
        if (!self.failed) std.debug.print("hero3d: trails repeat ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn evaluate(self: *Check, sim: *game.Sim) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const empty = gfx.readImageFile(empty_png) orelse return self.unreadable();
        defer empty.deinit();
        const stage_off = gfx.readImageFile(stage_off_png) orelse return self.unreadable();
        defer stage_off.deinit();
        const end = gfx.readImageFile(end_png) orelse return self.unreadable();
        defer end.deinit();
        if (empty.w != ref.w or empty.h != ref.h) {
            self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ empty.w, empty.h, ref.w, ref.h });
            return 1;
        }
        const backend = if (gfx.computeAvailable()) "gpu" else "cpu";
        std.debug.print("hero3d: trails check: particle simulation on the {s}\n", .{backend});

        // No trail: byte for byte what the graph without the stage draws.
        {
            const same_empty = std.mem.eql(u8, empty.px, ref.px);
            const same_off = std.mem.eql(u8, stage_off.px, ref.px);
            const same_end = std.mem.eql(u8, end.px, empty.px);
            std.debug.print("hero3d: trails check: no trail: equals the graph without the stage: nothing recording {}, stage off with a trail recording {}, after every trail ran out {}\n", .{ same_empty, same_off, same_end });
            if (!same_empty) self.fail("with no trail recording the picture differs from the graph without the stage ({d:.4} levels)", .{meanAbs(empty, ref)});
            if (!same_off) self.fail("with the stage off the picture differs from the graph without the stage ({d:.4} levels)", .{meanAbs(stage_off, ref)});
            if (!same_end) self.fail("after the last trail ran out the picture differs from the empty one ({d:.4} levels)", .{meanAbs(end, empty)});
        }

        // The line: where the ribbon starts and ends, and how wide it is.
        {
            const img = gfx.readImageFile(line_png) orelse return self.unreadable();
            defer img.deinit();
            const head = pixelOf(self.line_vp, Vec3.v(self.line_head, 1.5, 0), img);
            const tail = pixelOf(self.line_vp, Vec3.v(self.line_head - 0.5 * 60 * line_speed, 1.5, 0), img);
            const half = pixelOf(self.line_vp, Vec3.v(self.line_head, 1.5 + 0.15, 0), img);
            const row: usize = @intFromFloat(head[1]);
            var x0: i32 = 1 << 20;
            var x1: i32 = -1;
            var x: usize = 0;
            while (x < img.w) : (x += 1) {
                if (lumaDelta(img, empty, x, row) > lit_thresh) {
                    x0 = @min(x0, @as(i32, @intCast(x)));
                    x1 = @max(x1, @as(i32, @intCast(x)));
                }
            }
            const mid: usize = @intFromFloat((head[0] + tail[0]) * 0.5);
            var rows: i32 = 0;
            var y: usize = 0;
            while (y < img.h - 40) : (y += 1) {
                if (lumaDelta(img, empty, mid, y) > lit_thresh) rows += 1;
            }
            const want_w = 2 * @abs(half[1] - head[1]);
            std.debug.print("hero3d: trails check: line: ribbon from x {d} to {d} (wanted {d:.1} to {d:.1}), {d} rows thick (wanted {d:.1})\n", .{ x0, x1, tail[0], head[0], rows, want_w });
            if (x1 < 0) {
                self.fail("the line is not in the picture", .{});
            } else {
                if (@abs(@as(f32, @floatFromInt(x1)) - head[0]) > 2.5) self.fail("the ribbon ends at x {d}, the entity is at {d:.1}", .{ x1, head[0] });
                if (@abs(@as(f32, @floatFromInt(x0)) - tail[0]) > 2.5) self.fail("the ribbon starts at x {d}, the path 0.5 s before the entity ends at {d:.1}", .{ x0, tail[0] });
                if (@abs(@as(f32, @floatFromInt(rows)) - want_w) > 2.5) self.fail("the ribbon is {d} rows thick, wanted {d:.1}", .{ rows, want_w });
            }
        }

        // Over the length: it narrows and fades.
        {
            const img = gfx.readImageFile(taper_png) orelse return self.unreadable();
            defer img.deinit();
            const len = 1.0 * 60 * line_speed;
            const w_head = widthAt(0.2);
            const w_tail = widthAt(0.8);
            var th: [2]f32 = undefined;
            var lum: [2]f32 = undefined;
            for ([_]f32{ 0.2, 0.8 }, 0..) |u, i| {
                const at = pixelOf(self.taper_vp, Vec3.v(self.taper_head - u * len, 0.5, 0), img);
                const col: usize = @intFromFloat(at[0]);
                var rows: f32 = 0;
                var peak: f32 = 0;
                var y: usize = 0;
                while (y < img.h - 40) : (y += 1) peak = @max(peak, lumaDelta(img, empty, col, y));
                y = 0;
                while (y < img.h - 40) : (y += 1) {
                    if (lumaDelta(img, empty, col, y) > 0.35 * peak and peak > lit_thresh * 0.5) rows += 1;
                }
                th[i] = rows;
                lum[i] = peak;
            }
            const one = pixelOf(self.taper_vp, Vec3.v(0, 0.5 + 0.5, 0), img)[1] - pixelOf(self.taper_vp, Vec3.v(0, 0.5, 0), img)[1];
            const want = [2]f32{ @abs(one) * w_head, @abs(one) * w_tail };
            std.debug.print("hero3d: trails check: taper: thickness {d:.1} px at 0.2 of the length, {d:.1} px at 0.8 (wanted {d:.1} and {d:.1}); brightness {d:.0} and {d:.0}\n", .{ th[0], th[1], want[0], want[1], lum[0], lum[1] });
            if (@abs(th[0] - want[0]) > 0.25 * want[0] + 3) self.fail("the ribbon is {d:.1} px thick at 0.2 of its length, wanted {d:.1}", .{ th[0], want[0] });
            if (@abs(th[1] - want[1]) > 0.25 * want[1] + 3) self.fail("the ribbon is {d:.1} px thick at 0.8 of its length, wanted {d:.1}", .{ th[1], want[1] });
            if (!(lum[0] > 1.3 * lum[1]) or lum[1] <= 0) self.fail("the ribbon does not fade towards its tail: brightness {d:.0} at 0.2 and {d:.0} at 0.8", .{ lum[0], lum[1] });
        }

        // The circle: the places it recorded are lit, the ones just beside and the ones it left earlier are not.
        {
            const img = gfx.readImageFile(circle_png) orelse return self.unreadable();
            defer img.deinit();
            const life_ticks: f32 = 0.6 * 60;
            var lit: u32 = 0;
            var total: u32 = 0;
            var beside: u32 = 0;
            var old_lit: u32 = 0;
            var old_total: u32 = 0;
            var k: f32 = self.circle_j - 0.92 * life_ticks;
            while (k <= self.circle_j) : (k += 0.5) {
                const p = circlePos(k);
                total += 1;
                if (litAt(img, empty, pixelOf(self.circle_vp, p, img))) lit += 1;
                const out = Vec3.v(p.x - 0, p.y - 1.5, 0).normalized();
                const o1 = pixelOf(self.circle_vp, p.add(out.scale(0.35)), img);
                const o2 = pixelOf(self.circle_vp, p.sub(out.scale(0.35)), img);
                if (!litAt(img, empty, o1) and !litAt(img, empty, o2)) beside += 1;
            }
            k = self.circle_j - life_ticks - 8;
            while (k >= self.circle_j - life_ticks - 40) : (k -= 1) {
                old_total += 1;
                if (litAt(img, empty, pixelOf(self.circle_vp, circlePos(k), img))) old_lit += 1;
            }
            std.debug.print("hero3d: trails check: circle: {d} of {d} recorded places lit, {d} of {d} places beside the ribbon dark, {d} of {d} places from before its lifetime lit\n", .{ lit, total, beside, total, old_lit, old_total });
            if (lit != total) self.fail("{d} of {d} places the entity recorded in the last 0.6 s are not lit", .{ total - lit, total });
            if (beside != total) self.fail("{d} of {d} places beside the ribbon are lit", .{ total - beside, total });
            if (old_lit != 0) self.fail("{d} places the entity left more than 0.6 s before are lit", .{old_lit});
        }

        // The fast swing: every frame and every fourth frame draw one picture, and the arc it swept is lit.
        {
            const a = gfx.readImageFile(swing_a_png) orelse return self.unreadable();
            defer a.deinit();
            const b = gfx.readImageFile(swing_b_png) orelse return self.unreadable();
            defer b.deinit();
            const same = a.w == b.w and a.h == b.h and std.mem.eql(u8, a.px, b.px);
            var lit_a: u32 = 0;
            var lit_b: u32 = 0;
            var total: u32 = 0;
            var k: f32 = 1.5;
            while (k <= swing_n - 0.5) : (k += 0.05) {
                total += 1;
                if (litAt(a, empty, pixelOf(self.swing_vp, swingPos(k), a))) lit_a += 1;
                if (litAt(b, empty, pixelOf(self.swing_vp, swingPos(k), b))) lit_b += 1;
            }
            std.debug.print("hero3d: trails check: swing of {d:.0} degrees a tick: every frame and every fourth frame draw the same picture: {}; the swept arc is lit at {d} of {d} places, {d} of {d} with a frame every fourth tick\n", .{ swing_w * 180 / std.math.pi, same, lit_a, total, lit_b, total });
            if (!same) {
                var n: u32 = 0;
                var mx: u32 = 0;
                var bx0: usize = a.w;
                var bx1: usize = 0;
                var by0: usize = a.h;
                var by1: usize = 0;
                for (0..a.h) |yy| for (0..a.w) |xx| {
                    const o = (yy * a.w + xx) * 4;
                    var dd: u32 = 0;
                    for (0..3) |ch| dd = @max(dd, @abs(@as(i32, a.px[o + ch]) - @as(i32, b.px[o + ch])));
                    if (dd > 0) {
                        n += 1;
                        mx = @max(mx, dd);
                        bx0 = @min(bx0, xx);
                        bx1 = @max(bx1, xx);
                        by0 = @min(by0, yy);
                        by1 = @max(by1, yy);
                    }
                };
                std.debug.print("hero3d: trails check: swing: {d} pixels differ by up to {d} levels in x {d}..{d} y {d}..{d}\n", .{ n, mx, bx0, bx1, by0, by1 });
            }
            if (!same) self.fail("the swing drawn with a frame every fourth tick differs from the one with a frame every tick ({d:.4} levels)", .{meanAbs(a, b)});
            if (lit_a != total or lit_b != total) self.fail("a gap in the swing: {d} of {d} places of its arc are lit ({d} with a frame every fourth tick)", .{ lit_a, total, lit_b });
        }

        // A new start leaves the places it jumped over dark.
        {
            const img = gfx.readImageFile(gap_png) orelse return self.unreadable();
            defer img.deinit();
            const y = 3.0;
            const old_end = pixelOf(self.gap_vp, Vec3.v(line_from + 0.08 * 19, y, 0), img);
            const new_start = pixelOf(self.gap_vp, Vec3.v(line_from + 0.08 * 29, y, 0), img);
            const mid = pixelOf(self.gap_vp, Vec3.v(self.gap_mid, y, 0), img);
            const old_lit = litAt(img, empty, old_end);
            const new_lit = litAt(img, empty, new_start);
            const mid_lit = litAt(img, empty, mid);
            std.debug.print("hero3d: trails check: restart: the old path is lit {}, the new one {}, the place it jumped over {}\n", .{ old_lit, new_lit, mid_lit });
            if (!old_lit or !new_lit) self.fail("the paths before and after a pause are not both in the picture", .{});
            if (mid_lit) self.fail("a ribbon joins the path before a pause to the one after it", .{});
        }

        // Soft edges.
        {
            const on = gfx.readImageFile(soft_on_png) orelse return self.unreadable();
            defer on.deinit();
            const off = gfx.readImageFile(soft_off_png) orelse return self.unreadable();
            defer off.deinit();
            const at = pixelOf(self.soft_vp, Vec3.v(5.5, 0, 0), on);
            const roi = Roi{
                .x0 = @intFromFloat(@max(at[0] - 30, 0)),
                .x1 = @intFromFloat(@min(at[0] + 30, @as(f32, @floatFromInt(on.w - 1)))),
                .y0 = @intFromFloat(@max(at[1] - 55, 0)),
                .y1 = @intFromFloat(@min(at[1] + 30, @as(f32, @floatFromInt(on.h - 2)))),
            };
            const s_on = maxStepAlong(on, empty, roi);
            const s_off = maxStepAlong(off, empty, roi);
            std.debug.print("hero3d: trails check: soft edges: the largest step between neighbouring rows along the line where the ribbon cuts the ground is {d:.1} levels with the fade, {d:.1} without it\n", .{ s_on, s_off });
            if (s_off < 100) self.fail("without the fade the ribbon's edge steps by only {d:.1} levels: nothing to compare with", .{s_off});
            if (s_on > 0.5 * s_off) self.fail("with the fade the ribbon still steps by {d:.1} levels where it meets the ground ({d:.1} without)", .{ s_on, s_off });
        }

        // A particle's trail follows the reference's path for the last `trail_lifetime` and not before.
        {
            const img = gfx.readImageFile(probe_png) orelse return self.unreadable();
            defer img.deinit();
            const ent = entity(sim, "probe").?;
            var p = sim.world.get(r3d.GpuParticles3D, ent).?.*;
            p.emitting = true;
            const g = sim.world.get(tr.Transform3D, ent).?;
            const xf = particles.xfOf(m3.Mat4.compose(g.pos, g.rot, g.scale));
            const n: u32 = self.probe_n;
            const dt = self.probe_dt;
            var lit: u32 = 0;
            var total: u32 = 0;
            var old_lit: u32 = 0;
            var old_total: u32 = 0;
            const life_steps: u32 = @intFromFloat(0.4 / dt);
            var k: u32 = 1;
            while (k <= n) : (k += 1) {
                var st = particles.replay(std.heap.page_allocator, p, ent.index, xf, k, dt, &.{}) catch {
                    self.fail("cannot run the CPU reference", .{});
                    return 1;
                };
                defer st.deinit(std.heap.page_allocator);
                const a = st.a[0];
                const px = pixelOf(self.probe_vp, Vec3.v(a[0], a[1], a[2]), img);
                if (k + life_steps >= n + 3) {
                    total += 1;
                    if (litAt(img, empty, px)) lit += 1;
                } else if (k + life_steps + 6 < n) {
                    old_total += 1;
                    if (litAt(img, empty, px)) old_lit += 1;
                }
            }
            std.debug.print("hero3d: trails check: particle trail after {d} steps: {d} of {d} reference positions of the last 0.4 s lit, {d} of {d} older ones lit\n", .{ n, lit, total, old_lit, old_total });
            if (total < 10) self.fail("the reference path has only {d} places in the trail's lifetime", .{total});
            if (lit != total) self.fail("{d} of {d} places the particle was at in the last 0.4 s are not lit", .{ total - lit, total });
            if (old_lit != 0) self.fail("{d} places the particle was at more than 0.4 s before are lit", .{old_lit});
        }

        // The burst on the device against the burst on the CPU.
        {
            const gpu = gfx.readImageFile(cloud_gpu_png) orelse return self.unreadable();
            defer gpu.deinit();
            const cpu_img = gfx.readImageFile(if (self.cloud_cpu_same) cloud_gpu_png else cloud_cpu_png) orelse return self.unreadable();
            defer cpu_img.deinit();
            const energy = energyIn(gpu, empty, whole(gpu));
            const diff = meanAbs(gpu, cpu_img);
            std.debug.print("hero3d: trails check: burst with trails: {d:.0} of energy; the simulation on the CPU differs from the one on the device by {d:.4} levels{s}\n", .{ energy, diff, if (self.cloud_cpu_same) " (one simulation only)" else "" });
            if (energy < 20000) self.fail("the burst's trails are barely in the picture ({d:.0})", .{energy});
            if (diff > 0.05) self.fail("the picture of the burst on the CPU simulation differs from the device's by {d:.4} levels", .{diff});
        }

        // Smoothness.
        for ([_]usize{ 0, 4 }) |base| {
            const steady = self.serie[base + 1];
            std.debug.print("hero3d: trails check: block step (16 x 16 mean, levels) between frames{s}: steady {d:.2} (mean {d:.2}), start {d:.2} (frame {d}), stop {d:.2} (frame {d})\n", .{
                if (base == 4) " under TAA" else "",
                steady.max_step,
                steady.sum_step / @as(f64, @floatFromInt(@max(steady.frames, 1))),
                self.serie[base].max_step,
                self.serie[base].at,
                self.serie[base + 2].max_step,
                self.serie[base + 2].at,
            });
            if (steady.max_step < 0.5) self.fail("the steady trail changes no block by more than {d:.2} levels: nothing to compare with", .{steady.max_step});
            const bound = steady.max_step * 1.1 + 1.0;
            const tv_bound = steady.peak_tv * 1.4 + 0.05;
            std.debug.print("hero3d: trails check: peak mean step over all blocks{s}: steady {d:.3}, start {d:.3}, stop {d:.3}\n", .{ if (base == 4) " under TAA" else "", steady.peak_tv, self.serie[base].peak_tv, self.serie[base + 2].peak_tv });
            for ([_]usize{ 0, 2 }) |i| {
                const s = self.serie[base + i];
                if (s.frames < series_frames - 4) self.fail("the {s} series has only {d} frames", .{ s.name, s.frames });
                if (s.max_step > bound) self.fail("a block jumps by {d:.2} levels between frames {d} and {d} of the trail's {s}, more than the {d:.2} of its steady motion", .{ s.max_step, s.at, s.at + 1, s.name, bound });
                if (s.peak_tv > tv_bound) self.fail("the picture of the trail's {s} changes by {d:.3} levels over all blocks in one frame, more than the {d:.3} of its steady motion", .{ s.name, s.peak_tv, tv_bound });
            }
        }

        // Ghosts: what a moving ribbon leaves ten frames after.
        {
            for (0..(if (gfx.computeAvailable()) @as(usize, 3) else 2)) |k| {
                const a = gfx.readImageFile(ghost_pngs[k][0]) orelse return self.unreadable();
                defer a.deinit();
                const b = gfx.readImageFile(ghost_pngs[k][1]) orelse return self.unreadable();
                defer b.deinit();
                const cc = gfx.readImageFile(ghost_pngs[k][2]) orelse return self.unreadable();
                defer cc.deinit();
                const at = blob(a, cc, whole(a), 40) orelse {
                    self.fail("the moving ribbon is not in the picture ({s})", .{ghost_names[k]});
                    return 1;
                };
                const r: usize = 26;
                const cx: usize = @intFromFloat(at.cx);
                const cy: usize = @intFromFloat(at.cy);
                const roi = Roi{ .x0 = cx -| r, .x1 = @min(cx + r, a.w), .y0 = cy -| r, .y1 = @min(cy + r, a.h) };
                const e_c = energyIn(cc, empty, roi);
                const e_a = @max(energyIn(a, empty, roi) - e_c, 1);
                const e_b = energyIn(b, empty, roi) - e_c;
                const now = blob(b, cc, whole(b), 40);
                const ratio = e_b / e_a;
                std.debug.print("hero3d: trails check: ghost ({s}): the ribbon around ({d:.0}, {d:.0}) holds {d:.0} of energy; ten frames later, with the ribbon at ({d:.0}, {d:.0}), {d:.0} is left there ({d:.3})\n", .{ ghost_names[k], at.cx, at.cy, e_a, if (now) |nw| nw.cx else 0, if (now) |nw| nw.cy else 0, e_b, ratio });
                if (k != 2 and (now == null or @abs(now.?.cx - at.cx) < 40)) self.fail("the moving ribbon did not move ({s})", .{ghost_names[k]});
                if (k != 2 and ratio > 0.3) self.fail("a ghost of {d:.3} of the ribbon's energy is left where it was ten frames before ({s}), more than 0.3", .{ ratio, ghost_names[k] });
                if (k != 0 and self.vel_ribbons[k] == 0) self.fail("under {s} the ribbons were not drawn into the velocity target", .{ghost_names[k]});
                if (k == 0 and self.vel_ribbons[k] != 0) self.fail("without temporal antialiasing the ribbons are drawn into the velocity target", .{});
                if (k != 0) std.debug.print("hero3d: trails check: velocity target: {d} ribbons drawn under {s}\n", .{ self.vel_ribbons[k], ghost_names[k] });
            }
        }

        if (!self.failed) std.debug.print("hero3d: trails check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

const Roi = struct { x0: usize, x1: usize, y0: usize, y1: usize };

/// The width curve of the default look, at `u` of the length.
fn widthAt(u: f32) f32 {
    const c = e.r3d.trail.Look{};
    const x = std.math.clamp(u, 0, 1) * 3;
    const k: usize = @min(@as(usize, @intFromFloat(x)), 2);
    const f = x - @as(f32, @floatFromInt(k));
    return c.width_curve[k] * (1 - f) + c.width_curve[k + 1] * f;
}

fn lumaDelta(img: gfx.Rgba, base: gfx.Rgba, x: usize, y: usize) f32 {
    const o = (y * img.w + x) * 4;
    return lumaAt(img, o) - lumaAt(base, o);
}

/// Whether a pixel within a pixel of `p` is lit.
fn litAt(img: gfx.Rgba, base: gfx.Rgba, p: [2]f32) bool {
    if (p[0] < 1 or p[1] < 1 or p[0] >= @as(f32, @floatFromInt(img.w - 1)) or p[1] >= @as(f32, @floatFromInt(img.h - 41))) return false;
    const x: usize = @intFromFloat(p[0]);
    const y: usize = @intFromFloat(p[1]);
    var best: f32 = 0;
    for (0..3) |j| for (0..3) |i| {
        best = @max(best, lumaDelta(img, base, x + i - 1, y + j - 1));
    };
    return best > lit_thresh;
}

/// The brightness `img` has over `base` in `r`, summed.
fn energyIn(img: gfx.Rgba, base: gfx.Rgba, r: Roi) f32 {
    var sum: f64 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * img.w + x) * 4;
            sum += @max(lumaAt(img, o) - lumaAt(base, o), 0);
        }
    }
    return @floatCast(sum);
}

/// The largest difference in brightness over `base` between a pixel and the one below it, in `r`.
fn maxStepAlong(img: gfx.Rgba, base: gfx.Rgba, r: Roi) f32 {
    var best: f32 = 0;
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * img.w + x) * 4;
            const o2 = ((y + 1) * img.w + x) * 4;
            const d = @abs((lumaAt(img, o2) - lumaAt(base, o2)) - (lumaAt(img, o) - lumaAt(base, o)));
            best = @max(best, d);
        }
    }
    return best;
}

fn whole(img: gfx.Rgba) Roi {
    return .{ .x0 = 0, .x1 = img.w, .y0 = 0, .y1 = img.h };
}

fn entity(sim: *game.Sim, name: []const u8) ?e.ecs.Entity {
    return game.byName(&sim.world, name);
}

/// Starts or stops the recording of a `Trail3D`.
fn emit(sim: *game.Sim, name: []const u8, on: bool) void {
    const ent = entity(sim, name) orelse return;
    if (sim.world.get(r3d.Trail3D, ent)) |t| t.emitting = on;
}

/// Forgets what a trail recorded.
fn reset(sim: *game.Sim, name: []const u8) void {
    const ent = entity(sim, name) orelse return;
    trail.reset(ent);
}

fn enableParticles(sim: *game.Sim, name: []const u8, on: bool) void {
    const ent = entity(sim, name) orelse return;
    if (sim.world.get(r3d.GpuParticles3D, ent)) |p| {
        p.emitting = on;
        p.visible = on;
    }
}

/// Starts the emitter from nothing, visible.
fn start(sim: *game.Sim, name: []const u8) void {
    const ent = entity(sim, name) orelse return;
    particles.restart(ent);
    if (sim.world.get(r3d.GpuParticles3D, ent)) |p| {
        p.emitting = true;
        p.visible = true;
    }
}

fn setStage(on: bool) void {
    _ = gfx.setParticles(on) catch {};
}

fn place(sim: *game.Sim, name: []const u8, at: Vec3) void {
    const ent = entity(sim, name) orelse return;
    sim.world.get(tr.Transform3D, ent).?.pos = at;
}

fn setGlobal(sim: *game.Sim, name: []const u8, at: Vec3) void {
    const ent = entity(sim, name) orelse return;
    sim.world.get(tr.GlobalTransform3D, ent).?.pos = at;
}

fn pixelOf(vp: m3.Mat4, at: Vec3, img: gfx.Rgba) [2]f32 {
    const clip = vp.transform4(at);
    return .{
        (clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w)),
        (1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h)),
    };
}

fn lumaAt(img: gfx.Rgba, o: usize) f32 {
    return 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
}

const Blob = struct { cx: f32, cy: f32, mass: f32, x0: usize, x1: usize, y0: usize, y1: usize };

/// The brightness `img` has over `base` where it is above `thresh` levels: its centroid, its mass and its box. Null when nothing is.
fn blob(img: gfx.Rgba, base: gfx.Rgba, r: Roi, thresh: f32) ?Blob {
    var sx: f64 = 0;
    var sy: f64 = 0;
    var mass: f64 = 0;
    var b = Blob{ .cx = 0, .cy = 0, .mass = 0, .x0 = img.w, .x1 = 0, .y0 = img.h, .y1 = 0 };
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * img.w + x) * 4;
            const d = lumaAt(img, o) - lumaAt(base, o);
            if (d <= thresh) continue;
            sx += @as(f64, d) * @as(f64, @floatFromInt(x));
            sy += @as(f64, d) * @as(f64, @floatFromInt(y));
            mass += d;
            b.x0 = @min(b.x0, x);
            b.x1 = @max(b.x1, x);
            b.y0 = @min(b.y0, y);
            b.y1 = @max(b.y1, y);
        }
    }
    if (mass <= 0) return null;
    b.cx = @floatCast(sx / mass + 0.5);
    b.cy = @floatCast(sy / mass + 0.5);
    b.mass = @floatCast(mass);
    return b;
}

/// The mean brightness of every 16 x 16 block of `img`, row by row. Returns how many there are.
fn blockMeans(img: gfx.Rgba, out: *[max_blocks]f32) usize {
    const bw: usize = @min(img.w / block, 128);
    const bh: usize = @min(img.h / block, 72);
    for (0..bh) |by| for (0..bw) |bx| {
        var sum: f32 = 0;
        for (0..block) |j| for (0..block) |i| {
            sum += lumaAt(img, ((by * block + j) * img.w + bx * block + i) * 4);
        };
        out[by * bw + bx] = sum / (block * block);
    };
    return bw * bh;
}

fn meanAbs(a: gfx.Rgba, b: gfx.Rgba) f32 {
    var sum: f64 = 0;
    for (a.px, b.px) |p, q| sum += @abs(@as(f64, @floatFromInt(p)) - @as(f64, @floatFromInt(q)));
    return @floatCast(sum / @as(f64, @floatFromInt(a.px.len)));
}
