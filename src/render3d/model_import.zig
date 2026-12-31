//! The import settings of a model: a ZON file beside it, named after it with `.import` added
//! (`props/ship.glb.import`), that turns, scales and moves the model as it loads. Every mesh, skin, joint, clip and
//! box the model gives is the corrected one, so whatever uses the model sees it as the settings make it.
//!
//!     .{
//!         .up = .z,                          // the file is Z-up: turn it so +Z becomes +Y
//!         .scale = .{ 0.01, 0.01, 0.01 },     // per axis, after `up`; three equal numbers scale it evenly
//!         .rot_deg = .{ 0, 90, 0 },           // pitch, yaw, roll in degrees, after the scale, as `Transform3D` has them
//!         .origin = .bottom_center,          // file, center or bottom_center of the box, after the turn and the scale
//!         .offset = .{ 0, 0, 0 },             // added to the origin's move
//!     }
//!
//! A field left out keeps its default, which changes nothing.
const data_files = @import("../data_files.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");
const writer = @import("../rendergraph/writer.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;

pub const ext = data_files.model_import;

pub const Settings = struct {
    /// The axis that points up in the file: `.z` turns the model by -90 degrees about +x first.
    up: Up = .y,
    /// The scale along x, y and z, after `up`. Each is above 0.
    scale: [3]f32 = .{ 1, 1, 1 },
    /// Pitch, yaw and roll in degrees, after the scale, as `Transform3D.rot_deg`.
    rot_deg: [3]f32 = .{ 0, 0, 0 },
    /// Where the model's origin goes, after the turn and the scale.
    origin: Origin = .file,
    /// Added to the move that `origin` makes.
    offset: [3]f32 = .{ 0, 0, 0 },

    pub const Up = enum { y, z };

    pub const Origin = enum {
        /// The origin of the file.
        file,
        center,
        /// The middle of the bottom of the model's box: the model stands on y = 0.
        bottom_center,
    };

    pub const ParseError = error{ Invalid, OutOfMemory };

    /// Reads the settings from the text of a sidecar. On `error.Invalid`, `why` holds the reason with its line and
    /// column, named after `name`.
    pub fn parse(o: struct { gpa: std.mem.Allocator, name: []const u8, text: [:0]const u8, why: *std.Io.Writer }) ParseError!Settings {
        var arena = std.heap.ArenaAllocator.init(o.gpa);
        defer arena.deinit();
        var zd: std.zon.parse.Diagnostics = undefined;
        const s = std.zon.parse.fromSlice(Settings, .{ .gpa = o.gpa, .arena = arena.allocator(), .source = o.text, .diagnostics = &zd }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ParseZon => {
                o.why.print("{f}", .{zd.fmt(o.name)}) catch return error.Invalid;
                return error.Invalid;
            },
        };
        for (s.scale, "xyz") |v, axis| if (!(v > 0) or !std.math.isFinite(v)) {
            o.why.print("{s}: the scale along {c} is {d}; it must be above 0", .{ o.name, axis, v }) catch return error.Invalid;
            return error.Invalid;
        };
        for ([_][3]f32{ s.rot_deg, s.offset }) |v| for (v) |x| if (!std.math.isFinite(x)) {
            o.why.print("{s}: a rotation or offset is not a finite number", .{o.name}) catch return error.Invalid;
            return error.Invalid;
        };
        return s;
    }

    /// The text of the sidecar, without the fields at their defaults. The caller frees it with `gpa`.
    pub fn text(s: Settings, gpa: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        return writer.toOwned(gpa, s, .{});
    }

    pub fn isNone(s: Settings) bool {
        return std.meta.eql(s, Settings{});
    }

    /// The turn and the scale: `up`, then `scale`, then `rot_deg`.
    pub fn linear(s: Settings) Mat4 {
        const rad = std.math.pi / 180.0;
        const up = if (s.up == .z) Quat.axisAngle(Vec3.right, -std.math.pi / 2.0) else Quat{};
        const rot = Quat.fromEuler(s.rot_deg[0] * rad, s.rot_deg[1] * rad, s.rot_deg[2] * rad);
        return Mat4.fromQuat(rot).mul(Mat4.scaling(.{ .x = s.scale[0], .y = s.scale[1], .z = s.scale[2] })).mul(Mat4.fromQuat(up));
    }

    /// The whole correction, for a model whose box after `linear` is `turned`.
    pub fn matrix(s: Settings, turned: Aabb) Mat4 {
        var move = Vec3.v(s.offset[0], s.offset[1], s.offset[2]);
        if (!turned.isEmpty()) switch (s.origin) {
            .file => {},
            .center => move = move.sub(turned.center()),
            .bottom_center => {
                const ctr = turned.center();
                move = move.sub(Vec3.v(ctr.x, turned.min.y, ctr.z));
            },
        };
        return Mat4.translation(move).mul(s.linear());
    }
};

/// The path of the sidecar of the model `model_path`, written into `buf`; null when `buf` is too small.
pub fn pathOf(buf: []u8, model_path: []const u8) ?[]const u8 {
    return std.mem.print(buf, "{s}{s}", .{ model_path, ext }) catch null;
}

/// The model a sidecar path belongs to, or null for a path that is not a sidecar.
pub fn modelOf(sidecar_path: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, sidecar_path, ext) or sidecar_path.len == ext.len) return null;
    return sidecar_path[0 .. sidecar_path.len - ext.len];
}
