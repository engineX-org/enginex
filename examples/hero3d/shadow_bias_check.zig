// zlinter-disable example_embed_file - backlog 143: the checks and their scenes move to checks/3d
//! Rendered check of shadow bias in metres (`--shadow-bias-check`, offscreen by default, window and GPU otherwise).
//! `checks/shadow_bias.scene` has a 0.3 m cube 10 m below a spot light, a 0.5 m cube under the sun at 45 degrees
//! and a double-sided quad. Each case is shot with the light's shadows on and off from above the cube's shadow.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const game = @import("game.zig");

const gfx = e.gfx;
const render3d = e.render3d;
const tr = e.transform;
const m3 = e.math3d;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;

pub const scene_text: [:0]const u8 = @embedFile("checks/shadow_bias.scene");

pub const spot_gap_limit: f32 = 0.03;
pub const sun_gap_limit: f32 = 0.03;
pub const acne_limit: u32 = 0;

const down = Quat{ .x = -0.707107, .w = 0.707107 };
const up = Quat{ .x = 0.707107, .w = 0.707107 };
const sun_45 = Quat{ .x = -0.382683, .w = 0.92388 };
const sun_graze = Quat{ .x = -0.0871557, .w = 0.996195 };
const sun_graze_up = Quat{ .x = 0.0871557, .w = 0.996195 };
const spot_contact_rot = Quat{ .x = -0.492423, .w = 0.870356 };
const spot_graze_rot = Quat{ .x = -0.147809, .w = 0.989016 };

const Light = enum { sun, spot };

const Phase = struct {
    name: []const u8,
    light: Light,
    shadows: bool,
    cam: Vec3,
    cam_rot: Quat = down,
    sun_rot: Quat = sun_45,
    sun_bias: ?f32 = null,
    spot_pos: Vec3 = Vec3.v(60, 10, 0),
    spot_rot: Quat = spot_contact_rot,
};

const spot_cam = Vec3.v(60, 2.5, -6.6);
const sun_cam = Vec3.v(0, 2.5, -0.7);
const graze_spot_pos = Vec3.v(-80, 3, 0);
const graze_spot_cam = Vec3.v(-80, 4, -9.8);

fn pair(comptime name: []const u8, light: Light, base: Phase) [2]Phase {
    var on = base;
    on.name = name ++ " on";
    on.light = light;
    on.shadows = true;
    var off = base;
    off.name = name ++ " off";
    off.light = light;
    off.shadows = false;
    return .{ on, off };
}

const phases = pair("spot contact", .spot, .{ .name = "", .light = .spot, .shadows = true, .cam = spot_cam }) ++
    pair("sun contact", .sun, .{ .name = "", .light = .sun, .shadows = true, .cam = sun_cam }) ++
    pair("sun slab contact", .sun, .{ .name = "", .light = .sun, .shadows = true, .cam = Vec3.v(3, 2.5, -0.7) }) ++
    pair("sun grazing, cascade 0", .sun, .{ .name = "", .light = .sun, .shadows = true, .cam = Vec3.v(-40, 2.5, 40), .sun_rot = sun_graze }) ++
    pair("sun grazing, cascade 1", .sun, .{ .name = "", .light = .sun, .shadows = true, .cam = Vec3.v(-40, 5, 40), .sun_rot = sun_graze }) ++
    pair("sun grazing, cascade 2", .sun, .{ .name = "", .light = .sun, .shadows = true, .cam = Vec3.v(-40, 12, 40), .sun_rot = sun_graze }) ++
    pair("spot grazing", .spot, .{ .name = "", .light = .spot, .shadows = true, .cam = graze_spot_cam, .spot_pos = graze_spot_pos, .spot_rot = spot_graze_rot }) ++
    pair("quad front face", .sun, .{ .name = "", .light = .sun, .shadows = true, .cam = Vec3.v(-300, 8, 0), .sun_rot = sun_graze, .sun_bias = 0 }) ++
    pair("quad back face", .sun, .{ .name = "", .light = .sun, .shadows = true, .cam = Vec3.v(-300, 2, 0), .cam_rot = up, .sun_rot = sun_graze_up, .sun_bias = 0 });

