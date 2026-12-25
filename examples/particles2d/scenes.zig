//! The scenes of the particles2d example: bursts, a sprite sheet, blending and draw order, off-screen emitters, a
//! fountain, lights, a showcase and a fill bench, each one a situation `check.zig` measures. World units are logical
//! pixels; the camera looks at the origin and everything stays within +-600 x +-340 (unless a scene says so).
const std = @import("std");
const e = @import("enginex");

const gfx = e.gfx;
const p2d = e.particles2d;
const ecs = e.ecs;
const tr = e.transform;
const m = e.math;
const m3 = e.math3d;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const alloc = e.fileio.alloc;

pub const Emitter = p2d.GpuParticles2D;
pub const Scene = enum { burst, sheet, blend, cull, fountain, lit, demo, bench };

const Scenes = @This();

gpa: std.mem.Allocator,
/// The tick the world is stepped with, as the app gives it.
tick_dt: f32,
world: ecs.World,
ents: std.ArrayList(ecs.Entity),
current: Scene,
bench_amount: u32,
bench_additive: bool,

fn v3(x: f32, y: f32) m3.Vec3 {
    return .{ .x = x, .y = y, .z = 0 };
}

// ---- burst: 64 white squares thrown in every direction, all at once, one cycle
pub const burst_pos = v2(0, 0);
pub const burst_steps = 60;
pub const burst_gone_steps = 150;
pub const burst_size: f32 = 6;

pub fn burstEmitter() Emitter {
    return .{
        .amount = 64,
        .lifetime = 2,
        .one_shot = true,
        .explosiveness = 1,
        .seed = 7,
        .square = true,
        .size = v2(burst_size, burst_size),
        .process = .{ .spread_deg = 180, .initial_velocity_min = 40, .initial_velocity_max = 160, .gravity = v3(0, 60) },
    };
}

// ---- sheet: six squares that play a 4 x 2 sheet of flat colours over two seconds, each from its own frame
pub const sheet_steps = [4]u32{ 15, 45, 75, 105 };
pub const sheet_size: f32 = 48;
pub const sheet_cols = 4;
pub const sheet_rows = 2;
/// Colours of the frames, in the order the sheet plays.
pub const sheet_colors = [8][3]u8{
    .{ 255, 0, 0 },   .{ 0, 255, 0 },   .{ 0, 0, 255 },     .{ 255, 255, 0 },
    .{ 0, 255, 255 }, .{ 255, 0, 255 }, .{ 255, 255, 255 }, .{ 255, 128, 0 },
};
pub const sheet_art = "particles2d/sheet.png";
const frame_px = 16;

pub fn sheetEmitter() Emitter {
    return .{
        .amount = 10,
        .lifetime = 2,
        .one_shot = true,
        .explosiveness = 1,
        .seed = 21,
        .size = v2(sheet_size, sheet_size),
        .texture = sheet_art,
        .h_frames = sheet_cols,
        .v_frames = sheet_rows,
        .anim_speed = 1,
        .anim_offset = 1,
        .process = .{ .emission_shape = .box, .emission_extents = v3(540, 290), .gravity = v3(0, 0) },
    };
}

// ---- blend: alpha and additive over a blue floor, a rect drawn between two emitters by z
pub const floor_color = Color.rgb(0, 0, 0.4);
pub const blend_size: f32 = 80;
pub const blend_alpha_pos = v2(-300, 0);
pub const blend_add_pos = v2(0, 0);
pub const blend_top_pos = v2(-250, 0);
pub const blend_top_size: f32 = 40;
/// The rect that covers the right half of the alpha emitter (z 5, between the emitters' z 0 and 10).
pub const blend_rect = Rect.r(-300, -40, 40, 80);
pub const particle_color = Color.rgba(1, 0, 0, 0.5);

fn holdEmitter(size: f32, col: Color, blend: Emitter.Blend, z: i32) Emitter {
    return .{
        .amount = 1,
        .lifetime = 600,
        .square = true,
        .size = v2(size, size),
        .blend = blend,
        .z = z,
        .process = .{ .gravity = v3(0, 0), .color_ramp = .{ col, col, col, col } },
    };
}

