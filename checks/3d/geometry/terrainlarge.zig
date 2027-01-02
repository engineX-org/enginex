//! Rendered checks of the largest terrain (needs a window and a GPU), on `scenes/terrainlarge.scene`: a flat red
//! terrain of 4097 x 4097 samples, 1024 m a side, seen from above near its +x +z corner, whose chunks the last
//! models hold.
//!
//! - `terrainlarge`: every model of the terrain gets its GPU buffers within `load_frames` frames, no model of it
//!   uploads more than a frame writes, and the picture shows the red terrain near the corner and the ground past
//!   its edge. `--run=smallpool` gives the run a buffer pool too small for the terrain: the run logs one error that
//!   names the terrain's size and the pool, draws no terrain, and goes on to the end.
//! - `editorterrainlarge`: the same scene in the editor with the Scene and the Game view side by side, both looking
//!   at the corner: both views show the red terrain.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const m3 = e.math3d;
const assets = e.render3d.assets;
const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;

const samples = 4097;
const chunks_side = 128;
const load_frames = 400;
const settle = 10;
const red_margin: f32 = 30;
const inside = [_]Vec3{ Vec3.v(500, 0, 500), Vec3.v(440, 0, 470), Vec3.v(505, 0, 455) };
const outside = Vec3.v(530, 0, 490);

fn isRed(c: [3]f32) bool {
    return c[0] > c[1] + red_margin and c[0] > c[2] + red_margin;
}

fn fail(comptime fmt: []const u8, args: anytype) u8 {
    log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
    return 1;
}

/// How many models of the first terrain have their GPU buffers, and how many it has.
fn uploaded(gx: *gfx.Gfx) [2]usize {
    const entries = gx.r3d.terrains.entries.items;
    if (entries.len == 0) return .{ 0, 0 };
    var n: usize = 0;
    for (entries[0].pages.items) |pg| {
        if (!gx.r3d.frame.models.alive(pg.model)) continue;
        if (gx.r3d.frame.models.get(pg.model).meshes[0].ib.id != 0) n += 1;
    }
    return .{ n, entries[0].pages.items.len };
}

pub const game = struct {
    const shot = "zig-out/terrainlarge.png";

    pub const Check = struct {
        small_pool: bool = false,
        loaded_at: ?u32 = null,
        vp: Mat4 = Mat4.identity,

        pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
            self.small_pool = std.mem.eql(u8, run, "smallpool");
            if (self.small_pool) log.expectErr(.{ .contains = "a terrain of 4097 x 4097 samples" });
        }

        pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
            const gx = gfx.Gfx.of(world).?;
            if (tick_count < 4 or frames < 4) return null;
            if (self.small_pool) return if (frames == 60) self.evaluateSmallPool(gx) else null;
            const up = uploaded(gx);
            if (self.loaded_at == null) {
                if (up[1] > 0 and up[0] == up[1]) {
                    self.loaded_at = frames;
                    log.debug("checks3d: terrainlarge check: {d} models uploaded by frame {d}\n", .{ up[1], frames });
                } else if (frames > load_frames) return fail("terrainlarge: {d} of the terrain's {d} models have GPU buffers after {d} frames", .{ up[0], up[1], frames });
                return null;
            }
            const k = frames - self.loaded_at.?;
            if (k == settle) {
                self.vp = gx.r3d.frame.vp;
                gx.requestScreenshot(shot);
            }
            if (k == settle + 4) return self.evaluate(gx);
            return null;
        }

        fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
            const en = &gx.r3d.terrains.entries.items[0];
            if (en.samples != samples or en.chunks.len != chunks_side * chunks_side) return fail("terrainlarge: the terrain has {d} samples and {d} chunks, wanted {d} and {d}", .{ en.samples, en.chunks.len, samples, chunks_side * chunks_side });
            for (en.pages.items) |pg| {
                const mesh = gx.r3d.frame.models.get(pg.model).model.meshes[0];
                const bytes = 2 * mesh.vertices.len * @sizeOf(assets.Vertex) + mesh.indices.len * 4;
                if (bytes > assets.upload_per_frame) return fail("terrainlarge: a model of the terrain uploads {d} bytes, more than the {d} a frame writes", .{ bytes, assets.upload_per_frame });
            }
            const img = gfx.readImageFile(shot) orelse return fail("terrainlarge: cannot read " ++ shot ++ " (a screenshot needs Metal, or a GL build)", .{});
            defer img.deinit();
            var failed = false;
            for (inside) |p| {
                const c = common.mean(img, common.pixelOf(self.vp, p, img));
                log.debug("checks3d: terrainlarge check: at {d:.0},{d:.0} the picture is {d:.0},{d:.0},{d:.0}\n", .{ p.x, p.z, c[0], c[1], c[2] });
                if (!isRed(c)) {
                    failed = true;
                    _ = fail("terrainlarge: at {d:.0},{d:.0} the picture is {d:.0},{d:.0},{d:.0}, wanted the red of the terrain", .{ p.x, p.z, c[0], c[1], c[2] });
                }
            }
            const past = common.mean(img, common.pixelOf(self.vp, outside, img));
            log.debug("checks3d: terrainlarge check: past the edge the picture is {d:.0},{d:.0},{d:.0}\n", .{ past[0], past[1], past[2] });
            if (isRed(past)) return fail("terrainlarge: past the terrain's edge the picture is red: the view is off", .{});
            if (failed) return 1;
            log.debug("checks3d: terrainlarge check ok\n", .{});
            return 0;
        }

        fn evaluateSmallPool(_: *Check, gx: *gfx.Gfx) u8 {
            const logged = log.expectedErrCount();
            _ = log.endExpectedErr();
            const pages = if (gx.r3d.terrains.entries.items.len > 0) gx.r3d.terrains.entries.items[0].pages.items.len else 0;
            log.debug("checks3d: terrainlarge smallpool check: {d} errors about the terrain, {d} models made\n", .{ logged, pages });
            if (logged != 1) return fail("terrainlarge smallpool: {d} errors about the terrain, wanted one", .{logged});
            if (pages != 0) return fail("terrainlarge smallpool: the terrain made {d} models in a pool too small for it", .{pages});
            log.debug("checks3d: terrainlarge smallpool check ok\n", .{});
            return 0;
        }
    };
};

