//! The scenes of the lights2d example: a gray floor, lights, occluders and sprites, each one a
//! situation `check.zig` measures. World units are logical pixels; the camera looks at the origin.
//! Everything stays within +-600 x +-340 so it shows at any window size of 16:9 or wider.
const e = @import("enginex");
const std = @import("std");

const gfx = e.gfx;
const l2d = e.lights2d;
const ecs = e.ecs;
const tr = e.transform;
const m = e.math;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;

pub const Scene = enum { falloff, shadow, soft_small, soft_big, dir_small, dir_big, normal, masks, series, bench };

/// Colour of the floor and what the composite adds everywhere: the output is `floor * (ambient + light)`.
pub const floor_gray: f32 = 0.5;
pub const ambient: f32 = 0.2;

pub const falloff_light = v2(0, 0);
pub const falloff_range: f32 = 300;
pub const falloff_energy: f32 = 1;

pub const shadow_light = v2(0, -200);
pub const shadow_range: f32 = 1000;
pub const shadow_energy: f32 = 1;
pub const wall_poly = [_]Vec2{ v2(0, -100), v2(300, -100), v2(300, -90), v2(0, -90) };
pub const shadow_line_y: f32 = 100;
pub const soft_small_size: f32 = 4;
pub const soft_big_size: f32 = 16;

pub const dir_energy: f32 = 0.8;
pub const block_poly = [_]Vec2{ v2(0, -150), v2(200, -150), v2(200, -100), v2(0, -100) };
pub const dir_line_y: f32 = 150;
pub const dir_small_size: f32 = 1;
pub const dir_big_size: f32 = 4;

pub const dome_center = v2(120, 0);
pub const dome_radius: f32 = 100;
pub const flat_center = v2(-250, 0);
pub const normal_light = v2(300, -60);
pub const normal_height: f32 = 150;
pub const normal_range: f32 = 800;
pub const normal_energy: f32 = 1;
pub const sprite_gray: f32 = 0.6;

pub const mask_a = v2(-220, 20);
pub const mask_b = v2(220, 20);
pub const mask_c = v2(0, 200);
pub const mask_light_a = v2(-220, -150);
pub const mask_light_b = v2(220, -150);
pub const mask_range: f32 = 600;

pub const tex_size = 64;

const Scenes = @This();

gpa: std.mem.Allocator,
world: ecs.World,
ents: [64]ecs.Entity,
n_ents: usize,
dome_diffuse: gfx.Texture,
dome_normal: gfx.Texture,
square: gfx.Texture,
current: Scene,
mover_light: ecs.Entity,
mover_wall: ecs.Entity,
bench: Opts,

pub fn create(o: struct { gpa: std.mem.Allocator, link: *ecs.RunLink }) !*Scenes {
    const sc = try o.gpa.create(Scenes);
    errdefer o.gpa.destroy(sc);
    sc.gpa = o.gpa;
    sc.world = try ecs.World.init(.{ .gpa = e.fileio.alloc, .threads = 0, .link = o.link });
    sc.n_ents = 0;
    sc.current = .falloff;
    sc.bench = .{};
    l2d.install(&sc.world);
    var diffuse: [tex_size * tex_size * 4]u8 = undefined;
    var normal: [tex_size * tex_size * 4]u8 = undefined;
    var sq: [tex_size * tex_size * 4]u8 = undefined;
    for (0..tex_size) |y| for (0..tex_size) |x| {
        const at = (y * tex_size + x) * 4;
        const dx = (@as(f32, @floatFromInt(x)) + 0.5) / tex_size * 2 - 1;
        const dy = (@as(f32, @floatFromInt(y)) + 0.5) / tex_size * 2 - 1;
        const r2 = dx * dx + dy * dy;
        const inside = r2 < 1;
        const g: u8 = @intFromFloat(sprite_gray * 255);
        diffuse[at..][0..4].* = .{ g, g, g, if (inside) 255 else 0 };
        sq[at..][0..4].* = .{ g, g, g, 255 };
        if (inside) {
            const nz = @sqrt(1 - r2);
            normal[at..][0..4].* = .{ enc(dx), enc(-dy), enc(nz), 255 };
        } else normal[at..][0..4].* = .{ 128, 128, 255, 0 };
    };
    sc.dome_diffuse = gfx.textureFromPixels(tex_size, tex_size, &diffuse, .RGBA8);
    sc.dome_normal = gfx.textureFromPixels(tex_size, tex_size, &normal, .RGBA8);
    sc.square = gfx.textureFromPixels(tex_size, tex_size, &sq, .RGBA8);
    return sc;
}

