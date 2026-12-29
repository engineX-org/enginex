//! The Scene and Game views: the frame the render graph draws into an image of the panel's size,
//! shown in an ImGui panel, with the editor camera, grid, outlines, picking and moving on top.
const debug = @import("../debug.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const sokol = @import("sokol");
const std = @import("std");
const transform = @import("../transform.zig");
const c = ig.c;
const camera2d = @import("../camera2d/camera2d.zig");
const camera2d_overlay = @import("camera2d_overlay.zig");
const fields = @import("fields.zig");
const focus = @import("focus.zig");
const host_mod = @import("host.zig");
const ik_overlay = @import("ik_overlay.zig");
const joint_view = @import("joint_view.zig");
const state = @import("state.zig");
const steering_overlay = @import("steering_overlay.zig");

const Vec2 = m.Vec2;
const Editor = @import("Editor.zig");
const Shape = host_mod.Shape;
const Viewport = @This();
const Inspector = @import("Inspector.zig");

const col_collider = ig.col32(80, 220, 120, 230);
const col_trigger = ig.col32(255, 170, 60, 230);
const col_marker = ig.col32(200, 120, 255, 230);
const col_sprite = ig.col32(120, 190, 255, 200);
const col_select = ig.col32(255, 220, 60, 255);
const col_hover = ig.col32(255, 255, 255, 150);

cam: state.Camera = .{},
cam_move: focus.Move = .{},
cam_placed: bool = false,
scene: state.Panel = .{},
game: state.Panel = .{},
drag: ?state.Drag = null,
/// The scene view's last click, for cycling through what lies under one spot.
last_click: ig.ImVec2 = .{ .x = -100, .y = -100 },
cycle: usize = 0,
hovered_sid: ?u32 = null,
frame_when_settled: bool = false,

pub fn sceneView(v: *Viewport, ed: *Editor) void {
    c.igPushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, ig.v2(0, 0));
    const open = c.igBegin("Scene", null, c.ImGuiWindowFlags_NoScrollbar | c.ImGuiWindowFlags_NoScrollWithMouse);
    c.igPopStyleVar();
    if (!open) {
        v.scene.visible = false;
        c.igEnd();
        return;
    }
    defer c.igEnd();
    ed.tabs.bar(ed);
    const pos = c.igGetCursorScreenPos();
    const avail = c.igGetContentRegionAvail();
    if (avail.x < 8 or avail.y < 8) {
        v.scene.visible = false;
        return;
    }
    const settled = v.scene.visible and v.scene.size.x == avail.x and v.scene.size.y == avail.y;
    v.scene.pos = pos;
    v.scene.size = avail;
    v.scene.visible = true;
    if (v.frame_when_settled and settled) {
        v.frame_when_settled = false;
        v.frameSelected(ed);
    }
    if (comptime debug.compiled) {
        const host = ed.opts.boundHost();
        if (host.overlay) |f| {
            const d = debug.of(ed.doc.world());
            d.beginSceneView();
            defer d.endSceneView();
            f(host.ctx, ed.doc.world());
        }
    }
    ed.navigation.overlay(ed);
    joint_view.overlay(&ed.doc);
    steering_overlay.overlay(&ed.doc);
    camera2d_overlay.overlay(&ed.doc);
    ik_overlay.overlay(&ed.doc);
    ed.skel2d_editor.overlay(ed);
    if (comptime profile.has3d) ed.bonemap_editor.overlay(ed);
    if (profile.has3d and ed.is3d) return ed.view3d.draw(ed, pos, avail);
    if (!v.cam_placed) {
        v.cam_placed = true;
        v.placeCamera(ed);
    }

    const k = ed.dpi();
    ed.gx.requestView(1, .{
        .w = @intFromFloat(@round(avail.x * k)),
        .h = @intFromFloat(@round(avail.y * k)),
        .zoom_px = v.cam.zoom * k,
        .center = v.cam.center,
    });
    if (ed.gx.viewImage(1)) |img| {
        const flip = ed.gx.viewFlipped();
        c.igImageEx(ig.imageRef(img), avail, ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
    } else c.igDummy(avail);

    c.igSetCursorScreenPos(pos);
    _ = c.igInvisibleButton("##scene_input", avail, c.ImGuiButtonFlags_MouseButtonLeft | c.ImGuiButtonFlags_MouseButtonMiddle | c.ImGuiButtonFlags_MouseButtonRight);
    const hovered = c.igIsItemHovered(0);
    v.scene.hovered = hovered;

    if (c.igBeginDragDropTarget()) {
        if (c.igAcceptDragDropPayload("PREFAB", 0)) |pl| {
            if (ed.doc.editable()) {
                const mp = c.igGetMousePos();
                const at = v.scene.toWorld(v.cam, mp.x, mp.y);
                ed.addPrefab(ig.payloadPath(pl), if (ed.snapping()) snapped(at, ed.grid) else at);
            }
        }
        c.igEndDragDropTarget();
    }

    const io = ig.io();
    const mp = io.*.MousePos;
    const world_mouse = v.scene.toWorld(v.cam, mp.x, mp.y);

    if (hovered and io.*.MouseWheel != 0) {
        v.cam_move.cancel();
        const before = world_mouse;
        v.cam.zoom = std.math.clamp(v.cam.zoom * std.math.pow(f32, 1.12, io.*.MouseWheel), 0.01, 40);
        const after = v.scene.toWorld(v.cam, mp.x, mp.y);
        v.cam.center = v.cam.center.add(before.sub(after));
    }
    const space = c.igIsKeyDown(c.ImGuiKey_Space);
    if (c.igIsItemActive() and (c.igIsMouseDragging(c.ImGuiMouseButton_Middle, 0) or (space and c.igIsMouseDragging(c.ImGuiMouseButton_Left, 0)) or c.igIsMouseDragging(c.ImGuiMouseButton_Right, 0))) {
        const d = io.*.MouseDelta;
        v.cam_move.cancel();
        v.cam.center = v.cam.center.sub(.{ .x = d.x / v.cam.zoom, .y = d.y / v.cam.zoom });
    }

    var hits: std.ArrayList(state.Hit) = .empty;
    defer hits.deinit(ed.gpa);
    if (hovered) v.pickAll(ed, world_mouse, &hits);
    v.hovered_sid = if (hits.items.len > 0) hits.items[0].sid else null;

    const dl = c.igGetWindowDrawList();
    ed.skel2d_editor.hover(if (hovered) world_mouse else null);
    if (ed.skel2d_editor.busy()) {
        if (c.igIsMouseDown(c.ImGuiMouseButton_Left)) ed.skel2d_editor.mouseDrag(&ed.doc, world_mouse, v.cam.zoom) else ed.skel2d_editor.mouseUp(&ed.doc);
    } else if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !space and ed.skel2d_editor.mouseDown(.{ .doc = &ed.doc, .world = world_mouse, .zoom = v.cam.zoom, .more = io.*.KeyShift })) {
        v.last_click = mp;
    } else if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !space) {
        const close = @abs(mp.x - v.last_click.x) < 4 and @abs(mp.y - v.last_click.y) < 4;
        v.last_click = mp;
        if (hits.items.len == 0) {
            ed.doc.select(null);
            v.cycle = 0;
        } else {
            var idx: usize = 0;
            if (close) {
                v.cycle += 1;
                idx = v.cycle % hits.items.len;
            } else v.cycle = 0;
            const sid = hits.items[idx].sid;
            ed.doc.select(sid);
            ed.hierarchy.scroll_to = sid;
            if (ed.doc.editable()) v.beginDrag(ed, sid, world_mouse, mp);
        }
    }
    v.updateDrag(ed, world_mouse, mp);

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    c.ImDrawList_PushClipRect(dl, pos, ig.v2(pos.x + avail.x, pos.y + avail.y), true);
    defer c.ImDrawList_PopClipRect(dl);
    if (ed.show_grid) v.drawGrid(dl, ed.grid);
    if (ed.show_outlines) v.drawOutlines(ed, dl);
    v.drawPlaceholders(ed, dl);
    v.drawSelection(ed, dl);
    var tb: [96]u8 = undefined;
    const running: []const u8 = if (ed.doc.mode != .edit) "   (game running)" else "";
    const info = if (hovered)
        ig.labelf(&tb, "x {d:.0}  y {d:.0}   zoom {d:.0}%{s}", .{ world_mouse.x, world_mouse.y, v.cam.zoom * 100, running })
    else
        ig.labelf(&tb, "zoom {d:.0}%{s}", .{ v.cam.zoom * 100, running });
    c.ImDrawList_AddText(dl, ig.v2(pos.x + 8, pos.y + 6), ig.col32(255, 255, 255, 190), info.ptr);
}

