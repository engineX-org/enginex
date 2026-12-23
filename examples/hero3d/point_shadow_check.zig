//! Rendered check of point light shadows (`--point-shadow-check`, needs a window and a GPU).
//! `checks/point_shadow.scene` has two shadowed point lights, each with a caster between it and a
//! patch of ground. The check takes a screenshot with the shadows on and one with them off, and
//! compares the brightness of the shadowed patches and of lit patches next to them.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;

pub const scene_text: [:0]const u8 = @embedFile("checks/point_shadow.scene");

const on_png = "zig-out/point_shadow_on.png";
const off_png = "zig-out/point_shadow_off.png";

const Spot = struct { name: []const u8, at: Vec3, shadowed: bool };
const spots = [_]Spot{
    .{ .name = "under the plank", .at = Vec3.v(0, 0, 0), .shadowed = true },
    .{ .name = "beside the plank", .at = Vec3.v(2.5, 0, 0), .shadowed = false },
    .{ .name = "behind the pillar", .at = Vec3.v(5, 0, -1.5), .shadowed = true },
    .{ .name = "beside the pillar", .at = Vec3.v(7, 0, -1.5), .shadowed = false },
};

pub const Check = struct {
    t0: u32 = 0,
    on_lights: u32 = 0,
    off_lights: u32 = 0,
    failed: bool = false,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            0 => setShadows(sim, true),
            3 => {
                self.on_lights = render3d.render.stats.point_lights;
                gfx.requestScreenshot(on_png);
            },
            12 => setShadows(sim, false),
            15 => {
                self.off_lights = render3d.render.stats.point_lights;
                gfx.requestScreenshot(off_png);
            },
            24 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        std.debug.print("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        if (self.on_lights != 2) self.fail("{d} point shadow slots with shadows on, wanted 2", .{self.on_lights});
        if (self.off_lights != 0) self.fail("{d} point shadow slots with shadows off, wanted 0", .{self.off_lights});
        const on = gfx.readImageFile(on_png) orelse return self.unreadable();
        defer on.deinit();
        const off = gfx.readImageFile(off_png) orelse return self.unreadable();
        defer off.deinit();
        if (on.w != off.w or on.h != off.h) self.fail("the two shots differ in size", .{});
        const vp = render3d.render.frame.vp;
        for (spots) |s| {
            const clip = vp.transform4(s.at);
            const px: i32 = @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(on.w)));
            const py: i32 = @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(on.h)));
            const a = luma(on, px, py);
            const b = luma(off, px, py);
            const ratio = a / @max(b, 1e-3);
            std.debug.print("hero3d: point shadow {s}: pixel ({d}, {d}) on {d:.1} off {d:.1} ratio {d:.2}\n", .{ s.name, px, py, a, b, ratio });
            if (b < 20) self.fail("{s} is nearly black without shadows ({d:.1})", .{ s.name, b });
            if (s.shadowed and ratio > 0.7) self.fail("{s} is not darker with shadows on (ratio {d:.2})", .{ s.name, ratio });
            if (!s.shadowed and ratio < 0.95) self.fail("{s} lost light with shadows on (ratio {d:.2})", .{ s.name, ratio });
        }
        if (!self.failed) std.debug.print("hero3d: point shadow check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read {s} and {s} (a screenshot needs Metal, or a GL build)", .{ on_png, off_png });
        return 1;
    }
};

fn setShadows(sim: *game.Sim, on: bool) void {
    for ([_][]const u8{ "light above", "light beside" }) |name| {
        const ent = game.byName(&sim.world, name) orelse continue;
        sim.world.get(render3d.PointLight3D, ent).?.cast_shadows = on;
    }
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
