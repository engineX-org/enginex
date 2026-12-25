//! The scenes of the culling2d example: a big 2D world drawn through the cameras of one or two outputs,
//! with parallax plates in screen space, rotated and scaled sprites, meshes, polygons, additive halos
//! and soft lights with shadows. Every camera has items around the edge of its view (some just
//! inside, some just outside), and lights and shadow casters outside the view that reach into it, so
//! a wrong cull shows as a changed picture.
const std = @import("std");
const e = @import("enginex");

const gfx = e.gfx;
const l2d = e.lights2d;
const m = e.math;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const alloc = e.fileio.alloc;
const p2d = e.particles2d;
const ecs = e.ecs;
const tr = e.transform;

/// `left` and `right` draw one output of `split`, with the camera and the items of that half, as the only
/// output of the window part where `split` shows it.
pub const Scene = enum { single, zoom, split, left, right, bench };

const Scenes = @This();

gpa: std.mem.Allocator,
current: Scene,
/// Sprites of the bench scene.
bench_sprites: u32,
/// Lights of the bench scene.
bench_lights: u32,
tex_blob: gfx.Texture,
tex_dome: gfx.Texture,
tex_ring: gfx.Texture,
ring_verts: [32]gfx.MeshVertex,
ring_idx: [16 * 6]u32,
world: ecs.World,
emitters: std.ArrayList(ecs.Entity),
emitters_for: Scene,

const tw = 64;
const th = 48;

fn rng(state: *u32) f32 {
    state.* = state.* *% 1664525 +% 1013904223;
    return @as(f32, @floatFromInt(state.* >> 8)) / 16777216.0;
}

fn enc(v: f32) u8 {
    return @intFromFloat(std.math.clamp(v * 0.5 + 0.5, 0, 1) * 255);
}

pub fn create(o: struct { gpa: std.mem.Allocator, bench_sprites: u32 = 20000, bench_lights: u32 = 8 }) !*Scenes {
    const sc = try o.gpa.create(Scenes);
    errdefer o.gpa.destroy(sc);
    sc.gpa = o.gpa;
    sc.current = .single;
    sc.bench_sprites = o.bench_sprites;
    sc.bench_lights = o.bench_lights;
    sc.emitters = .empty;
    sc.emitters_for = .bench;
    sc.world = try ecs.World.init(alloc, .{ .threads = 0 });
    p2d.install(&sc.world);
    const blob = try alloc.alloc(u8, tw * th * 4);
    const dome = try alloc.alloc(u8, tw * th * 4);
    const ring = try alloc.alloc(u8, tw * th * 4);
    defer alloc.free(blob);
    defer alloc.free(dome);
    defer alloc.free(ring);
    for (0..th) |y| for (0..tw) |x| {
        const at = (y * tw + x) * 4;
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        const dx = (fx + 0.5 - tw / 2.0) / (tw / 2.0);
        const dy = (fy + 0.5 - th / 2.0) / (th / 2.0);
        const r = @sqrt(dx * dx + dy * dy);
        const a: u8 = @intFromFloat(std.math.clamp((1 - r) * 6, 0, 1) * 255);
        const chk: f32 = if (((x / 8) + (y / 8)) % 2 == 0) 40 else 0;
        blob[at..][0..4].* = .{ @intFromFloat(@min(255, 60 + 160 * fx / tw + chk)), @intFromFloat(@min(255, 70 + 140 * fy / th + chk)), @intFromFloat(220 - 120 * fx / tw), a };
        const nz = @sqrt(@max(0.05, 1 - @min(1, r * r)));
        dome[at..][0..4].* = .{ enc(dx), enc(dy), enc(nz), a };
        const ra: u8 = @intFromFloat(std.math.clamp(@min(1 - r, r - 0.45) * 8, 0, 1) * 255);
        ring[at..][0..4].* = .{ 230, @intFromFloat(120 + 100 * fy / th), 80, ra };
    };
    sc.tex_blob = gfx.textureFromPixels(tw, th, blob, .RGBA8);
    sc.tex_dome = gfx.textureFromPixels(tw, th, dome, .RGBA8);
    sc.tex_ring = gfx.textureFromPixels(tw, th, ring, .RGBA8);
    // A ring of 16 segments as a mesh, 60 x 44 around its centre.
    for (0..16) |i| {
        const a = @as(f32, @floatFromInt(i)) / 16.0 * m.TAU;
        const d = Vec2.fromAngle(a);
        const uv_o = v2(0.5 + 0.5 * d.x, 0.5 + 0.5 * d.y);
        const uv_i = v2(0.5 + 0.25 * d.x, 0.5 + 0.25 * d.y);
        sc.ring_verts[i * 2] = .{ .pos = v2(30 * d.x, 22 * d.y), .uv = uv_o, .color = .white };
        sc.ring_verts[i * 2 + 1] = .{ .pos = v2(15 * d.x, 11 * d.y), .uv = uv_i, .color = Color.rgb(0.8, 0.9, 1) };
        const n = (i + 1) % 16;
        const k = i * 6;
        const a0: u32 = @intCast(i * 2);
        const b0: u32 = @intCast(i * 2 + 1);
        const a1: u32 = @intCast(n * 2);
        const b1: u32 = @intCast(n * 2 + 1);
        sc.ring_idx[k..][0..6].* = .{ a0, a1, b0, a1, b1, b0 };
    }
    return sc;
}

