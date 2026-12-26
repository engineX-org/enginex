//! The Inspector panel: every registered component of the selected entity, drawn from the registry's
//! `Field` tree. A widget edits the component's bytes in place; the panel then hands the change to
//! the document (`Doc.commit`), which records it for undo and calls the game's `finalize`.
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const fixed_text = @import("../fixed_text.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const Doc = @import("doc.zig").Doc;
const fields = @import("fields.zig");
const gfx = @import("../gfx.zig");
const navigation = @import("navigation.zig");
const panels = @import("panels.zig");
const state = @import("state.zig");
const tabs = @import("tabs.zig");
const widgets = @import("widgets.zig");

const Entity = ecs.Entity;
const Field = scene.Field;
const Editor = state.Editor;

const accent = ig.v4(1.0, 0.72, 0.25, 1.0);
const dim = ig.v4(0.6, 0.6, 0.65, 1.0);

pub const Ui = struct {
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

    inline fn lbl(ui: *const Ui, label: [:0]const u8) [*c]const u8 {
        if (ui.id_probe) |p| p.note(label, c.igGetID(label.ptr));
        return label.ptr;
    }
};

fn centreOf() c.ImVec2 {
    const lo = c.igGetItemRectMin();
    const hi = c.igGetItemRectMax();
    return .{ .x = 0.5 * (lo.x + hi.x), .y = 0.5 * (lo.y + hi.y) };
}

pub const IdProbe = struct {
    gpa: std.mem.Allocator,
    seen: std.AutoHashMapUnmanaged(c.ImGuiID, Where) = .empty,
    duplicates: u32 = 0,
    first: [320]u8 = undefined,
    first_len: usize = 0,
    /// Where the widget being drawn sits: the component and the dotted path of its field.
    comp: []const u8 = "",
    path: []const u8 = "",

    pub const Where = struct { text: [96]u8 = undefined, len: usize = 0 };

    pub fn deinit(p: *IdProbe) void {
        p.seen.deinit(p.gpa);
    }

    /// Starts a frame: IDs only have to differ within one.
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

/// What the field widgets of one component need to know.
const Ctx = struct {
    ed: *Editor,
    sid: u32,
    e: Entity,
    entry: usize,
    /// Prefab instance: values can be overridden.
    prefab: bool,
    /// Components the game derives are shown but cannot change.
    readonly: bool,
    changed: bool = false,
    reverts: ?[]const u8 = null,
    path: [160]u8 = undefined,
    path_len: usize = 0,
    rows: u32 = 0,
    parent: *const Field,
    parent_bytes: []u8,
    where: [200]u8 = undefined,
    where_len: usize = 0,

    fn pushWhere(ctx: *Ctx, comptime fmt: []const u8, args: anytype) usize {
        const old = ctx.where_len;
        const t = std.mem.print(ctx.where[ctx.where_len..], fmt, args) catch return old;
        ctx.where_len += t.len;
        return old;
    }

    fn at(ctx: *const Ctx) []const u8 {
        return ctx.where[0..ctx.where_len];
    }

    fn request(ctx: *const Ctx, f: *const Field, p: scene.Pick) scene.pick.Request {
        return fields.pickRequest(.{ .reg = ctx.ed.doc.reg, .w = ctx.ed.doc.world(), .e = ctx.e, .p = p, .f = f, .parent = ctx.parent, .parent_bytes = ctx.parent_bytes });
    }
};

pub fn draw(ed: *Editor) void {
    const ui = &ed.inspector;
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

    // ---- header: name, id, prefab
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
        instanceButtons(ed, sid, link.path, editable);
    } else if (w.get(scene.PrefabChild, e)) |pc| {
        ig.textColoredf(ig.v4(0.5, 0.75, 1.0, 1.0), "Node {d} of a scene file", .{pc.node});
        removed = scene.removedOf(w, doc.refs().prefabs, e) catch .{};
    }
    if (doc.reloads != reloads) return;

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    if (c.igButton("Duplicate")) ed.report("duplicate", doDuplicate(ed, sid));
    c.igSameLine();
    if (c.igButton("Delete")) ed.report("delete", doc.deleteEntity(sid));
    if (!editable) c.igEndDisabled();
    if (doc.reloads != reloads) return;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    if (c.igButton("Add component...")) _ = c.igOpenPopup("add_component", 0);
    ui.add_button = centreOf();
    if (c.igBeginPopup("add_component", 0)) {
        var any = false;
        for (doc.reg.entries, 0..) |*en, i| {
            if (!doc.offersAdd(e, i)) continue;
            any = true;
            var lb: [96]u8 = undefined;
            const picked = c.igSelectable(ig.labelf(&lb, "{s}", .{en.name}).ptr);
            if (i < ui.add_option.len) ui.add_option[i] = centreOf();
            if (picked) {
                ed.report("add component", doc.addComponent(sid, en.name));
                break;
            }
        }
        if (!any) ig.textColoredf(dim, "every component is there", .{});
        c.igEndPopup();
    }
    if (!editable) c.igEndDisabled();
    if (doc.reloads != reloads) return;
    c.igSeparator();

    if (!editable) ig.textColoredf(dim, "The game is running: values are live, edits are off.", .{});

    // ---- components
    const prefab_node = w.has(scene.PrefabLink, e) or w.has(scene.PrefabChild, e);
    for (doc.reg.entries, 0..) |*en, i| {
        if (!w.hasId(e, doc.reg.ids[i])) continue;
        drawComponent(.{ .ed = ed, .sid = sid, .e = e, .entry = i, .en = en, .prefab_node = prefab_node, .editable = editable });
        if (doc.reloads != reloads) return;
    }
    // Components the prefab has and this entity removed.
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

/// Apply and revert for the root of an instance: fold its values into the prefab file, or put them back.
fn instanceButtons(ed: *Editor, sid: u32, path: []const u8, editable: bool) void {
    const ui = &ed.inspector;
    const doc = &ed.doc;
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!editable) c.igBeginDisabled(true);
    const apply_pressed = c.igSmallButton("Apply to scene file");
    ui.apply_button = centreOf();
    if (apply_pressed) ed.report("apply to scene file", doc.applyInstance(sid));
    if (c.igIsItemHovered(0)) c.igSetTooltip("Write this instance's values into the scene file. Every instance of it changes.");
    c.igSameLine();
    const revert_pressed = c.igSmallButton("Revert to scene file");
    ui.revert_button = centreOf();
    if (revert_pressed) ed.report("revert to scene file", doc.revertInstance(sid));
    if (c.igIsItemHovered(0)) c.igSetTooltip("Drop every override of this instance (its position stays).");
    if (!editable) c.igEndDisabled();
    if (c.igSmallButton("Open scene in a tab")) tabs.request(ed, path);
    if (c.igIsItemHovered(0)) c.igSetTooltip("Open the scene file in its own tab.");
}

fn doDuplicate(ed: *Editor, sid: u32) @import("doc.zig").Error!void {
    const n = try ed.doc.duplicateEntity(sid);
    ed.scroll_hierarchy_to = n;
}

fn drawComponent(args: struct { ed: *Editor, sid: u32, e: Entity, entry: usize, en: *const scene.Entry, prefab_node: bool, editable: bool }) void {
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
    if (args.ed.inspector_scroll_to[0] != 0 and std.mem.eql(u8, std.mem.sliceTo(&args.ed.inspector_scroll_to, 0), args.en.name)) {
        c.igSetScrollHereY(0.0);
        args.ed.inspector_scroll_to[0] = 0;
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
    var ctx: Ctx = .{ .ed = args.ed, .sid = args.sid, .e = args.e, .entry = args.entry, .prefab = args.prefab_node and !added, .readonly = derived or !args.editable, .parent = &args.en.fields, .parent_bytes = live };
    if (!ctx.readonly) {
        if (args.en.toFile) |f| f(live);
    }
    const before = doc.takeBefore(args.e, args.entry) catch return;
    defer doc.freeBytes(before);

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (ctx.readonly) c.igBeginDisabled(true);
    drawFieldTable(&ctx, args.en, live);
    if (ctx.readonly) c.igEndDisabled();
    var notes: scene.Notes = .{};
    navigation.sync(args.ed);
    fields.notesOf(args.en, w, args.e, &notes);
    fields.pickNotes(.{ .reg = doc.reg, .w = w, .e = args.e, .en = args.en, .bytes = live, .out = &notes });
    for (notes.all()) |*row| {
        ig.textColoredf(if (row.ok) dim else ig.v4(1, 0.3, 0.3, 1), "{s}", .{row.message()});
    }
    navigation.inspectorControls(args.ed, args.entry);

    if (ctx.changed and doc.reloads == reloads) {
        if (args.en.fromFile) |f| f(live);
        const active = c.igIsAnyItemActive();
        var lb: [64]u8 = undefined;
        doc.commit(.{ .sid = args.sid, .entry = args.entry, .before = before, .merge = active, .label = ig.labelf(&lb, "Edit {s}", .{args.en.name}) }) catch |err| doc.opts.console.err("edit: {s}", .{@errorName(err)});
    }
}

/// The table of a component's fields, three columns: name, value, revert.
fn drawFieldTable(ctx: *Ctx, en: *const scene.Entry, live: []u8) void {
    const ui = &ctx.ed.inspector;
    if (ui.id_probe) |p| p.comp = en.name;
    if (!c.igBeginTable("fields", 3, c.ImGuiTableFlags_Resizable | c.ImGuiTableFlags_SizingStretchProp | c.ImGuiTableFlags_NoSavedSettings)) return;
    c.igTableSetupColumnEx("name", c.ImGuiTableColumnFlags_WidthStretch, 0.42, 0);
    c.igTableSetupColumnEx("value", c.ImGuiTableColumnFlags_WidthStretch, 0.58, 0);
    c.igTableSetupColumnEx("revert", c.ImGuiTableColumnFlags_WidthFixed, 22, 0);
    const reloads = ctx.ed.doc.reloads;
    for (en.fields.fields) |*f| {
        if (!fields.shown(&en.fields, live, f)) continue;
        ctx.path_len = 0;
        ctx.where_len = 0;
        _ = ctx.pushWhere("{s}", .{en.name});
        drawField(.{ .ctx = ctx, .f = f, .bytes = live[f.offset..][0..f.size] });
        // `live` is in the world a revert just freed.
        if (ctx.ed.doc.reloads != reloads) break;
    }
    c.igEndTable();
}

/// Draws the fields of component `entry` as the Inspector does, from `bytes` (a value of the
/// component, edited in place), for tests: no entity, no prefab.
pub fn drawEntryFields(ed: *Editor, entry: usize, bytes: []u8) void {
    const ui = &ed.inspector;
    const en = &ed.doc.reg.entries[entry];
    var ctx: Ctx = .{ .ed = ed, .sid = 0, .e = Entity.null_entity, .entry = entry, .prefab = false, .readonly = false, .parent = &en.fields, .parent_bytes = bytes };
    ui.marks.begin();
    c.igPushIDInt(@intCast(entry));
    drawFieldTable(&ctx, en, bytes);
    c.igPopID();
}

fn pushPath(ctx: *Ctx, name: []const u8) usize {
    const old = ctx.path_len;
    if (ctx.path_len > 0 and ctx.path_len < ctx.path.len) {
        ctx.path[ctx.path_len] = '.';
        ctx.path_len += 1;
    }
    const n = @min(name.len, ctx.path.len - ctx.path_len);
    @memcpy(ctx.path[ctx.path_len..][0..n], name[0..n]);
    ctx.path_len += n;
    return old;
}

fn originOf(ctx: *Ctx) ?scene.Origin {
    if (!ctx.prefab) return null;
    const ed = ctx.ed;
    return scene.originOf(ed.doc.world(), ed.doc.refs().prefabs, ctx.e, ctx.entry, ctx.path[0..ctx.path_len]) catch null;
}

/// Draws the label in bold when it is an override: the default font has no bold, so the text is
/// drawn twice, a pixel apart.
fn boldLabel(label: [:0]const u8, bold: bool) void {
    if (!bold) {
        c.igAlignTextToFramePadding();
        c.igTextUnformatted(label.ptr);
        return;
    }
    c.igAlignTextToFramePadding();
    const p = c.igGetCursorScreenPos();
    const dl = c.igGetWindowDrawList();
    const col = c.igColorConvertFloat4ToU32(accent);
    c.ImDrawList_AddText(dl, p, col, label.ptr);
    c.ImDrawList_AddText(dl, ig.v2(p.x + 0.9, p.y), col, label.ptr);
    const sz = c.igCalcTextSize(label.ptr);
    c.igDummy(ig.v2(sz.x + 1, sz.y));
}

fn drawField(o: struct { ctx: *Ctx, f: *const Field, bytes: []u8 }) void {
    const ui = &o.ctx.ed.inspector;
    const old_len = pushPath(o.ctx, o.f.name);
    defer o.ctx.path_len = old_len;
    const old_where = o.ctx.pushWhere(".{s}", .{o.f.name});
    defer o.ctx.where_len = old_where;
    if (ui.id_probe) |p| p.path = o.ctx.path[0..o.ctx.path_len];
    c.igPushIDInt(@intCast(o.f.offset));
    c.igPushID(o.f.name.ptr);
    defer {
        c.igPopID();
        c.igPopID();
    }
    var lbuf: [96]u8 = undefined;
    const label = ig.labelf(&lbuf, "{s}", .{o.f.name});

    const origin = originOf(o.ctx);
    const overridden = origin != null and (origin.?.kind == .overridden);

    c.igTableNextRow();
    _ = c.igTableSetColumnIndex(0);

    switch (o.f.kind) {
        .@"struct" => {
            if (overridden) c.igPushStyleColorImVec4(c.ImGuiCol_Text, accent);
            const open = c.igTreeNodeEx(ui.lbl(label), c.ImGuiTreeNodeFlags_DefaultOpen | c.ImGuiTreeNodeFlags_SpanFullWidth);
            if (overridden) c.igPopStyleColor();
            if (open) {
                const outer = .{ o.ctx.parent, o.ctx.parent_bytes };
                o.ctx.parent = o.f;
                o.ctx.parent_bytes = o.bytes;
                for (o.f.fields) |*sf| {
                    if (fields.shown(o.f, o.bytes, sf)) drawField(.{ .ctx = o.ctx, .f = sf, .bytes = o.bytes[sf.offset..][0..sf.size] });
                }
                o.ctx.parent, o.ctx.parent_bytes = outer;
                c.igTreePop();
            }
            return;
        },
        .array, .slice => {
            const n: usize = if (o.f.kind == .array) o.f.len else fields.sliceOf(o.bytes).len;
            var hb: [128]u8 = undefined;
            if (overridden) c.igPushStyleColorImVec4(c.ImGuiCol_Text, accent);
            const open = c.igTreeNodeEx(ig.labelf(&hb, "{s}  [{d}]###arr", .{ o.f.name, n }).ptr, c.ImGuiTreeNodeFlags_SpanFullWidth);
            ui.marks.mark("list:{s}", .{o.ctx.at()});
            if (overridden) c.igPopStyleColor();
            if (open) {
                const e = o.f.elem.?;
                var work: SliceEdit = .begin(o.ctx, o.f, o.bytes);
                const outer_changed = o.ctx.changed;
                o.ctx.changed = false;
                defer {
                    work.end(o.ctx, o.bytes, o.ctx.changed);
                    o.ctx.changed = o.ctx.changed or outer_changed;
                }
                const base = work.base;
                const shown = @min(n, 64);
                for (0..shown) |i| {
                    var eb: [24]u8 = undefined;
                    var el = e.*;
                    el.name = ig.labelf(&eb, "[{d}]", .{i});
                    el.offset = 0;
                    el.hint = o.f.hint;
                    const el_where = o.ctx.pushWhere("[{d}]", .{i});
                    c.igPushIDInt(@intCast(i));
                    drawElem(o.ctx, &el, base[i * e.size ..][0..e.size], overridden);
                    c.igPopID();
                    o.ctx.where_len = el_where;
                }
                if (n > shown) ig.textColoredf(dim, "... {d} more", .{n - shown});
                c.igTreePop();
            }
            return;
        },
        .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .string, .optional, .@"union", .void => {},
    }
    drawLeafRow(o.ctx, o.f, o.bytes, label, origin);
}

/// An element of an array or slice: a row without its own path or revert button.
fn drawElem(ctx: *Ctx, f: *const Field, bytes: []u8, overridden: bool) void {
    c.igTableNextRow();
    _ = c.igTableSetColumnIndex(0);
    boldLabel(@ptrCast(f.name.ptr[0..f.name.len :0]), overridden);
    _ = c.igTableSetColumnIndex(1);
    c.igSetNextItemWidth(-std.math.floatMin(f32));
    if (widget(ctx, f, bytes)) ctx.changed = true;
}

fn drawLeafRow(ctx: *Ctx, f: *const Field, bytes: []u8, label: [:0]const u8, origin: ?scene.Origin) void {
    const overridden = origin != null and origin.?.kind == .overridden;
    boldLabel(label, overridden);
    if (c.igIsItemHovered(0) and origin != null) {
        if (origin.?.prefab) |p| {
            var tb: [200]u8 = undefined;
            const what: []const u8 = switch (origin.?.kind) {
                .inherited => "inherited from",
                .overridden => "overrides",
                .added => "added here",
                .removed => "removed from",
            };
            c.igSetTooltip(ig.labelf(&tb, "{s} {s}", .{ what, p }).ptr);
        }
    }
    _ = c.igTableSetColumnIndex(1);
    const asset: ?scene.AssetKind = if (f.kind == .string) f.hint.asset else null;
    c.igSetNextItemWidth(if (asset != null) -34 else -std.math.floatMin(f32));
    if (widget(ctx, f, bytes)) ctx.changed = true;
    if (asset) |kind| {
        if (assetControls(ctx, f, bytes, kind)) ctx.changed = true;
    }
    _ = c.igTableSetColumnIndex(2);
    if (overridden) {
        if (c.igSmallButton("R")) {
            const path = ctx.path[0..ctx.path_len];
            ctx.ed.report("revert", ctx.ed.doc.revert(ctx.sid, ctx.ed.doc.reg.entries[ctx.entry].name, path));
        }
        if (c.igIsItemHovered(0)) c.igSetTooltip("Revert to the scene file's value");
    }
    if (asset) |kind| {
        if (kind == .data) styleSection(ctx, bytes);
    }
}

/// What the Inspector says under a data file field.
pub const DataNote = enum { ok, wrong_ext, missing, unowned };

pub fn dataNote(doc: *Doc, hint: *const scene.Hint, current: []const u8, check: *const fn ([]const u8) bool) DataNote {
    if (!hint.extFits(current)) return .wrong_ext;
    const set = doc.dataSetFor(current) orelse return .unowned;
    if (doc.dataSets()[set].root == .assets and !check(current)) return .missing;
    return .ok;
}

/// What follows the text box of a string that names a file: a button for the picker, then for a
/// texture its thumbnail, or a note when the file is missing. Returns true when the picker chose a file.
fn assetControls(ctx: *Ctx, f: *const Field, bytes: []u8, kind: scene.AssetKind) bool {
    const ed = ctx.ed;
    var changed = false;
    c.igSameLine();
    if (c.igButton("...")) _ = c.igOpenPopup("pick_asset", 0);
    if (c.igIsItemHovered(0)) c.igSetTooltip("Choose a file");
    const sl = fields.sliceOf(bytes);
    const current: []const u8 = sl.ptr[0..sl.len];
    if (c.igBeginPopup("pick_asset", 0)) {
        if (pickAsset(ed, kind, &f.hint, current)) |chosen| {
            const dup = ed.doc.pool.allocator().dupe(u8, chosen) catch null;
            if (dup) |d| {
                fields.setSlice(bytes, d.ptr, d.len);
                changed = true;
            }
            c.igCloseCurrentPopup();
        }
        c.igEndPopup();
    }
    if (current.len == 0) return changed;
    const check = ed.opts.assetExists orelse defaultAssetExists;
    switch (kind) {
        .texture => {
            if (!check(current)) {
                ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "missing", .{});
            } else thumbnail(current, 120, 56);
        },
        .data => switch (dataNote(&ed.doc, &f.hint, current, check)) {
            .ok => {},
            .wrong_ext => wrongExt(&f.hint),
            .missing => ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "missing", .{}),
            .unowned => ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "not a file of this kind", .{}),
        },
        .sound, .font, .other, .panorama => {
            if (!f.hint.extFits(current)) {
                wrongExt(&f.hint);
            } else if (check(current)) ig.textColoredf(ig.v4(0.4, 0.85, 0.5, 1), "{s}", .{@tagName(kind)}) else ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "missing", .{});
        },
    }
    return changed;
}

