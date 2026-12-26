//! The Scene view of a 3D scene: the world drawn by the 3D renderer from the editor camera
//! (`cam3.zig`), shown in the panel, with a ground grid, light, camera and collider overlays, picking
//! by a ray under the cursor, and the transform gizmo and view cube of ImGuizmo (`gizmo.zig`). The
//! overlays are ImGui draw-list lines projected from 3D; the Game view never sees them.
const camera3d = @import("../camera3d.zig");
const decal = @import("../render3d/decal.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const lights = @import("../render3d/lights.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const volfog = @import("../render3d/volfog.zig");
const c = ig.c;
const cam3 = @import("cam3.zig");
const console = @import("console.zig");
const gizmo = @import("gizmo.zig");
const panels = @import("panels.zig");
const pick3 = @import("pick3.zig");
const scene3 = @import("scene3.zig");
const state = @import("state.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const Editor = state.Editor;
const ImVec2 = ig.ImVec2;

/// Steps of the gizmo while Ctrl (Cmd) is held or Snap is on: metres, degrees, a scale factor.
pub const snap_translate: f32 = 0.5;
pub const snap_rotate_deg: f32 = 15;
pub const snap_scale: f32 = 0.1;
/// A light, camera or empty is picked within this many points of its icon.
pub const icon_pick_px: f32 = 12;
/// Side of the view cube in the top right corner.
pub const view_cube_px: f32 = 112;
/// Lines of the grid on each side of the camera.
const grid_lines: i32 = 30;
const grid_segments: i32 = 6;
const circle_segments: usize = 32;
/// The first view waits this many frames for the models to load, no longer.
const model_wait_frames: u32 = 90;

const col_collider = ig.col32(80, 220, 120, 230);
const col_trigger = ig.col32(255, 170, 60, 230);
const col_select = ig.col32(255, 220, 60, 255);
const col_hover = ig.col32(255, 255, 255, 170);
const col_camera = ig.col32(120, 190, 255, 230);
const col_empty = ig.col32(200, 120, 255, 200);
const col_fog = ig.col32(150, 200, 255, 230);
const col_decal = ig.col32(255, 170, 70, 230);

const dpi = ig.dpi;

// ---------------------------------------------------------------------------- projection

/// The camera of the frame being drawn and the panel it draws into.
pub const Proj = struct {
    view: Mat4,
    proj: Mat4,
    vp: Mat4,
    inv_vp: Mat4,
    eye: Vec3,
    pos: ImVec2,
    size: ImVec2,

    pub fn init(cam: cam3.Cam, pos: ImVec2, size: ImVec2) Proj {
        const view = cam.viewMatrix();
        const proj = cam.projection(size.x / @max(size.y, 1));
        const vp = proj.mul(view);
        return .{ .view = view, .proj = proj, .vp = vp, .inv_vp = vp.inverse(), .eye = cam.eye, .pos = pos, .size = size };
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
pub fn screenPos(ed: *Editor, w: Vec3) ?ImVec2 {
    const vp = ed.view3.proj.mul(ed.view3.view);
    const p: Proj = .{ .view = ed.view3.view, .proj = ed.view3.proj, .vp = vp, .inv_vp = vp.inverse(), .eye = ed.cam3.eye, .pos = ed.scene.pos, .size = ed.scene.size };
    return p.project(w);
}

// ---------------------------------------------------------------------------- drawing

const Painter = struct {
    dl: *c.ImDrawList,
    p: Proj,

    fn line(pt: Painter, a: Vec3, b: Vec3, col: u32, th: f32) void {
        const s = pt.p.segment(a, b) orelse return;
        c.ImDrawList_AddLineEx(pt.dl, s[0], s[1], col, th);
    }

    /// A circle of radius `r` around `center` in the plane of `u` and `v`.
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

    /// The edges of the box `b` placed by `world`.
    fn box(pt: Painter, world: Mat4, b: Aabb, col: u32, th: f32) void {
        var cs: [8]Vec3 = undefined;
        for (0..8) |i| {
            const q = Vec3.v(if (i & 1 == 0) b.min.x else b.max.x, if (i & 2 == 0) b.min.y else b.max.y, if (i & 4 == 0) b.min.z else b.max.z);
            cs[i] = world.transformPoint(q);
        }
        const edges = [12][2]u3{ .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 6, 7 }, .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 }, .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 } };
        for (edges) |e| pt.line(cs[e[0]], cs[e[1]], col, th);
    }

    fn drawLight(pt: Painter, o: struct { ed: *Editor, e: ecs.Entity, kind: scene3.Kind, g: tr.GlobalTransform3D, sel: bool, hov: bool }) void {
        const w = o.ed.doc.world();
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
        if (pt.p.project(o.g.pos)) |sp| icon(pt, sp, o.kind, col, strong);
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
};

fn alpha(col: u32, a: u8) u32 {
    return (col & 0x00ffffff) | (@as(u32, a) << 24);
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

fn lightColor(col: @import("../math.zig").Color) u32 {
    const f = struct {
        fn ch(v: f32) u8 {
            return @intFromFloat(std.math.clamp(v, 0, 1) * 255);
        }
    };
    return ig.col32(f.ch(col.r), f.ch(col.g), f.ch(col.b), 255);
}

/// A disc with a mark for the kind, at a point of the window.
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

fn drawCameraGlyph(pt: Painter, cam: camera3d.Camera3D, g: tr.GlobalTransform3D, sel: bool, hov: bool) void {
    const strong = sel or hov;
    const a: u8 = if (strong) 235 else 120;
    const near = @max(cam.near, 0.1);
    const far = @min(cam.far, 4);
    const aspect: f32 = 16.0 / 9.0;
    var cs: [2][4]Vec3 = undefined;
    for ([2]f32{ near, far }, 0..) |d, i| {
        const hh: f32 = if (cam.projection == .orthographic) cam.ortho_size * (d / far) else d * @tan(std.math.degreesToRadians(cam.fov_deg) * 0.5);
        const hw = hh * aspect;
        const corners = [4]Vec3{ Vec3.v(-hw, -hh, -d), Vec3.v(hw, -hh, -d), Vec3.v(hw, hh, -d), Vec3.v(-hw, hh, -d) };
        for (corners, 0..) |q, k| cs[i][k] = g.pos.add(g.rot.rotate(q));
    }
    for (0..4) |k| {
        pt.line(cs[1][k], cs[1][(k + 1) % 4], alpha(col_camera, a), 1);
        pt.line(cs[0][k], cs[1][k], alpha(col_camera, a), 1);
        if (cam.projection != .orthographic) pt.line(g.pos, cs[0][k], alpha(col_camera, a / 2), 1);
    }
    if (pt.p.project(g.pos)) |sp| icon(pt, sp, .camera, col_camera, strong);
}

/// A fog volume's outline: its box, or the three great ellipses of its ellipsoid.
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

/// A decal's box, and an arrow through it along its projection axis (local -y), from the upper face to the lower one.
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

fn drawBounds(pt: Painter, ed: *Editor, sid: u32, col: u32, th: f32) void {
    const e = ed.doc.entity(sid) orelse return;
    if (scene3.boxOf(ed.doc.world(), e)) |b| return pt.box(b.world, b.local, col, th);
    const b = scene3.boundsOf(ed, sid) orelse return;
    pt.box(Mat4.identity, b, col, th);
}

fn isPoint(ed: *Editor, e: ecs.Entity) bool {
    const w = ed.doc.world();
    return scene3.modelOf(w, e) == null and scene3.colliderOf(ed, e) == null and scene3.lightKind(w, e) == null and !w.has(camera3d.Camera3D, e);
}

fn drawEntities(pt: Painter, ed: *Editor) void {
    const w = ed.doc.world();
    for (ed.items.items) |it| {
        const g = scene3.worldOf(w, it.e) orelse continue;
        const sel = ed.doc.selected != null and ed.doc.selected.? == it.sid;
        const hov = ed.hovered_sid != null and ed.hovered_sid.? == it.sid;
        if (scene3.lightKind(w, it.e)) |k| (pt).drawLight(.{ .ed = ed, .e = it.e, .kind = k, .g = g, .sel = sel, .hov = hov });
        if (w.get(camera3d.Camera3D, it.e)) |cam| drawCameraGlyph(pt, cam.*, g, sel, hov);
        if (w.get(volfog.FogVolume, it.e)) |fv| drawFogVolume(pt, fv.*, g, sel or hov);
        if (w.get(decal.Decal, it.e)) |dc| drawDecal(pt, dc.*, g, sel or hov);
        if (ed.show_outlines) {
            if (scene3.colliderOf(ed, it.e)) |co| drawCollider(pt, co, sel or hov);
        }
        if (isPoint(ed, it.e)) {
            if (pt.p.project(g.pos)) |sp| icon(pt, sp, .empty, col_empty, sel or hov);
        }
    }
    if (ed.hovered_sid) |hs| drawBounds(pt, ed, hs, col_hover, 1);
    if (ed.doc.selected) |s| drawBounds(pt, ed, s, col_select, 2);
}

// ---------------------------------------------------------------------------- picking

/// Every entity under window point `mouse`, nearest first, in `ed.hits3`.
pub fn pickAll(ed: *Editor, p: Proj, mouse: ImVec2) void {
    ed.hits3.clearRetainingCapacity();
    const ray = p.ray(mouse.x, mouse.y);
    const w = ed.doc.world();
    for (ed.items.items) |it| {
        const g = scene3.worldOf(w, it.e) orelse continue;
        var best: ?f32 = null;
        var surface = false;
        const model = scene3.modelOf(w, it.e);
        if (model) |a| {
            if (scene3.worldMatrix(w, it.e)) |wm| {
                if (pick3.rayModel(ray, a, wm)) |t| {
                    best = t;
                    surface = true;
                }
            }
        } else if (scene3.colliderOf(ed, it.e)) |co| {
            best = rayCollider(ray, co);
        }
        const icon_like = scene3.lightKind(w, it.e) != null or w.has(camera3d.Camera3D, it.e) or isPoint(ed, it.e);
        if (icon_like) {
            if (p.project(g.pos)) |sp| {
                const dx = sp.x - mouse.x;
                const dy = sp.y - mouse.y;
                if (dx * dx + dy * dy <= icon_pick_px * icon_pick_px) {
                    const t = g.pos.sub(ray.o).dot(ray.d);
                    if (best == null or t < best.?) best = t;
                }
            }
        }
        if (best) |t| ed.hits3.append(ed.gpa, .{ .sid = it.sid, .t = t, .surface = surface }) catch return;
    }
    std.mem.sort(state.Hit3, ed.hits3.items, {}, struct {
        fn before(_: void, a: state.Hit3, b: state.Hit3) bool {
            if (a.t != b.t) return a.t < b.t;
            return a.sid < b.sid;
        }
    }.before);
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

/// Where a prefab dropped at window point `mouse` goes: the surface of a model under the cursor,
/// else the ground plane y = 0, else a point in front of the camera.
pub fn dropPoint(ed: *Editor, p: Proj, mouse: ImVec2) Vec3 {
    pickAll(ed, p, mouse);
    const ray = p.ray(mouse.x, mouse.y);
    for (ed.hits3.items) |h| if (h.surface) return ray.at(h.t);
    if (@abs(ray.d.y) > 1e-5) {
        const t = -ray.o.y / ray.d.y;
        if (t > 0) return ray.at(t);
    }
    return ray.at(ed.cam3.dist);
}

// ---------------------------------------------------------------------------- the gizmo

fn snapping(ed: *Editor) bool {
    return ed.snap_always or ig.io().*.KeyCtrl or ig.io().*.KeySuper;
}

fn snapStep(op: gizmo.Op) f32 {
    return switch (op) {
        .translate => snap_translate,
        .rotate => snap_rotate_deg,
        .scale => snap_scale,
    };
}

fn endGizmo(ed: *Editor) void {
    if (!ed.gz.active) return;
    ed.gz.active = false;
    ed.report("move", ed.doc.closeEdit());
}

/// Turns the matrix ImGuizmo edited into the local `Transform3D`: only what the operation changes is
/// taken, converted into the space of the parent.
fn applyGizmo(ed: *Editor, mat: Mat4) void {
    const g = &ed.gz;
    const x = mat.axis(0);
    const y = mat.axis(1);
    const z = mat.axis(2);
    const lx = x.length();
    const ly = y.length();
    const lz = z.length();
    var world = g.start_world;
    switch (g.op) {
        .translate => world.pos = mat.position(),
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
        .translate => t.pos = rel.pos,
        .rotate => t.rot = rel.rot,
        .scale => t.scale = rel.scale,
    }
    ed.doc.setTransform3D(.{ .sid = g.sid, .t = t, .merge = true, .label = label }) catch |err| {
        console.err("{s}: {s}", .{ label, @errorName(err) });
        endGizmo(ed);
    };
}

/// Draws the gizmo of the selection and lets the pointer drag it. True while the pointer is over a
/// handle or a handle is held, so a click is not also a pick.
fn runGizmo(ed: *Editor, pt: Painter) bool {
    const sid = ed.doc.selected orelse {
        endGizmo(ed);
        return false;
    };
    const e = ed.doc.entity(sid) orelse {
        endGizmo(ed);
        return false;
    };
    const w = ed.doc.world();
    if (!ed.doc.editable() or !w.has(tr.Transform3D, e) or (ed.gz.active and ed.gz.sid != sid)) {
        endGizmo(ed);
        return false;
    }
    var mat: Mat4 = if (ed.gz.active) ed.gz.mat else (scene3.worldMatrix(w, e) orelse return false);
    const was = ed.gz.active;
    const changed = gizmo.manipulate(.{ .view = pt.p.view, .proj = pt.p.proj, .op = ed.gizmo_op, .space = if (ed.gizmo_world) .world else .local, .matrix = &mat, .snap = if (snapping(ed)) snapStep(ed.gizmo_op) else null });
    const using = gizmo.isUsing();
    if (using and !was) {
        ed.gz = .{
            .active = true,
            .sid = sid,
            .op = ed.gizmo_op,
            .mat = mat,
            .start_world = scene3.worldOf(w, e) orelse .{},
            .start_local = (w.get(tr.Transform3D, e) orelse return true).*,
            .parent = scene3.parentWorld(w, e),
        };
    } else if (using and changed) {
        ed.gz.mat = mat;
        applyGizmo(ed, mat);
    } else if (!using and was) endGizmo(ed);
    return gizmo.isOver() or using;
}

// ---------------------------------------------------------------------------- the view

/// Once per frame, after the ImGui frame began and before any window.
pub fn beginFrame() void {
    gizmo.beginFrame();
}

/// Draws the 3D Scene view into the window the caller began, below the tab bar: `pos` and `avail` are
/// the panel's place. Returns nothing; all state is in `ed`.
pub fn draw(ed: *Editor, pos: ImVec2, avail: ImVec2) void {
    // Models load in the first frames of the game; boxes made before that are only points.
    const settled = !scene3.modelsPending(ed) or ed.frame_no > model_wait_frames;
    if (!ed.cam3_placed and settled) {
        ed.cam3_placed = true;
        ed.cam3 = cam3.firstView(scene3.sceneBounds(ed));
    }
    if (ed.focus3) |f| if (settled) {
        ed.focus3 = null;
        focus(ed, f.sid, f.fit);
    };
    const k = dpi();
    gfx.requestView(1, .{
        .w = @intFromFloat(@round(avail.x * k)),
        .h = @intFromFloat(@round(avail.y * k)),
        .zoom_px = 1,
        .view3d = ed.cam3.view3d(),
    });
    if (gfx.viewImage(1)) |v| {
        const flip = gfx.viewFlipped();
        c.igImageEx(ig.imageRef(v), avail, ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
    } else c.igDummy(avail);

    // A prefab dropped from the Assets panel lands on the image.
    const drop_target = c.igBeginDragDropTarget();
    var dropped: ?[]const u8 = null;
    if (drop_target) {
        if (c.igAcceptDragDropPayload("PREFAB", 0)) |pl| dropped = panels.payloadPath(pl);
        c.igEndDragDropTarget();
    }

    // No widget covers the view: ImGuizmo only takes a click when no item is hovered or active.
    const hovered = c.igIsWindowHovered(0) and c.igIsMouseHoveringRect(pos, ig.v2(pos.x + avail.x, pos.y + avail.y));
    ed.scene.hovered = hovered;

    const io = ig.io();
    const mp = io.*.MousePos;
    const dt = io.*.DeltaTime;

    // ---- camera: right mouse looks and flies, Alt + left orbits, middle pans, the wheel dollies
    if (hovered and ed.cam_drag == .none) {
        if (c.igIsMouseClicked(c.ImGuiMouseButton_Right)) {
            ed.cam_drag = .fly;
        } else if (c.igIsMouseClicked(c.ImGuiMouseButton_Middle)) {
            ed.cam_drag = .pan;
        } else if (c.igIsMouseClicked(c.ImGuiMouseButton_Left) and io.*.KeyAlt) ed.cam_drag = .orbit;
    }
    const held: c.ImGuiMouseButton = switch (ed.cam_drag) {
        .none => 0,
        .fly => c.ImGuiMouseButton_Right,
        .pan => c.ImGuiMouseButton_Middle,
        .orbit => c.ImGuiMouseButton_Left,
    };
    if (ed.cam_drag != .none and !c.igIsMouseDown(held)) ed.cam_drag = .none;
    ed.flying = ed.cam_drag == .fly;
    if (ed.flying) {
        ed.cam3_move.cancel();
        const d = io.*.MouseDelta;
        ed.cam3.look(d.x, d.y);
        const key = struct {
            fn down(kk: c.ImGuiKey) f32 {
                return if (c.igIsKeyDown(kk)) 1 else 0;
            }
        }.down;
        ed.cam3.fly(.{ .forward_axis = key(c.ImGuiKey_W) - key(c.ImGuiKey_S), .right_axis = key(c.ImGuiKey_D) - key(c.ImGuiKey_A), .up_axis = key(c.ImGuiKey_E) - key(c.ImGuiKey_Q), .fast = io.*.KeyShift, .dt = dt });
        if (io.*.MouseWheel != 0) ed.cam3.scaleSpeed(io.*.MouseWheel);
    } else if (ed.cam_drag == .orbit) {
        ed.cam3_move.cancel();
        const d = io.*.MouseDelta;
        ed.cam3.orbit(d.x, d.y);
    } else if (ed.cam_drag == .pan) {
        ed.cam3_move.cancel();
        const d = io.*.MouseDelta;
        ed.cam3.pan(d.x, d.y, avail.y);
    } else if (hovered and io.*.MouseWheel != 0) {
        ed.cam3_move.cancel();
        const p0 = Proj.init(ed.cam3, pos, avail);
        ed.cam3.dolly(p0.ray(mp.x, mp.y).d, io.*.MouseWheel);
    }

    const pt: Painter = .{ .dl = c.igGetWindowDrawList(), .p = Proj.init(ed.cam3, pos, avail) };
    ed.view3 = .{ .view = pt.p.view, .proj = pt.p.proj };

    if (dropped) |path| {
        if (ed.doc.editable()) {
            const at = dropPoint(ed, pt.p, mp);
            if (ed.doc.instantiatePrefab3(path, at)) |sid| {
                ed.doc.select(sid);
                ed.scroll_hierarchy_to = sid;
                console.info("added {s} as #{d}", .{ path, sid });
            } else |err| ed.report("add scene", err);
        }
    }

    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    c.ImDrawList_PushClipRect(pt.dl, pos, ig.v2(pos.x + avail.x, pos.y + avail.y), true);
    defer c.ImDrawList_PopClipRect(pt.dl);
    if (ed.show_grid) drawGrid(pt, ed.cam3);
    drawEntities(pt, ed);

    // ---- gizmo and view cube
    gizmo.setViewport(.{ .drawlist = pt.dl, .x = pos.x, .y = pos.y, .w = avail.x, .h = avail.y, .orthographic = false });
    const over_gizmo = runGizmo(ed, pt);
    var view = pt.p.view;
    gizmo.viewCube(.{ .view = &view, .length = ed.cam3.dist, .x = pos.x + avail.x - view_cube_px - 8, .y = pos.y + 8, .w = view_cube_px, .h = view_cube_px, .background = ig.col32(20, 20, 24, 70) });
    const over_cube = gizmo.viewCubeHovered() or gizmo.viewCubeUsing();
    if (gizmo.viewCubeUsing() and !std.mem.eql(f32, &view.m, &pt.p.view.m)) {
        ed.cam3_move.cancel();
        ed.cam3.setView(view);
    }

    // ---- what is under the cursor; a click selects it and cycles through what lies there
    const idle = hovered and !over_gizmo and !over_cube and !ed.flying and !c.igIsMouseDown(c.ImGuiMouseButton_Middle);
    if (idle) {
        pickAll(ed, pt.p, mp);
        ed.hovered_sid = if (ed.hits3.items.len > 0) ed.hits3.items[0].sid else null;
    } else ed.hovered_sid = null;
    if (idle and c.igIsMouseClicked(c.ImGuiMouseButton_Left) and !io.*.KeyAlt) {
        const close = @abs(mp.x - ed.last_click.x) < 4 and @abs(mp.y - ed.last_click.y) < 4;
        ed.last_click = mp;
        if (ed.hits3.items.len == 0) {
            ed.doc.select(null);
            ed.cycle = 0;
        } else {
            var idx: usize = 0;
            if (close) {
                ed.cycle += 1;
                idx = ed.cycle % ed.hits3.items.len;
            } else ed.cycle = 0;
            const sid = ed.hits3.items[idx].sid;
            ed.doc.select(sid);
            ed.scroll_hierarchy_to = sid;
        }
    }

    // ---- the corner text
    var tb: [160]u8 = undefined;
    const running: []const u8 = if (ed.doc.mode != .edit) "   (game running)" else "";
    const mode: []const u8 = switch (ed.gizmo_op) {
        .translate => "Move",
        .rotate => "Rotate",
        .scale => "Scale",
    };
    const info = ig.labelf(&tb, "{s}  {s}   camera {d:.1} m/s{s}", .{ mode, if (ed.gizmo_world) "Global" else "Local", ed.cam3.speed, running });
    c.ImDrawList_AddText(pt.dl, ig.v2(pos.x + 8, pos.y + 6), ig.col32(255, 255, 255, 190), info.ptr);
}

// ---------------------------------------------------------------------------- focus

/// Moves the camera to entity `sid`: to look at it from the same distance, or with `fit` to a distance
/// that shows its bounds.
pub fn focus(ed: *Editor, sid: u32, fit: bool) void {
    if (scene3.modelsPending(ed) and ed.frame_no <= model_wait_frames) {
        ed.focus3 = .{ .sid = sid, .fit = fit };
        return;
    }
    const b = scene3.boundsOf(ed, sid) orelse return;
    const to = if (fit) ed.cam3.framing(b) else ed.cam3.centeredOn(b.center());
    ed.cam3_move.start(ed.cam3, to);
}
