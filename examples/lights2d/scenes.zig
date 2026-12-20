//! The scenes of the lights2d example: a gray floor, lights, occluders and sprites, each one a
//! situation `check.zig` measures. World units are logical pixels; the camera looks at the origin.
//! Everything stays within +-600 x +-340 so it shows at any window size of 16:9 or wider.
const std = @import("std");
const e = @import("enginex");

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

// ---- falloff: one point light, no shadows
pub const falloff_light = v2(0, 0);
pub const falloff_range: f32 = 300;
pub const falloff_energy: f32 = 1;

// ---- shadow and soft shadows: a wall under the light's x, receivers on a line far below
pub const shadow_light = v2(0, -200);
pub const shadow_range: f32 = 1000;
pub const shadow_energy: f32 = 1;
/// The wall: x from 0 to 300, y from -100 (the side facing the light) to -90.
pub const wall_poly = [_]Vec2{ v2(0, -100), v2(300, -100), v2(300, -90), v2(0, -90) };
/// The line the penumbra is measured on.
pub const shadow_line_y: f32 = 100;
pub const soft_small_size: f32 = 4;
pub const soft_big_size: f32 = 16;

// ---- directional: a block, the light shines straight down
pub const dir_energy: f32 = 0.8;
pub const block_poly = [_]Vec2{ v2(0, -150), v2(200, -150), v2(200, -100), v2(0, -100) };
pub const dir_line_y: f32 = 150;
pub const dir_small_size: f32 = 1;
pub const dir_big_size: f32 = 4;

// ---- normal map: a dome and a flat sprite
pub const dome_center = v2(120, 0);
pub const dome_radius: f32 = 100;
pub const flat_center = v2(-250, 0);
pub const normal_light = v2(300, -60);
pub const normal_height: f32 = 150;
pub const normal_range: f32 = 800;
pub const normal_energy: f32 = 1;
pub const sprite_gray: f32 = 0.6;

// ---- masks: sprites A and B, lights red and green
pub const mask_a = v2(-220, 20);
pub const mask_b = v2(220, 20);
pub const mask_c = v2(0, 200);
pub const mask_light_a = v2(-220, -150);
pub const mask_light_b = v2(220, -150);
pub const mask_range: f32 = 600;

pub const tex_size = 64;

var world: ecs.World = undefined;
var ents: [64]ecs.Entity = undefined;
var n_ents: usize = 0;
var dome_diffuse: gfx.Texture = undefined;
var dome_normal: gfx.Texture = undefined;
var square: gfx.Texture = undefined;
pub var current: Scene = .falloff;
/// Entities the scene moves: the light and the wall of the series.
var mover_light: ecs.Entity = undefined;
var mover_wall: ecs.Entity = undefined;

pub fn init() !void {
    world = try ecs.World.init(e.fileio.alloc, .{ .threads = 0 });
    var diffuse: [tex_size * tex_size * 4]u8 = undefined;
    var normal: [tex_size * tex_size * 4]u8 = undefined;
    var sq: [tex_size * tex_size * 4]u8 = undefined;
    for (0..tex_size) |y| for (0..tex_size) |x| {
        const o = (y * tex_size + x) * 4;
        const dx = (@as(f32, @floatFromInt(x)) + 0.5) / tex_size * 2 - 1;
        const dy = (@as(f32, @floatFromInt(y)) + 0.5) / tex_size * 2 - 1;
        const r2 = dx * dx + dy * dy;
        const inside = r2 < 1;
        const g: u8 = @intFromFloat(sprite_gray * 255);
        diffuse[o..][0..4].* = .{ g, g, g, if (inside) 255 else 0 };
        sq[o..][0..4].* = .{ g, g, g, 255 };
        if (inside) {
            const nz = @sqrt(1 - r2);
            normal[o..][0..4].* = .{ enc(dx), enc(-dy), enc(nz), 255 };
        } else normal[o..][0..4].* = .{ 128, 128, 255, 0 };
    };
    dome_diffuse = gfx.textureFromPixels(tex_size, tex_size, &diffuse, .RGBA8);
    dome_normal = gfx.textureFromPixels(tex_size, tex_size, &normal, .RGBA8);
    square = gfx.textureFromPixels(tex_size, tex_size, &sq, .RGBA8);
}

fn enc(v: f32) u8 {
    return @intFromFloat(@round((v * 0.5 + 0.5) * 255));
}

fn spawnAt(pos: Vec2, comp: anytype) ecs.Entity {
    const ent = world.spawn(.{ tr.Transform2D{ .pos = pos }, tr.GlobalTransform2D{ .pos = pos }, comp });
    ents[n_ents] = ent;
    n_ents += 1;
    return ent;
}

fn spawnLight(pos: Vec2, l: l2d.PointLight2D) ecs.Entity {
    return spawnAt(pos, l);
}

fn spawnOccluder(pos: Vec2, poly: []const Vec2) ecs.Entity {
    return spawnAt(pos, l2d.LightOccluder2D{ .polygon = poly });
}

fn spawnDirectional(rot: f32, l: l2d.DirectionalLight2D) ecs.Entity {
    const ent = world.spawn(.{ tr.Transform2D{ .rot = rot }, tr.GlobalTransform2D{ .rot = rot }, l });
    ents[n_ents] = ent;
    n_ents += 1;
    return ent;
}

pub fn setAmbient(a: f32) void {
    gfx.setUniform("final.modulate", Color.rgba(a, a, a, 1)) catch {};
}

