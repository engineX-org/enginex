const Assets = @import("../Assets.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const input = @import("../input.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const ui = @import("ui.zig");

const alloc = std.testing.allocator;
const Rect = m.Rect;
const v2 = m.v2;
const dt: f32 = 1.0 / 60.0;

const graph =
    \\.{
    \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
    \\    .targets = .{.{ .name = "scene", .clear = .{ 0, 0, 0, 1 } }},
    \\    .passes = .{
    \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "present", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "scene" }}, .layers = .{"hud"} } } },
    \\    },
    \\}
;

const Fx = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    gx: *gfx.Gfx,
    assets: *Assets,
    link: ecs.RunLink,

    fn create(o: struct { gpa: std.mem.Allocator, text: [:0]const u8, canvas: m.Size = .{ .w = 640, .h = 360 } }) !*Fx {
        const f = try o.gpa.create(Fx);
        errdefer o.gpa.destroy(f);
        f.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true, .view = .{ .base = o.canvas } });
        errdefer f.gx.destroy();
        if (!f.gx.setupHeadless(.{ .name = "ui.zon", .embedded = graph })) return error.TestUnexpectedResult;
        f.assets = try Assets.create(.{ .gpa = alloc });
        errdefer f.assets.destroy();
        f.assets.registerTexture("icon.png", .{ .w = 12, .h = 8 });
        f.link = .{ .gpa = alloc, .gfx = f.gx, .assets = f.assets };
        errdefer f.link.deinit();
        f.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &f.link });
        errdefer f.world.deinit();
        tr.install2D(&f.world);
        ui.install(&f.world);
        f.reg = scene.Registry.init(scene.builtin_components);
        f.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &f.reg, .source = scene.Source.none });
        errdefer f.prefabs.deinit();
        var diag: scene.Diag = .{};
        f.loaded = scene.loadBytes(&f.world, &f.prefabs, "hud.scene", o.text, .{ .diag = &diag }) catch |err| {
            log.err("{s}\n", .{diag.message()});
            return err;
        };
        return f;
    }

    fn destroy(f: *Fx) void {
        f.loaded.deinit();
        f.prefabs.deinit();
        f.world.deinit();
        f.link.deinit();
        f.assets.destroy();
        f.gx.destroy();
        alloc.destroy(f);
    }

    fn frame(f: *Fx) *gfx.Canvas {
        f.gx.beginFrame();
        f.world.runRenderHooks(0);
        return f.gx.layer("hud");
    }

    fn rect(f: *Fx, id: u32) ?Rect {
        return ui.Layout.of(&f.world).?.rect(f.loaded.find(id).?);
    }

    fn saved(f: *Fx) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        try scene.save(&f.world, &f.prefabs, &out.writer, .{});
        return out.toOwnedSlice();
    }
};

fn node(comptime id: u32, comptime anchor: []const u8) []const u8 {
    return std.fmt.comptimePrint(
        \\        .{{ .id = {d}, .components = .{{ .UiNode = .{{ .anchor = .{s}, .offset = .{{ 10, 6 }}, .size = .{{ 40, 20 }} }}, .Panel = .{{}} }} }},
        \\
    , .{ id, anchor });
}

const anchors_scene: [:0]const u8 = ".{ .version = 1, .entities = .{\n" ++ node(1, "top_left") ++ node(2, "top") ++ node(3, "top_right") ++
    node(4, "left") ++ node(5, "center") ++ node(6, "right") ++ node(7, "bottom_left") ++ node(8, "bottom") ++ node(9, "bottom_right") ++ "} }";

