//! The Scene view of a 3D scene: the world drawn by the 3D renderer from the editor camera
//! (`cam3.zig`), shown in the panel, with a ground grid, light, camera and collider overlays, picking
//! by a ray under the cursor, and the transform gizmo and view cube of ImGuizmo (`gizmo.zig`). The
//! overlays are ImGui draw-list lines projected from 3D; the Game view never sees them.
const camera3d = @import("../camera3d.zig");
const decal = @import("../render3d/decal.zig");
const ecs = @import("../ecs/ecs.zig");
const ig = @import("ig.zig");
const lights = @import("../render3d/lights.zig");
const m3 = @import("../math3d.zig");
const probe = @import("../render3d/probe.zig");
const std = @import("std");
const terrain = @import("../render3d/terrain.zig");
const tr = @import("../transform.zig");
const volfog = @import("../render3d/volfog.zig");
const c = ig.c;
const cam3 = @import("cam3.zig");
const CameraPreview = @import("CameraPreview.zig");
const doc_mod = @import("doc.zig");
const gizmo = @import("gizmo.zig");
const pick3 = @import("pick3.zig");
const scene3 = @import("scene3.zig");
const state = @import("state.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const Editor = @import("Editor.zig");
const ImVec2 = ig.ImVec2;
const Stamp = @import("Stamp.zig");
const Viewport = @import("Viewport.zig");
const View3d = @This();

/// The 3D editor camera: editor state, never saved into a scene.
cam: cam3.Cam = .{},
cam_move: cam3.Move = .{},
cam_placed: bool = false,
lens: camera3d.View3D = .{},
/// The box around the scene at `scene_box_revision` of the document, for the camera's `reach`.
scene_box: ?m3.Aabb = null,
scene_box_revision: ?u32 = null,
/// A focus asked for while models were still loading; it runs once they are.
focus_wait: ?struct { sid: u32, fit: bool } = null,
/// Gizmo axes follow the world (true) or the entity (false).
gizmo_world: bool = true,
gz: state.GizmoDrag = .{},
gz_rest: std.ArrayList(state.GizmoFollower) = .empty,
alt_copy_sources: std.ArrayList(u32) = .empty,
gz_hot_last_frame: bool = false,
resize: ?ColliderGrip = null,
frame: state.View3Frame = .{},
camera_far: ?FarRect = null,
hits: std.ArrayList(state.Hit3) = .empty,
cam_drag: state.CamDrag = .none,
/// The right mouse button is held in the Scene view: the camera flies.
flying: bool = false,
/// A dropped, pasted or duplicated entity, and one the gizmo moves by a handle of the ground
/// plane, goes onto the model face below it.
surface_snap: bool = false,
surface_align: bool = false,
/// Metres the gizmo moves by while it snaps, and the step a stamp cell is rounded to.
grid: f32 = default_grid,
/// Where the pointer last stood still in the Scene view for `rest_seconds`, in fractions of the
/// panel from its top left corner. Null until it has.
rested: ?ImVec2 = null,
still_seconds: f32 = 0,

pub const default_grid: f32 = 0.5;
pub const grid_min: f32 = 0.05;
pub const grid_max: f32 = 100;
/// Steps of the gizmo while Ctrl (Cmd) is held or Snap is on: degrees, a scale factor.
pub const snap_rotate_deg: f32 = 15;
pub const snap_scale: f32 = 0.1;
/// A light, camera or empty is picked within this many points of its icon.
pub const icon_pick_px: f32 = 12;
/// The pointer has to stand still this long in the Scene view before `addPoint` uses its place, so
/// a pointer on its way to another panel leaves no place behind.
pub const rest_seconds: f32 = 0.25;

const ColliderGrip = struct { sid: u32, grip: usize, press_offset: f32 };

const collider_grip_half_px: f32 = 4;
const collider_grab_px: f32 = 7;
pub const view_cube_px: f32 = 112;
const grid_lines: i32 = 30;
const grid_segments: i32 = 6;
const circle_segments: usize = 32;
const model_wait_frames: u32 = 90;

const col_collider = ig.col32(80, 220, 120, 230);
const col_trigger = ig.col32(255, 170, 60, 230);
const col_select = ig.col32(255, 220, 60, 255);
const col_hover = ig.col32(255, 255, 255, 170);
const col_camera = ig.col32(120, 190, 255, 230);
const col_empty = ig.col32(200, 120, 255, 200);
const col_fog = ig.col32(150, 200, 255, 230);
const col_decal = ig.col32(255, 170, 70, 230);
const col_probe = ig.col32(120, 255, 200, 230);

/// The camera of the frame being drawn and the panel it draws into.
pub const Proj = struct {
    view: Mat4,
    proj: Mat4,
    vp: Mat4,
    inv_vp: Mat4,
    eye: Vec3,
    pos: ImVec2,
    size: ImVec2,

    pub fn init(lens: camera3d.View3D, pos: ImVec2, size: ImVec2) Proj {
        const view = lens.viewMatrix();
        const proj = lens.projection(size.x / @max(size.y, 1));
        const vp = proj.mul(view);
        return .{ .view = view, .proj = proj, .vp = vp, .inv_vp = vp.inverse(), .eye = lens.pos, .pos = pos, .size = size };
    }

    const near_w: f32 = 1e-3;

    fn toScreen(p: Proj, x: f32, y: f32, w: f32) ImVec2 {
        return .{
            .x = p.pos.x + (x / w * 0.5 + 0.5) * p.size.x,
            .y = p.pos.y + (1 - (y / w * 0.5 + 0.5)) * p.size.y,
        };
    }

    /// Where world point `w` is in the window; null behind the camera.
    pub fn project(p: Proj, w: Vec3) ?ImVec2 {
        const q = p.vp.transform4(w);
        if (q.w <= near_w) return null;
        return p.toScreen(q.x, q.y, q.w);
    }

    /// A segment of the world as screen points, cut where it crosses the camera's plane.
    pub fn segment(p: Proj, a: Vec3, b: Vec3) ?[2]ImVec2 {
        var qa = p.vp.transform4(a);
        var qb = p.vp.transform4(b);
        if (qa.w <= near_w and qb.w <= near_w) return null;
        if (qa.w <= near_w) qa = clipAt(qa, qb);
        if (qb.w <= near_w) qb = clipAt(qb, qa);
        return .{ p.toScreen(qa.x, qa.y, qa.w), p.toScreen(qb.x, qb.y, qb.w) };
    }

    fn clipAt(behind: m3.Vec4, front: m3.Vec4) m3.Vec4 {
        const t = (near_w - behind.w) / (front.w - behind.w);
        return .{
            .x = behind.x + (front.x - behind.x) * t,
            .y = behind.y + (front.y - behind.y) * t,
            .z = behind.z + (front.z - behind.z) * t,
            .w = near_w,
        };
    }

    /// The ray under window point `(sx, sy)`, with a unit direction.
    pub fn ray(p: Proj, sx: f32, sy: f32) pick3.Ray {
        const nx = (sx - p.pos.x) / p.size.x * 2 - 1;
        const ny = 1 - (sy - p.pos.y) / p.size.y * 2;
        const a = unproject(p.inv_vp, nx, ny, 0);
        const b = unproject(p.inv_vp, nx, ny, 1);
        return .{ .o = a, .d = b.sub(a).normalized() };
    }

    fn unproject(inv: Mat4, x: f32, y: f32, z: f32) Vec3 {
        const q = inv.transform4(Vec3.v(x, y, z));
        return Vec3.v(q.x / q.w, q.y / q.w, q.z / q.w);
    }
};

/// Where world point `w` is in the window in the last frame of the Scene view (tests click there).
pub fn screenPos(v: *const View3d, w: Vec3) ?ImVec2 {
    const vp = v.frame.proj.mul(v.frame.view);
    const p: Proj = .{ .view = v.frame.view, .proj = v.frame.proj, .vp = vp, .inv_vp = vp.inverse(), .eye = v.lens.pos, .pos = v.frame.pos, .size = v.frame.size };
    return p.project(w);
}

pub const FarRect = struct { corners: [4]Vec3 };

const Painter = struct {
    dl: *c.ImDrawList,
    p: Proj,

    fn line(pt: Painter, a: Vec3, b: Vec3, col: u32, th: f32) void {
        const s = pt.p.segment(a, b) orelse return;
        const lo = pt.p.pos;
        const hi = ig.v2(lo.x + pt.p.size.x, lo.y + pt.p.size.y);
        if ((s[0].x < lo.x and s[1].x < lo.x) or (s[0].x > hi.x and s[1].x > hi.x) or (s[0].y < lo.y and s[1].y < lo.y) or (s[0].y > hi.y and s[1].y > hi.y)) return;
        c.ImDrawList_AddLineEx(pt.dl, s[0], s[1], col, th);
    }

    fn circle(pt: Painter, o: struct { center: Vec3, u: Vec3, v: Vec3, r: f32, col: u32, th: f32 }) void {
        var prev = o.center.add(o.u.scale(o.r));
        for (1..circle_segments + 1) |i| {
            const a = std.math.tau * @as(f32, @floatFromInt(i)) / circle_segments;
            const q = o.center.add(o.u.scale(@cos(a) * o.r)).add(o.v.scale(@sin(a) * o.r));
            pt.line(prev, q, o.col, o.th);
            prev = q;
        }
    }

    fn sphere(pt: Painter, center: Vec3, r: f32, col: u32, th: f32) void {
        pt.circle(.{ .center = center, .u = Vec3.right, .v = Vec3.up, .r = r, .col = col, .th = th });
        pt.circle(.{ .center = center, .u = Vec3.up, .v = .{ .z = 1 }, .r = r, .col = col, .th = th });
        pt.circle(.{ .center = center, .u = Vec3.right, .v = .{ .z = 1 }, .r = r, .col = col, .th = th });
    }

    fn box(pt: Painter, world: Mat4, b: Aabb, col: u32, th: f32) void {
        var cs: [8]Vec3 = undefined;
        for (0..8) |i| {
            const q = Vec3.v(if (i & 1 == 0) b.min.x else b.max.x, if (i & 2 == 0) b.min.y else b.max.y, if (i & 4 == 0) b.min.z else b.max.z);
            cs[i] = world.transformPoint(q);
        }
        const edges = [12][2]u3{ .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 6, 7 }, .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 }, .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 } };
        for (edges) |e| pt.line(cs[e[0]], cs[e[1]], col, th);
    }

    fn drawLight(pt: Painter, o: struct { w: *ecs.World, e: ecs.Entity, kind: scene3.Kind, g: tr.GlobalTransform3D, sel: bool, hov: bool }) void {
        const w = o.w;
        const strong = o.sel or o.hov;
        const wire_a: u8 = if (strong) 230 else 60;
        var col = ig.col32(255, 240, 180, 255);
        const fwd = o.g.rot.rotate(Vec3.forward);
        switch (o.kind) {
            .directional => {
                if (w.get(lights.DirectionalLight3D, o.e)) |l| col = lightColor(l.color);
                const tip = o.g.pos.add(fwd.scale(3));
                pt.line(o.g.pos, tip, alpha(col, wire_a), 1.5);
                const side = o.g.rot.rotate(Vec3.right).scale(0.25);
                const back = fwd.scale(-0.45);
                pt.line(tip, tip.add(back).add(side), alpha(col, wire_a), 1.5);
                pt.line(tip, tip.add(back).sub(side), alpha(col, wire_a), 1.5);
            },
            .point => {
                if (w.get(lights.PointLight3D, o.e)) |l| {
                    col = lightColor(l.color);
                    pt.sphere(o.g.pos, l.range, alpha(col, wire_a), 1);
                }
            },
            .spot => {
                if (w.get(lights.SpotLight3D, o.e)) |l| {
                    col = lightColor(l.color);
                    const up = o.g.rot.rotate(Vec3.up);
                    const right = o.g.rot.rotate(Vec3.right);
                    for ([2]f32{ l.outer_deg, l.inner_deg }) |deg| {
                        const r = l.range * @tan(std.math.degreesToRadians(deg));
                        pt.circle(.{ .center = o.g.pos.add(fwd.scale(l.range)), .u = right, .v = up, .r = r, .col = alpha(col, if (deg == l.outer_deg) wire_a else wire_a / 2), .th = 1 });
                    }
                    const r = l.range * @tan(std.math.degreesToRadians(l.outer_deg));
                    for ([4]Vec3{ right, right.neg(), up, up.neg() }) |d| pt.line(o.g.pos, o.g.pos.add(fwd.scale(l.range)).add(d.scale(r)), alpha(col, wire_a), 1);
                }
            },
            .mesh, .camera, .collider, .trigger, .empty => {},
        }
        if (pt.p.project(o.g.pos)) |sp| pt.icon(sp, o.kind, col, strong);
    }

    fn capsule(pt: Painter, o: struct { at: Vec3, x: Vec3, y: Vec3, z: Vec3, half: f32, r: f32, round: bool, col: u32 }) void {
        const top = o.at.add(o.y.scale(o.half));
        const bottom = o.at.sub(o.y.scale(o.half));
        pt.circle(.{ .center = top, .u = o.x, .v = o.z, .r = o.r, .col = o.col, .th = 1 });
        pt.circle(.{ .center = bottom, .u = o.x, .v = o.z, .r = o.r, .col = o.col, .th = 1 });
        for ([4]Vec3{ o.x, o.x.neg(), o.z, o.z.neg() }) |d| pt.line(top.add(d.scale(o.r)), bottom.add(d.scale(o.r)), o.col, 1);
        if (!o.round) return;
        for ([2]Vec3{ o.x, o.z }) |side| {
            for ([2]f32{ 1, -1 }) |sgn| {
                const cap = if (sgn > 0) top else bottom;
                var prev = cap.add(side.scale(o.r));
                for (1..circle_segments / 2 + 1) |i| {
                    const a = std.math.pi * @as(f32, @floatFromInt(i)) / (circle_segments / 2);
                    const q = cap.add(side.scale(@cos(a) * o.r)).add(o.y.scale(sgn * @sin(a) * o.r));
                    pt.line(prev, q, o.col, 1);
                    prev = q;
                }
            }
        }
    }

    fn drawBounds(pt: Painter, ed: *Editor, sid: u32, col: u32, th: f32) void {
        const e = ed.doc.entity(sid) orelse return;
        if (scene3.boxOf(ed.doc.world(), e)) |b| return pt.box(b.world, b.local, col, th);
        const b = scene3.boundsOf(&ed.doc, ed.items.items, sid) orelse return;
        pt.box(Mat4.identity, b, col, th);
    }

    fn drawEntities(pt: Painter, ed: *Editor) void {
        const w = ed.doc.world();
        const eye: ?u32 = if (ed.camera_preview.shown) |shown| shown.sid else null;
        for (ed.items.items) |it| {
            if (!ed.viewport.overlayRoom(.{ .dl = pt.dl, .share = Viewport.overlay_vertices / 2 })) break;
            const g = scene3.worldOf(w, it.e) orelse continue;
            const sel = ed.doc.isSelected(it.sid);
            const hov = ed.viewport.hovered_sid != null and ed.viewport.hovered_sid.? == it.sid;
            if (ed.show_icons) {
                if (scene3.lightKind(w, it.e)) |k| pt.drawLight(.{ .w = w, .e = it.e, .kind = k, .g = g, .sel = sel, .hov = hov });
                if (w.get(camera3d.Camera3D, it.e)) |cam| {
                    const game = ed.gx.viewRequest(0);
                    const canvas = ed.gx.view_policy.fit(.{ .w = game.w, .h = game.h }).canvas;
                    if (it.sid != eye) {
                        const far = pt.drawCameraGlyph(.{ .cam = cam.*, .g = g, .aspect = canvas.x / canvas.y, .sel = sel, .hov = hov });
                        if (sel) ed.view3d.camera_far = far;
                    }
                    if (w.get(camera3d.CameraSwingArm3D, it.e)) |arm| pt.drawSwingArm(.{ .w = w, .arm = arm.*, .g = g, .strong = sel or hov });
                }
                if (w.get(volfog.FogVolume, it.e)) |fv| pt.drawFogVolume(fv.*, g, sel or hov);
                if (w.get(decal.Decal, it.e)) |dc| pt.drawDecal(dc.*, g, sel or hov);
                if (w.get(probe.ReflectionProbe3D, it.e)) |rp| pt.drawProbe(rp.*, g, sel or hov);
            }
            if (ed.show_outlines) {
                if (scene3.colliderOf(&ed.doc, it.e)) |co| pt.drawCollider(co, sel or hov);
            }
            if (ed.show_icons and scene3.isPoint(&ed.doc, it.e)) {
                if (pt.p.project(g.pos)) |sp| pt.icon(sp, .empty, col_empty, sel or hov);
            }
            if (ed.doc.placeholderOf(it.e)) |held| {
                if (pt.p.project(g.pos)) |sp| Viewport.placeholderMark(pt.dl, sp, held.path);
            }
        }
        if (ed.viewport.hovered_sid) |hs| {
            if (hs != eye) pt.drawBounds(ed, hs, col_hover, 1);
        }
        for (ed.doc.selection.items) |s| {
            if (!ed.viewport.overlayRoom(.{ .dl = pt.dl })) break;
            if (s != eye) pt.drawBounds(ed, s, col_select, if (s == ed.doc.primary()) 2 else 1);
        }
        const spawned = ed.doc.runtimeSelected() orelse return;
        if (scene3.boxOf(w, spawned)) |b| return pt.box(b.world, b.local, col_select, 2);
        if (scene3.ownBounds(&ed.doc, spawned)) |b| pt.box(Mat4.identity, b, col_select, 2);
    }

    fn drawGrid(pt: Painter, cam: cam3.Cam) void {
        const h = @max(@abs(cam.eye.y), cam.dist * 0.3, 0.5);
        const step = std.math.pow(f32, 10, @floor(std.math.log10(h)));
        const n: f32 = grid_lines;
        const cx = @round(cam.eye.x / step);
        const cz = @round(cam.eye.z / step);
        const reach = n * step;
        for ([2]bool{ true, false }) |along_z| {
            var i: i32 = -grid_lines;
            while (i <= grid_lines) : (i += 1) {
                const fi: f32 = @floatFromInt(i);
                const k = (if (along_z) cx else cz) + fi;
                const axis_line = k == 0;
                const major = @mod(k, 10) == 0;
                const base: f32 = if (axis_line) 150 else if (major) 70 else 34;
                const col: u32 = if (axis_line) (if (along_z) ig.col32(80, 120, 255, 255) else ig.col32(255, 80, 80, 255)) else ig.col32(255, 255, 255, 255);
                const lo = (if (along_z) cz else cx) - n;
                for (0..grid_segments) |s| {
                    const fs: f32 = @floatFromInt(s);
                    const t0 = lo + fs * (2 * n / grid_segments);
                    const t1 = t0 + 2 * n / grid_segments;
                    const a = if (along_z) Vec3.v(k * step, 0, t0 * step) else Vec3.v(t0 * step, 0, k * step);
                    const b = if (along_z) Vec3.v(k * step, 0, t1 * step) else Vec3.v(t1 * step, 0, k * step);
                    const mid = a.add(b).scale(0.5);
                    const d = @sqrt((mid.x - cam.eye.x) * (mid.x - cam.eye.x) + (mid.z - cam.eye.z) * (mid.z - cam.eye.z));
                    const fade = std.math.clamp(1 - d / reach, 0, 1);
                    const al: u8 = @intFromFloat(base * fade * fade);
                    if (al == 0) continue;
                    pt.line(a, b, alpha(col, al), 1);
                }
            }
        }
    }

    fn icon(pt: Painter, at: ImVec2, kind: scene3.Kind, col: u32, big: bool) void {
        const r: f32 = if (big) 9 else 7;
        const dark = ig.col32(0, 0, 0, 170);
        c.ImDrawList_AddCircleFilled(pt.dl, at, r + 1.5, dark, 16);
        c.ImDrawList_AddCircleFilled(pt.dl, at, r, alpha(col, 235), 16);
        switch (kind) {
            .directional => for (0..8) |i| {
                const a = std.math.tau * @as(f32, @floatFromInt(i)) / 8;
                const d = ImVec2{ .x = @cos(a), .y = @sin(a) };
                c.ImDrawList_AddLineEx(pt.dl, .{ .x = at.x + d.x * (r + 2), .y = at.y + d.y * (r + 2) }, .{ .x = at.x + d.x * (r + 5), .y = at.y + d.y * (r + 5) }, alpha(col, 235), 1.5);
            },
            .spot => c.ImDrawList_AddTriangleFilled(pt.dl, .{ .x = at.x - 3.5, .y = at.y - 2.5 }, .{ .x = at.x + 3.5, .y = at.y - 2.5 }, .{ .x = at.x, .y = at.y + 3.5 }, dark),
            .camera => c.ImDrawList_AddRectFilled(pt.dl, .{ .x = at.x - 4, .y = at.y - 2.5 }, .{ .x = at.x + 4, .y = at.y + 2.5 }, dark),
            .empty => {
                c.ImDrawList_AddLineEx(pt.dl, .{ .x = at.x - 4, .y = at.y }, .{ .x = at.x + 4, .y = at.y }, dark, 1.5);
                c.ImDrawList_AddLineEx(pt.dl, .{ .x = at.x, .y = at.y - 4 }, .{ .x = at.x, .y = at.y + 4 }, dark, 1.5);
            },
            .mesh, .point, .collider, .trigger => {},
        }
    }

    fn drawCameraGlyph(pt: Painter, o: struct { cam: camera3d.Camera3D, g: tr.GlobalTransform3D, aspect: f32, sel: bool, hov: bool }) FarRect {
        const cam = o.cam;
        const g = o.g;
        const strong = o.sel or o.hov;
        const a: u8 = if (strong) 235 else 120;
        const near = @max(cam.near, 0.1);
        const far = @min(cam.far, 4);
        var cs: [2][4]Vec3 = undefined;
        for ([2]f32{ near, far }, 0..) |d, i| {
            const hh: f32 = if (cam.projection == .orthographic) cam.ortho_size * (d / far) else d * @tan(std.math.degreesToRadians(cam.fov_deg) * 0.5);
            const hw = hh * o.aspect;
            const corners = [4]Vec3{ Vec3.v(-hw, -hh, -d), Vec3.v(hw, -hh, -d), Vec3.v(hw, hh, -d), Vec3.v(-hw, hh, -d) };
            for (corners, 0..) |q, k| cs[i][k] = g.pos.add(g.rot.rotate(q));
        }
        for (0..4) |k| {
            pt.line(cs[1][k], cs[1][(k + 1) % 4], alpha(col_camera, a), 1);
            pt.line(cs[0][k], cs[1][k], alpha(col_camera, a), 1);
            if (cam.projection != .orthographic) pt.line(g.pos, cs[0][k], alpha(col_camera, a / 2), 1);
        }
        if (pt.p.project(g.pos)) |sp| pt.icon(sp, .camera, col_camera, strong);
        return .{ .corners = cs[1] };
    }

    fn drawSwingArm(pt: Painter, o: struct { w: *ecs.World, arm: camera3d.CameraSwingArm3D, g: tr.GlobalTransform3D, strong: bool }) void {
        if (o.arm.target.isNull() or !o.w.isAlive(o.arm.target)) return;
        const target = tr.computeWorld3D(o.w, o.arm.target) orelse return;
        const col = alpha(col_camera, if (o.strong) 235 else 120);
        const root = target.pos.add(o.arm.target_offset);
        pt.line(root, o.g.pos, col, if (o.strong) 2 else 1);
        const x = o.g.rot.rotate(Vec3.right);
        const y = o.g.rot.rotate(Vec3.up);
        const z = o.g.rot.rotate(.{ .z = 1 });
        const r = @max(o.arm.collision_radius, 0.01);
        pt.circle(.{ .center = o.g.pos, .u = x, .v = y, .r = r, .col = col, .th = 1 });
        pt.circle(.{ .center = o.g.pos, .u = y, .v = z, .r = r, .col = col, .th = 1 });
        pt.circle(.{ .center = o.g.pos, .u = x, .v = z, .r = r, .col = col, .th = 1 });
    }

    fn drawFogVolume(pt: Painter, v: volfog.FogVolume, g: tr.GlobalTransform3D, strong: bool) void {
        const col = alpha(col_fog, if (strong) 255 else 150);
        const half = Vec3.v(v.size.x * g.scale.x, v.size.y * g.scale.y, v.size.z * g.scale.z).scale(0.5);
        switch (v.shape) {
            .box => pt.box(Mat4.compose(g.pos, g.rot, Vec3.one), .{ .min = half.neg(), .max = half }, col, 1),
            .ellipsoid => {
                const x = g.rot.rotate(Vec3.right).scale(half.x);
                const y = g.rot.rotate(Vec3.up).scale(half.y);
                const z = g.rot.rotate(.{ .z = 1 }).scale(half.z);
                pt.circle(.{ .center = g.pos, .u = x, .v = y, .r = 1, .col = col, .th = 1 });
                pt.circle(.{ .center = g.pos, .u = y, .v = z, .r = 1, .col = col, .th = 1 });
                pt.circle(.{ .center = g.pos, .u = x, .v = z, .r = 1, .col = col, .th = 1 });
            },
        }
    }

    fn drawDecal(pt: Painter, d: decal.Decal, g: tr.GlobalTransform3D, strong: bool) void {
        const col = alpha(col_decal, if (strong) 255 else 150);
        const half = Vec3.v(d.size.x * g.scale.x, d.size.y * g.scale.y, d.size.z * g.scale.z).scale(0.5);
        pt.box(Mat4.compose(g.pos, g.rot, Vec3.one), .{ .min = half.neg(), .max = half }, col, 1);
        const up = g.rot.rotate(Vec3.up);
        const x = g.rot.rotate(Vec3.right).scale(half.x * 0.12);
        const tip = g.pos.sub(up.scale(half.y));
        pt.line(g.pos.add(up.scale(half.y)), tip, col, 1);
        pt.line(tip, tip.add(up.scale(half.y * 0.25)).add(x), col, 1);
        pt.line(tip, tip.add(up.scale(half.y * 0.25)).sub(x), col, 1);
    }

    fn drawProbe(pt: Painter, p: probe.ReflectionProbe3D, g: tr.GlobalTransform3D, strong: bool) void {
        const col = alpha(col_probe, if (strong) 255 else 150);
        const half = Vec3.v(p.extents.x * @abs(g.scale.x), p.extents.y * @abs(g.scale.y), p.extents.z * @abs(g.scale.z));
        const world = Mat4.compose(g.pos, g.rot, Vec3.one);
        pt.box(world, .{ .min = half.neg(), .max = half }, col, 1);
        const b = @max(p.blend_distance, 0);
        const inner = Vec3.v(@max(half.x - b, 0), @max(half.y - b, 0), @max(half.z - b, 0));
        if (b > 0) pt.box(world, .{ .min = inner.neg(), .max = inner }, alpha(col_probe, if (strong) 140 else 70), 1);
    }

    fn drawCollider(pt: Painter, co: scene3.Collider, strong: bool) void {
        const col = alpha(if (co.trigger) col_trigger else col_collider, if (strong) 255 else 170);
        const world = Mat4.compose(co.pos, co.rot, Vec3.one);
        const x = co.rot.rotate(Vec3.right);
        const y = co.rot.rotate(Vec3.up);
        const z = co.rot.rotate(.{ .z = 1 });
        switch (co.shape) {
            .box => |h| pt.box(world, .{ .min = h.neg(), .max = h }, col, 1),
            .sphere => |r| {
                pt.circle(.{ .center = co.pos, .u = x, .v = y, .r = r, .col = col, .th = 1 });
                pt.circle(.{ .center = co.pos, .u = y, .v = z, .r = r, .col = col, .th = 1 });
                pt.circle(.{ .center = co.pos, .u = x, .v = z, .r = r, .col = col, .th = 1 });
            },
            .capsule => |cp| (pt).capsule(.{ .at = co.pos, .x = x, .y = y, .z = z, .half = cp.half_height, .r = cp.radius, .round = true, .col = col }),
            .cylinder => |cy| (pt).capsule(.{ .at = co.pos, .x = x, .y = y, .z = z, .half = cy.half_height, .r = cy.radius, .round = false, .col = col }),
            .model => {},
        }
    }
};

