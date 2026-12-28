//! Rendered check of the sun's cascaded shadows and of spot light shadows (`checks3d --check=shadow`, needs a
//! window and a GPU). `scenes/shadow.scene` has a plank above the ground under the sun and another
//! under a spot light. The check takes a shot with the shadows on and one with them off for each
//! light, with the other light disabled, and compares the brightness of a patch of ground in the
//! shadow of a plank and of a lit patch beside it.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

const Light = enum { sun, spot };
const Spot = struct { name: []const u8, light: Light, at: Vec3, shadowed: bool };
const spots = [_]Spot{
    .{ .name = "in the sun plank's shadow", .light = .sun, .at = Vec3.v(3, 0, -1.155), .shadowed = true },
    .{ .name = "beside the sun plank's shadow", .light = .sun, .at = Vec3.v(0, 0, -1.155), .shadowed = false },
    .{ .name = "in the spot plank's shadow", .light = .spot, .at = Vec3.v(-3, 0, 0), .shadowed = true },
    .{ .name = "beside the spot plank's shadow", .light = .spot, .at = Vec3.v(-1, 0, 0), .shadowed = false },
};

const png_names = [_][:0]const u8{ "zig-out/shadow_sun_on.png", "zig-out/shadow_sun_off.png", "zig-out/shadow_spot_on.png", "zig-out/shadow_spot_off.png" };

fn shotIndex(o: struct { light: Light, on: bool }) usize {
    const first: usize = if (o.light == .sun) 0 else 2;
    return first + @intFromBool(!o.on);
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => setLights(.{ .world = world, .light = .sun, .shadows = true }),
            3 => gx.requestScreenshot(png_names[shotIndex(.{ .light = .sun, .on = true })]),
            8 => setLights(.{ .world = world, .light = .sun, .shadows = false }),
            11 => gx.requestScreenshot(png_names[shotIndex(.{ .light = .sun, .on = false })]),
            16 => setLights(.{ .world = world, .light = .spot, .shadows = true }),
            19 => gx.requestScreenshot(png_names[shotIndex(.{ .light = .spot, .on = true })]),
            24 => setLights(.{ .world = world, .light = .spot, .shadows = false }),
            27 => gx.requestScreenshot(png_names[shotIndex(.{ .light = .spot, .on = false })]),
            36 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        var imgs: [png_names.len]gfx.Rgba = undefined;
        var have: usize = 0;
        defer for (imgs[0..have]) |img| img.deinit();
        for (png_names) |name| {
            imgs[have] = gfx.readImageFile(name) orelse return self.unreadable();
            have += 1;
        }
        const vp = gx.r3d.frame.vp;
        for (spots) |s| {
            const on = imgs[shotIndex(.{ .light = s.light, .on = true })];
            const off = imgs[shotIndex(.{ .light = s.light, .on = false })];
            if (on.w != off.w or on.h != off.h) {
                self.fail("the two shots of the {s} differ in size", .{@tagName(s.light)});
                continue;
            }
            const clip = vp.transform4(s.at);
            const px: i32 = @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(on.w)));
            const py: i32 = @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(on.h)));
            const a = luma(on, px, py);
            const b = luma(off, px, py);
            const ratio = a / @max(b, 1e-3);
            log.debug("checks3d: shadow {s}: pixel ({d}, {d}) on {d:.1} off {d:.1} ratio {d:.2}\n", .{ s.name, px, py, a, b, ratio });
            if (b < 20) self.fail("{s} is nearly black without shadows ({d:.1})", .{ s.name, b });
            if (s.shadowed and ratio > 0.7) self.fail("{s} is not darker with shadows on (ratio {d:.2})", .{ s.name, ratio });
            if (!s.shadowed and ratio < 0.95) self.fail("{s} lost light with shadows on (ratio {d:.2})", .{ s.name, ratio });
        }
        if (!self.failed) log.debug("checks3d: shadow check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }
};

/// Lights `light` alone, with its shadows on or off.
fn setLights(o: struct { world: *ecs.World, light: Light, shadows: bool }) void {
    const sun = common.byName(o.world, "sun") orelse return;
    const spot = common.byName(o.world, "spot") orelse return;
    const sun_light = o.world.get(render3d.DirectionalLight3D, sun).?;
    const spot_light = o.world.get(render3d.SpotLight3D, spot).?;
    sun_light.enabled = o.light == .sun;
    sun_light.cast_shadows = o.shadows;
    spot_light.enabled = o.light == .spot;
    spot_light.cast_shadows = o.shadows;
}

/// Mean brightness (0..255) of the 7 x 7 pixels around (x, y).
fn luma(img: gfx.Rgba, x: i32, y: i32) f32 {
    var sum: f32 = 0;
    var n: f32 = 0;
    var j: i32 = -3;
    while (j <= 3) : (j += 1) {
        var i: i32 = -3;
        while (i <= 3) : (i += 1) {
            const xx = std.math.clamp(x + i, 0, @as(i32, @intCast(img.w)) - 1);
            const yy = std.math.clamp(y + j, 0, @as(i32, @intCast(img.h)) - 1);
            const o = (@as(usize, @intCast(yy)) * img.w + @as(usize, @intCast(xx))) * 4;
            sum += 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
            n += 1;
        }
    }
    return sum / n;
}
