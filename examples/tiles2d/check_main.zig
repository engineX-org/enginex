//! The rendered check of tiles2d (`--check`, `zig build test-tiles2d`, needs a window and a GPU). Each case
//! is shown for a few frames and saved as a PNG, which is then measured against the atlas file. Colours are
//! 0 to 255; a map cell is 8 texels at scale 4, 32 pixels in a window of the view's base size.
//! With `--editor` it runs the editor check of the keyboard during Play instead (`editor_check.zig`,
//! `zig build test-tiles2d-editor`).
//!
//! - level: every cell of the level shows its tile: three texels of each cell are the texels of its rect in
//!   the atlas (margin and gaps skipped), and an empty cell shows nothing; the hero's sprite is left out. The map is one draw command with
//!   one quad per cell.
//! - culled: the camera zoomed 4 times on a corner: the map records the cells in view and a ring around
//!   them, not the 880 of the level, and those cells show their tiles.
//! - painted: cells the game sets in a frame show their new tile in the next one. A cell put down flipped
//!   shows its tile mirrored left to right, and one put down turned shows it turned by quarter turns
//!   clockwise: each probed texel is the texel of the tile that the orientation brings there. The map is
//!   still one draw command.
//! - order: maps and a sprite at the same `z` draw in scene order, a higher `z` draws in front, and a map
//!   below the others is hidden by them.
//! - lit: with an ambient of 0.25, a lit map is brighter under a point light than away from it, where it
//!   shows albedo * 0.25, and a map with `lit = false` shows albedo * 0.25 under its own light.
//! - wide: a tile set of 18 x 8 texel tiles on the same atlas. A cell turned by a quarter turn shows its
//!   tile turned and stretched to the cell: probed texels of the tile are where the orientation puts them.
//!   Its scene has no `CanvasModulate` and follows the lit one, so its texels also show that the ambient
//!   of one scene does not reach the next.
//! - normals: a lit map whose normal map leans every tile towards +x. Around each lamp are four cells of
//!   one orientation. The cell whose turned and flipped normal points at the lamp is the brightest of the
//!   four and the one opposite it the darkest.
const e = @import("enginex");
const editor_check = @import("editor_check.zig");
const game = @import("main.zig");
const std = @import("std");

const gfx = e.gfx;
const log = e.log;
const m = e.math;
const tilemap2d = e.tilemap2d;
const Vec2 = m.Vec2;
const v2 = m.v2;

const Case = enum { level, culled, painted, order, lit, wide, normals };
const per_case = 10;
const shot_at = 6;
const view = v2(1280, 720);
const cell_px = 32;
const atlas_path = "examples/tiles2d/assets/tiles/tiles.png";

fn scenePath(c: Case) []const u8 {
    return switch (c) {
        .level, .culled, .painted => "scenes/level.scene",
        .order => "scenes/check_order.scene",
        .lit => "scenes/check_lit.scene",
        .wide => "scenes/check_wide.scene",
        .normals => "scenes/check_normals.scene",
    };
}

fn shotPath(c: Case) [:0]const u8 {
    return switch (c) {
        inline else => |t| "zig-out/tiles2d_" ++ @tagName(t) ++ ".png",
    };
}

const Stats = struct { cmds: usize = 0, items: usize = 0 };

