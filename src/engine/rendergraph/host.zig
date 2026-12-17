//! Owns the loaded graph and its plan: loads it from disk or from the copy embedded in the
//! binary, recompiles it when the outputs change, and reloads it when the file changes. A file
//! that does not parse or validate is rejected and the previous graph keeps running.
const std = @import("std");
const m = @import("../math.zig");
const schema = @import("schema.zig");
const plan_mod = @import("plan.zig");
const fx = @import("effects.zig");

pub const Plan = plan_mod.Plan;

pub const Source = struct {
    /// Shown in error messages, normally the file name.
    name: []const u8,
    /// The graph compiled into the binary. Used when `path` is null or unreadable.
    embedded: [:0]const u8 = "",
    /// The file to load and watch. Leave it null in shipping builds.
    path: ?[:0]const u8 = null,
    /// Reads `path`; the result is freed with `gpa`. Replaced in tests.
    read: *const fn (path: [:0]const u8, gpa: std.mem.Allocator) ?[]u8 = readDisk,
    /// Check the file at most this often.
    poll_ms: u64 = 1000,
};

fn readDisk(path: [:0]const u8, gpa: std.mem.Allocator) ?[]u8 {
    const fileio = @import("../fileio.zig");
    const data = fileio.readFile(path) orelse return null;
    defer fileio.alloc.free(data);
    return gpa.dupe(u8, data) catch null;
}

pub const PollResult = enum { unchanged, reloaded, rejected };

pub const Host = struct {
    gpa: std.mem.Allocator,
    reg: *const fx.Registry,
    source: Source,
    parsed: schema.Parsed,
    plan: Plan,
    /// Counts successful loads; the renderer rebuilds its GPU objects when it changes.
    generation: u32 = 1,
    last_hash: u64 = 0,
    last_poll_ms: u64 = 0,
    /// Text of the last rejected reload.
    diag: schema.Diag = .{},

    pub const InitError = error{ InvalidGraph, OutOfMemory };

    /// `diag` receives the reason when loading fails.
    pub fn init(gpa: std.mem.Allocator, reg: *const fx.Registry, source: Source, viewports: []const m.Rect, diag: *schema.Diag) InitError!Host {
        var text: ?[:0]u8 = null;
        defer if (text) |t| gpa.free(t);
        var name = source.name;
        if (source.path) |p| {
            if (source.read(p, gpa)) |raw| {
                defer gpa.free(raw);
                text = try gpa.dupeSentinel(u8, raw, 0);
                name = p;
            }
        }
        const src: [:0]const u8 = text orelse source.embedded;
        if (src.len == 0) {
            diag.print("{s}: no render graph (empty source)\n", .{name});
            return error.InvalidGraph;
        }
        var parsed = try schema.parse(gpa, name, src, diag);
        errdefer parsed.deinit();
        var plan = try plan_mod.compile(gpa, name, &parsed.graph, reg.slice(), viewports, diag, .{});
        errdefer plan.deinit();
        return .{
            .gpa = gpa,
            .reg = reg,
            .source = source,
            .parsed = parsed,
            .plan = plan,
            .last_hash = std.hash.Wyhash.hash(0, src),
        };
    }

    pub fn deinit(h: *Host) void {
        h.plan.deinit();
        h.parsed.deinit();
    }

    /// Builds the plan again for new output viewports. Values set by the game stay.
    pub fn setOutputs(h: *Host, viewports: []const m.Rect) bool {
        var d: schema.Diag = .{};
        var np = plan_mod.compile(h.gpa, h.source.name, &h.parsed.graph, h.reg.slice(), viewports, &d, .{}) catch {
            h.diag = d;
            return false;
        };
        np.inheritUniforms(h.reg.slice(), &h.plan);
        h.plan.deinit();
        h.plan = np;
        h.generation += 1;
        return true;
    }

    /// Call once per frame with a millisecond clock. Looks at the file at most every
    /// `source.poll_ms` and swaps in the new graph when it parses and validates.
    pub fn poll(h: *Host, now_ms: u64) PollResult {
        const path = h.source.path orelse return .unchanged;
        if (now_ms -% h.last_poll_ms < h.source.poll_ms) return .unchanged;
        h.last_poll_ms = now_ms;
        const raw = h.source.read(path, h.gpa) orelse return .unchanged;
        defer h.gpa.free(raw);
        const hash = std.hash.Wyhash.hash(0, raw);
        if (hash == h.last_hash) return .unchanged;
        h.last_hash = hash;
        const text = h.gpa.dupeSentinel(u8, raw, 0) catch return .unchanged;
        defer h.gpa.free(text);
        h.diag.reset();
        var parsed = schema.parse(h.gpa, path, text, &h.diag) catch return .rejected;
        var np = plan_mod.compile(h.gpa, path, &parsed.graph, h.reg.slice(), h.plan.viewports[0..h.plan.outputs], &h.diag, .{}) catch {
            parsed.deinit();
            return .rejected;
        };
        np.inheritUniforms(h.reg.slice(), &h.plan);
        h.plan.deinit();
        h.parsed.deinit();
        h.plan = np;
        h.parsed = parsed;
        h.generation += 1;
        return .reloaded;
    }
};