fn alpha(col: u32, a: u8) u32 {
    return (col & 0x00ffffff) | (@as(u32, a) << 24);
}

fn lightColor(col: @import("../math.zig").Color) u32 {
    const f = struct {
        fn ch(v: f32) u8 {
            return @intFromFloat(std.math.clamp(v, 0, 1) * 255);
        }
    };
    return ig.col32(f.ch(col.r), f.ch(col.g), f.ch(col.b), 255);
}

/// Every entity under window point `mouse`, nearest first, in `v.hits`. With `locked` false the
/// locked entities (`Doc.locked`) are left out, as a click and the hover leave them out.
pub fn pickAll(v: *View3d, o: struct { ed: *Editor, p: Proj, mouse: ImVec2, locked: bool }) void {
    const ed = o.ed;
    const p = o.p;
    const mouse = o.mouse;
    v.hits.clearRetainingCapacity();
    for (ed.items.items) |it| {
        if (!o.locked and ed.doc.locked(it.e)) continue;
        const hit = rayEntity(.{ .doc = &ed.doc, .p = p, .mouse = mouse, .e = it.e }) orelse continue;
        v.hits.append(ed.gpa, .{ .sid = it.sid, .t = hit.t, .surface = hit.surface }) catch return;
    }
    std.mem.sort(state.Hit3, v.hits.items, {}, struct {
        fn before(_: void, a: state.Hit3, b: state.Hit3) bool {
            if (a.t != b.t) return a.t < b.t;
            return a.sid < b.sid;
        }
    }.before);
}

