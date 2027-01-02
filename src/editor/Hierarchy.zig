const ecs = @import("../ecs/ecs.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const doc_mod = @import("doc.zig");
const transform = @import("../transform.zig");

const Entity = ecs.Entity;
const Editor = @import("Editor.zig");
const Inspector = @import("Inspector.zig");
const Hierarchy = @This();
const Shortcut = @import("shortcuts.zig").Shortcut;

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const prefab_col = ig.v4(0.5, 0.75, 1.0, 1.0);
const unread_col = Inspector.unread_col;
const none: usize = std.math.maxInt(usize);
const icon_side: f32 = 12;
const runtime_share: f32 = 0.4;

/// What the icon of a row stands for: the first of these kinds that the entity has a component of.
/// The root of an instance with none of them has `prefab`.
pub const Icon = enum {
    none,
    camera,
    light,
    tile_map,
    ui,
    sprite,
    mesh,
    prefab,

    fn draw(icon: Icon, mid: c.ImVec2) void {
        const dl = c.igGetWindowDrawList();
        const x = mid.x;
        const y = mid.y;
        switch (icon) {
            .none => {},
            .camera => {
                const col = ig.col32(170, 190, 220, 255);
                c.ImDrawList_AddRectFilled(dl, ig.v2(x - 6, y - 3), ig.v2(x + 1, y + 4), col);
                c.ImDrawList_AddTriangleFilled(dl, ig.v2(x + 1, y + 0.5), ig.v2(x + 6, y - 3), ig.v2(x + 6, y + 4), col);
            },
            .light => {
                const col = ig.col32(255, 214, 80, 255);
                c.ImDrawList_AddCircleFilled(dl, mid, 2.5, col, 12);
                c.ImDrawList_AddCircle(dl, mid, 5.5, col);
            },
            .tile_map => {
                const col = ig.col32(120, 200, 130, 255);
                c.ImDrawList_AddRect(dl, ig.v2(x - 5, y - 5), ig.v2(x + 6, y + 6), col);
                c.ImDrawList_AddLineH(dl, x - 5, x + 5, y, col);
                c.ImDrawList_AddLineV(dl, x, y - 5, y + 5, col);
            },
            .ui => {
                const col = ig.col32(200, 150, 240, 255);
                c.ImDrawList_AddRect(dl, ig.v2(x - 6, y - 4), ig.v2(x + 6, y + 5), col);
                c.ImDrawList_AddRectFilled(dl, ig.v2(x - 6, y - 4), ig.v2(x + 6, y - 1), col);
            },
            .sprite => {
                const col = ig.col32(240, 160, 90, 255);
                c.ImDrawList_AddRect(dl, ig.v2(x - 5, y - 5), ig.v2(x + 6, y + 6), col);
                c.ImDrawList_AddTriangleFilled(dl, ig.v2(x - 3, y + 4), ig.v2(x, y - 1), ig.v2(x + 4, y + 4), col);
            },
            .mesh => c.ImDrawList_AddNgonEx(dl, mid, 5.5, ig.col32(110, 210, 220, 255), 6, 1.5),
            .prefab => c.ImDrawList_AddQuadFilled(dl, ig.v2(x, y - 5), ig.v2(x + 5, y), ig.v2(x, y + 5), ig.v2(x - 5, y), c.igColorConvertFloat4ToU32(prefab_col)),
        }
    }
};

const icon_components = [_]struct { name: []const u8, icon: Icon }{
    .{ .name = "Camera2D", .icon = .camera },
    .{ .name = "Camera3D", .icon = .camera },
    .{ .name = "PointLight2D", .icon = .light },
    .{ .name = "DirectionalLight2D", .icon = .light },
    .{ .name = "PointLight3D", .icon = .light },
    .{ .name = "SpotLight3D", .icon = .light },
    .{ .name = "DirectionalLight3D", .icon = .light },
    .{ .name = "TileMap2D", .icon = .tile_map },
    .{ .name = "UiNode", .icon = .ui },
    .{ .name = "Sprite2D", .icon = .sprite },
    .{ .name = "Mesh2D", .icon = .mesh },
    .{ .name = "Mesh3D", .icon = .mesh },
};

/// Where the last frame drew the Hierarchy's buttons and rows, as points inside them, for tests that
/// click and drag them. Zero when not drawn.
add_entity: c.ImVec2 = .{ .x = 0, .y = 0 },
duplicate: c.ImVec2 = .{ .x = 0, .y = 0 },
delete: c.ImVec2 = .{ .x = 0, .y = 0 },
rows: [96]Row = undefined,
rows_len: usize = 0,
/// The rows of the Runtime section that the last frame drew, the first `runtime_rows.len` of them.
runtime_rows: [64]RuntimeRow = undefined,
runtime_rows_len: usize = 0,
/// How many entities the Runtime section lists, and how many rows of it the last frame drew. The
/// section draws the rows in view only, so the second stays small however many the game spawns.
runtime_total: usize = 0,
runtime_drawn: usize = 0,
runtime_open: bool = true,
runtime_title: enum { generated, runtime } = .runtime,
icon_ids: [icon_components.len]?u16 = @splat(null),
scroll_to: ?u32 = null,
renaming: ?u32 = null,
rename_buf: [128:0]u8 = @splat(0),
filter_buf: [64:0]u8 = @splat(0),
script_menu: ?u32 = null,
script_submenu: bool = false,
script_close_menu: bool = false,
range: ?Range = null,

const Range = struct { from: u32, to: u32, started: bool = false, inside: bool = false, ends: u8 = 0 };

pub const Row = struct { sid: u32, at: c.ImVec2, arrow: c.ImVec2, icon: Icon, lock_centre: c.ImVec2 = .{ .x = 0, .y = 0 } };

const lock_col = ig.v4(1.0, 0.82, 0.3, 1.0);

pub const RuntimeRow = struct { e: Entity, at: c.ImVec2, arrow: c.ImVec2, icon: Icon, depth: usize };

/// The row of `e` in the Runtime section, or null when the last frame did not draw it.
pub fn runtimeRowOf(h: *const Hierarchy, e: Entity) ?RuntimeRow {
    for (h.runtime_rows[0..h.runtime_rows_len]) |r| if (r.e.eql(e)) return r;
    return null;
}

const Links = struct {
    first: []usize,
    next: []usize,
    parent: []usize,

    fn init(o: struct { gpa: std.mem.Allocator, doc: *doc_mod.Doc, entities: []const Entity }) std.mem.Allocator.Error!Links {
        const n = o.entities.len;
        const all = try o.gpa.alloc(usize, 3 * n);
        errdefer o.gpa.free(all);
        @memset(all, none);
        const l: Links = .{ .first = all[0..n], .next = all[n .. 2 * n], .parent = all[2 * n ..] };
        var index: std.AutoHashMapUnmanaged(Entity.Bits, usize) = .empty;
        defer index.deinit(o.gpa);
        try index.ensureTotalCapacity(o.gpa, @intCast(n));
        for (o.entities, 0..) |e, i| index.putAssumeCapacity(e.toBits(), i);
        var i = n;
        while (i > 0) {
            i -= 1;
            const p = o.doc.parentOf(o.entities[i]) orelse continue;
            const pi = index.get(p.toBits()) orelse continue;
            l.parent[i] = pi;
            l.next[i] = l.first[pi];
            l.first[pi] = i;
        }
        return l;
    }

    fn deinit(l: Links, gpa: std.mem.Allocator) void {
        gpa.free(l.first.ptr[0 .. 3 * l.first.len]);
    }
};

/// The point of the row of entity `sid`, or null when it is not drawn.
pub fn rowOf(h: *const Hierarchy, sid: u32) ?c.ImVec2 {
    for (h.rows[0..h.rows_len]) |r| if (r.sid == sid) return r.at;
    return null;
}

pub fn draw(h: *Hierarchy, ed: *Editor) void {
    h.add_entity = .{ .x = 0, .y = 0 };
    h.duplicate = .{ .x = 0, .y = 0 };
    h.delete = .{ .x = 0, .y = 0 };
    h.rows_len = 0;
    h.runtime_rows_len = 0;
    h.runtime_total = 0;
    h.runtime_drawn = 0;
    if (!ed.beginPanel(.{ .panel = .hierarchy })) return;
    defer c.igEnd();
    const doc = &ed.doc;
    const editable = doc.editable();
    const reloads = doc.reloads;

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    const add_pressed = c.igButton("+ Entity");
    h.add_entity = ig.itemCentre();
    if (add_pressed) {
        const in3d = profile.has3d and ed.is3d;
        const at: ?m.Vec2 = if (in3d) null else ed.viewport.cam.center;
        const at3: ?m3.Vec3 = if (in3d) ed.view3d.cam.pivot() else null;
        if (doc.createEntity(.{ .name = "Entity", .at = at, .at3 = at3 })) |sid| {
            h.scroll_to = sid;
            h.renaming = sid;
            @memcpy(h.rename_buf[0.."Entity".len], "Entity");
            h.rename_buf["Entity".len] = 0;
        } else |err| ed.report("create entity", err);
    }
    c.igSameLine();
    const has_sel = doc.selection.items.len > 0;
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!has_sel) c.igBeginDisabled(true);
    const dup_pressed = c.igButton("Duplicate");
    h.duplicate = ig.itemCentre();
    if (dup_pressed) h.duplicateSelection(ed);
    c.igSameLine();
    const del_pressed = c.igButton("Delete");
    h.delete = ig.itemCentre();
    if (del_pressed) ed.report("delete", doc.deleteEntities(doc.selection.items));
    if (!has_sel) c.igEndDisabled();
    if (!editable) c.igEndDisabled();
    if (doc.reloads != reloads) return;

    c.igSetNextItemWidth(-std.math.floatMin(f32));
    _ = c.igInputTextWithHint("##filter", "filter by name or id", &h.filter_buf, h.filter_buf.len, 0);
    c.igSeparator();

    for (icon_components, &h.icon_ids) |ic, *id| id.* = if (doc.reg.find(ic.name)) |entry| doc.reg.ids[entry] else null;
    var runtime: std.ArrayList(Entity) = .empty;
    defer runtime.deinit(ed.gpa);
    ed.report("list the runtime entities", doc.listRuntime(&runtime));
    h.runtime_total = runtime.items.len;
    if (runtime.items.len > 0 and ed.items.items.len == 0) return h.drawRuntime(ed, runtime.items);
    const header = c.igGetFrameHeightWithSpacing();
    const below: f32 = if (runtime.items.len == 0) 0 else if (h.runtime_open) @max(runtime_share * c.igGetContentRegionAvail().y, header) else header;
    if (c.igBeginChild("##tree", ig.v2(0, -below), 0, 0)) {
        const lock_room = c.igGetTextLineHeight() + 2;
        c.igIndentEx(lock_room);
        h.drawTree(ed);
        c.igUnindentEx(lock_room);
        const rest = c.igGetContentRegionAvail();
        if (rest.y > 4) {
            _ = c.igInvisibleButton("##root_drop", ig.v2(@max(rest.x, 1), rest.y), 0);
            if (c.igBeginDragDropTarget()) {
                if (c.igAcceptDragDropPayload("ENTITY", 0)) |pl| {
                    const keep: transform.Keep = if (ig.io().*.KeyAlt) .local else .world;
                    if (editable) ed.report("unparent", doc.reparent(.{ .ids = doc.selectionWith(&.{ig.payloadSid(pl)}), .parent = null, .keep = keep }));
                }
                c.igEndDragDropTarget();
            }
        }
    }
    c.igEndChild();

    if (c.igBeginDragDropTarget()) {
        if (c.igAcceptDragDropPayload("PREFAB", 0)) |pl| {
            const path = ig.payloadPath(pl);
            if (editable) ed.addPrefab(path, null);
        }
        if (c.igAcceptDragDropPayload("IMAGE", 0)) |pl| {
            if (editable) ed.addSprite(ig.payloadPath(pl), null);
        }
        if (c.igAcceptDragDropPayload("MODEL", 0)) |pl| {
            if (editable) ed.addModel(ig.payloadPath(pl));
        }
        c.igEndDragDropTarget();
    }
    if (runtime.items.len > 0 and doc.reloads == reloads) h.drawRuntime(ed, runtime.items);
}

