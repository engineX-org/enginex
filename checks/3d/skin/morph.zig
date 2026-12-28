//! Rendered check of morph targets (`checks3d --check=morph`, needs a window and a GPU). `--run=ignore|double|order|noprev|nonormals` each must make it fail.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;
const Mat4 = e.math3d.Mat4;
const Rows = render3d.anim.Rows;

pub const Mutation = enum { none, ignore, double, order, noprev, nonormals };

const Model = enum { cube, grid, grid_default, ribbon, grid2 };
const model_files = [_][]const u8{ "checks/AnimatedMorphCube.glb", "checks/morph_sparse.glb", "checks/morph_sparse.glb", "checks/morph_skinned.glb", "checks/morph_sparse.glb" };
const names = [_][]const u8{ "cube", "grid", "grid_default", "ribbon", "grid2" };
const sun_toward = Vec3{ .x = 0.55, .y = 0.6, .z = 0.58 };
const ground_y: f32 = -2.5;
const nt = 3;
const max_pts = 32;
const box_tol = 3;
const near_tol = 2;
const diff_min: i32 = 30;

const Case = struct {
    model: Model,
    w: [nt]f32 = @splat(0),
    curl: bool = false,
    /// Where the grid stands. Beside the view, a weight must bring a part of it in, which its rest bounds and the reach of
    /// weights up to 1 do not reach.
    dx: f32 = 0,
    /// Only the right side, the top and the bottom of the box are in the picture.
    edge: bool = false,
    name: []const u8,
};

const cases = [_]Case{
    .{ .model = .cube, .name = "cube 0 0" },
    .{ .model = .cube, .w = .{ 0.5, 0, 0 }, .name = "cube thin 0.5" },
    .{ .model = .cube, .w = .{ 1, 0, 0 }, .name = "cube thin 1" },
    .{ .model = .cube, .w = .{ 0, 0.5, 0 }, .name = "cube angle 0.5" },
    .{ .model = .cube, .w = .{ 0, 1, 0 }, .name = "cube angle 1" },
    .{ .model = .cube, .w = .{ 0.5, 0.5, 0 }, .name = "cube both 0.5" },
    .{ .model = .grid, .name = "grid 0 0 0" },
    .{ .model = .grid, .w = .{ 1, 0, 0 }, .name = "grid lift 1" },
    .{ .model = .grid, .w = .{ 0, 1, 0 }, .name = "grid slide 1" },
    .{ .model = .grid, .w = .{ 0, 0, 1 }, .name = "grid grow 1" },
    .{ .model = .grid, .w = .{ 0.5, 0.5, 0.5 }, .name = "grid all 0.5" },
    .{ .model = .grid_default, .name = "grid file defaults" },
    .{ .model = .ribbon, .name = "ribbon 0" },
    .{ .model = .ribbon, .w = .{ 1, 0, 0 }, .name = "ribbon widen 1" },
    .{ .model = .ribbon, .curl = true, .name = "ribbon curled, widen from the clip" },
    .{ .model = .grid, .w = .{ 0, 10, 0 }, .dx = -12, .edge = true, .name = "grid slide 10, left of the view at rest" },
};
const per_case = 5;
const series_len = 48;
const extra_base = cases.len + 2 * series_len;
const total_shots = extra_base + 2 * extras.len;

const ExtraKind = enum { pair, normals, shadow, vel_move, vel_still };
const Extra = struct { kind: ExtraKind, w: [nt]f32 = @splat(0), w2: [nt]f32 = @splat(0), shadows: bool = false, name: []const u8 };
const extras = [_]Extra{
    .{ .kind = .pair, .w = .{ 1, 0, 0 }, .w2 = .{ 0, 0, 1 }, .name = "two entities with one model" },
    .{ .kind = .normals, .w = .{ 0, 1, 0 }, .name = "lighting follows the normal deltas" },
    .{ .kind = .shadow, .w = .{ 0, 0, 0 }, .shadows = false, .name = "shadow weights 0, sun without shadows" },
    .{ .kind = .shadow, .w = .{ 0, 0, 0 }, .shadows = true, .name = "shadow weights 0" },
    .{ .kind = .shadow, .w = .{ 0, 0, 1 }, .shadows = false, .name = "shadow grow 1, sun without shadows" },
    .{ .kind = .shadow, .w = .{ 0, 0, 1 }, .shadows = true, .name = "shadow grow 1" },
    .{ .kind = .vel_still, .w = .{ 0.6, 0, 0 }, .name = "velocity of a still morph" },
    .{ .kind = .vel_move, .name = "velocity of a morph in motion" },
};
const extra_len = 14;

const LodEnt = struct { an: *render3d.Animator3D, mw: *render3d.MorphWeights, mr: *render3d.Mesh3D };
const lod_scenarios = 4;
const lod_ticks = 40;
const lod_names = [lod_scenarios][]const u8{ "skinned clip far away (rate LOD)", "morph-only clip", "two entities sharing a pose", "hidden, then revealed" };

