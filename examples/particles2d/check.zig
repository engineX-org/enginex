//! The rendered check of the 2D GPU particles (`--check`, then `--check --repeat`; needs a window and a GPU that can save
//! a screenshot). The pictures are black with white or flat-coloured particles, so they measure where the particles are.
//!
//! - Positions: a burst of 64 squares is where the CPU reference puts it after a second (the squares the picture shows
//!   and the squares the reference has are one set, pixel by pixel), they are 64 and a second later none is left; every
//!   particle lies inside the bounds the emitter handed the canvas. The same burst simulated on the CPU (the fallback)
//!   draws the same picture as the one on the GPU.
//! - Sprite sheet: six squares that play a 4 x 2 sheet of flat colours show, at four ages, the frame the age and their
//!   own offset say.
//! - Blending and order: alpha and additive give the colour the blend equations give, a rect drawn at a z between two
//!   emitters covers the lower one and is covered by the higher one.
//! - Off screen: an emitter whose bounds the view does not touch draws nothing and its simulation goes on, so panning to it
//!   shows the burst where the CPU reference puts it.
//! - Lights: a lit emitter takes the light of the scene and an unlit one does not.
//! - Smoothness: a fountain that starts, moves and stops never changes a 16 x 16 block of the picture by more than what its
//!   steady motion does from one frame to the next, and no lit pixel is outside the emitter's bounds.
//! - Repeatable: `--repeat` takes the burst again in a second process and it is the same file, byte for byte.
const std = @import("std");
const e = @import("enginex");
const scenes = @import("scenes.zig");

const gfx = e.gfx;
const p2d = e.particles2d;
const m = e.math;
const Vec2 = m.Vec2;
const v2 = m.v2;
const alloc = e.fileio.alloc;
const Scene = scenes.Scene;

const dir = "zig-out/";
const burst_png = dir ++ "p2d_burst.png";
const burst_repeat_png = dir ++ "p2d_burst_repeat.png";
const burst_cpu_png = dir ++ "p2d_burst_cpu.png";
const burst_gone_png = dir ++ "p2d_burst_gone.png";
const blend_png = dir ++ "p2d_blend.png";
const cull_near_png = dir ++ "p2d_cull_near.png";
const cull_far_png = dir ++ "p2d_cull_far.png";
const lit_png = dir ++ "p2d_lit.png";
const sheet_pngs = [4][:0]const u8{ dir ++ "p2d_sheet0.png", dir ++ "p2d_sheet1.png", dir ++ "p2d_sheet2.png", dir ++ "p2d_sheet3.png" };
const series_names = [3][:0]const u8{ dir ++ "p2d_s0.png", dir ++ "p2d_s1.png", dir ++ "p2d_s2.png" };

const series_frames = 40;
const block = 16;
const cull_far_steps = 90;

const Phase = enum { burst, burst_cpu, burst_gone, sheet, blend, cull_near, cull_far, lit, series_start, series_steady_wait, series_steady, series_move, series_stop, evaluate };

/// What a series of frames measured.
const Series = struct {
    name: []const u8,
    frames: u32 = 0,
    max_step: f32 = 0,
    at: u32 = 0,
    prev: []f32 = &.{},
    calls: u32 = 0,
    sum_step: f64 = 0,
    /// The largest mean over all blocks of the step between two frames.
    peak_tv: f32 = 0,
    /// Lit pixels outside the emitter's bounds, worst case in canvas units.
    outside: f32 = 0,
};

/// A shot and the CPU state the picture must show.
const Shot = struct {
    taken: bool = false,
    eye: Vec2 = .{},
    steps: u32 = 0,
    state: ?p2d.State = null,
    comp: p2d.GpuParticles2D = .{},
    index: u32 = 0,
    pos: Vec2 = .{},
    bounds: m.Rect = .{},
    drawn: u32 = 0,
    culled: u32 = 0,
    on_gpu: bool = true,
};

