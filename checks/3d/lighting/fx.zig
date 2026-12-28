//! Rendered check of ambient occlusion and fog (`checks3d --check=fx`, needs a window and a GPU).
//! `scenes/fx.scene` has a floor lit by the sky's ambient light alone, a wall standing on it, a block
//! near the camera and a block far away. The check takes three screenshots: both effects off, ambient
//! occlusion on, fog on. The floor at the foot of the wall must darken with occlusion while an open
//! patch of floor does not, and the far block must shift towards the fog's orange while the near
//! block, inside the fog's start distance, does not.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const base_png = "zig-out/fx_base.png";
const ao_png = "zig-out/fx_ao.png";
const fog_png = "zig-out/fx_fog.png";

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => {
                setAo(.{ .gfx = gx, .on = false });
                setFog(.{ .world = world, .on = false });
            },
            8 => gx.requestScreenshot(base_png),
            12 => setAo(.{ .gfx = gx, .on = true }),
            20 => gx.requestScreenshot(ao_png),
            24 => {
                setAo(.{ .gfx = gx, .on = false });
                setFog(.{ .world = world, .on = true });
            },
            32 => gx.requestScreenshot(fog_png),
            40 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const base = gfx.readImageFile(base_png) orelse return self.unreadable();
        defer base.deinit();
        const ao = gfx.readImageFile(ao_png) orelse return self.unreadable();
        defer ao.deinit();
        const fog = gfx.readImageFile(fog_png) orelse return self.unreadable();
        defer fog.deinit();
        if (base.w != ao.w or base.h != ao.h or base.w != fog.w or base.h != fog.h) {
            self.fail("the shots differ in size", .{});
            return 1;
        }
        const vp = gx.r3d.frame.vp;
        // Floor with nothing near it; the foot of the wall is sampled below.
        const open_at = pixelOf(vp, Vec3.v(1.5, 0, 9.5), base);
        const near_at = pixelOf(vp, Vec3.v(4.5, 0.6, 9.2), base);
        const far_at = pixelOf(vp, Vec3.v(8, 1.5, -18.4), base);

        // The darkest of five spots along the foot: the picture's aspect moves where the wall lands.
        var crease_ratio: f32 = 1;
        for ([_]f32{ -1, -0.5, 0, 0.5, 1 }) |x| {
            const at = pixelOf(vp, Vec3.v(x, 0, 6.4), base);
            crease_ratio = @min(crease_ratio, luma(mean(ao, at)) / luma(mean(base, at)));
        }
        const open_ratio = luma(mean(ao, open_at)) / luma(mean(base, open_at));
        log.debug("checks3d: fx check: occlusion keeps {d:.2} of the light at the foot of the wall and {d:.2} on open floor\n", .{ crease_ratio, open_ratio });
        if (!(crease_ratio < 0.8)) self.fail("the foot of the wall is not darker with occlusion on (ratio {d:.2})", .{crease_ratio});
        if (!(open_ratio > 0.97)) self.fail("open floor changed with occlusion on (ratio {d:.2})", .{open_ratio});

        const far_shift = chroma(mean(fog, far_at)) - chroma(mean(base, far_at));
        const near_shift = chroma(mean(fog, near_at)) - chroma(mean(base, near_at));
        log.debug("checks3d: fx check: fog moves the far block {d:.2} towards orange and the near block {d:.2}\n", .{ far_shift, near_shift });
        if (!(far_shift > 0.1)) self.fail("the far block did not take the fog colour (shift {d:.2})", .{far_shift});
        if (!(@abs(near_shift) < 0.02)) self.fail("the near block changed with fog on (shift {d:.2})", .{near_shift});
        if (!self.failed) log.debug("checks3d: fx check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read {s}, {s} and {s} (a screenshot needs Metal, or a GL build)", .{ base_png, ao_png, fog_png });
        return 1;
    }
};

/// The same switches the Render Graph panel has: the occlusion passes on or off.
fn setAo(o: struct { gfx: *gfx.Gfx, on: bool }) void {
    const gx = o.gfx;
    const h = gx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, "ssao") or std.mem.eql(u8, p.name, "ssao_blur")) _ = h.setEnabled(.{ .pass = i, .on = o.on });
    }
}

fn setFog(o: struct { world: *ecs.World, on: bool }) void {
    const ent = common.byName(o.world, "environment") orelse return;
    o.world.get(render3d.Environment, ent).?.fog = o.on;
}

fn pixelOf(vp: m3.Mat4, at: Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

/// Mean colour (0..255) of the 9 x 9 pixels around `at`.
fn mean(img: gfx.Rgba, at: [2]i32) [3]f32 {
    var sum = [3]f32{ 0, 0, 0 };
    var n: f32 = 0;
    var j: i32 = -4;
    while (j <= 4) : (j += 1) {
        var i: i32 = -4;
        while (i <= 4) : (i += 1) {
            const xx = std.math.clamp(at[0] + i, 0, @as(i32, @intCast(img.w)) - 1);
            const yy = std.math.clamp(at[1] + j, 0, @as(i32, @intCast(img.h)) - 1);
            const o = (@as(usize, @intCast(yy)) * img.w + @as(usize, @intCast(xx))) * 4;
            for (0..3) |c| sum[c] += @floatFromInt(img.px[o + c]);
            n += 1;
        }
    }
    return .{ sum[0] / n, sum[1] / n, sum[2] / n };
}

fn luma(c: [3]f32) f32 {
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

/// How orange the colour is: red minus blue over the sum.
fn chroma(c: [3]f32) f32 {
    return (c[0] - c[2]) / @max(c[0] + c[1] + c[2], 1e-3);
}
