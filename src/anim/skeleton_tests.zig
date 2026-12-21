const std = @import("std");
const clip_mod = @import("clip.zig");
const pose_mod = @import("pose.zig");
const kernel = @import("kernel.zig");

const testing = std.testing;
const Group = kernel.Group;
const Pose = pose_mod.Pose;

fn restGroups(comptime n: usize) [n]Group {
    return @splat(Group.identity);
}

fn rawCh(joint: u16, path: clip_mod.Path, interp: clip_mod.Interp, times: []const f32, values: []const f32) clip_mod.RawChannel {
    return .{ .joint = joint, .path = path, .interp = interp, .times = times, .values = values };
}

fn expectJoint(want: [4]f64, got: []const f32, tol: f64) !void {
    for (got, 0..) |g, k| try testing.expectApproxEqAbs(want[k], @as(f64, g), tol);
}

test "anim: bake and sample linear, step and cubic channels like the source keys" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rest = restGroups(1);
    const lin_t = [_]f32{ 0, 1, 3 };
    const lin_v = [_]f32{ 0, 0, 0, 2, 4, 6, 2, 4, 6 };
    const step_v = [_]f32{ 1, 1, 1, 2, 2, 2, 3, 3, 3 };
    const cub_t = [_]f32{ 0, 2 };
    const cub_v = [_]f32{ 1, 0, 0, 0, 0, 0, 1, 0, 0, 1, 1, 1, 5, 0, 0, 1, 0, 0 };
    const chans = [_]clip_mod.RawChannel{
        rawCh(0, .translation, .linear, &lin_t, &lin_v),
        rawCh(1, .translation, .step, &lin_t, &step_v),
        rawCh(2, .translation, .cubic, &cub_t, &cub_v),
    };
    const clip = try clip_mod.bake(a, &rest, 4, 3, &chans, .{});
    try testing.expect(clip.report.within_tolerance);
    try testing.expectEqual(@as(usize, 1), clip.meta.len);
    for ([_]f32{ 0, 0.25, 0.5, 1, 1.5, 2, 2.9, 3, 4 }) |t| {
        const j0 = clip.sampleJoint(0, t).?;
        try expectJoint(clip_mod.evalRaw(chans[0], t), &j0.t, 1e-5);
        const j1 = clip.sampleJoint(1, t).?;
        const tt = @min(t, 3);
        try expectJoint(clip_mod.evalRaw(chans[1], tt), &j1.t, 1e-5);
        const j2 = clip.sampleJoint(2, t).?;
        try expectJoint(clip_mod.evalRaw(chans[2], t), &j2.t, 1e-4);
    }
    const hold = clip.sampleJoint(1, 0.99).?;
    try testing.expectEqual(@as(f32, 1), hold.t[0]);
    const after = clip.sampleJoint(1, 1.0).?;
    try testing.expectEqual(@as(f32, 2), after.t[0]);
    const untouched = clip.sampleJoint(3, 1).?;
    try testing.expectEqual([3]f32{ 0, 0, 0 }, untouched.t);
}

test "anim: rotation pairs far apart are marked for slerp and stay within the tolerance" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rest = restGroups(1);
    const half = std.math.pi / 2.0 * 170.0 / 180.0;
    const times = [_]f32{ 0, 1, 2 };
    const vals = [_]f32{ 0, 0, 0, 1, 0, @sin(half), 0, @cos(half), 0, 0, 0, -1 };
    const chans = [_]clip_mod.RawChannel{rawCh(0, .rotation, .linear, &times, &vals)};
    const clip = try clip_mod.bake(a, &rest, 1, 2, &chans, .{});
    try testing.expect(clip.report.slerp_pairs > 0);
    try testing.expect(clip.report.within_tolerance);
    var worst: f64 = 0;
    var k: usize = 0;
    while (k <= 200) : (k += 1) {
        const t: f32 = 2.0 * @as(f32, @floatFromInt(k)) / 200.0;
        const want = clip_mod.evalRaw(chans[0], t);
        const got = clip.sampleJoint(0, t).?.r;
        var d: f64 = 0;
        for (0..4) |c| d += want[c] * got[c];
        const s: f64 = if (d < 0) -1 else 1;
        var e: f64 = 0;
        for (0..4) |c| e += (want[c] - s * got[c]) * (want[c] - s * got[c]);
        worst = @max(worst, @sqrt(e));
    }
    try testing.expect(worst < 2e-6);
}

