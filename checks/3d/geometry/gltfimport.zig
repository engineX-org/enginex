//! Rendered check of glTF files that use KHR_texture_transform, vertex colours, a second set of texture
//! coordinates and KHR_mesh_quantization: `checks3d --check=gltfimport`, needs a window and a GPU. The scene
//! holds Khronos samples, which say in their reference images what a reader that supports the feature shows:
//!
//! - TextureTransformTest: the offset squares of the top row show green, blue and teal (yellow: the offset was
//!   not applied), and the arrows of the bottom row point at the green markers.
//! - VertexColorTest: each check of the test row has the colour of the check below it, with no cross of the
//!   other channels.
//! - uv1_quads.glb (`tools/make_gltf_import.py`): both quads read the green half of their texture through the
//!   second set of coordinates (the first set reads the red half).
//! - AnimatedMorphCube and its KHR_mesh_quantization version, drawn in turn in the same place, cover the same
//!   pixels with the same shading.
//! - BoxAnimated, whose clip moves nodes without a skin and has no name: before it plays, the inner box hides in
//!   the outer one. Played by the name the loader gives it and paused once past 1.25 s, the box shows above the
//!   outer one, and paused once past 1.875 s, it has turned over as far as the clip's keys say.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;

const png = struct {
    const main = "zig-out/gltfimport.png";
    const quantized = "zig-out/gltfimport_quantized.png";
    const no_cube = "zig-out/gltfimport_no_cube.png";
    const risen = "zig-out/gltfimport_risen.png";
    const turned = "zig-out/gltfimport_turned.png";
    const no_box = "zig-out/gltfimport_no_box.png";
};
const names = [_][]const u8{ "texture transform", "vertex colours", "cube", "quantized cube", "second uv set", "animated box" };
const box_at = Vec3.v(0.2, -2.9, 0);
const box_scale: f32 = 0.5;
/// From BoxAnimated.glb: the inner box's half size, and the height its clip lifts it to.
const inner_half = Vec3.v(0.33504, 0.5, 0.33504);
const lift: f32 = 2.52;
const transform_at = Vec3.v(-2.4, 1.3, 0);
const colours_at = Vec3.v(2.4, 1.3, 0);
const quads_at = Vec3.v(2.4, -1.8, 0);
const cube_at = Vec3.v(-1.8, -1.9, 0);

