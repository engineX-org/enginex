//! A grid of tiles from a tile set, drawn by the engine and solid where its tiles say so. Exported as
//! `enginex.tilemap2d`.
//!
//! A tile set is a ZON file in the asset folder (`.tileset`): the atlas image, the size of a tile, and what
//! each tile means to the game.
//!
//!     .{
//!         .version = 1,
//!         .atlas = "tiles/ground.png",
//!         .tile_size = .{ 16, 16 },
//!         .tiles = .{
//!             .{ .index = 0, .name = "grass" },
//!             .{ .index = 1, .name = "wall", .collision = .full, .walkable = false },
//!             .{ .index = 2, .value = 5, .collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } } },
//!         },
//!     }
//!
//! A `TileMap2D` on an entity with a `Transform2D` holds the cells. `sprite2d.install` draws every map
//! with the sprites, in their order, and `physics2d.install` gives the solid tiles colliders. A scene file
//! holds the cells as one short string, so a level of thousands of cells is a few lines:
//!
//!     .{ .Transform2D = .{}, .TileMap2D = .{ .tile_set = "tiles/ground.tileset", .columns = 40, .rows = 22, .cells = ".*80 1*40 ..." } },
//!
//! A game reads and changes the cells through `Map`:
//!
//!     const map = tilemap2d.Map.of(world, e).?;
//!     map.set(3, 4, 1);
//!     map.fillRect(.{ .x = 0, .y = 10, .w = 40, .h = 1, .tile = 1 });
//!     if (map.cellAt(hero_pos)) |c| if (map.tile(c)) |t| if (std.mem.eql(u8, t.name, "spikes")) hurt();
const Assets = @import("Assets.zig");
const data_files = @import("data_files.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const lights2d = @import("lights2d.zig");
const log = @import("log.zig");
const m = @import("math.zig");
const navfile = @import("navfile.zig");
const reflect = @import("scene/reflect.zig");
const scene = @import("scene/scene.zig");
const scene_parse = @import("scene/parse.zig");
const std = @import("std");
const transform = @import("transform.zig");

const Vec2 = m.Vec2;
const Color = m.Color;
const Rect = m.Rect;
const v2 = m.v2;
const gpa = fileio.alloc;

/// The value of a cell that holds no tile.
pub const empty: u16 = std.math.maxInt(u16);

/// A cell of a map: column `x` from the left, row `y` from the top. A cell outside the map is valid to
/// ask about and holds `empty`.
pub const Cell = struct { x: i32, y: i32 };

/// How a tile sits in its cell: mirrored left to right or not, then turned by quarter turns. A scene file
/// writes it after the tile index: `h` for the flip, then `r`, `r2` or `r3` for the turns (`12hr`).
pub const Orient = packed struct(u8) {
    /// The tile is mirrored left to right, before the turns.
    flip: bool = false,
    /// Quarter turns clockwise.
    turns: u2 = 0,
    unused: u5 = 0,

    pub fn plain(o: Orient) bool {
        return !o.flip and o.turns == 0;
    }

    /// Where the rectangle `r` of the tile is in the cell, both in tile units inside `.{ 0, 0, 1, 1 }`. A
    /// tile that is not square is stretched to the cell by a quarter turn, and `r` with it.
    pub fn apply(o: Orient, r: Rect) Rect {
        var out = r;
        if (o.flip) out.pos.x = 1 - r.pos.x - r.size.x;
        for (0..o.turns) |_| out = .{ .pos = v2(1 - out.pos.y - out.size.y, out.pos.x), .size = v2(out.size.y, out.size.x) };
        return out;
    }

    /// The point of the tile that the point `p` of the cell shows, both in tile units: what `apply` undoes.
    pub fn source(o: Orient, p: Vec2) Vec2 {
        var out = p;
        for (0..o.turns) |_| out = v2(out.y, 1 - out.x);
        if (o.flip) out.x = 1 - out.x;
        return out;
    }

    /// The orientation after one more mirror left to right, of the cell as it is now.
    pub fn flipped(o: Orient) Orient {
        return .{ .flip = !o.flip, .turns = 0 -% o.turns };
    }

    /// The orientation after one more quarter turn clockwise.
    pub fn turned(o: Orient) Orient {
        return .{ .flip = o.flip, .turns = o.turns +% 1 };
    }
};

/// What of a tile blocks bodies.
pub const Collision = union(enum) {
    none,
    /// The whole tile. Neighbouring full tiles merge into one collider.
    full,
    /// A rectangle in tile units, inside `.{ 0, 0, 1, 1 }`: `.{ 0, 0.5, 1, 0.5 }` is the lower half.
    rect: Rect,
};

/// What a tile of a tile set means to the game. A tile the file does not list has these defaults.
pub const Tile = struct {
    /// The tile in the atlas: 0 is the top left, counted along the rows.
    index: u32,
    value: i32 = 0,
    name: []const u8 = "",
    collision: Collision = .none,
    /// An agent may walk on the tile (`Map.walkable`).
    walkable: bool = true,
    /// The tile is a platform: a character or a kinematic mover passes it from below and from the sides
    /// and lands on its top edge, as on a `Collider2D` with `one_way`. A dynamic body meets a solid. The
    /// platform is the `collision` of the tile, or the whole tile when that is `.none`.
    one_way: bool = false,
    /// The tile blocks nothing and detects what overlaps it, as a `Collider2D` with `is_trigger` does: the
    /// trigger events name the entity of the map. The area is the `collision` of the tile, or the whole
    /// tile when that is `.none`. A tile is not both `one_way` and `trigger`.
    trigger: bool = false,

    /// What of the tile has a collider, in tile units: its `collision`, or the whole tile for a `one_way`
    /// or `trigger` tile whose `collision` is `.none`. Null for a tile with no collider.
    pub fn area(t: *const Tile) ?Rect {
        return switch (t.collision) {
            .none => if (t.one_way or t.trigger) Rect.r(0, 0, 1, 1) else null,
            .full => Rect.r(0, 0, 1, 1),
            .rect => |r| r,
        };
    }
};

/// The fields of a `.tileset` file.
pub const TileSetFile = struct {
    /// The image of the tiles, below the asset root.
    atlas: []const u8 = "",
    /// A normal map the size of `atlas`, laid out the same, for lit maps. Empty is flat.
    normal_atlas: []const u8 = "",
    /// Width and height of a tile in texels, which is its size in world units at scale 1.
    tile_size: [2]u32 = .{ 16, 16 },
    /// Texels around the tiles at the edge of the atlas.
    margin: u32 = 0,
    /// Texels between two tiles of the atlas.
    spacing: u32 = 0,
    tiles: []const Tile = &.{},

    /// Writes the text of a `.tileset` file: `.atlas` and `.tile_size`, the other fields that differ from
    /// their defaults, and a line for each tile of `tiles` that differs from a tile with no entry.
    pub fn write(f: *const TileSetFile, w: *std.Io.Writer) reflect.WriteError!void {
        try w.print(".{{\n    .version = 1,\n    .atlas = \"{f}\",\n", .{std.zig.fmtString(f.atlas)});
        if (f.normal_atlas.len > 0) try w.print("    .normal_atlas = \"{f}\",\n", .{std.zig.fmtString(f.normal_atlas)});
        try w.print("    .tile_size = .{{ {d}, {d} }},\n", .{ f.tile_size[0], f.tile_size[1] });
        if (f.margin != 0) try w.print("    .margin = {d},\n", .{f.margin});
        if (f.spacing != 0) try w.print("    .spacing = {d},\n", .{f.spacing});
        var unused: u8 = 0;
        const names: reflect.EntityNames = .{ .ctx = &unused, .idOf = noEntity };
        var listed = false;
        for (f.tiles) |*t| {
            const plain: Tile = .{ .index = t.index };
            if (reflect.eql(Tile, t, &plain)) continue;
            if (!listed) try w.writeAll("    .tiles = .{\n");
            listed = true;
            try w.writeAll("        ");
            try reflect.writeStruct(Tile, .{ .w = w, .names = names, .v = t, .base = &plain, .meaningful = false });
            try w.writeAll(",\n");
        }
        if (listed) try w.writeAll("    },\n");
        try w.writeAll("}\n");
    }

    fn noEntity(_: *anyopaque, _: ecs.Entity) error{UnsavedReference}!?u32 {
        return null;
    }

    /// Tiles in a row and in a column of an atlas of `atlas` texels; 0 on an axis that holds no tile.
    pub fn grid(f: *const TileSetFile, atlas: Vec2) [2]u32 {
        var out: [2]u32 = undefined;
        for (&out, [2]f32{ atlas.x, atlas.y }, f.tile_size) |*n, extent, tile_px| {
            const usable = @as(i64, @intFromFloat(extent)) - 2 * @as(i64, f.margin) + f.spacing;
            n.* = if (usable <= 0 or tile_px == 0) 0 else @intCast(@divFloor(usable, @as(i64, tile_px) + f.spacing));
        }
        return out;
    }

    const Span = struct {
        start: usize,
        end: usize,

        fn of(parsed: *const scene_parse.Parsed, node: std.zig.Zoir.Node.Index) Span {
            const an = node.getAstNode(&parsed.zoir);
            const last = parsed.ast.lastToken(an);
            return .{ .start = parsed.ast.tokenStart(parsed.ast.firstToken(an)), .end = parsed.ast.tokenStart(last) + parsed.ast.tokenSlice(last).len };
        }

        fn lineStart(sp: Span, text: []const u8) usize {
            return if (std.mem.findScalarLast(u8, text[0..sp.start], '\n')) |i| i + 1 else 0;
        }

        fn lineEnd(sp: Span, text: []const u8) usize {
            return std.mem.findScalarPos(u8, text, sp.end, '\n') orelse text.len;
        }

        fn indent(sp: Span, text: []const u8) ?[]const u8 {
            const before = text[sp.lineStart(text)..sp.start];
            return if (std.mem.findNone(u8, before, " \t") == null) before else null;
        }
    };

    /// A top level field of a `.tileset` file with a value for it.
    pub const Field = union(enum) {
        atlas: []const u8,
        normal_atlas: []const u8,
        tile_size: [2]u32,
        margin: u32,
        spacing: u32,
    };

    /// The text of a `.tileset` file, `text`, with the top level field of `field` holding its value. The
    /// value is replaced where the field is. A file without the field gets a line for it before `.tiles`,
    /// or at the end, unless the value is the default of the field. Every other byte of `text` stays as it
    /// is, comments and blank lines too. The caller frees the result with `gpa`. A `text` that is not a
    /// tile set is `error.InvalidTileSet`, with the place in `diag`.
    pub fn withField(o: struct { gpa: std.mem.Allocator, name: []const u8, text: [:0]const u8, field: Field, diag: *scene.Diag }) Error![]u8 {
        const a = o.gpa;
        const text = o.text;
        var parsed = scene_parse.parse(a, o.name, text, o.diag) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.InvalidTileSet,
        };
        defer parsed.deinit(a);
        const zoir = &parsed.zoir;
        const ast = &parsed.ast;
        const Node = std.zig.Zoir.Node.Index;
        const root = switch (Node.root.get(zoir)) {
            .struct_literal => |st| st,
            else => return error.InvalidTileSet,
        };
        const key = @tagName(o.field);
        var found: ?Node = null;
        var tiles: ?Node = null;
        for (root.names, 0..) |n, i| {
            if (std.mem.eql(u8, n.get(zoir), key)) found = root.vals.at(@intCast(i));
            if (std.mem.eql(u8, n.get(zoir), "tiles")) tiles = root.vals.at(@intCast(i));
        }
        var value: std.Io.Writer.Allocating = .init(a);
        defer value.deinit();
        const defaults: TileSetFile = .{};
        const is_default = switch (o.field) {
            .atlas => |v| v.len == 0,
            .normal_atlas => |v| v.len == 0,
            .tile_size => |v| v[0] == defaults.tile_size[0] and v[1] == defaults.tile_size[1],
            .margin => |v| v == defaults.margin,
            .spacing => |v| v == defaults.spacing,
        };
        (switch (o.field) {
            .atlas, .normal_atlas => |v| value.writer.print("\"{f}\"", .{std.zig.fmtString(v)}),
            .tile_size => |v| value.writer.print(".{{ {d}, {d} }}", .{ v[0], v[1] }),
            .margin, .spacing => |v| value.writer.print("{d}", .{v}),
        }) catch return error.OutOfMemory;
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(a);
        try out.appendSlice(a, text);
        if (found) |node| {
            const sp: Span = .of(&parsed, node);
            try out.replaceRange(a, sp.start, sp.end - sp.start, value.written());
            return out.toOwnedSlice(a);
        }
        if (is_default) return out.toOwnedSlice(a);
        var line: std.Io.Writer.Allocating = .init(a);
        defer line.deinit();
        const w = &line.writer;
        if (tiles) |node| {
            const dot = ast.tokenStart(ast.firstToken(node.getAstNode(zoir)) - 3);
            const at: Span = .{ .start = dot, .end = dot };
            if (at.indent(text)) |indent| {
                w.print("{s}.{s} = {s},\n", .{ indent, key, value.written() }) catch return error.OutOfMemory;
                try out.insertSlice(a, at.lineStart(text), line.written());
            } else {
                w.print(".{s} = {s}, ", .{ key, value.written() }) catch return error.OutOfMemory;
                try out.insertSlice(a, dot, line.written());
            }
            return out.toOwnedSlice(a);
        }
        const close = ast.lastToken(Node.root.getAstNode(zoir));
        const brace: Span = .{ .start = ast.tokenStart(close), .end = ast.tokenStart(close) + 1 };
        const prev_end = ast.tokenStart(close - 1) + ast.tokenSlice(close - 1).len;
        const needs_comma = ast.tokenTag(close - 1) != .comma;
        if (brace.indent(text)) |indent| {
            w.print("{s}    .{s} = {s},\n", .{ indent, key, value.written() }) catch return error.OutOfMemory;
            try out.insertSlice(a, brace.lineStart(text), line.written());
            if (needs_comma) try out.insertSlice(a, prev_end, ",");
        } else {
            w.print("{s} .{s} = {s}", .{ if (needs_comma) "," else "", key, value.written() }) catch return error.OutOfMemory;
            try out.insertSlice(a, prev_end, line.written());
        }
        return out.toOwnedSlice(a);
    }

    /// The text of a `.tileset` file, `text`, with the entry of tile `tile.index` holding what `tile` does.
    /// The entry is replaced where it is. A tile with no entry gets one, before the first entry of a later
    /// tile or after the last entry. A `tile` that has the values of a tile with no entry loses its entry.
    /// Every other byte of `text` stays as it is, comments and blank lines too. The caller frees the
    /// result with `gpa`. A `text` that is not a tile set is `error.InvalidTileSet`, with the place in `diag`.
    pub fn withTile(o: struct { gpa: std.mem.Allocator, name: []const u8, text: [:0]const u8, tile: Tile, diag: *scene.Diag }) Error![]u8 {
        const a = o.gpa;
        const text = o.text;
        var parsed = scene_parse.parse(a, o.name, text, o.diag) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.InvalidTileSet,
        };
        defer parsed.deinit(a);
        const zoir = &parsed.zoir;
        const Node = std.zig.Zoir.Node.Index;
        const root = switch (Node.root.get(zoir)) {
            .struct_literal => |st| st,
            else => return error.InvalidTileSet,
        };
        var tiles: ?Node = null;
        for (root.names, 0..) |n, i| {
            if (std.mem.eql(u8, n.get(zoir), "tiles")) tiles = root.vals.at(@intCast(i));
        }
        const items: Node.Range = if (tiles) |t| switch (t.get(zoir)) {
            .array_literal => |r| r,
            .empty_literal => .{ .start = t, .len = 0 },
            else => return error.InvalidTileSet,
        } else .{ .start = .root, .len = 0 };
        var found: ?Span = null;
        var later: ?Span = null;
        var last: ?Span = null;
        for (0..items.len) |i| {
            const item = items.at(@intCast(i));
            const st = switch (item.get(zoir)) {
                .struct_literal => |st| st,
                else => return error.InvalidTileSet,
            };
            const sp: Span = .of(&parsed, item);
            last = sp;
            for (st.names, 0..) |n, k| {
                if (!std.mem.eql(u8, n.get(zoir), "index")) continue;
                const index: i64 = switch (st.vals.at(@intCast(k)).get(zoir)) {
                    .int_literal => |v| switch (v) {
                        .small => |small| small,
                        .big => return error.InvalidTileSet,
                    },
                    else => return error.InvalidTileSet,
                };
                if (index == o.tile.index) found = sp;
                if (index > o.tile.index and later == null) later = sp;
            }
        }
        var entry: std.Io.Writer.Allocating = .init(a);
        defer entry.deinit();
        const plain: Tile = .{ .index = o.tile.index };
        var unused: u8 = 0;
        reflect.writeStruct(Tile, .{ .w = &entry.writer, .names = .{ .ctx = &unused, .idOf = noEntity }, .v = &o.tile, .base = &plain, .meaningful = false }) catch return error.OutOfMemory;
        const listed = !reflect.eql(Tile, &o.tile, &plain);
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(a);
        try out.appendSlice(a, text);
        var line: std.Io.Writer.Allocating = .init(a);
        defer line.deinit();
        const w = &line.writer;
        if (found) |sp| {
            if (listed) {
                try out.replaceRange(a, sp.start, sp.end - sp.start, entry.written());
                return out.toOwnedSlice(a);
            }
            const comma = std.mem.findNonePos(u8, text, sp.end, " \t") orelse text.len;
            const has_comma = comma < text.len and text[comma] == ',';
            const rest = if (has_comma) std.mem.findNonePos(u8, text, comma + 1, " \t") orelse text.len else sp.end;
            if (sp.indent(text) != null and has_comma and rest < text.len and text[rest] == '\n') {
                try out.replaceRange(a, sp.lineStart(text), rest + 1 - sp.lineStart(text), "");
                return out.toOwnedSlice(a);
            }
            var start = sp.start;
            if (!has_comma) {
                const kept = std.mem.trimEnd(u8, text[0..sp.start], " \t\r\n");
                if (std.mem.endsWith(u8, kept, ",")) start = kept.len - 1;
            }
            try out.replaceRange(a, start, rest - start, "");
            return out.toOwnedSlice(a);
        }
        if (!listed) return out.toOwnedSlice(a);
        if (later) |sp| {
            if (sp.indent(text)) |indent| {
                w.print("{s}{s},\n", .{ indent, entry.written() }) catch return error.OutOfMemory;
                try out.insertSlice(a, sp.lineStart(text), line.written());
            } else {
                w.print("{s}, ", .{entry.written()}) catch return error.OutOfMemory;
                try out.insertSlice(a, sp.start, line.written());
            }
            return out.toOwnedSlice(a);
        }
        if (last) |sp| {
            const comma = std.mem.findNonePos(u8, text, sp.end, " \t") orelse text.len;
            const has_comma = comma < text.len and text[comma] == ',';
            const own_line = sp.indent(text) != null and std.mem.findScalar(u8, text[sp.end..sp.lineEnd(text)], '}') == null;
            if (own_line) {
                w.print("\n{s}{s},", .{ sp.indent(text).?, entry.written() }) catch return error.OutOfMemory;
                try out.insertSlice(a, sp.lineEnd(text), line.written());
                if (!has_comma) try out.insertSlice(a, sp.end, ",");
            } else if (has_comma) {
                w.print(" {s},", .{entry.written()}) catch return error.OutOfMemory;
                try out.insertSlice(a, comma + 1, line.written());
            } else {
                w.print(", {s}", .{entry.written()}) catch return error.OutOfMemory;
                try out.insertSlice(a, sp.end, line.written());
            }
            return out.toOwnedSlice(a);
        }
        if (tiles) |t| {
            const sp: Span = .of(&parsed, t);
            const from = sp.lineStart(text);
            const lead = text[from .. std.mem.findNonePos(u8, text, from, " \t") orelse sp.start];
            w.print(".{{\n{s}    {s},\n{s}}}", .{ lead, entry.written(), lead }) catch return error.OutOfMemory;
            try out.replaceRange(a, sp.start, sp.end - sp.start, line.written());
            return out.toOwnedSlice(a);
        }
        const ast = &parsed.ast;
        const close = ast.lastToken(Node.root.getAstNode(zoir));
        const brace: Span = .{ .start = ast.tokenStart(close), .end = ast.tokenStart(close) + 1 };
        const prev_end = ast.tokenStart(close - 1) + ast.tokenSlice(close - 1).len;
        const needs_comma = ast.tokenTag(close - 1) != .comma;
        if (brace.indent(text)) |indent| {
            w.print("{s}    .tiles = .{{\n{s}        {s},\n{s}    }},\n", .{ indent, indent, entry.written(), indent }) catch return error.OutOfMemory;
            try out.insertSlice(a, brace.lineStart(text), line.written());
            if (needs_comma) try out.insertSlice(a, prev_end, ",");
        } else {
            w.print("{s} .tiles = .{{ {s} }}", .{ if (needs_comma) "," else "", entry.written() }) catch return error.OutOfMemory;
            try out.insertSlice(a, prev_end, line.written());
        }
        return out.toOwnedSlice(a);
    }
};

