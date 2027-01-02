//! The Inspector panel: every registered component of the selected entity, drawn from the registry's
//! `Field` tree. A widget edits the component's bytes in place; the panel then hands the change to
//! the document (`Doc.commitSelection`), which records it for undo and calls the game's `finalize`.
const ecs = @import("../ecs/ecs.zig");
const ig = @import("ig.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const scene3 = @import("scene3.zig");
const std = @import("std");
const c = ig.c;
const fields = @import("fields.zig");
const widgets = @import("widgets.zig");

const Entity = ecs.Entity;
const Editor = @import("Editor.zig");
const FieldRows = @import("FieldRows.zig");
const GraphPanel = @import("GraphPanel.zig");
const Mesh3D = @import("../render3d/components.zig").Mesh3D;
const model_import = @import("../render3d/model_import.zig");
const render3d_assets = @import("../render3d/assets.zig");
const RunAssets = @import("../Assets.zig");
const SurfaceMaterial = @import("../render3d/components.zig").SurfaceMaterial;
const Inspector = @This();

const accent = ig.v4(1.0, 0.72, 0.25, 1.0);
const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
pub const unread_col = ig.v4(1.0, 0.45, 0.4, 1.0);
const bad = unread_col;
const prefab_block_ids: usize = 4096;

/// Where the last frame drew the "Add component..." button and the entries of its list (by registry
/// index), and the instance buttons, as centre points, for tests that click them. Zero when not drawn.
add_button: c.ImVec2 = .{ .x = 0, .y = 0 },
apply_button: c.ImVec2 = .{ .x = 0, .y = 0 },
revert_button: c.ImVec2 = .{ .x = 0, .y = 0 },
add_option: [128]c.ImVec2 = @splat(.{ .x = 0, .y = 0 }),
/// Where the last frame drew the pickers, for tests that click them: `pick:<Component>.<field>` is
/// the list of a field with the `pick` hint (`[i]` for an element) and
/// `pick_text:<Component>.<field>:<text>` the text it shows while closed, `entity:` and `variant:` the
/// lists of an entity and a union field, `bits:` the one of a bit set, `list:` the row that opens an
/// array or slice; while a list is open,
/// `opt:<name>` is each choice, `bit:<n>` each checkbox and `filter` the text box.
marks: widgets.State = .{},
/// While set, every widget label reports the ID it has in the current ID stack, so a test can
/// find two widgets of one frame that share one (`id_check.zig`). Null in the editor.
id_probe: ?*IdProbe = null,
scroll_to: [32:0]u8 = @splat(0),
entity_filter: [64:0]u8 = @splat(0),
popup_text: [160:0]u8 = @splat(0),
import_model: [256]u8 = undefined,
import_model_len: usize = 0,
import_draft: model_import.Settings = .{},

pub inline fn lbl(ins: *const Inspector, label: [:0]const u8) [*c]const u8 {
    if (ins.id_probe) |p| p.note(label, c.igGetID(label.ptr));
    return label.ptr;
}

pub const IdProbe = struct {
    gpa: std.mem.Allocator,
    seen: std.AutoHashMapUnmanaged(c.ImGuiID, Where) = .empty,
    duplicates: u32 = 0,
    first: [320]u8 = undefined,
    first_len: usize = 0,
    comp: []const u8 = "",
    path: []const u8 = "",

    pub const Where = struct { text: [96]u8 = undefined, len: usize = 0 };

    pub fn deinit(p: *IdProbe) void {
        p.seen.deinit(p.gpa);
    }

    pub fn beginFrame(p: *IdProbe) void {
        p.seen.clearRetainingCapacity();
    }

    fn note(p: *IdProbe, label: []const u8, id: c.ImGuiID) void {
        var w: Where = .{};
        const t = std.mem.print(&w.text, "{s}.{s} {s}", .{ p.comp, p.path, label }) catch &w.text;
        w.len = t.len;
        const got = p.seen.getOrPut(p.gpa, id) catch return;
        if (!got.found_existing) {
            got.value_ptr.* = w;
            return;
        }
        p.duplicates += 1;
        if (p.first_len == 0) {
            const msg = std.mem.print(&p.first, "[{s}] and [{s}] share ID {x}", .{ got.value_ptr.text[0..got.value_ptr.len], w.text[0..w.len], id }) catch &p.first;
            p.first_len = msg.len;
        }
    }
};

pub fn draw(ui: *Inspector, ed: *Editor) void {
    ui.add_button = .{ .x = 0, .y = 0 };
    ui.apply_button = .{ .x = 0, .y = 0 };
    ui.revert_button = .{ .x = 0, .y = 0 };
    ui.add_option = @splat(.{ .x = 0, .y = 0 });
    ui.marks.begin();
    if (!ed.beginPanel(.{ .panel = .inspector })) return;
    defer c.igEnd();
    const doc = &ed.doc;
    if (doc.runtimeSelected()) |runtime| return ui.drawRuntime(ed, runtime);
    const sid = doc.primary() orelse {
        ig.textColoredf(dim, "Nothing selected", .{});
        return;
    };
    const e = doc.entity(sid) orelse {
        ig.textColoredf(dim, "Entity #{d} is gone", .{sid});
        return;
    };
    const w = doc.world();
    const editable = doc.editable();
    const reloads = doc.reloads;

    var name_buf: [128:0]u8 = @splat(0);
    if (w.get(scene.Name, e)) |n| {
        const l = @min(n.str.len, name_buf.len - 1);
        @memcpy(name_buf[0..l], n.str[0..l]);
    }
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    c.igSetNextItemWidth(-60);
    if (c.igInputTextWithHint(ui.lbl("##name"), "name", &name_buf, name_buf.len, c.ImGuiInputTextFlags_EnterReturnsTrue)) {
        ed.report("rename", doc.rename(sid, std.mem.sliceTo(&name_buf, 0)));
    }
    c.igSameLine();
    ig.textColoredf(dim, "#{d}", .{sid});
    if (!editable) c.igEndDisabled();
    if (doc.reloads != reloads) return;
    if (doc.placeholderOf(e)) |held| return ui.drawPlaceholder(.{ .ed = ed, .sid = sid, .held = held, .editable = editable });
    const many = doc.selection.items.len > 1;
    if (many) {
        ig.textColoredf(accent, "{d} entities selected", .{doc.selection.items.len});
        ui.marks.mark("many", .{});
        if (c.igIsItemHovered(0)) c.igSetTooltip("The values are those of the entity selected last. An edit goes to every selected entity that has the component.");
    }

    var removed: scene.EntrySet = .{};
    const instance = if (many) null else w.get(scene.PrefabLink, e);
    const tree_node = if (many) null else w.get(scene.PrefabChild, e);
    if (instance) |link| {
        ig.textColoredf(ig.v4(0.5, 0.75, 1.0, 1.0), "Instance of: {s}", .{link.path});
        if (scene.chainOf(w, doc.refs().prefabs, e)) |chain| {
            if (chain.len > 1) {
                c.igSameLine();
                ig.textColoredf(dim, "(based on {d} more)", .{chain.len - 1});
                if (c.igIsItemHovered(0)) {
                    if (c.igBeginTooltip()) {
                        for (chain) |p| ig.textf("{s}", .{p});
                        c.igEndTooltip();
                    }
                }
            }
        } else |err| ig.textColoredf(dim, "(prefab chain: {s})", .{@errorName(err)});
        removed = scene.removedOf(w, doc.refs().prefabs, e) catch .{};
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (!editable) c.igBeginDisabled(true);
        const apply_pressed = c.igSmallButton("Apply to scene file");
        ui.apply_button = ig.itemCentre();
        if (apply_pressed) ed.report("apply to scene file", doc.applyInstance(sid));
        if (c.igIsItemHovered(0)) c.igSetTooltip("Write this instance's values into the scene file. Every instance of it changes.");
        c.igSameLine();
        const revert_pressed = c.igSmallButton("Revert to scene file");
        ui.revert_button = ig.itemCentre();
        if (revert_pressed) ed.report("revert to scene file", doc.revertInstance(sid));
        if (c.igIsItemHovered(0)) c.igSetTooltip("Drop every override of this instance (its position stays).");
        if (!editable) c.igEndDisabled();
        const open_pressed = c.igSmallButton("Open scene in a tab");
        ui.marks.mark("open_scene", .{});
        if (open_pressed) ed.tabs.request(ed, link.path);
        if (c.igIsItemHovered(0)) c.igSetTooltip("Open the scene file in its own tab.");
    } else if (tree_node) |pc| {
        ig.textColoredf(ig.v4(0.5, 0.75, 1.0, 1.0), "Node {d} of a scene file", .{pc.node});
        removed = scene.removedOf(w, doc.refs().prefabs, e) catch .{};
    }
    if (doc.reloads != reloads) return;

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    if (c.igButton("Duplicate")) ed.hierarchy.duplicateSelection(ed);
    c.igSameLine();
    if (c.igButton("Delete")) ed.report("delete", doc.deleteEntities(doc.selection.items));
    if (!editable) c.igEndDisabled();
    if (doc.reloads != reloads) return;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    if (c.igButton("Add component...")) _ = c.igOpenPopup("add_component", 0);
    ui.add_button = ig.itemCentre();
    if (c.igBeginPopup("add_component", 0)) {
        var lb: [256]u8 = undefined;
        ui.filterBox();
        const filter = std.mem.sliceTo(&ui.entity_filter, 0);
        var any = false;
        var group: []const u8 = scene.own_group;
        picked: while (true) {
            var header = false;
            for (doc.reg.entries, 0..) |*en, i| {
                if (!std.mem.eql(u8, en.group, group) or !profile.visible(en.dims)) continue;
                if (filter.len > 0 and ig.indexOfIgnoreCase(en.name, filter) == null) continue;
                any = true;
                if (!header) {
                    c.igSeparatorText(ig.labelf(&lb, "{s}", .{group}).ptr);
                    header = true;
                }
                const present = for (doc.selection.items) |other| {
                    const oe = doc.entity(other) orelse continue;
                    if (doc.offersAdd(oe, i)) break false;
                } else true;
                // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
                if (present) c.igBeginDisabled(true);
                var needs: scene.Notes = .{};
                fields.needNotes(.{ .reg = doc.reg, .w = w, .en = en, .out = &needs });
                const need = if (needs.len > 0) needs.all()[0].message() else "";
                const hit = c.igSelectable(ig.labelf(&lb, "{s}{s}{s}{s}", .{ en.name, if (present) "  (present)" else "", if (need.len > 0) "  " else "", need }).ptr);
                if (present) c.igEndDisabled();
                ui.marks.mark("add:{s}", .{en.name});
                if (i < ui.add_option.len) ui.add_option[i] = ig.itemCentre();
                if (hit) {
                    ed.report("add component", doc.addComponent(.{ .ids = doc.selection.items, .comp = en.name }));
                    break :picked;
                }
            }
            var next: ?[]const u8 = null;
            for (doc.reg.entries) |*en| {
                if (std.mem.eql(u8, en.group, scene.own_group)) continue;
                if (!std.mem.eql(u8, group, scene.own_group) and !std.mem.lessThan(u8, group, en.group)) continue;
                if (next == null or std.mem.lessThan(u8, en.group, next.?)) next = en.group;
            }
            group = next orelse break;
        }
        if (!any) ig.textColoredf(dim, "no component matches", .{});
        c.igEndPopup();
    }
    if (!editable) c.igEndDisabled();
    if (doc.reloads != reloads) return;
    c.igSeparator();

    if (!editable) ig.textColoredf(dim, "The game is running: values are live, edits are off.", .{});

    const prefab_node = w.has(scene.PrefabLink, e) or w.has(scene.PrefabChild, e);
    for (doc.reg.entries, 0..) |*en, i| {
        const shared = for (doc.selection.items) |other| {
            const oe = doc.entity(other) orelse continue;
            if (!w.hasId(oe, doc.reg.ids[i])) break false;
        } else true;
        if (!shared) continue;
        ui.drawComponent(.{ .ed = ed, .sid = sid, .e = e, .entry = i, .en = en, .prefab_node = prefab_node, .editable = editable });
        if (doc.reloads != reloads) return;
    }
    if (many) return;
    const unread: []const scene.Unread.Block = if (doc.unreadOf(e)) |u| u.blocks else &.{};
    for (unread, 0..) |b, i| {
        ui.drawUnread(.{ .ed = ed, .sid = sid, .index = i, .block = b, .prefab_file = null, .editable = editable });
        if (doc.reloads != reloads) return;
    }
    const node = doc.nodeOf(e) orelse return;
    for (node.node.unread, 0..) |layer, i| {
        const file = node.node.sources[layer.source];
        ui.drawUnread(.{ .ed = ed, .sid = sid, .index = i, .block = layer.block, .prefab_file = file, .editable = editable and doc.isPrefabTab() and std.mem.eql(u8, file, doc.activePath()) });
        if (doc.reloads != reloads) return;
    }
    var any_removed = false;
    for (doc.reg.entries, 0..) |*en, i| {
        if (!removed.has(i)) continue;
        if (!any_removed) {
            c.igSeparatorText("Removed from the scene file");
            any_removed = true;
        }
        var lb: [96]u8 = undefined;
        ig.textColoredf(dim, "{s}", .{en.name});
        c.igSameLine();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (!editable) c.igBeginDisabled(true);
        if (c.igSmallButton(ig.labelf(&lb, "Restore##{s}", .{en.name}).ptr)) ed.report("restore", doc.restoreComponent(sid, en.name));
        if (!editable) c.igEndDisabled();
        if (doc.reloads != reloads) return;
    }
}

fn drawRuntime(ui: *Inspector, ed: *Editor, e: Entity) void {
    const doc = &ed.doc;
    const w = doc.world();
    var nb: [32]u8 = undefined;
    ig.textf("{s}", .{doc.runtimeLabel(&nb, e)});
    ui.marks.mark("runtime", .{});
    if (w.has(scene.Name, e)) {
        c.igSameLine();
        ig.textColoredf(dim, "entity {d}", .{e.index});
    }
    c.igPushTextWrapPos(0);
    ig.textColoredf(dim, "The game made this entity and the scene does not hold it: values are live, edits are off, and Save does not write it.", .{});
    c.igPopTextWrapPos();
    c.igSeparator();
    for (doc.reg.entries, 0..) |*en, i| {
        const live = w.componentBytes(e, doc.reg.ids[i]) orelse continue;
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        var hb: [128]u8 = undefined;
        const open = c.igCollapsingHeader(ig.labelf(&hb, "{s}###hdr", .{en.name}).ptr, c.ImGuiTreeNodeFlags_DefaultOpen);
        ui.marks.mark("header:{s}", .{en.name});
        if (!open) continue;
        if (en.fields.fields.len == 0) {
            ig.textColoredf(dim, "(no fields)", .{});
            continue;
        }
        var ctx: FieldRows = .{ .ed = ed, .sid = 0, .e = e, .entry = i, .prefab = false, .readonly = true, .parent = &en.fields, .parent_bytes = live, .component = live };
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.igBeginDisabled(true);
        ctx.drawFieldTable(en, live);
        c.igEndDisabled();
    }
}

fn rawText(text: []const u8) void {
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    c.igBeginDisabled(true);
    var indent: usize = std.math.maxInt(usize);
    var rest = std.mem.splitScalar(u8, text, '\n');
    _ = rest.first();
    while (rest.next()) |line| indent = @min(indent, line.len - std.mem.trimStart(u8, line, " ").len);
    var lines = std.mem.splitScalar(u8, text, '\n');
    ig.textf("{s}", .{lines.first()});
    while (lines.next()) |line| ig.textf("{s}", .{line[indent..]});
    c.igEndDisabled();
}

fn fixBox(ui: *Inspector, ok: [:0]const u8) bool {
    if (c.igIsWindowAppearing()) c.igSetKeyboardFocusHere();
    c.igSetNextItemWidth(320);
    const enter = c.igInputText("##fix", &ui.popup_text, ui.popup_text.len, c.ImGuiInputTextFlags_EnterReturnsTrue | c.ImGuiInputTextFlags_AutoSelectAll);
    const pressed = c.igButton(ok.ptr) or enter;
    if (pressed) c.igCloseCurrentPopup();
    return pressed;
}

fn setFix(ui: *Inspector, text: []const u8) void {
    const n = @min(text.len, ui.popup_text.len - 1);
    @memcpy(ui.popup_text[0..n], text[0..n]);
    ui.popup_text[n] = 0;
}

fn drawUnread(ui: *Inspector, o: struct { ed: *Editor, sid: u32, index: usize, block: scene.Unread.Block, prefab_file: ?[]const u8, editable: bool }) void {
    const doc = &o.ed.doc;
    const b = o.block;
    const key: []const u8 = if (o.prefab_file == null) "unread" else "prefab_unread";
    c.igPushIDInt(@intCast(doc.reg.entries.len + (if (o.prefab_file == null) 0 else prefab_block_ids) + o.index));
    defer c.igPopID();
    const what: []const u8 = switch (b.kind) {
        .component => if (doc.entryIndex(b.name) != null) "does not read" else "unknown component",
        .remove => "removes an unknown component",
    };
    var hb: [200]u8 = undefined;
    c.igPushStyleColorImVec4(c.ImGuiCol_Text, bad);
    const open = c.igCollapsingHeader(ig.labelf(&hb, "{s}  ({s}{s}{s})###hdr", .{ b.name, what, if (o.prefab_file != null) ", in " else "", o.prefab_file orelse "" }).ptr, c.ImGuiTreeNodeFlags_DefaultOpen);
    c.igPopStyleColor();
    ui.marks.mark("{s}:{d}", .{ key, o.index });
    if (ui.scroll_to[0] != 0 and std.mem.eql(u8, std.mem.sliceTo(&ui.scroll_to, 0), b.name)) {
        c.igSetScrollHereY(0.0);
        ui.scroll_to[0] = 0;
    }
    if (!open) return;
    c.igPushTextWrapPos(0);
    ig.textColoredf(bad, "{s}", .{b.why});
    c.igPopTextWrapPos();
    if (b.text.len > 0) rawText(b.text);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!o.editable) c.igBeginDisabled(true);
    const remove = ui.marks.smallButton("{s}:remove:{d}", .{ key, o.index }, "Remove");
    if (c.igIsItemHovered(0)) c.igSetTooltip(if (o.prefab_file == null) "Take this block out of the scene. Save then writes the file without it." else "Take this block out of the prefab file, which is written at once.");
    var rename = false;
    if (b.kind == .component) {
        c.igSameLine();
        if (ui.marks.smallButton("{s}:rename:{d}", .{ key, o.index }, "Rename to...")) {
            ui.setFix(b.name);
            _ = c.igOpenPopup("rename_unread", 0);
        }
        if (c.igIsItemHovered(0)) c.igSetTooltip("Give the block the name the component has now. Its values stay as they are.");
        if (c.igBeginPopup("rename_unread", 0)) {
            c.igTextUnformatted("The component's name in the game");
            rename = ui.fixBox("Rename");
            c.igEndPopup();
        }
    }
    if (!o.editable) c.igEndDisabled();
    const name = std.mem.sliceTo(&ui.popup_text, 0);
    if (remove) o.ed.report("remove block", if (o.prefab_file == null) doc.removeUnread(o.sid, o.index) else doc.removePrefabUnread(o.sid, o.index));
    if (rename) o.ed.report("rename block", if (o.prefab_file == null) doc.renameUnread(o.sid, o.index, name) else doc.renamePrefabUnread(o.sid, o.index, name));
}