fn drawTree(h: *Hierarchy, ed: *Editor) void {
    const doc = &ed.doc;
    const items = ed.items.items;
    const n = items.len;
    if (n == 0) {
        if (doc.mode == .edit) ig.textColoredf(dim, "No entities with a scene id, and the game generated none. Play lists the entities the game spawns while it runs.", .{});
        return;
    }
    const gpa = ed.gpa;
    const entities = gpa.alloc(Entity, n) catch return;
    defer gpa.free(entities);
    for (items, entities) |it, *e| e.* = it.e;
    const links = Links.init(.{ .gpa = gpa, .doc = doc, .entities = entities }) catch return;
    defer links.deinit(gpa);

    const reloads = doc.reloads;
    const ranging = h.range != null;
    if (h.range) |*rg| {
        rg.started = true;
        doc.select(null);
    }
    defer if (ranging) {
        const rg = h.range.?;
        if (rg.ends == 2) ed.report("select", doc.selectAlso(rg.to)) else doc.select(rg.to);
        h.range = null;
    };
    const filter = std.mem.sliceTo(&h.filter_buf, 0);
    if (filter.len > 0) {
        for (items, 0..) |it, k| {
            var lb: [128]u8 = undefined;
            const text = doc.labelOf(&lb, it.e);
            if (ig.indexOfIgnoreCase(text, filter) == null) continue;
            _ = h.row(.{ .ed = ed, .k = k, .leaf = true });
            if (doc.reloads != reloads) return;
        }
        return;
    }
    var any_cycle_guard: u32 = 0;
    for (0..n) |k| {
        if (links.parent[k] != none) continue;
        h.drawNode(.{ .ed = ed, .k = k, .first = links.first, .next = links.next, .guard = &any_cycle_guard, .reloads = reloads });
        if (doc.reloads != reloads) return;
    }
}

