const data_files = @import("../data_files.zig");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const keys = @import("shortcuts.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const widgets = @import("widgets.zig");
const c = ig.c;

const Assets = @This();
const Editor = @import("Editor.zig");
const FieldRows = @import("FieldRows.zig");

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const prefab_col = ig.v4(0.5, 0.75, 1.0, 1.0);

scenes: std.ArrayList([]u8) = .empty,
selected: ?usize = null,
seen_writes: u32 = 0,
poll: fileio.Poll = .{ .period = 2 },
style_files: std.ArrayList([]u8) = .empty,
/// Texture files below the asset root, for the picker (scanned on first use).
textures: std.ArrayList([]u8) = .empty,
textures_scanned: bool = false,
panoramas: std.ArrayList([]u8) = .empty,
panoramas_scanned: bool = false,
sounds: std.ArrayList([]u8) = .empty,
sounds_scanned: bool = false,
texture_filter: [64:0]u8 = @splat(0),
texture_folder: [64:0]u8 = @splat(0),
open_filter: [64:0]u8 = @splat(0),
open_folder: [64:0]u8 = @splat(0),
/// The style file the Style panel shows (opened from the Assets panel), or none.
open_style: [160:0]u8 = @splat(0),

pub fn deinit(a: *Assets, gpa: std.mem.Allocator) void {
    inline for (.{ &a.scenes, &a.style_files, &a.textures, &a.panoramas, &a.sounds }) |l| {
        for (l.items) |s| gpa.free(s);
        l.deinit(gpa);
    }
}

/// Lists the `.scene` and data files below the source directory, through the engine's file layer.
/// Paths are relative with `/`.
pub fn scan(a: *Assets, ed: *Editor) void {
    var scenes: std.ArrayList([]u8) = .empty;
    var styles: std.ArrayList([]u8) = .empty;
    listAssets(ed, &scenes, &styles);
    a.poll.signature = signatureOf(scenes.items, styles.items);
    a.poll.elapsed = 0;
    a.adopt(.{ .ed = ed, .scenes = scenes, .styles = styles });
}

fn listAssets(ed: *Editor, scenes: *std.ArrayList([]u8), styles: *std.ArrayList([]u8)) void {
    fileio.listFiles(ed.gpa, ed.opts.source_dir, data_files.scene, scenes) catch {
        ed.console.warn("cannot list {s}", .{ed.opts.source_dir});
    };
    ed.doc.listDataFiles(styles);
}

fn adopt(a: *Assets, o: struct { ed: *Editor, scenes: std.ArrayList([]u8), styles: std.ArrayList([]u8) }) void {
    const gpa = o.ed.gpa;
    var picked: [256]u8 = undefined;
    const picked_path: ?[]const u8 = if (a.selected) |i| blk: {
        if (i >= a.scenes.items.len or a.scenes.items[i].len > picked.len) break :blk null;
        const p = a.scenes.items[i];
        @memcpy(picked[0..p.len], p);
        break :blk picked[0..p.len];
    } else null;
    for (a.scenes.items) |s| gpa.free(s);
    a.scenes.deinit(gpa);
    for (a.style_files.items) |s| gpa.free(s);
    a.style_files.deinit(gpa);
    a.scenes = o.scenes;
    a.style_files = o.styles;
    a.selected = null;
    if (picked_path) |p| for (a.scenes.items, 0..) |s, i| {
        if (std.mem.eql(u8, s, p)) a.selected = i;
    };
    a.textures_scanned = false;
    a.panoramas_scanned = false;
    a.sounds_scanned = false;
}

/// `dt` is the frame time in seconds. Rescans at once when `Doc.files_written` has changed since the last call.
/// Otherwise it lists the scene and data folders every 2 s of `dt` and replaces the lists only when the names changed.
pub fn sync(a: *Assets, o: struct { ed: *Editor, dt: f64 }) void {
    const ed = o.ed;
    if (ed.doc.files_written != a.seen_writes) {
        a.seen_writes = ed.doc.files_written;
        a.scan(ed);
        return;
    }
    if (!a.poll.due(o.dt)) return;
    var scenes: std.ArrayList([]u8) = .empty;
    var styles: std.ArrayList([]u8) = .empty;
    listAssets(ed, &scenes, &styles);
    if (!a.poll.changed(signatureOf(scenes.items, styles.items))) {
        for (scenes.items) |s| ed.gpa.free(s);
        scenes.deinit(ed.gpa);
        for (styles.items) |s| ed.gpa.free(s);
        styles.deinit(ed.gpa);
        return;
    }
    a.adopt(.{ .ed = ed, .scenes = scenes, .styles = styles });
}

fn signatureOf(scenes: []const []u8, styles: []const []u8) u64 {
    var h = std.hash.Wyhash.init(0);
    for ([_][]const []u8{ scenes, styles }) |names| {
        for (names) |n| {
            h.update(n);
            h.update("\n");
        }
        h.update("\r");
    }
    return h.final();
}

fn scanPanoramas(a: *Assets, ed: *Editor) void {
    if (a.panoramas_scanned) return;
    a.panoramas_scanned = true;
    for (a.panoramas.items) |s| ed.gpa.free(s);
    a.panoramas.clearRetainingCapacity();
    for ([_][]const u8{ ".hdr", ".png", ".jpg" }) |ext| {
        fileio.listFiles(ed.gpa, ed.run_assets.files.root(), ext, &a.panoramas) catch {
            ed.console.warn("cannot list {s}", .{ed.run_assets.files.root()});
            return;
        };
    }
}

fn scanSounds(a: *Assets, ed: *Editor) void {
    if (a.sounds_scanned) return;
    a.sounds_scanned = true;
    for (a.sounds.items) |s| ed.gpa.free(s);
    a.sounds.clearRetainingCapacity();
    for ([_][]const u8{ ".wav", ".mp3" }) |ext| {
        fileio.listFiles(ed.gpa, ed.run_assets.files.root(), ext, &a.sounds) catch {
            ed.console.warn("cannot list {s}", .{ed.run_assets.files.root()});
            return;
        };
    }
}

fn scanTextures(a: *Assets, ed: *Editor) void {
    if (a.textures_scanned) return;
    a.textures_scanned = true;
    for (a.textures.items) |s| ed.gpa.free(s);
    a.textures.clearRetainingCapacity();
    fileio.listFiles(ed.gpa, ed.run_assets.files.root(), ".png", &a.textures) catch {
        ed.console.warn("cannot list {s}", .{ed.run_assets.files.root()});
    };
}

pub fn draw(a: *Assets, ed: *Editor) void {
    if (!ed.beginPanel(.{ .panel = .assets })) return;
    defer c.igEnd();
    if (c.igButton("Refresh")) a.scan(ed);
    c.igSameLine();
    const sel = a.selected;
    const sel_path: ?[]const u8 = if (sel) |i| (if (i < a.scenes.items.len) a.scenes.items[i] else null) else null;
    const can_add = sel_path != null and !std.mem.eql(u8, sel_path.?, ed.doc.activePath()) and ed.doc.editable();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!can_add) c.igBeginDisabled(true);
    if (c.igButton("Add to scene")) ed.addPrefab(sel_path.?, null);
    c.igSameLine();
    if (c.igButton("Stamp")) ed.stamp.pick(.{ .ed = ed, .file = sel_path.? });
    if (c.igIsItemHovered(0)) {
        var tb: [200]u8 = undefined;
        c.igSetTooltip(ig.labelf(&tb, "Paint this scene onto the grid of the Scene view: click or drag across cells. Hold {s} to erase.", .{keys.Modifier.stamp_erase.name()}).ptr);
    }
    if (!can_add) c.igEndDisabled();
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (sel_path == null or !ed.doc.editable()) c.igBeginDisabled(true);
    if (c.igButton("Open")) ed.tabs.request(ed, sel_path.?);
    if (sel_path == null or !ed.doc.editable()) c.igEndDisabled();
    c.igSameLine();
    ig.textColoredf(dim, "{s}   double click opens a tab; drag a scene into the Scene view or the Hierarchy", .{ed.opts.source_dir});
    c.igSeparator();

    var last_dir: []const u8 = "";
    var open_dir = true;
    for (a.scenes.items, 0..) |path, i| {
        const slash = std.mem.findScalar(u8, path, '/');
        const dirname: []const u8 = if (slash) |s| path[0..s] else "";
        if (!std.mem.eql(u8, dirname, last_dir) or i == 0) {
            if (i > 0 and last_dir.len > 0 and open_dir) c.igTreePop();
            last_dir = dirname;
            if (dirname.len > 0) {
                var hb: [96]u8 = undefined;
                open_dir = c.igTreeNodeEx(ig.labelf(&hb, "{s}", .{dirname}).ptr, c.ImGuiTreeNodeFlags_DefaultOpen);
            } else open_dir = true;
        }
        if (!open_dir) continue;
        var lb: [256]u8 = undefined;
        const name = if (slash) |s| path[s + 1 ..] else path;
        var is_open = false;
        for (0..ed.doc.tabCount()) |t| is_open = is_open or std.mem.eql(u8, ed.doc.tabPath(t), path);
        c.igPushIDInt(@intCast(i));
        const label = ig.labelf(&lb, "{s}{s}", .{ name, if (is_open) "   (open)" else "" });
        if (c.igSelectableEx(label.ptr, sel == i, c.ImGuiSelectableFlags_AllowDoubleClick, ig.v2(0, 0))) {
            a.selected = i;
            if (c.igIsMouseDoubleClicked(0) and ed.doc.editable()) ed.tabs.request(ed, path);
        }
        if (c.igBeginDragDropSource(0)) {
            var pb: [256]u8 = @splat(0);
            @memcpy(pb[0..path.len], path);
            _ = c.igSetDragDropPayload("PREFAB", &pb, path.len + 1, 0);
            ig.textf("{s}", .{path});
            c.igEndDragDropSource();
        }
        c.igPopID();
    }
    if (a.scenes.items.len > 0 and last_dir.len > 0 and open_dir) c.igTreePop();

    if (a.style_files.items.len > 0 and c.igTreeNodeEx("styles", c.ImGuiTreeNodeFlags_DefaultOpen)) {
        for (a.style_files.items, 0..) |path, i| {
            const set = ed.doc.dataSetFor(path) orelse continue;
            if (!ed.doc.dataSets()[set].edit) continue;
            var lb: [256]u8 = undefined;
            const open_now = std.mem.eql(u8, std.mem.sliceTo(&a.open_style, 0), path);
            c.igPushIDInt(@intCast(1000 + i));
            const dirty = ed.doc.isDataDirty(path);
            const dirty_mark = if (dirty) "*" else "";
            if (c.igSelectableEx(ig.labelf(&lb, "{s}{s}", .{ path, dirty_mark }).ptr, open_now, c.ImGuiSelectableFlags_AllowDoubleClick, ig.v2(0, 0))) {
                if (c.igIsMouseDoubleClicked(0) or open_now) {
                    const n = @min(path.len, a.open_style.len - 1);
                    @memcpy(a.open_style[0..n], path[0..n]);
                    a.open_style[n] = 0;
                }
            }
            if (c.igIsItemHovered(0)) c.igSetTooltip("Double click to edit this style");
            c.igPopID();
        }
        c.igTreePop();
    }
}