const RayHit = struct { t: f32, surface: bool };

fn rayEntity(o: struct { doc: *doc_mod.Doc, p: Proj, mouse: ImVec2, e: ecs.Entity }) ?RayHit {
    const w = o.doc.world();
    const ray = o.p.ray(o.mouse.x, o.mouse.y);
    const g = scene3.worldOf(w, o.e) orelse return null;
    var best: ?f32 = null;
    var surface = false;
    if (scene3.modelOf(w, o.e) != null or w.has(terrain.Terrain3D, o.e)) {
        if (scene3.rayHit(w, o.e, ray)) |hit| {
            best = hit.t;
            surface = true;
        }
    } else if (scene3.colliderOf(o.doc, o.e)) |co| {
        best = rayCollider(ray, co);
    }
    const icon_like = scene3.lightKind(w, o.e) != null or w.has(camera3d.Camera3D, o.e) or scene3.isPoint(o.doc, o.e);
    if (icon_like) {
        if (o.p.project(g.pos)) |sp| {
            const dx = sp.x - o.mouse.x;
            const dy = sp.y - o.mouse.y;
            if (dx * dx + dy * dy <= icon_pick_px * icon_pick_px) {
                const t = g.pos.sub(ray.o).dot(ray.d);
                if (best == null or t < best.?) best = t;
            }
        }
    }
    return .{ .t = best orelse return null, .surface = surface };
}