// ---- cull: a burst in view and the same burst 6000 units to the right
pub const cull_far = v2(6000, 0);

// ---- fountain: the series that must not flicker when the emitter starts, moves and stops
pub const fountain_pos = v2(0, 250);

pub fn fountainEmitter() Emitter {
    return .{
        .amount = 800,
        .lifetime = 2,
        .seed = 3,
        .size = v2(24, 24),
        .edge_softness = 1,
        .emitting = false,
        .process = .{
            .emission_shape = .box,
            .emission_extents = v3(230, 6),
            .direction = v3(0, -1),
            .spread_deg = 12,
            .initial_velocity_min = 330,
            .initial_velocity_max = 380,
            .gravity = v3(0, 380),
            .color_ramp = .{ Color.rgba(1, 1, 1, 0.25), Color.rgba(0.9, 0.9, 1, 0.25), Color.rgba(0.7, 0.7, 1, 0.18), Color.rgba(0.5, 0.5, 1, 0) },
        },
    };
}

// ---- lit: two squares, one lit by a point light and one not
pub const lit_ambient: f32 = 0.25;
pub const lit_light = v2(-100, -60);
pub const lit_pos = v2(-100, 60);
pub const unlit_pos = v2(300, 60);
pub const lit_size: f32 = 80;

fn gray() Color {
    return Color.rgb(1, 1, 1);
}

pub fn litEmitter(lit: bool) Emitter {
    var p = holdEmitter(lit_size, gray(), .alpha, 0);
    p.lit = lit;
    return p;
}

// ---- the world

pub fn create(o: struct { gpa: std.mem.Allocator, bench_amount: u32 = 10_000, bench_additive: bool = false }) !*Scenes {
    const sc = try o.gpa.create(Scenes);
    errdefer o.gpa.destroy(sc);
    sc.* = .{
        .gpa = o.gpa,
        .tick_dt = 1.0 / 60.0,
        .world = try ecs.World.init(alloc, .{ .threads = 0 }),
        .ents = .empty,
        .current = .burst,
        .bench_amount = o.bench_amount,
        .bench_additive = o.bench_additive,
    };
    p2d.install(&sc.world);
    makeSheet();
    return sc;
}

pub fn deinit(sc: *Scenes) void {
    sc.world.deinit();
    sc.gpa.destroy(sc);
}

fn makeSheet() void {
    const w = frame_px * sheet_cols;
    const h = frame_px * sheet_rows;
    const px = alloc.alloc(u8, w * h * 4) catch @panic("oom");
    for (0..h) |y| for (0..w) |x| {
        const f = (y / frame_px) * sheet_cols + x / frame_px;
        const c = sheet_colors[f];
        px[(y * w + x) * 4 ..][0..4].* = .{ c[0], c[1], c[2], 255 };
    };
    gfx.registerTexture(sheet_art, gfx.textureFromPixels(w, h, px, .RGBA8));
    alloc.free(px);
}

pub fn tick(sc: *Scenes, dt: f32) void {
    sc.tick_dt = dt;
    sc.world.update(dt);
}

pub fn spawn(sc: *Scenes, pos: Vec2, emitter: Emitter) ecs.Entity {
    const ent = sc.world.spawn(.{
        tr.Transform2D{ .pos = pos },
        tr.GlobalTransform2D{ .pos = pos },
        emitter,
    });
    sc.ents.append(alloc, ent) catch @panic("oom");
    return ent;
}

pub fn moveTo(sc: *Scenes, ent: ecs.Entity, pos: Vec2) void {
    sc.world.get(tr.Transform2D, ent).?.pos = pos;
    sc.world.get(tr.GlobalTransform2D, ent).?.pos = pos;
}

pub fn comp(sc: *Scenes, ent: ecs.Entity) *Emitter {
    return sc.world.get(Emitter, ent).?;
}

fn setAmbient(a: f32) void {
    gfx.setUniform("final.modulate", Color.rgba(a, a, a, 1)) catch {};
}

/// The emitters of the current scene, in the order they were made.
pub fn emitters(sc: *const Scenes) []const ecs.Entity {
    return sc.ents.items;
}

