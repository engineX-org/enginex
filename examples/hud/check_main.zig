//! The rendered check of hud (`--check`, `zig build test-hud`, needs a window and a GPU). It draws
//! `scenes/check.scene` with a view base of 640 x 360 that expands to the window, at the window size of `--window`
//! and the scale of `--view-scale`, takes a shot and measures it. A window manager may give a window a few pixels
//! smaller than asked, so the shot is measured against `ViewPolicy.fit` of the size it came out at. Where an
//! element should be is worked out here from its anchor, offset and size, not read from the engine, and then:
//!
//! - each of the nine anchored panels covers the pixels of its rectangle, one pixel either way, and
//!   `ui.Layout` gives the same rectangle;
//! - a panel under another sits at its anchor in its parent's rectangle;
//! - each label's ink is inside its text box, as wide as most of the measured width, and at its alignment:
//!   the left edge of a left label, the middle of a centred one and the right edge of a right one; the
//!   element of a label with no size is its text box, at its anchor;
//! - an image stretches its four texels over its rectangle;
//! - a nine-slice panel keeps its four corners, its edge and its middle in their slices;
//! - a panel's border is drawn inside its edge, around its fill.
//!
//! With `--scene=menu` it draws `scenes/check_menu.scene` instead and measures:
//!
//! - a column of three buttons that fill its width, with padding and spacing, each in the colour of its state:
//!   focused, disabled and normal;
//! - a row whose middle child fills the room the others leave, the others centred across it;
//! - a grid of six cells in rows of three;
//! - a wrapped label's lines inside its width, at least three of them.
const e = @import("enginex");
const game = @import("main.zig");
const std = @import("std");

const gfx = e.gfx;
const log = e.log;
const m = e.math;
const ui = e.ui;
const Rect = m.Rect;
const Vec2 = m.Vec2;
const v2 = m.v2;

const Window = enum { base, tall, large };
const Scene = enum { anchors, menu };

fn windowSize(wn: Window) m.Size {
    return switch (wn) {
        .base => .{ .w = 1280, .h = 720 },
        .tall => .{ .w = 1000, .h = 800 },
        .large => .{ .w = 1400, .h = 900 },
    };
}

const base: m.Size = .{ .w = 640, .h = 360 };
const shot_at = 8;
const shot_path = "zig-out/hud_check.png";

const Game = struct {
    pub const components = game.Game.components;
    pub const Flags = struct {
        check: bool = false,
        window: Window = .base,
        view_scale: gfx.ViewPolicy.Scale = .fractional,
        scene: Scene = .anchors,
    };

    map: e.input.ActionMap(game.Act) = .{},
    frame: u32 = 0,
    flags: Flags,
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        const size = windowSize(flags.window);
        cfg.title = "hud";
        cfg.lockstep = true;
        cfg.width = size.w;
        cfg.height = size.h;
        cfg.high_dpi = false;
        cfg.shot_size = size;
    }

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
    }

    pub fn sceneName(_: *e.app.Ctx, flags: Flags) ?[]const u8 {
        return switch (flags.scene) {
            .anchors => "scenes/check.scene",
            .menu => "scenes/check_menu.scene",
        };
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        if (!o.flags.check) {
            log.err("hud-check: needs --check\n", .{});
            std.process.exit(2);
        }
        o.ctx.gfx.view_policy = .{ .base = base, .aspect = .expand, .scale = o.flags.view_scale };
        const g = try o.gpa.create(Game);
        g.* = .{ .flags = o.flags, .gpa = o.gpa };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        defer g.frame += 1;
        if (g.frame == 1 and g.flags.scene == .menu) ui.Focus.of(ctx.world).set(ctx.scenes.first().?.find(2).?);
        if (g.frame == shot_at) ctx.gfx.requestScreenshot(shot_path);
        if (g.frame == shot_at + 4) ctx.quit(evaluate(g, ctx));
    }
};

const Report = struct {
    name: []const u8,
    failed: bool = false,
    checked: usize = 0,

    fn fail(r: *Report, comptime fmt: []const u8, args: anytype) void {
        log.err("hud: {s}: FAIL " ++ fmt ++ "\n", .{r.name} ++ args);
        r.failed = true;
    }
};

