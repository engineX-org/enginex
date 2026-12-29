const e = @import("enginex");
const std = @import("std");
const log = e.log;

const ecs = e.ecs;
const gfx = e.gfx;

pub fn shotNames(comptime n: usize, comptime fmt: []const u8, comptime lead: anytype) [n][:0]const u8 {
    @setEvalBranchQuota(10_000_000);
    var out: [n][:0]const u8 = undefined;
    for (&out, 0..) |*o, i| o.* = std.fmt.comptimePrint(fmt, lead ++ .{i});
    return out;
}

pub fn shotGrid(comptime n: usize, comptime fmt: []const u8, comptime leads: anytype) [leads.len][n][:0]const u8 {
    @setEvalBranchQuota(10_000_000);
    var out: [leads.len][n][:0]const u8 = undefined;
    inline for (leads, 0..) |lead, k| out[k] = shotNames(n, fmt, lead);
    return out;
}

pub fn shotRows(comptime rows: usize, comptime n: usize, comptime fmt: []const u8) [rows][n][:0]const u8 {
    @setEvalBranchQuota(10_000_000);
    var out: [rows][n][:0]const u8 = undefined;
    inline for (0..rows) |k| out[k] = shotNames(n, fmt, .{k});
    return out;
}

pub fn shotTags(E: type, comptime n: usize, comptime fmt: []const u8) [@typeInfo(E).@"enum".field_names.len][n][:0]const u8 {
    @setEvalBranchQuota(10_000_000);
    const names = @typeInfo(E).@"enum".field_names;
    var out: [names.len][n][:0]const u8 = undefined;
    inline for (names, 0..) |name, k| out[k] = shotNames(n, fmt, .{name});
    return out;
}

pub fn byName(world: *ecs.World, name: []const u8) ?ecs.Entity {
    var it = world.query(.{e.scene.Name}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(e.scene.Name)) |ent, n| if (std.mem.eql(u8, n.str, name)) return ent;
    }
    return null;
}

pub fn setPass(o: struct { gfx: *gfx.Gfx, name: []const u8, on: bool }) void {
    const gx = o.gfx;
    const h = gx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, o.name)) _ = h.setEnabled(.{ .pass = i, .on = o.on });
    }
}

pub fn setAntialiasing(o: struct { gfx: *gfx.Gfx, samples: ?u8, fxaa: ?bool }) void {
    const gx = o.gfx;
    const h = gx.graphHost() orelse return;
    if (o.samples) |n| for (h.parsed.graph.targets, 0..) |t, i| {
        if (std.mem.eql(u8, t.name, "hdr") or std.mem.eql(u8, t.name, "depth")) {
            if (!h.setSamples(i, n)) log.err("checks3d: {d} samples: {s}", .{ n, h.diag.message() });
        }
    };
    if (o.fxaa) |on| setPass(.{ .gfx = gx, .name = "fxaa", .on = on });
}

pub fn setSmaa(o: struct { gfx: *gfx.Gfx, on: bool, preset: f32, threshold: f32 }) void {
    const gx = o.gfx;
    const h = gx.graphHost() orelse return;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (!std.mem.eql(u8, p.name, "smaa")) continue;
        _ = h.setConstant(i, "preset", &.{o.preset});
        _ = h.setConstant(i, "edge_threshold", &.{o.threshold});
        _ = h.setEnabled(.{ .pass = i, .on = o.on });
    }
}

pub fn setFirstPerson(o: struct { world: *ecs.World, on: bool }) void {
    if (byName(o.world, "first person camera")) |ent| o.world.get(e.camera3d.Camera3D, ent).?.enabled = o.on;
}

/// The pixel of `img` that the world point `at` lands on, through the view projection `vp`.
pub fn pixelOf(vp: e.math3d.Mat4, at: e.math3d.Vec3, img: gfx.Rgba) [2]i32 {
    const clip = vp.transform4(at);
    return .{
        @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w))),
        @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h))),
    };
}

/// Mean colour (0..255) of the 9 x 9 pixels around `at`.
pub fn mean(img: gfx.Rgba, at: [2]i32) [3]f32 {
    var sum = [3]f32{ 0, 0, 0 };
    var n: f32 = 0;
    var j: i32 = -4;
    while (j <= 4) : (j += 1) {
        var i: i32 = -4;
        while (i <= 4) : (i += 1) {
            const xx = std.math.clamp(at[0] + i, 0, @as(i32, @intCast(img.w)) - 1);
            const yy = std.math.clamp(at[1] + j, 0, @as(i32, @intCast(img.h)) - 1);
            const o = (@as(usize, @intCast(yy)) * img.w + @as(usize, @intCast(xx))) * 4;
            for (0..3) |c| sum[c] += @floatFromInt(img.px[o + c]);
            n += 1;
        }
    }
    return .{ sum[0] / n, sum[1] / n, sum[2] / n };
}

pub fn luma(c: [3]f32) f32 {
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

pub fn share(c: [3]f32, ch: usize) f32 {
    return c[ch] / @max(c[0] + c[1] + c[2], 1e-3);
}
