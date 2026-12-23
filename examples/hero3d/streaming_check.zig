//! Asset streaming: the demo world and the rendered check (`--streaming`, `--streaming-check` and `--streaming-ref`;
//! the checks need a window and a GPU).
//!
//! The world is a road 900 m long with a station of props every 90 m, from the models of `assets/props`, seen
//! by a camera with a far plane of 80 m. All the models of the world together hold more than the memory budget of
//! the streaming settings, the camera walks the road at 30 m/s and the streamer holds what is near.
//!
//! `--streaming-ref` runs the same walk with streaming off (every model loaded at the start) and writes what it
//! saw. `--streaming-check` walks with streaming on:
//!
//! - Budget: what the streamed models hold never goes over the budget, and the world they come from is bigger.
//! - Present: every prop whose bounds are within the far plane of the camera has its model at that moment (so it
//!   cannot pop into view), and the first time a model is there it is at least a margin ahead of the far plane.
//! - Frames: no frame of the walk is longer than a bound, and the main thread spends at most a bound of a frame
//!   on streaming, while models read and decode on the workers.
//! - Free: with the camera far from the road everything is freed, and the loads and unloads of the walk happened.
//! - Pop: the camera walks the road back looking the other way; shots of 12 frames in a row, where stations come
//!   in at the far plane and where the textures of the near ones grow, are compared with the shots of the
//!   reference run, in blocks of 16 x 16 pixels: no block differs from the reference by more than a bound, and no
//!   block steps from one frame to the next by more than the reference steps plus a bound.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const m3 = e.math3d;
const stm = e.sokol.time;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const streaming = render3d.streaming;

pub const scene_text: [:0]const u8 = @embedFile("checks/streaming.scene");

const dir = "zig-out/";
const ref_txt = dir ++ "streaming_ref.txt";

pub const stations = 10;
pub const spacing: f32 = 90;
/// Metres the camera moves in a frame: 30 m/s.
pub const step_m: f32 = 0.5;
/// The far plane of the camera of the scene.
const far: f32 = 80;
const props_per_station = 5;

const models = [_][]const u8{
    "props/arch.glb",
    "props/boulder_moss.glb",
    "props/crystal_cluster.glb",
    "props/lantern_shrine.glb",
    "props/mirror_cube.glb",
    "props/pillar_broken.glb",
    "props/root_tree.glb",
    "props/training_dummy.glb",
};

const load_radius_m: f32 = 130;

/// The streaming settings of the demo and the check.
pub fn settings(budget_mb: f32) render3d.streaming.Settings {
    return .{ .enabled = true, .memory_budget_mb = budget_mb, .load_radius = load_radius_m, .unload_radius = 170, .max_jobs = 2 };
}

pub const default_budget_mb: f32 = 200;

const Prop = struct { ent: e.ecs.Entity, path: []const u8, pos: Vec3, radius: f32, was_there: bool = false, was_wanted: bool = false };
var props: [stations * props_per_station]Prop = undefined;
var n_props: usize = 0;

/// Spawns the stations. A prop is a model in a spot; the same model stands in several stations, so the world has
/// 50 props of 8 models.
pub fn populate(sim: *game.Sim) void {
    var radius: [models.len]f32 = undefined;
    for (models, 0..) |path, i| {
        radius[i] = 4;
        if (render3d.model.Model.load(e.fileio.alloc, path)) |md| {
            var m = md;
            radius[i] = m.bounds.extents().length();
            m.deinit();
        } else |_| {}
    }
    // The ground in tiles of 80 m, so its texture keeps its proportions.
    const length = spacing * @as(f32, @floatFromInt(stations)) + 160;
    var gz: f32 = 40;
    while (gz > -length) : (gz -= 80) {
        _ = sim.world.spawn(.{
            tr.Transform3D{ .pos = Vec3.v(0, 0, gz), .scale = Vec3.v(40, 1, 40) },
            render3d.Mesh3D{ .mesh = "builtin:ground", .cast_shadows = false },
        });
    }
    var rng = std.Random.DefaultPrng.init(7);
    const rnd = rng.random();
    n_props = 0;
    for (0..stations) |s| {
        const kind = s % models.len;
        const z0 = -60 - spacing * @as(f32, @floatFromInt(s));
        for (0..props_per_station) |k| {
            const side: f32 = if (k % 2 == 0) -1 else 1;
            const x = side * (5 + rnd.float(f32) * 11);
            const z = z0 + (rnd.float(f32) - 0.5) * 30;
            const scale = 0.9 + rnd.float(f32) * 0.5;
            const pos = Vec3.v(x, 0, z);
            const ent = sim.world.spawn(.{
                tr.Transform3D{ .pos = pos, .rot = Quat.axisAngle(Vec3.up, rnd.float(f32) * 6.2831853), .scale = Vec3.v(scale, scale, scale) },
                render3d.Mesh3D{ .mesh = models[kind] },
            });
            props[n_props] = .{ .ent = ent, .path = models[kind], .pos = pos.add(Vec3.v(0, radius[kind] * scale * 0.5, 0)), .radius = radius[kind] * scale };
            n_props += 1;
        }
    }
}

