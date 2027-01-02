const camera2d = @import("../camera2d/camera2d.zig");
const camera3d = @import("../camera3d.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const scene3 = @import("scene3.zig");
const tr = @import("../transform.zig");
const c = ig.c;

const CameraPreview = @This();
const Editor = @import("Editor.zig");

on: bool = false,
/// The scene id of the camera picked for the active tab. Null shows the default: the camera the game
/// shows, or the first camera of the scene. `Tabs` keeps the pick of each other tab.
pick: ?u32 = null,
/// The camera the last frame of the Scene view was drawn from, and where its picture was. Null when the
/// frame was drawn from the editor camera.
shown: ?Shown = null,

pub const Shown = struct {
    sid: u32,
    /// The picture in window points, without the bars.
    pos: ig.ImVec2,
    size: ig.ImVec2,
};

pub const Lens = union(enum) {
    solid: gfx.View3D,
    flat: gfx.OutputView,

    /// The view of the camera on entity `sid` where its transform puts it now: a `Camera3D` in a 3D scene,
    /// a `Camera2D` in a 2D scene. Null when the entity is gone or holds no such camera.
    pub fn of(ed: *Editor, sid: u32) ?Lens {
        const e = ed.doc.entity(sid) orelse return null;
        const w = ed.doc.world();
        if (profile.has3d and ed.is3d) {
            const cam = w.get(camera3d.Camera3D, e) orelse return null;
            return .{ .solid = cam.view(scene3.worldOf(w, e) orelse return null) };
        }
        const cam = w.get(camera2d.Camera2D, e) orelse return null;
        const g = tr.computeWorld2D(w, e) orelse return null;
        return .{ .flat = .{ .center = camera2d.rigPose(w, e) orelse g.pos, .zoom = cam.zoom, .mask = cam.mask } };
    }
};

pub const Picture = struct {
    pos: ig.ImVec2,
    size: ig.ImVec2,
    /// Pixels of the picture per canvas unit.
    scale: f32,
};

pub const Held = struct { sid: u32, view: Lens };

/// The scene id of the camera the preview shows: the picked one, or the default when none is picked. A
/// pick that is gone goes back to the default, with a line in the Console. Null when the scene has no
/// camera. Call it after the document listed `Editor.items`.
pub fn camera(p: *CameraPreview, ed: *Editor) ?u32 {
    if (p.pick) |sid| {
        if (Lens.of(ed, sid) != null) return sid;
        p.pick = null;
        ed.console.warn("Preview: the picked camera #{d} is gone, so the pick is the scene's default camera again", .{sid});
    }
    const w = ed.doc.world();
    const live: ?ecs.Entity = if (profile.has3d and ed.is3d)
        (if (w.resource(camera3d.CameraBrain3D)) |b| b.live else null)
    else if (w.resource(camera2d.CameraBrain2D)) |b| b.outputs[0].live else null;
    var first: ?u32 = null;
    for (ed.items.items) |it| {
        if (Lens.of(ed, it.sid) == null) continue;
        if (live != null and live.?.eql(it.e)) return it.sid;
        if (first == null) first = it.sid;
    }
    return first;
}

/// Starts the preview's part of a Scene view frame: the camera this frame is drawn from, or null for
/// the editor camera. Preview turns itself off, with a line in the Console, in a scene with no camera.
pub fn begin(p: *CameraPreview, ed: *Editor) ?Held {
    p.shown = null;
    ed.gx.requestView(gfx.preview_view_set, .{ .draw = false });
    if (!p.on) return null;
    const sid = p.camera(ed) orelse {
        p.on = false;
        ed.console.warn("Preview is off: the scene has no camera", .{});
        return null;
    };
    return .{ .sid = sid, .view = Lens.of(ed, sid) orelse return null };
}

/// Draws the picture of `held` in place of the Scene view's own, in the panel at `pos` that is `avail`
/// points large, and asks for the picture of the next frame. The picture has the shape of the canvas in
/// the game's window, without the bars a view policy that keeps its shape leaves there, and is as large
/// as fits, in the middle of the panel.
pub fn draw(p: *CameraPreview, o: struct { ed: *Editor, held: Held, pos: ig.ImVec2, avail: ig.ImVec2 }) Picture {
    const ed = o.ed;
    const game = ed.gx.viewRequest(gfx.game_view_set);
    const window = ed.gx.view_policy.fit(.{ .w = game.w, .h = game.h });
    const gw: f32 = @floatFromInt(@max(window.w, 1));
    const gh: f32 = @floatFromInt(@max(window.h, 1));
    const k = ed.dpi();
    const fit = @min(o.avail.x / gw, o.avail.y / gh);
    const size = ig.v2(@round(gw * fit * k) / k, @round(gh * fit * k) / k);
    const pos = ig.v2(@round((o.pos.x + (o.avail.x - size.x) * 0.5) * k) / k, @round((o.pos.y + (o.avail.y - size.y) * 0.5) * k) / k);
    const px: m.Size = .{ .w = @intFromFloat(@round(size.x * k)), .h = @intFromFloat(@round(size.y * k)) };
    ed.gx.requestView(gfx.scene_view_set, .{ .draw = false });
    ed.gx.requestView(gfx.preview_view_set, .{
        .w = px.w,
        .h = px.h,
        .view3d = if (o.held.view == .solid) o.held.view.solid else null,
        .view2d = if (o.held.view == .flat) o.held.view.flat else null,
    });
    const dl = c.igGetWindowDrawList();
    c.igDummy(o.avail);
    c.ImDrawList_AddRectFilled(dl, o.pos, ig.v2(o.pos.x + o.avail.x, o.pos.y + o.avail.y), ig.col32(0, 0, 0, 255));
    if (ed.gx.viewImage(gfx.preview_view_set)) |img| {
        const flip = ed.gx.viewFlipped();
        c.ImDrawList_AddImageEx(dl, ig.imageRef(img), pos, ig.v2(pos.x + size.x, pos.y + size.y), ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1), ig.col32(255, 255, 255, 255));
    }
    p.shown = .{ .sid = o.held.sid, .pos = pos, .size = size };
    return .{ .pos = pos, .size = size, .scale = ed.gx.view_policy.fit(px).scale };
}