const Shot = struct {
    w: [nt]f32 = @splat(0),
    pts: [max_pts][2]i32 = undefined,
    wrong: [max_pts][2]i32 = undefined,
    n: usize = 0,
};

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    refs: [5]RefGlb = undefined,
    shots: [total_shots]Shot = undefined,
    phase: enum { bg, cases, curl_wait, hand, clip, extra, lod, done } = .bg,
    lod_run: u8 = 0,
    lod_scn: u8 = 0,
    lod_tick: u32 = 0,
    lod_rec: [2][lod_scenarios][lod_ticks][2 * nt]f32 = undefined,
    lod_abs_err: f32 = 0,
    lod_shared: u32 = 0,
    lod_hidden: u32 = 0,
    lod_min_rate: u8 = 1,
    extra: usize = 0,
    extra_step: u32 = 0,
    mutation: Mutation = .none,
    case: usize = 0,
    case_step: u32 = 0,
    phase_step: u32 = 0,
    pal: [9]Rows = undefined,
    clip_err: f32 = 0,
    clip_lo: f32 = 1,
    clip_hi: f32 = 0,
    vp: Mat4 = Mat4.identity,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.mutation = std.meta.stringToEnum(Mutation, run) orelse .none;
    }

    fn setWeights(self: *const Check, world: *ecs.World, model: Model, w: [nt]f32) void {
        const ent = common.byName(world, names[@backingInt(model)]) orelse return;
        const mw = world.get(render3d.MorphWeights, ent) orelse return;
        const scale: f32 = switch (self.mutation) {
            .ignore => 0,
            .double => 2,
            .none, .order, .noprev, .nonormals => 1,
        };
        mw.weights = @splat(0);
        for (w, 0..) |x, i| mw.weights[i] = x * scale;
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 10 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            for (model_files, 0..) |f, i| self.refs[i] = RefGlb.read(e.fileio.alloc, &e.Assets.of(world).?.files, f) catch |err| {
                log.err("checks3d: FAIL cannot read {s} again for the reference: {s}\n", .{ f, @errorName(err) });
                return 1;
            };
        }
        placeCamera(world);
        gx.r3d.morph_prev_enabled = self.mutation != .noprev;
        gx.r3d.morph_normals_enabled = self.mutation != .nonormals;
        const k = frames - self.t0;
        switch (self.phase) {
            .bg => {
                if (k == 0) showOnly(world, null);
                if (k == 3) gx.requestScreenshot(path_bg);
                if (k == 6) self.phase = .cases;
            },
            .cases => self.stepCases(world),
            .curl_wait => self.stepCurl(world),
            .hand => self.stepHand(world),
            .clip => self.stepClip(world),
            .extra => self.stepExtra(world),
            .lod => self.stepLod(world),
            .done => {
                self.phase_step += 1;
                if (self.phase_step == 5) return self.evaluate(gx);
            },
        }
        return null;
    }

    fn lodEnts(world: *ecs.World, which: usize) LodEnt {
        const ent = common.byName(world, ([_][]const u8{ "ribbon", "ribbon2", "cube" })[which]).?;
        return .{ .an = world.get(render3d.Animator3D, ent).?, .mw = world.get(render3d.MorphWeights, ent).?, .mr = world.get(render3d.Mesh3D, ent).? };
    }

    fn stepLod(self: *Check, world: *ecs.World) void {
        const rib = lodEnts(world, 0);
        const rib2 = lodEnts(world, 1);
        const cube = lodEnts(world, 2);
        const s = self.lod_scn;
        const k = self.lod_tick;
        if (s == 0 and k == 0 and self.lod_run == 0) log.debug("checks3d: morph check anim_lod: defaults, then off\n", .{});
        if (k == 0) {
            render3d.anim_lod.Settings.of(world).* = if (self.lod_run == 0) .{} else render3d.anim_lod.off;
            showOnly(world, null);
            rib2.mr.visible = false;
            for ([_]LodEnt{ rib, rib2, cube }) |en| {
                en.an.* = .{};
                en.mw.* = .{};
            }
            moveEntity(world, "ribbon", Vec3.v(0, 0, 0));
            switch (s) {
                0 => {
                    moveEntity(world, "ribbon", Vec3.v(0, 0, -40));
                    rib.mr.visible = true;
                    rib.an.playLoop("Curl", 0);
                },
                1 => {
                    cube.mr.visible = true;
                    cube.an.playLoop("Square", 0);
                },
                2 => {
                    rib.mr.visible = true;
                    rib2.mr.visible = true;
                    rib.mw.weights[0] = 1;
                    rib2.mw.weights[0] = 0.25;
                    rib.an.playLoop("Sway", 0);
                    rib2.an.playLoop("Sway", 0);
                },
                else => rib2.an.playLoop("Curl", 0),
            }
        } else {
            const rec = &self.lod_rec[self.lod_run][s][k - 1];
            rec.* = @splat(0);
            switch (s) {
                0 => {
                    @memcpy(rec[0..nt], &rib.mw.weights[0..nt].*);
                    self.refError(3, rib.an.cur.time, rib.mw.weights[0..nt]);
                    if (self.lod_run == 0 and k > 8) self.lod_min_rate = @max(self.lod_min_rate, rib.an.lod.rate);
                },
                1 => {
                    @memcpy(rec[0..nt], &cube.mw.weights[0..nt].*);
                    self.refError(0, cube.an.cur.time, cube.mw.weights[0..nt]);
                },
                2 => {
                    @memcpy(rec[0..nt], &rib.mw.weights[0..nt].*);
                    @memcpy(rec[nt..], &rib2.mw.weights[0..nt].*);
                    if (self.lod_run == 0 and k > 8) self.lod_shared += render3d.anim_lod.State.of(world).stats.shared;
                },
                else => {
                    @memcpy(rec[0..nt], &rib2.mw.weights[0..nt].*);
                    self.refError(3, rib2.an.cur.time, rib2.mw.weights[0..nt]);
                    if (self.lod_run == 0 and k > 4 and k <= 24) self.lod_hidden += render3d.anim_lod.State.of(world).stats.hidden;
                },
            }
            if (s == 2 and k == 6) {
                rib.an.playOnce("Curl", 0.5);
                rib2.an.playOnce("Curl", 0.5);
            }
            if (s == 3 and k == 24) {
                rib2.mr.visible = true;
            }
        }
        self.lod_tick += 1;
        if (self.lod_tick <= lod_ticks) return;
        self.lod_tick = 0;
        self.lod_scn += 1;
        if (self.lod_scn < lod_scenarios) return;
        self.lod_scn = 0;
        self.lod_run += 1;
        if (self.lod_run < 2) return;
        self.finishLod(world);
    }

    fn refError(self: *Check, model: usize, time: f32, got: []const f32) void {
        var want: [nt]f32 = undefined;
        self.refs[model].sampleWeights(time, &want);
        for (0..2) |i| if (i < self.refs[model].keys.len / @max(self.refs[model].times.len, 1)) {
            self.lod_abs_err = @max(self.lod_abs_err, @abs(want[i] - got[i]));
        };
    }

    fn finishLod(self: *Check, world: *ecs.World) void {
        render3d.anim_lod.Settings.of(world).* = .{};
        showOnly(world, null);
        moveEntity(world, "ribbon", Vec3.v(0, 0, 0));
        world.get(render3d.Mesh3D, common.byName(world, "ribbon2").?).?.visible = false;
        for (0..lod_scenarios) |s| {
            var differ: usize = 0;
            var spread: f32 = 0;
            for (0..lod_ticks) |k| {
                const a = &self.lod_rec[0][s][k];
                const b = &self.lod_rec[1][s][k];
                if (!std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b))) differ += 1;
                spread = @max(spread, @abs(a[0] - a[nt]));
            }
            log.debug("checks3d: morph check anim_lod {s}: {d} of {d} ticks differ between the defaults and off\n", .{ lod_names[s], differ, lod_ticks });
            if (differ > 0) self.fail("anim_lod {s}: the weights of {d} ticks differ between the defaults and anim_lod.off", .{ lod_names[s], differ });
            if (s == 2 and spread < 0.05) self.fail("anim_lod {s}: the two entities end up with the same weights (spread {d:.3})", .{ lod_names[s], spread });
        }
        var moved: f32 = 0;
        for (0..lod_ticks) |k| moved = @max(moved, @abs(self.lod_rec[0][0][k][0] - self.lod_rec[0][0][0][0]));
        log.debug("checks3d: morph check anim_lod: weights at most {d:.6} from the file's keys, the far ribbon ran at rate {d}, {d} shared poses, {d} hidden entity-ticks, the far ribbon's weight moved by {d:.2}\n", .{ self.lod_abs_err, self.lod_min_rate, self.lod_shared, self.lod_hidden, moved });
        if (self.lod_abs_err > 1e-4) self.fail("anim_lod: the weights are {d:.6} from the file's keys", .{self.lod_abs_err});
        if (self.lod_min_rate < 2) self.fail("anim_lod: the far ribbon never ran at a lower rate, the scenario does not exercise rate LOD", .{});
        if (self.lod_shared == 0) self.fail("anim_lod: the two ribbons never shared a pose", .{});
        if (self.lod_hidden == 0) self.fail("anim_lod: the hidden ribbon was never skipped", .{});
        if (moved < 0.2) self.fail("anim_lod: the clip's weights hardly change", .{});
        self.phase = .done;
        self.phase_step = 0;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn stepCases(self: *Check, world: *ecs.World) void {
        const gx = gfx.Gfx.of(world).?;
        const c = cases[self.case];
        if (self.case_step == 0) {
            showOnly(world, c.model);
            moveEntity(world, "grid", Vec3.v(c.dx, 0, 0));
            if (c.model != .grid_default) self.setWeights(world, c.model, c.w);
            if (c.curl) {
                world.get(render3d.Animator3D, common.byName(world, "ribbon").?).?.playOnce("Curl", 0);
                self.phase = .curl_wait;
                self.phase_step = 0;
                return;
            }
        }
        if (self.case_step == per_case - 2) {
            self.record(.{ .world = world, .slot = self.case, .model = c.model, .w_in = c.w, .curled = c.curl, .off = Vec3.v(c.dx, 0, 0) });
            gx.requestScreenshot(Check.casePath(self.case));
        }
        self.advanceCase();
    }

    fn advanceCase(self: *Check) void {
        self.case_step += 1;
        if (self.case_step < per_case) return;
        self.case_step = 0;
        self.case += 1;
        if (self.case == cases.len) {
            self.phase = .hand;
            self.phase_step = 0;
        }
    }

    fn stepCurl(self: *Check, world: *ecs.World) void {
        const an = world.get(render3d.Animator3D, common.byName(world, "ribbon").?).?;
        self.phase_step += 1;
        if (self.phase_step > 4 and an.finished()) {
            self.phase = .cases;
            self.case_step = per_case - 3;
            self.advanceCase();
        }
        if (self.phase_step > 120) {
            self.fail("{s}: the clip Curl did not finish", .{cases[self.case].name});
            self.phase = .done;
            self.phase_step = 0;
        }
    }

    fn handWeights(j: usize) [nt]f32 {
        const t = @as(f32, @floatFromInt(j)) / series_len;
        return .{ 0.5 + 0.5 * @sin(t * 3 * std.math.pi), 0.5 + 0.5 * @sin(t * 3 * std.math.pi + 2.1), 0 };
    }

    fn stepHand(self: *Check, world: *ecs.World) void {
        const gx = gfx.Gfx.of(world).?;
        const s = self.phase_step;
        if (s >= 1) {
            self.record(.{ .world = world, .slot = cases.len + s - 1, .model = .cube, .w_in = handWeights(s - 1), .curled = false, .off = Vec3.v(0, 0, 0) });
            gx.requestScreenshot(Check.seriesPath("hand", s - 1));
        }
        if (s == 0) showOnly(world, .cube);
        if (s < series_len) self.setWeights(world, .cube, handWeights(s));
        self.phase_step += 1;
        if (self.phase_step == series_len + 1) {
            self.phase = .clip;
            self.phase_step = 0;
        }
    }

    fn stepClip(self: *Check, world: *ecs.World) void {
        const gx = gfx.Gfx.of(world).?;
        const ent = common.byName(world, "cube").?;
        const an = world.get(render3d.Animator3D, ent).?;
        const mw = world.get(render3d.MorphWeights, ent).?;
        const s = self.phase_step;
        if (s == 0) {
            showOnly(world, .cube);
            an.speed = 4;
            an.playLoop("Square", 0);
        } else {
            var want: [nt]f32 = undefined;
            self.refs[0].sampleWeights(an.cur.time, &want);
            for (0..2) |i| {
                self.clip_err = @max(self.clip_err, @abs(want[i] - mw.weights[i]));
                self.clip_lo = @min(self.clip_lo, mw.weights[i]);
                self.clip_hi = @max(self.clip_hi, mw.weights[i]);
            }
            self.record(.{ .world = world, .slot = cases.len + series_len + s - 1, .model = .cube, .w_in = .{ mw.weights[0], mw.weights[1], 0 }, .curled = false, .off = Vec3.v(0, 0, 0) });
            gx.requestScreenshot(Check.seriesPath("clip", s - 1));
        }
        self.phase_step += 1;
        if (self.phase_step == series_len + 1) {
            self.phase = .extra;
            self.phase_step = 0;
        }
    }

    fn record(self: *Check, o: struct { world: *ecs.World, slot: usize, model: Model, w_in: [nt]f32, curled: bool, off: Vec3 }) void {
        self.recordInto(.{ .world = o.world, .s = &self.shots[o.slot], .model = o.model, .w_in = o.w_in, .curled = o.curled, .off = o.off });
    }

    fn recordInto(self: *Check, o: struct { world: *ecs.World, s: *Shot, model: Model, w_in: [nt]f32, curled: bool, off: Vec3 }) void {
        const gx = gfx.Gfx.of(o.world).?;
        const ref = &self.refs[@backingInt(o.model)];
        var w = o.w_in;
        if (o.model == .grid_default) w = ref.defaults;
        if (o.curled) {
            const ent = common.byName(o.world, "ribbon").?;
            w[0] = o.world.get(render3d.MorphWeights, ent).?.weights[0];
            self.ribbonPalette(o.world);
        }
        const vp = gx.r3d.frame.vp;
        self.vp = vp;
        o.s.* = .{ .w = w, .n = ref.pos.len };
        for (ref.pos, 0..) |base, i| {
            var delta: [3]f32 = .{ 0, 0, 0 };
            for (ref.targets, 0..) |t, ti| for (0..3) |a| {
                delta[a] += (if (ti < nt) w[ti] else 0) * t[i][a];
            };
            var right = [3]f32{ base[0] + delta[0], base[1] + delta[1], base[2] + delta[2] };
            var wrong = right;
            if (o.model == .ribbon) {
                const rows: Rows = if (o.curled) self.pal[i / 2] else render3d.anim.identity_rows;
                right = Check.applyRows(rows, right);
                const sk = Check.applyRows(rows, base);
                wrong = .{ sk[0] + delta[0], sk[1] + delta[1], sk[2] + delta[2] };
            }
            if (o.model == .ribbon and self.mutation == .order) std.mem.swap([3]f32, &right, &wrong);
            o.s.pts[i] = project(gx, vp, ref.world(right).add(o.off));
            o.s.wrong[i] = project(gx, vp, ref.world(wrong).add(o.off));
        }
    }

    fn stepExtra(self: *Check, world: *ecs.World) void {
        const gx = gfx.Gfx.of(world).?;
        if (self.extra == 0 and self.extra_step == 0) {
            const an = world.get(render3d.Animator3D, common.byName(world, "cube").?).?;
            an.cur = .{};
            an.prev = .{};
            an.fade_dur = 0;
        }
        const x = extras[self.extra];
        const s = self.extra_step;
        const base = extra_base + 2 * self.extra;
        switch (x.kind) {
            .pair => {
                if (s == 0) {
                    showOnly(world, null);
                    for ([_][]const u8{ "grid", "grid2" }) |n| world.get(render3d.Mesh3D, common.byName(world, n).?).?.visible = true;
                    moveEntity(world, "grid", Vec3.v(-2.5, 0, 0));
                    moveEntity(world, "grid2", Vec3.v(2.5, 0, 0));
                    self.setWeights(world, .grid, x.w);
                    self.setWeights(world, .grid2, x.w2);
                }
                if (s == extra_len - 2) {
                    self.recordInto(.{ .world = world, .s = &self.shots[base], .model = .grid, .w_in = x.w, .curled = false, .off = Vec3.v(-2.5, 0, 0) });
                    self.recordInto(.{ .world = world, .s = &self.shots[base + 1], .model = .grid2, .w_in = x.w2, .curled = false, .off = Vec3.v(2.5, 0, 0) });
                    gx.requestScreenshot(Check.extraPath(self.extra));
                }
            },
            .normals, .shadow => {
                if (s == 0) {
                    showOnly(world, .grid);
                    moveEntity(world, "grid", Vec3.v(0, 0, 0));
                    moveEntity(world, "grid2", Vec3.v(0, 0, 0));
                    self.setWeights(world, .grid, x.w);
                    self.setWeights(world, .grid2, .{ 0, 0, 0 });
                    setShadows(.{ .world = world, .on = x.kind == .shadow and x.shadows });
                }
                if (s == extra_len - 2) {
                    self.recordInto(.{ .world = world, .s = &self.shots[base], .model = .grid, .w_in = x.w, .curled = false, .off = Vec3.v(0, 0, 0) });
                    gx.requestScreenshot(Check.extraPath(self.extra));
                }
            },
            .vel_still, .vel_move => {
                if (s == 0) {
                    showOnly(world, .cube);
                    setShadows(.{ .world = world, .on = false });
                    common.setPass(.{ .gfx = gx, .name = "taa", .on = true });
                    common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true });
                    self.setWeights(world, .cube, if (x.kind == .vel_still) .{ 0.6, 0, 0 } else .{ 0, 0, 0 });
                }
                if (x.kind == .vel_move and s >= 1 and s < 24) self.setWeights(world, .cube, .{ 0.03 * @as(f32, @floatFromInt(s)), 0, 0 });
                if (s == extra_len + 6) {
                    self.recordInto(.{ .world = world, .s = &self.shots[base], .model = .cube, .w_in = .{ 0.03 * @as(f32, @floatFromInt(s - 1)), 0, 0 }, .curled = false, .off = Vec3.v(0, 0, 0) });
                    gx.requestScreenshot(Check.extraPath(self.extra));
                }
            },
        }
        self.extra_step += 1;
        const last: u32 = switch (x.kind) {
            .vel_still, .vel_move => extra_len + 8,
            else => extra_len,
        };
        if (self.extra_step == last) {
            self.extra_step = 0;
            self.extra += 1;
            if (self.extra == extras.len) {
                common.setPass(.{ .gfx = gx, .name = "taa", .on = false });
                common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false });
                setShadows(.{ .world = world, .on = false });
                moveEntity(world, "grid", Vec3.v(0, 0, 0));
                moveEntity(world, "grid2", Vec3.v(0, 0, 0));
                self.phase = .lod;
                self.phase_step = 0;
            }
        }
    }

    fn evaluateExtras(self: *Check, gx: *gfx.Gfx, bg: gfx.Rgba) void {
        var imgs: [extras.len]gfx.Rgba = undefined;
        var have: usize = 0;
        defer for (imgs[0..have]) |im| im.deinit();
        for (0..extras.len) |i| {
            imgs[i] = gfx.readImageFile(Check.extraPath(i)) orelse {
                self.fail("cannot read {s}", .{Check.extraPath(i)});
                return;
            };
            have += 1;
        }
        const half: i32 = @intCast(bg.w / 2);
        {
            const img = imgs[0];
            const a = &self.shots[extra_base];
            const b = &self.shots[extra_base + 1];
            const got_a = maskBoxIn(img, bg, 0, half);
            const got_b = maskBoxIn(img, bg, half, @intCast(bg.w));
            const err_a = boxError(got_a, ptsBox(a.pts[0..a.n]));
            const err_b = boxError(got_b, ptsBox(b.pts[0..b.n]));
            log.debug("checks3d: morph check {s}: lift 1 and grow 1 in one frame, the boxes are {d} and {d} px from the expected ones, {d} and {d} pixels\n", .{ extras[0].name, err_a, err_b, got_a.count, got_b.count });
            if (got_a.count == 0 or got_b.count == 0) self.fail("two entities: a box is empty", .{});
            if (err_a > box_tol or err_b > box_tol) self.fail("two entities with one model: the boxes are {d} and {d} px from the expected ones", .{ err_a, err_b });
            if (@abs(@as(i64, got_a.count) - @as(i64, got_b.count)) * 10 < got_a.count) self.fail("two entities with one model: the weights make no difference between them", .{});
        }
        {
            const img = imgs[1];
            const s = &self.shots[extra_base + 2];
            _ = s;
            const vp = self.vpOf();
            const centre = luma(img, project(gx, vp, Vec3.v(0, 0, 0)));
            const strip = luma(img, project(gx, vp, Vec3.v(1.31, 0.2, 0)));
            const left = luma(img, project(gx, vp, Vec3.v(-0.75, 0.2, 0)));
            log.debug("checks3d: morph check {s}: the strip by the moved column is {d:.2} times as bright as the face, the left of the face {d:.2} times\n", .{ extras[1].name, strip / centre, left / centre });
            if (strip / centre < 1.06) self.fail("the normal deltas do not light the strip by the moved column ({d:.2} times the face, wanted 1.06 or more)", .{strip / centre});
            if (@abs(left / centre - 1) > 0.05) self.fail("the unmoved side of the face is {d:.2} times as bright as its middle", .{left / centre});
        }
        for ([_]usize{ 2, 4 }) |off_i| {
            const off_img = imgs[off_i];
            const on_img = imgs[off_i + 1];
            const sh = &self.shots[extra_base + 2 * (off_i + 1)];
            const vp = self.vpOf();
            const ref = &self.refs[@backingInt(Model.grid)];
            const corners = [_]usize{ 0, 4, 20, 24 };
            var gp: [4]Vec3 = undefined;
            var c = Vec3.v(0, 0, 0);
            for (corners, 0..) |ci, k| {
                var v = ref.pos[ci];
                for (ref.targets, 0..) |t, ti| for (0..3) |ax| {
                    v[ax] += sh.w[ti] * t[ci][ax];
                };
                const w = Vec3.v(v[0], v[1], v[2]);
                const tt = (w.y - ground_y) / sun_toward.y;
                gp[k] = Vec3.v(w.x - sun_toward.x * tt, ground_y, w.z - sun_toward.z * tt);
                c = c.add(gp[k]);
            }
            c = c.scale(0.25);
            var inside_dark: u32 = 0;
            var inside_n: u32 = 0;
            for (gp) |g| {
                const pt = project(gx, vp, c.add(g.sub(c).scale(0.4)));
                if (!inside(bg, pt, 8)) continue;
                inside_n += 1;
                if (luma(on_img, pt) < 0.85 * luma(off_img, pt)) inside_dark += 1;
            }
            const cp = project(gx, vp, c);
            const centre_dark = luma(on_img, cp) < 0.85 * luma(off_img, cp);
            log.debug("checks3d: morph check shadow, weights {d:.0} {d:.0} {d:.0}: the ground is darker with shadows on at {d} of {d} points inside the shadow of the shape and {s} at its middle\n", .{ sh.w[0], sh.w[1], sh.w[2], inside_dark, inside_n, if (centre_dark) "darker" else "not darker" });
            if (inside_n < 3 or inside_dark < inside_n or !centre_dark) self.fail("the shadow of the morphed shape is not where its vertices put it (weights {d:.0} {d:.0} {d:.0})", .{ sh.w[0], sh.w[1], sh.w[2] });
        }
        {
            const dark_rest = darkCount(imgs[3], imgs[2]);
            const dark_grown = darkCount(imgs[5], imgs[4]);
            log.debug("checks3d: morph check shadow: {d} pixels of the ground are in the shadow at weights 0 and {d} at grow 1\n", .{ dark_rest, dark_grown });
            if (dark_rest < 3000) self.fail("the shadow of the grid covers only {d} pixels", .{dark_rest});
            if (dark_grown * 10 < dark_rest * 13 or dark_grown * 10 > dark_rest * 19) self.fail("the shadow does not follow the weights: {d} pixels at weights 0 and {d} at grow 1 (wanted 1.3 to 1.9 times)", .{ dark_rest, dark_grown });
        }
        {
            const still = imgs[6];
            const moving = imgs[7];
            var n_still: u32 = 0;
            var n_move: u32 = 0;
            var left_sum: i64 = 0;
            var left_n: i64 = 0;
            var right_sum: i64 = 0;
            var right_n: i64 = 0;
            const sh = &self.shots[extra_base + 2 * 7];
            const box = ptsBox(sh.pts[0..sh.n]);
            const mid_x = @divTrunc(box.x0 + box.x1, 2);
            var y: i32 = @max(box.y0 - 30, 0);
            while (y < @min(box.y1 + 30, @as(i32, @intCast(still.h)))) : (y += 1) {
                var x: i32 = @max(box.x0 - 30, 0);
                while (x < @min(box.x1 + 30, @as(i32, @intCast(still.w)))) : (x += 1) {
                    const o = (@as(usize, @intCast(y)) * still.w + @as(usize, @intCast(x))) * 4;
                    if (@abs(@as(i32, still.px[o]) - 128) > 5 or @abs(@as(i32, still.px[o + 1]) - 128) > 5) n_still += 1;
                    const vx = @as(i32, moving.px[o]) - 128;
                    if (@abs(vx) > 5 or @abs(@as(i32, moving.px[o + 1]) - 128) > 5) {
                        n_move += 1;
                        if (x < mid_x) {
                            left_sum += vx;
                            left_n += 1;
                        } else {
                            right_sum += vx;
                            right_n += 1;
                        }
                    }
                }
            }
            const left_mean = if (left_n > 0) @as(f32, @floatFromInt(left_sum)) / @as(f32, @floatFromInt(left_n)) else 0;
            const right_mean = if (right_n > 0) @as(f32, @floatFromInt(right_sum)) / @as(f32, @floatFromInt(right_n)) else 0;
            log.debug("checks3d: morph check velocity: the cube as its thin target rises shows motion on {d} pixels (a still morph: {d}), the mean horizontal velocity is {d:.1} on its left half and {d:.1} on its right half (it narrows)\n", .{ n_move, n_still, left_mean, right_mean });
            if (n_move < 5000) self.fail("velocity: only {d} pixels of the velocity view show the morph in motion", .{n_move});
            if (n_still * 20 > n_move) self.fail("velocity: {d} pixels show motion of a still morph, {d} of the moving one", .{ n_still, n_move });
            if (!(left_mean > 0.5 and right_mean < -0.5)) self.fail("velocity: a narrowing cube must move its left side right and its right side left ({d:.1}, {d:.1})", .{ left_mean, right_mean });
        }
    }

    fn vpOf(self: *const Check) Mat4 {
        return self.vp;
    }

    fn ribbonPalette(self: *Check, world: *ecs.World) void {
        const mr = world.get(render3d.Mesh3D, common.byName(world, "ribbon").?).?;
        const md = &e.Assets.of(world).?.models.get(mr.rt.asset).model;
        const sk = &md.skeleton.?;
        var arena: render3d.anim.skeleton_pose.PoseArena = undefined;
        arena.reset();
        const pose = arena.pose(sk);
        const ci = md.clipIndex("Curl").?;
        md.clips[ci].baked.sample(pose, md.clips[ci].duration);
        sk.palette(pose, &self.pal);
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const bg = gfx.readImageFile(path_bg) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path_bg});
            return 1;
        };
        defer bg.deinit();
        log.debug("checks3d: morph check: {d} meshes and {d} vertices in the last frame with morph targets\n", .{ gx.r3d.morph_last.meshes, gx.r3d.morph_last.vertices });

        var boxes: [cases.len]Box = undefined;
        for (cases, 0..) |c, i| {
            const img = gfx.readImageFile(Check.casePath(i)) orelse {
                self.fail("cannot read {s}", .{Check.casePath(i)});
                return 1;
            };
            defer img.deinit();
            if (img.w != bg.w or img.h != bg.h) {
                self.fail("{s}: the shot differs in size from the background", .{c.name});
                return 1;
            }
            const s = &self.shots[i];
            const got = maskBox(img, bg);
            const want = ptsBox(s.pts[0..s.n]);
            boxes[i] = got;
            if (got.count == 0) {
                self.fail("{s}: no pixel differs from the background", .{c.name});
                continue;
            }
            const err = if (c.edge) @as(i32, @intCast(@max(@abs(got.x1 - want.x1), @max(@abs(got.y0 - want.y0), @abs(got.y1 - want.y1))))) else boxError(got, want);
            var far: u32 = 0;
            for (s.pts[0..s.n]) |p| far += @intFromBool(inside(bg, p, 0) and !near(img, bg, p[0], p[1], near_tol));
            log.debug("checks3d: morph check {s}: weights {d:.2} {d:.2} {d:.2}, pixels {d}, box x {d} to {d} y {d} to {d}, expected x {d} to {d} y {d} to {d}, off by {d} px, {d} of {d} vertices off the model\n", .{ c.name, s.w[0], s.w[1], s.w[2], got.count, got.x0, got.x1, got.y0, got.y1, want.x0, want.x1, want.y0, want.y1, err, far, s.n });
            const min_pixels = if (c.edge) @as(u32, 100) else 500;
            if (got.count < min_pixels) self.fail("{s}: only {d} pixels differ from the background", .{ c.name, got.count });
            if (err > box_tol) self.fail("{s}: the box of the model is {d} px from the expected box", .{ c.name, err });
            if (far > 0) self.fail("{s}: {d} expected vertices have no model pixel within {d} px", .{ c.name, far, near_tol });
            if (c.model == .ribbon and c.curl) {
                var wrong: [max_pts][2]i32 = undefined;
                @memcpy(wrong[0..s.n], s.wrong[0..s.n]);
                const wbox = ptsBox(wrong[0..s.n]);
                const d = boxError(got, wbox);
                log.debug("checks3d: morph check {s}: with the skin before the blend the box would be x {d} to {d} y {d} to {d}, {d} px from the shot's\n", .{ c.name, wbox.x0, wbox.x1, wbox.y0, wbox.y1, d });
                if (d < 8) self.fail("the ribbon cannot tell the order of blend and skin: the boxes differ by {d} px", .{d});
            }
        }
        if (!(boxes[0].count * 20 > boxes[4].count * 21 or boxes[4].count * 20 > boxes[0].count * 21)) self.fail("the cube at angle 1 covers {d} pixels and at weight 0 {d}: the check would see no difference", .{ boxes[4].count, boxes[0].count });
        for ([_][2]usize{ .{ 0, 2 }, .{ 6, 7 }, .{ 6, 8 }, .{ 6, 9 }, .{ 12, 13 } }) |pair| {
            if (boxes[pair[0]].count == 0 or boxes[pair[1]].count == 0) continue;
            const d = boxError(boxes[pair[0]], boxes[pair[1]]);
            if (d < 8) self.fail("{s} and {s} have boxes {d} px apart: the check would see no difference", .{ cases[pair[0]].name, cases[pair[1]].name, d });
        }
        if (boxError(boxes[6], boxes[11]) < 8) self.fail("the grid with no MorphWeights does not take the file's default weights", .{});

        for ([_][]const u8{ "hand", "clip" }, 0..) |kind, ki| {
            const base = cases.len + ki * series_len;
            var prev_got: Box = undefined;
            var prev_want: Box = undefined;
            var worst_err: i32 = 0;
            var worst_extra: i32 = 0;
            var lo: i32 = std.math.maxInt(i32);
            var hi: i32 = std.math.minInt(i32);
            for (0..series_len) |j| {
                const path = if (ki == 0) Check.seriesPath("hand", j) else Check.seriesPath("clip", j);
                const img = gfx.readImageFile(path) orelse {
                    self.fail("cannot read {s}", .{path});
                    return 1;
                };
                defer img.deinit();
                const s = &self.shots[base + j];
                const got = maskBox(img, bg);
                const want = ptsBox(s.pts[0..s.n]);
                if (got.count == 0) {
                    self.fail("{s} series frame {d}: no pixel differs from the background", .{ kind, j });
                    return 1;
                }
                const err = boxError(got, want);
                worst_err = @max(worst_err, err);
                lo = @min(lo, got.x1 - got.x0);
                hi = @max(hi, got.x1 - got.x0);
                if (j > 0) {
                    const extra = stepSize(prev_got, got) - stepSize(prev_want, want);
                    worst_extra = @max(worst_extra, extra);
                    if (extra > 2) self.fail("{s} series frame {d}: the box moves {d} px more than the expected one does", .{ kind, j, extra });
                }
                if (err > box_tol) self.fail("{s} series frame {d}: the box is {d} px from the expected one (weights {d:.3} {d:.3})", .{ kind, j, err, s.w[0], s.w[1] });
                prev_got = got;
                prev_want = want;
            }
            log.debug("checks3d: morph check {s} series: {d} frames, the box is at most {d} px from the expected one and moves at most {d} px more than it, widths from {d} to {d} px\n", .{ kind, series_len, worst_err, worst_extra, lo, hi });
            if (hi - lo < 20) self.fail("{s} series: the shape hardly moves (widths {d} to {d} px)", .{ kind, lo, hi });
        }
        self.evaluateExtras(gx, bg);
        log.debug("checks3d: morph check clip weights: {d:.6} at most from the file's keys, between {d:.3} and {d:.3}\n", .{ self.clip_err, self.clip_lo, self.clip_hi });
        if (self.clip_err > 1e-4) self.fail("the weights the Animator3D wrote are {d:.6} from the file's keys", .{self.clip_err});
        if (self.clip_hi - self.clip_lo < 0.3) self.fail("the clip's weights hardly change ({d:.3} to {d:.3})", .{ self.clip_lo, self.clip_hi });
        if (!self.failed) log.debug("checks3d: morph check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn casePath(i: usize) [:0]const u8 {
        const paths = comptime common.shotNames(cases.len, "zig-out/morph_case_{d:0>2}.png", .{});
        return paths[i];
    }

    fn seriesPath(comptime kind: []const u8, i: usize) [:0]const u8 {
        const paths = comptime common.shotNames(series_len, "zig-out/morph_" ++ kind ++ "_{d:0>2}.png", .{});
        return paths[i];
    }

    fn extraPath(i: usize) [:0]const u8 {
        const paths = comptime common.shotNames(extras.len, "zig-out/morph_extra_{d:0>2}.png", .{});
        return paths[i];
    }

    fn applyRows(r: Rows, p: [3]f32) [3]f32 {
        return .{
            r[0] * p[0] + r[1] * p[1] + r[2] * p[2] + r[3],
            r[4] * p[0] + r[5] * p[1] + r[6] * p[2] + r[7],
            r[8] * p[0] + r[9] * p[1] + r[10] * p[2] + r[11],
        };
    }
};

