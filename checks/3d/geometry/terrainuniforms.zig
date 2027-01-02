//! Rendered checks of the uniforms a large terrain takes (needs a window and a GPU), on `scenes/terrainuniforms.scene`:
//! a flat red terrain of 4097 x 4097 samples, 128 x 128 chunks, seen whole from above. Each check starts once every
//! model of the terrain has its GPU buffers (the terrain loads a model a frame).
//!
//! - `terrainuniforms`: with SSR and TAA on, so that every mesh stage draws the terrain, the frame fits the uniform
//!   buffer, the picture shows the terrain at its middle and near its four corners, and no stage asks for more than
//!   `chunk_bytes_most` bytes of uniforms per chunk. The bytes per chunk of each stage are logged at `debug`.
//!   `--run=small` gives the run a uniform buffer of `small_buffer` bytes and adds `extra_terrains` small terrains,
//!   each drawn with blocks of its own: the frame does not fit, and the run must log one error and go on drawing.
//!   `--run=particles` does the same with `extra_emitters` particle emitters in place of the terrains, and the
//!   particles stage must be what asked for more than the buffer holds. Both pass at once on a backend without a
//!   uniform buffer (OpenGL).
//! - `editorterrainuniforms`: the same scene in the editor with the Scene and the Game view side by side, the
//!   Scene view looking down on the whole terrain: no frame overflows the buffer and both views show the terrain in
//!   their middle.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const m3 = e.math3d;
const terrain = e.render3d.terrain;
const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;

const small_buffer = 256 * 1024;
const extra_terrains = 96;
const extra_emitters = 400;
const chunk_bytes_most: f64 = 1;
const chunks_side = 128;
const settle = 30;
const load_frames = 400;
const red_margin: f32 = 30;

fn isRed(c: [3]f32) bool {
    return c[0] > c[1] + red_margin and c[0] > c[2] + red_margin;
}

fn chunksOf(gx: *gfx.Gfx) usize {
    var n: usize = 0;
    for (gx.r3d.terrains.entries.items) |en| n += en.chunks.len;
    return n;
}

fn loaded(gx: *gfx.Gfx) bool {
    const entries = gx.r3d.terrains.entries.items;
    if (entries.len == 0 or entries[0].pages.items.len == 0) return false;
    for (entries[0].pages.items) |pg| {
        if (!gx.r3d.frame.models.alive(pg.model) or gx.r3d.frame.models.get(pg.model).meshes[0].parts[0].ib.id == 0) return false;
    }
    return true;
}

fn fail(comptime fmt: []const u8, args: anytype) u8 {
    log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
    return 1;
}

pub const game = struct {
    const shot = "zig-out/terrainuniforms.png";
    const points = [_]Vec3{ Vec3.v(0, 0, 0), Vec3.v(-500, 0, -500), Vec3.v(500, 0, -500), Vec3.v(-500, 0, 500), Vec3.v(500, 0, 500) };

    const Run = enum { check, small, particles };

    pub const Check = struct {
        t0: u32 = 0,
        run: Run = .check,
        overflowed: bool = false,
        vp: Mat4 = Mat4.identity,
        stats: e.render3d.render.Stats = .{},

        pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
            self.run = std.meta.stringToEnum(Run, run) orelse .check;
            if (self.run != .check) log.expectErr(.{ .contains = "uniform buffer" });
        }

        pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
            const gx = gfx.Gfx.of(world).?;
            if (tick_count < 4 or frames < 4) return null;
            if (self.t0 == 0) {
                if (!loaded(gx)) return if (frames > load_frames) fail("terrainuniforms: the terrain's models have no GPU buffers after {d} frames", .{frames}) else null;
                self.t0 = frames;
                common.setPass(.{ .gfx = gx, .name = "taa", .on = true });
                switch (self.run) {
                    .check => {},
                    .small => for (0..extra_terrains) |i| {
                        const x: f32 = @floatFromInt(i % 12);
                        const z: f32 = @floatFromInt(i / 12);
                        _ = world.spawn(.{ e.transform.Transform3D{ .pos = Vec3.v(-440 + 80 * x, 2, -440 + 110 * z) }, terrain.Terrain3D{ .resolution = 17, .size = .{ .x = 8, .y = 8 } } });
                    },
                    .particles => for (0..extra_emitters) |i| {
                        const x: f32 = @floatFromInt(i % 20);
                        const z: f32 = @floatFromInt(i / 20);
                        _ = world.spawn(.{ e.transform.Transform3D{ .pos = Vec3.v(-475 + 50 * x, 5, -475 + 50 * z) }, e.render3d.GpuParticles3D{ .amount = 16, .size = .{ .x = 4, .y = 4 } } });
                    },
                }
                return null;
            }
            const k = frames - self.t0;
            if (k > 2 and gx.uniforms.overflowing) self.overflowed = true;
            if (k == settle) {
                self.vp = gx.r3d.frame.vp;
                self.stats = gx.r3d.last_stats;
                gx.requestScreenshot(shot);
            }
            if (k == settle + 4) return if (self.run == .check) self.evaluate(gx) else self.evaluateSmall(gx);
            return null;
        }

        fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
            const chunks = chunksOf(gx);
            if (chunks != chunks_side * chunks_side) return fail("terrainuniforms: the terrain has {d} chunks, wanted {d}", .{ chunks, chunks_side * chunks_side });
            if (self.overflowed) return fail("terrainuniforms: a frame needed more uniforms than the buffer of {d} bytes holds", .{gx.uniforms.size});
            var failed = false;
            var it = self.stats.uniform_bytes.iterator();
            while (it.next()) |en| {
                if (en.value.* == 0) continue;
                const per_chunk = @as(f64, @floatFromInt(en.value.*)) / @as(f64, @floatFromInt(chunks));
                log.debug("checks3d: terrainuniforms check: stage {t}: {d} bytes of uniforms, {d:.3} per chunk\n", .{ en.key, en.value.*, per_chunk });
                if (per_chunk > chunk_bytes_most) {
                    failed = true;
                    _ = fail("terrainuniforms: the {t} stage asks for {d:.1} bytes of uniforms per chunk, wanted at most {d}", .{ en.key, per_chunk, chunk_bytes_most });
                }
            }
            const img = gfx.readImageFile(shot) orelse return fail("terrainuniforms: cannot read " ++ shot ++ " (a screenshot needs Metal, or a GL build)", .{});
            defer img.deinit();
            for (points) |p| {
                const c = common.mean(img, common.pixelOf(self.vp, p, img));
                log.debug("checks3d: terrainuniforms check: at {d:.0},{d:.0} the picture is {d:.0},{d:.0},{d:.0}\n", .{ p.x, p.z, c[0], c[1], c[2] });
                if (!isRed(c)) {
                    failed = true;
                    _ = fail("terrainuniforms: at {d:.0},{d:.0} the picture is {d:.0},{d:.0},{d:.0}, wanted the red of the terrain", .{ p.x, p.z, c[0], c[1], c[2] });
                }
            }
            if (failed) return 1;
            log.debug("checks3d: terrainuniforms check ok\n", .{});
            return 0;
        }

        fn evaluateSmall(self: *Check, gx: *gfx.Gfx) u8 {
            const logged = log.expectedErrCount();
            _ = log.endExpectedErr();
            if (gx.uniforms.size == 0) {
                log.debug("checks3d: terrainuniforms {t} check: skipped, this backend has no uniform buffer to overflow\n", .{self.run});
                return 0;
            }
            const particle_bytes = self.stats.uniform_bytes.get(.particles);
            log.debug("checks3d: terrainuniforms {t} check: buffer of {d} bytes, overflowed: {}, errors logged: {d}, the particles stage asked for {d} bytes\n", .{ self.run, gx.uniforms.size, self.overflowed, logged, particle_bytes });
            if (gx.uniforms.size != small_buffer) return fail("terrainuniforms {t}: the uniform buffer holds {d} bytes, wanted {d}", .{ self.run, gx.uniforms.size, small_buffer });
            if (!self.overflowed) return fail("terrainuniforms {t}: no frame overflowed the buffer of {d} bytes: the run checks nothing", .{ self.run, small_buffer });
            if (logged != 1) return fail("terrainuniforms {t}: {d} errors about the uniform buffer, wanted one", .{ self.run, logged });
            if (self.run == .particles and particle_bytes <= gx.uniforms.limit) return fail("terrainuniforms particles: the particles stage asked for {d} bytes, no more than the {d} the draws may fill: something else overflowed", .{ particle_bytes, gx.uniforms.limit });
            log.debug("checks3d: terrainuniforms {t} check ok\n", .{self.run});
            return 0;
        }
    };
};