pub fn gameView(v: *Viewport, ed: *const Editor) void {
    c.igPushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, ig.v2(0, 0));
    const open = c.igBegin("Game", null, c.ImGuiWindowFlags_NoScrollbar | c.ImGuiWindowFlags_NoScrollWithMouse);
    c.igPopStyleVar();
    if (!open) {
        v.game.visible = false;
        c.igEnd();
        return;
    }
    defer c.igEnd();
    const pos = c.igGetCursorScreenPos();
    const avail = c.igGetContentRegionAvail();
    if (avail.x < 8 or avail.y < 8) {
        v.game.visible = false;
        return;
    }
    v.game.pos = pos;
    v.game.size = avail;
    v.game.visible = true;
    const k = ed.dpi();
    ed.gx.requestView(0, .{ .w = @intFromFloat(@round(avail.x * k)), .h = @intFromFloat(@round(avail.y * k)) });
    if (ed.gx.viewImage(0)) |img| {
        const flip = ed.gx.viewFlipped();
        c.igImageEx(ig.imageRef(img), avail, ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
    } else c.igDummy(avail);
    v.game.hovered = c.igIsItemHovered(0);
}

fn placeCamera(v: *Viewport, ed: *Editor) void {
    var lo = Vec2{ .x = std.math.floatMax(f32), .y = std.math.floatMax(f32) };
    var hi = Vec2{ .x = -std.math.floatMax(f32), .y = -std.math.floatMax(f32) };
    var any = false;
    for (ed.items.items) |it| {
        var list: host_mod.ShapeList = .{};
        ed.doc.shapesOf(it.e, &list);
        for (list.slice()) |s| {
            const b = s.bounds();
            lo = .{ .x = @min(lo.x, b.pos.x), .y = @min(lo.y, b.pos.y) };
            hi = .{ .x = @max(hi.x, b.end().x), .y = @max(hi.y, b.end().y) };
            any = true;
        }
    }
    if (!any) return;
    v.cam.center = lo.add(hi).scale(0.5);
    const ext = hi.sub(lo);
    const zx = v.scene.size.x / @max(ext.x, 1);
    const zy = v.scene.size.y / @max(ext.y, 1);
    v.cam.zoom = std.math.clamp(@min(zx, zy) * 0.9, 0.05, 2);
    // Frame the first part of a long level, not the whole of it.
    if (v.cam.zoom < 0.25) {
        v.cam.zoom = 0.35;
        v.cam.center = .{ .x = lo.x + v.scene.size.x / 2 / v.cam.zoom, .y = (lo.y + hi.y) * 0.5 };
    }
}