/// The demo walks the focus down the road, looping at its end.
pub fn demoFocusZ(tick: u32) f32 {
    const len = spacing * @as(f32, @floatFromInt(stations));
    return -@mod(@as(f32, @floatFromInt(tick)) * step_m, len);
}

extern "c" fn usleep(us: c_uint) c_int;

/// The frame takes at least 1/60 s of wall time, so a machine that renders faster than that still walks the road at
/// 30 m/s of real time and the models get the time they would get in a game.
fn pace(start_ns: u64) void {
    while (nowNs() - start_ns < 16_600_000) _ = usleep(300);
}

fn nowNs() u64 {
    return @intFromFloat(stm.ns(stm.now()));
}

fn ms(ns: u64) f32 {
    return @as(f32, @floatFromInt(ns)) / 1e6;
}

// ------------------------------------------------------------------------------ the check

const walk_frames: u32 = @intFromFloat(spacing * stations / step_m - 20);
const free_frames = 14;
const preroll_min = 90;
const preroll_max = 900;
const shots_per_window = 12;
/// Windows of the walk back: the station ahead and how far in front of the camera it is.
const windows = [_]struct { station: usize, ahead: f32 }{
    .{ .station = 3, .ahead = 84 },
    .{ .station = 3, .ahead = 50 },
    .{ .station = 3, .ahead = 28 },
    .{ .station = 3, .ahead = 14 },
    .{ .station = 6, .ahead = 84 },
    .{ .station = 6, .ahead = 40 },
    .{ .station = 6, .ahead = 20 },
};
const n_shots = windows.len * shots_per_window;

/// Bounds. Only counts, state and the CPU time of the main thread are asserted: wall time depends on what else the
/// machine does, so the frame times are printed and never asserted.
pub const max_stream_ms: f32 = 20;
/// Waits that end the check with a failure: a streamer that is broken or starved never gets there.
pub const wait_limit_ns: u64 = 60_000_000_000;
/// The camera waits for what is within the far plane plus this, because a model of a radius up to 25 m is
/// not yet known when it is first wanted.
pub const hold_margin_m: f32 = 25;
/// How far ahead of the far plane a model must be wanted: 50 m, which the design of the settings gives (130 m of
/// load radius less 80 m of far plane). A mutation of the settings must not move it. Its
/// radius and a few frames of walking are the slack.
pub const wanted_lead_m: f32 = 50;
pub const wanted_slack_m: f32 = 3;
/// Levels of 255 a 16 x 16 block may differ from the reference, and may step more than it does.
pub const diff_tol: f32 = 6;
pub const pop_tol: f32 = 6;
pub const px_tol: f32 = 2;

const Phase = enum { warm, forward, free, preroll, back, done };

