//! The Animation Graph Editor panel: a node editor for `.animgraph` files.
//!
//! Every change is one undo step of the document (`anim_edit`). Save writes the file in the format the
//! game loads, and the edited scene is built again so it runs the saved graph. A running game always
//! runs the saved file, never unsaved edits.
//!
//! Preview. In edit mode the panel compiles the file as it is edited and replays it with
//! `anim_debug.Preview`: from the saved state of the entity that uses the graph (the selected one, else
//! the first in the scene), with the parameter values set in the panel, for the time on the slider. Clip
//! lengths and joint names come from that entity's model or 2D rig; without one every clip lasts a
//! second. While the game plays, the canvas shows the entity's running graph and the parameter widgets
//! write its live parameters.
//!
//! A scripted session or a test finds every widget by name: `rect("add_state")` is where it was drawn in
//! the last frame.
const anim = @import("../anim/anim.zig");
const data_files = @import("../data_files.zig");
const ecs = @import("../ecs/ecs.zig");
const graph = @import("../anim/graph.zig");
const graph_text = @import("../anim/graph_text.zig");
const ig = @import("ig.zig");
const profile = @import("../profile.zig");
const skel2d = @import("../skel2d.zig");
const std = @import("std");
const c = ig.c;
const anim_debug = @import("anim_debug.zig");
const anim_edit = @import("anim_edit.zig");
const anim_validate = @import("anim_validate.zig");
const Console = @import("console.zig").Console;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const widgets = @import("widgets.zig");

const render3d_graph = if (profile.has3d) @import("../render3d/anim_graph.zig") else struct {};
const render3d_anim = if (profile.has3d) @import("../render3d/anim.zig") else struct {};
const render3d_assets = if (profile.has3d) @import("../render3d/assets.zig") else struct {};
const render3d_comps = if (profile.has3d) @import("../render3d/components.zig") else struct {};

const Allocator = std.mem.Allocator;
const Doc = doc_mod.Doc;
pub const Edit = anim_edit.Edit;
const Graph = graph.Graph;
const Node = graph.Node;
const AnimGraph = graph.AnimGraph;
const Compiled = graph.Compiled;

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const accent = ig.v4(1.0, 0.82, 0.35, 1.0);
const red = ig.v4(1.0, 0.45, 0.4, 1.0);
const box_w: f32 = 170;
const box_h: f32 = 46;
const any_w: f32 = 86;
const any_h: f32 = 26;
const left_w: f32 = 300;
const right_w: f32 = 340;
const bottom_h: f32 = 150;
const pad_size: f32 = 220;

pub const Sel = union(enum) {
    none,
    node: u32,
    transition: struct { machine: u32, index: usize },
    layer: u32,
    mask: usize,
};

const Override = struct { name: [48]u8 = undefined, len: u8 = 0, value: f32 = 0 };

/// What the panel drew last, for a scripted session and the tests.
pub const Shown = struct {
    /// The canvas shows the running game's graph, not a preview.
    live: bool = false,
    /// A preview or a running graph is shown: the weights and the active state are valid.
    running: bool = false,
    ticks: u32 = 0,
    /// The machine on the canvas, its current state, the state it is going to (0 for none), the index
    /// of that transition in the file and how far it is, 0 to 1.
    machine: u32 = 0,
    active: u32 = 0,
    next: u32 = 0,
    transition: ?usize = null,
    progress: f32 = 0,
    problems: usize = 0,
    errors: usize = 0,
    /// The weight of each sample of the blend in the settings column, at the preview's parameters.
    weights: [64]f32 = @splat(0),
    weight_n: usize = 0,
    triangles: usize = 0,
    draws: u32 = 0,
};

const Ui = @This();

gpa: ?Allocator = null,
path: [160]u8 = undefined,
path_len: usize = 0,
machine: u32 = 0,
sel: Sel = .none,
link: ?struct { machine: u32, from: ?u32 } = null,
float: bool = false,
pan: [2]f32 = .{ 60, 50 },
fit: bool = true,
drag: ?struct { id: u32, d: [2]f32 } = null,
sample_drag: ?struct { index: usize, at: [2]f32 } = null,
w: widgets.State = .{},
new_name: [160:0]u8 = @splat(0),
load_failed: bool = false,
save_asked: bool = false,
revert_asked: bool = false,
status: [200]u8 = undefined,
status_len: usize = 0,
files: std.ArrayList([]u8) = .empty,
files_listed: bool = false,

text: std.ArrayList(u8) = .empty,
report: ?anim_validate.Report = null,
binding: ?*graph.Binding = null,
rig_key: usize = 0,
preview: anim_debug.Preview = .{},
seek_key: u64 = 0,
time: f32 = 0,
overrides: [graph.max_params]Override = @splat(.{}),
override_n: usize = 0,
scratch: ?std.heap.ArenaAllocator = null,

shown: Shown = .{},
/// Where the panel reports what it could not do. It must outlive the panel.
console: *Console,

/// Frees what the panel holds and closes its file. A test calls it before its allocator is checked.
pub fn reset(ui: *Ui) void {
    if (ui.gpa) |gpa| {
        for (ui.files.items) |f| gpa.free(f);
        ui.files.deinit(gpa);
        ui.text.deinit(gpa);
        if (ui.report) |*r| r.deinit();
        if (ui.binding) |b| b.deinit(gpa);
        if (ui.scratch) |*s| s.deinit();
    }
    const con = ui.console;
    ui.* = .{ .console = con };
}

pub fn open(ui: *Ui, path: []const u8) void {
    const n = @min(path.len, ui.path.len);
    @memcpy(ui.path[0..n], path[0..n]);
    ui.path_len = n;
    ui.load_failed = false;
    ui.machine = 0;
    ui.sel = .none;
    ui.link = null;
    ui.fit = true;
    ui.time = 0;
    ui.override_n = 0;
    ui.seek_key = 0;
}

/// Follows a file the editor moved, and closes the graph when its file was deleted.
pub fn pathChanged(ui: *Ui, change: doc_mod.PathChange) void {
    var buf: [1024]u8 = undefined;
    const now = change.move.apply(&buf, ui.openPath()) orelse return;
    ui.open(if (change.gone) "" else now);
}

pub fn openPath(ui: *const Ui) []const u8 {
    return ui.path[0..ui.path_len];
}

/// Where the widget called `key` was drawn in the last frame: x, y, w, h in ImGui points.
pub fn rect(ui: *const Ui, key: []const u8) ?[4]f32 {
    return ui.w.rect(key);
}

pub fn setPreviewParam(ui: *Ui, name: []const u8, value: f32) void {
    for (ui.overrides[0..ui.override_n]) |*o| if (std.mem.eql(u8, o.name[0..o.len], name)) {
        o.value = value;
        return;
    };
    if (ui.override_n == ui.overrides.len or name.len > 48) return;
    const o = &ui.overrides[ui.override_n];
    @memcpy(o.name[0..name.len], name);
    o.len = @intCast(name.len);
    o.value = value;
    ui.override_n += 1;
}

pub fn clearPreviewParams(ui: *Ui) void {
    ui.override_n = 0;
}

pub fn setPreviewTime(ui: *Ui, seconds: f32) void {
    ui.time = seconds;
}

fn overrideOf(ui: *Ui, name: []const u8) ?f32 {
    for (ui.overrides[0..ui.override_n]) |o| if (std.mem.eql(u8, o.name[0..o.len], name)) return o.value;
    return null;
}

fn setStatus(ui: *Ui, comptime fmt: []const u8, args: anytype) void {
    ui.status_len = if (std.mem.print(&ui.status, fmt, args)) |s| s.len else |_| 0;
}

fn act(ui: *Ui, r: anytype) void {
    if (r) |_| {
        ui.status_len = 0;
    } else |err| {
        const name = @errorName(err);
        const why: []const u8 = if (std.mem.eql(u8, name, "NotInEditMode"))
            "stop the game first"
        else if (std.mem.eql(u8, name, "NotAllowed"))
            "not possible here (a name that is taken or empty, a list that is full, or the last of its kind)"
        else
            name;
        ui.setStatus("{s}", .{why});
        ui.console.warn("animation graph: {s}", .{why});
    }
}

fn markRect(ui: *Ui, r: [4]f32, comptime fmt: []const u8, args: anytype) void {
    ui.w.markRect(r, fmt, args);
}

fn mark(ui: *Ui, comptime fmt: []const u8, args: anytype) void {
    ui.w.mark(fmt, args);
}

fn button(ui: *Ui, comptime key: []const u8, label: [:0]const u8) bool {
    return ui.w.button(key, .{}, label);
}

fn smallButton(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8) bool {
    return ui.w.smallButton(key, args, label);
}

fn floatField(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8, current: f32, width: f32) ?f32 {
    return ui.w.floatField(key, args, label, current, width, "%.3f");
}

fn textField(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8, current: []const u8, width: f32) ?[]const u8 {
    return ui.w.textField(key, args, label, current, width);
}

// zlinter-disable-next-line max_positional_args - the comptime key and the anytype args cannot move into an options struct
fn combo(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8, current: []const u8, options: []const []const u8, width: f32) ?usize {
    return ui.w.combo(key, args, label, current, options, width);
}

// zlinter-disable-next-line max_positional_args - the comptime key, the anytype args and the type parameter cannot move into an options struct
fn enumCombo(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8, E: type, current: E, width: f32) ?E {
    return ui.w.enumCombo(key, args, label, E, current, width);
}

const Rig = struct {
    clips: []const graph.ClipDuration = &.{},
    joints: []const []const u8 = &.{},
    from: []const u8 = "",
    key: usize = 0,
};

fn subject(ui: *Ui, doc: *Doc) ?ecs.Entity {
    const w = doc.world();
    const path = ui.openPath();
    if (doc.primaryEntity()) |e| if (w.get(AnimGraph, e)) |g| if (std.mem.eql(u8, g.asset, path)) return e;
    var it = w.query(.{*AnimGraph}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(AnimGraph)) |e, *g| if (std.mem.eql(u8, g.asset, path)) return e;
    }
    return null;
}