/// Frames the selected entity like `focusEntity` with `fit`; does nothing without a selection.
pub fn frameSelected(v: *Viewport, ed: *Editor) void {
    const sid = ed.doc.selected orelse return;
    v.focusEntity(.{ .ed = ed, .sid = sid, .fit = true });
}

/// Pans the camera to entity `sid`. With `fit` it also zooms to fit the entity's bounds, or for a 2D
/// camera its rig (`camera2d.rigBounds`); without it the zoom stays. An entity with no bounds
/// is centred on its transform either way.
pub fn focusEntity(v: *Viewport, o: struct { ed: *Editor, sid: u32, fit: bool }) void {
    if (profile.has3d and o.ed.is3d) return o.ed.view3d.focus(o.ed, o.sid, o.fit);
    const f = o.ed.doc.focusOf(o.sid) orelse return;
    const view = Vec2{ .x = v.scene.size.x, .y = v.scene.size.y };
    const rig: ?m.Rect = if (o.ed.doc.entity(o.sid)) |e| camera2d.rigBounds(o.ed.doc.world(), e) else null;
    if (o.fit and rig != null) return focus.fit(v.cam, &v.cam_move, rig.?, view);
    if (o.fit and f.bounds != null) focus.fit(v.cam, &v.cam_move, f.bounds.?, view) else focus.centerOn(v.cam, &v.cam_move, f.center);
}

fn pickAll(v: *const Viewport, ed: *Editor, p: Vec2, out: *std.ArrayList(state.Hit)) void {
    const slack = 4 / v.cam.zoom;
    for (ed.items.items) |it| {
        var list: host_mod.ShapeList = .{};
        ed.doc.shapesOf(it.e, &list);
        var best: ?state.Hit = null;
        for (list.slice()) |s| {
            if (!s.hit(p, slack)) continue;
            const h: state.Hit = .{ .sid = it.sid, .z = s.z, .area = s.area() };
            if (best == null or h.area < best.?.area) best = h;
        }
        if (best) |h| out.append(ed.gpa, h) catch return;
    }
    std.mem.sort(state.Hit, out.items, {}, struct {
        fn before(_: void, a: state.Hit, b: state.Hit) bool {
            if (a.z != b.z) return a.z > b.z;
            if (a.area != b.area) return a.area < b.area;
            return a.sid > b.sid;
        }
    }.before);
}