fn drawPlaceholder(ui: *Inspector, o: struct { ed: *Editor, sid: u32, held: scene.Unread.Placeholder, editable: bool }) void {
    const doc = &o.ed.doc;
    ig.textColoredf(bad, "Prefab did not load: {s}", .{o.held.path});
    c.igPushTextWrapPos(0);
    ig.textColoredf(bad, "{s}", .{o.held.why});
    ig.textColoredf(dim, "This entity stands in for the instance. Save writes its block back as the scene file has it.", .{});
    c.igPopTextWrapPos();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!o.editable) c.igBeginDisabled(true);
    if (ui.marks.button("placeholder:path", .{}, "Prefab path...")) {
        ui.setFix(o.held.path);
        _ = c.igOpenPopup("placeholder_path", 0);
    }
    var repath = false;
    if (c.igBeginPopup("placeholder_path", 0)) {
        c.igTextUnformatted("File below the source folder");
        repath = ui.fixBox("Set");
        c.igEndPopup();
    }
    c.igSameLine();
    const delete = c.igButton("Delete");
    if (!o.editable) c.igEndDisabled();
    c.igSeparatorText("Kept from the scene file");
    inline for (.{ "remove", "components", "removed_children", "children" }) |key| {
        if (@field(o.held, key)) |text| {
            ig.textColoredf(dim, "." ++ key ++ " =", .{});
            rawText(text);
        }
    }
    if (repath) o.ed.report("set prefab path", doc.setPlaceholderPrefab(o.sid, std.mem.sliceTo(&ui.popup_text, 0)));
    if (delete) o.ed.report("delete", doc.deleteEntities(&.{o.sid}));
}