fn rigOf(doc: *Doc, ent: ecs.Entity, a: Allocator) Rig {
    const w = doc.world();
    if (w.get(skel2d.Skeleton2D, ent)) |s| {
        const loaded = s.rt.loaded orelse blk: {
            const assets = w.resource(skel2d.Assets) orelse return .{};
            break :blk assets.load(s.rig, s.clips) catch return .{};
        };
        var rig: Rig = .{ .joints = loaded.rig.names, .from = s.rig, .key = @intFromPtr(loaded) };
        if (loaded.clips) |set| {
            const out = a.alloc(graph.ClipDuration, set.clips.len) catch return rig;
            for (set.clips, out) |cl, *o| o.* = .{ .name = cl.name, .duration = cl.duration };
            rig.clips = out;
        }
        return rig;
    }
    if (comptime profile.has3d) {
        const mr = w.get(render3d_comps.Mesh3D, ent) orelse return .{};
        if (doc.mode == .edit) _ = render3d_graph.lookupEntity(w, ent);
        if (mr.rt.asset == render3d_assets.invalid) return .{};
        const md = &(doc.run_assets orelse return .{}).models.get(mr.rt.asset).model;
        const clips = if (w.get(render3d_anim.Animator3D, ent)) |an| render3d_anim.clipsOf(an, md) else md.clips;
        var rig: Rig = .{ .from = md.path, .key = @intFromPtr(clips.ptr) +% clips.len };
        const out = a.alloc(graph.ClipDuration, clips.len) catch return rig;
        for (clips, out) |cl, *o| o.* = .{ .name = cl.name, .duration = cl.duration };
        rig.clips = out;
        if (md.skin) |skin| {
            const names = a.alloc([]const u8, skin.joints.len) catch return rig;
            for (skin.joints, names) |nd, *o| o.* = md.nodes[nd].name;
            rig.joints = names;
        }
        return rig;
    }
    return .{};
}

const Run = struct {
    g: *const AnimGraph,
    cg: *const Compiled,

    fn stateWeight(r: Run, id: u32) f32 {
        const i = r.cg.stateOfNode(id) orelse return 0;
        return r.g.view.state[i];
    }

    fn clipWeight(r: Run, id: u32) f32 {
        const i = r.cg.leafOfClip(id) orelse return 0;
        return r.g.view.leaf[i];
    }

    fn weightBelow(r: Run, g: *const Graph, id: u32) f32 {
        const i = anim_edit.find(g, id) orelse return 0;
        if (g.nodes[i].kind == .clip) return r.clipWeight(id);
        var buf: [64]u32 = undefined;
        var sum: f32 = 0;
        for (anim_edit.children(&g.nodes[i], &buf)) |ch| sum += r.weightBelow(g, ch);
        return sum;
    }

    fn param(r: Run, name: []const u8) ?f32 {
        for (r.cg.params, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return r.g.logic.params[i];
        return null;
    }
};

fn fillShown(ui: *Ui, run: Run, machine: u32) void {
    const sh = &ui.shown;
    sh.running = true;
    sh.ticks = run.g.logic.ticks;
    const mi = run.cg.machineOfNode(machine) orelse return;
    const ms = run.g.logic.machines[mi];
    sh.active = run.cg.nodeOfState(run.cg.machineState(mi, ms.cur).index);
    if (ms.next != graph.none) {
        sh.next = run.cg.nodeOfState(run.cg.machineState(mi, ms.next).index);
        sh.transition = run.cg.machines[mi].trans[ms.trans].src;
        sh.progress = if (ms.duration > 0) std.math.clamp(ms.elapsed / ms.duration, 0, 1) else 1;
    }
}

fn refresh(ui: *Ui, o: struct { doc: *Doc, e: Edit, g: *const Graph, rig: Rig, ent: ?ecs.Entity }) ?Run {
    const gpa = ui.gpa.?;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    graph_text.write(&out.writer, o.g) catch return null;
    const changed = ui.report == null or !std.mem.eql(u8, out.written(), ui.text.items);
    if (changed) {
        ui.text.clearRetainingCapacity();
        ui.text.appendSlice(gpa, out.written()) catch return null;
        if (ui.report) |*r| r.deinit();
        ui.report = anim_validate.check(gpa, o.e.path, o.g);
    }
    const report = &ui.report.?;
    ui.shown.problems = report.items.items.len;
    ui.shown.errors = report.errors();

    const w = o.doc.world();
    if (o.doc.mode != .edit) {
        const en = o.ent orelse return null;
        const live = w.get(AnimGraph, en) orelse return null;
        const cg = live.rt.compiled orelse return null;
        if (!std.mem.eql(u8, cg.path, o.e.path)) return null;
        ui.shown.live = true;
        return .{ .g = live, .cg = cg };
    }

    const cg = report.compiled orelse return null;
    if (changed or ui.binding == null or ui.rig_key != o.rig.key) {
        if (ui.binding) |b| b.deinit(gpa);
        ui.binding = null;
        ui.seek_key = 0;
        var durs: [graph.max_leaves]graph.ClipDuration = undefined;
        for (cg.clips, 0..) |cl, i| {
            durs[i] = .{ .name = cl.name, .duration = if (o.rig.clips.len == 0) 1 else 0 };
            for (o.rig.clips) |rc| if (std.mem.eql(u8, rc.name, cl.name)) {
                durs[i].duration = rc.duration;
            };
        }
        ui.binding = graph.Binding.fromDurations(gpa, cg, durs[0..cg.clips.len]) catch return null;
        ui.rig_key = o.rig.key;
    }
    var saved: AnimGraph = .{};
    if (o.ent) |en| if (w.get(AnimGraph, en)) |sg| {
        saved = sg.*;
    };
    saved.rt = .{};
    saved.view = .{};
    ui.time = if (std.math.isNan(ui.time)) 0 else std.math.clamp(ui.time, 0, anim_debug.max_preview_seconds);
    var h = std.hash.Wyhash.init(@intFromPtr(cg));
    h.update(std.mem.asBytes(&ui.time));
    h.update(std.mem.asBytes(&saved.logic));
    h.update(std.mem.asBytes(&saved.sig));
    h.update(std.mem.asBytes(&saved.speed));
    h.update(&.{@intFromBool(saved.paused)});
    for (ui.overrides[0..ui.override_n]) |ov| {
        h.update(ov.name[0..ov.len]);
        h.update(std.mem.asBytes(&ov.value));
    }
    const key = h.final() | 1;
    if (key != ui.seek_key) {
        ui.preview.set = @splat(null);
        for (cg.params, 0..) |p, i| ui.preview.set[i] = ui.overrideOf(p.name);
        ui.preview.seek(&saved, cg, ui.binding.?, ui.time);
        ui.seek_key = key;
    }
    return .{ .g = &ui.preview.sim, .cg = cg };
}

fn drive(ui: *Ui, o: struct { doc: *Doc, run: ?Run, ent: ?ecs.Entity, name: []const u8, value: f32 }) void {
    if (o.doc.mode == .edit) return ui.setPreviewParam(o.name, o.value);
    const r = o.run orelse return;
    const en = o.ent orelse return;
    const live = o.doc.world().get(AnimGraph, en) orelse return;
    for (r.cg.params, 0..) |p, i| if (std.mem.eql(u8, p.name, o.name)) anim_debug.setParam(live, r.cg, i, o.value);
}

pub fn draw(ui: *Ui, ed: *Editor) void {
    if (!ed.panelOpen(.animation_editor)) return;
    if (ui.float) {
        const vp = c.igGetMainViewport();
        c.igSetNextWindowPosEx(ig.v2(vp.*.WorkPos.x + vp.*.WorkSize.x * 0.03, vp.*.WorkPos.y + vp.*.WorkSize.y * 0.04), c.ImGuiCond_Always, ig.v2(0, 0));
        c.igSetNextWindowSize(ig.v2(vp.*.WorkSize.x * 0.94, vp.*.WorkSize.y * 0.92), c.ImGuiCond_Always);
        c.igSetNextWindowBgAlpha(1);
    } else if (ed.bottom_dock != 0) c.igSetNextWindowDockID(ed.bottom_dock, c.ImGuiCond_FirstUseEver);
    const float_flags = c.ImGuiWindowFlags_NoDocking | c.ImGuiWindowFlags_NoSavedSettings;
    const flags: c.ImGuiWindowFlags = if (ui.float) float_flags else c.ImGuiWindowFlags_NoFocusOnAppearing;
    const title: [:0]const u8 = if (ui.float) "Animation Graph Editor##float" else "Animation Graph Editor";
    if (!ed.beginPanel(.{ .panel = .animation_editor, .title = title, .flags = flags })) return;
    defer c.igEnd();
    ui.body(&ed.doc);
}

/// The caller has begun the window.
pub fn body(ui: *Ui, doc: *Doc) void {
    if (ui.gpa == null) ui.gpa = doc.gpa;
    if (ui.scratch == null) ui.scratch = .init(doc.gpa);
    _ = ui.scratch.?.reset(.retain_capacity);
    const scratch = ui.scratch.?.allocator();
    ui.w.begin();
    const draws = ui.shown.draws +% 1;
    ui.shown = .{ .draws = draws };

    if (ui.path_len == 0) {
        var it = doc.world().query(.{*AnimGraph}).chunks();
        pick: while (it.next()) |ch| {
            for (ch.slice(AnimGraph)) |*g| if (g.asset.len > 0) {
                ui.open(g.asset);
                break :pick;
            };
        }
        if (doc.primaryEntity()) |se| if (doc.world().get(AnimGraph, se)) |g| if (g.asset.len > 0) ui.open(g.asset);
    }
    ui.fileBar(doc);
    if (ui.path_len == 0) return ig.textColoredf(dim, "No graph is open. Pick a file, or make a new one.", .{});
    if (ui.load_failed) {
        ig.textColoredf(red, "{s} does not load, see the Console", .{ui.openPath()});
        if (ui.button("retry", "Read it again")) ui.load_failed = false;
        return;
    }
    const e = Edit.open(doc, ui.openPath()) catch {
        ui.load_failed = true;
        return;
    };
    if (ui.save_asked or ui.revert_asked) {
        const reloads = doc.reloads;
        if (ui.save_asked) ui.act(e.save()) else ui.act(doc.revertData(e.path));
        ui.save_asked = false;
        ui.revert_asked = false;
        if (doc.reloads != reloads) return;
    }
    const g = e.value() catch return;
    const ent = ui.subject(doc);
    const rig: Rig = if (ent) |en| rigOf(doc, en, scratch) else .{};
    const run = ui.refresh(.{ .doc = doc, .e = e, .g = g, .rig = rig, .ent = ent });

    if (ui.machine == 0 or anim_edit.find(g, ui.machine) == null or g.nodes[anim_edit.find(g, ui.machine).?].kind != .machine) ui.machine = rootMachine(g, 0);
    ui.shown.machine = ui.machine;
    if (run) |r| ui.fillShown(r, ui.machine);

    const avail = c.igGetContentRegionAvail();
    const left = std.math.clamp(avail.x * 0.26, 200, left_w);
    const right = std.math.clamp(avail.x * 0.3, 220, right_w);
    if (c.igBeginChild("##left", ig.v2(left, 0), c.ImGuiChildFlags_Borders, 0)) {
        ui.params(.{ .doc = doc, .e = e, .g = g, .run = run, .ent = ent });
        ui.layers(e, g, run);
        ui.masks(e, g);
    }
    c.igEndChild();
    c.igSameLine();
    const mid_w = @max(avail.x - left - right - 16, 200);
    if (c.igBeginChild("##mid", ig.v2(mid_w, 0), 0, 0)) {
        ui.canvasBar(e, g);
        const room = c.igGetContentRegionAvail();
        ui.canvas(e, g, run, ig.v2(room.x, @max(room.y - @min(bottom_h, room.y * 0.4), 80)));
        ui.previewBar(doc, run, rig, ent);
        ui.problems(g);
    }
    c.igEndChild();
    c.igSameLine();
    if (c.igBeginChild("##right", ig.v2(0, 0), c.ImGuiChildFlags_Borders, 0)) ui.settings(.{ .doc = doc, .e = e, .g = g, .run = run, .rig = rig, .ent = ent });
    c.igEndChild();
}

fn rootMachine(g: *const Graph, layer: usize) u32 {
    const oi = anim_edit.find(g, g.output) orelse return 0;
    if (g.nodes[oi].kind != .output) return 0;
    const ls = g.nodes[oi].kind.output.layers;
    if (layer >= ls.len) return 0;
    const li = anim_edit.find(g, ls[layer]) orelse return 0;
    if (g.nodes[li].kind != .layer) return 0;
    const input = g.nodes[li].kind.layer.input;
    const ii = anim_edit.find(g, input) orelse return 0;
    return if (g.nodes[ii].kind == .machine) input else 0;
}

fn fileBar(ui: *Ui, doc: *Doc) void {
    const gpa = ui.gpa.?;
    var pb: [200]u8 = undefined;
    c.igSetNextItemWidth(300);
    const is_open = c.igBeginCombo("##file", ig.labelf(&pb, "{s}", .{if (ui.path_len == 0) "(no graph)" else ui.openPath()}).ptr, 0);
    ui.mark("file", .{});
    if (is_open) {
        if (!ui.files_listed) {
            for (ui.files.items) |f| gpa.free(f);
            ui.files.clearRetainingCapacity();
            var all: std.ArrayList([]u8) = .empty;
            defer all.deinit(gpa);
            doc.listDataFiles(&all);
            for (all.items) |f| {
                if (std.mem.endsWith(u8, f, data_files.animgraph)) ui.files.append(gpa, f) catch gpa.free(f) else gpa.free(f);
            }
            ui.files_listed = true;
        }
        for (ui.files.items) |f| {
            var lb: [200]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{f}).ptr, std.mem.eql(u8, f, ui.openPath()), 0, ig.v2(0, 0))) ui.open(f);
            ui.mark("opt:{s}", .{f});
        }
        if (ui.files.items.len == 0) ig.textColoredf(dim, "no .animgraph file below the source folder", .{});
        c.igEndCombo();
    } else ui.files_listed = false;
    c.igSameLine();
    if (ui.button("new", "New...")) {
        _ = c.igOpenPopup("##newgraph", 0);
        const suggestion = "anim/new.animgraph";
        @memcpy(ui.new_name[0..suggestion.len], suggestion);
        ui.new_name[suggestion.len] = 0;
    }
    if (c.igBeginPopup("##newgraph", 0)) {
        ig.textf("File name below the source folder", .{});
        c.igSetNextItemWidth(300);
        _ = c.igInputText("##newname", &ui.new_name, ui.new_name.len, 0);
        ui.mark("new_name", .{});
        if (ui.button("new_create", "Create")) {
            const name = std.mem.sliceTo(&ui.new_name, 0);
            if (anim_edit.createFile(doc, name)) {
                ui.open(name);
                c.igCloseCurrentPopup();
            } else |err| ui.setStatus("cannot make {s}: {s}", .{ name, if (err == error.NotAllowed) "the file exists" else @errorName(err) });
        }
        c.igEndPopup();
    }
    if (ui.path_len == 0) return;
    const dirty = doc.isDataDirty(ui.openPath());
    c.igSameLine();
    if (ui.button("save", "Save")) ui.save_asked = true;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!dirty) c.igBeginDisabled(true);
    if (ui.button("revert", "Revert")) ui.revert_asked = true;
    if (!dirty) c.igEndDisabled();
    c.igSameLine();
    if (dirty) ig.textColoredf(accent, "unsaved", .{}) else ig.textColoredf(dim, "saved", .{});
    if (ui.status_len > 0) {
        c.igSameLine();
        ig.textColoredf(red, "{s}", .{ui.status[0..ui.status_len]});
    }
}

