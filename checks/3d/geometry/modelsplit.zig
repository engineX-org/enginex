//! Rendered check of a model from a file that does not fit one GPU buffer: `checks3d --check=modelsplit`, needs a
//! window and a GPU. `split_mesh.gltf` (from `tools/make_model_limits.py`) is one mesh of four boxes, red, green, blue
//! and red, each its own primitive of 24 vertices. The check lowers `Models.max_buffer_bytes`, so the mesh no longer
//! fits one buffer:
//!
//! - The run `check` sets 2048 bytes, more than one box and less than two, before the model loads. The mesh takes
//!   four parts, and each box shows in its colour where the file puts it.
//! - The run `lodchange` loads the model at the device's limit, in one part, then sets 2048 bytes and turns the
//!   levels of detail on. The mesh splits again into four parts, and each box shows in its colour.
//! - The run `toolarge` sets 1024 bytes, less than one box. The model fails to load with one line in the log that
//!   names the primitive, the limit and its size, it draws nothing, and the cube beside it still draws.
//! - The run `skinned` sets 1024 bytes and loads `bind_pose.gltf`, a skinned bar of 24 vertices, whose vertices are a
//!   storage buffer and do not split. It fails to load with one line in the log that names the mesh, the limit and
//!   its size, and the cube still draws.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

const boxes_path = "checks/split_mesh.gltf";
const bar_path = "checks/bind_pose.gltf";
const shot_png = "zig-out/modelsplit.png";
const box_x = [_]f32{ -3, -1, 1, 3 };
const box_channel = [_]usize{ 0, 1, 2, 0 };
const split_limit = 2048;
const refused_limit = 1024;
const refused_line = "split_mesh.gltf: primitive 0 of mesh 'boxes' needs more than the 1024 bytes of one GPU buffer: 1536 of vertices";
const skinned_line = "bind_pose.gltf: the vertices of mesh 0 need more than the 1024 bytes of one GPU storage buffer: 1536";
const cube_at = Vec3.v(0, 2.5, 0.5);
const lod_at = 8;

const Run = enum { check, lodchange, toolarge, skinned };

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    run: Run = .check,
    model: ?ecs.Entity = null,
    parts_before: usize = 0,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.run = std.meta.stringToEnum(Run, run) orelse .check;
        switch (self.run) {
            .toolarge => log.expectErr(.{ .contains = refused_line }),
            .skinned => log.expectErr(.{ .contains = skinned_line }),
            .check, .lodchange => {},
        }
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        const models = &e.Assets.of(world).?.models;
        if (tick_count < 10 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (k == 0) {
            const limits = gfx.bufferLimits();
            log.debug("checks3d: modelsplit: the device makes buffers of up to {d} bytes and storage buffers of up to {d}\n", .{ limits.buffer, limits.storage });
            models.max_buffer_bytes = switch (self.run) {
                .check => split_limit,
                .lodchange => null,
                .toolarge, .skinned => refused_limit,
            };
            const path = if (self.run == .skinned) bar_path else boxes_path;
            self.model = world.spawn(.{ e.transform.Transform3D{}, render3d.Mesh3D{ .mesh = path, .cast_shadows = false } });
            return null;
        }
        const mesh = world.get(render3d.Mesh3D, self.model.?).?;
        const settled = mesh.rt.failed or mesh.rt.asset != render3d.assets.invalid;
        if (!settled) return if (k > 60) self.bail("the model neither loaded nor failed") else null;
        if (self.run == .lodchange and k == lod_at) {
            self.parts_before = models.get(mesh.rt.asset).meshes[0].parts.len;
            models.max_buffer_bytes = split_limit;
            models.lod.enabled = true;
        }
        switch (k) {
            lod_at + 12 => gx.requestScreenshot(shot_png),
            lod_at + 20 => return self.evaluate(.{ .gx = gx, .models = models, .mesh = mesh }),
            else => {},
        }
        return null;
    }

    fn evaluate(self: *Check, o: struct { gx: *gfx.Gfx, models: *e.Assets.Models, mesh: *const render3d.Mesh3D }) u8 {
        const img = gfx.readImageFile(shot_png) orelse return self.bail("cannot read " ++ shot_png ++ " (a screenshot needs Metal, or a GL build)");
        defer img.deinit();
        const vp = o.gx.r3d.frame.vp;
        const cube = common.mean(img, common.pixelOf(vp, cube_at, img));
        log.debug("checks3d: modelsplit {s}: the cube is {d:.0},{d:.0},{d:.0}\n", .{ @tagName(self.run), cube[0], cube[1], cube[2] });
        if (common.luma(cube) < 40) self.fail("the cube beside the model does not draw");
        switch (self.run) {
            .toolarge, .skinned => {
                const lines = log.expectedErrCount();
                _ = log.endExpectedErr();
                log.debug("checks3d: modelsplit {s}: {d} log lines for the model, failed {}\n", .{ @tagName(self.run), lines, o.mesh.rt.failed });
                if (lines != 1) self.fail("the log has another number of lines than 1 for the model");
                if (!o.mesh.rt.failed or o.mesh.rt.asset != render3d.assets.invalid) self.fail("the model loaded at a limit it does not fit");
                if (self.run == .toolarge) for (box_x, box_channel) |x, ch| {
                    const c = common.mean(img, common.pixelOf(vp, Vec3.v(x, 0.4, 0.4), img));
                    if (shows(c, ch)) {
                        log.err("checks3d: FAIL the box at x = {d} draws though its model failed\n", .{x});
                        self.failed = true;
                    }
                };
            },
            .check, .lodchange => {
                const parts = o.models.get(o.mesh.rt.asset).meshes[0].parts.len;
                log.debug("checks3d: modelsplit {s}: the mesh takes {d} parts at a limit of {d} bytes, {d} before\n", .{ @tagName(self.run), parts, split_limit, self.parts_before });
                if (parts != box_x.len) self.fail("the mesh takes another number of parts than one per box");
                if (self.run == .lodchange and self.parts_before != 1) self.fail("the mesh did not take one part at the device's limit");
                for (box_x, box_channel) |x, ch| {
                    const c = common.mean(img, common.pixelOf(vp, Vec3.v(x, 0.4, 0.4), img));
                    log.debug("checks3d: modelsplit {s}: the box at x = {d}: {d:.0},{d:.0},{d:.0}\n", .{ @tagName(self.run), x, c[0], c[1], c[2] });
                    if (!shows(c, ch)) {
                        log.err("checks3d: FAIL the box at x = {d} does not show in its colour: {d:.0},{d:.0},{d:.0}\n", .{ x, c[0], c[1], c[2] });
                        self.failed = true;
                    }
                }
            },
        }
        if (!self.failed) log.debug("checks3d: modelsplit {s} ok\n", .{@tagName(self.run)});
        return if (self.failed) 1 else 0;
    }

    fn shows(c: [3]f32, ch: usize) bool {
        if (c[ch] < 60) return false;
        for (c, 0..) |v, i| if (i != ch and c[ch] < 1.5 * v) return false;
        return true;
    }

    fn bail(self: *Check, msg: []const u8) u8 {
        self.fail(msg);
        return 1;
    }

    fn fail(self: *Check, msg: []const u8) void {
        log.err("checks3d: FAIL {s}\n", .{msg});
        self.failed = true;
    }
};