fn drawComponent(ui: *Inspector, args: struct { ed: *Editor, sid: u32, e: Entity, entry: usize, en: *const scene.Entry, prefab_node: bool, editable: bool }) void {
    const doc = &args.ed.doc;
    const w = doc.world();
    const reloads = doc.reloads;
    const driven = doc.isDriven(args.e, args.entry);
    const derived = driven or doc.isDerived(args.e, args.entry);
    var origin_kind: ?scene.OriginKind = null;
    if (args.prefab_node) {
        if (scene.originOf(w, doc.refs().prefabs, args.e, args.entry, "")) |o| origin_kind = o.kind else |_| {
            origin_kind = null;
        }
    }
    const added = origin_kind != null and origin_kind.? == .added;
    const overridden = origin_kind != null and (origin_kind.? == .overridden or added);

    c.igPushIDInt(@intCast(args.entry));
    defer c.igPopID();
    var hb: [128]u8 = undefined;
    const suffix: []const u8 = if (driven) "  (placed by the camera rig)" else if (derived) "  (derived)" else if (added) "  (added)" else if (overridden) "  (overridden)" else "";
    if (overridden) c.igPushStyleColorImVec4(c.ImGuiCol_Text, accent);
    const open = c.igCollapsingHeader(ig.labelf(&hb, "{s}{s}###hdr", .{ args.en.name, suffix }).ptr, c.ImGuiTreeNodeFlags_DefaultOpen);
    if (overridden) c.igPopStyleColor();
    ui.marks.mark("header:{s}", .{args.en.name});
    if (ui.scroll_to[0] != 0 and std.mem.eql(u8, std.mem.sliceTo(&ui.scroll_to, 0), args.en.name)) {
        c.igSetScrollHereY(0.0);
        ui.scroll_to[0] = 0;
    }

    if (c.igBeginPopupContextItemEx("comp_menu", c.ImGuiPopupFlags_MouseButtonRight)) {
        const can_edit = args.editable and !derived;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Copy component values", null, false, true)) args.ed.report("copy component", doc.copyComponent(.{ .sid = args.sid, .comp = args.en.name }));
        ui.marks.mark("copy:{s}", .{args.en.name});
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (!can_edit) c.igBeginDisabled(true);
        const holds_this = if (doc.copiedComponent()) |name| std.mem.eql(u8, name, args.en.name) else false;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Paste component values", null, false, holds_this)) args.ed.report("paste component", doc.pasteComponent(doc.selection.items));
        ui.marks.mark("paste:{s}", .{args.en.name});
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Remove component", null, false, true)) args.ed.report("remove component", doc.removeComponent(.{ .ids = doc.selection.items, .comp = args.en.name }));
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Revert to scene file", null, false, overridden and !added)) args.ed.report("revert", doc.revert(args.sid, args.en.name, ""));
        if (!can_edit) c.igEndDisabled();
        c.igEndPopup();
    }
    if (!open or doc.reloads != reloads) return;
    const live = w.componentBytes(args.e, doc.reg.ids[args.entry]) orelse return;
    if (args.en.fields.fields.len == 0) {
        ig.textColoredf(dim, "(no fields)", .{});
        return;
    }
    var others: std.ArrayList([]const u8) = .empty;
    defer others.deinit(args.ed.gpa);
    for (doc.selection.items) |other| {
        const oe = doc.entity(other) orelse continue;
        if (oe.eql(args.e)) continue;
        const theirs = w.componentBytes(oe, doc.reg.ids[args.entry]) orelse continue;
        if (args.editable and !doc.isDerived(oe, args.entry)) {
            if (args.en.toFile) |f| f(theirs);
        }
        others.append(args.ed.gpa, theirs) catch return;
    }
    var ctx: FieldRows = .{ .ed = args.ed, .sid = args.sid, .e = args.e, .entry = args.entry, .prefab = args.prefab_node and !added, .readonly = derived or !args.editable, .parent = &args.en.fields, .parent_bytes = live, .component = live, .others = others.items };
    if (!ctx.readonly) {
        if (args.en.toFile) |f| f(live);
    }
    const before = doc.takeBefore(args.e, args.entry) catch return;
    defer doc.freeBytes(before);

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (ctx.readonly) c.igBeginDisabled(true);
    ctx.drawFieldTable(args.en, live);
    if (comptime profile.has3d) {
        if (ui.meshSurfaces(.{ .ed = args.ed, .e = args.e, .entry = args.entry })) ctx.changed = true;
        if (ui.meshNodes(.{ .ed = args.ed, .e = args.e, .entry = args.entry })) ctx.changed = true;
    }
    if (ctx.readonly) c.igEndDisabled();
    var notes: scene.Notes = .{};
    args.ed.navigation.sync(&args.ed.doc);
    fields.notesOf(args.en, w, args.e, &notes);
    fields.pickNotes(.{ .reg = doc.reg, .w = w, .e = args.e, .en = args.en, .bytes = live, .out = &notes });
    fields.needNotes(.{ .reg = doc.reg, .w = w, .en = args.en, .out = &notes });
    for (notes.all()) |*row| {
        ig.textColoredf(if (row.ok) dim else ig.v4(1, 0.3, 0.3, 1), "{s}", .{row.message()});
    }
    args.ed.navigation.inspectorControls(args.ed, args.entry);
    if (comptime profile.has3d) scene3.probeControls(.{ .doc = &args.ed.doc, .e = args.e, .entry = args.entry, .marks = &ui.marks });
    if (comptime profile.has3d) ui.meshMaterial(.{ .ed = args.ed, .e = args.e, .entry = args.entry });
    if (comptime profile.has3d) ui.modelImport(.{ .ed = args.ed, .e = args.e, .entry = args.entry, .editable = args.editable });
    args.ed.sheet_editor.inspectorControls(.{ .ed = args.ed, .sid = args.sid, .e = args.e, .entry = args.entry, .editable = args.editable and !derived });

    if (ctx.changed and doc.reloads == reloads) {
        if (args.en.fromFile) |f| f(live);
        const active = c.igIsAnyItemActive();
        var lb: [64]u8 = undefined;
        doc.commitSelection(.{ .entry = args.entry, .before = before, .merge = active, .label = ig.labelf(&lb, "Edit {s}", .{args.en.name}) }) catch |err| doc.opts.console.err("edit: {s}", .{@errorName(err)});
    }
}

