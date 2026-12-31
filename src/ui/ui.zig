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
//! A `Container` places its children in a column, a row or a grid instead of by their anchors. A `Button` takes
//! focus from the mouse and from the input actions `Navigation` names, and a pressed button sends a `Pressed`
//! event.
//!
//! `Layout.of(w)` gives the rectangles of the last frame drawn, in canvas units.
const Assets = @import("../Assets.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const input = @import("../input.zig");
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
    /// Width and height in canvas units. 0 on an axis takes the size of what the entity holds on it: the lines of its
    /// `Label`, the texels of its `Image` (its `region`, else the whole texture), or the children its `Container`
    /// places, whichever is larger.
    size: Vec2 = .{},
    /// The axes on which the element takes all the room it is given instead of `size`: the parent's width or height,
    /// or in a column or row `Container` the room its children leave on the main axis, shared between the children that
    /// fill it, and the whole inside on the other axis; in a grid, its cell.
    fill: Fill = .none,
    /// The render graph layer the element draws into, a screen-space layer such as the `hud` of the
    /// `enginex init` templates. A name the graph lacks logs a warning and draws nothing.
    layer: []const u8 = "hud",
    /// false hides the element and every element under it.
    visible: bool = true,
};

pub const Fill = enum {
    none,
    width,
    height,
    both,

    fn on(f: Fill, axis: Axis) bool {
        return switch (f) {
            .none => false,
            .width => axis == .x,
            .height => axis == .y,
            .both => true,
        };
    }
};

const Axis = enum { x, y };

fn along(v: Vec2, axis: Axis) f32 {
    return if (axis == .x) v.x else v.y;
}

fn setAlong(v: *Vec2, axis: Axis, value: f32) void {
    if (axis == .x) v.x = value else v.y = value;
}

pub const Filter = sprite2d.Filter;