/// Empties the world and builds `s`. Call it between frames.
pub fn setup(sc: *Scenes, s: Scene) void {
    for (sc.ents.items) |ent| sc.world.destroy(ent);
    sc.ents.clearRetainingCapacity();
    sc.current = s;
    setAmbient(if (s == .lit) lit_ambient else 1);
    switch (s) {
        .burst => _ = sc.spawn(burst_pos, burstEmitter()),
        .sheet => _ = sc.spawn(v2(0, 0), sheetEmitter()),
        .blend => {
            _ = sc.spawn(blend_alpha_pos, holdEmitter(blend_size, particle_color, .alpha, 0));
            _ = sc.spawn(blend_add_pos, holdEmitter(blend_size, particle_color, .additive, 0));
            _ = sc.spawn(blend_top_pos, holdEmitter(blend_top_size, Color.rgba(1, 1, 1, 0.5), .alpha, 10));
        },
        .cull => {
            _ = sc.spawn(burst_pos, burstEmitter());
            _ = sc.spawn(cull_far, burstEmitter());
        },
        .fountain => _ = sc.spawn(fountain_pos, fountainEmitter()),
        .lit => {
            _ = sc.spawn(lit_pos, litEmitter(true));
            _ = sc.spawn(unlit_pos, litEmitter(false));
        },
        .demo => sc.spawnDemo(),
        .bench => sc.spawnBench(),
    }
}

fn ramp(a: Color, b: Color, c: Color, d: Color) [4]Color {
    return .{ a, b, c, d };
}

fn spawnDemo(sc: *Scenes) void {
    // A fire, its smoke and its sparks.
    _ = sc.spawn(v2(-380, 200), .{
        .amount = 160,
        .lifetime = 1.3,
        .seed = 1,
        .blend = .additive,
        .size = v2(34, 34),
        .edge_softness = 1,
        .energy = 0.9,
        .z = 2,
        .process = .{
            .emission_shape = .box,
            .emission_extents = v3(26, 4),
            .direction = v3(0, -1),
            .spread_deg = 14,
            .initial_velocity_min = 60,
            .initial_velocity_max = 120,
            .gravity = v3(0, -70),
            .turbulence_strength = 30,
            .turbulence_scale = 0.02,
            .scale_curve = .{ 0.6, 1, 0.8, 0.1 },
            .color_ramp = ramp(Color.rgba(1, 0.85, 0.4, 0.45), Color.rgba(1, 0.5, 0.1, 0.4), Color.rgba(0.8, 0.2, 0.05, 0.25), Color.rgba(0.3, 0.05, 0.02, 0)),
        },
    });
    _ = sc.spawn(v2(-380, 120), .{
        .amount = 90,
        .lifetime = 4,
        .seed = 2,
        .size = v2(60, 60),
        .edge_softness = 1,
        .z = 1,
        .process = .{
            .emission_shape = .box,
            .emission_extents = v3(14, 3),
            .direction = v3(0, -1),
            .spread_deg = 10,
            .initial_velocity_min = 30,
            .initial_velocity_max = 50,
            .gravity = v3(0, -12),
            .angle_max_deg = 360,
            .angular_velocity_min_deg = -25,
            .angular_velocity_max_deg = 25,
            .turbulence_strength = 20,
            .turbulence_scale = 0.012,
            .scale_curve = .{ 0.5, 1.1, 1.8, 2.5 },
            .color_ramp = ramp(Color.rgba(0.55, 0.55, 0.6, 0), Color.rgba(0.5, 0.5, 0.55, 0.45), Color.rgba(0.4, 0.4, 0.45, 0.25), Color.rgba(0.3, 0.3, 0.35, 0)),
        },
    });
    _ = sc.spawn(v2(-380, 200), .{
        .amount = 50,
        .lifetime = 1.2,
        .seed = 3,
        .blend = .additive,
        .size = v2(18, 2),
        .align_to_velocity = true,
        .energy = 2,
        .z = 3,
        .process = .{
            .emission_shape = .box,
            .emission_extents = v3(16, 2),
            .direction = v3(0, -1),
            .spread_deg = 38,
            .initial_velocity_min = 140,
            .initial_velocity_max = 260,
            .gravity = v3(0, 320),
            .color_ramp = ramp(Color.rgba(1, 0.95, 0.7, 1), Color.rgba(1, 0.7, 0.2, 1), Color.rgba(1, 0.4, 0.1, 0.6), Color.rgba(0.8, 0.2, 0.05, 0)),
        },
    });
    // A portal: a ring of light that swirls.
    _ = sc.spawn(v2(220, 0), .{
        .amount = 600,
        .lifetime = 1.8,
        .seed = 4,
        .blend = .additive,
        .size = v2(12, 12),
        .edge_softness = 1,
        .energy = 1.6,
        .process = .{
            .emission_shape = .ring,
            .emission_extents = v3(110, 0),
            .ring_inner_radius = 100,
            .spread_deg = 180,
            .initial_velocity_min = 0,
            .initial_velocity_max = 6,
            .gravity = v3(0, 0),
            .radial_accel_min = -25,
            .radial_accel_max = -10,
            .tangential_accel_min = 45,
            .tangential_accel_max = 70,
            .damping_min = 0.4,
            .damping_max = 0.8,
            .scale_curve = .{ 0.3, 1, 0.9, 0.2 },
            .color_ramp = ramp(Color.rgba(0.3, 0.9, 1, 0), Color.rgba(0.35, 0.8, 1, 0.9), Color.rgba(0.6, 0.4, 1, 0.7), Color.rgba(0.7, 0.2, 1, 0)),
        },
    });
    // Confetti out of the sheet.
    _ = sc.spawn(v2(430, -330), .{
        .amount = 60,
        .lifetime = 4,
        .seed = 5,
        .size = v2(14, 14),
        .texture = sheet_art,
        .h_frames = sheet_cols,
        .v_frames = sheet_rows,
        .anim_speed = 6,
        .anim_offset = 1,
        .process = .{
            .direction = v3(-0.4, 1),
            .spread_deg = 50,
            .initial_velocity_min = 40,
            .initial_velocity_max = 110,
            .gravity = v3(0, 45),
            .damping_min = 0.3,
            .damping_max = 0.6,
            .angle_max_deg = 360,
            .angular_velocity_min_deg = -180,
            .angular_velocity_max_deg = 180,
            .color_ramp = ramp(Color.rgba(1, 1, 1, 1), Color.rgba(1, 1, 1, 1), Color.rgba(1, 1, 1, 1), Color.rgba(1, 1, 1, 0)),
        },
    });
}

