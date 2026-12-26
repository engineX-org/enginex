//! The Hierarchy, Assets, Console and Profiler panels.
const ecs = @import("../ecs/ecs.zig");
const ig = @import("ig.zig");
const profiler = @import("../profiler.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const inspector = @import("inspector.zig");
const profile = @import("../profile.zig");
const state = @import("state.zig");
const tabs = @import("tabs.zig");
const transform = @import("../transform.zig");
const viewport = @import("viewport.zig");

const Entity = ecs.Entity;
const Editor = state.Editor;

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const prefab_col = ig.v4(0.5, 0.75, 1.0, 1.0);
const none: usize = std.math.maxInt(usize);

// ---------------------------------------------------------------------------- hierarchy

/// Where the last frame drew the Hierarchy's buttons and rows, as points inside them, for tests that
/// click and drag them. Zero when not drawn.
pub const Ui = struct {
    add_entity: c.ImVec2 = .{ .x = 0, .y = 0 },
    duplicate: c.ImVec2 = .{ .x = 0, .y = 0 },
    delete: c.ImVec2 = .{ .x = 0, .y = 0 },
    rows: [96]Row = undefined,
    rows_len: usize = 0,

    pub const Row = struct { sid: u32, at: c.ImVec2 };

    /// The point of the row of entity `sid`, or null when it is not drawn.
    pub fn rowOf(u: @This(), sid: u32) ?c.ImVec2 {
        for (u.rows[0..u.rows_len]) |r| if (r.sid == sid) return r.at;
        return null;
    }
};

fn centreOf() c.ImVec2 {
    const lo = c.igGetItemRectMin();
    const hi = c.igGetItemRectMax();
    return .{ .x = 0.5 * (lo.x + hi.x), .y = 0.5 * (lo.y + hi.y) };
}

pub fn hierarchy(ed: *Editor) void {
    ed.hierarchy.add_entity = .{ .x = 0, .y = 0 };
    ed.hierarchy.duplicate = .{ .x = 0, .y = 0 };
    ed.hierarchy.delete = .{ .x = 0, .y = 0 };
    ed.hierarchy.rows_len = 0;
    if (!c.igBegin("Hierarchy", null, 0)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    const doc = &ed.doc;
    const editable = doc.editable();
    const reloads = doc.reloads;

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    const add_pressed = c.igButton("+ Entity");
    ed.hierarchy.add_entity = centreOf();
    if (add_pressed) {
        if (doc.createEntity("Entity")) |sid| {
            ed.scroll_hierarchy_to = sid;
            ed.renaming = sid;
            @memcpy(ed.rename_buf[0.."Entity".len], "Entity");
            ed.rename_buf["Entity".len] = 0;
        } else |err| ed.report("create entity", err);
    }
    c.igSameLine();
    const has_sel = doc.selected != null;
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!has_sel) c.igBeginDisabled(true);
    const dup_pressed = c.igButton("Duplicate");
    ed.hierarchy.duplicate = centreOf();
    if (dup_pressed) {
        if (doc.selected) |s| {
            if (doc.duplicateEntity(s)) |n| ed.scroll_hierarchy_to = n else |err| ed.report("duplicate", err);
        }
    }
    c.igSameLine();
    const del_pressed = c.igButton("Delete");
    ed.hierarchy.delete = centreOf();
    if (del_pressed) {
        if (doc.selected) |s| ed.report("delete", doc.deleteEntity(s));
    }
    if (!has_sel) c.igEndDisabled();
    if (!editable) c.igEndDisabled();
    // A button rebuilt the game's world: the listed entities are the old world's.
    if (doc.reloads != reloads) return;

    c.igSetNextItemWidth(-std.math.floatMin(f32));
    _ = c.igInputTextWithHint("##filter", "filter by name or id", &ed.filter_buf, ed.filter_buf.len, 0);
    c.igSeparator();

    if (c.igBeginChild("##tree", ig.v2(0, 0), 0, 0)) {
        drawTree(ed);
        // Dropping an entity on the empty space below the rows takes it out of its parent.
        const rest = c.igGetContentRegionAvail();
        if (rest.y > 4) {
            _ = c.igInvisibleButton("##root_drop", ig.v2(@max(rest.x, 1), rest.y), 0);
            if (c.igBeginDragDropTarget()) {
                if (c.igAcceptDragDropPayload("ENTITY", 0)) |pl| {
                    const keep: transform.Keep = if (ig.io().*.KeyAlt) .local else .world;
                    if (editable) ed.report("unparent", doc.reparent(payloadSid(pl), null, keep));
                }
                c.igEndDragDropTarget();
            }
        }
    }
    c.igEndChild();

    // Dropping a prefab on the panel adds it at the centre of the scene view.
    if (c.igBeginDragDropTarget()) {
        if (c.igAcceptDragDropPayload("PREFAB", 0)) |pl| {
            const path = payloadPath(pl);
            if (editable) addPrefab(ed, path, null);
        }
        c.igEndDragDropTarget();
    }
}

pub fn payloadSid(pl: *const c.ImGuiPayload) u32 {
    const p: [*]const u8 = @ptrCast(pl.Data.?);
    return std.mem.readInt(u32, p[0..4], .little);
}

pub fn payloadPath(pl: *const c.ImGuiPayload) []const u8 {
    const p: [*]const u8 = @ptrCast(pl.Data.?);
    return std.mem.sliceTo(p[0..@intCast(pl.DataSize)], 0);
}

pub fn addPrefab(ed: *Editor, path: []const u8, at: ?@import("../math.zig").Vec2) void {
    // A 3D scene takes it where the Scene view's camera looks.
    const added = if (profile.has3d and ed.is3d)
        ed.doc.instantiatePrefab3(path, ed.cam3.pivot())
    else
        ed.doc.instantiatePrefab(path, at orelse ed.cam.center);
    if (added) |sid| {
        ed.scroll_hierarchy_to = sid;
        ed.console.info("added {s} as #{d}", .{ path, sid });
    } else |err| ed.report("add scene", err);
}

fn drawTree(ed: *Editor) void {
    const doc = &ed.doc;
    const items = ed.items.items;
    const n = items.len;
    if (n == 0) {
        ig.textColoredf(dim, "No entities with a scene id.", .{});
        return;
    }
    const gpa = ed.gpa;
    // Parent links: first child and next sibling per item, in id order.
    const first = gpa.alloc(usize, n) catch return;
    defer gpa.free(first);
    const next = gpa.alloc(usize, n) catch return;
    defer gpa.free(next);
    const parent = gpa.alloc(usize, n) catch return;
    defer gpa.free(parent);
    @memset(first, none);
    @memset(next, none);
    @memset(parent, none);
    var index: std.AutoHashMapUnmanaged(Entity.Bits, usize) = .empty;
    defer index.deinit(gpa);
    index.ensureTotalCapacity(gpa, @intCast(n)) catch return;
    for (items, 0..) |it, i| index.putAssumeCapacity(it.e.toBits(), i);
    var i = n;
    while (i > 0) {
        i -= 1;
        if (doc.parentOf(items[i].e)) |p| {
            if (index.get(p.toBits())) |pi| {
                parent[i] = pi;
                next[i] = first[pi];
                first[pi] = i;
            }
        }
    }

    // An edit in a row (a drop, a menu entry) may make the game build its world again: the listed
    // entities belong to the old one, so the rest of the tree waits for the next frame.
    const reloads = doc.reloads;
    const filter = std.mem.sliceTo(&ed.filter_buf, 0);
    if (filter.len > 0) {
        for (items, 0..) |it, k| {
            var lb: [128]u8 = undefined;
            const text = doc.labelOf(&lb, it.e);
            if (ig.indexOfIgnoreCase(text, filter) == null) continue;
            _ = row(.{ .ed = ed, .k = k, .leaf = true, .tree = false });
            if (doc.reloads != reloads) return;
        }
        return;
    }
    // Roots: no parent among the listed entities. A subtree is drawn recursively.
    var any_cycle_guard: u32 = 0;
    for (0..n) |k| {
        if (parent[k] != none) continue;
        drawNode(.{ .ed = ed, .k = k, .first = first, .next = next, .guard = &any_cycle_guard, .reloads = reloads });
        if (doc.reloads != reloads) return;
    }
}

pub fn beginRename(ed: *Editor, e: Entity, sid: u32) void {
    ed.renaming = sid;
    const nm = if (ed.doc.world().get(scene.Name, e)) |nn| nn.str else "";
    const l = @min(nm.len, ed.rename_buf.len - 1);
    @memcpy(ed.rename_buf[0..l], nm[0..l]);
    ed.rename_buf[l] = 0;
}

fn drawNode(o: struct { ed: *Editor, k: usize, first: []const usize, next: []const usize, guard: *u32, reloads: u32 }) void {
    o.guard.* += 1;
    if (o.guard.* > 100_000) return;
    const has_kids = o.first[o.k] != none;
    const open = row(.{ .ed = o.ed, .k = o.k, .leaf = !has_kids, .tree = true });
    if (open and has_kids and o.ed.doc.reloads == o.reloads) {
        var ch = o.first[o.k];
        while (ch != none and o.ed.doc.reloads == o.reloads) : (ch = o.next[ch]) drawNode(.{ .ed = o.ed, .k = ch, .first = o.first, .next = o.next, .guard = o.guard, .reloads = o.reloads });
    }
    if (open and has_kids) c.igTreePop();
}

/// One row. Returns whether a tree node is open (and needs `igTreePop` after its children, which the
/// caller does for nodes with children).
fn row(o: struct { ed: *Editor, k: usize, leaf: bool, tree: bool }) bool {
    const doc = &o.ed.doc;
    const it = o.ed.items.items[o.k];
    const w = doc.world();
    var lb: [160]u8 = undefined;
    const text = doc.labelOf(&lb, it.e);
    var flags: c.ImGuiTreeNodeFlags = c.ImGuiTreeNodeFlags_OpenOnArrow | c.ImGuiTreeNodeFlags_SpanFullWidth | c.ImGuiTreeNodeFlags_DefaultOpen;
    if (o.leaf) flags |= c.ImGuiTreeNodeFlags_Leaf | c.ImGuiTreeNodeFlags_NoTreePushOnOpen;
    const selected = doc.selected == it.sid;
    if (selected) flags |= c.ImGuiTreeNodeFlags_Selected;
    c.igPushIDInt(@intCast(it.sid));
    defer c.igPopID();

    if (o.ed.renaming == it.sid) {
        c.igSetNextItemWidth(-std.math.floatMin(f32));
        if (c.igIsWindowAppearing() or true) c.igSetKeyboardFocusHere();
        const done = c.igInputText("##rename", &o.ed.rename_buf, o.ed.rename_buf.len, c.ImGuiInputTextFlags_EnterReturnsTrue | c.ImGuiInputTextFlags_AutoSelectAll);
        if (done or c.igIsItemDeactivated()) {
            if (done) o.ed.report("rename", doc.rename(it.sid, std.mem.sliceTo(&o.ed.rename_buf, 0)));
            o.ed.renaming = null;
        }
        return false;
    }

    const is_prefab = w.has(scene.PrefabLink, it.e);
    const is_node = w.has(scene.PrefabChild, it.e);
    var shown: [192]u8 = undefined;
    const label = ig.labelf(&shown, "{s}", .{text});
    if (o.ed.scroll_hierarchy_to == it.sid) {
        c.igSetScrollHereY(0.5);
        o.ed.scroll_hierarchy_to = null;
    }
    if (is_prefab or is_node) c.igPushStyleColorImVec4(c.ImGuiCol_Text, prefab_col);
    const open = c.igTreeNodeEx(label.ptr, flags);
    if (is_prefab or is_node) c.igPopStyleColor();
    const ui = &o.ed.hierarchy;
    if (ui.rows_len < ui.rows.len) {
        const lo = c.igGetItemRectMin();
        const hi = c.igGetItemRectMax();
        ui.rows[ui.rows_len] = .{ .sid = it.sid, .at = .{ .x = lo.x + 70, .y = 0.5 * (lo.y + hi.y) } };
        ui.rows_len += 1;
    }
    // The row is the tree node plus its tag; a right click on either opens the row menu.
    var menu_clicked = c.igIsItemClickedEx(c.ImGuiMouseButton_Right);
    _ = o.tree;
    // Drag an entity onto another to make it a child of it (it keeps its place in the world); hold
    // Alt (Option) to keep its local transform instead, so it moves with the new parent.
    if (doc.editable() and c.igBeginDragDropSource(0)) {
        var dragged: u32 = it.sid;
        _ = c.igSetDragDropPayload("ENTITY", &dragged, @sizeOf(u32), 0);
        c.igTextUnformatted(label.ptr);
        c.igEndDragDropSource();
    }
    if (c.igBeginDragDropTarget()) {
        if (c.igAcceptDragDropPayload("ENTITY", 0)) |pl| {
            const keep: transform.Keep = if (ig.io().*.KeyAlt) .local else .world;
            if (doc.editable()) o.ed.report("reparent", doc.reparent(payloadSid(pl), it.sid, keep));
        }
        c.igEndDragDropTarget();
    }
    // A click selects and brings the entity to the middle of the Scene view; a double click (or F)
    // also zooms to fit it. Rename is F2 or the context menu.
    if (c.igIsItemClicked() and !c.igIsItemToggledOpen()) {
        doc.select(it.sid);
        viewport.focusEntity(.{ .ed = o.ed, .sid = it.sid, .fit = c.igIsMouseDoubleClicked(0) });
    }
    if (doc.rowTag(it.e)) |tag| {
        c.igSameLine();
        ig.textColoredf(dim, "{s}", .{tag});
        if (c.igIsItemClicked()) {
            doc.select(it.sid);
            viewport.focusEntity(.{ .ed = o.ed, .sid = it.sid, .fit = c.igIsMouseDoubleClicked(0) });
        }
        if (c.igIsItemClickedEx(c.ImGuiMouseButton_Right)) menu_clicked = true;
    }
    if (menu_clicked) _ = c.igOpenPopup("row_menu", 0);
    if (o.ed.script_menu == it.sid) {
        // The scripted session opens the menu next to the row, as a right click there would.
        o.ed.script_menu = null;
        const r = c.igGetItemRectMin();
        ig.io().*.MousePos = ig.v2(r.x + 70, r.y + 6);
        _ = c.igOpenPopup("row_menu", 0);
    }
    if (c.igBeginPopup("row_menu", 0)) {
        if (o.ed.script_close_menu) {
            o.ed.script_close_menu = false;
            c.igCloseCurrentPopup();
        }
        doc.select(it.sid);
        const can = doc.editable();
        // A node of a scene file's tree is edited in its file; in a prefab tab the file's nodes are
        // the entities, and only the root is fixed.
        const in_tab = doc.isPrefabTab();
        const tab_root = in_tab and it.sid == doc_mod.prefab_root_id;
        const node_ok = (!is_node or in_tab) and !tab_root;
        openSceneMenu(o.ed, it.sid);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (!can) c.igBeginDisabled(true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Rename", "F2", false, true)) beginRename(o.ed, it.e, it.sid);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Frame", "F", false, true)) viewport.focusEntity(.{ .ed = o.ed, .sid = it.sid, .fit = true });
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Save selection as scene...", null, false, !is_node and !tab_root)) o.ed.askPath(.save_selection, it.sid);
        const unparent_label: [:0]const u8 = if (in_tab) "Move to the root" else "Move to the top level";
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx(unparent_label.ptr, null, false, !tab_root and doc.parentOf(it.e) != null and !(in_tab and doc.parentOf(it.e).?.eql(doc.entity(doc_mod.prefab_root_id).?)))) o.ed.report("unparent", doc.reparent(it.sid, null, .world));
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Duplicate", "Ctrl+D", false, node_ok)) {
            if (doc.duplicateEntity(it.sid)) |nn| o.ed.scroll_hierarchy_to = nn else |err| o.ed.report("duplicate", err);
        }
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Delete", "Del", false, node_ok)) o.ed.report("delete", doc.deleteEntity(it.sid));
        if (!can) c.igEndDisabled();
        c.igEndPopup();
    }
    return open;
}

