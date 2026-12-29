//! Rendered check of a mesh drawn with a game's shader (`checks3d --check=water`, needs a window and a GPU).
//! `scenes/water.scene` is a 12 m pool: a deep seabed on the right, a shelf 0.3 m under the surface on the left,
//! and over both a grid drawn with `shaders/water.glsl`, a shader of the checks3d program on the static mesh
//! layout. Its vertex stage moves the vertices in waves, its fragment stage takes the engine's lighting from
//! `enginex/mesh.glsl` and refracts the scene the transparent pass copied (`scene_copy` in `water.zon`). A spot
//! lamp shines on the deep water, and a skinned leaf above the shelf draws with the same shader.
//!
//! - Lamp: the water under the lamp is brighter than deep water outside its cone.
//! - Scene colour and depth: the water over the shelf shows the shelf, brighter than the deep water, which takes
//!   the colour of the water. The `nocopy` run draws the same scene with a graph without the copies, and the check
//!   must fail it.
//! - Waves: the water moves between two shots taken a second apart.
//! - Skinned: the skinned leaf changes the pixels where it stands when it is shown.
//! The thresholds are ratios and differences of colour, so they hold across the tonemap and the backends.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const first_png = "zig-out/water_first.png";
const later_png = "zig-out/water_later.png";
const no_leaf_png = "zig-out/water_no_leaf.png";

const lamp_point = Vec3.v(2.5, 0, 0);
const dark_point = Vec3.v(4, 0, -2);
const shelf_point = Vec3.v(-1.5, 0, 3.8);
const deep_point = Vec3.v(2, 0, 3.8);
const leaf_point = Vec3.v(-2, 1.2, 2);

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    pub fn tick(_: *Check, world: *ecs.World, _: u32, dt: f32) void {
        gfx.Gfx.of(world).?.time += dt;
    }

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            4 => gx.requestScreenshot(first_png),
            64 => gx.requestScreenshot(later_png),
            68 => if (common.byName(world, "skinned")) |ent| {
                world.get(render3d.Mesh3D, ent).?.visible = false;
            },
            76 => gx.requestScreenshot(no_leaf_png),
            84 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const first = gfx.readImageFile(first_png) orelse return self.unreadable();
        defer first.deinit();
        const later = gfx.readImageFile(later_png) orelse return self.unreadable();
        defer later.deinit();
        const no_leaf = gfx.readImageFile(no_leaf_png) orelse return self.unreadable();
        defer no_leaf.deinit();
        const vp = gx.r3d.frame.vp;

        const lamp = meanRgb9x9(first, pixelOf(vp, lamp_point, first));
        const dark = meanRgb9x9(first, pixelOf(vp, dark_point, first));
        const shelf = meanRgb9x9(first, pixelOf(vp, shelf_point, first));
        const deep = meanRgb9x9(first, pixelOf(vp, deep_point, first));
        log.debug("checks3d: water: at lamp {any} dark {any} shelf {any} deep {any} leaf {any}\n", .{ pixelOf(vp, lamp_point, first), pixelOf(vp, dark_point, first), pixelOf(vp, shelf_point, first), pixelOf(vp, deep_point, first), pixelOf(vp, leaf_point, first) });
        log.debug("checks3d: water: lamp {d:.0},{d:.0},{d:.0} dark {d:.0},{d:.0},{d:.0} shelf {d:.0},{d:.0},{d:.0} deep {d:.0},{d:.0},{d:.0}\n", .{ lamp[0], lamp[1], lamp[2], dark[0], dark[1], dark[2], shelf[0], shelf[1], shelf[2], deep[0], deep[1], deep[2] });

        const lamp_ratio = luma(lamp) / @max(luma(dark), 1);
        if (lamp_ratio < 1.5) self.fail("the water under the lamp is {d:.2}x as bright as the water outside its cone, wanted 1.5x", .{lamp_ratio});
        const shelf_ratio = luma(shelf) / @max(luma(deep), 1);
        if (shelf_ratio < 1.6) self.fail("the water over the shelf is {d:.2}x as bright as the deep water, wanted 1.6x: the water does not show the scene behind it", .{shelf_ratio});

        const moved = meanAbsDiff17x17(first, later, pixelOf(vp, deep_point, first));
        if (moved < 2) self.fail("the water changed by {d:.2} between two shots a second apart, wanted 2: the waves do not move", .{moved});

        const leaf_at = pixelOf(vp, leaf_point, first);
        const leaf = meanAbsDiff17x17(later, no_leaf, leaf_at);
        if (leaf < 8) self.fail("hiding the skinned leaf changed its pixels by {d:.2}, wanted 8: the skinned mesh does not draw with the shader", .{leaf});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the water shots", .{});
        return 1;
    }
};

fn pixelOf(vp: m3.Mat4, at: Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

fn texel(img: gfx.Rgba, x: i32, y: i32) [3]f32 {
    const xx: usize = @intCast(std.math.clamp(x, 0, @as(i32, @intCast(img.w)) - 1));
    const yy: usize = @intCast(std.math.clamp(y, 0, @as(i32, @intCast(img.h)) - 1));
    const p = img.px[(yy * img.w + xx) * 4 ..][0..3];
    return .{ @floatFromInt(p[0]), @floatFromInt(p[1]), @floatFromInt(p[2]) };
}

fn meanRgb9x9(img: gfx.Rgba, at: [2]i32) [3]f32 {
    var sum = [3]f32{ 0, 0, 0 };
    var j: i32 = -4;
    while (j <= 4) : (j += 1) {
        var i: i32 = -4;
        while (i <= 4) : (i += 1) {
            const c = texel(img, at[0] + i, at[1] + j);
            for (0..3) |k| sum[k] += c[k];
        }
    }
    return .{ sum[0] / 81, sum[1] / 81, sum[2] / 81 };
}

fn meanAbsDiff17x17(a: gfx.Rgba, b: gfx.Rgba, at: [2]i32) f32 {
    var sum: f32 = 0;
    var j: i32 = -8;
    while (j <= 8) : (j += 1) {
        var i: i32 = -8;
        while (i <= 8) : (i += 1) {
            const p = texel(a, at[0] + i, at[1] + j);
            const q = texel(b, at[0] + i, at[1] + j);
            for (0..3) |k| sum += @abs(p[k] - q[k]);
        }
    }
    return sum / (17 * 17 * 3);
}

fn luma(c: [3]f32) f32 {
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}
