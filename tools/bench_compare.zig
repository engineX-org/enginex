//! Compare or validate an example's `--bench` reports.
//!
//!   bench-compare a.json b.json [--threshold=10]   table of old, new and % change; exit 1 on a regression
//!   bench-compare --validate a.json                check the schema; exit 1 when it is wrong
//!
//! A regression is a zone average or the frame p95 that grew by more than the threshold percent
//! and by more than 0.01 ms (so noise on tiny zones does not fail a run).
const std = @import("std");
const Value = std.json.Value;

const FILE = opaque {};
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
extern "c" fn fclose(f: *FILE) c_int;
extern "c" fn fread(ptr: [*]u8, size: usize, n: usize, f: *FILE) usize;
extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;

const min_abs_ms = 0.01;

fn out(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const s = std.mem.print(&buf, fmt, args) catch return;
    _ = write(1, s.ptr, s.len);
}

fn readAll(alloc: std.mem.Allocator, path: [:0]const u8) ![]u8 {
    const f = fopen(path.ptr, "rb") orelse return error.FileNotFound;
    defer _ = fclose(f);
    var list: std.ArrayList(u8) = .empty;
    var chunk: [16384]u8 = undefined;
    while (true) {
        const n = fread(&chunk, 1, chunk.len, f);
        if (n == 0) break;
        try list.appendSlice(alloc, chunk[0..n]);
    }
    return list.items;
}

fn num(v: Value) ?f64 {
    const x: f64 = switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch return null,
        else => return null,
    };
    return if (std.math.isFinite(x)) x else null;
}

fn field(obj: std.json.ObjectMap, key: []const u8) ?Value {
    return obj.get(key);
}

fn fail(comptime fmt: []const u8, args: anytype) error{Invalid} {
    out("invalid: " ++ fmt ++ "\n", args);
    return error.Invalid;
}

fn needNumbers(where: []const u8, v: ?Value, keys: []const []const u8) !void {
    const val = v orelse return fail("{s} is missing", .{where});
    if (val != .object) return fail("{s} is not an object", .{where});
    for (keys) |k| {
        const x = field(val.object, k) orelse return fail("{s}.{s} is missing", .{ where, k });
        if (num(x) == null) return fail("{s}.{s} is not a finite number", .{ where, k });
    }
}

fn validate(root: Value) !void {
    if (root != .object) return fail("top level is not an object", .{});
    const o = root.object;
    const ver = field(o, "version") orelse return fail("version is missing", .{});
    if (num(ver) == null) return fail("version is not a number", .{});
    for ([_][]const u8{ "build", "backend" }) |k| {
        const s = field(o, k) orelse return fail("{s} is missing", .{k});
        if (s != .string) return fail("{s} is not a string", .{k});
    }
    const res = field(o, "resolution") orelse return fail("resolution is missing", .{});
    if (res != .array or res.array.items.len != 2 or num(res.array.items[0]) == null or num(res.array.items[1]) == null) return fail("resolution must be [w, h]", .{});
    const fr = field(o, "frames") orelse return fail("frames is missing", .{});
    if (num(fr) == null) return fail("frames is not a number", .{});
    const tr = field(o, "truncated") orelse return fail("truncated is missing", .{});
    if (tr != .bool) return fail("truncated is not a bool", .{});
    try needNumbers("frame_ms", field(o, "frame_ms"), &.{ "avg", "p50", "p95", "max" });
    const gpu = field(o, "gpu_ms") orelse return fail("gpu_ms is missing (use null)", .{});
    if (gpu != .null) try needNumbers("gpu_ms", gpu, &.{ "avg", "p50", "p95", "max" });
    const zones = field(o, "zones") orelse return fail("zones is missing", .{});
    if (zones != .object) return fail("zones is not an object", .{});
    var zi = zones.object.iterator();
    while (zi.next()) |e| {
        var nb: [128]u8 = undefined;
        const where = std.mem.print(&nb, "zones.{s}", .{e.key_ptr.*}) catch "zones.?";
        try needNumbers(where, e.value_ptr.*, &.{ "avg_ms", "p50_ms", "p95_ms", "max_ms", "calls_per_frame" });
    }
    const counters = field(o, "counters") orelse return fail("counters is missing", .{});
    if (counters != .object) return fail("counters is not an object", .{});
    var ci = counters.object.iterator();
    while (ci.next()) |e| {
        var nb: [128]u8 = undefined;
        const where = std.mem.print(&nb, "counters.{s}", .{e.key_ptr.*}) catch "counters.?";
        try needNumbers(where, e.value_ptr.*, &.{ "avg", "max" });
    }
}

fn load(arena: std.mem.Allocator, path: []const u8) !Value {
    const z = try arena.dupeSentinel(u8, path, 0);
    const data = readAll(arena, z) catch |err| {
        out("cannot read {s}: {s}\n", .{ path, @errorName(err) });
        return err;
    };
    const parsed = std.json.parseFromSliceLeaky(Value, arena, data, .{}) catch |err| {
        out("{s}: not valid JSON ({s})\n", .{ path, @errorName(err) });
        return err;
    };
    return parsed;
}

fn pct(old: f64, new: f64) f64 {
    if (old == 0) return if (new == 0) 0 else std.math.inf(f64);
    return (new - old) / old * 100.0;
}