pub const Error = error{ InvalidTileSet, FileNotFound, OutOfMemory };

pub const TileSet = struct {
    path: []const u8,
    file: TileSetFile,
    /// The size of the atlas in texels.
    atlas_size: Vec2,
    /// Tiles in a row of the atlas.
    columns: u32,
    /// Tiles in the atlas, the indices 0 to `count - 1`.
    count: u32,
    /// One entry for each index.
    tiles: []const Tile,

    /// What tile `index` means, or null for `empty` and an index outside the atlas.
    pub fn tile(ts: *const TileSet, index: u16) ?*const Tile {
        return if (index < ts.count) &ts.tiles[index] else null;
    }

    /// Where tile `index` is in the atlas, in texels from its top left.
    pub fn rect(ts: *const TileSet, index: u16) Rect {
        const f = ts.file;
        const step = v2(@floatFromInt(f.tile_size[0] + f.spacing), @floatFromInt(f.tile_size[1] + f.spacing));
        const col: f32 = @floatFromInt(index % ts.columns);
        const row: f32 = @floatFromInt(index / ts.columns);
        return .{ .pos = v2(@as(f32, @floatFromInt(f.margin)) + col * step.x, @as(f32, @floatFromInt(f.margin)) + row * step.y), .size = ts.tileSize() };
    }

    pub fn tileSize(ts: *const TileSet) Vec2 {
        return v2(@floatFromInt(ts.file.tile_size[0]), @floatFromInt(ts.file.tile_size[1]));
    }

    /// Reads the text of a `.tileset` file called `name`; `assets` gives the size of its atlas. Strings and
    /// tables go to `arena`. A file that is wrong is an error with the file, line and column in `diag`.
    pub fn parse(o: struct { arena: std.mem.Allocator, name: []const u8, bytes: [:0]const u8, assets: *Assets, diag: *scene.Diag }) Error!TileSet {
        var parsed = scene_parse.parse(gpa, o.name, o.bytes, o.diag) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.InvalidTileSet,
        };
        defer parsed.deinit(gpa);
        var no_removes: std.ArrayList(std.zig.Zoir.Node.Index) = .empty;
        var ctx: reflect.ReadCtx = .{ .arena = o.arena, .doc = parsed.doc(o.name), .diag = o.diag, .gpa = gpa, .unknown_removes = &no_removes };
        const root = scene_parse.Pairs.of(&ctx, .root, "the file") catch return error.InvalidTileSet;
        scene_parse.checkVersion(&ctx, root) catch return error.InvalidTileSet;
        var file: TileSetFile = .{};
        var tiles_node: ?std.zig.Zoir.Node.Index = null;
        var size_node: std.zig.Zoir.Node.Index = .root;
        for (root.names, 0..) |_, i| {
            const key = root.name(&ctx, i);
            const val = root.val(i);
            if (std.mem.eql(u8, key, "version")) continue;
            if (std.mem.eql(u8, key, "tiles")) tiles_node = val;
            if (std.mem.eql(u8, key, "tile_size")) size_node = val;
            var matched = false;
            inline for (@typeInfo(TileSetFile).@"struct".field_names) |fname| {
                if (std.mem.eql(u8, fname, key)) {
                    matched = true;
                    reflect.readValue(@FieldType(TileSetFile, fname), .{ .ctx = &ctx, .node = val, .out = &@field(file, fname), .into = .existing }) catch |err| return switch (err) {
                        error.OutOfMemory => error.OutOfMemory,
                        error.InvalidScene => error.InvalidTileSet,
                    };
                }
            }
            if (!matched) return fail(&ctx, ctx.doc.nameLoc(val), "unknown field .{s} (a tile set has: .atlas, .normal_atlas, .tile_size, .margin, .spacing, .tiles)", .{key});
        }
        if (file.atlas.len == 0) return fail(&ctx, ctx.doc.loc(.root), "missing .atlas, the image of the tiles", .{});
        if (file.tile_size[0] == 0 or file.tile_size[1] == 0) return fail(&ctx, ctx.doc.loc(size_node), "a tile is at least 1 x 1 texels", .{});
        if (o.assets.textures.get(file.atlas) == null and !o.assets.files.has(file.atlas)) return fail(&ctx, ctx.doc.loc(.root), "the atlas {s} is not in the asset folder", .{file.atlas});
        const atlas = o.assets.texture(file.atlas).size();
        const columns, const rows = file.grid(atlas);
        if (columns == 0 or rows == 0) return fail(&ctx, ctx.doc.loc(size_node), "the atlas {s} is {d} x {d} texels and holds no tile of {d} x {d}", .{ file.atlas, atlas.x, atlas.y, file.tile_size[0], file.tile_size[1] });
        const count = @min(columns * rows, empty);
        const table = try o.arena.alloc(Tile, count);
        for (table, 0..) |*t, i| t.* = .{ .index = @intCast(i) };
        const seen = try gpa.alloc(bool, count);
        defer gpa.free(seen);
        @memset(seen, false);
        const items: std.zig.Zoir.Node.Index.Range = if (tiles_node) |tn| switch (tn.get(ctx.doc.zoir)) {
            .array_literal => |r| r,
            else => .{ .start = tn, .len = 0 },
        } else .{ .start = .root, .len = 0 };
        for (file.tiles, 0..) |t, i| {
            const at = if (i < items.len) items.at(@intCast(i)) else std.zig.Zoir.Node.Index.root;
            if (t.index >= count) return fail(&ctx, ctx.doc.loc(at), "tile {d} is outside the atlas, which holds {d} tiles (0 to {d})", .{ t.index, count, count - 1 });
            if (seen[t.index]) return fail(&ctx, ctx.doc.loc(at), "tile {d} is listed twice", .{t.index});
            switch (t.collision) {
                .rect => |r| {
                    const inside = r.pos.x >= 0 and r.pos.y >= 0 and r.size.x > 0 and r.size.y > 0 and r.pos.x + r.size.x <= 1 and r.pos.y + r.size.y <= 1;
                    if (!inside) return fail(&ctx, ctx.doc.loc(at), "the collision rect of tile {d} is in tile units and must have an area inside .{{ 0, 0, 1, 1 }}", .{t.index});
                },
                .none, .full => {},
            }
            if (t.one_way and t.trigger) return fail(&ctx, ctx.doc.loc(at), "tile {d} is both .one_way and .trigger; a trigger blocks nothing, so it is not a platform", .{t.index});
            seen[t.index] = true;
            table[t.index] = t;
        }
        return .{ .path = try o.arena.dupe(u8, o.name), .file = file, .atlas_size = atlas, .columns = columns, .count = @intCast(count), .tiles = table };
    }

    fn fail(ctx: *reflect.ReadCtx, loc: std.zig.Ast.Location, comptime fmt: []const u8, args: anytype) error{InvalidTileSet} {
        return switch (ctx.fail(loc, fmt, args)) {
            error.InvalidScene => error.InvalidTileSet,
        };
    }
};

