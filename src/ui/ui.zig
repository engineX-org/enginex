//! The UI layer: elements a scene holds, placed on the canvas by anchors and drawn into a screen-space
//! layer of the render graph. Exported as `enginex.ui`.
//!
//! An element is an entity with a `UiNode`, which places it, and any of `Panel`, `Image` and `Label`,
//! which draw it. A scene file holds a HUD with no game code:
//!
//!     .{ .UiNode = .{ .anchor = .top_right, .offset = .{ -16, 16 }, .size = .{ 200, 48 } },
//!        .Panel = .{ .color = "1a1d26d9" } },
//!     .{ .UiNode = .{ .anchor = .center }, .Label = .{ .text = "Score 0", .font = "fonts/Cinzel.ttf" },
//!        .ChildOf = .{ .parent = 1 } },
//!
//! Every frame the render hook lays the elements out for the canvas of that frame (`Ctx.canvasSize`), so a
//! window of another size, or the view policy of `project.zon`, moves them with the canvas, and then draws
//! them. An element under another element (`ChildOf`) is placed in its parent's rectangle; any other element
//! is placed in the canvas. Parents draw before their children, and elements with the same parent in scene
//! order: by scene id, then the entities without one in the order they were made. On one entity the `Panel`
//! draws first, then the `Image`, then the `Label`. The layout and the drawing run in the render hook, not in
//! a system, so a paused world (`World.pause`) still shows its UI; systems that change the UI go in the
//! `.ui` set, which a pause leaves running.
//!
//! `Layout.of(w)` gives the rectangles of the last frame drawn, in canvas units.
const Assets = @import("../Assets.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const m = @import("../math.zig");
const reflect = @import("../scene/reflect.zig");
const registry = @import("../scene/registry.zig");
const scene_components = @import("../scene/components.zig");
const sprite2d = @import("../sprite2d.zig");
const std = @import("std");
const text = @import("../text.zig");
const transform = @import("../transform.zig");

const Color = m.Color;
const Entity = ecs.Entity;
const Rect = m.Rect;
const Vec2 = m.Vec2;
const v2 = m.v2;

/// The point of the parent's rectangle an element is placed at, and the point of the element that sits there.
pub const Anchor = enum {
    top_left,
    top,
    top_right,
    left,
    center,
    right,
    bottom_left,
    bottom,
    bottom_right,

    /// The point as a fraction of a rectangle's size: 0, 0 is the top left and 1, 1 the bottom right.
    pub fn fraction(a: Anchor) Vec2 {
        return switch (a) {
            .top_left => v2(0, 0),
            .top => v2(0.5, 0),
            .top_right => v2(1, 0),
            .left => v2(0, 0.5),
            .center => v2(0.5, 0.5),
            .right => v2(1, 0.5),
            .bottom_left => v2(0, 1),
            .bottom => v2(0.5, 1),
            .bottom_right => v2(1, 1),
        };
    }
};

/// Places an element. The element's `anchor` point sits on the same point of the parent's rectangle, moved by
/// `offset`: a `bottom_right` element with an offset of -16, -16 has its bottom right corner 16 units in from the
/// parent's. The parent's rectangle is that of the `UiNode` the entity's `ChildOf` names, or the canvas when it
/// names none. A `Panel`, `Image` or `Label` on an entity without a `UiNode` is placed as a `UiNode` with its
/// defaults.
pub const UiNode = struct {
    pub const scene_group = "UI";
    pub const scene_needs = .{ .install = @import("ui.zig"), .call = "ui.install" };
    pub const scene_hints = .{
        .offset = .{ .step = 1 },
        .size = .{ .min = 0, .step = 1 },
        .layer = .{ .pick = .layer },
    };
    /// The point of the element that sits on the same point of the parent's rectangle.
    anchor: Anchor = .top_left,
    /// Canvas units from the anchor point, y down.
    offset: Vec2 = .{},
    /// Width and height in canvas units. 0 on an axis takes the size of what the entity draws on it: the lines of its
    /// `Label` or the texels of its `Image` (its `region`, else the whole texture), whichever is larger.
    size: Vec2 = .{},
    /// The render graph layer the element draws into, a screen-space layer such as the `hud` of the
    /// `enginex init` templates. A name the graph lacks logs a warning and draws nothing.
    layer: []const u8 = "hud",
    /// false hides the element and every element under it.
    visible: bool = true,
};

pub const Filter = sprite2d.Filter;

/// Texels at each edge of a nine-slice texture that keep their size. The middle stretches to fill the rest.
pub const Slice = struct {
    left: f32 = 0,
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,

    fn isZero(s: Slice) bool {
        return s.left == 0 and s.top == 0 and s.right == 0 and s.bottom == 0;
    }
};

/// A filled rectangle over the element, with a border inside its edge. With a `texture` it draws the texture
/// instead of the plain colour, cut in nine by `slice`: the corners keep their size in canvas units (one texel to
/// one unit), the edges stretch along their length and the middle both ways.
pub const Panel = struct {
    pub const scene_group = "UI";
    pub const scene_hints = .{
        .border = .{ .min = 0, .step = 1 },
        .texture = .{ .asset = .texture },
    };
    /// The fill, or the tint of `texture`.
    color: Color = Color.rgba(0.08, 0.09, 0.12, 0.85),
    /// Canvas units of the border, drawn inside the element's rectangle. 0 draws none.
    border: f32 = 0,
    /// The colour of `border`.
    border_color: Color = .white,
    /// An image under the asset root; empty fills with `color`.
    texture: []const u8 = "",
    /// The edges of `texture` that do not stretch. All 0 stretches the whole texture.
    slice: Slice = .{},
    /// `nearest` reads whole texels, for sharp pixel art; `linear` blends them.
    filter: Filter = .nearest,
};

/// A texture over the element's rectangle, stretched to fill it.
pub const Image = struct {
    pub const scene_group = "UI";
    pub const scene_hints = .{
        .texture = .{ .asset = .texture },
    };
    /// An image under the asset root. An empty path draws nothing.
    texture: []const u8 = "",
    /// The part of the texture to draw, in texels from its top left. A rect with no area is the whole texture.
    /// Its size is the element's size on an axis whose `UiNode.size` is 0.
    region: Rect = .{},
    /// Multiplies the colour of the texels.
    color: Color = .white,
    /// `nearest` reads whole texels, for sharp pixel art; `linear` blends them.
    filter: Filter = .nearest,
};

/// How a `Label` places its text from top to bottom in the element.
pub const VAlign = enum { top, center, bottom };

/// Text in the element's rectangle. Lines split at `\n`; each is aligned on its own by `halign`, and the block of
/// lines by `valign`. The text is not wrapped or cut: a long line runs past the rectangle.
pub const Label = struct {
    pub const scene_group = "UI";
    pub const scene_hints = .{
        .font = .{ .asset = .font },
        .size = .{ .min = 1, .step = 1 },
        .outline_size = .{ .min = 0, .step = 0.5 },
    };
    /// The lines to draw, split at `\n`. Code changes it with `setText` or `print`, which give the label its own copy.
    text: []const u8 = "",
    /// A `.ttf` file under the asset root. Without one the label draws nothing.
    font: []const u8 = "",
    /// The height of a letter's em in canvas units.
    size: f32 = 24,
    /// The colour of the glyphs.
    color: Color = .white,
    /// Where each line sits from left to right in the element.
    halign: text.Align = .left,
    /// Where the block of lines sits from top to bottom in the element.
    valign: VAlign = .top,
    /// Canvas units of an outline around the glyphs. 0 draws none.
    outline_size: f32 = 0,
    /// The colour of the outline.
    outline_color: Color = .black,

    /// Gives the `Label` of `e` its own copy of `text`, which the world keeps until the text changes again or the
    /// entity goes; `text` may be a buffer the caller reuses. A copy of the entity, made by a spawn, a prefab, a paste
    /// or a duplicate, shows the same text until either of them changes. An entity without a `Label` is left as it is.
    pub fn setText(w: *ecs.World, e: Entity, value: []const u8) void {
        const l = w.get(Label, e) orelse return;
        if (std.mem.eql(u8, l.text, value)) return;
        const store = Texts.of(w);
        store.put(w, e, l, store.gpa.dupe(u8, value) catch @panic("oom"));
    }

    /// `setText` with the text formatted from `fmt` and `args`, as `std.fmt` formats them.
    pub fn print(w: *ecs.World, e: Entity, comptime fmt: []const u8, args: anytype) void {
        const l = w.get(Label, e) orelse return;
        const store = Texts.of(w);
        const value = store.gpa.print(fmt, args) catch @panic("oom");
        if (std.mem.eql(u8, l.text, value)) return store.gpa.free(value);
        store.put(w, e, l, value);
    }

    pub fn sceneNotes(l: *const Label, _: *ecs.World, _: Entity, out: *registry.Notes) void {
        if (l.font.len == 0) out.problem("no font: name a .ttf file", .{});
    }
};

comptime {
    reflect.validate(UiNode, "UiNode");
    reflect.validate(Panel, "Panel");
    reflect.validate(Image, "Image");
    reflect.validate(Label, "Label");
}

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ UiNode, Panel, Image, Label };

