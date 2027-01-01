//! The Sprite Sheet panel: the image, the grid and the clips of a `.anim2d` sheet, and the region
//! picker of a `Sprite2D`.
//!
//! The panel shows the sheet of the selected entity's `SpriteAnimator2D`, or the first sheet of the
//! project whose `.texture` is the texture of a selected `Sprite2D` without one, and keeps the last
//! sheet while something else is selected. `open` shows a sheet by its path. Every change is one undo
//! step of the document (`sheet_edit`). Save writes the file and the edited scene is built again so it
//! plays the saved sheet. A running game always runs the saved file, never unsaved edits. A file that
//! another program changed is read again within a second, unless it has unsaved edits here.
//!
//! The grid view draws the frames over the image the sheet names. A click puts a frame at the end of
//! the picked clip, or takes it out when the clip has it. A Shift click adds the frames from the last
//! clicked one up to it. The frames clicked that way are the selection, and Set to selection makes them
//! the clip. The preview plays the picked clip as edited, at its fps and mode.
//!
//! `pickRegion` turns the grid view into a picker for the `region` of a `Sprite2D`: a click writes the
//! cell, a drag the rectangle from the cell pressed to the cell released.
//!
//! A scripted session or a test finds every widget by name: `rect("cell:3")` is where the fourth frame
//! was drawn in the last frame.
const anim = @import("../anim/anim.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const sprite_anim = @import("../anim/sprite_anim.zig");
const std = @import("std");
const c = ig.c;
const Console = @import("console.zig").Console;
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const sheet_edit = @import("sheet_edit.zig");
const widgets = @import("widgets.zig");

const Doc = doc_mod.Doc;
const Grid = sprite_anim.Grid;
const Rect = m.Rect;
const SpriteSheet = sprite_anim.SpriteSheet;
const Table = sheet_edit.Table;
const Vec2 = m.Vec2;
pub const Edit = sheet_edit.Edit;

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const accent = ig.v4(1.0, 0.82, 0.35, 1.0);
const red = ig.v4(1.0, 0.45, 0.4, 1.0);
const col_back = ig.col32(24, 24, 28, 255);
const col_cell = ig.col32(150, 160, 180, 150);
const col_hover = ig.col32(255, 255, 255, 220);
const col_picked = ig.col32(255, 210, 90, 255);
const col_picked_fill = ig.col32(255, 210, 90, 60);
const col_region = ig.col32(90, 220, 255, 255);

const max_marked_cells = 256;
const max_drawn_cells = 4096;
const max_frames = sheet_edit.max_frames;
const once_pause: f64 = 0.5;
const strip_height: f32 = 130;
const title = "Sprite Sheet";

pub const Shown = struct {
    draws: u32 = 0,
    clips: usize = 0,
    table_cells: usize = 0,
    clip_frames: usize = 0,
    edited_fails_to_load: bool = false,
    preview: ?struct { pos: u32, region: Rect } = null,
};

const Picker = struct {
    sid: u32,
    grid: Grid,
    image: Vec2,
    texture: [160]u8 = undefined,
    texture_len: usize = 0,
};

const Gesture = struct { from: ?u32, to: ?u32, more: bool };

const Cache = struct {
    arena: ?std.heap.ArenaAllocator = null,
    key: u64 = 0,
    compiled: ?*const sprite_anim.Compiled = null,
    problem: [600]u8 = undefined,
    problem_len: usize = 0,
};

pub const Match = struct {
    path_buf: [160]u8 = undefined,
    path_len: usize = 0,
    clip_buf: [64]u8 = undefined,
    clip_len: usize = 0,

    pub fn path(mt: *const Match) []const u8 {
        return mt.path_buf[0..mt.path_len];
    }

    pub fn clip(mt: *const Match) []const u8 {
        return mt.clip_buf[0..mt.clip_len];
    }
};

const Ui = @This();

path: [160]u8 = undefined,
path_len: usize = 0,
clip: ?usize = null,
picked_pos: ?usize = null,
sel: [max_frames]u32 = undefined,
sel_n: usize = 0,
last_clicked: ?u32 = null,
/// Points a texel. Null fits the image to the view on the next draw.
zoom: ?f32 = null,
pan: Vec2 = .{},
pressed: bool = false,
press_cell: ?u32 = null,
reorder: ?usize = null,
time: f64 = 0,
playing: bool = false,
picker: ?Picker = null,
w: widgets.State = .{},
load_failed: bool = false,
save_asked: bool = false,
revert_asked: bool = false,
status: [200]u8 = undefined,
status_len: usize = 0,
cache: Cache = .{},
matches: std.ArrayList(Match) = .empty,
match_gpa: ?std.mem.Allocator = null,
match_key: u64 = 0,
made: [160]u8 = undefined,
poll: fileio.Poll = .{ .period = 1 },
disk_known: bool = false,
shown: Shown = .{},
/// Where the panel reports what it could not do. It must outlive the panel.
console: *Console,

pub fn reset(ui: *Ui) void {
    if (ui.cache.arena) |*a| a.deinit();
    if (ui.match_gpa) |gpa| ui.matches.deinit(gpa);
    const con = ui.console;
    ui.* = .{ .console = con };
}

pub fn openPath(ui: *const Ui) []const u8 {
    return ui.path[0..ui.path_len];
}

/// The frames clicked in the grid view, in order.
pub fn selection(ui: *const Ui) []const u32 {
    return ui.sel[0..ui.sel_n];
}

/// Where the widget called `key` was drawn in the last frame: x, y, w, h in ImGui points.
pub fn rect(ui: *const Ui, key: []const u8) ?[4]f32 {
    return ui.w.rect(key);
}

/// What is wrong with the sheet as edited, or empty.
pub fn problems(ui: *const Ui) []const u8 {
    return ui.cache.problem[0..ui.cache.problem_len];
}

/// Shows the sheet file `path`; an empty path shows none.
pub fn show(ui: *Ui, path: []const u8) void {
    ui.path_len = @min(path.len, ui.path.len);
    @memcpy(ui.path[0..ui.path_len], path[0..ui.path_len]);
    ui.clip = null;
    ui.picked_pos = null;
    ui.sel_n = 0;
    ui.last_clicked = null;
    ui.zoom = null;
    ui.pressed = false;
    ui.reorder = null;
    ui.time = 0;
    ui.playing = false;
    ui.picker = null;
    ui.load_failed = false;
    ui.status_len = 0;
    ui.disk_known = false;
}

/// Shows the sheet file `path` and brings the panel to the front.
pub fn open(ui: *Ui, ed: *Editor, path: []const u8) void {
    if (!std.mem.eql(u8, path, ui.openPath()) or ui.picker != null) ui.show(path);
    ed.panels.insert(.sprite_sheet);
    c.igSetWindowFocusStr(title);
}

/// Follows a sheet file the editor moved, and closes the sheet when its file was deleted.
pub fn pathChanged(ui: *Ui, change: doc_mod.PathChange) void {
    ui.match_key = 0;
    var buf: [1024]u8 = undefined;
    const now = change.move.apply(&buf, ui.openPath()) orelse return;
    if (change.gone) return ui.show("");
    ui.path_len = @min(now.len, ui.path.len);
    @memcpy(ui.path[0..ui.path_len], now[0..ui.path_len]);
    ui.disk_known = false;
}

fn setStatus(ui: *Ui, comptime fmt: []const u8, args: anytype) void {
    ui.status_len = if (std.mem.print(&ui.status, fmt, args)) |s| s.len else |_| 0;
}

fn act(ui: *Ui, r: anytype) void {
    if (r) |_| {
        ui.status_len = 0;
    } else |err| {
        const name = @errorName(err);
        const why: []const u8 = if (std.mem.eql(u8, name, "NotInEditMode"))
            "stop the game first"
        else if (std.mem.eql(u8, name, "NotAllowed"))
            "not possible here (a name that is taken or empty, a number out of range, a frame outside the sheet, or a clip left with no frame)"
        else
            name;
        ui.setStatus("{s}", .{why});
        ui.console.warn("sprite sheet: {s}", .{why});
    }
}

fn floatField(ui: *Ui, comptime key: []const u8, label: [:0]const u8, current: f32) ?f32 {
    return ui.w.floatField(key, .{}, label, current, 70, "%.4g");
}

fn countField(ui: *Ui, comptime key: []const u8, label: [:0]const u8, current: u32) ?u32 {
    const v = ui.w.floatField(key, .{}, label, @floatFromInt(current), 70, "%.0f") orelse return null;
    if (!(v >= 0 and v <= sheet_edit.max_cells_a_side)) return 0;
    return @intFromFloat(@round(v));
}

/// The sheets of the project whose `.texture` is `texture`, as the editor holds them, in the order
/// of their paths. The slice is valid until the next call.
pub fn matchesOf(ui: *Ui, doc: *Doc, texture: []const u8) []const Match {
    var h = std.hash.Wyhash.init(doc.files_written);
    h.update(std.mem.asBytes(&doc.reloads));
    h.update(std.mem.asBytes(&doc.undo_stack.items.len));
    h.update(std.mem.asBytes(&doc.redo_stack.items.len));
    h.update(texture);
    const key = h.final() | 1;
    if (ui.match_key == key) return ui.matches.items;
    ui.match_key = key;
    ui.matches.clearRetainingCapacity();
    if (texture.len == 0) return &.{};
    const sets = doc.dataSets();
    const set = doc.sheet_set orelse return &.{};
    var files: std.ArrayList([]u8) = .empty;
    defer {
        for (files.items) |f| doc.gpa.free(f);
        files.deinit(doc.gpa);
    }
    fileio.listFiles(doc.gpa, doc.dataRoot(sets[set]), data_files.anim2d, &files) catch return &.{};
    std.mem.sort([]u8, files.items, {}, struct {
        fn before(_: void, x: []u8, y: []u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.before);
    for (files.items) |file| {
        var found: Match = .{};
        if (file.len > found.path_buf.len) continue;
        var diag: scene.Diag = .{};
        const sheet = doc.sheets.get(file, &diag) catch continue;
        if (!std.mem.eql(u8, sheet.texture, texture)) continue;
        found.path_len = file.len;
        @memcpy(found.path_buf[0..file.len], file);
        const first: []const u8 = if (sheet.clips.len > 0) sheet.clips[0].name else "";
        found.clip_len = @min(first.len, found.clip_buf.len);
        @memcpy(found.clip_buf[0..found.clip_len], first[0..found.clip_len]);
        ui.match_gpa = doc.gpa;
        ui.matches.append(doc.gpa, found) catch break;
    }
    return ui.matches.items;
}

fn follow(ui: *Ui, doc: *Doc) void {
    const ent = doc.primaryEntity() orelse return;
    const w = doc.world();
    var sheet: []const u8 = if (w.get(sprite_anim.SpriteAnimator2D, ent)) |a| a.sheet else "";
    if (sheet.len == 0) if (w.get(sprite2d.Sprite2D, ent)) |sp| {
        const found = ui.matchesOf(doc, sp.texture);
        if (found.len > 0) sheet = found[0].path();
    };
    if (sheet.len == 0 or std.mem.eql(u8, sheet, ui.openPath())) return;
    ui.show(sheet);
}

fn diskSignature(ui: *const Ui, doc: *Doc) u64 {
    _ = doc.dataSets();
    const set = doc.sheet_set orelse return 0;
    var buf: [1024]u8 = undefined;
    const full = doc.dataPath(&buf, set, ui.openPath()) catch return 0;
    const bytes = fileio.readFile(full) orelse return 0;
    defer fileio.alloc.free(bytes);
    return std.hash.Wyhash.hash(0, bytes) | 1;
}

fn watchDisk(ui: *Ui, doc: *Doc) void {
    if (!ui.disk_known) {
        ui.disk_known = true;
        ui.poll.elapsed = 0;
        ui.poll.signature = ui.diskSignature(doc);
        return;
    }
    if (!ui.poll.due(ig.io().*.DeltaTime)) return;
    const now = ui.diskSignature(doc);
    if (now == 0 or now == ui.poll.signature or doc.mode != .edit) return;
    ui.poll.signature = now;
    if (doc.isDataDirty(ui.openPath())) return ui.setStatus("the file changed on disk: Revert reads it, Save writes over it", .{});
    doc.revertData(ui.openPath()) catch |err| return ui.console.err("sprite sheet: cannot read {s} again: {s}", .{ ui.openPath(), @errorName(err) });
    doc.reloadFiles() catch |err| ui.console.err("sprite sheet: {s}", .{@errorName(err)});
    ui.setStatus("read again: the file changed on disk", .{});
}

fn refresh(ui: *Ui, doc: *Doc, table: Table) void {
    const sheet = table.sheet;
    var out: std.Io.Writer.Allocating = .init(doc.gpa);
    defer out.deinit();
    scene.Store(SpriteSheet).writeText(&out.writer, sheet) catch return;
    var h = std.hash.Wyhash.init(doc.reloads);
    h.update(out.written());
    h.update(ui.openPath());
    const key = h.final() | 1;
    const cache = &ui.cache;
    if (cache.key == key) return;
    cache.key = key;
    if (cache.arena == null) cache.arena = .init(doc.gpa);
    _ = cache.arena.?.reset(.retain_capacity);
    cache.compiled = null;
    cache.problem_len = 0;
    var diag: scene.Diag = .{};
    if (table.named() and table.atlas == null) {
        diag.print("{s}: error: the atlas '{s}' does not load (a build step makes it)", .{ ui.openPath(), sheet.atlas });
    } else {
        cache.compiled = sprite_anim.compile(cache.arena.?.allocator(), ui.openPath(), sheet, table.atlas, &diag) catch null;
        if (cache.compiled != null) return;
    }
    const msg = diag.message();
    cache.problem_len = @min(msg.len, cache.problem.len);
    @memcpy(cache.problem[0..cache.problem_len], msg[0..cache.problem_len]);
}

pub fn draw(ui: *Ui, ed: *Editor) void {
    if (!ed.beginPanel(.{ .panel = .sprite_sheet, .flags = c.ImGuiWindowFlags_NoFocusOnAppearing })) return;
    defer c.igEnd();
    ui.body(&ed.doc, ed.run_assets);
}

pub fn body(ui: *Ui, doc: *Doc, assets: *RunAssets) void {
    ui.w.begin();
    ui.shown = .{ .draws = ui.shown.draws +% 1 };
    if (ui.picker != null) return ui.pickerBody(doc, assets);
    ui.follow(doc);
    if (ui.path_len == 0) return ig.textColoredf(dim, "Select an entity with a SpriteAnimator2D that names a sheet, double click a .anim2d file in Assets, or use New sheet... under a sheet field.", .{});
    if (ui.load_failed) {
        ig.textColoredf(red, "{s} does not load, see the Console", .{ui.openPath()});
        if (ui.w.button("retry", .{}, "Read it again")) {
            doc.retryFailedLoads();
            ui.load_failed = false;
        }
        return;
    }
    const e = Edit.open(doc, ui.openPath()) catch {
        ui.load_failed = true;
        return;
    };
    const reloads = doc.reloads;
    ui.watchDisk(doc);
    if (ui.save_asked or ui.revert_asked) {
        if (ui.save_asked) ui.act(e.save()) else ui.act(doc.revertData(e.path));
        if (ui.save_asked) ui.poll.signature = ui.diskSignature(doc);
        ui.save_asked = false;
        ui.revert_asked = false;
    }
    if (doc.reloads != reloads) return;
    const sheet = e.value() catch return;
    const table = Table.of(doc, sheet);
    if (ui.clip == null and sheet.clips.len > 0) ui.clip = 0;
    ui.refresh(doc, table);
    ui.shown.clips = sheet.clips.len;
    ui.shown.table_cells = table.count();
    ui.shown.edited_fails_to_load = ui.cache.problem_len > 0;

    ui.fileBar(doc);
    const avail = c.igGetContentRegionAvail();
    if (c.igBeginChild("##sheet", ig.v2(300, avail.y), c.ImGuiChildFlags_Borders, 0)) ui.settings(.{ .doc = doc, .assets = assets, .e = e, .table = table });
    c.igEndChild();
    if (doc.reloads != reloads) return;
    c.igSameLine();
    if (ui.clip) |i| if (i >= sheet.clips.len) {
        ui.clip = if (sheet.clips.len > 0) sheet.clips.len - 1 else null;
        ui.picked_pos = null;
    };
    var kept: usize = 0;
    for (ui.selection()) |f| {
        if (f >= table.count()) continue;
        ui.sel[kept] = f;
        kept += 1;
    }
    ui.sel_n = kept;
    var frame_buf: [max_frames]u32 = undefined;
    const picked: []const u32 = if (ui.clip) |i| table.framesOf(&sheet.clips[i], &frame_buf) else &.{};
    var gesture: ?Gesture = null;
    var set_asked = false;
    if (c.igBeginChild("##grid", ig.v2(@max(avail.x - 300 - 230 - 16, 120), avail.y), c.ImGuiChildFlags_Borders, 0)) {
        ig.textColoredf(dim, "Click: add the frame to the clip, or take it out. Shift click: add the frames up to it. Wheel: zoom. Right drag: pan.", .{});
        const can_set = ui.clip != null and ui.sel_n > 0 and doc.mode == .edit;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (!can_set) c.igBeginDisabled(true);
        set_asked = ui.w.button("set_selection", .{}, "Set to selection");
        if (!can_set) c.igEndDisabled();
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip("Make the frames clicked last, outlined in white, the frames of the clip.");
        c.igSameLine();
        gesture = ui.canvas(.{ .assets = assets, .texture = table.image(), .table = table, .picked = picked, .selected = ui.selection(), .region = null });
    }
    c.igEndChild();
    c.igSameLine();
    if (c.igBeginChild("##preview", ig.v2(0, avail.y), c.ImGuiChildFlags_Borders, 0)) ui.preview(assets, table);
    c.igEndChild();

    const clip = ui.clip orelse {
        if (gesture != null) ui.setStatus("add a clip first", .{});
        return;
    };
    if (set_asked) {
        ui.act(e.setFrames(.{ .clip = clip, .frames = ui.selection() }));
        ui.picked_pos = null;
        return;
    }
    const g = gesture orelse return;
    const cell = g.to orelse return;
    if (g.from != cell) return;
    var next: [max_frames + 1]u32 = undefined;
    var n: usize = 0;
    const run_from: ?u32 = if (g.more and ui.last_clicked != null and ui.last_clicked.? != cell and ui.last_clicked.? < table.count()) ui.last_clicked else null;
    if (run_from) |from| {
        n = @min(picked.len, max_frames);
        @memcpy(next[0..n], picked[0..n]);
        var f = from;
        while (f != cell and n < max_frames) {
            f = if (cell > f) f + 1 else f - 1;
            next[n] = f;
            n += 1;
            if (ui.sel_n < ui.sel.len) {
                ui.sel[ui.sel_n] = f;
                ui.sel_n += 1;
            }
        }
    } else {
        ui.sel[0] = cell;
        ui.sel_n = 1;
        const had = std.mem.findScalar(u32, picked, cell) != null;
        for (picked) |f| {
            if (f == cell or n == max_frames) continue;
            next[n] = f;
            n += 1;
        }
        if (!had and n < max_frames) {
            next[n] = cell;
            n += 1;
        }
    }
    ui.last_clicked = cell;
    ui.picked_pos = null;
    ui.act(e.setFrames(.{ .clip = clip, .frames = next[0..n] }));
}

fn fileBar(ui: *Ui, doc: *Doc) void {
    const dirty = doc.isDataDirty(ui.openPath());
    ig.textf("{s}", .{ui.openPath()});
    c.igSameLine();
    if (ui.w.button("save", .{}, "Save")) ui.save_asked = true;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!dirty) c.igBeginDisabled(true);
    if (ui.w.button("revert", .{}, "Revert")) ui.revert_asked = true;
    if (!dirty) c.igEndDisabled();
    c.igSameLine();
    if (dirty) ig.textColoredf(accent, "unsaved", .{}) else ig.textColoredf(dim, "saved", .{});
    if (doc.mode != .edit) {
        c.igSameLine();
        ig.textColoredf(dim, "The game runs the saved sheet. Stop it to edit.", .{});
    }
    if (ui.status_len > 0) {
        c.igSameLine();
        ig.textColoredf(red, "{s}", .{ui.status[0..ui.status_len]});
    }
    if (doc.fileReport().len > 0) {
        c.igSameLine();
        ig.textColoredf(dim, "{s}", .{doc.fileReport()});
    }
}

fn gridFields(ui: *Ui, o: struct { grid: Grid, image: ?Vec2 }) ?Grid {
    var g = o.grid;
    var changed = false;
    if (ui.floatField("grid_w", "frame width", g.frame.x)) |v| {
        g.frame.x = v;
        changed = true;
    }
    if (ui.floatField("grid_h", "frame height", g.frame.y)) |v| {
        g.frame.y = v;
        changed = true;
    }
    if (changed) if (o.image) |image| {
        g = g.fitCounts(.{ .image = image, .max = sheet_edit.max_cells_a_side });
    };
    if (ui.countField("grid_cols", "columns", g.columns)) |v| {
        g.columns = v;
        changed = true;
    }
    if (ui.countField("grid_rows", "rows", g.rows)) |v| {
        g.rows = v;
        changed = true;
    }
    if (ui.floatField("grid_mx", "margin x", g.margin.x)) |v| {
        g.margin.x = v;
        changed = true;
    }
    c.igSameLine();
    if (ui.floatField("grid_my", "y##margin", g.margin.y)) |v| {
        g.margin.y = v;
        changed = true;
    }
    if (ui.floatField("grid_sx", "spacing x", g.spacing.x)) |v| {
        g.spacing.x = v;
        changed = true;
    }
    c.igSameLine();
    if (ui.floatField("grid_sy", "y##spacing", g.spacing.y)) |v| {
        g.spacing.y = v;
        changed = true;
    }
    return if (changed) g else null;
}

fn settings(ui: *Ui, o: struct { doc: *Doc, assets: *RunAssets, e: Edit, table: Table }) void {
    const doc = o.doc;
    const e = o.e;
    const table = o.table;
    const sheet = table.sheet;
    c.igSeparatorText("Sheet");
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (doc.mode != .edit) c.igBeginDisabled(true);
    defer if (doc.mode != .edit) c.igEndDisabled();
    if (table.named()) {
        ig.textColoredf(dim, "The image and the frames come from {s}.", .{sheet.atlas});
    } else {
        if (ui.w.textField("texture", .{}, "texture", sheet.texture, 190)) |typed| return ui.act(e.setTexture(typed));
        if (c.igIsItemHovered(0)) c.igSetTooltip("The image the frames are on, a path under the asset folder. The grid view draws it, and a Sprite2D with this texture is offered the sheet.");
        const used: []const u8 = if (doc.primaryEntity()) |ent| (if (doc.world().get(sprite2d.Sprite2D, ent)) |sp| sp.texture else "") else "";
        if (used.len > 0 and !std.mem.eql(u8, used, sheet.texture)) {
            var lb: [220]u8 = undefined;
            if (ui.w.button("texture_from_sprite", .{}, ig.labelf(&lb, "Use {s}", .{used}))) return ui.act(e.setTexture(used));
            if (c.igIsItemHovered(0)) c.igSetTooltip("Name the texture of the selected Sprite2D.");
        }
        if (sheet.regions.len != 0) {
            ig.textColoredf(dim, "{d} regions listed in the file.", .{sheet.regions.len});
        } else {
            const image: ?Vec2 = if (imageOf(o.assets, sheet.texture)) |t| t.size() else null;
            if (ui.gridFields(.{ .grid = sheet.grid, .image = image })) |g| return ui.act(e.setGrid(g));
        }
    }
    if (ui.floatField("fps", "fps", sheet.fps)) |v| return ui.act(e.setFps(v));

    c.igSeparatorText("Clips");
    if (ui.w.button("add_clip", .{}, "Add clip")) {
        if (e.addClip("")) |made| {
            ui.clip = made;
            ui.picked_pos = null;
            ui.time = 0;
            ui.status_len = 0;
        } else |err| ui.act(@as(sheet_edit.Error!void, err));
        return;
    }
    if (ui.clip) |i| {
        c.igSameLine();
        if (ui.w.button("delete_clip", .{}, "Delete clip")) {
            ui.act(e.deleteClip(i));
            ui.picked_pos = null;
            return;
        }
    }
    if (c.igBeginChild("##clip_list", ig.v2(0, 110), 0, 0)) {
        for (sheet.clips, 0..) |cl, i| {
            var lb: [120]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&lb, "{s}##clip{d}", .{ cl.name, i }).ptr, ui.clip == i, 0, ig.v2(0, 0))) {
                ui.clip = i;
                ui.picked_pos = null;
                ui.time = 0;
            }
            ui.w.mark("clip:{d}", .{i});
        }
    }
    c.igEndChild();
    const i = ui.clip orelse return ig.textColoredf(dim, "Add a clip to pick its frames.", .{});
    if (i >= sheet.clips.len) return;
    const cl = &sheet.clips[i];
    if (ui.w.textField("clip_name", .{}, "name", cl.name, 150)) |name| {
        ui.act(e.renameClip(i, name));
        ui.disk_known = false;
        return;
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("A rename goes to the animators that play the clip, in the scene files and the open tabs, and writes the sheet with them.");
    if (ui.floatField("clip_fps", "fps (0: the sheet's)", cl.fps)) |v| return ui.act(e.setClipFps(i, v));
    if (ui.w.enumCombo("clip_mode", .{}, "mode", sprite_anim.Mode, cl.mode, 110)) |mode| return ui.act(e.setClipMode(i, mode));
    ui.strip(e, table, i);
}