fn meshSurfaces(ui: *Inspector, o: struct { ed: *Editor, e: Entity, entry: usize }) bool {
    const doc = &o.ed.doc;
    if (!std.mem.eql(u8, doc.reg.entries[o.entry].name, "Mesh3D")) return false;
    const mesh = doc.world().get(Mesh3D, o.e) orelse return false;
    const loaded = RunAssets.of(doc.world()) orelse return false;
    if (mesh.rt.asset == render3d_assets.invalid or !loaded.models.alive(mesh.rt.asset)) return false;
    const md = &loaded.models.get(mesh.rt.asset).model;
    const hint = &(scene.locate(&doc.reg.entries[o.entry].fields, "material") orelse return false).field.hint;
    var lb: [64]u8 = undefined;
    const open = c.igTreeNodeEx(ig.labelf(&lb, "Surfaces  [{d}]###surfaces", .{md.materials.len}).ptr, c.ImGuiTreeNodeFlags_DefaultOpen);
    ui.marks.mark("surfaces", .{});
    if (!open) return false;
    defer c.igTreePop();
    var changed = false;
    for (0..md.materials.len) |i| {
        var nb: [24]u8 = undefined;
        const name = md.surfaceName(i, &nb);
        const seen = for (0..i) |k| {
            var kb: [24]u8 = undefined;
            if (std.mem.eql(u8, md.surfaceName(k, &kb), name)) break true;
        } else false;
        if (seen) continue;
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        const named = SurfaceMaterial.find(mesh.materials, name);
        const shown = named orelse mesh.material;
        var vb: [320]u8 = undefined;
        const value = if (shown.len == 0) "the pass's material" else shown;
        ig.textf("{s}", .{name});
        c.igSameLine();
        if (named != null) ig.textColoredf(accent, "{s}", .{value}) else ig.textColoredf(dim, "{s}", .{ig.labelf(&vb, "{s} (entity's)", .{value})});
        c.igSameLine();
        if (c.igSmallButton("...")) _ = c.igOpenPopup("pick_surface", 0);
        ui.marks.mark("surface:{s}", .{name});
        if (c.igIsItemHovered(0)) c.igSetTooltip("Choose the material of this surface. (none) gives it the entity's material.");
        if (c.igBeginPopup("pick_surface", 0)) {
            if (o.ed.assets.pick(o.ed, .material, hint, named orelse "")) |chosen| {
                changed = setSurface(.{ .ed = o.ed, .mesh = mesh, .surface = name, .material = if (chosen.len == 0) null else chosen }) or changed;
                c.igCloseCurrentPopup();
            }
            c.igEndPopup();
        }
    }
    for (mesh.materials) |sm| {
        const held = for (0..md.materials.len) |i| {
            var nb: [24]u8 = undefined;
            if (std.mem.eql(u8, md.surfaceName(i, &nb), sm.surface)) break true;
        } else false;
        if (held) continue;
        ig.textColoredf(bad, "{s}: the model has no such surface", .{sm.surface});
        c.igSameLine();
        var kb: [96]u8 = undefined;
        c.igPushID(ig.labelf(&kb, "gone:{s}", .{sm.surface}).ptr);
        defer c.igPopID();
        if (ui.marks.smallButton("surface_remove:{s}", .{sm.surface}, "Remove")) {
            changed = setSurface(.{ .ed = o.ed, .mesh = mesh, .surface = sm.surface, .material = null }) or changed;
            break;
        }
    }
    return changed;
}