test "ui: each anchor puts the same point of the element on that point of the canvas, moved by the offset, and follows a canvas of another size" {
    const f = try Fx.create(.{ .gpa = alloc, .text = anchors_scene });
    defer f.destroy();
    _ = f.frame();
    const want_at = struct {
        fn of(canvas: m.Vec2, k: m.Vec2) Rect {
            return .{ .pos = canvas.mul(k).add(v2(10, 6)).sub(v2(40, 20).mul(k)), .size = v2(40, 20) };
        }
    };
    const fractions = [_]m.Vec2{ v2(0, 0), v2(0.5, 0), v2(1, 0), v2(0, 0.5), v2(0.5, 0.5), v2(1, 0.5), v2(0, 1), v2(0.5, 1), v2(1, 1) };
    for (fractions, 1..) |k, id| try std.testing.expectEqual(want_at.of(v2(640, 360), k), f.rect(@intCast(id)).?);
    try std.testing.expectEqual(Rect.r(610, 346, 40, 20), f.rect(9).?);

    f.gx.setHeadlessSize(.{ .w = 1280, .h = 960 });
    _ = f.frame();
    try std.testing.expectEqual(v2(640, 480), ui.Layout.of(&f.world).?.canvas);
    for (fractions, 1..) |k, id| try std.testing.expectEqual(want_at.of(v2(640, 480), k), f.rect(@intCast(id)).?);
}

test "ui: at a scale of a fraction of a pixel per unit every edge of an element lands on a whole pixel" {
    const f = try Fx.create(.{ .gpa = alloc, .text = anchors_scene });
    defer f.destroy();
    f.gx.setHeadlessSize(.{ .w = 1000, .h = 800 });
    _ = f.frame();
    const k = f.gx.frame.scale;
    try std.testing.expectEqual(@as(f32, 1.5625), k);
    for (1..10) |id| {
        const r = f.rect(@intCast(id)).?;
        for ([_]f32{ r.pos.x, r.pos.y, r.end().x, r.end().y }) |edge| try std.testing.expectApproxEqAbs(@round(edge * k), edge * k, 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 40), r.size.x, 1 / k);
    }
}

const nested_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "box", .components = .{ .UiNode = .{ .anchor = .bottom_right, .offset = .{ -20, -20 }, .size = .{ 200, 100 } }, .Panel = .{} } },
    \\        .{ .id = 2, .name = "title", .components = .{ .UiNode = .{ .anchor = .top, .offset = .{ 0, 8 } }, .Label = .{ .text = "Score", .font = "f.ttf", .size = 20 }, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .id = 3, .name = "icon", .components = .{ .UiNode = .{ .anchor = .bottom_left, .offset = .{ 4, -4 } }, .Image = .{ .texture = "icon.png" }, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .id = 4, .name = "part", .components = .{ .UiNode = .{ .anchor = .center }, .Image = .{ .texture = "icon.png", .region = .{ 0, 0, 6, 4 } }, .ChildOf = .{ .parent = 3 } } },
    \\        .{ .id = 5, .name = "lines", .components = .{ .Label = .{ .text = "one\ntwo lines", .font = "f.ttf", .size = 10, .halign = .right } } },
    \\        .{ .id = 6, .name = "sized", .components = .{ .UiNode = .{ .anchor = .center, .size = .{ 100, 50 } }, .Label = .{ .text = "ab", .font = "f.ttf", .size = 10, .halign = .center, .valign = .bottom } } },
    \\    },
    \\}
;

test "ui: an element under another is placed in its rectangle, a size of 0 takes the size of its text or image, and a label aligns its lines in the element" {
    const f = try Fx.create(.{ .gpa = alloc, .text = nested_scene });
    defer f.destroy();
    _ = f.frame();
    const l = ui.Layout.of(&f.world).?;
    try std.testing.expectEqual(Rect.r(420, 240, 200, 100), f.rect(1).?);
    try std.testing.expectEqual(Rect.r(495, 248, 50, 20), f.rect(2).?);
    try std.testing.expectEqual(Rect.r(424, 328, 12, 8), f.rect(3).?);
    try std.testing.expectEqual(Rect.r(427, 330, 6, 4), f.rect(4).?);
    try std.testing.expectEqual(Rect.r(0, 0, 45, 20), f.rect(5).?);
    try std.testing.expectEqual(Rect.r(0, 0, 45, 20), l.textRect(f.loaded.find(5).?).?);
    try std.testing.expectEqual(Rect.r(270, 155, 100, 50), f.rect(6).?);
    try std.testing.expectEqual(Rect.r(315, 195, 10, 10), l.textRect(f.loaded.find(6).?).?);
}