fn strip(ui: *Ui, e: Edit, table: Table, clip: usize) void {
    var frame_buf: [max_frames]u32 = undefined;
    const frames = table.framesOf(&table.sheet.clips[clip], &frame_buf);
    ui.shown.clip_frames = frames.len;
    ig.textColoredf(dim, "{d} frames. Drag one to move it.", .{frames.len});
    if (ui.picked_pos) |k| if (k >= frames.len) {
        ui.picked_pos = null;
    };
    var rects: [max_frames][4]f32 = undefined;
    var dropped: ?usize = null;
    if (c.igBeginChild("##frames", ig.v2(0, strip_height), c.ImGuiChildFlags_Borders, 0)) {
        const right = c.igGetCursorScreenPos().x + c.igGetContentRegionAvail().x;
        for (frames, 0..) |f, k| {
            var lb: [96]u8 = undefined;
            const label = if (table.named()) ig.labelf(&lb, "{s}##f{d}", .{ table.name(f), k }) else ig.labelf(&lb, "{d}##f{d}", .{ f, k });
            const is_picked = ui.picked_pos == k;
            if (is_picked) c.igPushStyleColorImVec4(c.ImGuiCol_Button, ig.v4(0.75, 0.55, 0.15, 1));
            const hit = c.igSmallButton(label.ptr);
            if (is_picked) c.igPopStyleColor();
            ui.w.mark("frame:{d}", .{k});
            const lo = c.igGetItemRectMin();
            const hi = c.igGetItemRectMax();
            rects[k] = .{ lo.x, lo.y, hi.x - lo.x, hi.y - lo.y };
            if (c.igIsItemActive() and c.igIsMouseDragging(c.ImGuiMouseButton_Left, -1)) ui.reorder = k;
            if (hit and ui.reorder == null) ui.picked_pos = k;
            if (k + 1 < frames.len and hi.x + (hi.x - lo.x) + 12 < right) c.igSameLine();
        }
        if (ui.reorder != null and !c.igIsMouseDown(c.ImGuiMouseButton_Left)) {
            const mp = ig.io().*.MousePos;
            dropped = for (rects[0..frames.len], 0..) |q, k| {
                if (mp.x >= q[0] and mp.x < q[0] + q[2] and mp.y >= q[1] and mp.y < q[1] + q[3]) break k;
            } else null;
        }
    }
    c.igEndChild();
    if (ui.reorder) |from| if (!c.igIsMouseDown(c.ImGuiMouseButton_Left)) {
        ui.reorder = null;
        const to = dropped orelse return;
        if (from >= frames.len or to == from) return;
        var next: [max_frames]u32 = undefined;
        @memcpy(next[0..frames.len], frames);
        const moved = next[from];
        if (from < to) {
            std.mem.copyForwards(u32, next[from..to], next[from + 1 .. to + 1]);
        } else std.mem.copyBackwards(u32, next[to + 1 .. from + 1], next[to..from]);
        next[to] = moved;
        ui.act(e.setFrames(.{ .clip = clip, .frames = next[0..frames.len] }));
        ui.picked_pos = to;
        return;
    };
    const k = ui.picked_pos orelse return;
    if (frames.len < 2) return;
    if (ui.w.button("remove_frame", .{}, "Remove frame")) {
        var next: [max_frames]u32 = undefined;
        @memcpy(next[0..k], frames[0..k]);
        @memcpy(next[k .. frames.len - 1], frames[k + 1 ..]);
        ui.act(e.setFrames(.{ .clip = clip, .frames = next[0 .. frames.len - 1] }));
        ui.picked_pos = null;
    }
}