fn meshNodes(ui: *Inspector, o: struct { ed: *Editor, e: Entity, entry: usize }) bool {
    const doc = &o.ed.doc;
    if (!std.mem.eql(u8, doc.reg.entries[o.entry].name, "Mesh3D")) return false;
    const mesh = doc.world().get(Mesh3D, o.e) orelse return false;
    const loaded = RunAssets.of(doc.world()) orelse return false;
    if (mesh.rt.asset == render3d_assets.invalid or !loaded.models.alive(mesh.rt.asset)) return false;
    const md = &loaded.models.get(mesh.rt.asset).model;
    var lb: [64]u8 = undefined;
    const open = c.igTreeNodeEx(ig.labelf(&lb, "Nodes  [{d}]###nodes", .{md.nodes.len}).ptr, 0);
    ui.marks.mark("nodes", .{});
    if (!open) return false;
    defer c.igTreePop();
    const gpa = o.ed.gpa;
    const n = md.nodes.len;
    const first = gpa.alloc(i32, n) catch return false;
    defer gpa.free(first);
    const next = gpa.alloc(i32, n) catch return false;
    defer gpa.free(next);
    @memset(first, -1);
    @memset(next, -1);
    var roots: i32 = -1;
    var i = n;
    while (i > 0) {
        i -= 1;
        const p = md.nodes[i].parent;
        const head = if (p >= 0) &first[@intCast(p)] else &roots;
        next[i] = head.*;
        head.* = @intCast(i);
    }
    var stack: std.ArrayList(struct { node: i32, depth: u32 }) = .empty;
    defer stack.deinit(gpa);
    var at = roots;
    while (at >= 0) : (at = next[@intCast(at)]) stack.append(gpa, .{ .node = at, .depth = 0 }) catch return false;
    std.mem.reverse(@TypeOf(stack.items[0]), stack.items);
    var changed = false;
    while (stack.pop()) |top| {
        const ni: usize = @intCast(top.node);
        var kids: std.ArrayList(i32) = .empty;
        defer kids.deinit(gpa);
        var k = first[ni];
        while (k >= 0) : (k = next[@intCast(k)]) kids.append(gpa, k) catch return changed;
        var ki = kids.items.len;
        while (ki > 0) {
            ki -= 1;
            stack.append(gpa, .{ .node = kids.items[ki], .depth = top.depth + 1 }) catch return changed;
        }
        var nb: [24]u8 = undefined;
        const name = md.nodeName(ni, &nb);
        const named = for (mesh.hidden_nodes) |h| {
            if (std.mem.eql(u8, h, name)) break true;
        } else false;
        const under_hidden = !named and md.hides(mesh.hidden_nodes, @intCast(ni));
        c.igPushIDInt(@intCast(ni));
        defer c.igPopID();
        const indent = 14 * @as(f32, @floatFromInt(top.depth));
        if (indent > 0) c.igIndentEx(indent);
        var cb: [96]u8 = undefined;
        if (under_hidden) c.igPushStyleColorImVec4(c.ImGuiCol_Text, dim);
        if (ui.marks.checkbox("node:{s}", .{name}, ig.labelf(&cb, "{s}", .{name}), !named)) |shown| {
            changed = setHidden(.{ .ed = o.ed, .mesh = mesh, .node = name, .hidden = !shown }) or changed;
        }
        if (under_hidden) c.igPopStyleColor();
        if (indent > 0) c.igUnindentEx(indent);
        if (changed) return true;
    }
    for (mesh.hidden_nodes) |h| {
        const held = for (0..n) |ni| {
            var nb: [24]u8 = undefined;
            if (std.mem.eql(u8, md.nodeName(ni, &nb), h)) break true;
        } else false;
        if (held) continue;
        ig.textColoredf(bad, "{s}: the model has no such node", .{h});
        c.igSameLine();
        var kb: [96]u8 = undefined;
        c.igPushID(ig.labelf(&kb, "gone:{s}", .{h}).ptr);
        defer c.igPopID();
        if (ui.marks.smallButton("node_remove:{s}", .{h}, "Remove")) return setHidden(.{ .ed = o.ed, .mesh = mesh, .node = h, .hidden = false });
    }
    return changed;
}

