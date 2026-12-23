//! Packs a folder of trimmed frame images into one atlas image and a frame table, every frame in a cell of
//! the same size and placed so that its anchor lands on one point of the cell.
//!
//!   sheetpack <out_dir> <name> <frames_dir> [<anchors.json>] [--image-dir=<dir>]
//!
//! Writes `<out_dir>/<name>.png` and `<out_dir>/<name>.atlas` (see `sprite_anim.zig`). The frames are the
//! `.png` files of `frames_dir`, named by their file name without the extension. `anchors.json` maps a frame
//! name to its anchor in pixels from the frame's top left, `{ "idle_0": [26.9, 105.0] }`; a frame without one
//! is anchored at the middle of its bottom edge. The atlas's `pivot` is that common point, in texels from the
//! centre of a cell, so a clip that plays cells of the atlas puts every frame's anchor at the entity. The image
//! path in the table is `<image-dir>/<name>.png` (default `.enginex`).
//!
//! Exits 0, 1 when the input is wrong, 2 on a usage error.
const std = @import("std");

extern "c" fn stbi_load_from_memory(buf: [*]const u8, len: c_int, x: *c_int, y: *c_int, comp: *c_int, want: c_int) ?[*]u8;
extern "c" fn stbi_image_free(p: *anyopaque) void;
extern "c" fn stbi_write_png(path: [*:0]const u8, w: c_int, h: c_int, comp: c_int, data: [*]const u8, stride: c_int) c_int;
extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    _ = write(2, s.ptr, s.len);
}

pub const Input = struct { name: []const u8, w: u32, h: u32, ax: f32, ay: f32 };

pub const Placed = struct { col: u32, row: u32, ox: u32, oy: u32 };

pub const Layout = struct {
    cell_w: u32,
    cell_h: u32,
    columns: u32,
    rows: u32,
    /// The point of every cell the anchors are placed on, in texels from the cell's top left.
    anchor_x: u32,
    anchor_y: u32,
    placed: []Placed,

    /// The atlas's pivot: the common anchor in texels from the centre of a cell.
    pub fn pivot(l: Layout) [2]f32 {
        return .{ @as(f32, @floatFromInt(l.anchor_x)) - @as(f32, @floatFromInt(l.cell_w)) / 2, @as(f32, @floatFromInt(l.anchor_y)) - @as(f32, @floatFromInt(l.cell_h)) / 2 };
    }
};

/// Cells of one size for `frames`: wide enough to hold every frame placed with its anchor on one column and
/// one row, in a grid that is about square. The caller frees `placed`.
pub fn layout(alloc: std.mem.Allocator, frames: []const Input) !Layout {
    var ax: f32 = 0;
    var ay: f32 = 0;
    for (frames) |f| {
        ax = @max(ax, f.ax);
        ay = @max(ay, f.ay);
    }
    const anchor_x: u32 = @intFromFloat(@ceil(ax));
    const anchor_y: u32 = @intFromFloat(@ceil(ay));
    const placed = try alloc.alloc(Placed, frames.len);
    var cw: u32 = 1;
    var ch: u32 = 1;
    for (frames, placed) |f, *p| {
        p.ox = @intFromFloat(@round(@as(f32, @floatFromInt(anchor_x)) - f.ax));
        p.oy = @intFromFloat(@round(@as(f32, @floatFromInt(anchor_y)) - f.ay));
        cw = @max(cw, p.ox + f.w);
        ch = @max(ch, p.oy + f.h);
    }
    const n: u32 = @intCast(frames.len);
    var columns: u32 = 1;
    while (columns * columns < n) columns += 1;
    const rows: u32 = (n + columns - 1) / columns;
    for (placed, 0..) |*p, i| {
        p.col = @intCast(i % columns);
        p.row = @intCast(i / columns);
    }
    return .{ .cell_w = cw, .cell_h = ch, .columns = columns, .rows = rows, .anchor_x = anchor_x, .anchor_y = anchor_y, .placed = placed };
}

const Frame = struct { name: []const u8, w: u32, h: u32, px: []const u8 };

fn readFile(alloc: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, name: []const u8) ![]u8 {
    return dir.readFileAlloc(io, name, alloc, .limited(1 << 28));
}