fn beginDrag(v: *Viewport, ed: *Editor, sid: u32, world_mouse: Vec2, mp: ig.ImVec2) void {
    const doc = &ed.doc;
    const p: ?Vec2 = pos: {
        const e = doc.entity(sid) orelse break :pos null;
        const entry = doc.reg.indexOf(transform.Transform2D) orelse break :pos null;
        if (doc.isDerived(e, entry)) break :pos null;
        const b = doc.world().componentBytes(e, doc.reg.ids[entry]) orelse break :pos null;
        const loc = fields.locate(&doc.reg.entries[entry].fields, "pos") orelse break :pos null;
        var at: Vec2 = .{};
        @memcpy(std.mem.asBytes(&at), b[loc.offset..][0..8]);
        break :pos at;
    };
    const from = p orelse {
        ed.setStatus("#{d} gets its position from other values; edit them in the Inspector", .{sid});
        return;
    };
    v.drag = .{ .sid = sid, .grab = from.sub(world_mouse), .start_mouse = mp };
}

fn snapped(p: Vec2, step: f32) Vec2 {
    if (step <= 0) return p;
    return .{ .x = @round(p.x / step) * step, .y = @round(p.y / step) * step };
}

fn updateDrag(v: *Viewport, ed: *Editor, world_mouse: Vec2, mp: ig.ImVec2) void {
    const d = &(v.drag orelse return);
    if (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !ed.doc.editable()) {
        v.drag = null;
        ed.doc.closeEdit() catch |err| ed.console.err("move: {s}", .{@errorName(err)});
        return;
    }
    if (!d.started) {
        if (@abs(mp.x - d.start_mouse.x) < 3 and @abs(mp.y - d.start_mouse.y) < 3) return;
        d.started = true;
    }
    const to = world_mouse.add(d.grab);
    const target = if (ed.snapping()) snapped(to, ed.grid) else to;
    ed.doc.setPos(.{ .sid = d.sid, .pos = target, .merge = true }) catch |err| {
        ed.console.err("move: {s}", .{@errorName(err)});
        v.drag = null;
    };
}

fn toScreen(v: *const Viewport, w: Vec2) ig.ImVec2 {
    return v.scene.toScreen(v.cam, w);
}

fn drawGrid(v: *const Viewport, dl: *c.ImDrawList, grid: f32) void {
    const p = v.scene;
    var step = grid;
    if (step <= 0) return;
    while (step * v.cam.zoom < 10) step *= 2;
    const tl = p.toWorld(v.cam, p.pos.x, p.pos.y);
    const br = p.toWorld(v.cam, p.pos.x + p.size.x, p.pos.y + p.size.y);
    const minor = ig.col32(255, 255, 255, 18);
    const major = ig.col32(255, 255, 255, 40);
    var x = @floor(tl.x / step) * step;
    while (x <= br.x) : (x += step) {
        const a = v.toScreen(.{ .x = x, .y = tl.y });
        const b = v.toScreen(.{ .x = x, .y = br.y });
        const is_major = @mod(@round(x / step), 8) == 0;
        c.ImDrawList_AddLineEx(dl, a, b, if (x == 0) ig.col32(255, 90, 90, 90) else if (is_major) major else minor, 1);
    }
    var y = @floor(tl.y / step) * step;
    while (y <= br.y) : (y += step) {
        const a = v.toScreen(.{ .x = tl.x, .y = y });
        const b = v.toScreen(.{ .x = br.x, .y = y });
        const is_major = @mod(@round(y / step), 8) == 0;
        c.ImDrawList_AddLineEx(dl, a, b, if (y == 0) ig.col32(90, 255, 90, 90) else if (is_major) major else minor, 1);
    }
}

fn outline(v: *const Viewport, dl: *c.ImDrawList, s: Shape, col: u32, thickness: f32) void {
    switch (s.geom) {
        .rect => |r| c.ImDrawList_AddRectEx(dl, v.toScreen(r.pos), v.toScreen(r.end()), col, 0, thickness, 0),
        .circle => |ci| c.ImDrawList_AddCircleEx(dl, v.toScreen(ci.c), ci.r * v.cam.zoom, col, 24, thickness),
        .capsule => |cp| {
            const r = cp.r * v.cam.zoom;
            c.ImDrawList_AddCircleEx(dl, v.toScreen(cp.a), r, col, 20, thickness);
            c.ImDrawList_AddCircleEx(dl, v.toScreen(cp.b), r, col, 20, thickness);
            const dir = cp.b.sub(cp.a).normalized();
            const n = Vec2{ .x = -dir.y, .y = dir.x };
            const o = n.scale(cp.r);
            c.ImDrawList_AddLineEx(dl, v.toScreen(cp.a.add(o)), v.toScreen(cp.b.add(o)), col, thickness);
            c.ImDrawList_AddLineEx(dl, v.toScreen(cp.a.sub(o)), v.toScreen(cp.b.sub(o)), col, thickness);
        },
        .point => |p| {
            const q = v.toScreen(p);
            c.ImDrawList_AddLineEx(dl, ig.v2(q.x - 5, q.y), ig.v2(q.x + 5, q.y), col, thickness);
            c.ImDrawList_AddLineEx(dl, ig.v2(q.x, q.y - 5), ig.v2(q.x, q.y + 5), col, thickness);
        },
    }
}