const Shot = struct {
    img: gfx.Rgba,
    fit: gfx.ViewFit,

    fn at(s: Shot, x: i64, y: i64) ?[3]i32 {
        if (x < 0 or y < 0 or x >= s.img.w or y >= s.img.h) return null;
        const i = (@as(usize, @intCast(y)) * s.img.w + @as(usize, @intCast(x))) * 4;
        return .{ s.img.px[i], s.img.px[i + 1], s.img.px[i + 2] };
    }

    fn pixelX(s: Shot, x: f32) i64 {
        return s.fit.x + @as(i64, @intFromFloat(@round(x * s.fit.scale)));
    }

    fn pixelY(s: Shot, y: f32) i64 {
        return s.fit.y + @as(i64, @intFromFloat(@round(y * s.fit.scale)));
    }

    fn pixelsOf(s: Shot, r: Rect) [4]i64 {
        return .{ s.pixelX(r.pos.x), s.pixelY(r.pos.y), s.pixelX(r.end().x), s.pixelY(r.end().y) };
    }

    fn colourAt(s: Shot, p: Vec2) [3]i32 {
        const x: i64 = @intFromFloat(@floor(@as(f32, @floatFromInt(s.fit.x)) + p.x * s.fit.scale));
        const y: i64 = @intFromFloat(@floor(@as(f32, @floatFromInt(s.fit.y)) + p.y * s.fit.scale));
        return s.at(x, y) orelse .{ -1, -1, -1 };
    }

    fn box(s: Shot, within: [4]i64, colour: [3]i32, match: *const fn ([3]i32, [3]i32) bool) ?[4]i64 {
        var out: ?[4]i64 = null;
        var y = @max(within[1], 0);
        while (y < @min(within[3], s.img.h)) : (y += 1) {
            var x = @max(within[0], 0);
            while (x < @min(within[2], s.img.w)) : (x += 1) {
                if (!match(s.at(x, y).?, colour)) continue;
                if (out) |*b| {
                    b[0] = @min(b[0], x);
                    b[1] = @min(b[1], y);
                    b[2] = @max(b[2], x + 1);
                    b[3] = @max(b[3], y + 1);
                } else out = .{ x, y, x + 1, y + 1 };
            }
        }
        return out;
    }
};

fn near(a: [3]i32, b: [3]i32) bool {
    for (0..3) |i| if (@abs(a[i] - b[i]) > 8) return false;
    return true;
}

fn shadeOf(p: [3]i32, c: [3]i32) bool {
    const pc: f32 = @floatFromInt(p[0] * c[0] + p[1] * c[1] + p[2] * c[2]);
    const cc: f32 = @floatFromInt(c[0] * c[0] + c[1] * c[1] + c[2] * c[2]);
    const a = pc / cc;
    if (a < 0.5) return false;
    for (0..3) |i| if (@abs(@as(f32, @floatFromInt(p[i])) - a * @as(f32, @floatFromInt(c[i]))) > 24) return false;
    return true;
}

fn rgb(hex: u24) [3]i32 {
    return .{ hex >> 16, (hex >> 8) & 0xff, hex & 0xff };
}

const Probe = struct { id: u32, anchor: ui.Anchor, colour: u24 };

const corner_probes = [_]Probe{
    .{ .id = 1, .anchor = .top_left, .colour = 0xff0000 },
    .{ .id = 2, .anchor = .top, .colour = 0x00ff00 },
    .{ .id = 3, .anchor = .top_right, .colour = 0x0000ff },
    .{ .id = 4, .anchor = .left, .colour = 0xffff00 },
    .{ .id = 5, .anchor = .center, .colour = 0x00ffff },
    .{ .id = 6, .anchor = .right, .colour = 0xff00ff },
    .{ .id = 7, .anchor = .bottom_left, .colour = 0xff8000 },
    .{ .id = 8, .anchor = .bottom, .colour = 0x8000ff },
    .{ .id = 9, .anchor = .bottom_right, .colour = 0x00ff80 },
};