const order_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 4, .name = "child of 2", .components = .{ .UiNode = .{ .size = .{ 4, 4 } }, .Panel = .{ .color = "0000ff" }, .ChildOf = .{ .parent = 2 } } },
    \\        .{ .id = 2, .name = "root", .components = .{ .UiNode = .{ .size = .{ 8, 8 } }, .Panel = .{ .color = "ff0000" } } },
    \\        .{ .id = 3, .name = "second root", .components = .{ .UiNode = .{ .size = .{ 8, 8 } }, .Panel = .{ .color = "00ff00" } } },
    \\        .{ .id = 5, .name = "hidden", .components = .{ .UiNode = .{ .size = .{ 8, 8 }, .visible = false }, .Panel = .{ .color = "ffffff" } } },
    \\        .{ .id = 6, .name = "under hidden", .components = .{ .UiNode = .{ .size = .{ 8, 8 } }, .Panel = .{ .color = "ffffff" }, .ChildOf = .{ .parent = 5 } } },
    \\        .{ .id = 7, .name = "loop a", .components = .{ .UiNode = .{}, .Panel = .{ .color = "ffffff" }, .ChildOf = .{ .parent = 8 } } },
    \\        .{ .id = 8, .name = "loop b", .components = .{ .UiNode = .{}, .Panel = .{ .color = "ffffff" }, .ChildOf = .{ .parent = 7 } } },
    \\    },
    \\}
;

fn colorsOf(cv: *const gfx.Canvas, out: []m.Vec2) []m.Vec2 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < cv.verts.items.len and n < out.len) : (i += 6) {
        const vx = cv.verts.items[i];
        out[n] = v2(vx.r, vx.b);
        n += 1;
    }
    return out[0..n];
}

test "ui: a parent draws before its children and roots in scene order; a hidden element hides those under it, and a ChildOf loop is not placed" {
    const f = try Fx.create(.{ .gpa = alloc, .text = order_scene });
    defer f.destroy();
    const cv = f.frame();
    var buf: [8]m.Vec2 = undefined;
    const got = colorsOf(cv, &buf);
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqual(v2(1, 0), got[0]);
    try std.testing.expectEqual(v2(0, 1), got[1]);
    try std.testing.expectEqual(v2(0, 0), got[2]);
    try std.testing.expect(f.rect(6) != null);
    try std.testing.expect(f.rect(7) == null and f.rect(8) == null);
}

const paused_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "pause", .components = .{ .UiNode = .{ .anchor = .center, .size = .{ 100, 40 } }, .Panel = .{ .border = 2 } } },
    \\    },
    \\}
;

const Blink = struct { seconds: f32 = 0 };

fn blink(w: *ecs.World) void {
    const b = w.resource(Blink).?;
    b.seconds += w.time().real_dt;
    var it = w.query(.{*ui.UiNode}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(ui.UiNode)) |*n| n.visible = @mod(b.seconds, 1) < 0.5;
    }
}

test "ui: a paused world keeps drawing its UI, and a system in the .ui set goes on changing it" {
    const f = try Fx.create(.{ .gpa = alloc, .text = paused_scene });
    defer f.destroy();
    f.world.insertResource(Blink{});
    f.world.addSystemIn(.update, .ui, "test.blink", blink);
    f.world.pause(&.{.game});
    for (0..4) |_| f.world.update(0.1);
    try std.testing.expect(f.world.time().paused);
    try std.testing.expectEqual(@as(usize, 5 * 6), f.frame().verts.items.len);
    for (0..2) |_| f.world.update(0.1);
    try std.testing.expectEqual(@as(usize, 0), f.frame().verts.items.len);
}