pub const Check = struct {
    repeat: bool = false,
    eye: Vec2 = .{},
    failed: bool = false,
    phase: Phase = .burst,
    pk: u32 = 0,
    started: bool = false,
    burst: Shot = .{},
    burst_cpu: Shot = .{},
    gone: Shot = .{},
    sheet: [4]Shot = @splat(.{}),
    cull_near: Shot = .{},
    cull_far: Shot = .{},
    serie: [4]Series = undefined,
    ser_bounds: [3]m.Rect = @splat(.{}),
    last_drawn: u32 = 0,
    last_culled: u32 = 0,

    fn go(self: *Check, p: Phase) void {
        self.phase = p;
        self.pk = 0;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("particles2d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn ok(self: *Check, what: []const u8, good: bool, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("particles2d: {s} {s}: " ++ fmt ++ "\n", .{ if (good) "ok  " else "FAIL", what } ++ args);
        if (!good) self.failed = true;
    }


    /// Asks for a shot of this frame when the first emitter has taken `steps` steps, and keeps what the picture must show.
    fn takeShot(self: *Check, s: *Shot, ent: e.ecs.Entity, steps: u32, path: []const u8, pos: Vec2) void {
        _ = self;
        const info = p2d.info(ent) orelse return;
        if (info.steps != steps or s.taken) return;
        gfx.requestScreenshot(path);
        s.taken = true;
        s.eye = scenesEye();
        s.steps = steps;
        s.comp = scenes.comp(ent).*;
        s.index = ent.index;
        s.pos = pos;
        s.bounds = info.bounds;
        s.on_gpu = info.on_gpu;
        s.state = p2d.replay(alloc, s.comp, ent.index, p2d.xfOf(.{ .pos = pos }), steps, scenes.tick_dt) catch null;
    }

    fn scenesEye() Vec2 {
        return eye_now;
    }

    /// Call once per rendered frame before it is recorded. Returns the exit code when the check is over.
    pub fn drive(self: *Check, frame: u32) ?u8 {
        _ = frame;
        eye_now = self.eye;
        self.last_drawn = p2d.drawn;
        self.last_culled = gfx.cull_stats.culled;
        if (!self.started) {
            self.started = true;
            for (&self.serie, [_][]const u8{ "start", "steady", "move", "stop" }) |*s, n| s.* = .{ .name = n };
            scenes.setup(.burst);
        }
        self.pk += 1;
        if (self.pk > 900) {
            self.fail("stuck in phase {s}", .{@tagName(self.phase)});
            return 1;
        }
        switch (self.phase) {
            .burst => {
                const ent = scenes.emitters()[0];
                self.takeShot(&self.burst, ent, scenes.burst_steps, if (self.repeat) burst_repeat_png else burst_png, scenes.burst_pos);
                if (self.burst.taken and self.pk > scenes.burst_steps + 4) {
                    if (self.repeat) return self.evaluateRepeat();
                    self.go(.burst_cpu);
                    if (!self.burst.on_gpu) return null;
                    p2d.force_cpu = true;
                }
            },
            .burst_cpu => {
                const ent = scenes.emitters()[0];
                if (!self.burst.on_gpu) {
                    self.go(.burst_gone);
                    return null;
                }
                self.takeShot(&self.burst_cpu, ent, scenes.burst_steps, burst_cpu_png, scenes.burst_pos);
                if (self.burst_cpu.taken and self.pk > scenes.burst_steps + 4) {
                    p2d.force_cpu = false;
                    scenes.setup(.burst);
                    self.go(.burst_gone);
                }
            },
            .burst_gone => {
                const ent = scenes.emitters()[0];
                self.takeShot(&self.gone, ent, scenes.burst_gone_steps, burst_gone_png, scenes.burst_pos);
                if (self.gone.taken and self.pk > scenes.burst_gone_steps + 4) {
                    scenes.setup(.sheet);
                    self.go(.sheet);
                }
            },
            .sheet => {
                const ent = scenes.emitters()[0];
                for (&self.sheet, scenes.sheet_steps, sheet_pngs) |*s, steps, path| self.takeShot(s, ent, steps, path, v2(0, 0));
                if (self.sheet[3].taken and self.pk > scenes.sheet_steps[3] + 4) {
                    scenes.setup(.blend);
                    self.go(.blend);
                }
            },
            .blend => {
                if (self.pk == 10) gfx.requestScreenshot(blend_png);
                if (self.pk == 16) {
                    scenes.setup(.cull);
                    self.go(.cull_near);
                }
            },
            .cull_near => {
                const ent = scenes.emitters()[0];
                self.takeShot(&self.cull_near, ent, scenes.burst_steps, cull_near_png, scenes.burst_pos);
                if (self.cull_near.taken and self.cull_near.drawn == 0) {
                    self.cull_near.drawn = self.last_drawn;
                    self.cull_near.culled = self.last_culled;
                }
                if (self.cull_near.taken and self.pk > scenes.burst_steps + 2) {
                    self.eye = scenes.cull_far;
                    eye_now = self.eye;
                    self.go(.cull_far);
                }
            },
            .cull_far => {
                const ent = scenes.emitters()[1];
                self.takeShot(&self.cull_far, ent, cull_far_steps, cull_far_png, scenes.cull_far);
                if (self.cull_far.taken and self.cull_far.drawn == 0) {
                    self.cull_far.drawn = self.last_drawn;
                    self.cull_far.culled = self.last_culled;
                }
                if (self.cull_far.taken and self.pk > 40) {
                    self.eye = .{};
                    eye_now = self.eye;
                    scenes.setup(.lit);
                    self.go(.lit);
                }
            },
            .lit => {
                if (self.pk == 10) gfx.requestScreenshot(lit_png);
                if (self.pk == 16) {
                    scenes.setup(.fountain);
                    self.go(.series_start);
                }
            },
            .series_start => {
                const s = &self.serie[0];
                if (self.pk == 1) scenes.comp(scenes.emitters()[0]).emitting = true;
                self.sample(s);
                if (done(s)) self.go(.series_steady_wait);
            },
            .series_steady_wait => if (self.pk == 160) self.go(.series_steady),
            .series_steady => {
                const s = &self.serie[1];
                self.sample(s);
                if (done(s)) self.go(.series_move);
            },
            .series_move => {
                const s = &self.serie[2];
                const x = 3.0 * @as(f32, @floatFromInt(@min(self.pk, series_frames + 4)));
                scenes.moveTo(scenes.emitters()[0], v2(scenes.fountain_pos.x + x, scenes.fountain_pos.y));
                self.sample(s);
                if (done(s)) self.go(.series_stop);
            },
            .series_stop => {
                const s = &self.serie[3];
                if (self.pk == 1) scenes.comp(scenes.emitters()[0]).emitting = false;
                self.sample(s);
                if (done(s)) self.go(.evaluate);
            },
            .evaluate => return self.evaluate(),
        }
        return null;
    }

    /// One call per frame: asks for the shot of this frame and reads the one of two frames ago, comparing it with the one before.
    fn sample(self: *Check, s: *Series) void {
        const call = s.calls;
        s.calls += 1;
        const info = p2d.info(scenes.emitters()[0]);
        if (call < series_frames) {
            gfx.requestScreenshot(series_names[call % 3]);
            self.ser_bounds[call % 3] = if (info) |i| i.bounds else .{};
        }
        if (call >= 2 and call - 2 < series_frames) {
            const idx = call - 2;
            if (gfx.readImageFile(series_names[idx % 3])) |img| {
                defer img.deinit();
                const n = blockCount(img);
                if (s.prev.len != n) {
                    if (s.prev.len > 0) alloc.free(s.prev);
                    s.prev = alloc.alloc(f32, n) catch return;
                }
                const cur = alloc.alloc(f32, n) catch return;
                defer alloc.free(cur);
                blockMeans(img, cur);
                if (s.frames > 0 or idx > 0) {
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
                @memcpy(s.prev, cur);
                s.outside = @max(s.outside, outsideBounds(img, self.ser_bounds[idx % 3]));
            }
        }
    }

    fn done(s: *const Series) bool {
        return s.calls >= series_frames + 2;
    }

    fn unreadable(self: *Check, what: []const u8) void {
        self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{what});
    }

    fn evaluateRepeat(self: *Check) u8 {
        const a = gfx.readImageFile(burst_png) orelse {
            self.unreadable(burst_png);
            return 1;
        };
        defer a.deinit();
        const b = gfx.readImageFile(burst_repeat_png) orelse {
            self.unreadable(burst_repeat_png);
            return 1;
        };
        defer b.deinit();
        const same = a.w == b.w and a.h == b.h and std.mem.eql(u8, a.px, b.px);
        self.ok("repeat", same, "the burst of a second run equals the first run's to the byte: {}", .{same});
        return if (self.failed) 1 else 0;
    }

    fn evaluate(self: *Check) u8 {
        self.evalBurst();
        self.evalSheet();
        self.evalBlend();
        self.evalCull();
        self.evalLit();
        self.evalSeries();
        std.debug.print("particles2d: {s}\n", .{if (self.failed) "FAILED" else "all ok"});
        return if (self.failed) 1 else 0;
    }

    // ------------------------------------------------------------------------------ burst

    fn evalBurst(self: *Check) void {
        const img = gfx.readImageFile(burst_png) orelse return self.unreadable(burst_png);
        defer img.deinit();
        const st = self.burst.state orelse return self.fail("no CPU reference for the burst", .{});
        const alive = aliveCount(st, self.burst.comp.amount);
        self.ok("burst alive", alive == self.burst.comp.amount, "{d} of {d} particles alive after {d} steps", .{ alive, self.burst.comp.amount, self.burst.steps });
        const cmp = self.compareSquares("burst", img, &self.burst);
        self.ok("burst count", cmp.shown == cmp.expected_blobs and cmp.expected_blobs >= 40, "{d} squares in the picture, {d} in the reference", .{ cmp.shown, cmp.expected_blobs });
        self.insideBounds("burst", &self.burst);
        if (self.burst_cpu.state) |_| {
            const cpu_img = gfx.readImageFile(burst_cpu_png) orelse return self.unreadable(burst_cpu_png);
            defer cpu_img.deinit();
            const d = maskDiff(img, cpu_img);
            self.ok("burst cpu == gpu", d.px * 100 <= @max(d.lit, 1), "the simulation on the CPU draws the same picture: {d} of {d} lit pixels differ", .{ d.px, d.lit });
            _ = self.compareSquares("burst on the CPU", cpu_img, &self.burst_cpu);
        } else std.debug.print("particles2d: the device simulates on the CPU already: the GPU and CPU pictures are one\n", .{});
        const gone = gfx.readImageFile(burst_gone_png) orelse return self.unreadable(burst_gone_png);
        defer gone.deinit();
        const lit_px = countLit(gone);
        const gone_alive = if (self.gone.state) |g| aliveCount(g, self.gone.comp.amount) else 99;
        self.ok("burst gone", lit_px == 0 and gone_alive == 0, "after the cycle the picture has {d} lit pixels and the reference {d} particles", .{ lit_px, gone_alive });
    }

    const Squares = struct { shown: u32, expected_blobs: u32, diff: u64, expected: u64 };

    /// The squares of the reference state in `img` against the picture: the same pixels, to a share of the edge.
    fn compareSquares(self: *Check, name: []const u8, img: gfx.Rgba, s: *const Shot) Squares {
        const st = s.state.?;
        const w: usize = img.w;
        const h: usize = img.h;
        const exp = alloc.alloc(bool, w * h) catch @panic("oom");
        defer alloc.free(exp);
        const act = alloc.alloc(bool, w * h) catch @panic("oom");
        defer alloc.free(act);
        @memset(exp, false);
        const scale = scaleOf(img);
        const half = s.comp.size.x * 0.5 * scale;
        for (0..s.comp.amount) |i| {
            if (st.a[i][3] < 0) continue;
            const c = toPixel(img, s.eye, st.a[i][0], st.a[i][1]);
            fillSquare(exp, w, h, c[0], c[1], half);
        }
        for (0..w * h) |i| act[i] = img.px[i * 4] > 127 or img.px[i * 4 + 1] > 127 or img.px[i * 4 + 2] > 127;
        var diff: u64 = 0;
        var expected: u64 = 0;
        for (0..w * h) |i| {
            if (exp[i]) expected += 1;
            if (exp[i] != act[i]) diff += 1;
        }
        const shown = blobs(act, w, h);
        const want = blobs(exp, w, h);
        self.ok(name, diff * 200 <= @max(expected, 1), "{d} of {d} pixels of the reference's squares differ in the picture", .{ diff, expected });
        return .{ .shown = shown, .expected_blobs = want, .diff = diff, .expected = expected };
    }

    fn insideBounds(self: *Check, name: []const u8, s: *const Shot) void {
        const st = s.state orelse return;
        var outside: u32 = 0;
        const b = s.bounds;
        for (0..s.comp.amount) |i| {
            if (st.a[i][3] < 0) continue;
            const x = st.a[i][0];
            const y = st.a[i][1];
            if (x < b.pos.x or y < b.pos.y or x > b.pos.x + b.size.x or y > b.pos.y + b.size.y) outside += 1;
        }
        self.ok(name, outside == 0 and b.size.x > 0, "{d} particles outside the bounds {d:.0} x {d:.0} the emitter gave the canvas", .{ outside, b.size.x, b.size.y });
    }

    // ------------------------------------------------------------------------------ sheet

    fn evalSheet(self: *Check) void {
        var checked: u32 = 0;
        var wrong: u32 = 0;
        var skipped: u32 = 0;
        var seen: [8]bool = @splat(false);
        for (&self.sheet, sheet_pngs, 0..) |*s, path, k| {
            const img = gfx.readImageFile(path) orelse return self.unreadable(path);
            defer img.deinit();
            const st = s.state orelse return self.fail("no reference for the sheet", .{});
            const c = s.comp;
            const nf: f32 = @floatFromInt(scenes.sheet_cols * scenes.sheet_rows);
            for (0..c.amount) |i| {
                if (st.a[i][3] < 0) continue;
                const age = st.a[i][3];
                const life = st.c[i][0];
                const t = std.math.clamp(age / life, 0, 1);
                const frame: usize = @intFromFloat(@floor(fract(t * c.anim_speed + st.c[i][3] * c.anim_offset) * nf));
                // Squares that touch another one are not read.
                var touch = false;
                for (0..c.amount) |j| {
                    if (j == i or st.a[j][3] < 0) continue;
                    if (@abs(st.a[j][0] - st.a[i][0]) < c.size.x * 1.3 and @abs(st.a[j][1] - st.a[i][1]) < c.size.y * 1.3) touch = true;
                }
                if (touch) {
                    skipped += 1;
                    continue;
                }
                const px = toPixel(img, s.eye, st.a[i][0], st.a[i][1]);
                const got = meanColor(img, px[0], px[1]);
                const want = scenes.sheet_colors[frame];
                var bad = false;
                for (0..3) |ch| {
                    if (@abs(@as(i32, @intFromFloat(got[ch])) - @as(i32, want[ch])) > 4) bad = true;
                }
                if (bad) {
                    wrong += 1;
                    std.debug.print("particles2d:      shot {d}, particle {d}: age {d:.3}, expected frame {d} ({d},{d},{d}), picture ({d:.0},{d:.0},{d:.0})\n", .{ k, i, age, frame, want[0], want[1], want[2], got[0], got[1], got[2] });
                }
                seen[frame] = true;
                checked += 1;
            }
        }
        var distinct: u32 = 0;
        for (seen) |b| distinct += @intFromBool(b);
        self.ok("sheet frames", wrong == 0 and checked >= 16 and distinct >= 5, "{d} particles read, {d} wrong, {d} skipped for touching another, {d} of 8 frames seen", .{ checked, wrong, skipped, distinct });
    }

    // ------------------------------------------------------------------------------ blend

    fn evalBlend(self: *Check) void {
        const img = gfx.readImageFile(blend_png) orelse return self.unreadable(blend_png);
        defer img.deinit();
        const at = struct {
            fn px(i: gfx.Rgba, x: f32, y: f32) [3]f32 {
                return meanColor(i, toPixel(i, .{}, x, y)[0], toPixel(i, .{}, x, y)[1]);
            }
        }.px;
        const floor_b: f32 = 255 * scenes.floor_color.b;
        const cases = [_]struct { name: []const u8, x: f32, y: f32, want: [3]f32 }{
            .{ .name = "alpha over the floor", .x = -320, .y = 0, .want = .{ 127.5, 0, 0.5 * floor_b } },
            .{ .name = "additive over the floor", .x = 0, .y = 0, .want = .{ 127.5, 0, floor_b } },
            .{ .name = "a rect of a higher z covers the emitter", .x = -280, .y = 0, .want = .{ 0, 255, 0 } },
            .{ .name = "an emitter of a higher z covers the rect", .x = -265, .y = 0, .want = .{ 127.5, 255, 127.5 } },
            .{ .name = "and the floor next to the rect", .x = -245, .y = 0, .want = .{ 127.5, 127.5, 0.5 * 255 + 0.5 * floor_b } },
            .{ .name = "the floor", .x = 300, .y = 0, .want = .{ 0, 0, floor_b } },
        };
        for (cases) |c| {
            const got = at(img, c.x, c.y);
            var bad = false;
            for (0..3) |ch| bad = bad or @abs(got[ch] - c.want[ch]) > 4;
            self.ok(c.name, !bad, "({d:.0}, {d:.0}, {d:.0}), expected ({d:.0}, {d:.0}, {d:.0})", .{ got[0], got[1], got[2], c.want[0], c.want[1], c.want[2] });
        }
    }

    // ------------------------------------------------------------------------------ cull

    fn evalCull(self: *Check) void {
        self.ok("cull near", self.cull_near.drawn == 1 and self.cull_near.culled == 1, "with the view on the burst one emitter draws and one is culled ({d}, {d})", .{ self.cull_near.drawn, self.cull_near.culled });
        self.ok("cull far", self.cull_far.drawn == 1 and self.cull_far.culled == 1, "panned to the far one, it draws and the near one is culled ({d}, {d})", .{ self.cull_far.drawn, self.cull_far.culled });
        const near = gfx.readImageFile(cull_near_png) orelse return self.unreadable(cull_near_png);
        defer near.deinit();
        _ = self.compareSquares("cull near burst", near, &self.cull_near);
        const far = gfx.readImageFile(cull_far_png) orelse return self.unreadable(cull_far_png);
        defer far.deinit();
        _ = self.compareSquares("cull far burst (simulated while culled)", far, &self.cull_far);
        self.insideBounds("cull far bounds", &self.cull_far);
    }

    // ------------------------------------------------------------------------------ lit

    fn evalLit(self: *Check) void {
        const img = gfx.readImageFile(lit_png) orelse return self.unreadable(lit_png);
        defer img.deinit();
        const lit_c = meanColor(img, toPixel(img, .{}, scenes.lit_pos.x, scenes.lit_pos.y)[0], toPixel(img, .{}, scenes.lit_pos.x, scenes.lit_pos.y)[1]);
        const unlit_c = meanColor(img, toPixel(img, .{}, scenes.unlit_pos.x, scenes.unlit_pos.y)[0], toPixel(img, .{}, scenes.unlit_pos.x, scenes.unlit_pos.y)[1]);
        const want_unlit = 255 * scenes.lit_ambient;
        self.ok("unlit emitter", @abs(unlit_c[0] - want_unlit) <= 6, "the unlit emitter shows the ambient light only: {d:.0}, expected {d:.0}", .{ unlit_c[0], want_unlit });
        self.ok("lit emitter", lit_c[0] > unlit_c[0] * 1.5 and lit_c[0] > 100, "the lit emitter takes the light of the scene: {d:.0}, the unlit {d:.0}", .{ lit_c[0], unlit_c[0] });
    }

    // ------------------------------------------------------------------------------ series

    fn evalSeries(self: *Check) void {
        const steady = self.serie[1];
        std.debug.print("particles2d: block step (16 x 16 mean, levels) between frames: steady {d:.2} (mean {d:.2}), start {d:.2} (frame {d}), move {d:.2} (frame {d}), stop {d:.2} (frame {d})\n", .{
            steady.max_step,
            steady.sum_step / @as(f64, @floatFromInt(@max(steady.frames, 1))),
            self.serie[0].max_step,
            self.serie[0].at,
            self.serie[2].max_step,
            self.serie[2].at,
            self.serie[3].max_step,
            self.serie[3].at,
        });
        std.debug.print("particles2d: peak mean step over all blocks: steady {d:.3}, start {d:.3}, move {d:.3}, stop {d:.3}\n", .{ steady.peak_tv, self.serie[0].peak_tv, self.serie[2].peak_tv, self.serie[3].peak_tv });
        if (steady.max_step < 0.5) self.fail("the steady fountain changes no block by more than {d:.2} levels: nothing to compare with", .{steady.max_step});
        const bound = steady.max_step * 1.3 + 1.0;
        const tv_bound = steady.peak_tv * 1.4 + 0.05;
        for ([_]usize{ 0, 2, 3 }) |i| {
            const s = self.serie[i];
            if (s.frames < series_frames - 2) self.fail("the {s} series has {d} frames", .{ s.name, s.frames });
            if (s.max_step > bound) self.fail("a block jumps by {d:.2} levels between frames {d} and {d} of the fountain's {s}, more than the {d:.2} of its steady motion", .{ s.max_step, s.at, s.at + 1, s.name, bound });
            if (s.peak_tv > tv_bound) self.fail("the picture of the fountain's {s} changes by {d:.3} levels over all blocks in one frame, more than the {d:.3} of its steady motion", .{ s.name, s.peak_tv, tv_bound });
        }
        var outside: f32 = 0;
        for (self.serie) |s| outside = @max(outside, s.outside);
        self.ok("series bounds", outside <= 1.5, "the lit pixels of the series lie at most {d:.1} units outside the emitter's bounds", .{outside});
        if (!self.failed) std.debug.print("particles2d: series ok\n", .{});
    }
};

var eye_now: Vec2 = .{};

// ---------------------------------------------------------------------------------- picture helpers

fn scaleOf(img: gfx.Rgba) f32 {
    return @min(@as(f32, @floatFromInt(img.w)) / 1280.0, @as(f32, @floatFromInt(img.h)) / 720.0);
}

/// The pixel (as a position, centre of the first pixel is 0.5) a world point shows at, for a view centred on `eye` at zoom 1.
fn toPixel(img: gfx.Rgba, eye: Vec2, x: f32, y: f32) [2]f32 {
    const s = scaleOf(img);
    return .{ @as(f32, @floatFromInt(img.w)) * 0.5 + (x - eye.x) * s, @as(f32, @floatFromInt(img.h)) * 0.5 + (y - eye.y) * s };
}

/// Marks the pixels whose centre lies in the square of half size `half` around (`cx`, `cy`).
fn fillSquare(mask: []bool, w: usize, h: usize, cx: f32, cy: f32, half: f32) void {
    const x0 = @max(@as(i64, @intFromFloat(@ceil(cx - half - 0.5))), 0);
    const x1 = @min(@as(i64, @intFromFloat(@ceil(cx + half - 0.5))) - 1, @as(i64, @intCast(w)) - 1);
    const y0 = @max(@as(i64, @intFromFloat(@ceil(cy - half - 0.5))), 0);
    const y1 = @min(@as(i64, @intFromFloat(@ceil(cy + half - 0.5))) - 1, @as(i64, @intCast(h)) - 1);
    var y = y0;
    while (y <= y1) : (y += 1) {
        var x = x0;
        while (x <= x1) : (x += 1) mask[@as(usize, @intCast(y)) * w + @as(usize, @intCast(x))] = true;
    }
}

/// Connected pieces (4 neighbours) of a mask.
fn blobs(mask: []const bool, w: usize, h: usize) u32 {
    const seen = alloc.alloc(bool, w * h) catch @panic("oom");
    defer alloc.free(seen);
    @memset(seen, false);
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(alloc);
    var n: u32 = 0;
    for (0..w * h) |start| {
        if (!mask[start] or seen[start]) continue;
        n += 1;
        seen[start] = true;
        stack.append(alloc, @intCast(start)) catch @panic("oom");
        while (stack.pop()) |cur| {
            const x = cur % w;
            const y = cur / w;
            const nb = [4]?usize{
                if (x > 0) cur - 1 else null,
                if (x + 1 < w) cur + 1 else null,
                if (y > 0) cur - w else null,
                if (y + 1 < h) cur + w else null,
            };
            for (nb) |o| {
                const k = o orelse continue;
                if (mask[k] and !seen[k]) {
                    seen[k] = true;
                    stack.append(alloc, @intCast(k)) catch @panic("oom");
                }
            }
        }
    }
    return n;
}

fn fract(x: f32) f32 {
    return x - @floor(x);
}

fn aliveCount(st: p2d.State, amount: u32) u32 {
    var n: u32 = 0;
    for (st.a[0..amount]) |a| n += @intFromBool(a[3] >= 0);
    return n;
}

fn countLit(img: gfx.Rgba) usize {
    var n: usize = 0;
    for (0..@as(usize, img.w) * img.h) |i| {
        if (img.px[i * 4] > 24 or img.px[i * 4 + 1] > 24 or img.px[i * 4 + 2] > 24) n += 1;
    }
    return n;
}

const MaskDiff = struct { px: u64, lit: u64 };

fn maskDiff(a: gfx.Rgba, b: gfx.Rgba) MaskDiff {
    var d = MaskDiff{ .px = 0, .lit = 0 };
    if (a.w != b.w or a.h != b.h) return .{ .px = std.math.maxInt(u64), .lit = 1 };
    for (0..@as(usize, a.w) * a.h) |i| {
        const la = a.px[i * 4] > 127 or a.px[i * 4 + 1] > 127 or a.px[i * 4 + 2] > 127;
        const lb = b.px[i * 4] > 127 or b.px[i * 4 + 1] > 127 or b.px[i * 4 + 2] > 127;
        if (la) d.lit += 1;
        if (la != lb) d.px += 1;
    }
    return d;
}

/// The mean colour of the 3 x 3 pixels around a point.
fn meanColor(img: gfx.Rgba, cx: f32, cy: f32) [3]f32 {
    var sum = [3]f32{ 0, 0, 0 };
    const x0: i64 = @as(i64, @intFromFloat(@floor(cx))) - 1;
    const y0: i64 = @as(i64, @intFromFloat(@floor(cy))) - 1;
    var n: f32 = 0;
    for (0..3) |dy| for (0..3) |dx| {
        const x = x0 + @as(i64, @intCast(dx));
        const y = y0 + @as(i64, @intCast(dy));
        if (x < 0 or y < 0 or x >= img.w or y >= img.h) continue;
        const o = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
        for (0..3) |c| sum[c] += @floatFromInt(img.px[o + c]);
        n += 1;
    };
    for (&sum) |*s| s.* /= @max(n, 1);
    return sum;
}

fn blockCount(img: gfx.Rgba) usize {
    return ((@as(usize, img.w) + block - 1) / block) * ((@as(usize, img.h) + block - 1) / block);
}

/// The mean luminance of every 16 x 16 block, levels 0 to 255.
fn blockMeans(img: gfx.Rgba, out: []f32) void {
    const bw = (@as(usize, img.w) + block - 1) / block;
    const bh = (@as(usize, img.h) + block - 1) / block;
    for (0..bh) |by| for (0..bw) |bx| {
        var sum: f32 = 0;
        var n: f32 = 0;
        for (by * block..@min((by + 1) * block, img.h)) |y| for (bx * block..@min((bx + 1) * block, img.w)) |x| {
            const o = (y * img.w + x) * 4;
            sum += 0.299 * @as(f32, @floatFromInt(img.px[o])) + 0.587 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.114 * @as(f32, @floatFromInt(img.px[o + 2]));
            n += 1;
        };
        out[by * bw + bx] = sum / @max(n, 1);
    };
}

/// How far (in canvas units) the lit pixels of `img` reach outside `bounds`.
fn outsideBounds(img: gfx.Rgba, bounds: m.Rect) f32 {
    const s = scaleOf(img);
    var worst: f32 = 0;
    for (0..img.h) |y| for (0..img.w) |x| {
        const o = (y * img.w + x) * 4;
        if (img.px[o] <= 24 and img.px[o + 1] <= 24 and img.px[o + 2] <= 24) continue;
        const wx = (@as(f32, @floatFromInt(x)) + 0.5 - @as(f32, @floatFromInt(img.w)) * 0.5) / s;
        const wy = (@as(f32, @floatFromInt(y)) + 0.5 - @as(f32, @floatFromInt(img.h)) * 0.5) / s;
        const dx = @max(bounds.pos.x - wx, wx - (bounds.pos.x + bounds.size.x));
        const dy = @max(bounds.pos.y - wy, wy - (bounds.pos.y + bounds.size.y));
        worst = @max(worst, @max(dx, dy));
    };
    return worst;
}