/// Right click > Open scene: one entry per file behind the row (`Doc.sceneFilesOf`), each opening
/// that file in its own tab. Not disabled while the game runs only because opening needs edit mode.
fn openSceneMenu(ed: *Editor, sid: u32) void {
    const doc = &ed.doc;
    if (ed.script_submenu) {
        ed.script_submenu = false;
        _ = c.igOpenPopupID(c.igGetID("Open scene"), 0);
    }
    if (!c.igBeginMenu("Open scene")) return;
    defer c.igEndMenu();
    const files = doc.sceneFilesOf(sid) catch {
        ig.textColoredf(dim, "no file", .{});
        return;
    };
    var picked: ?usize = null;
    for (files.slice(), 0..) |path, i| {
        var lb: [200]u8 = undefined;
        const here = std.mem.eql(u8, path, doc.activePath());
        const label = ig.labelf(&lb, "{s}{s}###file{d}", .{ path, if (here) "  (this tab)" else "", i });
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx(label.ptr, null, false, doc.editable())) picked = i;
    }
    if (picked) |i| tabs.request(ed, files.slice()[i]);
}

// ---------------------------------------------------------------------------- assets

/// Lists the `.scene` and data files below the source directory, through the engine's file layer.
/// Paths are relative with `/`.
pub fn scanAssets(ed: *Editor) void {
    for (ed.assets.items) |s| ed.gpa.free(s);
    ed.assets.clearRetainingCapacity();
    for (ed.style_files.items) |s| ed.gpa.free(s);
    ed.style_files.clearRetainingCapacity();
    fileio.listFiles(ed.gpa, ed.opts.source_dir, ".scene", &ed.assets) catch {
        ed.console.warn("cannot list {s}", .{ed.opts.source_dir});
    };
    ed.doc.listDataFiles(&ed.style_files);
    ed.textures_scanned = false;
    ed.panoramas_scanned = false;
    ed.sounds_scanned = false;
}