const Game = struct {
    pub const components = game.Game.components;
    pub const Flags = struct { check: bool = false };

    map: e.input.ActionMap(game.Act) = .{},
    frame: u32 = 0,
    stats: [std.enums.values(Case).len]Stats = @splat(.{}),
    cam: [std.enums.values(Case).len]struct { at: Vec2, zoom: f32 } = @splat(.{ .at = .{}, .zoom = 1 }),
    gpa: std.mem.Allocator,
    in_editor: bool,
    editor_keys: editor_check.Check = .{},

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "tiles2d";
        cfg.lockstep = true;
        cfg.width = 1280;
        cfg.height = 720;
        cfg.high_dpi = false;
        cfg.shot_size = .{ .w = 1280, .h = 720 };
    }

    pub fn install(ctx: *e.app.Ctx) !void {
        try game.Game.install(ctx);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const in_editor = o.ctx.mode == .editor;
        if (!o.flags.check and !in_editor) {
            log.err("tiles2d-check: needs --check or --editor\n", .{});
            std.process.exit(2);
        }
        const g = try o.gpa.create(Game);
        g.* = .{ .gpa = o.gpa, .in_editor = in_editor };
        return g;
    }

    pub fn configureEditor(o: *e.editor.Options, _: Flags) void {
        o.script = .from_game;
    }

    pub fn editorScript(g: *Game) ?e.editor.ScriptHook {
        return g.editor_keys.hook();
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        if (!g.in_editor) return;
        game.walk(ctx.world, m.v2(g.map.axis(.left, .right), g.map.axis(.up, .down)));
        g.editor_keys.tick(ctx.input);
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        if (g.in_editor) return;
        defer g.frame += 1;
        const n = std.enums.values(Case).len;
        if (g.frame >= n * per_case + 4) return ctx.quit(evaluate(g));
        if (g.frame >= n * per_case) return;
        const c: Case = @fromBackingInt(@intCast(g.frame / per_case));
        const f = g.frame % per_case;
        const w = ctx.world;
        if (f == 0) {
            var diag: e.scene.Diag = .{};
            _ = ctx.scenes.change(scenePath(c), .{ .diag = &diag }) catch {
                log.err("tiles2d-check: {s}\n", .{diag.message()});
                return ctx.quit(1);
            };
            if (c == .culled) {
                const cam = cameraOf(w);
                w.get(e.camera2d.Camera2D, cam).?.zoom = 4;
                w.get(e.transform.Transform2D, cam).?.pos = v2(5 * cell_px, 4 * cell_px);
            }
            e.camera2d.snap(w);
        }
        if (c == .painted and f == 2) {
            const map = tilemap2d.Map.of(w, ctx.scenes.first().?.find(2).?).?;
            map.fillRect(.{ .x = 16, .y = 12, .w = 8, .h = 2, .tile = 5 });
            map.set(2, 2, tilemap2d.empty);
            for (turned) |t| map.put(.{ .x = t.x, .y = 8, .tile = t.tile, .orient = t.orient });
        }
        if (f == shot_at) {
            const cv = ctx.gfx.layer("world");
            g.stats[@backingInt(c)] = .{ .cmds = cv.cmds.items.len, .items = cv.items.items.len };
            const cam = cameraOf(w);
            g.cam[@backingInt(c)] = .{ .at = w.get(e.transform.Transform2D, cam).?.pos, .zoom = w.get(e.camera2d.Camera2D, cam).?.zoom };
            ctx.gfx.requestScreenshot(shotPath(c));
        }
    }
};

fn cameraOf(w: *e.ecs.World) e.ecs.Entity {
    var it = w.query(.{e.camera2d.Camera2D}).chunks();
    return it.next().?.entities()[0];
}

const Report = struct {
    failed: bool = false,
    checked: usize = 0,

    fn fail(r: *Report, comptime fmt: []const u8, args: anytype) void {
        log.err("tiles2d: FAIL " ++ fmt ++ "\n", args);
        r.failed = true;
    }
};

const Image = struct {
    img: gfx.Rgba,

    fn load(path: [:0]const u8) ?Image {
        const img = gfx.readImageFile(path) orelse {
            log.err("tiles2d: FAIL cannot read {s} (a screenshot needs Metal, Vulkan or a GL build)\n", .{path});
            return null;
        };
        return .{ .img = img };
    }

    fn at(s: Image, x: i64, y: i64) ?[3]i32 {
        if (x < 0 or y < 0 or x >= s.img.w or y >= s.img.h) return null;
        const i = (@as(usize, @intCast(y)) * s.img.w + @as(usize, @intCast(x))) * 4;
        return .{ s.img.px[i], s.img.px[i + 1], s.img.px[i + 2] };
    }
};

fn pixelOf(p: Vec2, cam: Vec2, zoom: f32) [2]i64 {
    const q = p.sub(cam).scale(zoom).add(view.scale(0.5));
    return .{ @intFromFloat(@floor(q.x)), @intFromFloat(@floor(q.y)) };
}

fn near(a: [3]i32, b: [3]i32, tol: i32) bool {
    for (0..3) |i| if (@abs(a[i] - b[i]) > tol) return false;
    return true;
}

fn texel(atlas: Image, tile: u16, tx: u32, ty: u32) [3]i32 {
    const x = 1 + (tile % 4) * 10 + tx;
    const y = 1 + (tile / 4) * 10 + ty;
    return atlas.at(x, y).?;
}

const columns = 40;
const rows = 22;

