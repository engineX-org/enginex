//! Bone maps of models (`human.glb` has `human.bonemap`) and the rigs that retargeting reads. `mappingOf` is the API
//! for an editor: the joints, the map in use, the guess and the issues; `save` writes the file.
const fileio = @import("../fileio.zig");
const hum = @import("../anim/humanoid.zig");
const log = @import("../log.zig");
const model_mod = @import("model.zig");
const pose_mod = @import("../anim/pose.zig");
const rt = @import("../anim/retarget.zig");
const std = @import("std");

pub const Model = model_mod.Model;
pub const File = hum.File;
pub const Role = hum.Role;

pub fn pathOf(buf: []u8, asset_path: []const u8) []const u8 {
    const stem = if (std.mem.findScalarLast(u8, asset_path, '.')) |i| (if (std.mem.findScalar(u8, asset_path[i..], '/') == null) asset_path[0..i] else asset_path) else asset_path;
    return std.mem.print(buf, "{s}.bonemap", .{stem}) catch asset_path;
}

pub const Loaded = struct {
    file: ?File = null,
    broken: bool = false,
    message: [240]u8 = undefined,
    message_len: usize = 0,

    pub fn text(l: *const Loaded) []const u8 {
        return l.message[0..l.message_len];
    }
};

/// Reads the bone map beside `asset_path` in `files`. Strings of the result belong to `a`.
pub fn load(a: std.mem.Allocator, files: *const fileio.AssetFiles, asset_path: []const u8) Loaded {
    var out: Loaded = .{};
    var pb: [1024]u8 = undefined;
    const p = pathOf(&pb, asset_path);
    const data = files.read(p) orelse return out;
    defer fileio.alloc.free(data);
    const src = a.allocSentinel(u8, data.len, 0) catch return out;
    @memcpy(src, data);
    var diag: [240]u8 = undefined;
    var n: usize = 0;
    if (hum.parse(a, p, src, &diag, &n)) |f| {
        out.file = f;
    } else |e| {
        out.broken = true;
        const t = if (e == error.InvalidBoneMap) diag[0..n] else "out of memory";
        @memcpy(out.message[0..t.len], t);
        out.message_len = t.len;
    }
    return out;
}

/// Writes `file` as the bone map beside `asset_path` in `files`. False when it cannot write.
pub fn save(files: *const fileio.AssetFiles, asset_path: []const u8, file: File) bool {
    var pb: [1024]u8 = undefined;
    const p = pathOf(&pb, asset_path);
    var buf: [16 * 1024]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    hum.write(&w, file) catch return false;
    var fb: [1024]u8 = undefined;
    const full = files.path(&fb, p);
    return fileio.writeFile(full, w.buffered());
}

/// The rig of a model with a skeleton. `a` owns the result.
pub fn rigOfModel(a: std.mem.Allocator, md: *const Model) !rt.Rig {
    const sk = &md.skeleton.?;
    const skin = md.skin.?;
    const n = skin.joints.len;
    const names = try a.alloc([]const u8, n);
    const base = try a.alloc(rt.Rows, n);
    const rest = try a.alloc(rt.Trs, n);
    const gp: pose_mod.Pose = .{ .groups = @constCast(sk.rest) };
    for (0..n) |j| {
        names[j] = md.nodes[skin.joints[j]].name;
        base[j] = if ((sk.has_base >> @intCast(j)) & 1 != 0) sk.base[j] else pose_mod.identity_rows;
        rest[j] = gp.joint(j);
    }
    return rt.Rig.init(a, names, sk.parent, base, rest);
}

pub const Mapping = struct {
    names: []const []const u8,
    parents: []const i16,
    file: ?File,
    current: hum.Resolved,
    guessed: hum.Resolved,
    broken: bool,
};

pub fn mappingOf(a: std.mem.Allocator, files: *const fileio.AssetFiles, md: *const Model) ?Mapping {
    const sk = &(md.skeleton orelse return null);
    const skin = md.skin.?;
    const names = a.alloc([]const u8, skin.joints.len) catch return null;
    for (names, skin.joints) |*o, nd| o.* = md.nodes[nd].name;
    const loaded = load(a, files, md.path);
    var cur = hum.resolve(names, sk.parent, loaded.file);
    if (cur.n_issues < hum.max_issues) {
        if (rigOfModel(a, md)) |rig| sideIssues(&rig, &cur) else |err| log.warn("retarget: cannot read the rig of {s}: {s}", .{ md.path, @errorName(err) });
    }
    return .{
        .names = names,
        .parents = sk.parent,
        .file = loaded.file,
        .current = cur,
        .guessed = hum.resolve(names, sk.parent, .{ .guess = true }),
        .broken = loaded.broken,
    };
}

pub fn sideIssues(rig: *const rt.Rig, res: *hum.Resolved) void {
    var lo: f32 = std.math.floatMax(f32);
    var hi: f32 = -std.math.floatMax(f32);
    for (0..rig.joints()) |j| {
        const y = rig.restPosition(j)[1];
        lo = @min(lo, y);
        hi = @max(hi, y);
    }
    const eps = 0.02 * @max(hi - lo, 0.01);
    for (Role.all) |r| {
        const s = r.side();
        if (s == .none) continue;
        const j = res.map.joint(r) orelse continue;
        const x = rig.restPosition(j)[0];
        const wrong = (s == .l and x < -eps) or (s == .r and x > eps);
        if (wrong and !res.has(.wrong_side, r)) res.add(.wrong_side, r, rig.names[j]);
    }
}
