//! A transform of the selection that a key begins in the Scene view: `Shortcut.move`, `rotate` or
//! `scale`. The pointer sets the amount, or a typed number does. X, Y and Z keep it to one axis, a
//! second press of the same key to that axis of the primary entity, a third frees it, and with Shift
//! the axis is the one left out. Tab moves the typed number of a move or a scale to the next free
//! axis. Enter or a left click makes it one undo step. Esc or a right click puts every entity back
//! and leaves no step.
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const gizmo = @import("gizmo.zig");
const handles2d = @import("handles2d.zig");
const ig = @import("ig.zig");
const keys = @import("shortcuts.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const pick3 = @import("pick3.zig");
const profile = @import("../profile.zig");
const scene3 = @import("scene3.zig");
const state = @import("state.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const c = ig.c;

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Editor = @import("Editor.zig");
const ImVec2 = ig.ImVec2;
const View3d = @import("View3d.zig");
const KeyTransform = @This();

pub const Axis = enum(u2) {
    x,
    y,
    z,

    const all = [3]Axis{ .x, .y, .z };

    fn name(a: Axis) u8 {
        return "XYZ"[@backingInt(a)];
    }

    fn unit(a: Axis) Vec3 {
        return switch (a) {
            .x => .{ .x = 1 },
            .y => .{ .y = 1 },
            .z => .{ .z = 1 },
        };
    }

    fn color(a: Axis) u32 {
        return switch (a) {
            .x => ig.col32(255, 90, 90, 220),
            .y => ig.col32(90, 255, 90, 220),
            .z => ig.col32(90, 140, 255, 220),
        };
    }
};

pub const Constraint = union(enum) {
    free,
    along: Axis,
    without: Axis,
};

/// How the Scene view shows the world: it turns a window point into a ray and a world point into a
/// window point. A 2D world is the plane z = 0 seen along +z.
pub const Lens = union(enum) {
    flat: struct { panel: state.Panel, cam: state.Camera },
    solid: View3d.Proj,

    fn ray(l: Lens, at: ImVec2) pick3.Ray {
        switch (l) {
            .flat => |f| {
                const w = f.panel.toWorld(f.cam, at.x, at.y);
                return .{ .o = .{ .x = w.x, .y = w.y }, .d = .{ .z = 1 } };
            },
            .solid => |p| return p.ray(at.x, at.y),
        }
    }

    fn depth(l: Lens) Vec3 {
        return switch (l) {
            .flat => .{ .z = 1 },
            .solid => |p| p.ray(p.pos.x + p.size.x * 0.5, p.pos.y + p.size.y * 0.5).d,
        };
    }

    fn screen(l: Lens, at: Vec3) ?ImVec2 {
        return switch (l) {
            .flat => |f| f.panel.toScreen(f.cam, .{ .x = at.x, .y = at.y }),
            .solid => |p| p.project(at),
        };
    }

    fn segment(l: Lens, a: Vec3, b: Vec3) ?[2]ImVec2 {
        return switch (l) {
            .flat => |f| .{ f.panel.toScreen(f.cam, .{ .x = a.x, .y = a.y }), f.panel.toScreen(f.cam, .{ .x = b.x, .y = b.y }) },
            .solid => |p| p.segment(a, b),
        };
    }

    fn onPlane(l: Lens, at: ImVec2, through: Vec3, normal: Vec3) ?Vec3 {
        const r = l.ray(at);
        const slope = r.d.dot(normal);
        if (@abs(slope) < 1e-3) return null;
        return r.at(through.sub(r.o).dot(normal) / slope);
    }

    fn alongLine(l: Lens, at: ImVec2, through: Vec3, dir: Vec3) ?f32 {
        const r = l.ray(at);
        const off = through.sub(r.o);
        const b = dir.dot(r.d);
        if (1 - b * b < 1e-4) return null;
        return (b * r.d.dot(off) - dir.dot(off)) / (1 - b * b);
    }
};

const Item = struct {
    sid: u32,
    world: tr.GlobalTransform3D,
    local: union(enum) {
        flat: struct { t: tr.Transform2D, parent: tr.GlobalTransform2D },
        solid: struct { t: tr.Transform3D, parent: tr.GlobalTransform3D },
    },
};

const Typed = struct {
    digits: [20]u8 = @splat(0),
    len: usize = 0,
    negative: bool = false,

    fn value(t: *const Typed) ?f32 {
        if (t.len == 0 and !t.negative) return null;
        const v = std.fmt.parseFloat(f32, t.digits[0..t.len]) catch 0;
        return if (t.negative) -v else v;
    }
};

const Amount = union(gizmo.Op) {
    translate: Vec3,
    rotate: struct { axis: Vec3, angle: f32 },
    scale: Vec3,
};

const min_scale_arm_pt: f32 = 8;
const axis_reach: f32 = 1e4;

op: ?gizmo.Op = null,
flat: bool = true,
constraint: Constraint = .free,
local: bool = false,
typed: [3]Typed = @splat(.{}),
entry: Axis = .x,
per_axis: bool = false,
lands: bool = false,
items: std.ArrayList(Item) = .empty,
pivot: Vec3 = .{},
primary_rot: Quat = .{},
start_mouse: ImVec2 = .{ .x = 0, .y = 0 },
pointer_angle: ?f32 = null,
turned: f32 = 0,
amount: Amount = .{ .translate = .{} },

pub fn on(k: *const KeyTransform) bool {
    return k.op != null;
}

/// Begins `op` on the selection from where the pointer is. Does nothing unless the pointer is over
/// the Scene view of a scene being edited, an entity that can move is selected, and no drag, box
/// select, gizmo, camera drag, paint tool or Skeleton 2D edit is in progress. Ends an open edit first.
pub fn begin(k: *KeyTransform, ed: *Editor, op: gizmo.Op) void {
    const doc = &ed.doc;
    const v = &ed.viewport;
    if (k.on() or !doc.editable() or !v.scene.visible or !v.scene.hovered) return;
    if (v.drag != null or v.box != null or ed.view3d.gz.active or ed.view3d.cam_drag != .none) return;
    if (ed.stamp.path() != null or ed.scatter.on() or ed.tile_paint.tool != null) return;
    if (ed.skel2d_editor.busy() or ed.skel2d_editor.wantsMouse(doc)) return;
    ed.report("transform", doc.closeEdit());
    k.flat = !(profile.has3d and ed.is3d);
    k.gather(ed) catch |err| return ed.report("transform", err);
    if (k.items.items.len == 0) return k.items.clearAndFree(ed.gpa);
    k.op = op;
    k.start_mouse = ig.io().*.MousePos;
    k.reset();
    c.igSetWindowFocusStr(Editor.Panel.scene.title().ptr);
}

fn reset(k: *KeyTransform) void {
    k.constraint = .free;
    k.local = false;
    k.typed = @splat(.{});
    k.entry = .x;
    k.per_axis = false;
    k.lands = false;
    k.pointer_angle = null;
    k.turned = 0;
}

fn gather(k: *KeyTransform, ed: *Editor) doc_mod.Error!void {
    const doc = &ed.doc;
    const w = doc.world();
    var tops: std.ArrayList(u32) = .empty;
    defer tops.deinit(ed.gpa);
    try doc.topLevel(doc.selection.items, &tops);
    k.items.clearRetainingCapacity();
    var sum = Vec3.zero;
    for (tops.items) |sid| {
        const e = doc.entity(sid) orelse continue;
        if (doc.locked(e)) continue;
        const parent = doc.parentOf(e);
        if (k.flat) {
            if (doc.movablePos(sid) == null) continue;
            const t = w.get(tr.Transform2D, e) orelse continue;
            const g = tr.computeWorld2D(w, e) orelse continue;
            const under: tr.GlobalTransform2D = if (parent) |p| tr.computeWorld2D(w, p) orelse .{} else .{};
            try k.items.append(ed.gpa, .{
                .sid = sid,
                .world = .{ .pos = .{ .x = g.pos.x, .y = g.pos.y }, .rot = Quat.axisAngle(.{ .z = 1 }, g.rot), .scale = .{ .x = g.scale.x, .y = g.scale.y, .z = 1 } },
                .local = .{ .flat = .{ .t = t.*, .parent = under } },
            });
        } else if (comptime profile.has3d) {
            const t = w.get(tr.Transform3D, e) orelse continue;
            const g = tr.computeWorld3D(w, e) orelse continue;
            const under: tr.GlobalTransform3D = if (parent) |p| tr.computeWorld3D(w, p) orelse .{} else .{};
            try k.items.append(ed.gpa, .{ .sid = sid, .world = g, .local = .{ .solid = .{ .t = t.*, .parent = under } } });
        }
        sum = sum.add(k.items.items[k.items.items.len - 1].world.pos);
    }
    const n = k.items.items.len;
    if (n == 0) return;
    k.pivot = sum.scale(1 / @as(f32, @floatFromInt(n)));
    k.primary_rot = k.items.items[n - 1].world.rot;
    const lead = doc.primary() orelse return;
    for (k.items.items) |it| {
        if (it.sid == lead) k.primary_rot = it.world.rot;
    }
}

fn end(k: *KeyTransform, ed: *Editor) void {
    k.op = null;
    k.items.clearAndFree(ed.gpa);
}

/// Ends the transform as one undo step.
pub fn commit(k: *KeyTransform, ed: *Editor) void {
    if (!k.on()) return;
    k.end(ed);
    ed.report("transform", ed.doc.closeEdit());
}

/// Ends the transform with every entity where it was, and no undo step.
pub fn cancel(k: *KeyTransform, ed: *Editor) void {
    if (!k.on()) return;
    k.end(ed);
    ed.report("transform", ed.doc.cancelEdit());
}

/// The keys of a transform in progress. While one is, `Editor.shortcuts` runs this and no other
/// shortcut.
pub fn keyboard(k: *KeyTransform, ed: *Editor) void {
    const io = ig.io();
    const op = k.op orelse return;
    if (!ed.doc.editable() or !ed.viewport.scene.visible) return k.cancel(ed);
    if (c.igIsKeyPressed(c.ImGuiKey_Escape)) return k.cancel(ed);
    if (c.igIsKeyPressed(c.ImGuiKey_Enter) or c.igIsKeyPressed(c.ImGuiKey_KeypadEnter)) return k.commit(ed);
    if (io.*.KeyCtrl or io.*.KeySuper or io.*.KeyAlt) return;
    inline for (.{ keys.Shortcut.move, keys.Shortcut.rotate, keys.Shortcut.scale }, .{ .translate, .rotate, .scale }) |key, to| {
        if (key.pressed() and op != to) {
            ed.report("transform", ed.doc.cancelEdit());
            k.op = to;
            k.start_mouse = io.*.MousePos;
            k.reset();
            return;
        }
    }
    inline for (.{ c.ImGuiKey_X, c.ImGuiKey_Y, c.ImGuiKey_Z }, .{ Axis.x, Axis.y, Axis.z }) |key, axis| {
        const fits = if (k.flat) axis != .z and op != .rotate else op != .rotate or !io.*.KeyShift;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (fits and c.igIsKeyPressedEx(key, false)) {
            const to: Constraint = if (io.*.KeyShift) .{ .without = axis } else .{ .along = axis };
            const again = std.meta.eql(k.constraint, to);
            k.constraint = if (again and k.local) .free else to;
            k.local = again and !k.local;
            const first = k.firstFree(.x);
            if (!k.per_axis) std.mem.swap(Typed, &k.typed[@backingInt(k.entry)], &k.typed[@backingInt(first)]);
            if (!k.per_axis or !k.freeAxes()[@backingInt(k.entry)]) k.entry = first;
        }
    }
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (op != .rotate and c.igIsKeyPressedEx(c.ImGuiKey_Tab, false)) {
        k.per_axis = true;
        k.entry = k.firstFree(@fromBackingInt(@intCast((@as(u8, @backingInt(k.entry)) + 1) % 3)));
    }
    const t = &k.typed[@backingInt(k.entry)];
    if (c.igIsKeyPressed(c.ImGuiKey_Backspace)) {
        if (t.len > 0) t.len -= 1 else t.negative = false;
    }
    const chars = io.*.InputQueueCharacters;
    for (0..@intCast(chars.Size)) |i| {
        const ch = chars.Data[i];
        if (ch == '-') {
            t.negative = !t.negative;
            continue;
        }
        const point = ch == '.' and std.mem.findScalar(u8, t.digits[0..t.len], '.') == null;
        const digit = ch >= '0' and ch <= '9';
        if ((!digit and !point) or t.len == t.digits.len) continue;
        t.digits[t.len] = @intCast(ch);
        t.len += 1;
    }
}

fn firstFree(k: *const KeyTransform, from: Axis) Axis {
    const free = k.freeAxes();
    for (0..3) |i| {
        const a = (@as(usize, @backingInt(from)) + i) % 3;
        if (free[a]) return Axis.all[a];
    }
    return from;
}

/// True once a number is typed for an axis the transform is free on.
pub fn isTyped(k: *const KeyTransform) bool {
    const free = k.freeAxes();
    for (k.typed, free) |t, is_free| {
        if (is_free and t.value() != null) return true;
    }
    return false;
}

fn basis(k: *const KeyTransform) Quat {
    return if (k.local) k.primary_rot else .identity;
}

fn freeAxes(k: *const KeyTransform) [3]bool {
    return switch (k.constraint) {
        .free => .{ true, true, !k.flat },
        .along => |a| .{ a == .x, a == .y, a == .z },
        .without => |a| .{ a != .x, a != .y, a != .z and !k.flat },
    };
}

fn measure(k: *KeyTransform, o: struct { ed: *Editor, lens: Lens, mouse: ImVec2, skip: []const ecs.Entity }) Amount {
    const op = k.op orelse return k.amount;
    const b = k.basis();
    const free = k.freeAxes();
    const typed: ?f32 = if (k.isTyped()) k.typed[@backingInt(k.entry)].value() orelse 0 else null;
    const snaps = typed == null and o.ed.snapping();
    const centre = o.lens.screen(k.pivot) orelse k.start_mouse;
    const arm = ImVec2{ .x = o.mouse.x - centre.x, .y = o.mouse.y - centre.y };
    switch (op) {
        .translate => {
            var keeps_height = true;
            inline for (Axis.all, 0..) |a, i| {
                if (free[i] and @abs(b.rotate(a.unit()).y) > 0.5) keeps_height = false;
            }
            const height_typed = typed != null and free[1] and k.typed[1].value() != null;
            k.lands = !k.flat and o.ed.view3d.surface_snap and (keeps_height or k.constraint == .free) and !height_typed;
            if (typed != null) {
                var by = Vec3.zero;
                inline for (Axis.all, 0..) |a, i| {
                    if (free[i]) by = by.add(b.rotate(a.unit()).scale(k.typed[i].value() orelse 0));
                }
                return .{ .translate = by };
            }
            const n = o.lens.depth();
            const from = o.lens.onPlane(k.start_mouse, k.pivot, n) orelse k.pivot;
            const to = o.lens.onPlane(o.mouse, k.pivot, n) orelse from;
            var by = to.sub(from);
            switch (k.constraint) {
                .free => if (k.lands) {
                    if (comptime profile.has3d) {
                        const doc = &o.ed.doc;
                        const f0 = scene3.Surface.along(.{ .doc = doc, .items = o.ed.items.items, .ray = o.lens.ray(k.start_mouse), .skip = o.skip });
                        const f1 = scene3.Surface.along(.{ .doc = doc, .items = o.ed.items.items, .ray = o.lens.ray(o.mouse), .skip = o.skip });
                        if (f0 != null and f1 != null) by = f1.?.pos.sub(f0.?.pos);
                    }
                },
                .along => |a| {
                    const dir = b.rotate(a.unit());
                    const s0 = o.lens.alongLine(k.start_mouse, k.pivot, dir);
                    const s1 = o.lens.alongLine(o.mouse, k.pivot, dir);
                    by = dir.scale(if (s0 != null and s1 != null) s1.? - s0.? else by.dot(dir));
                },
                .without => |a| {
                    const dir = b.rotate(a.unit());
                    const p0 = o.lens.onPlane(k.start_mouse, k.pivot, dir);
                    const p1 = o.lens.onPlane(o.mouse, k.pivot, dir);
                    by = if (p0 != null and p1 != null) p1.?.sub(p0.?) else by.sub(dir.scale(by.dot(dir)));
                },
            }
            const step = o.ed.snapStep();
            if (!snaps or step <= 0) return .{ .translate = by };
            var stepped = Vec3.zero;
            inline for (Axis.all) |a| {
                const dir = b.rotate(a.unit());
                stepped = stepped.add(dir.scale(@round(by.dot(dir) / step) * step));
            }
            return .{ .translate = stepped };
        },
        .rotate => {
            const view_axis = o.lens.depth();
            const axis = if (k.constraint == .along and !k.flat) b.rotate(k.constraint.along.unit()) else view_axis;
            if (typed) |v| return .{ .rotate = .{ .axis = axis, .angle = std.math.degreesToRadians(v) } };
            const now = std.math.atan2(arm.y, arm.x);
            if (k.pointer_angle) |last| k.turned += m.angleDifference(last, now);
            k.pointer_angle = now;
            const step = std.math.degreesToRadians(if (k.flat) handles2d.snap_rotate_deg else View3d.snap_rotate_deg);
            const turned = if (snaps) @round(k.turned / step) * step else k.turned;
            return .{ .rotate = .{ .axis = axis, .angle = if (axis.dot(view_axis) < 0) -turned else turned } };
        },
        .scale => {
            var factors = Vec3.one;
            if (typed != null and k.per_axis) {
                inline for (.{ "x", "y", "z" }, 0..) |field, i| {
                    if (free[i]) @field(factors, field) = k.typed[i].value() orelse 1;
                }
                return .{ .scale = factors };
            }
            var f: f32 = 1;
            if (typed) |v| {
                f = v;
            } else {
                const first = ImVec2{ .x = k.start_mouse.x - centre.x, .y = k.start_mouse.y - centre.y };
                f = std.math.hypot(arm.x, arm.y) / @max(std.math.hypot(first.x, first.y), min_scale_arm_pt);
                if (arm.x * first.x + arm.y * first.y < 0) f = -f;
                const step = if (k.flat) handles2d.snap_scale_step else View3d.snap_scale;
                if (snaps) f = @round(f / step) * step;
            }
            return .{ .scale = .{ .x = if (free[0]) f else 1, .y = if (free[1]) f else 1, .z = if (free[2]) f else 1 } };
        },
    }
}

fn scaled(k: *const KeyTransform, factors: Vec3, v: Vec3) Vec3 {
    const b = k.basis();
    return b.rotate(b.conjugate().rotate(v).mul(factors));
}

fn apply(k: *KeyTransform, ed: *Editor, moved: []const ecs.Entity) doc_mod.Error!void {
    const name = k.label();
    for (k.items.items) |it| {
        var world = it.world;
        var grown = Vec3.one;
        var turn: f32 = 0;
        switch (k.amount) {
            .translate => |by| {
                world.pos = it.world.pos.add(by);
                if (k.lands) {
                    if (comptime profile.has3d) {
                        if (ed.doc.entity(it.sid)) |e| world.pos.y = @max(world.pos.y, (tr.computeWorld3D(ed.doc.world(), e) orelse world).pos.y);
                        world = ed.view3d.onSurface(.{ .ed = ed, .g = world, .skip = moved });
                    }
                }
            },
            .rotate => |r| {
                const q = Quat.axisAngle(r.axis, r.angle);
                world.pos = k.pivot.add(q.rotate(it.world.pos.sub(k.pivot)));
                world.rot = q.mul(it.world.rot).normalized();
                turn = r.angle;
            },
            .scale => |f| {
                world.pos = k.pivot.add(k.scaled(f, it.world.pos.sub(k.pivot)));
                inline for (Axis.all, .{ "x", "y", "z" }) |a, field| {
                    const was = it.world.rot.rotate(a.unit());
                    const now = k.scaled(f, was);
                    @field(grown, field) = std.math.copysign(now.length(), now.dot(was));
                }
            },
        }
        switch (it.local) {
            .flat => |l| {
                var t = l.t;
                t.pos = (tr.GlobalTransform2D{ .pos = .{ .x = world.pos.x, .y = world.pos.y } }).relativeTo(l.parent).pos;
                t.rot = l.t.rot + turn;
                t.scale = l.t.scale.mul(.{ .x = grown.x, .y = grown.y });
                try ed.doc.setTransform2D(.{ .sid = it.sid, .t = t, .merge = true, .extend = true, .label = name });
            },
            .solid => |l| {
                const rel = world.relativeTo(l.parent);
                var t = l.t;
                t.pos = rel.pos;
                if (k.amount == .rotate or (k.lands and ed.view3d.surface_align)) t.rot = rel.rot;
                t.scale = l.t.scale.mul(grown);
                try ed.doc.setTransform3D(.{ .sid = it.sid, .t = t, .merge = true, .extend = true, .label = name });
            },
        }
    }
}

pub fn label(k: *const KeyTransform) []const u8 {
    return switch (k.op orelse .translate) {
        .translate => "Move",
        .rotate => "Rotate",
        .scale => "Scale",
    };
}

/// One frame of the transform in the Scene view that `lens` shows: the pointer or the typed number
/// sets the amount, every entity moves to it, a left click commits and a right click cancels. Draws
/// the line of the axis it is kept to.
pub fn pointer(k: *KeyTransform, o: struct { ed: *Editor, lens: Lens, dl: *c.ImDrawList }) void {
    if (!k.on()) return;
    const mouse = ig.io().*.MousePos;
    if (c.igIsMouseClicked(c.ImGuiMouseButton_Right)) return k.cancel(o.ed);
    var moved: std.ArrayList(ecs.Entity) = .empty;
    defer moved.deinit(o.ed.gpa);
    for (k.items.items) |it| moved.append(o.ed.gpa, o.ed.doc.entity(it.sid) orelse continue) catch |err| return o.ed.report("transform", err);
    k.amount = k.measure(.{ .ed = o.ed, .lens = o.lens, .mouse = mouse, .skip = moved.items });
    k.apply(o.ed, moved.items) catch |err| {
        o.ed.console.err("{s}: {s}", .{ k.label(), @errorName(err) });
        return k.cancel(o.ed);
    };
    if (c.igIsMouseClicked(c.ImGuiMouseButton_Left)) return k.commit(o.ed);
    const axis = switch (k.constraint) {
        .along => |a| a,
        .free, .without => return,
    };
    const dir = k.basis().rotate(axis.unit()).scale(axis_reach);
    const line = o.lens.segment(k.pivot.sub(dir), k.pivot.add(dir)) orelse return;
    c.ImDrawList_AddLineEx(o.dl, line[0], line[1], axis.color(), 1.5);
}

/// What the Scene view writes while the transform runs: its name, the axes it is kept to and the
/// amount, with the typed number after `=`. After Tab each free axis has its number there, and
/// the one being typed is in brackets. Empty while no transform runs.
pub fn note(k: *const KeyTransform, buf: []u8) []const u8 {
    if (!k.on()) return "";
    const free = k.freeAxes();
    var axes_buf: [3]u8 = undefined;
    var axes: std.ArrayList(u8) = .initBuffer(&axes_buf);
    for (Axis.all, free) |a, is_free| {
        if (is_free and k.constraint != .free) axes.appendAssumeCapacity(a.name());
    }
    const space: []const u8 = if (k.constraint == .free) "" else if (k.local) " local " else " ";
    var typed_buf: [120]u8 = undefined;
    var typed: std.ArrayList(u8) = .initBuffer(&typed_buf);
    if (k.isTyped() or k.per_axis) {
        typed.appendSliceAssumeCapacity(" =");
        for (Axis.all, free, k.typed) |a, is_free, t| {
            const shown = if (k.per_axis) is_free else a == k.entry;
            if (!shown) continue;
            const sign: []const u8 = if (t.negative) "-" else "";
            const digits: []const u8 = if (t.value() == null) "_" else t.digits[0..t.len];
            if (!k.per_axis) {
                typed.printAssumeCapacity(" {s}{s}", .{ sign, digits });
            } else if (a == k.entry) {
                typed.printAssumeCapacity(" [{c} {s}{s}]", .{ a.name(), sign, digits });
            } else typed.printAssumeCapacity(" {c} {s}{s}", .{ a.name(), sign, digits });
        }
    }
    var amount_buf: [80]u8 = undefined;
    const amount: []const u8 = switch (k.amount) {
        .translate => |by| if (k.flat) std.mem.print(&amount_buf, "{d:.2} {d:.2}", .{ by.x, by.y }) catch "" else std.mem.print(&amount_buf, "{d:.2} {d:.2} {d:.2}", .{ by.x, by.y, by.z }) catch "",
        .rotate => |r| std.mem.print(&amount_buf, "{d:.1} deg", .{std.math.radiansToDegrees(r.angle)}) catch "",
        .scale => |f| if (k.flat) std.mem.print(&amount_buf, "{d:.2} {d:.2}", .{ f.x, f.y }) catch "" else std.mem.print(&amount_buf, "{d:.2} {d:.2} {d:.2}", .{ f.x, f.y, f.z }) catch "",
    };
    return std.mem.print(buf, "{s}{s}{s}{s}  {s}   Enter or click applies, Esc or right click cancels", .{ k.label(), space, axes.items, typed.items, amount }) catch buf[0..0];
}