const Box = struct { x0: i32, x1: i32, y0: i32, y1: i32, count: u32 = 0 };

fn ptsBox(px: []const [2]i32) Box {
    var b: Box = .{ .x0 = std.math.maxInt(i32), .x1 = std.math.minInt(i32), .y0 = std.math.maxInt(i32), .y1 = std.math.minInt(i32) };
    for (px) |p| {
        b.x0 = @min(b.x0, p[0]);
        b.x1 = @max(b.x1, p[0]);
        b.y0 = @min(b.y0, p[1]);
        b.y1 = @max(b.y1, p[1]);
    }
    return b;
}

fn boxError(a: Box, b: Box) i32 {
    return @intCast(@max(@max(@abs(a.x0 - b.x0), @abs(a.x1 - b.x1)), @max(@abs(a.y0 - b.y0), @abs(a.y1 - b.y1))));
}

fn stepSize(a: Box, b: Box) i32 {
    return boxError(a, b);
}

fn differs(img: gfx.Rgba, bg: gfx.Rgba, x: i32, y: i32) bool {
    if (x < 0 or y < 0 or x >= @as(i32, @intCast(img.w)) or y >= @as(i32, @intCast(img.h))) return false;
    const o = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
    for (0..3) |c| {
        const d = @as(i32, img.px[o + c]) - @as(i32, bg.px[o + c]);
        if (@abs(d) > diff_min) return true;
    }
    return false;
}

