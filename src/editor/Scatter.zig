//! The scatter brush of the 3D Scene view. With one or more prefab files picked, a left click or
//! drag fills the brush with instances up to `density`, each on the model face below it with a
//! random prefab, scale and yaw. With `shortcuts.Modifier.erase` held at the press the stroke
//! deletes the instances of the picked prefabs inside the brush instead.
const ig = @import("ig.zig");
const keys = @import("shortcuts.zig");
const m3 = @import("../math3d.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const c = ig.c;
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const scene3 = @import("scene3.zig");

const Doc = doc_mod.Doc;
const Editor = @import("Editor.zig");
const Scatter = @This();
const Vec3 = m3.Vec3;

/// The picked prefab files, paths below the source folder.
paths: std.ArrayList([]u8) = .empty,
/// The brush is a sphere of this many metres around the point under the pointer.
radius: f32 = 2,
/// Instances per square metre of the brush's disc.
density: f32 = 0.5,
/// Each instance multiplies the scale of its prefab's root by a factor between these two.
scale_min: f32 = 0.8,
scale_max: f32 = 1.2,
random_yaw: bool = true,
align_to_normal: bool = false,
/// The same seed and the same stroke place the same instances.
seed: c_int = 1,
stroke: ?Stroke = null,

const Stroke = struct {
    erases: bool,
    parent: ?u32,
    last: Vec3,
    rng: std.Random.DefaultPrng,
    first_step: ?Doc.StepSerial = null,
};

const dab_spacing: f32 = 0.5;
const tries_per_instance = 8;

pub fn on(s: *const Scatter) bool {
    return s.paths.items.len > 0;
}

fn indexOf(s: *const Scatter, file: []const u8) ?usize {
    for (s.paths.items, 0..) |held, i| if (std.mem.eql(u8, held, file)) return i;
    return null;
}

pub fn holds(s: *const Scatter, file: []const u8) bool {
    return s.indexOf(file) != null;
}

/// Adds the prefab file `file`, a path below the source folder, to the picked ones, or takes it
/// out when it is one of them. The brush is on while a file is picked, and the stamp tool and the
/// tile tools end. A stroke in progress ends first, as its own undo step. A file that
/// `Doc.checkStampable` refuses and the open file are not picked.
pub fn toggle(s: *Scatter, o: struct { ed: *Editor, file: []const u8 }) void {
    const ed = o.ed;
    s.endStroke(ed);
    if (s.indexOf(o.file)) |i| return ed.gpa.free(s.paths.swapRemove(i));
    if (std.mem.eql(u8, o.file, ed.doc.activePath())) return ed.console.warn("scatter: {s} is the open file and cannot hold an instance of itself", .{o.file});
    ed.doc.checkStampable(o.file) catch return;
    const kept = ed.gpa.dupe(u8, o.file) catch |err| return ed.report("scatter", err);
    s.paths.append(ed.gpa, kept) catch |err| {
        ed.gpa.free(kept);
        return ed.report("scatter", err);
    };
    ed.stamp.stop(ed);
    ed.tile_paint.stop(ed);
}

/// Back to the select tool, with no prefab picked. A stroke in progress ends as its own undo step.
pub fn stop(s: *Scatter, ed: *Editor) void {
    s.endStroke(ed);
    s.deinit(ed.gpa);
}

pub fn deinit(s: *Scatter, gpa: std.mem.Allocator) void {
    for (s.paths.items) |held| gpa.free(held);
    s.paths.clearAndFree(gpa);
}

pub fn erasing(s: *const Scatter) bool {
    return if (s.stroke) |st| st.erases else keys.Modifier.erase.held();
}

/// The line the Scene view shows while the brush is on, written into `buf`; empty while it is off.
pub fn note(s: *const Scatter, buf: []u8) []const u8 {
    if (!s.on()) return "";
    var kb: [16]u8 = undefined;
    return ig.labelf(buf, "   scatter {d} prefab(s) ({s} erases, {s} ends)", .{ s.paths.items.len, keys.Modifier.erase.name(), keys.Shortcut.select_tool.label(&kb) });
}

pub fn instances(s: *const Scatter, ed: *Editor, out: *std.ArrayList(ecs.Entity)) doc_mod.Error!void {
    const w = ed.doc.world();
    for (ed.items.items) |it| {
        const link = w.get(scene.PrefabLink, it.e) orelse continue;
        if (s.holds(link.path)) try out.append(ed.gpa, it.e);
    }
}

pub fn capacity(s: *const Scatter) usize {
    const want = @round(s.density * std.math.pi * s.radius * s.radius);
    return if (s.density > 0) @intFromFloat(std.math.clamp(want, 1, 4096)) else 0;
}

/// One frame of the brush in the 3D Scene view; does nothing while no prefab is picked. `at` is the
/// model face under the pointer, or null when there is none. A left press with `hovered` starts a
/// stroke under the parent of the primary. The stroke paints at the press and again whenever the
/// pointer has moved half a radius. Painting adds instances at random places of the brush until it
/// holds `capacity` instances of the picked prefabs, and a stroke that erases deletes those
/// instances. The whole stroke is one undo step. An error ends the stroke.
pub fn paint(s: *Scatter, o: struct { ed: *Editor, at: ?scene3.Surface, hovered: bool }) doc_mod.Error!void {
    const ed = o.ed;
    const doc = &ed.doc;
    if (!s.on()) return;
    if (s.stroke != null and (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !doc.editable())) s.endStroke(ed);
    const centre = o.at orelse return;
    if (s.stroke) |held| {
        if (centre.pos.sub(held.last).length() < s.radius * dab_spacing) return;
    } else {
        if (!o.hovered or !c.igIsMouseClicked(c.ImGuiMouseButton_Left) or !doc.editable()) return;
        const up = if (doc.primaryEntity()) |e| doc.parentOf(e) else null;
        const root: ?u32 = if (doc.isPrefabTab()) doc_mod.prefab_root_id else null;
        const start = [2]f32{ centre.pos.x, centre.pos.z };
        s.stroke = .{
            .erases = keys.Modifier.erase.held(),
            .parent = if (up) |e| doc.sidOf(e) else root,
            .last = centre.pos,
            .rng = .init(std.hash.Wyhash.hash(@as(u32, @bitCast(s.seed)), std.mem.asBytes(&start))),
        };
    }
    errdefer s.endStroke(ed);
    const st = &s.stroke.?;
    st.last = centre.pos;
    const before = doc.lastStep();
    const at = [1]Vec3{centre.pos};
    if (st.erases) {
        for (s.paths.items) |file| try doc.eraseStamps(.{ .path = file, .parent = st.parent, .at = &at, .slack = s.radius });
    } else {
        var there: std.ArrayList(u32) = .empty;
        defer there.deinit(ed.gpa);
        for (s.paths.items) |file| try doc.stampsAt(.{ .path = file, .parent = st.parent, .at = &at, .slack = s.radius, .out = &there });
        const need = s.capacity() -| there.items.len;
        var own: std.ArrayList(ecs.Entity) = .empty;
        defer own.deinit(ed.gpa);
        try s.instances(ed, &own);
        var placed: std.ArrayList(Doc.Scattered) = .empty;
        defer placed.deinit(ed.gpa);
        const rnd = st.rng.random();
        const lo = @min(s.scale_min, s.scale_max);
        const hi = @max(s.scale_min, s.scale_max);
        for (0..need * tries_per_instance) |_| {
            if (placed.items.len == need) break;
            const reach = s.radius * @sqrt(rnd.float(f32));
            const angle = std.math.tau * rnd.float(f32);
            const file = s.paths.items[rnd.uintLessThan(usize, s.paths.items.len)];
            const factor = lo + (hi - lo) * rnd.float(f32);
            const yaw = m3.Quat.axisAngle(Vec3.up, if (s.random_yaw) std.math.tau * rnd.float(f32) else 0);
            const spot = centre.pos.add(.{ .x = @cos(angle) * reach, .z = @sin(angle) * reach });
            const face = scene3.Surface.below(.{ .doc = doc, .items = ed.items.items, .at = spot, .above = s.radius, .skip = own.items }) orelse continue;
            if (face.pos.sub(centre.pos).length() > s.radius) continue;
            try placed.append(ed.gpa, .{ .path = file, .pos = face.pos, .rot = if (s.align_to_normal) face.upright(yaw) else yaw, .scale = factor });
        }
        try doc.scatterPrefabs(.{ .parent = st.parent, .at = placed.items });
    }
    const now = doc.lastStep();
    if (std.meta.eql(now, before)) return;
    if (st.first_step == null) st.first_step = now;
    try doc.list(&ed.items);
}

fn endStroke(s: *Scatter, ed: *Editor) void {
    const st = s.stroke orelse return;
    s.stroke = null;
    if (st.first_step) |first| ed.report("scatter", ed.doc.foldSteps(first));
}

pub fn toolbar(s: *Scatter, ed: *Editor) void {
    var lb: [300]u8 = undefined;
    const label = if (s.on()) ig.labelf(&lb, "Scatter: {d}###tool_scatter", .{s.paths.items.len}) else ig.labelf(&lb, "Scatter###tool_scatter", .{});
    if (s.on()) c.igPushStyleColor(c.ImGuiCol_Button, c.igGetColorU32(c.ImGuiCol_ButtonActive));
    const pressed = c.igButton(label.ptr);
    if (s.on()) c.igPopStyleColor();
    if (pressed) _ = c.igOpenPopup("scatter_brush", 0);
    if (c.igIsItemHovered(0)) {
        var tb: [300]u8 = undefined;
        var kb: [32]u8 = undefined;
        c.igSetTooltip(ig.labelf(&tb, "Pick prefabs, then click or drag over the models of the Scene view to scatter instances on them. Hold {s} to erase. {s}, Select or a gizmo tool ends it.", .{ keys.Modifier.erase.name(), keys.Shortcut.select_tool.label(&kb) }).ptr);
    }
    if (!c.igBeginPopup("scatter_brush", 0)) return;
    defer c.igEndPopup();
    c.igSeparatorText("Prefabs");
    for (ed.assets.collect(ed, .scenes)) |p| {
        if (std.mem.eql(u8, p, ed.doc.activePath())) continue;
        var picked = s.holds(p);
        if (c.igCheckbox(ig.labelf(&lb, "{s}", .{p}).ptr, &picked)) s.toggle(.{ .ed = ed, .file = p });
    }
    c.igSeparatorText("Brush");
    c.igSetNextItemWidth(120);
    _ = c.igDragFloatEx("Radius (m)", &s.radius, 0.05, 0.1, 100, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
    c.igSetNextItemWidth(120);
    _ = c.igDragFloatEx("Density (per m2)", &s.density, 0.01, 0, 100, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
    c.igSetNextItemWidth(120);
    _ = c.igDragFloatEx("Smallest scale", &s.scale_min, 0.01, 0.01, 100, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
    c.igSetNextItemWidth(120);
    _ = c.igDragFloatEx("Largest scale", &s.scale_max, 0.01, 0.01, 100, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
    _ = c.igCheckbox("Random turn", &s.random_yaw);
    _ = c.igCheckbox("Align to the surface", &s.align_to_normal);
    c.igSetNextItemWidth(120);
    _ = c.igInputIntEx("Seed", &s.seed, 1, 10, 0);
}
