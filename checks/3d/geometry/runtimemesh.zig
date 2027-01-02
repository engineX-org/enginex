//! Rendered check of a model the game makes at run time (`checks3d --check=runtimemesh`, needs a window and a
//! GPU). `scenes/runtimemesh.scene` has a `Mesh3D` named `runtime:sheet` before the model exists; the check
//! makes it with `Models.fromVertices` and changes it over the frames:
//!
//! - A red sheet of one quad on the left. The shot shows red there and none on the right.
//! - A red sheet of 8 x 8 quads (more vertices and indices than the buffers hold), moved a step every frame
//!   from the left to the right. The shot shows it where the last frame put it: red on the right, none on the
//!   left, so the buffers grew, the last update reached the GPU and the bounds moved with it (a sheet culled
//!   by its old bounds would be missing).
//! - A green sheet of one quad on the left again: fewer vertices, a new colour.
//!
//! `--run=large` makes a red sheet of `large_cells` x `large_cells` quads on the left instead, whose upload is more
//! than `render3d.assets.upload_per_frame` and no more than the backend writes in a frame: it uploads alone and
//! the shot shows it.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const left_png = "zig-out/runtimemesh_left.png";
const moved_png = "zig-out/runtimemesh_moved.png";
const green_png = "zig-out/runtimemesh_green.png";