pub const Check = struct {
    ref: bool = false,
    failed: bool = false,
    phase: Phase = .warm,
    /// Frame at which the phase began.
    t0: u32 = 0,
    quiet: u32 = 0,
    last_ns: u64 = 0,
    // The walk.
    frame_max: f32 = 0,
    frame_sum: f64 = 0,
    frame_n: u32 = 0,
    frame_ms: [2048]f32 = undefined,
    late: u32 = 0,
    min_lead: f32 = 1e9,
    /// The smallest `surface distance - far + radius` of a prop at the first frame its model was wanted.
    min_wanted: f32 = 1e9,
    /// Frames of the walk where the camera held still for a model, the longest wait of one hold in
    /// milliseconds, and when the current hold began.
    pos: u32 = 0,
    held: u32 = 0,
    hold_max_ms: f32 = 0,
    hold_since: u64 = 0,
    phase_ns: u64 = 0,
    /// A wait ran out: the check ends with a failure at once.
    timed_out: bool = false,
    stream_ms_max: f32 = 0,
    stream_wall_max: f32 = 0,
    peak_resident: usize = 0,
    freed_loaded: u32 = 99,
    freed_bytes: usize = 1,
    freed_after: u32 = 0,
    preroll_frames: u32 = 0,

    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 300 or frames < 4) return null;
        const now = nowNs();
        defer self.last_ns = now;
        defer if (self.phase != .done) pace(now);
        const dt_ms = ms(now - self.last_ns);
        if (self.phase_ns == 0) self.phase_ns = now;
        if (self.timed_out) return 1;
        const k = frames - self.t0;
        switch (self.phase) {
            .warm => {
                // Wait until the models near the start are there and nothing more is in flight.
                const st = streaming.stats;
                if (self.ref) {
                    self.quiet += 1;
                } else if (st.in_flight == 0 and st.loaded >= 1) self.quiet += 1 else self.quiet = 0;
                if (self.quiet >= 40) self.begin(.forward, frames);
                self.expire(now, "the models near the start");
                setFocus(sim, 0, 1.6);
                setYaw(sim, 0);
            },
            .forward => {
                if (k > 5) self.measure(sim, dt_ms);
                if (self.mayAdvance(now)) {
                    setFocus(sim, -step_m * @as(f32, @floatFromInt(self.pos)), 1.6);
                    self.pos += 1;
                }
                if (self.pos >= walk_frames) self.begin(.free, frames);
            },
            .free => {
                if (k == 0 and !self.ref) {
                    streaming.setFocus(Vec3.v(5000, 0, 5000));
                    self.quiet = 0;
                }
                // A model that a job still reads cannot go: wait for the jobs.
                self.quiet = if (streaming.stats.in_flight == 0) self.quiet + 1 else 0;
                const idle = self.ref or (k >= free_frames and self.quiet >= 3);
                if (!idle) self.expire(now, "the jobs to end");
                if (idle or self.failed) {
                    self.freed_after = k;
                    self.freed_loaded = streaming.stats.loaded;
                    self.freed_bytes = streaming.stats.resident_bytes;
                    streaming.setFocus(null);
                    if (self.ref) self.writeRef();
                    self.begin(.preroll, frames);
                    setFocus(sim, -step_m * @as(f32, @floatFromInt(walk_frames)), 1.6);
                    setYaw(sim, std.math.pi);
                }
            },
            .preroll => {
                self.preroll_frames = k;
                const st = streaming.stats;
                const settled = if (self.ref) k >= preroll_min else (k >= preroll_min and st.in_flight == 0 and st.loaded >= 1 and !streaming.pending(far + hold_margin_m));
                if (!settled) self.expire(now, "the models at the end of the road");
                if (settled or self.failed) self.begin(.back, frames);
            },
            .back => {
                const i: i32 = @intCast(self.pos);
                if (self.mayAdvance(now)) {
                    setFocus(sim, -step_m * @as(f32, @floatFromInt(walk_frames)) + step_m * @as(f32, @floatFromInt(i)), 1.6);
                    for (windows, 0..) |wd, wi| {
                        const start = windowStart(wd.station, wd.ahead);
                        const j: i32 = i - start;
                        if (j >= 0 and j < shots_per_window) gfx.requestScreenshot(shotPath(self.ref, wi * shots_per_window + @as(usize, @intCast(j))));
                    }
                    self.pos += 1;
                }
                if (self.pos >= windows_end + 6) self.phase = .done;
            },
            .done => return if (self.ref) 0 else self.evaluate(),
        }
        return null;
    }

    fn begin(self: *Check, p: Phase, frames: u32) void {
        self.phase = p;
        self.t0 = frames + 1;
        self.pos = 0;
        self.hold_since = 0;
        self.phase_ns = nowNs();
        if (p == .forward) {
            streaming.stats.update_ms_max = 0;
            streaming.stats.update_cpu_ms_max = 0;
            streaming.stats.peak_bytes = 0;
        }
    }

    /// True when the camera may move on this frame. It holds still while a model within the far plane and a margin
    /// is not there at the quality its distance asks for, however long that takes the workers, so no model is ever
    /// seen to pop in. The reference run, which has everything, never holds. A hold that lasts over a minute fails
    /// the check: the streamer is broken or starved.
    fn mayAdvance(self: *Check, now: u64) bool {
        if (self.ref or !streaming.pending(far + hold_margin_m)) {
            if (self.hold_since != 0) self.hold_max_ms = @max(self.hold_max_ms, ms(now -| self.hold_since));
            self.hold_since = 0;
            return true;
        }
        self.held += 1;
        if (self.hold_since == 0) self.hold_since = now;
        if (now -| self.hold_since > wait_limit_ns) {
            self.fail("the camera waited over a minute for a model within {d:.0} m: the streamer does not deliver", .{far + hold_margin_m});
            self.hold_since = 0;
            self.timed_out = true;
            return true;
        }
        return false;
    }

    /// Fails the check, once, when a phase waits for `what` longer than the limit.
    fn expire(self: *Check, now: u64, what: []const u8) void {
        if (now -| self.phase_ns > wait_limit_ns and !self.timed_out) {
            self.fail("waited over a minute for {s}", .{what});
            self.timed_out = true;
        }
    }

    /// One frame of the walk: how long it took, what is missing, how far ahead what is there arrived.
    fn measure(self: *Check, sim: *game.Sim, dt_ms: f32) void {
        self.frame_max = @max(self.frame_max, dt_ms);
        self.frame_sum += dt_ms;
        self.frame_n += 1;
        if (self.frame_n <= self.frame_ms.len) self.frame_ms[self.frame_n - 1] = dt_ms;
        if (self.ref) return;
        self.stream_ms_max = streaming.stats.update_cpu_ms_max;
        self.stream_wall_max = streaming.stats.update_ms_max;
        self.peak_resident = streaming.stats.peak_bytes;
        const cam = e.camera3d.current(&sim.world).pos;
        for (props[0..n_props]) |*p| {
            const mr = sim.world.get(render3d.Mesh3D, p.ent) orelse continue;
            const there = mr.rt.asset != render3d.assets.invalid;
            const surf = p.pos.sub(cam).length() - p.radius;
            if (surf <= far and !there) self.late += 1;
            if (self.frame_n == 1) {
                p.was_there = there;
                p.was_wanted = streaming.wanted(p.path);
            }
            if (there and !p.was_there) self.min_lead = @min(self.min_lead, surf - far);
            p.was_there = there;
            if (!p.was_wanted and streaming.wanted(p.path)) {
                p.was_wanted = true;
                self.min_wanted = @min(self.min_wanted, surf - far + p.radius);
            }
        }
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn writeRef(self: *Check) void {
        var total: usize = 0;
        for (models) |path| {
            if (render3d.assets.find(path)) |h| total += render3d.assets.get(h).bytes;
        }
        var buf: [256]u8 = undefined;
        const txt = std.fmt.bufPrintSentinel(&buf, "world_bytes={d}\nframe_max={d:.3}\nframe_p99={d:.3}\n", .{ total, self.frame_max, self.p99() }, 0) catch return;
        e.fileio.makeParentDirs(ref_txt);
        _ = e.fileio.writeFile(ref_txt, txt);
        std.debug.print("hero3d: streaming ref: the world holds {d:.1} MB, frames of the walk: mean {d:.2} ms, longest {d:.2} ms ({d} frames)\n", .{ @as(f64, @floatFromInt(total)) / 1048576.0, self.frame_sum / @as(f64, @floatFromInt(@max(self.frame_n, 1))), self.frame_max, self.frame_n });
    }

    /// The 99th percentile of the frames of the walk, in milliseconds.
    fn p99(self: *Check) f32 {
        const n: usize = @min(self.frame_n, self.frame_ms.len);
        if (n == 0) return 0;
        std.mem.sort(f32, self.frame_ms[0..n], {}, std.sort.asc(f32));
        return self.frame_ms[@min(n - 1, n * 99 / 100)];
    }

    fn evaluate(self: *Check) u8 {
        const st = streaming.stats;
        const mb = 1.0 / 1048576.0;
        const budget: f64 = @as(f64, streaming.settings.memory_budget_mb) * 1048576.0;
        var world_bytes: f64 = 0;
        var ref_max: f32 = 0;
        var ref_p99: f32 = 0;
        if (e.fileio.readFile(ref_txt)) |txt| {
            defer e.fileio.alloc.free(txt);
            world_bytes = keyValue(txt, "world_bytes");
            ref_max = @floatCast(keyValue(txt, "frame_max"));
            ref_p99 = @floatCast(keyValue(txt, "frame_p99"));
        } else self.fail("cannot read {s}: run --streaming-ref first", .{ref_txt});

        // Budget.
        std.debug.print("hero3d: streaming check: budget: the world holds {d:.1} MB, the budget is {d:.1} MB, the streamed models held at most {d:.1} MB (peak with what waited for its upload), {d} loads, {d} unloads, {d} texture upgrades, {d} times a load did not fit\n", .{ world_bytes * mb, budget * mb, @as(f64, @floatFromInt(self.peak_resident)) * mb, st.loads, st.unloads, st.upgrades, st.starved });
        if (world_bytes < budget * 1.2) self.fail("the world ({d:.1} MB) is not bigger than the budget ({d:.1} MB): nothing is tested", .{ world_bytes * mb, budget * mb });
        if (@as(f64, @floatFromInt(self.peak_resident)) > budget) self.fail("the streamed models held {d:.1} MB, over the budget of {d:.1} MB", .{ @as(f64, @floatFromInt(self.peak_resident)) * mb, budget * mb });
        if (st.starved != 0) self.fail("{d} loads did not fit in the budget", .{st.starved});
        if (st.upgrades == 0) self.fail("no texture grew while the camera walked up to the props", .{});

        // Present.
        std.debug.print("hero3d: streaming check: present: {d} prop-frames within the far plane ({d:.0} m) had no model; the camera held still for {d} frames (the longest wait {d:.0} ms) for what was within {d:.0} m; the first time a model was there it was {d:.1} m ahead of the far plane (printed, not asserted)\n", .{ self.late, far, self.held, self.hold_max_ms, far + hold_margin_m, self.min_lead });
        if (self.late != 0) self.fail("{d} prop-frames were within the far plane and their model was not loaded", .{self.late});
        std.debug.print("hero3d: streaming check: wanted: every model was wanted when its prop was at least {d:.1} m (surface plus radius) ahead of the far plane; the settings want it {d:.0} m ahead\n", .{ self.min_wanted, wanted_lead_m });
        if (self.min_wanted + wanted_slack_m < wanted_lead_m) self.fail("a model was wanted only {d:.1} m ahead of the far plane (surface plus radius), wanted at least {d:.0} m: it is asked for too late", .{ self.min_wanted, wanted_lead_m });

        // Frames.
        const mean: f64 = self.frame_sum / @as(f64, @floatFromInt(@max(self.frame_n, 1)));
        const p99_ms = self.p99();
        std.debug.print("hero3d: streaming check: frames: {d} frames of the walk, mean {d:.2} ms, 99th percentile {d:.2} ms (reference run {d:.2}), longest {d:.2} ms (reference run {d:.2}); streaming took at most {d:.2} ms of CPU time of the main thread in a frame ({d:.2} ms of wall time), a model took at most {d:.2} ms to upload, the workers at most {d:.1} ms to read and decode one\n", .{ self.frame_n, mean, p99_ms, ref_p99, self.frame_max, ref_max, self.stream_ms_max, self.stream_wall_max, st.finish_ms_max, st.job_ms_max });
        if (self.stream_ms_max > max_stream_ms) self.fail("streaming took {d:.2} ms of CPU time of the main thread in one frame, wanted at most {d:.0} ms", .{ self.stream_ms_max, max_stream_ms });

        // Free.
        std.debug.print("hero3d: streaming check: free: {d} frames after the camera left the road {d} models and {d} bytes were left\n", .{ self.freed_after, self.freed_loaded, self.freed_bytes });
        if (self.freed_loaded != 0 or self.freed_bytes != 0) self.fail("{d} models ({d} bytes) were still loaded with the camera far from every prop", .{ self.freed_loaded, self.freed_bytes });
        if (st.unloads < stations / 2) self.fail("only {d} unloads in a walk past {d} stations", .{ st.unloads, stations });
        std.debug.print("hero3d: streaming check: the camera waited {d} frames for the models at the end of the road\n", .{self.preroll_frames});

        // Pop.
        self.comparePop();
        if (self.failed) return 1;
        std.debug.print("hero3d: streaming check: ok\n", .{});
        return 0;
    }

    fn comparePop(self: *Check) void {
        var worst_diff: f32 = 0;
        var worst_px: f32 = 0;
        var worst_pop: f32 = 0;
        var mean_diff: f64 = 0;
        var n_cmp: u32 = 0;
        for (0..windows.len) |wi| {
            var win_diff: f32 = 0;
            var win_px: f32 = 0;
            var win_pop: f32 = 0;
            var prev_s: ?gfx.Rgba = null;
            var prev_r: ?gfx.Rgba = null;
            defer {
                if (prev_s) |p| p.deinit();
                if (prev_r) |p| p.deinit();
            }
            for (0..shots_per_window) |j| {
                const idx = wi * shots_per_window + j;
                const s = gfx.readImageFile(shotPath(false, idx)) orelse return self.unreadable();
                const r = gfx.readImageFile(shotPath(true, idx)) orelse {
                    s.deinit();
                    return self.unreadable();
                };
                if (s.w != r.w or s.h != r.h) {
                    self.fail("the shots {d} of the two runs differ in size", .{idx});
                    return;
                }
                const d = blockDiff(s, r);
                win_diff = @max(win_diff, d.worst);
                win_px = @max(win_px, d.worst_px);
                mean_diff += d.mean;
                n_cmp += 1;
                if (prev_s) |ps| {
                    win_pop = @max(win_pop, blockPop(ps, prev_r.?, s, r));
                    ps.deinit();
                    prev_r.?.deinit();
                }
                prev_s = s;
                prev_r = r;
            }
            std.debug.print("hero3d: streaming check: pop: window {d} (station {d}, {d:.0} m ahead): the largest block differs {d:.2} levels from the reference, {d:.2} levels pixel by pixel, the largest extra step between two frames is {d:.2} levels\n", .{ wi, windows[wi].station, windows[wi].ahead, win_diff, win_px, win_pop });
            worst_diff = @max(worst_diff, win_diff);
            worst_px = @max(worst_px, win_px);
            worst_pop = @max(worst_pop, win_pop);
        }
        std.debug.print("hero3d: streaming check: pop: {d} shots; the picture differs {d:.3} levels on average, the largest block {d:.2} (bound {d:.0}), pixel by pixel {d:.2} (bound {d:.0}), the largest extra step {d:.2} (bound {d:.0})\n", .{ n_cmp, mean_diff / @as(f64, @floatFromInt(@max(n_cmp, 1))), worst_diff, diff_tol, worst_px, px_tol, worst_pop, pop_tol });
        if (worst_px > px_tol) self.fail("a 16 x 16 block differs {d:.2} levels pixel by pixel from the reference run, wanted at most {d:.0}: a texture is blurry", .{ worst_px, px_tol });
        if (worst_diff > diff_tol) self.fail("a 16 x 16 block differs {d:.2} levels from the reference run, wanted at most {d:.0}: something is missing or blurry", .{ worst_diff, diff_tol });
        if (worst_pop > pop_tol) self.fail("a 16 x 16 block steps {d:.2} levels more than in the reference run, wanted at most {d:.0}: something pops", .{ worst_pop, pop_tol });
    }

    fn unreadable(self: *Check) void {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
    }
};