/// The cells of row 8 that the painted case puts down flipped and turned.
const turned = [_]struct { x: i32, tile: u16, orient: tilemap2d.Orient }{
    .{ .x = 4, .tile = 3, .orient = .{ .flip = true } },
    .{ .x = 6, .tile = 7, .orient = .{ .turns = 1 } },
    .{ .x = 8, .tile = 4, .orient = .{ .turns = 2 } },
    .{ .x = 10, .tile = 3, .orient = .{ .turns = 3 } },
    .{ .x = 12, .tile = 7, .orient = .{ .flip = true, .turns = 1 } },
};

fn checkCells(r: *Report, o: struct { name: []const u8, shot: Image, atlas: Image, cells: []const u16, orients: []const tilemap2d.Orient, cam: Vec2, zoom: f32, skip: m.Rect }) void {
    const probes = [_][2]u32{ .{ 1, 1 }, .{ 6, 2 }, .{ 3, 6 } };
    var y: i32 = 0;
    while (y < rows) : (y += 1) {
        var x: i32 = 0;
        while (x < columns) : (x += 1) {
            const tile = o.cells[@intCast(y * columns + x)];
            for (probes) |pr| {
                const p = v2(@floatFromInt(x * cell_px), @floatFromInt(y * cell_px)).add(v2(@floatFromInt(pr[0] * 4 + 2), @floatFromInt(pr[1] * 4 + 2)));
                if (o.skip.hasPoint(p)) continue;
                const px = pixelOf(p, o.cam, o.zoom);
                const got = o.shot.at(px[0], px[1]) orelse continue;
                const orient = o.orients[@intCast(y * columns + x)];
                const from = orient.source(v2((@as(f32, @floatFromInt(pr[0])) + 0.5) / 8, (@as(f32, @floatFromInt(pr[1])) + 0.5) / 8));
                const want: [3]i32 = if (tile == tilemap2d.empty) .{ 0, 0, 0 } else texel(o.atlas, tile, @intFromFloat(@floor(from.x * 8)), @intFromFloat(@floor(from.y * 8)));
                r.checked += 1;
                if (!near(got, want, 2)) r.fail("{s}: cell ({d}, {d}) texel ({d}, {d}) is {any}, want {any} of tile {d}, flip {}, turns {d}", .{ o.name, x, y, pr[0], pr[1], got, want, tile, orient.flip, orient.turns });
            }
        }
    }
}

fn evaluate(g: *Game) u8 {
    var r: Report = .{};
    const atlas = Image.load(atlas_path) orelse return 1;
    defer atlas.img.deinit();
    const text = e.fileio.readFile("examples/tiles2d/scenes/level.scene") orelse return 1;
    defer e.fileio.alloc.free(text);
    const at = (std.mem.find(u8, text, ".cells = \"") orelse return 1) + ".cells = \"".len;
    const end = std.mem.findScalarPos(u8, text, at, '"') orelse return 1;
    var cells: [columns * rows]u16 = @splat(tilemap2d.empty);
    var orients: [columns * rows]tilemap2d.Orient = @splat(.{});
    var in_file: []tilemap2d.Orient = &.{};
    defer e.fileio.alloc.free(in_file);
    var diag: e.scene.Diag = .{};
    tilemap2d.decode(.{ .text = text[at..end], .cells = &cells, .orients = &in_file, .diag = &diag }) catch {
        log.err("tiles2d: FAIL the level's cells: {s}\n", .{diag.message()});
        return 1;
    };
    if (in_file.len != 0) @memcpy(&orients, in_file);
    inline for (.{ Case.level, Case.culled, Case.painted }) |c| {
        const shot = Image.load(shotPath(c)) orelse return 1;
        defer shot.img.deinit();
        if (c == .painted) {
            for (12..14) |y| @memset(cells[y * columns + 16 ..][0..8], 5);
            cells[2 * columns + 2] = tilemap2d.empty;
            for (turned) |t| {
                cells[8 * columns + @as(usize, @intCast(t.x))] = t.tile;
                orients[8 * columns + @as(usize, @intCast(t.x))] = t.orient;
            }
        }
        const cam = g.cam[@backingInt(c)];
        checkCells(&r, .{ .name = @tagName(c), .shot = shot, .atlas = atlas, .cells = &cells, .orients = &orients, .cam = cam.at, .zoom = cam.zoom, .skip = m.Rect.r(100, 100, 24, 24) });
    }
    const level_stats = g.stats[@backingInt(Case.level)];
    if (level_stats.cmds != 2 or level_stats.items != 877) r.fail("level: the world canvas has {d} commands and {d} quads, want 2 (the map and the hero) and 877 (876 cells and the hero)", .{ level_stats.cmds, level_stats.items });
    const painted = g.stats[@backingInt(Case.painted)];
    if (painted.cmds != 2) r.fail("painted: the world canvas has {d} commands, want 2 (the map with its turned cells, and the hero)", .{painted.cmds});
    const culled = g.stats[@backingInt(Case.culled)];
    if (culled.items - 1 > 13 * 9 or culled.items - 1 < 10 * 5) r.fail("culled: the map recorded {d} cells, want the 10 x 6 in view and a ring of at most 13 x 9", .{culled.items - 1});
    checkOrder(&r, atlas, g.cam[@backingInt(Case.order)].at);
    checkLit(&r, atlas, g.cam[@backingInt(Case.lit)].at);
    checkWide(&r, atlas, g.cam[@backingInt(Case.wide)].at);
    checkNormals(&r, g.cam[@backingInt(Case.normals)].at);
    log.debug("tiles2d: {d} texels checked, {d} map quads in the zoomed view\n", .{ r.checked, culled.items - 1 });
    log.result(!r.failed, "tiles2d: {s}\n", .{if (r.failed) "FAILED" else "all checks passed"});
    return if (r.failed) 1 else 0;
}