/// Empties the world and builds `s`. Call it between frames.
pub fn setup(s: Scene, opts: Opts) void {
    for (ents[0..n_ents]) |ent| world.destroy(ent);
    n_ents = 0;
    current = s;
    setAmbient(ambient);
    switch (s) {
        .falloff => _ = spawnLight(falloff_light, .{ .range = falloff_range, .energy = falloff_energy }),
        .shadow => {
            _ = spawnLight(shadow_light, .{ .range = shadow_range, .shadow_enabled = true, .shadow_filter = .pcf13 });
            _ = spawnOccluder(.{}, &wall_poly);
        },
        .soft_small, .soft_big => {
            const size = if (s == .soft_small) soft_small_size else soft_big_size;
            _ = spawnLight(shadow_light, .{ .range = shadow_range, .shadow_enabled = true, .size = size });
            _ = spawnOccluder(.{}, &wall_poly);
        },
        .dir_small, .dir_big => {
            const size = if (s == .dir_small) dir_small_size else dir_big_size;
            _ = spawnDirectional(0, .{ .energy = dir_energy, .shadow_enabled = true, .size = size });
            _ = spawnOccluder(.{}, &block_poly);
        },
        .normal => _ = spawnLight(normal_light, .{ .range = normal_range, .energy = normal_energy, .height = normal_height }),
        .masks => {
            _ = spawnLight(mask_light_a, .{ .color = Color.rgb(1, 0, 0), .range = mask_range, .cull_mask = 1 });
            _ = spawnLight(mask_light_b, .{ .color = Color.rgb(0, 1, 0), .range = mask_range, .cull_mask = 2 });
        },
        .series => {
            mover_light = spawnLight(.{ .x = -150, .y = -200 }, .{ .range = shadow_range, .shadow_enabled = true, .size = 10, .color = Color.rgb(1, 0.95, 0.8) });
            _ = spawnLight(.{ .x = 260, .y = 120 }, .{ .range = 360, .shadow_enabled = true, .size = 6, .color = Color.rgb(0.4, 0.6, 1) });
            mover_wall = spawnOccluder(.{ .x = -60, .y = -60 }, &wall_poly);
            _ = spawnOccluder(.{ .x = 160, .y = 40 }, &block_poly);
        },
        .bench => bench = opts,
    }
}

pub const Opts = struct { lights: u32 = 8, occluders: u32 = 200 };
var bench: Opts = .{};

/// Moves what the series moves, by frame number.
pub fn animate(frame: u32) void {
    if (current != .series) return;
    const t: f32 = @floatFromInt(frame);
    world.get(tr.GlobalTransform2D, mover_light).?.pos = v2(-150 + 1.5 * t, -200 + 10 * @sin(t * 0.1));
    world.get(tr.GlobalTransform2D, mover_wall).?.pos = v2(-120 + 1 * t, -60 + 10 * @sin(t * 0.08));
}

fn rng(state: *u32) f32 {
    state.* = state.* *% 1664525 +% 1013904223;
    return @as(f32, @floatFromInt(state.* >> 8)) / 16777216.0;
}

/// Records the frame: floor, sprites and the lights and occluders of the scene.
pub fn record(alpha: f32, frame: u32) void {
    gfx.setView(v2(0, 0), 1);
    const w = gfx.layer("world");
    const n = gfx.layer("normals");
    w.lit = true;
    w.light_mask = 0;
    w.rect(Rect.r(-700, -400, 1400, 800), Color.rgb(floor_gray, floor_gray, floor_gray));
    switch (current) {
        .normal => {
            const r = dome_radius;
            l2d.drawSprite(w, n, .{ .diffuse = &dome_diffuse, .normal = &dome_normal }, Rect.r(dome_center.x - r, dome_center.y - r, 2 * r, 2 * r), .white, 0);
            l2d.drawSprite(w, n, .{ .diffuse = &dome_diffuse }, Rect.r(flat_center.x - r, flat_center.y - r, 2 * r, 2 * r), .white, 0);
        },
        .masks => {
            const sz: f32 = 80;
            l2d.drawSprite(w, n, .{ .diffuse = &square }, Rect.r(mask_a.x - sz / 2, mask_a.y - sz / 2, sz, sz), .white, 1);
            l2d.drawSprite(w, n, .{ .diffuse = &square }, Rect.r(mask_b.x - sz / 2, mask_b.y - sz / 2, sz, sz), .white, 2);
            l2d.drawSprite(w, n, .{ .diffuse = &square }, Rect.r(mask_c.x - sz / 2, mask_c.y - sz / 2, sz, sz), .white, 0);
        },
        else => {},
    }
    w.lit = false;
    if (current == .bench) {
        recordBench(frame);
    } else {
        l2d.gather(&world, alpha);
    }
}

fn recordBench(frame: u32) void {
    const t: f32 = @floatFromInt(frame);
    var st: u32 = 12345;
    var i: u32 = 0;
    while (i < bench.occluders) : (i += 1) {
        const x = rng(&st) * 1200 - 600;
        const y = rng(&st) * 660 - 330;
        const pts = [_]Vec2{ v2(x, y), v2(x + 28, y), v2(x + 28, y + 28), v2(x, y + 28) };
        l2d.addOccluder(&pts, true, 1);
    }
    st = 777;
    i = 0;
    while (i < bench.lights) : (i += 1) {
        const x = rng(&st) * 1000 - 500;
        const y = rng(&st) * 560 - 280;
        const ph = rng(&st) * 6.28;
        gfx.lights.append(e.fileio.alloc, .{
            .pos = v2(x + 40 * @cos(t * 0.03 + ph), y + 40 * @sin(t * 0.03 + ph)),
            .color = .white,
            .energy = 0.8,
            .radius = 220,
            .shadow = 1,
            .size = 8,
        }) catch {};
    }
}

pub fn lightCount() usize {
    return gfx.lights.items.len;
}

pub fn deinit() void {
    world.deinit();
}