pub fn extNote(hint: *const scene.Hint, buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    fixed_text.writeAll(&w, "not a ");
    for (hint.exts, 0..) |x, i| {
        if (i > 0) fixed_text.writeAll(&w, if (i + 1 == hint.exts.len) " or " else ", ");
        fixed_text.writeAll(&w, x);
    }
    fixed_text.writeAll(&w, " file");
    return w.buffered();
}

fn wrongExt(hint: *const scene.Hint) void {
    var buf: [96]u8 = undefined;
    ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "{s}", .{extNote(hint, &buf)});
}

/// A picture of a texture in a box of at most `max_w` x `max_h` points; the full size on hover.
fn thumbnail(path: []const u8, max_w: f32, max_h: f32) void {
    const tex = gfx.texture(path);
    if (tex.view.id == 0 or tex.w < 1 or tex.h < 1) return;
    const k = @min(@min(max_w / tex.w, max_h / tex.h), 1.0);
    const size = ig.v2(tex.w * k, tex.h * k);
    c.igImageEx(ig.imageRef(tex.view), size, ig.v2(0, 0), ig.v2(1, 1));
    if (c.igIsItemHovered(0)) {
        if (c.igBeginTooltip()) {
            const kk = @min(@min(360 / tex.w, 360 / tex.h), 2.0);
            c.igImageEx(ig.imageRef(tex.view), ig.v2(tex.w * kk, tex.h * kk), ig.v2(0, 0), ig.v2(1, 1));
            ig.textColoredf(dim, "{s}   {d:.0} x {d:.0}", .{ path, tex.w, tex.h });
            c.igEndTooltip();
        }
    }
    c.igSameLine();
    ig.textColoredf(dim, "{d:.0} x {d:.0}", .{ tex.w, tex.h });
}

