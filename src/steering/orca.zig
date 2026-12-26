//! Optimal reciprocal collision avoidance for discs in the plane, after van den Berg, Guy, Snape,
//! Lin and Manocha (RVO2). Each agent solves a small linear program over half-planes, one per
//! neighbour, and picks the velocity closest to its preferred one that no neighbour's velocity
//! obstacle forbids.
//!
//! Only add, subtract, multiply, divide, square root and comparisons are used, so the result is the
//! same on every machine. Neighbours are taken in the order given, so the caller fixes the order.
const m = @import("../math.zig");
const std = @import("std");

const Vec2 = m.Vec2;

pub const max_neighbors = 32;

const eps: f32 = 1e-5;

pub const Line = struct { point: Vec2, direction: Vec2 };

pub const Neighbor = struct {
    /// Position relative to the agent.
    rel_pos: Vec2,
    velocity: Vec2,
    radius: f32,
    /// The part of the avoidance the agent takes, 0 to 1. The neighbour takes the rest.
    share: f32,
};

fn det(a: Vec2, b: Vec2) f32 {
    return a.x * b.y - a.y * b.x;
}

const Goal = enum { point, direction };

fn lp1(args: struct { lines: []const Line, line_no: usize, radius: f32, optimum: Vec2, goal: Goal, result: *Vec2 }) bool {
    const l = args.lines[args.line_no];
    const dotp = l.point.dot(l.direction);
    const disc = dotp * dotp + args.radius * args.radius - l.point.lengthSq();
    if (disc < 0) return false;
    const sq = @sqrt(disc);
    var t_left = -dotp - sq;
    var t_right = -dotp + sq;
    for (args.lines[0..args.line_no]) |o| {
        const denom = det(l.direction, o.direction);
        const numer = det(o.direction, l.point.sub(o.point));
        if (@abs(denom) <= eps) {
            if (numer < 0) return false;
            continue;
        }
        const t = numer / denom;
        if (denom >= 0) t_right = @min(t_right, t) else t_left = @max(t_left, t);
        if (t_left > t_right) return false;
    }
    if (args.goal == .direction) {
        args.result.* = if (args.optimum.dot(l.direction) > 0) l.point.add(l.direction.scale(t_right)) else l.point.add(l.direction.scale(t_left));
    } else {
        const t = l.direction.dot(args.optimum.sub(l.point));
        const c = if (t < t_left) t_left else if (t > t_right) t_right else t;
        args.result.* = l.point.add(l.direction.scale(c));
    }
    return true;
}

fn lp2(lines: []const Line, radius: f32, opt: Vec2, goal: Goal, result: *Vec2) usize {
    if (goal == .direction) {
        result.* = opt.scale(radius);
    } else if (opt.lengthSq() > radius * radius) {
        result.* = opt.normalized().scale(radius);
    } else {
        result.* = opt;
    }
    for (lines, 0..) |l, i| {
        if (det(l.direction, l.point.sub(result.*)) > 0) {
            const saved = result.*;
            if (!lp1(.{ .lines = lines, .line_no = i, .radius = radius, .optimum = opt, .goal = goal, .result = result })) {
                result.* = saved;
                return i;
            }
        }
    }
    return lines.len;
}

fn lp3(lines: []const Line, begin: usize, radius: f32, result: *Vec2) void {
    var distance: f32 = 0;
    var proj: [2 * max_neighbors]Line = undefined;
    var i = begin;
    while (i < lines.len) : (i += 1) {
        if (det(lines[i].direction, lines[i].point.sub(result.*)) > distance) {
            var n: usize = 0;
            for (lines[0..i]) |o| {
                const d = det(lines[i].direction, o.direction);
                var l: Line = undefined;
                if (@abs(d) <= eps) {
                    if (lines[i].direction.dot(o.direction) > 0) continue;
                    l.point = lines[i].point.add(o.point).scale(0.5);
                } else {
                    l.point = lines[i].point.add(lines[i].direction.scale(det(o.direction, lines[i].point.sub(o.point)) / d));
                }
                l.direction = o.direction.sub(lines[i].direction).normalized();
                proj[n] = l;
                n += 1;
            }
            const saved = result.*;
            const dir = Vec2{ .x = -lines[i].direction.y, .y = lines[i].direction.x };
            if (lp2(proj[0..n], radius, dir, .direction, result) < n) result.* = saved;
            distance = det(lines[i].direction, lines[i].point.sub(result.*));
        }
    }
}

/// The half-plane of velocities that keep an agent with velocity `vel` and radius `radius` clear of
/// `nb` for `time_horizon` seconds. When the two already overlap it asks to separate within `dt`.
pub fn halfPlane(vel: Vec2, radius: f32, nb: Neighbor, time_horizon: f32, dt: f32) Line {
    const inv_tau = 1.0 / time_horizon;
    const rel_pos = nb.rel_pos;
    const rel_vel = vel.sub(nb.velocity);
    const dist_sq = rel_pos.lengthSq();
    const cr = radius + nb.radius;
    const cr_sq = cr * cr;
    var dir: Vec2 = undefined;
    var u: Vec2 = undefined;
    if (dist_sq > cr_sq) {
        const w = rel_vel.sub(rel_pos.scale(inv_tau));
        const w_sq = w.lengthSq();
        const dot1 = w.dot(rel_pos);
        if (dot1 < 0 and dot1 * dot1 > cr_sq * w_sq) {
            const w_len = @sqrt(w_sq);
            const unit_w = w.scale(1.0 / w_len);
            dir = .{ .x = unit_w.y, .y = -unit_w.x };
            u = unit_w.scale(cr * inv_tau - w_len);
        } else {
            const leg = @sqrt(dist_sq - cr_sq);
            if (det(rel_pos, w) > 0) {
                dir = (Vec2{ .x = rel_pos.x * leg - rel_pos.y * cr, .y = rel_pos.x * cr + rel_pos.y * leg }).scale(1.0 / dist_sq);
            } else {
                dir = (Vec2{ .x = rel_pos.x * leg + rel_pos.y * cr, .y = -rel_pos.x * cr + rel_pos.y * leg }).scale(-1.0 / dist_sq);
            }
            u = dir.scale(rel_vel.dot(dir)).sub(rel_vel);
        }
    } else {
        const inv_dt = 1.0 / dt;
        const w = rel_vel.sub(rel_pos.scale(inv_dt));
        const w_len = w.length();
        const unit_w = if (w_len > 1e-9) w.scale(1.0 / w_len) else rel_pos.neg().normalized();
        dir = .{ .x = unit_w.y, .y = -unit_w.x };
        u = unit_w.scale(cr * inv_dt - w_len);
    }
    return .{ .point = vel.add(u.scale(nb.share)), .direction = dir };
}

/// The velocity of length at most `max_speed` closest to `preferred` that every neighbour allows.
/// When the half-planes leave no such velocity it picks the one that violates them least.
pub fn solve(o: struct { vel: Vec2, radius: f32, preferred: Vec2, max_speed: f32, neighbors: []const Neighbor, time_horizon: f32, dt: f32 }) Vec2 {
    var lines: [max_neighbors]Line = undefined;
    const n = @min(o.neighbors.len, max_neighbors);
    for (o.neighbors[0..n], 0..) |nb, i| lines[i] = halfPlane(o.vel, o.radius, nb, o.time_horizon, o.dt);
    var out: Vec2 = undefined;
    const fail = lp2(lines[0..n], o.max_speed, o.preferred, .point, &out);
    if (fail < n) lp3(lines[0..n], fail, o.max_speed, &out);
    return out;
}