fn kindDefault(kind: graph.ParamKind) graph.CondOp {
    return switch (kind) {
        .float, .int => .gt,
        .bool => .is_true,
        .trigger => .fired,
    };
}

fn params(ui: *Ui, o: struct { doc: *Doc, e: Edit, g: *const Graph, run: ?Run, ent: ?ecs.Entity }) void {
    c.igSeparatorText("Parameters");
    c.igPushID("params");
    defer c.igPopID();
    for (o.g.params, 0..) |p, i| {
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        if (ui.textField("param_name:{d}", .{i}, "##name", p.name, 92)) |name| ui.act(o.e.renameParam(i, name));
        c.igSameLineEx(0, 4);
        if (ui.enumCombo("param_kind:{d}", .{i}, "##kind", graph.ParamKind, p.kind, 70)) |k| ui.act(o.e.setParam(i, k, if (k == p.kind) p.default else 0));
        c.igSameLineEx(0, 4);
        if (p.kind != .trigger) {
            if (ui.floatField("param_default:{d}", .{i}, "##default", p.default, 52)) |v| ui.act(o.e.setParam(i, p.kind, v));
            if (c.igIsItemHovered(0)) c.igSetTooltip("the value the parameter starts with");
            c.igSameLineEx(0, 4);
        }
        if (ui.smallButton("param_del:{d}", .{i}, "x")) ui.act(o.e.removeParam(i));

        const shown_value: f32 = if (o.run) |r| (r.param(p.name) orelse p.default) else p.default;
        var v = shown_value;
        var changed = false;
        switch (p.kind) {
            .float => {
                c.igSetNextItemWidth(-60);
                changed = c.igDragFloatEx("##live", &v, 0.05, 0, 0, "%.3f", 0);
            },
            .int => {
                var iv: c_int = anim_debug.toInt(v);
                c.igSetNextItemWidth(-60);
                changed = c.igInputIntEx("##live", &iv, 1, 5, 0);
                v = @floatFromInt(iv);
            },
            .bool => {
                var on = v != 0;
                changed = c.igCheckbox("##live", &on);
                v = if (on) 1 else 0;
            },
            .trigger => {
                if (c.igSmallButton("Fire")) {
                    changed = true;
                    v = 1;
                }
                c.igSameLineEx(0, 6);
                ig.textColoredf(dim, "{s}", .{if (shown_value != 0) "set" else "clear"});
            },
        }
        ui.mark("param_live:{d}", .{i});
        if (changed) ui.drive(.{ .doc = o.doc, .run = o.run, .ent = o.ent, .name = p.name, .value = v });
        if (o.doc.mode == .edit and ui.overrideOf(p.name) != null) {
            c.igSameLineEx(0, 6);
            ig.textColoredf(accent, "preview", .{});
        }
    }
    if (ui.button("add_param", "Add parameter")) {
        var nb: [32]u8 = undefined;
        var k: usize = o.g.params.len + 1;
        var name: []const u8 = "";
        while (true) : (k += 1) {
            name = std.mem.print(&nb, "param{d}", .{k}) catch "param";
            var taken = false;
            for (o.g.params) |p| taken = taken or std.mem.eql(u8, p.name, name);
            if (!taken) break;
        }
        ui.act(o.e.addParam(name, .float));
    }
    if (o.doc.mode == .edit and ui.override_n > 0) {
        c.igSameLine();
        if (ui.button("reset_params", "Reset values")) ui.clearPreviewParams();
    }
}

fn layerLabel(g: *const Graph, id: u32, buf: []u8) []const u8 {
    const li = anim_edit.find(g, id) orelse return "missing";
    if (g.nodes[li].kind != .layer) return "not a layer";
    const ii = anim_edit.find(g, g.nodes[li].kind.layer.input) orelse return "nothing";
    return motionLabel(g.nodes[ii], buf);
}

fn motionLabel(n: Node, buf: []u8) []const u8 {
    return switch (n.kind) {
        .clip => |cl| std.mem.print(buf, "clip {s}", .{if (cl.clip.len == 0) "(none)" else cl.clip}) catch "clip",
        .blend1d => |b| std.mem.print(buf, "blend 1D on {s}", .{b.param}) catch "blend 1D",
        .blend2d => |b| std.mem.print(buf, "blend 2D on {s}, {s}", .{ b.x, b.y }) catch "blend 2D",
        .machine => |mc| std.mem.print(buf, "machine, {d} states", .{mc.states.len}) catch "machine",
        .pose_source => |s| std.mem.print(buf, "pose from code: {s}", .{s.source}) catch "pose from code",
        else => @tagName(n.kind),
    };
}

