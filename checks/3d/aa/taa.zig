//! Rendered check of temporal antialiasing and of the render scale (`checks3d --check=taa`, needs a window and a
//! GPU), on the default graph with TAA added. `scenes/taa.scene` is the antialiasing check's block in front
//! of the sky colour, with a second block, the mover.
//!
//! Temporal antialiasing: with the pass on and the scene still, the edges of the first block must have
//! in-between values like with MSAA. Ghosting: the mover rests at one place, goes to another and comes
//! back; some frames later the pixels of the place it left must show what a picture where it never went
//! shows, not a trail. Render scale: the shots at 1.5 and at 0.75 have the window's size, and at 1.5
//! the edges are softer than at 1. Velocity: while the mover goes right, the velocity view shows it
//! red-shifted against the grey of the still background.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const aa = @import("aa.zig");
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;

const ref_png = "zig-out/taa_ref.png";
const away_png = "zig-out/taa_away.png";
const back_png = "zig-out/taa_back.png";
const off_png = "zig-out/taa_off.png";
const ss_png = "zig-out/taa_ss15.png";
const up_png = "zig-out/taa_rs075.png";
const vel_png = "zig-out/taa_velocity.png";

/// Where the mover rests, and where it goes.
const rest = Vec3.v(-2.5, 3.2, 0);
const away = Vec3.v(4.2, 3.2, 0);
/// Frames the temporal pass gets to settle after the mover came back.
const settle = 14;
/// The mover's walk for the velocity view starts this many frames after the others are done, and takes
/// `walk` frames.
const walk_at = 88 + settle + 42;
const walk = 20;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    /// The view when the check started: the camera has to stay there, or the shots do not compare.
    vp0: m3.Mat4 = m3.Mat4.identity,

    /// Call once per rendered frame. Returns the exit code when done.
    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        // The orbit camera eases towards its place for a few seconds.
        if (tick_count < 300 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            self.vp0 = render3d.render.frame.vp_still;
        }
        const k = frames - self.t0;
        if (k >= walk_at + 8 and k <= walk_at + 8 + walk) place(world, rest.lerp(away, @as(f32, @floatFromInt(k - walk_at - 8)) / walk));
        switch (k) {
            0 => {
                setPass(.{ .gfx = gx, .name = "taa", .on = true });
                setScale(.{ .gfx = gx, .scale = 1, .resample = false });
                place(world, rest);
            },
            40 => gx.requestScreenshot(ref_png),
            44 => place(world, away),
            84 => gx.requestScreenshot(away_png),
            88 => place(world, rest),
            88 + settle => gx.requestScreenshot(back_png),
            88 + settle + 6 => setPass(.{ .gfx = gx, .name = "taa", .on = false }),
            88 + settle + 12 => gx.requestScreenshot(off_png),
            88 + settle + 14 => setScale(.{ .gfx = gx, .scale = 1.5, .resample = true }),
            88 + settle + 22 => gx.requestScreenshot(ss_png),
            88 + settle + 24 => setScale(.{ .gfx = gx, .scale = 0.75, .resample = true }),
            88 + settle + 32 => gx.requestScreenshot(up_png),
            88 + settle + 40 => {
                setScale(.{ .gfx = gx, .scale = 1, .resample = false });
                setPass(.{ .gfx = gx, .name = "taa", .on = true });
                setPass(.{ .gfx = gx, .name = "velocity_view", .on = true });
            },
            walk_at + 8 + walk / 2 => gx.requestScreenshot(vel_png),
            walk_at + 8 + walk + 6 => return self.evaluate(),
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        const ref = gfx.readImageFile(ref_png) orelse return self.unreadable();
        defer ref.deinit();
        const gone = gfx.readImageFile(away_png) orelse return self.unreadable();
        defer gone.deinit();
        const back = gfx.readImageFile(back_png) orelse return self.unreadable();
        defer back.deinit();
        const off = gfx.readImageFile(off_png) orelse return self.unreadable();
        defer off.deinit();
        const ss = gfx.readImageFile(ss_png) orelse return self.unreadable();
        defer ss.deinit();
        const up = gfx.readImageFile(up_png) orelse return self.unreadable();
        defer up.deinit();
        const vel = gfx.readImageFile(vel_png) orelse return self.unreadable();
        defer vel.deinit();
        for ([_]gfx.Rgba{ gone, back, off, ss, up, vel }) |img| {
            if (img.w != ref.w or img.h != ref.h) {
                self.fail("the shots differ in size: {d} x {d} against {d} x {d}", .{ img.w, img.h, ref.w, ref.h });
                return 1;
            }
        }

        const vp = render3d.render.frame.vp_still;
        if (!vp.approx(self.vp0, 1e-4)) {
            self.fail("the camera moved during the check", .{});
            return 1;
        }

        // Edges: the block in the region of the antialiasing check, still, with the temporal pass on.
        const roi = aa.Roi.of(off);
        const base = aa.Edges.find(off, roi);
        log.debug("checks3d: taa check: {d} hard edge pixels around the block\n", .{base.n});
        if (base.n < 150) {
            self.fail("only {d} hard edge pixels in the block's region, is the block in view?", .{base.n});
            return 1;
        }
        const s_off = base.soften(off, roi);
        const s_taa = base.soften(ref, roi);
        const s_ss = base.soften(ss, roi);
        const s_up = base.soften(up, roi);
        log.debug("checks3d: taa check: edge pixels with a value in between: off {d:.2}, taa {d:.2}, render scale 1.5 {d:.2}, 0.75 {d:.2}\n", .{ s_off, s_taa, s_ss, s_up });
        if (s_off > 0.02) self.fail("without antialiasing {d:.2} of the edge pixels have in-between values, wanted about none", .{s_off});
        if (s_taa < 0.35) self.fail("with temporal antialiasing only {d:.2} of the edge pixels have in-between values, wanted at least 0.35", .{s_taa});
        if (s_ss < 0.35 or s_ss <= s_off + 0.2) self.fail("at render scale 1.5 only {d:.2} of the edge pixels have in-between values (1: {d:.2})", .{ s_ss, s_off });
        if (s_up < s_off) self.fail("at render scale 0.75 the edges are harder than at 1 ({d:.2} against {d:.2})", .{ s_up, s_off });

        // Ghosts: where the mover was while it was away, the picture must be the one it never left.
        const left = pixelOf(vp, away, ref);
        const home = pixelOf(vp, rest, ref);
        const present = diff(mean(gone, left), mean(ref, left));
        const trail = diff(mean(back, left), mean(ref, left));
        const returned = diff(mean(back, home), mean(ref, home));
        log.debug("checks3d: taa check: mover away shows {d:.1} levels of it at its place (it was not there at rest), {d:.1} after it left {d} frames ago; back home {d:.1} off\n", .{ present, trail, settle, returned });
        if (present < 25) self.fail("the mover is not at its far place in the shot (only {d:.1} levels of difference)", .{present});
        if (trail > 1.5) self.fail("{d:.1} levels of the mover are left {d} frames after it moved: a ghost", .{ trail, settle });
        if (returned > 3) self.fail("the mover is {d:.1} levels off at its own place {d} frames after it came back", .{ returned, settle });

        // Velocity: in the middle of its walk the mover is in front of the background. The velocity view is
        // grey (128) where nothing moves and redder where the motion is to the right; the mover's pixels
        // are the ones that are not grey.
        var right: usize = 0;
        var left_n: usize = 0;
        var vertical: usize = 0;
        var o: usize = 0;
        while (o < vel.w * vel.h * 4) : (o += 4) {
            const r: i32 = vel.px[o];
            const g: i32 = vel.px[o + 1];
            if (r > 190) right += 1;
            if (r < 70 and g > 100) left_n += 1;
            if (r > 190 and @abs(g - 128) > 60) vertical += 1;
        }
        log.debug("checks3d: taa check: velocity view: {d} pixels move right, {d} left, {d} of the right ones also up or down\n", .{ right, left_n, vertical });
        if (right < 3000) self.fail("the mover going right shows on only {d} pixels of the velocity view", .{right});
        if (left_n * 4 > right) self.fail("{d} pixels of the velocity view move left while the mover goes right ({d} pixels)", .{ left_n, right });
        if (vertical * 4 > right) self.fail("the mover going right also moves up or down in the velocity view ({d} of {d} pixels)", .{ vertical, right });
        if (!self.failed) log.debug("checks3d: taa check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn unreadable(self: *Check) u8 {
        self.fail("cannot read the shots in zig-out (a screenshot needs Metal, or a GL build)", .{});
        return 1;
    }
};

