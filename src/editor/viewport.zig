//! The Scene and Game views: the frame the render graph draws into an image of the panel's size,
//! shown in an ImGui panel, with the editor camera, grid, outlines, picking and moving on top.
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const scene = @import("../scene/scene.zig");
const sokol = @import("sokol");
const std = @import("std");
const transform = @import("../transform.zig");
const c = ig.c;
const console = @import("console.zig");
const fields = @import("fields.zig");
const focus = @import("focus.zig");
const host_mod = @import("host.zig");
const ik_overlay = @import("ik_overlay.zig");
const joint_view = @import("joint_view.zig");
const navigation = @import("navigation.zig");
const panels = @import("panels.zig");
const skel2d_editor = @import("skel2d_editor.zig");
const state = @import("state.zig");
const steering_overlay = @import("steering_overlay.zig");
const view3d = @import("view3d.zig");
const bonemap_editor = if (profile.has3d) @import("bonemap_editor.zig") else struct {};

const Vec2 = m.Vec2;
const Editor = state.Editor;
const Shape = host_mod.Shape;

const col_collider = ig.col32(80, 220, 120, 230);
const col_trigger = ig.col32(255, 170, 60, 230);
const col_marker = ig.col32(200, 120, 255, 230);
const col_sprite = ig.col32(120, 190, 255, 200);
const col_select = ig.col32(255, 220, 60, 255);
const col_hover = ig.col32(255, 255, 255, 150);

const dpi = ig.dpi;

