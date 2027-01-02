const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const frames_n = 5;
const shots = common.shotNames(frames_n, "zig-out/taashade_{d}.png", .{});
const settle_frames = 200;
const max_flicker_levels: f32 = 1;
const patch_half_px = 20;

const Patch = struct { name: []const u8, at: Vec3 = Vec3.zero, ndl: f32 = 0 };

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    vp: m3.Mat4 = m3.Mat4.identity,
    patches: [4]Patch = .{ .{ .name = "top" }, .{ .name = "lit face" }, .{ .name = "shaded face" }, .{ .name = "ground" } },

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 20 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            common.setPass(.{ .gfx = gx, .name = "taa", .on = true });
        }
        const k = frames - self.t0;
        if (k == settle_frames - 1) self.place(world, gx);
        if (k >= settle_frames and k < settle_frames + frames_n) gx.requestScreenshot(shots[k - settle_frames]);
        if (k == settle_frames + frames_n + 4) return self.evaluate();
        return null;
    }

    fn place(self: *Check, world: *ecs.World, gx: *gfx.Gfx) void {
        const fr = gx.r3d.frame;
        const to_sun = if (fr.sun) |s| s.to_sun else Vec3.up;
        const block = common.byName(world, "block").?;
        const bt = world.get(tr.Transform3D, block).?;
        const cam = world.get(tr.Transform3D, common.byName(world, "camera").?).?.pos;
        const size = bt.scale.x;
        const mid = bt.pos.add(Vec3.v(0, size * 0.5, 0));
        self.vp = fr.vp_still;
        const sides = [_]Vec3{ Vec3.right, Vec3.v(-1, 0, 0), Vec3.v(0, 0, 1), Vec3.v(0, 0, -1) };
        var lit_best: f32 = 0;
        var shade_best: f32 = 0;
        for (sides) |n| {
            const c = mid.add(n.scale(size * 0.5));
            if (cam.sub(c).dot(n) <= 0) continue;
            const ndl = n.dot(to_sun);
            if (ndl > lit_best) {
                lit_best = ndl;
                self.patches[1] = .{ .name = "lit face", .at = c, .ndl = ndl };
            }
            if (ndl < shade_best) {
                shade_best = ndl;
                self.patches[2] = .{ .name = "shaded face", .at = c, .ndl = ndl };
            }
        }
        self.patches[0] = .{ .name = "top", .at = mid.add(Vec3.v(0, size * 0.5, 0)), .ndl = to_sun.y };
        const front = Vec3.v(cam.x, 0, cam.z).sub(Vec3.v(bt.pos.x, 0, bt.pos.z)).normalized();
        self.patches[3] = .{ .name = "ground", .at = bt.pos.add(front.scale(size * 1.2)), .ndl = to_sun.y };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [frames_n]gfx.Rgba = undefined;
        var have: usize = 0;
        defer for (imgs[0..have]) |img| img.deinit();
        for (shots) |p| {
            imgs[have] = gfx.readImageFile(p) orelse return self.unreadable();
            have += 1;
        }
        if (self.patches[1].ndl <= 0 or self.patches[2].ndl >= 0) {
            self.fail("the camera does not see a face the sun lights and one it does not reach", .{});
            return 1;
        }
        for (self.patches) |p| {
            const at = common.pixelOf(self.vp, p.at, imgs[0]);
            var sum: f32 = 0;
            for (0..frames_n - 1) |i| sum += flickerLevels(imgs[i], imgs[i + 1], at);
            const avg = sum / (frames_n - 1);
            log.debug("checks3d: taashade: {s} (n.l {d:.2}) at {d} {d}: consecutive frames differ by {d:.2} levels on average\n", .{ p.name, p.ndl, at[0], at[1], avg });
            if (avg > max_flicker_levels) self.fail("the {s} flickers under the temporal pass: consecutive frames of a still scene differ by {d:.2} levels on average, wanted at most {d:.0}", .{ p.name, avg, max_flicker_levels });
        }
        if (!self.failed) log.debug("checks3d: taashade check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }
};

fn flickerLevels(a: gfx.Rgba, b: gfx.Rgba, at: [2]i32) f32 {
    var sum: f32 = 0;
    var n: f32 = 0;
    var j: i32 = -patch_half_px;
    while (j <= patch_half_px) : (j += 1) {
        var i: i32 = -patch_half_px;
        while (i <= patch_half_px) : (i += 1) {
            const x = std.math.clamp(at[0] + i, 0, @as(i32, @intCast(a.w)) - 1);
            const y = std.math.clamp(at[1] + j, 0, @as(i32, @intCast(a.h)) - 1);
            const o = (@as(usize, @intCast(y)) * a.w + @as(usize, @intCast(x))) * 4;
            var d: i32 = 0;
            for (0..3) |c| d = @max(d, @as(i32, @intCast(@abs(@as(i32, a.px[o + c]) - @as(i32, b.px[o + c])))));
            sum += @floatFromInt(d);
            n += 1;
        }
    }
    return sum / n;
}