fn layers(ui: *Ui, e: Edit, g: *const Graph, run: ?Run) void {
    c.igSeparatorText("Layers");
    c.igPushID("layers");
    defer c.igPopID();
    const oi = anim_edit.find(g, g.output) orelse return ig.textColoredf(red, "the file has no output node", .{});
    if (g.nodes[oi].kind != .output) return ig.textColoredf(red, "node {d} is not an output", .{g.output});
    const ls = g.nodes[oi].kind.output.layers;
    for (ls, 0..) |id, i| {
        var lb: [128]u8 = undefined;
        var mb: [96]u8 = undefined;
        const weight: ?f32 = if (run) |r| (if (i < r.cg.layers.len) r.g.view.layer[i] else null) else null;
        const selected = ui.sel == .layer and ui.sel.layer == id;
        const label: [:0]const u8 = if (weight) |wv|
            ig.labelf(&lb, "{d} {s}: {s}  {d:.2}##{d}", .{ i, if (i == 0) "base" else "layer", layerLabel(g, id, &mb), wv, id })
        else
            ig.labelf(&lb, "{d} {s}: {s}##{d}", .{ i, if (i == 0) "base" else "layer", layerLabel(g, id, &mb), id });
        if (c.igSelectableEx(label.ptr, selected, 0, ig.v2(0, 0))) {
            ui.sel = .{ .layer = id };
            const rm = rootMachine(g, i);
            if (rm != 0) {
                ui.machine = rm;
                ui.fit = true;
            }
        }
        ui.mark("layer:{d}", .{i});
    }
    if (ui.button("add_layer", "Add layer")) {
        if (e.addLayer()) |id| {
            ui.sel = .{ .layer = id };
        } else |err| ui.act(@as(anim_edit.Error!void, err));
    }
    if (ui.sel == .layer) {
        const id = ui.sel.layer;
        c.igSameLine();
        if (ui.button("layer_up", "Up")) ui.act(e.moveLayer(.{ .id = id, .up = true }));
        c.igSameLine();
        if (ui.button("layer_down", "Down")) ui.act(e.moveLayer(.{ .id = id, .up = false }));
        c.igSameLine();
        if (ui.button("layer_del", "Remove")) {
            ui.act(e.removeLayer(id));
            ui.sel = .none;
            ui.machine = 0;
        }
    }
}

fn masks(ui: *Ui, e: Edit, g: *const Graph) void {
    c.igSeparatorText("Bone masks");
    c.igPushID("masks");
    defer c.igPopID();
    for (g.masks, 0..) |mk, i| {
        var lb: [128]u8 = undefined;
        if (c.igSelectableEx(ig.labelf(&lb, "{s}  ({d} joints)##{d}", .{ mk.name, mk.joints.len, i }).ptr, ui.sel == .mask and ui.sel.mask == i, 0, ig.v2(0, 0))) ui.sel = .{ .mask = i };
        ui.mark("mask:{d}", .{i});
    }
    if (ui.button("add_mask", "Add mask")) {
        var nb: [32]u8 = undefined;
        var k: usize = g.masks.len + 1;
        var name: []const u8 = "";
        while (true) : (k += 1) {
            name = std.mem.print(&nb, "mask{d}", .{k}) catch "mask";
            var taken = false;
            for (g.masks) |mk| taken = taken or std.mem.eql(u8, mk.name, name);
            if (!taken) break;
        }
        ui.act(e.addMask(name));
        ui.sel = .{ .mask = g.masks.len };
    }
    if (ui.sel == .mask and ui.sel.mask < g.masks.len) {
        c.igSameLine();
        if (ui.button("mask_del", "Remove")) {
            ui.act(e.removeMask(ui.sel.mask));
            ui.sel = .none;
        }
    }
}

fn machineOf(g: *const Graph, id: u32) ?graph.MachineNode {
    const i = anim_edit.find(g, id) orelse return null;
    return switch (g.nodes[i].kind) {
        .machine => |mc| mc,
        else => null,
    };
}

fn canvasBar(ui: *Ui, e: Edit, g: *const Graph) void {
    const mc = machineOf(g, ui.machine) orelse {
        ig.textColoredf(dim, "The selected layer plays no state machine. Its settings are on the right.", .{});
        return;
    };
    var crumbs: [8]u32 = undefined;
    var n: usize = 0;
    var at: u32 = ui.machine;
    while (n < crumbs.len) {
        const st = anim_edit.parentOf(g, at) orelse break;
        const si = anim_edit.find(g, st).?;
        if (g.nodes[si].kind != .state) break;
        crumbs[n] = st;
        n += 1;
        at = anim_edit.parentOf(g, st) orelse break;
    }
    if (n > 0) {
        if (ui.button("up", "Up")) {
            ui.machine = anim_edit.parentOf(g, crumbs[0]) orelse 0;
            ui.sel = .{ .node = crumbs[0] };
            ui.fit = true;
        }
        c.igSameLine();
        var i = n;
        while (i > 0) {
            i -= 1;
            ig.textColoredf(dim, "{s} /", .{g.nodes[anim_edit.find(g, crumbs[i]).?].kind.state.name});
            c.igSameLine();
        }
    }
    if (ui.button("add_state", "Add state")) {
        var y: f32 = 0;
        var x: f32 = 0;
        for (mc.states, 0..) |s, i| if (anim_edit.find(g, s)) |si| {
            x = if (i == 0) g.nodes[si].pos[0] else @min(x, g.nodes[si].pos[0]);
            y = if (i == 0) g.nodes[si].pos[1] + 80 else @max(y, g.nodes[si].pos[1] + 80);
        };
        var nb: [32]u8 = undefined;
        const name = std.mem.print(&nb, "state{d}", .{mc.states.len + 1}) catch "state";
        if (e.addState(ui.machine, name, .{ x, y })) |id| {
            ui.sel = .{ .node = id };
        } else |err| ui.act(@as(anim_edit.Error!void, err));
    }
    const state_sel: ?u32 = if (ui.sel == .node and std.mem.findScalar(u32, mc.states, ui.sel.node) != null) ui.sel.node else null;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (state_sel == null) c.igBeginDisabled(true);
    if (ui.button("add_transition", "Add transition")) ui.link = .{ .machine = ui.machine, .from = state_sel };
    c.igSameLine();
    if (ui.button("set_entry", "Set entry")) ui.act(e.setEntry(ui.machine, state_sel.?));
    if (state_sel == null) c.igEndDisabled();
    c.igSameLine();
    if (ui.button("add_any", "Add from any")) ui.link = .{ .machine = ui.machine, .from = null };
    c.igSameLine();
    const can_delete = state_sel != null or ui.sel == .transition;
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!can_delete) c.igBeginDisabled(true);
    if (ui.button("delete", "Delete")) {
        switch (ui.sel) {
            .node => |id| ui.act(e.deleteState(id)),
            .transition => |t| ui.act(e.removeTransition(t.machine, t.index)),
            else => {},
        }
        ui.sel = .none;
    }
    if (!can_delete) c.igEndDisabled();
    if (ui.link != null) {
        c.igSameLine();
        ig.textColoredf(accent, "click the state the transition goes to", .{});
        c.igSameLine();
        if (ui.button("cancel_link", "Cancel")) ui.link = null;
    }
}

fn mixColor(a: [3]f32, b: [3]f32, t: f32) u32 {
    const k = std.math.clamp(t, 0, 1);
    var out: [3]u8 = undefined;
    for (0..3) |i| out[i] = @intFromFloat((a[i] + (b[i] - a[i]) * k) * 255);
    return ig.col32(out[0], out[1], out[2], 255);
}

