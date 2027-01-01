//! Hands the bytes of a glTF file, `.glb` or `.gltf`, to cgltf. A file whose scene lists a node that is also a child
//! of another node, which cgltf refuses, is repaired first: each such scene lists the top ancestors of its nodes.
const c = @import("cgltf");
const fileio = @import("../fileio.zig");
const std = @import("std");

const alloc = fileio.alloc;
const glb_magic = 0x46546C67;
const glb_json = 0x4E4F534A;

pub const Parsed = struct {
    g: *c.cgltf_data,
    /// The bytes cgltf read, which `g` points into: the file, or a repaired copy of it that the caller then owns
    /// (allocated with `fileio.alloc`) in place of the file.
    data: []u8,
    /// How many scenes listed a child node and now list its top ancestor instead. 0 when `data` is the file.
    repaired: u32 = 0,

    /// Parses `data` with `opts`. Leaves `data` to the caller. On failure writes cgltf's result, and what it means,
    /// into `why`.
    pub fn parse(o: struct { data: []u8, opts: *const c.cgltf_options, why: *std.Io.Writer }) error{ Invalid, OutOfMemory }!Parsed {
        const data = o.data;
        var gl: ?*c.cgltf_data = null;
        const first = c.cgltf_parse(o.opts, data.ptr, data.len, &gl);
        if (first == c.cgltf_result_success) return .{ .g = gl.?, .data = data };
        if (first == c.cgltf_result_out_of_memory) return error.OutOfMemory;
        repair: {
            if (first != c.cgltf_result_invalid_gltf) break :repair;
            const is_glb = data.len >= 20 and std.mem.readInt(u32, data[0..4], .little) == glb_magic;
            var json: []const u8 = data;
            var json_end: usize = data.len;
            if (is_glb) {
                const len = std.mem.readInt(u32, data[12..16], .little);
                if (std.mem.readInt(u32, data[16..20], .little) != glb_json or 20 + @as(usize, len) > data.len) break :repair;
                json = data[20..][0..len];
                json_end = 20 + len;
            }
            var arena = std.heap.ArenaAllocator.init(alloc);
            defer arena.deinit();
            const a = arena.allocator();
            var root = std.json.parseFromSliceLeaky(std.json.Value, a, json, .{ .parse_numbers = false }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => break :repair,
            };
            if (root != .object) break :repair;
            const nodes_v = root.object.get("nodes") orelse break :repair;
            if (nodes_v != .array) break :repair;
            const nodes = nodes_v.array.items;
            const parent = try a.alloc(i64, nodes.len);
            @memset(parent, -1);
            for (nodes, 0..) |nd, ni| {
                if (nd != .object) continue;
                const kids = nd.object.get("children") orelse continue;
                if (kids != .array) continue;
                for (kids.array.items) |k| {
                    const ki = indexOf(k) orelse continue;
                    if (ki < nodes.len) parent[ki] = @intCast(ni);
                }
            }
            const scenes = root.object.getPtr("scenes") orelse break :repair;
            if (scenes.* != .array) break :repair;
            var fixed: u32 = 0;
            for (scenes.array.items) |*sc| {
                if (sc.* != .object) continue;
                const list = sc.object.getPtr("nodes") orelse continue;
                if (list.* != .array) continue;
                const child = for (list.array.items) |n| {
                    const ni = indexOf(n) orelse continue;
                    if (ni < nodes.len and parent[ni] >= 0) break true;
                } else false;
                if (!child) continue;
                var tops: std.json.Array = .init(a);
                for (list.array.items) |n| {
                    var top = indexOf(n) orelse continue;
                    if (top >= nodes.len) continue;
                    var steps: usize = 0;
                    while (parent[top] >= 0 and steps < nodes.len) : (steps += 1) top = @intCast(parent[top]);
                    const seen = for (tops.items) |t| {
                        if (indexOf(t) == top) break true;
                    } else false;
                    if (!seen) try tops.append(.{ .integer = @intCast(top) });
                }
                list.* = .{ .array = tops };
                fixed += 1;
            }
            if (fixed == 0) break :repair;
            const text = try std.json.Stringify.valueAlloc(a, root, .{});
            const padded = if (is_glb) std.mem.alignForward(usize, text.len, 4) else text.len;
            const rest = data[json_end..];
            const head: usize = if (is_glb) 20 else 0;
            const out = try alloc.alloc(u8, head + padded + rest.len);
            if (is_glb) {
                @memcpy(out[0..8], data[0..8]);
                std.mem.writeInt(u32, out[8..12], @intCast(out.len), .little);
                std.mem.writeInt(u32, out[12..16], @intCast(padded), .little);
                std.mem.writeInt(u32, out[16..20], glb_json, .little);
            }
            @memcpy(out[head..][0..text.len], text);
            @memset(out[head + text.len ..][0 .. padded - text.len], ' ');
            @memcpy(out[head + padded ..], rest);
            if (c.cgltf_parse(o.opts, out.ptr, out.len, &gl) == c.cgltf_result_success) return .{ .g = gl.?, .data = out, .repaired = fixed };
            alloc.free(out);
        }
        const what = switch (first) {
            c.cgltf_result_data_too_short => "cgltf_result_data_too_short: the file ends before its header or a chunk says it does",
            c.cgltf_result_unknown_format => "cgltf_result_unknown_format: the file is neither glTF JSON nor a .glb",
            c.cgltf_result_invalid_json => "cgltf_result_invalid_json: the JSON does not parse",
            c.cgltf_result_invalid_gltf => "cgltf_result_invalid_gltf: the JSON breaks a glTF rule, such as an index out of range or a missing field",
            c.cgltf_result_legacy_gltf => "cgltf_result_legacy_gltf: the file is glTF 1.0, and only glTF 2.0 is read",
            else => "cgltf_result_invalid_options",
        };
        o.why.writeAll(what) catch return error.Invalid;
        return error.Invalid;
    }
};

fn indexOf(v: std.json.Value) ?usize {
    return switch (v) {
        .integer => |i| if (i >= 0) @intCast(i) else null,
        .number_string => |s| std.fmt.parseInt(usize, s, 10) catch null,
        else => null,
    };
}