fn setHidden(o: struct { ed: *Editor, mesh: *Mesh3D, node: []const u8, hidden: bool }) bool {
    const doc = &o.ed.doc;
    const pool = doc.pool.allocator();
    var n: usize = 0;
    for (o.mesh.hidden_nodes) |h| {
        if (!std.mem.eql(u8, h, o.node)) n += 1;
    }
    const list = pool.alloc([]const u8, n + @intFromBool(o.hidden)) catch return false;
    var at: usize = 0;
    for (o.mesh.hidden_nodes) |h| {
        if (std.mem.eql(u8, h, o.node)) continue;
        list[at] = h;
        at += 1;
    }
    if (o.hidden) list[at] = doc.keptText(o.node) catch return false;
    o.mesh.hidden_nodes = list;
    return true;
}

fn setSurface(o: struct { ed: *Editor, mesh: *Mesh3D, surface: []const u8, material: ?[]const u8 }) bool {
    const doc = &o.ed.doc;
    const pool = doc.pool.allocator();
    var n: usize = 0;
    for (o.mesh.materials) |sm| {
        if (!std.mem.eql(u8, sm.surface, o.surface)) n += 1;
    }
    const list = pool.alloc(SurfaceMaterial, n + @intFromBool(o.material != null)) catch return false;
    var at: usize = 0;
    for (o.mesh.materials) |sm| {
        if (std.mem.eql(u8, sm.surface, o.surface)) continue;
        list[at] = sm;
        at += 1;
    }
    if (o.material) |path| list[at] = .{
        .surface = doc.keptText(o.surface) catch return false,
        .material = doc.keptText(path) catch return false,
    };
    o.mesh.materials = list;
    return true;
}