fn canvas(ui: *Ui, e: Edit, g: *const Graph, run: ?Run, size: ig.ImVec2) void {
    if (!c.igBeginChild("##canvas", size, c.ImGuiChildFlags_Borders, c.ImGuiWindowFlags_NoScrollbar | c.ImGuiWindowFlags_NoScrollWithMouse)) {
        c.igEndChild();
        return;
    }
    defer c.igEndChild();
    const mc = machineOf(g, ui.machine) orelse return;
    const dl = c.igGetWindowDrawList();
    const lo = c.igGetCursorScreenPos();
    ui.markRect(.{ lo.x, lo.y, size.x, size.y }, "canvas", .{});
    if (ui.fit and mc.states.len > 0) {
        var min: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
        for (mc.states) |s| if (anim_edit.find(g, s)) |si| {
            min[0] = @min(min[0], g.nodes[si].pos[0]);
            min[1] = @min(min[1], g.nodes[si].pos[1]);
        };
        if (std.math.isFinite(min[0])) ui.pan = .{ 130 - min[0], 20 - min[1] };
    }
    ui.fit = false;
    const origin = ig.v2(lo.x + ui.pan[0], lo.y + ui.pan[1]);
    const white = ig.col32(235, 235, 240, 255);
    const grey = ig.col32(150, 150, 160, 255);
    const hot = c.igColorConvertFloat4ToU32(accent);

    const any_lo = ig.v2(lo.x + 10, lo.y + 10);
    c.ImDrawList_AddRectFilledEx(dl, any_lo, ig.v2(any_lo.x + any_w, any_lo.y + any_h), ig.col32(60, 50, 80, 255), 4, 0);
    c.ImDrawList_AddText(dl, ig.v2(any_lo.x + 8, any_lo.y + 5), white, "Any state");
    ui.markRect(.{ any_lo.x, any_lo.y, any_w, any_h }, "any", .{});

    var centres: [graph.max_nodes][2]f32 = undefined;
    const count = @min(mc.states.len, graph.max_nodes);
    for (mc.states[0..count], 0..) |s, i| {
        const si = anim_edit.find(g, s) orelse {
            centres[i] = .{ lo.x, lo.y };
            continue;
        };
        var p = g.nodes[si].pos;
        if (ui.drag) |d| if (d.id == s) {
            p = .{ p[0] + d.d[0], p[1] + d.d[1] };
        };
        centres[i] = .{ origin.x + p[0] + box_w * 0.5, origin.y + p[1] + box_h * 0.5 };
    }

    for (mc.transitions, 0..) |t, ti| {
        const to = std.mem.findScalar(u32, mc.states, t.to) orelse continue;
        if (to >= count) continue;
        var from_c: [2]f32 = .{ any_lo.x + any_w * 0.5, any_lo.y + any_h * 0.5 };
        var from_half: [2]f32 = .{ any_w * 0.5, any_h * 0.5 };
        if (!t.any) {
            const from = std.mem.findScalar(u32, mc.states, t.from) orelse continue;
            if (from >= count) continue;
            from_c = centres[from];
            from_half = .{ box_w * 0.5, box_h * 0.5 };
        }
        var same: f32 = 0;
        for (mc.transitions[0..ti]) |o| {
            if (o.any == t.any and o.to == t.to and (t.any or o.from == t.from)) same += 1;
        }
        const dx = centres[to][0] - from_c[0];
        const dy = centres[to][1] - from_c[1];
        const len = @max(@sqrt(dx * dx + dy * dy), 1);
        const dir: [2]f32 = .{ dx / len, dy / len };
        const off = 9 + 12 * same;
        const nx = -dir[1] * off;
        const ny = dir[0] * off;
        const edge0 = @min(if (@abs(dir[0]) > 1e-4) from_half[0] / @abs(dir[0]) else std.math.inf(f32), if (@abs(dir[1]) > 1e-4) from_half[1] / @abs(dir[1]) else std.math.inf(f32));
        const edge1 = @min(if (@abs(dir[0]) > 1e-4) box_w * 0.5 / @abs(dir[0]) else std.math.inf(f32), if (@abs(dir[1]) > 1e-4) box_h * 0.5 / @abs(dir[1]) else std.math.inf(f32));
        const a = ig.v2(from_c[0] + dir[0] * @min(edge0, len * 0.5) + nx, from_c[1] + dir[1] * @min(edge0, len * 0.5) + ny);
        const b = ig.v2(centres[to][0] - dir[0] * @min(edge1, len * 0.5) + nx, centres[to][1] - dir[1] * @min(edge1, len * 0.5) + ny);
        const selected = ui.sel == .transition and ui.sel.transition.machine == ui.machine and ui.sel.transition.index == ti;
        const running = ui.shown.transition != null and ui.shown.transition.? == ti and ui.shown.next != 0;
        const col = if (running) hot else if (selected) white else grey;
        c.ImDrawList_AddLineEx(dl, a, b, col, if (running or selected) 2.5 else 1.5);
        if (running) {
            const k = ui.shown.progress;
            c.ImDrawList_AddCircleFilled(dl, ig.v2(a.x + (b.x - a.x) * k, a.y + (b.y - a.y) * k), 5, hot, 0);
        }
        const mid = ig.v2((a.x + b.x) * 0.5, (a.y + b.y) * 0.5);
        const tip = ig.v2(mid.x + dir[0] * 7, mid.y + dir[1] * 7);
        const wing = [2]f32{ -dir[1] * 5, dir[0] * 5 };
        c.ImDrawList_AddTriangleFilled(dl, tip, ig.v2(mid.x - dir[0] * 5 + wing[0], mid.y - dir[1] * 5 + wing[1]), ig.v2(mid.x - dir[0] * 5 - wing[0], mid.y - dir[1] * 5 - wing[1]), col);
        c.igSetCursorScreenPos(ig.v2(mid.x - 8, mid.y - 8));
        c.igPushIDInt(@intCast(1000 + ti));
        if (c.igInvisibleButton("t", ig.v2(16, 16), 0)) ui.sel = .{ .transition = .{ .machine = ui.machine, .index = ti } };
        ui.mark("trans:{d}", .{ti});
        if (c.igIsItemHovered(0)) {
            var tb: [200]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{d} conditions, {d:.2} s{s}", .{ t.conditions.len, t.duration, if (t.exit_time >= 0) ", exit time" else "" }).ptr);
        }
        c.igPopID();
    }

    for (mc.states[0..count], 0..) |s, i| {
        const si = anim_edit.find(g, s) orelse continue;
        const n = g.nodes[si];
        if (n.kind != .state) continue;
        const p0 = ig.v2(centres[i][0] - box_w * 0.5, centres[i][1] - box_h * 0.5);
        const p1 = ig.v2(p0.x + box_w, p0.y + box_h);
        c.igSetCursorScreenPos(p0);
        c.igPushIDInt(@intCast(s));
        const clicked = c.igInvisibleButton("n", ig.v2(box_w, box_h), 0);
        ui.mark("node:{d}", .{s});
        const motion_i = anim_edit.find(g, n.kind.state.motion);
        if (c.igIsItemActive() and c.igIsMouseDragging(0, -1)) {
            const d = c.igGetMouseDragDelta(0, -1);
            ui.drag = .{ .id = s, .d = .{ d.x, d.y } };
        } else if (ui.drag != null and ui.drag.?.id == s) {
            const d = ui.drag.?.d;
            ui.drag = null;
            ui.act(e.moveNode(s, .{ n.pos[0] + d[0], n.pos[1] + d[1] }));
        } else if (clicked) {
            if (ui.link) |lk| {
                if (e.addTransition(lk.machine, lk.from, s)) |ti| {
                    ui.sel = .{ .transition = .{ .machine = lk.machine, .index = ti } };
                } else |err| ui.act(@as(anim_edit.Error!void, err));
                ui.link = null;
            } else ui.sel = .{ .node = s };
        }
        if (c.igIsItemHovered(0) and c.igIsMouseDoubleClicked(0)) if (motion_i) |mi| if (g.nodes[mi].kind == .machine) {
            ui.machine = n.kind.state.motion;
            ui.sel = .none;
            ui.fit = true;
        };
        c.igPopID();
        const weight: f32 = if (run) |r| r.stateWeight(s) else 0;
        c.ImDrawList_AddRectFilledEx(dl, p0, p1, mixColor(.{ 0.17, 0.19, 0.24 }, .{ 0.75, 0.52, 0.1 }, weight), 5, 0);
        const selected = ui.sel == .node and ui.sel.node == s;
        const is_active = ui.shown.running and (ui.shown.active == s or ui.shown.next == s);
        c.ImDrawList_AddRectEx(dl, p0, p1, if (is_active) hot else if (selected) white else grey, 5, if (selected or is_active) 2.5 else 1, 0);
        var nb: [96]u8 = undefined;
        c.ImDrawList_AddText(dl, ig.v2(p0.x + 8, p0.y + 5), white, ig.labelf(&nb, "{s}{s}", .{ if (mc.entry == s) "> " else "", n.kind.state.name }).ptr);
        var mb: [96]u8 = undefined;
        var sb: [128]u8 = undefined;
        const what = if (motion_i) |mi| motionLabel(g.nodes[mi], &mb) else "nothing";
        const sub = if (ui.shown.running) ig.labelf(&sb, "{s}  {d:.2}", .{ what, weight }) else ig.labelf(&sb, "{s}", .{what});
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImDrawList_PushClipRect(dl, p0, p1, true);
        c.ImDrawList_AddText(dl, ig.v2(p0.x + 8, p0.y + 25), grey, sub.ptr);
        c.ImDrawList_PopClipRect(dl);
    }

    c.igSetCursorScreenPos(lo);
    c.igSetNextItemAllowOverlap();
    _ = c.igInvisibleButton("bg", ig.v2(@max(size.x - 16, 1), @max(size.y - 16, 1)), c.ImGuiButtonFlags_MouseButtonRight | c.ImGuiButtonFlags_MouseButtonMiddle);
    if (c.igIsItemActive() and (c.igIsMouseDragging(1, -1) or c.igIsMouseDragging(2, -1))) {
        const d = ig.io().*.MouseDelta;
        ui.pan = .{ ui.pan[0] + d.x, ui.pan[1] + d.y };
    }
    if (mc.states.len == 0) c.ImDrawList_AddText(dl, ig.v2(lo.x + 120, lo.y + 60), grey, "This machine has no state. Add one: the first is the entry state.");
}

