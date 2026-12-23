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
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const profile = @import("../profile.zig");
const anim = @import("../anim/anim.zig");
const graph = @import("../anim/graph.zig");
const graph_text = @import("../anim/graph_text.zig");
const skel2d = @import("../skel2d.zig");
const ig = @import("ig.zig");
const c = ig.c;
const state = @import("state.zig");
const doc_mod = @import("doc.zig");
const console = @import("console.zig");
const anim_edit = @import("anim_edit.zig");
const anim_validate = @import("anim_validate.zig");
const anim_debug = @import("anim_debug.zig");

const r3d_graph = if (profile.has3d) @import("../r3d/anim_graph.zig") else struct {};
const r3d_anim = if (profile.has3d) @import("../r3d/anim.zig") else struct {};
const r3d_assets = if (profile.has3d) @import("../r3d/assets.zig") else struct {};
const r3d_comps = if (profile.has3d) @import("../r3d/components.zig") else struct {};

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

const Mark = struct { key: [40]u8 = undefined, len: u8 = 0, rect: [4]f32 = @splat(0) };

const Override = struct { name: [48]u8 = undefined, len: u8 = 0, value: f32 = 0 };

const Pending = struct {
    id: c.ImGuiID = 0,
    f: f32 = 0,
    text: [160:0]u8 = @splat(0),
};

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

const Ui = struct {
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
    pend: Pending = .{},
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

    marks: [512]Mark = undefined,
    mark_n: usize = 0,
    shown: Shown = .{},
};

pub var ui: Ui = .{};

/// Frees what the panel holds and closes its file. A test calls it before its allocator is checked.
pub fn reset() void {
    if (ui.gpa) |gpa| {
        for (ui.files.items) |f| gpa.free(f);
        ui.files.deinit(gpa);
        ui.text.deinit(gpa);
        if (ui.report) |*r| r.deinit();
        if (ui.binding) |b| b.deinit(gpa);
        if (ui.scratch) |*s| s.deinit();
    }
    ui = .{};
}