/// The picker popup: the files of `kind`, filtered by folder and text. Returns the chosen path.
fn pickAsset(ed: *Editor, kind: scene.AssetKind, hint: *const scene.Hint, current: []const u8) ?[]const u8 {
    var chosen: ?[]const u8 = null;
    const list: []const []u8 = switch (kind) {
        .texture => blk: {
            panels.scanTextures(ed);
            break :blk ed.textures.items;
        },
        .data => blk: {
            break :blk ed.style_files.items;
        },
        .panorama => blk: {
            panels.scanPanoramas(ed);
            break :blk ed.panoramas.items;
        },
        .sound => blk: {
            panels.scanSounds(ed);
            break :blk ed.sounds.items;
        },
        .font, .other => &.{},
    };
    // Folder filter: the folders that hold files, as a combo.
    c.igSetNextItemWidth(160);
    const folder = std.mem.sliceTo(&ed.texture_folder, 0);
    var fb: [96]u8 = undefined;
    const folder_label = if (folder.len == 0) "all folders" else folder;
    if (c.igBeginCombo("##folder", ig.labelf(&fb, "{s}", .{folder_label}).ptr, 0)) {
        if (c.igSelectableEx("all folders", folder.len == 0, 0, ig.v2(0, 0))) ed.texture_folder[0] = 0;
        var last: []const u8 = "";
        for (list) |p| {
            const dir = if (std.mem.findScalarLast(u8, p, '/')) |i| p[0..i] else "";
            if (std.mem.eql(u8, dir, last)) continue;
            last = dir;
            if (dir.len == 0 or dir.len >= ed.texture_folder.len) continue;
            var db: [96]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&db, "{s}", .{dir}).ptr, std.mem.eql(u8, dir, folder), 0, ig.v2(0, 0))) {
                @memcpy(ed.texture_folder[0..dir.len], dir);
                ed.texture_folder[dir.len] = 0;
            }
        }
        c.igEndCombo();
    }
    c.igSameLine();
    c.igSetNextItemWidth(160);
    _ = c.igInputTextWithHint("##tfilter", "filter", &ed.texture_filter, ed.texture_filter.len, 0);
    const filter = std.mem.sliceTo(&ed.texture_filter, 0);
    const want_folder = std.mem.sliceTo(&ed.texture_folder, 0);
    if (c.igBeginChild("##picker_list", ig.v2(380, 260), 0, 0)) {
        var shown: usize = 0;
        for (list) |p| {
            if (!hint.extFits(p)) continue;
            if (want_folder.len > 0 and !std.mem.startsWith(u8, p, want_folder)) continue;
            if (filter.len > 0 and ig.indexOfIgnoreCase(p, filter) == null) continue;
            shown += 1;
            var lb: [200]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{p}).ptr, std.mem.eql(u8, p, current), 0, ig.v2(0, 0))) chosen = p;
            if (kind == .texture and c.igIsItemHovered(0)) {
                if (c.igBeginTooltip()) {
                    thumbnail(p, 200, 140);
                    c.igEndTooltip();
                }
            }
        }
        if (shown == 0) ig.textColoredf(dim, "no file matches", .{});
    }
    c.igEndChild();
    return chosen;
}

