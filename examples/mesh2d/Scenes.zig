//! The scenes of the mesh2d example: a grid of test images drawn as quads, as meshes of the same
//! rectangle, as trimmed meshes and as `Mesh2D` components, unlit and lit, plus a few of Courier's
//! art files and a stack of layers for the fill bench. World units are logical pixels, the camera
//! looks at the origin and everything stays within +-800 x +-450.
const e = @import("enginex");
const std = @import("std");

const gfx = e.gfx;
const l2d = e.lights2d;
const mesh2d = e.mesh2d;
const ecs = e.ecs;
const tr = e.transform;
const m = e.math;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const v2 = m.v2;
const alloc = e.fileio.alloc;

pub const Scene = enum { quad, rect, trim, comp, lit_quad, lit_rect, lit_trim, lit_comp, real_quad, real_trim, odd_quad, odd_trim, odd_grid, bench, smaa, aa_add };

pub const Mode = enum { quad, rect, trim, comp, grid };

pub const test_w = 128;
pub const test_h = 96;
pub const scales = [3]f32{ 1, 2, 1.5 };
pub const odd_scales = [3]f32{ 1.37, 1.13, 1.71 };
pub const names = [4][]const u8{ "blob", "ring", "islands", "thin" };

pub const Img = struct {
    name: []const u8,
    w: u32,
    h: u32,
    rgba: []u8,
    tex: gfx.Texture,
    normal: gfx.Texture,
    rect: mesh2d.Mesh,
    grid: mesh2d.Mesh,
    trimmed: mesh2d.Mesh,
    art: []const u8,
    art_normal: []const u8,
};

const Scenes = @This();

assets: *e.Assets,
tests: [4]Img,
real: std.ArrayList(Img),
bench_img: ?Img,
world: ecs.World,
comp_ents: std.ArrayList(ecs.Entity),
current: Scene,
bench_layers: u32,
bench_mode: Mode,

pub const real_paths = [_][:0]const u8{
    "examples/courier/assets/art/bg/outpost_mid.png",
    "examples/courier/assets/art/bg/mine_mid.png",
    "examples/courier/assets/art/fg/vines.png",
    "examples/courier/assets/art/fg/stalactites.png",
};

pub const light_pos = v2(0, -120);
pub const ambient: f32 = 0.25;

fn feather(d: f32) u8 {
    return @intFromFloat(std.math.clamp(d / 3 + 0.5, 0, 1) * 255);
}

fn distTo(kind: usize, x: f32, y: f32) f32 {
    const cx = test_w / 2.0;
    const cy = test_h / 2.0;
    switch (kind) {
        0 => {
            const dx = (x - cx) / 56;
            const dy = (y - cy) / 38;
            return (1 - @sqrt(dx * dx + dy * dy)) * 38;
        },
        1 => {
            const r = @sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy));
            return @min(44 - r, r - 18);
        },
        2 => {
            var best: f32 = -1000;
            const cs = [3][3]f32{ .{ 24, 30, 16 }, .{ 70, 60, 14 }, .{ 106, 28, 12 } };
            for (cs) |c| best = @max(best, c[2] - @sqrt((x - c[0]) * (x - c[0]) + (y - c[1]) * (y - c[1])));
            return best;
        },
        else => {
            const ax: f32 = 10;
            const ay: f32 = 10;
            const bx: f32 = 118;
            const by: f32 = 86;
            const abx = bx - ax;
            const aby = by - ay;
            const t = std.math.clamp(((x - ax) * abx + (y - ay) * aby) / (abx * abx + aby * aby), 0, 1);
            const dx = x - (ax + abx * t);
            const dy = y - (ay + aby * t);
            return 1.5 - @sqrt(dx * dx + dy * dy);
        },
    }
}

fn makeTest(assets: *e.Assets, kind: usize) !Img {
    const px = try alloc.alloc(u8, test_w * test_h * 4);
    const npx = try alloc.alloc(u8, test_w * test_h * 4);
    for (0..test_h) |y| {
        for (0..test_w) |x| {
            const o = (y * test_w + x) * 4;
            const fx: f32 = @floatFromInt(x);
            const fy: f32 = @floatFromInt(y);
            const a = feather(distTo(kind, fx + 0.5, fy + 0.5));
            const chk: f32 = if (((x / 6) + (y / 6)) % 2 == 0) 30 else 0;
            px[o..][0..4].* = .{
                @intFromFloat(@min(255, 40 + 190 * fx / test_w + chk)),
                @intFromFloat(@min(255, 60 + 150 * fy / test_h + chk)),
                @intFromFloat(@min(255, 230 - 150 * fx / test_w)),
                a,
            };
            const nx = @cos(fx * 0.11);
            const ny = @sin(fy * 0.13);
            const nz: f32 = 0.9;
            const l = @sqrt(nx * nx + ny * ny + nz * nz);
            npx[o..][0..4].* = .{ enc(nx / l), enc(ny / l), enc(nz / l), a };
        }
    }
    return finish(.{ .assets = assets, .name = names[kind], .w = test_w, .h = test_h, .px = px, .npx = npx });
}