fn enc(v: f32) u8 {
    return @intFromFloat(@round((v * 0.5 + 0.5) * 255));
}

fn spawnAt(sc: *Scenes, pos: Vec2, comp: anytype) ecs.Entity {
    const ent = sc.world.spawn(.{ tr.Transform2D{ .pos = pos }, comp });
    sc.ents[sc.n_ents] = ent;
    sc.n_ents += 1;
    return ent;
}

fn spawnLight(sc: *Scenes, pos: Vec2, l: l2d.PointLight2D) ecs.Entity {
    return sc.spawnAt(pos, l);
}

fn spawnOccluder(sc: *Scenes, pos: Vec2, poly: []const Vec2) ecs.Entity {
    return sc.spawnAt(pos, l2d.LightOccluder2D{ .polygon = poly });
}

fn spawnDirectional(sc: *Scenes, rot: f32, l: l2d.DirectionalLight2D) ecs.Entity {
    const ent = sc.world.spawn(.{ tr.Transform2D{ .rot = rot }, l });
    sc.ents[sc.n_ents] = ent;
    sc.n_ents += 1;
    return ent;
}

pub fn setAmbient(gx: *gfx.Gfx, a: f32) void {
    const u = gx.uniform("final.modulate") catch |err| return e.log.warn("final.modulate: {s}\n", .{@errorName(err)});
    gx.setUniform(u, Color.rgba(a, a, a, 1)) catch |err| e.log.warn("final.modulate: {s}\n", .{@errorName(err)});
}

/// Empties the world and builds `s`. Call it between frames.
pub fn setup(sc: *Scenes, gx: *gfx.Gfx, s: Scene, opts: Opts) void {
    for (sc.ents[0..sc.n_ents]) |ent| sc.world.destroy(ent);
    sc.n_ents = 0;
    sc.current = s;
    setAmbient(gx, ambient);
    switch (s) {
        .falloff => _ = sc.spawnLight(falloff_light, .{ .range = falloff_range, .intensity = falloff_energy }),
        .shadow => {
            _ = sc.spawnLight(shadow_light, .{ .range = shadow_range, .cast_shadows = true, .shadow_filter = .soft });
            _ = sc.spawnOccluder(.{}, &wall_poly);
        },
        .soft_small, .soft_big => {
            const size = if (s == .soft_small) soft_small_size else soft_big_size;
            _ = sc.spawnLight(shadow_light, .{ .range = shadow_range, .cast_shadows = true, .size = size });
            _ = sc.spawnOccluder(.{}, &wall_poly);
        },
        .dir_small, .dir_big => {
            const size = if (s == .dir_small) dir_small_size else dir_big_size;
            _ = sc.spawnDirectional(0, .{ .intensity = dir_energy, .cast_shadows = true, .size_deg = size });
            _ = sc.spawnOccluder(.{}, &block_poly);
        },
        .normal => _ = sc.spawnLight(normal_light, .{ .range = normal_range, .intensity = normal_energy, .height = normal_height }),
        .masks => {
            _ = sc.spawnLight(mask_light_a, .{ .color = Color.rgb(1, 0, 0), .range = mask_range, .light_mask = 1 });
            _ = sc.spawnLight(mask_light_b, .{ .color = Color.rgb(0, 1, 0), .range = mask_range, .light_mask = 2 });
        },
        .series => {
            sc.mover_light = sc.spawnLight(.{ .x = -150, .y = -200 }, .{ .range = shadow_range, .cast_shadows = true, .size = 10, .color = Color.rgb(1, 0.95, 0.8) });
            _ = sc.spawnLight(.{ .x = 260, .y = 120 }, .{ .range = 360, .cast_shadows = true, .size = 6, .color = Color.rgb(0.4, 0.6, 1) });
            sc.mover_wall = sc.spawnOccluder(.{ .x = -60, .y = -60 }, &wall_poly);
            _ = sc.spawnOccluder(.{ .x = 160, .y = 40 }, &block_poly);
        },
        .bench => sc.bench = opts,
    }
}