/// The tile sets of a world, loaded from the asset folder on first use and kept until `forget`.
pub const TileSets = struct {
    arena: std.heap.ArenaAllocator,
    sets: std.StringHashMapUnmanaged(*const TileSet) = .empty,
    failed: std.StringHashMapUnmanaged([]const u8) = .empty,
    read: std.StringHashMapUnmanaged(u64) = .empty,
    generation: u32 = 0,
    assets: ?*Assets,

    pub fn of(w: *ecs.World) *TileSets {
        if (w.resource(TileSets)) |s| return s;
        w.insertResource(TileSets{ .arena = .init(gpa), .assets = Assets.of(w) });
        return w.resource(TileSets).?;
    }

    pub fn deinit(s: *TileSets) void {
        s.sets.deinit(gpa);
        s.failed.deinit(gpa);
        s.read.deinit(gpa);
        s.arena.deinit();
    }

    /// The tile set of the file `path` below the asset root, or null when it is missing or wrong; the
    /// first failure logs the file, line and column, and `failure` gives it again.
    pub fn get(s: *TileSets, path: []const u8) ?*const TileSet {
        if (s.sets.get(path)) |ts| return ts;
        if (s.failed.contains(path) or path.len == 0) return null;
        var diag: scene.Diag = .{};
        const a = s.arena.allocator();
        const key = a.dupe(u8, path) catch @panic("oom");
        const loaded = s.load(key, &diag) catch |err| {
            if (err == error.FileNotFound) diag.print("{s}: error: file not found", .{path});
            s.failed.put(gpa, key, a.dupe(u8, diag.message()) catch @panic("oom")) catch @panic("oom");
            log.err("tilemap2d: {s}\n", .{diag.message()});
            return null;
        };
        s.sets.put(gpa, key, loaded) catch @panic("oom");
        return loaded;
    }

    fn load(s: *TileSets, path: []const u8, diag: *scene.Diag) Error!*const TileSet {
        const as = s.assets orelse return error.FileNotFound;
        const raw = as.files.read(path);
        s.read.put(gpa, path, if (raw) |r| std.hash.Wyhash.hash(0, r) else 0) catch @panic("oom");
        const got = raw orelse return error.FileNotFound;
        defer fileio.alloc.free(got);
        const bytes = try gpa.dupeSentinel(u8, got, 0);
        defer gpa.free(bytes);
        const a = s.arena.allocator();
        const ts = try a.create(TileSet);
        ts.* = try TileSet.parse(.{ .arena = a, .name = path, .bytes = bytes, .assets = as, .diag = diag });
        return ts;
    }

    /// The message of the failure of `path`, or null when it loaded or was not asked for.
    pub fn failure(s: *const TileSets, path: []const u8) ?[]const u8 {
        return s.failed.get(path);
    }

    /// Drops the tile sets of the file `path`, of the files below the folder `path` and of the tile sets whose
    /// atlas is `path` or below it, with their failures, so the next `get` reads the files again: the maps
    /// draw the new tiles and build their colliders again. Call it when a file was changed, moved or removed.
    /// A `TileSet` taken before stays valid until the world goes.
    pub fn forget(s: *TileSets, path: []const u8) void {
        var drop: std.ArrayList([]const u8) = .empty;
        defer drop.deinit(gpa);
        var it = s.read.keyIterator();
        while (it.next()) |k| {
            const set = s.sets.get(k.*);
            const atlas = if (set) |ts| fileio.isOrBelow(ts.file.atlas, path) or (ts.file.normal_atlas.len > 0 and fileio.isOrBelow(ts.file.normal_atlas, path)) else false;
            if (fileio.isOrBelow(k.*, path) or atlas) drop.append(gpa, k.*) catch @panic("oom");
        }
        for (drop.items) |k| {
            _ = s.sets.remove(k);
            _ = s.failed.remove(k);
            _ = s.read.remove(k);
        }
        if (drop.items.len > 0) s.generation +%= 1;
    }

    /// Reads every tile set file read so far, and drops those whose bytes changed (`forget`), loaded or failed. Returns whether one did.
    pub fn reloadChanged(s: *TileSets) bool {
        const as = s.assets orelse return false;
        var changed: std.ArrayList([]const u8) = .empty;
        defer changed.deinit(gpa);
        var it = s.read.iterator();
        while (it.next()) |kv| {
            const raw = as.files.read(kv.key_ptr.*);
            defer if (raw) |r| fileio.alloc.free(r);
            const now: u64 = if (raw) |r| std.hash.Wyhash.hash(0, r) else 0;
            if (now != kv.value_ptr.*) changed.append(gpa, kv.key_ptr.*) catch @panic("oom");
        }
        for (changed.items) |k| s.forget(k);
        return changed.items.len > 0;
    }
};

pub const Filter = enum { nearest, linear };

