const std = @import("std");
const stm = @import("sokol").time;
const profile = @import("../profile.zig");
const debug = @import("../debug.zig");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const c = ig.c;
const console = @import("console.zig");
const state = @import("state.zig");
const doc_mod = @import("doc.zig");
const panels = @import("panels.zig");

const nav = if (profile.has3d) @import("../nav/nav.zig") else struct {};
const Editor = state.Editor;
const Doc = doc_mod.Doc;

pub const BakeError = doc_mod.Error || nav.Error || error{
    /// The game did not install the navigation module, or the build has no 3D.
    NoNavigation,
    NoNavMesh,
    NoAsset,
};

pub const BakeOptions = struct {
    /// Where the file and its stamp go instead of the asset folder: `<out_dir>/<asset>`. For checks
    /// that must not write into a project.
    out_dir: ?[]const u8 = null,
};

pub const Report = struct {
    polygons: u32 = 0,
    bytes: usize = 0,
    /// The hash of the level the mesh was baked from, as its stamp holds it.
    stamp: u64 = 0,
    /// Wall time of collecting and baking.
    ms: f64 = 0,
    path_buf: [600]u8 = undefined,
    path_len: usize = 0,

    pub fn path(r: *const Report) []const u8 {
        return r.path_buf[0..r.path_len];
    }
};

pub fn present(ed: *Editor) bool {
    if (comptime !profile.has3d) return false;
    return ed.is3d and ed.doc.world().resource(nav.world.Nav) != null;
}

/// Bakes the edited scene's static colliders with the settings of its `NavMesh`, writes the file the component
/// names into the asset folder with its stamp, and loads it into the edited world. The scene and the undo history
/// do not change: the file is derived, and Undo does not take a bake back. Only in edit mode.
pub fn bake(d: *Doc, opt: BakeOptions) BakeError!Report {
    if (comptime !profile.has3d) return error.NoNavigation;
    if (!d.editable()) return error.NotInEditMode;
    const w = d.world();
    if (w.resource(nav.world.Nav) == null) return error.NoNavigation;
    const comp = nav.firstNavMesh(w) orelse return error.NoNavMesh;
    if (comp.asset.len == 0) return error.NoAsset;
    var ab: [400]u8 = undefined;
    if (comp.asset.len > ab.len) return error.NoAsset;
    const asset = ab[0..comp.asset.len];
    @memcpy(asset, comp.asset);
    const stamp = nav.sourceHash(w) orelse return error.NoBakeSource;

    try d.closeEdit();
    const text = try d.sceneBytes();
    defer d.gpa.free(text);
    var report: Report = .{};
    const t0 = stm.now();
    w.update(0);
    const result = nav.bakeLevel(w, d.gpa);
    report.ms = stm.ms(stm.since(t0));
    d.reloadTimed(text);
    const baked = try result;
    defer d.gpa.free(baked.blob);

    const path = if (opt.out_dir) |dir|
        std.fmt.bufPrintSentinel(&report.path_buf, "{s}/{s}", .{ dir, asset }, 0) catch return error.WriteFailed
    else
        fileio.assetPath(&report.path_buf, asset);
    report.path_len = path.len;
    report.polygons = baked.polygons;
    report.bytes = baked.blob.len;
    report.stamp = stamp;
    try nav.save(path, baked.blob);
    try nav.saveStamp(path, stamp);
    try nav.setBaked(d.world(), baked.blob, stamp);
    return report;
}

pub fn bakeAndReport(ed: *Editor, opt: BakeOptions) void {
    if (comptime !profile.has3d) return;
    const r = bake(&ed.doc, opt) catch |err| {
        const why: []const u8 = switch (err) {
            error.NotInEditMode => "stop the game first",
            error.NoNavigation => "the game does not use navigation (nav.install)",
            error.NoNavMesh => "the scene has no NavMesh component",
            error.NoAsset => "the NavMesh names no file: set its asset",
            error.NoBakeSource => "the game does not say which colliders to bake: call nav.bakeFrom(&world, Layer)",
            error.NoGeometry => "the scene has no static colliders",
            error.NoWalkable => "no floor of the scene is walkable with these settings",
            error.BadSettings => "a setting of the NavMesh is zero or negative, or the cells are too small for the level",
            error.WriteFailed => "cannot write the file",
            else => @errorName(err),
        };
        console.err("bake navigation: {s}", .{why});
        ed.setStatus("navigation bake failed", .{});
        return;
    };
    console.info("bake navigation: {d} polygons, {d} bytes in {d:.1} ms, written to {s} (a derived file: not an undo step)", .{ r.polygons, r.bytes, r.ms, r.path() });
    ed.setStatus("navigation baked: {d} polygons", .{r.polygons});
    panels.scanAssets(ed);
}

/// Runs a bake a panel asked for, before the frame's panels are drawn: a bake builds the scene again.
pub fn applyRequests(ed: *Editor) void {
    if (comptime !profile.has3d) return;
    if (!ed.nav_bake_request) return;
    ed.nav_bake_request = false;
    bakeAndReport(ed, .{});
}

const bake_tip = "Collects the scene's static colliders, bakes them with these settings and writes the file into the asset folder.\nIt writes a derived file: Undo does not take a bake back.";

pub fn menuItem(ed: *Editor) void {
    if (!present(ed)) return;
    c.igSeparator();
    if (c.igMenuItemEx("Bake navigation", null, false, ed.doc.editable())) ed.nav_bake_request = true;
    if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip(bake_tip);
}

pub fn inspectorControls(ed: *Editor, entry: usize) void {
    if (comptime !profile.has3d) return;
    if (ed.doc.reg.indexOf(nav.NavMesh) != entry or !present(ed)) return;
    const off = !ed.doc.editable();
    if (off) c.igBeginDisabled(true);
    if (c.igButton("Bake navigation")) ed.nav_bake_request = true;
    if (off) c.igEndDisabled();
    if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip(bake_tip);
    c.igSameLine();
    c.igTextDisabled("writes the file, no undo");
}

/// Never while the game runs: the note then keeps the hash of the level as Play started it.
pub fn sync(ed: *Editor) void {
    if (comptime !profile.has3d) return;
    const d = &ed.doc;
    if (d.mode != .edit or ed.nav_revision == d.revision) return;
    const w = d.world();
    if (w.resource(nav.world.Nav) == null) return;
    ed.nav_revision = d.revision;
    nav.levelChanged(w);
}

pub fn overlay(ed: *Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return;
    if (!present(ed)) return;
    sync(ed);
    const w = ed.doc.world();
    nav.resolve(w);
    if (!nav.ready(w)) return;
    debug.scene_view_only = true;
    defer debug.scene_view_only = false;
    const d = debug.of(w);
    if (ed.show_nav) _ = nav.drawMesh(w, d, .{ .color = nav.draw.mesh_color });
    const sid = ed.doc.selected orelse return;
    const e = ed.doc.entity(sid) orelse return;
    _ = nav.drawAgentPath(w, d, e, ed.doc.mode == .edit);
}