test "anim: keys off the sample grid raise the rate, and a duration off the grid is reported" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rest = restGroups(1);
    const times = [_]f32{ 0, 0.1, 0.25, 0.375 };
    const vals = [_]f32{ 0, 0, 0, 1, 0, 0, 3, 0, 0, 1, 0, 0 };
    const chans = [_]clip_mod.RawChannel{rawCh(0, .translation, .linear, &times, &vals)};
    const clip = try clip_mod.bake(a, &rest, 1, 0.375, &chans, .{});
    try testing.expectEqual(@as(f32, 120), clip.report.rate);
    try testing.expect(clip.report.within_tolerance);
    try testing.expect(clip.report.max_vec <= 1e-4);
    const odd_t = [_]f32{ 0, 0.37 };
    const odd_v = [_]f32{ 0, 0, 0, 5, 0, 0 };
    const odd = [_]clip_mod.RawChannel{rawCh(0, .translation, .linear, &odd_t, &odd_v)};
    const bad = try clip_mod.bake(a, &rest, 1, 0.37, &odd, .{});
    try testing.expect(!bad.report.within_tolerance);
    try testing.expect(bad.report.max_vec > 1e-4);
}

test "anim: scalar and SIMD sampling and palettes give the same bits" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var rng = std.Random.DefaultPrng.init(11);
    const r = rng.random();
    const nj = 10;
    const rest = restGroups(3);
    var vals: [nj][5 * 4]f32 = undefined;
    var vt: [nj][5 * 3]f32 = undefined;
    const times: [5]f32 = .{ 0, 0.2, 0.4, 0.7, 1.0 };
    var chans: [nj * 2]clip_mod.RawChannel = undefined;
    for (0..nj) |j| {
        for (0..5) |k| {
            var q: [4]f32 = .{ r.floatNorm(f32), r.floatNorm(f32), r.floatNorm(f32), r.floatNorm(f32) };
            const n = @sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
            for (&q) |*x| x.* /= n;
            vals[j][k * 4 ..][0..4].* = q;
            vt[j][k * 3 ..][0..3].* = .{ r.floatNorm(f32), r.floatNorm(f32), r.floatNorm(f32) };
        }
        chans[j * 2] = rawCh(@intCast(j), .rotation, if (j % 3 == 0) .step else .linear, &times, &vals[j]);
        chans[j * 2 + 1] = rawCh(@intCast(j), .translation, .linear, &times, &vt[j]);
    }
    const clip = try clip_mod.bake(a, &rest, nj, 1.0, &chans, .{});
    const parent = [_]i16{ -1, 0, 1, 1, 3, -1, 5, 6, 6, 8 };
    var order: [nj]u16 = undefined;
    for (&order, 0..) |*o, i| o.* = @intCast(i);
    var base: [nj]pose_mod.Rows = @splat(pose_mod.identity_rows);
    base[4] = .{ 1, 0, 0, 0.5, 0, 2, 0, -1, 0, 0, 1, 3 };
    var ibm: [nj]pose_mod.Rows = @splat(pose_mod.identity_rows);
    ibm[2] = .{ 0.5, 0.1, 0, 1, 0, 0.9, 0.2, 0, 0.3, 0, 1, -2 };
    var ibm_groups: [3][12]kernel.Vec4 = undefined;
    for (&ibm_groups, 0..) |*g, gi| for (0..12) |k| {
        var v: kernel.Vec4 = @splat(0);
        for (0..4) |l| kernel.laneSet(&v, l, if (gi * 4 + l < nj) ibm[gi * 4 + l][k] else pose_mod.identity_rows[k]);
        g[k] = v;
    };
    const sk: pose_mod.Skeleton = .{
        .joints = nj,
        .parent = &parent,
        .order = &order,
        .has_base = 1 << 4,
        .base = &base,
        .inverse_bind = &ibm,
        .inverse_bind_groups = &ibm_groups,
        .rest = &rest,
        .root_joint = 0,
    };
    var ar: pose_mod.PoseArena = undefined;
    ar.reset();
    const p1 = ar.pose(&sk);
    const p2 = ar.pose(&sk);
    var pa: [nj]pose_mod.Rows = undefined;
    var pb: [nj]pose_mod.Rows = undefined;
    var k: usize = 0;
    while (k < 300) : (k += 1) {
        const t = 1.1 * @as(f32, @floatFromInt(k)) / 299.0;
        @memcpy(p1.groups, sk.rest);
        @memcpy(p2.groups, sk.rest);
        clip.sample(p1, t);
        clip.sampleScalar(p2, t);
        for (p1.groups, p2.groups) |*x, *y| try testing.expectEqualSlices(f32, &x.toFloats(), &y.toFloats());
        sk.palette(p1, &pa);
        sk.paletteScalar(p2, &pb);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&pa), std.mem.sliceAsBytes(&pb));
        const w = sk.jointWorld(p1, 9);
        const viaworld = pose_mod.mulRows(f32, w, ibm[9]);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&viaworld), std.mem.sliceAsBytes(&pa[9]));
    }
}