fn anchored(area: Rect, anchor: ui.Anchor, offset: Vec2, size: Vec2) Rect {
    const k = anchor.fraction();
    return .{ .pos = area.pos.add(area.size.mul(k)).add(offset).sub(size.mul(k)), .size = size };
}

fn rectNear(a: Rect, b: Rect, tol: f32) bool {
    return @abs(a.pos.x - b.pos.x) <= tol and @abs(a.pos.y - b.pos.y) <= tol and @abs(a.end().x - b.end().x) <= tol and @abs(a.end().y - b.end().y) <= tol;
}

fn checkBox(r: *Report, o: struct { name: []const u8, shot: Shot, want: Rect, colour: [3]i32 }) void {
    const px = o.shot.pixelsOf(o.want);
    const got = o.shot.box(.{ px[0] - 8, px[1] - 8, px[2] + 8, px[3] + 8 }, o.colour, near) orelse return r.fail("{s}: no pixel of its colour near {any}", .{ o.name, px });
    r.checked += 1;
    for (0..4) |i| {
        if (@abs(got[i] - px[i]) > 1) return r.fail("{s}: covers pixels {any}, want {any} (canvas {any})", .{ o.name, got, px, o.want });
    }
}

fn checkLayout(r: *Report, o: struct { name: []const u8, layout: *const ui.Layout, e: e.ecs.Entity, want: Rect, scale: f32 }) void {
    const got = o.layout.rect(o.e) orelse return r.fail("{s}: not placed", .{o.name});
    r.checked += 1;
    if (!rectNear(got, o.want, 1 / o.scale + 1e-3)) r.fail("{s}: ui.Layout has {any}, want {any}", .{ o.name, got, o.want });
}

fn evaluate(g: *Game, ctx: *e.app.Ctx) u8 {
    var name_buf: [48]u8 = undefined;
    var r: Report = .{ .name = std.mem.print(&name_buf, "{s} {s} {s}", .{ @tagName(g.flags.scene), @tagName(g.flags.window), @tagName(g.flags.view_scale) }) catch "check" };
    const img = gfx.readImageFile(shot_path) orelse {
        r.fail("cannot read {s} (a screenshot needs Metal, Vulkan or a GL build)", .{shot_path});
        return 1;
    };
    defer img.deinit();
    const policy = ctx.gfx.view_policy;
    const shot: Shot = .{ .img = img, .fit = policy.fit(.{ .w = @intCast(img.w), .h = @intCast(img.h) }) };
    const want_size = windowSize(g.flags.window);
    if (img.w != want_size.w or img.h != want_size.h) log.info("hud: {s}: the window is {d} x {d}, asked for {d} x {d}\n", .{ r.name, img.w, img.h, want_size.w, want_size.h });
    if (!std.meta.eql(ctx.gfx.frame, shot.fit)) r.fail("the frame was fitted as {any}, want {any}", .{ ctx.gfx.frame, shot.fit });
    const k = shot.fit.scale;
    const canvas: Rect = .{ .size = shot.fit.canvas };
    const layout = ui.Layout.of(ctx.world) orelse {
        r.fail("no ui.Layout after the frames drawn", .{});
        return 1;
    };
    const ents = ctx.scenes.first().?;

    switch (g.flags.scene) {
        .anchors => checkAnchors(&r, .{ .shot = shot, .layout = layout, .ents = ents, .canvas = canvas }),
        .menu => checkMenu(&r, .{ .shot = shot, .layout = layout, .ents = ents, .canvas = canvas }),
    }
    log.debug("hud: {s}: canvas {d} x {d}, scale {d}, {d} measures\n", .{ r.name, shot.fit.canvas.x, shot.fit.canvas.y, k, r.checked });
    log.result(!r.failed, "hud: {s}: {s}\n", .{ r.name, if (r.failed) "FAILED" else "all checks passed" });
    return if (r.failed) 1 else 0;
}

pub fn main(init: std.process.Init) void {
    var o = game.options;
    o.name = "hud-check";
    e.app.runGame(Game, init, o);
}