pub fn open(path: []const u8) void {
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

pub fn openPath() []const u8 {
    return ui.path[0..ui.path_len];
}

/// Where the widget called `key` was drawn in the last frame: x, y, w, h in ImGui points.
pub fn rect(key: []const u8) ?[4]f32 {
    for (ui.marks[0..ui.mark_n]) |*mk| if (std.mem.eql(u8, mk.key[0..mk.len], key)) return mk.rect;
    return null;
}

pub fn setPreviewParam(name: []const u8, value: f32) void {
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

pub fn clearPreviewParams() void {
    ui.override_n = 0;
}

pub fn setPreviewTime(seconds: f32) void {
    ui.time = seconds;
}

fn overrideOf(name: []const u8) ?f32 {
    for (ui.overrides[0..ui.override_n]) |o| if (std.mem.eql(u8, o.name[0..o.len], name)) return o.value;
    return null;
}

fn setStatus(comptime fmt: []const u8, args: anytype) void {
    ui.status_len = if (std.fmt.bufPrint(&ui.status, fmt, args)) |s| s.len else |_| 0;
}

fn act(r: anytype) void {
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
        setStatus("{s}", .{why});
        console.warn("animation graph: {s}", .{why});
    }
}

fn itemRect() [4]f32 {
    const lo = c.igGetItemRectMin();
    const hi = c.igGetItemRectMax();
    return .{ lo.x, lo.y, hi.x - lo.x, hi.y - lo.y };
}

fn markRect(r: [4]f32, comptime fmt: []const u8, args: anytype) void {
    if (ui.mark_n == ui.marks.len) return;
    const mk = &ui.marks[ui.mark_n];
    const s = std.fmt.bufPrint(&mk.key, fmt, args) catch return;
    mk.len = @intCast(s.len);
    mk.rect = r;
    ui.mark_n += 1;
}

fn mark(comptime fmt: []const u8, args: anytype) void {
    markRect(itemRect(), fmt, args);
}

fn button(comptime key: []const u8, label: [:0]const u8) bool {
    const hit = c.igButton(label.ptr);
    mark(key, .{});
    return hit;
}

fn smallButton(comptime key: []const u8, args: anytype, label: [:0]const u8) bool {
    const hit = c.igSmallButton(label.ptr);
    mark(key, args);
    return hit;
}

fn floatField(comptime key: []const u8, args: anytype, label: [:0]const u8, current: f32, width: f32) ?f32 {
    const id = c.igGetID(label.ptr);
    var v = if (ui.pend.id == id) ui.pend.f else current;
    c.igSetNextItemWidth(width);
    _ = c.igInputFloatEx(label.ptr, &v, 0, 0, "%.3f", 0);
    mark(key, args);
    if (c.igIsItemActive()) {
        ui.pend.id = id;
        ui.pend.f = v;
        return null;
    }
    if (ui.pend.id != id) return null;
    const done = c.igIsItemDeactivatedAfterEdit();
    ui.pend.id = 0;
    if (done and v != current and !std.math.isNan(v)) return v;
    return null;
}

fn textField(comptime key: []const u8, args: anytype, label: [:0]const u8, current: []const u8, width: f32) ?[]const u8 {
    const id = c.igGetID(label.ptr);
    var buf: [160:0]u8 = @splat(0);
    if (ui.pend.id == id) {
        buf = ui.pend.text;
    } else {
        const n = @min(current.len, buf.len - 1);
        @memcpy(buf[0..n], current[0..n]);
    }
    c.igSetNextItemWidth(width);
    _ = c.igInputText(label.ptr, &buf, buf.len, c.ImGuiInputTextFlags_AutoSelectAll);
    mark(key, args);
    if (c.igIsItemActive()) {
        ui.pend.id = id;
        ui.pend.text = buf;
        return null;
    }
    if (ui.pend.id != id) return null;
    const done = c.igIsItemDeactivatedAfterEdit();
    ui.pend.id = 0;
    const typed = std.mem.sliceTo(&ui.pend.text, 0);
    if (done and !std.mem.eql(u8, typed, current)) return typed;
    return null;
}

fn combo(comptime key: []const u8, args: anytype, label: [:0]const u8, current: []const u8, options: []const []const u8, width: f32) ?usize {
    var pb: [96]u8 = undefined;
    var picked: ?usize = null;
    c.igSetNextItemWidth(width);
    const is_open = c.igBeginCombo(label.ptr, ig.labelf(&pb, "{s}", .{current}).ptr, 0);
    mark(key, args);
    if (is_open) {
        for (options, 0..) |o, i| {
            var ob: [96]u8 = undefined;
            c.igPushIDInt(@intCast(i));
            if (c.igSelectableEx(ig.labelf(&ob, "{s}", .{if (o.len == 0) "(none)" else o}).ptr, std.mem.eql(u8, o, current), 0, ig.v2(0, 0))) picked = i;
            mark("opt:{s}", .{o});
            c.igPopID();
        }
        c.igEndCombo();
    }
    return picked;
}

fn enumCombo(comptime key: []const u8, args: anytype, label: [:0]const u8, comptime E: type, current: E, width: f32) ?E {
    const vals = comptime std.enums.values(E);
    var names: [vals.len][]const u8 = undefined;
    inline for (vals, 0..) |v, i| names[i] = @tagName(v);
    const picked = combo(key, args, label, @tagName(current), &names, width) orelse return null;
    return vals[picked];
}

const Rig = struct {
    clips: []const graph.ClipDuration = &.{},
    joints: []const []const u8 = &.{},
    from: []const u8 = "",
    key: usize = 0,
};

fn subject(doc: *Doc) ?ecs.Entity {
    const w = doc.world();
    const path = openPath();
    if (doc.selectedEntity()) |e| if (w.get(AnimGraph, e)) |g| if (std.mem.eql(u8, g.asset, path)) return e;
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
        const mr = w.get(r3d_comps.MeshRenderer, ent) orelse return .{};
        if (doc.mode == .edit) _ = r3d_graph.lookupEntity(w, ent);
        if (mr.rt.asset == r3d_assets.invalid) return .{};
        const md = &r3d_assets.get(mr.rt.asset).model;
        const clips = if (w.get(r3d_anim.Animator, ent)) |an| r3d_anim.clipsOf(an, md) else md.clips;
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

fn fillShown(run: Run, machine: u32) void {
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

fn refresh(doc: *Doc, e: Edit, g: *const Graph, rig: Rig, ent: ?ecs.Entity) ?Run {
    const gpa = ui.gpa.?;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    graph_text.write(&out.writer, g) catch return null;
    const changed = ui.report == null or !std.mem.eql(u8, out.written(), ui.text.items);
    if (changed) {
        ui.text.clearRetainingCapacity();
        ui.text.appendSlice(gpa, out.written()) catch return null;
        if (ui.report) |*r| r.deinit();
        ui.report = anim_validate.check(gpa, e.path, g);
    }
    const report = &ui.report.?;
    ui.shown.problems = report.items.items.len;
    ui.shown.errors = report.errors();

    const w = doc.world();
    if (doc.mode != .edit) {
        const en = ent orelse return null;
        const live = w.get(AnimGraph, en) orelse return null;
        const cg = live.rt.compiled orelse return null;
        if (!std.mem.eql(u8, cg.path, e.path)) return null;
        ui.shown.live = true;
        return .{ .g = live, .cg = cg };
    }

    const cg = report.compiled orelse return null;
    if (changed or ui.binding == null or ui.rig_key != rig.key) {
        if (ui.binding) |b| b.deinit(gpa);
        ui.binding = null;
        ui.seek_key = 0;
        var durs: [graph.max_leaves]graph.ClipDuration = undefined;
        for (cg.clips, 0..) |cl, i| {
            durs[i] = .{ .name = cl.name, .duration = if (rig.clips.len == 0) 1 else 0 };
            for (rig.clips) |rc| if (std.mem.eql(u8, rc.name, cl.name)) {
                durs[i].duration = rc.duration;
            };
        }
        ui.binding = graph.Binding.fromDurations(gpa, cg, durs[0..cg.clips.len]) catch return null;
        ui.rig_key = rig.key;
    }
    var saved: AnimGraph = .{};
    if (ent) |en| if (w.get(AnimGraph, en)) |sg| {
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
    for (ui.overrides[0..ui.override_n]) |o| {
        h.update(o.name[0..o.len]);
        h.update(std.mem.asBytes(&o.value));
    }
    const key = h.final() | 1;
    if (key != ui.seek_key) {
        ui.preview.set = @splat(null);
        for (cg.params, 0..) |p, i| ui.preview.set[i] = overrideOf(p.name);
        ui.preview.seek(&saved, cg, ui.binding.?, ui.time);
        ui.seek_key = key;
    }
    return .{ .g = &ui.preview.sim, .cg = cg };
}

fn drive(doc: *Doc, run: ?Run, ent: ?ecs.Entity, name: []const u8, value: f32) void {
    if (doc.mode == .edit) return setPreviewParam(name, value);
    const r = run orelse return;
    const en = ent orelse return;
    const live = doc.world().get(AnimGraph, en) orelse return;
    for (r.cg.params, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) anim_debug.setParam(live, r.cg, i, value);
}

pub fn draw(ed: *state.Editor) void {
    if (ed.doc.world().resource(anim.Anim) == null) return;
    if (ui.float) {
        const vp = c.igGetMainViewport();
        c.igSetNextWindowPosEx(ig.v2(vp.*.WorkPos.x + vp.*.WorkSize.x * 0.03, vp.*.WorkPos.y + vp.*.WorkSize.y * 0.04), c.ImGuiCond_Always, ig.v2(0, 0));
        c.igSetNextWindowSize(ig.v2(vp.*.WorkSize.x * 0.94, vp.*.WorkSize.y * 0.92), c.ImGuiCond_Always);
        c.igSetNextWindowBgAlpha(1);
    } else if (ed.bottom_dock != 0) c.igSetNextWindowDockID(ed.bottom_dock, c.ImGuiCond_FirstUseEver);
    const float_flags = c.ImGuiWindowFlags_NoDocking | c.ImGuiWindowFlags_NoSavedSettings;
    const flags: c.ImGuiWindowFlags = if (ui.float) float_flags else c.ImGuiWindowFlags_NoFocusOnAppearing;
    if (!c.igBegin(if (ui.float) "Animation Graph Editor##float" else "Animation Graph Editor", null, flags)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    body(&ed.doc);
}

/// The contents of the panel, inside a window the caller began.
pub fn body(doc: *Doc) void {
    if (ui.gpa == null) ui.gpa = doc.gpa;
    if (ui.scratch == null) ui.scratch = .init(doc.gpa);
    _ = ui.scratch.?.reset(.retain_capacity);
    const scratch = ui.scratch.?.allocator();
    ui.mark_n = 0;
    const draws = ui.shown.draws +% 1;
    ui.shown = .{ .draws = draws };

    if (ui.path_len == 0) {
        var it = doc.world().query(.{*AnimGraph}).chunks();
        pick: while (it.next()) |ch| {
            for (ch.slice(AnimGraph)) |*g| if (g.asset.len > 0) {
                open(g.asset);
                break :pick;
            };
        }
        if (doc.selectedEntity()) |se| if (doc.world().get(AnimGraph, se)) |g| if (g.asset.len > 0) open(g.asset);
    }
    fileBar(doc);
    if (ui.path_len == 0) return ig.textColoredf(dim, "No graph is open. Pick a file, or make a new one.", .{});
    if (ui.load_failed) {
        ig.textColoredf(red, "{s} does not load, see the Console", .{openPath()});
        if (button("retry", "Read it again")) ui.load_failed = false;
        return;
    }
    const e = Edit.open(doc, openPath()) catch {
        ui.load_failed = true;
        return;
    };
    if (ui.save_asked or ui.revert_asked) {
        const reloads = doc.reloads;
        if (ui.save_asked) act(e.save()) else act(doc.revertData(e.path));
        ui.save_asked = false;
        ui.revert_asked = false;
        if (doc.reloads != reloads) return;
    }
    const g = e.value() catch return;
    const ent = subject(doc);
    const rig: Rig = if (ent) |en| rigOf(doc, en, scratch) else .{};
    const run = refresh(doc, e, g, rig, ent);

    if (ui.machine == 0 or anim_edit.find(g, ui.machine) == null or g.nodes[anim_edit.find(g, ui.machine).?].kind != .machine) ui.machine = rootMachine(g, 0);
    ui.shown.machine = ui.machine;
    if (run) |r| fillShown(r, ui.machine);

    const avail = c.igGetContentRegionAvail();
    const left = std.math.clamp(avail.x * 0.26, 200, left_w);
    const right = std.math.clamp(avail.x * 0.3, 220, right_w);
    if (c.igBeginChild("##left", ig.v2(left, 0), c.ImGuiChildFlags_Borders, 0)) {
        params(doc, e, g, run, ent);
        layers(e, g, run);
        masks(e, g);
    }
    c.igEndChild();
    c.igSameLine();
    const mid_w = @max(avail.x - left - right - 16, 200);
    if (c.igBeginChild("##mid", ig.v2(mid_w, 0), 0, 0)) {
        canvasBar(e, g);
        const room = c.igGetContentRegionAvail();
        canvas(e, g, run, ig.v2(room.x, @max(room.y - @min(bottom_h, room.y * 0.4), 80)));
        previewBar(doc, run, rig, ent);
        problems(g);
    }
    c.igEndChild();
    c.igSameLine();
    if (c.igBeginChild("##right", ig.v2(0, 0), c.ImGuiChildFlags_Borders, 0)) settings(doc, e, g, run, rig, ent);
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

fn fileBar(doc: *Doc) void {
    const gpa = ui.gpa.?;
    var pb: [200]u8 = undefined;
    c.igSetNextItemWidth(300);
    const is_open = c.igBeginCombo("##file", ig.labelf(&pb, "{s}", .{if (ui.path_len == 0) "(no graph)" else openPath()}).ptr, 0);
    mark("file", .{});
    if (is_open) {
        if (!ui.files_listed) {
            for (ui.files.items) |f| gpa.free(f);
            ui.files.clearRetainingCapacity();
            var all: std.ArrayList([]u8) = .empty;
            defer all.deinit(gpa);
            doc.listDataFiles(&all);
            for (all.items) |f| {
                if (std.mem.endsWith(u8, f, ".animgraph")) ui.files.append(gpa, f) catch gpa.free(f) else gpa.free(f);
            }
            ui.files_listed = true;
        }
        for (ui.files.items) |f| {
            var lb: [200]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{f}).ptr, std.mem.eql(u8, f, openPath()), 0, ig.v2(0, 0))) open(f);
            mark("opt:{s}", .{f});
        }
        if (ui.files.items.len == 0) ig.textColoredf(dim, "no .animgraph file below the source folder", .{});
        c.igEndCombo();
    } else ui.files_listed = false;
    c.igSameLine();
    if (button("new", "New...")) {
        _ = c.igOpenPopup("##newgraph", 0);
        const suggestion = "anim/new.animgraph";
        @memcpy(ui.new_name[0..suggestion.len], suggestion);
        ui.new_name[suggestion.len] = 0;
    }
    if (c.igBeginPopup("##newgraph", 0)) {
        ig.textf("File name below the source folder", .{});
        c.igSetNextItemWidth(300);
        _ = c.igInputText("##newname", &ui.new_name, ui.new_name.len, 0);
        mark("new_name", .{});
        if (button("new_create", "Create")) {
            const name = std.mem.sliceTo(&ui.new_name, 0);
            if (anim_edit.create(doc, name)) {
                open(name);
                c.igCloseCurrentPopup();
            } else |err| setStatus("cannot make {s}: {s}", .{ name, if (err == error.NotAllowed) "the file exists" else @errorName(err) });
        }
        c.igEndPopup();
    }
    if (ui.path_len == 0) return;
    const dirty = doc.isDataDirty(openPath());
    c.igSameLine();
    if (button("save", "Save")) ui.save_asked = true;
    c.igSameLine();
    if (!dirty) c.igBeginDisabled(true);
    if (button("revert", "Revert")) ui.revert_asked = true;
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

fn params(doc: *Doc, e: Edit, g: *const Graph, run: ?Run, ent: ?ecs.Entity) void {
    c.igSeparatorText("Parameters");
    c.igPushID("params");
    defer c.igPopID();
    for (g.params, 0..) |p, i| {
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        if (textField("param_name:{d}", .{i}, "##name", p.name, 92)) |name| act(e.renameParam(i, name));
        c.igSameLineEx(0, 4);
        if (enumCombo("param_kind:{d}", .{i}, "##kind", graph.ParamKind, p.kind, 70)) |k| act(e.setParam(i, k, if (k == p.kind) p.default else 0));
        c.igSameLineEx(0, 4);
        if (p.kind != .trigger) {
            if (floatField("param_default:{d}", .{i}, "##default", p.default, 52)) |v| act(e.setParam(i, p.kind, v));
            if (c.igIsItemHovered(0)) c.igSetTooltip("the value the parameter starts with");
            c.igSameLineEx(0, 4);
        }
        if (smallButton("param_del:{d}", .{i}, "x")) act(e.removeParam(i));

        const shown_value: f32 = if (run) |r| (r.param(p.name) orelse p.default) else p.default;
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
        mark("param_live:{d}", .{i});
        if (changed) drive(doc, run, ent, p.name, v);
        if (doc.mode == .edit and overrideOf(p.name) != null) {
            c.igSameLineEx(0, 6);
            ig.textColoredf(accent, "preview", .{});
        }
    }
    if (button("add_param", "Add parameter")) {
        var nb: [32]u8 = undefined;
        var k: usize = g.params.len + 1;
        var name: []const u8 = "";
        while (true) : (k += 1) {
            name = std.fmt.bufPrint(&nb, "param{d}", .{k}) catch "param";
            var taken = false;
            for (g.params) |p| taken = taken or std.mem.eql(u8, p.name, name);
            if (!taken) break;
        }
        act(e.addParam(name, .float));
    }
    if (doc.mode == .edit and ui.override_n > 0) {
        c.igSameLine();
        if (button("reset_params", "Reset values")) clearPreviewParams();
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
        .clip => |cl| std.fmt.bufPrint(buf, "clip {s}", .{if (cl.clip.len == 0) "(none)" else cl.clip}) catch "clip",
        .blend1d => |b| std.fmt.bufPrint(buf, "blend 1D on {s}", .{b.param}) catch "blend 1D",
        .blend2d => |b| std.fmt.bufPrint(buf, "blend 2D on {s}, {s}", .{ b.x, b.y }) catch "blend 2D",
        .machine => |mc| std.fmt.bufPrint(buf, "machine, {d} states", .{mc.states.len}) catch "machine",
        .pose_source => |s| std.fmt.bufPrint(buf, "pose from code: {s}", .{s.source}) catch "pose from code",
        else => @tagName(n.kind),
    };
}

fn layers(e: Edit, g: *const Graph, run: ?Run) void {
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
        var label: [:0]const u8 = undefined;
        if (weight) |wv| {
            label = ig.labelf(&lb, "{d} {s}: {s}  {d:.2}##{d}", .{ i, if (i == 0) "base" else "layer", layerLabel(g, id, &mb), wv, id });
        } else label = ig.labelf(&lb, "{d} {s}: {s}##{d}", .{ i, if (i == 0) "base" else "layer", layerLabel(g, id, &mb), id });
        if (c.igSelectableEx(label.ptr, selected, 0, ig.v2(0, 0))) {
            ui.sel = .{ .layer = id };
            const rm = rootMachine(g, i);
            if (rm != 0) {
                ui.machine = rm;
                ui.fit = true;
            }
        }
        mark("layer:{d}", .{i});
    }
    if (button("add_layer", "Add layer")) {
        if (e.addLayer()) |id| {
            ui.sel = .{ .layer = id };
        } else |err| act(@as(anim_edit.Error!void, err));
    }
    if (ui.sel == .layer) {
        const id = ui.sel.layer;
        c.igSameLine();
        if (button("layer_up", "Up")) act(e.moveLayer(id, true));
        c.igSameLine();
        if (button("layer_down", "Down")) act(e.moveLayer(id, false));
        c.igSameLine();
        if (button("layer_del", "Remove")) {
            act(e.removeLayer(id));
            ui.sel = .none;
            ui.machine = 0;
        }
    }
}

fn masks(e: Edit, g: *const Graph) void {
    c.igSeparatorText("Bone masks");
    c.igPushID("masks");
    defer c.igPopID();
    for (g.masks, 0..) |mk, i| {
        var lb: [128]u8 = undefined;
        if (c.igSelectableEx(ig.labelf(&lb, "{s}  ({d} joints)##{d}", .{ mk.name, mk.joints.len, i }).ptr, ui.sel == .mask and ui.sel.mask == i, 0, ig.v2(0, 0))) ui.sel = .{ .mask = i };
        mark("mask:{d}", .{i});
    }
    if (button("add_mask", "Add mask")) {
        var nb: [32]u8 = undefined;
        var k: usize = g.masks.len + 1;
        var name: []const u8 = "";
        while (true) : (k += 1) {
            name = std.fmt.bufPrint(&nb, "mask{d}", .{k}) catch "mask";
            var taken = false;
            for (g.masks) |mk| taken = taken or std.mem.eql(u8, mk.name, name);
            if (!taken) break;
        }
        act(e.addMask(name));
        ui.sel = .{ .mask = g.masks.len };
    }
    if (ui.sel == .mask and ui.sel.mask < g.masks.len) {
        c.igSameLine();
        if (button("mask_del", "Remove")) {
            act(e.removeMask(ui.sel.mask));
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

fn canvasBar(e: Edit, g: *const Graph) void {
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
        if (button("up", "Up")) {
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
    if (button("add_state", "Add state")) {
        var y: f32 = 0;
        var x: f32 = 0;
        for (mc.states, 0..) |s, i| if (anim_edit.find(g, s)) |si| {
            x = if (i == 0) g.nodes[si].pos[0] else @min(x, g.nodes[si].pos[0]);
            y = if (i == 0) g.nodes[si].pos[1] + 80 else @max(y, g.nodes[si].pos[1] + 80);
        };
        var nb: [32]u8 = undefined;
        const name = std.fmt.bufPrint(&nb, "state{d}", .{mc.states.len + 1}) catch "state";
        if (e.addState(ui.machine, name, .{ x, y })) |id| {
            ui.sel = .{ .node = id };
        } else |err| act(@as(anim_edit.Error!void, err));
    }
    const state_sel: ?u32 = if (ui.sel == .node and std.mem.indexOfScalar(u32, mc.states, ui.sel.node) != null) ui.sel.node else null;
    c.igSameLine();
    if (state_sel == null) c.igBeginDisabled(true);
    if (button("add_transition", "Add transition")) ui.link = .{ .machine = ui.machine, .from = state_sel };
    c.igSameLine();
    if (button("set_entry", "Set entry")) act(e.setEntry(ui.machine, state_sel.?));
    if (state_sel == null) c.igEndDisabled();
    c.igSameLine();
    if (button("add_any", "Add from any")) ui.link = .{ .machine = ui.machine, .from = null };
    c.igSameLine();
    const can_delete = state_sel != null or ui.sel == .transition;
    if (!can_delete) c.igBeginDisabled(true);
    if (button("delete", "Delete")) {
        switch (ui.sel) {
            .node => |id| act(e.deleteState(id)),
            .transition => |t| act(e.removeTransition(t.machine, t.index)),
            else => {},
        }
        ui.sel = .none;
    }
    if (!can_delete) c.igEndDisabled();
    if (ui.link != null) {
        c.igSameLine();
        ig.textColoredf(accent, "click the state the transition goes to", .{});
        c.igSameLine();
        if (button("cancel_link", "Cancel")) ui.link = null;
    }
}

fn mixColor(a: [3]f32, b: [3]f32, t: f32) u32 {
    const k = std.math.clamp(t, 0, 1);
    var out: [3]u8 = undefined;
    for (0..3) |i| out[i] = @intFromFloat((a[i] + (b[i] - a[i]) * k) * 255);
    return ig.col32(out[0], out[1], out[2], 255);
}

fn canvas(e: Edit, g: *const Graph, run: ?Run, size: ig.ImVec2) void {
    if (!c.igBeginChild("##canvas", size, c.ImGuiChildFlags_Borders, c.ImGuiWindowFlags_NoScrollbar | c.ImGuiWindowFlags_NoScrollWithMouse)) {
        c.igEndChild();
        return;
    }
    defer c.igEndChild();
    const mc = machineOf(g, ui.machine) orelse return;
    const dl = c.igGetWindowDrawList();
    const lo = c.igGetCursorScreenPos();
    markRect(.{ lo.x, lo.y, size.x, size.y }, "canvas", .{});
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
    markRect(.{ any_lo.x, any_lo.y, any_w, any_h }, "any", .{});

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
        const to = std.mem.indexOfScalar(u32, mc.states, t.to) orelse continue;
        if (to >= count) continue;
        var from_c: [2]f32 = .{ any_lo.x + any_w * 0.5, any_lo.y + any_h * 0.5 };
        var from_half: [2]f32 = .{ any_w * 0.5, any_h * 0.5 };
        if (!t.any) {
            const from = std.mem.indexOfScalar(u32, mc.states, t.from) orelse continue;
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
        mark("trans:{d}", .{ti});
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
        mark("node:{d}", .{s});
        const motion_i = anim_edit.find(g, n.kind.state.motion);
        if (c.igIsItemActive() and c.igIsMouseDragging(0, -1)) {
            const d = c.igGetMouseDragDelta(0, -1);
            ui.drag = .{ .id = s, .d = .{ d.x, d.y } };
        } else if (ui.drag != null and ui.drag.?.id == s) {
            const d = ui.drag.?.d;
            ui.drag = null;
            act(e.moveNode(s, .{ n.pos[0] + d[0], n.pos[1] + d[1] }));
        } else if (clicked) {
            if (ui.link) |lk| {
                if (e.addTransition(lk.machine, lk.from, s)) |ti| {
                    ui.sel = .{ .transition = .{ .machine = lk.machine, .index = ti } };
                } else |err| act(@as(anim_edit.Error!void, err));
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

fn previewBar(doc: *Doc, run: ?Run, rig: Rig, ent: ?ecs.Entity) void {
    if (doc.mode != .edit) {
        if (run != null) {
            ig.textColoredf(accent, "live: the running game, tick {d}", .{ui.shown.ticks});
            if (doc.isDataDirty(openPath())) {
                c.igSameLine();
                ig.textColoredf(dim, "(it runs the saved file, not the unsaved edits)", .{});
            }
        } else ig.textColoredf(dim, "the game runs, but no entity runs this graph", .{});
        return;
    }
    if (run == null) return ig.textColoredf(red, "no preview: the game cannot load the graph as it is, see the problems below", .{});
    c.igSetNextItemWidth(260);
    _ = c.igSliderFloatEx("Time (s)", &ui.time, 0, anim_debug.max_preview_seconds, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
    mark("time", .{});
    c.igSameLine();
    ig.textColoredf(dim, "tick {d}", .{ui.shown.ticks});
    c.igSameLine();
    if (ent == null) {
        ig.textColoredf(dim, "no entity uses this graph: every clip lasts 1 s", .{});
    } else if (rig.clips.len == 0) {
        ig.textColoredf(dim, "its entity has no model loaded: every clip lasts 1 s", .{});
    } else ig.textColoredf(dim, "clips and joints of {s}", .{rig.from});
}

fn problems(g: *const Graph) void {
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
        const hit = c.igSelectableEx(ig.labelf(&lb, "{s}: {s}##{d}", .{ if (p.severity == .err) "error" else "warning", p.text, i }).ptr, false, 0, ig.v2(0, 0));
        c.igPopStyleColor();
        mark("problem:{d}", .{i});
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

fn settings(doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity) void {
    switch (ui.sel) {
        .none => ig.textColoredf(dim, "Select a state, a transition, a layer or a mask.", .{}),
        .node => |id| stateSettings(doc, e, g, run, rig, ent, id),
        .transition => |t| transitionSettings(e, g, t.machine, t.index),
        .layer => |id| layerSettings(doc, e, g, run, rig, ent, id),
        .mask => |i| maskSettings(e, g, rig, i),
    }
}

fn stateSettings(doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, id: u32) void {
    const ni = anim_edit.find(g, id) orelse return;
    const n = g.nodes[ni];
    if (n.kind != .state) return;
    c.igPushIDInt(@intCast(id));
    defer c.igPopID();
    c.igSeparatorText("State");
    if (textField("state_name", .{}, "Name", n.kind.state.name, 180)) |name| act(e.renameState(id, name));
    if (textField("state_comment", .{}, "Comment", n.comment, 180)) |text| act(e.setComment(id, text));
    if (textField("state_group", .{}, "Group", n.group, 180)) |text| act(e.setGroup(id, text));
    ig.textColoredf(dim, "node {d}, at {d:.0}, {d:.0}", .{ id, n.pos[0], n.pos[1] });
    motionSettings(doc, e, g, run, rig, ent, id, n.kind.state.motion);
}

fn motionSettings(doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, parent: u32, motion: u32) void {
    c.igSeparatorText("Plays");
    const mi = anim_edit.find(g, motion) orelse return ig.textColoredf(red, "node {d}, which does not exist", .{motion});
    const mn = g.nodes[mi];
    const kind: ?anim_edit.MotionKind = switch (mn.kind) {
        .clip => .clip,
        .blend1d => .blend1d,
        .blend2d => .blend2d,
        .machine => .machine,
        else => null,
    };
    if (kind) |k| {
        if (enumCombo("motion", .{}, "Kind", anim_edit.MotionKind, k, 140)) |nk| act(e.setMotionKind(parent, nk));
    } else ig.textColoredf(dim, "{s}", .{@tagName(mn.kind)});
    switch (mn.kind) {
        .clip => |cl| clipSettings(e, rig, motion, cl, "clip"),
        .blend1d => |b| blend1d(doc, e, g, run, rig, ent, motion, b),
        .blend2d => |b| blend2d(doc, e, g, run, rig, ent, motion, b),
        .machine => |mc| {
            ig.textf("A machine with {d} states and {d} transitions.", .{ mc.states.len, mc.transitions.len });
            if (button("open_machine", "Open")) {
                ui.machine = motion;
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

fn clipSettings(e: Edit, rig: Rig, id: u32, cl: graph.ClipNode, comptime key: []const u8) void {
    c.igPushIDInt(@intCast(id));
    defer c.igPopID();
    var next = cl;
    var changed = false;
    if (textField(key ++ "_name", .{}, "Clip", cl.clip, 150)) |name| {
        next.clip = name;
        changed = true;
    }
    if (rig.clips.len > 0) {
        const names = clipNames(rig, ui.scratch.?.allocator());
        if (combo(key ++ "_pick", .{}, "of the model", cl.clip, names, 150)) |i| {
            next.clip = names[i];
            changed = true;
        }
        var known = cl.clip.len == 0;
        for (names) |nm| known = known or std.mem.eql(u8, nm, cl.clip);
        if (!known) ig.textColoredf(red, "the model has no clip called '{s}'", .{cl.clip});
    }
    if (floatField(key ++ "_speed", .{}, "Speed", cl.speed, 70)) |v| {
        next.speed = v;
        changed = true;
    }
    var loop = cl.loop;
    if (c.igCheckbox("Loop", &loop)) {
        next.loop = loop;
        changed = true;
    }
    mark(key ++ "_loop", .{});
    if (textField(key ++ "_sync", .{}, "Sync group", cl.sync, 110)) |text| {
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
        if (floatField(key ++ "_event_t:{d}", .{i}, "##t", ev.t, 60)) |v| {
            evs[i].t = std.math.clamp(v, 0, 1);
            changed = true;
        }
        c.igSameLineEx(0, 4);
        if (textField(key ++ "_event_name:{d}", .{i}, "##name", ev.name, 110)) |text| {
            evs[i].name = text;
            changed = true;
        }
        c.igSameLineEx(0, 4);
        if (smallButton(key ++ "_event_del:{d}", .{i}, "x")) remove = i;
    }
    if (button(key ++ "_event_add", "Add event")) {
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
        act(e.setClip(id, next));
    }
}

fn numberParams(g: *const Graph, a: Allocator) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (g.params) |p| {
        if (p.kind == .float or p.kind == .int) out.append(a, p.name) catch {};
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

fn valueOf(g: *const Graph, run: ?Run, name: []const u8) f32 {
    if (run) |r| if (r.param(name)) |v| return v;
    for (g.params) |p| if (std.mem.eql(u8, p.name, name)) return overrideOf(name) orelse p.default;
    return 0;
}

fn blend1d(doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, id: u32, b: graph.Blend1D) void {
    c.igPushIDInt(@intCast(id));
    defer c.igPopID();
    const a = ui.scratch.?.allocator();
    const names = numberParams(g, a);
    if (combo("blend_param", .{}, "Parameter", b.param, names, 140)) |i| act(e.setBlendParams(id, names[i], ""));
    const value = valueOf(g, run, b.param);

    var lo: f32 = std.math.inf(f32);
    var hi: f32 = -std.math.inf(f32);
    for (b.entries) |en| {
        lo = @min(lo, en.at);
        hi = @max(hi, en.at);
    }
    if (b.entries.len == 0) {
        lo = 0;
        hi = 1;
    }
    if (hi - lo < 1e-6) hi = lo + 1;
    var weights: [64]f32 = @splat(0);
    const count = @min(b.entries.len, 64);
    if (count > 0) {
        var below: ?usize = null;
        var above: ?usize = null;
        for (b.entries[0..count], 0..) |en, i| {
            if (en.at <= value and (below == null or en.at > b.entries[below.?].at)) below = i;
            if (en.at >= value and (above == null or en.at < b.entries[above.?].at)) above = i;
        }
        if (below == null) {
            weights[above.?] = 1;
        } else if (above == null or above.? == below.?) {
            weights[below.?] = 1;
        } else {
            const span = b.entries[above.?].at - b.entries[below.?].at;
            const u: f32 = if (span > 0) (value - b.entries[below.?].at) / span else 0;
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
    mark("blend_strip", .{});
    const range = hi - lo;
    if (c.igIsItemActive()) drive(doc, run, ent, b.param, lo + range * std.math.clamp((c.igGetMousePos().x - p.x - 8) / (w - 16), 0, 1));
    c.ImDrawList_AddRectFilledEx(dl, p, ig.v2(p.x + w, p.y + 34), ig.col32(30, 32, 40, 255), 3, 0);
    c.ImDrawList_AddLine(dl, ig.v2(p.x + 8, p.y + 22), ig.v2(p.x + w - 8, p.y + 22), ig.col32(120, 120, 130, 255));
    for (b.entries[0..count], 0..) |en, i| {
        const x = p.x + 8 + (w - 16) * (en.at - lo) / range;
        c.ImDrawList_AddCircleFilled(dl, ig.v2(x, p.y + 22), 4 + 4 * weights[i], mixColor(.{ 0.6, 0.6, 0.65 }, .{ 1, 0.82, 0.35 }, weights[i]), 0);
    }
    const vx = p.x + 8 + (w - 16) * std.math.clamp((value - lo) / range, 0, 1);
    c.ImDrawList_AddLineEx(dl, ig.v2(vx, p.y + 3), ig.v2(vx, p.y + 31), c.igColorConvertFloat4ToU32(accent), 2);
    ig.textColoredf(dim, "{s} = {d:.3}. Drag in the strip to preview a value.", .{ b.param, value });

    for (b.entries[0..count], 0..) |en, i| {
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        if (sampleClip(g, en.node)) |cl| {
            if (textField("sample_clip:{d}", .{i}, "##clip", cl.clip, 120)) |name| {
                var next = cl;
                next.clip = name;
                act(e.setClip(en.node, next));
            }
        } else {
            var mb: [96]u8 = undefined;
            ig.textf("{s}", .{if (anim_edit.find(g, en.node)) |ni| motionLabel(g.nodes[ni], &mb) else "missing"});
        }
        c.igSameLineEx(0, 4);
        if (floatField("sample_at:{d}", .{i}, "##at", en.at, 64)) |v| act(e.moveSample(id, i, v, 0));
        c.igSameLineEx(0, 4);
        ig.textColoredf(if (weights[i] > 0) accent else dim, "{d:.2}", .{weights[i]});
        c.igSameLineEx(0, 6);
        if (smallButton("sample_del:{d}", .{i}, "x")) act(e.removeSample(id, i));
    }
    if (button("add_sample", "Add sample")) {
        if (e.addSample(id, "", if (b.entries.len == 0) 0 else hi + 1, 0)) |_| {} else |err| act(@as(anim_edit.Error!void, err));
    }
    if (rig.clips.len > 0) clipPicker(e, g, rig, b.entries.len, id);
}

fn clipPicker(e: Edit, g: *const Graph, rig: Rig, count: usize, id: u32) void {
    _ = g;
    c.igSameLine();
    const names = clipNames(rig, ui.scratch.?.allocator());
    if (combo("add_sample_clip", .{}, "##addclip", "add a clip of the model", names, 170)) |i| {
        if (e.addSample(id, names[i], @floatFromInt(count), 0)) |_| {} else |err| act(@as(anim_edit.Error!void, err));
    }
}

fn blend2d(doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, id: u32, b: graph.Blend2D) void {
    c.igPushIDInt(@intCast(id));
    defer c.igPopID();
    const a = ui.scratch.?.allocator();
    const names = numberParams(g, a);
    if (combo("blend_x", .{}, "X", b.x, names, 140)) |i| act(e.setBlendParams(id, names[i], b.y));
    if (combo("blend_y", .{}, "Y", b.y, names, 140)) |i| act(e.setBlendParams(id, b.x, names[i]));
    const count = @min(b.entries.len, 64);
    var pts: [64]graph.Point = undefined;
    var raw: [64][2]f32 = undefined;
    var lo: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (b.entries[0..count], 0..) |en, i| {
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
    graph.triangulate(a, raw[0..count], &tris) catch {};
    const value: [2]f32 = .{ valueOf(g, run, b.x), valueOf(g, run, b.y) };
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
    mark("blend_pad", .{});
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
        drive(doc, run, ent, b.x, v[0]);
        drive(doc, run, ent, b.y, v[1]);
    }
    c.ImDrawList_AddRectFilledEx(dl, p, ig.v2(p.x + side, p.y + side), ig.col32(30, 32, 40, 255), 3, 0);
    for (tris.items) |t| c.ImDrawList_AddTriangle(dl, map.screen(pts[t[0]].x, pts[t[0]].y), map.screen(pts[t[1]].x, pts[t[1]].y), map.screen(pts[t[2]].x, pts[t[2]].y), ig.col32(110, 120, 150, 255));
    const end = c.igGetCursorScreenPos();
    for (0..count) |i| {
        const s = map.screen(pts[i].x, pts[i].y);
        c.igSetCursorScreenPos(ig.v2(s.x - 7, s.y - 7));
        c.igPushIDInt(@intCast(i));
        _ = c.igInvisibleButton("pt", ig.v2(14, 14), 0);
        mark("blend_point:{d}", .{i});
        if (c.igIsItemActive() and c.igIsMouseDragging(0, -1)) {
            ui.sample_drag = .{ .index = i, .at = map.toValue(c.igGetMousePos()) };
        } else if (ui.sample_drag != null and ui.sample_drag.?.index == i) {
            const at = ui.sample_drag.?.at;
            ui.sample_drag = null;
            act(e.moveSample(id, i, at[0], at[1]));
        }
        if (c.igIsItemHovered(0)) {
            var tb: [160]u8 = undefined;
            const cl = sampleClip(g, b.entries[i].node);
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
    ig.textColoredf(dim, "{s} = {d:.2}, {s} = {d:.2}. {d} triangles. Drag a sample to move it, drag elsewhere to preview a point.", .{ b.x, value[0], b.y, value[1], tris.items.len });

    for (b.entries[0..count], 0..) |en, i| {
        c.igPushIDInt(@intCast(100 + i));
        defer c.igPopID();
        if (sampleClip(g, en.node)) |cl| {
            if (textField("sample_clip:{d}", .{i}, "##clip", cl.clip, 100)) |name| {
                var next = cl;
                next.clip = name;
                act(e.setClip(en.node, next));
            }
        } else {
            var mb: [96]u8 = undefined;
            ig.textf("{s}", .{if (anim_edit.find(g, en.node)) |ni| motionLabel(g.nodes[ni], &mb) else "missing"});
        }
        c.igSameLineEx(0, 4);
        if (floatField("sample_x:{d}", .{i}, "##x", en.x, 56)) |v| act(e.moveSample(id, i, v, en.y));
        c.igSameLineEx(0, 4);
        if (floatField("sample_y:{d}", .{i}, "##y", en.y, 56)) |v| act(e.moveSample(id, i, en.x, v));
        c.igSameLineEx(0, 4);
        ig.textColoredf(if (weights[i] > 0) accent else dim, "{d:.2}", .{weights[i]});
        c.igSameLineEx(0, 6);
        if (smallButton("sample_del:{d}", .{i}, "x")) act(e.removeSample(id, i));
    }
    if (button("add_sample", "Add sample")) {
        if (e.addSample(id, "", 0, 0)) |_| {} else |err| act(@as(anim_edit.Error!void, err));
    }
    if (rig.clips.len > 0) clipPicker(e, g, rig, 0, id);
}

fn stateLabel(g: *const Graph, id: u32) []const u8 {
    const i = anim_edit.find(g, id) orelse return "missing";
    return switch (g.nodes[i].kind) {
        .state => |s| s.name,
        else => "not a state",
    };
}

fn transitionSettings(e: Edit, g: *const Graph, machine: u32, index: usize) void {
    const mc = machineOf(g, machine) orelse return;
    if (index >= mc.transitions.len) return;
    const t = mc.transitions[index];
    c.igPushIDInt(@intCast(index));
    defer c.igPopID();
    c.igSeparatorText("Transition");
    ig.textf("{s}  to  {s}", .{ if (t.any) "any state" else stateLabel(g, t.from), stateLabel(g, t.to) });
    var next = t;
    var changed = false;
    if (floatField("trans_duration", .{}, "Crossfade (s)", t.duration, 80)) |v| {
        next.duration = @max(v, 0);
        changed = true;
    }
    var has_exit = t.exit_time >= 0;
    if (c.igCheckbox("Wait for exit time", &has_exit)) {
        next.exit_time = if (has_exit) 1 else -1;
        changed = true;
    }
    mark("trans_has_exit", .{});
    if (t.exit_time >= 0) {
        if (floatField("trans_exit", .{}, "Exit time (0 to 1 of the state)", t.exit_time, 80)) |v| {
            next.exit_time = @max(v, 0);
            changed = true;
        }
    }
    if (floatField("trans_priority", .{}, "Priority", @floatFromInt(t.priority), 80)) |v| {
        next.priority = @intFromFloat(std.math.clamp(@round(v), -1000, 1000));
        changed = true;
    }
    if (enumCombo("trans_ease", .{}, "Ease", graph.Ease, t.ease, 100)) |ez| {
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
        if (combo("cond_param:{d}", .{i}, "##param", cd.param, names, 100)) |pi| {
            conds[i].param = names[pi];
            if (g.params[pi].kind != paramKind(g, cd.param)) conds[i].op = kindDefault(g.params[pi].kind);
            changed = true;
        }
        c.igSameLineEx(0, 4);
        if (enumCombo("cond_op:{d}", .{i}, "##op", graph.CondOp, cd.op, 84)) |op| {
            conds[i].op = op;
            changed = true;
        }
        switch (cd.op) {
            .is_true, .is_false, .fired => {},
            else => {
                c.igSameLineEx(0, 4);
                if (floatField("cond_value:{d}", .{i}, "##value", cd.value, 60)) |v| {
                    conds[i].value = v;
                    changed = true;
                }
            },
        }
        c.igSameLineEx(0, 4);
        if (smallButton("cond_del:{d}", .{i}, "x")) remove = i;
    }
    if (button("add_cond", "Add condition")) {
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
        act(e.setTransition(machine, index, next));
    }
}

fn paramKind(g: *const Graph, name: []const u8) ?graph.ParamKind {
    for (g.params) |p| if (std.mem.eql(u8, p.name, name)) return p.kind;
    return null;
}

fn layerSettings(doc: *Doc, e: Edit, g: *const Graph, run: ?Run, rig: Rig, ent: ?ecs.Entity, id: u32) void {
    const li = anim_edit.find(g, id) orelse return;
    if (g.nodes[li].kind != .layer) return;
    const l = g.nodes[li].kind.layer;
    c.igPushIDInt(@intCast(id));
    defer c.igPopID();
    c.igSeparatorText("Layer");
    const base = if (anim_edit.find(g, g.output)) |oi| g.nodes[oi].kind == .output and g.nodes[oi].kind.output.layers.len > 0 and g.nodes[oi].kind.output.layers[0] == id else false;
    if (base) ig.textColoredf(dim, "The base layer: its weight and mask are not used.", .{});
    var next = l;
    var changed = false;
    if (floatField("layer_weight", .{}, "Weight", l.weight, 80)) |v| {
        next.weight = std.math.clamp(v, 0, 1);
        changed = true;
    }
    const a = ui.scratch.?.allocator();
    var pnames: std.ArrayList([]const u8) = .empty;
    pnames.append(a, "") catch {};
    for (numberParams(g, a)) |nm| pnames.append(a, nm) catch {};
    if (combo("layer_param", .{}, "Weight parameter", l.weight_param, pnames.items, 140)) |i| {
        next.weight_param = pnames.items[i];
        changed = true;
    }
    var mnames: std.ArrayList([]const u8) = .empty;
    mnames.append(a, "") catch {};
    for (g.masks) |mk| mnames.append(a, mk.name) catch {};
    if (combo("layer_mask", .{}, "Bone mask", l.mask, mnames.items, 140)) |i| {
        next.mask = mnames.items[i];
        changed = true;
    }
    var additive = l.additive;
    if (c.igCheckbox("Additive", &additive)) {
        next.additive = additive;
        changed = true;
    }
    mark("layer_additive", .{});
    if (changed) act(e.setLayer(id, next));
    motionSettings(doc, e, g, run, rig, ent, id, l.input);
}

fn maskSettings(e: Edit, g: *const Graph, rig: Rig, index: usize) void {
    if (index >= g.masks.len) return;
    const mk = g.masks[index];
    c.igPushIDInt(@intCast(index));
    defer c.igPopID();
    c.igSeparatorText("Bone mask");
    if (textField("mask_name", .{}, "Name", mk.name, 160)) |name| act(e.renameMask(index, name));
    var with_children = mk.children;
    if (c.igCheckbox("With the joints below them", &with_children)) act(e.setMaskChildren(index, with_children));
    mark("mask_children", .{});
    for (mk.joints, 0..) |j, i| {
        var known = rig.joints.len == 0;
        for (rig.joints) |rj| known = known or std.mem.eql(u8, rj, j);
        if (known and rig.joints.len > 0) continue;
        c.igPushIDInt(@intCast(1000 + i));
        defer c.igPopID();
        if (rig.joints.len > 0) ig.textColoredf(red, "{s}: not a joint of the model", .{j}) else ig.textf("{s}", .{j});
        c.igSameLineEx(0, 6);
        if (smallButton("mask_joint_del:{d}", .{i}, "x")) act(e.setMaskJoint(index, j, false));
    }
    if (rig.joints.len == 0) {
        ig.textColoredf(dim, "No model to list joints of: type a joint name.", .{});
        if (textField("mask_joint_new", .{}, "Add joint", "", 160)) |name| {
            if (name.len > 0) act(e.setMaskJoint(index, name, true));
        }
        return;
    }
    ig.textColoredf(dim, "Joints of {s}", .{rig.from});
    for (rig.joints, 0..) |j, i| {
        var on = false;
        for (mk.joints) |x| on = on or std.mem.eql(u8, x, j);
        var lb: [128]u8 = undefined;
        if (c.igCheckbox(ig.labelf(&lb, "{s}##j{d}", .{ j, i }).ptr, &on)) act(e.setMaskJoint(index, j, on));
        mark("mask_joint:{s}", .{j});
    }
}