fn previewBar(ui: *Ui, doc: *Doc, run: ?Run, rig: Rig, ent: ?ecs.Entity) void {
    if (doc.mode != .edit) {
        if (run != null) {
            ig.textColoredf(accent, "live: the running game, tick {d}", .{ui.shown.ticks});
            if (doc.isDataDirty(ui.openPath())) {
                c.igSameLine();
                ig.textColoredf(dim, "(it runs the saved file, not the unsaved edits)", .{});
            }
        } else ig.textColoredf(dim, "the game runs, but no entity runs this graph", .{});
        return;
    }
    if (run == null) return ig.textColoredf(red, "no preview: the game cannot load the graph as it is, see the problems below", .{});
    c.igSetNextItemWidth(260);
    _ = c.igSliderFloatEx("Time (s)", &ui.time, 0, anim_debug.max_preview_seconds, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
    ui.mark("time", .{});
    c.igSameLine();
    ig.textColoredf(dim, "tick {d}", .{ui.shown.ticks});
    c.igSameLine();
    if (ent == null) {
        ig.textColoredf(dim, "no entity uses this graph: every clip lasts 1 s", .{});
    } else if (rig.clips.len == 0) {
        ig.textColoredf(dim, "its entity has no model loaded: every clip lasts 1 s", .{});
    } else ig.textColoredf(dim, "clips and joints of {s}", .{rig.from});
}

fn problems(ui: *Ui, g: *const Graph) void {
    const report = &(ui.report orelse return);
    if (report.items.items.len == 0) return ig.textColoredf(dim, "no problems", .{});
    if (!c.igBeginChild("##problems", ig.v2(0, 0), 0, 0)) {
        c.igEndChild();
        return;
    }
    defer c.igEndChild();
    for (report.items.items, 0..) |p, i| {
        var lb: [700]u8 = undefined;
        c.igPushStyleColor(c.ImGuiCol_Text, c.igColorConvertFloat4ToU32(if (p.severity == .err) red else accent));
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        const hit = c.igSelectableEx(ig.labelf(&lb, "{s}: {s}##{d}", .{ if (p.severity == .err) "error" else "warning", p.text, i }).ptr, false, 0, ig.v2(0, 0));
        c.igPopStyleColor();
        ui.mark("problem:{d}", .{i});
        if (!hit or p.node == 0) continue;
        const ni = anim_edit.find(g, p.node) orelse continue;
        if (p.transition) |ti| {
            ui.machine = p.node;
            ui.sel = .{ .transition = .{ .machine = p.node, .index = ti } };
            ui.fit = true;
        } else if (g.nodes[ni].kind == .state) {
            if (anim_edit.parentOf(g, p.node)) |pm| {
                ui.machine = pm;
                ui.fit = true;
            }
            ui.sel = .{ .node = p.node };
        }
    }
}

fn settings(ui: *Ui, o: struct { doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity }) void {
    switch (ui.sel) {
        .none => ig.textColoredf(dim, "Select a state, a transition, a layer or a mask.", .{}),
        .node => |id| ui.stateSettings(.{ .doc = o.doc, .e = o.e, .g = o.g, .run = o.run, .rig = o.rig, .ent = o.ent, .id = id }),
        .transition => |t| ui.transitionSettings(o.e, o.g, t.machine, t.index),
        .layer => |id| ui.layerSettings(.{ .doc = o.doc, .e = o.e, .g = o.g, .run = o.run, .rig = o.rig, .ent = o.ent, .id = id }),
        .mask => |i| ui.maskSettings(o.e, o.g, o.rig, i),
    }
}

fn stateSettings(ui: *Ui, o: struct { doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, id: u32 }) void {
    const ni = anim_edit.find(o.g, o.id) orelse return;
    const n = o.g.nodes[ni];
    if (n.kind != .state) return;
    c.igPushIDInt(@intCast(o.id));
    defer c.igPopID();
    c.igSeparatorText("State");
    if (ui.textField("state_name", .{}, "Name", n.kind.state.name, 180)) |name| ui.act(o.e.renameState(o.id, name));
    if (ui.textField("state_comment", .{}, "Comment", n.comment, 180)) |text| ui.act(o.e.setComment(o.id, text));
    if (ui.textField("state_group", .{}, "Group", n.group, 180)) |text| ui.act(o.e.setGroup(o.id, text));
    ig.textColoredf(dim, "node {d}, at {d:.0}, {d:.0}", .{ o.id, n.pos[0], n.pos[1] });
    ui.motionSettings(.{ .doc = o.doc, .e = o.e, .g = o.g, .run = o.run, .rig = o.rig, .ent = o.ent, .parent = o.id, .motion = n.kind.state.motion });
}

fn motionSettings(ui: *Ui, o: struct { doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, parent: u32, motion: u32 }) void {
    c.igSeparatorText("Plays");
    const mi = anim_edit.find(o.g, o.motion) orelse return ig.textColoredf(red, "node {d}, which does not exist", .{o.motion});
    const mn = o.g.nodes[mi];
    const kind: ?anim_edit.MotionKind = switch (mn.kind) {
        .clip => .clip,
        .blend1d => .blend1d,
        .blend2d => .blend2d,
        .machine => .machine,
        else => null,
    };
    if (kind) |k| {
        if (ui.enumCombo("motion", .{}, "Kind", anim_edit.MotionKind, k, 140)) |nk| ui.act(o.e.setMotionKind(o.parent, nk));
    } else ig.textColoredf(dim, "{s}", .{@tagName(mn.kind)});
    switch (mn.kind) {
        .clip => |cl| ui.clipSettings(o.e, o.rig, o.motion, cl, "clip"),
        .blend1d => |b| ui.blend1d(.{ .doc = o.doc, .e = o.e, .g = o.g, .run = o.run, .rig = o.rig, .ent = o.ent, .id = o.motion, .b = b }),
        .blend2d => |b| ui.blend2d(.{ .doc = o.doc, .e = o.e, .g = o.g, .run = o.run, .rig = o.rig, .ent = o.ent, .id = o.motion, .b = b }),
        .machine => |mc| {
            ig.textf("A machine with {d} states and {d} transitions.", .{ mc.states.len, mc.transitions.len });
            if (ui.button("open_machine", "Open")) {
                ui.machine = o.motion;
                ui.sel = .none;
                ui.fit = true;
            }
        },
        .pose_source => |s| ig.textf("The pose source '{s}' of the game, argument {d}.", .{ s.source, s.arg }),
        else => {},
    }
}

fn clipNames(rig: Rig, a: Allocator) []const []const u8 {
    const out = a.alloc([]const u8, rig.clips.len) catch return &.{};
    for (rig.clips, out) |cl, *o| o.* = cl.name;
    return out;
}

// zlinter-disable-next-line max_positional_args - the comptime key cannot move into an options struct
fn clipSettings(ui: *Ui, e: Edit, rig: Rig, id: u32, cl: graph.ClipNode, comptime key: []const u8) void {
    c.igPushIDInt(@intCast(id));
    defer c.igPopID();
    var next = cl;
    var changed = false;
    if (ui.textField(key ++ "_name", .{}, "Clip", cl.clip, 150)) |name| {
        next.clip = name;
        changed = true;
    }
    if (rig.clips.len > 0) {
        const names = clipNames(rig, ui.scratch.?.allocator());
        if (ui.combo(key ++ "_pick", .{}, "of the model", cl.clip, names, 150)) |i| {
            next.clip = names[i];
            changed = true;
        }
        var known = cl.clip.len == 0;
        for (names) |nm| known = known or std.mem.eql(u8, nm, cl.clip);
        if (!known) ig.textColoredf(red, "the model has no clip called '{s}'", .{cl.clip});
    }
    if (ui.floatField(key ++ "_speed", .{}, "Speed", cl.speed, 70)) |v| {
        next.speed = v;
        changed = true;
    }
    var loop = cl.loop;
    if (c.igCheckbox("Loop", &loop)) {
        next.loop = loop;
        changed = true;
    }
    ui.mark(key ++ "_loop", .{});
    if (ui.textField(key ++ "_sync", .{}, "Sync group", cl.sync, 110)) |text| {
        next.sync = text;
        changed = true;
    }
    ig.textColoredf(dim, "Events (time 0 to 1, name)", .{});
    var evs: [32]graph.ClipEvent = undefined;
    const ne = @min(cl.events.len, evs.len - 1);
    @memcpy(evs[0..ne], cl.events[0..ne]);
    var count = ne;
    var remove: ?usize = null;
    for (cl.events[0..ne], 0..) |ev, i| {
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        if (ui.floatField(key ++ "_event_t:{d}", .{i}, "##t", ev.t, 60)) |v| {
            evs[i].t = std.math.clamp(v, 0, 1);
            changed = true;
        }
        c.igSameLineEx(0, 4);
        if (ui.textField(key ++ "_event_name:{d}", .{i}, "##name", ev.name, 110)) |text| {
            evs[i].name = text;
            changed = true;
        }
        c.igSameLineEx(0, 4);
        if (ui.smallButton(key ++ "_event_del:{d}", .{i}, "x")) remove = i;
    }
    if (ui.button(key ++ "_event_add", "Add event")) {
        evs[count] = .{ .t = 0.5, .name = "event" };
        count += 1;
        changed = true;
    }
    if (remove) |ri| {
        std.mem.copyForwards(graph.ClipEvent, evs[ri .. count - 1], evs[ri + 1 .. count]);
        count -= 1;
        changed = true;
    }
    if (changed) {
        next.events = evs[0..count];
        ui.act(e.setClip(id, next));
    }
}

fn numberParams(g: *const Graph, a: Allocator) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (g.params) |p| {
        if (p.kind == .float or p.kind == .int) out.append(a, p.name) catch @panic("oom");
    }
    return out.items;
}

fn sampleClip(g: *const Graph, node: u32) ?graph.ClipNode {
    const i = anim_edit.find(g, node) orelse return null;
    return switch (g.nodes[i].kind) {
        .clip => |cl| cl,
        else => null,
    };
}

fn valueOf(ui: *Ui, g: *const Graph, run: ?Run, name: []const u8) f32 {
    if (run) |r| if (r.param(name)) |v| return v;
    for (g.params) |p| if (std.mem.eql(u8, p.name, name)) return ui.overrideOf(name) orelse p.default;
    return 0;
}

