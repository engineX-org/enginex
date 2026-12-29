//! Rendered check of the textures of a material (`checks3d --check=textures`, needs a window and a GPU).
//! `scenes/textures.scene` is the box and floor of the worldpos check under a panorama sky of one colour,
//! `checks/textures/sky.hdr`. `textures.zon` draws their depth and the sky, then a fullscreen pass with
//! `materials/textures.material`, on the checks3d program `shaders/textures.glsl`, writes ten bands across the window,
//! and the canvas layer `strip` draws `materials/textures_quad.material`, a `quad` material, over its middle:
//!
//! - Samplers: the depth read through a nearest sampler (the sky's depth is 1, the floor's less), and one ramp image
//!   read through a linear sampler (a blend of its black and white texels) and through a nearest one.
//! - Formats: a grey PNG read as sRGB (darker) and as linear, the `.hdr` past what 8 bits hold, and the last mip
//!   level of a black and white checker (grey).
//! - Sky: `builtin:sky` sampled as the sky pass reads it gives the panorama's colour, and `sys_sky` says it is on.
//! - Sizes: `sys_texel_<texture>` of an image file and of the sky is one over their size in pixels.
//! - Canvas: the quad material binds its image, the sky and its own two samplers like the fullscreen one.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const ecs = e.ecs;
const gfx = e.gfx;

const shot_png = "zig-out/textures.png";

const quad_material = "materials/textures_quad.material";

const Row = enum { pass, strip };

const Want = struct { name: []const u8, row: Row = .pass, band: u32, rgb8: [3]f32, slack8: f32 = 2 };

const radiance_eighths = [3]f32{ 255.0 / 8.0, 2 * 255.0 / 8.0, 4 * 255.0 / 8.0 };

const wants = [_]Want{
    .{ .name = "the ramp read linear at u = 0.4", .band = 1, .rgb8 = @splat(0.3 * 255.0), .slack8 = 3 },
    .{ .name = "the ramp read nearest at u = 0.4", .band = 2, .rgb8 = @splat(0) },
    .{ .name = "the grey PNG read as sRGB", .band = 3, .rgb8 = @splat(srgbToLinear(128.0 / 255.0) * 255.0) },
    .{ .name = "the grey PNG read as linear", .band = 4, .rgb8 = @splat(128) },
    .{ .name = "the .hdr image over 8", .band = 5, .rgb8 = radiance_eighths },
    .{ .name = "the last mip level of the checker", .band = 6, .rgb8 = @splat(127.5), .slack8 = 3 },
    .{ .name = "builtin:sky over 8", .band = 7, .rgb8 = radiance_eighths, .slack8 = 3 },
    .{ .name = "sys_texel_ramp.x, sys_texel_radiance.y and sys_texel_sky.x", .band = 9, .rgb8 = .{ 255.0 / 2.0, 255.0 / 4.0, 255.0 / 8.0 } },
    .{ .name = "the quad material's ramp read nearest at u = 0.6", .row = .strip, .band = 0, .rgb8 = @splat(255) },
    .{ .name = "the quad material's ramp read linear at u = 0.4", .row = .strip, .band = 1, .rgb8 = @splat(0.3 * 255.0), .slack8 = 3 },
    .{ .name = "the quad material's builtin:sky over 8", .row = .strip, .band = 2, .rgb8 = radiance_eighths, .slack8 = 3 },
    .{ .name = "the quad material's sys_texel_ramp and sys_texel_sky.y", .row = .strip, .band = 3, .rgb8 = .{ 255.0 / 2.0, 255, 255.0 / 4.0 } },
};

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    quad: ?u16 = null,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (self.quad == null) self.quad = gx.ensureMaterial(quad_material) orelse {
            self.fail("cannot load {s}", .{quad_material});
            return 1;
        };
        gx.layer("strip").effect(self.quad.?, &.{});
        if (tick_count < 20 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            4 => gx.requestScreenshot(shot_png),
            12 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL textures: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const shot = gfx.readImageFile(shot_png) orelse {
            self.fail("cannot read the shot", .{});
            return 1;
        };
        defer shot.deinit();
        for (wants) |want| {
            const got = switch (want.row) {
                .pass => texel(shot, .{ .band = want.band, .bands = 10, .y = shot.h * 3 / 10 }),
                .strip => texel(shot, .{ .band = want.band, .bands = 4, .y = shot.h / 2 }),
            };
            log.debug("checks3d: textures: {s}: {any}, wanted {any}\n", .{ want.name, got, want.rgb8 });
            for (got, want.rgb8) |g, w| if (@abs(g - w) > want.slack8) {
                self.fail("{s} is {any}, wanted {any} within {d}", .{ want.name, got, want.rgb8, want.slack8 });
                break;
            };
        }
        const sky_depth = texel(shot, .{ .band = 0, .bands = 10, .y = shot.h / 20 })[0];
        const floor_depth = texel(shot, .{ .band = 0, .bands = 10, .y = shot.h - shot.h / 20 })[0];
        if (sky_depth < 254 or floor_depth > 250) self.fail("the depth band reads {d} at the top (the sky, wanted 255) and {d} at the bottom (the floor, wanted less)", .{ sky_depth, floor_depth });
        const params = texel(shot, .{ .band = 8, .bands = 10, .y = shot.h * 3 / 10 });
        if (params[0] < 254) self.fail("sys_sky.w is {d:.3}, wanted 1 while the environment lights the frame", .{params[0] / 255});
        if (params[1] < 2 * 255.0 / 16.0 - 2) self.fail("sys_sky.z is {d:.1} mip levels, wanted at least 2", .{params[1] * 16 / 255});
        if (@abs(params[2] - 255.0 / 4.0) > 2) self.fail("sys_sky.x is {d:.3}, wanted the energy 1", .{params[2] * 4 / 255});
        return if (self.failed) 1 else 0;
    }
};

fn srgbToLinear(x: f32) f32 {
    return if (x <= 0.04045) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
}

fn texel(img: gfx.Rgba, at: struct { band: u32, bands: u32, y: usize }) [3]f32 {
    const x: usize = (2 * @as(usize, at.band) + 1) * img.w / (2 * @as(usize, at.bands));
    const p = img.px[(at.y * img.w + x) * 4 ..][0..3];
    return .{ @floatFromInt(p[0]), @floatFromInt(p[1]), @floatFromInt(p[2]) };
}