const round_trip_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{
    \\            .id = 1,
    \\            .name = "panel",
    \\            .components = .{
    \\                .UiNode = .{ .anchor = .bottom_right, .offset = .{ -16, -16 }, .size = .{ 220, 64 }, .layer = "menu" },
    \\                .Panel = .{ .color = "10141cd9", .border = 2, .border_color = "e8e3d6", .texture = "art/frame.png", .slice = .{ .left = 4, .top = 4, .right = 4, .bottom = 4 }, .filter = .linear },
    \\            },
    \\        },
    \\        .{
    \\            .id = 2,
    \\            .name = "icon",
    \\            .components = .{
    \\                .ChildOf = .{ .parent = 1 },
    \\                .UiNode = .{ .anchor = .left, .offset = .{ 12, 0 }, .visible = false },
    \\                .Image = .{ .texture = "art/coin.png", .region = .{ 0, 0, 16, 16 }, .color = "ffd070" },
    \\            },
    \\        },
    \\        .{
    \\            .id = 3,
    \\            .name = "score",
    \\            .components = .{
    \\                .ChildOf = .{ .parent = 1 },
    \\                .UiNode = .{ .anchor = .right, .offset = .{ -12, 0 } },
    \\                .Label = .{ .text = "Coins 12", .font = "fonts/Cinzel.ttf", .size = 28, .color = "f2efe6", .halign = .right, .valign = .center, .outline_size = 3, .outline_color = "101218" },
    \\            },
    \\        },
    \\        .{
    \\            .id = 4,
    \\            .name = "menu",
    \\            .components = .{
    \\                .UiNode = .{ .anchor = .center, .size = .{ 240, 0 } },
    \\                .Container = .{ .arrange = .grid, .spacing = 6, .padding = .{ .left = 10, .top = 12, .right = 10, .bottom = 12 }, .child_align = .center, .columns = 3 },
    \\            },
    \\        },
    \\        .{
    \\            .id = 5,
    \\            .name = "resume",
    \\            .components = .{
    \\                .ChildOf = .{ .parent = 4 },
    \\                .UiNode = .{ .size = .{ 0, 40 }, .fill = .width },
    \\                .Label = .{ .text = "Resume the long and winding game", .font = "fonts/Cinzel.ttf", .wrap = true },
    \\                .Button = .{ .name = "resume", .disabled = true, .focused_look = .{ .color = "ff0000", .border_color = "00ff00", .text_color = "0000ff" } },
    \\            },
    \\        },
    \\    },
    \\}
    \\
;

test "ui: a scene of UI elements saves as it was read" {
    const f = try Fx.create(.{ .gpa = alloc, .text = round_trip_scene });
    defer f.destroy();
    const out = try f.saved();
    defer alloc.free(out);
    try std.testing.expectEqualStrings(round_trip_scene, out);
}

const label_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "coins", .components = .{ .UiNode = .{}, .Label = .{ .text = "Coins 0", .font = "f.ttf", .size = 10 } } },
    \\    },
    \\}
;

test "ui: a label set from a buffer the caller then overwrites keeps the text it was given" {
    const f = try Fx.create(.{ .gpa = alloc, .text = label_scene });
    defer f.destroy();
    const e = f.loaded.find(1).?;
    var buf: [32]u8 = undefined;
    ui.Label.setText(&f.world, e, try std.mem.print(&buf, "Coins {d}", .{1234}));
    @memset(&buf, 'x');
    _ = f.frame();
    try std.testing.expectEqualStrings("Coins 1234", f.world.get(ui.Label, e).?.text);
    try std.testing.expectEqual(@as(f32, 10 * 5), ui.Layout.of(&f.world).?.textRect(e).?.size.x);
}

