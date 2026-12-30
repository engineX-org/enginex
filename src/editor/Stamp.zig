//! The stamp tool of the Scene views. With a prefab file picked, a left click or drag places an
//! instance in each grid cell the pointer crosses, and with `shortcuts.Modifier.erase` held at
//! the press it deletes them instead. A cell is centred on a point of the snap grid, so a stamped
//! instance sits where a snapped drag would put it.
const ig = @import("ig.zig");
const keys = @import("shortcuts.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");
const c = ig.c;
const doc_mod = @import("doc.zig");

const Editor = @import("Editor.zig");
const Stamp = @This();
const Vec3 = m3.Vec3;

path_buf: [256]u8 = undefined,
path_len: usize = 0,
stroke: ?Stroke = null,

const Stroke = struct {
    erases: bool,
    parent: ?u32,
    last: Vec3,
    cell: ?Vec3 = null,
    first_step: ?doc_mod.Doc.StepSerial = null,
};

const max_samples: f32 = 4096;

pub const col_place = ig.col32(255, 220, 60, 255);
pub const col_erase = ig.col32(255, 90, 90, 255);

/// The prefab file the tool places, or null while the select tool is on.
pub fn path(s: *const Stamp) ?[]const u8 {
    return if (s.path_len > 0) s.path_buf[0..s.path_len] else null;
}

/// Turns the tool on with the prefab file `file`, a path below the source folder, and the scatter
/// brush and the tile tools off. A stroke in progress ends first, as its own undo step. A file that
/// `Doc.checkStampable` refuses is not picked, and the tool stays as it was.
pub fn pick(s: *Stamp, o: struct { ed: *Editor, file: []const u8 }) void {
    s.endStroke(o.ed);
    if (o.file.len == 0 or o.file.len > s.path_buf.len) return o.ed.console.err("stamp: the path {s} is empty or longer than {d} bytes", .{ o.file, s.path_buf.len });
    o.ed.doc.checkStampable(o.file) catch return;
    @memcpy(s.path_buf[0..o.file.len], o.file);
    s.path_len = o.file.len;
    o.ed.scatter.stop(o.ed);
    o.ed.tile_paint.stop(o.ed);
}

/// Back to the select tool. A stroke in progress ends as its own undo step.
pub fn stop(s: *Stamp, ed: *Editor) void {
    s.endStroke(ed);
    s.path_len = 0;
}

/// Whether a press now would erase, or the stroke in progress does.
pub fn erasing(s: *const Stamp) bool {
    return if (s.stroke) |st| st.erases else keys.Modifier.erase.held();
}

/// The line the Scene views show while the tool is on, written into `buf`; empty while it is off.
pub fn note(s: *const Stamp, buf: []u8) []const u8 {
    const file = s.path() orelse return "";
    var kb: [16]u8 = undefined;
    return ig.labelf(buf, "   stamp {s} ({s} erases, {s} ends)", .{ std.Io.Dir.path.basename(file), keys.Modifier.erase.name(), keys.Shortcut.select_tool.label(&kb) });
}

/// The centre of the cell that holds `p`: the nearest point whose coordinates are multiples of
/// `step`.
pub fn cellOf(p: Vec3, step: f32) Vec3 {
    if (step <= 0) return p;
    return .{ .x = @round(p.x / step) * step, .y = @round(p.y / step) * step, .z = @round(p.z / step) * step };
}

/// One frame of the tool in a Scene view; does nothing while no prefab is picked. `at` is the world
/// point under the pointer on the plane the cells lie in (z = 0 in a 2D scene, y = 0 in a 3D one), or
/// null when the pointer is over no such point. A left press with `hovered` starts a stroke under
/// the parent of the primary, and every cell the pointer crosses until the button is let go gets an
/// instance, or loses its instances when the stroke erases. The whole stroke is one undo step.
pub fn paint(s: *Stamp, o: struct { ed: *Editor, at: ?Vec3, hovered: bool }) void {
    const ed = o.ed;
    const file = s.path() orelse return;
    if (s.stroke != null and (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !ed.doc.editable())) s.endStroke(ed);
    const p = o.at orelse return;
    if (s.stroke == null) {
        if (!o.hovered or !c.igIsMouseClicked(c.ImGuiMouseButton_Left) or !ed.doc.editable()) return;
        if (std.mem.eql(u8, file, ed.doc.activePath())) return ed.console.warn("stamp: {s} is the open file and cannot hold an instance of itself", .{file});
        const up = if (ed.doc.primaryEntity()) |e| ed.doc.parentOf(e) else null;
        s.stroke = .{ .erases = keys.Modifier.erase.held(), .parent = if (up) |e| ed.doc.sidOf(e) else null, .last = p };
    }
    const st = &s.stroke.?;
    const step = ed.snapStep();
    var cells: std.ArrayList(Vec3) = .empty;
    defer cells.deinit(ed.gpa);
    const samples: usize = if (step > 0) @intFromFloat(@min(@ceil(p.sub(st.last).length() / step * 2), max_samples)) else 0;
    for (0..samples + 1) |i| {
        const t: f32 = if (samples == 0) 1 else @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(samples));
        const cell = cellOf(st.last.lerp(p, t), step);
        if (st.cell) |held| if (std.meta.eql(held, cell)) continue;
        cells.append(ed.gpa, cell) catch |err| return ed.report("stamp", err);
        st.cell = cell;
    }
    st.last = p;
    if (cells.items.len == 0) return;
    const before = ed.doc.lastStep();
    const slack = @max(step * 0.01, 1e-4);
    const done = if (st.erases)
        ed.doc.eraseStamps(.{ .path = file, .parent = st.parent, .at = cells.items, .slack = slack })
    else
        ed.doc.stampPrefab(.{ .path = file, .parent = st.parent, .at = cells.items, .slack = slack });
    done catch |err| {
        if (err != error.NoTransform) ed.report("stamp", err);
        return s.endStroke(ed);
    };
    const now = ed.doc.lastStep();
    if (std.meta.eql(now, before)) return;
    if (st.first_step == null) st.first_step = now;
    ed.report("list", ed.doc.list(&ed.items));
}

fn endStroke(s: *Stamp, ed: *Editor) void {
    const st = s.stroke orelse return;
    s.stroke = null;
    if (st.first_step) |first| ed.report("stamp", ed.doc.foldSteps(first));
}
