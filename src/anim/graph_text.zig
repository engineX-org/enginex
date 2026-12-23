//! The text of an `.animgraph` file as the editor saves it: one parameter, mask and node per line, a
//! blend's samples and a machine's transitions one per line below their node, and no field that has its
//! default value. A file in this form reads back to the same value and writes to the same bytes, so a
//! save of an untouched file changes nothing.
//!
//!     try graph_text.write(&out.writer, &g);
//!
//! A node's `pos`, a transition's `duration` and a machine's `transitions` are always written.
const std = @import("std");
const graph = @import("graph.zig");

const Writer = std.Io.Writer;
const Error = Writer.Error;

fn str(w: *Writer, s: []const u8) Error!void {
    try w.print("\"{f}\"", .{std.zig.fmtString(s)});
}

fn num(w: *Writer, v: f32) Error!void {
    if (std.math.isNan(v)) return w.writeAll("nan");
    if (std.math.isInf(v)) return w.writeAll(if (v < 0) "-inf" else "inf");
    if (v == 0 and std.math.signbit(v)) return w.writeAll("-0.0");
    try w.print("{d}", .{v});
}

fn strings(w: *Writer, list: []const []const u8) Error!void {
    if (list.len == 0) return w.writeAll(".{}");
    try w.writeAll(if (list.len == 1) ".{" else ".{ ");
    for (list, 0..) |s, i| {
        if (i > 0) try w.writeAll(", ");
        try str(w, s);
    }
    try w.writeAll(if (list.len == 1) "}" else " }");
}

fn ids(w: *Writer, list: []const u32) Error!void {
    if (list.len == 0) return w.writeAll(".{}");
    try w.writeAll(if (list.len == 1) ".{" else ".{ ");
    for (list, 0..) |id, i| {
        if (i > 0) try w.writeAll(", ");
        try w.print("{d}", .{id});
    }
    try w.writeAll(if (list.len == 1) "}" else " }");
}

fn condition(w: *Writer, cd: graph.Cond) Error!void {
    try w.writeAll(".{ .param = ");
    try str(w, cd.param);
    try w.print(", .op = .{s}", .{@tagName(cd.op)});
    if (cd.value != 0) {
        try w.writeAll(", .value = ");
        try num(w, cd.value);
    }
    try w.writeAll(" }");
}

fn transition(w: *Writer, t: graph.Transition) Error!void {
    try w.writeAll("            .{ ");
    if (t.from != 0) try w.print(".from = {d}, ", .{t.from});
    if (t.any) try w.writeAll(".any = true, ");
    try w.print(".to = {d}, .duration = ", .{t.to});
    try num(w, t.duration);
    if (t.exit_time != -1) {
        try w.writeAll(", .exit_time = ");
        try num(w, t.exit_time);
    }
    if (t.priority != 0) try w.print(", .priority = {d}", .{t.priority});
    if (t.ease != .linear) try w.print(", .ease = .{s}", .{@tagName(t.ease)});
    if (t.conditions.len > 0) {
        try w.writeAll(if (t.conditions.len == 1) ", .conditions = .{" else ", .conditions = .{ ");
        for (t.conditions, 0..) |cd, i| {
            if (i > 0) try w.writeAll(", ");
            try condition(w, cd);
        }
        try w.writeAll(if (t.conditions.len == 1) "}" else " }");
    }
    try w.writeAll(" },\n");
}