/// The texts that `Label.setText` and `Label.print` gave labels. A resource of the world.
pub const Texts = struct {
    gpa: std.mem.Allocator,
    owned: std.AutoHashMapUnmanaged(Entity.Bits, []u8) = .empty,
    retired: std.ArrayList([]u8) = .empty,
    /// Copies of component bytes the editor holds for an edit in progress (`Doc.takeBefore`); while there are any,
    /// no retired text is freed, since their `text` may name one.
    pins: usize = 0,

    pub fn of(w: *ecs.World) *Texts {
        if (w.resource(Texts)) |s| return s;
        w.insertResource(Texts{ .gpa = w.alloc });
        return w.resource(Texts).?;
    }

    pub fn deinit(s: *Texts) void {
        var it = s.owned.valueIterator();
        while (it.next()) |t| s.gpa.free(t.*);
        s.owned.deinit(s.gpa);
        for (s.retired.items) |t| s.gpa.free(t);
        s.retired.deinit(s.gpa);
    }

    /// The bytes the store holds: the owned texts and the retired ones not yet freed.
    pub fn bytes(s: *const Texts) usize {
        var n: usize = 0;
        var it = s.owned.valueIterator();
        while (it.next()) |t| n += t.len;
        for (s.retired.items) |t| n += t.len;
        return n;
    }

    fn put(s: *Texts, w: *ecs.World, e: Entity, l: *Label, value: []u8) void {
        const gop = s.owned.getOrPut(s.gpa, e.toBits()) catch @panic("oom");
        if (gop.found_existing) s.retired.append(s.gpa, gop.value_ptr.*) catch @panic("oom");
        gop.value_ptr.* = value;
        l.text = value;
        s.sweep(w);
    }

    fn sweep(s: *Texts, w: *ecs.World) void {
        var it = s.owned.iterator();
        while (it.next()) |kv| {
            const e = Entity.fromBits(kv.key_ptr.*);
            if (w.isAlive(e) and w.has(Label, e)) continue;
            s.retired.append(s.gpa, kv.value_ptr.*) catch @panic("oom");
            s.owned.removeByPtr(kv.key_ptr);
            it = s.owned.iterator();
        }
        if (s.pins > 0) return;
        var i: usize = 0;
        next: while (i < s.retired.items.len) {
            const t = s.retired.items[i];
            var labels = w.query(.{Label}).chunks();
            while (labels.next()) |ch| {
                for (ch.slice(Label)) |l| {
                    if (l.text.ptr == t.ptr and t.len > 0) {
                        i += 1;
                        continue :next;
                    }
                }
            }
            s.gpa.free(t);
            _ = s.retired.swapRemove(i);
        }
    }
};