fn checkOrder(r: *Report, atlas: Image, cam: Vec2) void {
    const shot = Image.load(shotPath(.order)) orelse return r.fail("order: no shot", .{});
    defer shot.img.deinit();
    const Probe = struct { name: []const u8, x: f32, y: f32, tile: u16, tx: u32, ty: u32 };
    const probes = [_]Probe{
        .{ .name = "sand under everything", .x = 18, .y = 18, .tile = 6, .tx = 4, .ty = 4 },
        .{ .name = "water drawn before the sprite at its z", .x = 70, .y = 34, .tile = 2, .tx = 1, .ty = 0 },
        .{ .name = "the sprite over the water", .x = 86, .y = 50, .tile = 5, .tx = 1, .ty = 4 },
        .{ .name = "the door drawn after the sprite at its z", .x = 102, .y = 50, .tile = 7, .tx = 1, .ty = 4 },
        .{ .name = "sand over a map of lower z", .x = 170, .y = 50, .tile = 6, .tx = 2, .ty = 4 },
    };
    for (probes) |p| {
        const px = pixelOf(v2(p.x, p.y), cam, 1);
        const got = shot.at(px[0], px[1]) orelse return r.fail("order: {s} is off the shot", .{p.name});
        const want = texel(atlas, p.tile, p.tx, p.ty);
        r.checked += 1;
        if (!near(got, want, 2)) r.fail("order: {s} is {any}, want {any}", .{ p.name, got, want });
    }
}

fn checkLit(r: *Report, atlas: Image, cam: Vec2) void {
    const shot = Image.load(shotPath(.lit)) orelse return r.fail("lit: no shot", .{});
    defer shot.img.deinit();
    const grass = texel(atlas, 0, 3, 3);
    const ambient = [3]i32{ @divFloor(grass[0] * 64, 255), @divFloor(grass[1] * 64, 255), @divFloor(grass[2] * 64, 255) };
    const at = struct {
        fn f(s: Image, c: Vec2, cell: Vec2) [3]i32 {
            const px = pixelOf(cell.scale(cell_px).add(v2(14, 14)), c, 1);
            return s.at(px[0], px[1]).?;
        }
    };
    const far = at.f(shot, cam, v2(0, 1));
    const lit = at.f(shot, cam, v2(5, 1));
    const plain = at.f(shot, cam, v2(5, 5));
    r.checked += 3;
    if (!near(far, ambient, 3)) r.fail("lit: a lit cell away from the light is {any}, want albedo * 0.25 = {any}", .{ far, ambient });
    if (lit[0] + lit[1] + lit[2] < ambient[0] + ambient[1] + ambient[2] + 60) r.fail("lit: a lit cell under the light is {any}, want much brighter than {any}", .{ lit, ambient });
    if (!near(plain, ambient, 3)) r.fail("lit: a map with lit = false under a light is {any}, want albedo * 0.25 = {any}", .{ plain, ambient });
}

