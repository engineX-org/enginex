//! The stamp tool of the Scene views. With a prefab file picked, a left click or drag places an
//! instance in each grid cell the pointer crosses, and with `shortcuts.Modifier.erase` held at
//! the press it deletes them instead. A cell is centred on a multiple of its side. In a 2D scene the
//! side is the grid step. In a 3D scene it is `cell3`, and `turns` turns the instances.
const ig = @import("ig.zig");
const keys = @import("shortcuts.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const scene3 = @import("scene3.zig");
const std = @import("std");
const c = ig.c;
const doc_mod = @import("doc.zig");

const Editor = @import("Editor.zig");
const Stamp = @This();
const Vec3 = m3.Vec3;

path_buf: [256]u8 = undefined,
path_len: usize = 0,
stroke: ?Stroke = null,
/// The side of a cell in a 3D scene, in metres. `pick` sets it from the prefab, and `setCell`
/// changes it until another prefab is picked. Kept for the session, not in a file.
cell3: f32 = 0,
follows: bool = true,
box: ?m3.Aabb = null,
waits_buf: [256]u8 = undefined,
waits_len: usize = 0,
/// Quarter turns about the up axis that the next instances get in a 3D scene.
turns: u2 = 0,

const Stroke = struct {
    erases: bool,
    parent: ?u32,
    last: Vec3,
    cell: ?Vec3 = null,
    first_step: ?doc_mod.Doc.StepSerial = null,
};

const max_samples: f32 = 4096;
pub const cell_min: f32 = 0.05;
pub const cell_max: f32 = 1000;

pub const col_place = ig.col32(255, 220, 60, 255);
pub const col_erase = ig.col32(255, 90, 90, 255);

/// The prefab file the tool places, or null while the select tool is on.
pub fn path(s: *const Stamp) ?[]const u8 {
    return if (s.path_len > 0) s.path_buf[0..s.path_len] else null;
}

/// Turns the tool on with the prefab file `file`, a path below the source folder, and the scatter
/// brush and the tile tools off. A stroke in progress ends first, as its own undo step. A file that
/// `Doc.checkStampable` refuses is not picked, and the tool stays as it was. A file other than the
/// picked one takes the turn back and sets the 3D cell: the larger of the width and the depth of
/// the prefab's models, rounded to the grid step of the 3D view and at least one step, or one step
/// for a prefab without a model. A streamed model that loads later sets the cell again, unless
/// `setCell` set it since.
pub fn pick(s: *Stamp, o: struct { ed: *Editor, file: []const u8 }) void {
    s.endStroke(o.ed);
    if (o.file.len == 0 or o.file.len > s.path_buf.len) return o.ed.console.err("stamp: the path {s} is empty or longer than {d} bytes", .{ o.file, s.path_buf.len });
    o.ed.doc.checkStampable(o.file) catch return;
    const held = if (s.path()) |cur| std.mem.eql(u8, cur, o.file) else false;
    @memcpy(s.path_buf[0..o.file.len], o.file);
    s.path_len = o.file.len;
    if (profile.has3d and !held) {
        s.turns = 0;
        s.follows = true;
        s.measure(o.ed);
    }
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

fn measure(s: *Stamp, ed: *Editor) void {
    const found = scene3.prefabBounds(.{ .doc = &ed.doc, .loaded = ed.run_assets, .path = s.path().? });
    s.box = found.box;
    const waits = found.waits orelse "";
    s.waits_len = if (waits.len <= s.waits_buf.len) waits.len else 0;
    @memcpy(s.waits_buf[0..s.waits_len], waits[0..s.waits_len]);
    if (!s.follows) return;
    const grid = ed.view3d.grid;
    const width = if (found.box) |b| @max(b.max.x - b.min.x, b.max.z - b.min.z) else 0;
    s.cell3 = std.math.clamp(@max(@round(width / grid), 1) * grid, cell_min, cell_max);
}

/// Sets the side of a cell of a 3D scene, in metres, as the toolbar field does.
pub fn setCell(s: *Stamp, metres: f32) void {
    s.cell3 = std.math.clamp(metres, cell_min, cell_max);
    s.follows = false;
}

/// The corners of the outline the 3D Scene view draws for the cell that holds `at`, on the ground
/// plane: the box of the prefab's models where an instance in that cell puts it, with the turn, or
/// the cell itself for a prefab without a loaded model. The first two corners are the front side,
/// along the -z axis of the piece.
pub fn outline(s: *const Stamp, at: Vec3) [4]Vec3 {
    const centre = cellOf(at, s.cell3);
    const h = s.cell3 * 0.5;
    const lo: Vec3 = if (s.box) |b| b.min else Vec3.v(-h, 0, -h);
    const hi: Vec3 = if (s.box) |b| b.max else Vec3.v(h, 0, h);
    var out = [4]Vec3{ Vec3.v(lo.x, 0, lo.z), Vec3.v(hi.x, 0, lo.z), Vec3.v(hi.x, 0, hi.z), Vec3.v(lo.x, 0, hi.z) };
    for (&out) |*corner| corner.* = centre.add(s.rot().rotate(corner.*));
    return out;
}

/// The side of a cell of the open scene, in world units.
pub fn side(s: *const Stamp, ed: *const Editor) f32 {
    return if (profile.has3d and ed.is3d) s.cell3 else ed.grid;
}

/// The turn the next instances of a 3D scene get: `turns` quarter turns about the up axis.
pub fn rot(s: *const Stamp) m3.Quat {
    return m3.Quat.axisAngle(Vec3.up, @as(f32, @floatFromInt(s.turns)) * std.math.pi * 0.5);
}

/// The line the Scene views show while the tool is on, written into `buf`; empty while it is off.
pub fn note(s: *const Stamp, o: struct { ed: *const Editor, buf: []u8 }) []const u8 {
    const file = s.path() orelse return "";
    var kb: [16]u8 = undefined;
    const name = std.Io.Dir.path.basename(file);
    if (!o.ed.is3d) return ig.labelf(o.buf, "   stamp {s} ({s} erases, {s} ends)", .{ name, keys.Modifier.erase.name(), keys.Shortcut.select_tool.label(&kb) });
    var tk: [16]u8 = undefined;
    return ig.labelf(o.buf, "   stamp {s}, {d:.2} m cells, turned {d} ({s} erases, {s} turns, {s} ends)", .{ name, s.cell3, @as(u32, s.turns) * 90, keys.Modifier.erase.name(), keys.Shortcut.stamp_turn.label(&tk), keys.Shortcut.select_tool.label(&kb) });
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
/// instance, or loses its instances when the stroke erases. The whole stroke is one undo step. An
/// instance of a 3D scene is turned by `rot` as it is at the frame that places it.
pub fn paint(s: *Stamp, o: struct { ed: *Editor, at: ?Vec3, hovered: bool }) void {
    const ed = o.ed;
    const file = s.path() orelse return;
    if (profile.has3d and s.waits_len > 0 and ed.run_assets.models.find(s.waits_buf[0..s.waits_len]) != null) s.measure(ed);
    if (s.stroke != null and (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !ed.doc.editable())) s.endStroke(ed);
    const p = o.at orelse return;
    if (s.stroke == null) {
        if (!o.hovered or !c.igIsMouseClicked(c.ImGuiMouseButton_Left) or !ed.doc.editable()) return;
        if (std.mem.eql(u8, file, ed.doc.activePath())) return ed.console.warn("stamp: {s} is the open file and cannot hold an instance of itself", .{file});
        const up = if (ed.doc.primaryEntity()) |e| ed.doc.parentOf(e) else null;
        s.stroke = .{ .erases = keys.Modifier.erase.held(), .parent = if (up) |e| ed.doc.sidOf(e) else null, .last = p };
    }
    const st = &s.stroke.?;
    const step = s.side(ed);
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
        ed.doc.stampPrefab(.{ .path = file, .parent = st.parent, .at = cells.items, .rot = s.rot(), .slack = slack });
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