pub fn deinit(sc: *Scenes) void {
    sc.world.deinit();
    sc.gpa.destroy(sc);
}

fn v3(x: f32, y: f32) e.math3d.Vec3 {
    return .{ .x = x, .y = y, .z = 0 };
}

pub fn tick(sc: *Scenes, dt: f32) void {
    sc.world.update(dt);
}

/// Frame of the shot of a scene, whose views the particle emitters are placed around.
const shot_frame: u32 = 8;

/// Particle emitters around the edge of every view at the frame of the shot: some straddle it, some lie wholly
/// outside, with bounds that reach in or do not. A wrong bound or a wrong cull changes the picture.
fn spawnParticles(sc: *Scenes, scene: Scene) void {
    const s = family(scene);
    // The same scene again (the other variant of a check) starts the same emitters over: the seed of an emitter
    // includes the index of its entity, so new entities would be other particles.
    if (s == sc.emitters_for and sc.emitters.items.len > 0) {
        for (sc.emitters.items) |ent| p2d.restart(ent);
        return;
    }
    sc.emitters_for = s;
    for (sc.emitters.items) |ent| sc.world.destroy(ent);
    sc.emitters.clearRetainingCapacity();
    if (s == .bench) return;
    for (0..outputs(s)) |o| {
        const v = viewOf(s, o, shot_frame);
        const hf = v.half();
        const spots = [_]Vec2{
            v2(v.center.x - hf.x + 30, v.center.y - 40),
            v2(v.center.x + hf.x - 30, v.center.y + 60),
            v2(v.center.x + 20, v.center.y - hf.y - 60),
            v2(v.center.x - 60, v.center.y + hf.y + 120),
            v2(v.center.x - hf.x - 70, v.center.y),
            v2(v.center.x + hf.x + 350, v.center.y + 100),
        };
        for (spots, 0..) |p, i| {
            const pos = p;
            const ent = sc.world.spawn(.{
                tr.Transform2D{ .pos = pos },
                tr.GlobalTransform2D{ .pos = pos },
                p2d.GpuParticles2D{
                    .amount = 120,
                    .lifetime = 1.2,
                    .preprocess = 1.2,
                    .seed = @intCast(o * 8 + i),
                    .blend = if (i % 2 == 0) .alpha else .additive,
                    .size = v2(18, 18),
                    .edge_softness = 0.6,
                    .z = @intCast(i % 3),
                    .process = .{ .spread_deg = 180, .initial_velocity_min = 20, .initial_velocity_max = 60, .gravity = v3(0, 20), .color_ramp = .{ Color.rgba(1, 0.8, 0.3, 0.9), Color.rgba(1, 0.5, 0.2, 0.8), Color.rgba(0.8, 0.3, 0.6, 0.5), Color.rgba(0.4, 0.2, 0.8, 0) } },
                },
            });
            sc.emitters.append(alloc, ent) catch @panic("oom");
        }
    }
}