fn near(img: gfx.Rgba, bg: gfx.Rgba, x: i32, y: i32, r: i32) bool {
    var j: i32 = -r;
    while (j <= r) : (j += 1) {
        var i: i32 = -r;
        while (i <= r) : (i += 1) if (differs(img, bg, x + i, y + j)) return true;
    }
    return false;
}

fn maskBox(img: gfx.Rgba, bg: gfx.Rgba) Box {
    var b: Box = .{ .x0 = std.math.maxInt(i32), .x1 = std.math.minInt(i32), .y0 = std.math.maxInt(i32), .y1 = std.math.minInt(i32) };
    var y: i32 = 0;
    while (y < @as(i32, @intCast(img.h))) : (y += 1) {
        var x: i32 = 0;
        while (x < @as(i32, @intCast(img.w))) : (x += 1) {
            if (!differs(img, bg, x, y)) continue;
            b.count += 1;
            b.x0 = @min(b.x0, x);
            b.x1 = @max(b.x1, x);
            b.y0 = @min(b.y0, y);
            b.y1 = @max(b.y1, y);
        }
    }
    return b;
}

fn project(gx: *gfx.Gfx, vp: Mat4, p: Vec3) [2]i32 {
    const clip = vp.transform4(p);
    const fb = gx.fbSize();
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(fb.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(fb.h))),
    };
}