fn lessName(_: void, a: Frame, b: Frame) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

fn anchorOf(map: ?std.json.ObjectMap, name: []const u8, w: u32, h: u32) [2]f32 {
    if (map) |m| if (m.get(name)) |v| {
        if (v == .array and v.array.items.len == 2) return .{ num(v.array.items[0]), num(v.array.items[1]) };
    };
    return .{ @as(f32, @floatFromInt(w)) / 2, @floatFromInt(h) };
}

fn num(v: std.json.Value) f32 {
    return switch (v) {
        .float => |f| @floatCast(f),
        .integer => |i| @floatFromInt(i),
        else => 0,
    };
}

pub fn main(init: std.process.Init) u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = init.minimal.args.toSlice(arena) catch return 2;
    var positional: std.ArrayList([]const u8) = .empty;
    var image_dir: []const u8 = ".enginex";
    for (args[1..]) |a| {
        if (std.mem.startsWith(u8, a, "--image-dir=")) image_dir = a["--image-dir=".len..] else positional.append(arena, a) catch return 2;
    }
    if (positional.items.len < 3 or positional.items.len > 4) {
        say("usage: sheetpack <out_dir> <name> <frames_dir> [<anchors.json>] [--image-dir=<dir>]\n", .{});
        return 2;
    }
    const out_dir = positional.items[0];
    const name = positional.items[1];
    const frames_dir = positional.items[2];

    var dir = std.Io.Dir.cwd().openDir(io, frames_dir, .{ .iterate = true }) catch {
        say("sheetpack: cannot open {s}\n", .{frames_dir});
        return 1;
    };
    defer dir.close(io);
    var frames: std.ArrayList(Frame) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".png")) continue;
        const bytes = readFile(arena, io, dir, entry.name) catch {
            say("sheetpack: cannot read {s}\n", .{entry.name});
            return 1;
        };
        var w: c_int = 0;
        var h: c_int = 0;
        var comp: c_int = 0;
        const px = stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4) orelse {
            say("sheetpack: {s} is not a PNG\n", .{entry.name});
            return 1;
        };
        const n: usize = @intCast(w * h * 4);
        frames.append(arena, .{ .name = arena.dupe(u8, entry.name[0 .. entry.name.len - 4]) catch return 2, .w = @intCast(w), .h = @intCast(h), .px = arena.dupe(u8, px[0..n]) catch return 2 }) catch return 2;
        stbi_image_free(px);
    }
    if (frames.items.len == 0) {
        say("sheetpack: {s} has no .png frames\n", .{frames_dir});
        return 1;
    }
    std.mem.sort(Frame, frames.items, {}, lessName);

    var anchors: ?std.json.ObjectMap = null;
    if (positional.items.len == 4) {
        const text = std.Io.Dir.cwd().readFileAlloc(io, positional.items[3], arena, .limited(1 << 24)) catch {
            say("sheetpack: cannot read {s}\n", .{positional.items[3]});
            return 1;
        };
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{}) catch {
            say("sheetpack: {s} is not JSON\n", .{positional.items[3]});
            return 1;
        };
        if (parsed == .object) anchors = parsed.object;
    }

    const inputs = arena.alloc(Input, frames.items.len) catch return 2;
    for (frames.items, inputs) |f, *in| {
        const an = anchorOf(anchors, f.name, f.w, f.h);
        in.* = .{ .name = f.name, .w = f.w, .h = f.h, .ax = an[0], .ay = an[1] };
    }
    const lay = layout(arena, inputs) catch return 2;

    const aw = lay.columns * lay.cell_w;
    const ah = lay.rows * lay.cell_h;
    const atlas = arena.alloc(u8, @as(usize, aw) * ah * 4) catch return 2;
    @memset(atlas, 0);
    for (frames.items, lay.placed) |f, p| {
        for (0..f.h) |y| {
            const dst = ((@as(usize, p.row) * lay.cell_h + p.oy + y) * aw + @as(usize, p.col) * lay.cell_w + p.ox) * 4;
            @memcpy(atlas[dst..][0 .. f.w * 4], f.px[y * f.w * 4 ..][0 .. f.w * 4]);
        }
    }

    var out = std.Io.Dir.cwd().createDirPathOpen(io, out_dir, .{}) catch {
        say("sheetpack: cannot make {s}\n", .{out_dir});
        return 1;
    };
    defer out.close(io);
    const png_path = std.fmt.allocPrintSentinel(arena, "{s}/{s}.png", .{ out_dir, name }, 0) catch return 2;
    if (stbi_write_png(png_path.ptr, @intCast(aw), @intCast(ah), 4, atlas.ptr, @intCast(aw * 4)) == 0) {
        say("sheetpack: cannot write {s}\n", .{png_path});
        return 1;
    }

    var text: std.Io.Writer.Allocating = .init(arena);
    const pv = lay.pivot();
    text.writer.print(".{{\n    .version = 1,\n    .image = \"{s}/{s}.png\",\n    .pivot = .{{ {d}, {d} }},\n    .frames = .{{\n", .{ image_dir, name, pv[0], pv[1] }) catch return 2;
    for (frames.items, lay.placed) |f, p| {
        text.writer.print("        .{{ .name = \"{s}\", .rect = .{{ {d}, {d}, {d}, {d} }} }},\n", .{ f.name, p.col * lay.cell_w, p.row * lay.cell_h, lay.cell_w, lay.cell_h }) catch return 2;
    }
    text.writer.writeAll("    },\n}\n") catch return 2;
    out.writeFile(io, .{ .sub_path = std.fmt.allocPrint(arena, "{s}.atlas", .{name}) catch return 2, .data = text.written() }) catch {
        say("sheetpack: cannot write the atlas\n", .{});
        return 1;
    };
    return 0;
}