fn imageOf(assets: *RunAssets, texture: []const u8) ?*const gfx.Texture {
    if (texture.len == 0 or !assets.files.has(texture)) return null;
    return assets.texture(texture);
}

fn canvas(ui: *Ui, o: struct { assets: *RunAssets, texture: []const u8, table: Table, picked: []const u32, selected: []const u32, region: ?Rect }) ?Gesture {
    const table = o.table;
    const tex = imageOf(o.assets, o.texture);
    const count = table.count();
    var extent: Vec2 = if (tex) |t| t.size() else .{};
    for (0..@min(count, max_drawn_cells)) |i| {
        const end = table.rect(i).?.end();
        extent = .{ .x = @max(extent.x, end.x), .y = @max(extent.y, end.y) };
    }
    if (ui.w.button("fit", .{}, "Fit")) ui.zoom = null;
    c.igSameLine();
    if (tex == null) {
        ig.textColoredf(accent, "{s}", .{if (o.texture.len == 0) "The sheet names no texture." else "The texture is missing."});
        c.igSameLine();
    }
    ig.textColoredf(dim, "{d:.0} x {d:.0} texels, {d} frames", .{ extent.x, extent.y, count });

    const origin = c.igGetCursorScreenPos();
    const size = c.igGetContentRegionAvail();
    if (size.x < 8 or size.y < 8) return null;
    var zoom = ui.zoom orelse fitted: {
        const fit = std.math.clamp(@min(size.x / @max(extent.x, 1), size.y / @max(extent.y, 1)) * 0.9, 0.05, 64);
        ui.pan = .{ .x = (size.x - extent.x * fit) * 0.5, .y = (size.y - extent.y * fit) * 0.5 };
        break :fitted fit;
    };
    _ = c.igInvisibleButton("##canvas", size, c.ImGuiButtonFlags_MouseButtonLeft | c.ImGuiButtonFlags_MouseButtonMiddle | c.ImGuiButtonFlags_MouseButtonRight);
    ui.w.mark("canvas", .{});
    const hovered = c.igIsItemHovered(0);
    const io = ig.io();
    const mp = io.*.MousePos;
    if (hovered and io.*.MouseWheel != 0) {
        const before = Vec2{ .x = (mp.x - origin.x - ui.pan.x) / zoom, .y = (mp.y - origin.y - ui.pan.y) / zoom };
        zoom = std.math.clamp(zoom * std.math.pow(f32, 1.12, io.*.MouseWheel), 0.05, 64);
        ui.pan = .{ .x = mp.x - origin.x - before.x * zoom, .y = mp.y - origin.y - before.y * zoom };
    }
    ui.zoom = zoom;
    if (c.igIsItemActive() and (c.igIsMouseDragging(c.ImGuiMouseButton_Middle, 0) or c.igIsMouseDragging(c.ImGuiMouseButton_Right, 0))) {
        ui.pan = .{ .x = ui.pan.x + io.*.MouseDelta.x, .y = ui.pan.y + io.*.MouseDelta.y };
    }
    const base = ig.v2(origin.x + ui.pan.x, origin.y + ui.pan.y);
    const at_texel = Vec2{ .x = (mp.x - base.x) / zoom, .y = (mp.y - base.y) / zoom };
    const under: ?u32 = if (hovered) table.at(at_texel) else null;

    const dl = c.igGetWindowDrawList();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    c.ImDrawList_PushClipRect(dl, origin, ig.v2(origin.x + size.x, origin.y + size.y), true);
    defer c.ImDrawList_PopClipRect(dl);
    c.ImDrawList_AddRectFilled(dl, origin, ig.v2(origin.x + size.x, origin.y + size.y), col_back);
    if (tex) |t| {
        if (t.view.id != 0) c.ImDrawList_AddImage(dl, ig.imageRef(t.view), base, ig.v2(base.x + t.w * zoom, base.y + t.h * zoom));
    }
    for (0..@min(count, max_drawn_cells)) |i| {
        const r = table.rect(i).?;
        const lo = ig.v2(base.x + r.pos.x * zoom, base.y + r.pos.y * zoom);
        const hi = ig.v2(lo.x + r.size.x * zoom, lo.y + r.size.y * zoom);
        c.ImDrawList_AddRectEx(dl, lo, hi, if (under != null and under.? == i) col_hover else col_cell, 0, 1, 0);
        if (count <= max_marked_cells) ui.w.markRect(.{ lo.x, lo.y, hi.x - lo.x, hi.y - lo.y }, "cell:{d}", .{i});
    }
    for (o.picked, 0..) |f, k| {
        const r = table.rect(f) orelse continue;
        const lo = ig.v2(base.x + r.pos.x * zoom, base.y + r.pos.y * zoom);
        const hi = ig.v2(lo.x + r.size.x * zoom, lo.y + r.size.y * zoom);
        c.ImDrawList_AddRectFilled(dl, lo, hi, col_picked_fill);
        c.ImDrawList_AddRectEx(dl, lo, hi, col_picked, 0, if (ui.picked_pos == k) 3 else 1.5, 0);
        var earlier: f32 = 0;
        for (o.picked[0..k]) |other| {
            if (other == f) earlier += 1;
        }
        var lb: [16]u8 = undefined;
        c.ImDrawList_AddText(dl, ig.v2(lo.x + 3, lo.y + 2 + earlier * c.igGetFontSize()), col_picked, ig.labelf(&lb, "{d}", .{k + 1}).ptr);
    }
    for (o.selected) |f| {
        const r = table.rect(f) orelse continue;
        c.ImDrawList_AddRectEx(dl, ig.v2(base.x + r.pos.x * zoom + 2, base.y + r.pos.y * zoom + 2), ig.v2(base.x + r.end().x * zoom - 2, base.y + r.end().y * zoom - 2), col_hover, 0, 1, 0);
    }
    if (o.region) |r| if (r.size.x > 0 and r.size.y > 0) {
        c.ImDrawList_AddRectEx(dl, ig.v2(base.x + r.pos.x * zoom, base.y + r.pos.y * zoom), ig.v2(base.x + r.end().x * zoom, base.y + r.end().y * zoom), col_region, 0, 2.5, 0);
    };
    if (ui.pressed and o.region != null) if (ui.press_cell) |from| if (under) |to| {
        const r = spanOf(table.sheet.grid, from, to);
        c.ImDrawList_AddRectEx(dl, ig.v2(base.x + r.pos.x * zoom, base.y + r.pos.y * zoom), ig.v2(base.x + r.end().x * zoom, base.y + r.end().y * zoom), col_hover, 0, 2, 0);
    };

    if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left)) {
        ui.pressed = true;
        ui.press_cell = under;
    }
    if (!ui.pressed or !c.igIsMouseReleased(c.ImGuiMouseButton_Left)) return null;
    ui.pressed = false;
    return .{ .from = ui.press_cell, .to = under, .more = io.*.KeyShift };
}

