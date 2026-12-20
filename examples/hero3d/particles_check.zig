//! Rendered check of the GPU particles (`--particles-check`, with `--particles-ref` for its reference shot and
//! `--particles-repeat` for the second run; all need a window and a GPU). `checks/particles.scene` is a black room
//! with a still camera and a set of emitters that start switched off: the particles are the only thing that lights
//! a pixel, so the picture is a direct measure of where they are.
//!
//! - No particles: with no emitter running, or the stage switched off, the shot equals the one the default graph (no
//!   stage) takes in the `--particles-ref` run, to the byte; and again after the last particle of a fountain has died.
//! - A probe: one particle shot straight up with gravity is where the discrete fall says it is after 30 steps, in pixels.
//! - A burst: 400 particles in every direction are where the CPU reference puts them (centroid and extent), and the
//!   simulation on the CPU, the fallback, draws the same picture as the one on the GPU.
//! - Collisions: particles dropped on a plane collider come to rest on it, particles that hide on contact are gone, and
//!   without the collider they fall out of the picture.
//! - Local coordinates: an emitter with them takes its particles along when it moves, one without leaves them.
//! - Smoothness: a fountain that starts, moves and stops never changes a 16 x 16 block of the picture by more than what its
//!   steady motion does from one frame to the next.
//! - Repeatable: `--particles-repeat` takes the burst again in a second process and it is the same file, byte for byte.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const r3d = e.r3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const particles = r3d.particles;

pub const scene_text: [:0]const u8 = @embedFile("checks/particles.scene");

const dir = "zig-out/";
const ref_png = dir ++ "particles_ref.png";
const empty_png = dir ++ "particles_empty.png";
const stage_off_png = dir ++ "particles_stage_off.png";
const probe_png = dir ++ "particles_probe.png";
const cloud_gpu_png = dir ++ "particles_cloud_gpu.png";
const cloud_cpu_png = dir ++ "particles_cloud_cpu.png";
const cloud_repeat_png = dir ++ "particles_cloud_repeat.png";
const floor_off_png = dir ++ "particles_floor_off.png";
const floor_on_png = dir ++ "particles_floor_on.png";
const local_a_png = dir ++ "particles_local_a.png";
const local_b_png = dir ++ "particles_local_b.png";
const end_png = dir ++ "particles_end.png";
const series_names = [3][:0]const u8{ dir ++ "particles_s0.png", dir ++ "particles_s1.png", dir ++ "particles_s2.png" };

const probe_steps = 30;
const cloud_steps = 40;
const floor_steps = 90;
const series_frames = 40;

/// Blocks of the smoothness measure.
const block = 16;
const max_blocks = 128 * 72;