const Px = [2]i32;
const Rgb = [3]i32;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    vp: Mat4 = Mat4.identity,
    box_phase: u8 = 0,
    box_k: u32 = 0,
    t_risen: f32 = 0,
    t_turned: f32 = 0,

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 10 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        for (names) |n| {
            const ent = common.byName(world, n) orelse return self.bail("the scene misses a model");
            if (world.get(render3d.Mesh3D, ent).?.rt.asset == render3d.assets.invalid) return if (k > 60) self.bail("a model did not load") else null;
        }
        switch (k) {
            8 => {
                self.vp = gx.r3d.frame.vp;
                gx.requestScreenshot(png.main);
            },
            10 => {
                meshOf(world, "cube").visible = false;
                meshOf(world, "quantized cube").visible = true;
            },
            16 => gx.requestScreenshot(png.quantized),
            18 => meshOf(world, "quantized cube").visible = false,
            24 => gx.requestScreenshot(png.no_cube),
            else => {},
        }
        if (k < 26) return null;
        return self.boxStep(world, k);
    }

    fn boxStep(self: *Check, world: *ecs.World, k: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        const an = world.get(render3d.Animator3D, common.byName(world, "animated box").?).?;
        if (k > 600) return self.bail("animated box: the clip BoxAnimated did not reach the times of the shots");
        switch (self.box_phase) {
            0 => {
                an.playOnce("BoxAnimated", 0);
                self.box_phase = 1;
            },
            1, 3 => {
                const when: f32 = if (self.box_phase == 1) 1.25 else 1.875;
                if (an.cur.time < when) return null;
                an.paused = true;
                if (self.box_phase == 1) self.t_risen = an.cur.time else self.t_turned = an.cur.time;
                self.box_k = k;
                self.box_phase += 1;
            },
            2 => switch (k - self.box_k) {
                4 => gx.requestScreenshot(png.risen),
                6 => {
                    an.paused = false;
                    self.box_phase = 3;
                },
                else => {},
            },
            else => switch (k - self.box_k) {
                4 => gx.requestScreenshot(png.turned),
                6 => meshOf(world, "animated box").visible = false,
                10 => gx.requestScreenshot(png.no_box),
                16 => return self.evaluate(),
                else => {},
            },
        }
        return null;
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
        const img = gfx.readImageFile(png.main) orelse return self.bail("cannot read the shot (a screenshot needs Metal, or a GL build)");
        defer img.deinit();
        const quant = gfx.readImageFile(png.quantized) orelse return self.bail("cannot read the shot of the quantized cube");
        defer quant.deinit();
        const bg = gfx.readImageFile(png.no_cube) orelse return self.bail("cannot read the shot without the cubes");
        defer bg.deinit();
        if (img.w != quant.w or img.h != quant.h or img.w != bg.w or img.h != bg.h) return self.bail("the shots differ in size");
        self.offsets(img);
        self.arrows(img);
        self.vertexColours(img);
        self.secondSet(img);
        self.quantized(.{ .float = img, .quant = quant, .bg = bg });
        const risen = gfx.readImageFile(png.risen) orelse return self.bail("cannot read the shot of the risen box");
        defer risen.deinit();
        const turned = gfx.readImageFile(png.turned) orelse return self.bail("cannot read the shot of the turned box");
        defer turned.deinit();
        const no_box = gfx.readImageFile(png.no_box) orelse return self.bail("cannot read the shot without the box");
        defer no_box.deinit();
        if (risen.w != img.w or risen.h != img.h or turned.w != img.w or turned.h != img.h or no_box.w != img.w or no_box.h != img.h) return self.bail("the shots differ in size");
        self.nodeClip(.{ .rest = img, .risen = risen, .turned = turned, .bg = no_box });
        if (!self.failed) log.debug("checks3d: gltfimport check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn at(self: *const Check, img: gfx.Rgba, w: Vec3) Px {
        const clip = self.vp.transform4(w);
        return .{
            @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
            @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
        };
    }

    fn patch(self: *const Check, img: gfx.Rgba, w: Vec3) Rgb {
        const p = self.at(img, w);
        var sum: Rgb = .{ 0, 0, 0 };
        var n: i32 = 0;
        var j: i32 = -3;
        while (j <= 3) : (j += 1) {
            var i: i32 = -3;
            while (i <= 3) : (i += 1) if (pixel(img, p[0] + i, p[1] + j)) |c| {
                for (&sum, c) |*s, x| s.* += x;
                n += 1;
            };
        }
        if (n == 0) return .{ 0, 0, 0 };
        return .{ @divTrunc(sum[0], n), @divTrunc(sum[1], n), @divTrunc(sum[2], n) };
    }

    fn offsets(self: *Check, img: gfx.Rgba) void {
        const Square = struct { name: []const u8, x: f32, want: [3]bool };
        const squares = [_]Square{
            .{ .name = "Offset U", .x = -1.1, .want = .{ false, true, false } },
            .{ .name = "Offset V", .x = 0, .want = .{ false, false, true } },
            .{ .name = "Offset UV", .x = 1.1, .want = .{ false, true, true } },
        };
        for (squares) |sq| {
            const c = self.patch(img, transform_at.add(Vec3.v(sq.x - 0.38, 0.55 + 0.38, 0.01)));
            var ok = true;
            for (c, sq.want) |x, on| ok = ok and (if (on) x > 150 else x < 90);
            log.debug("checks3d: gltfimport check: texture transform {s}: corner colour {d} {d} {d}\n", .{ sq.name, c[0], c[1], c[2] });
            if (!ok) self.fail("texture transform {s}: the corner shows {d} {d} {d}, not the colour the offset gives", .{ sq.name, c[0], c[1], c[2] });
        }
    }

    fn arrows(self: *Check, img: gfx.Rgba) void {
        const arrow = gfx.readImageFile("assets/3d/checks/TextureTransformTest/Arrow.png") orelse {
            self.fail("cannot read Arrow.png of TextureTransformTest", .{});
            return;
        };
        defer arrow.deinit();
        const Quad = struct { name: []const u8, x: f32, offset: [2]f32 = .{ 0, 0 }, rotation: f32 = 0, scale: f32 = 1, markers: []const [2]f32 };
        const quads = [_]Quad{
            .{ .name = "Rotation", .x = -1.1, .rotation = 0.39269908169872414, .markers = &.{.{ 0.278, -0.278 }} },
            .{ .name = "Scale", .x = 0, .scale = 1.5, .markers = &.{ .{ 0.0185, -0.0185 }, .{ 0.278, -0.278 } } },
            .{ .name = "All", .x = 1.1, .offset = .{ -0.2, -0.1 }, .rotation = 0.3, .scale = 1.5, .markers = &.{.{ -0.07, -0.25 }} },
        };
        for (quads) |q| {
            const cr = @cos(q.rotation);
            const sr = @sin(q.rotation);
            var expected: u32 = 0;
            var both: u32 = 0;
            var stray: u32 = 0;
            const n = 32;
            for (0..n) |iy| for (0..n) |ix| {
                const x = -0.45 + 0.9 * @as(f32, @floatFromInt(ix)) / (n - 1);
                const y = -0.45 + 0.9 * @as(f32, @floatFromInt(iy)) / (n - 1);
                const near_marker = for (q.markers) |m| {
                    if (@abs(x - m[0]) < 0.12 and @abs(y - m[1]) < 0.12) break true;
                } else false;
                if (near_marker) continue;
                const u = x + 0.5;
                const v = 0.5 - y;
                const tu = cr * q.scale * u + sr * q.scale * v + q.offset[0];
                const tv = -sr * q.scale * u + cr * q.scale * v + q.offset[1];
                const tx: i32 = @intFromFloat(@floor(std.math.clamp(tu, 0, 1) * @as(f32, @floatFromInt(arrow.w))));
                const ty: i32 = @intFromFloat(@floor(std.math.clamp(tv, 0, 1) * @as(f32, @floatFromInt(arrow.h))));
                var dark_texels: u32 = 0;
                var dy: i32 = -arrow_edge_texels;
                while (dy <= arrow_edge_texels) : (dy += arrow_edge_texels) {
                    var dx: i32 = -arrow_edge_texels;
                    while (dx <= arrow_edge_texels) : (dx += arrow_edge_texels) dark_texels += @intFromBool(darkTexel(arrow, tx + dx, ty + dy));
                }
                const p = self.at(img, transform_at.add(Vec3.v(q.x + x, -0.55 + y, 0)));
                const is_dark = if (pixel(img, p[0], p[1])) |c| @max(c[0], @max(c[1], c[2])) < 120 else false;
                if (dark_texels == 9) {
                    expected += 1;
                    both += @intFromBool(is_dark);
                } else if (dark_texels == 0) {
                    stray += @intFromBool(is_dark);
                }
            };
            log.debug("checks3d: gltfimport check: texture transform {s}: {d} points inside the arrow, {d} of them dark in the shot; {d} points away from it dark\n", .{ q.name, expected, both, stray });
            if (expected < 10 or both * 10 < expected * 9 or stray * 10 > expected) self.fail("texture transform {s}: the arrow is not where the transform puts it ({d} points inside it, {d} of them dark; {d} points away from it dark)", .{ q.name, expected, both, stray });
        }
    }

    fn vertexColours(self: *Check, img: gfx.Rgba) void {
        const xs = [3]f32{ -0.54, 0.02, 0.62 };
        for (xs, 0..) |x, ch| {
            const test_row = self.checkColour(img, colours_at.add(Vec3.v(x, 0.36, 0.05)));
            const sample_row = self.checkColour(img, colours_at.add(Vec3.v(x, -0.52, 0.05)));
            log.debug("checks3d: gltfimport check: vertex colour check {d}: {d} {d} {d} in the test row, {d} {d} {d} in the sample row\n", .{ ch, test_row[0], test_row[1], test_row[2], sample_row[0], sample_row[1], sample_row[2] });
            var ok = true;
            for (test_row, sample_row, 0..) |t, s, k| {
                ok = ok and @abs(t - s) < 40;
                if (k != ch) ok = ok and t < 60;
            }
            if (!ok) self.fail("vertex colours: check {d} shows {d} {d} {d}, the sample row {d} {d} {d}", .{ ch, test_row[0], test_row[1], test_row[2], sample_row[0], sample_row[1], sample_row[2] });
        }
    }

    fn checkColour(self: *const Check, img: gfx.Rgba, w: Vec3) Rgb {
        const a = self.at(img, w.add(Vec3.v(-0.18, 0.18, 0)));
        const b = self.at(img, w.add(Vec3.v(0.18, -0.18, 0)));
        var sum: Rgb = .{ 0, 0, 0 };
        var n: i32 = 0;
        var y = a[1];
        while (y <= b[1]) : (y += 1) {
            var x = a[0];
            while (x <= b[0]) : (x += 1) if (pixel(img, x, y)) |c| {
                if (@max(c[0], @max(c[1], c[2])) < 100) continue;
                for (&sum, c) |*s, v| s.* += v;
                n += 1;
            };
        }
        if (n == 0) return .{ 0, 0, 0 };
        return .{ @divTrunc(sum[0], n), @divTrunc(sum[1], n), @divTrunc(sum[2], n) };
    }

    fn secondSet(self: *Check, img: gfx.Rgba) void {
        for ([_]f32{ -0.6, 0.6 }) |x| {
            const c = self.patch(img, quads_at.add(Vec3.v(x, 0, 0.01)));
            log.debug("checks3d: gltfimport check: second uv set quad at {d:.1}: {d} {d} {d}\n", .{ x, c[0], c[1], c[2] });
            if (c[1] < c[0] + 80 or c[1] < c[2] + 80) self.fail("second uv set: the quad at {d:.1} shows {d} {d} {d}, not the green half of its texture", .{ x, c[0], c[1], c[2] });
        }
    }

    fn innerRect(self: *const Check, o: struct { img: gfx.Rgba, angle: f32, inset: i32 }) [2]Px {
        const q = m3.Quat.axisAngle(Vec3.v(1, 0, 0), o.angle);
        var lo: Px = .{ std.math.maxInt(i32), std.math.maxInt(i32) };
        var hi: Px = .{ std.math.minInt(i32), std.math.minInt(i32) };
        for (0..8) |ci| {
            const corner = Vec3.v(
                if (ci & 1 != 0) inner_half.x else -inner_half.x,
                if (ci & 2 != 0) inner_half.y else -inner_half.y,
                if (ci & 4 != 0) inner_half.z else -inner_half.z,
            );
            const p = self.at(o.img, box_at.add(q.rotate(corner).add(Vec3.v(0, lift, 0)).scale(box_scale)));
            for (0..2) |k| {
                lo[k] = @min(lo[k], p[k]);
                hi[k] = @max(hi[k], p[k]);
            }
        }
        return .{ .{ lo[0] + o.inset, lo[1] + o.inset }, .{ hi[0] - o.inset, hi[1] - o.inset } };
    }

    fn coverPct(img: gfx.Rgba, bg: gfx.Rgba, r: [2]Px) u32 {
        var on: u32 = 0;
        var n: u32 = 0;
        var y = r[0][1];
        while (y <= r[1][1]) : (y += 1) {
            var x = r[0][0];
            while (x <= r[1][0]) : (x += 1) {
                const p = pixel(img, x, y) orelse continue;
                const b = pixel(bg, x, y) orelse continue;
                n += 1;
                on += @intFromBool(differs(p, b));
            }
        }
        return if (n == 0) 0 else on * 100 / n;
    }

    fn nodeClip(self: *Check, o: struct { rest: gfx.Rgba, risen: gfx.Rgba, turned: gfx.Rgba, bg: gfx.Rgba }) void {
        log.debug("checks3d: gltfimport check: animated box: shots at {d:.3} s and {d:.3} s of the clip\n", .{ self.t_risen, self.t_turned });
        if (self.t_risen > 1.4 or self.t_turned > 2.1) return self.fail("animated box: the clip was paused at {d:.3} s and {d:.3} s, too far past 1.25 s and 1.875 s", .{ self.t_risen, self.t_turned });
        const up = self.innerRect(.{ .img = o.rest, .angle = turn(self.t_risen), .inset = 3 });
        if (up[1][1] - up[0][1] < 20) return self.fail("animated box: the inner box spans {d} pixels, too few to check", .{up[1][1] - up[0][1]});
        const at_rest = coverPct(o.rest, o.bg, up);
        const risen = coverPct(o.risen, o.bg, up);
        const turned_r = self.innerRect(.{ .img = o.rest, .angle = turn(self.t_turned), .inset = 3 });
        const turned = coverPct(o.turned, o.bg, turned_r);
        const strip_h = @divTrunc(turned_r[0][1] - up[0][1], 2);
        const top_strip: [2]Px = .{ .{ up[0][0], up[0][1] }, .{ up[1][0], up[0][1] + strip_h } };
        const left = coverPct(o.turned, o.bg, top_strip);
        log.debug("checks3d: gltfimport check: animated box: {d}% of the risen box's place covered at rest, {d}% risen, {d}% of the turned box's place turned, {d}% of the strip it left\n", .{ at_rest, risen, turned, left });
        if (at_rest > 10) self.fail("animated box: at the clip's start {d}% of the place above the outer box is covered, the inner box should hide in it", .{at_rest});
        if (risen < 95) self.fail("animated box: at {d:.3} s only {d}% of the place the clip lifts the inner box to is covered", .{ self.t_risen, risen });
        if (turned < 95) self.fail("animated box: at {d:.3} s only {d}% of the place of the turned inner box is covered", .{ self.t_turned, turned });
        if (left > 10) self.fail("animated box: at {d:.3} s {d}% of the top of the upright box's place is still covered, the box did not turn", .{ self.t_turned, left });
    }

    fn quantized(self: *Check, o: struct { float: gfx.Rgba, quant: gfx.Rgba, bg: gfx.Rgba }) void {
        const c = self.at(o.float, cube_at);
        const r: i32 = @intCast(o.float.h / 5);
        var covered: u32 = 0;
        var mismatched: u32 = 0;
        var diff: u64 = 0;
        var y = c[1] - r;
        while (y <= c[1] + r) : (y += 1) {
            var x = c[0] - r;
            while (x <= c[0] + r) : (x += 1) {
                const p = pixel(o.float, x, y) orelse continue;
                const q = pixel(o.quant, x, y) orelse continue;
                const b = pixel(o.bg, x, y) orelse continue;
                const on_p = differs(p, b);
                const on_q = differs(q, b);
                covered += @intFromBool(on_p);
                if (on_p != on_q) mismatched += 1;
                if (on_p and on_q) for (p, q) |pa, qa| {
                    diff += @abs(pa - qa);
                };
            }
        }
        const mean = if (covered > 0) @as(f32, @floatFromInt(diff)) / @as(f32, @floatFromInt(covered * 3)) else 0;
        log.debug("checks3d: gltfimport check: cubes: {d} pixels covered by the float cube, {d} covered by one cube only, mean difference {d:.2}\n", .{ covered, mismatched, mean });
        if (covered < 2000) self.fail("cubes: the float cube covers only {d} pixels", .{covered});
        if (mismatched * 200 > covered) self.fail("cubes: {d} of {d} pixels are covered by one cube only", .{ mismatched, covered });
        if (mean > 4) self.fail("cubes: the quantized cube is shaded {d:.2} levels away from the float one on average", .{mean});
    }
};