/// A grid of `columns` x `rows` cells, each `empty` or the index of a tile of `tile_set`. Needs
/// `Transform2D`: the top left corner of cell (0, 0) sits at the entity's position, a cell is the tile
/// size of the set wide and high at scale 1, and the grid turns and scales with the entity.
///
/// `Map` reads and changes the cells; a change shows in the next frame and the colliders follow at the
/// next tick. The world keeps the cells of each entity, not the component, so a copy of the component
/// on another entity (`world.spawn`, a paste, a duplicate, a prefab instance) has cells of its own: those
/// of the map it was copied from as they are now, or those of `cells`. Once the cells are read, the text
/// `cells` names belongs to them, and a save of the scene replaces it: a value copied out of the world
/// stays valid until the map it came from is saved and `Map.of`, a frame or a tick follows.
pub const TileMap2D = struct {
    pub const scene_group = "Rendering";
    pub const scene_dims = .@"2d";
    pub const scene_hints = .{
        .tile_set = .{ .asset = .data, .ext = data_files.tileset },
        .cells = .{ .hidden = true },
        .layer = .{ .pick = .layer },
        .normal_layer = .{ .pick = .layer, .group = "Lighting" },
        .specular_layer = .{ .group = "Lighting" },
        .light_layers = .{ .bits = lights2d.light_bits, .group = "Lighting" },
        .lit = .{ .group = "Lighting" },
        .collision_layer = .{ .pick = .{ .collision_layer = .{ .collider = "Collider2D" } } },
    };

    /// The `.tileset` file below the asset root.
    tile_set: []const u8 = "",
    /// Cells in a row. Changing it, or `rows`, keeps each cell inside both sizes, as `Map.resize` does.
    columns: u32 = 0,
    /// Rows of cells.
    rows: u32 = 0,
    /// The cells, row by row from the top left, as a scene file holds them: tokens split by spaces, each a
    /// tile index or `.` for an empty cell, with `*n` after it for n cells in a row of the same (`.*12 3*4 . 7`).
    /// After an index, `h` flips the tile left to right and `r`, `r2` or `r3` turns it by quarter turns
    /// clockwise (`7h`, `7r*3`, `7hr2`): see `Orient`.
    /// Cells the text leaves out are empty. Change cells through `Map`; this text follows them when the
    /// scene is saved.
    cells: []const u8 = "",
    /// Multiplies the colour of the texels.
    modulate: Color = .white,
    /// Draw order within the layer, as for a `Sprite2D`: higher is in front, equal `z` in scene order.
    z: i32 = 0,
    /// The render graph layer the map draws into.
    layer: []const u8 = "world",
    /// The layer whose canvas draws the normal map, for a graph with soft lights.
    normal_layer: []const u8 = "normals",
    /// The layer whose canvas draws the specular map, for a graph whose lights pass has a `specular` target.
    /// A map has no highlight; it covers the highlights of what is behind it.
    specular_layer: []const u8 = "speculars",
    /// Lights whose `light_mask` shares a bit with this touch the map; 0 is every light.
    light_layers: u8 = 0,
    /// Lights touch the map. Off, it is drawn as its atlas shows.
    lit: bool = true,
    /// `nearest` reads whole texels, for sharp pixel art. `linear` blends neighbouring texels and stays half a
    /// texel inside each tile, so its neighbours in the atlas do not bleed in.
    filter: Filter = .nearest,
    /// Off, the map is not drawn; its colliders stay.
    visible: bool = true,
    /// The collision layer of the colliders of the solid tiles: a tag of the enum the game gives
    /// `physics2d.install`. A name the enum lacks logs a warning and makes no colliders.
    collision_layer: []const u8 = "world",

    /// Writes `cells` from the cells of `e` when they changed. `scene.save` calls it before it writes the
    /// component.
    pub fn sceneSync(t: *TileMap2D, w: *ecs.World, e: ecs.Entity) void {
        const grids = w.resource(Grids) orelse return;
        const g = grids.find(e) orelse return;
        grids.ready(g, t);
        if (!g.stale) return;
        var out: std.Io.Writer.Allocating = .init(gpa);
        encode(.{ .cells = g.cells, .orients = g.orients, .w = &out.writer }) catch @panic("oom");
        const text = out.toOwnedSlice() catch @panic("oom");
        grids.retire(g.text);
        g.text = text;
        t.cells = text;
        g.stale = false;
    }

    pub fn sceneNotes(t: *const TileMap2D, w: *ecs.World, e: ecs.Entity, out: *scene.Notes) void {
        _ = e;
        if (t.tile_set.len == 0) return out.problem("no tile set: name a .tileset file", .{});
        const sets = TileSets.of(w);
        const ts = sets.get(t.tile_set) orelse return out.problem("{s}", .{sets.failure(t.tile_set) orelse "the tile set does not load"});
        out.info("{d} x {d} cells of {d} x {d}, {d} tiles in the set", .{ t.columns, t.rows, ts.file.tile_size[0], ts.file.tile_size[1], ts.count });
    }
};

comptime {
    reflect.validate(TileMap2D, "TileMap2D");
    reflect.validate(TileSetFile, "TileSetFile");
}

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{TileMap2D};

/// The kind of file `TileMap2D.tile_set` names, for the editor: `.tileset` files in the asset folder, which it
/// lists and checks but does not open.
pub fn dataSets() [1]scene.DataSet {
    return .{navfile.dataSet("tileset", data_files.tileset)};
}

pub const Grids = struct {
    grids: std.AutoHashMapUnmanaged(u64, *Grid) = .empty,
    retired: std.ArrayList([]u8) = .empty,
    /// Copies of component bytes the editor holds for an edit in progress (`Doc.takeBefore`); while there are
    /// any, no retired text is freed, since their `cells` may name one.
    pins: usize = 0,

    pub const Grid = struct {
        entity: ecs.Entity,
        /// The tile of each cell, row by row. Read it, and change it through `Map`; `replace` swaps the
        /// slice together with `orients`.
        cells: []u16 = &.{},
        /// The orientation of each cell, or empty while every cell is plain. Never another length.
        orients: []Orient = &.{},
        columns: u32 = 0,
        rows: u32 = 0,
        text: []u8 = &.{},
        version: u32 = 0,
        stale: bool = false,

        fn changed(g: *Grid) void {
            g.stale = true;
            g.version +%= 1;
        }

        /// Makes the grid `columns` x `rows` cells that hold `cells` and `orients`, which the grid owns from
        /// then on, and frees what it held. `cells` has a tile for each cell, and `orients` an orientation
        /// for each or none at all. The one place that assigns the two slices, so they never differ in length.
        fn replace(g: *Grid, o: struct { columns: u32, rows: u32, cells: []u16, orients: []Orient }) void {
            std.debug.assert(o.cells.len == @as(usize, o.columns) * o.rows);
            std.debug.assert(o.orients.len == 0 or o.orients.len == o.cells.len);
            gpa.free(g.cells);
            gpa.free(g.orients);
            g.cells = o.cells;
            g.orients = o.orients;
            g.columns = o.columns;
            g.rows = o.rows;
        }

        fn orientAt(g: *const Grid, i: usize) Orient {
            return if (g.orients.len == 0) .{} else g.orients[i];
        }

        fn put(g: *Grid, i: usize, tile: u16, orient: Orient) void {
            const to: Orient = if (tile == empty) .{} else orient;
            if (g.cells[i] == tile and g.orientAt(i) == to) return;
            if (g.orients.len == 0 and !to.plain()) {
                const orients = gpa.alloc(Orient, g.cells.len) catch @panic("oom");
                @memset(orients, .{});
                g.orients = orients;
            }
            g.cells[i] = tile;
            if (g.orients.len != 0) g.orients[i] = to;
            g.changed();
        }
    };

    pub fn of(w: *ecs.World) *Grids {
        if (w.resource(Grids)) |s| return s;
        w.insertResource(Grids{});
        return w.resource(Grids).?;
    }

    pub fn deinit(s: *Grids) void {
        var it = s.grids.valueIterator();
        while (it.next()) |g| {
            gpa.free(g.*.cells);
            gpa.free(g.*.orients);
            gpa.free(g.*.text);
            gpa.destroy(g.*);
        }
        s.grids.deinit(gpa);
        for (s.retired.items) |t| gpa.free(t);
        s.retired.deinit(gpa);
    }

    fn retire(s: *Grids, text: []u8) void {
        if (text.len == 0) return;
        s.retired.append(gpa, text) catch @panic("oom");
    }

    fn collect(s: *Grids, w: *ecs.World) void {
        if (s.retired.items.len == 0 or s.pins > 0) return;
        var i: usize = 0;
        next: while (i < s.retired.items.len) {
            const t = s.retired.items[i];
            var it = w.query(.{TileMap2D}).chunks();
            while (it.next()) |ch| {
                for (ch.slice(TileMap2D)) |map| {
                    if (map.cells.ptr == t.ptr) {
                        i += 1;
                        continue :next;
                    }
                }
            }
            gpa.free(t);
            _ = s.retired.swapRemove(i);
        }
    }

    pub fn texts(s: *const Grids) usize {
        return s.grids.count() + s.retired.items.len;
    }

    pub fn find(s: *Grids, e: ecs.Entity) ?*Grid {
        return s.grids.get(e.toBits());
    }

    pub fn grid(s: *Grids, w: *ecs.World, e: ecs.Entity, map: *TileMap2D) *Grid {
        s.collect(w);
        if (s.find(e)) |g| {
            s.ready(g, map);
            return g;
        }
        const g = gpa.create(Grid) catch @panic("oom");
        g.* = .{ .entity = e };
        s.grids.put(gpa, e.toBits(), g) catch @panic("oom");
        s.load(g, map);
        return g;
    }

    fn ready(s: *Grids, g: *Grid, map: *TileMap2D) void {
        if (map.cells.ptr != g.text.ptr or map.cells.len != g.text.len) {
            if (s.copiedFrom(g, map.cells) == null and std.mem.eql(u8, map.cells, g.text)) {
                map.cells = g.text;
            } else {
                s.load(g, map);
                return;
            }
        }
        if (map.columns != g.columns or map.rows != g.rows) regrid(g, map, map.columns, map.rows);
    }

    fn copiedFrom(s: *Grids, g: *const Grid, cells: []const u8) ?*Grid {
        var it = s.grids.valueIterator();
        while (it.next()) |other| {
            if (other.* != g and other.*.text.ptr == cells.ptr and other.*.text.len == cells.len) return other.*;
        }
        return null;
    }

    fn load(s: *Grids, g: *Grid, map: *TileMap2D) void {
        const n = @as(usize, map.columns) * map.rows;
        const cells = gpa.alloc(u16, n) catch @panic("oom");
        var orients: []Orient = &.{};
        const from = s.copiedFrom(g, map.cells);
        if (from) |src| {
            @memset(cells, empty);
            if (src.orients.len != 0) {
                orients = gpa.alloc(Orient, n) catch @panic("oom");
                @memset(orients, .{});
            }
            for (0..@min(map.rows, src.rows)) |y| {
                for (0..@min(map.columns, src.columns)) |x| {
                    cells[y * map.columns + x] = src.cells[y * src.columns + x];
                    if (orients.len != 0) orients[y * map.columns + x] = src.orients[y * src.columns + x];
                }
            }
        } else {
            var diag: scene.Diag = .{};
            decode(.{ .text = map.cells, .cells = cells, .orients = &orients, .diag = &diag }) catch {
                log.err("tilemap2d: the cells of a {d} x {d} map of {s}: {s}\n", .{ map.columns, map.rows, map.tile_set, diag.message() });
            };
        }
        const text = gpa.dupe(u8, map.cells) catch @panic("oom");
        s.retire(g.text);
        g.replace(.{ .columns = map.columns, .rows = map.rows, .cells = cells, .orients = orients });
        g.text = text;
        map.cells = text;
        g.version +%= 1;
        g.stale = if (from) |src| src.stale else false;
    }

    fn regrid(g: *Grid, map: *TileMap2D, columns: u32, rows: u32) void {
        const n = @as(usize, columns) * rows;
        const cells = gpa.alloc(u16, n) catch @panic("oom");
        @memset(cells, empty);
        const orients: []Orient = if (g.orients.len == 0) &.{} else gpa.alloc(Orient, n) catch @panic("oom");
        @memset(orients, .{});
        for (0..@min(rows, g.rows)) |y| {
            for (0..@min(columns, g.columns)) |x| {
                cells[y * columns + x] = g.cells[y * g.columns + x];
                if (orients.len != 0) orients[y * columns + x] = g.orients[y * g.columns + x];
            }
        }
        g.replace(.{ .columns = columns, .rows = rows, .cells = cells, .orients = orients });
        map.columns = columns;
        map.rows = rows;
        g.changed();
    }

    pub fn sweep(s: *Grids, w: *ecs.World) void {
        var gone: std.ArrayList(u64) = .empty;
        defer gone.deinit(gpa);
        var it = s.grids.iterator();
        while (it.next()) |kv| {
            const e = kv.value_ptr.*.entity;
            if (!w.isAlive(e) or !w.has(TileMap2D, e)) gone.append(gpa, kv.key_ptr.*) catch @panic("oom");
        }
        for (gone.items) |k| {
            const g = s.grids.fetchRemove(k).?.value;
            gpa.free(g.cells);
            gpa.free(g.orients);
            s.retire(g.text);
            gpa.destroy(g);
        }
        s.collect(w);
    }
};