test "sheetpack: trimmed frames go into cells of one size, each with its anchor on the same point" {
    const frames = [_]Input{
        .{ .name = "a", .w = 20, .h = 40, .ax = 10, .ay = 40 },
        .{ .name = "b", .w = 30, .h = 30, .ax = 6.4, .ay = 30 },
        .{ .name = "c", .w = 12, .h = 50, .ax = 12, .ay = 44.6 },
    };
    const l = try layout(std.testing.allocator, &frames);
    defer std.testing.allocator.free(l.placed);
    try std.testing.expectEqual(@as(u32, 2), l.columns);
    try std.testing.expectEqual(@as(u32, 2), l.rows);
    for (frames, l.placed) |f, p| {
        try std.testing.expect(p.ox + f.w <= l.cell_w);
        try std.testing.expect(p.oy + f.h <= l.cell_h);
        try std.testing.expect(@abs(@as(f32, @floatFromInt(p.ox)) + f.ax - @as(f32, @floatFromInt(l.anchor_x))) <= 0.5);
        try std.testing.expect(@abs(@as(f32, @floatFromInt(p.oy)) + f.ay - @as(f32, @floatFromInt(l.anchor_y))) <= 0.5);
    }
    const pv = l.pivot();
    try std.testing.expectEqual(@as(f32, @floatFromInt(l.anchor_x)) - @as(f32, @floatFromInt(l.cell_w)) / 2, pv[0]);
    try std.testing.expectEqual(@as(f32, @floatFromInt(l.anchor_y)) - @as(f32, @floatFromInt(l.cell_h)) / 2, pv[1]);
    try std.testing.expectEqual(@as(u32, 12), l.anchor_x);
}

test "sheetpack: a sprite drawn from a cell with the atlas's pivot puts the anchor of the frame at the entity" {
    const frames = [_]Input{ .{ .name = "a", .w = 20, .h = 40, .ax = 10, .ay = 38 }, .{ .name = "b", .w = 10, .h = 24, .ax = 3, .ay = 24 } };
    const l = try layout(std.testing.allocator, &frames);
    defer std.testing.allocator.free(l.placed);
    const pv = l.pivot();
    for (frames, l.placed) |f, p| {
        const cell_centre_x = @as(f32, @floatFromInt(l.cell_w)) / 2;
        const anchor_in_cell_x = @as(f32, @floatFromInt(p.ox)) + f.ax;
        try std.testing.expectApproxEqAbs(anchor_in_cell_x - cell_centre_x, pv[0], 0.5);
    }
}