const path_bg = "zig-out/morph_bg.png";

fn darkCount(on: gfx.Rgba, off: gfx.Rgba) u32 {
    var n: u32 = 0;
    var o: usize = 0;
    while (o < on.w * on.h * 4) : (o += 4) {
        const a = @as(i32, on.px[o]) + @as(i32, on.px[o + 1]) + @as(i32, on.px[o + 2]);
        const b = @as(i32, off.px[o]) + @as(i32, off.px[o + 1]) + @as(i32, off.px[o + 2]);
        if (b > 60 and a * 100 < b * 80) n += 1;
    }
    return n;
}

fn moveEntity(world: *ecs.World, name: []const u8, pos: Vec3) void {
    const ent = common.byName(world, name) orelse return;
    (world.get(e.transform.Transform3D, ent) orelse return).pos = pos;
}

fn setShadows(o: struct { world: *ecs.World, on: bool }) void {
    const ent = common.byName(o.world, "sun") orelse return;
    (o.world.get(render3d.DirectionalLight3D, ent) orelse return).cast_shadows = o.on;
}

fn inside(img: gfx.Rgba, p: [2]i32, margin: i32) bool {
    return p[0] >= margin and p[1] >= margin and p[0] < @as(i32, @intCast(img.w)) - margin and p[1] < @as(i32, @intCast(img.h)) - margin;
}