/// The expandable "Style" section under a field that names a data file: the file's own fields, edited
/// in place (the game draws them at once), saved with Ctrl+S.
fn styleSection(ctx: *Ctx, path_bytes: []u8) void {
    const sl = fields.sliceOf(path_bytes);
    const path: []const u8 = sl.ptr[0..sl.len];
    if (path.len == 0) return;
    const ed = ctx.ed;
    const doc = &ed.doc;
    const set = doc.dataSetFor(path) orelse return;
    if (!doc.dataSets()[set].edit) return;
    c.igTableNextRow();
    _ = c.igTableSetColumnIndex(0);
    var hb: [200]u8 = undefined;
    const dirty = doc.isDataDirty(path);
    const open = c.igTreeNodeEx(ig.labelf(&hb, "Style{s}###style", .{if (dirty) "  (unsaved)" else ""}).ptr, c.ImGuiTreeNodeFlags_DefaultOpen | c.ImGuiTreeNodeFlags_SpanFullWidth);
    _ = c.igTableSetColumnIndex(1);
    ig.textColoredf(dim, "{s}", .{path});
    if (!open) return;
    drawStyleRows(ed, set, path, ctx.readonly);
    c.igTreePop();
}

/// The rows of a data file's fields (inside a table of three columns).
pub fn drawStyleRows(ed: *Editor, set: usize, path: []const u8, readonly: bool) void {
    const doc = &ed.doc;
    const live = doc.dataBytes(set, path) catch {
        c.igTableNextRow();
        _ = c.igTableSetColumnIndex(0);
        ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "cannot read {s}", .{path});
        return;
    };
    var sctx: Ctx = .{ .ed = ed, .sid = 0, .e = Entity.null_entity, .entry = 0, .prefab = false, .readonly = readonly, .parent = &doc.dataSets()[set].fields, .parent_bytes = live };
    const before = doc.takeDataBefore(set, path) catch return;
    defer doc.freeBytes(before);
    for (doc.dataSets()[set].fields.fields) |*f| {
        if (!fields.shown(&doc.dataSets()[set].fields, live, f)) continue;
        sctx.path_len = 0;
        sctx.where_len = 0;
        _ = sctx.pushWhere("{s}", .{path});
        drawField(.{ .ctx = &sctx, .f = f, .bytes = live[f.offset..][0..f.size] });
    }
    if (sctx.changed) {
        doc.commitData(.{ .set = set, .path = path, .before = before, .merge = c.igIsAnyItemActive(), .label = "Edit style" }) catch |err| doc.opts.console.err("edit style: {s}", .{@errorName(err)});
    }
}