// Where the camera is when the walk back has `i` frames behind it: the first frame of the window of a station.
const windows_end: u32 = blk: {
    var last: i32 = 0;
    for (windows) |wd| last = @max(last, windowStart(wd.station, wd.ahead) + shots_per_window);
    break :blk @intCast(last);
};

fn windowStart(station: usize, ahead: f32) i32 {
    // The camera looks along +z, 5 m behind the focus; the station is at z = -60 - 90 s and ahead of the camera.
    const z_station = -60 - spacing * @as(f32, @floatFromInt(station));
    const z_end = -step_m * @as(f32, @floatFromInt(walk_frames));
    const focus_z = z_station - ahead + 5;
    return @intFromFloat((focus_z - z_end) / step_m);
}

fn shotPath(ref: bool, idx: usize) [:0]const u8 {
    const S = struct {
        var bufs: [2][n_shots][64:0]u8 = undefined;
    };
    const buf = &S.bufs[@intFromBool(ref)][idx];
    const text = std.fmt.bufPrint(buf, dir ++ "streaming_{s}_{d}.png", .{ if (ref) "ref" else "on", idx }) catch unreachable;
    buf[text.len] = 0;
    return buf[0..text.len :0];
}

fn keyValue(txt: []const u8, key: []const u8) f64 {
    var it = std.mem.splitScalar(u8, txt, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, key) and line.len > key.len and line[key.len] == '=') return std.fmt.parseFloat(f64, line[key.len + 1 ..]) catch 0;
    }
    return 0;
}

