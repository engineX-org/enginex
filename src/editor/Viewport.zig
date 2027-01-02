//! The Scene and Game views: the frame the render graph draws into an image of the panel's size,
//! shown in an ImGui panel, with the editor camera, grid, outlines, picking and moving on top.
const debug = @import("../debug.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const sokol = @import("sokol");
const std = @import("std");
const c = ig.c;
const camera2d = @import("../camera2d/camera2d.zig");
const camera2d_overlay = @import("camera2d_overlay.zig");
const collider2d = @import("collider2d.zig");
const focus = @import("focus.zig");
const handles2d = @import("handles2d.zig");
const host_mod = @import("host.zig");
const ik_overlay = @import("ik_overlay.zig");
const joint_view = @import("joint_view.zig");
const state = @import("state.zig");
const steering_overlay = @import("steering_overlay.zig");
const tr = @import("../transform.zig");

const Vec2 = m.Vec2;
const CameraPreview = @import("CameraPreview.zig");
const Editor = @import("Editor.zig");
const Shape = host_mod.Shape;
const Viewport = @This();

const WindowRect = struct { x: f32 = 0, y: f32 = 0, w: f32 = 0, h: f32 = 0 };
const Inspector = @import("Inspector.zig");
const Stamp = @import("Stamp.zig");

const ColliderGrip = struct { sid: u32, grip: usize, pointer_to_grip: Vec2 };

const collider_grip_half_pt: f32 = 4;
const collider_grab_pt: f32 = 7;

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
game_size: state.GameSize = .window,
game_size_edit: ?[2]c_int = null,
game_room_px: m.Size = .{ .w = 960, .h = 540 },
drag: ?state.Drag = null,
resize: ?ColliderGrip = null,
dragged: std.ArrayList(state.DraggedAtPress) = .empty,
box: ?state.BoxSelect = null,
/// The scene view's last click, for cycling through what lies under one spot.
last_click: ig.ImVec2 = .{ .x = -100, .y = -100 },
cycle: usize = 0,
hovered_sid: ?u32 = null,
overlay_base: c_int = 0,
overlay_cut: bool = false,
overlay_cut_told: bool = false,
frame_when_settled: bool = false,
/// In window points, as drawn last frame.
readout: WindowRect = .{},

/// The most vertices the outlines and glyphs of the entities add to the draw list of the Scene view
/// in one frame. The interface has `Editor.ui_vertices`, so the panels keep more than half.
pub const overlay_vertices: c_int = 120_000;

/// Starts the count of `overlayRoom` at what `dl` holds now.
pub fn beginOverlays(v: *Viewport, dl: *c.ImDrawList) void {
    v.overlay_base = dl.VtxBuffer.Size;
    v.overlay_cut = false;
}

/// Whether the overlays have added fewer than `share` vertices to `dl` since `beginOverlays`. A
/// loop over entities asks before each one and ends when the answer is false.
pub fn overlayRoom(v: *Viewport, o: struct { dl: *c.ImDrawList, share: c_int = overlay_vertices }) bool {
    if (o.dl.VtxBuffer.Size - v.overlay_base < o.share) return true;
    v.overlay_cut = true;
    return false;
}

/// When a loop ended early since `beginOverlays`: writes a note at `at` in the view, and a Console
/// line the first frame it happens.
pub fn endOverlays(v: *Viewport, o: struct { ed: *Editor, dl: *c.ImDrawList, at: ig.ImVec2 }) void {
    defer v.overlay_cut_told = v.overlay_cut;
    if (!v.overlay_cut) return;
    c.ImDrawList_AddText(o.dl, o.at, ig.col32(255, 200, 80, 255), "Some outlines are left out: too many to draw. Zoom in to see them.");
    if (!v.overlay_cut_told) o.ed.console.warn("the Scene view leaves out some outlines: the entities in view need more than {d} vertices. Zoom in to see them", .{overlay_vertices});
}

pub fn sceneView(v: *Viewport, ed: *Editor) void {
    c.igPushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, ig.v2(0, 0));
    const open = ed.beginPanel(.{ .panel = .scene, .flags = c.ImGuiWindowFlags_NoScrollbar | c.ImGuiWindowFlags_NoScrollWithMouse });
    c.igPopStyleVar();
    if (!open) {
        v.scene.visible = false;
        v.scene.settled = false;
        return;
    }
    defer c.igEnd();
    ed.tabs.bar(ed);
    const pos = c.igGetCursorScreenPos();
    const avail = c.igGetContentRegionAvail();
    if (avail.x < 8 or avail.y < 8) {
        v.scene.visible = false;
        v.scene.settled = false;
        return;
    }
    const settled = v.scene.visible and v.scene.size.x == avail.x and v.scene.size.y == avail.y;
    v.scene.pos = pos;
    v.scene.size = avail;
    v.scene.visible = true;
    v.scene.settled = settled;
    if (!v.cam_placed and settled and !(profile.has3d and ed.is3d)) {
        v.cam_placed = true;
        v.placeCamera(ed);
    }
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

    const k = ed.dpi();
    const editor_cam = v.cam;
    const preview = ed.camera_preview.begin(ed);
    const picture: ?CameraPreview.Picture = if (preview) |shown| ed.camera_preview.draw(.{ .ed = ed, .held = shown, .pos = pos, .avail = avail }) else null;
    const previewing = picture != null;
    defer if (previewing) {
        v.cam = editor_cam;
    };
    const pic_pos = if (picture) |pic| pic.pos else pos;
    const pic_size = if (picture) |pic| pic.size else avail;
    if (preview) |shown| {
        v.cam = .{ .center = shown.view.flat.center, .zoom = picture.?.scale * shown.view.flat.zoom / k };
    } else {
        ed.gx.requestView(1, .{
            .w = @intFromFloat(@round(avail.x * k)),
            .h = @intFromFloat(@round(avail.y * k)),
            .zoom_px = v.cam.zoom * k,
            .center = v.cam.center,
            .unlit = ed.sceneUnlit(),
        });
        if (ed.gx.viewImage(1)) |img| {
            const flip = ed.gx.viewFlipped();
            c.igImageEx(ig.imageRef(img), avail, ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
        } else c.igDummy(avail);
    }

    c.igSetCursorScreenPos(pos);
    _ = c.igInvisibleButton("##scene_input", avail, c.ImGuiButtonFlags_MouseButtonLeft | c.ImGuiButtonFlags_MouseButtonMiddle | c.ImGuiButtonFlags_MouseButtonRight);
    const hovered = c.igIsItemHovered(0) and c.igIsMouseHoveringRect(pic_pos, ig.v2(pic_pos.x + pic_size.x, pic_pos.y + pic_size.y));
    v.scene.hovered = hovered;

    if (c.igBeginDragDropTarget()) {
        if (c.igAcceptDragDropPayload("PREFAB", 0)) |pl| {
            if (ed.doc.editable()) {
                const mp = c.igGetMousePos();
                const at = v.scene.toWorld(v.cam, mp.x, mp.y);
                ed.addPrefab(ig.payloadPath(pl), if (ed.snapping()) snapped(at, ed.grid) else at);
            }
        }
        if (c.igAcceptDragDropPayload("IMAGE", 0)) |pl| {
            if (ed.doc.editable()) {
                const mp = c.igGetMousePos();
                const at = v.scene.toWorld(v.cam, mp.x, mp.y);
                ed.addSprite(ig.payloadPath(pl), if (ed.snapping()) snapped(at, ed.grid) else at);
            }
        }
        if (c.igAcceptDragDropPayload("MODEL", 0)) |pl| {
            if (ed.doc.editable()) ed.addModel(ig.payloadPath(pl));
        }
        c.igEndDragDropTarget();
    }

    const io = ig.io();
    const mp = io.*.MousePos;
    const world_mouse = v.scene.toWorld(v.cam, mp.x, mp.y);

    if (hovered and io.*.MouseWheel != 0 and !previewing) {
        v.cam_move.cancel();
        const before = world_mouse;
        v.cam.zoom = std.math.clamp(v.cam.zoom * std.math.pow(f32, 1.12, io.*.MouseWheel), 0.01, 40);
        const after = v.scene.toWorld(v.cam, mp.x, mp.y);
        v.cam.center = v.cam.center.add(before.sub(after));
    }
    const space = c.igIsKeyDown(c.ImGuiKey_Space);
    const transforming = ed.key_transform.on();
    const panning = !transforming and c.igIsItemActive() and (c.igIsMouseDragging(c.ImGuiMouseButton_Middle, 0) or (space and c.igIsMouseDragging(c.ImGuiMouseButton_Left, 0)) or c.igIsMouseDragging(c.ImGuiMouseButton_Right, 0));
    if (panning and !previewing) {
        const d = io.*.MouseDelta;
        v.cam_move.cancel();
        v.cam.center = v.cam.center.sub(.{ .x = d.x / v.cam.zoom, .y = d.y / v.cam.zoom });
    }
    if (previewing and (panning or v.cam_move.active() or (hovered and io.*.MouseWheel != 0))) ed.camera_preview.on = false;

    var hits: std.ArrayList(doc_mod.Doc.Hit) = .empty;
    defer hits.deinit(ed.gpa);
    if (hovered) ed.report("pick", ed.doc.pick(.{ .items = ed.items.items, .at = world_mouse, .slack = 4 / v.cam.zoom, .out = &hits }));
    v.hovered_sid = if (hits.items.len > 0) hits.items[0].sid else null;

    const dl = c.igGetWindowDrawList();
    ed.skel2d_editor.hover(if (hovered) world_mouse else null);
    const layout = v.handles(ed);
    const sized = v.resizable(ed);
    const resize_hot: ?usize = if (v.resize) |held| held.grip else if (sized == null or !hovered or v.drag != null) null else for (sized.?.collider.grips(), 0..) |at, i| {
        const sp = v.toScreen(at);
        if (@abs(sp.x - mp.x) <= collider_grab_pt and @abs(sp.y - mp.y) <= collider_grab_pt) break i;
    } else null;
    const handle_hot: ?state.Grip = if (v.drag) |d| d.grip else if (layout != null and hovered and resize_hot == null) layout.?.gripAt(mp) else null;
    const stamp_at: ?m3.Vec3 = if (space) null else .{ .x = world_mouse.x, .y = world_mouse.y, .z = 0 };
    if (transforming) {
        ed.key_transform.pointer(.{ .ed = ed, .lens = .{ .flat = .{ .panel = v.scene, .cam = v.cam } }, .dl = dl });
    } else if (ed.stamp.path() != null) {
        ed.stamp.paint(.{ .ed = ed, .at = stamp_at, .hovered = hovered });
    } else if (ed.tile_paint.tool != null) {
        ed.tile_paint.paint(.{ .ed = ed, .at = if (space) null else world_mouse, .hovered = hovered });
    } else if (ed.skel2d_editor.busy()) {
        if (c.igIsMouseDown(c.ImGuiMouseButton_Left)) ed.skel2d_editor.mouseDrag(&ed.doc, world_mouse, v.cam.zoom) else ed.skel2d_editor.mouseUp(&ed.doc);
    } else if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !space and ed.skel2d_editor.mouseDown(.{ .doc = &ed.doc, .world = world_mouse, .zoom = v.cam.zoom, .more = io.*.KeyShift })) {
        v.last_click = mp;
    } else if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !space and resize_hot != null) {
        ed.report("resize collider", ed.doc.closeEdit());
        v.resize = .{ .sid = sized.?.sid, .grip = resize_hot.?, .pointer_to_grip = sized.?.collider.grips()[resize_hot.?].sub(world_mouse) };
    } else if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !space and handle_hot != null) {
        v.beginDrag(.{ .ed = ed, .sid = ed.doc.primary().?, .grip = handle_hot.?, .world_mouse = world_mouse, .mp = mp, .selects_alone = false, .copy_pending = io.*.KeyAlt });
    } else if (hovered and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !space) {
        const close = @abs(mp.x - v.last_click.x) < 4 and @abs(mp.y - v.last_click.y) < 4;
        v.last_click = mp;
        var under: ?u32 = null;
        if (hits.items.len == 0) {
            v.cycle = 0;
        } else {
            if (close) v.cycle += 1 else v.cycle = 0;
            under = hits.items[v.cycle % hits.items.len].sid;
        }
        const spawned = if (ed.doc.editable() or io.*.KeyShift) null else ed.doc.pickRuntime(.{ .at = world_mouse, .slack = 4 / v.cam.zoom, .scene_hit = if (hits.items.len > 0) hits.items[0] else null }) catch |err| blk: {
            ed.report("pick", err);
            break :blk null;
        };
        if (spawned) |e| {
            ed.doc.selectRuntime(e);
        } else if (io.*.KeyShift) {
            v.box = .{ .start = mp, .extend = true, .toggle = under };
        } else if (under) |sid| {
            const selects_alone = ed.doc.editable() and ed.doc.isSelected(sid) and ed.doc.selection.items.len > 1;
            if (selects_alone) ed.report("select", ed.doc.selectAlso(sid)) else ed.doc.select(sid);
            ed.hierarchy.scroll_to = sid;
            if (ed.doc.editable()) v.beginDrag(.{ .ed = ed, .sid = sid, .grip = .body, .world_mouse = world_mouse, .mp = mp, .selects_alone = selects_alone, .copy_pending = io.*.KeyAlt });
        } else {
            ed.doc.select(null);
            v.box = .{ .start = mp, .extend = false };
        }
    }
    v.updateDrag(ed, world_mouse, mp);
    v.updateResize(ed, world_mouse);
    if (v.boxReleased(mp)) |b| {
        if (b.started) {
            const a = v.scene.toWorld(v.cam, b.lo(mp).x, b.lo(mp).y);
            const z = v.scene.toWorld(v.cam, b.hi(mp).x, b.hi(mp).y);
            var held: std.ArrayList(u32) = .empty;
            defer held.deinit(ed.gpa);
            ed.report("box select", ed.doc.pickRect(.{ .items = ed.items.items, .rect = .{ .pos = a, .size = z.sub(a) }, .out = &held }));
            ed.report("box select", ed.doc.selectMany(.{ .ids = held.items, .extend = b.extend }));
        } else if (b.toggle) |sid| ed.report("select", ed.doc.toggleSelected(sid));
    }

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    c.ImDrawList_PushClipRect(dl, pic_pos, ig.v2(pic_pos.x + pic_size.x, pic_pos.y + pic_size.y), true);
    defer c.ImDrawList_PopClipRect(dl);
    if (ed.show_grid and !previewing) v.drawGrid(dl, ed.grid);
    v.beginOverlays(dl);
    if (ed.show_outlines) v.drawOutlines(ed, dl);
    v.drawPlaceholders(ed, dl);
    v.drawSelection(ed, dl);
    v.endOverlays(.{ .ed = ed, .dl = dl, .at = ig.v2(pic_pos.x + 8, pic_pos.y + 8) });
    if (v.resizable(ed)) |held| {
        const col = if (held.collider.trigger) col_trigger else col_collider;
        for (held.collider.grips(), 0..) |at, i| {
            const sp = v.toScreen(at);
            c.ImDrawList_AddRectFilled(dl, ig.v2(sp.x - collider_grip_half_pt, sp.y - collider_grip_half_pt), ig.v2(sp.x + collider_grip_half_pt, sp.y + collider_grip_half_pt), if (resize_hot == i) col_hover | 0xFF000000 else col);
        }
    }
    if (v.handles(ed)) |l| l.draw(dl, handle_hot);
    v.drawBox(dl, mp);
    if (ed.stamp.path() != null and hovered and stamp_at != null and ed.doc.editable()) {
        const cell = Stamp.cellOf(stamp_at.?, ed.grid);
        const half = Vec2{ .x = ed.grid * 0.5, .y = ed.grid * 0.5 };
        const at = Vec2{ .x = cell.x, .y = cell.y };
        c.ImDrawList_AddRectEx(dl, v.toScreen(at.sub(half)), v.toScreen(at.add(half)), if (ed.stamp.erasing()) Stamp.col_erase else Stamp.col_place, 0, 2, 0);
    }
    ed.tile_paint.overlay(.{ .ed = ed, .dl = dl, .at = if (space) null else world_mouse, .hovered = hovered });
    var tb: [400]u8 = undefined;
    var nb: [300]u8 = undefined;
    const running: []const u8 = if (ed.doc.mode != .edit) "   (game running)" else "";
    const tool = if (ed.tile_paint.tool != null) ed.tile_paint.note(&nb) else ed.stamp.note(.{ .ed = ed, .buf = &nb });
    var kb: [200]u8 = undefined;
    const info = if (ed.key_transform.on())
        ig.labelf(&tb, "{s}", .{ed.key_transform.note(&kb)})
    else if (hovered)
        ig.labelf(&tb, "x {d:.0}  y {d:.0}   zoom {d:.0}%{s}{s}", .{ world_mouse.x, world_mouse.y, v.cam.zoom * 100, tool, running })
    else
        ig.labelf(&tb, "zoom {d:.0}%{s}{s}", .{ v.cam.zoom * 100, tool, running });
    const text_at = ig.v2(pic_pos.x + 8, pic_pos.y + 6);
    const text_size = c.igCalcTextSize(info.ptr);
    const pad = ig.v2(4, 2);
    v.readout = .{};
    if (previewing) return;
    c.ImDrawList_AddRectFilled(dl, ig.v2(text_at.x - pad.x, text_at.y - pad.y), ig.v2(text_at.x + text_size.x + pad.x, text_at.y + text_size.y + pad.y), ig.col32(10, 10, 14, 170));
    c.ImDrawList_AddText(dl, text_at, ig.col32(255, 255, 255, 230), info.ptr);
    v.readout = .{ .x = text_at.x - pad.x, .y = text_at.y - pad.y, .w = text_size.x + 2 * pad.x, .h = text_size.y + 2 * pad.y };
}