fn meshMaterial(ui: *Inspector, o: struct { ed: *Editor, e: Entity, entry: usize }) void {
    if (!std.mem.eql(u8, o.ed.doc.reg.entries[o.entry].name, "Mesh3D")) return;
    const mesh = o.ed.doc.world().get(Mesh3D, o.e) orelse return;
    const h = o.ed.gx.graphHost() orelse return;
    for (0..mesh.materials.len + 1) |i| {
        const name = if (i == 0) mesh.material else mesh.materials[i - 1].material;
        if (name.len == 0 or h.findMaterial(name) == null) continue;
        const earlier = for (0..i) |k| {
            const other = if (k == 0) mesh.material else mesh.materials[k - 1].material;
            if (std.mem.eql(u8, name, other)) break true;
        } else false;
        if (earlier) continue;
        var lb: [320]u8 = undefined;
        const open = c.igTreeNodeEx(ig.labelf(&lb, "Material {s}###material:{s}", .{ name, name }).ptr, 0);
        ui.marks.mark("mesh_material:{s}", .{name});
        if (!open) continue;
        defer c.igTreePop();
        GraphPanel.materialParams(.{ .h = h, .name = name, .marks = &ui.marks });
        if (ui.marks.button("save_material:{s}", .{name}, "Save material")) {
            if (h.saveMaterial(name)) {
                o.ed.doc.noteWritten();
                o.ed.doc.opts.console.info("inspector: saved material {s}", .{name});
            } else |err| o.ed.doc.opts.console.err("inspector: cannot save {s}: {s}", .{ name, @errorName(err) });
        }
    }
}

