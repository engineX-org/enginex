//! The edits the Sprite Sheet panel makes to a `.anim2d` file. Each edit of an `Edit` is one undo step of
//! the document (`Doc.undo`) and changes the editor's copy of the file (`Doc.sheets`), never the copy a
//! running game loaded. `Doc.saveData` writes the file as `scene.Store(SpriteSheet).writeText` formats it.
//!
//!     try sheet_edit.createFile(&doc, .{ .path = "art/hero.anim2d", .texture = "art/hero.png", .image = .{ .x = 64, .y = 32 } });
//!     const e = try sheet_edit.Edit.open(&doc, "art/hero.anim2d");
//!     const walk = try e.addClip("walk");
//!     try e.setFrames(.{ .clip = walk, .frames = &.{ 0, 1, 2, 3 } });
//!     try e.setClipMode(walk, .ping_pong);
//!     try e.save();
//!
//! Clips are named by their index in the file, and frames by their index in the sheet's table
//! (`Table`): the cells of the grid row by row, the `.regions`, or the frames of the `.atlas`. A clip
//! written with a grid `.row` becomes a list of `.frames` when its frames are set, and a clip of an
//! atlas sheet a list of `.names`.
//!
//! `renameClip` renames the clip's variants with it, and the animators that play them: in the `.scene`
//! files of the source folder and in the open tabs (`clip_refs`). When such a file changes, the sheet
//! and those files are written at once as one undo step (`Doc.commitFiles`), and `Doc.fileReport` names
//! them.
const anim = @import("../anim/anim.zig");
const clip_refs = @import("clip_refs.zig");
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const joint_refs = @import("joint_refs.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const sprite_anim = @import("../anim/sprite_anim.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Doc = doc_mod.Doc;
const Clip = sprite_anim.Clip;
const Grid = sprite_anim.Grid;
const SpriteSheet = sprite_anim.SpriteSheet;
const Rect = m.Rect;
const Vec2 = m.Vec2;

pub const Error = doc_mod.Error || error{
    /// The game never called `anim.install`.
    NoSheets,
    NoSuchClip,
    /// A name is empty or taken, a number is out of range, a frame is outside the sheet, the clip
    /// would have no frame, or the atlas of the sheet does not load.
    NotAllowed,
};

pub const max_cells_a_side = 1024;
pub const max_frames = 1024;

const common_cells = [_]f32{ 256, 192, 128, 96, 64, 48, 32, 24, 16, 8 };

/// A grid for an image of `image` texels: a strip of square frames when one side is a multiple of the
/// other, else the largest common cell size that divides both sides into more than one frame, else one
/// frame the size of the image.
pub fn guessGrid(image: Vec2) Grid {
    const w = @max(@round(image.x), 1);
    const h = @max(@round(image.y), 1);
    if (w > h and @mod(w, h) == 0) return .{ .frame = .{ .x = h, .y = h }, .columns = @intFromFloat(w / h), .rows = 1 };
    if (h > w and @mod(h, w) == 0) return .{ .frame = .{ .x = w, .y = w }, .columns = 1, .rows = @intFromFloat(h / w) };
    for (common_cells) |cell| {
        if (cell >= w or cell >= h or @mod(w, cell) != 0 or @mod(h, cell) != 0) continue;
        return .{ .frame = .{ .x = cell, .y = cell }, .columns = @intFromFloat(w / cell), .rows = @intFromFloat(h / cell) };
    }
    return .{ .frame = .{ .x = w, .y = h }, .columns = 1, .rows = 1 };
}

/// The sheet file that goes with the image `texture`: the same path with the `.anim2d` extension.
/// Null when the path does not fit `buf` or has no file name.
pub fn pathFor(buf: []u8, texture: []const u8) ?[]const u8 {
    const stem = texture[0 .. texture.len - std.Io.Dir.path.extension(texture).len];
    if (stem.len == 0 or stem[stem.len - 1] == '/') return null;
    return std.mem.print(buf, "{s}{s}", .{ stem, data_files.anim2d }) catch null;
}

pub fn cellRect(g: Grid, index: usize) Rect {
    const col: f32 = @floatFromInt(index % @max(g.columns, 1));
    const row: f32 = @floatFromInt(index / @max(g.columns, 1));
    return .{ .pos = .{ .x = g.margin.x + col * (g.frame.x + g.spacing.x), .y = g.margin.y + row * (g.frame.y + g.spacing.y) }, .size = g.frame };
}

/// The cell of `g` that holds the texel `at`, or null between cells and outside the grid.
pub fn cellAt(g: Grid, at: Vec2) ?u32 {
    const step = g.frame.add(g.spacing);
    if (!(step.x > 0 and step.y > 0) or at.x < g.margin.x or at.y < g.margin.y) return null;
    const col = @floor((at.x - g.margin.x) / step.x);
    const row = @floor((at.y - g.margin.y) / step.y);
    if (col >= @as(f32, @floatFromInt(g.columns)) or row >= @as(f32, @floatFromInt(g.rows))) return null;
    const index = @as(u32, @intFromFloat(row)) * g.columns + @as(u32, @intFromFloat(col));
    return if (cellRect(g, index).hasPoint(at)) index else null;
}

/// The frames a clip of a sheet picks from, in the order their indices have.
pub const Table = struct {
    sheet: *const SpriteSheet,
    /// The atlas of a sheet with an `.atlas`, or null when it does not load.
    atlas: ?*const sprite_anim.Atlas = null,

    /// The table of `sheet`, with its atlas read through the game's `anim.Anim`.
    pub fn of(doc: *Doc, sheet: *const SpriteSheet) Table {
        if (sheet.atlas.len == 0) return .{ .sheet = sheet };
        const an = doc.world().resource(anim.Anim) orelse return .{ .sheet = sheet };
        var diag: scene.Diag = .{};
        return .{ .sheet = sheet, .atlas = an.atlas_store.get(sheet.atlas, &diag) catch null };
    }

    pub fn named(t: Table) bool {
        return t.sheet.atlas.len != 0;
    }

    pub fn count(t: Table) usize {
        if (t.named()) return if (t.atlas) |found| found.frames.len else 0;
        return if (t.sheet.regions.len != 0) t.sheet.regions.len else @as(usize, t.sheet.grid.columns) * t.sheet.grid.rows;
    }

    pub fn rect(t: Table, index: usize) ?Rect {
        if (index >= t.count()) return null;
        if (t.named()) return t.atlas.?.frames[index].rect;
        return if (t.sheet.regions.len != 0) t.sheet.regions[index] else cellRect(t.sheet.grid, index);
    }

    /// The name of an atlas frame, or empty for a frame of a grid or of `.regions`.
    pub fn name(t: Table, index: usize) []const u8 {
        return if (t.named() and index < t.count()) t.atlas.?.frames[index].name else "";
    }

    pub fn at(t: Table, texel: Vec2) ?u32 {
        if (!t.named() and t.sheet.regions.len == 0) return cellAt(t.sheet.grid, texel);
        for (0..t.count()) |i| if (t.rect(i).?.hasPoint(texel)) return @intCast(i);
        return null;
    }

    /// The image the frames are on: the atlas's, else the sheet's `.texture`.
    pub fn image(t: Table) []const u8 {
        if (t.named()) return if (t.atlas) |found| found.image else "";
        return t.sheet.texture;
    }

    /// The frames of clip `cl`, in order: its `.frames`, the cells of its grid `.row`, or its `.names`
    /// as indices into the atlas. A name the atlas lacks is left out. `buf` holds what is not the
    /// clip's own list.
    pub fn framesOf(t: Table, cl: *const Clip, buf: []u32) []const u32 {
        if (t.named()) {
            var n: usize = 0;
            for (cl.names) |wanted| {
                if (n == buf.len) break;
                for (0..t.count()) |i| if (std.mem.eql(u8, t.name(i), wanted)) {
                    buf[n] = @intCast(i);
                    n += 1;
                    break;
                };
            }
            return buf[0..n];
        }
        if (cl.frames.len != 0) return cl.frames;
        const row = cl.row orelse return &.{};
        const n = @min(if (cl.count == 0) t.sheet.grid.columns else cl.count, buf.len);
        for (buf[0..n], 0..) |*f, i| f.* = row * t.sheet.grid.columns + @as(u32, @intCast(i));
        return buf[0..n];
    }
};

pub fn clipNamed(sh: *const SpriteSheet, name: []const u8) ?usize {
    for (sh.clips, 0..) |cl, i| if (std.mem.eql(u8, cl.name, name)) return i;
    return null;
}

fn fullPath(doc: *Doc, path: []const u8, buf: *[1024]u8) Error![:0]const u8 {
    if (!std.mem.endsWith(u8, path, data_files.anim2d) or std.mem.find(u8, path, "..") != null or path.len <= data_files.anim2d.len) return error.BadPath;
    _ = doc.dataSets();
    const set = doc.sheet_set orelse return error.NoSheets;
    return doc.dataPath(buf, set, path) catch error.BadPath;
}

/// A new sheet file for the image `texture` of `image` texels, in the folder the game's sheets are in
/// (`Doc.dataRoot`): its `.texture`, the grid `guessGrid` gives and one clip, `clip_1`, of the first
/// row. Not an undo step. `error.NotAllowed` when the file exists.
pub fn createFile(doc: *Doc, o: struct { path: []const u8, texture: []const u8, image: Vec2 }) Error!void {
    var buf: [1024]u8 = undefined;
    const full = try fullPath(doc, o.path, &buf);
    if (fileio.exists(full)) return error.NotAllowed;
    const grid = guessGrid(o.image);
    var row: [max_cells_a_side]u32 = undefined;
    const n = @min(grid.columns, row.len);
    for (row[0..n], 0..) |*f, i| f.* = @intCast(i);
    const sheet: SpriteSheet = .{ .texture = o.texture, .grid = grid, .clips = &.{.{ .name = "clip_1", .frames = row[0..n] }} };
    var out: std.Io.Writer.Allocating = .init(doc.gpa);
    defer out.deinit();
    scene.Store(SpriteSheet).writeText(&out.writer, &sheet) catch return error.SceneError;
    try doc.writeFile(.{ .path = full, .bytes = out.written() });
    doc.retryFailedLoads();
}

const Tx = struct {
    doc: *Doc,
    path: []const u8,
    set: usize,
    sheet: *SpriteSheet,
    a: Allocator,
    before: doc_mod.Bytes,
    saved: SpriteSheet,

    fn abort(tx: *Tx) void {
        tx.sheet.* = tx.saved;
        tx.doc.freeBytes(tx.before);
    }

    fn commit(tx: *Tx, label: []const u8) Error!void {
        try tx.doc.commitData(.{ .set = tx.set, .path = tx.path, .before = tx.before, .merge = false, .label = label });
        try tx.doc.closeEdit();
        tx.doc.freeBytes(tx.before);
    }

    fn commitRenames(tx: *Tx, renames: []const clip_refs.Rename) Error!void {
        var batch = joint_refs.Batch.init(.{ .doc = tx.doc, .dry = false });
        defer batch.deinit();
        try batch.add(.{ .set = tx.set, .path = tx.path, .before = tx.before });
        try clip_refs.scenes(&batch, tx.path, renames);
        if (batch.edits.items.len == 1 and batch.tabs.items.len == 0) {
            try tx.commit("Rename clip");
            return tx.doc.reportSkipped("Rename clip", batch.skipped.items);
        }
        try batch.commit("Rename clip");
        tx.doc.freeBytes(tx.before);
    }

    fn clip(tx: *Tx, index: usize) Error!*Clip {
        if (index >= tx.sheet.clips.len) return error.NoSuchClip;
        const clips = tx.a.dupe(Clip, tx.sheet.clips) catch return error.OutOfMemory;
        tx.sheet.clips = clips;
        return &clips[index];
    }
};

pub const Edit = struct {
    doc: *Doc,
    path: []const u8,

    pub fn open(doc: *Doc, path: []const u8) Error!Edit {
        const e: Edit = .{ .doc = doc, .path = path };
        _ = try e.value();
        return e;
    }

    fn set(e: Edit) Error!usize {
        _ = e.doc.dataSets();
        return e.doc.sheet_set orelse error.NoSheets;
    }

    pub fn value(e: Edit) Error!*SpriteSheet {
        const bytes = try e.doc.dataBytes(try e.set(), e.path);
        return @ptrCast(@alignCast(bytes.ptr));
    }

    /// The file's text as a save writes it. The caller frees it with the document's allocator.
    pub fn text(e: Edit) Error![]u8 {
        const sheet = try e.value();
        var out: std.Io.Writer.Allocating = .init(e.doc.gpa);
        errdefer out.deinit();
        scene.Store(SpriteSheet).writeText(&out.writer, sheet) catch return error.SceneError;
        return out.toOwnedSlice() catch error.OutOfMemory;
    }

    pub fn dirty(e: Edit) bool {
        const s = e.set() catch return false;
        return e.doc.dataSets()[s].isDirty(e.path);
    }

    pub fn save(e: Edit) Error!void {
        try e.doc.closeEdit();
        try e.doc.saveData(e.path);
    }

    fn begin(e: Edit) Error!Tx {
        if (e.doc.mode != .edit) return error.NotInEditMode;
        try e.doc.closeEdit();
        const s = try e.set();
        const sheet = try e.value();
        return .{ .doc = e.doc, .path = e.path, .set = s, .sheet = sheet, .a = e.doc.pool.allocator(), .before = try e.doc.takeDataBefore(s, e.path), .saved = sheet.* };
    }

    /// Sets the grid. Clips keep their frame indices, so a clip may then name a frame the grid lacks.
    pub fn setGrid(e: Edit, grid: Grid) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (tx.sheet.atlas.len != 0 or tx.sheet.regions.len != 0) return error.NotAllowed;
        for ([_]f32{ grid.frame.x, grid.frame.y, grid.margin.x, grid.margin.y, grid.spacing.x, grid.spacing.y }) |x| {
            if (!std.math.isFinite(x) or x < 0) return error.NotAllowed;
        }
        if (!(grid.frame.x > 0 and grid.frame.y > 0)) return error.NotAllowed;
        if (grid.columns == 0 or grid.rows == 0 or grid.columns > max_cells_a_side or grid.rows > max_cells_a_side) return error.NotAllowed;
        tx.sheet.grid = grid;
        try tx.commit("Edit sheet grid");
    }

    /// Names the image the frames are on, a path under the asset root, or none with an empty path.
    pub fn setTexture(e: Edit, texture: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (tx.sheet.atlas.len != 0 and texture.len != 0) return error.NotAllowed;
        tx.sheet.texture = tx.a.dupe(u8, texture) catch return error.OutOfMemory;
        try tx.commit("Edit sheet texture");
    }

    /// Sets the frames a second of the clips that have no `fps` of their own.
    pub fn setFps(e: Edit, fps: f32) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (!std.math.isFinite(fps) or !(fps > 0)) return error.NotAllowed;
        tx.sheet.fps = fps;
        try tx.commit("Edit sheet fps");
    }

    /// Adds a looping clip of the sheet's first frame and returns its index. An empty name gets one
    /// that is free.
    pub fn addClip(e: Edit, name: []const u8) Error!usize {
        var tx = try e.begin();
        errdefer tx.abort();
        const sheet = tx.sheet;
        const table = Table.of(e.doc, sheet);
        if (table.count() == 0) return error.NotAllowed;
        var nb: [32]u8 = undefined;
        var chosen = name;
        if (name.len == 0) {
            var k = sheet.clips.len + 1;
            chosen = while (true) : (k += 1) {
                const made = std.mem.print(&nb, "clip_{d}", .{k}) catch return error.NotAllowed;
                if (clipNamed(sheet, made) == null) break made;
            };
        } else if (clipNamed(sheet, name) != null) return error.NotAllowed;
        const n = sheet.clips.len;
        const out = tx.a.alloc(Clip, n + 1) catch return error.OutOfMemory;
        @memcpy(out[0..n], sheet.clips);
        out[n] = .{ .name = tx.a.dupe(u8, chosen) catch return error.OutOfMemory };
        if (table.named()) {
            out[n].names = tx.a.dupe([]const u8, &.{tx.a.dupe(u8, table.name(0)) catch return error.OutOfMemory}) catch return error.OutOfMemory;
        } else out[n].frames = tx.a.dupe(u32, &.{0}) catch return error.OutOfMemory;
        sheet.clips = out;
        try tx.commit("Add clip");
        return n;
    }

    pub fn deleteClip(e: Edit, clip: usize) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = tx.sheet.clips.len;
        if (clip >= n) return error.NoSuchClip;
        const out = tx.a.alloc(Clip, n - 1) catch return error.OutOfMemory;
        @memcpy(out[0..clip], tx.sheet.clips[0..clip]);
        @memcpy(out[clip..], tx.sheet.clips[clip + 1 ..]);
        tx.sheet.clips = out;
        try tx.commit("Delete clip");
    }

    /// Renames a clip and its variants: with `walk` renamed to `run`, each `walk_<variant>` becomes
    /// `run_<variant>`. The animators that play those clips on this sheet are renamed too, in the scene
    /// files and the open tabs. When a scene file or a tab changes, it and the sheet are written now.
    pub fn renameClip(e: Edit, clip: usize, name: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (name.len == 0 or clip >= tx.sheet.clips.len) return error.NotAllowed;
        const old = tx.sheet.clips[clip].name;
        if (std.mem.eql(u8, old, name)) return tx.commit("Rename clip");
        const clips = tx.a.dupe(Clip, tx.sheet.clips) catch return error.OutOfMemory;
        var renames: std.ArrayList(clip_refs.Rename) = .empty;
        defer renames.deinit(tx.doc.gpa);
        for (clips, 0..) |*cl, i| {
            const variant = i != clip and cl.name.len > old.len + 1 and std.mem.startsWith(u8, cl.name, old) and cl.name[old.len] == '_';
            if (i != clip and !variant) continue;
            const new = std.mem.concat(tx.a, u8, &.{ name, cl.name[old.len..] }) catch return error.OutOfMemory;
            renames.append(tx.doc.gpa, .{ .old = cl.name, .new = new }) catch return error.OutOfMemory;
            cl.name = new;
        }
        for (clips, 0..) |cl, i| for (clips[0..i]) |other| {
            if (std.mem.eql(u8, other.name, cl.name)) return error.NotAllowed;
        };
        tx.sheet.clips = clips;
        try tx.commitRenames(renames.items);
    }

    /// 0 plays the clip at the sheet's fps.
    pub fn setClipFps(e: Edit, clip: usize, fps: f32) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (!std.math.isFinite(fps) or fps < 0) return error.NotAllowed;
        (try tx.clip(clip)).fps = fps;
        try tx.commit("Edit clip fps");
    }

    pub fn setClipMode(e: Edit, clip: usize, mode: sprite_anim.Mode) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        (try tx.clip(clip)).mode = mode;
        try tx.commit("Edit clip mode");
    }

    /// Makes `frames` (indices into the sheet's `Table`) the frames of the clip, in that order; a frame
    /// may repeat. The clip's events on positions past the new end are dropped.
    pub fn setFrames(e: Edit, o: struct { clip: usize, frames: []const u32 }) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (o.frames.len == 0 or o.frames.len > max_frames) return error.NotAllowed;
        const table = Table.of(e.doc, tx.sheet);
        const total = table.count();
        for (o.frames) |f| if (f >= total) return error.NotAllowed;
        const cl = try tx.clip(o.clip);
        if (table.named()) {
            const names = tx.a.alloc([]const u8, o.frames.len) catch return error.OutOfMemory;
            for (names, o.frames) |*n, f| n.* = tx.a.dupe(u8, table.name(f)) catch return error.OutOfMemory;
            cl.names = names;
            cl.frames = &.{};
        } else cl.frames = tx.a.dupe(u32, o.frames) catch return error.OutOfMemory;
        cl.row = null;
        cl.count = 0;
        var kept: usize = 0;
        for (cl.events) |ev| {
            if (ev.frame < o.frames.len) kept += 1;
        }
        if (kept != cl.events.len) {
            const events = tx.a.alloc(sprite_anim.FrameEvent, kept) catch return error.OutOfMemory;
            var k: usize = 0;
            for (cl.events) |ev| {
                if (ev.frame >= o.frames.len) continue;
                events[k] = ev;
                k += 1;
            }
            cl.events = events;
        }
        try tx.commit("Edit clip frames");
    }
};