fn checkWide(r: *Report, atlas: Image, cam: Vec2) void {
    const shot = Image.load(shotPath(.wide)) orelse return r.fail("wide: no shot", .{});
    defer shot.img.deinit();
    const Placed = struct { tile: u16, orient: tilemap2d.Orient };
    const cells = [_]Placed{
        .{ .tile = 0, .orient = .{} },
        .{ .tile = 0, .orient = .{ .turns = 1 } },
        .{ .tile = 1, .orient = .{ .flip = true } },
        .{ .tile = 1, .orient = .{ .turns = 3 } },
        .{ .tile = 0, .orient = .{ .flip = true, .turns = 1 } },
        .{ .tile = 1, .orient = .{ .turns = 2 } },
        .{ .tile = 2, .orient = .{} },
        .{ .tile = 3, .orient = .{ .flip = true, .turns = 3 } },
    };
    const cell = v2(18 * 4, 8 * 4);
    for (cells, 0..) |placed, i| {
        for ([_][2]u32{ .{ 1, 1 }, .{ 6, 6 }, .{ 11, 2 }, .{ 16, 5 } }) |texel_at| {
            const in_tile = v2((@as(f32, @floatFromInt(texel_at[0])) + 0.5) / 18, (@as(f32, @floatFromInt(texel_at[1])) + 0.5) / 8);
            const in_cell = placed.orient.apply(.{ .pos = in_tile }).pos;
            const px = pixelOf(v2(@floatFromInt(i % 4), @floatFromInt(i / 4)).add(in_cell).mul(cell), cam, 1);
            const got = shot.at(px[0], px[1]) orelse return r.fail("wide: cell {d} is off the shot", .{i});
            const want = atlas.at(1 + (placed.tile % 2) * 20 + texel_at[0], 1 + (placed.tile / 2) * 10 + texel_at[1]).?;
            r.checked += 1;
            if (!near(got, want, 2)) r.fail("wide: cell {d} (tile {d}, flip {}, turns {d}) shows {any} where texel ({d}, {d}) of its tile belongs, want {any}", .{ i, placed.tile, placed.orient.flip, placed.orient.turns, got, texel_at[0], texel_at[1], want });
        }
    }
}

fn checkNormals(r: *Report, cam: Vec2) void {
    const shot = Image.load(shotPath(.normals)) orelse return r.fail("normals: no shot", .{});
    defer shot.img.deinit();
    const sides = [4][2]i32{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } };
    const names = [4][]const u8{ "left of", "right of", "above", "below" };
    const Group = struct { name: []const u8, lit: usize };
    const groups = [_]Group{
        .{ .name = "plain", .lit = 0 },
        .{ .name = "flipped", .lit = 1 },
        .{ .name = "turned once", .lit = 2 },
        .{ .name = "turned twice", .lit = 1 },
        .{ .name = "turned three times", .lit = 3 },
        .{ .name = "flipped and turned once", .lit = 3 },
    };
    for (groups, 0..) |group, k| {
        const lamp = [2]i32{ 3 + 6 * @as(i32, @intCast(k % 3)), 3 + 6 * @as(i32, @intCast(k / 3)) };
        var light: [4]i32 = undefined;
        for (sides, &light) |side, *sum| {
            const px = pixelOf(v2(@floatFromInt((lamp[0] + side[0]) * cell_px + 16), @floatFromInt((lamp[1] + side[1]) * cell_px + 16)), cam, 1);
            const got = shot.at(px[0], px[1]) orelse return r.fail("normals: the {s} group is off the shot", .{group.name});
            sum.* = got[0] + got[1] + got[2];
        }
        const dark = group.lit ^ 1;
        r.checked += 4;
        for (light, 0..) |sum, side| {
            if (side != group.lit and sum + 20 > light[group.lit]) r.fail("normals: of the {s} cells, the one {s} the lamp is {d} and the one {s} it is {d}; want the one {s} the lamp the brightest by 20", .{ group.name, names[side], sum, names[group.lit], light[group.lit], names[group.lit] });
            if (side != dark and sum < light[dark] + 20) r.fail("normals: of the {s} cells, the one {s} the lamp is {d} and the one {s} it is {d}; want the one {s} the lamp the darkest by 20", .{ group.name, names[side], sum, names[dark], light[dark], names[dark] });
        }
    }
}

pub fn main(init: std.process.Init) void {
    var o = game.options;
    o.name = "tiles2d-check";
    e.app.runGame(Game, init, o);
}