test "ui: a thousand changes of a label's text keep only its last text" {
    const f = try Fx.create(.{ .gpa = alloc, .text = label_scene });
    defer f.destroy();
    const e = f.loaded.find(1).?;
    var most: usize = 0;
    for (0..1000) |i| {
        ui.Label.print(&f.world, e, "Coins {d}", .{i});
        if (i % 10 == 0) _ = f.frame();
        most = @max(most, ui.Texts.of(&f.world).bytes());
    }
    try std.testing.expectEqualStrings("Coins 999", f.world.get(ui.Label, e).?.text);
    try std.testing.expectEqual("Coins 999".len, ui.Texts.of(&f.world).bytes());
    try std.testing.expect(most <= "Coins 999".len);
}

test "ui: a copy of a labelled entity shows the same text, then each label's text changes on its own, and a text goes with its entity" {
    const f = try Fx.create(.{ .gpa = alloc, .text = label_scene });
    defer f.destroy();
    const first = f.loaded.find(1).?;
    ui.Label.setText(&f.world, first, "A");
    const copy = f.world.spawn(.{ ui.UiNode{}, f.world.get(ui.Label, first).?.* });
    try std.testing.expectEqualStrings("A", f.world.get(ui.Label, copy).?.text);
    ui.Label.setText(&f.world, copy, "Bee");
    try std.testing.expectEqualStrings("A", f.world.get(ui.Label, first).?.text);
    ui.Label.setText(&f.world, first, "Sea");
    try std.testing.expectEqualStrings("Bee", f.world.get(ui.Label, copy).?.text);
    try std.testing.expectEqual(@as(usize, 6), ui.Texts.of(&f.world).bytes());

    const twin = f.world.spawn(.{ ui.UiNode{}, f.world.get(ui.Label, first).?.* });
    ui.Label.setText(&f.world, first, "Dee");
    _ = f.frame();
    try std.testing.expectEqualStrings("Sea", f.world.get(ui.Label, twin).?.text);
    try std.testing.expectEqual(@as(usize, 9), ui.Texts.of(&f.world).bytes());

    f.world.destroy(copy);
    f.world.destroy(twin);
    _ = f.frame();
    try std.testing.expectEqual(@as(usize, 3), ui.Texts.of(&f.world).bytes());
}

const containers_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "column", .components = .{ .UiNode = .{ .offset = .{ 10, 10 } }, .Container = .{ .spacing = 4, .padding = .{ .left = 8, .top = 8, .right = 8, .bottom = 8 } } } },
    \\        .{ .id = 2, .name = "fixed", .components = .{ .ChildOf = .{ .parent = 1 }, .UiNode = .{ .size = .{ 100, 20 } } } },
    \\        .{ .id = 3, .name = "text", .components = .{ .ChildOf = .{ .parent = 1 }, .UiNode = .{}, .Label = .{ .text = "abcd", .font = "f.ttf", .size = 10 } } },
    \\        .{ .id = 4, .name = "wide", .components = .{ .ChildOf = .{ .parent = 1 }, .UiNode = .{ .size = .{ 0, 30 }, .fill = .width } } },
    \\        .{ .id = 5, .name = "hidden", .components = .{ .ChildOf = .{ .parent = 1 }, .UiNode = .{ .size = .{ 300, 300 }, .visible = false } } },
    \\        .{ .id = 10, .name = "row", .components = .{ .UiNode = .{ .anchor = .top_right, .size = .{ 300, 40 } }, .Container = .{ .arrange = .row, .spacing = 10, .child_align = .center } } },
    \\        .{ .id = 11, .name = "left", .components = .{ .ChildOf = .{ .parent = 10 }, .UiNode = .{ .size = .{ 40, 20 } } } },
    \\        .{ .id = 12, .name = "middle", .components = .{ .ChildOf = .{ .parent = 10 }, .UiNode = .{ .fill = .both } } },
    \\        .{ .id = 13, .name = "right", .components = .{ .ChildOf = .{ .parent = 10 }, .UiNode = .{ .size = .{ 40, 20 } } } },
    \\        .{ .id = 20, .name = "grid", .components = .{ .UiNode = .{ .anchor = .bottom_left }, .Container = .{ .arrange = .grid, .columns = 3, .spacing = 2 } } },
    \\        .{ .id = 21, .components = .{ .ChildOf = .{ .parent = 20 }, .UiNode = .{ .size = .{ 30, 20 } } } },
    \\        .{ .id = 22, .components = .{ .ChildOf = .{ .parent = 20 }, .UiNode = .{ .size = .{ 30, 10 } } } },
    \\        .{ .id = 23, .components = .{ .ChildOf = .{ .parent = 20 }, .UiNode = .{ .size = .{ 30, 20 } } } },
    \\        .{ .id = 24, .components = .{ .ChildOf = .{ .parent = 20 }, .UiNode = .{ .size = .{ 20, 16 } } } },
    \\        .{ .id = 25, .components = .{ .ChildOf = .{ .parent = 20 }, .UiNode = .{ .size = .{ 30, 16 }, .visible = false } } },
    \\        .{ .id = 26, .components = .{ .ChildOf = .{ .parent = 20 }, .UiNode = .{ .size = .{ 30, 12 }, .fill = .both } } },
    \\        .{ .id = 30, .name = "fill screen", .components = .{ .UiNode = .{ .fill = .both } } },
    \\    },
    \\}