/// Registers the render hook that lays out and draws every element. `enginex.installDefaults` calls it. Calling it
/// again does nothing.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    w.addRenderHook(.draw, drawHook);
}

/// Where the elements of a world were placed in the last frame drawn. A resource the render hook keeps.
pub const Layout = struct {
    gpa: std.mem.Allocator,
    /// The canvas size the elements were placed in, in canvas units.
    canvas: Vec2 = .{},
    /// The elements in draw order: every parent before its children.
    placed: std.ArrayList(Placed) = .empty,
    by_entity: std.AutoHashMapUnmanaged(Entity.Bits, u32) = .empty,
    found: std.ArrayList(Found) = .empty,
    order: std.ArrayList(u32) = .empty,
    stack: std.ArrayList(u32) = .empty,

    pub const Placed = struct {
        entity: Entity,
        /// The element's rectangle in canvas units, its edges on whole pixels.
        rect: Rect,
        /// The box of a `Label`'s lines: as wide as the longest line and a line height for each line. No area
        /// without a label or without its font.
        text: Rect = .{},
        /// The element and each element above it are visible.
        shown: bool,
    };

    const Found = struct {
        entity: Entity,
        key: u64,
        node: UiNode,
        parent: ?u32 = null,
        first_child: u32 = 0,
        children: u32 = 0,
    };

    /// Null before the first frame that drew the world.
    pub fn of(w: *ecs.World) ?*const Layout {
        return w.resource(Layout);
    }

    /// The element's rectangle in canvas units. Null for an entity that is not an element, or was not placed: one
    /// whose `ChildOf` chain loops.
    pub fn rect(l: *const Layout, e: Entity) ?Rect {
        const i = l.by_entity.get(e.toBits()) orelse return null;
        return l.placed.items[i].rect;
    }

    /// The box of the element's `Label` lines (`Placed.text`), null as for `rect`.
    pub fn textRect(l: *const Layout, e: Entity) ?Rect {
        const i = l.by_entity.get(e.toBits()) orelse return null;
        return l.placed.items[i].text;
    }

    pub fn deinit(l: *Layout) void {
        l.placed.deinit(l.gpa);
        l.by_entity.deinit(l.gpa);
        l.found.deinit(l.gpa);
        l.order.deinit(l.gpa);
        l.stack.deinit(l.gpa);
    }

    fn collect(l: *Layout, w: *ecs.World, T: type) void {
        var it = w.query(.{ T, ?scene_components.SceneId }).chunks();
        while (it.next()) |ch| {
            const ids = ch.slice(scene_components.SceneId);
            for (ch.entities(), 0..) |ent, i| {
                const gop = l.by_entity.getOrPut(l.gpa, ent.toBits()) catch @panic("oom");
                if (gop.found_existing) continue;
                gop.value_ptr.* = @intCast(l.found.items.len);
                const node = if (w.get(UiNode, ent)) |n| n.* else UiNode{};
                l.found.append(l.gpa, .{ .entity = ent, .key = sprite2d.orderKey(w, ent, if (ids.len > 0) ids[i].id else null), .node = node }) catch @panic("oom");
            }
        }
    }

    fn lessFound(found: []const Found, a: u32, b: u32) bool {
        const fa = found[a];
        const fb = found[b];
        const pa: u64 = if (fa.parent) |p| p + 1 else 0;
        const pb: u64 = if (fb.parent) |p| p + 1 else 0;
        if (pa != pb) return pa < pb;
        return fa.key < fb.key;
    }

    fn update(l: *Layout, o: struct { world: *ecs.World, assets: ?*Assets, canvas: Vec2, scale: f32 }) void {
        const w = o.world;
        l.canvas = o.canvas;
        l.found.clearRetainingCapacity();
        l.by_entity.clearRetainingCapacity();
        inline for (.{ UiNode, Panel, Image, Label }) |T| l.collect(w, T);
        for (l.found.items) |*f| {
            const c = w.get(transform.ChildOf, f.entity) orelse continue;
            if (c.parent.isNull() or c.parent.eql(f.entity)) continue;
            f.parent = l.by_entity.get(c.parent.toBits());
        }
        l.order.clearRetainingCapacity();
        for (0..l.found.items.len) |i| l.order.append(l.gpa, @intCast(i)) catch @panic("oom");
        std.mem.sort(u32, l.order.items, @as([]const Found, l.found.items), lessFound);
        var roots: u32 = 0;
        for (l.order.items, 0..) |fi, at| {
            const f = l.found.items[fi];
            const p = f.parent orelse {
                roots += 1;
                continue;
            };
            const parent = &l.found.items[p];
            if (parent.children == 0) parent.first_child = @intCast(at);
            parent.children += 1;
        }

        l.placed.clearRetainingCapacity();
        l.by_entity.clearRetainingCapacity();
        l.stack.clearRetainingCapacity();
        var r: u32 = roots;
        while (r > 0) : (r -= 1) l.stack.append(l.gpa, l.order.items[r - 1]) catch @panic("oom");
        const parent_of = l.gpa.alloc(?u32, l.found.items.len) catch @panic("oom");
        defer l.gpa.free(parent_of);
        @memset(parent_of, null);
        while (l.stack.pop()) |fi| {
            const f = l.found.items[fi];
            const at: u32 = @intCast(l.placed.items.len);
            const parent: ?Placed = if (parent_of[fi]) |pi| l.placed.items[pi] else null;
            const area: Rect = if (parent) |p| p.rect else .{ .size = o.canvas };
            const content = contentOf(w, o.assets, f.entity);
            const size = v2(if (f.node.size.x > 0) f.node.size.x else content.box.x, if (f.node.size.y > 0) f.node.size.y else content.box.y);
            const k = f.node.anchor.fraction();
            const pos = area.pos.add(area.size.mul(k)).add(f.node.offset).sub(size.mul(k));
            const box = snapped(.{ .pos = pos, .size = size }, o.scale);
            var placed: Placed = .{ .entity = f.entity, .rect = box, .shown = f.node.visible and (if (parent) |p| p.shown else true) };
            if (content.label) |lb| placed.text = textBox(lb, box, content.text);
            l.placed.append(l.gpa, placed) catch @panic("oom");
            l.by_entity.put(l.gpa, f.entity.toBits(), at) catch @panic("oom");
            var c = f.children;
            while (c > 0) : (c -= 1) {
                const child = l.order.items[f.first_child + c - 1];
                parent_of[child] = at;
                l.stack.append(l.gpa, child) catch @panic("oom");
            }
        }
    }
};

