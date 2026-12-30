//! The animation graph: a `.animgraph` data file compiled to a flat node array, the gameplay state of one
//! entity running it (`AnimGraph`), and the evaluation of that state into a pose.
//!
//!     const c = try an.loadGraph("anim/hero.animgraph");
//!     const speed = c.param("speed").?;                 // names resolve once, here
//!     world.get(AnimGraph, hero).?.setFloat(speed, 3.2); // every tick, no strings
//!     world.get(AnimGraph, hero).?.trigger(c.param("jump").?);
//!
//! The graph runs in the animation system of `render3d` on an entity that has an `AnimGraph`, an `Animator3D`
//! (it holds the palette slot, and is otherwise unused) and a `Mesh3D` with a skinned model.
//!
//! File format. A ZON data file read like a `.timeline` (`scene.Store(Graph)`). The editor saves it
//! with `graph_text.write`, one node per line; the graphs under `examples/` are in that layout.
//!
//!     .{
//!         .version = 1,
//!         .params = .{
//!             .{ .name = "speed" },
//!             .{ .name = "jump", .kind = .trigger },
//!         },
//!         .masks = .{ .{ .name = "upper", .joints = .{"Spine"} } },
//!         .nodes = .{
//!             .{ .id = 1, .pos = .{ 0, 0 }, .kind = .{ .clip = .{ .clip = "Idle-loop" } } },
//!             .{ .id = 2, .pos = .{ 0, 80 }, .kind = .{ .clip = .{ .clip = "Run-loop", .sync = "loco" } } },
//!             .{ .id = 3, .kind = .{ .blend1d = .{ .param = "speed", .entries = .{ .{ .node = 1, .at = 0 }, .{ .node = 2, .at = 4 } } } } },
//!             .{ .id = 4, .kind = .{ .state = .{ .name = "ground", .motion = 3 } } },
//!             .{ .id = 5, .kind = .{ .machine = .{ .entry = 4, .states = .{4}, .transitions = .{} } } },
//!             .{ .id = 6, .kind = .{ .layer = .{ .input = 5 } } },
//!             .{ .id = 7, .kind = .{ .output = .{ .layers = .{6} } } },
//!         },
//!         .output = 7,
//!     }
//!
//! Every node has a stable `id` (unique, never reused by an editor), a `pos` on the canvas, an optional
//! `comment` and `group`. Nodes refer to each other by id; the graph the runtime sees is the tree below
//! `output`, and a node may have one parent only. Nodes that `output` does not reach are ignored.
//! `next_id` is the lowest id an editor gives a new node, so the id of a deleted node is not used again;
//! a file written by hand leaves it out and the editor starts above the highest id in the file.
//!
//! Node kinds. `clip` plays a clip of the model by name, with `events` at normalised times and an
//! optional `sync` group. `blend1d` and `blend2d` mix their entries by parameters. `state` names a
//! motion (any node). `machine` is a state machine over `state` nodes; a state's motion may be another
//! machine, which makes them hierarchical. `layer` wraps a layer's pose with a weight, a bone mask and
//! additive mode, and `output` lists the layers, the first being the base. `pose_source` takes its pose
//! from code (see `PoseSource`), the slot motion matching fills.
//!
//! State machines. A transition has a `from` state, or `any` for the machine's own any state, which
//! applies only while the machine is active (its node has weight in the current evaluation) and never
//! to the state the machine is in. `conditions` all have to hold (AND); alternatives are separate
//! transitions. Transitions are tried in order of `priority`, highest first, then in file order, and
//! the first that holds starts. `exit_time` (normalised time in the state, 0 and up, negative for none)
//! has to be reached as well. While a machine crossfades, it starts no new transition. Entering a state
//! restarts everything below it: clip times, sub-machines at their entry state.
//!
//! Tick. `step` does, in order: initialise on the first tick; find the active machines; start
//! transitions in machine order from the output down (a machine before the machines below it); advance
//! the crossfades by `dt` (a transition that starts on a tick already has `dt / duration` of its weight,
//! one of zero duration is done); weights; sync groups; clip times and events. All of this is plain IEEE
//! float arithmetic in one fixed order, with no optimised float mode and no wall clock, so it is
//! the same on every CPU and for any number of workers.
//!
//! Blend spaces. `blend1d` entries are sorted by `at`; below the first or above the last the end clip
//! plays alone. `blend2d` triangulates its points once at load (Delaunay, ties by index order, the
//! triangles never overlap) and mixes the three clips of the triangle that holds the point by its
//! barycentric weights. A point outside the triangulation is moved to the nearest point of it. With
//! fewer than three non-collinear points the nearest entry plays alone.
//!
//! Layers. A layer's weight is `weight` times its parameter, 0 to 1. When it goes from zero to above
//! zero the layer restarts: clip times at 0 and machines at their entry state, so an action layer plays
//! from its start each time it is switched on.
//!
//! Sync groups. Clips with the same `sync` name share one normalised phase: the clip of the group
//! with the most weight (the first on a tie) leads, the others take its phase. A clip that becomes
//! active joins at the leader's current phase.
//!
//! Events. A clip's `events` fire on the tick its phase passes their `t` (0..1, `t = 0` fires on each
//! wrap of a loop, not on entry), once per pass, also across loop wraps, while the clip has weight.
//! The queue of `anim.Event`s gets one `graph_event` per event (`name` is the event, `tag` the clip node's id).
//!
//! Poses. `evaluate` computes the pose bottom-up from `PoseArena` scratch poses and writes the
//! palette. The pose arithmetic is presentation (optimised float mode); the logic above is not.
//!
//! Hashed. `hashInto` hashes `AnimGraph.logic`: the parameter values and which were written, the state
//! of every machine (current, next, transition, elapsed, duration), clip phases, time in each state, which
//! clips were active and the tick count. Not hashed: weights, history, poses and palettes (derived or
//! presentation), and the asset name.
const clip_mod = @import("clip.zig");
const data_files = @import("../data_files.zig");
const ecs = @import("../ecs/ecs.zig");
const kernel = @import("kernel.zig");
const pose_mod = @import("pose.zig");
const scene = @import("../scene/scene.zig");
const StateHash = @import("../det/statehash.zig").StateHash;
const std = @import("std");

const Allocator = std.mem.Allocator;
const Pose = pose_mod.Pose;
const Skeleton = pose_mod.Skeleton;

pub const max_params = 16;
pub const max_machines = 8;
pub const max_states = 32;
pub const max_leaves = 16;
pub const max_layers = 4;
pub const max_nodes = 128;
pub const max_depth = 10;
pub const history_len = 8;
pub const max_fired = 8;
pub const none: u8 = 255;

pub const ParamKind = enum { float, bool, int, trigger };

pub const Param = struct {
    name: []const u8,
    kind: ParamKind = .float,
    default: f32 = 0,
};

pub const ClipEvent = struct {
    /// Normalised time in the clip, 0 to 1.
    t: f32,
    name: []const u8,
};

pub const ClipNode = struct {
    clip: []const u8,
    speed: f32 = 1,
    loop: bool = true,
    sync: []const u8 = "",
    events: []const ClipEvent = &.{},
};

pub const Entry1 = struct { node: u32, at: f32 };
pub const Blend1D = struct { param: []const u8, entries: []const Entry1 };

pub const Entry2 = struct { node: u32, x: f32, y: f32 };
pub const Blend2D = struct { x: []const u8, y: []const u8, entries: []const Entry2 };

pub const StateNode = struct {
    name: []const u8 = "",
    motion: u32,
};

pub const CondOp = enum { gt, ge, lt, le, eq, ne, is_true, is_false, fired };

/// `fired` is for triggers and consumes the trigger when the transition starts.
pub const Cond = struct {
    param: []const u8,
    op: CondOp,
    value: f32 = 0,
};

pub const Ease = enum { linear, smooth };

pub const Transition = struct {
    /// The state it leaves, ignored when `any` is set.
    from: u32 = 0,
    any: bool = false,
    to: u32,
    /// Seconds of crossfade.
    duration: f32 = 0.2,
    /// Normalised time in the state that has to be reached; negative for none.
    exit_time: f32 = -1,
    priority: i32 = 0,
    ease: Ease = .linear,
    conditions: []const Cond = &.{},
};