pub const editor = struct {
    const shot = "zig-out/terrainuniforms_editor.png";

    pub const Check = struct {
        scene: ?[4]f32 = null,
        game: ?[4]f32 = null,
        overflowed: bool = false,
        chunks: usize = 0,

        pub fn hook(self: *Check) e.editor.ScriptHook {
            return .{ .ctx = self, .step = step };
        }

        fn evaluate(self: *Check) u8 {
            if (self.chunks != chunks_side * chunks_side) return fail("editorterrainuniforms: the terrain has {d} chunks, wanted {d}", .{ self.chunks, chunks_side * chunks_side });
            if (self.overflowed) return fail("editorterrainuniforms: a frame needed more uniforms than the buffer holds", .{});
            const scene = self.scene orelse return fail("editorterrainuniforms: the Scene view drew no picture", .{});
            const game_rect = self.game orelse return fail("editorterrainuniforms: the Game view drew no picture", .{});
            const img = gfx.readImageFile(shot) orelse return fail("editorterrainuniforms: cannot read " ++ shot ++ " (a screenshot needs Metal, or a GL build)", .{});
            defer img.deinit();
            var failed = false;
            for ([_][4]f32{ scene, game_rect }, [_][]const u8{ "Scene", "Game" }) |r, name| {
                const c = common.mean(img, .{ @intFromFloat(r[0] + r[2] / 2), @intFromFloat(r[1] + r[3] / 2) });
                log.debug("checks3d: editorterrainuniforms check: the middle of the {s} view is {d:.0},{d:.0},{d:.0}\n", .{ name, c[0], c[1], c[2] });
                if (!isRed(c)) {
                    failed = true;
                    _ = fail("editorterrainuniforms: the middle of the {s} view is {d:.0},{d:.0},{d:.0}, wanted the red of the terrain", .{ name, c[0], c[1], c[2] });
                }
            }
            if (failed) return 1;
            log.debug("checks3d: editorterrainuniforms check ok\n", .{});
            return 0;
        }
    };

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *Check = @ptrCast(@alignCast(ctx.?));
        if (frame > 40 and s.ed.gx.uniforms.overflowing) self.overflowed = true;
        switch (frame) {
            20 => {
                s.hideGraphPanel();
                s.splitViews();
                s.focusWindow("Scene");
            },
            30 => {
                s.showSceneOverlays(.{ .on = false });
                s.setCamera3(.{ .eye = Vec3.v(0, 1400, 0), .pitch = -1.5, .far = 3000 });
            },
            240 => {
                if (!loaded(s.ed.gx)) self.chunks = 0 else self.chunks = chunksOf(s.ed.gx);
                self.scene = s.sceneViewRect();
                self.game = s.gameViewRect();
                s.screenshot(shot);
            },
            250 => s.quit(self.evaluate()),
            else => {},
        }
    }
};