fn snapped(r: Rect, scale: f32) Rect {
    const k = @max(scale, 1e-6);
    const a = v2(@round(r.pos.x * k) / k, @round(r.pos.y * k) / k);
    const e = r.end();
    const b = v2(@round(e.x * k) / k, @round(e.y * k) / k);
    return .{ .pos = a, .size = b.sub(a) };
}

const Content = struct {
    box: Vec2 = .{},
    label: ?*const Label = null,
    text: Vec2 = .{},
};

fn fontOf(assets: ?*Assets, lb: *const Label) ?text.FontVar {
    if (lb.font.len == 0) return null;
    const a = assets orelse return null;
    return .{ .font = a.fonts.load(lb.font) };
}

fn contentOf(w: *ecs.World, assets: ?*Assets, e: Entity) Content {
    var c: Content = .{};
    if (w.get(Image, e)) |img| {
        if (img.texture.len > 0) {
            if (assets) |a| {
                const size = if (img.region.size.x > 0 and img.region.size.y > 0) img.region.size else a.texture(img.texture).size();
                c.box = size;
            }
        }
    }
    if (w.get(Label, e)) |lb| {
        c.label = lb;
        if (fontOf(assets, lb)) |fv| {
            var lines = std.mem.splitScalar(u8, lb.text, '\n');
            var n: f32 = 0;
            while (lines.next()) |ln| {
                c.text.x = @max(c.text.x, fv.measure(lb.size, ln));
                n += 1;
            }
            c.text.y = n * text.lineHeight(&fv, lb.size);
            c.box = v2(@max(c.box.x, c.text.x), @max(c.box.y, c.text.y));
        }
    }
    return c;
}