fn luma(img: gfx.Rgba, p: [2]i32) f32 {
    var sum: f32 = 0;
    var j: i32 = -1;
    while (j <= 1) : (j += 1) {
        var i: i32 = -1;
        while (i <= 1) : (i += 1) {
            const x = std.math.clamp(p[0] + i, 0, @as(i32, @intCast(img.w)) - 1);
            const y = std.math.clamp(p[1] + j, 0, @as(i32, @intCast(img.h)) - 1);
            const o = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
            sum += 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
        }
    }
    return @max(sum / 9, 1);
}

fn maskBoxIn(img: gfx.Rgba, bg: gfx.Rgba, x0: i32, x1: i32) Box {
    var b: Box = .{ .x0 = std.math.maxInt(i32), .x1 = std.math.minInt(i32), .y0 = std.math.maxInt(i32), .y1 = std.math.minInt(i32) };
    var y: i32 = 0;
    while (y < @as(i32, @intCast(img.h))) : (y += 1) {
        var x: i32 = x0;
        while (x < x1) : (x += 1) {
            if (!differs(img, bg, x, y)) continue;
            b.count += 1;
            b.x0 = @min(b.x0, x);
            b.x1 = @max(b.x1, x);
            b.y0 = @min(b.y0, y);
            b.y1 = @max(b.y1, y);
        }
    }
    return b;
}