pub fn setPass(o: struct { gfx: *gfx.Gfx, name: []const u8, on: bool }) void {
    const gx = o.gfx;
    const h = gx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, o.name)) _ = h.setEnabled(.{ .pass = i, .on = o.on });
    }
}

/// The same calls the panel makes: the graph's render scale and the resample pass.
fn setScale(o: struct { gfx: *gfx.Gfx, scale: f32, resample: bool }) void {
    const gx = o.gfx;
    const h = gx.graphHost() orelse return;
    _ = h.setRenderScale(o.scale);
    setPass(.{ .gfx = gx, .name = "resample", .on = o.resample });
}

pub fn place(world: *ecs.World, at: Vec3) void {
    const ent = common.byName(world, "mover") orelse return;
    world.get(tr.Transform3D, ent).?.pos = at;
}

pub fn pixelOf(vp: m3.Mat4, at: Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

/// Mean colour (0..255) of the 25 x 25 pixels around `at`.
pub fn mean(img: gfx.Rgba, at: [2]i32) [3]f32 {
    var sum = [3]f32{ 0, 0, 0 };
    var n: f32 = 0;
    var j: i32 = -12;
    while (j <= 12) : (j += 1) {
        var i: i32 = -12;
        while (i <= 12) : (i += 1) {
            const xx = std.math.clamp(at[0] + i, 0, @as(i32, @intCast(img.w)) - 1);
            const yy = std.math.clamp(at[1] + j, 0, @as(i32, @intCast(img.h)) - 1);
            const o = (@as(usize, @intCast(yy)) * img.w + @as(usize, @intCast(xx))) * 4;
            for (0..3) |c| sum[c] += @floatFromInt(img.px[o + c]);
            n += 1;
        }
    }
    return .{ sum[0] / n, sum[1] / n, sum[2] / n };
}

/// The largest difference of a channel, in levels.
pub fn diff(a: [3]f32, b: [3]f32) f32 {
    return @max(@abs(a[0] - b[0]), @max(@abs(a[1] - b[1]), @abs(a[2] - b[2])));
}