fn textBox(lb: *const Label, box: Rect, size: Vec2) Rect {
    const x = switch (lb.halign) {
        .left => box.pos.x,
        .center => box.pos.x + (box.size.x - size.x) * 0.5,
        .right => box.pos.x + box.size.x - size.x,
    };
    const y = switch (lb.valign) {
        .top => box.pos.y,
        .center => box.pos.y + (box.size.y - size.y) * 0.5,
        .bottom => box.pos.y + box.size.y - size.y,
    };
    return .{ .pos = v2(x, y), .size = size };
}

fn texels(cv: *gfx.Canvas, o: struct { tex: *const gfx.Texture, dst: Rect, src: Rect, color: Color, filter: Filter }) void {
    if (o.dst.size.x <= 0 or o.dst.size.y <= 0 or o.src.size.x <= 0 or o.src.size.y <= 0) return;
    const inset: f32 = if (o.filter == .linear) 0.5 else 0;
    const ix = @min(inset, o.src.size.x * 0.5);
    const iy = @min(inset, o.src.size.y * 0.5);
    const a = v2((o.src.pos.x + ix) / o.tex.w, (o.src.pos.y + iy) / o.tex.h);
    const b = v2((o.src.pos.x + o.src.size.x - ix) / o.tex.w, (o.src.pos.y + o.src.size.y - iy) / o.tex.h);
    const p = o.dst.pos;
    const e = o.dst.end();
    cv.quadWrap(.{ .tex = o.tex, .repeat = if (o.filter == .nearest) .clamp_nearest else .clamp, .p = .{ p, v2(e.x, p.y), e, v2(p.x, e.y) }, .uv = .{ a, v2(b.x, a.y), b, v2(a.x, b.y) }, .col = @splat(o.color) });
}

