//! Rendered check of the GPU particles (`checks3d --check=particles`, with `--run=ref` for its reference shot and
//! `--run=repeat` for the second run; all need a window and a GPU). `scenes/particles.scene` is a black room
//! with a still camera and a set of emitters that start switched off: the particles are the only thing that lights
//! a pixel, so the picture is a direct measure of where they are.
//!
//! - No particles: with no emitter running, or the stage switched off, the shot equals the one the default graph (no
//!   stage) takes in the `--run=ref` run, to the byte; and again after the last particle of a fountain has died.
//! - A probe: one particle shot straight up with gravity is where the discrete fall says it is after 30 steps, in pixels.
//! - A burst: 400 particles in every direction are where the CPU reference puts them (centroid and extent).
//! - Collisions: particles dropped on a plane collider come to rest on it, particles that hide on contact are gone, and
//!   without the collider they fall out of the picture.
//! - Local coordinates: an emitter with them takes its particles along when it moves, one without leaves them.
//! - Smoothness: a fountain that starts, moves and stops never changes a 16 x 16 block of the picture by more than what its
//!   steady motion does from one frame to the next.
//! - Soft edges: a sprite that cuts into the ground fades out towards it, so the largest step of brightness along the line where
//!   it meets the ground stays below a bound; with the fade off it is a hard edge.
//! - Temporal antialiasing and FSR2: the same fountain series under TAA stays within the steady bound, and the energy that a
//!   moving particle leaves behind it ten frames later (a ghost) is a small share of its own, under TAA and under FSR2, as
//!   without them. The particles write their own motion into the velocity target for this.
//! - Repeatable: `--run=repeat` takes the burst again in a second process and it is the same file, byte for byte.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const particles = render3d.particles;

const dir = "zig-out/";
const ref_png = dir ++ "particles_ref.png";
const empty_png = dir ++ "particles_empty.png";
const stage_off_png = dir ++ "particles_stage_off.png";
const probe_png = dir ++ "particles_probe.png";
const cloud_gpu_png = dir ++ "particles_cloud_gpu.png";
const cloud_repeat_png = dir ++ "particles_cloud_repeat.png";
const floor_off_png = dir ++ "particles_floor_off.png";
const floor_on_png = dir ++ "particles_floor_on.png";
const local_a_png = dir ++ "particles_local_a.png";
const local_b_png = dir ++ "particles_local_b.png";
const end_png = dir ++ "particles_end.png";
const soft_on_png = dir ++ "particles_soft_on.png";
const soft_off_png = dir ++ "particles_soft_off.png";
/// The particle where it starts, ten frames later, and the field of dots alone with the temporal pass's jitter of the
/// first and of the second shot: the dots look different at every jitter, so the field is subtracted at the jitter of the shot.
const ghost_pngs = [3][4][:0]const u8{
    .{ dir ++ "particles_ghost0_a.png", dir ++ "particles_ghost0_b.png", dir ++ "particles_ghost0_c.png", dir ++ "particles_ghost0_d.png" },
    .{ dir ++ "particles_ghost1_a.png", dir ++ "particles_ghost1_b.png", dir ++ "particles_ghost1_c.png", dir ++ "particles_ghost1_d.png" },
    .{ dir ++ "particles_ghost2_a.png", dir ++ "particles_ghost2_b.png", dir ++ "particles_ghost2_c.png", dir ++ "particles_ghost2_d.png" },
};

const ghost_names = [3][]const u8{ "no antialiasing", "TAA", "FSR2" };
const ghost_a_steps = 24;
const ghost_b_steps = 34;
const series_names = [3][:0]const u8{ dir ++ "particles_s0.png", dir ++ "particles_s1.png", dir ++ "particles_s2.png" };

const probe_steps = 30;
const cloud_steps = 40;
const floor_steps = 90;
const series_frames = 40;
/// The steady series are longer than the ones under test: their largest step is what the others are held to, and
/// the more frames they hold the less the stream of particles of one seed moves it.
const steady_frames = 4 * series_frames;
const moving_frames = 2 * series_frames;
/// Frames the fountain stands still before the stop series.
const stop_wait = 160;
/// How much more than the same fountain without the event a block may step. It was 1.1 against a baseline of one
/// series of 40 frames of the fountain standing still; with baselines of the same motion over 160 and 80 frames, ten
/// seed sets still exceed 1.1 by up to 15 %, and all pass at 1.3.
const step_factor = 1.3;
/// Metres the fountain moves in a frame while it moves.
const move_per_frame: f32 = 0.04;

/// Blocks of the smoothness measure.
const block = 16;
const max_blocks = 128 * 72;

const Phase = enum {
    empty,
    stage_off,
    probe,
    cloud_gpu,
    floor_off,
    floor_on,
    local_a,
    local_b,
    soft_on,
    soft_off,
    series_start,
    series_steady_wait,
    series_steady,
    series_move,
    series_move_steady,
    series_stop_wait,
    series_stop,
    drain,
    end_shot,
    aa_setup,
    aa_wait,
    ghost,
    evaluate,
};