fn kind(w: *Writer, k: graph.Kind) Error!void {
    switch (k) {
        .clip => |cl| {
            try w.writeAll(".clip = .{ .clip = ");
            try str(w, cl.clip);
            if (cl.speed != 1) {
                try w.writeAll(", .speed = ");
                try num(w, cl.speed);
            }
            if (!cl.loop) try w.writeAll(", .loop = false");
            if (cl.sync.len > 0) {
                try w.writeAll(", .sync = ");
                try str(w, cl.sync);
            }
            if (cl.events.len > 0) {
                try w.writeAll(if (cl.events.len == 1) ", .events = .{" else ", .events = .{ ");
                for (cl.events, 0..) |ev, i| {
                    if (i > 0) try w.writeAll(", ");
                    try w.writeAll(".{ .t = ");
                    try num(w, ev.t);
                    try w.writeAll(", .name = ");
                    try str(w, ev.name);
                    try w.writeAll(" }");
                }
                try w.writeAll(if (cl.events.len == 1) "}" else " }");
            }
            try w.writeAll(" }");
        },
        .blend1d => |b| {
            try w.writeAll(".blend1d = .{ .param = ");
            try str(w, b.param);
            if (b.entries.len == 0) return w.writeAll(", .entries = .{} }");
            try w.writeAll(", .entries = .{\n");
            for (b.entries) |en| {
                try w.print("            .{{ .node = {d}, .at = ", .{en.node});
                try num(w, en.at);
                try w.writeAll(" },\n");
            }
            try w.writeAll("        } }");
        },
        .blend2d => |b| {
            try w.writeAll(".blend2d = .{ .x = ");
            try str(w, b.x);
            try w.writeAll(", .y = ");
            try str(w, b.y);
            if (b.entries.len == 0) return w.writeAll(", .entries = .{} }");
            try w.writeAll(", .entries = .{\n");
            for (b.entries) |en| {
                try w.print("            .{{ .node = {d}, .x = ", .{en.node});
                try num(w, en.x);
                try w.writeAll(", .y = ");
                try num(w, en.y);
                try w.writeAll(" },\n");
            }
            try w.writeAll("        } }");
        },
        .state => |s| {
            try w.writeAll(".state = .{ ");
            if (s.name.len > 0) {
                try w.writeAll(".name = ");
                try str(w, s.name);
                try w.writeAll(", ");
            }
            try w.print(".motion = {d} }}", .{s.motion});
        },
        .machine => |mc| {
            try w.print(".machine = .{{ .entry = {d}, .states = ", .{mc.entry});
            try ids(w, mc.states);
            if (mc.transitions.len == 0) return w.writeAll(", .transitions = .{} }");
            try w.writeAll(", .transitions = .{\n");
            for (mc.transitions) |t| try transition(w, t);
            try w.writeAll("        } }");
        },
        .layer => |l| {
            try w.print(".layer = .{{ .input = {d}", .{l.input});
            if (l.weight != 1) {
                try w.writeAll(", .weight = ");
                try num(w, l.weight);
            }
            if (l.weight_param.len > 0) {
                try w.writeAll(", .weight_param = ");
                try str(w, l.weight_param);
            }
            if (l.mask.len > 0) {
                try w.writeAll(", .mask = ");
                try str(w, l.mask);
            }
            if (l.additive) try w.writeAll(", .additive = true");
            try w.writeAll(" }");
        },
        .output => |o| {
            try w.writeAll(".output = .{ .layers = ");
            try ids(w, o.layers);
            try w.writeAll(" }");
        },
        .pose_source => |s| {
            try w.writeAll(".pose_source = .{ .source = ");
            try str(w, s.source);
            if (s.arg != 0) {
                try w.writeAll(", .arg = ");
                try num(w, s.arg);
            }
            try w.writeAll(" }");
        },
    }
}

pub fn write(w: *Writer, g: *const graph.Graph) Error!void {
    try w.writeAll(".{\n    .version = 1,\n");
    if (g.params.len > 0) {
        try w.writeAll("    .params = .{\n");
        for (g.params) |p| {
            try w.writeAll("        .{ .name = ");
            try str(w, p.name);
            if (p.kind != .float) try w.print(", .kind = .{s}", .{@tagName(p.kind)});
            if (p.default != 0) {
                try w.writeAll(", .default = ");
                try num(w, p.default);
            }
            try w.writeAll(" },\n");
        }
        try w.writeAll("    },\n");
    }
    if (g.masks.len > 0) {
        try w.writeAll("    .masks = .{\n");
        for (g.masks) |mk| {
            try w.writeAll("        .{ .name = ");
            try str(w, mk.name);
            try w.writeAll(", .joints = ");
            try strings(w, mk.joints);
            if (!mk.children) try w.writeAll(", .children = false");
            try w.writeAll(" },\n");
        }
        try w.writeAll("    },\n");
    }
    if (g.nodes.len > 0) {
        try w.writeAll("    .nodes = .{\n");
        for (g.nodes) |n| {
            try w.print("        .{{ .id = {d}, .pos = .{{ ", .{n.id});
            try num(w, n.pos[0]);
            try w.writeAll(", ");
            try num(w, n.pos[1]);
            try w.writeAll(" }");
            if (n.comment.len > 0) {
                try w.writeAll(", .comment = ");
                try str(w, n.comment);
            }
            if (n.group.len > 0) {
                try w.writeAll(", .group = ");
                try str(w, n.group);
            }
            try w.writeAll(", .kind = .{ ");
            try kind(w, n.kind);
            try w.writeAll(" } },\n");
        }
        try w.writeAll("    },\n");
    }
    try w.print("    .output = {d},\n", .{g.output});
    if (g.next_id != 0) try w.print("    .next_id = {d},\n", .{g.next_id});
    try w.writeAll("}\n");
}