/// The rectangle from cell `a` to cell `b` of `g`, both included.
pub fn spanOf(g: Grid, a: u32, b: u32) Rect {
    const ra = g.cellRect(a);
    const rb = g.cellRect(b);
    const lo = Vec2{ .x = @min(ra.pos.x, rb.pos.x), .y = @min(ra.pos.y, rb.pos.y) };
    const hi = Vec2{ .x = @max(ra.end().x, rb.end().x), .y = @max(ra.end().y, rb.end().y) };
    return .{ .pos = lo, .size = hi.sub(lo) };
}

fn preview(ui: *Ui, assets: *RunAssets, table: Table) void {
    c.igSeparatorText("Preview");
    if (ui.cache.problem_len > 0) {
        c.igPushTextWrapPos(0);
        ig.textColoredf(red, "{s}", .{ui.problems()});
        c.igPopTextWrapPos();
        return;
    }
    const compiled = ui.cache.compiled orelse return;
    const i = ui.clip orelse return ig.textColoredf(dim, "No clip.", .{});
    if (i >= compiled.clips.len) return;
    const cl = &compiled.clips[i];
    const n: f64 = @floatFromInt(cl.regions.len);
    if (ui.playing) {
        ui.time += ig.io().*.DeltaTime;
        if (cl.mode == .once and ui.time >= n / cl.fps + once_pause) ui.time = 0;
    }
    const pos = cl.frameAt(ui.time);
    const region = cl.regions[pos];
    ui.shown.preview = .{ .pos = pos, .region = region };

    const box: f32 = 180;
    const k = @min(box / @max(region.size.x, 1), box / @max(region.size.y, 1));
    const size = ig.v2(@max(region.size.x * k, 1), @max(region.size.y * k, 1));
    const tex = imageOf(assets, table.image());
    const drawable = if (tex) |t| t.view.id != 0 else false;
    if (drawable) {
        const t = tex.?;
        var lo = Vec2{ .x = region.pos.x / t.w, .y = region.pos.y / t.h };
        var hi = Vec2{ .x = region.end().x / t.w, .y = region.end().y / t.h };
        if (cl.flip_x) std.mem.swap(f32, &lo.x, &hi.x);
        if (cl.flip_y) std.mem.swap(f32, &lo.y, &hi.y);
        c.igImageEx(ig.imageRef(t.view), size, ig.v2(lo.x, lo.y), ig.v2(hi.x, hi.y));
    } else {
        c.igDummy(size);
        c.ImDrawList_AddRectEx(c.igGetWindowDrawList(), c.igGetItemRectMin(), c.igGetItemRectMax(), col_cell, 0, 1, 0);
    }
    ui.w.mark("preview", .{});
    ig.textf("frame {d} of {d}", .{ pos + 1, cl.regions.len });
    ig.textColoredf(dim, "{d} fps, {s}", .{ cl.fps, @tagName(cl.mode) });
    const play_label = if (ui.playing) "Pause" else "Play";
    if (ui.w.button("play", .{}, play_label)) ui.playing = !ui.playing;
    c.igSameLine();
    if (ui.w.button("rewind", .{}, "Rewind")) ui.time = 0;
}