pub fn duplicateSelection(h: *Hierarchy, ed: *Editor) void {
    const landing = profile.has3d and ed.is3d;
    var from: std.ArrayList(u32) = .empty;
    defer from.deinit(ed.gpa);
    if (landing) from.appendSlice(ed.gpa, ed.doc.selection.items) catch |err| return ed.report("duplicate", err);
    if (ed.doc.duplicateEntities(.{ .ids = ed.doc.selection.items, .step = ed.snapStep() })) |_| {
        if (landing) ed.view3d.landSelection(.{ .ed = ed, .beside = from.items });
        h.scroll_to = ed.doc.primary();
    } else |err| ed.report("duplicate", err);
}

fn rangeRow(h: *Hierarchy, ed: *Editor, sid: u32) void {
    const rg = &(h.range orelse return);
    if (!rg.started) return;
    const end = sid == rg.from or sid == rg.to;
    if (end or rg.inside) ed.report("select", ed.doc.selectAlso(sid));
    if (!end) return;
    rg.ends += if (rg.from == rg.to) 2 else 1;
    rg.inside = rg.ends == 1;
}

pub fn beginRename(h: *Hierarchy, w: *ecs.World, e: Entity, sid: u32) void {
    h.renaming = sid;
    const nm = if (w.get(scene.Name, e)) |nn| nn.str else "";
    const l = @min(nm.len, h.rename_buf.len - 1);
    @memcpy(h.rename_buf[0..l], nm[0..l]);
    h.rename_buf[l] = 0;
}

