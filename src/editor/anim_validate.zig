//! The problems the animation graph editor shows for an `.animgraph` file: what the runtime refuses,
//! and what it accepts but the author most likely did not mean.
//!
//!     var report = anim_validate.check(gpa, "anim/hero.animgraph", &g);
//!     defer report.deinit();
//!     for (report.items.items) |p| log.err("{s}\n", .{p.text});
const anim_edit = @import("anim_edit.zig");
const graph = @import("../anim/graph.zig");
const log = @import("../log.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Graph = graph.Graph;

pub const explosion_threshold = 8;

pub const Kind = enum {
    /// `graph.compile` refuses the file: the game cannot load it.
    invalid,
    unreachable_state,
    /// A transition from or to a node that is not a state of its machine.
    missing_state,
    undeclared_param,
    /// A condition, blend or layer weight on a parameter of a kind it cannot use.
    wrong_type,
    transition_explosion,
    duplicate_name,
    /// A node the output does not reach: the runtime ignores it.
    unused_node,
};

pub const Severity = enum { err, warn };

pub const Problem = struct {
    kind: Kind,
    severity: Severity,
    /// The node to show for it, 0 for none.
    node: u32 = 0,
    /// Index of the transition in machine `node`, when the problem is one transition.
    transition: ?usize = null,
    text: []const u8,
};

pub const Report = struct {
    arena: std.heap.ArenaAllocator,
    items: std.ArrayList(Problem) = .empty,
    /// The compiled graph when the runtime accepts the file. It lives as long as the report.
    compiled: ?*const graph.Compiled = null,

    pub fn deinit(r: *Report) void {
        r.arena.deinit();
    }

    pub fn count(r: *const Report, kind: Kind) usize {
        var n: usize = 0;
        for (r.items.items) |p| {
            if (p.kind == kind) n += 1;
        }
        return n;
    }

    pub fn first(r: *const Report, kind: Kind) ?*const Problem {
        for (r.items.items) |*p| if (p.kind == kind) return p;
        return null;
    }

    pub fn errors(r: *const Report) usize {
        var n: usize = 0;
        for (r.items.items) |p| {
            if (p.severity == .err) n += 1;
        }
        return n;
    }

    // zlinter-disable-next-line max_positional_args - a printf-style call: the comptime format and its anytype args stay positional
    fn add(r: *Report, kind: Kind, severity: Severity, node: u32, transition: ?usize, comptime fmt: []const u8, args: anytype) void {
        const a = r.arena.allocator();
        const text = a.print(fmt, args) catch return;
        r.items.append(a, .{ .kind = kind, .severity = severity, .node = node, .transition = transition, .text = text }) catch @panic("oom");
    }
};

fn paramOf(g: *const Graph, name: []const u8) ?graph.Param {
    for (g.params) |p| if (std.mem.eql(u8, p.name, name)) return p;
    return null;
}

fn stateName(g: *const Graph, id: u32) []const u8 {
    const i = anim_edit.find(g, id) orelse return "?";
    return switch (g.nodes[i].kind) {
        .state => |s| s.name,
        else => "?",
    };
}

fn numberParam(r: *Report, g: *const Graph, node: u32, name: []const u8, comptime what: []const u8) void {
    if (name.len == 0) return r.add(.undeclared_param, .err, node, null, "node {d}: " ++ what ++ " names no parameter", .{node});
    const p = paramOf(g, name) orelse return r.add(.undeclared_param, .err, node, null, "node {d}: " ++ what ++ " uses '{s}', which is not a parameter of the graph", .{ node, name });
    if (p.kind != .float and p.kind != .int) r.add(.wrong_type, .err, node, null, "node {d}: " ++ what ++ " uses '{s}', a {s}: it needs a float or an int", .{ node, name, @tagName(p.kind) });
}

fn checkCondition(r: *Report, g: *const Graph, machine: u32, ti: usize, cd: graph.Cond) void {
    const p = paramOf(g, cd.param) orelse return r.add(.undeclared_param, .err, machine, ti, "machine {d}, transition {d}: the condition uses '{s}', which is not a parameter of the graph", .{ machine, ti, cd.param });
    const kind = @tagName(p.kind);
    switch (cd.op) {
        .fired => if (p.kind != .trigger) r.add(.wrong_type, .err, machine, ti, "machine {d}, transition {d}: 'fired' needs a trigger, '{s}' is a {s}", .{ machine, ti, cd.param, kind }),
        .is_true, .is_false => if (p.kind != .bool) r.add(.wrong_type, .warn, machine, ti, "machine {d}, transition {d}: '{s}' needs a bool, '{s}' is a {s}{s}", .{ machine, ti, @tagName(cd.op), cd.param, kind, if (p.kind == .trigger) " (use 'fired', which also clears it)" else "" }),
        .gt, .ge, .lt, .le, .eq, .ne => if (p.kind != .float and p.kind != .int) r.add(.wrong_type, .warn, machine, ti, "machine {d}, transition {d}: '{s}' compares a number, '{s}' is a {s}", .{ machine, ti, @tagName(cd.op), cd.param, kind }),
    }
}

fn checkMachine(r: *Report, g: *const Graph, id: u32, mc: graph.MachineNode) void {
    const n = mc.states.len;
    var reached: [graph.max_nodes]bool = @splat(false);
    var out_count: [graph.max_nodes]usize = @splat(0);
    const cap = @min(n, graph.max_nodes);
    for (mc.states[0..cap], 0..) |s, i| {
        for (mc.states[0..i]) |o| if (std.mem.eql(u8, stateName(g, o), stateName(g, s)) and anim_edit.find(g, s) != null) {
            r.add(.duplicate_name, .warn, s, null, "machine {d}: two states are called '{s}'", .{ id, stateName(g, s) });
            break;
        };
    }
    var entry: ?usize = null;
    for (mc.states[0..cap], 0..) |s, i| if (s == mc.entry) {
        entry = i;
    };
    if (entry) |ei| reached[ei] = true;
    for (mc.transitions, 0..) |t, ti| {
        const to = std.mem.findScalar(u32, mc.states, t.to);
        const from = if (t.any) null else std.mem.findScalar(u32, mc.states, t.from);
        if (to == null) r.add(.missing_state, .err, id, ti, "machine {d}, transition {d}: it goes to node {d}, which {s}", .{ id, ti, t.to, if (anim_edit.find(g, t.to) == null) "does not exist" else "is not a state of the machine" });
        if (!t.any and from == null) r.add(.missing_state, .err, id, ti, "machine {d}, transition {d}: it leaves node {d}, which {s}", .{ id, ti, t.from, if (anim_edit.find(g, t.from) == null) "does not exist" else "is not a state of the machine" });
        if (from) |fi| {
            if (fi < cap) out_count[fi] += 1;
        }
        for (t.conditions) |cd| checkCondition(r, g, id, ti, cd);
    }
    var grew = entry != null;
    while (grew) {
        grew = false;
        for (mc.transitions) |t| {
            const to = std.mem.findScalar(u32, mc.states, t.to) orelse continue;
            if (to >= cap or reached[to]) continue;
            if (!t.any) {
                const from = std.mem.findScalar(u32, mc.states, t.from) orelse continue;
                if (from >= cap or !reached[from]) continue;
            }
            reached[to] = true;
            grew = true;
        }
    }
    for (mc.states[0..cap], 0..) |s, i| {
        if (entry != null and !reached[i]) r.add(.unreachable_state, .warn, s, null, "state '{s}' of machine {d} is never entered: no chain of transitions leads to it from the entry state '{s}'", .{ stateName(g, s), id, stateName(g, mc.entry) });
        if (out_count[i] > explosion_threshold) r.add(.transition_explosion, .warn, s, null, "state '{s}' has {d} transitions out of it, more than {d}: each is tested every tick in priority order and its conditions must exclude all the others. An any-state transition, a nested machine or a blend space usually replaces them", .{ stateName(g, s), out_count[i], explosion_threshold });
    }
}

fn describe(n: graph.Node, buf: []u8) []const u8 {
    return switch (n.kind) {
        .clip => |c| std.mem.print(buf, "clip '{s}'", .{c.clip}) catch "clip",
        .state => |s| std.mem.print(buf, "state '{s}'", .{s.name}) catch "state",
        else => @tagName(n.kind),
    };
}

/// Checks `g`, the value of the file at `path`. The report owns its texts and the compiled graph.
pub fn check(gpa: Allocator, path: []const u8, g: *const Graph) Report {
    var r: Report = .{ .arena = .init(gpa) };
    const a = r.arena.allocator();
    for (g.nodes) |n| switch (n.kind) {
        .machine => |mc| checkMachine(&r, g, n.id, mc),
        .blend1d => |b| numberParam(&r, g, n.id, b.param, "the blend"),
        .blend2d => |b| {
            numberParam(&r, g, n.id, b.x, "the blend's x axis");
            numberParam(&r, g, n.id, b.y, "the blend's y axis");
        },
        .layer => |l| if (l.weight_param.len > 0) numberParam(&r, g, n.id, l.weight_param, "the layer's weight"),
        else => {},
    };
    if (g.nodes.len <= graph.max_nodes and anim_edit.find(g, g.output) != null) {
        var used: [graph.max_nodes]bool = @splat(false);
        anim_edit.markSubtree(g, g.output, used[0..g.nodes.len]);
        for (g.nodes, 0..) |n, i| {
            if (used[i]) continue;
            if (anim_edit.parentOf(g, n.id)) |pid| if (!used[anim_edit.find(g, pid).?]) continue;
            var buf: [96]u8 = undefined;
            r.add(.unused_node, .warn, n.id, null, "node {d} ({s}) is not connected to the output: the game ignores it", .{ n.id, describe(n, &buf) });
        }
    }
    var diag: scene.Diag = .{};
    if (graph.compile(a, path, g, &diag)) |c| {
        r.compiled = c;
    } else |err| switch (err) {
        error.InvalidGraph => r.add(.invalid, .err, 0, null, "the game cannot load this graph: {s}", .{diag.message()}),
        error.OutOfMemory => {},
    }
    return r;
}