fn spawnBench(sc: *Scenes) void {
    _ = sc.spawn(v2(0, 0), .{
        .amount = sc.bench_amount,
        .lifetime = 4,
        .seed = 9,
        .blend = if (sc.bench_additive) .additive else .alpha,
        .size = v2(8, 8),
        .process = .{
            .emission_shape = .box,
            .emission_extents = v3(620, 340),
            .spread_deg = 180,
            .initial_velocity_min = 4,
            .initial_velocity_max = 20,
            .gravity = v3(0, 10),
            .color_ramp = ramp(Color.rgba(1, 0.8, 0.4, 0), Color.rgba(1, 0.8, 0.4, 0.5), Color.rgba(0.6, 0.8, 1, 0.5), Color.rgba(0.6, 0.8, 1, 0)),
        },
    });
}

/// Records the frame.
pub fn record(sc: *const Scenes, eye: Vec2) void {
    gfx.setView(eye, 1);
    const w = gfx.layer("world");
    w.lit = sc.current == .lit;
    w.light_layers = 0;
    w.z = -100;
    w.rect(Rect.r(eye.x - 1000, eye.y - 600, 2000, 1200), switch (sc.current) {
        .blend => floor_color,
        .demo => Color.rgb(0.035, 0.04, 0.07),
        else => Color.rgb(0, 0, 0),
    });
    if (sc.current == .blend) {
        w.z = 5;
        w.rect(blend_rect, Color.rgb(0, 1, 0));
    }
    w.z = 0;
    w.lit = false;
    if (sc.current == .lit) {
        gfx.lights.append(alloc, .{
            .pos = lit_light,
            .color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
            .intensity = 1.2,
            .radius = 700,
            .kind = .point,
            .height = 100,
        }) catch {};
    }
}
