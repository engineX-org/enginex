const debug = @import("../debug.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const state = @import("state.zig");
const std = @import("std");

const ik = if (profile.has3d) @import("../render3d/ik.zig") else struct {};

const Vec3 = m3.Vec3;
const Color = m.Color;

pub const col_target: Color = .rgb(1, 0.3, 0.1);
pub const col_pole: Color = .rgb(0.2, 0.6, 1);
pub const col_chain: Color = .rgb(0.2, 1, 0.9);
pub const col_limit: Color = .rgb(1, 0.9, 0.2);
pub const col_ray: Color = .rgb(1, 0.3, 1);
pub const col_hit: Color = .rgb(0.4, 1, 0.3);

pub const weight0_tint: f32 = 0.35;

pub const target_radius: f32 = 0.06;
pub const pole_half: f32 = 0.04;
pub const joint_size: f32 = 0.05;
pub const cone_length: f32 = 0.35;
pub const limit_length: f32 = 0.12;
pub const normal_length: f32 = 0.25;

pub fn overlay(ed: *state.Editor) void {
    if (comptime !profile.has3d or !debug.compiled) return;
    const sid = ed.doc.selected orelse return;
    const e = ed.doc.entity(sid) orelse return;
    const w = ed.doc.world();
    const rig = w.get(ik.IkRig, e) orelse return;
    debug.scene_view_only = true;
    defer debug.scene_view_only = false;
    const d = debug.of(w);
    for (0..@min(rig.constraints.len, ik.max_constraints)) |i| {
        if (ik.probe(w, e, i, ed.doc.mode != .edit)) |p| draw(d, &p);
    }
}

fn style(c: Color, weight: f32) debug.Style {
    const k: f32 = if (weight > 0) 1 else weight0_tint;
    return .{ .depth_test = false, .color = .rgba(c.r * k, c.g * k, c.b * k, k) };
}

fn cone(o: struct { d: debug.Draw, apex: Vec3, axis: Vec3, half_angle: f32, length: f32, s: debug.Style }) void {
    const center = o.apex.add(o.axis.scale(@cos(o.half_angle) * o.length));
    const r = @sin(o.half_angle) * o.length;
    o.d.circle(center, o.axis, r, o.s);
    const other: Vec3 = if (@abs(o.axis.y) < 0.9) Vec3.up else Vec3.right;
    const u = o.axis.cross(other).normalized();
    const v = o.axis.cross(u);
    for ([4]Vec3{ u, u.neg(), v, v.neg() }) |side| o.d.line(o.apex, center.add(side.scale(r)), o.s);
}

fn draw(d: debug.Draw, p: *const ik.Probe) void {
    const chain = style(col_chain, p.weight);
    const joints = p.joints[0..p.n];
    for (joints) |j| d.cross(j, joint_size, chain);
    if (p.kind != .twist) d.polyline(.{ .pts = joints, .closed = false, .s = chain });
    const tip = joints[joints.len - 1];
    if (p.target) |t| {
        const s = style(col_target, p.weight);
        d.cross(t, target_radius * 2, s);
        d.sphere(t, target_radius, s);
        d.line(tip, t, s);
    }
    if (p.pole) |q| {
        const s = style(col_pole, p.weight);
        d.cross(q, pole_half * 2, s);
        d.box(.{ .min = q.sub(Vec3.v(pole_half, pole_half, pole_half)), .max = q.add(Vec3.v(pole_half, pole_half, pole_half)) }, s);
        d.line(joints[if (p.kind == .two_bone) 1 else 0], q, s);
    }
    const limit = style(col_limit, p.weight);
    switch (p.kind) {
        .look_at => cone(.{ .d = d, .apex = tip, .axis = p.aim, .half_angle = p.max_angle, .length = cone_length, .s = limit }),
        .chain => for (joints[0 .. joints.len - 1], p.limit_axes[0 .. joints.len - 1]) |j, axis| cone(.{ .d = d, .apex = j, .axis = axis, .half_angle = p.limit, .length = limit_length, .s = limit }),
        else => {},
    }
    if (p.ray) |ray| d.line(ray[0], ray[1], style(col_ray, p.weight));
    if (p.hit) |h| {
        const s = style(col_hit, p.weight);
        d.cross(h, joint_size * 2, s);
        d.arrow(h, h.add(p.normal.scale(normal_length)), s);
    }
}