/// Lists the panorama images below the asset root, once, for the sky picker.
pub fn scanPanoramas(ed: *Editor) void {
    if (ed.panoramas_scanned) return;
    ed.panoramas_scanned = true;
    for (ed.panoramas.items) |s| ed.gpa.free(s);
    ed.panoramas.clearRetainingCapacity();
    for ([_][]const u8{ ".hdr", ".png", ".jpg" }) |ext| {
        fileio.listFiles(ed.gpa, fileio.assetRoot(), ext, &ed.panoramas) catch {
            ed.console.warn("cannot list {s}", .{fileio.assetRoot()});
            return;
        };
    }
}

/// Lists the sound files below the asset root, once, for the picker of `AudioSource`.
pub fn scanSounds(ed: *Editor) void {
    if (ed.sounds_scanned) return;
    ed.sounds_scanned = true;
    for (ed.sounds.items) |s| ed.gpa.free(s);
    ed.sounds.clearRetainingCapacity();
    for ([_][]const u8{ ".wav", ".mp3" }) |ext| {
        fileio.listFiles(ed.gpa, fileio.assetRoot(), ext, &ed.sounds) catch {
            ed.console.warn("cannot list {s}", .{fileio.assetRoot()});
            return;
        };
    }
}

/// Lists the PNG files below the asset root, once, for the texture picker.
pub fn scanTextures(ed: *Editor) void {
    if (ed.textures_scanned) return;
    ed.textures_scanned = true;
    for (ed.textures.items) |s| ed.gpa.free(s);
    ed.textures.clearRetainingCapacity();
    fileio.listFiles(ed.gpa, fileio.assetRoot(), ".png", &ed.textures) catch {
        ed.console.warn("cannot list {s}", .{fileio.assetRoot()});
    };
}