test "anim: blending two poses is the short way round and exact at the ends" {
    const rest = restGroups(1);
    var ar: pose_mod.PoseArena = undefined;
    ar.reset();
    const a: Pose = .{ .groups = ar.buf[0..1] };
    const b: Pose = .{ .groups = ar.buf[1..2] };
    const o: Pose = .{ .groups = ar.buf[2..3] };
    const o2: Pose = .{ .groups = ar.buf[3..4] };
    a.groups[0] = rest[0];
    b.groups[0] = rest[0];
    const th: f32 = 160.0 * std.math.pi / 180.0 / 2.0;
    var jb = b.joint(0);
    jb.r = .{ 0, @sin(th), 0, @cos(th) };
    b.setJoint(0, jb);
    jb = b.joint(1);
    jb.r = .{ 0, 0, 0, -1 };
    b.setJoint(1, jb);
    Pose.blend(o, a, b, 0.5);
    Pose.blendScalar(o2, a, b, 0.5);
    try testing.expectEqualSlices(f32, &o.groups[0].toFloats(), &o2.groups[0].toFloats());
    const half = o.joint(0);
    const want_th: f32 = th / 2.0;
    try testing.expectApproxEqAbs(@sin(want_th), half.r[1], 1e-6);
    try testing.expectApproxEqAbs(@cos(want_th), half.r[3], 1e-6);
    const same = o.joint(1);
    try testing.expectApproxEqAbs(@as(f32, 1), @abs(same.r[3]), 1e-6);
    Pose.blend(o, a, b, 0);
    try testing.expectApproxEqAbs(@as(f32, 1), o.joint(0).r[3], 1e-6);
}

test "anim: the clip format is versioned and decoders refuse what they do not know" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rest = restGroups(1);
    const times = [_]f32{ 0, 1, 2 };
    const vals = [_]f32{ 0, 0, 0, 1, 0, 0, 3, 0, 0, 0, 1, 0 };
    const cub = [_]f32{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 2, 0, 0, 2, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0 };
    const chans = [_]clip_mod.RawChannel{
        rawCh(0, .translation, .linear, &times, vals[0..9]),
        rawCh(1, .translation, .cubic, &times, &cub),
        rawCh(2, .rotation, .linear, times[0..2], &.{ 0, 0, 0, 1, 0, 0.99, 0, 0.1 }),
    };
    const clip = try clip_mod.bake(a, &rest, 3, 2, &chans, .{});
    try testing.expect(clip.tangents.len == 0 or clip.report.within_tolerance);
    const bytes = try clip_mod.encode(a, &clip);
    try testing.expectEqualSlices(u8, "EXAN", bytes[0..4]);
    try testing.expectEqual(@as(u8, 1), bytes[4]);
    try testing.expectEqual(@as(u8, 0), bytes[5]);
    try testing.expectEqual(@as(u8, 0), bytes[6]);
    const back = try clip_mod.decode(a, bytes);
    try testing.expectEqual(clip.header.samples, back.header.samples);
    var ar: pose_mod.PoseArena = undefined;
    ar.reset();
    const p1: Pose = .{ .groups = ar.buf[0..1] };
    const p2: Pose = .{ .groups = ar.buf[1..2] };
    for ([_]f32{ 0, 0.3, 1.2, 1.9, 2 }) |t| {
        p1.groups[0] = rest[0];
        p2.groups[0] = rest[0];
        clip.sample(p1, t);
        back.sample(p2, t);
        try testing.expectEqualSlices(f32, &p1.groups[0].toFloats(), &p2.groups[0].toFloats());
    }
    const again = try clip_mod.encode(a, &back);
    try testing.expectEqualSlices(u8, bytes, again);

    const future = try a.dupe(u8, bytes);
    future[4] = 2;
    try testing.expectError(error.UnsupportedVersion, clip_mod.decode(a, future));
    const other_codec = try a.dupe(u8, bytes);
    other_codec[6] = 1;
    try testing.expectError(error.UnsupportedCodec, clip_mod.decode(a, other_codec));
    const junk = try a.dupe(u8, bytes);
    junk[0] = 'X';
    try testing.expectError(error.BadMagic, clip_mod.decode(a, junk));
    try testing.expectError(error.Truncated, clip_mod.decode(a, bytes[0 .. bytes.len - 5]));
}