const Phase = enum {
    empty,
    stage_off,
    probe,
    cloud_gpu,
    cloud_cpu,
    floor_off,
    floor_on,
    local_a,
    local_b,
    series_start,
    series_steady_wait,
    series_steady,
    series_move,
    series_stop,
    drain,
    end_shot,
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
    cloud_n_cpu: u32 = 0,
    cloud_cpu_same: bool = false,
    floor_vp: m3.Mat4 = m3.Mat4.identity,
    local_vp: m3.Mat4 = m3.Mat4.identity,
    floor_n: u32 = 0,
    serie: [4]Series = undefined,
    cur: usize = 0,

    /// Call once per rendered frame after `r3d.beginFrame`. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            for (&self.serie, [_][]const u8{ "start", "steady", "move", "stop" }) |*s, n| s.* = .{ .name = n };
        }
        if (frames - self.t0 > 2500) {
            self.fail("the check did not finish: stuck in phase {s}", .{@tagName(self.phase)});
            return 1;
        }
        if (self.ref) return self.stepRef(sim);
        self.pk += 1;
        switch (self.phase) {
            .empty => {
                if (self.pk == 3) gfx.requestScreenshot(empty_png);
                if (self.pk == 8) {
                    enable(sim, "probe", true);
                    setStage(false);
                }
                if (self.pk == 40) gfx.requestScreenshot(stage_off_png);
                if (self.pk == 44) {
                    enable(sim, "probe", false);
                    hide(sim, "probe", true);
                    setStage(true);
                    self.go(.stage_off);
                }
            },
            .stage_off => {
                if (self.pk == 20) {
                    hide(sim, "probe", false);
                    start(sim, "probe");
                    self.go(.probe);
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
                    enable(sim, "probe", false);
                    hide(sim, "probe", true);
                    start(sim, "cloud");
                    self.go(.cloud_gpu);
                }
            },
            .cloud_gpu => {
                const info = particles.info(entity(sim, "cloud") orelse return null) orelse return null;
                if (info.steps == cloud_steps and self.cloud_n == 0) {
                    self.cloud_n = info.steps;
                    self.cloud_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(if (self.repeat) cloud_repeat_png else cloud_gpu_png);
                }
                if (self.cloud_n != 0 and self.pk > 10 + cloud_steps) {
                    if (self.repeat) return self.evaluateRepeat();
                    if (!info.on_gpu) {
                        // The device simulates on the CPU already: the two pictures are one.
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
            .floor_off => {
                const info = particles.info(entity(sim, "dropper") orelse return null) orelse return null;
                if (info.steps == floor_steps and self.floor_n == 0) {
                    self.floor_n = info.steps;
                    gfx.requestScreenshot(floor_off_png);
                }
                if (self.floor_n != 0 and self.pk > 10 + floor_steps) {
                    setCollider(sim, true);
                    start(sim, "dropper");
                    start(sim, "hider");
                    self.floor_n = 0;
                    self.go(.floor_on);
                }
            },
            .floor_on => {
                const info = particles.info(entity(sim, "dropper") orelse return null) orelse return null;
                if (info.steps == floor_steps and self.floor_n == 0) {
                    self.floor_n = info.steps;
                    self.floor_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(floor_on_png);
                }
                if (self.floor_n != 0 and self.pk > 10 + floor_steps) {
                    for ([_][]const u8{ "dropper", "hider" }) |n| {
                        enable(sim, n, false);
                        hide(sim, n, true);
                    }
                    setCollider(sim, false);
                    start(sim, "world dot");
                    start(sim, "local dot");
                    self.go(.local_a);
                }
            },
            .local_a => {
                const info = particles.info(entity(sim, "world dot") orelse return null) orelse return null;
                if (info.steps >= 10) {
                    self.local_vp = r3d.render.frame.vp_still;
                    gfx.requestScreenshot(local_a_png);
                    self.go(.local_b);
                }
            },
            .local_b => {
                if (self.pk == 6) for ([_][]const u8{ "world dot", "local dot" }) |n| shift(sim, n, 1.5);
                if (self.pk == 16) gfx.requestScreenshot(local_b_png);
                if (self.pk == 22) {
                    for ([_][]const u8{ "world dot", "local dot" }) |n| {
                        enable(sim, n, false);
                        hide(sim, n, true);
                    }
                    self.go(.series_start);
                }
            },
            .series_start => {
                const s = &self.serie[0];
                if (self.pk == 1) {
                    hide(sim, "fountain", false);
                    start(sim, "fountain");
                }
                self.sample(s);
                if (done(s)) {
                    self.go(.series_steady_wait);
                }
            },
            .series_steady_wait => if (self.pk == 160) self.go(.series_steady),
            .series_steady => {
                const s = &self.serie[1];
                self.sample(s);
                if (done(s)) {
                    self.go(.series_move);
                }
            },
            .series_move => {
                const s = &self.serie[2];
                place(sim, "fountain", Vec3.v(0.04 * @as(f32, @floatFromInt(@min(self.pk, series_frames + 4))), 0, 0));
                self.sample(s);
                if (done(s)) {
                    self.go(.series_stop);
                }
            },
            .series_stop => {
                const s = &self.serie[3];
                if (self.pk == 1) enable(sim, "fountain", false);
                self.sample(s);
                if (done(s)) {
                    self.go(.drain);
                }
            },
            .drain => if (self.pk == 160) {
                place(sim, "fountain", Vec3.v(0, 0, 0));
                self.go(.end_shot);
            },
            .end_shot => {
                if (self.pk == 10) gfx.requestScreenshot(end_png);
                if (self.pk == 16) self.go(.evaluate);
            },
            .evaluate => return self.evaluate(sim),
        }
        return null;
    }

    fn afterCloud(self: *Check, sim: *game.Sim) void {
        hide(sim, "cloud", true);
        enable(sim, "cloud", false);
        start(sim, "dropper");
        start(sim, "hider");
        self.go(.floor_off);
    }

    fn go(self: *Check, p: Phase) void {
        self.phase = p;
        self.pk = 0;
    }

    /// The reference run: the default graph has no stage, so emitters that run draw nothing.
    fn stepRef(self: *Check, sim: *game.Sim) ?u8 {
        self.pk += 1;
        switch (self.pk) {
            1 => {
                for ([_][]const u8{ "probe", "cloud", "fountain" }) |n| start(sim, n);
            },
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
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build, and --particles-ref has to run first)", .{});
        return 1;
    }

    fn evaluateRepeat(self: *Check) u8 {
        const a = gfx.readImageFile(cloud_gpu_png) orelse return self.unreadable();
        defer a.deinit();
        const b = gfx.readImageFile(cloud_repeat_png) orelse return self.unreadable();
        defer b.deinit();
        const same = a.w == b.w and a.h == b.h and std.mem.eql(u8, a.px, b.px);
        std.debug.print("hero3d: particles check: repeat: the burst of a second run equals the first run's to the byte: {}\n", .{same});
        if (!same) self.fail("the burst of the second run differs from the first run's ({d:.4} levels)", .{meanAbs(a, b)});
        if (!self.failed) std.debug.print("hero3d: particles repeat ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn evaluate(self: *Check, sim: *game.Sim) u8 {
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
        const cloud_cpu = gfx.readImageFile(if (self.cloud_cpu_same) cloud_gpu_png else cloud_cpu_png) orelse return self.unreadable();
        defer cloud_cpu.deinit();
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
        for ([_]gfx.Rgba{ empty, stage_off, probe, cloud_gpu, cloud_cpu, floor_off, floor_on, local_a, local_b, end }) |img| {
            if (img.w != ref.w or img.h != ref.h) {
                self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ img.w, img.h, ref.w, ref.h });
                return 1;
            }
        }
        const backend = if (gfx.computeAvailable()) "gpu" else "cpu";
        std.debug.print("hero3d: particles check: simulation on the {s}\n", .{backend});

        // No particles: byte for byte what the graph without the stage draws.
        const same_empty = std.mem.eql(u8, empty.px, ref.px);
        const same_off = std.mem.eql(u8, stage_off.px, ref.px);
        const same_end = std.mem.eql(u8, end.px, empty.px);
        std.debug.print("hero3d: particles check: no particles: equals the graph without the stage: no emitter running {}, stage off with one running {}, after every particle died {}\n", .{ same_empty, same_off, same_end });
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
            std.debug.print("hero3d: particles check: probe after {d} steps: y {d:.4} m, wanted pixel ({d:.1}, {d:.1}), drawn at ({d:.1}, {d:.1}), mass {d:.0}\n", .{ self.probe_n, y, want[0], want[1], got.cx, got.cy, got.mass });
            if (@abs(got.cx - want[0]) > 1.5 or @abs(got.cy - want[1]) > 1.5) self.fail("the probe is drawn at ({d:.1}, {d:.1}) where the fall puts it at ({d:.1}, {d:.1})", .{ got.cx, got.cy, want[0], want[1] });
        }

        // The burst against the CPU reference.
        {
            const ent = entity(sim, "cloud").?;
            var p = sim.world.get(r3d.GpuParticles3D, ent).?.*;
            p.emitting = true;
            const g = sim.world.get(tr.Transform3D, ent).?;
            const xf = particles.xfOf(m3.Mat4.compose(g.pos, g.rot, g.scale));
            const dt: f32 = self.probe_dt;
            var st = particles.replay(std.heap.page_allocator, p, ent.index, xf, self.cloud_n, dt, &.{}) catch {
                self.fail("cannot run the CPU reference", .{});
                return 1;
            };
            defer st.deinit(std.heap.page_allocator);
            var cx: f64 = 0;
            var cy: f64 = 0;
            var n: f64 = 0;
            var x0: f32 = 1e9;
            var x1: f32 = -1e9;
            var y0: f32 = 1e9;
            var y1: f32 = -1e9;
            for (st.a[0..p.amount]) |a| {
                if (a[3] < 0) continue;
                const px = pixelOf(self.cloud_vp, Vec3.v(a[0], a[1], a[2]), cloud_gpu);
                if (px[0] < 0 or px[1] < 0 or px[0] >= @as(f32, @floatFromInt(cloud_gpu.w)) or px[1] >= @as(f32, @floatFromInt(cloud_gpu.h - 40))) continue;
                cx += px[0];
                cy += px[1];
                n += 1;
                x0 = @min(x0, px[0]);
                x1 = @max(x1, px[0]);
                y0 = @min(y0, px[1]);
                y1 = @max(y1, px[1]);
            }
            const gpu = blob(cloud_gpu, empty, .{ .x0 = 0, .x1 = cloud_gpu.w, .y0 = 0, .y1 = cloud_gpu.h - 40 }, 12) orelse {
                self.fail("the burst is not in the picture", .{});
                return 1;
            };
            const cpu_ = blob(cloud_cpu, empty, .{ .x0 = 0, .x1 = cloud_cpu.w, .y0 = 0, .y1 = cloud_cpu.h - 40 }, 12) orelse {
                self.fail("the burst of the CPU simulation is not in the picture", .{});
                return 1;
            };
            x0 = std.math.clamp(x0, 0, @as(f32, @floatFromInt(cloud_gpu.w - 1)));
            x1 = std.math.clamp(x1, 0, @as(f32, @floatFromInt(cloud_gpu.w - 1)));
            y0 = std.math.clamp(y0, 0, @as(f32, @floatFromInt(cloud_gpu.h - 1)));
            y1 = std.math.clamp(y1, 0, @as(f32, @floatFromInt(cloud_gpu.h - 41)));
            const wx: f32 = @floatCast(cx / n);
            const wy: f32 = @floatCast(cy / n);
            // A particle is 0.12 m: 9 pixels across, a little more with its soft edge.
            const r = 0.12 * 0.5 * @as(f32, @floatFromInt(cloud_gpu.h)) / (2 * 10 * @tan(std.math.degreesToRadians(30.0)));
            std.debug.print("hero3d: particles check: burst after {d} steps, {d:.0} alive: reference centroid ({d:.1}, {d:.1}) box x {d:.0}..{d:.0} y {d:.0}..{d:.0}; drawn centroid ({d:.1}, {d:.1}) box x {d}..{d} y {d}..{d}\n", .{ self.cloud_n, n, wx, wy, x0, x1, y0, y1, gpu.cx, gpu.cy, gpu.x0, gpu.x1, gpu.y0, gpu.y1 });
            if (n < 300) self.fail("the reference burst has only {d:.0} particles alive", .{n});
            if (@abs(gpu.cx - wx) > 2.5 or @abs(gpu.cy - wy) > 2.5) self.fail("the burst's centroid is ({d:.1}, {d:.1}), the reference's ({d:.1}, {d:.1})", .{ gpu.cx, gpu.cy, wx, wy });
            const slack = 2 * r + 4;
            if (@as(f32, @floatFromInt(gpu.x0)) < x0 - slack or @as(f32, @floatFromInt(gpu.x1)) > x1 + slack or @as(f32, @floatFromInt(gpu.y0)) < y0 - slack or @as(f32, @floatFromInt(gpu.y1)) > y1 + slack) self.fail("the burst reaches outside the reference's extent", .{});
            if (@as(f32, @floatFromInt(gpu.x0)) > x0 + slack or @as(f32, @floatFromInt(gpu.x1)) < x1 - slack or @as(f32, @floatFromInt(gpu.y0)) > y0 + slack or @as(f32, @floatFromInt(gpu.y1)) < y1 - slack) self.fail("the burst falls short of the reference's extent", .{});
            const diff = meanAbs(cloud_gpu, cloud_cpu);
            std.debug.print("hero3d: particles check: the CPU simulation draws the burst at ({d:.2}, {d:.2}), the GPU's at ({d:.2}, {d:.2}); mean difference {d:.4} levels\n", .{ cpu_.cx, cpu_.cy, gpu.cx, gpu.cy, diff });
            if (@abs(cpu_.cx - gpu.cx) > 0.3 or @abs(cpu_.cy - gpu.cy) > 0.3) self.fail("the CPU and GPU simulations draw the burst at different places", .{});
            if (diff > 0.25) self.fail("the CPU and GPU simulations draw different pictures ({d:.4} levels)", .{diff});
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
            std.debug.print("hero3d: particles check: collisions: without the collider {d:.0} and {d:.0} of mass left and right; with it {d:.0} left (centroid row {d:.1}, resting on the plane at row {d:.1}) and {d:.0} right\n", .{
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
            std.debug.print("hero3d: particles check: local coordinates: the world dot moved {d:.2} px, the local dot {d:.2} px (wanted {d:.2})\n", .{ wb.?.cx - wa.?.cx, lb.?.cx - la.?.cx, moved });
            if (@abs(wb.?.cx - wa.?.cx) > 0.8 or @abs(wb.?.cy - wa.?.cy) > 0.8) self.fail("a particle of an emitter without local coordinates moved with it", .{});
            if (@abs((lb.?.cx - la.?.cx) - moved) > 1.5) self.fail("a particle with local coordinates moved {d:.2} px with its emitter, wanted {d:.2}", .{ lb.?.cx - la.?.cx, moved });
        }

        // Smoothness: starting, moving and stopping change no block more than the fountain does on its own.
        {
            const steady = self.serie[1];
            std.debug.print("hero3d: particles check: block step (16 x 16 mean, levels) between frames: steady {d:.2} (mean {d:.2}), start {d:.2} (frame {d}), move {d:.2} (frame {d}), stop {d:.2} (frame {d})\n", .{
                steady.max_step,
                steady.sum_step / @as(f64, @floatFromInt(@max(steady.frames, 1))),
                self.serie[0].max_step,
                self.serie[0].at,
                self.serie[2].max_step,
                self.serie[2].at,
                self.serie[3].max_step,
                self.serie[3].at,
            });
            if (steady.max_step < 0.5) self.fail("the steady fountain changes no block by more than {d:.2} levels: nothing to compare with", .{steady.max_step});
            const bound = steady.max_step * 1.1 + 1.0;
            const tv_bound = steady.peak_tv * 1.4 + 0.05;
            std.debug.print("hero3d: particles check: peak mean step over all blocks: steady {d:.3}, start {d:.3}, move {d:.3}, stop {d:.3}\n", .{ steady.peak_tv, self.serie[0].peak_tv, self.serie[2].peak_tv, self.serie[3].peak_tv });
            for ([_]usize{ 0, 2, 3 }) |i| {
                const s = self.serie[i];
                if (s.frames < series_frames - 4) self.fail("the {s} series has only {d} frames", .{ s.name, s.frames });
                if (s.max_step > bound) self.fail("a block jumps by {d:.2} levels between frames {d} and {d} of the fountain's {s}, more than the {d:.2} of its steady motion", .{ s.max_step, s.at, s.at + 1, s.name, bound });
                if (s.peak_tv > tv_bound) self.fail("the picture of the fountain's {s} changes by {d:.3} levels over all blocks in one frame, more than the {d:.3} of its steady motion", .{ s.name, s.peak_tv, tv_bound });
            }
        }

        if (!self.failed) std.debug.print("hero3d: particles check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

const Roi = struct { x0: usize, x1: usize, y0: usize, y1: usize };

fn whole(img: gfx.Rgba) Roi {
    return .{ .x0 = 0, .x1 = img.w, .y0 = 0, .y1 = img.h };
}

fn entity(sim: *game.Sim, name: []const u8) ?e.ecs.Entity {
    return game.byName(&sim.world, name);
}

fn enable(sim: *game.Sim, name: []const u8, on: bool) void {
    const ent = entity(sim, name) orelse return;
    if (sim.world.get(r3d.GpuParticles3D, ent)) |p| p.emitting = on;
    if (sim.world.get(r3d.ParticleCollider, ent)) |c| c.enabled = on;
}

fn hide(sim: *game.Sim, name: []const u8, on: bool) void {
    const ent = entity(sim, name) orelse return;
    if (sim.world.get(r3d.GpuParticles3D, ent)) |p| p.visible = !on;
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

fn setCollider(sim: *game.Sim, on: bool) void {
    enable(sim, "floor", on);
}

fn setStage(on: bool) void {
    _ = gfx.setParticles(on) catch {};
}

fn place(sim: *game.Sim, name: []const u8, at: Vec3) void {
    const ent = entity(sim, name) orelse return;
    sim.world.get(tr.Transform3D, ent).?.pos = at;
}

fn shift(sim: *game.Sim, name: []const u8, dx: f32) void {
    const ent = entity(sim, name) orelse return;
    sim.world.get(tr.Transform3D, ent).?.pos.x += dx;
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
