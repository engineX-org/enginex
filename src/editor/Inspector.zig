//! The Inspector panel: every registered component of the selected entity, drawn from the registry's
//! `Field` tree. A widget edits the component's bytes in place; the panel then hands the change to
//! the document (`Doc.commit`), which records it for undo and calls the game's `finalize`.
const ecs = @import("../ecs/ecs.zig");
const ig = @import("ig.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const fields = @import("fields.zig");
const widgets = @import("widgets.zig");

const Entity = ecs.Entity;
const Editor = @import("Editor.zig");
const FieldRows = @import("FieldRows.zig");
const Inspector = @This();

const accent = ig.v4(1.0, 0.72, 0.25, 1.0);
const dim = ig.v4(0.6, 0.6, 0.65, 1.0);

/// Where the last frame drew the "Add component..." button and the entries of its list (by registry
/// index), and the instance buttons, as centre points, for tests that click them. Zero when not drawn.
add_button: c.ImVec2 = .{ .x = 0, .y = 0 },
apply_button: c.ImVec2 = .{ .x = 0, .y = 0 },
revert_button: c.ImVec2 = .{ .x = 0, .y = 0 },
add_option: [128]c.ImVec2 = @splat(.{ .x = 0, .y = 0 }),
/// Where the last frame drew the pickers, for tests that click them: `pick:<Component>.<field>` is
/// the list of a field with the `pick` hint (`[i]` for an element), `entity:` and `variant:` the
/// lists of an entity and a union field, `bits:` the one of a bit set, `list:` the row that opens an
/// array or slice; while a list is open,
/// `opt:<name>` is each choice, `bit:<n>` each checkbox and `filter` the text box.
marks: widgets.State = .{},
/// While set, every widget label reports the ID it has in the current ID stack, so a test can
/// find two widgets of one frame that share one (`id_check.zig`). Null in the editor.
id_probe: ?*IdProbe = null,
scroll_to: [32:0]u8 = @splat(0),
entity_filter: [64:0]u8 = @splat(0),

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
    if (!c.igBegin("Inspector", null, 0)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    const doc = &ed.doc;
    const sid = doc.selected orelse {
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
    ui.add_button = .{ .x = 0, .y = 0 };
    ui.apply_button = .{ .x = 0, .y = 0 };
    ui.revert_button = .{ .x = 0, .y = 0 };
    ui.add_option = @splat(.{ .x = 0, .y = 0 });
    ui.marks.begin();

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

    var removed: scene.EntrySet = .{};
    if (w.get(scene.PrefabLink, e)) |link| {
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
        if (c.igSmallButton("Open scene in a tab")) ed.tabs.request(ed, link.path);
        if (c.igIsItemHovered(0)) c.igSetTooltip("Open the scene file in its own tab.");
    } else if (w.get(scene.PrefabChild, e)) |pc| {
        ig.textColoredf(ig.v4(0.5, 0.75, 1.0, 1.0), "Node {d} of a scene file", .{pc.node});
        removed = scene.removedOf(w, doc.refs().prefabs, e) catch .{};
    }
    if (doc.reloads != reloads) return;

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    if (c.igButton("Duplicate")) {
        if (doc.duplicateEntity(sid)) |n| ed.hierarchy.scroll_to = n else |err| ed.report("duplicate", err);
    }
    c.igSameLine();
    if (c.igButton("Delete")) ed.report("delete", doc.deleteEntity(sid));
    if (!editable) c.igEndDisabled();
    if (doc.reloads != reloads) return;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    if (c.igButton("Add component...")) _ = c.igOpenPopup("add_component", 0);
    ui.add_button = ig.itemCentre();
    if (c.igBeginPopup("add_component", 0)) {
        var lb: [96]u8 = undefined;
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
                const present = !doc.offersAdd(e, i);
                // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
                if (present) c.igBeginDisabled(true);
                const hit = c.igSelectable(ig.labelf(&lb, "{s}{s}", .{ en.name, if (present) "  (present)" else "" }).ptr);
                if (present) c.igEndDisabled();
                ui.marks.mark("add:{s}", .{en.name});
                if (i < ui.add_option.len) ui.add_option[i] = ig.itemCentre();
                if (hit) {
                    ed.report("add component", doc.addComponent(sid, en.name));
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
        if (!w.hasId(e, doc.reg.ids[i])) continue;
        ui.drawComponent(.{ .ed = ed, .sid = sid, .e = e, .entry = i, .en = en, .prefab_node = prefab_node, .editable = editable });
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

fn drawComponent(ui: *Inspector, args: struct { ed: *Editor, sid: u32, e: Entity, entry: usize, en: *const scene.Entry, prefab_node: bool, editable: bool }) void {
    const doc = &args.ed.doc;
    const w = doc.world();
    const reloads = doc.reloads;
    const derived = doc.isDerived(args.e, args.entry);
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
    const suffix: []const u8 = if (derived) "  (derived)" else if (added) "  (added)" else if (overridden) "  (overridden)" else "";
    if (overridden) c.igPushStyleColorImVec4(c.ImGuiCol_Text, accent);
    const open = c.igCollapsingHeader(ig.labelf(&hb, "{s}{s}###hdr", .{ args.en.name, suffix }).ptr, c.ImGuiTreeNodeFlags_DefaultOpen);
    if (overridden) c.igPopStyleColor();
    if (ui.scroll_to[0] != 0 and std.mem.eql(u8, std.mem.sliceTo(&ui.scroll_to, 0), args.en.name)) {
        c.igSetScrollHereY(0.0);
        ui.scroll_to[0] = 0;
    }

    if (c.igBeginPopupContextItemEx("comp_menu", c.ImGuiPopupFlags_MouseButtonRight)) {
        const can_edit = args.editable and !derived;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (!can_edit) c.igBeginDisabled(true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igMenuItemEx("Remove component", null, false, true)) args.ed.report("remove component", doc.removeComponent(args.sid, args.en.name));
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
    var ctx: FieldRows = .{ .ed = args.ed, .sid = args.sid, .e = args.e, .entry = args.entry, .prefab = args.prefab_node and !added, .readonly = derived or !args.editable, .parent = &args.en.fields, .parent_bytes = live };
    if (!ctx.readonly) {
        if (args.en.toFile) |f| f(live);
    }
    const before = doc.takeBefore(args.e, args.entry) catch return;
    defer doc.freeBytes(before);

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (ctx.readonly) c.igBeginDisabled(true);
    ctx.drawFieldTable(args.en, live);
    if (ctx.readonly) c.igEndDisabled();
    var notes: scene.Notes = .{};
    args.ed.navigation.sync(&args.ed.doc);
    fields.notesOf(args.en, w, args.e, &notes);
    fields.pickNotes(.{ .reg = doc.reg, .w = w, .e = args.e, .en = args.en, .bytes = live, .out = &notes });
    for (notes.all()) |*row| {
        ig.textColoredf(if (row.ok) dim else ig.v4(1, 0.3, 0.3, 1), "{s}", .{row.message()});
    }
    args.ed.navigation.inspectorControls(args.ed, args.entry);

    if (ctx.changed and doc.reloads == reloads) {
        if (args.en.fromFile) |f| f(live);
        const active = c.igIsAnyItemActive();
        var lb: [64]u8 = undefined;
        doc.commit(.{ .sid = args.sid, .entry = args.entry, .before = before, .merge = active, .label = ig.labelf(&lb, "Edit {s}", .{args.en.name}) }) catch |err| doc.opts.console.err("edit: {s}", .{@errorName(err)});
    }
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