const phase_frames = 10;
const shot_frame = 6;

fn pngName(comptime i: usize) [:0]const u8 {
    return std.fmt.comptimePrint("zig-out/shadow_bias_{d}.png", .{i});
}

const png_names = blk: {
    var names: [phases.len][:0]const u8 = undefined;
    for (0..phases.len) |i| names[i] = pngName(i);
    break :blk names;
};

pub const Check = struct {
    t0: u32 = 0,
    failed: bool = false,
    sun_atlas: u32 = 4096,
    vps: [phases.len]m3.Mat4 = @splat(m3.Mat4.identity),
    sun: ?render3d.render.Sun = null,

    pub fn step(self: *Check, gx: *gfx.Gfx, sim: *game.Sim, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 40 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const f = frames - self.t0;
        const i = f / phase_frames;
        if (i >= phases.len) return self.evaluate();
        switch (f % phase_frames) {
            0 => apply(sim, phases[i]),
            shot_frame => {
                self.vps[i] = render3d.render.frame.vp;
                if (i == 2) self.sun = render3d.render.frame.sun;
                gx.requestScreenshot(png_names[i]);
            },
            else => {},
        }
        return null;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("hero3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn evaluate(self: *Check) u8 {
        var imgs: [phases.len]gfx.Rgba = undefined;
        var have: usize = 0;
        defer for (imgs[0..have]) |img| img.deinit();
        for (png_names) |name| {
            imgs[have] = gfx.readImageFile(name) orelse {
                self.fail("cannot read the shots (a screenshot needs Metal, Vulkan or a GL build)", .{});
                return 1;
            };
            have += 1;
        }
        self.contact(.{ .imgs = imgs, .first = 0, .origin = Vec3.v(60, 0, -6.15), .strip = 0.19, .limit = spot_gap_limit, .what = "spot" });
        self.contact(.{ .imgs = imgs, .first = 2, .origin = Vec3.v(0, 0, -0.25), .strip = 0.5, .limit = sun_gap_limit, .what = "sun cube" });
        self.contact(.{ .imgs = imgs, .first = 4, .origin = Vec3.v(3, 0, -0.25), .strip = 0.1, .limit = sun_gap_limit, .what = "sun slab" });
        var acne: [6]u32 = undefined;
        for (&acne, 0..) |*a, k| {
            const first = 6 + 2 * k;
            a.* = acnePixels(imgs[first], imgs[first + 1]);
            log.debug("hero3d: shadow bias: acne pixels, {s}: {d}\n", .{ phases[first].name[0 .. phases[first].name.len - 3], a.* });
        }
        for (acne[0..4]) |a| if (a > acne_limit) self.fail("shadow acne on a grazing floor: {d} pixels, at most {d}", .{ a, acne_limit });
        if (acne[5] > acne[4] + acne_limit) self.fail("the back face of a double-sided quad has {d} acne pixels, the front face {d}", .{ acne[5], acne[4] });
        self.atlas();
        if (!self.failed) log.debug("hero3d: shadow bias check ok\n", .{});
        return if (self.failed) 1 else 0;
    }

    fn atlas(self: *Check) void {
        const s = self.sun orelse return self.fail("the sun has no cascades", .{});
        for (0..s.cascades) |i| {
            const m = s.vp[i].m;
            const width = 2.0 / @sqrt(m[0] * m[0] + m[4] * m[4] + m[8] * m[8]);
            const want = width / @as(f32, @floatFromInt(self.sun_atlas / 2));
            log.debug("hero3d: shadow bias: cascade {d}: texel {d:.5} m, the {d} texel tile of the atlas makes it {d:.5} m\n", .{ i, s.texel[i], self.sun_atlas / 2, want });
            if (@abs(s.texel[i] - want) > want * 0.01) self.fail("cascade {d} thinks a texel is {d:.5} m, a {d} texel tile makes it {d:.5} m", .{ i, s.texel[i], self.sun_atlas / 2, want });
        }
    }

    fn contact(self: *Check, o: struct { imgs: [phases.len]gfx.Rgba, first: usize, origin: Vec3, strip: f32, limit: f32, what: []const u8 }) void {
        const on = o.imgs[o.first];
        const off = o.imgs[o.first + 1];
        const vp = self.vps[o.first];
        var s: f32 = 0;
        var gap: f32 = std.math.inf(f32);
        while (s < o.strip + 0.1) : (s += 0.0025) {
            if (ratio(on, off, vp, o.origin.add(Vec3.v(0, 0, -s))) < 0.6) {
                gap = s;
                break;
            }
        }
        const beyond = ratio(on, off, vp, o.origin.add(Vec3.v(0, 0, -(o.strip + 0.08))));
        log.debug("hero3d: shadow bias: {s} contact: the lit gap at the foot of the cube is {d:.1} cm (limit {d:.1}), lit {d:.2} of its unshadowed level 8 cm past the shadow\n", .{ o.what, gap * 100, o.limit * 100, beyond });
        if (!(gap < o.limit)) self.fail("{s} contact gap {d:.1} cm, limit {d:.1} cm", .{ o.what, gap * 100, o.limit * 100 });
        if (beyond < 0.9) self.fail("{s}: the floor past the shadow is not lit (ratio {d:.2})", .{ o.what, beyond });
    }
};

fn acnePixels(on: gfx.Rgba, off: gfx.Rgba) u32 {
    var n: u32 = 0;
    var y: usize = 0;
    while (y < on.h) : (y += 1) {
        var x: usize = 0;
        while (x < on.w) : (x += 1) {
            const a = lumaAt(on, x, y);
            const b = lumaAt(off, x, y);
            if (b >= 12 and a < 0.85 * b) n += 1;
        }
    }
    return n;
}

fn ratio(on: gfx.Rgba, off: gfx.Rgba, vp: m3.Mat4, at: Vec3) f32 {
    var sum: f32 = 0;
    var n: f32 = 0;
    var dx: f32 = -0.06;
    while (dx <= 0.061) : (dx += 0.02) {
        const clip = vp.transform4(at.add(Vec3.v(dx, 0, 0)));
        const px: usize = @intFromFloat(std.math.clamp((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(on.w)), 0, @as(f32, @floatFromInt(on.w - 1))));
        const py: usize = @intFromFloat(std.math.clamp((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(on.h)), 0, @as(f32, @floatFromInt(on.h - 1))));
        sum += lumaAt(on, px, py) / @max(lumaAt(off, px, py), 1);
        n += 1;
    }
    return sum / n;
}

fn lumaAt(img: gfx.Rgba, x: usize, y: usize) f32 {
    const o = (y * img.w + x) * 4;
    return 0.2126 * @as(f32, @floatFromInt(img.px[o])) + 0.7152 * @as(f32, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f32, @floatFromInt(img.px[o + 2]));
}

fn apply(sim: *game.Sim, p: Phase) void {
    const sun = game.byName(&sim.world, "sun") orelse return;
    const spot = game.byName(&sim.world, "spot") orelse return;
    const cam = game.byName(&sim.world, "orbit camera") orelse return;
    const sun_light = sim.world.get(render3d.DirectionalLight3D, sun).?;
    const spot_light = sim.world.get(render3d.SpotLight3D, spot).?;
    sun_light.enabled = p.light == .sun;
    sun_light.cast_shadows = p.shadows;
    sun_light.depth_bias = p.sun_bias orelse (render3d.DirectionalLight3D{}).depth_bias;
    spot_light.enabled = p.light == .spot;
    spot_light.cast_shadows = p.shadows;
    sim.world.get(tr.Transform3D, sun).?.rot = p.sun_rot;
    const spot_t = sim.world.get(tr.Transform3D, spot).?;
    spot_t.pos = p.spot_pos;
    spot_t.rot = p.spot_rot;
    const cam_t = sim.world.get(tr.Transform3D, cam).?;
    cam_t.pos = p.cam;
    cam_t.rot = p.cam_rot;
}