fn drawNode(h: *Hierarchy, o: struct { ed: *Editor, k: usize, first: []const usize, next: []const usize, guard: *u32, reloads: u32 }) void {
    o.guard.* += 1;
    if (o.guard.* > 100_000) return;
    const has_kids = o.first[o.k] != none;
    const open = h.row(.{ .ed = o.ed, .k = o.k, .leaf = !has_kids });
    if (open and has_kids and o.ed.doc.reloads == o.reloads) {
        var ch = o.first[o.k];
        while (ch != none and o.ed.doc.reloads == o.reloads) : (ch = o.next[ch]) h.drawNode(.{ .ed = o.ed, .k = ch, .first = o.first, .next = o.next, .guard = o.guard, .reloads = o.reloads });
    }
    if (open and has_kids) c.igTreePop();
}

fn row(h: *Hierarchy, o: struct { ed: *Editor, k: usize, leaf: bool }) bool {
    const doc = &o.ed.doc;
    const it = o.ed.items.items[o.k];
    const w = doc.world();
    const reloads = doc.reloads;
    var lb: [160]u8 = undefined;
    const text = doc.labelOf(&lb, it.e);
    var flags: c.ImGuiTreeNodeFlags = c.ImGuiTreeNodeFlags_OpenOnArrow | c.ImGuiTreeNodeFlags_SpanFullWidth;
    if (o.leaf) flags |= c.ImGuiTreeNodeFlags_Leaf | c.ImGuiTreeNodeFlags_NoTreePushOnOpen;
    h.rangeRow(o.ed, it.sid);
    const selected = doc.isSelected(it.sid);
    if (selected) flags |= c.ImGuiTreeNodeFlags_Selected;
    c.igPushIDInt(@intCast(it.sid));
    defer c.igPopID();

    if (h.renaming == it.sid) {
        c.igSetNextItemWidth(-std.math.floatMin(f32));
        if (c.igIsWindowAppearing() or true) c.igSetKeyboardFocusHere();
        const done = c.igInputText("##rename", &h.rename_buf, h.rename_buf.len, c.ImGuiInputTextFlags_EnterReturnsTrue | c.ImGuiInputTextFlags_AutoSelectAll);
        if (done or c.igIsItemDeactivated()) {
            if (done) o.ed.report("rename", doc.rename(it.sid, std.mem.sliceTo(&h.rename_buf, 0)));
            h.renaming = null;
        }
        return false;
    }

    const is_prefab = w.has(scene.PrefabLink, it.e);
    const is_node = w.has(scene.PrefabChild, it.e);
    var shown: [192]u8 = undefined;
    const label = ig.labelf(&shown, "{s}{s}", .{ iconRoom(), text });
    if (h.scroll_to == it.sid) {
        c.igSetScrollHereY(0.5);
        h.scroll_to = null;
    }
    const unread = doc.hasUnread(it.e);
    const locked_here = w.has(scene.EditorLock, it.e);
    const lock_side = c.igGetTextLineHeight();
    const lock_x = c.igGetStyle().*.WindowPadding.x;
    const over_lock = ig.io().*.MousePos.x < c.igGetWindowPos().x - c.igGetScrollX() + lock_x + lock_side;
    c.igSetNextItemAllowOverlap();
    if (unread or is_prefab or is_node) c.igPushStyleColorImVec4(c.ImGuiCol_Text, if (unread) unread_col else prefab_col);
    const arrow_x = c.igGetCursorScreenPos().x + 0.5 * c.igGetTreeNodeToLabelSpacing();
    if (!o.leaf) c.igSetNextItemOpen(doc.rowOpen(it.sid), c.ImGuiCond_Always);
    const open = c.igTreeNodeEx(label.ptr, flags);
    if (unread or is_prefab or is_node) c.igPopStyleColor();
    const drawn: ?usize = if (h.rows_len < h.rows.len) h.rows_len else null;
    if (!o.leaf and c.igIsItemToggledOpen()) o.ed.report("fold", doc.setRowOpen(.{ .sid = it.sid, .open = open }));
    const lo = c.igGetItemRectMin();
    const mid_y = 0.5 * (lo.y + c.igGetItemRectMax().y);
    const icon = h.iconOf(w, it.e);
    if (c.igIsItemVisible()) icon.draw(ig.v2(arrow_x + 0.5 * (c.igGetTreeNodeToLabelSpacing() + icon_side), mid_y));
    if (h.rows_len < h.rows.len) {
        h.rows[h.rows_len] = .{ .sid = it.sid, .at = .{ .x = lo.x + 70, .y = mid_y }, .arrow = ig.v2(arrow_x, mid_y), .icon = icon };
        h.rows_len += 1;
    }
    var menu_clicked = c.igIsItemClickedEx(c.ImGuiMouseButton_Right);
    if (doc.editable() and c.igBeginDragDropSource(0)) {
        var dragged: u32 = it.sid;
        _ = c.igSetDragDropPayload("ENTITY", &dragged, @sizeOf(u32), 0);
        c.igTextUnformatted(label.ptr);
        c.igEndDragDropSource();
    }
    if (c.igBeginDragDropTarget()) {
        if (c.igAcceptDragDropPayload("ENTITY", 0)) |pl| {
            const keep: transform.Keep = if (ig.io().*.KeyAlt) .local else .world;
            if (doc.editable()) o.ed.report("reparent", doc.reparent(.{ .ids = doc.selectionWith(&.{ig.payloadSid(pl)}), .parent = it.sid, .keep = keep }));
        }
        c.igEndDragDropTarget();
    }
    var clicked = c.igIsItemClicked() and !c.igIsItemToggledOpen() and !over_lock;
    const drags_many = selected and doc.selection.items.len > 1;
    const released_undragged = drags_many and !over_lock and c.igIsItemHovered(0) and c.igIsMouseReleased(c.ImGuiMouseButton_Left) and c.igGetDragDropPayload() == null and !c.igIsItemToggledOpen();
    if (doc.rowTag(it.e)) |tag| {
        c.igSameLine();
        ig.textColoredf(dim, "{s}", .{tag});
        if (c.igIsItemClicked()) clicked = true;
        if (c.igIsItemClickedEx(c.ImGuiMouseButton_Right)) menu_clicked = true;
    }
    const io = ig.io();
    const toggles = io.*.KeyCtrl or io.*.KeySuper;
    if (clicked and toggles) {
        o.ed.report("select", doc.toggleSelected(it.sid));
    } else if (clicked and io.*.KeyShift and doc.primary() != null) {
        if (h.range == null) h.range = .{ .from = doc.primary().?, .to = it.sid };
    } else if ((clicked and !drags_many) or (released_undragged and !toggles and !io.*.KeyShift)) {
        doc.select(it.sid);
        if (c.igIsMouseDoubleClicked(0)) o.ed.viewport.focusEntity(.{ .ed = o.ed, .sid = it.sid, .fit = true });
    }
    if (menu_clicked) _ = c.igOpenPopup("row_menu", 0);
    if (h.script_menu == it.sid) {
        h.script_menu = null;
        const r = c.igGetItemRectMin();
        ig.io().*.MousePos = ig.v2(r.x + 70, r.y + 6);
        menu_clicked = true;
        _ = c.igOpenPopup("row_menu", 0);
    }
    if (menu_clicked and !doc.isSelected(it.sid)) doc.select(it.sid);
    if (c.igBeginPopup("row_menu", 0)) {
        if (h.script_close_menu) {
            h.script_close_menu = false;
            c.igCloseCurrentPopup();
        }
        const ids = doc.selectionWith(&.{it.sid});
        const can = doc.editable();
        const in_tab = doc.isPrefabTab();
        const tab_root = in_tab and it.sid == doc_mod.prefab_root_id;
        const node_ok = (!is_node or in_tab) and !tab_root;
        h.openSceneMenu(o.ed, it.sid);
        var sb: [32]u8 = undefined;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (!can) c.igBeginDisabled(true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Rename", Shortcut.rename.label(&sb).ptr, false, true)) h.beginRename(w, it.e, it.sid);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Frame", Shortcut.frame.label(&sb).ptr, false, true)) o.ed.viewport.focusEntity(.{ .ed = o.ed, .sid = it.sid, .fit = true });
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Save selection as scene...", null, false, !is_node and !tab_root)) o.ed.askPath(.save_selection, it.sid);
        const unparent_label: [:0]const u8 = if (in_tab) "Move to the root" else "Move to the top level";
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx(unparent_label.ptr, null, false, !tab_root and doc.parentOf(it.e) != null and !(in_tab and doc.parentOf(it.e).?.eql(doc.entity(doc_mod.prefab_root_id).?)))) o.ed.report("unparent", doc.reparent(.{ .ids = ids, .parent = null }));
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Cut", Shortcut.cut.label(&sb).ptr, false, node_ok)) o.ed.copySelection(.{ .cut = true });
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Copy", Shortcut.copy.label(&sb).ptr, false, node_ok)) o.ed.copySelection(.{});
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Paste", Shortcut.paste.label(&sb).ptr, false, true)) o.ed.paste();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Duplicate", Shortcut.duplicate.label(&sb).ptr, false, node_ok)) h.duplicateSelection(o.ed);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Delete", Shortcut.delete.label(&sb).ptr, false, node_ok)) o.ed.report("delete", doc.deleteEntities(ids));
        const lock_label: [:0]const u8 = if (locked_here) "Unlock" else "Lock";
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx(lock_label.ptr, null, false, true)) o.ed.report("lock", doc.setLocked(.{ .ids = ids, .locked = !locked_here }));
        if (!can) c.igEndDisabled();
        c.igEndPopup();
    }
    if (doc.reloads == reloads) {
        const inherited = !locked_here and doc.locked(it.e);
        c.igSameLineEx(lock_x, 0);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (!doc.editable() or inherited) c.igBeginDisabled(true);
        const pressed = c.igInvisibleButton("##lock", ig.v2(lock_side, lock_side), 0);
        if (!doc.editable() or inherited) c.igEndDisabled();
        if (drawn) |at| h.rows[at].lock_centre = ig.itemCentre();
        const hot = c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled);
        if (hot) c.igSetTooltip(if (inherited) "Locked by an entity above it." else "Lock: the Scene view does not pick, box select or move a locked entity or the entities below it. The Hierarchy still selects it.");
        const mid = ig.itemCentre();
        const col = c.igColorConvertFloat4ToU32(if (locked_here) lock_col else if (inherited) dim else ig.v4(dim.x, dim.y, dim.z, if (hot) 0.9 else 0.3));
        if (c.igIsItemVisible()) {
            const dl = c.igGetWindowDrawList();
            const body_lo = ig.v2(mid.x - 4, mid.y - 1);
            const body_hi = ig.v2(mid.x + 4, mid.y + 5);
            if (locked_here or inherited) c.ImDrawList_AddRectFilled(dl, body_lo, body_hi, col) else c.ImDrawList_AddRectEx(dl, body_lo, body_hi, col, 0, 1, 0);
            c.ImDrawList_PathArcTo(dl, ig.v2(mid.x, mid.y - 1), 2.5, std.math.pi, 2 * std.math.pi, 8);
            c.ImDrawList_PathStroke(dl, col, 1.5, 0);
        }
        if (pressed) o.ed.report("lock", doc.setLocked(.{ .ids = &.{it.sid}, .locked = !locked_here }));
    }
    return open;
}

