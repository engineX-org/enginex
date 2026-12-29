//! Rendered check of debug drawing (`checks3d --check=debugdraw`, needs a window and a GPU).
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m = e.math;
const Vec3 = e.math3d.Vec3;

const png_ref: [:0]const u8 = "zig-out/debugdraw_ref.png";
const png_on: [:0]const u8 = "zig-out/debugdraw_on.png";
const png_off: [:0]const u8 = "zig-out/debugdraw_off.png";

const red = [3]u8{ 255, 0, 0 };
const cyan = [3]u8{ 0, 255, 255 };
const yellow = [3]u8{ 255, 255, 0 };
const magenta = [3]u8{ 255, 0, 255 };

const line_a = Vec3.v(-3, 1.5, -2);
const line_b = Vec3.v(3, 1.5, -2);
const hidden_box = Vec3.v(-2.5, 1, -6);
const shown_box = Vec3.v(2.5, 1, -6);
const box_half: f32 = 0.5;
const circle_at = m.v2(320, -170);
const circle_r: f32 = 60;

fn color(c: [3]u8) m.Color {
    return m.Color.rgb(@as(f32, @floatFromInt(c[0])) / 255, @as(f32, @floatFromInt(c[1])) / 255, @as(f32, @floatFromInt(c[2])) / 255);
}

fn boxOf(center: Vec3) e.math3d.Aabb {
    const h = Vec3.v(box_half, box_half, box_half);
    return .{ .min = center.sub(h), .max = center.add(h) };
}

fn drawShapes(world: *ecs.World) void {
    const d = e.debug.of(world);
    d.line(line_a, line_b, .{ .color = color(red) });
    d.box(boxOf(hidden_box), .{ .color = color(cyan) });
    d.box(boxOf(shown_box), .{ .color = color(yellow), .depth_test = false });
    d.circle2d(circle_at, circle_r, .{ .color = color(magenta) });
}

pub const Check = struct {
    t0: u32 = 0,
    drawing: bool = false,
    failed: bool = false,

    /// Call once per rendered frame after the frame is built. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (!e.debug.compiled) {
            log.debug("checks3d: debugdraw needs a build with -Ddebug-draw=true\n", .{});
            return 2;
        }
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        switch (frames - self.t0) {
            3 => gx.requestScreenshot(png_ref),
            8 => self.drawing = true,
            11 => gx.requestScreenshot(png_on),
            16 => if (e.debug.Shapes.of(world)) |s| {
                s.enabled = false;
            },
            19 => gx.requestScreenshot(png_off),
            24 => {
                if (e.debug.Shapes.of(world)) |s| s.enabled = true;
                self.drawing = false;
            },
            30 => return self.evaluate(gx),
            else => {},
        }
        if (self.drawing) drawShapes(world);
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        const ref = gfx.readImageFile(png_ref) orelse return self.unreadable();
        defer ref.deinit();
        const on = gfx.readImageFile(png_on) orelse return self.unreadable();
        defer on.deinit();
        const off = gfx.readImageFile(png_off) orelse return self.unreadable();
        defer off.deinit();
        if (ref.w != on.w or ref.h != on.h or ref.w != off.w or ref.h != off.h) {
            self.fail("the shots differ in size", .{});
            return 1;
        }
        if (!std.mem.eql(u8, ref.px, off.px)) self.fail("with debug.enabled false the picture is not the one without shapes", .{});
        if (std.mem.eql(u8, ref.px, on.px)) self.fail("the shapes changed no pixel", .{});

        var line_hits: u32 = 0;
        for ([_]f32{ 0.1, 0.3, 0.5, 0.7, 0.9 }) |t| {
            const at = project(gx.r3d.frame.vp, on, line_a.lerp(line_b, t));
            if (near(on, at, red)) line_hits += 1;
            if (near(ref, at, red)) self.fail("the reference is red where the line goes", .{});
        }
        const hidden = boxHits(gx.r3d.frame.vp, on, hidden_box, cyan);
        const shown = boxHits(gx.r3d.frame.vp, on, shown_box, yellow);
        var circle_hits: u32 = 0;
        for (0..8) |i| {
            const a = std.math.tau * (@as(f32, @floatFromInt(i)) + 0.5) / 8;
            if (near(on, project2d(gx, on, circle_at.add(m.v2(@cos(a) * circle_r, @sin(a) * circle_r))), magenta)) circle_hits += 1;
        }
        const middle = near(on, project2d(gx, on, circle_at), magenta);
        log.debug("checks3d: debugdraw: line in front of the wall {d}/5, depth tested box behind the wall {d}/12 edges, the same box on top {d}/12 edges, 2D circle {d}/8 and its middle {s}\n", .{ line_hits, hidden, shown, circle_hits, if (middle) "drawn" else "empty" });
        if (line_hits != 5) self.fail("the line in front of the wall shows at {d} of 5 points", .{line_hits});
        if (hidden != 0) self.fail("the depth tested box behind the wall shows at {d} of 12 edges", .{hidden});
        if (shown != 12) self.fail("the box with the depth test off shows at {d} of 12 edges", .{shown});
        if (circle_hits != 8) self.fail("the 2D circle shows at {d} of 8 points", .{circle_hits});
        if (middle) self.fail("the 2D circle is filled", .{});
        if (!self.failed) log.debug("checks3d: debugdraw check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots (a screenshot needs Metal, Vulkan or a GL build)", .{});
        return 1;
    }
};

const Px = struct { x: i32, y: i32 };

fn project(vp: e.math3d.Mat4, img: gfx.Rgba, p: Vec3) Px {
    const clip = vp.transform4(p);
    return .{
        .x = @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        .y = @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

fn project2d(gx: *gfx.Gfx, img: gfx.Rgba, p: m.Vec2) Px {
    const v = gx.outputView(0);
    const k = @as(f32, @floatFromInt(img.w)) / gx.frame.canvas.x;
    return .{
        .x = @intFromFloat(((p.x - v.center.x) * v.zoom + gx.frame.canvas.x * 0.5) * k),
        .y = @intFromFloat(((p.y - v.center.y) * v.zoom + gx.frame.canvas.y * 0.5) * k),
    };
}

fn boxHits(vp: e.math3d.Mat4, img: gfx.Rgba, center: Vec3, want: [3]u8) u32 {
    var n: u32 = 0;
    for (0..3) |axis| for (0..4) |k| {
        var o = [3]f32{ 0, 0, 0 };
        o[(axis + 1) % 3] = if (k & 1 == 0) -box_half else box_half;
        o[(axis + 2) % 3] = if (k & 2 == 0) -box_half else box_half;
        if (near(img, project(vp, img, center.add(Vec3.v(o[0], o[1], o[2]))), want)) n += 1;
    };
    return n;
}

fn near(img: gfx.Rgba, at: Px, want: [3]u8) bool {
    var j: i32 = -3;
    while (j <= 3) : (j += 1) {
        var i: i32 = -3;
        while (i <= 3) : (i += 1) {
            const x = at.x + i;
            const y = at.y + j;
            if (x < 0 or y < 0 or x >= img.w or y >= img.h) continue;
            const o = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
            var dist: i32 = 0;
            for (0..3) |c| dist += @intCast(@abs(@as(i32, img.px[o + c]) - @as(i32, want[c])));
            if (dist < 90) return true;
        }
    }
    return false;
}
