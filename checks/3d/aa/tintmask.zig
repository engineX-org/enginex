//! Rendered check of a `Mesh3D.tint` alpha on a masked material (`checks3d --check=tintmask`, needs a window and a
//! GPU), on the default graph with TAA and its velocity view. `scenes/tintmask.scene` has a masked leaf
//! (`props/leaf.glb`, alpha cutoff 0.5) before the ground, which moves right every frame from the first shot on.
//!
//! - Tint alpha 1: the leaf shows in the colour shot and its motion shows in the velocity view.
//! - Tint alpha 0.2, below the cutoff: the leaf is gone from the colour shot and from the velocity view alike. Both
//!   match the shots taken with the leaf hidden, within `same_levels`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;

const Shot = enum { shown, shown_vel, faded, faded_vel, hidden, hidden_vel };
const shots = common.shotTags(Shot, 1, "zig-out/tintmask_{s}{d}.png");

const start = Vec3.v(-1, 1.5, 0);
const speed: f32 = 0.05;
/// How far a colour or velocity pixel may be from the one with the leaf hidden and still count as the same.
const same_levels: f32 = 6;
/// How far a pixel of the shown leaf must be from the one with the leaf hidden.
const shown_levels: f32 = 20;

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    at: [@typeInfo(Shot).@"enum".field_names.len]Vec3 = @splat(start),

    pub fn step(self: *Check, world: *ecs.World, frames: u32, tick_count: u32) ?u8 {
        const gx = gfx.Gfx.of(world).?;
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) {
            self.t0 = frames;
            common.setPass(.{ .gfx = gx, .name = "taa", .on = true });
            common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false });
        }
        const k = frames - self.t0;
        const ent = common.byName(world, "leaf") orelse {
            self.fail("the scene has no entity named leaf", .{});
            return 1;
        };
        const t = world.get(tr.Transform3D, ent).?;
        const mesh = world.get(render3d.Mesh3D, ent).?;
        if (k > 12) t.pos = start.add(Vec3.v(speed * @as(f32, @floatFromInt(k - 12)), 0, 0));
        switch (k) {
            10 => self.shoot(gx, .shown, t.pos),
            20, 36, 52 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = true }),
            21 => self.shoot(gx, .shown_vel, t.pos),
            22, 38, 54 => common.setPass(.{ .gfx = gx, .name = "velocity_view", .on = false }),
            24 => mesh.tint = mesh.tint.withAlpha(0.2),
            34 => self.shoot(gx, .faded, t.pos),
            37 => self.shoot(gx, .faded_vel, t.pos),
            40 => mesh.visible = false,
            50 => self.shoot(gx, .hidden, t.pos),
            53 => self.shoot(gx, .hidden_vel, t.pos),
            60 => return self.evaluate(gx),
            else => {},
        }
        return null;
    }

    fn shoot(self: *Check, gx: *gfx.Gfx, s: Shot, at: Vec3) void {
        self.at[@backingInt(s)] = at;
        gx.requestScreenshot(shots[@backingInt(s)][0]);
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("checks3d: FAIL tintmask: " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    /// The largest difference of a channel between the means of `a` at `p` and of `b` at the same pixel.
    fn diff(a: gfx.Rgba, b: gfx.Rgba, p: [2]i32) f32 {
        const ca = common.mean(a, p);
        const cb = common.mean(b, p);
        var d: f32 = 0;
        for (ca, cb) |x, y| d = @max(d, @abs(x - y));
        return d;
    }

    fn evaluate(self: *Check, gx: *gfx.Gfx) u8 {
        var imgs: [shots.len]gfx.Rgba = undefined;
        for (&imgs, 0..) |*img, i| {
            img.* = gfx.readImageFile(shots[i][0]) orelse {
                for (imgs[0..i]) |done| done.deinit();
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{shots[i][0]});
                return 1;
            };
        }
        defer for (imgs) |img| img.deinit();
        const vp = gx.r3d.frame.vp_still;
        const Case = struct { shot: Shot, ref: Shot, shown: bool, what: []const u8 };
        const cases = [_]Case{
            .{ .shot = .shown, .ref = .hidden, .shown = true, .what = "the leaf with tint alpha 1 does not show" },
            .{ .shot = .shown_vel, .ref = .hidden_vel, .shown = true, .what = "the moving leaf with tint alpha 1 has no motion in the velocity view" },
            .{ .shot = .faded, .ref = .hidden, .shown = false, .what = "the leaf with tint alpha 0.2, below its cutoff, still shows" },
            .{ .shot = .faded_vel, .ref = .hidden_vel, .shown = false, .what = "the leaf with tint alpha 0.2, below its cutoff, still has motion in the velocity view" },
        };
        for (cases) |c| {
            const img = imgs[@backingInt(c.shot)];
            const p = common.pixelOf(vp, self.at[@backingInt(c.shot)], img);
            const d = diff(img, imgs[@backingInt(c.ref)], p);
            log.debug("checks3d: tintmask: {s}: {d:.1} levels from the shot without the leaf\n", .{ @tagName(c.shot), d });
            if (c.shown and !(d > shown_levels)) self.fail("{s} ({d:.1} levels, wanted more than {d:.0})", .{ c.what, d, shown_levels });
            if (!c.shown and !(d <= same_levels)) self.fail("{s} ({d:.1} levels, wanted at most {d:.0})", .{ c.what, d, same_levels });
        }
        if (!self.failed) log.debug("checks3d: tintmask check ok\n", .{});
        return if (self.failed) 1 else 0;
    }
};