fn pickRuntime(o: struct { ed: *Editor, p: Proj, mouse: ImVec2, scene_t: ?f32 }) ?ecs.Entity {
    var all: std.ArrayList(ecs.Entity) = .empty;
    defer all.deinit(o.ed.gpa);
    o.ed.doc.listRuntime(&all) catch |err| {
        o.ed.report("pick", err);
        return null;
    };
    var nearest: ?f32 = o.scene_t;
    var found: ?ecs.Entity = null;
    for (all.items) |e| {
        const hit = rayEntity(.{ .doc = &o.ed.doc, .p = o.p, .mouse = o.mouse, .e = e }) orelse continue;
        if (nearest != null and hit.t >= nearest.?) continue;
        nearest = hit.t;
        found = e;
    }
    return found;
}

fn rayCollider(ray: pick3.Ray, co: scene3.Collider) ?f32 {
    const world = Mat4.compose(co.pos, co.rot, Vec3.one);
    return switch (co.shape) {
        .box => |h| pick3.rayObb(ray, world, h),
        .sphere => |r| pick3.raySphere(ray, co.pos, r),
        .capsule => |cp| pick3.rayObb(ray, world, Vec3.v(cp.radius, cp.half_height + cp.radius, cp.radius)),
        .cylinder => |cy| pick3.rayObb(ray, world, Vec3.v(cy.radius, cy.half_height, cy.radius)),
        .model => null,
    };
}