/// A tile map with its cells, tile set and world transform: what a game reads and changes. Valid until the
/// next structural change of the world (a spawn, a destroy, an add or a remove).
pub const Map = struct {
    map: *TileMap2D,
    grid: *Grids.Grid,
    tile_set: *const TileSet,
    at: transform.GlobalTransform2D,

    /// The map on `e`, or null when `e` has no `TileMap2D` or its tile set does not load.
    pub fn of(w: *ecs.World, e: ecs.Entity) ?Map {
        const map = w.get(TileMap2D, e) orelse return null;
        const tiles = TileSets.of(w).get(map.tile_set) orelse return null;
        const at: transform.GlobalTransform2D = if (w.get(transform.GlobalTransform2D, e)) |g| g.* else if (w.get(transform.Transform2D, e)) |t| .of(t.*) else .{};
        return .{ .map = map, .grid = Grids.of(w).grid(w, e, map), .tile_set = tiles, .at = at };
    }

    pub fn contains(mp: Map, c: Cell) bool {
        return c.x >= 0 and c.y >= 0 and c.x < mp.grid.columns and c.y < mp.grid.rows;
    }

    fn index(mp: Map, x: i32, y: i32) usize {
        return @as(usize, @intCast(y)) * mp.grid.columns + @as(usize, @intCast(x));
    }

    /// The tile of cell (x, y), or `empty` for an empty cell and a cell outside the map.
    pub fn get(mp: Map, x: i32, y: i32) u16 {
        if (!mp.contains(.{ .x = x, .y = y })) return empty;
        return mp.grid.cells[mp.index(x, y)];
    }

    /// How the tile of cell (x, y) sits in it. Plain for an empty cell and a cell outside the map.
    pub fn orient(mp: Map, x: i32, y: i32) Orient {
        if (!mp.contains(.{ .x = x, .y = y })) return .{};
        return mp.grid.orientAt(mp.index(x, y));
    }

    /// Puts the tile `value` (or `empty`) in cell (x, y), not flipped and not turned. A cell outside the
    /// map is left alone.
    pub fn set(mp: Map, x: i32, y: i32, value: u16) void {
        mp.put(.{ .x = x, .y = y, .tile = value });
    }

    /// Puts `tile` (or `empty`) in cell (x, y), flipped and turned as `orient` says. A cell outside the map
    /// is left alone.
    pub fn put(mp: Map, o: struct { x: i32, y: i32, tile: u16, orient: Orient = .{} }) void {
        if (!mp.contains(.{ .x = o.x, .y = o.y })) return;
        mp.grid.put(mp.index(o.x, o.y), o.tile, o.orient);
    }

    /// Puts `tile`, not flipped and not turned, in the `w` x `h` cells whose top left is (x, y), the part
    /// inside the map.
    pub fn fillRect(mp: Map, o: struct { x: i32, y: i32, w: u32, h: u32, tile: u16 }) void {
        const cols: i64 = mp.grid.columns;
        const rows: i64 = mp.grid.rows;
        const x0: usize = @intCast(std.math.clamp(@as(i64, o.x), 0, cols));
        const y0: usize = @intCast(std.math.clamp(@as(i64, o.y), 0, rows));
        const x1: usize = @intCast(std.math.clamp(@as(i64, o.x) + o.w, 0, cols));
        const y1: usize = @intCast(std.math.clamp(@as(i64, o.y) + o.h, 0, rows));
        if (x0 >= x1 or y0 >= y1) return;
        for (y0..y1) |y| {
            @memset(mp.grid.cells[y * mp.grid.columns + x0 .. y * mp.grid.columns + x1], o.tile);
            if (mp.grid.orients.len != 0) @memset(mp.grid.orients[y * mp.grid.columns + x0 .. y * mp.grid.columns + x1], .{});
        }
        mp.grid.changed();
    }

    /// Puts in `out` cell (x, y) and every cell joined to it by an edge through cells that hold the same
    /// tile in the same orientation: the cells a paint bucket fills. None for a cell outside the map.
    pub fn joined(mp: Map, o: struct { gpa: std.mem.Allocator, x: i32, y: i32, out: *std.ArrayList(Cell) }) void {
        o.out.clearRetainingCapacity();
        if (!mp.contains(.{ .x = o.x, .y = o.y })) return;
        const g = mp.grid;
        const start = mp.index(o.x, o.y);
        const visited = gpa.alloc(bool, g.cells.len) catch @panic("oom");
        defer gpa.free(visited);
        @memset(visited, false);
        visited[start] = true;
        o.out.append(o.gpa, .{ .x = o.x, .y = o.y }) catch @panic("oom");
        var next: usize = 0;
        while (next < o.out.items.len) : (next += 1) {
            const c = o.out.items[next];
            for ([_]Cell{ .{ .x = c.x + 1, .y = c.y }, .{ .x = c.x - 1, .y = c.y }, .{ .x = c.x, .y = c.y + 1 }, .{ .x = c.x, .y = c.y - 1 } }) |nb| {
                if (!mp.contains(nb)) continue;
                const i = mp.index(nb.x, nb.y);
                if (visited[i] or g.cells[i] != g.cells[start] or g.orientAt(i) != g.orientAt(start)) continue;
                visited[i] = true;
                o.out.append(o.gpa, nb) catch @panic("oom");
            }
        }
    }

    /// Puts the tile `value`, not flipped and not turned, in the cells `joined` gives for cell (x, y), as a
    /// paint bucket does. Returns how many cells changed.
    pub fn floodFill(mp: Map, x: i32, y: i32, value: u16) usize {
        if (mp.get(x, y) == value and mp.orient(x, y).plain()) return 0;
        var cells: std.ArrayList(Cell) = .empty;
        defer cells.deinit(gpa);
        mp.joined(.{ .gpa = gpa, .x = x, .y = y, .out = &cells });
        for (cells.items) |c| mp.put(.{ .x = c.x, .y = c.y, .tile = value });
        return cells.items.len;
    }

    /// Makes the map `columns` x `rows` cells. A cell keeps its tile while it is inside both sizes; new
    /// cells are empty.
    pub fn resize(mp: Map, columns: u32, rows: u32) void {
        Grids.regrid(mp.grid, mp.map, columns, rows);
    }

    /// The cell under the world point `p`, which may be outside the map. Null when the map has no area (a
    /// scale of 0 on an axis) or the cell's column or row does not fit an `i32`.
    pub fn cellAt(mp: Map, p: Vec2) ?Cell {
        const d = p.sub(mp.at.pos);
        const cs = m.det.cos(-mp.at.rot);
        const sn = m.det.sin(-mp.at.rot);
        const r = v2(d.x * cs - d.y * sn, d.x * sn + d.y * cs);
        const size = mp.tile_set.tileSize().mul(mp.at.scale);
        const x = @floor(r.x / size.x);
        const y = @floor(r.y / size.y);
        const lo: f32 = -2147483648.0;
        const hi: f32 = 2147483648.0;
        if (!(x >= lo and x < hi and y >= lo and y < hi)) return null;
        return .{ .x = @intFromFloat(x), .y = @intFromFloat(y) };
    }

    /// The world point at the middle of cell `c`.
    pub fn worldOf(mp: Map, c: Cell) Vec2 {
        return mp.toWorld(v2(@as(f32, @floatFromInt(c.x)) + 0.5, @as(f32, @floatFromInt(c.y)) + 0.5));
    }

    /// The world point of `p`, a point in cells from the top left corner of the map.
    pub fn toWorld(mp: Map, p: Vec2) Vec2 {
        const local = p.mul(mp.tile_set.tileSize().mul(mp.at.scale));
        const cs = m.det.cos(mp.at.rot);
        const sn = m.det.sin(mp.at.rot);
        return mp.at.pos.add(v2(local.x * cs - local.y * sn, local.x * sn + local.y * cs));
    }

    /// What the tile of cell `c` means, or null for an empty cell and a cell outside the map.
    pub fn tile(mp: Map, c: Cell) ?*const Tile {
        return mp.tile_set.tile(mp.get(c.x, c.y));
    }

    /// An agent may walk on cell `c`: it holds a tile whose `walkable` is set.
    pub fn walkable(mp: Map, c: Cell) bool {
        const t = mp.tile(c) orelse return false;
        return t.walkable;
    }

    pub const Blocking = enum {
        /// The colliders of the solid tiles: full tiles, merged, and each collision rect.
        bodies,
        /// What an agent may not cross: the tiles that are full or not walkable, merged, and each collision rect
        /// of a walkable tile. Empty cells are left out.
        agents,
        /// The platforms of the `one_way` tiles: the `Tile.area` of each, whole tiles merged along their row.
        one_way,
        /// The sensors of the `trigger` tiles: the `Tile.area` of each, whole tiles merged along their row.
        triggers,
    };

    /// The rectangles, in cells, that block `what`: whole tiles merged into as few rectangles as a greedy pass
    /// over the rows finds (a run along a row, grown down while the rows below have it), and each collision
    /// rect of a tile that is not merged alone. A `one_way` or `trigger` tile blocks no body, and an agent
    /// only when it is not walkable; `.one_way` and `.triggers` give the areas of those tiles.
    pub fn blocks(mp: Map, what: Blocking, out: *std.ArrayList(Rect)) void {
        out.clearRetainingCapacity();
        const g = mp.grid;
        const cols: usize = g.columns;
        const used = gpa.alloc(bool, g.cells.len) catch @panic("oom");
        defer gpa.free(used);
        @memset(used, false);
        const rule = struct {
            fn whole(tiles: *const TileSet, cell: u16, w: Blocking) bool {
                const t = tiles.tile(cell) orelse return false;
                return switch (w) {
                    .bodies => t.collision == .full and !t.one_way and !t.trigger,
                    .agents => (t.collision == .full and !t.one_way and !t.trigger) or !t.walkable,
                    .one_way => t.one_way and t.collision != .rect,
                    .triggers => t.trigger and t.collision != .rect,
                };
            }
        };
        const by_row = what == .one_way or what == .triggers;
        for (0..g.rows) |y| {
            for (0..cols) |x| {
                const cell = g.cells[y * cols + x];
                const t = mp.tile_set.tile(cell) orelse continue;
                if (!rule.whole(mp.tile_set, cell, what)) {
                    const has = switch (what) {
                        .bodies, .agents => !t.one_way and !t.trigger,
                        .one_way => t.one_way,
                        .triggers => t.trigger,
                    };
                    switch (t.collision) {
                        .rect => |r| if (has) {
                            const turned = g.orientAt(y * cols + x).apply(r);
                            out.append(gpa, .{ .pos = turned.pos.add(v2(@floatFromInt(x), @floatFromInt(y))), .size = turned.size }) catch @panic("oom");
                        },
                        .none, .full => {},
                    }
                    continue;
                }
                if (used[y * cols + x]) continue;
                var w: usize = 1;
                while (x + w < cols and !used[y * cols + x + w] and rule.whole(mp.tile_set, g.cells[y * cols + x + w], what)) w += 1;
                var h: usize = 1;
                grow: while (!by_row and y + h < g.rows) : (h += 1) {
                    for (x..x + w) |xx| {
                        const i = (y + h) * cols + xx;
                        if (used[i] or !rule.whole(mp.tile_set, g.cells[i], what)) break :grow;
                    }
                }
                for (y..y + h) |yy| @memset(used[yy * cols + x .. yy * cols + x + w], true);
                out.append(gpa, .{ .pos = v2(@floatFromInt(x), @floatFromInt(y)), .size = v2(@floatFromInt(w), @floatFromInt(h)) }) catch @panic("oom");
            }
        }
    }

    pub const Flag = enum { one_way, trigger };

    /// Puts in `out` the cells whose tile has `flag` and whose `Tile.area` overlaps or touches a box in the
    /// world: `half` wide and high on each side of `center`, with its sides along the axes of the world.
    /// The turn and the scale of the map count. `out` grows with `gpa`. For a `trigger_enter` of the map,
    /// the box of the entity that went in gives the trigger tiles it touched.
    pub fn flagged(mp: Map, o: struct { gpa: std.mem.Allocator, flag: Flag, center: Vec2, half: Vec2, out: *std.ArrayList(Cell) }) void {
        o.out.clearRetainingCapacity();
        const size = mp.tile_set.tileSize().mul(mp.at.scale);
        if (size.x == 0 or size.y == 0) return;
        const ux = v2(m.det.cos(mp.at.rot), m.det.sin(mp.at.rot));
        const uy = v2(-ux.y, ux.x);
        var lo = v2(std.math.inf(f32), std.math.inf(f32));
        var hi = v2(-std.math.inf(f32), -std.math.inf(f32));
        for ([_]Vec2{ v2(-1, -1), v2(1, -1), v2(1, 1), v2(-1, 1) }) |corner| {
            const d = o.center.add(corner.mul(o.half)).sub(mp.at.pos);
            const local = v2(d.dot(ux) / size.x, d.dot(uy) / size.y);
            lo = v2(@min(lo.x, local.x), @min(lo.y, local.y));
            hi = v2(@max(hi.x, local.x), @max(hi.y, local.y));
        }
        const g = mp.grid;
        const x0: usize = @intFromFloat(std.math.clamp(@floor(lo.x) - 1, 0, @as(f32, @floatFromInt(g.columns))));
        const y0: usize = @intFromFloat(std.math.clamp(@floor(lo.y) - 1, 0, @as(f32, @floatFromInt(g.rows))));
        const x1: usize = @intFromFloat(std.math.clamp(@ceil(hi.x) + 1, 0, @as(f32, @floatFromInt(g.columns))));
        const y1: usize = @intFromFloat(std.math.clamp(@ceil(hi.y) + 1, 0, @as(f32, @floatFromInt(g.rows))));
        for (y0..y1) |y| for (x0..x1) |x| {
            const t = mp.tile_set.tile(g.cells[y * g.columns + x]) orelse continue;
            const has = switch (o.flag) {
                .one_way => t.one_way,
                .trigger => t.trigger,
            };
            if (!has) continue;
            const area = g.orientAt(y * g.columns + x).apply(t.area().?);
            const d = mp.toWorld(area.center().add(v2(@floatFromInt(x), @floatFromInt(y)))).sub(o.center);
            const hx = @abs(area.size.x * size.x) * 0.5;
            const hy = @abs(area.size.y * size.y) * 0.5;
            const apart = @abs(d.x) > o.half.x + hx * @abs(ux.x) + hy * @abs(uy.x) or
                @abs(d.y) > o.half.y + hx * @abs(ux.y) + hy * @abs(uy.y) or
                @abs(d.dot(ux)) > hx + o.half.x * @abs(ux.x) + o.half.y * @abs(ux.y) or
                @abs(d.dot(uy)) > hy + o.half.x * @abs(uy.x) + o.half.y * @abs(uy.y);
            if (!apart) o.out.append(o.gpa, .{ .x = @intCast(x), .y = @intCast(y) }) catch @panic("oom");
        };
    }

    /// Records the cells of the map that the views of `gx` can see into the canvas of its layer, one quad
    /// per cell in one batch, lit or plain as a `Sprite2D` is. `at` is where to draw it, its transform
    /// between two ticks.
    pub fn draw(mp: Map, o: struct { gx: *gfx.Gfx, assets: *Assets, at: transform.Transform2D }) void {
        const t = mp.map;
        const g = mp.grid;
        const ts = mp.tile_set;
        if (!t.visible or g.columns == 0 or g.rows == 0) return;
        const tex = o.assets.texture(ts.file.atlas);
        const ntex: ?*const gfx.Texture = if (ts.file.normal_atlas.len > 0) o.assets.texture(ts.file.normal_atlas) else null;
        const xf = gfx.Xform.make(o.at.pos, o.at.rot, o.at.scale);
        const per_output = o.gx.layerIsPerOutput(t.layer);
        const outputs: u8 = if (per_output) o.gx.outputCount() else 1;
        for (0..outputs) |oi| {
            const out: u8 = @intCast(oi);
            var span = mp.seen(.{ .gx = o.gx, .xf = xf, .output = if (per_output) out else null });
            if (span.x0 >= span.x1 or span.y0 >= span.y1) continue;
            const cv = o.gx.layerFor(t.layer, out);
            const soft = t.lit and o.gx.lights2d.soft_used;
            const normals: ?*gfx.Canvas = if (soft) o.gx.tryLayer(t.normal_layer, out) else null;
            const speculars: ?*gfx.Canvas = if (soft) o.gx.tryLayer(t.specular_layer, out) else null;
            const was = .{ cv.xf, cv.z, cv.lit };
            cv.xf = was[0].mul(xf);
            cv.z = t.z;
            defer {
                cv.xf = was[0];
                cv.z = was[1];
                cv.lit = was[2];
            }
            const size = ts.tileSize();
            const inset: f32 = if (t.filter == .linear) 0.5 else 0;
            const base = cv.xf;
            while (span.y0 < span.y1) : (span.y0 += 1) {
                var x = span.x0;
                while (x < span.x1) : (x += 1) {
                    const cell = g.cells[span.y0 * g.columns + x];
                    if (cell >= ts.count) continue;
                    const r = ts.rect(cell);
                    const at = g.orientAt(span.y0 * g.columns + x);
                    var q: lights2d.Quad = .{
                        .rect = .{ .pos = v2(@as(f32, @floatFromInt(x)) * size.x, @as(f32, @floatFromInt(span.y0)) * size.y), .size = size },
                        .uv0 = v2((r.pos.x + inset) / tex.w, (r.pos.y + inset) / tex.h),
                        .uv1 = v2((r.pos.x + r.size.x - inset) / tex.w, (r.pos.y + r.size.y - inset) / tex.h),
                        .tint = t.modulate,
                        .light_layers = t.light_layers,
                        .wrap = if (t.filter == .nearest) .clamp_nearest else .clamp,
                    };
                    if (at.flip) std.mem.swap(f32, &q.uv0.x, &q.uv1.x);
                    if (at.turns != 0) {
                        const mid = q.rect.center();
                        const axis: [4][2]f32 = .{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
                        const ax = axis[at.turns];
                        cv.xf = base.mul(.{ .ax = ax[0], .ay = ax[1], .bx = -ax[1], .by = ax[0], .ox = mid.x, .oy = mid.y });
                        const half = if (at.turns == 2) size.scale(0.5) else v2(size.y * 0.5, size.x * 0.5);
                        q.rect = .{ .pos = half.scale(-1), .size = half.scale(2) };
                    }
                    defer cv.xf = base;
                    if (t.lit) {
                        lights2d.drawQuad(cv, normals, speculars, .{ .diffuse = tex, .normal = ntex }, q);
                    } else {
                        cv.lit = false;
                        const e = q.rect.end();
                        cv.quadWrap(.{ .tex = tex, .repeat = q.wrap, .p = .{ q.rect.pos, v2(e.x, q.rect.pos.y), e, v2(q.rect.pos.x, e.y) }, .uv = .{ q.uv0, v2(q.uv1.x, q.uv0.y), q.uv1, v2(q.uv0.x, q.uv1.y) }, .col = @splat(q.tint) });
                    }
                }
            }
        }
    }

    const Span = struct { x0: usize, y0: usize, x1: usize, y1: usize };

    fn seen(mp: Map, o: struct { gx: *gfx.Gfx, xf: gfx.Xform, output: ?u8 }) Span {
        const tile_px = mp.tile_set.tileSize();
        const det = o.xf.ax * o.xf.by - o.xf.bx * o.xf.ay;
        if (det == 0) return .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
        var lo = v2(std.math.inf(f32), std.math.inf(f32));
        var hi = v2(-std.math.inf(f32), -std.math.inf(f32));
        const canvas = v2(o.gx.frame.canvas.x, o.gx.frame.canvas.y);
        var views: [gfx.max_views + 8]Rect = undefined;
        var n: usize = 0;
        const first: u8 = o.output orelse 0;
        const last: u8 = if (o.output) |out| out + 1 else o.gx.outputCount();
        for (first..last) |oi| {
            const view = o.gx.outputView(@intCast(oi));
            const half = canvas.scale(0.5 / @max(view.zoom, 1e-6));
            if (n < views.len) views[n] = .{ .pos = view.center.sub(half), .size = half.scale(2) };
            n += 1;
        }
        for (0..gfx.max_views) |slot| {
            const req = o.gx.viewRequest(@intCast(slot));
            if (!req.draw or req.w <= 0 or req.h <= 0) continue;
            const own: ?Rect = if (req.zoom_px > 0) blk: {
                const half = v2(@floatFromInt(req.w), @floatFromInt(req.h)).scale(0.5 / req.zoom_px);
                break :blk .{ .pos = req.center.sub(half), .size = half.scale(2) };
            } else if (req.view2d) |view| blk: {
                const half = canvas.scale(0.5 / @max(view.zoom, 1e-6));
                break :blk .{ .pos = view.center.sub(half), .size = half.scale(2) };
            } else null;
            if (n < views.len) views[n] = own orelse continue;
            n += 1;
        }
        for (views[0..@min(n, views.len)]) |vr| {
            const e = vr.end();
            for ([_]Vec2{ vr.pos, v2(e.x, vr.pos.y), e, v2(vr.pos.x, e.y) }) |p| {
                const d = p.sub(v2(o.xf.ox, o.xf.oy));
                const local = v2((o.xf.by * d.x - o.xf.bx * d.y) / det / tile_px.x, (-o.xf.ay * d.x + o.xf.ax * d.y) / det / tile_px.y);
                lo = v2(@min(lo.x, local.x), @min(lo.y, local.y));
                hi = v2(@max(hi.x, local.x), @max(hi.y, local.y));
            }
        }
        const clampTo = struct {
            fn f(v: f32, n_cells: u32) usize {
                return @intFromFloat(std.math.clamp(v, 0, @as(f32, @floatFromInt(n_cells))));
            }
        };
        return .{
            .x0 = clampTo.f(@floor(lo.x) - 1, mp.grid.columns),
            .y0 = clampTo.f(@floor(lo.y) - 1, mp.grid.rows),
            .x1 = clampTo.f(@ceil(hi.x) + 1, mp.grid.columns),
            .y1 = clampTo.f(@ceil(hi.y) + 1, mp.grid.rows),
        };
    }
};

/// Reads the text of `TileMap2D.cells` into `cells`, row by row; cells the text leaves out are empty.
/// `orients` stays as it is while no cell of the text is flipped or turned; the first one that is makes it
/// a slice as long as `cells`, which the caller frees with `fileio.alloc`.
pub fn decode(o: struct { text: []const u8, cells: []u16, orients: *[]Orient, diag: *scene.Diag }) error{InvalidCells}!void {
    @memset(o.cells, empty);
    var at: usize = 0;
    var it = std.mem.tokenizeScalar(u8, o.text, ' ');
    while (it.next()) |tok| {
        const star = std.mem.findScalar(u8, tok, '*');
        const head = tok[0 .. star orelse tok.len];
        const digits = head[0 .. std.mem.findNone(u8, head, "0123456789") orelse head.len];
        const tile: u16 = if (std.mem.eql(u8, head, ".")) empty else std.fmt.parseInt(u16, digits, 10) catch {
            o.diag.print("\"{s}\" is not a tile index or `.`", .{tok});
            return error.InvalidCells;
        };
        if (tile == empty and !std.mem.eql(u8, head, ".")) {
            o.diag.print("tile {d} is past the last index, {d}", .{ tile, empty - 1 });
            return error.InvalidCells;
        }
        var orient: Orient = .{};
        if (tile != empty) {
            var rest = head[digits.len..];
            if (std.mem.startsWith(u8, rest, "h")) {
                orient.flip = true;
                rest = rest[1..];
            }
            orient.turns = if (rest.len == 0) 0 else if (std.mem.eql(u8, rest, "r")) 1 else if (std.mem.eql(u8, rest, "r2")) 2 else if (std.mem.eql(u8, rest, "r3")) 3 else {
                o.diag.print("\"{s}\" has more after its tile index than `h` for a flip and `r`, `r2` or `r3` for turns", .{tok});
                return error.InvalidCells;
            };
        }
        const n: usize = if (star) |s| std.fmt.parseInt(usize, tok[s + 1 ..], 10) catch {
            o.diag.print("\"{s}\" needs a count after `*`", .{tok});
            return error.InvalidCells;
        } else 1;
        if (n > o.cells.len - at) {
            o.diag.print("the text holds more than the {d} cells of the map", .{o.cells.len});
            return error.InvalidCells;
        }
        @memset(o.cells[at .. at + n], tile);
        if (!orient.plain()) {
            if (o.orients.len == 0) {
                o.orients.* = gpa.alloc(Orient, o.cells.len) catch @panic("oom");
                @memset(o.orients.*, .{});
            }
            @memset(o.orients.*[at .. at + n], orient);
        }
        at += n;
    }
}

/// Writes `cells` as `TileMap2D.cells` holds them: runs of one tile in one orientation as `tile*n`, empty
/// cells as `.`, and the empty cells at the end left out. `orients` is empty, or as long as `cells`.
pub fn encode(o: struct { cells: []const u16, orients: []const Orient = &.{}, w: *std.Io.Writer }) std.Io.Writer.Error!void {
    const cells = o.cells;
    var end = cells.len;
    while (end > 0 and cells[end - 1] == empty) end -= 1;
    var i: usize = 0;
    while (i < end) {
        const orient: Orient = if (o.orients.len == 0 or cells[i] == empty) .{} else o.orients[i];
        var n: usize = 1;
        while (i + n < end and cells[i + n] == cells[i] and (cells[i] == empty or o.orients.len == 0 or o.orients[i + n] == orient)) n += 1;
        if (i > 0) try o.w.writeByte(' ');
        if (cells[i] == empty) try o.w.writeByte('.') else try o.w.print("{d}", .{cells[i]});
        if (orient.flip) try o.w.writeByte('h');
        switch (orient.turns) {
            0 => {},
            1 => try o.w.writeByte('r'),
            2, 3 => try o.w.print("r{d}", .{orient.turns}),
        }
        if (n > 1) try o.w.print("*{d}", .{n});
        i += n;
    }
}

test "tilemap2d: (a codec, too many texts to reach through a scene) cells read back as they were written, with each of the 8 orientations" {
    const Case = struct { text: []const u8, cells: []const u16, orients: []const Orient = &.{}, canonical: ?[]const u8 = null };
    const e = empty;
    const p: Orient = .{};
    const cases = [_]Case{
        .{ .text = "", .cells = &.{ e, e, e, e } },
        .{ .text = "0*4", .cells = &.{ 0, 0, 0, 0 } },
        .{ .text = ". 3*2", .cells = &.{ e, 3, 3, e } },
        .{ .text = "1 2 3 4", .cells = &.{ 1, 2, 3, 4 } },
        .{ .text = "  .*2   7 ", .cells = &.{ e, e, 7, e }, .canonical = ".*2 7" },
        .{ .text = "65534 .", .cells = &.{ 65534, e, e, e }, .canonical = "65534" },
        .{ .text = "12 12h 12r 12r2", .cells = &.{ 12, 12, 12, 12 }, .orients = &.{ p, .{ .flip = true }, .{ .turns = 1 }, .{ .turns = 2 } } },
        .{ .text = "12r3 12hr 12hr2 12hr3", .cells = &.{ 12, 12, 12, 12 }, .orients = &.{ .{ .turns = 3 }, .{ .flip = true, .turns = 1 }, .{ .flip = true, .turns = 2 }, .{ .flip = true, .turns = 3 } } },
        .{ .text = "7hr*2 7*2", .cells = &.{ 7, 7, 7, 7 }, .orients = &.{ .{ .flip = true, .turns = 1 }, .{ .flip = true, .turns = 1 }, p, p } },
        .{ .text = "7r 7r 7h .", .cells = &.{ 7, 7, 7, e }, .orients = &.{ .{ .turns = 1 }, .{ .turns = 1 }, .{ .flip = true }, p }, .canonical = "7r*2 7h" },
        .{ .text = "3r2 4r2*2 .", .cells = &.{ 3, 4, 4, e }, .orients = &.{ .{ .turns = 2 }, .{ .turns = 2 }, .{ .turns = 2 }, p }, .canonical = "3r2 4r2*2" },
    };
    for (cases) |c| {
        var grid: [4]u16 = undefined;
        var orients: []Orient = &.{};
        defer gpa.free(orients);
        var diag: scene.Diag = .{};
        try decode(.{ .text = c.text, .cells = &grid, .orients = &orients, .diag = &diag });
        try std.testing.expectEqualSlices(u16, c.cells, &grid);
        try std.testing.expectEqualSlices(Orient, c.orients, orients);
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        try encode(.{ .cells = &grid, .orients = orients, .w = &out.writer });
        try std.testing.expectEqualStrings(c.canonical orelse c.text, out.written());
    }
    const bad = [_]struct { text: []const u8, message: []const u8 }{
        .{ .text = "x", .message = "\"x\" is not a tile index or `.`" },
        .{ .text = "1*", .message = "\"1*\" needs a count after `*`" },
        .{ .text = "1*5", .message = "more than the 4 cells" },
        .{ .text = "65535", .message = "past the last index" },
        .{ .text = "-1", .message = "\"-1\" is not a tile index" },
        .{ .text = ".h", .message = "\".h\" is not a tile index or `.`" },
        .{ .text = "3x", .message = "\"3x\" has more after its tile index than `h` for a flip" },
        .{ .text = "3r4", .message = "\"3r4\" has more after its tile index" },
        .{ .text = "3rh", .message = "\"3rh\" has more after its tile index" },
        .{ .text = "3hh*2", .message = "\"3hh*2\" has more after its tile index" },
    };
    for (bad) |b| {
        var grid: [4]u16 = undefined;
        var orients: []Orient = &.{};
        defer gpa.free(orients);
        var diag: scene.Diag = .{};
        try std.testing.expectError(error.InvalidCells, decode(.{ .text = b.text, .cells = &grid, .orients = &orients, .diag = &diag }));
        try std.testing.expect(std.mem.find(u8, diag.message(), b.message) != null);
    }
    const unit = Rect.r(0, 0.5, 0.25, 0.5);
    for ([_]struct { at: Orient, want: Rect }{
        .{ .at = .{}, .want = unit },
        .{ .at = .{ .flip = true }, .want = Rect.r(0.75, 0.5, 0.25, 0.5) },
        .{ .at = .{ .turns = 1 }, .want = Rect.r(0, 0, 0.5, 0.25) },
        .{ .at = .{ .turns = 2 }, .want = Rect.r(0.75, 0, 0.25, 0.5) },
        .{ .at = .{ .turns = 3 }, .want = Rect.r(0.5, 0.75, 0.5, 0.25) },
        .{ .at = .{ .flip = true, .turns = 1 }, .want = Rect.r(0, 0.75, 0.5, 0.25) },
    }) |c| {
        try std.testing.expect(c.at.apply(unit).eql(c.want));
        const mid = c.want.center();
        const back = c.at.source(mid);
        try std.testing.expectApproxEqAbs(unit.center().x, back.x, 1e-6);
        try std.testing.expectApproxEqAbs(unit.center().y, back.y, 1e-6);
    }
    try std.testing.expectEqual(Orient{ .flip = true, .turns = 3 }, (Orient{ .turns = 1 }).flipped());
    try std.testing.expectEqual(Orient{ .turns = 0 }, (Orient{ .turns = 3 }).turned());
}

test "tilemap2d: (a file format, too many inputs to reach through a game) a tile set reads its tiles, is written as text that reads back the same, and names the line of a mistake" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const as = try Assets.create(.{ .gpa = std.testing.allocator });
    defer as.destroy();
    as.registerTexture("tiles.png", .{ .w = 36, .h = 20 });
    as.registerTexture("a.png", .{ .w = 36, .h = 20 });
    var diag: scene.Diag = .{};
    const ts = try TileSet.parse(.{ .arena = arena.allocator(), .name = "t.tileset", .assets = as, .diag = &diag, .bytes =
        \\.{
        \\    .version = 1,
        \\    .atlas = "tiles.png",
        \\    .tile_size = .{ 8, 8 },
        \\    .margin = 1,
        \\    .spacing = 2,
        \\    .tiles = .{
        \\        .{ .index = 1, .name = "wall", .collision = .full, .walkable = false },
        \\        .{ .index = 5, .value = -3, .collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } } },
        \\    },
        \\}
    });
    try std.testing.expectEqual(@as(u32, 3), ts.columns);
    try std.testing.expectEqual(@as(u32, 6), ts.count);
    try std.testing.expect(ts.tile(1).?.collision == .full and !ts.tile(1).?.walkable);
    try std.testing.expectEqualStrings("wall", ts.tile(1).?.name);
    try std.testing.expectEqual(@as(i32, -3), ts.tile(5).?.value);
    try std.testing.expect(ts.tile(0).?.collision == .none and ts.tile(0).?.walkable);
    try std.testing.expect(ts.tile(6) == null and ts.tile(empty) == null);
    try std.testing.expect(ts.rect(4).eql(Rect.r(11, 11, 8, 8)));

    var written: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer written.deinit();
    var all = ts.file;
    all.tiles = ts.tiles;
    try all.write(&written.writer);
    try std.testing.expectEqualStrings(
        \\.{
        \\    .version = 1,
        \\    .atlas = "tiles.png",
        \\    .tile_size = .{ 8, 8 },
        \\    .margin = 1,
        \\    .spacing = 2,
        \\    .tiles = .{
        \\        .{ .index = 1, .name = "wall", .collision = .full, .walkable = false },
        \\        .{ .index = 5, .value = -3, .collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } } },
        \\    },
        \\}
        \\
    , written.written());
    const again = try TileSet.parse(.{ .arena = arena.allocator(), .name = "t.tileset", .assets = as, .diag = &diag, .bytes = try arena.allocator().dupeSentinel(u8, written.written(), 0) });
    try std.testing.expectEqual(ts.count, again.count);
    try std.testing.expect(again.tile(5).?.collision.rect.eql(Rect.r(0, 0.5, 1, 0.5)) and again.tile(5).?.value == -3);

    const bad = [_]struct { text: [:0]const u8, message: []const u8 }{
        .{ .text = ".{ .version = 1 }", .message = "t.tileset:1:1: error: missing .atlas" },
        .{ .text = ".{ .version = 1, .atlas = \"a.png\",\n .tile_size = .{ 0, 8 } }", .message = "t.tileset:2:15: error: a tile is at least 1 x 1 texels" },
        .{ .text = ".{ .version = 1, .atlas = \"a.png\",\n .tile_size = .{ 64, 8 } }", .message = "t.tileset:2:15: error: the atlas a.png is 36 x 20 texels and holds no tile of 64 x 8" },
        .{ .text = ".{ .version = 1, .atlas = \"a.png\", .tile_size = .{ 8, 8 }, .tiles = .{\n .{ .index = 2 },\n .{ .index = 2 } } }", .message = "t.tileset:3:2: error: tile 2 is listed twice" },
        .{ .text = ".{ .version = 1, .atlas = \"a.png\", .tile_size = .{ 8, 8 }, .tiles = .{\n .{ .index = 8 } } }", .message = "t.tileset:2:2: error: tile 8 is outside the atlas, which holds 8 tiles (0 to 7)" },
        .{ .text = ".{ .version = 1, .atlas = \"a.png\", .tile_size = .{ 8, 8 }, .tiles = .{\n .{ .index = 0, .collision = .{ .rect = .{ 0, 0.5, 1, 1 } } } } }", .message = "t.tileset:2:2: error: the collision rect of tile 0 is in tile units" },
        .{ .text = ".{ .version = 1, .atlas = \"a.png\",\n .tiels = .{} }", .message = "t.tileset:2:3: error: unknown field .tiels" },
        .{ .text = ".{ .version = 1, .atlas = \"gone.png\" }", .message = "t.tileset:1:1: error: the atlas gone.png is not in the asset folder" },
        .{ .text = ".{ .version = 1, .atlas = \"a.png\", .tiles = .{\n .{ .index = 0, .collision = .half } } }", .message = "t.tileset:2:30: error: unknown variant .half of Collision" },
        .{ .text = ".{ .version = 1, .atlas = \"a.png\", .tile_size = .{ 8, 8 }, .tiles = .{\n .{ .index = 0, .one_way = true, .trigger = true } } }", .message = "t.tileset:2:2: error: tile 0 is both .one_way and .trigger" },
    };
    for (bad) |b| {
        diag = .{};
        try std.testing.expectError(error.InvalidTileSet, TileSet.parse(.{ .arena = arena.allocator(), .name = "t.tileset", .bytes = b.text, .assets = as, .diag = &diag }));
        std.testing.expect(std.mem.startsWith(u8, diag.message(), b.message)) catch |err| {
            log.err("want {s}\n got {s}\n", .{ b.message, diag.message() });
            return err;
        };
    }
}