pub fn sceneView(ed: *Editor) void {
    c.igPushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, ig.v2(0, 0));
    const open = c.igBegin("Scene", null, c.ImGuiWindowFlags_NoScrollbar | c.ImGuiWindowFlags_NoScrollWithMouse);
    c.igPopStyleVar();
    if (!open) {
        ed.scene.visible = false;
        c.igEnd();
        return;
    }
    defer c.igEnd();
    tabBar(ed);
    const pos = c.igGetCursorScreenPos();
    const avail = c.igGetContentRegionAvail();
    if (avail.x < 8 or avail.y < 8) {
        ed.scene.visible = false;
        return;
    }
    ed.scene.pos = pos;
    ed.scene.size = avail;
    ed.scene.visible = true;
    hostOverlay(ed);
    navigation.overlay(ed);
    joint_view.overlay(ed);
    steering_overlay.overlay(ed);
    ik_overlay.overlay(ed);
    skel2d_editor.overlay(ed);
    if (comptime profile.has3d) bonemap_editor.overlay(ed);
    if (profile.has3d and ed.is3d) return view3d.draw(ed, pos, avail);
    if (!ed.cam_placed) {
        ed.cam_placed = true;
        placeCamera(ed);
    }

    const k = dpi();
    gfx.requestView(1, .{
        .w = @intFromFloat(@round(avail.x * k)),
        .h = @intFromFloat(@round(avail.y * k)),
        .zoom_px = ed.cam.zoom * k,
        .center = ed.cam.center,
    });
    if (gfx.viewImage(1)) |v| {
        const flip = gfx.viewFlipped();
        c.igImageEx(ig.imageRef(v), avail, ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
    } else c.igDummy(avail);

    c.igSetCursorScreenPos(pos);
    _ = c.igInvisibleButton("##scene_input", avail, c.ImGuiButtonFlags_MouseButtonLeft | c.ImGuiButtonFlags_MouseButtonMiddle | c.ImGuiButtonFlags_MouseButtonRight);
    const hovered = c.igIsItemHovered(0);
    ed.scene.hovered = hovered;

    // Dropping a prefab from the Assets panel puts it under the cursor.
    if (c.igBeginDragDropTarget()) {
        if (c.igAcceptDragDropPayload("PREFAB", 0)) |pl| {
            if (ed.doc.editable()) {
                const mp = c.igGetMousePos();
                panels.addPrefab(ed, panels.payloadPath(pl), snapped(.{ .ed = ed, .p = ed.scene.toWorld(ed.cam, mp.x, mp.y) }));
            }
        }
        c.igEndDragDropTarget();
    }

    const io = ig.io();
    const mp = io.*.MousePos;
    const world_mouse = ed.scene.toWorld(ed.cam, mp.x, mp.y);

    // ---- camera: wheel zooms around the cursor, middle button or Space+left drags
    if (hovered and io.*.MouseWheel != 0) {
        ed.cam_move.cancel();
        const before = world_mouse;
        ed.cam.zoom = std.math.clamp(ed.cam.zoom * std.math.pow(f32, 1.12, io.*.MouseWheel), 0.01, 40);
        const after = ed.scene.toWorld(ed.cam, mp.x, mp.y);
        ed.cam.center = ed.cam.center.add(before.sub(after));
    }
    const space = c.igIsKeyDown(c.ImGuiKey_Space);
    if (c.igIsItemActive() and (c.igIsMouseDragging(c.ImGuiMouseButton_Middle, 0) or (space and c.igIsMouseDragging(c.ImGuiMouseButton_Left, 0)) or c.igIsMouseDragging(c.ImGuiMouseButton_Right, 0))) {
        const d = io.*.MouseDelta;
        ed.cam_move.cancel();
        ed.cam.center = ed.cam.center.sub(.{ .x = d.x / ed.cam.zoom, .y = d.y / ed.cam.zoom });
    }

    // ---- what is under the cursor
    var hits: std.ArrayList(state.Hit) = .empty;
    defer hits.deinit(ed.gpa);
    if (hovered) pickAll(ed, world_mouse, &hits);
    ed.hovered_sid = if (hits.items.len > 0) hits.items[0].sid else null;

    // ---- click selects (and cycles through what lies under the same spot), drag moves
    const dl = c.igGetWindowDrawList();
    skel2d_editor.hover(if (hovered) world_mouse else null);
    if (skel2d_editor.busy()) {
        if (c.igIsMouseDown(c.ImGuiMouseButton_Left)) skel2d_editor.mouseDrag(&ed.doc, world_mouse, ed.cam.zoom) else skel2d_editor.mouseUp(&ed.doc);
    } else if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !space and skel2d_editor.mouseDown(.{ .doc = &ed.doc, .world = world_mouse, .zoom = ed.cam.zoom, .more = io.*.KeyShift })) {
        ed.last_click = mp;
    } else if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !space) {
        const close = @abs(mp.x - ed.last_click.x) < 4 and @abs(mp.y - ed.last_click.y) < 4;
        ed.last_click = mp;
        if (hits.items.len == 0) {
            ed.doc.select(null);
            ed.cycle = 0;
        } else {
            var idx: usize = 0;
            if (close) {
                ed.cycle += 1;
                idx = ed.cycle % hits.items.len;
            } else ed.cycle = 0;
            const sid = hits.items[idx].sid;
            ed.doc.select(sid);
            ed.scroll_hierarchy_to = sid;
            if (ed.doc.editable()) beginDrag(ed, sid, world_mouse, mp);
        }
    }
    updateDrag(ed, world_mouse, mp);

    // ---- overlays
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    c.ImDrawList_PushClipRect(dl, pos, ig.v2(pos.x + avail.x, pos.y + avail.y), true);
    defer c.ImDrawList_PopClipRect(dl);
    if (ed.show_grid) drawGrid(ed, dl);
    if (ed.show_outlines) drawOutlines(ed, dl);
    drawSelection(ed, dl);
    var tb: [96]u8 = undefined;
    const running: []const u8 = if (ed.doc.mode != .edit) "   (game running)" else "";
    const info = if (hovered)
        ig.labelf(&tb, "x {d:.0}  y {d:.0}   zoom {d:.0}%{s}", .{ world_mouse.x, world_mouse.y, ed.cam.zoom * 100, running })
    else
        ig.labelf(&tb, "zoom {d:.0}%{s}", .{ ed.cam.zoom * 100, running });
    c.ImDrawList_AddText(dl, ig.v2(pos.x + 8, pos.y + 6), ig.col32(255, 255, 255, 190), info.ptr);
}

fn hostOverlay(ed: *Editor) void {
    if (comptime !debug.compiled) return;
    const host = ed.opts.boundHost();
    const f = host.overlay orelse return;
    debug.scene_view_only = true;
    defer debug.scene_view_only = false;
    f(host.ctx, ed.doc.world());
}