/// Opens the region picker for the `Sprite2D` of entity `sid`, whose image is `texture`, `image`
/// texels in size. The grid is the one of the entity's sheet or of the first sheet that names the
/// texture, else `sheet_edit.guessGrid`.
pub fn pickRegion(ui: *Ui, o: struct { doc: *Doc, sid: u32, texture: []const u8, image: Vec2 }) void {
    const doc = o.doc;
    var p: Picker = .{ .sid = o.sid, .grid = sheet_edit.guessGrid(o.image), .image = o.image };
    var sheet: []const u8 = "";
    if (doc.entity(o.sid)) |ent| {
        if (doc.world().get(sprite_anim.SpriteAnimator2D, ent)) |a| sheet = a.sheet;
    }
    if (sheet.len == 0) {
        const found = ui.matchesOf(doc, o.texture);
        if (found.len > 0) sheet = found[0].path();
    }
    _ = doc.dataSets();
    if (sheet.len > 0 and doc.sheet_set != null) {
        var diag: scene.Diag = .{};
        if (doc.sheets.get(sheet, &diag) catch null) |found| {
            if (found.grid.columns > 0 and found.grid.rows > 0) p.grid = found.grid;
        }
    }
    p.texture_len = @min(o.texture.len, p.texture.len);
    @memcpy(p.texture[0..p.texture_len], o.texture[0..p.texture_len]);
    ui.picker = p;
    ui.zoom = null;
    ui.pressed = false;
    ui.status_len = 0;
}

