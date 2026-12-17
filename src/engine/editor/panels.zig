//! The Hierarchy, Assets, Console and Profiler panels.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const profiler = @import("../profiler.zig");
const ig = @import("ig.zig");
const c = ig.c;
const state = @import("state.zig");
const console = @import("console.zig");
const doc_mod = @import("doc.zig");

const Entity = ecs.Entity;
const Editor = state.Editor;

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const prefab_col = ig.v4(0.5, 0.75, 1.0, 1.0);
const none: usize = std.math.maxInt(usize);

// ---------------------------------------------------------------------------- hierarchy

pub fn hierarchy(ed: *Editor) void {
    if (!c.igBegin("Hierarchy", null, 0)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    const doc = &ed.doc;
    const editable = doc.editable();

    if (!editable) c.igBeginDisabled(true);
    if (c.igButton("+ Entity")) {
        if (doc.createEntity("Entity")) |sid| {
            ed.scroll_hierarchy_to = sid;
            ed.renaming = sid;
            @memcpy(ed.rename_buf[0.."Entity".len], "Entity");
            ed.rename_buf["Entity".len] = 0;
        } else |err| ed.report("create entity", err);
    }
    c.igSameLine();
    const has_sel = doc.selected != null;
    if (!has_sel) c.igBeginDisabled(true);
    if (c.igButton("Duplicate")) {
        if (doc.selected) |s| {
            if (doc.duplicateEntity(s)) |n| ed.scroll_hierarchy_to = n else |err| ed.report("duplicate", err);
        }
    }
    c.igSameLine();
    if (c.igButton("Delete")) {
        if (doc.selected) |s| ed.report("delete", doc.deleteEntity(s));
    }
    if (!has_sel) c.igEndDisabled();
    if (!editable) c.igEndDisabled();

    c.igSetNextItemWidth(-std.math.floatMin(f32));
    _ = c.igInputTextWithHint("##filter", "filter by name or id", &ed.filter_buf, ed.filter_buf.len, 0);
    c.igSeparator();

    if (c.igBeginChild("##tree", ig.v2(0, 0), 0, 0)) {
        drawTree(ed);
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

pub fn payloadPath(pl: *const c.ImGuiPayload) []const u8 {
    const p: [*]const u8 = @ptrCast(pl.Data.?);
    return std.mem.sliceTo(p[0..@intCast(pl.DataSize)], 0);
}

pub fn addPrefab(ed: *Editor, path: []const u8, at: ?@import("../math.zig").Vec2) void {
    const pos = at orelse ed.cam.center;
    if (ed.doc.instantiatePrefab(path, pos)) |sid| {
        ed.scroll_hierarchy_to = sid;
        console.info("added {s} as #{d}", .{ path, sid });
    } else |err| ed.report("add prefab", err);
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

    const filter = std.mem.sliceTo(&ed.filter_buf, 0);
    if (filter.len > 0) {
        for (items, 0..) |it, k| {
            var lb: [128]u8 = undefined;
            const text = doc.labelOf(&lb, it.e);
            if (ig.indexOfIgnoreCase(text, filter) == null) continue;
            _ = row(ed, k, true, false);
        }
        return;
    }
    // Roots: no parent among the listed entities. A subtree is drawn recursively.
    var any_cycle_guard: u32 = 0;
    for (0..n) |k| {
        if (parent[k] != none) continue;
        drawNode(ed, k, first, next, &any_cycle_guard);
    }
}

fn drawNode(ed: *Editor, k: usize, first: []const usize, next: []const usize, guard: *u32) void {
    guard.* += 1;
    if (guard.* > 100_000) return;
    const has_kids = first[k] != none;
    const open = row(ed, k, !has_kids, true);
    if (open and has_kids) {
        var ch = first[k];
        while (ch != none) : (ch = next[ch]) drawNode(ed, ch, first, next, guard);
    }
    if (open and has_kids) c.igTreePop();
}

/// One row. Returns whether a tree node is open (and needs `igTreePop` after its children, which the
/// caller does for nodes with children).
fn row(ed: *Editor, k: usize, leaf: bool, tree: bool) bool {
    const doc = &ed.doc;
    const it = ed.items.items[k];
    const w = doc.world();
    var lb: [160]u8 = undefined;
    const text = doc.labelOf(&lb, it.e);
    var flags: c.ImGuiTreeNodeFlags = c.ImGuiTreeNodeFlags_OpenOnArrow | c.ImGuiTreeNodeFlags_SpanFullWidth | c.ImGuiTreeNodeFlags_DefaultOpen;
    if (leaf) flags |= c.ImGuiTreeNodeFlags_Leaf | c.ImGuiTreeNodeFlags_NoTreePushOnOpen;
    const selected = doc.selected == it.sid;
    if (selected) flags |= c.ImGuiTreeNodeFlags_Selected;
    c.igPushIDInt(@intCast(it.sid));
    defer c.igPopID();

    if (ed.renaming == it.sid) {
        c.igSetNextItemWidth(-std.math.floatMin(f32));
        if (c.igIsWindowAppearing() or true) c.igSetKeyboardFocusHere();
        const done = c.igInputText("##rename", &ed.rename_buf, ed.rename_buf.len, c.ImGuiInputTextFlags_EnterReturnsTrue | c.ImGuiInputTextFlags_AutoSelectAll);
        if (done or c.igIsItemDeactivated()) {
            if (done) ed.report("rename", doc.rename(it.sid, std.mem.sliceTo(&ed.rename_buf, 0)));
            ed.renaming = null;
        }
        return false;
    }

    const is_prefab = w.has(scene.PrefabLink, it.e);
    const is_node = w.has(scene.PrefabChild, it.e);
    var shown: [192]u8 = undefined;
    const label = ig.labelf(&shown, "{s}", .{text});
    if (ed.scroll_hierarchy_to == it.sid) {
        c.igSetScrollHereY(0.5);
        ed.scroll_hierarchy_to = null;
    }
    if (is_prefab or is_node) c.igPushStyleColorImVec4(c.ImGuiCol_Text, prefab_col);
    const open = c.igTreeNodeEx(label.ptr, flags);
    if (is_prefab or is_node) c.igPopStyleColor();
    _ = tree;
    if (c.igIsItemClicked() and !c.igIsItemToggledOpen()) doc.select(it.sid);
    if (c.igIsItemHovered(0) and c.igIsMouseDoubleClicked(0) and doc.editable()) {
        ed.renaming = it.sid;
        const nm = if (w.get(scene.Name, it.e)) |nn| nn.str else "";
        const l = @min(nm.len, ed.rename_buf.len - 1);
        @memcpy(ed.rename_buf[0..l], nm[0..l]);
        ed.rename_buf[l] = 0;
    }
    if (is_prefab or is_node) {
        c.igSameLine();
        ig.textColoredf(dim, "{s}", .{if (is_node) "node" else "prefab"});
    }
    if (c.igBeginPopupContextItemEx("row_menu", c.ImGuiPopupFlags_MouseButtonRight)) {
        doc.select(it.sid);
        const can = doc.editable();
        if (!can) c.igBeginDisabled(true);
        if (c.igMenuItemEx("Rename", "F2", false, true)) ed.renaming = it.sid;
        if (c.igMenuItemEx("Duplicate", "Ctrl+D", false, !is_node)) {
            if (doc.duplicateEntity(it.sid)) |nn| ed.scroll_hierarchy_to = nn else |err| ed.report("duplicate", err);
        }
        if (c.igMenuItemEx("Delete", "Del", false, !is_node)) ed.report("delete", doc.deleteEntity(it.sid));
        if (!can) c.igEndDisabled();
        c.igEndPopup();
    }
    return open;
}

// ---------------------------------------------------------------------------- assets

/// Lists the `.zon` files below the source directory. Paths are relative with `/`.
pub fn scanAssets(ed: *Editor) void {
    for (ed.assets.items) |s| ed.gpa.free(s);
    ed.assets.clearRetainingCapacity();
    const io = std.Io.Threaded.global_single_threaded.io();
    var dir = std.Io.Dir.cwd().openDir(io, ed.opts.source_dir, .{ .iterate = true }) catch {
        console.warn("cannot list {s}", .{ed.opts.source_dir});
        return;
    };
    defer dir.close(io);
    var walker = dir.walk(ed.gpa) catch return;
    defer walker.deinit();
    while (walker.next(io) catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".zon")) continue;
        const copy = ed.gpa.dupe(u8, entry.path) catch continue;
        for (copy) |*ch| if (ch.* == '\\') {
            ch.* = '/';
        };
        ed.assets.append(ed.gpa, copy) catch {
            ed.gpa.free(copy);
            continue;
        };
    }
    std.mem.sort([]u8, ed.assets.items, {}, struct {
        fn lt(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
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
    const can_add = sel != null and std.mem.startsWith(u8, ed.assets.items[sel.?], "prefabs/") and ed.doc.editable();
    if (!can_add) c.igBeginDisabled(true);
    if (c.igButton("Add to scene")) addPrefab(ed, ed.assets.items[sel.?], null);
    if (!can_add) c.igEndDisabled();
    c.igSameLine();
    ig.textColoredf(dim, "{s}   drag a prefab into the Scene view or the Hierarchy", .{ed.opts.source_dir});
    c.igSeparator();

    var last_dir: []const u8 = "";
    var open_dir = true;
    for (ed.assets.items, 0..) |path, i| {
        const slash = std.mem.indexOfScalar(u8, path, '/');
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
        const is_prefab = std.mem.startsWith(u8, path, "prefabs/");
        const is_scene_file = std.mem.eql(u8, path, ed.opts.scene_path);
        c.igPushIDInt(@intCast(i));
        const label = ig.labelf(&lb, "{s}{s}", .{ name, if (is_scene_file) "   (open)" else "" });
        if (c.igSelectableEx(label.ptr, sel == i, c.ImGuiSelectableFlags_AllowDoubleClick, ig.v2(0, 0))) {
            ed.selected_asset = i;
            if (c.igIsMouseDoubleClicked(0) and is_prefab and ed.doc.editable()) addPrefab(ed, path, null);
        }
        if (is_prefab and c.igBeginDragDropSource(0)) {
            var pb: [256]u8 = @splat(0);
            @memcpy(pb[0..path.len], path);
            _ = c.igSetDragDropPayload("PREFAB", &pb, path.len + 1, 0);
            ig.textf("{s}", .{path});
            c.igEndDragDropSource();
        }
        c.igPopID();
    }
    if (ed.assets.items.len > 0 and last_dir.len > 0 and open_dir) c.igTreePop();
}

// ---------------------------------------------------------------------------- console

pub fn consolePanel(ed: *Editor) void {
    if (!c.igBegin("Console", null, 0)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    if (c.igButton("Clear")) console.clear();
    inline for (.{ .{ "Info", 1 }, .{ "Warnings", 2 }, .{ "Errors", 4 } }) |lv| {
        c.igSameLine();
        var on = (ed.log_level_mask & lv[1]) != 0;
        if (c.igCheckbox(lv[0], &on)) ed.log_level_mask = if (on) ed.log_level_mask | lv[1] else ed.log_level_mask & ~@as(u8, lv[1]);
    }
    c.igSeparator();
    if (c.igBeginChild("##log", ig.v2(0, 0), 0, c.ImGuiWindowFlags_HorizontalScrollbar)) {
        for (0..console.len()) |i| {
            const l = console.at(i);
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
        if (ed.log_serial != console.serial) {
            ed.log_serial = console.serial;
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
