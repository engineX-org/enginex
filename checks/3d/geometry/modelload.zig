//! Rendered check of model loading: `checks3d --check=modelload`, needs a window and a GPU. The models come from
//! `tools/make_model_limits.py`:
//!
//! - many_meshes.gltf: 160 cubes, each its own mesh, take 320 GPU buffers.
//!   Every cube shows.
//! - bind_pose.gltf: a skinned bar whose armature turns it 90 degrees about z and scales it by 1.5. With no
//!   `Animator3D` it draws in its bind pose, along -x from its origin and not up its mesh's +y, and the shot is the one
//!   an `Animator3D` that plays no clip gives.
//! - node_scaled.gltf: a skinned bar 0.03 m long in its mesh, whose mesh node has scale 100. Its origin is above the
//!   top edge of the view and the bar points down 3 m into it. The bar shows: culling takes in the node's scale.
//! - The run `smallpool` has a pool of 256 buffers. many_meshes.gltf does not fit: the log has one line for it, it
//!   draws nothing, and the bar still draws.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;
const Mat4 = e.math3d.Mat4;

const png = struct {
    const bg = "zig-out/modelload_bg.png";
    const bare = "zig-out/modelload_bare.png";
    const animated = "zig-out/modelload_animated.png";
};
const names = [_][]const u8{ "cubes", "bar", "animated bar", "scaled bar" };
const cubes_at = Vec3.v(-3, 0, 0);
const cols = 16;
const rows = 10;
const bar_at = Vec3.v(5, 1, 0);
const scaled_at = Vec3.v(0, 8.3, 0);
const diff_min: i32 = 30;
const same_max: f32 = 0.0005;