pub fn stylePanel(a: *Assets, ed: *Editor) void {
    const path = std.mem.sliceTo(&a.open_style, 0);
    if (path.len == 0) return;
    var open = true;
    if (!c.igBegin("Style", &open, 0)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    if (!open) {
        a.open_style[0] = 0;
        return;
    }
    const doc = &ed.doc;
    const set = doc.dataSetFor(path) orelse {
        ig.textColoredf(dim, "{s} is not a file the game reads", .{path});
        return;
    };
    ig.textColoredf(prefab_col, "{s}{s}", .{ path, if (doc.isDataDirty(path)) "  (unsaved)" else "" });
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!doc.editable()) c.igBeginDisabled(true);
    if (c.igButton("Save")) ed.report("save style", doc.saveData(path));
    c.igSameLine();
    if (c.igButton("Revert")) ed.report("revert style", doc.revertData(path));
    if (!doc.editable()) c.igEndDisabled();
    c.igSeparator();
    if (c.igBeginTable("fields", 3, c.ImGuiTableFlags_Resizable | c.ImGuiTableFlags_SizingStretchProp | c.ImGuiTableFlags_NoSavedSettings)) {
        c.igTableSetupColumnEx("name", c.ImGuiTableColumnFlags_WidthStretch, 0.42, 0);
        c.igTableSetupColumnEx("value", c.ImGuiTableColumnFlags_WidthStretch, 0.58, 0);
        c.igTableSetupColumnEx("revert", c.ImGuiTableColumnFlags_WidthFixed, 22, 0);
        FieldRows.drawStyleRows(ed, set, path, !doc.editable());
        c.igEndTable();
    }
}