fn gridMesh(w: u32, h: u32, nx: u32, ny: u32) !mesh2d.Mesh {
    const verts = try alloc.alloc(gfx.MeshVertex, (nx + 1) * (ny + 1));
    const idx = try alloc.alloc(u32, nx * ny * 6);
    for (0..ny + 1) |j| for (0..nx + 1) |i| {
        const x: f32 = @as(f32, @floatFromInt(w)) * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(nx));
        const y: f32 = @as(f32, @floatFromInt(h)) * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(ny));
        verts[j * (nx + 1) + i] = .{ .pos = v2(x, y), .uv = v2(x / @as(f32, @floatFromInt(w)), y / @as(f32, @floatFromInt(h))) };
    };
    var k: usize = 0;
    for (0..ny) |j| for (0..nx) |i| {
        const a: u32 = @intCast(j * (nx + 1) + i);
        const b = a + 1;
        const c = a + @as(u32, @intCast(nx)) + 1;
        const d = c + 1;
        idx[k..][0..6].* = .{ a, b, d, a, d, c };
        k += 6;
    };
    return .{ .vertices = verts, .indices = idx };
}

fn enc(v: f32) u8 {
    return @intFromFloat(@round((v * 0.5 + 0.5) * 255));
}

fn finish(o: struct { assets: *e.Assets, name: []const u8, w: u32, h: u32, px: []u8, npx: []u8 }) !Img {
    const name = o.name;
    const w = o.w;
    const h = o.h;
    const px = o.px;
    const npx = o.npx;
    var buf: [128]u8 = undefined;
    const art = try alloc.dupe(u8, try std.mem.print(&buf, "mesh2d/{s}.png", .{name}));
    const art_n = try alloc.dupe(u8, try std.mem.print(&buf, "mesh2d/{s}_n.png", .{name}));
    const img: Img = .{
        .name = name,
        .w = w,
        .h = h,
        .rgba = px,
        .tex = gfx.textureFromPixels(@intCast(w), @intCast(h), px, .RGBA8),
        .normal = gfx.textureFromPixels(@intCast(w), @intCast(h), npx, .RGBA8),
        .rect = try mesh2d.rectMesh(alloc, w, h),
        .grid = try gridMesh(w, h, 8, 6),
        .trimmed = try mesh2d.trim(alloc, px, w, h, .{}),
        .art = art,
        .art_normal = art_n,
    };
    o.assets.registerTexture(art, img.tex);
    o.assets.registerTexture(art_n, img.normal);
    alloc.free(npx);
    return img;
}

fn loadReal(assets: *e.Assets, path: [:0]const u8) !?Img {
    const rgba = gfx.readImageFile(path) orelse return null;
    const npx = try alloc.alloc(u8, rgba.w * rgba.h * 4);
    for (0..rgba.h) |y| for (0..rgba.w) |x| {
        const o = (y * rgba.w + x) * 4;
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        const nx = @cos(fx * 0.05);
        const ny = @sin(fy * 0.07);
        const l = @sqrt(nx * nx + ny * ny + 0.81);
        npx[o..][0..4].* = .{ enc(nx / l), enc(ny / l), enc(0.9 / l), rgba.px[o + 3] };
    };
    const base = std.Io.Dir.path.basename(path);
    return try finish(.{ .assets = assets, .name = try alloc.dupe(u8, base[0 .. base.len - 4]), .w = @intCast(rgba.w), .h = @intCast(rgba.h), .px = rgba.px, .npx = npx });
}

pub fn init(o: struct { assets: *e.Assets, want_real: bool, bench_path: ?[:0]const u8 = null, bench_layers: u32 = 8, bench_mode: Mode = .quad }) !Scenes {
    var sc: Scenes = .{
        .assets = o.assets,
        .tests = undefined,
        .real = .empty,
        .bench_img = null,
        .world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null }),
        .comp_ents = .empty,
        .current = .quad,
        .bench_layers = o.bench_layers,
        .bench_mode = o.bench_mode,
    };
    for (&sc.tests, 0..) |*t, i| t.* = try makeTest(o.assets, i);
    if (o.want_real) for (real_paths) |p| {
        if (try loadReal(o.assets, p)) |img| try sc.real.append(alloc, img) else e.log.err("mesh2d: cannot read {s}\n", .{p});
    };
    if (o.bench_path) |p| sc.bench_img = try loadReal(o.assets, p);
    return sc;
}