pub const MachineNode = struct {
    entry: u32,
    states: []const u32,
    transitions: []const Transition = &.{},
};

pub const LayerNode = struct {
    input: u32,
    weight: f32 = 1,
    /// A float parameter that scales `weight`; empty for none.
    weight_param: []const u8 = "",
    /// A mask of the file's `masks`; empty for every joint. The base layer ignores weight and mask.
    mask: []const u8 = "",
    /// Adds the difference between the layer and the rest pose to the layers below.
    additive: bool = false,
};

pub const OutputNode = struct { layers: []const u32 };

/// A pose made by code. The game registers `source` with `Anim.addPoseSource`.
pub const PoseSourceNode = struct {
    source: []const u8,
    arg: f32 = 0,
};

pub const Kind = union(enum) {
    clip: ClipNode,
    blend1d: Blend1D,
    blend2d: Blend2D,
    state: StateNode,
    machine: MachineNode,
    layer: LayerNode,
    output: OutputNode,
    pose_source: PoseSourceNode,
};

pub const Node = struct {
    id: u32,
    kind: Kind,
    pos: [2]f32 = .{ 0, 0 },
    comment: []const u8 = "",
    group: []const u8 = "",
};

/// The named joints, and with `children` everything below them.
pub const Mask = struct {
    name: []const u8,
    joints: []const []const u8,
    children: bool = true,
};

pub const Graph = struct {
    params: []const Param = &.{},
    masks: []const Mask = &.{},
    nodes: []const Node = &.{},
    output: u32 = 0,
    next_id: u32 = 0,
};

/// The interface a node of kind `pose_source` calls: write the local pose of the skeleton into `out`
/// (it starts at the rest pose). `dt` is the tick, `arg` the node's argument. Runs on worker threads,
/// once per entity per tick, and must not allocate.
pub const PoseSource = struct {
    ctx: ?*anyopaque = null,
    evalFn: *const fn (ctx: ?*anyopaque, sk: *const Skeleton, out: Pose, arg: f32, dt: f32) void,
};

pub const NamedSource = struct { name: []const u8, source: PoseSource };

pub const ParamHandle = struct {
    index: u8,
    kind: ParamKind,
};

pub const NodeKind = enum(u8) { clip, blend1d, blend2d, state, machine, layer, output, pose_source };

const CNode = struct {
    kind: NodeKind,
    id: u32,
    ix: u16,
};

const Range = struct { leaf0: u8 = 0, leaf1: u8 = 0, state0: u8 = 0, state1: u8 = 0, mach0: u8 = 0, mach1: u8 = 0 };

pub const CClip = struct {
    node: u16,
    name: []const u8,
    speed: f32,
    loop: bool,
    sync: u8,
    events: []const ClipEvent,
};

const CEntry = struct { node: u16, x: f32, y: f32 };
const CBlend = struct { px: u8, py: u8, first: u16, n: u16, tri0: u16, tri1: u16 };
const CState = struct { node: u16, motion: u16, machine: u8, ordinal: u8, index: u8, name: []const u8 };
const CMachine = struct { node: u16, entry: u8, states: []const u16, trans: []const CTrans };
pub const CCond = struct { param: u8, op: CondOp, value: f32 };
pub const CTrans = struct {
    from: u8,
    to: u8,
    duration: f32,
    exit_time: f32,
    ease: Ease,
    conds: []const CCond,
    /// Index of the transition in the machine node of the file.
    src: u16,
};
const CLayer = struct { node: u16, input: u16, weight: f32, weight_param: u8, mask: u8, additive: bool };
const CSource = struct { node: u16, name: []const u8, arg: f32 };

