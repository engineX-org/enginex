//! The Animation Graph panel: a live debugger for the selected entity that has an `AnimGraph`.
//!
//! While the game runs (Play) the panel reads and writes the live component. A running game may set
//! parameters every tick, so an edit lasts until the game sets it again; while the game is paused it stays.
//! In edit mode the scene is never touched: the panel runs a preview copy of the graph state. The time
//! slider replays the graph from the state the scene saved, with the parameter values set in the panel,
//! for that many seconds (`Preview.seek`), so a scrub always gives the same state for the same
//! parameters. The replay runs again only when one of its inputs changed. A pose is not drawn in the
//! Scene view: a 3D scene shows no animation in edit mode.
//!
//! This is a debugger, not a graph editor: it does not change the graph asset.
const app = @import("../app.zig");
const ecs = @import("../ecs/ecs.zig");
const graph = @import("../anim/graph.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const profile = @import("../profile.zig");
const std = @import("std");
const c = ig.c;

const Editor = @import("Editor.zig");
const Entity = ecs.Entity;
const AnimGraph = graph.AnimGraph;
const Compiled = graph.Compiled;
const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const accent = ig.v4(1.0, 0.82, 0.35, 1.0);
pub const tick_seconds: f32 = @floatCast(app.tick_seconds);
pub const max_preview_seconds: f32 = 20;
const max_preview_ticks: u32 = @intFromFloat(max_preview_seconds / tick_seconds + 0.5);

pub const MachineRow = struct {
    name: []const u8,
    state: []const u8,
    /// Empty when the machine is not in a transition.
    next: []const u8,
    /// How far the transition is, 0 to 1.
    progress: f32,
};

pub const ClipRow = struct { name: []const u8, speed: f32, weight: f32, phase: f32 };

pub const ParamRow = struct { name: []const u8, kind: graph.ParamKind, value: f32 };

pub const HistoryRow = struct { tick: u32, machine: []const u8, from: []const u8, to: []const u8 };

const layer_names = [_][]const u8{ "root", "layer 1", "layer 2", "layer 3", "layer 4", "layer 5", "layer 6", "layer 7" };

pub const Snapshot = struct {
    path: [96]u8 = @splat(0),
    path_len: usize = 0,
    ticks: u32 = 0,
    machines: [graph.max_machines]MachineRow = undefined,
    machine_n: usize = 0,
    layers: [graph.max_layers]f32 = undefined,
    layer_n: usize = 0,
    clips: [graph.max_leaves]ClipRow = undefined,
    clip_n: usize = 0,
    params: [graph.max_params]ParamRow = undefined,
    param_n: usize = 0,
    history: [graph.history_len]HistoryRow = undefined,
    history_n: usize = 0,

    pub fn statePath(s: *const Snapshot) []const u8 {
        return s.path[0..s.path_len];
    }

    /// The weights of the clips added up: 1 for a graph that blends whole poses.
    pub fn weightSum(s: *const Snapshot) f32 {
        var sum: f32 = 0;
        for (s.clips[0..s.clip_n]) |cl| sum += cl.weight;
        return sum;
    }
};

fn machineName(cg: *const Compiled, mi: usize) []const u8 {
    for (cg.states) |st| {
        if (cg.nodes[st.motion].kind == .machine and cg.nodes[st.motion].ix == mi) return st.name;
    }
    for (cg.layers, 0..) |ly, i| {
        const r = cg.ranges[ly.node];
        if (mi >= r.mach0 and mi < r.mach1) return layer_names[@min(i, layer_names.len - 1)];
    }
    return "root";
}

pub fn read(g: *const AnimGraph, cg: *const Compiled) Snapshot {
    var s: Snapshot = .{};
    var w: std.Io.Writer = .fixed(&s.path);
    g.statePath(cg, &w) catch |err| log.debug("anim debug: state path cut: {s}", .{@errorName(err)});
    s.path_len = w.buffered().len;
    s.ticks = g.logic.ticks;
    for (0..cg.machines.len) |mi| {
        const ms = g.logic.machines[mi];
        const cur = cg.machineState(mi, ms.cur).name;
        const next = if (ms.next == graph.none) "" else cg.machineState(mi, ms.next).name;
        const progress: f32 = if (ms.next == graph.none) 0 else if (ms.duration > 0) std.math.clamp(ms.elapsed / ms.duration, 0, 1) else 1;
        s.machines[mi] = .{ .name = machineName(cg, mi), .state = cur, .next = next, .progress = progress };
    }
    s.machine_n = cg.machines.len;
    for (cg.layers, 0..) |_, i| s.layers[i] = g.view.layer[i];
    s.layer_n = cg.layers.len;
    for (cg.clips, 0..) |cl, i| s.clips[i] = .{ .name = cl.name, .speed = cl.speed, .weight = g.view.leaf[i], .phase = g.logic.phase[i] };
    s.clip_n = cg.clips.len;
    for (cg.params, 0..) |p, i| s.params[i] = .{ .name = p.name, .kind = p.kind, .value = g.logic.params[i] };
    s.param_n = cg.params.len;
    const n = @min(g.view.transitions, graph.history_len);
    for (0..n) |i| {
        const h = g.view.history[(g.view.transitions - 1 - i) % graph.history_len];
        s.history[i] = .{ .tick = h.tick, .machine = machineName(cg, h.machine), .from = cg.machineState(h.machine, h.from).name, .to = cg.machineState(h.machine, h.to).name };
    }
    s.history_n = n;
    return s;
}

/// An int parameter value from the f32 the panel keeps: NaN is 0 and the ends of the i32 range clamp.
pub fn toInt(v: f32) i32 {
    if (std.math.isNan(v)) return 0;
    return @intFromFloat(std.math.clamp(v, -2147483648.0, 2147483520.0));
}

/// Sets parameter `index` of `g`. A trigger is fired for a nonzero value and cleared for zero. An index
/// the graph does not have is ignored.
pub fn setParam(g: *AnimGraph, cg: *const Compiled, index: usize, value: f32) void {
    if (index >= cg.params.len) return;
    const p = cg.params[index];
    const h: graph.ParamHandle = .{ .index = @intCast(index), .kind = p.kind };
    switch (p.kind) {
        .float => g.setFloat(h, if (std.math.isNan(value)) 0 else value),
        .bool => g.setBool(h, value != 0),
        .int => g.setInt(h, toInt(value)),
        .trigger => if (value != 0) g.trigger(h) else g.resetTrigger(h),
    }
}

const EntityBits = @TypeOf(Entity.null_entity.toBits());

/// What a preview belongs to. When any of it changes the preview starts again.
pub const Key = struct {
    sid: u32,
    entity: EntityBits,
    /// `Doc.reloads`: the world was built again (Play, Stop, a reload).
    reloads: u32,
    tab: usize,
    compiled: *const Compiled,
};

const Seen = struct {
    time: f32,
    set: [graph.max_params]?f32,
    speed: f32,
    paused: bool,
    logic: graph.Logic,
    sig: [2]u64,
    binding: *const graph.Binding,
};

/// A preview of one entity's graph in edit mode: a copy of the saved state, stepped away from the
/// scene. The scene component is only read.
pub const Preview = struct {
    key: ?Key = null,
    sim: AnimGraph = .{},
    time: f32 = 0,
    /// Parameter values set in the panel, applied from the first preview tick on.
    set: [graph.max_params]?f32 = @splat(null),
    seen: ?Seen = null,
    seeks: u32 = 0,

    pub fn overridden(p: *const Preview) usize {
        var count: usize = 0;
        for (p.set) |v| {
            if (v != null) count += 1;
        }
        return count;
    }

    pub fn clearParams(p: *Preview) void {
        p.set = @splat(null);
    }

    /// The preview for `key` at the panel's time and parameters. Starts again when `key` is not the one
    /// the preview had, and replays only when its time, parameters, the saved state, or the binding changed.
    pub fn show(p: *Preview, key: Key, saved: *const AnimGraph, binding: *const graph.Binding) *const AnimGraph {
        if (p.key == null or !std.meta.eql(p.key.?, key)) p.* = .{ .key = key };
        p.time = if (std.math.isNan(p.time)) 0 else std.math.clamp(p.time, 0, max_preview_seconds);
        const now: Seen = .{ .time = p.time, .set = p.set, .speed = saved.speed, .paused = saved.paused, .logic = saved.logic, .sig = saved.sig, .binding = binding };
        if (p.seen == null or !std.meta.eql(p.seen.?, now)) {
            p.seek(saved, key.compiled, binding, p.time);
            p.seen = now;
        }
        return &p.sim;
    }

    /// Replays `seconds` of the graph from the state saved in `scene_state` (the scene's component, left
    /// as it is), tied to `cg` like the game ties it at Play, with the panel's parameters. `binding` gives
    /// the clip lengths. A step is one engine tick, at most `max_preview_seconds` of them.
    pub fn seek(p: *Preview, scene_state: *const AnimGraph, cg: *const Compiled, binding: *const graph.Binding, seconds: f32) void {
        p.sim = scene_state.*;
        p.sim.rt = .{};
        p.sim.view = .{};
        graph.bindTo(&p.sim, cg);
        p.time = seconds;
        p.seeks += 1;
        for (p.set[0..cg.params.len], 0..) |v, i| if (v) |x| setParam(&p.sim, cg, i, x);
        const ticks = ticksFor(seconds);
        if (ticks == 0) p.sim.step(cg, binding, 0);
        for (0..ticks) |_| p.sim.step(cg, binding, tick_seconds);
    }
};

fn ticksFor(seconds: f32) u32 {
    if (!(seconds > 0)) return 0;
    const t: u32 = @intFromFloat(@min(seconds, max_preview_seconds) / tick_seconds + 0.5);
    return @min(t, max_preview_ticks);
}

pub const Shown = struct {
    snap: Snapshot,
    live: bool,
    time: f32,
    overridden: usize,
    seeks: u32,
};

const render3d_graph = if (profile.has3d) @import("../render3d/anim_graph.zig") else struct {};
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Lookup = if (profile.has3d) render3d_graph.Lookup else enum { unavailable };

fn lookupOf(w: *ecs.World, e: Entity) Lookup {
    if (comptime !profile.has3d) return .unavailable;
    return render3d_graph.lookupEntity(w, e);
}

fn loadError(g: *const graph.AnimGraph) []const u8 {
    if (comptime !profile.has3d) return "";
    return render3d_graph.loadErrorOf(g);
}

fn missingPart(w: *ecs.World, e: Entity) ?[]const u8 {
    if (comptime !profile.has3d) return "Animation graphs need a 3D build of the engine";
    const comps = @import("../render3d/components.zig");
    if (w.get(comps.Mesh3D, e) == null) return "The entity has no Mesh3D: the graph needs a skinned model";
    if (w.get(comps.Animator3D, e) == null) return "The entity has no Animator3D: the game does not run its graph";
    return null;
}

fn problemText(l: Lookup) []const u8 {
    if (comptime !profile.has3d) return "Animation graphs need a 3D build of the engine";
    return switch (l) {
        .binding => "",
        .no_anim => "The scene has no animation system",
        .no_graph => "The selected entity has no AnimGraph",
        .no_mesh_renderer => "The entity has no Mesh3D: the graph needs a skinned model",
        .no_animator => "The entity has no Animator3D: the game does not run its graph",
        .model_not_ready => "The model is not loaded (yet)",
        .load_failed => "The graph or its model did not load",
        .not_skinned => "The model has no skeleton and skin to run the graph on",
    };
}

/// The Animation Graph panel's state between frames. The editor owns one (`Editor.anim_debug`).
pub const Panel = struct {
    preview: Preview = .{},
    last: ?Shown = null,
    draw_no: u32 = 0,
    problem_buf: [400]u8 = undefined,
    problem_len: usize = 0,

    /// The last drawn state of the panel; null when nothing was drawn since `forgetShown`.
    pub fn shown(p: *const Panel) ?*const Shown {
        return if (p.last) |*s| s else null;
    }

    pub fn forgetShown(p: *Panel) void {
        p.last = null;
    }

    pub fn drawNo(p: *const Panel) u32 {
        return p.draw_no;
    }

    /// Sets preview parameter `index` as the panel's widget does. Ignored for an index the graph does not have.
    pub fn setPreviewParam(p: *Panel, index: usize, value: f32) void {
        if (index < p.preview.set.len) p.preview.set[index] = value;
    }

    pub fn setPreviewTime(p: *Panel, seconds: f32) void {
        p.preview.time = seconds;
    }

    pub fn clearPreviewParams(p: *Panel) void {
        p.preview.clearParams();
    }

    pub fn problem(p: *const Panel) []const u8 {
        return p.problem_buf[0..p.problem_len];
    }

    fn setProblem(p: *Panel, comptime fmt: []const u8, args: anytype) void {
        p.problem_len = ig.labelf(&p.problem_buf, fmt, args).len;
    }

    pub fn draw(panel: *Panel, ed: *Editor) void {
        if (ed.bottom_dock != 0) c.igSetNextWindowDockID(ed.bottom_dock, c.ImGuiCond_FirstUseEver);
        if (!c.igBegin("Animation Graph", null, 0)) {
            c.igEnd();
            return;
        }
        defer c.igEnd();
        if (comptime !profile.has3d) return ig.textColoredf(dim, "Animation graphs need a 3D build of the engine", .{});
        const doc = &ed.doc;
        const sid = doc.selected orelse return ig.textColoredf(dim, "Nothing selected", .{});
        const ent = doc.entity(sid) orelse return ig.textColoredf(dim, "Entity #{d} is gone", .{sid});
        const w = doc.world();
        const g = w.get(AnimGraph, ent) orelse return ig.textColoredf(dim, "The selected entity has no AnimGraph", .{});
        if (g.asset.len == 0) return ig.textColoredf(dim, "Its AnimGraph names no asset", .{});
        const live = doc.mode != .edit;

        var shown_g: *const AnimGraph = g;
        const cg: *const Compiled = if (live) running: {
            if (panel.preview.key != null) panel.preview = .{};
            if (missingPart(w, ent)) |msg| return ig.textColoredf(dim, "{s}", .{msg});
            const compiled = g.rt.compiled orelse return ig.textColoredf(dim, "The graph is not loaded yet: let the game tick once", .{});
            if (!std.mem.eql(u8, compiled.path, g.asset)) return ig.textColoredf(dim, "The graph is not loaded yet: let the game tick once", .{});
            break :running compiled;
        } else stopped: {
            switch (lookupOf(w, ent)) {
                .binding => |b| {
                    const compiled = g.rt.compiled.?;
                    const key: Key = .{ .sid = sid, .entity = ent.toBits(), .reloads = doc.reloads, .tab = doc.active_tab, .compiled = compiled };
                    shown_g = panel.preview.show(key, g, b);
                    break :stopped compiled;
                },
                else => |l| {
                    panel.preview = .{};
                    if (l == .load_failed) {
                        const msg = loadError(g);
                        const shown_msg = if (msg.len > 0) msg else "see the Console";
                        panel.setProblem("{s}: {s}: {s}", .{ problemText(l), g.asset, shown_msg });
                    } else panel.setProblem("{s}", .{problemText(l)});
                    ig.textColoredf(dim, "{s}", .{panel.problem()});
                    return;
                },
            }
        };
        panel.problem_len = 0;
        const snap = read(shown_g, cg);
        panel.draw_no +%= 1;
        panel.last = .{ .snap = snap, .live = live, .time = panel.preview.time, .overridden = if (live) 0 else panel.preview.overridden(), .seeks = panel.preview.seeks };

        ig.textf("{s}", .{g.asset});
        ig.textColoredf(dim, "{s}   tick {d}", .{ if (live) "live" else "preview of the saved state", snap.ticks });
        if (!live) {
            _ = c.igSliderFloatEx("Time (s)", &panel.preview.time, 0, max_preview_seconds, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
        } else if (doc.mode == .playing) {
            ig.textColoredf(dim, "The game may set parameters every tick: an edit lasts until it does.", .{});
        } else {
            ig.textColoredf(dim, "Paused: an edit stays until you resume.", .{});
        }
        c.igSeparator();
        ig.textf("State: {s}", .{snap.statePath()});
        var in_transition = false;
        for (snap.machines[0..snap.machine_n]) |m| in_transition = in_transition or m.next.len > 0;
        for (snap.machines[0..snap.machine_n]) |m| {
            if (m.next.len == 0) {
                if (snap.machine_n < 2 and !in_transition) continue;
                ig.textf("{s}: {s}", .{ m.name, m.state });
            } else {
                ig.textf("{s}: {s} to {s}", .{ m.name, m.state, m.next });
                c.igProgressBar(m.progress, ig.v2(-1, 0), null);
            }
        }
        if (c.igCollapsingHeader("Parameters", c.ImGuiTreeNodeFlags_DefaultOpen)) {
            if (!live and panel.preview.overridden() > 0) {
                ig.textColoredf(accent, "{d} set in the preview", .{panel.preview.overridden()});
                c.igSameLineEx(0, 8);
                if (c.igButton("Reset parameters")) panel.preview.clearParams();
            }
            for (snap.params[0..snap.param_n], 0..) |p, i| {
                var nb: [96]u8 = undefined;
                c.igPushIDInt(@intCast(i));
                defer c.igPopID();
                const label = ig.labelf(&nb, "{s}", .{p.name});
                var v = p.value;
                var changed = false;
                switch (p.kind) {
                    .float => changed = c.igDragFloatEx(label.ptr, &v, 0.05, 0, 0, "%.3f", 0),
                    .bool => {
                        var on = v != 0;
                        changed = c.igCheckbox(label.ptr, &on);
                        v = if (on) 1 else 0;
                    },
                    .int => {
                        var iv: c_int = toInt(v);
                        changed = c.igInputIntEx(label.ptr, &iv, 1, 5, 0);
                        v = @floatFromInt(iv);
                    },
                    .trigger => {
                        ig.textf("{s}: {s}", .{ p.name, if (v != 0) "set" else "clear" });
                        c.igSameLineEx(0, 6);
                        if (c.igButton("Fire")) {
                            changed = true;
                            v = 1;
                        }
                    },
                }
                if (changed) {
                    if (live) setParam(g, cg, i, v) else panel.preview.set[i] = v;
                }
                if (!live and panel.preview.set[i] != null) {
                    c.igSameLineEx(0, 6);
                    if (c.igSmallButton("Reset")) panel.preview.set[i] = null;
                    c.igSameLineEx(0, 6);
                    ig.textColoredf(accent, "preview", .{});
                }
            }
        }
        if (c.igCollapsingHeader("Weights", c.ImGuiTreeNodeFlags_DefaultOpen)) {
            for (snap.layers[0..snap.layer_n], 0..) |lw, i| {
                var b: [48]u8 = undefined;
                c.igProgressBar(lw, ig.v2(-120, 0), null);
                c.igSameLineEx(0, 6);
                ig.textf("{s}", .{ig.labelf(&b, "layer {d}", .{i})});
            }
            c.igSeparator();
            for (snap.clips[0..snap.clip_n]) |cr| {
                var b: [96]u8 = undefined;
                c.igProgressBar(cr.weight, ig.v2(-170, 0), null);
                c.igSameLineEx(0, 6);
                ig.textf("{s}", .{ig.labelf(&b, "{s} x{d:.1} {d:.2}", .{ cr.name, cr.speed, cr.phase })});
            }
        }
        if (c.igCollapsingHeader("Transitions", c.ImGuiTreeNodeFlags_DefaultOpen)) {
            if (snap.history_n == 0) ig.textColoredf(dim, "none yet", .{});
            for (snap.history[0..snap.history_n]) |h| ig.textf("tick {d}: {s}: {s} to {s}", .{ h.tick, h.machine, h.from, h.to });
        }
    }
};