pub fn deinit(sc: *Scenes) void {
    sc.world.deinit();
}

fn setAmbient(gx: *gfx.Gfx, a: f32) void {
    const u = gx.uniform("final.modulate") catch |err| return e.log.warn("final.modulate: {s}\n", .{@errorName(err)});
    gx.setUniform(u, Color.rgba(a, a, a, 1)) catch |err| e.log.warn("final.modulate: {s}\n", .{@errorName(err)});
}

fn spawnComp(sc: *Scenes, img: *const Img, pos: Vec2, scale: f32) void {
    const ent = sc.world.spawn(.{
        tr.Transform2D{ .pos = pos, .scale = v2(scale, scale) },
        mesh2d.Mesh2D{ .vertices = img.trimmed.vertices, .indices = img.trimmed.indices, .art = img.art, .normal_art = img.art_normal },
    });
    sc.comp_ents.append(alloc, ent) catch @panic("oom");
}

pub const Cell = struct { img: *const Img, pos: Vec2, scale: f32 };

pub fn testCells(sc: *const Scenes, o: struct { out: *[12]Cell, odd: bool }) []const Cell {
    for (0..3) |r| for (0..4) |c| {
        const s = if (o.odd) odd_scales[r] else scales[r];
        const center = v2(-600 + 400 * @as(f32, @floatFromInt(c)), -300 + 300 * @as(f32, @floatFromInt(r)));
        o.out[r * 4 + c] = .{ .img = &sc.tests[c], .pos = center.sub(v2(test_w * s / 2, test_h * s / 2)), .scale = s };
    };
    return o.out[0..12];
}

pub fn realCells(sc: *const Scenes, out: *[8]Cell) []const Cell {
    var n: usize = 0;
    var y: f32 = -450;
    var fx: f32 = 160;
    for (sc.real.items) |*img| {
        if (img.w > 1000) {
            out[n] = .{ .img = img, .pos = v2(-800, y), .scale = 1 };
            y += 560;
        } else {
            out[n] = .{ .img = img, .pos = v2(fx, -300), .scale = 1 };
            fx += 320;
        }
        n += 1;
    }
    return out[0..n];
}

fn drawCell(o: struct { w: *gfx.Canvas, n: ?*gfx.Canvas, c: Cell, mode: Mode, lit: bool }) void {
    const img = o.c.img;
    o.w.xf = gfx.Xform.make(o.c.pos, 0, v2(o.c.scale, o.c.scale));
    const r = Rect.r(0, 0, @floatFromInt(img.w), @floatFromInt(img.h));
    if (o.lit) {
        const cd: l2d.CanvasTexture = .{ .diffuse = &img.tex, .normal = &img.normal };
        switch (o.mode) {
            .quad => l2d.drawSprite(.{ .world = o.w, .normals = o.n.?, .speculars = null, .tex = cd, .r = r, .tint = .white, .light_layers = 0 }),
            .rect => l2d.drawMesh(.{ .world = o.w, .normals = o.n.?, .speculars = null, .tex = cd, .wrap = .clamp, .verts = img.rect.vertices, .indices = img.rect.indices, .light_layers = 0 }),
            .trim => l2d.drawMesh(.{ .world = o.w, .normals = o.n.?, .speculars = null, .tex = cd, .wrap = .clamp, .verts = img.trimmed.vertices, .indices = img.trimmed.indices, .light_layers = 0 }),
            .comp, .grid => {},
        }
    } else switch (o.mode) {
        .quad => o.w.texRect(.{ .tex = &img.tex, .r = r, .tile = false, .col = .white, .flip_h = false }),
        .rect => o.w.mesh(&img.tex, .clamp, img.rect.vertices, img.rect.indices),
        .trim => o.w.mesh(&img.tex, .clamp, img.trimmed.vertices, img.trimmed.indices),
        .grid => o.w.mesh(&img.tex, .clamp, img.grid.vertices, img.grid.indices),
        .comp => {},
    }
    o.w.xf = .{};
}

/// Empties the world and builds `s`. Call it between frames.
pub fn setup(sc: *Scenes, gx: *gfx.Gfx, s: Scene) void {
    for (sc.comp_ents.items) |ent| sc.world.destroy(ent);
    sc.comp_ents.clearRetainingCapacity();
    sc.current = s;
    const lit = switch (s) {
        .lit_quad, .lit_rect, .lit_trim, .lit_comp => true,
        .quad, .rect, .trim, .comp, .real_quad, .real_trim, .odd_quad, .odd_trim, .odd_grid, .bench, .smaa, .aa_add => false,
    };
    setAmbient(gx, if (lit) ambient else 1);
    if (s == .comp or s == .lit_comp) {
        var cells: [12]Cell = undefined;
        for (sc.testCells(.{ .out = &cells, .odd = false })) |c| sc.spawnComp(c.img, c.pos, c.scale);
    }
}

