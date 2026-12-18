//! Small asset helpers shared by the game modules.
const std = @import("std");
const e = @import("enginex");
const v2 = e.math.v2;
const Vec2 = e.math.Vec2;

/// anchors.json: {"name_0": [x, y], ...}. Returns null when the file is missing.
pub fn loadJsonMap(rel: []const u8) ?std.json.ObjectMap {
    const data = e.fileio.readAsset(rel) orelse return null;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, e.fileio.alloc, data, .{}) catch return null;
    return switch (parsed) {
        .object => |o| o,
        else => null,
    };
}

pub fn anchor(map: ?std.json.ObjectMap, key: []const u8) ?Vec2 {
    const mp = map orelse return null;
    const val = mp.get(key) orelse return null;
    const arr = switch (val) {
        .array => |a| a,
        else => return null,
    };
    if (arr.items.len < 2) return null;
    return v2(num(arr.items[0]), num(arr.items[1]));
}

fn num(v: std.json.Value) f32 {
    return switch (v) {
        .float => |f| @floatCast(f),
        .integer => |i| @floatFromInt(i),
        else => 0,
    };
}
