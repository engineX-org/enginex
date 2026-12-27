//! Rendered check of reflections that travel across the screen (checks3d --check=ssrturn). A mirror wall under a black sky
//! turns from yaw 0 (its plane holds the view direction) to 90 (it faces the camera) while a glowing box stands where
//! its reflection shows at the wall's middle. At 45 the reflected ray leaves sideways. The energy there must be close to
//! the value at 0 and fall away smoothly to nothing at 90. `max_block_step` is what `tools/godot-ssr` measures in Godot.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;

const dir = "zig-out/";

const eye = Vec3.v(0, 1.5, 0);
const pivot = Vec3.v(0.6, 1.5, -12);
const virt = Vec3.v(0.84, 1.5, -16.8);

const angles = blk: {
    var a: [37]f32 = undefined;
    var n: usize = 0;
    var d: f32 = 0;
    while (d <= 90) : (d += if (d >= 40 and d < 60) 1 else 5) {
        a[n] = d;
        n += 1;
    }
    var out: [n]f32 = undefined;
    @memcpy(&out, a[0..n]);
    break :blk out;
};

const frames_per_angle = 14;
const series_frames = 121;
const series_settle = 10;
const series_from: f32 = 20;
const series_step: f32 = 0.5;
const series_box_yaw: f32 = 45;

const min_ratio_45 = 0.5;
const max_ratio_45 = 2.0;
const max_drop = 0.35;
const nothing_left = 0.03;
const max_block_step: f32 = 0.3008;

fn normalOf(yaw_deg: f32) Vec3 {
    const a = std.math.degreesToRadians(yaw_deg);
    return Vec3.v(-@cos(a), 0, @sin(a));
}

fn boxFor(yaw_deg: f32) Vec3 {
    const n = normalOf(yaw_deg);
    return virt.sub(n.scale(2 * virt.sub(pivot).dot(n)));
}

fn wallRot(yaw_deg: f32) Quat {
    return Quat.axisAngle(Vec3.up, std.math.degreesToRadians(yaw_deg - 90));
}

fn pngPath(buf: *[64:0]u8, comptime tag: []const u8, i: usize) [:0]const u8 {
    const text = std.mem.print(buf, dir ++ "ssr_turn_" ++ tag ++ "_{d}.png", .{i}) catch @panic("print buffer too small");
    buf[text.len] = 0;
    return buf[0..text.len :0];
}

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const n = frames - self.t0;
        const sweep_end = angles.len * frames_per_angle;
        var buf: [64:0]u8 = undefined;
        if (n < sweep_end) {
            const i = n / frames_per_angle;
            switch (n % frames_per_angle) {
                0 => {
                    setSsr(.{ .world = world, .on = true });
                    place(world, angles[i]);
                },
                6 => gx.requestScreenshot(pngPath(&buf, "on", i)),
                7 => setSsr(.{ .world = world, .on = false }),
                13 => gx.requestScreenshot(pngPath(&buf, "off", i)),
                else => {},
            }
            return null;
        }
        const j = n - sweep_end;
        if (j < series_settle) {
            setSsr(.{ .world = world, .on = true });
            placeWall(world, series_from);
            moveBox(world, boxFor(series_box_yaw));
            return null;
        }
        const f = j - series_settle;
        if (f < series_frames) {
            placeWall(world, series_from + series_step * @as(f32, @floatFromInt(f)));
            gx.requestScreenshot(pngPath(&buf, "s", f));
            return null;
        }
        if (f == series_frames + 2) return self.evaluate();
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var energy: [angles.len]f64 = undefined;
        for (angles, 0..) |a, i| {
            var b1: [64:0]u8 = undefined;
            var b2: [64:0]u8 = undefined;
            const on = gfx.readImageFile(pngPath(&b1, "on", i)) orelse return self.unreadable();
            defer on.deinit();
            const off = gfx.readImageFile(pngPath(&b2, "off", i)) orelse return self.unreadable();
            defer off.deinit();
            energy[i] = shownLight(on, off);
            log.debug("checks3d: ssr turn check: yaw {d:>2.0}: the wall shows {d:.3}\n", .{ a, energy[i] });
        }
        const e0 = energy[0];
        const e45 = energy[indexOf(45)];
        log.debug("checks3d: ssr turn check: at 45 degrees the wall shows {d:.3} of what it shows at 0 ({d:.3})\n", .{ e45 / @max(e0, 1e-9), e0 });
        if (e0 <= 0) self.fail("the wall shows nothing at yaw 0", .{});
        if (e45 < min_ratio_45 * e0 or e45 > max_ratio_45 * e0) self.fail("at yaw 45 the wall shows {d:.3} of what it shows at yaw 0, wanted {d:.2} to {d:.2}", .{ e45 / @max(e0, 1e-9), min_ratio_45, max_ratio_45 });
        var peak: f64 = 0;
        for (energy) |v| peak = @max(peak, v);
        var worst_drop: f64 = 0;
        for (angles[1..], 1..) |a, i| {
            if (a <= 45) continue;
            const drop = (energy[i - 1] - energy[i]) / peak;
            const rise = (energy[i] - energy[i - 1]) / peak;
            worst_drop = @max(worst_drop, drop);
            if (rise > 0.05) self.fail("the energy rises by {d:.3} of the largest from yaw {d:.0} to {d:.0}", .{ rise, angles[i - 1], a });
            if (drop > max_drop) self.fail("the energy falls by {d:.3} of the largest from yaw {d:.0} to {d:.0}, wanted at most {d:.2}", .{ drop, angles[i - 1], a, max_drop });
        }
        const e90 = energy[angles.len - 1];
        log.debug("checks3d: ssr turn check: largest fall in one step {d:.3} of the largest energy, at yaw 90 {d:.3} of the value at 0\n", .{ worst_drop, e90 / @max(e0, 1e-9) });
        if (e90 > nothing_left * e0) self.fail("at yaw 90 the wall still shows {d:.3} of the value at 0, wanted under {d:.2}", .{ e90 / @max(e0, 1e-9), nothing_left });

        var worst_step: f32 = 0;
        var worst_at: usize = 0;
        var prev: ?gfx.Rgba = null;
        for (0..series_frames) |j| {
            var b: [64:0]u8 = undefined;
            const cur = gfx.readImageFile(pngPath(&b, "s", j)) orelse return self.unreadable();
            if (prev) |p| {
                const s = blockStep(p, cur);
                if (s > worst_step) {
                    worst_step = s;
                    worst_at = j;
                }
                p.deinit();
            }
            prev = cur;
        }
        if (prev) |p| p.deinit();
        log.debug("checks3d: ssr turn check: turning at {d} degrees a frame, the largest 16 x 16 block step is {d:.4} (frame {d}, yaw {d:.1}), wanted at most {d:.4}\n", .{ series_step, worst_step, worst_at, series_from + series_step * @as(f32, @floatFromInt(worst_at)), max_block_step });
        if (worst_step > max_block_step) self.fail("the largest 16 x 16 block step between frames is {d:.4}, wanted at most {d:.4}", .{ worst_step, max_block_step });

        if (!self.failed) log.debug("checks3d: ssr turn check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, Vulkan or a GL build)", .{});
        return 1;
    }
};