fn row(args: struct { name: []const u8, old: ?f64, new: ?f64, threshold: f64, check: bool, unit: []const u8 }) bool {
    if (args.old == null or args.new == null) {
        const only = if (args.old == null) "new only" else "old only";
        out("{s:<28} {s:>12} {s:>12}   {s}\n", .{ args.name, "-", "-", only });
        return false;
    }
    const o = args.old.?;
    const n = args.new.?;
    const p = pct(o, n);
    const bad = args.check and p > args.threshold and (n - o) > min_abs_ms;
    var pb: [24]u8 = undefined;
    const ps = if (std.math.isFinite(p)) std.mem.print(&pb, "{s}{d:.1}%", .{ if (p >= 0) "+" else "", p }) catch "?" else "new";
    out("{s:<28} {d:>12.4} {d:>12.4} {s:>9} {s}{s}\n", .{ args.name, o, n, ps, args.unit, if (bad) "  REGRESSION" else "" });
    return bad;
}

fn zoneAvg(root: Value, name: []const u8) ?f64 {
    const z = root.object.get("zones").?.object.get(name) orelse return null;
    return num(z.object.get("avg_ms").?);
}

fn counterAvg(root: Value, name: []const u8) ?f64 {
    const c = root.object.get("counters").?.object.get(name) orelse return null;
    return num(c.object.get("avg").?);
}

fn compare(a: Value, b: Value, threshold: f64) bool {
    var bad = false;
    out("{s:<28} {s:>12} {s:>12} {s:>9}\n", .{ "", "old", "new", "change" });
    const fa = num(a.object.get("frame_ms").?.object.get("p95").?);
    const fb = num(b.object.get("frame_ms").?.object.get("p95").?);
    bad = row(.{ .name = "frame p95", .old = fa, .new = fb, .threshold = threshold, .check = true, .unit = "ms" }) or bad;
    const fa2 = num(a.object.get("frame_ms").?.object.get("avg").?);
    const fb2 = num(b.object.get("frame_ms").?.object.get("avg").?);
    _ = row(.{ .name = "frame avg", .old = fa2, .new = fb2, .threshold = threshold, .check = false, .unit = "ms" });
    const ga = a.object.get("gpu_ms").?;
    const gb = b.object.get("gpu_ms").?;
    if (ga == .object and gb == .object) _ = row(.{ .name = "gpu avg", .old = num(ga.object.get("avg").?), .new = num(gb.object.get("avg").?), .threshold = threshold, .check = false, .unit = "ms" });
    out("zones (avg ms per frame it ran)\n", .{});
    var seen = std.StringHashMap(void).init(std.heap.c_allocator);
    for ([_]Value{ a, b }) |side| {
        var it = side.object.get("zones").?.object.iterator();
        while (it.next()) |e| {
            const name = e.key_ptr.*;
            if ((seen.getOrPut(name) catch continue).found_existing) continue;
            bad = row(.{ .name = name, .old = zoneAvg(a, name), .new = zoneAvg(b, name), .threshold = threshold, .check = true, .unit = "ms" }) or bad;
        }
    }
    out("counters (avg per frame)\n", .{});
    for ([_][]const u8{ "gpu.draws", "gpu.passes", "gfx.vertices", "mem.allocs", "mem.bytes", "mem.live_kb", "enemies", "particles", "lights" }) |name| {
        const ca = counterAvg(a, name);
        const cb = counterAvg(b, name);
        if (ca == null and cb == null) continue;
        _ = row(.{ .name = name, .old = ca, .new = cb, .threshold = threshold, .check = false, .unit = "" });
    }
    if (bad) out("regression above {d:.1}% found\n", .{threshold}) else out("no regression above {d:.1}%\n", .{threshold});
    return bad;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var files: [2][]const u8 = undefined;
    var nfiles: usize = 0;
    var do_validate = false;
    var threshold: f64 = 10.0;
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--validate")) {
            do_validate = true;
        } else if (std.mem.startsWith(u8, a, "--threshold=")) {
            threshold = std.fmt.parseFloat(f64, a["--threshold=".len..]) catch {
                out("bad threshold {s}\n", .{a});
                std.process.exit(2);
            };
        } else if (nfiles < 2 and !std.mem.startsWith(u8, a, "--")) {
            files[nfiles] = a;
            nfiles += 1;
        } else {
            out("unexpected argument {s}\n", .{a});
            std.process.exit(2);
        }
    }
    if (do_validate) {
        if (nfiles != 1) {
            out("usage: bench-compare --validate a.json\n", .{});
            std.process.exit(2);
        }
        const v = load(arena, files[0]) catch std.process.exit(1);
        validate(v) catch std.process.exit(1);
        out("{s}: ok\n", .{files[0]});
        return;
    }
    if (nfiles != 2) {
        out("usage: bench-compare a.json b.json [--threshold=10]\n       bench-compare --validate a.json\n", .{});
        std.process.exit(2);
    }
    const a = load(arena, files[0]) catch std.process.exit(1);
    const b = load(arena, files[1]) catch std.process.exit(1);
    validate(a) catch std.process.exit(1);
    validate(b) catch std.process.exit(1);
    if (compare(a, b, threshold)) std.process.exit(1);
}