fn blend1d(ui: *Ui, o: struct { doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, id: u32, b: graph.Blend1D }) void {
    c.igPushIDInt(@intCast(o.id));
    defer c.igPopID();
    const a = ui.scratch.?.allocator();
    const names = numberParams(o.g, a);
    if (ui.combo("blend_param", .{}, "Parameter", o.b.param, names, 140)) |i| ui.act(o.e.setBlendParams(o.id, names[i], ""));
    const value = ui.valueOf(o.g, o.run, o.b.param);

    var lo: f32 = std.math.inf(f32);
    var hi: f32 = -std.math.inf(f32);
    for (o.b.entries) |en| {
        lo = @min(lo, en.at);
        hi = @max(hi, en.at);
    }
    if (o.b.entries.len == 0) {
        lo = 0;
        hi = 1;
    }
    if (hi - lo < 1e-6) hi = lo + 1;
    var weights: [64]f32 = @splat(0);
    const count = @min(o.b.entries.len, 64);
    if (count > 0) {
        var below: ?usize = null;
        var above: ?usize = null;
        for (o.b.entries[0..count], 0..) |en, i| {
            if (en.at <= value and (below == null or en.at > o.b.entries[below.?].at)) below = i;
            if (en.at >= value and (above == null or en.at < o.b.entries[above.?].at)) above = i;
        }
        if (below == null) {
            weights[above.?] = 1;
        } else if (above == null or above.? == below.?) {
            weights[below.?] = 1;
        } else {
            const span = o.b.entries[above.?].at - o.b.entries[below.?].at;
            const u: f32 = if (span > 0) (value - o.b.entries[below.?].at) / span else 0;
            weights[below.?] = 1 - u;
            weights[above.?] = u;
        }
    }
    ui.shown.weight_n = count;
    @memcpy(ui.shown.weights[0..count], weights[0..count]);

    const dl = c.igGetWindowDrawList();
    const p = c.igGetCursorScreenPos();
    const w = @max(c.igGetContentRegionAvail().x - 8, 120);
    _ = c.igInvisibleButton("strip", ig.v2(w, 34), 0);
    ui.mark("blend_strip", .{});
    const range = hi - lo;
    if (c.igIsItemActive()) ui.drive(.{ .doc = o.doc, .run = o.run, .ent = o.ent, .name = o.b.param, .value = lo + range * std.math.clamp((c.igGetMousePos().x - p.x - 8) / (w - 16), 0, 1) });
    c.ImDrawList_AddRectFilledEx(dl, p, ig.v2(p.x + w, p.y + 34), ig.col32(30, 32, 40, 255), 3, 0);
    c.ImDrawList_AddLine(dl, ig.v2(p.x + 8, p.y + 22), ig.v2(p.x + w - 8, p.y + 22), ig.col32(120, 120, 130, 255));
    for (o.b.entries[0..count], 0..) |en, i| {
        const x = p.x + 8 + (w - 16) * (en.at - lo) / range;
        c.ImDrawList_AddCircleFilled(dl, ig.v2(x, p.y + 22), 4 + 4 * weights[i], mixColor(.{ 0.6, 0.6, 0.65 }, .{ 1, 0.82, 0.35 }, weights[i]), 0);
    }
    const vx = p.x + 8 + (w - 16) * std.math.clamp((value - lo) / range, 0, 1);
    c.ImDrawList_AddLineEx(dl, ig.v2(vx, p.y + 3), ig.v2(vx, p.y + 31), c.igColorConvertFloat4ToU32(accent), 2);
    ig.textColoredf(dim, "{s} = {d:.3}. Drag in the strip to preview a value.", .{ o.b.param, value });

    for (o.b.entries[0..count], 0..) |en, i| {
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        if (sampleClip(o.g, en.node)) |cl| {
            if (ui.textField("sample_clip:{d}", .{i}, "##clip", cl.clip, 120)) |name| {
                var next = cl;
                next.clip = name;
                ui.act(o.e.setClip(en.node, next));
            }
        } else {
            var mb: [96]u8 = undefined;
            ig.textf("{s}", .{if (anim_edit.find(o.g, en.node)) |ni| motionLabel(o.g.nodes[ni], &mb) else "missing"});
        }
        c.igSameLineEx(0, 4);
        if (ui.floatField("sample_at:{d}", .{i}, "##at", en.at, 64)) |v| ui.act(o.e.moveSample(o.id, i, v, 0));
        c.igSameLineEx(0, 4);
        ig.textColoredf(if (weights[i] > 0) accent else dim, "{d:.2}", .{weights[i]});
        c.igSameLineEx(0, 6);
        if (ui.smallButton("sample_del:{d}", .{i}, "x")) ui.act(o.e.removeSample(o.id, i));
    }
    if (ui.button("add_sample", "Add sample")) {
        ui.act(o.e.addSample(o.id, "", if (o.b.entries.len == 0) 0 else hi + 1, 0));
    }
    if (o.rig.clips.len > 0) ui.clipPicker(o.e, o.rig, o.b.entries.len, o.id);
}

fn clipPicker(ui: *Ui, e: Edit, rig: Rig, count: usize, id: u32) void {
    c.igSameLine();
    const names = clipNames(rig, ui.scratch.?.allocator());
    if (ui.combo("add_sample_clip", .{}, "##addclip", "add a clip of the model", names, 170)) |i| {
        ui.act(e.addSample(id, names[i], @floatFromInt(count), 0));
    }
}

fn blend2d(ui: *Ui, o: struct { doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, id: u32, b: graph.Blend2D }) void {
    c.igPushIDInt(@intCast(o.id));
    defer c.igPopID();
    const a = ui.scratch.?.allocator();
    const names = numberParams(o.g, a);
    if (ui.combo("blend_x", .{}, "X", o.b.x, names, 140)) |i| ui.act(o.e.setBlendParams(o.id, names[i], o.b.y));
    if (ui.combo("blend_y", .{}, "Y", o.b.y, names, 140)) |i| ui.act(o.e.setBlendParams(o.id, o.b.x, names[i]));
    const count = @min(o.b.entries.len, 64);
    var pts: [64]graph.Point = undefined;
    var raw: [64][2]f32 = undefined;
    var lo: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (o.b.entries[0..count], 0..) |en, i| {
        var x = en.x;
        var y = en.y;
        if (ui.sample_drag) |d| if (d.index == i) {
            x = d.at[0];
            y = d.at[1];
        };
        pts[i] = .{ .x = x, .y = y };
        raw[i] = .{ x, y };
        lo = .{ @min(lo[0], en.x), @min(lo[1], en.y) };
        hi = .{ @max(hi[0], en.x), @max(hi[1], en.y) };
    }
    if (count == 0) {
        lo = .{ -1, -1 };
        hi = .{ 1, 1 };
    }
    for (0..2) |k| {
        const span = @max(hi[k] - lo[k], 1e-3);
        lo[k] -= span * 0.15 + 0.05;
        hi[k] += span * 0.15 + 0.05;
    }
    var tris: std.ArrayList([3]u8) = .empty;
    graph.triangulate(a, raw[0..count], &tris) catch |err| ui.console.err("cannot triangulate the blend points: {s}", .{@errorName(err)});
    const value: [2]f32 = .{ ui.valueOf(o.g, o.run, o.b.x), ui.valueOf(o.g, o.run, o.b.y) };
    var weights: [64]f32 = @splat(0);
    graph.blend2dWeights(pts[0..count], tris.items, value, weights[0..count]);
    ui.shown.weight_n = count;
    ui.shown.triangles = tris.items.len;
    @memcpy(ui.shown.weights[0..count], weights[0..count]);

    const dl = c.igGetWindowDrawList();
    const p = c.igGetCursorScreenPos();
    const side = @min(@max(c.igGetContentRegionAvail().x - 8, 120), pad_size);
    c.igSetNextItemAllowOverlap();
    _ = c.igInvisibleButton("pad", ig.v2(side, side), 0);
    ui.mark("blend_pad", .{});
    const Map = struct {
        p: ig.ImVec2,
        side: f32,
        lo: [2]f32,
        hi: [2]f32,
        fn screen(mp: @This(), x: f32, y: f32) ig.ImVec2 {
            return ig.v2(mp.p.x + mp.side * (x - mp.lo[0]) / (mp.hi[0] - mp.lo[0]), mp.p.y + mp.side * (1 - (y - mp.lo[1]) / (mp.hi[1] - mp.lo[1])));
        }
        fn toValue(mp: @This(), s: ig.ImVec2) [2]f32 {
            return .{ mp.lo[0] + (mp.hi[0] - mp.lo[0]) * std.math.clamp((s.x - mp.p.x) / mp.side, 0, 1), mp.lo[1] + (mp.hi[1] - mp.lo[1]) * std.math.clamp(1 - (s.y - mp.p.y) / mp.side, 0, 1) };
        }
    };
    const map: Map = .{ .p = p, .side = side, .lo = lo, .hi = hi };
    if (c.igIsItemActive()) {
        const v = map.toValue(c.igGetMousePos());
        ui.drive(.{ .doc = o.doc, .run = o.run, .ent = o.ent, .name = o.b.x, .value = v[0] });
        ui.drive(.{ .doc = o.doc, .run = o.run, .ent = o.ent, .name = o.b.y, .value = v[1] });
    }
    c.ImDrawList_AddRectFilledEx(dl, p, ig.v2(p.x + side, p.y + side), ig.col32(30, 32, 40, 255), 3, 0);
    for (tris.items) |t| c.ImDrawList_AddTriangle(dl, map.screen(pts[t[0]].x, pts[t[0]].y), map.screen(pts[t[1]].x, pts[t[1]].y), map.screen(pts[t[2]].x, pts[t[2]].y), ig.col32(110, 120, 150, 255));
    const end = c.igGetCursorScreenPos();
    for (0..count) |i| {
        const s = map.screen(pts[i].x, pts[i].y);
        c.igSetCursorScreenPos(ig.v2(s.x - 7, s.y - 7));
        c.igPushIDInt(@intCast(i));
        _ = c.igInvisibleButton("pt", ig.v2(14, 14), 0);
        ui.mark("blend_point:{d}", .{i});
        if (c.igIsItemActive() and c.igIsMouseDragging(0, -1)) {
            ui.sample_drag = .{ .index = i, .at = map.toValue(c.igGetMousePos()) };
        } else if (ui.sample_drag != null and ui.sample_drag.?.index == i) {
            const at = ui.sample_drag.?.at;
            ui.sample_drag = null;
            ui.act(o.e.moveSample(o.id, i, at[0], at[1]));
        }
        if (c.igIsItemHovered(0)) {
            var tb: [160]u8 = undefined;
            const cl = sampleClip(o.g, o.b.entries[i].node);
            c.igSetTooltip(ig.labelf(&tb, "{s} at {d:.2}, {d:.2}: weight {d:.2}", .{ if (cl) |x| x.clip else "node", pts[i].x, pts[i].y, weights[i] }).ptr);
        }
        c.igPopID();
        c.ImDrawList_AddCircleFilled(dl, s, 4 + 4 * weights[i], mixColor(.{ 0.6, 0.6, 0.65 }, .{ 1, 0.82, 0.35 }, weights[i]), 0);
    }
    const vs = map.screen(std.math.clamp(value[0], lo[0], hi[0]), std.math.clamp(value[1], lo[1], hi[1]));
    const hot = c.igColorConvertFloat4ToU32(accent);
    c.ImDrawList_AddLineEx(dl, ig.v2(vs.x - 7, vs.y), ig.v2(vs.x + 7, vs.y), hot, 2);
    c.ImDrawList_AddLineEx(dl, ig.v2(vs.x, vs.y - 7), ig.v2(vs.x, vs.y + 7), hot, 2);
    c.igSetCursorScreenPos(end);
    ig.textColoredf(dim, "{s} = {d:.2}, {s} = {d:.2}. {d} triangles. Drag a sample to move it, drag elsewhere to preview a point.", .{ o.b.x, value[0], o.b.y, value[1], tris.items.len });

    for (o.b.entries[0..count], 0..) |en, i| {
        c.igPushIDInt(@intCast(100 + i));
        defer c.igPopID();
        if (sampleClip(o.g, en.node)) |cl| {
            if (ui.textField("sample_clip:{d}", .{i}, "##clip", cl.clip, 100)) |name| {
                var next = cl;
                next.clip = name;
                ui.act(o.e.setClip(en.node, next));
            }
        } else {
            var mb: [96]u8 = undefined;
            ig.textf("{s}", .{if (anim_edit.find(o.g, en.node)) |ni| motionLabel(o.g.nodes[ni], &mb) else "missing"});
        }
        c.igSameLineEx(0, 4);
        if (ui.floatField("sample_x:{d}", .{i}, "##x", en.x, 56)) |v| ui.act(o.e.moveSample(o.id, i, v, en.y));
        c.igSameLineEx(0, 4);
        if (ui.floatField("sample_y:{d}", .{i}, "##y", en.y, 56)) |v| ui.act(o.e.moveSample(o.id, i, en.x, v));
        c.igSameLineEx(0, 4);
        ig.textColoredf(if (weights[i] > 0) accent else dim, "{d:.2}", .{weights[i]});
        c.igSameLineEx(0, 6);
        if (ui.smallButton("sample_del:{d}", .{i}, "x")) ui.act(o.e.removeSample(o.id, i));
    }
    if (ui.button("add_sample", "Add sample")) {
        ui.act(o.e.addSample(o.id, "", 0, 0));
    }
    if (o.rig.clips.len > 0) ui.clipPicker(o.e, o.rig, 0, o.id);
}