test "tilemap2d: (a text edit, too many layouts of a file to click through in the editor) a tile's entry is replaced, added or taken out of a tile set's text and every other byte stays" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const as = try Assets.create(.{ .gpa = std.testing.allocator });
    defer as.destroy();
    as.registerTexture("a.png", .{ .w = 32, .h = 16 });
    const by_hand =
        \\// ground tiles
        \\.{
        \\    .version = 1,
        \\    .atlas = "a.png", // 32 x 16
        \\    .tile_size = .{ 8, 8 },
        \\
        \\    .tiles = .{
        \\        // solid
        \\        .{ .index = 1, .name = "wall", .collision = .full }, // keep
        \\
        \\        .{ .index = 5, .value = -3 },
        \\    },
        \\}
        \\
    ;
    const in_a_row = ".{ .version = 1, .atlas = \"a.png\", .tile_size = .{ 8, 8 }, .tiles = .{ .{ .index = 1, .collision = .full }, .{ .index = 4, .value = 2 } } }";
    const no_tiles = ".{ .version = 1, .atlas = \"a.png\", .tile_size = .{ 8, 8 } }";
    const no_tiles_lines = ".{\n    .version = 1,\n    .tile_size = .{ 8, 8 },\n    .atlas = \"a.png\" // last\n}\n";
    const empty_tiles = ".{\n    .version = 1,\n    .atlas = \"a.png\",\n    .tile_size = .{ 8, 8 },\n    .tiles = .{},\n}\n";
    const half: Collision = .{ .rect = Rect.r(0, 0.5, 1, 0.5) };
    const Case = struct { text: [:0]const u8, tile: Tile, old: []const u8, new: []const u8 };
    for ([_]Case{
        .{ .text = by_hand, .tile = .{ .index = 1, .name = "wall", .collision = half }, .old = ".collision = .full }, // keep", .new = ".collision = .{ .rect = .{ 0, 0.5, 1, 0.5 } } }, // keep" },
        .{ .text = by_hand, .tile = .{ .index = 3, .collision = .full }, .old = "\n        .{ .index = 5", .new = "\n        .{ .index = 3, .collision = .full },\n        .{ .index = 5" },
        .{ .text = by_hand, .tile = .{ .index = 7, .walkable = false }, .old = ".value = -3 },\n", .new = ".value = -3 },\n        .{ .index = 7, .walkable = false },\n" },
        .{ .text = by_hand, .tile = .{ .index = 5, .value = -3, .trigger = true }, .old = ".value = -3 }", .new = ".value = -3, .trigger = true }" },
        .{ .text = by_hand, .tile = .{ .index = 0, .one_way = true }, .old = "        // solid\n", .new = "        // solid\n        .{ .index = 0, .one_way = true },\n" },
        .{ .text = by_hand, .tile = .{ .index = 5 }, .old = "        .{ .index = 5, .value = -3 },\n", .new = "" },
        .{ .text = by_hand, .tile = .{ .index = 1 }, .old = ".{ .index = 1, .name = \"wall\", .collision = .full }, // keep", .new = "// keep" },
        .{ .text = by_hand, .tile = .{ .index = 2 }, .old = "", .new = "" },
        .{ .text = in_a_row, .tile = .{ .index = 2, .collision = .full }, .old = ".{ .index = 4", .new = ".{ .index = 2, .collision = .full }, .{ .index = 4" },
        .{ .text = in_a_row, .tile = .{ .index = 6, .collision = .full }, .old = ".value = 2 }", .new = ".value = 2 }, .{ .index = 6, .collision = .full }" },
        .{ .text = in_a_row, .tile = .{ .index = 4 }, .old = ", .{ .index = 4, .value = 2 }", .new = "" },
        .{ .text = in_a_row, .tile = .{ .index = 1 }, .old = ".{ .index = 1, .collision = .full }, ", .new = "" },
        .{ .text = no_tiles, .tile = .{ .index = 0, .collision = .full }, .old = ".{ 8, 8 } }", .new = ".{ 8, 8 }, .tiles = .{ .{ .index = 0, .collision = .full } } }" },
        .{ .text = no_tiles_lines, .tile = .{ .index = 0, .collision = .full }, .old = "\"a.png\" // last\n", .new = "\"a.png\", // last\n    .tiles = .{\n        .{ .index = 0, .collision = .full },\n    },\n" },
        .{ .text = empty_tiles, .tile = .{ .index = 0, .collision = .full }, .old = ".tiles = .{},", .new = ".tiles = .{\n        .{ .index = 0, .collision = .full },\n    }," },
    }) |case| {
        var diag: scene.Diag = .{};
        const got = try TileSetFile.withTile(.{ .gpa = a, .name = "t.tileset", .text = case.text, .tile = case.tile, .diag = &diag });
        const want = if (case.old.len == 0) case.text else try std.mem.replaceOwned(u8, a, case.text, case.old, case.new);
        try std.testing.expect(case.old.len == 0 or std.mem.count(u8, case.text, case.old) == 1);
        try std.testing.expectEqualStrings(want, got);
        const ts = try TileSet.parse(.{ .arena = a, .name = "t.tileset", .bytes = try a.dupeSentinel(u8, got, 0), .assets = as, .diag = &diag });
        try std.testing.expect(reflect.eql(Tile, ts.tile(@intCast(case.tile.index)).?, &case.tile));
    }
}