fn drawPanel(cv: *gfx.Canvas, assets: *Assets, p: *const Panel, r: Rect) void {
    if (p.texture.len == 0) {
        cv.rect(r, p.color);
    } else {
        const tex = assets.texture(p.texture);
        const whole: Rect = .{ .size = tex.size() };
        if (p.slice.isZero()) {
            texels(cv, .{ .tex = tex, .dst = r, .src = whole, .color = p.color, .filter = p.filter });
        } else {
            const s = p.slice;
            const kx = @min(1, r.size.x / @max(s.left + s.right, 1e-6));
            const ky = @min(1, r.size.y / @max(s.top + s.bottom, 1e-6));
            const e = r.end();
            const dx = [4]f32{ r.pos.x, r.pos.x + s.left * kx, e.x - s.right * kx, e.x };
            const dy = [4]f32{ r.pos.y, r.pos.y + s.top * ky, e.y - s.bottom * ky, e.y };
            const sx = [4]f32{ 0, s.left, tex.w - s.right, tex.w };
            const sy = [4]f32{ 0, s.top, tex.h - s.bottom, tex.h };
            for (0..3) |j| {
                for (0..3) |i| {
                    const dst = Rect.r(dx[i], dy[j], dx[i + 1] - dx[i], dy[j + 1] - dy[j]);
                    const src = Rect.r(sx[i], sy[j], sx[i + 1] - sx[i], sy[j + 1] - sy[j]);
                    texels(cv, .{ .tex = tex, .dst = dst, .src = src, .color = p.color, .filter = p.filter });
                }
            }
        }
    }
    if (p.border <= 0 or p.border_color.a <= 0) return;
    const b = @min(p.border, @min(r.size.x, r.size.y) * 0.5);
    const e = r.end();
    cv.rect(Rect.r(r.pos.x, r.pos.y, r.size.x, b), p.border_color);
    cv.rect(Rect.r(r.pos.x, e.y - b, r.size.x, b), p.border_color);
    cv.rect(Rect.r(r.pos.x, r.pos.y + b, b, r.size.y - 2 * b), p.border_color);
    cv.rect(Rect.r(e.x - b, r.pos.y + b, b, r.size.y - 2 * b), p.border_color);
}

fn drawHook(w: *ecs.World, _: f32) void {
    if (w.resource(Texts)) |t| t.sweep(w);
    const gx = gfx.Gfx.of(w) orelse return;
    const assets = Assets.of(w);
    const l = w.resource(Layout) orelse blk: {
        w.insertResource(Layout{ .gpa = w.alloc });
        break :blk w.resource(Layout).?;
    };
    l.update(.{ .world = w, .assets = assets, .canvas = gx.frame.canvas, .scale = gx.frame.scale });
    const loaded = assets orelse return;
    for (l.placed.items) |p| {
        if (!p.shown) continue;
        const node = if (w.get(UiNode, p.entity)) |n| n.* else UiNode{};
        const cv = gx.layer(node.layer);
        const was = cv.xf;
        cv.xf = .{};
        defer cv.xf = was;
        if (w.get(Panel, p.entity)) |panel| drawPanel(cv, loaded, panel, p.rect);
        if (w.get(Image, p.entity)) |img| {
            if (img.texture.len > 0) {
                const tex = loaded.texture(img.texture);
                const src: Rect = if (img.region.size.x > 0 and img.region.size.y > 0) img.region else .{ .size = tex.size() };
                texels(cv, .{ .tex = tex, .dst = p.rect, .src = src, .color = img.color, .filter = img.filter });
            }
        }
        if (w.get(Label, p.entity)) |lb| {
            const fv = fontOf(loaded, lb) orelse continue;
            const st: text.Style = .{ .font = &fv, .size = lb.size, .color = lb.color, .outline_size = lb.outline_size, .outline_color = lb.outline_color };
            _ = text.label(.{ .cv = cv, .st = st, .pos = v2(p.rect.pos.x, p.text.pos.y), .width = p.rect.size.x, .al = lb.halign, .s = lb.text });
        }
    }
}