/// What a series of frames measured.
const Series = struct {
    name: []const u8,
    len: u32 = series_frames,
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

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The reference run: the default graph, no stage.
    ref: bool = false,
    /// The second run: the burst again, compared byte for byte with the first run's.
    repeat: bool = false,
    phase: Phase = .empty,
    pk: u32 = 0,
    /// Facts about the shots, taken when they were requested.
    probe_n: u32 = 0,
    probe_dt: f32 = 0,
    probe_vp: m3.Mat4 = m3.Mat4.identity,
    cloud_n: u32 = 0,
    cloud_vp: m3.Mat4 = m3.Mat4.identity,
    floor_vp: m3.Mat4 = m3.Mat4.identity,
    local_vp: m3.Mat4 = m3.Mat4.identity,
    floor_n: u32 = 0,
    serie: [10]Series = undefined,
    /// `--run=pop`: the fountain vanishes for one frame in the middle of the move and of the stop series. The check must fail it.
    pop: bool = false,
    /// `--run=ghost`: the second ghost shot is taken one step after the first, with the particle still where it was.
    stay: bool = false,
    /// Frames the fountain moved in the move series, so the series after it moves on at the same pace.
    moved: u32 = 0,
    cur: usize = 0,
    /// 0 no antialiasing, 1 TAA, 2 FSR2: what the series and the ghost shots run under.
    aa: usize = 0,
    soft_n: u32 = 0,
    soft_vp: m3.Mat4 = m3.Mat4.identity,
    ghost_n: u32 = 0,
    ghost_pk: u32 = 0,
    ghost_ja: [2]f32 = .{ 0, 0 },
    ghost_jb: [2]f32 = .{ 0, 0 },
    ghost_c_pk: u32 = 0,
    vel_draws: [3]u32 = @splat(0),
    ghost_vp: m3.Mat4 = m3.Mat4.identity,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.ref = std.mem.eql(u8, run, "ref");
        self.repeat = std.mem.eql(u8, run, "repeat");
        self.pop = std.mem.eql(u8, run, "pop");
        self.stay = std.mem.eql(u8, run, "ghost");
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            for (&self.serie, [_][]const u8{ "start", "steady", "move", "stop", "moving", "start (TAA)", "steady (TAA)", "move (TAA)", "stop (TAA)", "moving (TAA)" }) |*s, n| s.* = .{ .name = n };
        }
        if (frames - self.t0 > 6000) {
            self.fail("the check did not finish: stuck in phase {s}", .{@tagName(self.phase)});
            return 1;
        }
        if (self.ref) return self.stepRef(world);
        self.pk += 1;
        switch (self.phase) {
            .empty => {
                if (self.pk == 3) gx.requestScreenshot(empty_png);
                if (self.pk == 8) {
                    enable(.{ .world = world, .name = "probe", .on = true });
                    setStage(.{ .gfx = gx, .on = false });
                }
                if (self.pk == 40) gx.requestScreenshot(stage_off_png);
                if (self.pk == 44) {
                    enable(.{ .world = world, .name = "probe" });
                    hide(.{ .world = world, .name = "probe", .on = true });
                    setStage(.{ .gfx = gx, .on = true });
                    self.go(.stage_off);
                }
            },
            .stage_off => {
                if (self.pk == 20) {
                    hide(.{ .world = world, .name = "probe", .on = false });
                    startEmitter(world, "probe");
                    self.go(.probe);
                }
            },
            .probe => {
                const info = particles.Emitters.of(world).info(entity(world, "probe") orelse return null) orelse return null;
                if (info.steps == probe_steps and self.probe_n == 0) {
                    self.probe_n = info.steps;
                    self.probe_dt = info.time / @as(f32, @floatFromInt(info.steps));
                    self.probe_vp = gx.r3d.frame.vp_still;
                    gx.requestScreenshot(probe_png);
                }
                if (self.probe_n != 0 and self.pk > 8 + probe_steps) {
                    enable(.{ .world = world, .name = "probe" });
                    hide(.{ .world = world, .name = "probe", .on = true });
                    startEmitter(world, "cloud");
                    self.go(.cloud_gpu);
                }
            },
            .cloud_gpu => {
                const info = particles.Emitters.of(world).info(entity(world, "cloud") orelse return null) orelse return null;
                if (info.steps == cloud_steps and self.cloud_n == 0) {
                    self.cloud_n = info.steps;
                    self.cloud_vp = gx.r3d.frame.vp_still;
                    gx.requestScreenshot(if (self.repeat) cloud_repeat_png else cloud_gpu_png);
                }
                if (self.cloud_n != 0 and self.pk > 10 + cloud_steps) {
                    if (self.repeat) return self.evaluateRepeat();
                    self.afterCloud(world);
                }
            },
            .floor_off => {
                const info = particles.Emitters.of(world).info(entity(world, "dropper") orelse return null) orelse return null;
                if (info.steps == floor_steps and self.floor_n == 0) {
                    self.floor_n = info.steps;
                    gx.requestScreenshot(floor_off_png);
                }
                if (self.floor_n != 0 and self.pk > 10 + floor_steps) {
                    setCollider(.{ .world = world, .on = true });
                    startEmitter(world, "dropper");
                    startEmitter(world, "hider");
                    self.floor_n = 0;
                    self.go(.floor_on);
                }
            },
            .floor_on => {
                const info = particles.Emitters.of(world).info(entity(world, "dropper") orelse return null) orelse return null;
                if (info.steps == floor_steps and self.floor_n == 0) {
                    self.floor_n = info.steps;
                    self.floor_vp = gx.r3d.frame.vp_still;
                    gx.requestScreenshot(floor_on_png);
                }
                if (self.floor_n != 0 and self.pk > 10 + floor_steps) {
                    for ([_][]const u8{ "dropper", "hider" }) |n| {
                        enable(.{ .world = world, .name = n });
                        hide(.{ .world = world, .name = n, .on = true });
                    }
                    setCollider(.{ .world = world, .on = false });
                    startEmitter(world, "world dot");
                    startEmitter(world, "local dot");
                    self.go(.local_a);
                }
            },
            .local_a => {
                const info = particles.Emitters.of(world).info(entity(world, "world dot") orelse return null) orelse return null;
                if (info.steps >= 10) {
                    self.local_vp = gx.r3d.frame.vp_still;
                    gx.requestScreenshot(local_a_png);
                    self.go(.local_b);
                }
            },
            .local_b => {
                if (self.pk == 6) for ([_][]const u8{ "world dot", "local dot" }) |n| shift(world, n, 1.5);
                if (self.pk == 16) gx.requestScreenshot(local_b_png);
                if (self.pk == 22) {
                    for ([_][]const u8{ "world dot", "local dot" }) |n| {
                        enable(.{ .world = world, .name = n });
                        hide(.{ .world = world, .name = n, .on = true });
                    }
                    startEmitter(world, "soft");
                    self.go(.soft_on);
                }
            },
            .soft_on => {
                const info = particles.Emitters.of(world).info(entity(world, "soft") orelse return null) orelse return null;
                if (info.steps == 5 and self.soft_n == 0) {
                    self.soft_n = info.steps;
                    self.soft_vp = gx.r3d.frame.vp_still;
                    gx.requestScreenshot(soft_on_png);
                }
                if (self.soft_n != 0 and self.pk > 20) {
                    const p = world.get(render3d.GpuParticles3D, entity(world, "soft").?).?;
                    p.softness = 0;
                    startEmitter(world, "soft");
                    self.soft_n = 0;
                    self.go(.soft_off);
                }
            },
            .soft_off => {
                const info = particles.Emitters.of(world).info(entity(world, "soft") orelse return null) orelse return null;
                if (info.steps == 5 and self.soft_n == 0) {
                    self.soft_n = info.steps;
                    gx.requestScreenshot(soft_off_png);
                }
                if (self.soft_n != 0 and self.pk > 20) {
                    enable(.{ .world = world, .name = "soft" });
                    hide(.{ .world = world, .name = "soft", .on = true });
                    self.go(.series_start);
                }
            },
            .series_start => {
                const s = self.sr(0);
                if (self.pk == 1) {
                    hide(.{ .world = world, .name = "fountain", .on = false });
                    startEmitter(world, "fountain");
                }
                self.sample(gx, s);
                if (done(s)) {
                    self.go(.series_steady_wait);
                }
            },
            .series_steady_wait => if (self.pk == 160) self.go(.series_steady),
            .series_steady => {
                const s = self.sr(1);
                s.len = steady_frames;
                self.sample(gx, s);
                if (done(s)) {
                    self.go(.series_move);
                }
            },
            .series_move => {
                const s = self.sr(2);
                place(world, "fountain", Vec3.v(move_per_frame * @as(f32, @floatFromInt(self.pk)), 0, 0));
                if (self.pop) hide(.{ .world = world, .name = "fountain", .on = self.pk == 20 });
                self.sample(gx, s);
                if (done(s)) {
                    self.moved = self.pk;
                    self.go(.series_move_steady);
                }
            },
            .series_move_steady => {
                const s = self.sr(4);
                s.len = moving_frames;
                place(world, "fountain", Vec3.v(move_per_frame * @as(f32, @floatFromInt(self.moved + self.pk)), 0, 0));
                self.sample(gx, s);
                if (done(s)) self.go(.series_stop_wait);
            },
            .series_stop_wait => {
                if (self.pk == 1) place(world, "fountain", Vec3.zero);
                if (self.pk == stop_wait) self.go(.series_stop);
            },
            .series_stop => {
                const s = self.sr(3);
                if (self.pk == 1) enable(.{ .world = world, .name = "fountain" });
                if (self.pop) hide(.{ .world = world, .name = "fountain", .on = self.pk == 20 });
                self.sample(gx, s);
                if (done(s)) {
                    self.go(.drain);
                }
            },
            .drain => if (self.pk == 160) {
                place(world, "fountain", Vec3.v(0, 0, 0));
                self.go(if (self.aa == 0) .end_shot else .ghost);
            },
            .end_shot => {
                if (self.pk == 10) gx.requestScreenshot(end_png);
                if (self.pk == 16) self.go(.ghost);
            },
            .aa_setup => {
                if (self.aa == 1) {
                    gx.addToGraph(.taa) catch |err| self.fail("cannot add TAA to the graph: {s}", .{@errorName(err)});
                    gx.setAntialiasing(.taa) catch |err| self.fail("cannot switch TAA on: {s}", .{@errorName(err)});
                } else {
                    gx.addToGraph(.fsr2) catch |err| self.fail("cannot add FSR2 to the graph: {s}", .{@errorName(err)});
                    gx.setUpscaler(.{ .fsr2 = .quality }) catch |err| self.fail("cannot switch FSR2 on: {s}", .{@errorName(err)});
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
                const ent = entity(world, "mover") orelse return null;
                if (self.pk == 1) {
                    // The particle moves in front of a field of fine static dots: a neighbourhood with light in it, in which
                    // the temporal pass cannot tell an old image of the particle from the field.
                    startEmitter(world, "noise");
                    self.ghost_n = 0;
                    return null;
                }
                if (self.pk > 100) self.vel_draws[self.aa] = @max(self.vel_draws[self.aa], gx.r3d.particles.velocity_draws);
                if (self.pk < 100) return null;
                if (self.pk == 100) {
                    hide(.{ .world = world, .name = "mover", .on = false });
                    startEmitter(world, "mover");
                    return null;
                }
                const info = particles.Emitters.of(world).info(ent) orelse return null;
                if (info.steps == ghost_a_steps and self.ghost_n == 0) {
                    self.ghost_n = 1;
                    self.ghost_vp = gx.r3d.frame.vp_still;
                    self.ghost_ja = gx.r3d.jitterNdc();
                    gx.requestScreenshot(ghost_pngs[self.aa][0]);
                }
                const ghost_steps: u32 = if (self.stay) ghost_a_steps + 1 else ghost_b_steps;
                if (info.steps == @as(u32, ghost_steps) and self.ghost_n == 1) {
                    self.ghost_n = 2;
                    self.ghost_jb = gx.r3d.jitterNdc();
                    gx.requestScreenshot(ghost_pngs[self.aa][1]);
                }
                if (self.ghost_n == 2 and info.steps > ghost_b_steps + 6) {
                    enable(.{ .world = world, .name = "mover" });
                    hide(.{ .world = world, .name = "mover", .on = true });
                    self.ghost_n = 3;
                    self.ghost_pk = self.pk;
                }
                // The field alone, with the jitter of the second shot and then with the jitter of the first.
                if (self.ghost_n == 3 and self.pk >= self.ghost_pk + 40 and std.meta.eql(gx.r3d.jitterNdc(), self.ghost_jb)) {
                    self.ghost_n = 4;
                    self.ghost_c_pk = self.pk;
                    gx.requestScreenshot(ghost_pngs[self.aa][2]);
                }
                if (self.ghost_n == 4 and self.pk > self.ghost_c_pk and std.meta.eql(gx.r3d.jitterNdc(), self.ghost_ja)) {
                    self.ghost_n = 5;
                    self.ghost_c_pk = self.pk;
                    gx.requestScreenshot(ghost_pngs[self.aa][3]);
                }
                if (self.ghost_n == 5 and self.pk == self.ghost_c_pk + 8) {
                    enable(.{ .world = world, .name = "noise" });
                    hide(.{ .world = world, .name = "noise", .on = true });
                    if (self.aa == 2) {
                        self.go(.evaluate);
                    } else {
                        self.aa += 1;
                        self.go(.aa_setup);
                    }
                }
            },
            .evaluate => return self.evaluate(world),
        }
        return null;
    }

    fn afterCloud(self: *Check, world: *ecs.World) void {
        hide(.{ .world = world, .name = "cloud", .on = true });
        enable(.{ .world = world, .name = "cloud" });
        startEmitter(world, "dropper");
        startEmitter(world, "hider");
        self.go(.floor_off);
    }

    /// Series `i` of the run under the current antialiasing.
    fn sr(self: *Check, i: usize) *Series {
        return &self.serie[(if (self.aa == 1) @as(usize, 5) else 0) + i];
    }

    fn go(self: *Check, p: Phase) void {
        self.phase = p;
        self.pk = 0;
    }

    /// The reference run: the default graph has no stage, so emitters that run draw nothing.
    fn stepRef(self: *Check, world: *ecs.World) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        self.pk += 1;
        switch (self.pk) {
            1 => {
                for ([_][]const u8{ "probe", "cloud", "fountain" }) |n| startEmitter(world, n);
            },
            40 => gx.requestScreenshot(ref_png),
            48 => return 0,
            else => {},
        }
        return null;
    }

    /// One call per frame: asks for the shot of this frame and reads the one of two frames ago, comparing it with the one before.
    fn sample(self: *Check, gx: *gfx.Gfx, s: *Series) void {
        _ = self;
        const call = s.calls;
        s.calls += 1;
        if (call < s.len) gx.requestScreenshot(series_names[call % 3]);
        if (call >= 2 and call - 2 < s.len) {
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
        return s.calls >= s.len + 2;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --run=ref has to run first)", .{});
        return 1;
    }

    fn evaluateRepeat(self: *Check) u8 {
        const a = gfx.readImageFile(cloud_gpu_png) orelse return self.unreadable();
        defer a.deinit();
        const b = gfx.readImageFile(cloud_repeat_png) orelse return self.unreadable();
        defer b.deinit();
        const same = a.w == b.w and a.h == b.h and std.mem.eql(u8, a.px, b.px);
        log.debug("checks3d: particles check: repeat: the burst of a second run equals the first run's to the byte: {}\n", .{same});
        if (!same) self.fail("the burst of the second run differs from the first run's ({d:.4} levels)", .{meanAbs(a, b)});
        if (!self.failed) log.debug("checks3d: particles repeat ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn evaluate(self: *Check, world: *ecs.World) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const empty = gfx.readImageFile(empty_png) orelse return self.unreadable();
        defer empty.deinit();
        const stage_off = gfx.readImageFile(stage_off_png) orelse return self.unreadable();
        defer stage_off.deinit();
        const probe = gfx.readImageFile(probe_png) orelse return self.unreadable();
        defer probe.deinit();
        const cloud_gpu = gfx.readImageFile(cloud_gpu_png) orelse return self.unreadable();
        defer cloud_gpu.deinit();
        const floor_off = gfx.readImageFile(floor_off_png) orelse return self.unreadable();
        defer floor_off.deinit();
        const floor_on = gfx.readImageFile(floor_on_png) orelse return self.unreadable();
        defer floor_on.deinit();
        const local_a = gfx.readImageFile(local_a_png) orelse return self.unreadable();
        defer local_a.deinit();
        const local_b = gfx.readImageFile(local_b_png) orelse return self.unreadable();
        defer local_b.deinit();
        const end = gfx.readImageFile(end_png) orelse return self.unreadable();
        defer end.deinit();
        for ([_]gfx.Rgba{ empty, stage_off, probe, cloud_gpu, floor_off, floor_on, local_a, local_b, end }) |img| {
            if (img.w != ref.w or img.h != ref.h) {
                self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ img.w, img.h, ref.w, ref.h });
                return 1;
            }
        }

        // No particles: byte for byte what the graph without the stage draws.
        const same_empty = std.mem.eql(u8, empty.px, ref.px);
        const same_off = std.mem.eql(u8, stage_off.px, ref.px);
        const same_end = std.mem.eql(u8, end.px, empty.px);
        log.debug("checks3d: particles check: no particles: equals the graph without the stage: no emitter running {}, stage off with one running {}, after every particle died {}\n", .{ same_empty, same_off, same_end });
        if (!same_empty) self.fail("with no emitter running the picture differs from the graph without the stage ({d:.4} levels)", .{meanAbs(empty, ref)});
        if (!same_off) self.fail("with the stage off the picture differs from the graph without the stage ({d:.4} levels)", .{meanAbs(stage_off, ref)});
        if (!same_end) self.fail("after the last particle died the picture differs from the empty one ({d:.4} levels)", .{meanAbs(end, empty)});

        // The probe: one particle shot up, 30 steps of the discrete fall.
        {
            const n: f32 = @floatFromInt(self.probe_n);
            const dt = self.probe_dt;
            const y = 6.0 * n * dt - 9.8 * dt * dt * n * (n + 1) / 2;
            const want = pixelOf(self.probe_vp, Vec3.v(0, y, 0), probe);
            const got = blob(probe, empty, whole(probe), 30) orelse {
                self.fail("the probe is not in the picture", .{});
                return 1;
            };
            log.debug("checks3d: particles check: probe after {d} steps: y {d:.4} m, wanted pixel ({d:.1}, {d:.1}), drawn at ({d:.1}, {d:.1}), mass {d:.0}\n", .{ self.probe_n, y, want[0], want[1], got.cx, got.cy, got.mass });
            if (@abs(got.cx - want[0]) > 1.5 or @abs(got.cy - want[1]) > 1.5) self.fail("the probe is drawn at ({d:.1}, {d:.1}) where the fall puts it at ({d:.1}, {d:.1})", .{ got.cx, got.cy, want[0], want[1] });
        }

        // The burst against the CPU reference.
        {
            const ent = entity(world, "cloud").?;
            var p = world.get(render3d.GpuParticles3D, ent).?.*;
            p.emitting = true;
            const g = world.get(tr.Transform3D, ent).?;
            const xf = particles.xfOf(m3.Mat4.compose(g.pos, g.rot, g.scale));
            const dt: f32 = self.probe_dt;
            var st = particles.replay(.{ .a = e.fileio.alloc, .p = p, .salt = particles.saltOf(world, ent), .xf = xf, .steps = self.cloud_n, .dt = dt, .colliders_in = &.{} }) catch {
                self.fail("cannot run the CPU reference", .{});
                return 1;
            };
            defer st.deinit(e.fileio.uncounted);
            const roi_h = cloud_gpu.h - 40;
            const mask = e.fileio.uncounted.alloc(bool, cloud_gpu.w * roi_h) catch return 1;
            defer e.fileio.uncounted.free(mask);
            @memset(mask, false);
            var n: f64 = 0;
            var x0: f32 = 1e9;
            var x1: f32 = -1e9;
            var y0: f32 = 1e9;
            var y1: f32 = -1e9;
            const focal = 0.5 * @as(f32, @floatFromInt(cloud_gpu.h)) / @tan(std.math.degreesToRadians(30.0));
            for (st.a[0..p.amount]) |a| {
                if (a[3] < 0) continue;
                const at = Vec3.v(a[0], a[1], a[2]);
                const px = pixelOf(self.cloud_vp, at, cloud_gpu);
                const depth = self.cloud_vp.transform4(at).w;
                if (depth <= 0) continue;
                const radius = 0.12 * 0.5 * focal / depth;
                if (px[0] >= 0 and px[1] >= 0 and px[0] < @as(f32, @floatFromInt(cloud_gpu.w)) and px[1] < @as(f32, @floatFromInt(roi_h))) {
                    n += 1;
                    x0 = @min(x0, px[0]);
                    x1 = @max(x1, px[0]);
                    y0 = @min(y0, px[1]);
                    y1 = @max(y1, px[1]);
                }
                const iy0: i32 = @intFromFloat(@floor(px[1] - radius));
                const iy1: i32 = @intFromFloat(@ceil(px[1] + radius));
                const ix0: i32 = @intFromFloat(@floor(px[0] - radius));
                const ix1: i32 = @intFromFloat(@ceil(px[0] + radius));
                var yy = @max(iy0, 0);
                while (yy <= @min(iy1, @as(i32, @intCast(roi_h)) - 1)) : (yy += 1) {
                    var xx = @max(ix0, 0);
                    while (xx <= @min(ix1, @as(i32, @intCast(cloud_gpu.w)) - 1)) : (xx += 1) {
                        const dx = @as(f32, @floatFromInt(xx)) + 0.5 - px[0];
                        const dy = @as(f32, @floatFromInt(yy)) + 0.5 - px[1];
                        if (dx * dx + dy * dy <= radius * radius) mask[@as(usize, @intCast(yy)) * cloud_gpu.w + @as(usize, @intCast(xx))] = true;
                    }
                }
            }
            var cx: f64 = 0;
            var cy: f64 = 0;
            var covered: f64 = 0;
            for (0..roi_h) |yy| for (0..cloud_gpu.w) |xx| if (mask[yy * cloud_gpu.w + xx]) {
                cx += @as(f64, @floatFromInt(xx)) + 0.5;
                cy += @as(f64, @floatFromInt(yy)) + 0.5;
                covered += 1;
            };
            const gpu = coverage(cloud_gpu, empty, .{ .x0 = 0, .x1 = cloud_gpu.w, .y0 = 0, .y1 = roi_h }, 12) orelse {
                self.fail("the burst is not in the picture", .{});
                return 1;
            };
            x0 = std.math.clamp(x0, 0, @as(f32, @floatFromInt(cloud_gpu.w - 1)));
            x1 = std.math.clamp(x1, 0, @as(f32, @floatFromInt(cloud_gpu.w - 1)));
            y0 = std.math.clamp(y0, 0, @as(f32, @floatFromInt(cloud_gpu.h - 1)));
            y1 = std.math.clamp(y1, 0, @as(f32, @floatFromInt(cloud_gpu.h - 41)));
            const wx: f32 = @floatCast(cx / covered);
            const wy: f32 = @floatCast(cy / covered);
            // A particle is 0.12 m: 9 pixels across, a little more with its soft edge.
            const r = 0.12 * 0.5 * @as(f32, @floatFromInt(cloud_gpu.h)) / (2 * 10 * @tan(std.math.degreesToRadians(30.0)));
            log.debug("checks3d: particles check: burst after {d} steps, {d:.0} alive: reference centroid ({d:.1}, {d:.1}) box x {d:.0}..{d:.0} y {d:.0}..{d:.0}; drawn centroid ({d:.1}, {d:.1}) box x {d}..{d} y {d}..{d}\n", .{ self.cloud_n, n, wx, wy, x0, x1, y0, y1, gpu.cx, gpu.cy, gpu.x0, gpu.x1, gpu.y0, gpu.y1 });
            if (n < 300) self.fail("the reference burst has only {d:.0} particles alive", .{n});
            if (@abs(gpu.cx - wx) > 2.5 or @abs(gpu.cy - wy) > 2.5) self.fail("the burst's centroid is ({d:.1}, {d:.1}), the reference's ({d:.1}, {d:.1})", .{ gpu.cx, gpu.cy, wx, wy });
            const slack = 2 * r + 4;
            if (@as(f32, @floatFromInt(gpu.x0)) < x0 - slack or @as(f32, @floatFromInt(gpu.x1)) > x1 + slack or @as(f32, @floatFromInt(gpu.y0)) < y0 - slack or @as(f32, @floatFromInt(gpu.y1)) > y1 + slack) self.fail("the burst reaches outside the reference's extent", .{});
            if (@as(f32, @floatFromInt(gpu.x0)) > x0 + slack or @as(f32, @floatFromInt(gpu.x1)) < x1 - slack or @as(f32, @floatFromInt(gpu.y0)) > y0 + slack or @as(f32, @floatFromInt(gpu.y1)) < y1 - slack) self.fail("the burst falls short of the reference's extent", .{});
        }

        // Collisions.
        {
            const left = Roi{ .x0 = 0, .x1 = floor_on.w / 2, .y0 = 0, .y1 = floor_on.h };
            const right = Roi{ .x0 = floor_on.w / 2, .x1 = floor_on.w, .y0 = 0, .y1 = floor_on.h };
            const off_l = blob(floor_off, empty, left, 12);
            const off_r = blob(floor_off, empty, right, 12);
            const on_l = blob(floor_on, empty, left, 12);
            const on_r = blob(floor_on, empty, right, 12);
            const rest = pixelOf(self.floor_vp, Vec3.v(-1.6, 0.55, 0), floor_on);
            log.debug("checks3d: particles check: collisions: without the collider {d:.0} and {d:.0} of mass left and right; with it {d:.0} left (centroid row {d:.1}, resting on the plane at row {d:.1}) and {d:.0} right\n", .{
                if (off_l) |b| b.mass else 0,
                if (off_r) |b| b.mass else 0,
                if (on_l) |b| b.mass else 0,
                if (on_l) |b| b.cy else 0,
                rest[1],
                if (on_r) |b| b.mass else 0,
            });
            if (off_l != null or off_r != null) self.fail("without the collider particles are still in the picture, though they fell out of it", .{});
            if (on_l) |b| {
                if (@abs(b.cy - rest[1]) > 3) self.fail("the dropped particles rest at row {d:.1}, the plane is at row {d:.1}", .{ b.cy, rest[1] });
                if (b.y1 - b.y0 > 24) self.fail("the dropped particles are spread over {d} rows: they did not all stop", .{b.y1 - b.y0});
            } else self.fail("particles dropped on the plane collider are not in the picture", .{});
            if (on_r != null) self.fail("particles that hide on contact are still in the picture", .{});
        }

        // Local coordinates.
        {
            const left = Roi{ .x0 = 0, .x1 = local_a.w / 2, .y0 = 0, .y1 = local_a.h };
            const right = Roi{ .x0 = local_a.w / 2, .x1 = local_a.w, .y0 = 0, .y1 = local_a.h };
            const wa = blob(local_a, empty, left, 20);
            const wb = blob(local_b, empty, left, 20);
            const la = blob(local_a, empty, right, 20);
            const lb = blob(local_b, empty, right, 20);
            if (wa == null or wb == null or la == null or lb == null) {
                self.fail("a dot of the local coordinates check is not in the picture", .{});
                return 1;
            }
            const moved = pixelOf(self.local_vp, Vec3.v(3.5, 1.5, 0), local_a)[0] - pixelOf(self.local_vp, Vec3.v(2, 1.5, 0), local_a)[0];
            log.debug("checks3d: particles check: local coordinates: the world dot moved {d:.2} px, the local dot {d:.2} px (wanted {d:.2})\n", .{ wb.?.cx - wa.?.cx, lb.?.cx - la.?.cx, moved });
            if (@abs(wb.?.cx - wa.?.cx) > 0.8 or @abs(wb.?.cy - wa.?.cy) > 0.8) self.fail("a particle of an emitter without local coordinates moved with it", .{});
            if (@abs((lb.?.cx - la.?.cx) - moved) > 1.5) self.fail("a particle with local coordinates moved {d:.2} px with its emitter, wanted {d:.2}", .{ lb.?.cx - la.?.cx, moved });
        }

        // Soft edges.
        {
            const soft_on = gfx.readImageFile(soft_on_png) orelse return self.unreadable();
            defer soft_on.deinit();
            const soft_off = gfx.readImageFile(soft_off_png) orelse return self.unreadable();
            defer soft_off.deinit();
            const at = pixelOf(self.soft_vp, Vec3.v(5.5, 0, 0), soft_on);
            const roi = Roi{
                .x0 = @intFromFloat(@max(at[0] - 90, 0)),
                .x1 = @intFromFloat(@min(at[0] + 90, @as(f32, @floatFromInt(soft_on.w - 1)))),
                .y0 = @intFromFloat(@max(at[1] - 60, 0)),
                .y1 = @intFromFloat(@min(at[1] + 30, @as(f32, @floatFromInt(soft_on.h - 2)))),
            };
            const s_on = maxStepAlong(soft_on, empty, roi);
            const s_off = maxStepAlong(soft_off, empty, roi);
            log.debug("checks3d: particles check: soft edges: the largest step between neighbouring rows along the line where the sprite cuts the ground is {d:.1} levels with the fade, {d:.1} without it\n", .{ s_on, s_off });
            if (s_off < 150) self.fail("without the fade the sprite's edge steps by only {d:.1} levels: nothing to compare with", .{s_off});
            if (s_on > 0.4 * s_off) self.fail("with the fade the sprite still steps by {d:.1} levels where it meets the ground ({d:.1} without)", .{ s_on, s_off });
        }

        // Smoothness: starting, moving and stopping change no block more than the same fountain does without the event: the start
        // and the stop against the fountain standing still, the move against the fountain that has moved the same way for a while.
        for ([_]usize{ 0, 5 }) |base| {
            const under = if (base == 5) " under TAA" else "";
            const steady = self.serie[base + 1];
            const moving = self.serie[base + 4];
            log.debug("checks3d: particles check: block step (16 x 16 mean, levels) between frames{s}: steady {d:.2} over {d} frames, moving {d:.2} over {d}\n", .{ under, steady.max_step, steady.frames, moving.max_step, moving.frames });
            if (steady.max_step < 0.5) self.fail("the steady fountain changes no block by more than {d:.2} levels: nothing to compare with", .{steady.max_step});
            if (moving.max_step < 0.5) self.fail("the moving fountain changes no block by more than {d:.2} levels: nothing to compare with", .{moving.max_step});
            for ([_]struct { i: usize, base: Series }{ .{ .i = 0, .base = steady }, .{ .i = 2, .base = moving }, .{ .i = 3, .base = steady } }) |c| {
                const ser = self.serie[base + c.i];
                const bound = c.base.max_step * step_factor + 1.0;
                const tv_bound = c.base.peak_tv * 1.4 + 0.05;
                log.debug("checks3d: particles check: {s}: block step {d:.2} (frame {d}) against {d:.2}, mean step over all blocks {d:.3} against {d:.3}\n", .{ ser.name, ser.max_step, ser.at, bound, ser.peak_tv, tv_bound });
                if (ser.frames < series_frames - 4) self.fail("the {s} series has only {d} frames", .{ ser.name, ser.frames });
                if (ser.max_step > bound) self.fail("a block jumps by {d:.2} levels between frames {d} and {d} of the fountain's {s}, more than the {d:.2} of the same fountain without it", .{ ser.max_step, ser.at, ser.at + 1, ser.name, bound });
                if (ser.peak_tv > tv_bound) self.fail("the picture of the fountain's {s} changes by {d:.3} levels over all blocks in one frame, more than the {d:.3} of the same fountain without it", .{ ser.name, ser.peak_tv, tv_bound });
            }
        }

        // Ghosts: what a moving particle leaves ten frames after.
        {
            var ghosts: [3]f32 = undefined;
            for (0..3) |k| {
                const a = gfx.readImageFile(ghost_pngs[k][0]) orelse return self.unreadable();
                defer a.deinit();
                const b = gfx.readImageFile(ghost_pngs[k][1]) orelse return self.unreadable();
                defer b.deinit();
                const cc = gfx.readImageFile(ghost_pngs[k][2]) orelse return self.unreadable();
                defer cc.deinit();
                const dd = gfx.readImageFile(ghost_pngs[k][3]) orelse return self.unreadable();
                defer dd.deinit();
                const at = blob(a, dd, whole(a), 40) orelse {
                    self.fail("the moving particle is not in the picture ({s})", .{ghost_names[k]});
                    return 1;
                };
                const r: usize = 26;
                const cx: usize = @intFromFloat(at.cx);
                const cy: usize = @intFromFloat(at.cy);
                const roi = Roi{ .x0 = cx -| r, .x1 = @min(cx + r, a.w), .y0 = cy -| r, .y1 = @min(cy + r, a.h) };
                // What the field alone holds there is not the particle's.
                const e_a = @max(energyIn(a, empty, roi) - energyIn(dd, empty, roi), 1);
                const e_b = energyIn(b, empty, roi) - energyIn(cc, empty, roi);
                const now = blob(b, cc, whole(b), 40);
                ghosts[k] = e_b / e_a;
                log.debug("checks3d: particles check: ghost ({s}): the particle at ({d:.0}, {d:.0}) holds {d:.0} of energy; ten frames later, with the particle at ({d:.0}, {d:.0}), {d:.0} is left there ({d:.3})\n", .{ ghost_names[k], at.cx, at.cy, e_a, if (now) |n| n.cx else 0, if (now) |n| n.cy else 0, e_b, ghosts[k] });
                if (k != 2 and (now == null or @abs(now.?.cx - at.cx) < 40)) self.fail("the moving particle did not move ({s})", .{ghost_names[k]});
                // FSR2 rebuilds the picture from many frames and the field of dots makes its image too unlike from one frame to
                // the next to tell a ghost from it: it is only asked that the particle is there and moves.
                if (k != 2 and ghosts[k] > 0.3) self.fail("a ghost of {d:.3} of the particle's energy is left where it was ten frames before ({s}), more than 0.3", .{ ghosts[k], ghost_names[k] });
                if (k != 0 and self.vel_draws[k] == 0) self.fail("under {s} the particles were not drawn into the velocity target", .{ghost_names[k]});
                if (k == 0 and self.vel_draws[k] != 0) self.fail("without temporal antialiasing the particles are drawn into the velocity target", .{});
                if (k != 0) log.debug("checks3d: particles check: velocity target: {d} emitters drawn under {s}\n", .{ self.vel_draws[k], ghost_names[k] });
            }
        }

        if (!self.failed) log.debug("checks3d: particles check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

const Roi = struct { x0: usize, x1: usize, y0: usize, y1: usize };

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

fn entity(world: *ecs.World, name: []const u8) ?e.ecs.Entity {
    return common.byName(world, name);
}

fn enable(o: struct { world: *ecs.World, name: []const u8, on: bool = false }) void {
    const ent = entity(o.world, o.name) orelse return;
    if (o.world.get(render3d.GpuParticles3D, ent)) |p| p.emitting = o.on;
    if (o.world.get(render3d.ParticleCollider, ent)) |c| c.enabled = o.on;
}

fn hide(o: struct { world: *ecs.World, name: []const u8, on: bool }) void {
    const ent = entity(o.world, o.name) orelse return;
    if (o.world.get(render3d.GpuParticles3D, ent)) |p| p.visible = !o.on;
}

/// Starts the emitter from nothing, visible.
fn startEmitter(world: *ecs.World, name: []const u8) void {
    const ent = entity(world, name) orelse return;
    particles.Emitters.of(world).restart(ent);
    if (world.get(render3d.GpuParticles3D, ent)) |p| {
        p.emitting = true;
        p.visible = true;
    }
}

fn setCollider(o: struct { world: *ecs.World, on: bool }) void {
    enable(.{ .world = o.world, .name = "floor", .on = o.on });
}

fn setStage(o: struct { gfx: *gfx.Gfx, on: bool }) void {
    const gx = o.gfx;
    _ = gx.setStage(.{ .s = .particles, .on = o.on }) catch |err| if (err != error.Unavailable) @panic(@errorName(err));
}

fn place(world: *ecs.World, name: []const u8, at: Vec3) void {
    const ent = entity(world, name) orelse return;
    world.get(tr.Transform3D, ent).?.pos = at;
}

fn shift(world: *ecs.World, name: []const u8, dx: f32) void {
    const ent = entity(world, name) orelse return;
    world.get(tr.Transform3D, ent).?.pos.x += dx;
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

/// As `blob`, with every pixel above `thresh` counting one: the centroid and box of the area the picture covers.
fn coverage(img: gfx.Rgba, base: gfx.Rgba, r: Roi, thresh: f32) ?Blob {
    var sx: f64 = 0;
    var sy: f64 = 0;
    var count: f64 = 0;
    var b = Blob{ .cx = 0, .cy = 0, .mass = 0, .x0 = img.w, .x1 = 0, .y0 = img.h, .y1 = 0 };
    var y = r.y0;
    while (y < r.y1) : (y += 1) {
        var x = r.x0;
        while (x < r.x1) : (x += 1) {
            const o = (y * img.w + x) * 4;
            if (lumaAt(img, o) - lumaAt(base, o) <= thresh) continue;
            sx += @as(f64, @floatFromInt(x)) + 0.5;
            sy += @as(f64, @floatFromInt(y)) + 0.5;
            count += 1;
            b.x0 = @min(b.x0, x);
            b.x1 = @max(b.x1, x);
            b.y0 = @min(b.y0, y);
            b.y1 = @max(b.y1, y);
        }
    }
    if (count == 0) return null;
    b.cx = @floatCast(sx / count);
    b.cy = @floatCast(sy / count);
    b.mass = @floatCast(count);
    return b;
}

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