const left = Vec3.v(-2, 1.5, 0);
const right = Vec3.v(2, 1.5, 0);
const red = [4]f32{ 1, 0, 0, 1 };
const green = [4]f32{ 0, 1, 0, 1 };
const move_frames = 8;
const large_cells = 700;
const large_png = "zig-out/runtimemesh_large.png";

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    large: bool = false,
    positions: [81]Vec3 = undefined,
    indices: [8 * 8 * 6]u32 = undefined,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        const models = &e.Assets.of(world).?.models;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (self.large) return switch (k) {
            0 => self.largeSheet(.{ .models = models, .gpa = e.fileio.uncounted }),
            8 => blk: {
                gx.requestScreenshot(large_png);
                break :blk null;
            },
            12 => self.evaluateLarge(gx),
            else => null,
        };
        switch (k) {
            0 => self.sheet(.{ .models = models, .centre = left, .cells = 1, .color = red }),
            8 => gx.requestScreenshot(left_png),
            12...12 + move_frames => self.sheet(.{ .models = models, .centre = left.lerp(right, @as(f32, @floatFromInt(k - 12)) / move_frames), .cells = 8, .color = red }),
            28 => gx.requestScreenshot(moved_png),
            30 => self.sheet(.{ .models = models, .centre = left, .cells = 1, .color = green }),
            38 => gx.requestScreenshot(green_png),
            44 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.large = std.mem.eql(u8, run, "large");
    }

    fn largeSheet(self: *Check, o: struct { models: *e.Assets.Models, gpa: std.mem.Allocator }) ?u8 {
        const n = large_cells;
        const a = o.gpa;
        const positions = a.alloc(Vec3, (n + 1) * (n + 1)) catch return self.stop("no memory for the large sheet");
        defer a.free(positions);
        const indices = a.alloc(u32, n * n * 6) catch return self.stop("no memory for the large sheet");
        defer a.free(indices);
        for (0..n + 1) |y| for (0..n + 1) |x| {
            const fx = @as(f32, @floatFromInt(x)) / n * 2 - 1;
            const fy = @as(f32, @floatFromInt(y)) / n * 2 - 1;
            positions[y * (n + 1) + x] = left.add(Vec3.v(fx, fy, 0));
        };
        var i: usize = 0;
        for (0..n) |y| for (0..n) |x| {
            const q: u32 = @intCast(y * (n + 1) + x);
            for ([_]u32{ q, q + 1, q + n + 2, q, q + n + 2, q + n + 1 }) |idx| {
                indices[i] = idx;
                i += 1;
            }
        };
        _ = o.models.fromVertices(.{ .name = "runtime:sheet", .positions = positions, .indices = indices, .material = .{ .base_color = red } }) catch return self.stop("fromVertices refused the large sheet");
        return null;
    }

    fn stop(self: *Check, why: []const u8) u8 {
        self.fail("{s}", .{why});
        return 1;
    }

    fn evaluateLarge(self: *Check, gx: *gfx.Gfx) u8 {
        const bytes = (large_cells + 1) * (large_cells + 1) * 2 * @sizeOf(e.render3d.assets.Vertex) + large_cells * large_cells * 6 * 4;
        const limit = e.render3d.assets.uploadLimit();
        log.debug("checks3d: runtimemesh large check: the sheet uploads {d} bytes; a frame writes {d} of several models and up to {d} of one\n", .{ bytes, e.render3d.assets.upload_per_frame, limit });
        if (bytes <= e.render3d.assets.upload_per_frame or bytes > limit) return self.stop("the large sheet's upload is not between upload_per_frame and what the backend writes in a frame");
        const img = gfx.readImageFile(large_png) orelse return self.stop("cannot read " ++ large_png ++ " (a screenshot needs Metal, or a GL build)");
        defer img.deinit();
        const c = common.mean(img, common.pixelOf(gx.r3d.frame.vp, left, img));
        const s = common.share(c, 0);
        log.debug("checks3d: runtimemesh large check: on the left {d:.0},{d:.0},{d:.0} share {d:.2}\n", .{ c[0], c[1], c[2], s });
        if (!(s > 0.6)) return self.stop("the large sheet is not red on the left");
        log.debug("checks3d: runtimemesh large check ok\n", .{});
        return 0;
    }

    fn sheet(self: *Check, o: struct { models: *e.Assets.Models, centre: Vec3, cells: u32, color: [4]f32 }) void {
        const n = o.cells;
        var v: usize = 0;
        for (0..n + 1) |y| for (0..n + 1) |x| {
            const fx = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(n)) * 2 - 1;
            const fy = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(n)) * 2 - 1;
            self.positions[v] = o.centre.add(Vec3.v(fx, fy, 0));
            v += 1;
        };
        var i: usize = 0;
        for (0..n) |y| for (0..n) |x| {
            const a: u32 = @intCast(y * (n + 1) + x);
            const row: u32 = n + 1;
            for ([_]u32{ a, a + 1, a + row + 1, a, a + row + 1, a + row }) |idx| {
                self.indices[i] = idx;
                i += 1;
            }
        };
        _ = o.models.fromVertices(.{ .name = "runtime:sheet", .positions = self.positions[0..v], .indices = self.indices[0..i], .material = .{ .base_color = o.color } }) catch {
            self.fail("fromVertices refused the sheet", .{});
        };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const shots = [_][:0]const u8{ left_png, moved_png, green_png };
        var imgs: [3]gfx.Rgba = undefined;
        for (shots, &imgs, 0..) |name, *img, i| {
            img.* = gfx.readImageFile(name) orelse {
                for (imgs[0..i]) |done| done.deinit();
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{name});
                return 1;
            };
        }
        defer for (imgs) |img| img.deinit();
        const vp = gx.r3d.frame.vp;
        const Want = struct { img: usize, at: Vec3, ch: usize, on: bool, what: []const u8 };
        const wants = [_]Want{
            .{ .img = 0, .at = left, .ch = 0, .on = true, .what = "the first sheet is not red on the left" },
            .{ .img = 0, .at = right, .ch = 0, .on = false, .what = "the first sheet shows on the right" },
            .{ .img = 1, .at = right, .ch = 0, .on = true, .what = "the moved sheet is not red on the right, where the last frame put it" },
            .{ .img = 1, .at = left, .ch = 0, .on = false, .what = "the moved sheet is still on the left" },
            .{ .img = 2, .at = left, .ch = 1, .on = true, .what = "the green sheet is not green on the left" },
            .{ .img = 2, .at = right, .ch = 0, .on = false, .what = "the green sheet left red on the right" },
        };
        for (wants) |w| {
            const c = common.mean(imgs[w.img], common.pixelOf(vp, w.at, imgs[w.img]));
            const s = common.share(c, w.ch);
            log.debug("checks3d: runtimemesh check: {s}: {d:.0},{d:.0},{d:.0} share {d:.2}\n", .{ shots[w.img], c[0], c[1], c[2], s });
            if (w.on and !(s > 0.6)) self.fail("{s} (share {d:.2}, wanted above 0.6)", .{ w.what, s });
            if (!w.on and !(s < 0.45)) self.fail("{s} (share {d:.2}, wanted below 0.45)", .{ w.what, s });
        }
        if (!self.failed) log.debug("checks3d: runtimemesh check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};
