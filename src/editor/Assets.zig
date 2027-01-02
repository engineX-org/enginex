//! The Assets panel and the file pickers of the Inspector. Renames, moves and deletes go through
//! `Doc.moveAsset` and `Doc.deleteAsset`, so they are undo steps.
//!
//! `marks` names what the last frame drew, for tests and scripted sessions: `root:source`,
//! `root:assets`, `folder:<path>`, `row:<path>`, `thumb:<path>` on a row that has a picture, `rename`,
//! `menu:<entry>`, `delete_yes` and `delete_no`.
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const keys = @import("shortcuts.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tilemap2d = @import("../tilemap2d.zig");
const widgets = @import("widgets.zig");
const c = ig.c;

const Assets = @This();
const Editor = @import("Editor.zig");
const FieldRows = @import("FieldRows.zig");
const Thumbs = @import("Thumbs.zig");

const Root = scene.data.Root;

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const prefab_col = ig.v4(0.5, 0.75, 1.0, 1.0);
const warn_col = ig.v4(1, 0.82, 0.35, 1);
const row_h: f32 = 24;
pub const builtin_meshes: []const []const u8 = if (profile.has3d) &@import("../render3d/model.zig").builtin_names else &.{};

pub fn isBuiltinMesh(name: []const u8) bool {
    for (builtin_meshes) |b| if (std.mem.eql(u8, b, name)) return true;
    return false;
}

const no_model_in_2d = "A 2D scene takes no model. Open a 3D scene to add it.";
const makes_cycle = "The open file would contain itself.";
const preview_side: f32 = 160;

pub const Kind = enum {
    folder,
    scene,
    data,
    image,
    sound,
    font,
    model,

    fn tag(k: Kind) []const u8 {
        return switch (k) {
            .folder, .scene, .image => "",
            .data => "dat",
            .sound => "snd",
            .font => "fnt",
            .model => "mdl",
        };
    }
};

/// One file or folder of the panel. `path` is relative to the folder of `root`, with `/`.
pub const Entry = struct { root: Root, path: []u8, kind: Kind };

pub const Want = enum { scenes, folders, images, sounds, fonts, data, asset_files, materials };

const Ref = struct {
    root: Root = .source,
    buf: [512]u8 = undefined,
    len: usize = 0,

    fn of(root: Root, rel: []const u8) ?Ref {
        var r: Ref = .{ .root = root, .len = rel.len };
        if (rel.len > r.buf.len) return null;
        @memcpy(r.buf[0..rel.len], rel);
        return r;
    }

    fn path(r: *const Ref) []const u8 {
        return r.buf[0..r.len];
    }

    fn is(r: *const Ref, en: Entry) bool {
        return r.root == en.root and std.mem.eql(u8, r.path(), en.path);
    }
};

const Todo = union(enum) {
    move: struct { from: Ref, to: Ref },
    delete: Ref,
    new_folder: Ref,
    reveal: Ref,
};

const Renaming = struct { ref: Ref, text: [128:0]u8 = @splat(0), focus: bool = true };

const Asked = struct { ref: Ref, folder: bool, users: [600]u8 = undefined, users_len: usize = 0, opening: bool = true };

const Shown = union(enum) { none, tag: []const u8, image: []const u8, scene: []const u8 };

const Drawn = struct { hit: bool, pictured: bool };

entries: std.ArrayList(Entry) = .empty,
view: std.ArrayList([]const u8) = .empty,
selected: ?usize = null,
seen_writes: u32 = 0,
source_is_assets: bool = false,
poll: fileio.Poll = .{ .period = 2 },
thumbs: Thumbs = .{},
marks: widgets.State = .{},
todo: ?Todo = null,
renaming: ?Renaming = null,
delete_asked: ?Asked = null,
texture_filter: [64:0]u8 = @splat(0),
texture_folder: [64:0]u8 = @splat(0),
open_filter: [64:0]u8 = @splat(0),
open_folder: [64:0]u8 = @splat(0),
/// The style file the Style panel shows (opened from the Assets panel), or none.
open_style: [160:0]u8 = @splat(0),
cycle_asked: ?u64 = null,
cycle: bool = false,

pub fn deinit(a: *Assets, gpa: std.mem.Allocator) void {
    for (a.entries.items) |en| gpa.free(en.path);
    a.entries.deinit(gpa);
    a.view.deinit(gpa);
    a.thumbs.clear();
}

pub fn scan(a: *Assets, ed: *Editor) void {
    var entries: std.ArrayList(Entry) = .empty;
    listed(ed, &entries);
    a.poll.signature = signatureOf(entries.items);
    a.poll.elapsed = 0;
    a.adopt(ed, entries);
}

fn below(path: []const u8, dir: []const u8) bool {
    if (dir.len == 0) return true;
    return path.len > dir.len and std.mem.startsWith(u8, path, dir) and path[dir.len] == '/';
}

fn listed(ed: *Editor, out: *std.ArrayList(Entry)) void {
    const gpa = ed.gpa;
    const dirs = [2][]const u8{ ed.opts.source_dir, ed.run_assets.files.root() };
    const source_is_assets = std.mem.eql(u8, dirs[0], dirs[1]);
    for (dirs, [2]Root{ .source, .assets }, 0..) |dir, root, r| {
        if (dir.len == 0 or (r == 1 and source_is_assets)) continue;
        const other = fileio.below(dir, dirs[1 - r]);
        var names: std.ArrayList([]u8) = .empty;
        defer names.deinit(gpa);
        fileio.listFolders(gpa, dir, &names) catch {
            ed.console.warn("cannot list {s}", .{dir});
            continue;
        };
        const folders = names.items.len;
        fileio.listFiles(gpa, dir, "", &names) catch ed.console.warn("cannot list {s}", .{dir});
        for (names.items, 0..) |path, i| {
            const kind: ?Kind = if (i < folders)
                .folder
            else if (data_files.kindOf(path)) |known|
                std.meta.stringToEnum(Kind, @tagName(known))
            else if (ed.doc.dataSetFor(path) != null)
                .data
            else
                null;
            const in_other = if (other) |o| std.mem.eql(u8, path, o) or below(path, o) else false;
            if (kind == null or in_other) {
                gpa.free(path);
                continue;
            }
            const asset = switch (kind.?) {
                .image, .sound, .font, .model => true,
                .folder, .scene, .data => false,
            };
            out.append(gpa, .{ .root = if (source_is_assets and asset) .assets else root, .path = path, .kind = kind.? }) catch gpa.free(path);
        }
    }
    std.mem.sort(Entry, out.items, source_is_assets, struct {
        fn before(merged: bool, x: Entry, y: Entry) bool {
            if (!merged and x.root != y.root) return x.root == .source;
            const n = @min(x.path.len, y.path.len);
            for (x.path[0..n], y.path[0..n]) |p, q| {
                if (p == q) continue;
                if (p == '/' or q == '/') return p == '/';
                return p < q;
            }
            return x.path.len < y.path.len;
        }
    }.before);
}

fn freeEntries(gpa: std.mem.Allocator, entries: *std.ArrayList(Entry)) void {
    for (entries.items) |en| gpa.free(en.path);
    entries.deinit(gpa);
}

fn adopt(a: *Assets, ed: *Editor, entries: std.ArrayList(Entry)) void {
    const picked: ?Ref = if (a.selected) |i| (if (i < a.entries.items.len) Ref.of(a.entries.items[i].root, a.entries.items[i].path) else null) else null;
    freeEntries(ed.gpa, &a.entries);
    a.entries = entries;
    a.source_is_assets = ed.doc.oneFolder();
    a.view.clearRetainingCapacity();
    a.thumbs.clear();
    a.selected = if (picked) |*p| a.find(p.root, p.path()) else null;
}

/// The index in `entries` of the file or folder `path` of `root`, or null when the panel does not list it.
pub fn find(a: *const Assets, root: Root, path: []const u8) ?usize {
    for (a.entries.items, 0..) |en, i| {
        if (en.root == root and std.mem.eql(u8, en.path, path)) return i;
    }
    return null;
}

/// The paths of the listed files of one sort, each relative to its folder, and a material's to the render graph's
/// folder, as the renderer reads it. Valid until the next call and the next `scan` or `sync`.
pub fn collect(a: *Assets, ed: *Editor, want: Want) []const []const u8 {
    a.view.clearRetainingCapacity();
    const folder = if (ed.gx.graphHost()) |h| h.materialFolder() else "";
    for (a.entries.items) |en| {
        const fits = switch (want) {
            .scenes => en.kind == .scene and en.root == .source,
            .folders => en.kind == .folder and en.root == .source,
            .images => en.kind == .image and en.root == .assets,
            .sounds => en.kind == .sound and en.root == .assets,
            .fonts => en.kind == .font and en.root == .assets,
            .asset_files => en.kind != .folder and en.root == .assets,
            .materials => en.kind == .data and std.mem.endsWith(u8, en.path, data_files.material) and below(en.path, folder),
            .data => en.kind != .folder and owned: {
                const set = ed.doc.dataSetFor(en.path) orelse break :owned false;
                break :owned a.source_is_assets or ed.doc.dataSets()[set].root == en.root;
            },
        };
        if (!fits) continue;
        const shown = if (want == .materials and folder.len > 0) en.path[folder.len + 1 ..] else en.path;
        a.view.append(ed.gpa, shown) catch break;
    }
    return a.view.items;
}

/// `dt` is the frame time in seconds. Rescans at once when `Doc.files_written` has changed since the last call.
/// Otherwise it lists the folders every 2 s of `dt` and replaces the list only when the names changed.
pub fn sync(a: *Assets, o: struct { ed: *Editor, dt: f64 }) void {
    const ed = o.ed;
    for (ed.doc.path_changes.items) |change| {
        ed.anim_editor.pathChanged(change);
        ed.skel2d_editor.pathChanged(change);
        ed.sheet_editor.pathChanged(change);
        if (comptime profile.has3d) ed.bonemap_editor.pathChanged(change);
        var buf: [1024]u8 = undefined;
        if (change.move.apply(&buf, std.mem.sliceTo(&a.open_style, 0))) |now| {
            const n = if (change.gone) 0 else @min(now.len, a.open_style.len - 1);
            @memcpy(a.open_style[0..n], now[0..n]);
            a.open_style[n] = 0;
        }
        if (change.root != .source and !a.source_is_assets) continue;
        var i: usize = 0;
        while (i < ed.recent.n) {
            const now = change.move.apply(&buf, ed.recent.at(i)) orelse {
                i += 1;
                continue;
            };
            if (change.gone) ed.recent.remove(i) else {
                ed.recent.set(i, now);
                i += 1;
            }
        }
        if (ed.recent_path[0] != 0) ed.recent.save(&ed.recent_path);
    }
    ed.doc.path_changes.clearRetainingCapacity();
    if (ed.doc.files_written != a.seen_writes) {
        a.seen_writes = ed.doc.files_written;
        a.scan(ed);
        return;
    }
    if (!a.poll.due(o.dt)) return;
    if (ed.doc.world().resource(tilemap2d.TileSets)) |ts| _ = ts.reloadChanged();
    var entries: std.ArrayList(Entry) = .empty;
    listed(ed, &entries);
    if (!a.poll.changed(signatureOf(entries.items))) return freeEntries(ed.gpa, &entries);
    a.adopt(ed, entries);
}

fn signatureOf(entries: []const Entry) u64 {
    var h = std.hash.Wyhash.init(0);
    for (entries) |en| {
        h.update(&[2]u8{ @backingInt(en.root), @backingInt(en.kind) });
        h.update(en.path);
        h.update("\n");
    }
    return h.final();
}

fn picture(a: *Assets, o: struct { ed: *Editor, shown: Shown, dl: *c.ImDrawList, at: ig.ImVec2, side: f32 }) bool {
    const ed = o.ed;
    switch (o.shown) {
        .none => return false,
        .tag => |text| {
            var tb: [8]u8 = undefined;
            c.ImDrawList_AddText(o.dl, ig.v2(o.at.x, o.at.y + (o.side - c.igGetFontSize()) * 0.5), c.igColorConvertFloat4ToU32(dim), ig.labelf(&tb, "{s}", .{text}).ptr);
            return false;
        },
        .image => |path| {
            const tex = ed.run_assets.texture(path);
            if (tex.w < 1 or tex.h < 1) return false;
            if (tex.view.id == 0) return true;
            const k = o.side / @max(tex.w, tex.h);
            const lo = ig.v2(o.at.x + (o.side - tex.w * k) * 0.5, o.at.y + (o.side - tex.h * k) * 0.5);
            c.ImDrawList_AddImage(o.dl, ig.imageRef(tex.view), lo, ig.v2(lo.x + tex.w * k, lo.y + tex.h * k));
            return true;
        },
        .scene => |path| {
            const pic = a.thumbs.of(.{ .gpa = ed.gpa, .host = ed.opts.boundHost(), .assets = ed.run_assets, .path = path });
            pic.draw(.{ .assets = ed.run_assets, .dl = o.dl, .at = o.at, .side = o.side });
            return pic.quads.len > 0;
        },
    }
}

fn row(a: *Assets, o: struct { ed: *Editor, id: []const u8, label: []const u8, selected: bool, shown: Shown, flags: c.ImGuiSelectableFlags = 0 }) Drawn {
    const ed = o.ed;
    const pos = c.igGetCursorScreenPos();
    var ib: [600]u8 = undefined;
    const hit = c.igSelectableEx(ig.labelf(&ib, "##{s}", .{o.id}).ptr, o.selected, o.flags, ig.v2(0, row_h));
    if (!c.igIsItemVisible()) return .{ .hit = hit, .pictured = false };
    const dl = c.igGetWindowDrawList();
    const pictured = a.picture(.{ .ed = ed, .shown = o.shown, .dl = dl, .at = ig.v2(pos.x + 1, pos.y + 1), .side = row_h - 2 });
    var lb: [600]u8 = undefined;
    const text_x = pos.x + if (o.shown == .none) 4 else row_h + 6;
    c.ImDrawList_AddText(dl, ig.v2(text_x, pos.y + (row_h - c.igGetFontSize()) * 0.5), c.igGetColorU32(c.ImGuiCol_Text), ig.labelf(&lb, "{s}", .{o.label}).ptr);
    if (pictured and c.igIsItemHovered(0) and c.igBeginTooltip()) {
        const at = c.igGetCursorScreenPos();
        c.igDummy(ig.v2(preview_side, preview_side));
        _ = a.picture(.{ .ed = ed, .shown = o.shown, .dl = c.igGetWindowDrawList(), .at = at, .side = preview_side });
        ig.textColoredf(dim, "{s}", .{o.id});
        c.igEndTooltip();
    }
    return .{ .hit = hit, .pictured = pictured };
}

/// Whether `Doc.checkNoCycle` refuses the scene file `path` for the active tab. The answer is kept
/// until the file asked about, the tab or the loaded scene changes.
fn makesCycle(a: *Assets, ed: *Editor, path: []const u8) bool {
    const asked = std.hash.Wyhash.hash(ed.doc.reloads, path) ^ std.hash.Wyhash.hash(1, ed.doc.activePath());
    if (a.cycle_asked != asked) {
        a.cycle = if (ed.doc.checkNoCycle(.{ .path = path, .quiet = true })) false else |_| true;
        a.cycle_asked = asked;
    }
    return a.cycle;
}

fn menuItem(a: *Assets, o: struct { label: [:0]const u8, enabled: bool = true }) bool {
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    const hit = c.igMenuItemEx(o.label.ptr, null, false, o.enabled);
    a.marks.mark("menu:{s}", .{o.label});
    return hit;
}

fn menu(a: *Assets, o: struct { ed: *Editor, root: Root, path: []const u8, kind: ?Kind }) void {
    const ed = o.ed;
    if (!c.igBeginPopupContextItemEx(null, c.ImGuiPopupFlags_MouseButtonRight)) return;
    defer c.igEndPopup();
    const editable = ed.doc.editable();
    const ref = Ref.of(o.root, o.path) orelse return;
    if (o.kind == .scene and o.root == .source) {
        if (a.menuItem(.{ .label = "Open", .enabled = editable })) ed.tabs.request(ed, o.path);
        const cyclic = a.makesCycle(ed, o.path);
        if (a.menuItem(.{ .label = "Add to scene", .enabled = editable and !cyclic })) ed.addPrefab(o.path, null);
        if (cyclic and c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            c.igSetTooltip(makes_cycle);
            a.marks.mark("menu:Add to scene:why", .{});
        }
        c.igSeparator();
    }
    if (o.kind == .model and o.root == .assets) {
        const flat = !(profile.has3d and ed.is3d);
        if (a.menuItem(.{ .label = "Add to scene", .enabled = editable and !flat })) ed.addModel(o.path);
        if (flat and c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip(no_model_in_2d);
        c.igSeparator();
    }
    if (o.kind) |kind| {
        if (a.menuItem(.{ .label = "Rename", .enabled = editable })) a.beginRename(ref);
        if (a.menuItem(.{ .label = "Delete", .enabled = editable })) a.askDelete(ed, ref, kind == .folder);
    }
    const parent = if (o.kind == null or o.kind == .folder) o.path else std.Io.Dir.path.dirname(o.path) orelse "";
    if (a.menuItem(.{ .label = "New folder" })) a.todo = .{ .new_folder = Ref.of(o.root, parent) orelse return };
    if (a.menuItem(.{ .label = "Reveal in file manager" })) a.todo = .{ .reveal = ref };
}

fn beginRename(a: *Assets, ref: Ref) void {
    var rn: Renaming = .{ .ref = ref };
    const name = std.Io.Dir.path.basename(ref.path());
    const n = @min(name.len, rn.text.len - 1);
    @memcpy(rn.text[0..n], name[0..n]);
    a.renaming = rn;
}

fn askDelete(a: *Assets, ed: *Editor, ref: Ref, folder: bool) void {
    var asked: Asked = .{ .ref = ref, .folder = folder };
    var arena: std.heap.ArenaAllocator = .init(ed.gpa);
    defer arena.deinit();
    var users: std.ArrayList([]const u8) = .empty;
    ed.report("delete", ed.doc.assetUsers(.{ .a = arena.allocator(), .path = ref.path(), .folder = folder, .out = &users }));
    var w = std.Io.Writer.fixed(&asked.users);
    for (users.items, 0..) |user, i| {
        w.print("{s}{s}", .{ if (i == 0) "" else ", ", user }) catch {
            const cut = "...";
            @memcpy(asked.users[asked.users.len - cut.len ..], cut);
            w.end = asked.users.len;
            break;
        };
    }
    asked.users_len = w.buffered().len;
    a.delete_asked = asked;
}

fn deleteDialog(a: *Assets) void {
    const title = "Delete file";
    const asked = &(a.delete_asked orelse return);
    if (asked.opening) {
        _ = c.igOpenPopup(title, 0);
        asked.opening = false;
    }
    if (!c.igBeginPopupModal(title, null, c.ImGuiWindowFlags_AlwaysAutoResize)) {
        a.delete_asked = null;
        return;
    }
    defer c.igEndPopup();
    ig.textf("Delete {s}?", .{asked.ref.path()});
    ig.textColoredf(dim, "{s}", .{if (asked.folder) "Only an empty folder is deleted, and undo does not bring it back." else "Undo brings the file back."});
    if (asked.users_len > 0) {
        ig.textColoredf(warn_col, "These files still name it:", .{});
        c.igPushTextWrapPos(c.igGetFontSize() * 30);
        ig.textf("{s}", .{asked.users[0..asked.users_len]});
        c.igPopTextWrapPos();
    }
    const yes = a.marks.button("delete_yes", .{}, "Delete");
    c.igSameLine();
    const no = a.marks.button("delete_no", .{}, "Cancel") or c.igIsKeyPressed(c.ImGuiKey_Escape);
    if (!yes and !no) return;
    if (yes) a.todo = .{ .delete = asked.ref };
    a.delete_asked = null;
    c.igCloseCurrentPopup();
}

fn renameField(a: *Assets, en: Entry) void {
    const rn = &a.renaming.?;
    c.igSetNextItemWidth(-std.math.floatMin(f32));
    if (rn.focus) c.igSetKeyboardFocusHere();
    const done = c.igInputText("##rename", &rn.text, rn.text.len, c.ImGuiInputTextFlags_EnterReturnsTrue | c.ImGuiInputTextFlags_AutoSelectAll);
    a.marks.mark("rename", .{});
    const left = !rn.focus and (c.igIsItemDeactivated() or c.igIsKeyPressed(c.ImGuiKey_Escape));
    rn.focus = false;
    if (!done and !left) return;
    defer a.renaming = null;
    if (!done) return;
    const typed = std.mem.sliceTo(&rn.text, 0);
    var tb: [512]u8 = undefined;
    const to = if (std.Io.Dir.path.dirname(en.path)) |dir| std.mem.print(&tb, "{s}/{s}", .{ dir, typed }) catch return else typed;
    if (std.mem.eql(u8, to, en.path)) return;
    a.todo = .{ .move = .{ .from = rn.ref, .to = Ref.of(en.root, to) orelse return } };
}

fn dragSource(en: Entry) void {
    if (!c.igBeginDragDropSource(0)) return;
    defer c.igEndDragDropSource();
    var pb: [514]u8 = @splat(0);
    if (en.path.len + 2 > pb.len) return;
    const instanced = en.kind == .scene and en.root == .source;
    const sprite = en.kind == .image and en.root == .assets;
    const model = en.kind == .model and en.root == .assets;
    if (instanced or sprite or model) {
        @memcpy(pb[0..en.path.len], en.path);
        _ = c.igSetDragDropPayload(if (instanced) "PREFAB" else if (sprite) "IMAGE" else "MODEL", &pb, en.path.len + 1, 0);
    } else {
        pb[0] = @backingInt(en.root);
        @memcpy(pb[1..][0..en.path.len], en.path);
        _ = c.igSetDragDropPayload("ASSET", &pb, en.path.len + 2, 0);
    }
    ig.textf("{s}", .{en.path});
}

fn folderTarget(a: *Assets, root: Root, dir: []const u8) void {
    if (!c.igBeginDragDropTarget()) return;
    defer c.igEndDragDropTarget();
    var from: ?Ref = null;
    if (root == .source or a.source_is_assets) if (c.igAcceptDragDropPayload("PREFAB", 0)) |pl| {
        from = Ref.of(.source, ig.payloadPath(pl));
    };
    if (root == .assets or a.source_is_assets) inline for (.{ "IMAGE", "MODEL" }) |kind| {
        if (c.igAcceptDragDropPayload(kind, 0)) |pl| from = Ref.of(.assets, ig.payloadPath(pl));
    };
    if (c.igAcceptDragDropPayload("ASSET", 0)) |pl| {
        const bytes: [*]const u8 = @ptrCast(pl.*.Data.?);
        const dragged: Root = @fromBackingInt(@intCast(bytes[0]));
        if (dragged == root or a.source_is_assets) from = Ref.of(dragged, std.mem.sliceTo(bytes[1..@intCast(pl.*.DataSize)], 0));
    }
    const moved = from orelse return;
    var tb: [512]u8 = undefined;
    const name = std.Io.Dir.path.basename(moved.path());
    const to = if (dir.len == 0) name else std.mem.print(&tb, "{s}/{s}", .{ dir, name }) catch return;
    if (std.mem.eql(u8, to, moved.path())) return;
    a.todo = .{ .move = .{ .from = moved, .to = Ref.of(moved.root, to) orelse return } };
}

fn fileRow(a: *Assets, ed: *Editor, i: usize) void {
    const en = a.entries.items[i];
    if (a.renaming) |*rn| if (rn.ref.is(en)) return a.renameField(en);
    const source_scene = en.kind == .scene and en.root == .source;
    var is_open = false;
    if (source_scene) for (0..ed.doc.tabCount()) |t| {
        is_open = is_open or std.mem.eql(u8, ed.doc.tabPath(t), en.path);
    };
    const style = if (en.kind == .data) (if (ed.doc.dataSetFor(en.path)) |set| ed.doc.dataSets()[set].edit and (a.source_is_assets or ed.doc.dataSets()[set].root == en.root) else false) else false;
    var lb: [300]u8 = undefined;
    const label = ig.labelf(&lb, "{s}{s}{s}", .{ std.Io.Dir.path.basename(en.path), if (is_open) "   (open)" else "", if (style and ed.doc.isDataDirty(en.path)) "*" else "" });
    const shown: Shown = switch (en.kind) {
        .scene => if (source_scene) .{ .scene = en.path } else .{ .tag = "" },
        .image => if (en.root == .assets) .{ .image = en.path } else .{ .tag = "" },
        else => .{ .tag = en.kind.tag() },
    };
    const drawn = a.row(.{ .ed = ed, .id = en.path, .label = label, .selected = a.selected == i, .shown = shown, .flags = c.ImGuiSelectableFlags_AllowDoubleClick });
    a.marks.mark("row:{s}", .{en.path});
    if (drawn.pictured) a.marks.mark("thumb:{s}", .{en.path});
    if (drawn.hit or c.igIsItemClickedEx(c.ImGuiMouseButton_Right)) a.selected = i;
    if (drawn.hit and c.igIsMouseDoubleClicked(0)) {
        if (source_scene and ed.doc.editable()) ed.tabs.request(ed, en.path);
        if (style) {
            const n = @min(en.path.len, a.open_style.len - 1);
            @memcpy(a.open_style[0..n], en.path[0..n]);
            a.open_style[n] = 0;
        }
    }
    const sheet = en.kind == .data and std.mem.endsWith(u8, en.path, data_files.anim2d) and ed.doc.sheet_set != null and (a.source_is_assets or ed.doc.dataSets()[ed.doc.sheet_set.?].root == en.root);
    if (sheet and drawn.hit and c.igIsMouseDoubleClicked(0)) ed.sheet_editor.open(ed, en.path);
    if (style and c.igIsItemHovered(0)) c.igSetTooltip("Double click to edit this style");
    if (sheet and c.igIsItemHovered(0)) c.igSetTooltip("Double click to edit this sheet in the Sprite Sheet panel");
    dragSource(en);
    a.menu(.{ .ed = ed, .root = en.root, .path = en.path, .kind = en.kind });
}

fn drawBelow(a: *Assets, o: struct { ed: *Editor, root: Root, dir: []const u8, at: usize, open: bool }) usize {
    const ed = o.ed;
    var i = o.at;
    while (i < a.entries.items.len) {
        const en = a.entries.items[i];
        if ((!a.source_is_assets and en.root != o.root) or !below(en.path, o.dir)) break;
        if (en.kind != .folder) {
            if (o.open) a.fileRow(ed, i);
            i += 1;
            continue;
        }
        var open = false;
        const renamed = if (a.renaming) |*rn| rn.ref.is(en) else false;
        if (o.open and renamed) a.renameField(en);
        if (o.open and !renamed) {
            var lb: [300]u8 = undefined;
            const flags = c.ImGuiTreeNodeFlags_DefaultOpen | c.ImGuiTreeNodeFlags_SpanAvailWidth | c.ImGuiTreeNodeFlags_OpenOnArrow | if (a.selected == i) c.ImGuiTreeNodeFlags_Selected else 0;
            open = c.igTreeNodeEx(ig.labelf(&lb, "{s}", .{std.Io.Dir.path.basename(en.path)}).ptr, flags);
            a.marks.mark("folder:{s}", .{en.path});
            if (c.igIsItemClickedEx(c.ImGuiMouseButton_Left) or c.igIsItemClickedEx(c.ImGuiMouseButton_Right)) a.selected = i;
            dragSource(en);
            a.folderTarget(en.root, en.path);
            a.menu(.{ .ed = ed, .root = en.root, .path = en.path, .kind = .folder });
        }
        i = a.drawBelow(.{ .ed = ed, .root = o.root, .dir = en.path, .at = i + 1, .open = open });
        if (open) c.igTreePop();
    }
    return i;
}

/// Makes a folder below the folder `dir` of `root` (empty for the top), named `new_folder` or the
/// first `new_folder_<n>` that is free, lists it and starts its rename in the panel. No undo step.
pub fn newFolder(a: *Assets, o: struct { ed: *Editor, root: Root, dir: []const u8 }) void {
    const ed = o.ed;
    var rel_buf: [512]u8 = undefined;
    var full_buf: [1024]u8 = undefined;
    var n: u32 = 1;
    const rel = while (n < 1000) : (n += 1) {
        var w = std.Io.Writer.fixed(&rel_buf);
        w.print("{s}{s}new_folder", .{ o.dir, if (o.dir.len > 0) "/" else "" }) catch return;
        if (n > 1) w.print("_{d}", .{n}) catch return;
        const full = fileio.pathIn(&full_buf, ed.doc.rootDir(o.root), w.buffered()) orelse return;
        if (!fileio.dirExists(full) and !fileio.exists(full)) break w.buffered();
    } else return;
    const full = fileio.pathIn(&full_buf, ed.doc.rootDir(o.root), rel) orelse return;
    fileio.makeParentDirs(full);
    fileio.makeDir(full);
    if (!fileio.dirExists(full)) return ed.console.err("cannot create the folder {s}", .{full});
    ed.doc.noteWritten();
    a.seen_writes = ed.doc.files_written;
    a.scan(ed);
    a.selected = a.find(o.root, rel);
    a.beginRename(Ref.of(o.root, rel) orelse return);
}

fn run(a: *Assets, ed: *Editor) void {
    var todo = a.todo orelse return;
    a.todo = null;
    const result: doc_mod.Error!void = switch (todo) {
        .move => |*mv| ed.doc.moveAsset(.{ .root = mv.from.root, .from = mv.from.path(), .to = mv.to.path() }),
        .delete => |*ref| ed.doc.deleteAsset(.{ .root = ref.root, .path = ref.path() }),
        .new_folder => |*dir| return a.newFolder(.{ .ed = ed, .root = dir.root, .dir = dir.path() }),
        .reveal => |*ref| {
            var buf: [1024]u8 = undefined;
            const dir = ed.doc.rootDir(ref.root);
            const full: []const u8 = if (ref.len == 0) dir else fileio.pathIn(&buf, dir, ref.path()) orelse return;
            if (!fileio.reveal(full)) ed.console.err("cannot show {s} in the file manager", .{full});
            return;
        },
    };
    result catch |err| if (err != error.BadPath) ed.report("assets", err);
}

pub fn draw(a: *Assets, ed: *Editor) void {
    a.marks.begin();
    if (ed.assets_focus_frames_left > 0) {
        ed.assets_focus_frames_left -= 1;
        c.igSetNextWindowFocus();
    }
    if (!ed.beginPanel(.{ .panel = .assets })) return;
    defer c.igEnd();
    if (a.marks.button("refresh", .{}, "Refresh")) a.scan(ed);
    c.igSameLine();
    const sel: ?Entry = if (a.selected) |i| (if (i < a.entries.items.len) a.entries.items[i] else null) else null;
    const sel_scene: ?[]const u8 = if (sel) |en| (if (en.kind == .scene and en.root == .source) en.path else null) else null;
    const sel_model: ?[]const u8 = if (sel) |en| (if (en.kind == .model and en.root == .assets) en.path else null) else null;
    const cyclic = if (sel_scene) |file| a.makesCycle(ed, file) else false;
    const can_stamp = sel_scene != null and !cyclic and ed.doc.editable();
    const flat = sel_model != null and !(profile.has3d and ed.is3d);
    const can_add = can_stamp or (sel_model != null and !flat and ed.doc.editable());
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!can_add) c.igBeginDisabled(true);
    if (a.marks.button("add_to_scene", .{}, "Add to scene")) {
        if (sel_model) |file| ed.addModel(file) else ed.addPrefab(sel_scene.?, null);
    }
    if (!can_add) c.igEndDisabled();
    if ((flat or cyclic) and c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
        c.igSetTooltip(if (flat) no_model_in_2d else makes_cycle);
        a.marks.mark("add_to_scene:why", .{});
    }
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!can_stamp) c.igBeginDisabled(true);
    if (c.igButton("Stamp")) ed.stamp.pick(.{ .ed = ed, .file = sel_scene.? });
    if (c.igIsItemHovered(0)) {
        var tb: [200]u8 = undefined;
        c.igSetTooltip(ig.labelf(&tb, "Paint this scene onto the grid of the Scene view: click or drag across cells. Hold {s} to erase.", .{keys.Modifier.erase.name()}).ptr);
    }
    if (!can_stamp) c.igEndDisabled();
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (sel_scene == null or !ed.doc.editable()) c.igBeginDisabled(true);
    if (c.igButton("Open")) ed.tabs.request(ed, sel_scene.?);
    if (sel_scene == null or !ed.doc.editable()) c.igEndDisabled();
    c.igSameLine();
    ig.textColoredf(dim, "drag a scene or an image into the Scene view, or a row onto a folder; right click a row for its file commands", .{});
    c.igSeparator();

    if (c.igBeginChild("##files", ig.v2(0, 0), 0, 0)) {
        const dirs = [2][]const u8{ ed.opts.source_dir, ed.run_assets.files.root() };
        for (dirs, [2]Root{ .source, .assets }, 0..) |dir, root, r| {
            if (dir.len == 0 or (r == 1 and a.source_is_assets)) continue;
            var lb: [300]u8 = undefined;
            const open = c.igTreeNodeEx(ig.labelf(&lb, "{s}##{s}", .{ std.Io.Dir.path.basename(dir), @tagName(root) }).ptr, c.ImGuiTreeNodeFlags_DefaultOpen | c.ImGuiTreeNodeFlags_SpanAvailWidth);
            a.marks.mark("root:{s}", .{@tagName(root)});
            if (c.igIsItemHovered(0)) {
                var tb: [1100]u8 = undefined;
                c.igSetTooltip(ig.labelf(&tb, "{s}", .{dir}).ptr);
            }
            a.folderTarget(root, "");
            a.menu(.{ .ed = ed, .root = root, .path = "", .kind = null });
            const first = for (a.entries.items, 0..) |en, i| {
                if (en.root == root or a.source_is_assets) break i;
            } else a.entries.items.len;
            _ = a.drawBelow(.{ .ed = ed, .root = root, .dir = "", .at = first, .open = open });
            if (open) c.igTreePop();
        }
    }
    c.igEndChild();
    a.deleteDialog();
    a.run(ed);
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

/// The picker of an asset field of the Inspector: the files of `kind` that fit `hint`, with a picture
/// per image and per scene, and a `(none)` row that gives the empty path. Returns the path clicked this frame.
pub fn pick(a: *Assets, ed: *Editor, kind: scene.AssetKind, hint: *const scene.Hint, current: []const u8) ?[]const u8 {
    const list = a.collect(ed, switch (kind) {
        .texture, .panorama => .images,
        .data => .data,
        .sound => .sounds,
        .font => .fonts,
        .other, .model => .asset_files,
        .scene => .scenes,
        .material => .materials,
    });
    return a.listPicker(.{ .ed = ed, .list = list, .first = if (kind == .model) builtin_meshes else &.{}, .hint = hint, .current = current, .pictures = switch (kind) {
        .texture => .image,
        .scene => .scene,
        .sound, .font, .data, .other, .panorama, .material, .model => .none,
    }, .none = true, .marks = &ed.inspector.marks });
}

/// Returns the entry of `first` or `list` clicked this frame, the empty path for the `(none)` row that `none`
/// adds, or null. `first` names things that are not files, listed before the files whatever the folder and the
/// extensions of `hint`. With `open_dialog` the folder and filter are the Open scene dialog's own instead of
/// the asset pickers'. `marks`, when set, records where each row was drawn, for tests: `filter`,
/// `none` and `file:<path>`.
pub fn listPicker(a: *Assets, o: struct {
    ed: *Editor,
    list: []const []const u8,
    first: []const []const u8 = &.{},
    hint: *const scene.Hint,
    current: []const u8,
    pictures: enum { none, image, scene } = .none,
    none: bool = false,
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
        if (o.none) {
            const blank: Shown = if (o.pictures == .none) .none else .{ .tag = "" };
            if (a.row(.{ .ed = o.ed, .id = "(none)", .label = "(none)", .selected = current.len == 0, .shown = blank }).hit) chosen = "";
            if (o.marks) |mk| mk.mark("none", .{});
        }
        var shown: usize = 0;
        for (o.first) |p| {
            if (filter.len > 0 and ig.indexOfIgnoreCase(p, filter) == null) continue;
            shown += 1;
            if (a.row(.{ .ed = o.ed, .id = p, .label = p, .selected = std.mem.eql(u8, p, current), .shown = .none }).hit) chosen = p;
            if (o.marks) |mk| mk.mark("file:{s}", .{p});
        }
        for (list) |p| {
            if (!hint.extFits(p)) continue;
            if (want_folder.len > 0 and !std.mem.startsWith(u8, p, want_folder)) continue;
            if (filter.len > 0 and ig.indexOfIgnoreCase(p, filter) == null) continue;
            shown += 1;
            const drawn = a.row(.{ .ed = o.ed, .id = p, .label = p, .selected = std.mem.eql(u8, p, current), .shown = switch (o.pictures) {
                .none => .none,
                .image => .{ .image = p },
                .scene => .{ .scene = p },
            } });
            if (o.marks) |mk| mk.mark("file:{s}", .{p});
            if (drawn.pictured) if (o.marks) |mk| mk.mark("thumb:{s}", .{p});
            if (drawn.hit) chosen = p;
        }
        if (shown == 0) ig.textColoredf(dim, "no file matches", .{});
    }
    c.igEndChild();
    return chosen;
}