fn setFocus(sim: *game.Sim, z: f32, y: f32) void {
    const ent = game.byName(&sim.world, "focus") orelse return;
    sim.world.get(tr.Transform3D, ent).?.pos = Vec3.v(0, y, z);
}

fn setYaw(sim: *game.Sim, yaw: f32) void {
    sim.world.get(e.camera3d.ThirdPersonOrbit, sim.orbit_cam).?.yaw = yaw;
}

// ------------------------------------------------------------------------------ pictures

fn blockMean(img: gfx.Rgba, bx: usize, by: usize) [3]f32 {
    var sum = [3]u32{ 0, 0, 0 };
    for (0..16) |y| {
        const row = ((by + y) * img.w + bx) * 4;
        for (0..16) |x| {
            sum[0] += img.px[row + x * 4];
            sum[1] += img.px[row + x * 4 + 1];
            sum[2] += img.px[row + x * 4 + 2];
        }
    }
    return .{ @as(f32, @floatFromInt(sum[0])) / 256, @as(f32, @floatFromInt(sum[1])) / 256, @as(f32, @floatFromInt(sum[2])) / 256 };
}

fn maxAbs3(a: [3]f32, b: [3]f32) f32 {
    return @max(@abs(a[0] - b[0]), @max(@abs(a[1] - b[1]), @abs(a[2] - b[2])));
}