/// Where a file dropped at window point `mouse` goes: the surface of a model under the cursor,
/// else the ground plane y = 0, else a point in front of the camera. While `Editor.snapping`, x and
/// z are rounded to the grid step, and a point that was on a surface goes to the face below the
/// rounded one.
pub fn dropPoint(v: *View3d, ed: *Editor, p: Proj, mouse: ImVec2) Vec3 {
    v.pickAll(.{ .ed = ed, .p = p, .mouse = mouse, .locked = true });
    const ray = p.ray(mouse.x, mouse.y);
    const on_model: ?Vec3 = for (v.hits.items) |h| {
        if (h.surface) break ray.at(h.t);
    } else null;
    const at = on_model orelse ray.onGround() orelse ray.at(v.cam.dist);
    if (!ed.snapping()) return at;
    const cell = Vec3.v(@round(at.x / v.grid) * v.grid, at.y, @round(at.z / v.grid) * v.grid);
    if (on_model == null) return cell;
    const face = scene3.Surface.below(.{ .doc = &ed.doc, .items = ed.items.items, .at = cell }) orelse return cell;
    return face.pos;
}

/// Where a file added without a drop position goes, as Add to scene of Assets and a drop in the
/// Hierarchy add it: `dropPoint` of the place the pointer last stood still in the Scene view for
/// `rest_seconds`, or of the middle of the view when it has not yet.
pub fn addPoint(v: *View3d, ed: *Editor) Vec3 {
    const panel = v.frame;
    const f = v.rested orelse ImVec2{ .x = 0.5, .y = 0.5 };
    return v.dropPoint(ed, Proj.init(v.lens, panel.pos, panel.size), .{ .x = panel.pos.x + f.x * panel.size.x, .y = panel.pos.y + f.y * panel.size.y });
}

/// Adds the file `path` to the open scene with its pivot at world point `at`, selected and as one
/// undo step: an instance of a scene file, or an entity named after a model file with a `Mesh3D`
/// that draws it. With `surface_snap` it lands as `landSelection` puts it.
pub fn add(v: *View3d, o: struct { ed: *Editor, what: enum { prefab, model }, path: []const u8, at: Vec3 }) void {
    const ed = o.ed;
    const made = switch (o.what) {
        .prefab => ed.doc.instantiatePrefab3(o.path, o.at),
        .model => ed.doc.createModel(.{ .mesh = o.path, .at = o.at }),
    };
    const sid = made catch |err| return switch (err) {
        error.LacksComponent => ed.console.err("{s}: the game registers no Mesh3D with a Transform3D, so the scene cannot hold a model", .{o.path}),
        else => ed.report(if (o.what == .prefab) "add scene" else "add model", err),
    };
    ed.hierarchy.scroll_to = sid;
    switch (o.what) {
        .prefab => ed.console.info("added {s} as #{d}", .{ o.path, sid }),
        .model => ed.console.info("added a model of {s} as #{d}", .{ o.path, sid }),
    }
    v.landSelection(.{ .ed = ed });
}

/// World transform `g` as surface snap leaves it: on the model face below, and with
/// `surface_align` turned upright on it. The entities of `skip` and everything below them are not
/// looked at. `g` itself while `surface_snap` is off or no model is below.
pub fn onSurface(v: *const View3d, o: struct { ed: *Editor, g: tr.GlobalTransform3D, skip: []const ecs.Entity }) tr.GlobalTransform3D {
    if (!v.surface_snap) return o.g;
    const face = scene3.Surface.below(.{ .doc = &o.ed.doc, .items = o.ed.items.items, .at = o.g.pos, .skip = o.skip }) orelse return o.g;
    return .{ .pos = face.pos, .rot = if (v.surface_align) face.upright(o.g.rot) else o.g.rot, .scale = o.g.scale };
}

/// With `surface_snap` on, puts each top-level entity of the selection on the model face below it
/// and makes that part of the newest undo step: the drop, paste or duplicate that made them. The
/// entities with the scene ids `beside` are not stood on: the ones a copy was made from.
pub fn landSelection(v: *View3d, o: struct { ed: *Editor, beside: []const u32 = &.{} }) void {
    const ed = o.ed;
    if (!v.surface_snap) return;
    const doc = &ed.doc;
    const made = doc.lastStep() orelse return;
    ed.report("list", doc.list(&ed.items));
    var tops: std.ArrayList(u32) = .empty;
    defer tops.deinit(ed.gpa);
    var moved: std.ArrayList(ecs.Entity) = .empty;
    defer moved.deinit(ed.gpa);
    doc.topLevel(doc.selection.items, &tops) catch |err| return ed.report("snap to surface", err);
    inline for (.{ tops.items, o.beside }) |ids| {
        for (ids) |sid| moved.append(ed.gpa, doc.entity(sid) orelse continue) catch |err| return ed.report("snap to surface", err);
    }
    const w = doc.world();
    for (tops.items) |sid| {
        const e = doc.entity(sid) orelse continue;
        var t = (w.get(tr.Transform3D, e) orelse continue).*;
        const landed = v.onSurface(.{ .ed = ed, .g = scene3.worldOf(w, e) orelse continue, .skip = moved.items }).relativeTo(scene3.parentWorld(w, e));
        t.pos = landed.pos;
        if (v.surface_align) t.rot = landed.rot;
        ed.report("snap to surface", doc.setTransform3D(.{ .sid = sid, .t = t, .merge = true, .extend = true, .label = "Snap to surface" }));
    }
    ed.report("snap to surface", doc.foldSteps(made));
}

fn snapStep(v: *const View3d, op: gizmo.Op) f32 {
    return switch (op) {
        .translate => v.grid,
        .rotate => snap_rotate_deg,
        .scale => snap_scale,
    };
}

fn endGizmo(v: *View3d, ed: *Editor) void {
    if (!v.gz.active) return;
    const copy_step = v.gz.copy_step;
    v.gz = .{};
    v.gz_rest.clearAndFree(ed.gpa);
    v.alt_copy_sources.clearAndFree(ed.gpa);
    ed.report("move", ed.doc.closeEdit());
    if (copy_step) |first| ed.report("copy", ed.doc.foldSteps(first));
}