const Measure = struct { shot: Shot, layout: *const ui.Layout, ents: *e.scene.LoadResult, canvas: Rect };

fn checkAnchors(r: *Report, o: Measure) void {
    const shot = o.shot;
    const layout = o.layout;
    const ents = o.ents;
    const canvas = o.canvas;
    const k = shot.fit.scale;
    for (corner_probes) |p| {
        const inward = v2(8, 8).mul(Vec2.one.sub(p.anchor.fraction().scale(2)));
        const want = anchored(canvas, p.anchor, inward, v2(40, 24));
        checkBox(r, .{ .name = @tagName(p.anchor), .shot = shot, .want = want, .colour = rgb(p.colour) });
        checkLayout(r, .{ .name = @tagName(p.anchor), .layout = layout, .e = ents.find(p.id).?, .want = want, .scale = k });
    }

    const parent = anchored(canvas, .left, v2(80, 0), v2(120, 80));
    const child = anchored(parent, .bottom_right, v2(-6, -6), v2(20, 12));
    checkBox(r, .{ .name = "child panel", .shot = shot, .want = child, .colour = rgb(0x008080) });
    checkLayout(r, .{ .name = "child panel", .layout = layout, .e = ents.find(11).?, .want = child, .scale = k });

    const Text = struct { id: u32, anchor: ui.Anchor, offset: Vec2, size: Vec2, colour: u24, al: e.text.Align, em: f32 };
    const texts = [_]Text{
        .{ .id = 12, .anchor = .top_left, .offset = v2(60, 40), .size = .{}, .colour = 0xffffff, .al = .left, .em = 24 },
        .{ .id = 13, .anchor = .top, .offset = v2(0, 90), .size = v2(300, 0), .colour = 0xffc864, .al = .center, .em = 24 },
        .{ .id = 14, .anchor = .bottom_right, .offset = v2(-60, -40), .size = .{}, .colour = 0x64c8ff, .al = .right, .em = 24 },
    };
    for (texts) |t| {
        const name = @tagName(t.al);
        const ent = ents.find(t.id).?;
        const tb = layout.textRect(ent) orelse {
            r.fail("{s} label: no text box", .{name});
            continue;
        };
        const size = v2(if (t.size.x > 0) t.size.x else tb.size.x, if (t.size.y > 0) t.size.y else tb.size.y);
        const node = anchored(canvas, t.anchor, t.offset, size);
        checkLayout(r, .{ .name = name, .layout = layout, .e = ent, .want = node, .scale = k });
        const px = shot.pixelsOf(tb);
        const grow: i64 = @intFromFloat(@ceil(t.em * k * 0.5));
        const ink = shot.box(.{ px[0] - grow, px[1] - grow, px[2] + grow, px[3] + grow }, rgb(t.colour), shadeOf) orelse {
            r.fail("{s} label: no ink of its colour near {any}", .{ name, px });
            continue;
        };
        r.checked += 1;
        if (ink[0] < px[0] - 2 or ink[1] < px[1] - 2 or ink[2] > px[2] + 2 or ink[3] > px[3] + 2) r.fail("{s} label: ink {any} leaves its text box {any}", .{ name, ink, px });
        const ink_w: f32 = @floatFromInt(ink[2] - ink[0]);
        const ink_h: f32 = @floatFromInt(ink[3] - ink[1]);
        const box_w: f32 = @floatFromInt(px[2] - px[0]);
        if (ink_w < 0.75 * box_w) r.fail("{s} label: ink is {d} pixels wide, want at least 3/4 of the measured {d}", .{ name, ink_w, box_w });
        if (ink_h < 0.4 * t.em * k) r.fail("{s} label: ink is {d} pixels high, want at least 0.4 em of {d}", .{ name, ink_h, t.em * k });
        const slack = 0.15 * t.em * k;
        const off: f32 = switch (t.al) {
            .left => @floatFromInt(ink[0] - px[0]),
            .right => @floatFromInt(px[2] - ink[2]),
            .center => @abs(@as(f32, @floatFromInt(ink[0] + ink[2] - px[0] - px[2])) * 0.5),
        };
        if (off > slack) r.fail("{s} label: ink is {d} pixels off its alignment in {any}, want at most {d}", .{ name, off, px, slack });
        log.debug("hud: {s}: {s} label box {any} ink {any}\n", .{ r.name, name, px, ink });
    }

    const image = anchored(canvas, .bottom_left, v2(60, -40), v2(64, 64));
    const quads = [_]struct { at: Vec2, colour: u24 }{
        .{ .at = v2(16, 16), .colour = 0xff8000 }, .{ .at = v2(48, 16), .colour = 0x0080ff },
        .{ .at = v2(16, 48), .colour = 0x80ff00 }, .{ .at = v2(48, 48), .colour = 0xff0080 },
    };
    for (quads) |q| {
        const got = shot.colourAt(image.pos.add(q.at));
        r.checked += 1;
        if (!near(got, rgb(q.colour))) r.fail("image: the texel at {any} shows {any}, want {any}", .{ q.at, got, rgb(q.colour) });
    }

    const nine = anchored(canvas, .right, v2(-60, 0), v2(120, 60));
    const e1 = nine.end();
    const slices = [_]struct { name: []const u8, at: Vec2, colour: [3]i32 }{
        .{ .name = "top left corner", .at = nine.pos.add(v2(2, 2)), .colour = .{ 240, 60, 60 } },
        .{ .name = "top right corner", .at = v2(e1.x - 2, nine.pos.y + 2), .colour = .{ 60, 240, 60 } },
        .{ .name = "bottom left corner", .at = v2(nine.pos.x + 2, e1.y - 2), .colour = .{ 60, 60, 240 } },
        .{ .name = "bottom right corner", .at = e1.sub(v2(2, 2)), .colour = .{ 240, 240, 60 } },
        .{ .name = "top edge", .at = v2(nine.center().x, nine.pos.y + 2), .colour = .{ 200, 120, 40 } },
        .{ .name = "left edge", .at = v2(nine.pos.x + 2, nine.center().y), .colour = .{ 200, 120, 40 } },
        .{ .name = "middle", .at = nine.center(), .colour = .{ 40, 40, 60 } },
        .{ .name = "middle by a corner", .at = nine.pos.add(v2(6, 6)), .colour = .{ 40, 40, 60 } },
    };
    for (slices) |s| {
        const got = shot.colourAt(s.at);
        r.checked += 1;
        if (!near(got, s.colour)) r.fail("nine-slice: the {s} shows {any}, want {any}", .{ s.name, got, s.colour });
    }

    const framed = anchored(canvas, .top_right, v2(-60, 40), v2(80, 40));
    const border_at = shot.colourAt(v2(framed.pos.x + 1.5, framed.center().y));
    const inside_at = shot.colourAt(v2(framed.pos.x + 5, framed.center().y));
    const outside_at = shot.colourAt(v2(framed.pos.x - 2, framed.center().y));
    r.checked += 3;
    if (!near(border_at, .{ 255, 255, 255 })) r.fail("border: 1.5 units in from the left edge shows {any}, want the border", .{border_at});
    if (!near(inside_at, .{ 40, 0, 80 })) r.fail("border: 5 units in shows {any}, want the fill", .{inside_at});
    if (!near(outside_at, .{ 0, 0, 0 })) r.fail("border: 2 units outside shows {any}, want nothing", .{outside_at});
}