;

test "ui: a column, a row and a grid place their children by size, content and fill, with padding and spacing, and a hidden child takes no room" {
    const f = try Fx.create(.{ .gpa = alloc, .text = containers_scene });
    defer f.destroy();
    _ = f.frame();
    try std.testing.expectEqual(Rect.r(10, 10, 116, 84), f.rect(1).?);
    try std.testing.expectEqual(Rect.r(18, 18, 100, 20), f.rect(2).?);
    try std.testing.expectEqual(Rect.r(18, 42, 20, 10), f.rect(3).?);
    try std.testing.expectEqual(Rect.r(18, 56, 100, 30), f.rect(4).?);

    try std.testing.expectEqual(Rect.r(340, 0, 300, 40), f.rect(10).?);
    try std.testing.expectEqual(Rect.r(340, 10, 40, 20), f.rect(11).?);
    try std.testing.expectEqual(Rect.r(390, 0, 200, 40), f.rect(12).?);
    try std.testing.expectEqual(Rect.r(600, 10, 40, 20), f.rect(13).?);

    try std.testing.expectEqual(Rect.r(0, 360 - 38, 94, 38), f.rect(20).?);
    try std.testing.expectEqual(Rect.r(0, 322, 30, 20), f.rect(21).?);
    try std.testing.expectEqual(Rect.r(32, 322, 30, 10), f.rect(22).?);
    try std.testing.expectEqual(Rect.r(64, 322, 30, 20), f.rect(23).?);
    try std.testing.expectEqual(Rect.r(0, 344, 20, 16), f.rect(24).?);
    try std.testing.expectEqual(Rect.r(32, 344, 30, 16), f.rect(26).?);

    try std.testing.expectEqual(Rect.r(0, 0, 640, 360), f.rect(30).?);
}

const wrap_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "fixed", .components = .{ .UiNode = .{ .size = .{ 50, 0 } }, .Label = .{ .text = "aa bb cc dd", .font = "f.ttf", .size = 10, .wrap = true } } },
    \\        .{ .id = 2, .name = "box", .components = .{ .UiNode = .{ .anchor = .right, .size = .{ 66, 0 } }, .Container = .{ .padding = .{ .left = 8, .top = 8, .right = 8, .bottom = 8 } } } },
    \\        .{ .id = 3, .name = "filled", .components = .{ .ChildOf = .{ .parent = 2 }, .UiNode = .{ .fill = .width }, .Label = .{ .text = "aa bb cc dd ee ff gg", .font = "f.ttf", .size = 10, .wrap = true, .halign = .right } } },
    \\        .{ .id = 4, .name = "long word", .components = .{ .UiNode = .{ .anchor = .bottom, .size = .{ 20, 0 } }, .Label = .{ .text = "abcdefgh ij\nk", .font = "f.ttf", .size = 10, .wrap = true } } },
    \\        .{ .id = 5, .name = "no wrap", .components = .{ .UiNode = .{ .anchor = .center }, .Label = .{ .text = "aa bb cc dd", .font = "f.ttf", .size = 10, .wrap = true } } },
    \\    },
    \\}