pub fn setup(sc: *Scenes, s: Scene) void {
    sc.current = s;
    sc.spawnParticles(s);
}

/// One camera.
pub const View = struct {
    center: Vec2,
    zoom: f32,
    /// Logical size of the output.
    w: f32,
    h: f32,

    fn half(v: View) Vec2 {
        return v2(v.w * 0.5 / v.zoom, v.h * 0.5 / v.zoom);
    }
};

pub fn outputs(s: Scene) usize {
    return if (s == .split) 2 else 1;
}

fn family(s: Scene) Scene {
    return if (s == .left or s == .right) .split else s;
}

fn sourceOutput(s: Scene, o: usize) usize {
    return switch (s) {
        .left => 0,
        .right => 1,
        else => o,
    };
}

pub fn viewOf(s: Scene, o: usize, frame: u32) View {
    const t: f32 = @floatFromInt(frame);
    switch (s) {
        .single, .bench => return .{ .center = v2(150 + 7 * t, 60 + 3 * t), .zoom = 1, .w = gfx.view_w, .h = gfx.view_h },
        .zoom => return .{ .center = v2(-300 + 5 * t, 200 - 2 * t), .zoom = 1.7, .w = gfx.view_w, .h = gfx.view_h },
        .left, .right, .split => return if (sourceOutput(s, o) == 0)
            .{ .center = v2(-200 + 6 * t, 80), .zoom = 1, .w = gfx.view_w * 0.5, .h = gfx.view_h }
        else
            .{ .center = v2(1300 - 4 * t, 700 + 2 * t), .zoom = 0.75, .w = gfx.view_w * 0.5, .h = gfx.view_h },
    }
}

const Kind = enum { lit_sprite, sprite, mesh, halo, star };

fn z0(i: usize) i32 {
    return @as(i32, @intCast(i % 5)) - 2;
}

/// One item of the world at `pos`, turned by `rot` and scaled.
fn item(sc: *const Scenes, w: *gfx.Canvas, n: *gfx.Canvas, kind: Kind, pos: Vec2, rot: f32, scale: Vec2, z: i32, tint: Color) void {
    w.xf = gfx.Xform.make(pos, rot, scale);
    w.z = z;
    n.z = z;
    switch (kind) {
        .lit_sprite => l2d.drawSprite(w, n, null, .{ .diffuse = &sc.tex_blob, .normal = &sc.tex_dome }, Rect.r(-32, -24, 64, 48), tint, 0),
        .sprite => w.texRect(&sc.tex_blob, Rect.r(-32, -24, 64, 48), false, tint, false),
        .mesh => {
            w.lit = true;
            w.mesh(&sc.tex_ring, .clamp, &sc.ring_verts, &sc.ring_idx);
            w.lit = false;
        },
        .halo => {
            w.blend = .add;
            const c = tint.fade(0.45);
            const o = Color.rgba(tint.r, tint.g, tint.b, 0);
            w.quad(null, false, .{ v2(-60, -60), v2(60, -60), v2(60, 60), v2(-60, 60) }, .{ .{}, .{}, .{}, .{} }, .{ o, c, o, c });
            w.blend = .alpha;
        },
        .star => {
            const pts = [_]Vec2{ v2(0, -30), v2(8, -9), v2(30, -9), v2(12, 5), v2(19, 28), v2(0, 14), v2(-19, 28), v2(-12, 5), v2(-30, -9), v2(-8, -9) };
            w.polygon(&pts, tint, null, 0);
        },
    }
    w.xf = .{};
    n.xf = .{};
}

fn palette(i: usize) Color {
    const cs = [_]Color{ Color.rgb(1, 1, 1), Color.rgb(1, 0.8, 0.7), Color.rgb(0.7, 0.9, 1), Color.rgb(0.9, 1, 0.7), Color.rgb(1, 0.7, 1) };
    return cs[i % cs.len];
}