/// The mean over the pixels of a 16 x 16 block of the largest change of a channel, in levels. A blurry texture
/// changes this and hardly the mean of the block.
fn blockPixelDiff(a: gfx.Rgba, b: gfx.Rgba, bx: usize, by: usize) f32 {
    var sum: u32 = 0;
    for (0..16) |y| {
        const row = ((by + y) * a.w + bx) * 4;
        for (0..16) |x| {
            const o = row + x * 4;
            const d0 = @abs(@as(i32, a.px[o]) - b.px[o]);
            const d1 = @abs(@as(i32, a.px[o + 1]) - b.px[o + 1]);
            const d2 = @abs(@as(i32, a.px[o + 2]) - b.px[o + 2]);
            sum += @max(d0, @max(d1, d2));
        }
    }
    return @as(f32, @floatFromInt(sum)) / 256;
}

const BlockDiff = struct { worst: f32, mean: f32, worst_px: f32 };

/// The largest and the mean difference of the means of the 16 x 16 blocks of two pictures, in levels.
fn blockDiff(a: gfx.Rgba, b: gfx.Rgba) BlockDiff {
    var worst: f32 = 0;
    var worst_px: f32 = 0;
    var sum: f64 = 0;
    var n: u32 = 0;
    var by: usize = 0;
    while (by + 16 <= a.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= a.w) : (bx += 16) {
            const d = maxAbs3(blockMean(a, bx, by), blockMean(b, bx, by));
            worst = @max(worst, d);
            worst_px = @max(worst_px, blockPixelDiff(a, b, bx, by));
            sum += d;
            n += 1;
        }
    }
    return .{ .worst = worst, .mean = @floatCast(sum / @as(f64, @floatFromInt(@max(n, 1)))), .worst_px = worst_px };
}

/// The largest amount a block steps between two frames of the streaming run beyond what it steps in the reference run.
fn blockPop(s0: gfx.Rgba, r0: gfx.Rgba, s1: gfx.Rgba, r1: gfx.Rgba) f32 {
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + 16 <= s0.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= s0.w) : (bx += 16) {
            const ds = maxAbs3(blockMean(s0, bx, by), blockMean(s1, bx, by));
            const dr = maxAbs3(blockMean(r0, bx, by), blockMean(r1, bx, by));
            worst = @max(worst, ds - dr);
        }
    }
    return worst;
}