const pool_line = "many_meshes.gltf: needs 320 GPU buffers";

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    vp: Mat4 = Mat4.identity,
    small: bool = false,

    pub fn start(self: *Check, run: []const u8, _: ?[]const u8) void {
        self.small = std.mem.eql(u8, run, "smallpool");
        if (self.small) log.expectErr(.{ .contains = pool_line });
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 10 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (self.small) return self.smallStep(world, k);
        for (names) |n| {
            const ent = common.byName(world, n) orelse return self.bail("the scene misses a model");
            if (world.get(render3d.Mesh3D, ent).?.rt.asset == render3d.assets.invalid) return if (k > 60) self.bail("a model did not load") else null;
        }
        const cubes = world.get(render3d.Mesh3D, common.byName(world, "cubes").?).?;
        const bar = world.get(render3d.Mesh3D, common.byName(world, "bar").?).?;
        const animated = world.get(render3d.Mesh3D, common.byName(world, "animated bar").?).?;
        const scaled = world.get(render3d.Mesh3D, common.byName(world, "scaled bar").?).?;
        switch (k) {
            0 => {
                const md = &e.Assets.of(world).?.models.get(cubes.rt.asset).model;
                if (md.meshes.len != cols * rows) return self.bail("many_meshes.gltf has another number of meshes than the file was made with");
                cubes.visible = false;
                bar.visible = false;
                scaled.visible = false;
            },
            4 => gx.requestScreenshot(png.bg),
            6 => {
                cubes.visible = true;
                bar.visible = true;
                scaled.visible = true;
            },
            12 => {
                self.vp = gx.r3d.frame.vp;
                gx.requestScreenshot(png.bare);
            },
            14 => {
                bar.visible = false;
                animated.visible = true;
            },
            20 => gx.requestScreenshot(png.animated),
            26 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn smallStep(self: *Check, world: *ecs.World, k: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        const cubes = world.get(render3d.Mesh3D, common.byName(world, "cubes") orelse return self.bail("the scene misses the cubes")).?;
        const bar = world.get(render3d.Mesh3D, common.byName(world, "bar") orelse return self.bail("the scene misses the bar")).?;
        switch (k) {
            0 => bar.visible = false,
            4 => gx.requestScreenshot(png.bg),
            6 => bar.visible = true,
            12 => {
                self.vp = gx.r3d.frame.vp;
                gx.requestScreenshot(png.bare);
            },
            40 => {},
            else => return null,
        }
        if (k != 40) return null;
        const lines = log.expectedErrCount();
        _ = log.endExpectedErr();
        log.debug("checks3d: modelload smallpool: {d} log lines for many_meshes.gltf, cubes failed {}, bar loaded {}\n", .{ lines, cubes.rt.failed, bar.rt.asset != render3d.assets.invalid });
        if (lines != 1) self.fail("the log has {d} lines for many_meshes.gltf in a pool of 256 buffers, wanted 1", .{lines});
        if (!cubes.rt.failed or cubes.rt.asset != render3d.assets.invalid) self.fail("many_meshes.gltf loaded in a pool of 256 buffers", .{});
        if (bar.rt.asset == render3d.assets.invalid) return self.bail("the bar did not load beside the model that does not fit");
        const bg = gfx.readImageFile(png.bg) orelse return self.bail("cannot read the background shot");
        defer bg.deinit();
        const shot = gfx.readImageFile(png.bare) orelse return self.bail("cannot read the shot of the bar");
        defer shot.deinit();
        if (shot.w != bg.w or shot.h != bg.h) return self.bail("the shots differ in size");
        if (!differs(shot, bg, common.pixelOf(self.vp, bar_at.add(Vec3.v(-1.5, 0, 0.15)), bg))) self.fail("the bar does not draw beside the model that does not fit", .{});
        if (differs(shot, bg, common.pixelOf(self.vp, cubes_at.add(Vec3.v(0.25, 0.25, 0.15)), bg))) self.fail("a cube of the model that does not fit draws", .{});
        if (!self.failed) log.debug("checks3d: modelload smallpool check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn bail(self: *Check, msg: []const u8) u8 {
        self.fail("{s}", .{msg});
        return 1;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const paths = [_][:0]const u8{ png.bg, png.bare, png.animated };
        var imgs: [paths.len]gfx.Rgba = undefined;
        for (paths, 0..) |path, i| {
            imgs[i] = gfx.readImageFile(path) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{path});
                for (imgs[0..i]) |im| im.deinit();
                return 1;
            };
        }
        defer for (imgs) |im| im.deinit();
        const bg = imgs[0];
        const bare = imgs[1];
        const animated = imgs[2];
        for (imgs[1..]) |im| if (im.w != bg.w or im.h != bg.h) return self.bail("the shots differ in size");

        var shown: u32 = 0;
        for (0..rows) |r| for (0..cols) |c| {
            const x = (@as(f32, @floatFromInt(c)) - @as(f32, cols - 1) / 2) * 0.5;
            const y = (@as(f32, @floatFromInt(r)) - @as(f32, rows - 1) / 2) * 0.5;
            shown += @intFromBool(differs(bare, bg, common.pixelOf(self.vp, cubes_at.add(Vec3.v(x, y, 0.15)), bg)));
        };
        log.debug("checks3d: modelload check: {d} of {d} cubes show\n", .{ shown, cols * rows });
        if (shown != cols * rows) self.fail("only {d} of the {d} cubes of many_meshes.gltf show", .{ shown, cols * rows });

        var along: u32 = 0;
        const samples = 5;
        for (0..samples) |i| {
            const t = 0.3 + 2.4 * @as(f32, @floatFromInt(i)) / @as(f32, samples - 1);
            along += @intFromBool(differs(bare, bg, common.pixelOf(self.vp, bar_at.add(Vec3.v(-t, 0, 0.15)), bg)));
        }
        const up = differs(bare, bg, common.pixelOf(self.vp, bar_at.add(Vec3.v(0, 1.5, 0)), bg));
        log.debug("checks3d: modelload check: the bar without an animator covers {d} of {d} points along -x, and the point above its origin {s}\n", .{ along, samples, if (up) "too" else "not" });
        if (along != samples) self.fail("the bar without an animator covers {d} of {d} points of its bind pose along -x", .{ along, samples });
        if (up) self.fail("the bar without an animator shows above its origin, where its mesh space puts it", .{});

        var down: u32 = 0;
        for (0..samples) |i| {
            const t = 1.2 + 1.6 * @as(f32, @floatFromInt(i)) / @as(f32, samples - 1);
            down += @intFromBool(differs(bare, bg, common.pixelOf(self.vp, scaled_at.add(Vec3.v(0, -t, 0.2)), bg)));
        }
        log.debug("checks3d: modelload check: the bar whose mesh node has scale 100 covers {d} of {d} points inside the top edge\n", .{ down, samples });
        if (down != samples) self.fail("the bar whose mesh node has scale 100 covers {d} of {d} points inside the top edge of the view: culled by a box without the node's scale", .{ down, samples });

        var apart: usize = 0;
        for (0..bg.h) |y| for (0..bg.w) |x| {
            apart += @intFromBool(differs(bare, animated, .{ @intCast(x), @intCast(y) }));
        };
        const share = @as(f32, @floatFromInt(apart)) / @as(f32, @floatFromInt(bg.w * bg.h));
        log.debug("checks3d: modelload check: {d} pixels ({d:.5} of the shot) differ between the bar without an animator and with one that plays no clip, at most {d}\n", .{ apart, share, same_max });
        if (share > same_max) self.fail("{d} pixels ({d:.5} of the shot) differ between the bar without an animator and with one that plays no clip, at most {d}", .{ apart, share, same_max });
        if (!self.failed) log.debug("checks3d: modelload check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};

fn differs(img: gfx.Rgba, other: gfx.Rgba, p: [2]i32) bool {
    if (p[0] < 0 or p[1] < 0 or p[0] >= @as(i32, @intCast(img.w)) or p[1] >= @as(i32, @intCast(img.h))) return false;
    const o = (@as(usize, @intCast(p[1])) * img.w + @as(usize, @intCast(p[0]))) * 4;
    for (0..3) |ch| {
        if (@abs(@as(i32, img.px[o + ch]) - @as(i32, other.px[o + ch])) > diff_min) return true;
    }
    return false;
}