/// Canvas units, or texels, at each edge of a rectangle.
pub const Edges = struct {
    left: f32 = 0,
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,

    fn isZero(s: Edges) bool {
        return s.left == 0 and s.top == 0 and s.right == 0 and s.bottom == 0;
    }

    fn low(s: Edges, axis: Axis) f32 {
        return if (axis == .x) s.left else s.top;
    }

    fn both(s: Edges, axis: Axis) f32 {
        return if (axis == .x) s.left + s.right else s.top + s.bottom;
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
    /// The texels at each edge of `texture` that keep their size; the middle stretches to fill the rest. All 0
    /// stretches the whole texture.
    slice: Edges = .{},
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

/// Text in the element's rectangle. Lines split at `\n`, and with `wrap` also between words; each line is aligned on
/// its own by `halign`, and the block of lines by `valign`. The text is not cut: a line too long for the rectangle,
/// or a word too long for a line, runs past it.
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
    /// Breaks lines between words so that each fits the element's width: its `UiNode.size.x`, the width it fills, or
    /// the width a `Container` gives it. A label whose width comes from its text has nothing to wrap to.
    wrap: bool = false,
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

pub const Arrange = enum {
    /// One under another, from the top.
    column,
    /// One beside another, from the left.
    row,
    /// In rows of `columns` cells, left to right and top to bottom. The cells share the container's width, which by
    /// default fits the widest child in each; each row is as high as its highest child, and the rows share any height
    /// the container has beyond that.
    grid,
};

/// Where a child sits across the line a `Container` places it on, or inside its grid cell.
pub const Align = enum {
    start,
    center,
    end,

    fn fraction(a: Align) f32 {
        return switch (a) {
            .start => 0,
            .center => 0.5,
            .end => 1,
        };
    }
};

/// Places the element's children, the elements whose `ChildOf` names it, in a column, a row or a grid inside its
/// rectangle, in scene order. A child's `anchor` and `offset` are not used. A child that is not `visible` takes no
/// room. A child takes its `UiNode.size`, the size of what it holds, or with `fill` all the room it is given.
pub const Container = struct {
    pub const scene_group = "UI";
    pub const scene_hints = .{
        .spacing = .{ .min = 0, .step = 1 },
        .columns = .{ .min = 1, .when = .{ .arrange = .{.grid} } },
    };
    arrange: Arrange = .column,
    /// Canvas units between two children, and between two rows of a grid.
    spacing: f32 = 0,
    /// Canvas units between the element's edge and its children.
    padding: Edges = .{},
    /// Where a child sits across a column or a row, or in its grid cell.
    child_align: Align = .start,
    /// The cells in a row of a `grid`.
    columns: u32 = 2,
};

/// The colours a `Button` gives the `Panel` and the `Label` of its entity in one state.
pub const Look = struct {
    color: Color,
    border_color: Color,
    text_color: Color,
};

/// Makes the element a button. The focused button is the one the mouse last moved over or the input actions of
/// `Navigation` moved to; the accept action or a click presses it, and a pressed button sends a `Pressed` event with
/// its `name`. Its look colours the entity's `Panel` and `Label` while it is in that state.
pub const Button = struct {
    pub const scene_group = "UI";
    pub const scene_hints = .{
        .normal_look = .{ .group = "Looks" },
        .focused_look = .{ .group = "Looks" },
        .pressed_look = .{ .group = "Looks" },
        .disabled_look = .{ .group = "Looks" },
    };
    /// What `Pressed.name` says.
    name: []const u8 = "",
    /// A disabled button takes no focus and is not pressed.
    disabled: bool = false,
    normal_look: Look = .{ .color = Color.rgb(0.165, 0.188, 0.251), .border_color = Color.rgb(0.353, 0.392, 0.471), .text_color = Color.rgb(0.91, 0.89, 0.839) },
    focused_look: Look = .{ .color = Color.rgb(0.235, 0.29, 0.4), .border_color = Color.rgb(0.949, 0.824, 0.478), .text_color = Color.rgb(1, 1, 1) },
    pressed_look: Look = .{ .color = Color.rgb(0.949, 0.824, 0.478), .border_color = Color.rgb(1, 1, 1), .text_color = Color.rgb(0.102, 0.114, 0.149) },
    disabled_look: Look = .{ .color = Color.rgb(0.133, 0.145, 0.18), .border_color = Color.rgb(0.227, 0.247, 0.298), .text_color = Color.rgb(0.424, 0.439, 0.502) },
};

/// The event a pressed `Button` sends: `ecs.Events(Pressed)`, which `install` adds.
pub const Pressed = struct {
    entity: Entity,
    /// The button's `name`, valid while the event is.
    name: []const u8,
};

/// The input actions that move the focus between buttons and press the focused one, by the names `project.zon` gives
/// them. A resource of the world, `Navigation.of(w)`; a game changes the names to its own. A direction moves the focus
/// to the button ahead of the focused one with the least distance ahead plus twice the distance to the side; with no
/// button focused it goes to the first button in draw order.
pub const Navigation = struct {
    up: []const u8 = "up",
    down: []const u8 = "down",
    left: []const u8 = "left",
    right: []const u8 = "right",
    accept: []const u8 = "accept",

    pub fn of(w: *ecs.World) *Navigation {
        if (w.resource(Navigation)) |n| return n;
        w.insertResource(Navigation{});
        return w.resource(Navigation).?;
    }
};

/// Which button has the focus. A resource of the world, `Focus.of(w)`.
pub const Focus = struct {
    gpa: std.mem.Allocator,
    /// The focused button, null when none has the focus.
    entity: ?Entity = null,
    pressed: ?Entity = null,
    pressed_until: f64 = 0,
    held: ?Entity = null,
    mouse: ?Vec2 = null,
    mouse_down: bool = false,
    seen_updates: std.ArrayList(u64) = .empty,
    /// Copies of the names of pressed buttons, which `Pressed.name` points at. Each is freed in the second run of
    /// `navigate` after the one that sent its event, when the event queue has dropped the event.
    names: std.ArrayList(struct { text: []u8, sent: u64 }) = .empty,
    runs: u64 = 0,

    const press_seconds = 0.15;

    pub fn of(w: *ecs.World) *Focus {
        if (w.resource(Focus)) |f| return f;
        w.insertResource(Focus{ .gpa = w.alloc });
        return w.resource(Focus).?;
    }

    pub fn deinit(f: *Focus) void {
        f.seen_updates.deinit(f.gpa);
        for (f.names.items) |n| f.gpa.free(n.text);
        f.names.deinit(f.gpa);
    }

    fn dropOldNames(f: *Focus) void {
        f.runs += 1;
        var i: usize = 0;
        while (i < f.names.items.len) {
            if (f.names.items[i].sent + 2 <= f.runs) {
                f.gpa.free(f.names.items[i].text);
                _ = f.names.orderedRemove(i);
            } else i += 1;
        }
    }

    /// Gives `e` the focus, or takes it from every button with null.
    pub fn set(f: *Focus, e: ?Entity) void {
        f.entity = e;
    }

    fn lookOf(f: *const Focus, w: *ecs.World, e: Entity, b: *const Button) Look {
        if (b.disabled) return b.disabled_look;
        const pressing = if (f.held) |h| h.eql(e) else false;
        const flash = if (f.pressed) |p| p.eql(e) and w.time().real_elapsed < f.pressed_until else false;
        if (pressing or flash) return b.pressed_look;
        if (f.entity) |fe| if (fe.eql(e)) return b.focused_look;
        return b.normal_look;
    }

    fn press(f: *Focus, w: *ecs.World, e: Entity) void {
        const b = w.get(Button, e) orelse return;
        f.entity = e;
        f.pressed = e;
        f.pressed_until = w.time().real_elapsed + press_seconds;
        const q = w.resource(ecs.Events(Pressed)) orelse return;
        const name = f.gpa.dupe(u8, b.name) catch @panic("oom");
        f.names.append(f.gpa, .{ .text = name, .sent = f.runs }) catch @panic("oom");
        q.send(.{ .entity = e, .name = name });
    }
};

comptime {
    reflect.validate(UiNode, "UiNode");
    reflect.validate(Panel, "Panel");
    reflect.validate(Image, "Image");
    reflect.validate(Label, "Label");
    reflect.validate(Container, "Container");
    reflect.validate(Button, "Button");
}

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ UiNode, Panel, Image, Label, Container, Button };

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

/// Registers the render hook that lays out and draws every element, the `Pressed` events and the system of the
/// `.ui` set that moves the focus and presses buttons. `enginex.installDefaults` calls it. Calling it again does
/// nothing.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    w.addEvents(Pressed);
    w.addSystemIn(.update, .ui, "ui.navigate", navigate);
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
    items: std.ArrayList(Item) = .empty,
    lines: std.ArrayList([]const u8) = .empty,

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

    const Item = struct {
        entity: Entity,
        node: UiNode,
        container: ?Container,
        parent: ?u32,
        first: ?u32 = null,
        last: ?u32 = null,
        next: ?u32 = null,
        shown: bool,
        by_parent: bool = false,
        want: Vec2 = .{},
        size: Vec2 = .{},
        pos: Vec2 = .{},
    };

    /// Null before the first frame that drew the world.
    pub fn of(w: *ecs.World) ?*const Layout {
        return w.resource(Layout);
    }

    /// How the element was placed. Null for an entity that is not an element, or was not placed: one whose `ChildOf`
    /// chain loops.
    pub fn find(l: *const Layout, e: Entity) ?Placed {
        const i = l.by_entity.get(e.toBits()) orelse return null;
        return l.placed.items[i];
    }

    /// The element's rectangle in canvas units, null as for `find`.
    pub fn rect(l: *const Layout, e: Entity) ?Rect {
        return if (l.find(e)) |p| p.rect else null;
    }

    /// The box of the element's `Label` lines (`Placed.text`), null as for `find`.
    pub fn textRect(l: *const Layout, e: Entity) ?Rect {
        return if (l.find(e)) |p| p.text else null;
    }

    pub fn deinit(l: *Layout) void {
        l.placed.deinit(l.gpa);
        l.by_entity.deinit(l.gpa);
        l.found.deinit(l.gpa);
        l.order.deinit(l.gpa);
        l.stack.deinit(l.gpa);
        l.items.deinit(l.gpa);
        l.lines.deinit(l.gpa);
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
        inline for (.{ UiNode, Panel, Image, Label, Container, Button }) |T| l.collect(w, T);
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

        l.items.clearRetainingCapacity();
        l.stack.clearRetainingCapacity();
        var r: u32 = roots;
        while (r > 0) : (r -= 1) l.stack.append(l.gpa, l.order.items[r - 1]) catch @panic("oom");
        const slot_of = l.gpa.alloc(?u32, l.found.items.len) catch @panic("oom");
        defer l.gpa.free(slot_of);
        @memset(slot_of, null);
        while (l.stack.pop()) |fi| {
            const f = l.found.items[fi];
            const at: u32 = @intCast(l.items.items.len);
            const parent: ?u32 = if (f.parent) |pf| slot_of[pf] else null;
            const shown = f.node.visible and (if (parent) |p| l.items.items[p].shown else true);
            l.items.append(l.gpa, .{ .entity = f.entity, .node = f.node, .container = if (w.get(Container, f.entity)) |c| c.* else null, .parent = parent, .shown = shown }) catch @panic("oom");
            slot_of[fi] = at;
            if (parent) |p| {
                const pi = &l.items.items[p];
                if (pi.last) |last| l.items.items[last].next = at else pi.first = at;
                pi.last = at;
            }
            var c = f.children;
            while (c > 0) : (c -= 1) l.stack.append(l.gpa, l.order.items[f.first_child + c - 1]) catch @panic("oom");
        }

        inline for (.{ Axis.x, Axis.y }) |axis| {
            var i = l.items.items.len;
            while (i > 0) {
                i -= 1;
                const want = l.wantOf(.{ .world = w, .assets = o.assets, .at = @intCast(i), .axis = axis });
                setAlong(&l.items.items[i].want, axis, want);
            }
            for (l.items.items, 0..) |*it, at| {
                if (!it.by_parent) {
                    const area: Rect = if (it.parent) |p| .{ .pos = l.items.items[p].pos, .size = l.items.items[p].size } else .{ .size = o.canvas };
                    const size = if (it.node.fill.on(axis)) along(area.size, axis) else along(it.want, axis);
                    const k = along(it.node.anchor.fraction(), axis);
                    setAlong(&it.size, axis, size);
                    setAlong(&it.pos, axis, along(area.pos, axis) + along(area.size, axis) * k + along(it.node.offset, axis) - size * k);
                }
                if (it.container) |c| l.arrange(.{ .at = @intCast(at), .c = c, .axis = axis });
            }
        }

        l.placed.clearRetainingCapacity();
        l.by_entity.clearRetainingCapacity();
        for (l.items.items, 0..) |it, at| {
            const box = snapped(.{ .pos = it.pos, .size = it.size }, o.scale);
            var placed: Placed = .{ .entity = it.entity, .rect = box, .shown = it.shown };
            if (w.get(Label, it.entity)) |lb| {
                if (fontOf(o.assets, lb)) |fv| {
                    const block = l.wrapLines(.{ .fv = &fv, .lb = lb, .width = box.size.x });
                    placed.text = textBox(lb, box, block);
                }
            }
            l.placed.append(l.gpa, placed) catch @panic("oom");
            l.by_entity.put(l.gpa, it.entity.toBits(), @intCast(at)) catch @panic("oom");
        }
    }

    fn wrapLines(l: *Layout, o: struct { fv: *const text.FontVar, lb: *const Label, width: f32 }) Vec2 {
        l.lines.clearRetainingCapacity();
        var widest: f32 = 0;
        var paragraphs = std.mem.splitScalar(u8, o.lb.text, '\n');
        while (paragraphs.next()) |para| {
            if (!o.lb.wrap) {
                l.lines.append(l.gpa, para) catch @panic("oom");
                widest = @max(widest, o.fv.measure(o.lb.size, para));
                continue;
            }
            var start: usize = 0;
            var end: usize = 0;
            var i: usize = 0;
            while (i <= para.len) {
                const word_end = std.mem.findScalarPos(u8, para, i, ' ') orelse para.len;
                const fits = end == start or o.fv.measure(o.lb.size, para[start..word_end]) <= o.width + 1e-3;
                if (!fits) {
                    l.lines.append(l.gpa, para[start..end]) catch @panic("oom");
                    widest = @max(widest, o.fv.measure(o.lb.size, para[start..end]));
                    start = i;
                }
                end = word_end;
                i = word_end + 1;
            }
            l.lines.append(l.gpa, para[start..end]) catch @panic("oom");
            widest = @max(widest, o.fv.measure(o.lb.size, para[start..end]));
        }
        return v2(widest, @as(f32, @floatFromInt(l.lines.items.len)) * text.lineHeight(o.fv, o.lb.size));
    }

    fn wantOf(l: *Layout, o: struct { world: *ecs.World, assets: ?*Assets, at: u32, axis: Axis }) f32 {
        const it = l.items.items[o.at];
        const fixed = along(it.node.size, o.axis);
        if (fixed > 0) return fixed;
        var want: f32 = 0;
        if (it.container) |c| want = l.contentOf(.{ .at = o.at, .c = c, .axis = o.axis });
        if (o.world.get(Image, it.entity)) |img| {
            if (img.texture.len > 0) {
                if (o.assets) |a| {
                    const size = if (img.region.size.x > 0 and img.region.size.y > 0) img.region.size else a.texture(img.texture).size();
                    want = @max(want, along(size, o.axis));
                }
            }
        }
        if (o.world.get(Label, it.entity)) |lb| {
            if (fontOf(o.assets, lb)) |fv| {
                const width: f32 = if (o.axis == .x) std.math.inf(f32) else it.size.x;
                want = @max(want, along(l.wrapLines(.{ .fv = &fv, .lb = lb, .width = width }), o.axis));
            }
        }
        return want;
    }

    fn contentOf(l: *const Layout, o: struct { at: u32, c: Container, axis: Axis }) f32 {
        const main: Axis = if (o.c.arrange == .row) .x else .y;
        var n: u32 = 0;
        var sum: f32 = 0;
        var most: f32 = 0;
        var row_most: f32 = 0;
        var rows_sum: f32 = 0;
        const cols = @max(o.c.columns, 1);
        var child = l.items.items[o.at].first;
        while (child) |ch| : (child = l.items.items[ch].next) {
            const it = l.items.items[ch];
            if (!it.node.visible) continue;
            const want = along(it.want, o.axis);
            sum += want;
            most = @max(most, want);
            row_most = @max(row_most, want);
            n += 1;
            if (n % cols == 0) {
                rows_sum += row_most;
                row_most = 0;
            }
        }
        if (n == 0) return o.c.padding.both(o.axis);
        const gaps = @as(f32, @floatFromInt(n - 1)) * o.c.spacing;
        const inner = switch (o.c.arrange) {
            .column, .row => if (o.axis == main) sum + gaps else most,
            .grid => blk: {
                const used: u32 = @min(cols, n);
                if (o.axis == .x) break :blk @as(f32, @floatFromInt(used)) * most + @as(f32, @floatFromInt(used - 1)) * o.c.spacing;
                const rows = (n + cols - 1) / cols;
                if (n % cols != 0) rows_sum += row_most;
                break :blk rows_sum + @as(f32, @floatFromInt(rows - 1)) * o.c.spacing;
            },
        };
        return inner + o.c.padding.both(o.axis);
    }

    fn arrange(l: *Layout, o: struct { at: u32, c: Container, axis: Axis }) void {
        const box = l.items.items[o.at];
        const lo = along(box.pos, o.axis) + o.c.padding.low(o.axis);
        const room = @max(along(box.size, o.axis) - o.c.padding.both(o.axis), 0);
        const a = o.c.child_align.fraction();
        var n: u32 = 0;
        var fills: u32 = 0;
        var fixed: f32 = 0;
        var child = box.first;
        while (child) |ch| : (child = l.items.items[ch].next) {
            const it = &l.items.items[ch];
            it.by_parent = true;
            if (!it.node.visible) {
                setAlong(&it.size, o.axis, 0);
                setAlong(&it.pos, o.axis, lo);
                continue;
            }
            n += 1;
            if (it.node.fill.on(o.axis)) fills += 1 else fixed += along(it.want, o.axis);
        }
        if (n == 0) return;
        const gaps = @as(f32, @floatFromInt(n - 1)) * o.c.spacing;
        const main: Axis = if (o.c.arrange == .row) .x else .y;
        if (o.c.arrange != .grid) {
            const share = if (fills > 0) @max(room - fixed - gaps, 0) / @as(f32, @floatFromInt(fills)) else 0;
            var cursor = lo;
            child = box.first;
            while (child) |ch| : (child = l.items.items[ch].next) {
                const it = &l.items.items[ch];
                if (!it.node.visible) continue;
                const fill = it.node.fill.on(o.axis);
                if (o.axis == main) {
                    const size = if (fill) share else along(it.want, o.axis);
                    setAlong(&it.size, o.axis, size);
                    setAlong(&it.pos, o.axis, cursor);
                    cursor += size + o.c.spacing;
                } else {
                    const size = if (fill) room else along(it.want, o.axis);
                    setAlong(&it.size, o.axis, size);
                    setAlong(&it.pos, o.axis, lo + (room - size) * a);
                }
            }
            return;
        }
        const cols = @max(o.c.columns, 1);
        const rows = (n + cols - 1) / cols;
        var cells: [2]f32 = .{ 0, 0 };
        var heights: std.ArrayList(f32) = .empty;
        defer heights.deinit(l.gpa);
        if (o.axis == .x) {
            const used: u32 = @min(cols, n);
            cells[0] = (room - @as(f32, @floatFromInt(used - 1)) * o.c.spacing) / @as(f32, @floatFromInt(used));
        } else {
            heights.appendNTimes(l.gpa, 0, rows) catch @panic("oom");
            var k: u32 = 0;
            child = box.first;
            while (child) |ch| : (child = l.items.items[ch].next) {
                const it = l.items.items[ch];
                if (!it.node.visible) continue;
                heights.items[k / cols] = @max(heights.items[k / cols], it.want.y);
                k += 1;
            }
            var total: f32 = @as(f32, @floatFromInt(rows - 1)) * o.c.spacing;
            for (heights.items) |h| total += h;
            const extra = @max(room - total, 0) / @as(f32, @floatFromInt(rows));
            for (heights.items) |*h| h.* += extra;
        }
        var k: u32 = 0;
        var row_at = lo;
        child = box.first;
        while (child) |ch| : (child = l.items.items[ch].next) {
            const it = &l.items.items[ch];
            if (!it.node.visible) continue;
            const col = k % cols;
            const row = k / cols;
            if (o.axis == .y and col == 0 and row > 0) row_at += heights.items[row - 1] + o.c.spacing;
            const cell = if (o.axis == .x) cells[0] else heights.items[row];
            const at = if (o.axis == .x) lo + @as(f32, @floatFromInt(col)) * (cells[0] + o.c.spacing) else row_at;
            const size = if (it.node.fill.on(o.axis)) cell else along(it.want, o.axis);
            setAlong(&it.size, o.axis, size);
            setAlong(&it.pos, o.axis, at + (cell - size) * a);
            k += 1;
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

fn fontOf(assets: ?*Assets, lb: *const Label) ?text.FontVar {
    if (lb.font.len == 0) return null;
    const a = assets orelse return null;
    return .{ .font = a.fonts.load(lb.font) };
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
    const focus = w.resource(Focus);
    for (l.placed.items) |p| {
        if (!p.shown) continue;
        const node = if (w.get(UiNode, p.entity)) |n| n.* else UiNode{};
        const cv = gx.layer(node.layer);
        const was = cv.xf;
        cv.xf = .{};
        defer cv.xf = was;
        const look: ?Look = if (w.get(Button, p.entity)) |b| (if (focus) |f| f.lookOf(w, p.entity, b) else b.normal_look) else null;
        if (w.get(Panel, p.entity)) |panel| {
            var shown = panel.*;
            if (look) |lk| {
                shown.color = lk.color;
                shown.border_color = lk.border_color;
            }
            drawPanel(cv, loaded, &shown, p.rect);
        }
        if (w.get(Image, p.entity)) |img| {
            if (img.texture.len > 0) {
                const tex = loaded.texture(img.texture);
                const src: Rect = if (img.region.size.x > 0 and img.region.size.y > 0) img.region else .{ .size = tex.size() };
                texels(cv, .{ .tex = tex, .dst = p.rect, .src = src, .color = img.color, .filter = img.filter });
            }
        }
        if (w.get(Label, p.entity)) |lb| {
            const fv = fontOf(loaded, lb) orelse continue;
            const st: text.Style = .{ .font = &fv, .size = lb.size, .color = if (look) |lk| lk.text_color else lb.color, .outline_size = lb.outline_size, .outline_color = lb.outline_color };
            _ = l.wrapLines(.{ .fv = &fv, .lb = lb, .width = p.rect.size.x });
            const lh = text.lineHeight(&fv, lb.size);
            for (l.lines.items, 0..) |line, n| {
                const lw = fv.measure(lb.size, line);
                const x = switch (lb.halign) {
                    .left => p.rect.pos.x,
                    .center => p.rect.pos.x + (p.rect.size.x - lw) * 0.5,
                    .right => p.rect.pos.x + p.rect.size.x - lw,
                };
                _ = text.drawLine(cv, st, v2(x, p.text.pos.y + @as(f32, @floatFromInt(n)) * lh), line, null);
            }
        }
    }
}

fn navigate(w: *ecs.World) void {
    const f = Focus.of(w);
    f.dropOldNames();
    const layout = Layout.of(w) orelse return;
    var buttons: std.ArrayList(struct { e: Entity, r: Rect }) = .empty;
    defer buttons.deinit(f.gpa);
    for (layout.placed.items) |p| {
        if (!p.shown) continue;
        const b = w.get(Button, p.entity) orelse continue;
        if (b.disabled) continue;
        buttons.append(f.gpa, .{ .e = p.entity, .r = p.rect }) catch @panic("oom");
    }
    const focused: ?usize = if (f.entity) |fe| for (buttons.items, 0..) |b, i| {
        if (b.e.eql(fe)) break i;
    } else null else null;
    if (focused == null) f.entity = null;

    if (w.resource(input.State)) |st| {
        if (gfx.Gfx.of(w)) |gx| {
            const at = gx.canvasPoint(st.mousePos());
            const hover: ?Entity = for (buttons.items) |b| {
                if (b.r.hasPoint(at)) break b.e;
            } else null;
            const moved = if (f.mouse) |last| !last.eql(at) else true;
            if (moved and hover != null) f.entity = hover;
            f.mouse = at;
            const down = st.mouseDown(0);
            if (down and !f.mouse_down) {
                if (hover) |h| {
                    f.held = h;
                    f.press(w, h);
                }
            }
            if (!down) f.held = null;
            f.mouse_down = down;
        }
    }

    const actions = w.resource(input.Actions) orelse return;
    while (f.seen_updates.items.len < actions.maps.len) f.seen_updates.append(f.gpa, 0) catch @panic("oom");
    defer for (actions.maps, f.seen_updates.items[0..actions.maps.len]) |map, *seen| {
        seen.* = map.updates.*;
    };
    const nav = Navigation.of(w);
    const Pressing = struct {
        fn by(a: *const input.Actions, seen: []const u64, name: []const u8) bool {
            const ref = a.find(name) orelse return false;
            const map = a.maps[ref.map];
            return map.just_pressed[ref.index] and map.updates.* != seen[ref.map];
        }
    };
    const seen = f.seen_updates.items;
    const dirs = [_]struct { name: []const u8, d: Vec2 }{
        .{ .name = nav.up, .d = v2(0, -1) },   .{ .name = nav.down, .d = v2(0, 1) },
        .{ .name = nav.left, .d = v2(-1, 0) }, .{ .name = nav.right, .d = v2(1, 0) },
    };
    for (dirs) |dir| {
        if (!Pressing.by(actions, seen, dir.name)) continue;
        if (buttons.items.len == 0) break;
        const from_i = for (buttons.items, 0..) |b, i| {
            if (f.entity) |fe| if (b.e.eql(fe)) break i;
        } else {
            f.entity = buttons.items[0].e;
            break;
        };
        const from = buttons.items[from_i].r.center();
        var best: ?Entity = null;
        var best_score = std.math.inf(f32);
        for (buttons.items, 0..) |b, i| {
            if (i == from_i) continue;
            const d = b.r.center().sub(from);
            const ahead = d.dot(dir.d);
            if (ahead <= 0) continue;
            const across = @abs(d.x * dir.d.y - d.y * dir.d.x);
            const score = ahead + 2 * across;
            if (score < best_score) {
                best_score = score;
                best = b.e;
            }
        }
        if (best) |b| f.entity = b;
        break;
    }
    if (Pressing.by(actions, seen, nav.accept)) {
        if (f.entity) |fe| f.press(w, fe);
    }
}