pub fn pick(a: *Assets, ed: *Editor, kind: scene.AssetKind, hint: *const scene.Hint, current: []const u8) ?[]const u8 {
    const list: []const []u8 = switch (kind) {
        .texture => blk: {
            a.scanTextures(ed);
            break :blk a.textures.items;
        },
        .data => blk: {
            break :blk a.style_files.items;
        },
        .panorama => blk: {
            a.scanPanoramas(ed);
            break :blk a.panoramas.items;
        },
        .sound => blk: {
            a.scanSounds(ed);
            break :blk a.sounds.items;
        },
        .font, .other => &.{},
    };
    return a.listPicker(.{ .ed = ed, .list = list, .hint = hint, .current = current, .thumbnails = kind == .texture });
}

/// Returns the entry of `list` clicked this frame, or null. With `open_dialog` the folder and filter
/// are the Open scene dialog's own instead of the asset pickers'. `marks`, when set, records where
/// each file was drawn, for tests.
pub fn listPicker(a: *Assets, o: struct {
    ed: *Editor,
    list: []const []u8,
    hint: *const scene.Hint,
    current: []const u8,
    thumbnails: bool = false,
    open_dialog: bool = false,
    marks: ?*widgets.State = null,
}) ?[]const u8 {
    const folder_buf = if (o.open_dialog) &a.open_folder else &a.texture_folder;
    const filter_buf = if (o.open_dialog) &a.open_filter else &a.texture_filter;
    var chosen: ?[]const u8 = null;
    const list = o.list;
    const hint = o.hint;
    const current = o.current;
    c.igSetNextItemWidth(160);
    const folder = std.mem.sliceTo(folder_buf, 0);
    var fb: [96]u8 = undefined;
    const folder_label = if (folder.len == 0) "all folders" else folder;
    if (c.igBeginCombo("##folder", ig.labelf(&fb, "{s}", .{folder_label}).ptr, 0)) {
        if (c.igSelectableEx("all folders", folder.len == 0, 0, ig.v2(0, 0))) folder_buf[0] = 0;
        var last: []const u8 = "";
        for (list) |p| {
            const dir = if (std.mem.findScalarLast(u8, p, '/')) |i| p[0..i] else "";
            if (std.mem.eql(u8, dir, last)) continue;
            last = dir;
            if (dir.len == 0 or dir.len >= folder_buf.len) continue;
            var db: [96]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&db, "{s}", .{dir}).ptr, std.mem.eql(u8, dir, folder), 0, ig.v2(0, 0))) {
                @memcpy(folder_buf[0..dir.len], dir);
                folder_buf[dir.len] = 0;
            }
        }
        c.igEndCombo();
    }
    c.igSameLine();
    c.igSetNextItemWidth(160);
    _ = c.igInputTextWithHint("##tfilter", "filter", filter_buf, filter_buf.len, 0);
    if (o.marks) |mk| mk.mark("filter", .{});
    const filter = std.mem.sliceTo(filter_buf, 0);
    const want_folder = std.mem.sliceTo(folder_buf, 0);
    if (c.igBeginChild("##picker_list", ig.v2(380, 260), 0, 0)) {
        var shown: usize = 0;
        for (list) |p| {
            if (!hint.extFits(p)) continue;
            if (want_folder.len > 0 and !std.mem.startsWith(u8, p, want_folder)) continue;
            if (filter.len > 0 and ig.indexOfIgnoreCase(p, filter) == null) continue;
            shown += 1;
            var lb: [200]u8 = undefined;
            const hit = c.igSelectableEx(ig.labelf(&lb, "{s}", .{p}).ptr, std.mem.eql(u8, p, current), 0, ig.v2(0, 0));
            if (o.marks) |mk| mk.mark("file:{s}", .{p});
            if (hit) chosen = p;
            if (o.thumbnails and c.igIsItemHovered(0)) {
                if (c.igBeginTooltip()) {
                    FieldRows.thumbnail(.{ .assets = o.ed.run_assets, .path = p, .max_w = 200, .max_h = 140 });
                    c.igEndTooltip();
                }
            }
        }
        if (shown == 0) ig.textColoredf(dim, "no file matches", .{});
    }
    c.igEndChild();
    return chosen;
}