const game_sizes = [_]struct { name: [:0]const u8, size: state.GameSize }{
    .{ .name = "Game window", .size = .window },
    .{ .name = "16:9", .size = .{ .aspect = .{ .w = 16, .h = 9 } } },
    .{ .name = "16:10", .size = .{ .aspect = .{ .w = 16, .h = 10 } } },
    .{ .name = "4:3", .size = .{ .aspect = .{ .w = 4, .h = 3 } } },
    .{ .name = "9:16", .size = .{ .aspect = .{ .w = 9, .h = 16 } } },
    .{ .name = "1280 x 720", .size = .{ .fixed = .{ .w = 1280, .h = 720 } } },
    .{ .name = "1920 x 1080", .size = .{ .fixed = .{ .w = 1920, .h = 1080 } } },
    .{ .name = "3840 x 2160", .size = .{ .fixed = .{ .w = 3840, .h = 2160 } } },
};

pub fn gameView(v: *Viewport, ed: *Editor) void {
    c.igPushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, ig.v2(0, 0));
    const open = ed.beginPanel(.{ .panel = .game, .flags = c.ImGuiWindowFlags_NoScrollbar | c.ImGuiWindowFlags_NoScrollWithMouse });
    c.igPopStyleVar();
    defer if (open) c.igEnd();
    v.game.visible = false;
    v.game.hovered = false;
    const k = ed.dpi();
    const game_k: f32 = if (ed.game_high_dpi) k else 1;
    const game_pt = ed.project_settings.window();
    const game: m.Size = .{ .w = @intFromFloat(@round(@as(f32, @floatFromInt(game_pt.w)) * game_k)), .h = @intFromFloat(@round(@as(f32, @floatFromInt(game_pt.h)) * game_k)) };
    var room: ?struct { pos: ig.ImVec2, size: ig.ImVec2 } = null;
    if (open) {
        const before = v.game_size.pixels(.{ .game = game, .room = v.game_room_px });
        var pb: [64]u8 = undefined;
        var preview: [:0]const u8 = ig.labelf(&pb, "{d} x {d}", .{ before.w, before.h });
        for (game_sizes) |g| {
            if (std.meta.eql(g.size, v.game_size) and v.game_size != .fixed) preview = ig.labelf(&pb, "{s} ({d} x {d})", .{ g.name, before.w, before.h });
        }
        c.igSetNextItemWidth(220);
        if (c.igBeginCombo("##game_size", preview.ptr, 0)) {
            for (game_sizes) |g| {
                if (c.igSelectableEx(g.name.ptr, std.meta.eql(g.size, v.game_size), 0, ig.v2(0, 0))) v.game_size = g.size;
            }
            c.igEndCombo();
        }
        if (c.igIsItemHovered(0)) c.igSetTooltip("The window the game is shown in. A shape fills the panel; a size is drawn at that many pixels and scaled to the panel.");
        c.igSameLine();
        var custom: [2]c_int = v.game_size_edit orelse .{ before.w, before.h };
        c.igSetNextItemWidth(140);
        if (c.igInputInt2("##game_custom", &custom, 0)) v.game_size_edit = custom;
        if (c.igIsItemDeactivated()) {
            if (v.game_size_edit) |typed| v.game_size = .{ .fixed = .{ .w = typed[0], .h = typed[1] } };
            v.game_size_edit = null;
        }
        if (c.igIsItemHovered(0)) c.igSetTooltip("Width and height in pixels of a window of any size. Enter or leaving the field applies them.");
        const border = c.igGetStyle().*.WindowBorderSize;
        const at = c.igGetCursorScreenPos();
        const all = c.igGetContentRegionAvail();
        const pos = ig.v2(at.x + border, at.y);
        const avail = ig.v2(all.x - 2 * border, all.y - border);
        if (avail.x >= 8 and avail.y >= 8) {
            room = .{ .pos = pos, .size = avail };
            v.game_room_px = .{ .w = @intFromFloat(@round(avail.x * k)), .h = @intFromFloat(@round(avail.y * k)) };
        }
    }
    const window = v.game_size.pixels(.{ .game = game, .room = v.game_room_px });
    const r = room orelse return ed.gx.requestView(0, .{ .w = window.w, .h = window.h, .draw = false });
    const fit = @min(r.size.x / @as(f32, @floatFromInt(window.w)), r.size.y / @as(f32, @floatFromInt(window.h)));
    const size = ig.v2(@round(@as(f32, @floatFromInt(window.w)) * fit * k) / k, @round(@as(f32, @floatFromInt(window.h)) * fit * k) / k);
    const pos = ig.v2(@round((r.pos.x + (r.size.x - size.x) * 0.5) * k) / k, @round((r.pos.y + (r.size.y - size.y) * 0.5) * k) / k);
    v.game.pos = pos;
    v.game.size = size;
    v.game.visible = true;
    ed.gx.requestView(0, .{ .w = window.w, .h = window.h, .shown = .{ .pos = .{ .x = pos.x * k, .y = pos.y * k }, .size = .{ .x = size.x * k, .y = size.y * k } } });
    c.igSetCursorScreenPos(pos);
    if (ed.gx.viewImage(0)) |img| {
        const flip = ed.gx.viewFlipped();
        c.igImageEx(ig.imageRef(img), size, ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
    } else c.igDummy(size);
    v.game.hovered = c.igIsItemHovered(0);
}