fn rowName(ed: *Editor, it: doc_mod.Doc.Item) []const u8 {
    return if (ed.doc.world().get(scene.Name, it.e)) |name| name.str else "";
}

/// The widest the camera list of the toolbar gets, in points. A list of longer names is cut there and its
/// tooltip starts with the whole name of the camera it shows.
pub const picker_max_width: f32 = 280;

pub fn picker(p: *CameraPreview, ed: *Editor) void {
    var nb: [120]u8 = undefined;
    var shown: [:0]const u8 = "no camera";
    if (p.camera(ed)) |sid| {
        for (ed.items.items) |it| {
            if (it.sid == sid) shown = ig.labelf(&nb, "{s} #{d}", .{ rowName(ed, it), sid });
        }
    }
    var widest = c.igCalcTextSize(shown.ptr).x;
    for (ed.items.items) |it| {
        if (Lens.of(ed, it.sid) == null) continue;
        var rb: [120]u8 = undefined;
        widest = @max(widest, c.igCalcTextSize(ig.labelf(&rb, "{s} #{d}", .{ rowName(ed, it), it.sid }).ptr).x);
    }
    const fitted = widest + 2 * c.igGetStyle().*.FramePadding.x + c.igGetFrameHeight();
    c.igSetNextItemWidth(@min(fitted, picker_max_width));
    const open = c.igBeginCombo("##preview_camera", shown.ptr, 0);
    ed.menu_marks.mark("preview_camera", .{});
    if (c.igIsItemHovered(0)) {
        const about = "The camera Preview shows. It starts as the camera the game shows, or the first camera of the scene. Each tab keeps its own.";
        if (fitted > picker_max_width) c.igSetTooltip("%s\n" ++ about, shown.ptr) else c.igSetTooltip(about);
    }
    if (!open) return;
    p.rows(ed);
    c.igEndCombo();
}

pub fn rows(p: *CameraPreview, ed: *Editor) void {
    const current = p.camera(ed);
    for (ed.items.items) |it| {
        if (Lens.of(ed, it.sid) == null) continue;
        var lb: [140]u8 = undefined;
        if (c.igSelectableEx(ig.labelf(&lb, "{s} #{d}###preview_camera{d}", .{ rowName(ed, it), it.sid, it.sid }).ptr, current != null and current.? == it.sid, 0, ig.v2(0, 0))) p.pick = it.sid;
        ed.menu_marks.mark("preview_camera:{d}", .{it.sid});
    }
}

/// Why Align camera to view cannot run now, as the tooltip of its menu entry says it, or null when it can.
pub fn alignRefusal(p: *CameraPreview, ed: *Editor) ?[:0]const u8 {
    if (!ed.doc.editable()) return "The scene cannot be edited now.";
    const sid = p.camera(ed) orelse return "The scene has no camera.";
    const e = ed.doc.entity(sid) orelse return "The scene has no camera.";
    if (ed.doc.locked(e)) return "The camera is locked. Unlock it in the Hierarchy.";
    const placed = if (profile.has3d and ed.is3d) camera3d.rigPose(ed.doc.world(), e) != null else camera2d.rigPlaces(ed.doc.world(), e);
    if (placed) return "A camera rig places this camera. Change the values of the rig in the Inspector.";
    return null;
}

/// Moves the camera of the preview to where the editor camera of the Scene view looks from, as one undo
/// step: in a 3D scene its world position and rotation become the editor camera's, in a 2D scene its
/// world position becomes the point in the middle of the editor camera's view. The camera keeps its
/// scale, its lens and its zoom. `error.IsDerived` while `alignRefusal` gives a reason.
pub fn alignToView(p: *CameraPreview, ed: *Editor) doc_mod.Error!void {
    const doc = &ed.doc;
    if (p.alignRefusal(ed) != null) return error.IsDerived;
    const sid = p.camera(ed) orelse return error.NoSuchEntity;
    const e = doc.entity(sid) orelse return error.NoSuchEntity;
    const w = doc.world();
    try doc.closeEdit();
    if (profile.has3d and ed.is3d) {
        var t = (w.get(tr.Transform3D, e) orelse return error.LacksComponent).*;
        const was = scene3.worldOf(w, e) orelse return error.LacksComponent;
        const local = (tr.GlobalTransform3D{ .pos = ed.view3d.cam.eye, .rot = ed.view3d.cam.rot(), .scale = was.scale }).relativeTo(scene3.parentWorld(w, e));
        t.pos = local.pos;
        t.rot = local.rot;
        try doc.setTransform3D(.{ .sid = sid, .t = t, .label = "Align to view" });
    } else {
        var t = (w.get(tr.Transform2D, e) orelse return error.LacksComponent).*;
        var at = tr.computeWorld2D(w, e) orelse return error.LacksComponent;
        at.pos = ed.viewport.cam.center;
        const parent: tr.GlobalTransform2D = if (doc.parentOf(e)) |par| tr.computeWorld2D(w, par) orelse .{} else .{};
        t.pos = at.relativeTo(parent).pos;
        try doc.setTransform2D(.{ .sid = sid, .t = t, .label = "Align to view" });
    }
    try doc.closeEdit();
}