fn defaultAssetExists(path: []const u8) bool {
    return fileio.assetExists(path);
}

/// One value widget. Returns true when the bytes changed.
fn widget(ctx: *Ctx, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    switch (f.kind) {
        .bool => return c.igCheckbox(ui.lbl("##v"), @ptrCast(bytes.ptr)),
        .int => return if (f.hint.bits) |group| bitsWidget(ctx, f, bytes, group) else if (f.hint.pick) |p| pickWidget(ctx, f, bytes, p) else intWidget(ctx, f, bytes),
        .float => {
            if (f.size == 8) {
                var v: f64 = fields.readFloat(f, bytes);
                const ch = c.igDragScalarEx(ui.lbl("##v"), c.ImGuiDataType_Double, &v, hintSpeed(f), null, null, "%.3f", 0);
                if (ch) fields.writeFloat(f, bytes, v);
                return ch;
            }
            const p: *f32 = @ptrCast(@alignCast(bytes.ptr));
            const ch = c.igDragFloatEx(ui.lbl("##v"), p, hintSpeed(f), f.hint.min orelse 0, f.hint.max orelse 0, "%.3f", 0);
            ui.marks.mark("num:{s}", .{ctx.at()});
            return ch;
        },
        .@"enum" => return enumWidget(ctx, f, bytes),
        .vec2 => {
            const p: *[2]f32 = @ptrCast(@alignCast(bytes.ptr));
            return c.igDragFloat2Ex(ui.lbl("##v"), p, hintSpeed(f), f.hint.min orelse 0, f.hint.max orelse 0, "%.2f", 0);
        },
        .vec3 => {
            const p: *[3]f32 = @ptrCast(@alignCast(bytes.ptr));
            const ch = c.igDragFloat3Ex(ui.lbl("##v"), p, hintSpeed(f), f.hint.min orelse 0, f.hint.max orelse 0, "%.2f", 0);
            ui.marks.mark("num:{s}", .{ctx.at()});
            return ch;
        },
        .quat => return quatWidget(ctx, f, bytes),
        .color => {
            const p: *[4]f32 = @ptrCast(@alignCast(bytes.ptr));
            return c.igColorEdit4(ui.lbl("##v"), p, c.ImGuiColorEditFlags_AlphaBar | c.ImGuiColorEditFlags_Float);
        },
        .rect => {
            const p: *[4]f32 = @ptrCast(@alignCast(bytes.ptr));
            return c.igDragFloat4Ex(ui.lbl("##v"), p, hintSpeed(f), f.hint.min orelse 0, f.hint.max orelse 0, "%.2f", 0);
        },
        .entity => return entityWidget(ctx, f, bytes),
        .string => return stringWidget(ctx, f, bytes),
        .optional => return optionalWidget(ctx, f, bytes),
        .@"union" => return unionWidget(ctx, f, bytes),
        .void => {
            ig.textColoredf(dim, "(tag)", .{});
            return false;
        },
        .@"struct" => {
            // One widget per field, each with its own ID and its name in front of it.
            var changed = false;
            const outer = .{ ctx.parent, ctx.parent_bytes };
            ctx.parent = f;
            ctx.parent_bytes = bytes;
            for (f.fields) |*sf| {
                if (!fields.shown(f, bytes, sf)) continue;
                const sub_where = ctx.pushWhere(".{s}", .{sf.name});
                c.igPushIDInt(@intCast(sf.offset));
                c.igPushID(sf.name.ptr);
                ig.textColoredf(dim, "{s}", .{sf.name});
                c.igSameLine();
                c.igSetNextItemWidth(-std.math.floatMin(f32));
                if (widget(ctx, sf, bytes[sf.offset..][0..sf.size])) changed = true;
                c.igPopID();
                c.igPopID();
                ctx.where_len = sub_where;
            }
            ctx.parent, ctx.parent_bytes = outer;
            return changed;
        },
        .array, .slice => {
            const el = f.elem.?;
            const n: usize = if (f.kind == .array) f.len else fields.sliceOf(bytes).len;
            if (n == 0 or n > 16 or el.kind != .string) {
                ig.textColoredf(dim, "{s}", .{f.type_name});
                return false;
            }
            var work: SliceEdit = .begin(ctx, f, bytes);
            const base = work.base;
            var item = el.*;
            item.hint = f.hint;
            var changed = false;
            for (0..n) |i| {
                const el_where = ctx.pushWhere("[{d}]", .{i});
                c.igPushIDInt(@intCast(i));
                c.igSetNextItemWidth(-std.math.floatMin(f32));
                if (widget(ctx, &item, base[i * el.size ..][0..el.size])) changed = true;
                c.igPopID();
                ctx.where_len = el_where;
            }
            work.end(ctx, bytes, changed);
            return changed;
        },
    }
}