test "anim: the fast kernel variant stays within 1e-5 of the exact one" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rest = restGroups(1);
    const times = [_]f32{ 0, 0.5, 1 };
    const vals = [_]f32{ 0, 0, 0, 1, 0, 0.3, 0, 0.95, 0, 0.6, 0, 0.8 };
    const tv = [_]f32{ 0, 0, 0, 1, 2, 3, 2, 1, 0 };
    const chans = [_]clip_mod.RawChannel{
        rawCh(0, .rotation, .linear, &times, &vals),
        rawCh(1, .translation, .linear, &times, &tv),
    };
    const clip = try clip_mod.bake(a, &rest, 2, 1, &chans, .{});
    const Fast = kernel.Kern(kernel.Vec4, false);
    const Exact = kernel.Kern(kernel.Vec4, true);
    var out_f: Group = undefined;
    var out_e: Group = undefined;
    for ([_]f32{ 0.1, 0.45, 0.77 }) |u| {
        Fast.sampleGroup(&clip.meta[0], &clip.samples[0], &clip.samples[1], null, null, 0, u, &out_f, 0);
        Exact.sampleGroup(&clip.meta[0], &clip.samples[0], &clip.samples[1], null, null, 0, u, &out_e, 0);
        for (out_f.toFloats(), out_e.toFloats()) |x, y| try testing.expectApproxEqAbs(y, x, 1e-5);
    }
}

test "anim: palette of a chain of translated joints, with a transform between two joints" {
    const nj = 3;
    const rest = restGroups(1);
    var ar: pose_mod.PoseArena = undefined;
    ar.reset();
    const parent = [_]i16{ -1, 0, 1 };
    const order = [_]u16{ 0, 1, 2 };
    var base: [nj]pose_mod.Rows = @splat(pose_mod.identity_rows);
    base[2] = .{ 1, 0, 0, 0, 0, 1, 0, 5, 0, 0, 1, 0 };
    const ibm: [nj]pose_mod.Rows = @splat(pose_mod.identity_rows);
    var ibm_groups: [1][12]kernel.Vec4 = undefined;
    for (0..12) |k| ibm_groups[0][k] = @splat(pose_mod.identity_rows[k]);
    const sk: pose_mod.Skeleton = .{ .joints = nj, .parent = &parent, .order = &order, .has_base = 1 << 2, .base = &base, .inverse_bind = &ibm, .inverse_bind_groups = &ibm_groups, .rest = &rest, .root_joint = 0 };
    const p = ar.pose(&sk);
    for (0..nj) |j| {
        var v = p.joint(j);
        v.t = .{ 1, 0, 0 };
        p.setJoint(j, v);
    }
    var pal: [nj]pose_mod.Rows = undefined;
    sk.palette(p, &pal);
    try testing.expectEqual(@as(f32, 1), pal[0][3]);
    try testing.expectEqual(@as(f32, 2), pal[1][3]);
    try testing.expectEqual(@as(f32, 3), pal[2][3]);
    try testing.expectEqual(@as(f32, 5), pal[2][7]);
}