/// Items around the edge of the view of one camera: some across the edge, some just outside it.
fn edgeItems(sc: *const Scenes, w: *gfx.Canvas, n: *gfx.Canvas, v: View, seed: u32) void {
    var st: u32 = seed;
    const h = v.half();
    for (0..4) |side| {
        for (0..9) |k| {
            const t = rng(&st) * 2 - 1;
            const d = rng(&st) * 90 - 40;
            const pos = switch (side) {
                0 => v2(v.center.x - h.x - d, v.center.y + t * h.y),
                1 => v2(v.center.x + h.x + d, v.center.y + t * h.y),
                2 => v2(v.center.x + t * h.x, v.center.y - h.y - d),
                else => v2(v.center.x + t * h.x, v.center.y + h.y + d),
            };
            const kind: Kind = @fromBackingInt(@intCast(k % 5));
            const s = 0.5 + rng(&st) * 1.3;
            sc.item(w, n, kind, pos, rng(&st) * m.TAU, v2(s, s * (0.7 + rng(&st) * 0.6)), z0(k), palette(k));
        }
    }
}

const field_half = v2(3200, 2000);

fn field(sc: *const Scenes, w: *gfx.Canvas, n: *gfx.Canvas, count: u32, seed: u32) void {
    var st: u32 = seed;
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const pos = v2((rng(&st) * 2 - 1) * field_half.x, (rng(&st) * 2 - 1) * field_half.y);
        const kind: Kind = @fromBackingInt(@intCast(i % 5));
        const s = 0.4 + rng(&st) * 1.4;
        sc.item(w, n, kind, pos, rng(&st) * m.TAU, v2(s, s * (0.7 + rng(&st) * 0.6)), z0(i), palette(i));
    }
}

fn lightsFor(v: View, seed: u32) void {
    var st: u32 = seed;
    const h = v.half();
    // Two lights in the view.
    for (0..2) |_| {
        const p = v2(v.center.x + (rng(&st) * 2 - 1) * h.x * 0.7, v.center.y + (rng(&st) * 2 - 1) * h.y * 0.7);
        gfx.lights.append(alloc, .{ .pos = p, .color = Color.rgb(1, 0.9, 0.7), .intensity = 1.4, .radius = 380, .shadow = 1, .size = 6 }) catch {};
    }
    // Lights outside the view whose range reaches in, each with a wall between it and the view that
    // is outside as well: its shadow falls into the view.
    for (0..6) |k| {
        const side = k % 4;
        const along = rng(&st) * 2 - 1;
        const away = 60 + rng(&st) * 180;
        const out = switch (side) {
            0 => v2(-1, 0),
            1 => v2(1, 0),
            2 => v2(0, -1),
            else => v2(0, 1),
        };
        const edge = v2(v.center.x + out.x * h.x + (if (out.x == 0) along * h.x else 0), v.center.y + out.y * h.y + (if (out.y == 0) along * h.y else 0));
        const lp = edge.add(out.scale(away));
        gfx.lights.append(alloc, .{ .pos = lp, .color = palette(k + 1), .intensity = 1.6, .radius = 520, .shadow = 1, .size = 8 }) catch {};
        const wall_c = edge.add(out.scale(away * 0.5));
        const along_v = v2(-out.y, out.x);
        const a = wall_c.add(along_v.scale(70));
        const b = wall_c.sub(along_v.scale(70));
        const th_v = out.scale(10);
        const poly = [_]Vec2{ a, b, b.add(th_v), a.add(th_v) };
        l2d.addOccluder(&poly, true, 1);
    }
    // A wall in the view.
    const c = v.center;
    const poly = [_]Vec2{ c.add(v2(-60, -20)), c.add(v2(80, -20)), c.add(v2(80, -10)), c.add(v2(-60, -10)) };
    l2d.addOccluder(&poly, true, 1);
}