test "tilemap2d: (a text edit, too many layouts of a file to click through in the editor) a top level field of a tile set's text is replaced or added and every other byte stays" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const as = try Assets.create(.{ .gpa = std.testing.allocator });
    defer as.destroy();
    as.registerTexture("a.png", .{ .w = 36, .h = 20 });
    as.registerTexture("b.png", .{ .w = 36, .h = 20 });
    const by_hand =
        \\// ground tiles
        \\.{
        \\    .version = 1,
        \\    .atlas = "a.png", // 36 x 20
        \\
        \\    .tile_size = .{ 8, 8 }, // texels
        \\    .tiles = .{
        \\        .{ .index = 1, .name = "wall" },
        \\    },
        \\}
        \\
    ;
    const in_a_row = ".{ .version = 1, .atlas = \"a.png\", .tile_size = .{ 8, 8 }, .tiles = .{ .{ .index = 1, .value = 2 } } }";
    const no_tiles = ".{ .version = 1, .atlas = \"a.png\" }";
    const no_tiles_lines = ".{\n    .version = 1,\n    .atlas = \"a.png\" // last\n}\n";
    const Case = struct { text: [:0]const u8, field: TileSetFile.Field, old: []const u8, new: []const u8 };
    for ([_]Case{
        .{ .text = by_hand, .field = .{ .atlas = "b.png" }, .old = "\"a.png\", // 36", .new = "\"b.png\", // 36" },
        .{ .text = by_hand, .field = .{ .tile_size = .{ 16, 10 } }, .old = ".{ 8, 8 }, // texels", .new = ".{ 16, 10 }, // texels" },
        .{ .text = by_hand, .field = .{ .spacing = 2 }, .old = "    .tiles = .{\n", .new = "    .spacing = 2,\n    .tiles = .{\n" },
        .{ .text = by_hand, .field = .{ .margin = 1 }, .old = "    .tiles = .{\n", .new = "    .margin = 1,\n    .tiles = .{\n" },
        .{ .text = by_hand, .field = .{ .normal_atlas = "b.png" }, .old = "    .tiles = .{\n", .new = "    .normal_atlas = \"b.png\",\n    .tiles = .{\n" },
        .{ .text = by_hand, .field = .{ .margin = 0 }, .old = "", .new = "" },
        .{ .text = in_a_row, .field = .{ .spacing = 2 }, .old = ".tiles = .{ .{", .new = ".spacing = 2, .tiles = .{ .{" },
        .{ .text = in_a_row, .field = .{ .tile_size = .{ 8, 10 } }, .old = ".{ 8, 8 }", .new = ".{ 8, 10 }" },
        .{ .text = no_tiles, .field = .{ .tile_size = .{ 8, 8 } }, .old = "\"a.png\" }", .new = "\"a.png\", .tile_size = .{ 8, 8 } }" },
        .{ .text = no_tiles_lines, .field = .{ .margin = 1 }, .old = "\"a.png\" // last\n", .new = "\"a.png\", // last\n    .margin = 1,\n" },
    }) |case| {
        var diag: scene.Diag = .{};
        const got = try TileSetFile.withField(.{ .gpa = a, .name = "t.tileset", .text = case.text, .field = case.field, .diag = &diag });
        const want = if (case.old.len == 0) case.text else try std.mem.replaceOwned(u8, a, case.text, case.old, case.new);
        try std.testing.expect(case.old.len == 0 or std.mem.count(u8, case.text, case.old) == 1);
        try std.testing.expectEqualStrings(want, got);
        const ts = try TileSet.parse(.{ .arena = a, .name = "t.tileset", .bytes = try a.dupeSentinel(u8, got, 0), .assets = as, .diag = &diag });
        switch (case.field) {
            .atlas => |v| try std.testing.expectEqualStrings(v, ts.file.atlas),
            .normal_atlas => |v| try std.testing.expectEqualStrings(v, ts.file.normal_atlas),
            .tile_size => |v| try std.testing.expectEqual(v, ts.file.tile_size),
            .margin => |v| try std.testing.expectEqual(v, ts.file.margin),
            .spacing => |v| try std.testing.expectEqual(v, ts.file.spacing),
        }
    }
}