fn placeCamera(v: *Viewport, ed: *Editor) void {
    const selected = ed.doc.primary();
    if (selected != null and ed.doc.focusOf(selected.?) != null) v.focusEntity(.{ .ed = ed, .sid = selected.?, .fit = true }) else v.frameAll(ed);
    focus.finish(&v.cam, &v.cam_move);
}

pub fn frameAll(v: *Viewport, ed: *Editor) void {
    if (profile.has3d and ed.is3d) return ed.view3d.frameAll(ed);
    var lo = Vec2{ .x = std.math.floatMax(f32), .y = std.math.floatMax(f32) };
    var hi = Vec2{ .x = -std.math.floatMax(f32), .y = -std.math.floatMax(f32) };
    var any = false;
    for (ed.items.items) |it| {
        const list = ed.doc.shapesOf(it.e);
        for (list.slice()) |s| {
            const b = s.bounds();
            lo = .{ .x = @min(lo.x, b.pos.x), .y = @min(lo.y, b.pos.y) };
            hi = .{ .x = @max(hi.x, b.end().x), .y = @max(hi.y, b.end().y) };
            any = true;
        }
    }
    if (any) {
        focus.fit(v.cam, &v.cam_move, .{ .pos = lo, .size = hi.sub(lo) }, .{ .x = v.scene.size.x, .y = v.scene.size.y });
    } else v.cam_move = .{ .from = v.cam, .to = .{}, .t = 0 };
}

