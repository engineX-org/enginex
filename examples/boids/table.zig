//! Prints the bench reports (profiler JSON written by `--bench=`) as one table.
//!
//!   boids --table zig-out/bench/boids_10000_w0.json ...
const std = @import("std");
const e = @import("enginex");

fn after(json: []const u8, key: []const u8, field: []const u8) ?f64 {
    var buf: [96]u8 = undefined;
    const needle = std.fmt.bufPrint(&buf, "\"{s}\": {{", .{key}) catch return null;
    const at = std.mem.indexOf(u8, json, needle) orelse return null;
    const rest = json[at + needle.len ..];
    var fbuf: [32]u8 = undefined;
    const fneedle = std.fmt.bufPrint(&fbuf, "\"{s}\":", .{field}) catch return null;
    const f = std.mem.indexOf(u8, rest, fneedle) orelse return null;
    const num = rest[f + fneedle.len ..];
    var end: usize = 0;
    while (end < num.len and (std.ascii.isDigit(num[end]) or num[end] == '.' or num[end] == '-')) end += 1;
    return std.fmt.parseFloat(f64, num[0..end]) catch null;
}

fn zone(json: []const u8, name: []const u8) f64 {
    return after(json, name, "avg_ms") orelse 0;
}

fn counter(json: []const u8, name: []const u8, field: []const u8) f64 {
    return after(json, name, field) orelse 0;
}

pub fn print(files: []const [:0]const u8) void {
    std.debug.print("\n{s:>8} {s:>7} {s:>8} {s:>8} {s:>9} {s:>9} {s:>9} {s:>10} {s:>10} {s:>9}\n", .{
        "boids", "threads", "grid", "steer", "integrate", "tick", "render", "frame p95", "cand/boid", "allocs",
    });
    std.debug.print("{s:>8} {s:>7} {s:>8} {s:>8} {s:>9} {s:>9} {s:>9} {s:>10} {s:>10} {s:>9}\n", .{
        "", "", "ms", "ms", "ms", "ms", "ms", "ms", "", "max/frame",
    });
    for (files) |path| {
        if (std.mem.startsWith(u8, path, "--")) continue;
        const json = e.fileio.readFile(path) orelse {
            std.debug.print("{s}: cannot read\n", .{path});
            continue;
        };
        defer e.fileio.alloc.free(json);
        const n = counter(json, "boids", "avg");
        const th = counter(json, "boids.workers", "avg");
        const p95 = after(json, "frame_ms", "p95") orelse 0;
        std.debug.print("{d:>8.0} {d:>7.0} {d:>8.3} {d:>8.3} {d:>9.3} {d:>9.3} {d:>9.3} {d:>10.3} {d:>10.1} {d:>9.0}\n", .{
            n,
            th,
            zone(json, "sys.grid"),
            zone(json, "sys.steer"),
            zone(json, "sys.integrate"),
            zone(json, "tick"),
            zone(json, "render.record"),
            p95,
            counter(json, "boids.candidates_per_boid", "avg"),
            counter(json, "mem.allocs", "max"),
        });
    }
}