pub fn assets(ed: *Editor) void {
    if (!c.igBegin("Assets", null, 0)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    if (c.igButton("Refresh")) scanAssets(ed);
    c.igSameLine();
    const sel = ed.selected_asset;
    const sel_path: ?[]const u8 = if (sel) |i| (if (i < ed.assets.items.len) ed.assets.items[i] else null) else null;
    const can_add = sel_path != null and !std.mem.eql(u8, sel_path.?, ed.doc.activePath()) and ed.doc.editable();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!can_add) c.igBeginDisabled(true);
    if (c.igButton("Add to scene")) addPrefab(ed, sel_path.?, null);
    if (!can_add) c.igEndDisabled();
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (sel_path == null or !ed.doc.editable()) c.igBeginDisabled(true);
    if (c.igButton("Open")) tabs.request(ed, sel_path.?);
    if (sel_path == null or !ed.doc.editable()) c.igEndDisabled();
    c.igSameLine();
    ig.textColoredf(dim, "{s}   double click opens a tab; drag a scene into the Scene view or the Hierarchy", .{ed.opts.source_dir});
    c.igSeparator();

    var last_dir: []const u8 = "";
    var open_dir = true;
    for (ed.assets.items, 0..) |path, i| {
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
            ed.selected_asset = i;
            if (c.igIsMouseDoubleClicked(0) and ed.doc.editable()) tabs.request(ed, path);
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
    if (ed.assets.items.len > 0 and last_dir.len > 0 and open_dir) c.igTreePop();

    if (ed.style_files.items.len > 0 and c.igTreeNodeEx("styles", c.ImGuiTreeNodeFlags_DefaultOpen)) {
        for (ed.style_files.items, 0..) |path, i| {
            const set = ed.doc.dataSetFor(path) orelse continue;
            if (!ed.doc.dataSets()[set].edit) continue;
            var lb: [256]u8 = undefined;
            const open_now = std.mem.eql(u8, std.mem.sliceTo(&ed.open_style, 0), path);
            c.igPushIDInt(@intCast(1000 + i));
            const dirty = ed.doc.isDataDirty(path);
            const dirty_mark = if (dirty) "*" else "";
            if (c.igSelectableEx(ig.labelf(&lb, "{s}{s}", .{ path, dirty_mark }).ptr, open_now, c.ImGuiSelectableFlags_AllowDoubleClick, ig.v2(0, 0))) {
                if (c.igIsMouseDoubleClicked(0) or open_now) setOpenStyle(ed, path);
            }
            if (c.igIsItemHovered(0)) c.igSetTooltip("Double click to edit this style");
            c.igPopID();
        }
        c.igTreePop();
    }
}

fn setOpenStyle(ed: *Editor, path: []const u8) void {
    const n = @min(path.len, ed.open_style.len - 1);
    @memcpy(ed.open_style[0..n], path[0..n]);
    ed.open_style[n] = 0;
}

/// The Style panel: the data file chosen in the Assets panel, its fields and Save / Revert.
pub fn stylePanel(ed: *Editor) void {
    const path = std.mem.sliceTo(&ed.open_style, 0);
    if (path.len == 0) return;
    var open = true;
    if (!c.igBegin("Style", &open, 0)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    if (!open) {
        ed.open_style[0] = 0;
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
        inspector.drawStyleRows(ed, set, path, !doc.editable());
        c.igEndTable();
    }
}

// ---------------------------------------------------------------------------- console

pub fn consolePanel(ed: *Editor) void {
    const open = c.igBegin("Console", null, 0);
    ed.bottom_dock = c.igGetWindowDockID();
    if (!open) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    if (c.igButton("Clear")) ed.console.clear();
    inline for (.{ .{ "Info", 1 }, .{ "Warnings", 2 }, .{ "Errors", 4 } }) |lv| {
        c.igSameLine();
        var on = (ed.log_level_mask & lv[1]) != 0;
        if (c.igCheckbox(lv[0], &on)) ed.log_level_mask = if (on) ed.log_level_mask | lv[1] else ed.log_level_mask & ~@as(u8, lv[1]);
    }
    c.igSeparator();
    if (c.igBeginChild("##log", ig.v2(0, 0), 0, c.ImGuiWindowFlags_HorizontalScrollbar)) {
        for (0..ed.console.len()) |i| {
            const l = ed.console.at(i);
            const bit: u8 = switch (l.level) {
                .info => 1,
                .warn => 2,
                .err => 4,
            };
            if (ed.log_level_mask & bit == 0) continue;
            const col = switch (l.level) {
                .info => ig.v4(0.82, 0.82, 0.85, 1),
                .warn => ig.v4(1.0, 0.82, 0.35, 1),
                .err => ig.v4(1.0, 0.45, 0.45, 1),
            };
            ig.textColoredf(col, "{s}", .{l.slice()});
        }
        if (ed.log_serial != ed.console.serial) {
            ed.log_serial = ed.console.serial;
            c.igSetScrollHereY(1.0);
        }
    }
    c.igEndChild();
}

// ---------------------------------------------------------------------------- profiler

pub fn profilerPanel(ed: *Editor) void {
    if (!c.igBegin("Profiler", null, 0)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    if (!profiler.enabled) {
        ig.textColoredf(dim, "Built with -Dprofile=false.", .{});
        return;
    }
    const fr = profiler.recentFrame();
    ig.textf("frame {d:.2} ms avg   {d:.2} p95   {d:.2} max", .{ fr.avg, fr.p95, fr.max });
    ig.textf("gpu {d:.2} ms   draws {d:.0}   passes {d:.0}   vertices {d:.0}", .{ profiler.counterLast("gpu.ms"), profiler.counterLast("gpu.draws"), profiler.counterLast("gpu.passes"), profiler.counterLast("gfx.vertices") });
    ig.textf("allocs/frame {d:.0}   live {d:.0} KB   entities {d}", .{ profiler.counterLast("mem.allocs"), profiler.counterLast("mem.live_kb"), ed.world().entityCount() });
    var times: [profiler.ring_len]f32 = undefined;
    const nt = profiler.frameTimes(&times);
    c.igPlotLinesEx("##frames", &times, @intCast(nt), 0, "frame ms", 0, 33, ig.v2(-std.math.floatMin(f32), 56), @sizeOf(f32));
    var rows: [24]profiler.ZoneRow = undefined;
    const n = profiler.recentZones(&rows);
    if (c.igBeginTable("zones", 4, c.ImGuiTableFlags_RowBg | c.ImGuiTableFlags_SizingStretchProp | c.ImGuiTableFlags_ScrollY)) {
        c.igTableSetupColumnEx("zone", c.ImGuiTableColumnFlags_WidthStretch, 3, 0);
        c.igTableSetupColumnEx("avg ms", 0, 1, 0);
        c.igTableSetupColumnEx("p95 ms", 0, 1, 0);
        c.igTableSetupColumnEx("max ms", 0, 1, 0);
        c.igTableHeadersRow();
        for (rows[0..n]) |r| {
            c.igTableNextRow();
            _ = c.igTableSetColumnIndex(0);
            ig.textf("{s}", .{r.name});
            _ = c.igTableSetColumnIndex(1);
            ig.textf("{d:.3}", .{r.avg});
            _ = c.igTableSetColumnIndex(2);
            ig.textf("{d:.3}", .{r.p95});
            _ = c.igTableSetColumnIndex(3);
            ig.textf("{d:.3}", .{r.max});
        }
        c.igEndTable();
    }
}