;

test "ui: a wrapped label breaks between words to its width, a word too long keeps its own line, and a container grows by the wrapped lines" {
    const f = try Fx.create(.{ .gpa = alloc, .text = wrap_scene });
    defer f.destroy();
    _ = f.frame();
    const l = ui.Layout.of(&f.world).?;
    try std.testing.expectEqual(Rect.r(0, 0, 50, 20), f.rect(1).?);
    try std.testing.expectEqual(Rect.r(0, 0, 40, 20), l.textRect(f.loaded.find(1).?).?);

    try std.testing.expectEqual(Rect.r(574, 157, 66, 46), f.rect(2).?);
    try std.testing.expectEqual(Rect.r(582, 165, 50, 30), f.rect(3).?);
    try std.testing.expectEqual(Rect.r(592, 165, 40, 30), l.textRect(f.loaded.find(3).?).?);

    try std.testing.expectEqual(Rect.r(310, 330, 20, 30), f.rect(4).?);
    try std.testing.expectEqual(@as(f32, 40), l.textRect(f.loaded.find(4).?).?.size.x);

    try std.testing.expectEqual(Rect.r(293, 175, 55, 10), f.rect(5).?);
}

const menu_scene: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "menu", .components = .{ .UiNode = .{ .size = .{ 200, 0 } }, .Container = .{ .spacing = 10 } } },
    \\        .{ .id = 2, .name = "play", .components = .{ .ChildOf = .{ .parent = 1 }, .UiNode = .{ .size = .{ 0, 40 }, .fill = .width }, .Panel = .{}, .Button = .{ .name = "play" } } },
    \\        .{ .id = 3, .name = "load", .components = .{ .ChildOf = .{ .parent = 1 }, .UiNode = .{ .size = .{ 0, 40 }, .fill = .width }, .Panel = .{}, .Button = .{ .name = "load", .disabled = true } } },
    \\        .{ .id = 4, .name = "quit", .components = .{ .ChildOf = .{ .parent = 1 }, .UiNode = .{ .size = .{ 0, 40 }, .fill = .width }, .Panel = .{}, .Button = .{ .name = "quit" } } },
    \\    },
    \\}
;

const Act = enum { up, down, left, right, accept };

const Menu = struct {
    map: input.ActionMap(Act) = .{},
    state: input.State = .{ .live = false, .mouse_x = -100, .mouse_y = -100 },
    views: [1]input.Actions.View = undefined,
    cursor: ecs.Events(ui.Pressed).Cursor = .{},
    fx: *Fx,

    fn start(mn: *Menu) void {
        mn.map.bind(.up, &.{.{ .key = .UP }});
        mn.map.bind(.down, &.{.{ .key = .DOWN }});
        mn.map.bind(.accept, &.{.{ .key = .ENTER }});
        mn.views = .{mn.map.view()};
        mn.fx.world.insertResource(input.Actions{ .maps = &mn.views });
        mn.fx.world.borrowResource(input.State, &mn.state);
        _ = mn.fx.frame();
    }

    fn tick(mn: *Menu, key: ?input.Key) void {
        if (key) |k| mn.state.press(.{ .key = k });
        mn.map.update(&mn.state);
        mn.fx.world.update(dt);
        if (key) |k| mn.state.release(.{ .key = k });
        mn.state.endTick();
        _ = mn.fx.frame();
    }

    fn focused(mn: *Menu) ?u32 {
        const e = ui.Focus.of(&mn.fx.world).entity orelse return null;
        for ([_]u32{ 2, 3, 4 }) |id| if (mn.fx.loaded.find(id).?.eql(e)) return id;
        return null;
    }

    fn pressedNames(mn: *Menu, out: [][]const u8) [][]const u8 {
        const got = mn.fx.world.resource(ecs.Events(ui.Pressed)).?.read(&mn.cursor);
        for (got, 0..) |ev, i| out[i] = ev.name;
        return out[0..got.len];
    }
};