fn visibleShape(v: *const Viewport, s: Shape) bool {
    const p = v.scene;
    const b = s.bounds();
    const a = v.toScreen(b.pos);
    const e = v.toScreen(b.end());
    return !(e.x < p.pos.x or a.x > p.pos.x + p.size.x or e.y < p.pos.y or a.y > p.pos.y + p.size.y);
}

fn drawOutlines(v: *const Viewport, ed: *Editor, dl: *c.ImDrawList) void {
    for (ed.items.items) |it| {
        var list: host_mod.ShapeList = .{};
        ed.doc.shapesOf(it.e, &list);
        for (list.slice()) |s| {
            if (!v.visibleShape(s)) continue;
            switch (s.kind) {
                .collider => v.outline(dl, s, col_collider, 1.0),
                .trigger => v.outline(dl, s, col_trigger, 1.0),
                .marker => v.outline(dl, s, col_marker, 1.0),
                .sprite => if (it.sid == v.hovered_sid) v.outline(dl, s, col_sprite, 1.0),
            }
        }
    }
}

/// Draws the crossed box and file name of a placeholder (an instance whose prefab did not load), centred on `at` in screen points.
pub fn placeholderMark(dl: *c.ImDrawList, at: ig.ImVec2, path: []const u8) void {
    const col = c.igColorConvertFloat4ToU32(Inspector.unread_col);
    const lo = ig.v2(at.x - placeholder_half, at.y - placeholder_half);
    const hi = ig.v2(at.x + placeholder_half, at.y + placeholder_half);
    c.ImDrawList_AddRectEx(dl, lo, hi, col, 0, 1.5, 0);
    c.ImDrawList_AddLineEx(dl, lo, hi, col, 1.5);
    c.ImDrawList_AddLineEx(dl, ig.v2(lo.x, hi.y), ig.v2(hi.x, lo.y), col, 1.5);
    var lb: [200]u8 = undefined;
    c.ImDrawList_AddText(dl, ig.v2(lo.x, hi.y + 3), col, ig.labelf(&lb, "{s} did not load", .{std.Io.Dir.path.basename(path)}).ptr);
}

/// Half the side of the box `placeholderMark` draws, in points.
pub const placeholder_half: f32 = 16;

fn drawPlaceholders(v: *const Viewport, ed: *Editor, dl: *c.ImDrawList) void {
    for (ed.items.items) |it| {
        const held = ed.doc.placeholderOf(it.e) orelse continue;
        var list: host_mod.ShapeList = .{};
        ed.doc.shapesOf(it.e, &list);
        if (list.len == 0 or !v.visibleShape(list.items[0])) continue;
        placeholderMark(dl, v.toScreen(list.items[0].bounds().center()), held.path);
    }
}

fn drawSelection(v: *const Viewport, ed: *Editor, dl: *c.ImDrawList) void {
    if (v.hovered_sid) |hs| {
        if (ed.doc.entity(hs)) |e| {
            var list: host_mod.ShapeList = .{};
            ed.doc.shapesOf(e, &list);
            for (list.slice()) |s| v.outline(dl, s, col_hover, 1.0);
        }
    }
    const e = ed.doc.selectedEntity() orelse return;
    var list: host_mod.ShapeList = .{};
    ed.doc.shapesOf(e, &list);
    for (list.slice()) |s| {
        v.outline(dl, s, col_select, 2.0);
        const b = s.bounds();
        const corners = [4]Vec2{ b.pos, .{ .x = b.end().x, .y = b.pos.y }, b.end(), .{ .x = b.pos.x, .y = b.end().y } };
        for (corners) |q| {
            const sp = v.toScreen(q);
            c.ImDrawList_AddRectFilled(dl, ig.v2(sp.x - 2.5, sp.y - 2.5), ig.v2(sp.x + 2.5, sp.y + 2.5), col_select);
        }
    }
}
