const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const text = e.text;
const Color = e.math.Color;
const v2 = e.math.v2;

// ANCHOR: view
const pixel_options: e.app.Options = .{
    .name = "pixel-game",
    .view = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep, .scale = .integer },
};
// ANCHOR_END: view

// ANCHOR: hud
pub const Hud = struct {
    gpa: std.mem.Allocator,
    body: text.FontVar,
    title: text.FontVar,
    objective: []const u8 = "Find the courier\nbefore dawn",

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Hud {
        const fonts = &o.ctx.assets.fonts;
        const h = try o.gpa.create(Hud);
        h.* = .{
            .gpa = o.gpa,
            .body = .{ .font = fonts.load("fonts/Cormorant.ttf"), .embolden = 0.02 },
            .title = .{ .font = fonts.loadUpTo("fonts/Cinzel.ttf", 126), .spacing = 2 },
        };
        return h;
    }

    pub fn destroy(h: *Hud) void {
        h.gpa.destroy(h);
    }

    pub fn render(h: *Hud, ctx: *e.app.Ctx, _: f32) void {
        const cv = ctx.gfx.layer("hud");
        const title: text.Style = .{ .font = &h.title, .size = 40, .color = Color.hex("efe6d2") };
        _ = text.drawLine(cv, title, v2(40, 30), "Chapter I", null);
        const body: text.Style = .{ .font = &h.body, .size = 24, .outline_size = 6, .outline_color = Color.hex("101218") };
        _ = text.label(.{ .cv = cv, .st = body, .pos = v2(0, 600), .width = 1600, .al = .center, .s = h.objective });
    }
};
// ANCHOR_END: hud

// ANCHOR: rich
fn dialogue(cv: *e.gfx.Canvas, styles: *const text.RichStyles, line: []const u8, shown: usize) f32 {
    return text.rich(.{ .cv = cv, .rs = styles, .pos = v2(400, 700), .width = 800, .s = line, .visible = shown });
}
// ANCHOR_END: rich

const options: e.app.Options = .{ .name = "text-doc", .scene = "s.scene", .files = &.{.{ .path = "s.scene", .bytes = ".{ .version = 1, .entities = .{} }" }}, .assets = false, .audio = false };

test "text: a headless run loads fonts without baking and draws no glyph, and measure gives half the size a byte" {
    var h = try e.app.Harness(Hud).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("render_graph.zon") }));
    const cv = h.ctx.gfx.layer("hud");
    cv.reset();
    h.game.render(h.ctx, 1);
    try std.testing.expectEqual(@as(usize, 0), cv.verts.items.len);
    try std.testing.expectEqual(@as(f32, 4 * 12), h.game.body.measure(24, "dawn"));
}

test "text: rich text counts the visible characters without its tags, and a label is one line height a line" {
    try std.testing.expectEqual(@as(usize, 13), text.richCharCount("The [i]last[/i] [b]bell[/b]"));
    var font: text.Font = .{ .atlas = undefined, .ascent = 30, .descent = -10 };
    const fv: text.FontVar = .{ .font = &font };
    const st: text.Style = .{ .font = &fv, .size = 48 };
    try std.testing.expectEqual(@as(f32, 2 * 40), text.labelHeight(st, "two\nlines"));
    _ = &dialogue;
}

const ViewGame = struct {};

test "text: a game with a base of 320 x 180 kept at its shape has that canvas in a headless run" {
    var o = pixel_options;
    o.assets = false;
    o.audio = false;
    var h = try e.app.Harness(ViewGame).init(gpa, o);
    defer h.deinit();
    h.tick(1);
    try std.testing.expectEqual(e.math.v2(320, 180), h.ctx.canvasSize());
}