fn scenePlaces(s: Scene) ?Mode {
    return switch (s) {
        .quad, .lit_quad, .real_quad, .odd_quad => .quad,
        .odd_grid => .grid,
        .rect, .lit_rect => .rect,
        .trim, .lit_trim, .real_trim, .odd_trim => .trim,
        .comp, .lit_comp => .comp,
        .bench, .smaa, .aa_add => null,
    };
}

pub fn record(sc: *Scenes, gx: *gfx.Gfx, alpha: f32) void {
    gx.setView(v2(0, 0), 1);
    const w = gx.layer("world");
    if (sc.current == .bench) return sc.recordBench(gx, w);
    if (sc.current == .smaa or sc.current == .aa_add) return recordSmaa(w);
    const n = gx.layer("normals");
    const mode = scenePlaces(sc.current).?;
    const lit = switch (sc.current) {
        .lit_quad, .lit_rect, .lit_trim, .lit_comp => true,
        .quad, .rect, .trim, .comp, .real_quad, .real_trim, .odd_quad, .odd_trim, .odd_grid, .bench, .smaa, .aa_add => false,
    };
    w.lit = lit;
    w.light_layers = 0;
    w.rect(Rect.r(-820, -470, 1640, 940), Color.rgb(0.42, 0.45, 0.5));
    if (sc.current == .real_quad or sc.current == .real_trim) {
        var cells: [8]Cell = undefined;
        for (sc.realCells(&cells)) |c| drawCell(.{ .w = w, .n = n, .c = c, .mode = mode, .lit = false });
    } else if (mode == .comp) {
        mesh2d.draw(.{ .world = &sc.world, .assets = sc.assets, .cv = w, .normals = if (lit) n else null, .alpha = alpha });
    } else {
        var cells: [12]Cell = undefined;
        const odd = sc.current == .odd_quad or sc.current == .odd_trim or sc.current == .odd_grid;
        for (sc.testCells(.{ .out = &cells, .odd = odd })) |c| drawCell(.{ .w = w, .n = n, .c = c, .mode = mode, .lit = lit });
    }
    w.lit = false;
    if (lit) {
        gx.lights.append(alloc, .{
            .pos = light_pos,
            .color = .{ .r = 1, .g = 0.95, .b = 0.85, .a = 1 },
            .intensity = 1.3,
            .radius = 1100,
            .kind = .point,
            .height = 120,
        }) catch @panic("oom");
    }
}

fn recordSmaa(w: *gfx.Canvas) void {
    w.rect(Rect.r(-820, -470, 1640, 940), Color.rgb(0.12, 0.13, 0.16));
    const cells = [3]struct { pos: Vec2, rot: f32, col: Color }{
        .{ .pos = v2(-420, -60), .rot = 0.30, .col = Color.rgb(0.92, 0.9, 0.85) },
        .{ .pos = v2(60, -40), .rot = 0.61, .col = Color.rgb(0.95, 0.55, 0.2) },
        .{ .pos = v2(430, 20), .rot = 1.09, .col = Color.rgb(0.33, 0.36, 0.42) },
    };
    for (cells) |c| {
        w.xf = gfx.Xform.make(c.pos, c.rot, v2(1, 1));
        w.rect(Rect.r(-130, -90, 260, 180), c.col);
    }
    w.xf = .{};
}

fn recordBench(sc: *const Scenes, gx: *gfx.Gfx, w: *gfx.Canvas) void {
    const img = &(sc.bench_img orelse return);
    const k: f32 = gx.frame.canvas.y / @as(f32, @floatFromInt(img.h));
    const wd = @as(f32, @floatFromInt(img.w)) * k;
    var i: u32 = 0;
    while (i < sc.bench_layers) : (i += 1) {
        const fi: f32 = @floatFromInt(i);
        const pos = v2(-wd * 0.5 + fi * 11 - 60, -gx.frame.canvas.y * 0.5);
        w.xf = gfx.Xform.make(pos, 0, v2(k, k));
        const tint = Color.rgb(1, 1, 1).withAlpha(0.9);
        w.modulate = tint;
        switch (sc.bench_mode) {
            .quad, .comp, .grid => w.texRect(.{ .tex = &img.tex, .r = Rect.r(0, 0, @floatFromInt(img.w), @floatFromInt(img.h)), .tile = false, .col = .white, .flip_h = false }),
            .rect => w.mesh(&img.tex, .clamp, img.rect.vertices, img.rect.indices),
            .trim => w.mesh(&img.tex, .clamp, img.trimmed.vertices, img.trimmed.indices),
        }
    }
    w.xf = .{};
    w.modulate = .white;
}