pub fn picking(ui: *const Ui) ?u32 {
    return if (ui.picker) |p| p.sid else null;
}

fn pickerBody(ui: *Ui, doc: *Doc, assets: *RunAssets) void {
    const p = &ui.picker.?;
    const texture = p.texture[0..p.texture_len];
    const ent = doc.entity(p.sid);
    const sp = if (ent) |en| doc.world().get(sprite2d.Sprite2D, en) else null;
    if (sp == null or !std.mem.eql(u8, sp.?.texture, texture)) {
        ui.picker = null;
        ui.zoom = null;
        return;
    }
    ig.textf("Region of #{d}: {s}", .{ p.sid, texture });
    c.igSameLine();
    if (ui.w.button("region_whole", .{}, "Whole texture")) ui.act(doc.setField(p.sid, "Sprite2D", "region", Rect{}));
    c.igSameLine();
    if (ui.w.button("region_done", .{}, "Done")) {
        ui.picker = null;
        ui.zoom = null;
        return;
    }
    if (ui.status_len > 0) {
        c.igSameLine();
        ig.textColoredf(red, "{s}", .{ui.status[0..ui.status_len]});
    }
    if (doc.world().has(sprite_anim.SpriteAnimator2D, ent.?)) ig.textColoredf(accent, "The entity's SpriteAnimator2D sets the region on every tick.", .{});
    const avail = c.igGetContentRegionAvail();
    if (c.igBeginChild("##pick_grid", ig.v2(300, avail.y), c.ImGuiChildFlags_Borders, 0)) {
        c.igSeparatorText("Cells");
        if (ui.gridFields(.{ .grid = p.grid, .image = p.image })) |g| {
            if (g.frame.x > 0 and g.frame.y > 0 and g.columns > 0 and g.rows > 0) p.grid = g;
        }
        const region = sp.?.region;
        ig.textColoredf(dim, "region: {d:.0}, {d:.0}, {d:.0} x {d:.0}", .{ region.pos.x, region.pos.y, region.size.x, region.size.y });
    }
    c.igEndChild();
    c.igSameLine();
    var gesture: ?Gesture = null;
    const cells: SpriteSheet = .{ .grid = p.grid };
    if (c.igBeginChild("##grid", ig.v2(0, avail.y), c.ImGuiChildFlags_Borders, 0)) {
        ig.textColoredf(dim, "Click a cell, or drag across cells. Wheel: zoom. Right drag: pan.", .{});
        gesture = ui.canvas(.{ .assets = assets, .texture = texture, .table = .{ .sheet = &cells }, .picked = &.{}, .selected = &.{}, .region = sp.?.region });
    }
    c.igEndChild();
    const g = gesture orelse return;
    const from = g.from orelse return;
    const to = g.to orelse return;
    ui.act(doc.setField(p.sid, "Sprite2D", "region", spanOf(p.grid, from, to)));
}