test "ui: keys move the focus between buttons past a disabled one and accept presses it; the mouse focuses the button under it and a click presses it" {
    const f = try Fx.create(.{ .gpa = alloc, .text = menu_scene });
    defer f.destroy();
    var menu: Menu = .{ .fx = f };
    menu.start();
    var names: [4][]const u8 = undefined;

    menu.tick(.DOWN);
    try std.testing.expectEqual(@as(?u32, 2), menu.focused());
    menu.tick(.DOWN);
    try std.testing.expectEqual(@as(?u32, 4), menu.focused());
    menu.tick(.DOWN);
    try std.testing.expectEqual(@as(?u32, 4), menu.focused());
    menu.tick(.UP);
    try std.testing.expectEqual(@as(?u32, 2), menu.focused());
    menu.tick(.ENTER);
    try std.testing.expectEqualStrings("play", menu.pressedNames(&names)[0]);
    menu.tick(null);
    try std.testing.expectEqual(@as(usize, 0), menu.pressedNames(&names).len);

    menu.state.mouse_x = 100;
    menu.state.mouse_y = 75;
    menu.tick(null);
    try std.testing.expectEqual(@as(?u32, 2), menu.focused());
    menu.state.mouse_y = 120;
    menu.tick(null);
    try std.testing.expectEqual(@as(?u32, 4), menu.focused());
    menu.state.press(.{ .mouse = .left });
    menu.tick(null);
    try std.testing.expectEqualStrings("quit", menu.pressedNames(&names)[0]);
    menu.tick(null);
    try std.testing.expectEqual(@as(usize, 0), menu.pressedNames(&names).len);
    menu.state.release(.{ .mouse = .left });
    menu.state.mouse_y = 75;
    menu.state.press(.{ .mouse = .left });
    menu.tick(null);
    try std.testing.expectEqual(@as(usize, 0), menu.pressedNames(&names).len);
}

test "ui: a button draws its panel and label in the colours of its state" {
    const f = try Fx.create(.{ .gpa = alloc, .text = menu_scene });
    defer f.destroy();
    var menu: Menu = .{ .fx = f };
    menu.start();
    menu.tick(.DOWN);
    const cv = f.frame();
    const b = ui.Button{};
    const firsts = [_]usize{ 0, 6, 12 };
    const want = [_]m.Color{ b.focused_look.color, b.disabled_look.color, b.normal_look.color };
    for (firsts, want) |at, c| {
        const vx = cv.verts.items[at];
        try std.testing.expectApproxEqAbs(c.r, vx.r, 1e-4);
        try std.testing.expectApproxEqAbs(c.g, vx.g, 1e-4);
    }
}

test "ui: a Pressed event keeps the button's name when the name was set from a buffer that changes, or the button goes with its name before the event is read" {
    const f = try Fx.create(.{ .gpa = alloc, .text = menu_scene });
    defer f.destroy();
    var menu: Menu = .{ .fx = f };
    menu.start();
    var names: [4][]const u8 = undefined;
    const play = f.loaded.find(2).?;
    var buf: [16]u8 = undefined;
    f.world.get(ui.Button, play).?.name = try std.mem.print(&buf, "start {d}", .{1});
    menu.tick(.DOWN);
    menu.tick(.ENTER);
    @memset(&buf, 'x');
    try std.testing.expectEqualStrings("start 1", menu.pressedNames(&names)[0]);

    const owned = try alloc.dupe(u8, "begin");
    f.world.get(ui.Button, play).?.name = owned;
    menu.tick(.ENTER);
    f.world.destroy(play);
    alloc.free(owned);
    try std.testing.expectEqualStrings("begin", menu.pressedNames(&names)[0]);

    for (0..20) |_| menu.tick(null);
    try std.testing.expectEqual(@as(usize, 0), ui.Focus.of(&f.world).names.items.len);
}