/// Parallax plates in screen space: four depths, each moving by its factor of the camera.
fn background(sc: *const Scenes, bg: *gfx.Canvas, v: View) void {
    bg.rect(Rect.r(0, 0, v.w, v.h), Color.hex("30405f"));
    const factors = [4]f32{ 0.1, 0.3, 0.6, 0.9 };
    for (factors, 0..) |f, li| {
        const pitch: f32 = 420 + 90 * @as(f32, @floatFromInt(li));
        const span = pitch * 9;
        const ly: f32 = 60 + 150 * @as(f32, @floatFromInt(li));
        for (0..9) |i| {
            const x = @mod(@as(f32, @floatFromInt(i)) * pitch - v.center.x * f, span) - pitch;
            const k = @as(f32, @floatFromInt(li)) * 0.18;
            const tint = Color.rgb(0.35 + k, 0.4 + k, 0.55 + k * 0.5);
            bg.xf = gfx.Xform.make(v2(x + 200, ly + 100 + 30 * @sin(@as(f32, @floatFromInt(i)) * 1.7)), 0.15 * @as(f32, @floatFromInt(i % 3)) - 0.15, v2(1, 1));
            bg.texRect(&sc.tex_ring, Rect.r(-200, -100, 400, 200), false, tint, false);
            bg.xf = .{};
        }
    }
}

fn hud(h: *gfx.Canvas, v: View) void {
    h.rect(Rect.r(16, 16, 120, 28), Color.hex("e8c547"));
    h.rect(Rect.r(v.w - 60, v.h - 10, 200, 40), Color.hex("6ad1b3"));
    h.rect(Rect.r(v.w + 50, 0, 100, 100), Color.hex("ff4f4f"));
    h.rect(Rect.r(-300, 200, 200, 60), Color.hex("ff4fff"));
    h.circle(v2(v.w - 30, 40), 18, Color.hex("ffffff"));
}

/// Records the frame of `frame` (the frames of two runs of a scene are the same).
pub fn record(sc: *const Scenes, frame: u32) void {
    const n_out = outputs(sc.current);
    var rects: [2]Rect = undefined;
    if (sc.current == .left) {
        rects[0] = Rect.r(0, 0, 0.5, 1);
    } else if (sc.current == .right) {
        rects[0] = Rect.r(0.5, 0, 0.5, 1);
    } else if (n_out == 1) {
        rects[0] = Rect.r(0, 0, 1, 1);
    } else {
        rects = .{ Rect.r(0, 0, 0.5, 1), Rect.r(0.5, 0, 0.5, 1) };
    }
    gfx.setOutputs(rects[0..n_out]);
    const w = gfx.layer("world");
    const n = gfx.layer("normals");
    // A translucent lit floor under everything: the lights show on it as pools and shadows.
    w.lit = true;
    w.z = -10;
    w.rect(Rect.r(-5000, -3000, 10000, 6000), Color.rgba(0.55, 0.55, 0.55, 0.6));
    w.lit = false;
    if (sc.current != .bench) {
        for (0..outputs(family(sc.current))) |so| lightsFor(viewOf(.split, so, frame), 99 + @as(u32, @intCast(so)) * 13);
    }
    for (0..n_out) |o| {
        const v = viewOf(sc.current, o, frame);
        gfx.setOutputView(@intCast(o), .{ .center = v.center, .zoom = v.zoom });
        const so: u32 = @intCast(sourceOutput(sc.current, o));
        sc.background(gfx.layerFor("bg", @intCast(o)), v);
        hud(gfx.layerFor("hud", @intCast(o)), v);
        if (sc.current != .bench) {
            sc.edgeItems(w, n, v, 4242 + so * 77);
        }
    }
    if (sc.current == .bench) {
        sc.field(w, n, sc.bench_sprites, 2024);
        lightsFor(viewOf(sc.current, 0, frame), 5);
        var st: u32 = 31;
        for (0..sc.bench_lights) |_| {
            const p = v2((rng(&st) * 2 - 1) * field_half.x, (rng(&st) * 2 - 1) * field_half.y);
            gfx.lights.append(alloc, .{ .pos = p, .color = Color.white, .intensity = 0.8, .radius = 300, .shadow = 0 }) catch {};
        }
    } else {
        sc.field(w, n, 1500, 2024);
    }
}