pub const Opts = struct { lights: u32 = 8, occluders: u32 = 200 };

/// Moves what the series moves, by frame number.
pub fn animate(sc: *Scenes, frame: u32) void {
    if (sc.current != .series) return;
    const t: f32 = @floatFromInt(frame);
    sc.world.get(tr.GlobalTransform2D, sc.mover_light).?.pos = v2(-150 + 1.5 * t, -200 + 10 * @sin(t * 0.1));
    sc.world.get(tr.GlobalTransform2D, sc.mover_wall).?.pos = v2(-120 + 1 * t, -60 + 10 * @sin(t * 0.08));
}

fn rng(state: *u32) f32 {
    state.* = state.* *% 1664525 +% 1013904223;
    return @as(f32, @floatFromInt(state.* >> 8)) / 16777216.0;
}

pub fn record(sc: *const Scenes, gx: *gfx.Gfx, frame: u32) void {
    gx.setView(v2(0, 0), 1);
    const w = gx.layer("world");
    const n = gx.layer("normals");
    w.lit = true;
    w.light_layers = 0;
    w.rect(Rect.r(-700, -400, 1400, 800), Color.rgb(floor_gray, floor_gray, floor_gray));
    switch (sc.current) {
        .normal => {
            const r = dome_radius;
            l2d.drawSprite(.{ .world = w, .normals = n, .speculars = null, .tex = .{ .diffuse = &sc.dome_diffuse, .normal = &sc.dome_normal }, .r = Rect.r(dome_center.x - r, dome_center.y - r, 2 * r, 2 * r), .tint = .white, .light_layers = 0 });
            l2d.drawSprite(.{ .world = w, .normals = n, .speculars = null, .tex = .{ .diffuse = &sc.dome_diffuse }, .r = Rect.r(flat_center.x - r, flat_center.y - r, 2 * r, 2 * r), .tint = .white, .light_layers = 0 });
        },
        .masks => {
            const sz: f32 = 80;
            l2d.drawSprite(.{ .world = w, .normals = n, .speculars = null, .tex = .{ .diffuse = &sc.square }, .r = Rect.r(mask_a.x - sz / 2, mask_a.y - sz / 2, sz, sz), .tint = .white, .light_layers = 1 });
            l2d.drawSprite(.{ .world = w, .normals = n, .speculars = null, .tex = .{ .diffuse = &sc.square }, .r = Rect.r(mask_b.x - sz / 2, mask_b.y - sz / 2, sz, sz), .tint = .white, .light_layers = 2 });
            l2d.drawSprite(.{ .world = w, .normals = n, .speculars = null, .tex = .{ .diffuse = &sc.square }, .r = Rect.r(mask_c.x - sz / 2, mask_c.y - sz / 2, sz, sz), .tint = .white, .light_layers = 0 });
        },
        .falloff, .shadow, .soft_small, .soft_big, .dir_small, .dir_big, .series, .bench => {},
    }
    w.lit = false;
    if (sc.current == .bench) sc.recordBench(gx, frame);
}

fn recordBench(sc: *const Scenes, gx: *gfx.Gfx, frame: u32) void {
    const t: f32 = @floatFromInt(frame);
    var st: u32 = 12345;
    var i: u32 = 0;
    while (i < sc.bench.occluders) : (i += 1) {
        const x = rng(&st) * 1200 - 600;
        const y = rng(&st) * 660 - 330;
        const pts = [_]Vec2{ v2(x, y), v2(x + 28, y), v2(x + 28, y + 28), v2(x, y + 28) };
        gx.addOccluder(.{ .points = &pts, .shadow_layers = 1 });
    }
    st = 777;
    i = 0;
    while (i < sc.bench.lights) : (i += 1) {
        const x = rng(&st) * 1000 - 500;
        const y = rng(&st) * 560 - 280;
        const ph = rng(&st) * 6.28;
        gx.lights.append(e.fileio.alloc, .{
            .pos = v2(x + 40 * @cos(t * 0.03 + ph), y + 40 * @sin(t * 0.03 + ph)),
            .color = .white,
            .intensity = 0.8,
            .radius = 220,
            .shadow = 1,
            .size = 8,
        }) catch @panic("oom");
    }
}

pub fn deinit(sc: *Scenes) void {
    sc.world.deinit();
    sc.gpa.destroy(sc);
}