const SliceEdit = struct {
    base: []u8,
    scratch: ?[]align(16) u8 = null,
    n: usize = 0,

    fn begin(ctx: *Ctx, f: *const Field, bytes: []u8) SliceEdit {
        if (f.kind == .array) return .{ .base = bytes };
        const sl = fields.sliceOf(bytes);
        if (sl.len == 0) return .{ .base = bytes[0..0] };
        const live = sl.ptr[0 .. sl.len * f.elem.?.size];
        const copy = ctx.ed.gpa.alignedAlloc(u8, .@"16", live.len) catch return .{ .base = live };
        @memcpy(copy, live);
        return .{ .base = copy, .scratch = copy, .n = sl.len };
    }

    fn end(w: *SliceEdit, ctx: *Ctx, bytes: []u8, changed: bool) void {
        const copy = w.scratch orelse return;
        defer ctx.ed.gpa.free(copy);
        if (!changed) return;
        const kept = ctx.ed.doc.pool.allocator().alignedAlloc(u8, .@"16", copy.len) catch return;
        @memcpy(kept, copy);
        fields.setSlice(bytes, kept.ptr, w.n);
    }
};

/// A quaternion edited as pitch, yaw and roll in degrees (x, y, z of `Quat.fromEuler`). The stored value
/// stays a quaternion and is only rewritten when a field changes.
fn quatWidget(ctx: *Ctx, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    const q: *m3.Quat = @ptrCast(@alignCast(bytes.ptr));
    const e = q.toEuler();
    var deg: [3]f32 = .{ std.math.radiansToDegrees(e.x), std.math.radiansToDegrees(e.y), std.math.radiansToDegrees(e.z) };
    const ch = c.igDragFloat3Ex(ui.lbl("##v"), &deg, f.hint.step orelse 0.5, 0, 0, "%.1f", 0);
    if (ch) q.* = m3.Quat.fromEuler(std.math.degreesToRadians(deg[0]), std.math.degreesToRadians(deg[1]), std.math.degreesToRadians(deg[2])).normalized();
    return ch;
}

fn hintSpeed(f: *const Field) f32 {
    return f.hint.step orelse 0.1;
}

fn intWidget(ctx: *Ctx, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    const dt: c.ImGuiDataType = switch (f.size) {
        1 => if (f.signed) c.ImGuiDataType_S8 else c.ImGuiDataType_U8,
        2 => if (f.signed) c.ImGuiDataType_S16 else c.ImGuiDataType_U16,
        4 => if (f.signed) c.ImGuiDataType_S32 else c.ImGuiDataType_U32,
        else => if (f.signed) c.ImGuiDataType_S64 else c.ImGuiDataType_U64,
    };
    const speed: f32 = f.hint.step orelse 0.2;
    var scratch: [8]u8 align(8) = @splat(0);
    @memcpy(scratch[0..f.size], bytes[0..f.size]);
    const ch = c.igDragScalarEx(ui.lbl("##v"), dt, &scratch, speed, null, null, null, 0);
    if (ch) {
        const bits_size: usize = f.size;
        @memcpy(bytes[0..bits_size], scratch[0..bits_size]);
    }
    return ch;
}

fn enumWidget(ctx: *Ctx, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    const v = fields.readInt(f, bytes);
    const idx: usize = fields.enumIndex(f, v) orelse f.names.len;
    var pb: [64]u8 = undefined;
    const preview = if (idx < f.names.len) ig.labelf(&pb, "{s}", .{f.names[idx]}) else ig.labelf(&pb, "{d}", .{v});
    var changed = false;
    if (c.igBeginCombo(ui.lbl("##v"), preview.ptr, 0)) {
        for (f.names, 0..) |n, i| {
            var nb: [64]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&nb, "{s}", .{n}).ptr, i == idx, 0, ig.v2(0, 0))) {
                fields.writeInt(f, bytes, f.values[i]);
                changed = true;
            }
        }
        c.igEndCombo();
    }
    return changed;
}

const PickList = struct {
    filter: []const u8,
    current: []const u8,
    chosen: [160]u8 = undefined,
    chosen_len: usize = 0,
    picked: bool = false,
    shown: usize = 0,
    exact: bool = false,
    n: usize = 0,
    group: [64]u8 = undefined,
    group_len: usize = 0,
    set_field: []const u8 = "",
    set_bytes: [64]u8 = undefined,
    set_len: usize = 0,
    marks: *widgets.State,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const p: *PickList = @ptrCast(@alignCast(ctx));
        const name = choice.name;
        p.n += 1;
        if (std.mem.eql(u8, name, p.filter)) p.exact = true;
        if (p.filter.len > 0 and ig.indexOfIgnoreCase(name, p.filter) == null) return;
        p.shown += 1;
        if (p.shown > 400) return;
        if (choice.group.len > 0 and !std.mem.eql(u8, choice.group, p.group[0..p.group_len])) {
            p.group_len = @min(choice.group.len, p.group.len);
            @memcpy(p.group[0..p.group_len], choice.group[0..p.group_len]);
            var gb: [80]u8 = undefined;
            c.igSeparatorText(ig.labelf(&gb, "{s}", .{choice.group}).ptr);
        }
        var sb: [200]u8 = undefined;
        c.igPushIDInt(@intCast(p.n));
        defer c.igPopID();
        const hit = c.igSelectableEx(ig.labelf(&sb, "{s}", .{name}).ptr, std.mem.eql(u8, name, p.current), 0, ig.v2(0, 0));
        p.marks.mark("opt:{s}", .{name});
        if (choice.detail.len > 0) {
            c.igSameLine();
            ig.textColoredf(dim, "{s}", .{choice.detail});
        }
        if (!hit) return;
        const k = @min(name.len, p.chosen.len);
        @memcpy(p.chosen[0..k], name[0..k]);
        p.chosen_len = k;
        p.picked = true;
        p.set_len = 0;
        if (choice.set) |set| if (set.bytes.len <= p.set_bytes.len) {
            p.set_field = set.field;
            p.set_len = set.bytes.len;
            @memcpy(p.set_bytes[0..set.bytes.len], set.bytes);
        };
    }
};