/// Makes a sheet file for the texture of the `Sprite2D` of `e`, with the texture's path and the
/// `.anim2d` ending, or takes the file that is there. Shows it in the panel and returns its path,
/// which is valid until the next call. Null, with the reason in the Console, when the entity has no
/// sprite with an image.
pub fn newSheet(ui: *Ui, ed: *Editor, e: ecs.Entity) ?[]const u8 {
    const doc = &ed.doc;
    const sp = doc.world().get(sprite2d.Sprite2D, e) orelse {
        ui.console.warn("new sheet: the entity needs a Sprite2D whose texture is the sheet image", .{});
        return null;
    };
    const tex = imageOf(ed.run_assets, sp.texture) orelse {
        ui.console.warn("new sheet: the Sprite2D has no texture, or the file is missing", .{});
        return null;
    };
    const path = sheet_edit.pathFor(&ui.made, sp.texture) orelse return null;
    sheet_edit.createFile(doc, .{ .path = path, .texture = sp.texture, .image = tex.size() }) catch |err| switch (err) {
        error.NotAllowed => ui.console.info("new sheet: {s} is there already", .{path}),
        else => {
            ui.console.err("new sheet: cannot make {s}: {s}", .{ path, @errorName(err) });
            return null;
        },
    };
    ui.match_key = 0;
    ui.open(ed, path);
    return path;
}