fn indexOf(deg: f32) usize {
    for (angles, 0..) |a, i| if (a == deg) return i;
    unreachable;
}

fn place(world: *ecs.World, yaw_deg: f32) void {
    placeWall(world, yaw_deg);
    moveBox(world, boxFor(yaw_deg));
}

fn placeWall(world: *ecs.World, yaw_deg: f32) void {
    const ent = common.byName(world, "wall") orelse return;
    world.get(tr.Transform3D, ent).?.rot = wallRot(yaw_deg);
}

fn moveBox(world: *ecs.World, at: Vec3) void {
    const ent = common.byName(world, "box") orelse return;
    world.get(tr.Transform3D, ent).?.pos = Vec3.v(at.x, at.y - 0.2, at.z);
}

fn setSsr(o: struct { world: *ecs.World, on: bool }) void {
    const gx = gfx.Gfx.of(o.world).?;
    _ = o.world;
    if (gx.stageEnabled(.ssr) != o.on) gx.setStage(.{ .s = .ssr, .on = o.on }) catch |err| if (err != error.Unavailable) @panic(@errorName(err));
}

fn linear(v: u8) f64 {
    return std.math.pow(f64, @as(f64, @floatFromInt(v)) / 255.0, 2.2);
}

fn shownLight(on: gfx.Rgba, off: gfx.Rgba) f64 {
    var sum: f64 = 0;
    var y: usize = 0;
    while (y < on.h) : (y += 1) {
        var x: usize = 0;
        while (x < on.w) : (x += 1) {
            const o = (y * on.w + x) * 4;
            for (0..3) |c| sum += linear(on.px[o + c]) - linear(off.px[o + c]);
        }
    }
    return sum / 3;
}

fn blockStep(a: gfx.Rgba, b: gfx.Rgba) f32 {
    var worst: f32 = 0;
    var by: usize = 0;
    while (by + 16 <= a.h) : (by += 16) {
        var bx: usize = 0;
        while (bx + 16 <= a.w) : (bx += 16) {
            var sum: f32 = 0;
            for (0..16) |y| for (0..16) |x| {
                const o = ((by + y) * a.w + bx + x) * 4;
                for (0..3) |c| sum += @abs(@as(f32, @floatFromInt(a.px[o + c])) - @as(f32, @floatFromInt(b.px[o + c])));
            };
            worst = @max(worst, sum / (256 * 3 * 255));
        }
    }
    return worst;
}