fn applyGizmo(v: *View3d, ed: *Editor, mat: Mat4) void {
    const g = &v.gz;
    const x = mat.axis(0);
    const y = mat.axis(1);
    const z = mat.axis(2);
    const lx = x.length();
    const ly = y.length();
    const lz = z.length();
    var world = g.start_world;
    const landing = g.op == .translate and v.surface_snap and !g.moves_along_y;
    const aligning = landing and v.surface_align;
    var moved: std.ArrayList(ecs.Entity) = .empty;
    defer moved.deinit(ed.gpa);
    if (landing) {
        moved.append(ed.gpa, ed.doc.entity(g.sid) orelse return) catch |err| return ed.report("move", err);
        for (v.gz_rest.items) |f| moved.append(ed.gpa, ed.doc.entity(f.sid) orelse continue) catch |err| return ed.report("move", err);
        for (v.alt_copy_sources.items) |sid| moved.append(ed.gpa, ed.doc.entity(sid) orelse continue) catch |err| return ed.report("move", err);
    }
    switch (g.op) {
        .translate => {
            world.pos = mat.position();
            if (landing) {
                world.pos.y = @max(world.pos.y, (scene3.worldOf(ed.doc.world(), moved.items[0]) orelse world).pos.y);
                world = v.onSurface(.{ .ed = ed, .g = world, .skip = moved.items });
                g.mat.m[13] = world.pos.y;
            }
        },
        .rotate => {
            if (lx < 1e-9 or ly < 1e-9 or lz < 1e-9) return;
            world.rot = Quat.fromBasis(x.scale(1 / lx), y.scale(1 / ly), z.scale(1 / lz)).normalized();
        },
        .scale => world.scale = .{
            .x = std.math.copysign(lx, g.start_world.scale.x),
            .y = std.math.copysign(ly, g.start_world.scale.y),
            .z = std.math.copysign(lz, g.start_world.scale.z),
        },
    }
    const rel = world.relativeTo(g.parent);
    var t = g.start_local;
    const label: []const u8 = switch (g.op) {
        .translate => "Move",
        .rotate => "Rotate",
        .scale => "Scale",
    };
    switch (g.op) {
        .translate => {
            t.pos = rel.pos;
            if (aligning) t.rot = rel.rot;
        },
        .rotate => t.rot = rel.rot,
        .scale => t.scale = rel.scale,
    }
    const turn = world.rot.mul(g.start_world.rot.conjugate());
    for (v.gz_rest.items) |f| {
        var at = f.start_world;
        switch (g.op) {
            .translate => {
                at.pos = f.start_world.pos.add(mat.position().sub(g.start_world.pos));
                if (landing) {
                    if (ed.doc.entity(f.sid)) |e| at.pos.y = @max(at.pos.y, (scene3.worldOf(ed.doc.world(), e) orelse at).pos.y);
                    at = v.onSurface(.{ .ed = ed, .g = at, .skip = moved.items });
                }
            },
            .rotate => {
                at.pos = g.start_world.pos.add(turn.rotate(f.start_world.pos.sub(g.start_world.pos)));
                at.rot = turn.mul(f.start_world.rot).normalized();
            },
            .scale => inline for (.{ "x", "y", "z" }) |axis| {
                const was = @field(g.start_world.scale, axis);
                if (@abs(was) > 1e-9) @field(at.scale, axis) = @field(f.start_world.scale, axis) * @field(world.scale, axis) / was;
            },
        }
        const local = at.relativeTo(f.parent);
        var ft = f.start_local;
        switch (g.op) {
            .translate => {
                ft.pos = local.pos;
                if (aligning) ft.rot = local.rot;
            },
            .rotate => {
                ft.pos = local.pos;
                ft.rot = local.rot;
            },
            .scale => ft.scale = local.scale,
        }
        ed.doc.setTransform3D(.{ .sid = f.sid, .t = ft, .merge = true, .extend = true, .label = label }) catch |err| {
            ed.console.err("{s}: {s}", .{ label, @errorName(err) });
            return v.endGizmo(ed);
        };
    }
    ed.doc.setTransform3D(.{ .sid = g.sid, .t = t, .merge = true, .extend = true, .label = label }) catch |err| {
        ed.console.err("{s}: {s}", .{ label, @errorName(err) });
        v.endGizmo(ed);
    };
}

fn gatherFollowers(v: *View3d, ed: *Editor, e: ecs.Entity) doc_mod.Error!void {
    const doc = &ed.doc;
    const w = doc.world();
    var tops: std.ArrayList(u32) = .empty;
    defer tops.deinit(ed.gpa);
    try doc.topLevel(doc.selection.items, &tops);
    v.gz_rest.clearRetainingCapacity();
    for (tops.items) |sid| {
        const other = doc.entity(sid) orelse continue;
        if (other.eql(e) or tr.isDescendantOf(w, e, other) or doc.locked(other)) continue;
        const local = w.get(tr.Transform3D, other) orelse continue;
        try v.gz_rest.append(ed.gpa, .{ .sid = sid, .start_world = scene3.worldOf(w, other) orelse continue, .start_local = local.*, .parent = scene3.parentWorld(w, other) });
    }
}

fn resizable(v: *const View3d, ed: *Editor) ?struct { sid: u32, collider: scene3.Collider } {
    if (!ed.show_outlines or !ed.doc.editable() or ed.key_transform.on() or ed.stamp.path() != null or ed.scatter.on() or v.gz.active) return null;
    const sid = ed.doc.primary() orelse return null;
    const e = ed.doc.entity(sid) orelse return null;
    if (ed.doc.locked(e)) return null;
    const held = scene3.colliderOf(&ed.doc, e) orelse return null;
    if (held.shape == .model or ed.doc.isDerived(e, ed.doc.entryIndex("Collider3D").?)) return null;
    return .{ .sid = sid, .collider = held };
}

fn updateResize(v: *View3d, ed: *Editor, ray: pick3.Ray) void {
    const held = v.resize orelse return;
    const live: ?scene3.Collider = if (ed.doc.entity(held.sid)) |e| scene3.colliderOf(&ed.doc, e) else null;
    if (!c.igIsMouseDown(c.ImGuiMouseButton_Left) or !ed.doc.editable() or live == null) {
        v.resize = null;
        return ed.report("resize collider", ed.doc.closeEdit());
    }
    const at = live.?.along(held.grip, ray) orelse return;
    const shape = live.?.resized(.{ .grip = held.grip, .to = at + held.press_offset, .step = if (ed.snapping()) v.grid * 0.5 else 0 });
    scene3.setColliderShape(&ed.doc, .{ .sid = held.sid, .shape = shape, .merge = true }) catch |err| {
        v.resize = null;
        ed.report("resize collider", err);
    };
}

fn gizmoCapturesPointer(v: *View3d, ed: *Editor, pt: Painter) bool {
    const sid = ed.doc.primary() orelse {
        v.endGizmo(ed);
        return false;
    };
    const e = ed.doc.entity(sid) orelse {
        v.endGizmo(ed);
        return false;
    };
    const w = ed.doc.world();
    if (!ed.doc.editable() or !w.has(tr.Transform3D, e) or ed.doc.locked(e) or (v.gz.active and v.gz.sid != sid)) {
        v.endGizmo(ed);
        return false;
    }
    var mat: Mat4 = if (v.gz.active) v.gz.mat else (scene3.worldMatrix(w, e) orelse return false);
    const was = v.gz.active;
    const changed = gizmo.manipulate(.{ .view = pt.p.view, .proj = pt.p.proj, .op = ed.scene_tool, .space = if (v.gizmo_world) .world else .local, .matrix = &mat, .snap = if (ed.snapping()) v.snapStep(ed.scene_tool) else null });
    const using = gizmo.isUsing();
    if (using and !was) {
        ed.report("move", ed.doc.closeEdit());
        v.gatherFollowers(ed, e) catch |err| ed.console.err("move: {s}", .{@errorName(err)});
        v.gz = .{
            .active = true,
            .sid = sid,
            .op = ed.scene_tool,
            .mat = mat,
            .start_world = scene3.worldOf(w, e) orelse .{},
            .start_local = (w.get(tr.Transform3D, e) orelse return true).*,
            .parent = scene3.parentWorld(w, e),
            .copy_pending = ig.io().*.KeyAlt,
            .moves_along_y = gizmo.heldMovesY(),
        };
    } else if (using and changed) {
        if (v.gz.copy_pending) {
            v.gz.copy_pending = false;
            v.alt_copy_sources.appendSlice(ed.gpa, ed.doc.selection.items) catch |err| ed.report("copy", err);
            if (ed.doc.duplicateEntities(.{ .ids = ed.doc.selection.items })) |_| {
                v.gz.copy_step = ed.doc.lastStep();
                v.gz.sid = ed.doc.primary() orelse sid;
            } else |err| ed.report("copy", err);
            ed.report("list", ed.doc.list(&ed.items));
            if (ed.doc.entity(v.gz.sid)) |held| v.gatherFollowers(ed, held) catch |err| ed.console.err("move: {s}", .{@errorName(err)});
        }
        v.gz.mat = mat;
        v.applyGizmo(ed, mat);
    } else if (!using and was) v.endGizmo(ed);
    return gizmo.isOver() or using;
}

/// Once per frame, after the ImGui frame began and before any window.
pub fn beginFrame() void {
    gizmo.beginFrame();
}