fn filterBox(ed: *Editor) void {
    const ui = &ed.inspector;
    if (c.igIsWindowAppearing()) {
        ed.entity_filter[0] = 0;
        c.igSetKeyboardFocusHere();
    }
    c.igSetNextItemWidth(-std.math.floatMin(f32));
    _ = c.igInputTextWithHint("##filter", "filter", &ed.entity_filter, ed.entity_filter.len, 0);
    ui.marks.mark("filter", .{});
}

fn pickWidget(ctx: *Ctx, f: *const Field, bytes: []u8, pick: scene.Pick) bool {
    const ui = &ctx.ed.inspector;
    const ed = ctx.ed;
    var nb: [24]u8 = undefined;
    const current: []const u8 = if (f.kind == .int) std.mem.print(&nb, "{d}", .{fields.readInt(f, bytes)}) catch "" else blk: {
        const sl = fields.sliceOf(bytes);
        break :blk sl.ptr[0..sl.len];
    };
    var pb: [160]u8 = undefined;
    const preview = ig.labelf(&pb, "{s}", .{if (current.len == 0) "(none)" else current});
    const open = c.igBeginCombo(ui.lbl("##v"), preview.ptr, 0);
    ui.marks.mark("pick:{s}", .{ctx.at()});
    if (!open) return false;
    defer c.igEndCombo();
    filterBox(ed);
    var p: PickList = .{ .filter = std.mem.sliceTo(&ed.entity_filter, 0), .current = current, .marks = &ui.marks };
    if (!ctx.e.isNull()) {
        const req = ctx.request(f, pick);
        _ = scene.pick.choices(&req, .{ .ctx = &p, .add = PickList.add });
    }
    const typed_fits = f.kind != .int or if (std.fmt.parseInt(i64, p.filter, 10)) |_| true else |_| false;
    if (p.filter.len > 0 and !p.exact and typed_fits) {
        var ub: [160]u8 = undefined;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igSelectableEx(ig.labelf(&ub, "Use '{s}'", .{p.filter}).ptr, false, 0, ig.v2(0, 0))) {
            const k = @min(p.filter.len, p.chosen.len);
            @memcpy(p.chosen[0..k], p.filter[0..k]);
            p.chosen_len = k;
            p.picked = true;
            p.set_len = 0;
        }
    }
    if (!p.picked) return false;
    const chosen = p.chosen[0..p.chosen_len];
    if (f.kind == .int) {
        fields.writeInt(f, bytes, std.fmt.parseInt(i64, chosen, 10) catch return false);
    } else {
        const dup = ed.doc.pool.allocator().dupe(u8, chosen) catch return false;
        fields.setSlice(bytes, dup.ptr, dup.len);
    }
    if (p.set_len > 0 and ctx.parent.kind == .@"struct") {
        for (ctx.parent.fields) |*sib| {
            if (!std.mem.eql(u8, sib.name, p.set_field) or sib.size != p.set_len) continue;
            @memcpy(ctx.parent_bytes[sib.offset..][0..sib.size], p.set_bytes[0..p.set_len]);
        }
    }
    return true;
}

const NameSet = struct {
    names: [24][48]u8 = undefined,
    lens: [24]usize = @splat(0),
    n: usize = 0,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const s: *NameSet = @ptrCast(@alignCast(ctx));
        if (s.n == s.names.len) return;
        const k = @min(choice.name.len, s.names[s.n].len);
        @memcpy(s.names[s.n][0..k], choice.name[0..k]);
        s.lens[s.n] = k;
        s.n += 1;
    }

    fn at(s: *const NameSet, i: usize) []const u8 {
        return s.names[i][0..s.lens[i]];
    }

    fn has(s: *const NameSet, name: []const u8) bool {
        for (0..s.n) |i| if (std.mem.eql(u8, s.at(i), name)) return true;
        return false;
    }
};

const BitNames = struct {
    names: [64][40]u8 = undefined,
    lens: [64]usize = @splat(0),
    n: usize = 0,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const s: *BitNames = @ptrCast(@alignCast(ctx));
        if (s.n == s.names.len) return;
        const k = @min(choice.name.len, s.names[s.n].len);
        @memcpy(s.names[s.n][0..k], choice.name[0..k]);
        s.lens[s.n] = k;
        s.n += 1;
    }

    fn label(s: *const BitNames, bit: usize, buf: []u8) []const u8 {
        if (bit < s.n and s.lens[bit] > 0) return s.names[bit][0..s.lens[bit]];
        return std.mem.print(buf, "bit {d}", .{bit}) catch "";
    }
};

/// What the closed list of a bit set says: "none", "all", or the names of the bits that are set.
pub fn bitsSummary(names: []const []const u8, width: u16, mask: u64, buf: []u8) []const u8 {
    const all: u64 = if (width >= 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(width)) - 1;
    if (mask & all == 0) return "none";
    if (mask & all == all) return "all";
    var w: std.Io.Writer = .fixed(buf);
    var first = true;
    for (0..width) |bit| {
        if (mask >> @intCast(bit) & 1 == 0) continue;
        if (!first) w.writeAll(", ") catch break;
        first = false;
        if (bit < names.len and names[bit].len > 0) w.writeAll(names[bit]) catch break else w.print("bit {d}", .{bit}) catch break;
    }
    return w.buffered();
}