pub fn gameView(ed: *Editor) void {
    c.igPushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, ig.v2(0, 0));
    const open = c.igBegin("Game", null, c.ImGuiWindowFlags_NoScrollbar | c.ImGuiWindowFlags_NoScrollWithMouse);
    c.igPopStyleVar();
    if (!open) {
        ed.game.visible = false;
        c.igEnd();
        return;
    }
    defer c.igEnd();
    const pos = c.igGetCursorScreenPos();
    const avail = c.igGetContentRegionAvail();
    if (avail.x < 8 or avail.y < 8) {
        ed.game.visible = false;
        return;
    }
    ed.game.pos = pos;
    ed.game.size = avail;
    ed.game.visible = true;
    const k = dpi();
    gfx.requestView(0, .{ .w = @intFromFloat(@round(avail.x * k)), .h = @intFromFloat(@round(avail.y * k)) });
    if (gfx.viewImage(0)) |v| {
        const flip = gfx.viewFlipped();
        c.igImageEx(ig.imageRef(v), avail, ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
    } else c.igDummy(avail);
    ed.game.hovered = c.igIsItemHovered(0);
}

fn placeCamera(ed: *Editor) void {
    // Start where the scene's entities are.
    var lo = Vec2{ .x = std.math.floatMax(f32), .y = std.math.floatMax(f32) };
    var hi = Vec2{ .x = -std.math.floatMax(f32), .y = -std.math.floatMax(f32) };
    var any = false;
    for (ed.items.items) |it| {
        var list: host_mod.ShapeList = .{};
        shapesOf(ed, it.e, &list);
        for (list.slice()) |s| {
            const b = s.bounds();
            lo = .{ .x = @min(lo.x, b.pos.x), .y = @min(lo.y, b.pos.y) };
            hi = .{ .x = @max(hi.x, b.end().x), .y = @max(hi.y, b.end().y) };
            any = true;
        }
    }
    if (!any) return;
    ed.cam.center = lo.add(hi).scale(0.5);
    const ext = hi.sub(lo);
    const zx = ed.scene.size.x / @max(ext.x, 1);
    const zy = ed.scene.size.y / @max(ext.y, 1);
    ed.cam.zoom = std.math.clamp(@min(zx, zy) * 0.9, 0.05, 2);
    // Frame the first part of a long level, not the whole of it.
    if (ed.cam.zoom < 0.25) {
        ed.cam.zoom = 0.35;
        ed.cam.center = .{ .x = lo.x + ed.scene.size.x / 2 / ed.cam.zoom, .y = (lo.y + hi.y) * 0.5 };
    }
}

/// Moves the camera to the selected entity and zooms to fit it (F, double click in the Hierarchy).
pub fn frameSelected(ed: *Editor) void {
    const sid = ed.doc.selected orelse return;
    focusEntity(.{ .ed = ed, .sid = sid, .fit = true });
}

/// Pans the camera to entity `sid`. With `fit` it also zooms to fit the entity's bounds; without it
/// the zoom stays. An entity with no bounds is centred on its transform either way.
pub fn focusEntity(o: struct { ed: *Editor, sid: u32, fit: bool }) void {
    if (profile.has3d and o.ed.is3d) return view3d.focus(o.ed, o.sid, o.fit);
    const f = o.ed.doc.focusOf(o.sid) orelse return;
    const view = Vec2{ .x = o.ed.scene.size.x, .y = o.ed.scene.size.y };
    if (o.fit and f.bounds != null) focus.fit(o.ed.cam, &o.ed.cam_move, f.bounds.?, view) else focus.centerOn(o.ed.cam, &o.ed.cam_move, f.center);
}

/// The tabs over the Scene view: one per open file. Clicking one switches to it (next frame), the
/// cross closes a prefab or scene tab.
fn tabBar(ed: *Editor) void {
    const doc = &ed.doc;
    if (!c.igBeginTabBar("##scene_tabs", c.ImGuiTabBarFlags_AutoSelectNewTabs | c.ImGuiTabBarFlags_FittingPolicyScroll)) return;
    defer c.igEndTabBar();
    const n = doc.tabCount();
    for (0..n) |i| {
        var lb: [200]u8 = undefined;
        const path = doc.tabPath(i);
        const label = ig.labelf(&lb, "{s}{s}###tab{d}", .{ std.Io.Dir.path.basename(path), if (doc.tabDirty(i)) "*" else "", i });
        var keep_open = true;
        var flags: c.ImGuiTabItemFlags = 0;
        if (ed.tab_sync and i == doc.active_tab) flags |= c.ImGuiTabItemFlags_SetSelected;
        const close_flag = if (i == 0) null else &keep_open;
        if (c.igBeginTabItem(label.ptr, close_flag, flags)) {
            if (i != doc.active_tab and !ed.tab_sync) ed.tab_switch = i;
            c.igEndTabItem();
        }
        if (c.igIsItemHovered(0)) {
            var tb: [200]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}{s}", .{ path, if (doc.tabKind(i) == .prefab) "  (scene file: one instance, Ctrl+S writes the file)" else "" }).ptr);
        }
        if (!keep_open) ed.tab_close = i;
    }
    ed.tab_sync = false;
}