fn stateLabel(g: *const Graph, id: u32) []const u8 {
    const i = anim_edit.find(g, id) orelse return "missing";
    return switch (g.nodes[i].kind) {
        .state => |s| s.name,
        else => "not a state",
    };
}

fn transitionSettings(ui: *Ui, e: Edit, g: *const Graph, machine: u32, index: usize) void {
    const mc = machineOf(g, machine) orelse return;
    if (index >= mc.transitions.len) return;
    const t = mc.transitions[index];
    c.igPushIDInt(@intCast(index));
    defer c.igPopID();
    c.igSeparatorText("Transition");
    ig.textf("{s}  to  {s}", .{ if (t.any) "any state" else stateLabel(g, t.from), stateLabel(g, t.to) });
    var next = t;
    var changed = false;
    if (ui.floatField("trans_duration", .{}, "Crossfade (s)", t.duration, 80)) |v| {
        next.duration = @max(v, 0);
        changed = true;
    }
    var has_exit = t.exit_time >= 0;
    if (c.igCheckbox("Wait for exit time", &has_exit)) {
        next.exit_time = if (has_exit) 1 else -1;
        changed = true;
    }
    ui.mark("trans_has_exit", .{});
    if (t.exit_time >= 0) {
        if (ui.floatField("trans_exit", .{}, "Exit time (0 to 1 of the state)", t.exit_time, 80)) |v| {
            next.exit_time = @max(v, 0);
            changed = true;
        }
    }
    if (ui.floatField("trans_priority", .{}, "Priority", @floatFromInt(t.priority), 80)) |v| {
        next.priority = @intFromFloat(std.math.clamp(@round(v), -1000, 1000));
        changed = true;
    }
    if (ui.enumCombo("trans_ease", .{}, "Ease", graph.Ease, t.ease, 100)) |ez| {
        next.ease = ez;
        changed = true;
    }
    c.igSeparatorText("Conditions (all must hold)");
    var conds: [32]graph.Cond = undefined;
    const nc = @min(t.conditions.len, conds.len - 1);
    @memcpy(conds[0..nc], t.conditions[0..nc]);
    var count = nc;
    var remove: ?usize = null;
    const a = ui.scratch.?.allocator();
    const names = a.alloc([]const u8, g.params.len) catch return;
    for (g.params, names) |p, *o| o.* = p.name;
    for (t.conditions[0..nc], 0..) |cd, i| {
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        if (ui.combo("cond_param:{d}", .{i}, "##param", cd.param, names, 100)) |pi| {
            conds[i].param = names[pi];
            if (g.params[pi].kind != paramKind(g, cd.param)) conds[i].op = kindDefault(g.params[pi].kind);
            changed = true;
        }
        c.igSameLineEx(0, 4);
        if (ui.enumCombo("cond_op:{d}", .{i}, "##op", graph.CondOp, cd.op, 84)) |op| {
            conds[i].op = op;
            changed = true;
        }
        switch (cd.op) {
            .is_true, .is_false, .fired => {},
            else => {
                c.igSameLineEx(0, 4);
                if (ui.floatField("cond_value:{d}", .{i}, "##value", cd.value, 60)) |v| {
                    conds[i].value = v;
                    changed = true;
                }
            },
        }
        c.igSameLineEx(0, 4);
        if (ui.smallButton("cond_del:{d}", .{i}, "x")) remove = i;
    }
    if (ui.button("add_cond", "Add condition")) {
        const first: ?graph.Param = if (g.params.len > 0) g.params[0] else null;
        conds[count] = .{ .param = if (first) |p| p.name else "", .op = if (first) |p| kindDefault(p.kind) else .gt };
        count += 1;
        changed = true;
    }
    if (t.conditions.len == 0 and t.exit_time < 0) ig.textColoredf(accent, "no condition and no exit time: it starts as soon as it can", .{});
    if (remove) |ri| {
        std.mem.copyForwards(graph.Cond, conds[ri .. count - 1], conds[ri + 1 .. count]);
        count -= 1;
        changed = true;
    }
    if (changed) {
        next.conditions = conds[0..count];
        ui.act(e.setTransition(machine, index, next));
    }
}

fn paramKind(g: *const Graph, name: []const u8) ?graph.ParamKind {
    for (g.params) |p| if (std.mem.eql(u8, p.name, name)) return p.kind;
    return null;
}

fn layerSettings(ui: *Ui, o: struct { doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, id: u32 }) void {
    const li = anim_edit.find(o.g, o.id) orelse return;
    if (o.g.nodes[li].kind != .layer) return;
    const l = o.g.nodes[li].kind.layer;
    c.igPushIDInt(@intCast(o.id));
    defer c.igPopID();
    c.igSeparatorText("Layer");
    const base = if (anim_edit.find(o.g, o.g.output)) |oi| o.g.nodes[oi].kind == .output and o.g.nodes[oi].kind.output.layers.len > 0 and o.g.nodes[oi].kind.output.layers[0] == o.id else false;
    if (base) ig.textColoredf(dim, "The base layer: its weight and mask are not used.", .{});
    var next = l;
    var changed = false;
    if (ui.floatField("layer_weight", .{}, "Weight", l.weight, 80)) |v| {
        next.weight = std.math.clamp(v, 0, 1);
        changed = true;
    }
    const a = ui.scratch.?.allocator();
    var pnames: std.ArrayList([]const u8) = .empty;
    pnames.append(a, "") catch @panic("oom");
    for (numberParams(o.g, a)) |nm| pnames.append(a, nm) catch @panic("oom");
    if (ui.combo("layer_param", .{}, "Weight parameter", l.weight_param, pnames.items, 140)) |i| {
        next.weight_param = pnames.items[i];
        changed = true;
    }
    var mnames: std.ArrayList([]const u8) = .empty;
    mnames.append(a, "") catch @panic("oom");
    for (o.g.masks) |mk| mnames.append(a, mk.name) catch @panic("oom");
    if (ui.combo("layer_mask", .{}, "Bone mask", l.mask, mnames.items, 140)) |i| {
        next.mask = mnames.items[i];
        changed = true;
    }
    var additive = l.additive;
    if (c.igCheckbox("Additive", &additive)) {
        next.additive = additive;
        changed = true;
    }
    ui.mark("layer_additive", .{});
    if (changed) ui.act(o.e.setLayer(o.id, next));
    ui.motionSettings(.{ .doc = o.doc, .e = o.e, .g = o.g, .run = o.run, .rig = o.rig, .ent = o.ent, .parent = o.id, .motion = l.input });
}

fn maskSettings(ui: *Ui, e: Edit, g: *const Graph, rig: Rig, index: usize) void {
    if (index >= g.masks.len) return;
    const mk = g.masks[index];
    c.igPushIDInt(@intCast(index));
    defer c.igPopID();
    c.igSeparatorText("Bone mask");
    if (ui.textField("mask_name", .{}, "Name", mk.name, 160)) |name| ui.act(e.renameMask(index, name));
    var with_children = mk.children;
    if (c.igCheckbox("With the joints below them", &with_children)) ui.act(e.setMaskChildren(.{ .index = index, .with_children = with_children }));
    ui.mark("mask_children", .{});
    for (mk.joints, 0..) |j, i| {
        var known = rig.joints.len == 0;
        for (rig.joints) |rj| known = known or std.mem.eql(u8, rj, j);
        if (known and rig.joints.len > 0) continue;
        c.igPushIDInt(@intCast(1000 + i));
        defer c.igPopID();
        if (rig.joints.len > 0) ig.textColoredf(red, "{s}: not a joint of the model", .{j}) else ig.textf("{s}", .{j});
        c.igSameLineEx(0, 6);
        if (ui.smallButton("mask_joint_del:{d}", .{i}, "x")) ui.act(e.setMaskJoint(.{ .index = index, .joint = j, .on = false }));
    }
    if (rig.joints.len == 0) {
        ig.textColoredf(dim, "No model to list joints of: type a joint name.", .{});
        if (ui.textField("mask_joint_new", .{}, "Add joint", "", 160)) |name| {
            if (name.len > 0) ui.act(e.setMaskJoint(.{ .index = index, .joint = name, .on = true }));
        }
        return;
    }
    ig.textColoredf(dim, "Joints of {s}", .{rig.from});
    for (rig.joints, 0..) |j, i| {
        var on = false;
        for (mk.joints) |x| on = on or std.mem.eql(u8, x, j);
        var lb: [128]u8 = undefined;
        if (c.igCheckbox(ig.labelf(&lb, "{s}##j{d}", .{ j, i }).ptr, &on)) ui.act(e.setMaskJoint(.{ .index = index, .joint = j, .on = on }));
        ui.mark("mask_joint:{s}", .{j});
    }
}