fn modelImport(ui: *Inspector, o: struct { ed: *Editor, e: Entity, entry: usize, editable: bool }) void {
    const doc = &o.ed.doc;
    if (!std.mem.eql(u8, doc.reg.entries[o.entry].name, "Mesh3D")) return;
    const mesh = doc.world().get(Mesh3D, o.e) orelse return;
    if (mesh.rt.asset == render3d_assets.invalid or mesh.mesh.len > ui.import_model.len) return;
    const loaded = RunAssets.of(doc.world()) orelse return;
    const md = &loaded.models.get(mesh.rt.asset).model;
    if (!std.mem.eql(u8, ui.import_model[0..ui.import_model_len], mesh.mesh)) {
        @memcpy(ui.import_model[0..mesh.mesh.len], mesh.mesh);
        ui.import_model_len = mesh.mesh.len;
        ui.import_draft = md.import;
    }
    var lb: [320]u8 = undefined;
    const open = c.igTreeNodeEx(ig.labelf(&lb, "Import {s}{s}###import", .{ mesh.mesh, model_import.ext }).ptr, 0);
    ui.marks.mark("import", .{});
    if (!open) return;
    defer c.igTreePop();
    if (md.import_problem.len > 0) ig.textColoredf(bad, "{s}", .{std.mem.trimEnd(u8, md.import_problem, "\n")});
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!o.editable) c.igBeginDisabled(true);
    const d = &ui.import_draft;
    ig.textf("up", .{});
    for (std.enums.values(model_import.Settings.Up)) |up| {
        c.igSameLine();
        if (c.igRadioButton(ig.labelf(&lb, "{s}##up", .{@tagName(up)}).ptr, d.up == up)) d.up = up;
        ui.marks.mark("import_up:{s}", .{@tagName(up)});
    }
    _ = c.igDragFloat3Ex("scale", &d.scale, 0.01, 0.0001, 10000, "%.4f", 0);
    ui.marks.mark("import_scale", .{});
    _ = c.igDragFloat3Ex("rot_deg", &d.rot_deg, 0.5, -360, 360, "%.1f", 0);
    ui.marks.mark("import_rot_deg", .{});
    ig.textf("origin", .{});
    for (std.enums.values(model_import.Settings.Origin)) |origin| {
        c.igSameLine();
        if (c.igRadioButton(ig.labelf(&lb, "{s}##origin", .{@tagName(origin)}).ptr, d.origin == origin)) d.origin = origin;
        ui.marks.mark("import_origin:{s}", .{@tagName(origin)});
    }
    _ = c.igDragFloat3Ex("offset", &d.offset, 0.01, 0, 0, "%.3f", 0);
    ui.marks.mark("import_offset", .{});
    for (&d.scale) |*v| v.* = @max(v.*, 0.0001);
    const changed = !std.meta.eql(d.*, md.import);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!changed) c.igBeginDisabled(true);
    if (ui.marks.button("import_save", .{}, "Save")) {
        var pb: [300]u8 = undefined;
        if (model_import.pathOf(&pb, mesh.mesh)) |side| {
            if (d.text(o.ed.gpa)) |text| {
                defer o.ed.gpa.free(text);
                o.ed.report("import settings", doc.commitFiles(.{ .edits = &.{.{ .set = null, .root = .assets, .path = side, .text = text }}, .label = "Import settings" }));
            } else |err| doc.opts.console.err("import settings: {s}", .{@errorName(err)});
        }
    }
    c.igSameLine();
    if (ui.marks.button("import_revert", .{}, "Revert")) d.* = md.import;
    if (!changed) c.igEndDisabled();
    if (!o.editable) c.igEndDisabled();
}

/// The filter text box at the top of an open picker list. It clears and takes the keyboard when the list opens.
pub fn filterBox(ui: *Inspector) void {
    if (c.igIsWindowAppearing()) {
        ui.entity_filter[0] = 0;
        c.igSetKeyboardFocusHere();
    }
    c.igSetNextItemWidth(-std.math.floatMin(f32));
    _ = c.igInputTextWithHint("##filter", "filter", &ui.entity_filter, ui.entity_filter.len, 0);
    ui.marks.mark("filter", .{});
}
