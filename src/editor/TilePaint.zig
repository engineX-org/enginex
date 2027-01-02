//! The tile tools of the 2D Scene view and the Tile Palette panel. With a tool on, a left press in
//! the Scene view changes the cells of the primary's `TileMap2D`: the brush and the eraser while the
//! pointer moves, the line and the rectangle when the button is let go, the fill at the press. A
//! stroke is one undo step. Cells outside the map are left alone, and no tool makes the map larger.
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const fixed_text = @import("../fixed_text.zig");
const ig = @import("ig.zig");
const keys = @import("shortcuts.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tilemap2d = @import("../tilemap2d.zig");
const widgets = @import("widgets.zig");
const c = ig.c;

const Editor = @import("Editor.zig");
const Stamp = @import("Stamp.zig");
const TilePaint = @This();
const Cell = tilemap2d.Cell;
const Map = tilemap2d.Map;
const Vec2 = m.Vec2;

pub const Tool = enum {
    brush,
    line,
    rect,
    fill,
    erase,
    pick,

    pub fn shortcut(t: Tool) keys.Shortcut {
        return switch (t) {
            .brush => .tile_brush,
            .line => .tile_line,
            .rect => .tile_rect,
            .fill => .tile_fill,
            .erase => .tile_erase,
            .pick => .tile_pick,
        };
    }

    pub fn title(t: Tool) []const u8 {
        return switch (t) {
            .brush => "Brush",
            .line => "Line",
            .rect => "Rectangle",
            .fill => "Fill",
            .erase => "Erase",
            .pick => "Pick",
        };
    }

    /// What the tool does, with its shortcut and modifiers, written into `buf`.
    pub fn tip(t: Tool, buf: []u8) [:0]const u8 {
        var kb: [16]u8 = undefined;
        var fb: [16]u8 = undefined;
        var zb: [16]u8 = undefined;
        const key = t.shortcut().label(&kb);
        const erase = keys.Modifier.erase.name();
        const flip = keys.Shortcut.tile_flip.label(&fb);
        const turn = keys.Shortcut.tile_turn.label(&zb);
        return switch (t) {
            .brush => ig.labelf(buf, "Brush ({s}). Click or drag in the Scene view to put the picked tile in every cell the pointer crosses. A picked block of tiles goes down whole, and a drag repeats it side by side. {s} flips what is picked and {s} turns it. Hold {s} at the press to erase.", .{ key, flip, turn, erase }),
            .line => ig.labelf(buf, "Line ({s}). Press, drag and let go to put the picked tile in a straight line of cells. A picked block is repeated along the line, a block apart. {s} flips what is picked and {s} turns it. Hold {s} at the press to erase.", .{ key, flip, turn, erase }),
            .rect => ig.labelf(buf, "Rectangle ({s}). Press, drag and let go to fill a rectangle of cells with the picked tile. A picked block repeats across it from the cell of the press. {s} flips what is picked and {s} turns it. Hold {s} at the press for the outline only, and {s} to erase.", .{ key, flip, turn, keys.Modifier.outline.name(), erase }),
            .fill => ig.labelf(buf, "Fill ({s} while a tile tool is on). Click a cell to put the picked tile in it and in the cells joined to it that hold the same tile the same way round. A picked block repeats across them from the clicked cell. {s} flips what is picked and {s} turns it. Hold {s} to empty them.", .{ key, flip, turn, erase }),
            .erase => ig.labelf(buf, "Erase ({s}). Click or drag to empty every cell the pointer crosses.", .{key}),
            .pick => ig.labelf(buf, "Pick ({s}). Click a cell to make its tile the picked tile, flipped and turned as it is there. The brush is on after the click.", .{key}),
        };
    }
};

const Stroke = struct {
    sid: u32,
    entry: usize,
    before: doc_mod.Bytes,
    tool: Tool,
    value: u16,
    outline: bool,
    from: Cell,
    last: Cell,

    fn label(st: Stroke) []const u8 {
        if (st.value == tilemap2d.empty) return "Erase tiles";
        return switch (st.tool) {
            .brush, .erase, .pick => "Paint tiles",
            .line => "Tile line",
            .rect => "Tile rectangle",
            .fill => "Fill tiles",
        };
    }
};

const Line = struct {
    at: Cell,
    to: Cell,
    dx: i32,
    dy: i32,
    err: i32,
    done: bool = false,

    fn init(a: Cell, b: Cell) Line {
        const dx: i32 = @intCast(@abs(b.x - a.x));
        const dy: i32 = @intCast(@abs(b.y - a.y));
        return .{ .at = a, .to = b, .dx = dx, .dy = -dy, .err = dx - dy };
    }

    fn next(l: *Line) ?Cell {
        if (l.done) return null;
        const out = l.at;
        if (out.x == l.to.x and out.y == l.to.y) {
            l.done = true;
            return out;
        }
        const twice = 2 * l.err;
        if (twice >= l.dy) {
            l.err += l.dy;
            l.at.x += if (l.to.x > out.x) 1 else -1;
        }
        if (twice <= l.dx) {
            l.err += l.dx;
            l.at.y += if (l.to.y > out.y) 1 else -1;
        }
        return out;
    }
};

/// What a click on a tile of the Tile Palette does.
pub const Mode = enum {
    /// Makes the tile the picked tile.
    pick,
    /// Changes the `collision` of the tile and writes the tile set file.
    collision,
    /// Turns the `one_way` of the tile on or off and writes the tile set file.
    one_way,
    /// Turns the `trigger` of the tile on or off and writes the tile set file.
    trigger,

    fn title(md: Mode) [:0]const u8 {
        return switch (md) {
            .pick => "Pick",
            .collision => "Collision",
            .one_way => "One-way",
            .trigger => "Trigger",
        };
    }

    fn tip(md: Mode) [:0]const u8 {
        return switch (md) {
            .pick => "",
            .collision => "Click a tile to change what of it blocks bodies: nothing, then the whole tile, then its lower half. A tile with another rect keeps it. Each click changes the line of the tile in the tile set file and is one undo step. The red areas block.",
            .one_way => "Click a tile to make it a platform, or an ordinary tile again. A character passes a platform from below and lands on its top edge. The platform is the collision of the tile, or the whole tile when it has none. A trigger tile stops being one. Each click changes the line of the tile in the tile set file and is one undo step. The blue areas are platforms.",
            .trigger => "Click a tile to make it a trigger, or an ordinary tile again. A trigger blocks nothing and sends the trigger events of the map's entity. Its area is the collision of the tile, or the whole tile when it has none. A platform tile stops being one. Each click changes the line of the tile in the tile set file and is one undo step. The green areas are triggers.",
        };
    }

    fn label(md: Mode) []const u8 {
        return switch (md) {
            .pick => "",
            .collision => "Tile collision",
            .one_way => "Tile one-way",
            .trigger => "Tile trigger",
        };
    }
};

const NewSet = struct {
    image: [200]u8 = undefined,
    image_len: usize = 0,
    path: [200:0]u8 = @splat(0),
    size: [2]c_int = .{ 16, 16 },
    margin: c_int = 0,
    spacing: c_int = 0,

    fn file(ns: *const NewSet, atlas: []const u8) tilemap2d.TileSetFile {
        return .{ .atlas = atlas, .tile_size = .{ @intCast(ns.size[0]), @intCast(ns.size[1]) }, .margin = @intCast(ns.margin), .spacing = @intCast(ns.spacing) };
    }
};

const Target = struct { sid: u32, e: ecs.Entity, map: *const tilemap2d.TileMap2D };

const dim = ig.v4(0.7, 0.7, 0.75, 1);
const red = ig.v4(1, 0.45, 0.4, 1);
const col_bounds = ig.col32(255, 255, 255, 70);
const col_cell = ig.col32(255, 255, 255, 60);
const col_picked = ig.col32(255, 220, 60, 255);
const col_solid = ig.col32(255, 70, 60, 120);
const col_one_way = ig.col32(70, 150, 255, 140);
const col_trigger = ig.col32(70, 220, 110, 120);
const lower_half: m.Rect = .{ .pos = .{ .x = 0, .y = 0.5 }, .size = .{ .x = 1, .y = 0.5 } };
const tile_gap: f32 = 2;

/// The tool that is on, or null while the Scene view selects.
tool: ?Tool = null,
/// The tile the brush, line, rectangle and fill put down: an index of the tile set, or
/// `tilemap2d.empty`.
tile: u16 = 0,
/// Tiles across and down of the picked block in the tile set, whose top left tile is `tile`.
block: [2]u16 = .{ 1, 1 },
/// How the picked block is flipped and turned: each tile of it, and where the tiles sit in it.
orient: tilemap2d.Orient = .{},
/// The tile of the Tile Palette that a press began on, while the drag that picks a block lasts.
drag_from: ?u16 = null,
/// Why the fields of the Tile Palette refused the last edit; empty after one they took.
refused: [200]u8 = undefined,
refused_len: usize = 0,
mode: Mode = .pick,
new_set: NewSet = .{},
stroke: ?Stroke = null,
/// Points per texel of the tiles in the Tile Palette.
zoom: f32 = 3,
/// Where the last frame drew the tools (`tool:<tag>`) and the tiles (`tile:<index>`) of the Tile
/// Palette, and the tooltip of the hovered tile.
marks: widgets.State = .{},

/// Whether the world holds a `TileMap2D`.
pub fn present(w: *ecs.World) bool {
    var it = w.query(.{tilemap2d.TileMap2D}).chunks();
    while (it.next()) |ch| {
        if (ch.slice(tilemap2d.TileMap2D).len > 0) return true;
    }
    return false;
}

/// Turns `tool` on, and the stamp tool and the scatter brush off. A stroke in progress ends first,
/// as its own undo step.
pub fn use(s: *TilePaint, o: struct { ed: *Editor, tool: Tool }) void {
    s.endStroke(o.ed);
    o.ed.stamp.stop(o.ed);
    o.ed.scatter.stop(o.ed);
    s.tool = o.tool;
}

/// Back to the select tool. A stroke in progress ends as its own undo step.
pub fn stop(s: *TilePaint, ed: *Editor) void {
    s.endStroke(ed);
    s.tool = null;
}

/// The line the Scene view shows while a tool is on, written into `buf`; empty while none is.
pub fn note(s: *const TilePaint, buf: []u8) []const u8 {
    const tool = s.tool orelse return "";
    var kb: [16]u8 = undefined;
    var fb: [16]u8 = undefined;
    var zb: [16]u8 = undefined;
    return ig.labelf(buf, "   tiles: {s} ({s} ends, {s} flips, {s} turns)", .{ tool.title(), keys.Shortcut.select_tool.label(&kb), keys.Shortcut.tile_flip.label(&fb), keys.Shortcut.tile_turn.label(&zb) });
}

/// Cells across and down of the picked block as it is turned.
fn span(s: *const TilePaint) Cell {
    const odd = s.orient.turns % 2 == 1;
    return .{ .x = s.block[if (odd) 1 else 0], .y = s.block[if (odd) 0 else 1] };
}

/// The tile at column `i` and row `j` of the picked block as it is flipped and turned, in a tile set
/// with `columns` tiles in a row.
fn tileAt(s: *const TilePaint, o: struct { columns: u32, i: i32, j: i32 }) u16 {
    var x = o.i;
    var y = o.j;
    var wide = s.span().x;
    var high = s.span().y;
    for (0..s.orient.turns) |_| {
        const was = x;
        x = y;
        y = wide - 1 - was;
        std.mem.swap(i32, &wide, &high);
    }
    if (s.orient.flip) x = wide - 1 - x;
    return @intCast(@as(i64, s.tile) + x + y * @as(i64, o.columns));
}

/// Puts in `cell` the tile of the picked block that falls on it when the block repeats from `anchor`.
fn put(s: *const TilePaint, o: struct { map: Map, cell: Cell, anchor: Cell }) void {
    const size = s.span();
    const tile = s.tileAt(.{ .columns = o.map.tile_set.columns, .i = @mod(o.cell.x - o.anchor.x, size.x), .j = @mod(o.cell.y - o.anchor.y, size.y) });
    o.map.put(.{ .x = o.cell.x, .y = o.cell.y, .tile = tile, .orient = s.orient });
}

/// What the brush and the line do at `cell` of a stroke that began at `from`: empty it, or put down the
/// whole picked block on the grid of blocks that starts at `from`.
fn dab(s: *const TilePaint, o: struct { map: Map, from: Cell, cell: Cell, erases: bool }) void {
    if (o.erases) return o.map.set(o.cell.x, o.cell.y, tilemap2d.empty);
    const size = s.span();
    const anchor: Cell = .{ .x = o.cell.x - @mod(o.cell.x - o.from.x, size.x), .y = o.cell.y - @mod(o.cell.y - o.from.y, size.y) };
    var j: i32 = 0;
    while (j < size.y) : (j += 1) {
        var i: i32 = 0;
        while (i < size.x) : (i += 1) s.put(.{ .map = o.map, .cell = .{ .x = anchor.x + i, .y = anchor.y + j }, .anchor = anchor });
    }
}

fn target(ed: *Editor) ?Target {
    const sid = ed.doc.primary() orelse return null;
    const e = ed.doc.entity(sid) orelse return null;
    const map = ed.doc.world().get(tilemap2d.TileMap2D, e) orelse return null;
    return .{ .sid = sid, .e = e, .map = map };
}

/// One frame of the tools in the 2D Scene view; does nothing while no tool is on. `at` is the world
/// point under the pointer, or null while the pointer moves the camera. A left press with `hovered`
/// starts a stroke on the `TileMap2D` of the primary, and the stroke ends when the button is let go.
/// The Console says why when the primary has no `TileMap2D` or its tile set does not load, and
/// nothing changes then.
pub fn paint(s: *TilePaint, o: struct { ed: *Editor, at: ?Vec2, hovered: bool }) void {
    const ed = o.ed;
    const doc = &ed.doc;
    const tool = s.tool orelse return;
    if (s.stroke != null and (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !doc.editable())) s.endStroke(ed);
    const p = o.at orelse return;
    const w = doc.world();
    if (s.stroke) |*st| {
        const e = doc.entity(st.sid) orelse return s.endStroke(ed);
        const map = Map.of(w, e) orelse return s.endStroke(ed);
        const cell = map.cellAt(p) orelse return;
        if (st.tool == .brush or st.tool == .erase) {
            var line: Line = .init(st.last, cell);
            while (line.next()) |at| s.dab(.{ .map = map, .from = st.from, .cell = at, .erases = st.value == tilemap2d.empty });
        }
        st.last = cell;
        return;
    }
    if (!o.hovered or !c.igIsMouseClicked(c.ImGuiMouseButton_Left) or !doc.editable()) return;
    const t = target(ed) orelse return ed.console.warn("tile paint: select an entity with a TileMap2D, then paint", .{});
    const map = Map.of(w, t.e) orelse {
        const sets = tilemap2d.TileSets.of(w);
        const why = if (t.map.tile_set.len == 0) "it names no tile set" else sets.failure(t.map.tile_set) orelse "its tile set does not load";
        return ed.console.warn("tile paint: #{d} is not painted: {s}", .{ t.sid, why });
    };
    const cell = map.cellAt(p) orelse return ed.console.warn("tile paint: #{d} is not painted: it has no cell under the pointer, as with a scale of 0", .{t.sid});
    if (tool == .pick) {
        s.tile = map.get(cell.x, cell.y);
        s.block = .{ 1, 1 };
        s.orient = map.orient(cell.x, cell.y);
        s.tool = .brush;
        return;
    }
    const value = if (tool == .erase or keys.Modifier.erase.held()) tilemap2d.empty else s.tile;
    const last = @as(u32, s.tile) + (s.block[0] - 1) + (s.block[1] - 1) * map.tile_set.columns;
    if (value != tilemap2d.empty and (last >= map.tile_set.count or s.tile % map.tile_set.columns + s.block[0] > map.tile_set.columns)) {
        return ed.console.warn("tile paint: tile {d} is not in {s}, which holds {d} tiles", .{ last, map.tile_set.path, map.tile_set.count });
    }
    const entry = doc.entryIndex("TileMap2D") orelse return ed.report("tile paint", error.NoSuchComponent);
    const before = doc.takeBefore(t.e, entry) catch |err| return ed.report("tile paint", err);
    s.stroke = .{ .sid = t.sid, .entry = entry, .before = before, .tool = tool, .value = value, .outline = keys.Modifier.outline.held(), .from = cell, .last = cell };
    switch (tool) {
        .brush, .erase => s.dab(.{ .map = map, .from = cell, .cell = cell, .erases = value == tilemap2d.empty }),
        .fill => {
            var cells: std.ArrayList(Cell) = .empty;
            defer cells.deinit(ed.gpa);
            map.joined(.{ .gpa = ed.gpa, .x = cell.x, .y = cell.y, .out = &cells });
            for (cells.items) |at| {
                if (value == tilemap2d.empty) map.set(at.x, at.y, value) else s.put(.{ .map = map, .cell = at, .anchor = cell });
            }
            s.endStroke(ed);
        },
        .line, .rect, .pick => {},
    }
}

fn endStroke(s: *TilePaint, ed: *Editor) void {
    const st = s.stroke orelse return;
    s.stroke = null;
    defer ed.doc.freeBytes(st.before);
    const e = ed.doc.entity(st.sid) orelse return;
    if (Map.of(ed.doc.world(), e)) |map| switch (st.tool) {
        .line => {
            var line: Line = .init(st.from, st.last);
            while (line.next()) |at| s.dab(.{ .map = map, .from = st.from, .cell = at, .erases = st.value == tilemap2d.empty });
        },
        .rect => {
            const lo: Cell = .{ .x = @max(@min(st.from.x, st.last.x), 0), .y = @max(@min(st.from.y, st.last.y), 0) };
            const hi: Cell = .{ .x = @min(@max(st.from.x, st.last.x), @as(i32, @intCast(map.grid.columns)) - 1), .y = @min(@max(st.from.y, st.last.y), @as(i32, @intCast(map.grid.rows)) - 1) };
            var y = lo.y;
            while (y <= hi.y) : (y += 1) {
                var x = lo.x;
                while (x <= hi.x) : (x += 1) {
                    const edge = x == @min(st.from.x, st.last.x) or x == @max(st.from.x, st.last.x) or y == @min(st.from.y, st.last.y) or y == @max(st.from.y, st.last.y);
                    if (st.outline and !edge) continue;
                    if (st.value == tilemap2d.empty) map.set(x, y, st.value) else s.put(.{ .map = map, .cell = .{ .x = x, .y = y }, .anchor = st.from });
                }
            }
        },
        .brush, .erase, .fill, .pick => {},
    };
    ed.report("tile paint", ed.doc.commit(.{ .sid = st.sid, .entry = st.entry, .before = st.before, .merge = false, .label = st.label() }));
    ed.report("tile paint", ed.doc.closeEdit());
}

fn corners(ed: *const Editor, map: Map, lo: Vec2, hi: Vec2) [4]ig.ImVec2 {
    var out: [4]ig.ImVec2 = undefined;
    for ([4]Vec2{ lo, m.v2(hi.x, lo.y), hi, m.v2(lo.x, hi.y) }, &out) |p, *at| at.* = ed.viewport.scene.toScreen(ed.viewport.cam, map.toWorld(p));
    return out;
}

/// Draws what the tool that is on would do, on the draw list `dl` of the 2D Scene view: the edge of
/// the map, the picked tile in the cell under the pointer, and the cells of the line or rectangle
/// being pulled. `at` and `hovered` are as for `paint`.
pub fn overlay(s: *const TilePaint, o: struct { ed: *Editor, dl: *c.ImDrawList, at: ?Vec2, hovered: bool }) void {
    const ed = o.ed;
    const tool = s.tool orelse return;
    if (!ed.doc.editable()) return;
    const sid = if (s.stroke) |st| st.sid else (target(ed) orelse return).sid;
    const map = Map.of(ed.doc.world(), ed.doc.entity(sid) orelse return) orelse return;
    const edge = corners(ed, map, m.v2(0, 0), m.v2(@floatFromInt(map.grid.columns), @floatFromInt(map.grid.rows)));
    c.ImDrawList_AddQuadEx(o.dl, edge[0], edge[1], edge[2], edge[3], col_bounds, 1);
    const p = o.at orelse return;
    if (s.stroke == null and !o.hovered) return;
    const cell = if (s.stroke) |st| st.last else map.cellAt(p) orelse return;
    const erases = if (s.stroke) |st| st.value == tilemap2d.empty else tool == .erase or (tool != .pick and keys.Modifier.erase.held());
    const col = if (erases) Stamp.col_erase else Stamp.col_place;
    var lo = cell;
    var hi = cell;
    if (s.stroke) |st| switch (st.tool) {
        .line => {
            var line: Line = .init(st.from, cell);
            while (line.next()) |at| {
                const q = corners(ed, map, m.v2(@floatFromInt(at.x), @floatFromInt(at.y)), m.v2(@floatFromInt(at.x + 1), @floatFromInt(at.y + 1)));
                c.ImDrawList_AddQuadEx(o.dl, q[0], q[1], q[2], q[3], col, 2);
            }
            return;
        },
        .rect => {
            lo = .{ .x = @min(st.from.x, cell.x), .y = @min(st.from.y, cell.y) };
            hi = .{ .x = @max(st.from.x, cell.x), .y = @max(st.from.y, cell.y) };
            if (st.outline and hi.x - lo.x >= 2 and hi.y - lo.y >= 2) {
                const q = corners(ed, map, m.v2(@floatFromInt(lo.x + 1), @floatFromInt(lo.y + 1)), m.v2(@floatFromInt(hi.x), @floatFromInt(hi.y)));
                c.ImDrawList_AddQuadEx(o.dl, q[0], q[1], q[2], q[3], col, 2);
            }
        },
        .brush, .fill, .erase, .pick => {},
    };
    const tex = ed.run_assets.texture(map.tile_set.file.atlas);
    const shows = s.stroke == null and !erases and tool != .pick and s.tile < map.tile_set.count;
    if (shows) hi = .{ .x = cell.x + s.span().x - 1, .y = cell.y + s.span().y - 1 };
    if (shows and tex.view.id != 0) {
        var j: i32 = 0;
        while (j < s.span().y) : (j += 1) {
            var i: i32 = 0;
            while (i < s.span().x) : (i += 1) {
                const r = map.tile_set.rect(s.tileAt(.{ .columns = map.tile_set.columns, .i = i, .j = j }));
                const at = corners(ed, map, m.v2(@floatFromInt(cell.x + i), @floatFromInt(cell.y + j)), m.v2(@floatFromInt(cell.x + i + 1), @floatFromInt(cell.y + j + 1)));
                var uv: [4]ig.ImVec2 = undefined;
                for ([4]Vec2{ m.v2(0, 0), m.v2(1, 0), m.v2(1, 1), m.v2(0, 1) }, &uv) |corner, *out| {
                    const from = r.pos.add(s.orient.source(corner).mul(r.size));
                    out.* = ig.v2(from.x / tex.w, from.y / tex.h);
                }
                c.ImDrawList_AddImageQuadEx(o.dl, ig.imageRef(tex.view), at[0], at[1], at[2], at[3], uv[0], uv[1], uv[2], uv[3], ig.col32(255, 255, 255, 170));
            }
        }
    }
    const q = corners(ed, map, m.v2(@floatFromInt(lo.x), @floatFromInt(lo.y)), m.v2(@floatFromInt(hi.x + 1), @floatFromInt(hi.y + 1)));
    c.ImDrawList_AddQuadEx(o.dl, q[0], q[1], q[2], q[3], col, 2);
}

pub fn toolbar(s: *TilePaint, ed: *Editor) void {
    var lb: [64]u8 = undefined;
    var tb: [640]u8 = undefined;
    const label = if (s.tool) |t| ig.labelf(&lb, "Tiles: {s}", .{t.title()}) else ig.labelf(&lb, "Tiles", .{});
    c.igSetNextItemWidth(160);
    const open = c.igBeginCombo("##tool_tiles", label.ptr, 0);
    if (c.igIsItemHovered(0)) {
        var kb: [16]u8 = undefined;
        c.igSetTooltip(ig.labelf(&tb, "Paint the cells of the selected TileMap2D with the tile picked in the Tile Palette. {s}, Select, Move, Rotate or Scale ends it.", .{keys.Shortcut.select_tool.label(&kb)}).ptr);
    }
    if (!open) return;
    defer c.igEndCombo();
    for (std.enums.values(Tool)) |t| {
        var kb: [16]u8 = undefined;
        var ob: [64]u8 = undefined;
        if (c.igSelectableEx(ig.labelf(&ob, "{s} ({s})", .{ t.title(), t.shortcut().label(&kb) }).ptr, s.tool == t, 0, ig.v2(0, 0))) s.use(.{ .ed = ed, .tool = t });
        if (c.igIsItemHovered(0)) c.igSetTooltip(t.tip(&tb).ptr);
    }
}

/// The New tile set... button of a `tile_set` field of the Inspector, and its popup: an image, the
/// size of a tile and the name of the file. Create writes the `.tileset` file and returns its path
/// below the asset root, which is valid until the next call. `key` names the field in the marks of
/// the Inspector.
pub fn newSet(s: *TilePaint, o: struct { ed: *Editor, key: []const u8 }) ?[]const u8 {
    const ed = o.ed;
    const marks = &ed.inspector.marks;
    const ns = &s.new_set;
    if (marks.smallButton("new_tile_set:{s}", .{o.key}, "New tile set...")) {
        ns.* = .{};
        _ = c.igOpenPopup("new_tile_set", 0);
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("Make a .tileset file from an image and the size of a tile, and name it here.");
    if (!c.igBeginPopup("new_tile_set", 0)) return null;
    defer c.igEndPopup();
    const image = ns.image[0..ns.image_len];
    var lb: [240]u8 = undefined;
    const shown = if (image.len == 0) "Choose an image..." else image;
    if (marks.button("tile_set_image", .{}, ig.labelf(&lb, "{s}###image", .{shown}))) _ = c.igOpenPopup("new_tile_set_image", 0);
    if (c.igBeginPopup("new_tile_set_image", 0)) {
        if (ed.assets.pick(ed, .texture, &.{}, image)) |chosen| {
            ns.image_len = @min(chosen.len, ns.image.len);
            @memcpy(ns.image[0..ns.image_len], chosen[0..ns.image_len]);
            const stem = chosen[0 .. chosen.len - std.Io.Dir.path.extension(chosen).len];
            _ = std.mem.printSentinel(&ns.path, "{s}{s}", .{ stem, data_files.tileset }, 0) catch {
                ns.path[0] = 0;
            };
            c.igCloseCurrentPopup();
        }
        c.igEndPopup();
    }
    inline for (
        .{ "Tile width", "Tile height", "Margin", "Spacing" },
        .{ "tile_set_w", "tile_set_h", "tile_set_margin", "tile_set_spacing" },
        .{ &ns.size[0], &ns.size[1], &ns.margin, &ns.spacing },
        .{ "Texels of a tile.", "Texels of a tile.", "Texels around the tiles at the edge of the image.", "Texels between two tiles of the image." },
    ) |label, key, value, tip| {
        c.igSetNextItemWidth(90);
        _ = c.igInputIntEx(label, value, 0, 0, 0);
        marks.mark(key, .{});
        if (c.igIsItemHovered(0)) c.igSetTooltip(tip);
    }
    c.igSetNextItemWidth(260);
    _ = c.igInputText("File", &ns.path, ns.path.len, 0);
    marks.mark("tile_set_path", .{});
    const path = std.mem.sliceTo(&ns.path, 0);
    const picked = ns.image[0..ns.image_len];
    var mb: [400]u8 = undefined;
    const problem: ?[:0]const u8 = why: {
        if (picked.len == 0) break :why "Choose the image of the tiles.";
        if (!ed.run_assets.files.has(picked)) break :why ig.labelf(&mb, "The asset folder has no {s}.", .{picked});
        if (ns.size[0] < 1 or ns.size[1] < 1) break :why "A tile is at least 1 x 1 texels.";
        if (ns.margin < 0 or ns.spacing < 0) break :why "The margin and the spacing are 0 or more texels.";
        const tex = ed.run_assets.texture(picked).size();
        const columns, const rows = ns.file(picked).grid(tex);
        if (columns == 0 or rows == 0) break :why ig.labelf(&mb, "{s} is {d} x {d} texels and holds no tile of {d} x {d}.", .{ picked, tex.x, tex.y, ns.size[0], ns.size[1] });
        const named = path.len > data_files.tileset.len and std.mem.endsWith(u8, path, data_files.tileset) and path[0] != '/' and std.mem.find(u8, path, "..") == null;
        if (!named) break :why "The file needs a name below the asset folder that ends in " ++ data_files.tileset ++ ".";
        if (ed.run_assets.files.has(path)) break :why ig.labelf(&mb, "{s} is there already. Choose it with the ... button.", .{path});
        ig.textColoredf(dim, "{d} x {d} tiles", .{ columns, rows });
        break :why null;
    };
    if (problem) |text| ig.textColoredf(red, "{s}", .{text});
    c.igBeginDisabled(problem != null);
    defer c.igEndDisabled();
    if (!marks.button("tile_set_create", .{}, "Create")) return null;
    const file = ns.file(picked);
    var out: std.Io.Writer.Allocating = .init(ed.gpa);
    defer out.deinit();
    file.write(&out.writer) catch {
        ed.report("new tile set", error.OutOfMemory);
        return null;
    };
    var full: [1024]u8 = undefined;
    ed.doc.writeFile(.{ .path = fileio.pathIn(&full, ed.doc.assetRoot(), path) orelse return null, .bytes = out.written() }) catch |err| {
        ed.report("new tile set", err);
        return null;
    };
    ed.doc.retryFailedLoads();
    c.igCloseCurrentPopup();
    return path;
}

/// The Tile Palette panel: the tools, and the tile set of the primary's `TileMap2D` cut into its
/// tiles. A click on a tile makes it the picked tile and turns the brush on unless the line, the
/// rectangle or the fill is. A drag over tiles picks the block of tiles between the press and the
/// pointer. A new pick is not flipped and not turned. The fields above the tiles edit the tile set and
/// the picked tile: see `setFields` and `tileFields`. With Collision on, a click changes the `collision` of the tile instead:
/// none, then the whole tile, then its lower half, and a tile with another rect keeps it. With
/// One-way or Trigger on, a click turns that flag of the tile on or off and the other flag off. Each
/// change rewrites the entry of the tile in the tile set file as one undo step. A hovered tile shows
/// its index, name, value, collision, `walkable`, `one_way` and `trigger`.
pub fn draw(s: *TilePaint, ed: *Editor) void {
    if (!ed.beginPanel(.{ .panel = .tile_palette, .flags = c.ImGuiWindowFlags_NoFocusOnAppearing })) return;
    defer c.igEnd();
    s.marks.begin();
    c.igBeginDisabled(!ed.doc.editable());
    defer c.igEndDisabled();
    var tb: [640]u8 = undefined;
    for (std.enums.values(Tool)) |t| {
        const on = s.tool == t;
        var lb: [32]u8 = undefined;
        if (on) c.igPushStyleColor(c.ImGuiCol_Button, c.igGetColorU32(c.ImGuiCol_ButtonActive));
        if (s.marks.smallButton("tool:{s}", .{@tagName(t)}, ig.labelf(&lb, "{s}", .{t.title()}))) s.use(.{ .ed = ed, .tool = t });
        if (on) c.igPopStyleColor();
        if (c.igIsItemHovered(0)) c.igSetTooltip(t.tip(&tb).ptr);
        c.igSameLine();
    }
    c.igSetNextItemWidth(70);
    _ = c.igDragFloatEx("##tile_zoom", &s.zoom, 0.05, 0.5, 16, "%.1fx", c.ImGuiSliderFlags_AlwaysClamp);
    if (c.igIsItemHovered(0)) c.igSetTooltip("Points per texel of the tiles below.");
    for ([_]Mode{ .collision, .one_way, .trigger }) |md| {
        c.igSameLine();
        const on = s.mode == md;
        if (on) c.igPushStyleColor(c.ImGuiCol_Button, c.igGetColorU32(c.ImGuiCol_ButtonActive));
        if (s.marks.smallButton("mode:{s}", .{@tagName(md)}, md.title())) s.mode = if (on) .pick else md;
        if (on) c.igPopStyleColor();
        if (c.igIsItemHovered(0)) s.marks.showTip(md.tip());
    }
    const t = target(ed) orelse return ig.textColoredf(dim, "Select an entity with a TileMap2D to see its tile set.", .{});
    const sets = tilemap2d.TileSets.of(ed.doc.world());
    const ts = sets.get(t.map.tile_set) orelse {
        if (t.map.tile_set.len == 0) return ig.textColoredf(red, "The TileMap2D names no tile set. Its tile_set field in the Inspector has New tile set...", .{});
        return ig.textColoredf(red, "{s}", .{sets.failure(t.map.tile_set) orelse "The tile set does not load."});
    };
    c.igSameLine();
    const way: []const u8 = switch (@as(u3, s.orient.turns) * 2 + @intFromBool(s.orient.flip)) {
        0 => "",
        1 => ", flipped",
        2 => ", turned 90",
        3 => ", flipped, turned 90",
        4 => ", turned 180",
        5 => ", flipped, turned 180",
        6 => ", turned 270",
        7 => ", flipped, turned 270",
    };
    if (ts.tile(s.tile)) |picked| {
        if (s.block[0] * s.block[1] == 1) ig.textColoredf(dim, "tile {d} {s}{s}", .{ s.tile, picked.name, way }) else ig.textColoredf(dim, "{d} x {d} tiles from {d}{s}", .{ s.block[0], s.block[1], s.tile, way });
    } else ig.textColoredf(dim, "no tile", .{});
    s.marks.mark("picked", .{});
    if (s.setFields(.{ .ed = ed, .set = ts })) |edit| return s.change(.{ .ed = ed, .set = ts, .what = .{ .field = edit.field }, .label = edit.label });
    if (ts.tile(s.tile)) |picked| {
        if (s.tileFields(picked)) |edit| return s.change(.{ .ed = ed, .set = ts, .what = .{ .tile = edit.tile }, .label = edit.label });
    }
    if (s.refused_len != 0) {
        ig.textColoredf(red, "{s}", .{s.refused[0..s.refused_len]});
        s.marks.mark("tile_refused", .{});
    }
    const tex = ed.run_assets.texture(ts.file.atlas);
    const size = ts.tileSize().scale(s.zoom);
    _ = c.igBeginChild("##tiles", ig.v2(0, 0), 0, c.ImGuiWindowFlags_HorizontalScrollbar);
    defer c.igEndChild();
    const origin = c.igGetCursorScreenPos();
    const dl = c.igGetWindowDrawList();
    const step = ig.v2(size.x + tile_gap, size.y + tile_gap);
    const set_rows = (ts.count + ts.columns - 1) / ts.columns;
    c.igDummy(ig.v2(tile_gap + step.x * @as(f32, @floatFromInt(ts.columns)), tile_gap + step.y * @as(f32, @floatFromInt(set_rows))));
    const shown = c.igGetWindowSize();
    const first_col: usize = @intFromFloat(@floor(c.igGetScrollX() / step.x));
    const first_row: usize = @intFromFloat(@floor(c.igGetScrollY() / step.y));
    const end_col = @min(ts.columns, first_col + @as(usize, @intFromFloat(@ceil(shown.x / step.x))) + 1);
    const end_row = @min(set_rows, first_row + @as(usize, @intFromFloat(@ceil(shown.y / step.y))) + 1);
    var changed: ?u16 = null;
    var dragged_to: ?u16 = null;
    for (first_row..@max(first_row, end_row)) |at_row| for (first_col..@max(first_col, end_col)) |at_col| {
        const i = at_row * ts.columns + at_col;
        if (i >= ts.count) break;
        const index: u16 = @intCast(i);
        const col: f32 = @floatFromInt(at_col);
        const row: f32 = @floatFromInt(at_row);
        const lo = ig.v2(origin.x + tile_gap + col * (size.x + tile_gap), origin.y + tile_gap + row * (size.y + tile_gap));
        const hi = ig.v2(lo.x + size.x, lo.y + size.y);
        c.igSetCursorScreenPos(lo);
        c.igPushIDInt(@intCast(i));
        const hit = c.igInvisibleButton("##tile", ig.v2(size.x, size.y), 0);
        c.igPopID();
        s.marks.mark("tile:{d}", .{i});
        if (tex.view.id != 0) {
            const r = ts.rect(index);
            c.ImDrawList_AddImageEx(dl, ig.imageRef(tex.view), lo, hi, ig.v2(r.pos.x / tex.w, r.pos.y / tex.h), ig.v2(r.end().x / tex.w, r.end().y / tex.h), ig.col32(255, 255, 255, 255));
        } else c.ImDrawList_AddRectEx(dl, lo, hi, col_cell, 0, 1, 0);
        const in_block = s.tile != tilemap2d.empty and at_col >= s.tile % ts.columns and at_col < s.tile % ts.columns + s.block[0] and at_row >= s.tile / ts.columns and at_row < s.tile / ts.columns + s.block[1];
        if (in_block) c.ImDrawList_AddRectEx(dl, ig.v2(lo.x - 1, lo.y - 1), ig.v2(hi.x + 1, hi.y + 1), col_picked, 0, 2, 0);
        if (s.mode == .pick and c.igIsItemActivated()) {
            s.drag_from = index;
            s.orient = .{};
            s.refused_len = 0;
        }
        if (s.drag_from != null and c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenBlockedByActiveItem)) dragged_to = index;
        const marked: ?m.Rect = switch (s.mode) {
            .pick => null,
            .collision => switch (ts.tiles[i].collision) {
                .none => null,
                .full => .{ .size = .{ .x = 1, .y = 1 } },
                .rect => |r| r,
            },
            .one_way => if (ts.tiles[i].one_way) ts.tiles[i].area() else null,
            .trigger => if (ts.tiles[i].trigger) ts.tiles[i].area() else null,
        };
        if (marked) |r| c.ImDrawList_AddRectFilledEx(dl, ig.v2(lo.x + r.pos.x * size.x, lo.y + r.pos.y * size.y), ig.v2(lo.x + r.end().x * size.x, lo.y + r.end().y * size.y), switch (s.mode) {
            .pick, .collision => col_solid,
            .one_way => col_one_way,
            .trigger => col_trigger,
        }, 0, 0);
        if (hit) switch (s.mode) {
            .pick => {},
            .collision => switch (ts.tiles[i].collision) {
                .none, .full => changed = index,
                .rect => |r| if (r.eql(lower_half)) {
                    changed = index;
                },
            },
            .one_way, .trigger => changed = index,
        };
        if (c.igIsItemHovered(0)) {
            const tile = &ts.tiles[i];
            var cb: [160]u8 = undefined;
            const collision: []const u8 = switch (tile.collision) {
                .none => "none",
                .full => "full",
                .rect => |r| if (s.mode == .collision and !r.eql(lower_half))
                    ig.labelf(&cb, "rect {d} {d} {d} {d}, a rect of its own that a click leaves as it is and the fields above change", .{ r.pos.x, r.pos.y, r.size.x, r.size.y })
                else
                    ig.labelf(&cb, "rect {d} {d} {d} {d}", .{ r.pos.x, r.pos.y, r.size.x, r.size.y }),
            };
            s.marks.showTip(ig.labelf(&tb, "tile {d}\nname {s}\nvalue {d}\ncollision {s}\nwalkable {s}\none-way {s}\ntrigger {s}", .{ i, if (tile.name.len > 0) tile.name else "(none)", tile.value, collision, if (tile.walkable) "yes" else "no", if (tile.one_way) "yes" else "no", if (tile.trigger) "yes" else "no" }));
        }
    };
    if (s.drag_from) |from| {
        if (dragged_to) |to| {
            const x0 = @min(from % ts.columns, to % ts.columns);
            const y0 = @min(from / ts.columns, to / ts.columns);
            s.tile = @intCast(y0 * ts.columns + x0);
            s.block = .{ @intCast(@max(from % ts.columns, to % ts.columns) - x0 + 1), @intCast(@max(from / ts.columns, to / ts.columns) - y0 + 1) };
        }
        if (!c.igIsMouseDown(c.ImGuiMouseButton_Left)) {
            s.drag_from = null;
            const keeps = if (s.tool) |held| held == .brush or held == .line or held == .rect or held == .fill else false;
            if (!keeps) s.use(.{ .ed = ed, .tool = .brush });
        }
    }
    var tile = ts.tiles[changed orelse return];
    switch (s.mode) {
        .pick => return,
        .collision => tile.collision = switch (tile.collision) {
            .none => .full,
            .full => .{ .rect = lower_half },
            .rect => .none,
        },
        .one_way => {
            tile.one_way = !tile.one_way;
            tile.trigger = false;
        },
        .trigger => {
            tile.trigger = !tile.trigger;
            tile.one_way = false;
        },
    }
    s.change(.{ .ed = ed, .set = ts, .what = .{ .tile = tile }, .label = s.mode.label() });
}

/// What `change` writes into a tile set file: the entry of a tile, or a top level field.
const Change = union(enum) { tile: tilemap2d.Tile, field: tilemap2d.TileSetFile.Field };

/// Writes `what` into the file of `set`, as one undo step called `label`, and leaves every other byte of
/// the file. A collision rect with no area inside the tile is refused. So is a field whose value leaves
/// the atlas with no tile, or with fewer tiles than the entries of the file name. `refused` says why.
/// The scene is built again, so `set` is gone when this returns.
fn change(s: *TilePaint, o: struct { ed: *Editor, set: *const tilemap2d.TileSet, what: Change, label: []const u8 }) void {
    const ed = o.ed;
    s.refused_len = 0;
    var why: std.Io.Writer = .fixed(&s.refused);
    defer s.refused_len = why.buffered().len;
    switch (o.what) {
        .tile => |tile| switch (tile.collision) {
            .rect => |r| {
                const inside = r.pos.x >= 0 and r.pos.y >= 0 and r.size.x > 0 and r.size.y > 0 and r.pos.x + r.size.x <= 1 and r.pos.y + r.size.y <= 1;
                if (!inside) return fixed_text.print(&why, "A rect of {d} {d} {d} {d} is refused: it is in tile units and needs an area inside 0 0 1 1.", .{ r.pos.x, r.pos.y, r.size.x, r.size.y });
            },
            .none, .full => {},
        },
        .field => |field| {
            var file = o.set.file;
            switch (field) {
                .atlas => |v| file.atlas = v,
                .normal_atlas => |v| file.normal_atlas = v,
                .tile_size => |v| file.tile_size = v,
                .margin => |v| file.margin = v,
                .spacing => |v| file.spacing = v,
            }
            if (file.atlas.len == 0 or !ed.run_assets.files.has(file.atlas)) return fixed_text.print(&why, "The asset folder has no image {s}.", .{file.atlas});
            const image = ed.run_assets.texture(file.atlas).size();
            const columns, const rows = file.grid(image);
            if (columns == 0 or rows == 0) return fixed_text.print(&why, "Refused: {s} is {d} x {d} texels and would hold no tile of {d} x {d} with a margin of {d} and a spacing of {d}.", .{ file.atlas, image.x, image.y, file.tile_size[0], file.tile_size[1], file.margin, file.spacing });
            var lost: usize = 0;
            for (o.set.file.tiles) |tile| {
                if (tile.index >= columns * rows) lost += 1;
            }
            if (lost != 0) return fixed_text.print(&why, "Refused: the set would hold {d} x {d} tiles, and {d} tile {s} of tile {d} and above would be lost. Clear them first.", .{ columns, rows, lost, if (lost == 1) "entry" else "entries", columns * rows });
        },
    }
    const on_disk = ed.run_assets.files.read(o.set.path) orelse return ed.console.err("{s}: cannot read {s}", .{ o.label, o.set.path });
    defer fileio.alloc.free(on_disk);
    const text = ed.gpa.dupeSentinel(u8, on_disk, 0) catch return ed.report(o.label, error.OutOfMemory);
    defer ed.gpa.free(text);
    var diag: scene.Diag = .{};
    const edited = switch (o.what) {
        .tile => |tile| tilemap2d.TileSetFile.withTile(.{ .gpa = ed.gpa, .name = o.set.path, .text = text, .tile = tile, .diag = &diag }),
        .field => |field| tilemap2d.TileSetFile.withField(.{ .gpa = ed.gpa, .name = o.set.path, .text = text, .field = field, .diag = &diag }),
    } catch return ed.console.err("{s}: {s}", .{ o.label, diag.message() });
    defer ed.gpa.free(edited);
    ed.report(o.label, ed.doc.commitFiles(.{ .edits = &.{.{ .set = null, .root = .assets, .path = o.set.path, .text = edited }}, .label = o.label }));
}

/// The fields of the tile set, above the tiles of the Tile Palette: its atlas and normal atlas, each with
/// a list of the images, the size of a tile, the margin and the spacing, and how many tiles the atlas
/// holds. Returns the field an edit that ended in this frame gives, with the name of the undo step, or
/// null.
fn setFields(s: *TilePaint, o: struct { ed: *Editor, set: *const tilemap2d.TileSet }) ?struct { field: tilemap2d.TileSetFile.Field, label: []const u8 } {
    const Field = tilemap2d.TileSetFile.Field;
    const ed = o.ed;
    const file = &o.set.file;
    const w = &s.marks;
    var field: ?Field = null;
    var label: []const u8 = "";
    inline for (.{ "atlas", "normal_atlas" }, .{ file.atlas, file.normal_atlas }, .{ "Tile set atlas", "Tile set normal atlas" }, .{ "The image of the tiles.", "A normal map laid out like the atlas, for lit maps. None is flat." }) |name, now, step, tip| {
        var lb: [240]u8 = undefined;
        const shown = if (now.len == 0) "(none)" else now;
        if (w.button("set_" ++ name, .{}, ig.labelf(&lb, "{s}: {s}###set_" ++ name, .{ name, shown }))) _ = c.igOpenPopup("pick_" ++ name, 0);
        if (c.igIsItemHovered(0)) c.igSetTooltip(tip);
        if (c.igBeginPopup("pick_" ++ name, 0)) {
            if (ed.assets.listPicker(.{ .ed = ed, .list = ed.assets.collect(ed, .images), .hint = &.{}, .current = now, .pictures = .image, .none = comptime std.mem.eql(u8, name, "normal_atlas"), .marks = w })) |chosen| {
                if (!std.mem.eql(u8, chosen, now)) {
                    field = @unionInit(Field, name, chosen);
                    label = step;
                }
                c.igCloseCurrentPopup();
            }
            c.igEndPopup();
        }
        c.igSameLine();
    }
    ig.textColoredf(dim, "{d} x {d} tiles", .{ o.set.columns, o.set.count / o.set.columns });
    w.mark("set_count", .{});
    inline for (.{ "tile w", "tile h", "margin", "spacing" }, .{ "set_tile_w", "set_tile_h", "set_margin", "set_spacing" }, .{ file.tile_size[0], file.tile_size[1], file.margin, file.spacing }, 0..) |title, key, now, part| {
        if (part != 0) c.igSameLine();
        if (w.floatField(key, .{}, title ++ "##" ++ key, @floatFromInt(now), 52, "%.0f")) |typed| {
            const value: u32 = @intFromFloat(std.math.clamp(@round(typed), 0, 65535));
            field = switch (part) {
                0 => .{ .tile_size = .{ value, file.tile_size[1] } },
                1 => .{ .tile_size = .{ file.tile_size[0], value } },
                2 => .{ .margin = value },
                else => .{ .spacing = value },
            };
            label = switch (part) {
                0, 1 => "Tile set tile size",
                2 => "Tile set margin",
                else => "Tile set spacing",
            };
        }
        if (c.igIsItemHovered(0)) c.igSetTooltip(switch (part) {
            0, 1 => "Texels of a tile.",
            2 => "Texels around the tiles at the edge of the image.",
            else => "Texels between two tiles of the image.",
        });
    }
    return .{ .field = field orelse return null, .label = label };
}

/// The fields of the picked tile, above the tiles of the Tile Palette: its name, value, `walkable`,
/// collision with the numbers of a rect, `one_way` and `trigger`. Returns the tile as an edit that ended
/// in this frame leaves it, with the name of the undo step, or null.
fn tileFields(s: *TilePaint, tile: *const tilemap2d.Tile) ?struct { tile: tilemap2d.Tile, label: []const u8 } {
    var out = tile.*;
    var label: ?[]const u8 = null;
    const w = &s.marks;
    ig.textColoredf(dim, "tile {d}", .{tile.index});
    c.igSameLine();
    if (w.textField("tile_name", .{}, "name##tile_name", tile.name, 110)) |name| {
        out.name = name;
        label = "Tile name";
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("A short name for the game, such as spikes.");
    c.igSameLine();
    if (w.floatField("tile_value", .{}, "value##tile_value", @floatFromInt(tile.value), 60, "%.0f")) |value| {
        out.value = @intFromFloat(std.math.clamp(@round(value), -2147483648.0, 2147483520.0));
        label = "Tile value";
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("A whole number for the game, such as a damage.");
    c.igSameLine();
    if (w.checkbox("tile_walkable", .{}, "walkable##tile_walkable", tile.walkable)) |on| {
        out.walkable = on;
        label = "Tile walkable";
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("An agent of the 2D navigation may walk on the tile.");
    const kinds = [_][]const u8{ "none", "full", "rect" };
    const kind: usize = switch (tile.collision) {
        .none => 0,
        .full => 1,
        .rect => 2,
    };
    if (w.combo("tile_collision", .{}, "collision##tile_collision", kinds[kind], &kinds, 70)) |picked| {
        if (picked != kind) {
            out.collision = switch (picked) {
                0 => .none,
                1 => .full,
                else => .{ .rect = lower_half },
            };
            label = "Tile collision";
        }
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("What of the tile blocks bodies: nothing, the whole tile, or a rect in tile units.");
    switch (tile.collision) {
        .rect => |r| inline for (.{ "x", "y", "w", "h" }, .{ r.pos.x, r.pos.y, r.size.x, r.size.y }, 0..) |axis, now, part| {
            c.igSameLine();
            if (w.floatField("tile_rect_" ++ axis, .{}, axis ++ "##tile_rect", now, 52, "%.3f")) |value| {
                var rect = r;
                switch (part) {
                    0 => rect.pos.x = value,
                    1 => rect.pos.y = value,
                    2 => rect.size.x = value,
                    else => rect.size.y = value,
                }
                out.collision = .{ .rect = rect };
                label = "Tile collision";
            }
            if (c.igIsItemHovered(0)) c.igSetTooltip("The rect in tile units, inside 0 0 1 1: x and y of its top left corner, then its width and height.");
        },
        .none, .full => {},
    }
    c.igSameLine();
    if (w.checkbox("tile_one_way", .{}, "one-way##tile_one_way", tile.one_way)) |on| {
        out.one_way = on;
        if (on) out.trigger = false;
        label = "Tile one-way";
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("The tile is a platform that a character passes from below. A trigger tile stops being one.");
    c.igSameLine();
    if (w.checkbox("tile_trigger", .{}, "trigger##tile_trigger", tile.trigger)) |on| {
        out.trigger = on;
        if (on) out.one_way = false;
        label = "Tile trigger";
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("The tile blocks nothing and sends the trigger events of the map's entity. A platform tile stops being one.");
    return .{ .tile = out, .label = label orelse return null };
}