fn bitsWidget(ctx: *Ctx, f: *const Field, bytes: []u8, group: []const u8) bool {
    const ui = &ctx.ed.inspector;
    var bn: BitNames = .{};
    _ = scene.pick.bitNames(ctx.ed.doc.world(), group, .{ .ctx = &bn, .add = BitNames.add });
    var slices: [64][]const u8 = undefined;
    for (0..bn.n) |i| slices[i] = bn.names[i][0..bn.lens[i]];
    const width: u16 = @min(f.bits, 64);
    const all: u64 = if (width >= 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(width)) - 1;
    var mask: u64 = @as(u64, @bitCast(fields.readInt(f, bytes))) & all;
    var pb: [200]u8 = undefined;
    var sb: [160]u8 = undefined;
    const open = c.igBeginCombo(ui.lbl("##v"), ig.labelf(&pb, "{s}", .{bitsSummary(slices[0..bn.n], width, mask, &sb)}).ptr, c.ImGuiComboFlags_HeightLargest);
    ui.marks.mark("bits:{s}", .{ctx.at()});
    if (!open) return false;
    defer c.igEndCombo();
    var changed = false;
    if (c.igSmallButton("All")) {
        mask = all;
        changed = true;
    }
    ui.marks.mark("bits-all", .{});
    c.igSameLine();
    if (c.igSmallButton("None")) {
        mask = 0;
        changed = true;
    }
    ui.marks.mark("bits-none", .{});
    const rows = (@as(usize, width) + 1) / 2;
    if (c.igBeginTable("bits", 2, c.ImGuiTableFlags_NoSavedSettings | c.ImGuiTableFlags_SizingFixedFit)) {
        for (0..rows) |row| {
            c.igTableNextRow();
            for ([_]usize{ row, row + rows }, 0..) |bit, col| {
                if (bit >= width) continue;
                _ = c.igTableSetColumnIndex(@intCast(col));
                var on = mask >> @intCast(bit) & 1 == 1;
                var nbuf: [16]u8 = undefined;
                var lb: [64]u8 = undefined;
                if (c.igCheckbox(ig.labelf(&lb, "{s}##{d}", .{ bn.label(bit, &nbuf), bit }).ptr, &on)) {
                    mask = if (on) mask | @as(u64, 1) << @intCast(bit) else mask & ~(@as(u64, 1) << @intCast(bit));
                    changed = true;
                }
                ui.marks.mark("bit:{d}", .{bit});
            }
        }
        c.igEndTable();
    }
    if (changed) fields.writeInt(f, bytes, @bitCast(mask));
    return changed;
}

fn stringWidget(ctx: *Ctx, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    if (f.hint.pick) |p| return pickWidget(ctx, f, bytes, p);
    var buf: [256:0]u8 = @splat(0);
    const sl = fields.sliceOf(bytes);
    const n = @min(sl.len, buf.len - 1);
    if (n > 0) @memcpy(buf[0..n], sl.ptr[0..n]);
    if (c.igInputText(ui.lbl("##v"), &buf, buf.len, 0)) {
        const text = std.mem.sliceTo(&buf, 0);
        const dup = ctx.ed.doc.pool.allocator().dupe(u8, text) catch return false;
        fields.setSlice(bytes, dup.ptr, dup.len);
        return true;
    }
    return false;
}

/// A union: a combo for the variant, then the payload's widgets.
fn unionWidget(ctx: *Ctx, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    const idx = fields.unionIndex(f, bytes);
    var pb: [64]u8 = undefined;
    var changed = false;
    const open = c.igBeginCombo(ui.lbl("##variant"), ig.labelf(&pb, "{s}", .{f.names[idx]}).ptr, 0);
    ui.marks.mark("variant:{s}", .{ctx.at()});
    if (open) {
        var allowed: NameSet = .{};
        var filtered = false;
        if (f.hint.pick) |p| if (!ctx.e.isNull()) {
            const req = ctx.request(f, p);
            filtered = scene.pick.choices(&req, .{ .ctx = &allowed, .add = NameSet.add }) == .listed;
        };
        for (f.names, 0..) |n, i| {
            if (filtered and i != idx and !allowed.has(n)) continue;
            var nb: [64]u8 = undefined;
            const hit = c.igSelectableEx(ig.labelf(&nb, "{s}", .{n}).ptr, i == idx, 0, ig.v2(0, 0));
            ui.marks.mark("opt:{s}", .{n});
            if (hit and i != idx) {
                fields.setUnionIndex(f, bytes, i);
                changed = true;
            }
        }
        c.igEndCombo();
    }
    const now = fields.unionIndex(f, bytes);
    const pf = &f.fields[now];
    if (pf.kind != .void) {
        c.igSetNextItemWidth(-std.math.floatMin(f32));
        c.igPushID("payload");
        if (widget(ctx, pf, fields.unionPayload(f, bytes))) changed = true;
        c.igPopID();
    }
    return changed;
}

fn optionalWidget(ctx: *Ctx, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    var present = fields.optionalPresent(f, bytes);
    var changed = false;
    if (c.igCheckbox(ui.lbl("##has"), &present)) {
        fields.setOptionalPresent(f, bytes, present);
        changed = true;
    }
    if (present) {
        c.igSameLine();
        c.igSetNextItemWidth(-std.math.floatMin(f32));
        c.igPushID("payload");
        var item = f.elem.?.*;
        item.hint = f.hint;
        if (widget(ctx, &item, fields.optionalPayload(f, bytes))) changed = true;
        c.igPopID();
    }
    return changed;
}

fn entityWidget(ctx: *Ctx, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    const ed = ctx.ed;
    const doc = &ed.doc;
    const ent: *Entity = @ptrCast(@alignCast(bytes.ptr));
    var pb: [128]u8 = undefined;
    const preview: [:0]const u8 = if (ent.isNull() or !doc.world().isAlive(ent.*)) ig.labelf(&pb, "None", .{}) else blk: {
        var lb: [96]u8 = undefined;
        break :blk ig.labelf(&pb, "{s}", .{doc.labelOf(&lb, ent.*)});
    };
    var changed = false;
    const open = c.igBeginCombo(ui.lbl("##v"), preview.ptr, 0);
    ui.marks.mark("entity:{s}", .{ctx.at()});
    if (open) {
        filterBox(ed);
        if (c.igSelectableEx("None", ent.isNull(), 0, ig.v2(0, 0))) {
            ent.* = Entity.null_entity;
            changed = true;
        }
        const with: ?scene.pick.Request = if (f.hint.pick) |p| (if (p == .entity_with) ctx.request(f, p) else null) else null;
        const filter = std.mem.sliceTo(&ed.entity_filter, 0);
        var shown: usize = 0;
        for (ed.items.items) |it| {
            if (with) |*req| if (!ent.eql(it.e) and !scene.pick.entityAccepted(req, it.e)) continue;
            var lb: [96]u8 = undefined;
            const text = doc.labelOf(&lb, it.e);
            if (filter.len > 0 and ig.indexOfIgnoreCase(text, filter) == null) continue;
            shown += 1;
            if (shown > 300) break;
            var sb: [128]u8 = undefined;
            c.igPushIDInt(@intCast(it.sid));
            const hit = c.igSelectableEx(ig.labelf(&sb, "{s}", .{text}).ptr, ent.eql(it.e), 0, ig.v2(0, 0));
            ui.marks.mark("opt:{s}", .{text});
            if (hit) {
                ent.* = it.e;
                changed = true;
            }
            c.igPopID();
        }
        c.igEndCombo();
    }
    return changed;
}