pub const Compiled = struct {
    path: []const u8,
    params: []const Param,
    param_sig: u64,
    state_sig: u64,
    nodes: []const CNode,
    ranges: []const Range,
    clips: []const CClip,
    sync_names: []const []const u8,
    entries: []const CEntry,
    blends: []const CBlend,
    tris: []const [3]u8,
    states: []const CState,
    machines: []const CMachine,
    layers: []const CLayer,
    sources: []const CSource,
    masks: []const Mask,
    root: u16,

    pub fn param(c: *const Compiled, name: []const u8) ?ParamHandle {
        for (c.params, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return .{ .index = @intCast(i), .kind = p.kind };
        return null;
    }

    pub fn leafOfClip(c: *const Compiled, node_id: u32) ?u8 {
        for (c.clips, 0..) |cl, i| if (c.nodes[cl.node].id == node_id) return @intCast(i);
        return null;
    }

    pub fn stateOfNode(c: *const Compiled, node_id: u32) ?u8 {
        for (c.states) |s| if (c.nodes[s.node].id == node_id) return s.index;
        return null;
    }

    pub fn machineOfNode(c: *const Compiled, node_id: u32) ?u8 {
        for (c.machines, 0..) |mc, i| if (c.nodes[mc.node].id == node_id) return @intCast(i);
        return null;
    }

    /// The id in the file of state `index`.
    pub fn nodeOfState(c: *const Compiled, index: usize) u32 {
        return c.nodes[c.states[index].node].id;
    }

    pub fn leafCount(c: *const Compiled) usize {
        return c.clips.len;
    }

    pub fn stateName(c: *const Compiled, index: usize) []const u8 {
        return c.states[index].name;
    }

    pub fn machineOf(c: *const Compiled, state: usize) u8 {
        return c.states[state].machine;
    }

    pub fn machineState(c: *const Compiled, machine: usize, ordinal: usize) *const CState {
        return &c.states[c.nodes[c.machines[machine].states[ordinal]].ix];
    }
};

pub const CompileError = error{ InvalidGraph, OutOfMemory };

fn fail(diag: *scene.Diag, path: []const u8, comptime fmt: []const u8, args: anytype) CompileError {
    var buf: [600]u8 = undefined;
    const msg = std.mem.print(&buf, fmt, args) catch "";
    diag.reset();
    diag.print("{s}: error: {s}", .{ path, msg });
    return error.InvalidGraph;
}

const Builder = struct {
    arena: Allocator,
    g: *const Graph,
    path: []const u8,
    diag: *scene.Diag,
    nodes: std.ArrayList(CNode) = .empty,
    ranges: std.ArrayList(Range) = .empty,
    clips: std.ArrayList(CClip) = .empty,
    sync_names: std.ArrayList([]const u8) = .empty,
    entries: std.ArrayList(CEntry) = .empty,
    blends: std.ArrayList(CBlend) = .empty,
    tris: std.ArrayList([3]u8) = .empty,
    states: std.ArrayList(CState) = .empty,
    machines: std.ArrayList(CMachine) = .empty,
    layers: std.ArrayList(CLayer) = .empty,
    sources: std.ArrayList(CSource) = .empty,
    placed: []bool,
    visiting: []bool,

    fn find(b: *Builder, id: u32) ?usize {
        for (b.g.nodes, 0..) |n, i| if (n.id == id) return i;
        return null;
    }

    fn paramIx(b: *Builder, name: []const u8, node: u32) CompileError!u8 {
        for (b.g.params, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return @intCast(i);
        return fail(b.diag, b.path, "node {d}: no parameter called '{s}'", .{ node, name });
    }

    fn child(b: *Builder, from: u32, id: u32, depth: usize) CompileError!u16 {
        const ix = b.find(id) orelse return fail(b.diag, b.path, "node {d} refers to node {d}, which does not exist", .{ from, id });
        if (b.visiting[ix]) return fail(b.diag, b.path, "node {d} is its own ancestor", .{id});
        if (b.placed[ix]) return fail(b.diag, b.path, "node {d} has more than one parent", .{id});
        return b.build(ix, depth + 1);
    }

    fn build(b: *Builder, gi: usize, depth: usize) CompileError!u16 {
        const n = b.g.nodes[gi];
        if (depth > max_depth) return fail(b.diag, b.path, "node {d} is nested deeper than {d} levels", .{ n.id, max_depth });
        b.visiting[gi] = true;
        defer b.visiting[gi] = false;
        const before = Range{ .leaf0 = @intCast(b.clips.items.len), .state0 = @intCast(b.states.items.len), .mach0 = @intCast(b.machines.items.len) };
        const a = b.arena;
        var out: CNode = .{ .kind = undefined, .id = n.id, .ix = 0 };
        switch (n.kind) {
            .clip => |c| {
                var sync: u8 = none;
                if (c.sync.len > 0) {
                    for (b.sync_names.items, 0..) |s, i| if (std.mem.eql(u8, s, c.sync)) {
                        sync = @intCast(i);
                    };
                    if (sync == none) {
                        sync = @intCast(b.sync_names.items.len);
                        try b.sync_names.append(a, try a.dupe(u8, c.sync));
                    }
                }
                for (c.events, 0..) |ev, i| {
                    if (!(ev.t >= 0 and ev.t <= 1)) return fail(b.diag, b.path, "node {d}: event {d} is at {d}, outside 0 to 1", .{ n.id, i, ev.t });
                }
                if (b.clips.items.len >= max_leaves) return fail(b.diag, b.path, "more than {d} clip nodes", .{max_leaves});
                out.kind = .clip;
                out.ix = @intCast(b.clips.items.len);
                const evs = try a.alloc(ClipEvent, c.events.len);
                for (c.events, evs) |e, *o| o.* = .{ .t = e.t, .name = try a.dupe(u8, e.name) };
                std.mem.sort(ClipEvent, evs, {}, struct {
                    fn lt(_: void, x: ClipEvent, y: ClipEvent) bool {
                        return x.t < y.t;
                    }
                }.lt);
                try b.clips.append(a, .{ .node = @intCast(b.nodes.items.len), .name = try a.dupe(u8, c.clip), .speed = c.speed, .loop = c.loop, .sync = sync, .events = evs });
            },
            .blend1d => |bl| {
                if (bl.entries.len == 0) return fail(b.diag, b.path, "node {d}: a blend needs entries", .{n.id});
                const px = try b.paramIx(bl.param, n.id);
                const sorted = try a.dupe(Entry1, bl.entries);
                std.mem.sort(Entry1, sorted, {}, struct {
                    fn lt(_: void, x: Entry1, y: Entry1) bool {
                        return x.at < y.at;
                    }
                }.lt);
                const first = b.entries.items.len;
                for (sorted) |e| {
                    const cn = try b.child(n.id, e.node, depth);
                    try b.entries.append(a, .{ .node = cn, .x = e.at, .y = 0 });
                }
                out.kind = .blend1d;
                out.ix = @intCast(b.blends.items.len);
                try b.blends.append(a, .{ .px = px, .py = none, .first = @intCast(first), .n = @intCast(sorted.len), .tri0 = 0, .tri1 = 0 });
            },
            .blend2d => |bl| {
                if (bl.entries.len == 0) return fail(b.diag, b.path, "node {d}: a blend needs entries", .{n.id});
                if (bl.entries.len > 64) return fail(b.diag, b.path, "node {d}: a 2D blend has at most 64 entries", .{n.id});
                const px = try b.paramIx(bl.x, n.id);
                const py = try b.paramIx(bl.y, n.id);
                const first = b.entries.items.len;
                var pts: [64][2]f32 = undefined;
                for (bl.entries, 0..) |e, i| {
                    const cn = try b.child(n.id, e.node, depth);
                    try b.entries.append(a, .{ .node = cn, .x = e.x, .y = e.y });
                    pts[i] = .{ e.x, e.y };
                }
                const t0 = b.tris.items.len;
                try triangulate(a, pts[0..bl.entries.len], &b.tris);
                out.kind = .blend2d;
                out.ix = @intCast(b.blends.items.len);
                try b.blends.append(a, .{ .px = px, .py = py, .first = @intCast(first), .n = @intCast(bl.entries.len), .tri0 = @intCast(t0), .tri1 = @intCast(b.tris.items.len) });
            },
            .state => |s| {
                if (b.states.items.len >= max_states) return fail(b.diag, b.path, "more than {d} states", .{max_states});
                const motion = try b.child(n.id, s.motion, depth);
                out.kind = .state;
                out.ix = @intCast(b.states.items.len);
                try b.states.append(a, .{ .node = @intCast(b.nodes.items.len), .motion = motion, .machine = none, .ordinal = 0, .index = @intCast(b.states.items.len), .name = try a.dupe(u8, s.name) });
            },
            .machine => |m| {
                if (b.machines.items.len >= max_machines) return fail(b.diag, b.path, "more than {d} state machines", .{max_machines});
                if (m.states.len == 0) return fail(b.diag, b.path, "node {d}: a machine needs states", .{n.id});
                const my = b.machines.items.len;
                try b.machines.append(a, undefined);
                const sts = try a.alloc(u16, m.states.len);
                var entry: u8 = none;
                for (m.states, sts, 0..) |sid, *o, i| {
                    const si = b.find(sid) orelse return fail(b.diag, b.path, "node {d} lists node {d}, which does not exist", .{ n.id, sid });
                    if (b.g.nodes[si].kind != .state) return fail(b.diag, b.path, "node {d} lists node {d}, which is not a state", .{ n.id, sid });
                    o.* = try b.child(n.id, sid, depth);
                    b.states.items[b.nodes.items[o.*].ix].machine = @intCast(my);
                    b.states.items[b.nodes.items[o.*].ix].ordinal = @intCast(i);
                    if (sid == m.entry) entry = @intCast(i);
                }
                if (entry == none) return fail(b.diag, b.path, "node {d}: the entry state {d} is not one of its states", .{ n.id, m.entry });
                const trans = try b.transitions(n.id, m, sts);
                out.kind = .machine;
                out.ix = @intCast(my);
                b.machines.items[my] = .{ .node = @intCast(b.nodes.items.len), .entry = entry, .states = sts, .trans = trans };
            },
            .layer => |l| {
                if (b.layers.items.len >= max_layers) return fail(b.diag, b.path, "more than {d} layers", .{max_layers});
                const input = try b.child(n.id, l.input, depth);
                var wp: u8 = none;
                if (l.weight_param.len > 0) wp = try b.paramIx(l.weight_param, n.id);
                var mk: u8 = none;
                if (l.mask.len > 0) {
                    for (b.g.masks, 0..) |m, i| if (std.mem.eql(u8, m.name, l.mask)) {
                        mk = @intCast(i);
                    };
                    if (mk == none) return fail(b.diag, b.path, "node {d}: no mask called '{s}'", .{ n.id, l.mask });
                }
                out.kind = .layer;
                out.ix = @intCast(b.layers.items.len);
                try b.layers.append(a, .{ .node = @intCast(b.nodes.items.len), .input = input, .weight = l.weight, .weight_param = wp, .mask = mk, .additive = l.additive });
            },
            .output => |o| {
                if (o.layers.len == 0) return fail(b.diag, b.path, "node {d}: the output needs a layer", .{n.id});
                for (o.layers) |lid| {
                    const li = b.find(lid) orelse return fail(b.diag, b.path, "node {d} lists node {d}, which does not exist", .{ n.id, lid });
                    if (b.g.nodes[li].kind != .layer) return fail(b.diag, b.path, "node {d} lists node {d}, which is not a layer", .{ n.id, lid });
                    _ = try b.child(n.id, lid, depth);
                }
                out.kind = .output;
            },
            .pose_source => |s| {
                out.kind = .pose_source;
                out.ix = @intCast(b.sources.items.len);
                try b.sources.append(a, .{ .node = @intCast(b.nodes.items.len), .name = try a.dupe(u8, s.source), .arg = s.arg });
            },
        }
        b.placed[gi] = true;
        try b.nodes.append(a, out);
        var r = before;
        r.leaf1 = @intCast(b.clips.items.len);
        r.state1 = @intCast(b.states.items.len);
        r.mach1 = @intCast(b.machines.items.len);
        try b.ranges.append(a, r);
        return @intCast(b.nodes.items.len - 1);
    }

    fn transitions(b: *Builder, id: u32, m: MachineNode, sts: []const u16) CompileError![]const CTrans {
        const a = b.arena;
        const order = try a.alloc(usize, m.transitions.len);
        for (order, 0..) |*o, i| o.* = i;
        const Ctx = struct { t: []const Transition };
        std.mem.sort(usize, order, Ctx{ .t = m.transitions }, struct {
            fn lt(c: Ctx, x: usize, y: usize) bool {
                if (c.t[x].priority != c.t[y].priority) return c.t[x].priority > c.t[y].priority;
                return x < y;
            }
        }.lt);
        const out = try a.alloc(CTrans, m.transitions.len);
        for (order, out) |oi, *o| {
            const t = m.transitions[oi];
            var from: u8 = none;
            var to: u8 = none;
            for (m.states, 0..) |sid, i| {
                if (sid == t.from) from = @intCast(i);
                if (sid == t.to) to = @intCast(i);
            }
            if (to == none) return fail(b.diag, b.path, "node {d}: transition {d} goes to node {d}, which is not a state of the machine", .{ id, oi, t.to });
            if (!t.any and from == none) return fail(b.diag, b.path, "node {d}: transition {d} leaves node {d}, which is not a state of the machine", .{ id, oi, t.from });
            if (!t.any and from == to) return fail(b.diag, b.path, "node {d}: transition {d} goes from a state to itself", .{ id, oi });
            if (!(t.duration >= 0)) return fail(b.diag, b.path, "node {d}: transition {d} has a negative duration", .{ id, oi });
            const conds = try a.alloc(CCond, t.conditions.len);
            for (t.conditions, conds) |cd, *co| {
                const pi = try b.paramIx(cd.param, id);
                if (cd.op == .fired and b.g.params[pi].kind != .trigger) return fail(b.diag, b.path, "node {d}: 'fired' needs a trigger, '{s}' is not one", .{ id, cd.param });
                co.* = .{ .param = pi, .op = cd.op, .value = cd.value };
            }
            o.* = .{ .from = if (t.any) none else from, .to = to, .duration = t.duration, .exit_time = t.exit_time, .ease = t.ease, .conds = conds, .src = @intCast(oi) };
        }
        _ = sts;
        return out;
    }
};

fn mixHash(h: *std.hash.Wyhash, s: []const u8) void {
    h.update(s);
    h.update(&.{0});
}

/// Checks `g` (read from `path`) and copies it into `arena` as a flat array of nodes with the children of a
/// node ahead of it. The message of an error is in `diag`.
pub fn compile(arena: Allocator, path: []const u8, g: *const Graph, diag: *scene.Diag) CompileError!*const Compiled {
    for (g.nodes, 0..) |n, i| {
        for (g.nodes[0..i]) |o| if (o.id == n.id) return fail(diag, path, "two nodes have the id {d}", .{n.id});
    }
    if (g.nodes.len > max_nodes) return fail(diag, path, "more than {d} nodes", .{max_nodes});
    if (g.params.len > max_params) return fail(diag, path, "more than {d} parameters", .{max_params});
    for (g.params, 0..) |p, i| {
        for (g.params[0..i]) |o| if (std.mem.eql(u8, o.name, p.name)) return fail(diag, path, "two parameters are called '{s}'", .{p.name});
    }
    var b = Builder{ .arena = arena, .g = g, .path = path, .diag = diag, .placed = try arena.alloc(bool, g.nodes.len), .visiting = try arena.alloc(bool, g.nodes.len) };
    @memset(b.placed, false);
    @memset(b.visiting, false);
    const oi = b.find(g.output) orelse return fail(diag, path, "the output node {d} does not exist", .{g.output});
    if (g.nodes[oi].kind != .output) return fail(diag, path, "node {d} is not an output node", .{g.output});
    const root = try b.build(oi, 0);
    if (b.layers.items.len == 0) return fail(diag, path, "no layer", .{});

    var ph = std.hash.Wyhash.init(0);
    for (g.params) |p| {
        mixHash(&ph, p.name);
        ph.update(&.{@backingInt(p.kind)});
    }
    var sh = std.hash.Wyhash.init(1);
    for (b.nodes.items) |n| {
        sh.update(std.mem.asBytes(&n.id));
        sh.update(&.{@backingInt(n.kind)});
    }
    for (b.clips.items) |cl| mixHash(&sh, cl.name);

    const c = try arena.create(Compiled);
    c.* = .{
        .path = try arena.dupe(u8, path),
        .params = try copyParams(arena, g.params),
        .param_sig = ph.final(),
        .state_sig = sh.final(),
        .nodes = b.nodes.items,
        .ranges = b.ranges.items,
        .clips = b.clips.items,
        .sync_names = b.sync_names.items,
        .entries = b.entries.items,
        .blends = b.blends.items,
        .tris = b.tris.items,
        .states = b.states.items,
        .machines = b.machines.items,
        .layers = b.layers.items,
        .sources = b.sources.items,
        .masks = try copyMasks(arena, g.masks),
        .root = root,
    };
    return c;
}

fn copyParams(a: Allocator, ps: []const Param) Allocator.Error![]const Param {
    const out = try a.alloc(Param, ps.len);
    for (ps, out) |p, *o| o.* = .{ .name = try a.dupe(u8, p.name), .kind = p.kind, .default = p.default };
    return out;
}

fn copyMasks(a: Allocator, ms: []const Mask) Allocator.Error![]const Mask {
    const out = try a.alloc(Mask, ms.len);
    for (ms, out) |m, *o| {
        const js = try a.alloc([]const u8, m.joints.len);
        for (m.joints, js) |j, *jo| jo.* = try a.dupe(u8, j);
        o.* = .{ .name = try a.dupe(u8, m.name), .joints = js, .children = m.children };
    }
    return out;
}

fn cross2(a: [2]f64, b: [2]f64, c: [2]f64) f64 {
    return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
}

fn inCircle(a: [2]f64, b: [2]f64, c: [2]f64, d: [2]f64) f64 {
    const ax = a[0] - d[0];
    const ay = a[1] - d[1];
    const bx = b[0] - d[0];
    const by = b[1] - d[1];
    const cx = c[0] - d[0];
    const cy = c[1] - d[1];
    return (ax * ax + ay * ay) * (bx * cy - cx * by) - (bx * bx + by * by) * (ax * cy - cx * ay) + (cx * cx + cy * cy) * (ax * by - bx * ay);
}

fn separated(t1: [3][2]f64, t2: [3][2]f64) bool {
    for ([2]*const [3][2]f64{ &t1, &t2 }) |t| {
        for (0..3) |i| {
            const p = t[i];
            const q = t[(i + 1) % 3];
            const nx = q[1] - p[1];
            const ny = p[0] - q[0];
            var lo1: f64 = std.math.inf(f64);
            var hi1: f64 = -std.math.inf(f64);
            var lo2 = lo1;
            var hi2 = hi1;
            for (t1) |v| {
                const d = v[0] * nx + v[1] * ny;
                lo1 = @min(lo1, d);
                hi1 = @max(hi1, d);
            }
            for (t2) |v| {
                const d = v[0] * nx + v[1] * ny;
                lo2 = @min(lo2, d);
                hi2 = @max(hi2, d);
            }
            const eps = 1e-9;
            if (hi1 <= lo2 + eps or hi2 <= lo1 + eps) return true;
        }
    }
    return false;
}

/// Appends the triangles a `blend2d` makes of `pts` (at most 64) to `out`, as indices into `pts`.
pub fn triangulate(a: Allocator, pts: []const [2]f32, out: *std.ArrayList([3]u8)) Allocator.Error!void {
    const n = pts.len;
    const start = out.items.len;
    var p: [64][2]f64 = undefined;
    for (pts, 0..) |q, i| p[i] = .{ q[0], q[1] };
    for (0..n) |i| for (i + 1..n) |j| for (j + 1..n) |k| {
        const area = cross2(p[i], p[j], p[k]);
        if (@abs(area) < 1e-9) continue;
        var empty = true;
        for (0..n) |m| {
            if (m == i or m == j or m == k) continue;
            const d = inCircle(p[i], p[j], p[k], p[m]) * (if (area > 0) @as(f64, 1) else -1);
            if (d > 1e-9) {
                empty = false;
                break;
            }
        }
        if (!empty) continue;
        const cand = [3][2]f64{ p[i], p[j], p[k] };
        var clash = false;
        for (out.items[start..]) |t| {
            if (!separated(cand, .{ p[t[0]], p[t[1]], p[t[2]] })) {
                clash = true;
                break;
            }
        }
        if (!clash) try out.append(a, .{ @intCast(i), @intCast(j), @intCast(k) });
    };
}

fn nearestInTriangle(p: [2]f32, a: [2]f32, b: [2]f32, c: [2]f32) struct { w: [3]f32, d2: f32 } {
    const ab = [2]f32{ b[0] - a[0], b[1] - a[1] };
    const ac = [2]f32{ c[0] - a[0], c[1] - a[1] };
    const ap = [2]f32{ p[0] - a[0], p[1] - a[1] };
    const d1 = ab[0] * ap[0] + ab[1] * ap[1];
    const d2 = ac[0] * ap[0] + ac[1] * ap[1];
    var w: [3]f32 = undefined;
    if (d1 <= 0 and d2 <= 0) {
        w = .{ 1, 0, 0 };
    } else {
        const bp = [2]f32{ p[0] - b[0], p[1] - b[1] };
        const d3 = ab[0] * bp[0] + ab[1] * bp[1];
        const d4 = ac[0] * bp[0] + ac[1] * bp[1];
        if (d3 >= 0 and d4 <= d3) {
            w = .{ 0, 1, 0 };
        } else {
            const vc = d1 * d4 - d3 * d2;
            if (vc <= 0 and d1 >= 0 and d3 <= 0) {
                const v = d1 / (d1 - d3);
                w = .{ 1 - v, v, 0 };
            } else {
                const cp = [2]f32{ p[0] - c[0], p[1] - c[1] };
                const d5 = ab[0] * cp[0] + ab[1] * cp[1];
                const d6 = ac[0] * cp[0] + ac[1] * cp[1];
                if (d6 >= 0 and d5 <= d6) {
                    w = .{ 0, 0, 1 };
                } else {
                    const vb = d5 * d2 - d1 * d6;
                    if (vb <= 0 and d2 >= 0 and d6 <= 0) {
                        const v = d2 / (d2 - d6);
                        w = .{ 1 - v, 0, v };
                    } else {
                        const va = d3 * d6 - d5 * d4;
                        if (va <= 0 and (d4 - d3) >= 0 and (d5 - d6) >= 0) {
                            const v = (d4 - d3) / ((d4 - d3) + (d5 - d6));
                            w = .{ 0, 1 - v, v };
                        } else {
                            const den = 1 / (va + vb + vc);
                            const v = vb * den;
                            const u = vc * den;
                            w = .{ 1 - v - u, v, u };
                        }
                    }
                }
            }
        }
    }
    const qx = a[0] * w[0] + b[0] * w[1] + c[0] * w[2] - p[0];
    const qy = a[1] * w[0] + b[1] * w[1] + c[1] * w[2] - p[1];
    return .{ .w = w, .d2 = qx * qx + qy * qy };
}

pub const Rig = struct {
    skeleton: *const Skeleton,
    clips: []const RigClip,
    /// The name of each joint, in skeleton order.
    joint_names: []const []const u8,
};

pub const ClipDuration = struct { name: []const u8, duration: f32 };

pub const RigClip = struct { name: []const u8, duration: f32, baked: *const clip_mod.Clip };

pub const JointMask = pose_mod.JointMask;

const ClipBind = struct { duration: f32 = 0, baked: ?*const clip_mod.Clip = null };

/// A graph resolved against one model: the clip of each clip node, the joint masks, the pose sources.
/// Made once per graph and model; shared by every entity that uses them.
pub const Binding = struct {
    clips: []ClipBind,
    masks: []JointMask,
    sources: []?PoseSource,
    /// The first clip or joint name that the model does not have, empty when all resolved.
    missing: []const u8 = "",

    pub fn create(gpa: Allocator, c: *const Compiled, rig: Rig, sources: []const NamedSource) Allocator.Error!*Binding {
        const b = try gpa.create(Binding);
        b.* = .{ .clips = try gpa.alloc(ClipBind, c.clips.len), .masks = try gpa.alloc(JointMask, c.masks.len), .sources = try gpa.alloc(?PoseSource, c.sources.len) };
        for (c.clips, b.clips) |cl, *o| {
            o.* = .{};
            for (rig.clips) |rc| if (std.mem.eql(u8, rc.name, cl.name)) {
                o.* = .{ .duration = rc.duration, .baked = rc.baked };
            };
            if (o.baked == null and b.missing.len == 0) b.missing = cl.name;
        }
        for (c.masks, b.masks) |m, *o| {
            o.* = .{};
            const sk = rig.skeleton;
            var inc: [pose_mod.max_joints]bool = @splat(false);
            for (m.joints) |jn| {
                var found = false;
                for (rig.joint_names, 0..) |name, j| if (std.mem.eql(u8, name, jn)) {
                    inc[j] = true;
                    found = true;
                };
                if (!found and b.missing.len == 0) b.missing = jn;
            }
            if (m.children) for (sk.order) |j| {
                const p = sk.parent[j];
                if (p >= 0 and inc[@intCast(p)]) inc[j] = true;
            };
            for (0..sk.joints) |j| if (inc[j]) {
                var lanes_arr: [4]bool = o.groups[j / 4];
                lanes_arr[j % 4] = true;
                o.groups[j / 4] = lanes_arr;
            };
        }
        for (c.sources, b.sources) |s, *o| {
            o.* = null;
            for (sources) |ns| if (std.mem.eql(u8, ns.name, s.name)) {
                o.* = ns.source;
            };
        }
        return b;
    }

    /// A binding with clip durations only, for stepping the logic of a graph without a model.
    pub fn fromDurations(gpa: Allocator, c: *const Compiled, durations: []const ClipDuration) Allocator.Error!*Binding {
        const b = try gpa.create(Binding);
        b.* = .{ .clips = try gpa.alloc(ClipBind, c.clips.len), .masks = try gpa.alloc(JointMask, c.masks.len), .sources = try gpa.alloc(?PoseSource, c.sources.len) };
        for (c.clips, b.clips) |cl, *o| {
            o.* = .{};
            for (durations) |d| if (std.mem.eql(u8, d.name, cl.name)) {
                o.duration = d.duration;
            };
        }
        @memset(b.masks, .{});
        @memset(b.sources, null);
        return b;
    }

    pub fn deinit(b: *Binding, gpa: Allocator) void {
        gpa.free(b.clips);
        gpa.free(b.masks);
        gpa.free(b.sources);
        gpa.destroy(b);
    }
};

pub const MachineState = struct {
    /// Ordinal of the current state among the machine's states.
    cur: u8 = 0,
    next: u8 = none,
    /// Index into the machine's transitions of the one running.
    trans: u8 = 0,
    elapsed: f32 = 0,
    duration: f32 = 0,
};

/// The gameplay state of a graph: everything that decides what plays, and all that `hashInto` hashes.
pub const Logic = struct {
    params: [max_params]f32 = @splat(0),
    /// Bit i is set when parameter i was written before the first tick; the others start at their default.
    written: u16 = 0,
    started: bool = false,
    ticks: u32 = 0,
    machines: [max_machines]MachineState = @splat(.{}),
    /// Phase of each clip node, 0 to 1.
    phase: [max_leaves]f32 = @splat(0),
    /// Bit i is set when clip node i had weight on the last tick.
    active: u16 = 0,
    /// Normalised time in each state since it was entered.
    state_time: [max_states]f32 = @splat(0),
    /// Bit i is set when layer i had weight on the last tick.
    layer_on: u8 = 0,
};

pub const HistoryEntry = struct {
    tick: u32 = 0,
    machine: u8 = 0,
    from: u8 = 0,
    to: u8 = 0,
    transition: u8 = 0,
};

/// What the last tick worked out, for the debugger and for tests; derived from `Logic`, not saved.
pub const View = struct {
    /// The weight of each clip node in the entity's pose, layer weights included.
    leaf: [max_leaves]f32 = @splat(0),
    /// The weight of each state, layer weights included.
    state: [max_states]f32 = @splat(0),
    layer: [max_layers]f32 = @splat(0),
    history: [history_len]HistoryEntry = @splat(.{}),
    /// The transitions started so far; `history[(n - 1) % history_len]` is the last.
    transitions: u32 = 0,
};

pub const Fired = struct {
    name: []const u8 = "",
    clip_node: u32 = 0,
};

const Runtime = struct {
    compiled: ?*const Compiled = null,
    binding: ?*const Binding = null,
    failed_ptr: usize = 0,
    failed_msg: []const u8 = "",
    bound: bool = false,
    fired: [max_fired]Fired = @splat(.{}),
    fired_n: u8 = 0,
};

/// The component. Saved in scenes: the asset, the speed, `logic` and the signatures that tie it to the
/// asset it ran with. Not saved: the compiled graph, the weights and the history.
pub const AnimGraph = struct {
    pub const scene_group = "Animation";
    pub const scene_name = "AnimGraph";
    pub const scene_skip = .{ "view", "rt" };
    pub const scene_hints = .{ .asset = .{ .asset = .data, .ext = data_files.animgraph }, .logic = .{ .hidden = true }, .sig = .{ .hidden = true } };

    /// Path of the `.animgraph` file, as the `source` of `anim.install` finds it.
    asset: []const u8 = "",
    /// 1 is real time.
    speed: f32 = 1,
    /// Clips and transitions do not advance while it is set. Parameters can still change.
    paused: bool = false,
    /// The running state: the parameter values, the state of each machine and the phase of each clip.
    /// Set parameters with `setFloat`, `setBool`, `setInt` and `trigger`.
    logic: Logic = .{},
    /// The signatures of the asset the saved `logic` belongs to: parameters, structure. A mismatch
    /// restarts the parameters or the machines at load.
    sig: [2]u64 = .{ 0, 0 },
    view: View = .{},
    rt: Runtime = .{},

    pub fn setFloat(g: *AnimGraph, h: ParamHandle, v: f32) void {
        std.debug.assert(h.kind == .float);
        g.put(h, v);
    }

    pub fn setBool(g: *AnimGraph, h: ParamHandle, v: bool) void {
        std.debug.assert(h.kind == .bool);
        g.put(h, if (v) 1 else 0);
    }

    pub fn setInt(g: *AnimGraph, h: ParamHandle, v: i32) void {
        std.debug.assert(h.kind == .int);
        g.put(h, @floatFromInt(v));
    }

    /// Stays set until a transition that has it as a `fired` condition starts, or `resetTrigger`.
    pub fn trigger(g: *AnimGraph, h: ParamHandle) void {
        std.debug.assert(h.kind == .trigger);
        g.put(h, 1);
    }

    pub fn resetTrigger(g: *AnimGraph, h: ParamHandle) void {
        g.put(h, 0);
    }

    pub fn getFloat(g: *const AnimGraph, h: ParamHandle) f32 {
        return g.logic.params[h.index];
    }

    pub fn isSet(g: *const AnimGraph, h: ParamHandle) bool {
        return g.logic.params[h.index] != 0;
    }

    fn put(g: *AnimGraph, h: ParamHandle, v: f32) void {
        g.logic.params[h.index] = v;
        g.logic.written |= @as(u16, 1) << @intCast(h.index);
    }

    /// The tick on which the graph last started a transition in `machine`, or null.
    pub fn lastTransition(g: *const AnimGraph, machine: u8) ?HistoryEntry {
        var i: u32 = 0;
        while (i < @min(g.view.transitions, history_len)) : (i += 1) {
            const e = g.view.history[(g.view.transitions - 1 - i) % history_len];
            if (e.machine == machine) return e;
        }
        return null;
    }

    /// The names of the states from the output machine down to the deepest active one, written as
    /// `a/b/c`, following the state each machine is in (or heading to, when halfway through a transition).
    pub fn statePath(g: *const AnimGraph, c: *const Compiled, w: *std.Io.Writer) std.Io.Writer.Error!void {
        var node: u16 = c.root;
        var first = true;
        while (true) {
            const n = c.nodes[node];
            switch (n.kind) {
                .output => node = c.layers[0].node,
                .layer => node = c.layers[n.ix].input,
                .machine => {
                    const ms = g.logic.machines[n.ix];
                    const o = if (ms.next != none and ms.elapsed * 2 >= ms.duration) ms.next else ms.cur;
                    const st = c.machines[n.ix].states[o];
                    if (!first) try w.writeAll("/");
                    first = false;
                    try w.writeAll(c.states[c.nodes[st].ix].name);
                    node = c.states[c.nodes[st].ix].motion;
                },
                else => return,
            }
        }
    }

    pub fn hashInto(g: *const AnimGraph, h: *StateHash) void {
        h.update(g.logic);
    }

    fn fireEvents(g: *AnimGraph, o: struct { cl: CClip, node_id: u32, p0: f32, p1: f32, loop: bool }) void {
        if (o.cl.events.len == 0) return;
        var k: f32 = 0;
        const last = if (o.loop) @floor(o.p1) else 0;
        while (k <= last) : (k += 1) {
            for (o.cl.events) |ev| {
                const at = ev.t + k;
                if (at > o.p0 and at <= o.p1) pushFired(g, ev.name, o.node_id);
            }
        }
    }

    /// The pose of `g` from its last `step`, in scratch poses of `arena`.
    pub fn evaluatePose(g: *const AnimGraph, o: struct { c: *const Compiled, b: *const Binding, sk: *const Skeleton, dt: f32, arena: *pose_mod.PoseArena }) Pose {
        return (g).evaluatePoseDetail(.{ .c = o.c, .b = o.b, .sk = o.sk, .dt = o.dt, .arena = o.arena, .detail = .full });
    }

    pub fn evaluatePoseDetail(g: *const AnimGraph, o: struct { c: *const Compiled, b: *const Binding, sk: *const Skeleton, dt: f32, arena: *pose_mod.PoseArena, detail: Detail }) Pose {
        var e: Eval = .{ .c = o.c, .b = o.b, .g = g, .sk = o.sk, .arena = o.arena, .wt = undefined, .dt = o.dt, .base_only = o.detail == .base };
        computeWeights(o.c, &g.logic, &e.wt);
        return e.evalLayers();
    }

    pub fn evaluateDetail(g: *const AnimGraph, o: struct { c: *const Compiled, b: *const Binding, sk: *const Skeleton, dt: f32, out: []pose_mod.Rows, detail: Detail }) void {
        var arena: pose_mod.PoseArena = undefined;
        arena.reset();
        const p = evaluatePoseDetail(g, o.c, o.b, o.sk, o.dt, &arena, o.detail);
        o.sk.palette(p, o.out[0..o.sk.joints]);
    }

    /// Evaluates the pose of `g` from its last `step` and writes the palette (`sk.joints` rows).
    pub fn evaluate(g: *const AnimGraph, o: struct { c: *const Compiled, b: *const Binding, sk: *const Skeleton, dt: f32, out: []pose_mod.Rows }) void {
        g.evaluateDetail(.{ .c = o.c, .b = o.b, .sk = o.sk, .dt = o.dt, .out = o.out, .detail = .full });
    }

    pub fn step(g: *AnimGraph, c: *const Compiled, b: *const Binding, dt: f32) void {
        const l = &g.logic;
        if (!l.started) {
            l.started = true;
            for (c.params, 0..) |p, i| if ((l.written >> @intCast(i)) & 1 == 0) {
                l.params[i] = p.default;
            };
            for (c.machines, 0..) |m, i| l.machines[i] = .{ .cur = m.entry };
            g.sig = .{ c.param_sig, c.state_sig };
        }
        const gdt: f32 = if (g.paused) 0 else dt * g.speed;
        for (c.layers[1..], 1..) |ly, i| {
            const on = layerWeight(ly, &l.params) > 0;
            const bit = @as(u8, 1) << @intCast(i);
            if (on and l.layer_on & bit == 0) resetBelow(c, l, ly.input);
            if (on) l.layer_on |= bit else l.layer_on &= ~bit;
        }
        var wt: Weights = undefined;
        computeWeights(c, l, &wt);
        startTransitions(c, g, &wt);
        advanceTransitions(c, l, gdt);
        computeWeights(c, l, &wt);

        var lead: [16]u8 = @splat(none);
        var lead_w: [16]f32 = @splat(0);
        for (c.clips, 0..) |cl, i| {
            if (cl.sync == none or b.clips[i].duration <= 0) continue;
            const w = wt.sw[cl.node];
            if (w > lead_w[cl.sync]) {
                lead_w[cl.sync] = w;
                lead[cl.sync] = @intCast(i);
            }
        }

        var dphase: [max_leaves]f32 = @splat(0);
        var lead_phase: [16]f32 = @splat(0);
        var lead_d: [16]f32 = @splat(0);
        for (lead, 0..) |li, gi| {
            if (li == none) continue;
            lead_phase[gi] = l.phase[li];
            lead_d[gi] = gdt * c.clips[li].speed / b.clips[li].duration;
        }
        var new_active: u16 = 0;
        for (c.clips, 0..) |cl, i| {
            const w = wt.sw[cl.node];
            if (w <= 0) continue;
            new_active |= @as(u16, 1) << @intCast(i);
            const dur = b.clips[i].duration;
            const was = (l.active >> @intCast(i)) & 1 != 0;
            var p0 = l.phase[i];
            var d: f32 = 0;
            if (dur > 0) {
                if (cl.sync != none) {
                    if (!was) p0 = lead_phase[cl.sync];
                    d = lead_d[cl.sync];
                } else {
                    d = gdt * cl.speed / dur;
                }
            }
            dphase[i] = d;
            var p1 = p0 + d;
            if (cl.loop) {
                l.phase[i] = p1 - @floor(p1);
            } else {
                p1 = @min(p1, 1);
                l.phase[i] = p1;
            }
            if (wt.ew[cl.node] > 0) (g).fireEvents(.{ .cl = cl, .node_id = c.nodes[cl.node].id, .p0 = p0, .p1 = p1, .loop = cl.loop });
        }
        l.active = new_active;
        for (c.states) |s| {
            if (wt.sw[s.node] <= 0) continue;
            const r = c.ranges[s.node];
            var best: i32 = -1;
            var bw: f32 = 0;
            for (r.leaf0..r.leaf1) |i| {
                const w = wt.sw[c.clips[i].node];
                if (w > bw) {
                    bw = w;
                    best = @intCast(i);
                }
            }
            if (best >= 0) l.state_time[s.index] += dphase[@intCast(best)];
        }
        l.ticks +%= 1;

        for (c.clips, 0..) |cl, i| g.view.leaf[i] = wt.ew[cl.node];
        for (c.states) |s| g.view.state[s.index] = wt.ew[s.node];
        for (c.layers, 0..) |ly, i| g.view.layer[i] = if (i == 0) 1 else wt.ew[ly.node];
    }
};

fn easeOf(e: Ease, x: f32) f32 {
    const t = std.math.clamp(x, 0, 1);
    return switch (e) {
        .linear => t,
        .smooth => t * t * (3 - 2 * t),
    };
}

fn transWeight(ms: MachineState, t: CTrans) f32 {
    if (t.duration <= 0) return 1;
    return easeOf(t.ease, ms.elapsed / t.duration);
}

const Weights = struct {
    sw: [max_nodes]f32 = @splat(0),
    ew: [max_nodes]f32 = @splat(0),
};

fn layerWeight(l: CLayer, params: []const f32) f32 {
    var w = l.weight;
    if (l.weight_param != none) w *= params[l.weight_param];
    return std.math.clamp(w, 0, 1);
}

fn blendWeights(c: *const Compiled, bl: CBlend, params: []const f32, out: *[64]f32) void {
    const es = c.entries[bl.first..][0..bl.n];
    @memset(out[0..bl.n], 0);
    if (bl.n == 1) {
        out[0] = 1;
        return;
    }
    if (bl.py == none) {
        const v = params[bl.px];
        if (v <= es[0].x) {
            out[0] = 1;
        } else if (v >= es[bl.n - 1].x) {
            out[bl.n - 1] = 1;
        } else {
            var i: usize = 0;
            while (es[i + 1].x < v) i += 1;
            const span = es[i + 1].x - es[i].x;
            const u: f32 = if (span > 0) (v - es[i].x) / span else 0;
            out[i] = 1 - u;
            out[i + 1] = u;
        }
        return;
    }
    weights2d(CEntry, es, c.tris[bl.tri0..bl.tri1], .{ params[bl.px], params[bl.py] }, out[0..bl.n]);
}

fn weights2d(E: type, es: []const E, tris: []const [3]u8, p: [2]f32, out: []f32) void {
    if (tris.len == 0) {
        var best: usize = 0;
        var bd: f32 = std.math.inf(f32);
        for (es, 0..) |e, i| {
            const d = (e.x - p[0]) * (e.x - p[0]) + (e.y - p[1]) * (e.y - p[1]);
            if (d < bd) {
                bd = d;
                best = i;
            }
        }
        out[best] = 1;
        return;
    }
    var best_d: f32 = std.math.inf(f32);
    var best_t: usize = 0;
    var best_w: [3]f32 = undefined;
    for (tris, 0..) |t, ti| {
        const r = nearestInTriangle(p, .{ es[t[0]].x, es[t[0]].y }, .{ es[t[1]].x, es[t[1]].y }, .{ es[t[2]].x, es[t[2]].y });
        if (r.d2 < best_d) {
            best_d = r.d2;
            best_t = ti;
            best_w = r.w;
        }
    }
    const t = tris[best_t];
    for (0..3) |k| out[t[k]] = best_w[k];
}

pub const Point = struct { x: f32, y: f32 };

/// The weight a `blend2d` with the entries at `pts` and the triangles `tris` (`triangulate`) gives each
/// entry at `p`.
pub fn blend2dWeights(pts: []const Point, tris: []const [3]u8, p: [2]f32, out: []f32) void {
    @memset(out[0..pts.len], 0);
    if (pts.len == 0) return;
    weights2d(Point, pts, tris, p, out[0..pts.len]);
}

fn computeWeights(c: *const Compiled, l: *const Logic, wt: *Weights) void {
    @memset(&wt.sw, 0);
    @memset(&wt.ew, 0);
    wt.sw[c.root] = 1;
    wt.ew[c.root] = 1;
    var i: usize = c.root + 1;
    while (i > 0) {
        i -= 1;
        const n = c.nodes[i];
        const sw = wt.sw[i];
        const ew = wt.ew[i];
        if (sw == 0 and ew == 0) continue;
        switch (n.kind) {
            .clip, .pose_source => {},
            .output => for (c.layers) |ly| {
                wt.sw[ly.node] = sw;
                wt.ew[ly.node] = ew * (if (ly.node == c.layers[0].node) 1 else layerWeight(ly, &l.params));
            },
            .layer => {
                const ly = c.layers[n.ix];
                wt.sw[ly.input] = sw;
                wt.ew[ly.input] = ew;
            },
            .state => {
                const s = c.states[n.ix];
                wt.sw[s.motion] = sw;
                wt.ew[s.motion] = ew;
            },
            .blend1d, .blend2d => {
                const bl = c.blends[n.ix];
                var w: [64]f32 = undefined;
                blendWeights(c, bl, &l.params, &w);
                for (c.entries[bl.first..][0..bl.n], 0..) |e, k| {
                    wt.sw[e.node] = sw * w[k];
                    wt.ew[e.node] = ew * w[k];
                }
            },
            .machine => {
                const m = c.machines[n.ix];
                const ms = l.machines[n.ix];
                if (ms.next == none) {
                    wt.sw[m.states[ms.cur]] = sw;
                    wt.ew[m.states[ms.cur]] = ew;
                } else {
                    const w = transWeight(ms, m.trans[ms.trans]);
                    wt.sw[m.states[ms.cur]] = sw * (1 - w);
                    wt.ew[m.states[ms.cur]] = ew * (1 - w);
                    wt.sw[m.states[ms.next]] = sw * w;
                    wt.ew[m.states[ms.next]] = ew * w;
                }
            },
        }
    }
}

fn condHolds(cd: CCond, params: []const f32) bool {
    const v = params[cd.param];
    return switch (cd.op) {
        .gt => v > cd.value,
        .ge => v >= cd.value,
        .lt => v < cd.value,
        .le => v <= cd.value,
        .eq => v == cd.value,
        .ne => v != cd.value,
        .is_true, .fired => v != 0,
        .is_false => v == 0,
    };
}

fn resetBelow(c: *const Compiled, l: *Logic, node: u16) void {
    const r = c.ranges[node];
    for (r.leaf0..r.leaf1) |i| {
        l.phase[i] = 0;
        l.active &= ~(@as(u16, 1) << @intCast(i));
    }
    for (r.state0..r.state1) |i| l.state_time[i] = 0;
    for (r.mach0..r.mach1) |i| l.machines[i] = .{ .cur = c.machines[i].entry };
}

fn startTransitions(c: *const Compiled, g: *AnimGraph, wt: *const Weights) void {
    const l = &g.logic;
    var i: usize = c.root + 1;
    while (i > 0) {
        i -= 1;
        const n = c.nodes[i];
        if (n.kind != .machine or wt.sw[i] <= 0) continue;
        const m = c.machines[n.ix];
        const ms = &l.machines[n.ix];
        if (ms.next != none) continue;
        const cur_state = c.states[c.nodes[m.states[ms.cur]].ix];
        for (m.trans, 0..) |t, ti| {
            if (t.from == none) {
                if (t.to == ms.cur) continue;
            } else if (t.from != ms.cur) continue;
            if (t.exit_time >= 0 and l.state_time[cur_state.index] < t.exit_time) continue;
            var ok = true;
            for (t.conds) |cd| if (!condHolds(cd, &l.params)) {
                ok = false;
                break;
            };
            if (!ok) continue;
            for (t.conds) |cd| if (cd.op == .fired) {
                l.params[cd.param] = 0;
            };
            ms.next = t.to;
            ms.trans = @intCast(ti);
            ms.elapsed = 0;
            ms.duration = t.duration;
            resetBelow(c, l, m.states[t.to]);
            g.view.history[g.view.transitions % history_len] = .{ .tick = l.ticks, .machine = @intCast(n.ix), .from = ms.cur, .to = t.to, .transition = @intCast(ti) };
            g.view.transitions +%= 1;
            break;
        }
    }
}

fn advanceTransitions(c: *const Compiled, l: *Logic, dt: f32) void {
    for (c.machines, 0..) |m, mi| {
        const ms = &l.machines[mi];
        if (ms.next == none) continue;
        const t = m.trans[ms.trans];
        ms.elapsed += dt;
        if (t.duration <= 0 or ms.elapsed + dt * 0.001 >= t.duration) {
            ms.cur = ms.next;
            ms.next = none;
            ms.elapsed = 0;
            ms.duration = 0;
        }
    }
}

fn pushFired(g: *AnimGraph, name: []const u8, node: u32) void {
    if (g.rt.fired_n >= max_fired) return;
    g.rt.fired[g.rt.fired_n] = .{ .name = name, .clip_node = node };
    g.rt.fired_n += 1;
}

/// Ties `g` to the graph it runs: saved state from another version of the asset restarts. Parameters
/// restart when the parameters changed, everything else when the structure changed.
pub fn bindTo(g: *AnimGraph, c: *const Compiled) void {
    const l = &g.logic;
    if (!l.started) return;
    if (g.sig[0] != c.param_sig) {
        l.params = @splat(0);
        for (c.params, 0..) |p, i| l.params[i] = p.default;
        l.written = 0;
    }
    if (g.sig[1] != c.state_sig) {
        const params = l.params;
        const written = l.written;
        l.* = .{ .params = params, .written = written };
        l.started = false;
        g.view = .{};
    }
    g.sig = .{ c.param_sig, c.state_sig };
}

const Eval = struct {
    c: *const Compiled,
    b: *const Binding,
    g: *const AnimGraph,
    sk: *const Skeleton,
    arena: *pose_mod.PoseArena,
    wt: Weights,
    dt: f32,
    base_only: bool = false,

    fn eval(e: *Eval, node: u16) Pose {
        const n = e.c.nodes[node];
        switch (n.kind) {
            .clip => {
                const p = e.arena.pose(e.sk);
                if (e.b.clips[n.ix].baked) |cl| cl.sample(p, e.g.logic.phase[n.ix] * e.b.clips[n.ix].duration);
                return p;
            },
            .pose_source => {
                const p = e.arena.pose(e.sk);
                if (e.b.sources[n.ix]) |s| s.evalFn(s.ctx, e.sk, p, e.c.sources[n.ix].arg, e.dt);
                return p;
            },
            .state => return e.eval(e.c.states[n.ix].motion),
            .layer => return e.eval(e.c.layers[n.ix].input),
            .blend1d, .blend2d => {
                const bl = e.c.blends[n.ix];
                return e.mix(e.c.entries[bl.first..][0..bl.n], null);
            },
            .machine => {
                const m = e.c.machines[n.ix];
                return e.mix(null, m.states);
            },
            .output => unreachable,
        }
    }

    fn mix(e: *Eval, entries: ?[]const CEntry, nodes: ?[]const u16) Pose {
        const count = if (entries) |es| es.len else nodes.?.len;
        var acc: ?Pose = null;
        var mark: usize = 0;
        var cum: f32 = 0;
        for (0..count) |i| {
            const cn = if (entries) |es| es[i].node else nodes.?[i];
            const w = e.wt.ew[cn];
            if (w <= 0) continue;
            if (acc == null) {
                acc = e.eval(cn);
                mark = e.arena.used;
                cum = w;
            } else {
                const tmp = e.eval(cn);
                cum += w;
                Pose.blend(acc.?, acc.?, tmp, w / cum);
                e.arena.used = mark;
            }
        }
        return acc orelse e.arena.pose(e.sk);
    }

    fn evalLayers(e: *Eval) Pose {
        const c = e.c;
        const base = e.eval(c.layers[0].input);
        const mark = e.arena.used;
        const rest: Pose = .{ .groups = @constCast(e.sk.rest) };
        if (e.base_only) return base;
        for (c.layers[1..]) |ly| {
            const w = e.wt.ew[ly.node];
            if (w <= 0) continue;
            const p = e.eval(ly.input);
            const full = JointMask{ .groups = @splat(@as(kernel.Mask4, @splat(true))) };
            const mask = if (ly.mask == none) &full else &e.b.masks[ly.mask];
            if (ly.additive) {
                Pose.addMasked(base, .{ .base = base, .add = p, .rest = rest, .w = w, .mask = mask });
            } else {
                Pose.blendMasked(base, base, p, w, mask);
            }
            e.arena.used = mark;
        }
        return base;
    }
};

pub const Detail = enum { full, base };

/// True when two graphs of one compiled asset and binding make the same pose from their last `step`: the
/// pose is a function of the parameters, the machines and the clips' phases, and of nothing else, so equal values there give equal poses. A graph with a pose source is never the same as
/// another: the source's code is not part of the logic.
pub fn samePose(a: *const AnimGraph, b: *const AnimGraph) bool {
    const c = a.rt.compiled orelse return false;
    if (c.sources.len > 0 or a.rt.compiled != b.rt.compiled or a.rt.binding != b.rt.binding) return false;
    const x = &a.logic;
    const y = &b.logic;
    if (!std.mem.eql(u8, std.mem.asBytes(&x.phase), std.mem.asBytes(&y.phase))) return false;
    if (!std.mem.eql(u8, std.mem.asBytes(&x.params), std.mem.asBytes(&y.params))) return false;
    for (x.machines, y.machines) |p, q| {
        if (p.cur != q.cur or p.next != q.next or p.trans != q.trans) return false;
        if (@as(u32, @bitCast(p.elapsed)) != @as(u32, @bitCast(q.elapsed)) or @as(u32, @bitCast(p.duration)) != @as(u32, @bitCast(q.duration))) return false;
    }
    return true;
}

pub fn poseHash(g: *const AnimGraph) u64 {
    const x = &g.logic;
    var h = std.hash.Wyhash.init(@intFromPtr(g.rt.binding));
    h.update(std.mem.asBytes(&x.phase));
    h.update(std.mem.asBytes(&x.params));
    for (x.machines) |m| {
        h.update(&.{ m.cur, m.next, m.trans });
        h.update(std.mem.asBytes(&m.elapsed));
        h.update(std.mem.asBytes(&m.duration));
    }
    return h.final();
}

/// Moves the events that graphs fired into `list` through `push`, in query order, and clears them.
pub fn collectEvents(w: *ecs.World, ctx: anytype, comptime push: anytype) void {
    var it = w.query(.{*AnimGraph}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(AnimGraph)) |ent, *g| {
            for (g.rt.fired[0..g.rt.fired_n]) |f| push(ctx, ent, f);
            g.rt.fired_n = 0;
        }
    }
}