pub fn frameSelected(v: *Viewport, ed: *Editor) void {
    const ids = ed.doc.selection.items;
    if (ids.len == 0) return;
    if (ids.len == 1) return v.focusEntity(.{ .ed = ed, .sid = ids[0], .fit = true });
    if (profile.has3d and ed.is3d) return ed.view3d.frameSelection(ed);
    var lo = Vec2{ .x = std.math.floatMax(f32), .y = std.math.floatMax(f32) };
    var hi = Vec2{ .x = -std.math.floatMax(f32), .y = -std.math.floatMax(f32) };
    var any = false;
    for (ids) |sid| {
        const f = ed.doc.focusOf(sid) orelse continue;
        const b: m.Rect = f.bounds orelse .{ .pos = f.center, .size = .{} };
        lo = .{ .x = @min(lo.x, b.pos.x), .y = @min(lo.y, b.pos.y) };
        hi = .{ .x = @max(hi.x, b.end().x), .y = @max(hi.y, b.end().y) };
        any = true;
    }
    if (any) focus.fit(v.cam, &v.cam_move, .{ .pos = lo, .size = hi.sub(lo) }, .{ .x = v.scene.size.x, .y = v.scene.size.y });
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

fn handles(v: *const Viewport, ed: *Editor) ?handles2d.Layout {
    if (!ed.doc.editable() or ed.key_transform.on() or ed.stamp.path() != null or ed.tile_paint.tool != null or ed.skel2d_editor.wantsMouse(&ed.doc)) return null;
    const sid = ed.doc.primary() orelse return null;
    if (ed.doc.movablePos(sid) == null) return null;
    const e = ed.doc.entity(sid) orelse return null;
    if (ed.doc.locked(e)) return null;
    const world = tr.computeWorld2D(ed.doc.world(), e) orelse return null;
    return .{ .op = ed.scene_tool, .origin = v.toScreen(world.pos), .rot = if (ed.scene_tool == .scale) world.rot else 0 };
}

fn resizable(v: *const Viewport, ed: *Editor) ?struct { sid: u32, collider: collider2d.Collider } {
    if (!ed.show_outlines or v.handles(ed) == null) return null;
    const sid = ed.doc.primary().?;
    const e = ed.doc.entity(sid).?;
    const entry = ed.doc.entryIndex("Collider2D") orelse return null;
    if (ed.doc.isDerived(e, entry)) return null;
    return .{ .sid = sid, .collider = collider2d.Collider.of(.{ .reg = ed.doc.reg, .world = ed.doc.world(), .e = e }) orelse return null };
}

fn updateResize(v: *Viewport, ed: *Editor, world_mouse: Vec2) void {
    const held = v.resize orelse return;
    const live: ?collider2d.Collider = if (ed.doc.entity(held.sid)) |e| collider2d.Collider.of(.{ .reg = ed.doc.reg, .world = ed.doc.world(), .e = e }) else null;
    if (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !ed.doc.editable() or live == null) {
        v.resize = null;
        return ed.report("resize collider", ed.doc.closeEdit());
    }
    const shape = live.?.resized(.{ .grip = held.grip, .to = world_mouse.add(held.pointer_to_grip), .step = if (ed.snapping()) ed.grid * 0.5 else 0 });
    ed.doc.setCollider2DShape(.{ .sid = held.sid, .shape = shape, .merge = true }) catch |err| {
        v.resize = null;
        ed.report("resize collider", err);
    };
}

fn beginDrag(v: *Viewport, o: struct { ed: *Editor, sid: u32, grip: state.Grip, world_mouse: Vec2, mp: ig.ImVec2, selects_alone: bool, copy_pending: bool }) void {
    const doc = &o.ed.doc;
    if (doc.movablePos(o.sid) == null) {
        o.ed.setStatus("#{d} gets its position from other values; edit them in the Inspector", .{o.sid});
        if (o.selects_alone) doc.select(o.sid);
        return;
    }
    const pivot = tr.computeWorld2D(doc.world(), doc.entity(o.sid) orelse return) orelse return;
    o.ed.report("move", doc.closeEdit());
    v.drag = .{
        .grabbed = o.sid,
        .grip = o.grip,
        .pointer_to_grabbed = pivot.pos.sub(o.world_mouse),
        .start_mouse = o.mp,
        .grabbed_world_at_press = pivot,
        .pointer_angle_last_frame = o.world_mouse.sub(pivot.pos).angle(),
        .selects_alone = o.selects_alone,
        .copy_pending = o.copy_pending,
    };
    v.gatherDragged(o.ed) catch |err| {
        v.drag = null;
        o.ed.report("move", err);
    };
}

fn gatherDragged(v: *Viewport, ed: *Editor) doc_mod.Error!void {
    const doc = &ed.doc;
    const w = doc.world();
    const d = v.drag orelse return;
    const moves = switch (d.grip) {
        .body, .move_x, .move_y => true,
        .turn, .scale_x, .scale_y, .scale_both => false,
    };
    var tops: std.ArrayList(u32) = .empty;
    defer tops.deinit(ed.gpa);
    try doc.topLevel(doc.selection.items, &tops);
    if (!moves and std.mem.findScalar(u32, tops.items, d.grabbed) == null) try tops.append(ed.gpa, d.grabbed);
    v.dragged.clearRetainingCapacity();
    for (tops.items) |sid| {
        if (doc.movablePos(sid) == null) continue;
        const e = doc.entity(sid) orelse continue;
        if (doc.locked(e)) continue;
        if (!moves and sid != d.grabbed and tr.isDescendantOf(w, doc.entity(d.grabbed) orelse continue, e)) continue;
        const parent: tr.GlobalTransform2D = if (doc.parentOf(e)) |p| tr.computeWorld2D(w, p) orelse .{} else .{};
        try v.dragged.append(ed.gpa, .{ .sid = sid, .local = (w.get(tr.Transform2D, e) orelse continue).*, .world = tr.computeWorld2D(w, e) orelse continue, .parent = parent });
    }
}

/// The box select the left button just let go of, or null while it is held or there is none. Marks
/// the box started once the pointer is `BoxSelect.threshold` points from the press.
pub fn boxReleased(v: *Viewport, mp: ig.ImVec2) ?state.BoxSelect {
    const b = &(v.box orelse return null);
    const far = @abs(mp.x - b.start.x) >= state.BoxSelect.threshold or @abs(mp.y - b.start.y) >= state.BoxSelect.threshold;
    if (far) b.started = true;
    if (c.igIsMouseDown(c.ImGuiMouseButton_Left)) return null;
    defer v.box = null;
    return b.*;
}

pub fn drawBox(v: *const Viewport, dl: *c.ImDrawList, mp: ig.ImVec2) void {
    const b = v.box orelse return;
    if (!b.started) return;
    c.ImDrawList_AddRectFilled(dl, b.lo(mp), b.hi(mp), ig.col32(255, 220, 60, 30));
    c.ImDrawList_AddRectEx(dl, b.lo(mp), b.hi(mp), col_select, 0, 1, 0);
}

fn snapped(p: Vec2, step: f32) Vec2 {
    if (step <= 0) return p;
    return .{ .x = @round(p.x / step) * step, .y = @round(p.y / step) * step };
}

fn updateDrag(v: *Viewport, ed: *Editor, world_mouse: Vec2, mp: ig.ImVec2) void {
    const d = &(v.drag orelse return);
    if (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !ed.doc.editable()) {
        if (d.selects_alone and !d.started) ed.doc.select(d.grabbed);
        const copy_step = d.copy_step;
        v.drag = null;
        v.dragged.clearAndFree(ed.gpa);
        ed.doc.closeEdit() catch |err| ed.console.err("move: {s}", .{@errorName(err)});
        if (copy_step) |first| ed.report("copy", ed.doc.foldSteps(first));
        return;
    }
    if (!d.started) {
        if (@abs(mp.x - d.start_mouse.x) < 3 and @abs(mp.y - d.start_mouse.y) < 3) return;
        d.started = true;
        if (d.copy_pending) {
            if (ed.doc.duplicateEntities(.{ .ids = ed.doc.selection.items })) |_| {
                d.copy_step = ed.doc.lastStep();
            } else |err| ed.report("copy", err);
            ed.report("list", ed.doc.list(&ed.items));
            d.grabbed = ed.doc.primary() orelse d.grabbed;
            ed.report("move", v.gatherDragged(ed));
        }
    }
    const to = world_mouse.add(d.pointer_to_grabbed);
    var by = (if (ed.snapping()) snapped(to, ed.grid) else to).sub(d.grabbed_world_at_press.pos);
    if (d.grip == .move_x) by.y = 0;
    if (d.grip == .move_y) by.x = 0;

    const angle = world_mouse.sub(d.grabbed_world_at_press.pos).angle();
    d.turned_since_press += m.angleDifference(d.pointer_angle_last_frame, angle);
    d.pointer_angle_last_frame = angle;
    const turn_step = std.math.degreesToRadians(handles2d.snap_rotate_deg);
    const turn = if (ed.snapping()) @round(d.turned_since_press / turn_step) * turn_step else d.turned_since_press;
    const turn_cs = @cos(turn);
    const turn_sn = @sin(turn);

    const press = v.scene.toWorld(v.cam, d.start_mouse.x, d.start_mouse.y).sub(d.grabbed_world_at_press.pos);
    const now = world_mouse.sub(d.grabbed_world_at_press.pos);
    const axis_x = Vec2{ .x = @cos(d.grabbed_world_at_press.rot), .y = @sin(d.grabbed_world_at_press.rot) };
    const axis_y = Vec2{ .x = -axis_x.y, .y = axis_x.x };
    var factor: Vec2 = switch (d.grip) {
        .scale_x => .{ .x = if (press.dot(axis_x) != 0) now.dot(axis_x) / press.dot(axis_x) else 1, .y = 1 },
        .scale_y => .{ .x = 1, .y = if (press.dot(axis_y) != 0) now.dot(axis_y) / press.dot(axis_y) else 1 },
        .scale_both => .{ .x = 1 + (mp.x - d.start_mouse.x - (mp.y - d.start_mouse.y)) / handles2d.axis_pt, .y = 1 + (mp.x - d.start_mouse.x - (mp.y - d.start_mouse.y)) / handles2d.axis_pt },
        .body, .move_x, .move_y, .turn => .one,
    };
    if (ed.snapping()) factor = .{ .x = @round(factor.x / handles2d.snap_scale_step) * handles2d.snap_scale_step, .y = @round(factor.y / handles2d.snap_scale_step) * handles2d.snap_scale_step };

    for (v.dragged.items) |it| {
        var t = it.local;
        switch (d.grip) {
            .body, .move_x, .move_y => {
                var world = it.world;
                world.pos = it.world.pos.add(by);
                t.pos = world.relativeTo(it.parent).pos;
            },
            .turn => {
                t.rot = it.local.rot + turn;
                if (it.sid != d.grabbed) {
                    const arm = it.world.pos.sub(d.grabbed_world_at_press.pos);
                    var world = it.world;
                    world.pos = d.grabbed_world_at_press.pos.add(.{ .x = arm.x * turn_cs - arm.y * turn_sn, .y = arm.x * turn_sn + arm.y * turn_cs });
                    t.pos = world.relativeTo(it.parent).pos;
                }
            },
            .scale_x, .scale_y, .scale_both => t.scale = it.local.scale.mul(factor),
        }
        ed.doc.setTransform2D(.{ .sid = it.sid, .t = t, .merge = true, .extend = true, .label = d.grip.label() }) catch |err| {
            ed.console.err("{s}: {s}", .{ d.grip.label(), @errorName(err) });
            v.drag = null;
            v.dragged.clearAndFree(ed.gpa);
            return;
        };
    }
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
        .quad => |q| c.ImDrawList_AddQuadEx(dl, v.toScreen(q[0]), v.toScreen(q[1]), v.toScreen(q[2]), v.toScreen(q[3]), col, thickness),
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

fn drawOutlines(v: *Viewport, ed: *Editor, dl: *c.ImDrawList) void {
    for (ed.items.items) |it| {
        if (!v.overlayRoom(.{ .dl = dl, .share = overlay_vertices / 2 })) break;
        const list = ed.doc.shapesOf(it.e);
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
        const list = ed.doc.shapesOf(it.e);
        if (list.len == 0 or !v.visibleShape(list.items[0])) continue;
        placeholderMark(dl, v.toScreen(list.items[0].bounds().center()), held.path);
    }
}

fn drawSelection(v: *Viewport, ed: *Editor, dl: *c.ImDrawList) void {
    if (v.hovered_sid) |hs| {
        if (ed.doc.entity(hs)) |e| {
            const list = ed.doc.shapesOf(e);
            for (list.slice()) |s| v.outline(dl, s, col_hover, 1.0);
        }
    }
    for (ed.doc.selection.items) |sid| {
        if (!v.overlayRoom(.{ .dl = dl })) break;
        const e = ed.doc.entity(sid) orelse continue;
        v.outlineSelected(.{ .ed = ed, .dl = dl, .e = e, .primary = sid == ed.doc.primary() });
    }
    if (ed.doc.runtimeSelected()) |e| v.outlineSelected(.{ .ed = ed, .dl = dl, .e = e, .primary = true });
}

fn outlineSelected(v: *const Viewport, o: struct { ed: *Editor, dl: *c.ImDrawList, e: ecs.Entity, primary: bool }) void {
    for (o.ed.doc.shapesOf(o.e).slice()) |s| {
        v.outline(o.dl, s, col_select, 2.0);
        if (!o.primary) continue;
        const b = s.bounds();
        const corners: [4]Vec2 = if (s.geom == .quad) s.geom.quad else .{ b.pos, .{ .x = b.end().x, .y = b.pos.y }, b.end(), .{ .x = b.pos.x, .y = b.end().y } };
        for (corners) |q| {
            const sp = v.toScreen(q);
            c.ImDrawList_AddRectFilled(o.dl, ig.v2(sp.x - 2.5, sp.y - 2.5), ig.v2(sp.x + 2.5, sp.y + 2.5), col_select);
        }
    }
}