fn checkMenu(r: *Report, o: Measure) void {
    const k = o.shot.fit.scale;
    const menu = anchored(o.canvas, .center, .{}, v2(240, 12 * 2 + 36 * 3 + 8 * 2));
    checkLayout(r, .{ .name = "menu", .layout = o.layout, .e = o.ents.find(1).?, .want = menu, .scale = k });
    const looks = [_]struct { name: []const u8, colour: u24 }{
        .{ .name = "focused button", .colour = 0xc04040 },
        .{ .name = "disabled button", .colour = 0x606060 },
        .{ .name = "normal button", .colour = 0x3050a0 },
    };
    for (looks, 0..) |look, i| {
        const at: f32 = @floatFromInt(i);
        const want = Rect.r(menu.pos.x + 12, menu.pos.y + 12 + at * (36 + 8), 216, 36);
        checkBox(r, .{ .name = look.name, .shot = o.shot, .want = want, .colour = rgb(look.colour) });
        checkLayout(r, .{ .name = look.name, .layout = o.layout, .e = o.ents.find(@intCast(2 + i)).?, .want = want, .scale = k });
    }

    const row = anchored(o.canvas, .top, v2(0, 16), v2(400, 40));
    const fill_w = 400 - 8 - 60 - 60 - 2 * 8;
    const cells = [_]struct { name: []const u8, id: u32, want: Rect, colour: u24 }{
        .{ .name = "row left", .id = 11, .want = Rect.r(row.pos.x + 4, row.pos.y + 4 + 6, 60, 20), .colour = 0xff0000 },
        .{ .name = "row fill", .id = 12, .want = Rect.r(row.pos.x + 4 + 68, row.pos.y + 4, fill_w, 32), .colour = 0x00ff00 },
        .{ .name = "row right", .id = 13, .want = Rect.r(row.pos.x + 4 + 68 + fill_w + 8, row.pos.y + 4, 60, 32), .colour = 0x0000ff },
    };
    for (cells) |c| {
        checkBox(r, .{ .name = c.name, .shot = o.shot, .want = c.want, .colour = rgb(c.colour) });
        checkLayout(r, .{ .name = c.name, .layout = o.layout, .e = o.ents.find(c.id).?, .want = c.want, .scale = k });
    }

    const grid = anchored(o.canvas, .bottom, v2(0, -16), v2(3 * 40 + 2 * 6, 2 * 24 + 6));
    const colours = [_]u24{ 0xff8000, 0x8000ff, 0x00ff80, 0xffff00, 0xff00ff, 0x00ffff };
    for (colours, 0..) |colour, i| {
        const col: f32 = @floatFromInt(i % 3);
        const line: f32 = @floatFromInt(i / 3);
        const want = Rect.r(grid.pos.x + col * 46, grid.pos.y + line * 30, 40, 24);
        var name_buf: [16]u8 = undefined;
        const name = std.mem.print(&name_buf, "grid cell {d}", .{i + 1}) catch "grid cell";
        checkBox(r, .{ .name = name, .shot = o.shot, .want = want, .colour = rgb(colour) });
        checkLayout(r, .{ .name = name, .layout = o.layout, .e = o.ents.find(@intCast(21 + i)).?, .want = want, .scale = k });
    }

    const label = o.ents.find(30).?;
    const tb = o.layout.textRect(label) orelse return r.fail("wrapped label: no text box", .{});
    const node = o.layout.rect(label).?;
    const lh = tb.size.y;
    const want_node = anchored(o.canvas, .left, v2(16, 0), v2(160, lh));
    checkLayout(r, .{ .name = "wrapped label", .layout = o.layout, .e = label, .want = want_node, .scale = k });
    const px = o.shot.pixelsOf(node);
    const grow: i64 = @intFromFloat(@ceil(20 * k));
    const ink = o.shot.box(.{ px[0] - grow, px[1] - grow, px[2] + grow, px[3] + grow }, rgb(0xffc864), shadeOf) orelse return r.fail("wrapped label: no ink near {any}", .{px});
    r.checked += 1;
    if (ink[0] < px[0] - 2 or ink[2] > px[2] + 2) r.fail("wrapped label: ink {any} runs past its width {any}", .{ ink, px });
    if (tb.size.x > 160 + 1e-3) r.fail("wrapped label: its widest line is {d} units, want at most 160", .{tb.size.x});
    if (tb.size.y < 3 * 20) r.fail("wrapped label: its lines are {d} units high, want at least three lines", .{tb.size.y});
    const ink_h: f32 = @floatFromInt(ink[3] - ink[1]);
    if (ink_h < 0.6 * tb.size.y * k) r.fail("wrapped label: its ink is {d} pixels high, want most of the {d} of its lines", .{ ink_h, tb.size.y * k });
    log.debug("hud: {s}: wrapped label box {any} ink {any}\n", .{ r.name, px, ink });
}