pub fn draw(v: *View3d, ed: *Editor, panel_pos: ImVec2, panel_size: ImVec2) void {
    // Models load in the first frames of the game; boxes made before that are only points.
    const settled = ed.viewport.scene.settled and (!scene3.modelsPending(&ed.doc, ed.items.items) or ed.frame_no > model_wait_frames);
    if (!v.cam_placed and settled) {
        v.cam_placed = true;
        const selected = if (ed.doc.primary()) |sid| scene3.boundsOf(&ed.doc, ed.items.items, sid) else null;
        v.cam = cam3.firstView(.{ .bounds = selected orelse scene3.sceneBounds(&ed.doc, ed.items.items), .aspect = ed.viewport.scene.aspect() });
    }
    if (v.focus_wait) |f| if (settled) {
        v.focus_wait = null;
        v.focus(ed, f.sid, f.fit);
    };
    if (!settled or v.scene_box_revision != ed.doc.revision) {
        v.scene_box = scene3.sceneBounds(&ed.doc, ed.items.items);
        v.scene_box_revision = ed.doc.revision;
    }
    v.cam.reach = if (v.scene_box) |b| b.center().sub(v.cam.eye).length() + b.extents().length() else 0;
    v.lens = v.cam.view3d();
    const preview = ed.camera_preview.begin(ed);
    const picture: ?CameraPreview.Picture = if (preview) |shown| ed.camera_preview.draw(.{ .ed = ed, .held = shown, .pos = panel_pos, .avail = panel_size }) else null;
    const previewing = picture != null;
    const pos = if (picture) |pic| pic.pos else panel_pos;
    const avail = if (picture) |pic| pic.size else panel_size;
    if (preview) |shown| {
        v.lens = shown.view.solid;
    } else {
        const k = ed.dpi();
        ed.gx.requestView(1, .{
            .w = @intFromFloat(@round(avail.x * k)),
            .h = @intFromFloat(@round(avail.y * k)),
            .zoom_px = 1,
            .view3d = v.lens,
            .unlit = ed.sceneUnlit(),
        });
        if (ed.gx.viewImage(1)) |img| {
            const flip = ed.gx.viewFlipped();
            c.igImageEx(ig.imageRef(img), avail, ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
        } else c.igDummy(avail);
    }

    if (c.igBeginDragDropTarget()) {
        // Dear ImGui frees a delivered payload in igEndDragDropTarget, so the drop runs before it.
        inline for (.{ "PREFAB", "MODEL" }, .{ .prefab, .model }) |kind, what| {
            if (c.igAcceptDragDropPayload(kind, 0)) |pl| {
                if (ed.doc.editable()) v.add(.{ .ed = ed, .what = what, .path = ig.payloadPath(pl), .at = v.dropPoint(ed, Proj.init(v.lens, pos, avail), ig.io().*.MousePos) });
            }
        }
        if (c.igAcceptDragDropPayload("IMAGE", 0)) |pl| ed.addSprite(ig.payloadPath(pl), null);
        c.igEndDragDropTarget();
    }

    // No widget covers the view: ImGuizmo only takes a click when no item is hovered or active.
    const io = ig.io();
    const mp = io.*.MousePos;
    const hovered = c.igIsWindowHovered(0) and c.igIsMouseHoveringRect(pos, ig.v2(pos.x + avail.x, pos.y + avail.y));
    ed.viewport.scene.hovered = hovered;

    const dt = io.*.DeltaTime;
    v.still_seconds = if (hovered and io.*.MouseDelta.x == 0 and io.*.MouseDelta.y == 0) v.still_seconds + dt else 0;
    if (v.still_seconds >= rest_seconds) v.rested = .{ .x = (mp.x - pos.x) / avail.x, .y = (mp.y - pos.y) / avail.y };

    const transforming = ed.key_transform.on();
    if (hovered and v.cam_drag == .none and !transforming) {
        if (c.igIsMouseClicked(c.ImGuiMouseButton_Right)) {
            v.cam_drag = .fly;
        } else if (c.igIsMouseClicked(c.ImGuiMouseButton_Middle)) {
            v.cam_drag = .pan;
        } else if (c.igIsMouseClicked(c.ImGuiMouseButton_Left) and io.*.KeyAlt and !v.gz_hot_last_frame) v.cam_drag = .orbit;
    }
    const held: c.ImGuiMouseButton = switch (v.cam_drag) {
        .none => 0,
        .fly => c.ImGuiMouseButton_Right,
        .pan => c.ImGuiMouseButton_Middle,
        .orbit => c.ImGuiMouseButton_Left,
    };
    if (v.cam_drag != .none and !c.igIsMouseDown(held)) v.cam_drag = .none;
    v.flying = v.cam_drag == .fly;
    if (v.flying) {
        v.cam_move.cancel();
        const d = io.*.MouseDelta;
        v.cam.look(d.x, d.y);
        const key = struct {
            fn down(kk: c.ImGuiKey) f32 {
                return if (c.igIsKeyDown(kk)) 1 else 0;
            }
        }.down;
        v.cam.fly(.{ .forward_axis = key(c.ImGuiKey_W) - key(c.ImGuiKey_S), .right_axis = key(c.ImGuiKey_D) - key(c.ImGuiKey_A), .up_axis = key(c.ImGuiKey_E) - key(c.ImGuiKey_Q), .fast = io.*.KeyShift, .dt = dt });
        if (io.*.MouseWheel != 0) v.cam.scaleSpeed(io.*.MouseWheel);
    } else if (v.cam_drag == .orbit) {
        v.cam_move.cancel();
        const d = io.*.MouseDelta;
        v.cam.orbit(d.x, d.y);
    } else if (v.cam_drag == .pan) {
        v.cam_move.cancel();
        const d = io.*.MouseDelta;
        v.cam.pan(d.x, d.y, avail.y);
    } else if (hovered and io.*.MouseWheel != 0) {
        v.cam_move.cancel();
        const p0 = Proj.init(v.lens, pos, avail);
        if (!previewing) v.cam.dolly(p0.ray(mp.x, mp.y).d, io.*.MouseWheel);
    }
    if (previewing and (v.cam_drag != .none or v.cam_move.active() or (hovered and io.*.MouseWheel != 0))) ed.camera_preview.on = false;
    if (!previewing) v.lens = v.cam.view3d();

    const pt: Painter = .{ .dl = c.igGetWindowDrawList(), .p = Proj.init(v.lens, pos, avail) };
    v.frame = .{ .view = pt.p.view, .proj = pt.p.proj, .pos = pos, .size = avail };

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    c.ImDrawList_PushClipRect(pt.dl, pos, ig.v2(pos.x + avail.x, pos.y + avail.y), true);
    defer c.ImDrawList_PopClipRect(pt.dl);
    if (ed.show_grid and !previewing) pt.drawGrid(v.cam);
    ed.viewport.beginOverlays(pt.dl);
    v.camera_far = null;
    pt.drawEntities(ed);
    ed.viewport.endOverlays(.{ .ed = ed, .dl = pt.dl, .at = ig.v2(pos.x + 8, pos.y + 8) });

    gizmo.setViewport(.{ .drawlist = pt.dl, .x = pos.x, .y = pos.y, .w = avail.x, .h = avail.y, .orthographic = v.lens.ortho });
    const stamping = ed.stamp.path() != null;
    const scattering = ed.scatter.on();
    const primary = if (ed.doc.primary()) |sid| ed.doc.entity(sid) else null;
    const no_gizmo = (if (preview) |shown| ed.doc.primary() == shown.sid else false) or (if (primary) |e| camera3d.rigPose(ed.doc.world(), e) != null else false);
    if (stamping or scattering or no_gizmo) v.endGizmo(ed);
    ed.key_transform.pointer(.{ .ed = ed, .lens = .{ .solid = pt.p }, .dl = pt.dl });
    const over_gizmo = !stamping and !scattering and !transforming and !no_gizmo and v.gizmoCapturesPointer(ed, pt);
    v.gz_hot_last_frame = over_gizmo;
    var over_cube = false;
    if (!previewing) {
        var view = pt.p.view;
        gizmo.viewCube(.{ .view = &view, .length = v.cam.dist, .x = pos.x + avail.x - view_cube_px - 8, .y = pos.y + 8, .w = view_cube_px, .h = view_cube_px, .background = ig.col32(20, 20, 24, 70) });
        over_cube = gizmo.viewCubeHovered() or gizmo.viewCubeUsing();
        if (gizmo.viewCubeUsing() and !std.mem.eql(f32, &view.m, &pt.p.view.m)) {
            v.cam_move.cancel();
            v.cam.setView(view);
        }
    }

    const idle = hovered and !transforming and !over_gizmo and !over_cube and !v.flying and !c.igIsMouseDown(c.ImGuiMouseButton_Middle);
    const sized = v.resizable(ed);
    const resize_hot: ?usize = if (v.resize) |taken| taken.grip else if (sized == null or !idle) null else for (0..scene3.Collider.grips) |i| {
        const sp = pt.p.project(sized.?.collider.gripAt(i).?) orelse continue;
        if (@abs(sp.x - mp.x) <= collider_grab_px and @abs(sp.y - mp.y) <= collider_grab_px) break i;
    } else null;
    if (idle) {
        v.pickAll(.{ .ed = ed, .p = pt.p, .mouse = mp, .locked = false });
        ed.viewport.hovered_sid = if (v.hits.items.len > 0) v.hits.items[0].sid else null;
    } else ed.viewport.hovered_sid = null;
    if (v.resize == null and resize_hot != null and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !io.*.KeyAlt) {
        ed.report("resize collider", ed.doc.closeEdit());
        const reach = sized.?.collider.reach(resize_hot.?).?;
        v.resize = .{ .sid = sized.?.sid, .grip = resize_hot.?, .press_offset = reach - (sized.?.collider.along(resize_hot.?, pt.p.ray(mp.x, mp.y)) orelse reach) };
    } else if (stamping) {
        const ground = pt.p.ray(mp.x, mp.y).onGround();
        ed.stamp.paint(.{ .ed = ed, .at = ground, .hovered = idle and !io.*.KeyAlt });
        if (ground != null and idle and ed.doc.editable()) {
            const col = if (ed.stamp.erasing()) Stamp.col_erase else Stamp.col_place;
            const corners = ed.stamp.outline(ground.?);
            for (corners, 0..) |a, i| pt.line(a, corners[(i + 1) % 4], col, 2);
            pt.line(corners[0].lerp(corners[2], 0.5), corners[0].lerp(corners[1], 0.5), col, 2);
        }
    } else if (scattering) {
        var own: std.ArrayList(ecs.Entity) = .empty;
        defer own.deinit(ed.gpa);
        ed.report("scatter", ed.scatter.instances(ed, &own));
        const centre = scene3.Surface.along(.{ .doc = &ed.doc, .items = ed.items.items, .ray = pt.p.ray(mp.x, mp.y), .skip = own.items });
        const col = if (ed.scatter.erasing()) Stamp.col_erase else Stamp.col_place;
        if (centre != null and idle and ed.doc.editable()) {
            const face = centre.?;
            const side = face.normal.cross(if (@abs(face.normal.x) < 0.9) Vec3.right else Vec3.up).normalized();
            pt.circle(.{ .center = face.pos, .u = side, .v = face.normal.cross(side), .r = ed.scatter.radius, .col = col, .th = 2 });
            pt.line(face.pos, face.pos.add(face.normal.scale(ed.scatter.radius * 0.25)), col, 2);
        }
        ed.scatter.paint(.{ .ed = ed, .at = centre, .hovered = idle and !io.*.KeyAlt }) catch |err| {
            if (err != error.NoTransform) ed.report("scatter", err);
        };
    } else if (idle and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !io.*.KeyAlt) {
        const close = @abs(mp.x - ed.viewport.last_click.x) < 4 and @abs(mp.y - ed.viewport.last_click.y) < 4;
        ed.viewport.last_click = mp;
        var under: ?u32 = null;
        if (v.hits.items.len == 0) {
            ed.viewport.cycle = 0;
        } else {
            if (close) ed.viewport.cycle += 1 else ed.viewport.cycle = 0;
            under = v.hits.items[ed.viewport.cycle % v.hits.items.len].sid;
        }
        const spawned = if (ed.doc.editable() or io.*.KeyShift) null else pickRuntime(.{ .ed = ed, .p = pt.p, .mouse = mp, .scene_t = if (v.hits.items.len > 0) v.hits.items[0].t else null });
        if (spawned) |e| {
            ed.doc.selectRuntime(e);
        } else if (io.*.KeyShift) {
            ed.viewport.box = .{ .start = mp, .extend = true, .toggle = under };
        } else {
            ed.doc.select(under);
            if (under) |sid| ed.hierarchy.scroll_to = sid;
            ed.viewport.box = .{ .start = mp, .extend = false };
        }
    }
    if (ed.viewport.boxReleased(mp)) |b| {
        if (b.started) {
            var boxed: std.ArrayList(u32) = .empty;
            defer boxed.deinit(ed.gpa);
            const lo = b.lo(mp);
            const hi = b.hi(mp);
            for (ed.items.items) |it| {
                if (ed.doc.locked(it.e)) continue;
                const at = if (scene3.boundsOf(&ed.doc, ed.items.items, it.sid)) |bounds| bounds.center() else (scene3.worldOf(ed.doc.world(), it.e) orelse continue).pos;
                const sp = pt.p.project(at) orelse continue;
                if (sp.x < lo.x or sp.x > hi.x or sp.y < lo.y or sp.y > hi.y) continue;
                boxed.append(ed.gpa, it.sid) catch |err| ed.console.err("box select: {s}", .{@errorName(err)});
            }
            ed.report("box select", ed.doc.selectMany(.{ .ids = boxed.items, .extend = b.extend }));
        } else if (b.toggle) |sid| ed.report("select", ed.doc.toggleSelected(sid));
    }
    v.updateResize(ed, pt.p.ray(mp.x, mp.y));
    if (v.resizable(ed)) |shown| {
        const col = if (shown.collider.trigger) col_trigger else col_collider;
        for (0..scene3.Collider.grips) |i| {
            const sp = pt.p.project(shown.collider.gripAt(i).?) orelse continue;
            c.ImDrawList_AddRectFilled(pt.dl, ig.v2(sp.x - collider_grip_half_px, sp.y - collider_grip_half_px), ig.v2(sp.x + collider_grip_half_px, sp.y + collider_grip_half_px), if (resize_hot == i) col_hover | 0xFF000000 else col);
        }
    }
    ed.viewport.drawBox(pt.dl, mp);

    var tb: [460]u8 = undefined;
    var nb: [300]u8 = undefined;
    const running: []const u8 = if (ed.doc.mode != .edit) "   (game running)" else "";
    const tool = if (scattering) ed.scatter.note(&nb) else ed.stamp.note(.{ .ed = ed, .buf = &nb });
    const mode: []const u8 = switch (ed.scene_tool) {
        .translate => "Move",
        .rotate => "Rotate",
        .scale => "Scale",
    };
    var kb: [200]u8 = undefined;
    const info = if (ed.key_transform.on())
        ig.labelf(&tb, "{s}", .{ed.key_transform.note(&kb)})
    else
        ig.labelf(&tb, "{s}  {s}   camera {d:.1} m/s{s}{s}", .{ mode, if (v.gizmo_world) "Global" else "Local", v.cam.speed, tool, running });
    if (!previewing) c.ImDrawList_AddText(pt.dl, ig.v2(pos.x + 8, pos.y + 6), ig.col32(255, 255, 255, 190), info.ptr);
}

pub fn frameAll(v: *View3d, ed: *Editor) void {
    const to = if (scene3.sceneBounds(&ed.doc, ed.items.items)) |b| v.cam.framing(.{ .box = b, .aspect = ed.viewport.scene.aspect() }) else v.cam.centeredOn(Vec3.zero);
    v.cam_move.start(v.cam, to);
}

pub fn frameSelection(v: *View3d, ed: *Editor) void {
    var all: ?Aabb = null;
    for (ed.doc.selection.items) |sid| {
        const b = scene3.boundsOf(&ed.doc, ed.items.items, sid) orelse continue;
        if (all) |*held| {
            held.grow(b.min);
            held.grow(b.max);
        } else all = b;
    }
    if (all) |b| v.cam_move.start(v.cam, v.cam.framing(.{ .box = b, .aspect = ed.viewport.scene.aspect() }));
}

/// Moves the camera to entity `sid`: to look at it from the same distance, or with `fit` to a distance
/// that shows its bounds.
pub fn focus(v: *View3d, ed: *Editor, sid: u32, fit: bool) void {
    if (!ed.viewport.scene.settled or (scene3.modelsPending(&ed.doc, ed.items.items) and ed.frame_no <= model_wait_frames)) {
        v.focus_wait = .{ .sid = sid, .fit = fit };
        return;
    }
    const b = scene3.boundsOf(&ed.doc, ed.items.items, sid) orelse return;
    const to = if (fit) v.cam.framing(.{ .box = b, .aspect = ed.viewport.scene.aspect() }) else v.cam.centeredOn(b.center());
    v.cam_move.start(v.cam, to);
}