fn placeCamera(world: *ecs.World) void {
    const ent = common.byName(world, "check camera") orelse return;
    const t = world.get(e.transform.Transform3D, ent) orelse return;
    t.pos = Vec3.v(0, 1.0, 9);
}

fn showOnly(world: *ecs.World, which: ?Model) void {
    for (names, 0..) |n, i| {
        const ent = common.byName(world, n) orelse continue;
        const mr = world.get(render3d.Mesh3D, ent) orelse continue;
        mr.visible = if (which) |m| @backingInt(m) == i else false;
    }
}

const RefGlb = struct {
    pos: [][3]f32,
    targets: [][][3]f32,
    defaults: [nt]f32,
    node: Mat4,
    times: []f32,
    keys: []f32,

    const J = struct {
        nodes: []const JNode = &.{},
        meshes: []const JMesh = &.{},
        accessors: []const JAcc = &.{},
        // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
        bufferViews: []const JView = &.{},
        animations: []const JAnim = &.{},
    };
    const JNode = struct { mesh: ?u32 = null, translation: ?[3]f32 = null, rotation: ?[4]f32 = null, scale: ?[3]f32 = null };
    // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
    const JTarget = struct { POSITION: ?u32 = null };
    // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
    const JPrim = struct { attributes: struct { POSITION: u32 }, targets: []const JTarget = &.{} };
    const JMesh = struct { primitives: []const JPrim, weights: []const f32 = &.{} };
    const JSparse = struct {
        count: u32,
        // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
        indices: struct { bufferView: u32, byteOffset: u32 = 0, componentType: u32 },
        // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
        values: struct { bufferView: u32, byteOffset: u32 = 0 },
    };
    // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
    const JAcc = struct { bufferView: ?u32 = null, byteOffset: u32 = 0, componentType: u32 = 5126, count: u32, type: []const u8 = "", sparse: ?JSparse = null };
    // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
    const JView = struct { byteOffset: u32 = 0, byteLength: u32 = 0, byteStride: ?u32 = null };
    const JSampler = struct { input: u32, output: u32 };
    const JChannel = struct { sampler: u32, target: struct { path: []const u8 = "" } };
    const JAnim = struct { samplers: []const JSampler = &.{}, channels: []const JChannel = &.{} };

    fn read(gpa: std.mem.Allocator, files: *const e.fileio.AssetFiles, rel: []const u8) !RefGlb {
        const data = files.read(rel) orelse return error.NotFound;
        if (data.len < 20 or !std.mem.eql(u8, data[0..4], "glTF")) return error.Invalid;
        const jlen = std.mem.readInt(u32, data[12..16], .little);
        const json_text = data[20..][0..jlen];
        const bin = data[20 + jlen + 8 ..];
        const parsed = try std.json.parseFromSlice(J, gpa, json_text, .{ .ignore_unknown_fields = true });
        const j = parsed.value;
        var node_i: usize = 0;
        for (j.nodes, 0..) |n, i| if (n.mesh != null) {
            node_i = i;
            break;
        };
        const nd = j.nodes[node_i];
        const mesh = j.meshes[nd.mesh.?];
        const prim = mesh.primitives[0];
        var r: RefGlb = .{ .pos = undefined, .targets = undefined, .defaults = @splat(0), .node = undefined, .times = &.{}, .keys = &.{} };
        r.pos = try readVec3(gpa, j, bin, prim.attributes.POSITION);
        r.targets = try gpa.alloc([][3]f32, prim.targets.len);
        for (prim.targets, 0..) |t, ti| r.targets[ti] = if (t.POSITION) |a| try readVec3(gpa, j, bin, a) else try gpa.alloc([3]f32, r.pos.len);
        for (mesh.weights, 0..) |w, i| if (i < nt) {
            r.defaults[i] = w;
        };
        const t = nd.translation orelse .{ 0, 0, 0 };
        const q = nd.rotation orelse .{ 0, 0, 0, 1 };
        const s = nd.scale orelse .{ 1, 1, 1 };
        r.node = Mat4.compose(Vec3.v(t[0], t[1], t[2]), .{ .x = q[0], .y = q[1], .z = q[2], .w = q[3] }, Vec3.v(s[0], s[1], s[2]));
        for (j.animations) |an| for (an.channels) |ch| {
            if (!std.mem.eql(u8, ch.target.path, "weights") or r.times.len > 0) continue;
            const sm = an.samplers[ch.sampler];
            r.times = try readScalars(gpa, j, bin, sm.input);
            r.keys = try readScalars(gpa, j, bin, sm.output);
        };
        return r;
    }

    fn world(r: *const RefGlb, p: [3]f32) Vec3 {
        return r.node.transformPoint(Vec3.v(p[0], p[1], p[2]));
    }

    fn sampleWeights(r: *const RefGlb, time: f32, out: *[nt]f32) void {
        out.* = @splat(0);
        const nk = r.times.len;
        if (nk < 2) return;
        const per = r.keys.len / nk;
        var k: usize = 0;
        while (k + 2 < nk and r.times[k + 1] <= time) k += 1;
        const u = std.math.clamp((time - r.times[k]) / (r.times[k + 1] - r.times[k]), 0, 1);
        for (0..@min(per, nt)) |i| out[i] = r.keys[k * per + i] + (r.keys[(k + 1) * per + i] - r.keys[k * per + i]) * u;
    }
};

