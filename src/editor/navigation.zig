const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const profile = @import("../profile.zig");
const std = @import("std");
const stm = @import("sokol").time;
const c = ig.c;
const console = @import("console.zig");
const doc_mod = @import("doc.zig");
const panels = @import("panels.zig");
const state = @import("state.zig");

const nav3d = if (profile.has3d) @import("../nav3d/nav3d.zig") else struct {};
const nav2d = @import("../nav2d/nav2d.zig");
const Editor = state.Editor;
const Doc = doc_mod.Doc;

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Error3 = if (profile.has3d) nav3d.Error else error{};

pub const BakeError = doc_mod.Error || Error3 || nav2d.Error || error{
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

const Baked = struct { blob: []u8, polygons: u32 };

const Three = struct {
    const mod = nav3d;
    // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
    const Mesh = nav3d.NavMesh3D;
    const module = "nav3d";
    const component = "NavMesh3D";
    const unit = "polygons";
    const update_first = true;

    fn bakeLevel(w: *ecs.World, gpa: std.mem.Allocator) BakeError!Baked {
        const r = try nav3d.bakeLevel(w, gpa);
        return .{ .blob = r.blob, .polygons = r.polygons };
    }

    fn why(err: BakeError) []const u8 {
        return switch (err) {
            error.NoWalkable => "no floor of the scene is walkable with these settings",
            else => @errorName(err),
        };
    }
};

const Two = struct {
    const mod = nav2d;
    const Mesh = nav2d.NavMesh2D;
    const module = "nav2d";
    const component = "NavMesh2D";
    const unit = "triangles";
    const update_first = false;

    fn bakeLevel(w: *ecs.World, gpa: std.mem.Allocator) BakeError!Baked {
        var mesh = try nav2d.bakeLevel(w, gpa);
        defer mesh.deinit();
        return .{ .blob = try mesh.save(gpa), .polygons = @intCast(mesh.tris.len) };
    }

    fn why(err: BakeError) []const u8 {
        return @errorName(err);
    }
};

const Kind = enum { d3, d2 };

fn kindOf(w: *ecs.World) ?Kind {
    const has2 = w.resource(nav2d.world.Nav) != null;
    if (comptime profile.has3d) {
        const only2 = has2 and nav3d.firstNavMesh(w) == null and nav2d.firstNavMesh(w) != null;
        if (w.resource(nav3d.world.Nav) != null and !only2) return .d3;
    }
    return if (has2) .d2 else null;
}

fn shown(ed: *Editor) ?Kind {
    const kind = kindOf(ed.doc.world()) orelse return null;
    return if ((kind == .d3) == ed.is3d) kind else null;
}

pub fn present(ed: *Editor) bool {
    return shown(ed) != null;
}

fn Impl(B: type) type {
    return struct {
        fn run(d: *Doc, opt: BakeOptions) BakeError!Report {
            const w = d.world();
            const comp = B.mod.firstNavMesh(w) orelse return error.NoNavMesh;
            if (comp.asset.len == 0) return error.NoAsset;
            var ab: [400]u8 = undefined;
            if (comp.asset.len > ab.len) return error.NoAsset;
            const asset = ab[0..comp.asset.len];
            @memcpy(asset, comp.asset);
            const stamp = B.mod.sourceHash(w) orelse return error.NoBakeSource;

            try d.closeEdit();
            var report: Report = .{};
            const t0 = stm.now();
            const baked = if (B.update_first) settled: {
                const text = try d.sceneBytes();
                defer d.gpa.free(text);
                w.update(0);
                const result = B.bakeLevel(w, d.gpa);
                report.ms = stm.ms(stm.since(t0));
                d.reloadTimed(text);
                break :settled try result;
            } else try B.bakeLevel(w, d.gpa);
            defer d.gpa.free(baked.blob);
            if (!B.update_first) report.ms = stm.ms(stm.since(t0));

            const path = if (opt.out_dir) |dir|
                std.mem.printSentinel(&report.path_buf, "{s}/{s}", .{ dir, asset }, 0) catch return error.WriteFailed
            else
                fileio.assetPath(&report.path_buf, asset);
            report.path_len = path.len;
            report.polygons = baked.polygons;
            report.bytes = baked.blob.len;
            report.stamp = stamp;
            try B.mod.save(path, baked.blob);
            try B.mod.saveStamp(path, stamp);
            try B.mod.setBaked(d.world(), baked.blob, stamp);
            return report;
        }

        fn why(err: BakeError) []const u8 {
            return switch (err) {
                error.NotInEditMode => "stop the game first",
                error.NoNavMesh => "the scene has no " ++ B.component ++ " component",
                error.NoAsset => "the " ++ B.component ++ " names no file: set its asset",
                error.NoBakeSource => "the game does not say which colliders to bake: call " ++ B.module ++ ".bakeFrom(&world, Layer)",
                error.NoGeometry => "the scene has no static colliders",
                error.BadSettings => "a setting of the " ++ B.component ++ " is zero or negative, or the cells are too small for the level",
                error.WriteFailed => "cannot write the file",
                else => B.why(err),
            };
        }

        fn runAndReport(ed: *Editor, opt: BakeOptions) void {
            const r = run(&ed.doc, opt) catch |err| {
                console.err("bake navigation: {s}", .{why(err)});
                ed.setStatus("navigation bake failed", .{});
                return;
            };
            console.info("bake navigation: {d} " ++ B.unit ++ ", {d} bytes in {d:.1} ms, written to {s} (a derived file: not an undo step)", .{ r.polygons, r.bytes, r.ms, r.path() });
            ed.setStatus("navigation baked: {d} " ++ B.unit, .{r.polygons});
            panels.scanAssets(ed);
        }

        fn isMesh(d: *Doc, entry: usize) bool {
            return d.reg.indexOf(B.Mesh) == entry;
        }

        fn levelEdited(ed: *Editor) void {
            ed.nav_revision = ed.doc.revision;
            B.mod.levelChanged(ed.doc.world());
        }

        fn draw(ed: *Editor) void {
            const sid = ed.doc.selected;
            if (!ed.show_nav and sid == null) return;
            const w = ed.doc.world();
            B.mod.resolve(w);
            if (!B.mod.ready(w)) return;
            debug.scene_view_only = true;
            defer debug.scene_view_only = false;
            const d = debug.of(w);
            if (ed.show_nav) _ = B.mod.drawMesh(w, d, .{ .color = B.mod.draw.mesh_color });
            const e = ed.doc.entity(sid orelse return) orelse return;
            _ = B.mod.drawAgentPath(.{ .w = w, .d = d, .e = e, .preview = ed.doc.mode == .edit });
        }
    };
}

const Impl3 = Impl(Three);
const Impl2 = Impl(Two);

/// Bakes the edited scene's static colliders with the settings of its `NavMesh3D` or `NavMesh2D`, writes the file
/// the component names into the asset folder with its stamp, and loads it into the edited world. The scene and
/// the undo history do not change: the file is derived, and Undo does not take a bake back. Only in edit mode.
pub fn bake(d: *Doc, opt: BakeOptions) BakeError!Report {
    if (!d.editable()) return error.NotInEditMode;
    const kind = kindOf(d.world()) orelse return error.NoNavigation;
    if (comptime profile.has3d) {
        if (kind == .d3) return Impl3.run(d, opt);
    }
    return Impl2.run(d, opt);
}

pub fn bakeAndReport(ed: *Editor, opt: BakeOptions) void {
    const kind = kindOf(ed.doc.world()) orelse {
        console.err("bake navigation: the game does not use navigation (nav3d.install or nav2d.install)", .{});
        ed.setStatus("navigation bake failed", .{});
        return;
    };
    if (comptime profile.has3d) {
        if (kind == .d3) return Impl3.runAndReport(ed, opt);
    }
    Impl2.runAndReport(ed, opt);
}

/// Runs a bake a panel asked for, before the frame's panels are drawn: a bake can build the scene again.
pub fn applyRequests(ed: *Editor) void {
    if (!ed.nav_bake_request) return;
    ed.nav_bake_request = false;
    bakeAndReport(ed, .{});
}

const bake_tip = "Collects the scene's static colliders, bakes them with these settings and writes the file into the asset folder.\nIt writes a derived file: Undo does not take a bake back.";

pub fn menuItem(ed: *Editor) void {
    if (!present(ed)) return;
    c.igSeparator();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (c.igMenuItemEx("Bake navigation", null, false, ed.doc.editable())) ed.nav_bake_request = true;
    if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip(bake_tip);
}

pub fn inspectorControls(ed: *Editor, entry: usize) void {
    const kind = shown(ed) orelse return;
    const mesh_entry = switch (kind) {
        .d3 => if (comptime profile.has3d) Impl3.isMesh(&ed.doc, entry) else false,
        .d2 => Impl2.isMesh(&ed.doc, entry),
    };
    if (!mesh_entry) return;
    const off = !ed.doc.editable();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (off) c.igBeginDisabled(true);
    if (c.igButton("Bake navigation")) ed.nav_bake_request = true;
    if (off) c.igEndDisabled();
    if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip(bake_tip);
    c.igSameLine();
    c.igTextDisabled("writes the file, no undo");
}

/// Tells the navigation module that an edit changed the scene, so the stale note hashes the level again. Never
/// while the game runs: the note then keeps the hash of the level as Play started it.
pub fn sync(ed: *Editor) void {
    const d = &ed.doc;
    if (d.mode != .edit or ed.nav_revision == d.revision) return;
    const kind = kindOf(d.world()) orelse return;
    if (comptime profile.has3d) {
        if (kind == .d3) return Impl3.levelEdited(ed);
    }
    Impl2.levelEdited(ed);
}

pub fn overlay(ed: *Editor) void {
    if (comptime !debug.compiled) return;
    const kind = shown(ed) orelse return;
    sync(ed);
    if (comptime profile.has3d) {
        if (kind == .d3) return Impl3.draw(ed);
    }
    Impl2.draw(ed);
}