// ---------------------------------------------------------------------------- shapes and picking

/// The outlines of an entity: what the game says, else a point at its transform.
pub fn shapesOf(ed: *Editor, e: ecs.Entity, out: *host_mod.ShapeList) void {
    ed.doc.shapesOf(e, out);
}

fn pickAll(ed: *Editor, p: Vec2, out: *std.ArrayList(state.Hit)) void {
    const slack = 4 / ed.cam.zoom;
    for (ed.items.items) |it| {
        var list: host_mod.ShapeList = .{};
        shapesOf(ed, it.e, &list);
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

// ---------------------------------------------------------------------------- moving

fn transformPos(ed: *Editor, sid: u32) ?Vec2 {
    const doc = &ed.doc;
    const e = doc.entity(sid) orelse return null;
    const entry = doc.reg.indexOf(transform.Transform2D) orelse return null;
    if (doc.isDerived(e, entry)) return null;
    const b = doc.world().componentBytes(e, doc.reg.ids[entry]) orelse return null;
    const loc = fields.locate(&doc.reg.entries[entry].fields, "pos") orelse return null;
    var p: Vec2 = undefined;
    @memcpy(std.mem.asBytes(&p), b[loc.offset..][0..8]);
    return p;
}

fn beginDrag(ed: *Editor, sid: u32, world_mouse: Vec2, mp: ig.ImVec2) void {
    const p = transformPos(ed, sid) orelse {
        ed.setStatus("#{d} gets its position from other values; edit them in the Inspector", .{sid});
        return;
    };
    ed.drag = .{ .sid = sid, .grab = p.sub(world_mouse), .start_mouse = mp };
}

fn snapped(o: struct { ed: *Editor, p: Vec2, force: bool = false }) Vec2 {
    const on = o.force or o.ed.snap_always or ig.io().*.KeyCtrl or ig.io().*.KeySuper;
    if (!on or o.ed.grid <= 0) return o.p;
    return .{ .x = @round(o.p.x / o.ed.grid) * o.ed.grid, .y = @round(o.p.y / o.ed.grid) * o.ed.grid };
}

fn updateDrag(ed: *Editor, world_mouse: Vec2, mp: ig.ImVec2) void {
    const d = &(ed.drag orelse return);
    if (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !ed.doc.editable()) {
        ed.drag = null;
        ed.doc.closeEdit() catch |err| console.err("move: {s}", .{@errorName(err)});
        return;
    }
    if (!d.started) {
        if (@abs(mp.x - d.start_mouse.x) < 3 and @abs(mp.y - d.start_mouse.y) < 3) return;
        d.started = true;
    }
    const target = snapped(.{ .ed = ed, .p = world_mouse.add(d.grab) });
    ed.doc.setPos(.{ .sid = d.sid, .pos = target, .merge = true }) catch |err| {
        console.err("move: {s}", .{@errorName(err)});
        ed.drag = null;
    };
}

// ---------------------------------------------------------------------------- overlays

fn w2s(ed: *Editor, w: Vec2) ig.ImVec2 {
    return ed.scene.toScreen(ed.cam, w);
}

fn drawGrid(ed: *Editor, dl: *c.ImDrawList) void {
    const p = ed.scene;
    var step = ed.grid;
    if (step <= 0) return;
    // Keep the lines at least 10 points apart by doubling.
    while (step * ed.cam.zoom < 10) step *= 2;
    const tl = p.toWorld(ed.cam, p.pos.x, p.pos.y);
    const br = p.toWorld(ed.cam, p.pos.x + p.size.x, p.pos.y + p.size.y);
    const minor = ig.col32(255, 255, 255, 18);
    const major = ig.col32(255, 255, 255, 40);
    var x = @floor(tl.x / step) * step;
    while (x <= br.x) : (x += step) {
        const a = w2s(ed, .{ .x = x, .y = tl.y });
        const b = w2s(ed, .{ .x = x, .y = br.y });
        const is_major = @mod(@round(x / step), 8) == 0;
        c.ImDrawList_AddLineEx(dl, a, b, if (x == 0) ig.col32(255, 90, 90, 90) else if (is_major) major else minor, 1);
    }
    var y = @floor(tl.y / step) * step;
    while (y <= br.y) : (y += step) {
        const a = w2s(ed, .{ .x = tl.x, .y = y });
        const b = w2s(ed, .{ .x = br.x, .y = y });
        const is_major = @mod(@round(y / step), 8) == 0;
        c.ImDrawList_AddLineEx(dl, a, b, if (y == 0) ig.col32(90, 255, 90, 90) else if (is_major) major else minor, 1);
    }
}

fn outline(ed: *Editor, dl: *c.ImDrawList, s: Shape, col: u32, thickness: f32) void {
    switch (s.geom) {
        .rect => |r| c.ImDrawList_AddRectEx(dl, w2s(ed, r.pos), w2s(ed, r.end()), col, 0, thickness, 0),
        .circle => |ci| c.ImDrawList_AddCircleEx(dl, w2s(ed, ci.c), ci.r * ed.cam.zoom, col, 24, thickness),
        .capsule => |cp| {
            const r = cp.r * ed.cam.zoom;
            c.ImDrawList_AddCircleEx(dl, w2s(ed, cp.a), r, col, 20, thickness);
            c.ImDrawList_AddCircleEx(dl, w2s(ed, cp.b), r, col, 20, thickness);
            const dir = cp.b.sub(cp.a).normalized();
            const n = Vec2{ .x = -dir.y, .y = dir.x };
            const o = n.scale(cp.r);
            c.ImDrawList_AddLineEx(dl, w2s(ed, cp.a.add(o)), w2s(ed, cp.b.add(o)), col, thickness);
            c.ImDrawList_AddLineEx(dl, w2s(ed, cp.a.sub(o)), w2s(ed, cp.b.sub(o)), col, thickness);
        },
        .point => |p| {
            const q = w2s(ed, p);
            c.ImDrawList_AddLineEx(dl, ig.v2(q.x - 5, q.y), ig.v2(q.x + 5, q.y), col, thickness);
            c.ImDrawList_AddLineEx(dl, ig.v2(q.x, q.y - 5), ig.v2(q.x, q.y + 5), col, thickness);
        },
    }
}

fn visibleShape(ed: *Editor, s: Shape) bool {
    const p = ed.scene;
    const b = s.bounds();
    const a = w2s(ed, b.pos);
    const e = w2s(ed, b.end());
    return !(e.x < p.pos.x or a.x > p.pos.x + p.size.x or e.y < p.pos.y or a.y > p.pos.y + p.size.y);
}

fn drawOutlines(ed: *Editor, dl: *c.ImDrawList) void {
    for (ed.items.items) |it| {
        var list: host_mod.ShapeList = .{};
        shapesOf(ed, it.e, &list);
        for (list.slice()) |s| {
            if (!visibleShape(ed, s)) continue;
            switch (s.kind) {
                .collider => outline(ed, dl, s, col_collider, 1.0),
                .trigger => outline(ed, dl, s, col_trigger, 1.0),
                .marker => outline(ed, dl, s, col_marker, 1.0),
                .sprite => if (it.sid == ed.hovered_sid) outline(ed, dl, s, col_sprite, 1.0),
            }
        }
    }
}

fn drawSelection(ed: *Editor, dl: *c.ImDrawList) void {
    if (ed.hovered_sid) |hs| {
        if (ed.doc.entity(hs)) |e| {
            var list: host_mod.ShapeList = .{};
            shapesOf(ed, e, &list);
            for (list.slice()) |s| outline(ed, dl, s, col_hover, 1.0);
        }
    }
    const e = ed.doc.selectedEntity() orelse return;
    var list: host_mod.ShapeList = .{};
    shapesOf(ed, e, &list);
    for (list.slice()) |s| {
        outline(ed, dl, s, col_select, 2.0);
        const b = s.bounds();
        const corners = [4]Vec2{ b.pos, .{ .x = b.end().x, .y = b.pos.y }, b.end(), .{ .x = b.pos.x, .y = b.end().y } };
        for (corners) |q| {
            const sp = w2s(ed, q);
            c.ImDrawList_AddRectFilled(dl, ig.v2(sp.x - 2.5, sp.y - 2.5), ig.v2(sp.x + 2.5, sp.y + 2.5), col_select);
        }
    }
}