fn viewBytes(j: RefGlb.J, bin: []const u8, view: u32, extra: u32) []const u8 {
    return bin[j.bufferViews[view].byteOffset + extra ..];
}

fn readScalars(gpa: std.mem.Allocator, j: RefGlb.J, bin: []const u8, acc_i: u32) ![]f32 {
    const a = j.accessors[acc_i];
    const per: usize = if (std.mem.eql(u8, a.type, "SCALAR")) 1 else 3;
    const out = try gpa.alloc(f32, a.count * per);
    @memset(out, 0);
    if (a.bufferView) |bv| {
        const b = viewBytes(j, bin, bv, a.byteOffset);
        for (out, 0..) |*o, i| o.* = @bitCast(std.mem.readInt(u32, b[i * 4 ..][0..4], .little));
    }
    return out;
}

fn readVec3(gpa: std.mem.Allocator, j: RefGlb.J, bin: []const u8, acc_i: u32) ![][3]f32 {
    const a = j.accessors[acc_i];
    const out = try gpa.alloc([3]f32, a.count);
    @memset(out, .{ 0, 0, 0 });
    if (a.bufferView) |bv| {
        const stride: usize = j.bufferViews[bv].byteStride orelse 12;
        const b = viewBytes(j, bin, bv, a.byteOffset);
        for (out, 0..) |*o, i| for (0..3) |k| {
            o[k] = @bitCast(std.mem.readInt(u32, b[i * stride + k * 4 ..][0..4], .little));
        };
    }
    if (a.sparse) |sp| {
        const ib = viewBytes(j, bin, sp.indices.bufferView, sp.indices.byteOffset);
        const vb = viewBytes(j, bin, sp.values.bufferView, sp.values.byteOffset);
        for (0..sp.count) |n| {
            const idx: usize = switch (sp.indices.componentType) {
                5121 => ib[n],
                5123 => std.mem.readInt(u16, ib[n * 2 ..][0..2], .little),
                else => std.mem.readInt(u32, ib[n * 4 ..][0..4], .little),
            };
            for (0..3) |k| out[idx][k] = @bitCast(std.mem.readInt(u32, vb[n * 12 + k * 4 ..][0..4], .little));
        }
    }
    return out;
}