fn openSceneMenu(h: *Hierarchy, ed: *Editor, sid: u32) void {
    const doc = &ed.doc;
    if (h.script_submenu) {
        h.script_submenu = false;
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
    if (picked) |i| ed.tabs.request(ed, files.slice()[i]);
}

fn iconRoom() []const u8 {
    const spaces = "        ";
    const n: usize = @intFromFloat(@ceil((icon_side + 4) / c.igCalcTextSize(" ").x));
    return spaces[0..@min(n, spaces.len)];
}

fn iconOf(h: *const Hierarchy, w: *ecs.World, e: Entity) Icon {
    for (icon_components, h.icon_ids) |ic, id| {
        if (w.hasId(e, id orelse continue)) return ic.icon;
    }
    return if (w.has(scene.PrefabLink, e)) .prefab else .none;
}

const Shown = struct { k: usize, depth: usize };

fn drawRuntime(h: *Hierarchy, ed: *Editor, entities: []const Entity) void {
    const doc = &ed.doc;
    const gpa = ed.gpa;
    var hb: [48]u8 = undefined;
    h.runtime_title = if (doc.editable()) .generated else .runtime;
    h.runtime_open = c.igCollapsingHeader(ig.labelf(&hb, "{s} ({d})###runtime", .{ if (h.runtime_title == .generated) "Generated" else "Runtime", entities.len }).ptr, c.ImGuiTreeNodeFlags_DefaultOpen);
    if (c.igIsItemHovered(0)) c.igSetTooltip("The entities the game made that the scene does not hold. They are read-only and never saved.");
    if (!h.runtime_open) return;
    defer c.igEndChild();
    if (!c.igBeginChild("##runtime", ig.v2(0, 0), 0, 0)) return;
    const links = Links.init(.{ .gpa = gpa, .doc = doc, .entities = entities }) catch return;
    defer links.deinit(gpa);
    const shown = gpa.alloc(Shown, entities.len) catch return;
    defer gpa.free(shown);
    var count: usize = 0;
    const filter = std.mem.sliceTo(&h.filter_buf, 0);
    for (entities, 0..) |e, root| {
        if (filter.len > 0) {
            var nb: [32]u8 = undefined;
            if (ig.indexOfIgnoreCase(doc.runtimeLabel(&nb, e), filter) == null) continue;
            shown[count] = .{ .k = root, .depth = 0 };
            count += 1;
            continue;
        }
        if (links.parent[root] != none) continue;
        var k = root;
        var depth: usize = 0;
        walk: while (true) {
            shown[count] = .{ .k = k, .depth = depth };
            count += 1;
            if (links.first[k] != none and doc.runtimeRowOpen(entities[k])) {
                k = links.first[k];
                depth += 1;
                continue;
            }
            while (links.next[k] == none) {
                if (k == root) break :walk;
                k = links.parent[k];
                depth -= 1;
            }
            if (k == root) break;
            k = links.next[k];
        }
    }
    var clip = std.mem.zeroes(c.ImGuiListClipper);
    c.ImGuiListClipper_Begin(&clip, @intCast(count), -1);
    defer c.ImGuiListClipper_End(&clip);
    while (c.ImGuiListClipper_Step(&clip)) {
        for (shown[@intCast(clip.DisplayStart)..@intCast(clip.DisplayEnd)]) |line| {
            h.runtimeRow(.{ .ed = ed, .e = entities[line.k], .depth = line.depth, .leaf = filter.len > 0 or links.first[line.k] == none });
        }
    }
}

fn runtimeRow(h: *Hierarchy, o: struct { ed: *Editor, e: Entity, depth: usize, leaf: bool }) void {
    const doc = &o.ed.doc;
    const w = doc.world();
    var nb: [32]u8 = undefined;
    var lb: [192]u8 = undefined;
    const label = ig.labelf(&lb, "{s}{s}", .{ iconRoom(), doc.runtimeLabel(&nb, o.e) });
    var flags: c.ImGuiTreeNodeFlags = c.ImGuiTreeNodeFlags_OpenOnArrow | c.ImGuiTreeNodeFlags_SpanFullWidth | c.ImGuiTreeNodeFlags_NoTreePushOnOpen;
    if (o.leaf) flags |= c.ImGuiTreeNodeFlags_Leaf;
    if (doc.runtimeSelected()) |sel| {
        if (sel.eql(o.e)) flags |= c.ImGuiTreeNodeFlags_Selected;
    }
    c.igPushIDInt(@bitCast(o.e.toBits()));
    defer c.igPopID();
    const indent = @as(f32, @floatFromInt(o.depth)) * c.igGetStyle().*.IndentSpacing;
    if (o.depth > 0) c.igIndentEx(indent);
    defer if (o.depth > 0) c.igUnindentEx(indent);
    const arrow_x = c.igGetCursorScreenPos().x + 0.5 * c.igGetTreeNodeToLabelSpacing();
    if (!o.leaf) c.igSetNextItemOpen(doc.runtimeRowOpen(o.e), c.ImGuiCond_Always);
    const open = c.igTreeNodeEx(label.ptr, flags);
    if (!o.leaf and c.igIsItemToggledOpen()) {
        o.ed.report("fold", doc.setRuntimeRowOpen(.{ .e = o.e, .open = open }));
    } else if (c.igIsItemClicked()) doc.selectRuntime(o.e);
    const lo = c.igGetItemRectMin();
    const mid_y = 0.5 * (lo.y + c.igGetItemRectMax().y);
    const icon = h.iconOf(w, o.e);
    icon.draw(ig.v2(arrow_x + 0.5 * (c.igGetTreeNodeToLabelSpacing() + icon_side), mid_y));
    h.runtime_drawn += 1;
    if (h.runtime_rows_len < h.runtime_rows.len) {
        h.runtime_rows[h.runtime_rows_len] = .{ .e = o.e, .at = .{ .x = lo.x + 70, .y = mid_y }, .arrow = ig.v2(arrow_x, mid_y), .icon = icon, .depth = o.depth };
        h.runtime_rows_len += 1;
    }
    const parent = doc.parentOf(o.e) orelse return;
    if (doc.sidOf(parent) == null) return;
    c.igSameLine();
    var pb: [128]u8 = undefined;
    ig.textColoredf(dim, "under {s}", .{doc.labelOf(&pb, parent)});
}