/// BoxAnimated.glb's keys turn the inner box half a turn about x from 1.25 s to 2.5 s.
fn turn(t: f32) f32 {
    return std.math.pi * std.math.clamp((t - 1.25) / 1.25, 0, 1);
}

fn meshOf(world: *ecs.World, name: []const u8) *render3d.Mesh3D {
    return world.get(render3d.Mesh3D, common.byName(world, name).?).?;
}

fn pixel(img: gfx.Rgba, x: i32, y: i32) ?Rgb {
    if (x < 0 or y < 0 or x >= @as(i32, @intCast(img.w)) or y >= @as(i32, @intCast(img.h))) return null;
    const o = (@as(usize, @intCast(y)) * img.w + @as(usize, @intCast(x))) * 4;
    return .{ img.px[o], img.px[o + 1], img.px[o + 2] };
}

const arrow_edge_texels = 2;

fn darkTexel(img: gfx.Rgba, x: i32, y: i32) bool {
    const w: i32 = @intCast(img.w);
    const h: i32 = @intCast(img.h);
    const c = pixel(img, std.math.clamp(x, 0, w - 1), std.math.clamp(y, 0, h - 1)).?;
    return @max(c[0], @max(c[1], c[2])) < 80;
}

fn differs(a: Rgb, b: Rgb) bool {
    for (a, b) |x, y| if (@abs(x - y) > 20) return true;
    return false;
}