pub const editor = struct {
    const shot = "zig-out/terrainlarge_editor.png";

    pub const Check = struct {
        scene: ?[4]f32 = null,
        game: ?[4]f32 = null,
        ready: bool = false,

        pub fn hook(self: *Check) e.editor.ScriptHook {
            return .{ .ctx = self, .step = step };
        }

        fn evaluate(self: *Check) u8 {
            if (!self.ready) return fail("editorterrainlarge: the terrain's models have no GPU buffers by the shot", .{});
            const scene = self.scene orelse return fail("editorterrainlarge: the Scene view drew no picture", .{});
            const game_rect = self.game orelse return fail("editorterrainlarge: the Game view drew no picture", .{});
            const img = gfx.readImageFile(shot) orelse return fail("editorterrainlarge: cannot read " ++ shot ++ " (a screenshot needs Metal, or a GL build)", .{});
            defer img.deinit();
            var failed = false;
            for ([_][4]f32{ scene, game_rect }, [_][]const u8{ "Scene", "Game" }) |r, name| {
                const c = common.mean(img, .{ @intFromFloat(r[0] + r[2] / 2), @intFromFloat(r[1] + r[3] / 2) });
                log.debug("checks3d: editorterrainlarge check: the middle of the {s} view is {d:.0},{d:.0},{d:.0}\n", .{ name, c[0], c[1], c[2] });
                if (!isRed(c)) {
                    failed = true;
                    _ = fail("editorterrainlarge: the middle of the {s} view is {d:.0},{d:.0},{d:.0}, wanted the red of the terrain", .{ name, c[0], c[1], c[2] });
                }
            }
            if (failed) return 1;
            log.debug("checks3d: editorterrainlarge check ok\n", .{});
            return 0;
        }
    };

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *Check = @ptrCast(@alignCast(ctx.?));
        switch (frame) {
            20 => {
                s.hideGraphPanel();
                s.splitViews();
                s.focusWindow("Scene");
            },
            30 => {
                s.showSceneOverlays(.{ .on = false });
                s.setCamera3(.{ .eye = Vec3.v(470, 60, 470), .pitch = -1.5, .far = 400 });
            },
            240 => {
                const up = uploaded(s.ed.gx);
                self.ready = up[1] > 0 and up[0] == up[1];
                self.scene = s.sceneViewRect();
                self.game = s.gameViewRect();
                s.screenshot(shot);
            },
            250 => s.quit(self.evaluate()),
            else => {},
        }
    }
};
