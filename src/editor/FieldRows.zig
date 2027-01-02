//! What the field widgets of one component need to know, and the rows and widgets the Inspector
//! draws from the registry's `Field` tree. A widget edits the bytes in place and sets `changed`.
const data_files = @import("../data_files.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const fixed_text = @import("../fixed_text.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const Doc = @import("doc.zig").Doc;
const fields = @import("fields.zig");
const gfx = @import("../gfx.zig");
const widgets = @import("widgets.zig");

const Entity = ecs.Entity;
const Field = scene.Field;
const Assets = @import("Assets.zig");
const Editor = @import("Editor.zig");
const FieldRows = @This();

const accent = ig.v4(1.0, 0.72, 0.25, 1.0);
const dim = ig.v4(0.6, 0.6, 0.65, 1.0);

ed: *Editor,
sid: u32,
e: Entity,
entry: usize,
prefab: bool,
readonly: bool,
changed: bool = false,
path: [160]u8 = undefined,
path_len: usize = 0,
parent: *const Field,
parent_bytes: []u8,
/// The bytes of the component the rows are drawn from, and the same component of each other
/// selected entity: a field whose bytes differ among them is marked "mixed".
component: []const u8 = &.{},
others: []const []const u8 = &.{},
where: [200]u8 = undefined,
where_len: usize = 0,

fn pushWhere(ctx: *FieldRows, comptime fmt: []const u8, args: anytype) usize {
    const old = ctx.where_len;
    const t = std.mem.print(ctx.where[ctx.where_len..], fmt, args) catch return old;
    ctx.where_len += t.len;
    return old;
}

fn at(ctx: *const FieldRows) []const u8 {
    return ctx.where[0..ctx.where_len];
}

fn request(ctx: *const FieldRows, f: *const Field, p: scene.Pick) scene.pick.Request {
    return fields.pickRequest(.{ .reg = ctx.ed.doc.reg, .w = ctx.ed.doc.world(), .e = ctx.e, .p = p, .f = f, .parent = ctx.parent, .parent_bytes = ctx.parent_bytes });
}

pub fn drawFieldTable(ctx: *FieldRows, en: *const scene.Entry, live: []u8) void {
    const ui = &ctx.ed.inspector;
    if (ui.id_probe) |p| p.comp = en.name;
    if (!c.igBeginTable("fields", 3, c.ImGuiTableFlags_Resizable | c.ImGuiTableFlags_SizingStretchProp | c.ImGuiTableFlags_NoSavedSettings)) return;
    c.igTableSetupColumnEx("name", c.ImGuiTableColumnFlags_WidthStretch, 0.42, 0);
    c.igTableSetupColumnEx("value", c.ImGuiTableColumnFlags_WidthStretch, 0.58, 0);
    c.igTableSetupColumnEx("revert", c.ImGuiTableColumnFlags_WidthFixed, 22, 0);
    const reloads = ctx.ed.doc.reloads;
    var group: []const u8 = "";
    var group_open = false;
    for (en.fields.fields) |*f| {
        if (!fields.shown(&en.fields, live, f)) continue;
        const wanted = f.hint.group orelse "";
        if (!std.mem.eql(u8, wanted, group)) {
            if (group_open) c.igTreePop();
            group = wanted;
            group_open = false;
            if (group.len > 0) {
                c.igTableNextRow();
                _ = c.igTableSetColumnIndex(0);
                var gb: [96]u8 = undefined;
                group_open = c.igTreeNodeEx(ig.labelf(&gb, "{s}###group", .{group}).ptr, c.ImGuiTreeNodeFlags_SpanFullWidth);
                ui.marks.mark("group:{s}", .{group});
            }
        }
        if (group.len > 0 and !group_open) continue;
        ctx.path_len = 0;
        ctx.where_len = 0;
        _ = ctx.pushWhere("{s}", .{en.name});
        ctx.drawField(f, live[f.offset..][0..f.size]);
        if (ctx.ed.doc.reloads != reloads) break;
    }
    if (group_open) c.igTreePop();
    c.igEndTable();
}

/// Draws the fields of component `entry` as the Inspector does, from `bytes` (a value of the
/// component, edited in place), for tests: no entity, no prefab.
pub fn drawEntryFields(ed: *Editor, entry: usize, bytes: []u8) void {
    const ui = &ed.inspector;
    const en = &ed.doc.reg.entries[entry];
    var ctx: FieldRows = .{ .ed = ed, .sid = 0, .e = Entity.null_entity, .entry = entry, .prefab = false, .readonly = false, .parent = &en.fields, .parent_bytes = bytes };
    ui.marks.begin();
    c.igPushIDInt(@intCast(entry));
    ctx.drawFieldTable(en, bytes);
    c.igPopID();
}

fn pushPath(ctx: *FieldRows, name: []const u8) usize {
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

fn originOf(ctx: *FieldRows) ?scene.Origin {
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

fn hoverTip(ctx: *FieldRows, f: *const Field, origin: ?scene.Origin) void {
    if (!c.igIsItemHovered(0)) return;
    var tb: [1024]u8 = undefined;
    const text = fields.docOf(ctx.parent, f);
    var what: []const u8 = "";
    var from: []const u8 = "";
    if (origin) |o| if (o.prefab) |p| {
        what = switch (o.kind) {
            .inherited => "inherited from ",
            .overridden => "overrides ",
            .added => "added here ",
            .removed => "removed from ",
        };
        from = p;
    };
    const sep = if (text.len > 0 and what.len > 0) "\n\n" else "";
    const tip = ig.labelf(&tb, "{s}{s}{s}{s}", .{ text, sep, what, from });
    if (tip.len > 0) ctx.ed.inspector.marks.showTip(tip);
}

fn drawField(ctx: *FieldRows, f: *const Field, bytes: []u8) void {
    const ui = &ctx.ed.inspector;
    const old_len = ctx.pushPath(f.name);
    defer ctx.path_len = old_len;
    const old_where = ctx.pushWhere(".{s}", .{f.name});
    defer ctx.where_len = old_where;
    if (ui.id_probe) |p| p.path = ctx.path[0..ctx.path_len];
    c.igPushIDInt(@intCast(f.offset));
    c.igPushID(f.name.ptr);
    defer {
        c.igPopID();
        c.igPopID();
    }
    var lbuf: [96]u8 = undefined;
    const label = ig.labelf(&lbuf, "{s}", .{f.name});

    const origin = ctx.originOf();
    const overridden = origin != null and (origin.?.kind == .overridden);

    c.igTableNextRow();
    _ = c.igTableSetColumnIndex(0);

    switch (f.kind) {
        .@"struct" => {
            if (overridden) c.igPushStyleColorImVec4(c.ImGuiCol_Text, accent);
            const open = c.igTreeNodeEx(ui.lbl(label), c.ImGuiTreeNodeFlags_DefaultOpen | c.ImGuiTreeNodeFlags_SpanFullWidth);
            if (overridden) c.igPopStyleColor();
            ctx.hoverTip(f, null);
            if (open) {
                const outer = .{ ctx.parent, ctx.parent_bytes };
                ctx.parent = f;
                ctx.parent_bytes = bytes;
                for (f.fields) |*sf| {
                    if (fields.shown(f, bytes, sf)) ctx.drawField(sf, bytes[sf.offset..][0..sf.size]);
                }
                ctx.parent, ctx.parent_bytes = outer;
                c.igTreePop();
            }
            return;
        },
        .array, .slice, .list => {
            const n = f.itemCount(bytes);
            var hb: [128]u8 = undefined;
            if (overridden) c.igPushStyleColorImVec4(c.ImGuiCol_Text, accent);
            const open = c.igTreeNodeEx(ig.labelf(&hb, "{s}  [{d}]###arr", .{ f.name, n }).ptr, c.ImGuiTreeNodeFlags_SpanFullWidth);
            ui.marks.mark("list:{s}", .{ctx.at()});
            ctx.hoverTip(f, null);
            if (overridden) c.igPopStyleColor();
            if (open) {
                const e = f.elem.?;
                var work: SliceEdit = .begin(ctx, f, bytes);
                const outer_changed = ctx.changed;
                ctx.changed = false;
                defer {
                    work.end(ctx, bytes, ctx.changed);
                    ctx.changed = ctx.changed or outer_changed;
                }
                const base = work.base;
                const shown = @min(n, 64);
                for (0..shown) |i| {
                    var eb: [24]u8 = undefined;
                    var el = e.*;
                    el.name = ig.labelf(&eb, "[{d}]", .{i});
                    el.offset = 0;
                    el.hint = f.hint;
                    const el_where = ctx.pushWhere("[{d}]", .{i});
                    c.igPushIDInt(@intCast(i));
                    const holds_list = e.kind == .@"struct" and for (e.fields) |*sf| {
                        if (sf.kind == .list and sf.elem.?.kind != .string) break true;
                    } else false;
                    if (holds_list) ctx.drawStructElem(&el, base[i * e.size ..][0..e.size]) else ctx.drawElem(&el, base[i * e.size ..][0..e.size], overridden);
                    c.igPopID();
                    ctx.where_len = el_where;
                }
                if (n > shown) ig.textColoredf(dim, "... {d} more", .{n - shown});
                if (f.kind != .array and !ctx.readonly) {
                    c.igTableNextRow();
                    _ = c.igTableSetColumnIndex(1);
                    if (c.igSmallButton("+")) ctx.changed = work.appendCopyOfLast(ctx, f, bytes) or ctx.changed;
                    ui.marks.mark("add:{s}", .{ctx.at()});
                    c.igSameLine();
                    if (c.igSmallButton("-")) ctx.changed = work.shrink(f, bytes) or ctx.changed;
                    ui.marks.mark("remove:{s}", .{ctx.at()});
                }
                c.igTreePop();
            }
            return;
        },
        .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .string, .optional, .@"union", .void, .dynamic => {},
    }
    ctx.drawLeafRow(f, bytes, label, origin);
}

fn drawStructElem(ctx: *FieldRows, f: *const Field, bytes: []u8) void {
    c.igTableNextRow();
    _ = c.igTableSetColumnIndex(0);
    if (!c.igTreeNodeEx(@ptrCast(f.name.ptr[0..f.name.len :0]), c.ImGuiTreeNodeFlags_DefaultOpen | c.ImGuiTreeNodeFlags_SpanFullWidth)) return;
    const outer = .{ ctx.parent, ctx.parent_bytes };
    ctx.parent = f;
    ctx.parent_bytes = bytes;
    for (f.fields) |*sf| {
        if (fields.shown(f, bytes, sf)) ctx.drawField(sf, bytes[sf.offset..][0..sf.size]);
    }
    ctx.parent, ctx.parent_bytes = outer;
    c.igTreePop();
}

fn drawElem(ctx: *FieldRows, f: *const Field, bytes: []u8, overridden: bool) void {
    c.igTableNextRow();
    _ = c.igTableSetColumnIndex(0);
    boldLabel(@ptrCast(f.name.ptr[0..f.name.len :0]), overridden);
    _ = c.igTableSetColumnIndex(1);
    c.igSetNextItemWidth(-std.math.floatMin(f32));
    if (ctx.widget(f, bytes)) ctx.changed = true;
}

fn mixed(ctx: *const FieldRows, f: *const Field, bytes: []const u8) bool {
    const base = @intFromPtr(ctx.component.ptr);
    const start = @intFromPtr(bytes.ptr);
    if (start < base or start + bytes.len > base + ctx.component.len) return false;
    for (ctx.others) |other| {
        const theirs = other[start - base ..][0..bytes.len];
        const same = if (f.kind == .string) std.mem.eql(u8, scene.pick.sliceBytes(theirs), scene.pick.sliceBytes(bytes)) else std.mem.eql(u8, theirs, bytes);
        if (!same) return true;
    }
    return false;
}

fn drawLeafRow(ctx: *FieldRows, f: *const Field, bytes: []u8, label: [:0]const u8, origin: ?scene.Origin) void {
    const overridden = origin != null and origin.?.kind == .overridden;
    boldLabel(label, overridden);
    ctx.ed.inspector.marks.mark("label:{s}", .{ctx.at()});
    ctx.hoverTip(f, origin);
    if (ctx.mixed(f, bytes)) {
        c.igSameLine();
        ig.textColoredf(dim, "(mixed)", .{});
        ctx.ed.inspector.marks.mark("mixed:{s}", .{ctx.at()});
        if (c.igIsItemHovered(0)) c.igSetTooltip("The selected entities have different values. An edit gives all of them the new one.");
    }
    _ = c.igTableSetColumnIndex(1);
    const asset: ?scene.AssetKind = if (f.kind == .string) f.hint.asset else null;
    c.igSetNextItemWidth(if (asset != null) -34 else -std.math.floatMin(f32));
    const no_component = f.kind == .string and f.hint.pick != null and f.hint.pick.? == .component and
        scene.pick.sliceBytes(bytes).len > 0 and ctx.ed.doc.reg.find(scene.pick.sliceBytes(bytes)) == null;
    const missing = no_component or if (asset) |kind| ctx.missingFile(f, scene.pick.sliceBytes(bytes), kind) else false;
    if (missing) c.igPushStyleColorImVec4(c.ImGuiCol_Text, missing_col);
    if (ctx.widget(f, bytes)) ctx.changed = true;
    if (missing) c.igPopStyleColor();
    ctx.ed.inspector.marks.mark("value:{s}", .{ctx.at()});
    if (missing) {
        ctx.ed.inspector.marks.mark("missing:{s}", .{ctx.at()});
        if (c.igIsItemHovered(0)) {
            var tb: [1400]u8 = undefined;
            if (no_component) {
                c.igSetTooltip(ig.labelf(&tb, "The game has no component {s}", .{scene.pick.sliceBytes(bytes)}).ptr);
            } else {
                const dir = if (asset.? == .scene) ctx.ed.opts.source_dir else ctx.ed.run_assets.files.root();
                c.igSetTooltip(ig.labelf(&tb, "No file {s} in {s}", .{ scene.pick.sliceBytes(bytes), dir }).ptr);
            }
        }
    }
    if (asset) |kind| {
        if (ctx.assetControls(f, bytes, kind)) ctx.changed = true;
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
        if (kind == .data) ctx.styleSection(bytes);
    }
}

const missing_col = ig.v4(1, 0.4, 0.4, 1);
const ok_col = ig.v4(0.4, 0.85, 0.5, 1);

fn missingFile(ctx: *const FieldRows, f: *const Field, current: []const u8, kind: scene.AssetKind) bool {
    if (current.len == 0) return false;
    const ed = ctx.ed;
    switch (kind) {
        .scene => {
            var buf: [1024]u8 = undefined;
            return !fileio.exists(ed.doc.sourcePath(&buf, current) catch return true);
        },
        .data => return dataNote(&ed.doc, &ed.run_assets.files, &f.hint, current) == .missing,
        .texture, .sound, .font, .other, .panorama => return !ed.run_assets.files.has(current),
        .model => return !Assets.isBuiltinMesh(current) and !ed.run_assets.files.has(current),
        .material => return if (ed.gx.graphHost()) |h| !h.hasMaterial(current) else false,
    }
}

pub const DataNote = enum { ok, wrong_ext, missing, unowned };

pub fn dataNote(doc: *Doc, files: *const fileio.AssetFiles, hint: *const scene.Hint, current: []const u8) DataNote {
    if (!hint.extFits(current)) return .wrong_ext;
    const set = doc.dataSetFor(current) orelse return .unowned;
    if (doc.dataSets()[set].root == .assets and !files.has(current)) return .missing;
    return .ok;
}

fn assetControls(ctx: *FieldRows, f: *const Field, bytes: []u8, kind: scene.AssetKind) bool {
    const ed = ctx.ed;
    var changed = false;
    c.igSameLine();
    if (c.igButton("...")) _ = c.igOpenPopup("pick_asset", 0);
    ed.inspector.marks.mark("asset:{s}", .{ctx.at()});
    if (c.igIsItemHovered(0)) c.igSetTooltip("Choose a file");
    const current = scene.pick.sliceBytes(bytes);
    if (c.igBeginPopup("pick_asset", 0)) {
        if (ed.assets.pick(ed, kind, &f.hint, current)) |chosen| {
            const dup = ed.doc.keptText(chosen) catch null;
            if (dup) |d| {
                fields.setSlice(bytes, d.ptr, d.len);
                changed = true;
            }
            c.igCloseCurrentPopup();
        }
        c.igEndPopup();
    }
    if (kind == .data and !ctx.readonly and !ctx.e.isNull() and f.hint.exts.len == 1 and std.mem.eql(u8, f.hint.exts[0], data_files.anim2d)) {
        if (ed.inspector.marks.smallButton("new_sheet:{s}", .{ctx.at()}, "New sheet...")) {
            const dup = if (ed.sheet_editor.newSheet(ed, ctx.e)) |made| ed.doc.keptText(made) catch null else null;
            if (dup) |d| {
                fields.setSlice(bytes, d.ptr, d.len);
                return true;
            }
        }
        if (c.igIsItemHovered(0)) c.igSetTooltip("Make a .anim2d file for the texture of the entity's Sprite2D, with a grid guessed from the image, and open it in the Sprite Sheet panel.");
    }
    if (kind == .data and !ctx.readonly and !ctx.e.isNull() and f.hint.exts.len == 1 and std.mem.eql(u8, f.hint.exts[0], data_files.tileset)) {
        const dup = if (ed.tile_paint.newSet(.{ .ed = ed, .key = ctx.at() })) |made| ed.doc.keptText(made) catch null else null;
        if (dup) |d| {
            fields.setSlice(bytes, d.ptr, d.len);
            return true;
        }
    }
    if (current.len == 0) return changed;
    const files = &ed.run_assets.files;
    switch (kind) {
        .texture => {
            if (!files.has(current)) {
                ig.textColoredf(missing_col, "missing", .{});
            } else thumbnail(.{ .assets = ed.run_assets, .path = current, .max_w = 120, .max_h = 56 });
        },
        .data => switch (dataNote(&ed.doc, files, &f.hint, current)) {
            .ok => {},
            .wrong_ext => wrongExt(&f.hint),
            .missing => ig.textColoredf(missing_col, "missing", .{}),
            .unowned => ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "not a file of this kind", .{}),
        },
        .scene, .material => if (ctx.missingFile(f, current, kind)) ig.textColoredf(missing_col, "missing", .{}),
        .model => if (Assets.isBuiltinMesh(current)) ig.textColoredf(ok_col, "builtin", .{}) else if (!f.hint.extFits(current)) {
            wrongExt(&f.hint);
        } else if (files.has(current)) ig.textColoredf(ok_col, "model", .{}) else ig.textColoredf(missing_col, "missing", .{}),
        .sound, .font, .other, .panorama => {
            if (!f.hint.extFits(current)) {
                wrongExt(&f.hint);
            } else if (files.has(current)) ig.textColoredf(ok_col, "{s}", .{@tagName(kind)}) else ig.textColoredf(missing_col, "missing", .{});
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

pub fn thumbnail(o: struct { assets: *RunAssets, path: []const u8, max_w: f32, max_h: f32 }) void {
    const max_w = o.max_w;
    const max_h = o.max_h;
    const tex = o.assets.texture(o.path);
    if (tex.view.id == 0 or tex.w < 1 or tex.h < 1) return;
    const k = @min(@min(max_w / tex.w, max_h / tex.h), 1.0);
    const size = ig.v2(tex.w * k, tex.h * k);
    c.igImageEx(ig.imageRef(tex.view), size, ig.v2(0, 0), ig.v2(1, 1));
    if (c.igIsItemHovered(0)) {
        if (c.igBeginTooltip()) {
            const kk = @min(@min(360 / tex.w, 360 / tex.h), 2.0);
            c.igImageEx(ig.imageRef(tex.view), ig.v2(tex.w * kk, tex.h * kk), ig.v2(0, 0), ig.v2(1, 1));
            ig.textColoredf(dim, "{s}   {d:.0} x {d:.0}", .{ o.path, tex.w, tex.h });
            c.igEndTooltip();
        }
    }
    c.igSameLine();
    ig.textColoredf(dim, "{d:.0} x {d:.0}", .{ tex.w, tex.h });
}

fn styleSection(ctx: *FieldRows, path_bytes: []u8) void {
    const path = scene.pick.sliceBytes(path_bytes);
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

pub fn drawStyleRows(ed: *Editor, set: usize, path: []const u8, readonly: bool) void {
    const doc = &ed.doc;
    const live = doc.dataBytes(set, path) catch {
        c.igTableNextRow();
        _ = c.igTableSetColumnIndex(0);
        ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "cannot read {s}", .{path});
        return;
    };
    var sctx: FieldRows = .{ .ed = ed, .sid = 0, .e = Entity.null_entity, .entry = 0, .prefab = false, .readonly = readonly, .parent = &doc.dataSets()[set].fields, .parent_bytes = live };
    const before = doc.takeDataBefore(set, path) catch return;
    defer doc.freeBytes(before);
    for (doc.dataSets()[set].fields.fields) |*f| {
        if (!fields.shown(&doc.dataSets()[set].fields, live, f)) continue;
        sctx.path_len = 0;
        sctx.where_len = 0;
        _ = sctx.pushWhere("{s}", .{path});
        sctx.drawField(f, live[f.offset..][0..f.size]);
    }
    if (sctx.changed) {
        doc.commitData(.{ .set = set, .path = path, .before = before, .merge = c.igIsAnyItemActive(), .label = "Edit style" }) catch |err| doc.opts.console.err("edit style: {s}", .{@errorName(err)});
    }
}

fn widget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    switch (f.kind) {
        .bool => return c.igCheckbox(ui.lbl("##v"), @ptrCast(bytes.ptr)),
        .int => return if (f.hint.bits != null or f.hint.layers_of != null) ctx.bitsWidget(f, bytes) else if (f.hint.pick) |p| ctx.pickWidget(f, bytes, p) else ctx.intWidget(f, bytes),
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
        .@"enum" => return ctx.enumWidget(f, bytes),
        .vec2 => {
            const p: *[2]f32 = @ptrCast(@alignCast(bytes.ptr));
            const ch = c.igDragFloat2Ex(ui.lbl("##v"), p, hintSpeed(f), f.hint.min orelse 0, f.hint.max orelse 0, "%.2f", 0);
            if (f.hint.pivot_of) |of| return ctx.pivotButtons(of, p) or ch;
            return ch;
        },
        .vec3 => {
            const p: *[3]f32 = @ptrCast(@alignCast(bytes.ptr));
            const ch = c.igDragFloat3Ex(ui.lbl("##v"), p, hintSpeed(f), f.hint.min orelse 0, f.hint.max orelse 0, "%.2f", 0);
            ui.marks.mark("num:{s}", .{ctx.at()});
            return ch;
        },
        .quat => return ctx.quatWidget(f, bytes),
        .color => {
            const p: *[4]f32 = @ptrCast(@alignCast(bytes.ptr));
            return c.igColorEdit4(ui.lbl("##v"), p, c.ImGuiColorEditFlags_AlphaBar | c.ImGuiColorEditFlags_Float);
        },
        .rect => {
            const p: *[4]f32 = @ptrCast(@alignCast(bytes.ptr));
            return c.igDragFloat4Ex(ui.lbl("##v"), p, hintSpeed(f), f.hint.min orelse 0, f.hint.max orelse 0, "%.2f", 0);
        },
        .entity => return ctx.entityWidget(f, bytes),
        .string => return ctx.stringWidget(f, bytes),
        .optional => return ctx.optionalWidget(f, bytes),
        .@"union" => return ctx.unionWidget(f, bytes),
        .dynamic => return ctx.dynamicWidget(f, bytes),
        .void => {
            ig.textColoredf(dim, "(tag)", .{});
            return false;
        },
        .@"struct" => {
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
                const sub = bytes[sf.offset..][0..sf.size];
                const asset: ?scene.AssetKind = if (sf.kind == .string) sf.hint.asset else null;
                c.igSetNextItemWidth(if (asset != null) -34 else -std.math.floatMin(f32));
                const missing = if (asset) |kind| ctx.missingFile(sf, scene.pick.sliceBytes(sub), kind) else false;
                if (missing) c.igPushStyleColorImVec4(c.ImGuiCol_Text, missing_col);
                if (ctx.widget(sf, sub)) changed = true;
                if (missing) {
                    c.igPopStyleColor();
                    ui.marks.mark("missing:{s}", .{ctx.at()});
                }
                if (asset) |kind| {
                    if (ctx.assetControls(sf, sub, kind)) changed = true;
                }
                c.igPopID();
                c.igPopID();
                ctx.where_len = sub_where;
            }
            ctx.parent, ctx.parent_bytes = outer;
            return changed;
        },
        .array, .slice, .list => {
            const el = f.elem.?;
            const n = f.itemCount(bytes);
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
                if (ctx.widget(&item, base[i * el.size ..][0..el.size])) changed = true;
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
    size: usize = 0,

    fn begin(ctx: *FieldRows, f: *const Field, bytes: []u8) SliceEdit {
        if (f.kind == .array) return .{ .base = bytes };
        if (f.kind == .list) return .{ .base = f.itemBytes(bytes) };
        const size = f.elem.?.size;
        const sl = scene.pick.sliceBytes(bytes);
        if (sl.len == 0) return .{ .base = bytes[0..0], .size = size };
        const live = @constCast(sl.ptr)[0 .. sl.len * size];
        const copy = ctx.ed.gpa.alignedAlloc(u8, .@"16", live.len) catch return .{ .base = live };
        @memcpy(copy, live);
        return .{ .base = copy, .scratch = copy, .n = sl.len, .size = size };
    }

    fn appendCopyOfLast(w: *SliceEdit, ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
        const size = f.elem.?.size;
        if (f.kind == .list) {
            const n = f.itemCount(bytes);
            if (n >= f.len) return false;
            f.list.?.setLen(bytes, n + 1);
            w.base = f.itemBytes(bytes);
            if (n > 0) @memcpy(w.base[n * size ..][0..size], w.base[(n - 1) * size ..][0..size]) else if (f.elem.?.fresh) |fresh| fresh(w.base[0..size]) else {
                @memset(w.base[0..size], 0);
                if (f.elem.?.un) |un| un.setTag(w.base[0..size], 0);
            }
            return true;
        }
        const old = w.base[0 .. w.n * size];
        const copy = ctx.ed.gpa.alignedAlloc(u8, .@"16", old.len + size) catch return false;
        @memcpy(copy[0..old.len], old);
        if (w.n > 0) @memcpy(copy[old.len..], old[old.len - size ..]) else if (f.elem.?.fresh) |fresh| fresh(copy[old.len..]) else {
            @memset(copy[old.len..], 0);
            if (f.elem.?.un) |un| un.setTag(copy[old.len..], 0);
        }
        if (w.scratch) |s| ctx.ed.gpa.free(s);
        w.scratch = copy;
        w.base = copy;
        w.n += 1;
        return true;
    }

    fn shrink(w: *SliceEdit, f: *const Field, bytes: []u8) bool {
        if (f.kind == .list) {
            const n = f.itemCount(bytes);
            if (n == 0) return false;
            f.list.?.setLen(bytes, n - 1);
            w.base = f.itemBytes(bytes);
            return true;
        }
        if (w.n == 0) return false;
        w.n -= 1;
        return true;
    }

    fn end(w: *SliceEdit, ctx: *FieldRows, bytes: []u8, changed: bool) void {
        const copy = w.scratch orelse return;
        defer ctx.ed.gpa.free(copy);
        if (!changed) return;
        const kept = ctx.ed.doc.pool.allocator().alignedAlloc(u8, .@"16", w.n * w.size) catch return;
        @memcpy(kept, copy[0..kept.len]);
        fields.setSlice(bytes, kept.ptr, w.n);
    }
};

const pivot_presets = [9]struct { label: [:0]const u8, name: []const u8, fx: f32, fy: f32 }{
    .{ .label = "TL", .name = "top_left", .fx = -0.5, .fy = -0.5 },
    .{ .label = "T", .name = "top", .fx = 0, .fy = -0.5 },
    .{ .label = "TR", .name = "top_right", .fx = 0.5, .fy = -0.5 },
    .{ .label = "L", .name = "left", .fx = -0.5, .fy = 0 },
    .{ .label = "C", .name = "centre", .fx = 0, .fy = 0 },
    .{ .label = "R", .name = "right", .fx = 0.5, .fy = 0 },
    .{ .label = "BL", .name = "bottom_left", .fx = -0.5, .fy = 0.5 },
    .{ .label = "B", .name = "bottom", .fx = 0, .fy = 0.5 },
    .{ .label = "BR", .name = "bottom_right", .fx = 0.5, .fy = 0.5 },
};

fn pivotButtons(ctx: *FieldRows, of: scene.Hint.PivotOf, p: *[2]f32) bool {
    const ui = &ctx.ed.inspector;
    var size = m.Vec2{};
    var tex: []const u8 = "";
    for (ctx.parent.fields) |*sib| {
        const sib_bytes = ctx.parent_bytes[sib.offset..][0..sib.size];
        if (std.mem.eql(u8, sib.name, of.rect)) size = std.mem.bytesToValue(m.Rect, sib_bytes[0..@sizeOf(m.Rect)]).size;
        if (std.mem.eql(u8, sib.name, of.texture)) tex = scene.pick.sliceBytes(sib_bytes);
    }
    if (size.x <= 0 or size.y <= 0) {
        if (tex.len > 0 and ctx.ed.run_assets.files.has(tex)) {
            const t = ctx.ed.run_assets.texture(tex);
            size = .{ .x = t.w, .y = t.h };
        }
    }
    var changed = false;
    c.igBeginDisabled(size.x <= 0 or size.y <= 0);
    defer c.igEndDisabled();
    for (pivot_presets, 0..) |pr, i| {
        if (i > 0) c.igSameLine();
        if (ui.marks.smallButton("pivot:{s}", .{pr.name}, pr.label)) {
            p[0] = pr.fx * size.x;
            p[1] = pr.fy * size.y;
            changed = true;
        }
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [64]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "Pivot at the {s} of the region", .{pr.name}).ptr);
        }
    }
    return changed;
}

fn quatWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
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

fn intWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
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
    ui.marks.mark("num:{s}", .{ctx.at()});
    if (ch) {
        const bits_size: usize = f.size;
        @memcpy(bytes[0..bits_size], scratch[0..bits_size]);
    }
    return ch;
}

fn enumWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    const v = fields.readInt(f, bytes);
    const idx: usize = fields.enumIndex(f, v) orelse f.names.len;
    var pb: [64]u8 = undefined;
    const preview = if (idx < f.names.len) ig.labelf(&pb, "{s}", .{f.names[idx]}) else ig.labelf(&pb, "{d}", .{v});
    var changed = false;
    const open = c.igBeginCombo(ui.lbl("##v"), preview.ptr, 0);
    ui.marks.mark("enum:{s}", .{ctx.at()});
    if (open) {
        for (f.names, 0..) |n, i| {
            var nb: [64]u8 = undefined;
            const hit = c.igSelectableEx(ig.labelf(&nb, "{s}", .{n}).ptr, i == idx, 0, ig.v2(0, 0));
            ui.marks.mark("opt:{s}", .{n});
            if (hit) {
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
        if (name.len > 0 and p.filter.len > 0 and ig.indexOfIgnoreCase(name, p.filter) == null) return;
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
        const shown = if (name.len == 0) "None" else name;
        const hit = c.igSelectableEx(ig.labelf(&sb, "{s}", .{shown}).ptr, std.mem.eql(u8, name, p.current), 0, ig.v2(0, 0));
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

fn pickWidget(ctx: *FieldRows, f: *const Field, bytes: []u8, pick: scene.Pick) bool {
    const ui = &ctx.ed.inspector;
    const ed = ctx.ed;
    var nb: [24]u8 = undefined;
    const current: []const u8 = if (f.kind == .int) std.mem.print(&nb, "{d}", .{fields.readInt(f, bytes)}) catch "" else blk: {
        break :blk scene.pick.sliceBytes(bytes);
    };
    var pb: [160]u8 = undefined;
    const has_none = pick == .collision_layer and pick.collision_layer.none;
    const empty = if (has_none) "None" else "(none)";
    const preview = ig.labelf(&pb, "{s}", .{if (current.len == 0) empty else current});
    const open = c.igBeginCombo(ui.lbl("##v"), preview.ptr, 0);
    ui.marks.mark("pick:{s}", .{ctx.at()});
    ui.marks.mark("pick_text:{s}:{s}", .{ ctx.at(), preview });
    if (!open) return false;
    defer c.igEndCombo();
    ui.filterBox();
    var p: PickList = .{ .filter = std.mem.sliceTo(&ui.entity_filter, 0), .current = current, .marks = &ui.marks };
    var listed: Listed = .{ .gpa = ed.gpa, .list = &p };
    defer listed.names.deinit(ed.gpa);
    if (!ctx.e.isNull()) {
        const req = ctx.request(f, pick);
        _ = req.choices(.{ .ctx = &listed, .add = Listed.add });
    }
    if (pick == .signal) for (0..ed.doc.tabCount()) |tab| {
        for (ed.doc.tabSignals(tab) catch &.{}) |name| {
            if (!listed.has(name)) Listed.add(&listed, .{ .name = name });
        }
    };
    const typed_fits = f.kind != .int or if (std.fmt.parseInt(i64, p.filter, 10)) |_| true else |_| false;
    if (p.filter.len > 0 and !p.exact and typed_fits) {
        var ub: [160]u8 = undefined;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        const use_typed = c.igSelectableEx(ig.labelf(&ub, "Use '{s}'", .{p.filter}).ptr, false, 0, ig.v2(0, 0));
        ui.marks.mark("typed:{s}", .{ctx.at()});
        if (use_typed) {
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
        const dup = ed.doc.keptText(chosen) catch return false;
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

const Listed = struct {
    gpa: std.mem.Allocator,
    list: *PickList,
    names: std.ArrayList([]const u8) = .empty,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const s: *Listed = @ptrCast(@alignCast(ctx));
        s.names.append(s.gpa, choice.name) catch @panic("editor: out of memory");
        PickList.add(s.list, choice);
    }

    fn has(s: *const Listed, name: []const u8) bool {
        for (s.names.items) |old| if (std.mem.eql(u8, old, name)) return true;
        return false;
    }
};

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

fn bitsWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    var bn: BitNames = .{};
    var width: u16 = @min(f.bits, 64);
    if (f.hint.bits) |group| _ = scene.pick.Table.bitNames(ctx.ed.doc.world(), group, .{ .ctx = &bn, .add = BitNames.add });
    if (f.hint.layers_of) |collider| if (ctx.ed.doc.reg.find(collider)) |i| {
        const names = ctx.ed.doc.reg.entries[i].collision_layers;
        for (names) |name| BitNames.add(&bn, .{ .name = name });
        if (names.len > 0) width = @min(width, @as(u16, @intCast(names.len)));
    };
    var slices: [64][]const u8 = undefined;
    for (0..bn.n) |i| slices[i] = bn.names[i][0..bn.lens[i]];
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

fn stringWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    if (f.hint.pick) |p| return ctx.pickWidget(f, bytes, p);
    var buf: [256:0]u8 = @splat(0);
    const sl = scene.pick.sliceBytes(bytes);
    const n = @min(sl.len, buf.len - 1);
    if (n > 0) @memcpy(buf[0..n], sl[0..n]);
    if (c.igInputText(ui.lbl("##v"), &buf, buf.len, 0)) {
        const text = std.mem.sliceTo(&buf, 0);
        const dup = ctx.ed.doc.keptText(text) catch return false;
        fields.setSlice(bytes, dup.ptr, dup.len);
        return true;
    }
    return false;
}

fn unionWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    const idx = fields.unionIndex(f, bytes);
    var pb: [64]u8 = undefined;
    var changed = false;
    const open = c.igBeginCombo(ui.lbl("##variant"), ig.labelf(&pb, "{s}", .{f.names[idx]}).ptr, c.ImGuiComboFlags_HeightLarge);
    ui.marks.mark("variant:{s}", .{ctx.at()});
    if (open) {
        var allowed: NameSet = .{};
        var filtered = false;
        if (f.hint.pick) |p| if (!ctx.e.isNull()) {
            const req = ctx.request(f, p);
            filtered = req.choices(.{ .ctx = &allowed, .add = NameSet.add }) == .listed;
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
        if (ctx.widget(pf, fields.unionPayload(f, bytes))) changed = true;
        c.igPopID();
    }
    return changed;
}

fn dynamicWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
    const ui = &ctx.ed.inspector;
    const ops = f.dyn.?;
    const pool = ctx.ed.doc.pool.allocator();
    const held = ops.index(bytes);
    const kept = if (ops.kept) |get| get(bytes) else null;
    var pb: [64]u8 = undefined;
    var changed = false;
    const open = c.igBeginCombo(ui.lbl("##type"), ig.labelf(&pb, "{s}", .{if (held) |i| ops.name(i) else if (kept) |k| k.name else "none"}).ptr, 0);
    ui.marks.mark("type:{s}", .{ctx.at()});
    if (open) {
        const none_hit = c.igSelectableEx("none", held == null and kept == null, 0, ig.v2(0, 0));
        ui.marks.mark("opt:none", .{});
        if (none_hit and (held != null or kept != null)) {
            ops.set(bytes, null, &.{});
            changed = true;
        }
        for (0..ops.count()) |i| {
            var nb: [64]u8 = undefined;
            const hit = c.igSelectableEx(ig.labelf(&nb, "{s}", .{ops.name(i)}).ptr, held == i, 0, ig.v2(0, 0));
            ui.marks.mark("opt:{s}", .{ops.name(i)});
            if (!hit or held == i) continue;
            const size = ops.field(i).size;
            const mem = (pool.rawAlloc(size, ops.alignment(i), @returnAddress()) orelse continue)[0..size];
            ops.initDefault(i, mem);
            ops.set(bytes, i, mem);
            changed = true;
        }
        c.igEndCombo();
    }
    const now = ops.index(bytes) orelse {
        const k = (if (ops.kept) |get| get(bytes) else null) orelse return changed;
        ig.textColoredf(ig.v4(1, 0.5, 0.45, 1), "this build has no {s} {s}: kept as the file has it", .{ ops.what, k.name });
        ui.marks.mark("unread:{s}", .{ctx.at()});
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.igBeginDisabled(true);
        ig.textf("{s}", .{k.text});
        c.igEndDisabled();
        return changed;
    };
    const ef = ops.field(now);
    const live = ops.payload(bytes);
    const scratch = (ctx.ed.gpa.rawAlloc(live.len, ops.alignment(now), @returnAddress()) orelse return changed)[0..live.len];
    defer ctx.ed.gpa.rawFree(scratch, ops.alignment(now), @returnAddress());
    @memcpy(scratch, live);
    const old_where = ctx.pushWhere(".{s}", .{ops.name(now)});
    defer ctx.where_len = old_where;
    c.igPushID("payload");
    defer c.igPopID();
    if (!ctx.widget(ef, scratch)) return changed;
    const mem = (pool.rawAlloc(scratch.len, ops.alignment(now), @returnAddress()) orelse return changed)[0..scratch.len];
    @memcpy(mem, scratch);
    ops.set(bytes, now, mem);
    return true;
}

fn optionalWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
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
        if (ctx.widget(&item, fields.optionalPayload(f, bytes))) changed = true;
        c.igPopID();
    }
    return changed;
}

fn entityWidget(ctx: *FieldRows, f: *const Field, bytes: []u8) bool {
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
        ui.filterBox();
        if (c.igSelectableEx("None", ent.isNull(), 0, ig.v2(0, 0))) {
            ent.* = Entity.null_entity;
            changed = true;
        }
        const with: ?scene.pick.Request = if (f.hint.pick) |p| (if (p == .entity_with) ctx.request(f, p) else null) else null;
        const filter = std.mem.sliceTo(&ui.entity_filter, 0);
        var shown: usize = 0;
        for (ed.items.items) |it| {
            if (with) |*req| if (!ent.eql(it.e) and !req.entityAccepted(it.e)) continue;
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