fn addAnimator(o: struct { ed: *Editor, sid: u32, comp: []const u8, sheet: []const u8, clip: []const u8 }) void {
    const ed = o.ed;
    const doc = &ed.doc;
    doc.addComponent(.{ .ids = &.{o.sid}, .comp = o.comp }) catch |err| return ed.report("add animator", err);
    const step = doc.lastStep() orelse return;
    ed.report("add animator", doc.setField(o.sid, o.comp, "sheet", o.sheet));
    ed.report("add animator", doc.setField(o.sid, o.comp, "clip", o.clip));
    ed.report("add animator", doc.foldSteps(step));
}

pub fn inspectorControls(ui: *Ui, o: struct { ed: *Editor, sid: u32, e: ecs.Entity, entry: usize, editable: bool }) void {
    const ed = o.ed;
    const doc = &ed.doc;
    if (doc.selection.items.len != 1) return;
    const w = doc.world();
    const marks = &ed.inspector.marks;
    const animator_entry = doc.reg.indexOf(sprite_anim.SpriteAnimator2D);
    if (animator_entry == o.entry) {
        const a = w.get(sprite_anim.SpriteAnimator2D, o.e) orelse return;
        if (a.sheet.len == 0) return;
        if (marks.button("sheet_edit", .{}, "Edit sheet")) ui.open(ed, a.sheet);
        return;
    }
    if (doc.reg.indexOf(sprite2d.Sprite2D) != o.entry) return;
    const sp = w.get(sprite2d.Sprite2D, o.e) orelse return;
    const tex = imageOf(ed.run_assets, sp.texture) orelse return;
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!o.editable) c.igBeginDisabled(true);
    defer if (!o.editable) c.igEndDisabled();
    if (marks.button("region_pick", .{}, "Pick region...")) {
        ui.pickRegion(.{ .doc = doc, .sid = o.sid, .texture = sp.texture, .image = tex.size() });
        ed.panels.insert(.sprite_sheet);
        c.igSetWindowFocusStr(title);
    }
    if (animator_entry == null or w.has(sprite_anim.SpriteAnimator2D, o.e)) return;
    const found = ui.matchesOf(doc, sp.texture);
    if (found.len == 0) return;
    const comp = doc.reg.entries[animator_entry.?].name;
    var lb: [260]u8 = undefined;
    c.igSameLine();
    if (found.len == 1) {
        if (marks.button("add_animator", .{}, ig.labelf(&lb, "Add SpriteAnimator2D on '{s}'", .{found[0].clip()}))) addAnimator(.{ .ed = ed, .sid = o.sid, .comp = comp, .sheet = found[0].path(), .clip = found[0].clip() });
        return;
    }
    if (marks.button("add_animator", .{}, "Add SpriteAnimator2D...")) _ = c.igOpenPopup("add_animator_sheets", 0);
    if (!c.igBeginPopup("add_animator_sheets", 0)) return;
    defer c.igEndPopup();
    ig.textColoredf(dim, "Sheets that name {s}", .{sp.texture});
    const rows: f32 = @floatFromInt(@min(found.len, 12));
    defer c.igEndChild();
    if (!c.igBeginChild("##sheets", ig.v2(460, rows * c.igGetTextLineHeightWithSpacing() + 8), 0, 0)) return;
    for (found) |*mt| {
        const hit = c.igSelectable(ig.labelf(&lb, "{s}  on '{s}'", .{ mt.path(), mt.clip() }).ptr);
        marks.mark("opt:{s}", .{mt.path()});
        if (hit) {
            c.igCloseCurrentPopup();
            return addAnimator(.{ .ed = ed, .sid = o.sid, .comp = comp, .sheet = mt.path(), .clip = mt.clip() });
        }
    }
}
