//! The humanoid profile: 56 bone roles and a `BoneMap` from roles to the joints of one rig. Left is the +x side of the
//! model. `guess` reads joint names (Mixamo, Rigify `DEF-`, MakeHuman, mannequin, generic), `resolve` puts the entries of a
//! `.bonemap` `File` on top of the guess and reports the entries that are wrong. The guide's Retargeting page has the format.
const std = @import("std");

pub const Role = enum(u8) {
    root,
    hips,
    spine,
    chest,
    upper_chest,
    neck,
    head,
    jaw,
    eye_l,
    eye_r,
    shoulder_l,
    upper_arm_l,
    lower_arm_l,
    hand_l,
    thumb_metacarpal_l,
    thumb_proximal_l,
    thumb_distal_l,
    index_proximal_l,
    index_intermediate_l,
    index_distal_l,
    middle_proximal_l,
    middle_intermediate_l,
    middle_distal_l,
    ring_proximal_l,
    ring_intermediate_l,
    ring_distal_l,
    little_proximal_l,
    little_intermediate_l,
    little_distal_l,
    upper_leg_l,
    lower_leg_l,
    foot_l,
    toes_l,
    shoulder_r,
    upper_arm_r,
    lower_arm_r,
    hand_r,
    thumb_metacarpal_r,
    thumb_proximal_r,
    thumb_distal_r,
    index_proximal_r,
    index_intermediate_r,
    index_distal_r,
    middle_proximal_r,
    middle_intermediate_r,
    middle_distal_r,
    ring_proximal_r,
    ring_intermediate_r,
    ring_distal_r,
    little_proximal_r,
    little_intermediate_r,
    little_distal_r,
    upper_leg_r,
    lower_leg_r,
    foot_r,
    toes_r,

    pub const count = @typeInfo(Role).@"enum".field_names.len;
    pub const all: [count]Role = blk: {
        var a: [count]Role = undefined;
        for (&a, 0..) |*r, i| r.* = @fromBackingInt(@intCast(i));
        break :blk a;
    };

    pub const Side = enum { none, l, r };

    pub fn name(r: Role) []const u8 {
        return @tagName(r);
    }

    pub fn side(r: Role) Side {
        const n = @tagName(r);
        if (std.mem.endsWith(u8, n, "_l")) return .l;
        if (std.mem.endsWith(u8, n, "_r")) return .r;
        return .none;
    }

    pub fn part(r: Role) []const u8 {
        const n = @tagName(r);
        return if (r.side() == .none) n else n[0 .. n.len - 2];
    }

    pub fn mirror(r: Role) Role {
        const s = r.side();
        if (s == .none) return r;
        return of(r.part(), if (s == .l) .r else .l).?;
    }

    pub fn of(part_name: []const u8, s: Side) ?Role {
        for (all) |r| if (r.side() == s and std.mem.eql(u8, r.part(), part_name)) return r;
        return null;
    }

    pub fn parse(text: []const u8) ?Role {
        return std.meta.stringToEnum(Role, text);
    }

    pub fn required(r: Role) bool {
        return switch (r) {
            .hips, .spine, .upper_arm_l, .upper_arm_r, .lower_arm_l, .lower_arm_r, .upper_leg_l, .upper_leg_r, .lower_leg_l, .lower_leg_r => true,
            // zlinter-disable-next-line require_exhaustive_enum_switch - Role has more than 50 tags and only the listed ones are required
            else => false,
        };
    }

    /// The parts whose joints this role's bone points at, nearest first. Retargeting lines the bone up with
    /// the first one that both rigs map.
    pub fn aims(r: Role) []const []const u8 {
        const p = r.part();
        const eql = std.mem.eql;
        if (eql(u8, p, "hips")) return &.{ "spine", "chest", "upper_chest", "neck", "head" };
        if (eql(u8, p, "spine")) return &.{ "chest", "upper_chest", "neck", "head" };
        if (eql(u8, p, "chest")) return &.{ "upper_chest", "neck", "head" };
        if (eql(u8, p, "upper_chest")) return &.{ "neck", "head" };
        if (eql(u8, p, "neck")) return &.{"head"};
        if (eql(u8, p, "shoulder")) return &.{"upper_arm"};
        if (eql(u8, p, "upper_arm")) return &.{"lower_arm"};
        if (eql(u8, p, "lower_arm")) return &.{"hand"};
        if (eql(u8, p, "hand")) return &.{ "middle_proximal", "index_proximal", "ring_proximal", "little_proximal" };
        if (eql(u8, p, "upper_leg")) return &.{"lower_leg"};
        if (eql(u8, p, "lower_leg")) return &.{"foot"};
        if (eql(u8, p, "foot")) return &.{"toes"};
        if (eql(u8, p, "thumb_metacarpal")) return &.{"thumb_proximal"};
        if (eql(u8, p, "thumb_proximal")) return &.{"thumb_distal"};
        inline for (.{ "index", "middle", "ring", "little" }) |f| {
            if (eql(u8, p, f ++ "_proximal")) return &.{f ++ "_intermediate"};
            if (eql(u8, p, f ++ "_intermediate")) return &.{f ++ "_distal"};
        }
        return &.{};
    }

    pub fn chainParent(r: Role) ?Role {
        return switch (r) {
            .lower_arm_l => .upper_arm_l,
            .lower_arm_r => .upper_arm_r,
            .hand_l => .lower_arm_l,
            .hand_r => .lower_arm_r,
            .lower_leg_l => .upper_leg_l,
            .lower_leg_r => .upper_leg_r,
            .foot_l => .lower_leg_l,
            .foot_r => .lower_leg_r,
            .toes_l => .foot_l,
            .toes_r => .foot_r,
            // zlinter-disable-next-line require_exhaustive_enum_switch - Role has more than 50 tags and only the listed ones have a chain parent
            else => null,
        };
    }
};

pub const BoneMap = struct {
    joints: [Role.count]i16 = @splat(-1),

    pub fn joint(m: *const BoneMap, r: Role) ?usize {
        const j = m.joints[@backingInt(r)];
        return if (j < 0) null else @intCast(j);
    }

    pub fn set(m: *BoneMap, r: Role, j: ?usize) void {
        m.joints[@backingInt(r)] = if (j) |x| @intCast(x) else -1;
    }

    pub fn roleOf(m: *const BoneMap, j: usize) ?Role {
        for (m.joints, 0..) |x, i| if (x >= 0 and @as(usize, @intCast(x)) == j) return @fromBackingInt(@intCast(i));
        return null;
    }

    pub fn mapped(m: *const BoneMap) usize {
        var n: usize = 0;
        for (m.joints) |x| n += @intFromBool(x >= 0);
        return n;
    }

    /// Writes the required roles that have no joint into `out`; returns how many.
    pub fn missingRequired(m: *const BoneMap, out: []Role) usize {
        var n: usize = 0;
        for (Role.all) |r| if (r.required() and m.joint(r) == null and n < out.len) {
            out[n] = r;
            n += 1;
        };
        return n;
    }

    pub fn mirrored(m: *const BoneMap) BoneMap {
        var o: BoneMap = .{};
        for (Role.all) |r| o.joints[@backingInt(r.mirror())] = m.joints[@backingInt(r)];
        return o;
    }
};

pub const Scheme = enum { generic, mannequin, mixamo, rigify, makehuman };

pub const Retarget = enum { auto, always };

pub const Entry = struct { role: Role, joint: []const u8 };

pub const File = struct {
    guess: bool = true,
    retarget: Retarget = .auto,
    map: []const Entry = &.{},
    keep_translation: []const Role = &.{},
    hips_scale: ?f32 = null,
};

pub const IssueKind = enum {
    unknown_joint,
    /// Two entries name the same joint, or one role twice; the later entry wins.
    repeated,
    wrong_side,
    not_in_chain,
};

pub const Issue = struct {
    kind: IssueKind,
    role: Role,
    text: [48]u8 = @splat(0),
    len: u8 = 0,

    pub fn joint(i: *const Issue) []const u8 {
        return i.text[0..i.len];
    }
};

pub const max_issues = 32;

pub const Resolved = struct {
    map: BoneMap = .{},
    scheme: Scheme = .generic,
    guessed: u32 = 0,
    list: [max_issues]Issue = undefined,
    n_issues: u32 = 0,

    pub fn issues(r: *const Resolved) []const Issue {
        return r.list[0..@min(r.n_issues, max_issues)];
    }

    pub fn has(r: *const Resolved, kind: IssueKind, role: Role) bool {
        for (r.issues()) |i| if (i.kind == kind and i.role == role) return true;
        return false;
    }

    pub fn add(r: *Resolved, kind: IssueKind, role: Role, joint_name: []const u8) void {
        r.n_issues += 1;
        if (r.n_issues > max_issues) return;
        var i: Issue = .{ .kind = kind, .role = role };
        const n = @min(joint_name.len, i.text.len);
        @memcpy(i.text[0..n], joint_name[0..n]);
        i.len = @intCast(n);
        r.list[r.n_issues - 1] = i;
    }
};

const Parsed = struct { base: [40]u8 = undefined, len: usize = 0, side: Role.Side = .none, ok: bool = false };

fn lower(c: u8) u8 {
    return std.ascii.toLower(c);
}

fn isSep(c: u8) bool {
    return c == '_' or c == '.' or c == '-' or c == ' ' or c == ':' or c == '|';
}

fn stripPrefix(name: []const u8) []const u8 {
    var s = name;
    if (std.mem.findScalarLast(u8, s, ':')) |i| s = s[i + 1 ..];
    if (std.mem.findScalarLast(u8, s, '|')) |i| s = s[i + 1 ..];
    const prefixes = [_][]const u8{ "mixamorig", "def", "bip001", "bip01", "bip" };
    for (prefixes) |p| {
        if (s.len > p.len and std.ascii.eqlIgnoreCase(s[0..p.len], p)) {
            var rest = s[p.len..];
            while (rest.len > 0 and std.ascii.isDigit(rest[0])) rest = rest[1..];
            if (rest.len > 0 and isSep(rest[0])) return rest[1..];
        }
    }
    return s;
}

fn parseName(name: []const u8) Parsed {
    var out: Parsed = .{};
    var s = stripPrefix(name);
    var side: Role.Side = .none;
    if (s.len > 4 and std.ascii.eqlIgnoreCase(s[0..4], "left")) {
        side = .l;
        s = s[4..];
        if (s.len > 0 and isSep(s[0])) s = s[1..];
    } else if (s.len > 5 and std.ascii.eqlIgnoreCase(s[0..5], "right")) {
        side = .r;
        s = s[5..];
        if (s.len > 0 and isSep(s[0])) s = s[1..];
    } else {
        const tails = [_]struct { []const u8, Role.Side }{
            .{ "left", .l }, .{ "right", .r }, .{ "l", .l }, .{ "r", .r },
        };
        for (tails) |t| {
            if (s.len > t[0].len + 1 and isSep(s[s.len - t[0].len - 1]) and std.ascii.eqlIgnoreCase(s[s.len - t[0].len ..], t[0])) {
                side = t[1];
                s = s[0 .. s.len - t[0].len - 1];
                break;
            }
        }
    }
    for (s) |c| {
        if (isSep(c)) continue;
        if (out.len == out.base.len) return out;
        out.base[out.len] = lower(c);
        out.len += 1;
    }
    out.side = side;
    out.ok = out.len > 0;
    return out;
}

const Rule = struct { part: []const u8, base: []const u8 };

const fingers = [_][]const u8{ "thumb", "index", "middle", "ring", "little" };
const rigify_fingers = [_][]const u8{ "thumb", "findex", "fmiddle", "fring", "fpinky" };

fn fingerPart(buf: []u8, f: usize, seg: usize) []const u8 {
    const names = if (f == 0) [_][]const u8{ "metacarpal", "proximal", "distal" } else [_][]const u8{ "proximal", "intermediate", "distal" };
    return std.mem.print(buf, "{s}_{s}", .{ fingers[f], names[seg] }) catch "";
}

const Table = struct {
    rules: [160]Rule = undefined,
    n: usize = 0,
    store: [4096]u8 = undefined,
    used: usize = 0,

    fn add(t: *Table, part_name: []const u8, base: []const u8) void {
        if (t.n == t.rules.len) return;
        t.rules[t.n] = .{ .part = part_name, .base = base };
        t.n += 1;
    }

    fn addFmt(t: *Table, part_name: []const u8, comptime fmt: []const u8, args: anytype) void {
        const s = std.mem.print(t.store[t.used..], fmt, args) catch return;
        t.used += s.len;
        t.add(part_name, s);
    }

    fn addFingers(t: *Table, scheme: Scheme) void {
        var pb: [32]u8 = undefined;
        for (0..5) |f| for (0..3) |seg| {
            const p = fingerPart(&pb, f, seg);
            const stored = t.store[t.used..][0..p.len];
            @memcpy(stored, p);
            t.used += p.len;
            const n = seg + 1;
            switch (scheme) {
                .mannequin => t.addFmt(stored, "{s}{d:0>2}", .{ if (f == 4) "pinky" else fingers[f], n }),
                .generic => {
                    t.addFmt(stored, "{s}{d:0>2}", .{ if (f == 4) "pinky" else fingers[f], n });
                    t.addFmt(stored, "{s}{d}", .{ if (f == 4) "pinky" else fingers[f], n });
                },
                .mixamo => t.addFmt(stored, "hand{s}{d}", .{ if (f == 4) "pinky" else fingers[f], n }),
                .rigify => t.addFmt(stored, "{s}{d:0>2}", .{ rigify_fingers[f], n }),
                .makehuman => t.addFmt(stored, "finger{d}{d}", .{ f + 1, n }),
            }
        };
    }

    fn build(t: *Table, scheme: Scheme) void {
        t.* = .{};
        switch (scheme) {
            .mannequin => {
                for ([_]Rule{
                    .{ .part = "root", .base = "root" },         .{ .part = "hips", .base = "pelvis" },         .{ .part = "spine", .base = "spine01" },
                    .{ .part = "chest", .base = "spine02" },     .{ .part = "upper_chest", .base = "spine03" }, .{ .part = "neck", .base = "neck01" },
                    .{ .part = "head", .base = "head" },         .{ .part = "jaw", .base = "jaw" },             .{ .part = "eye", .base = "eye" },
                    .{ .part = "shoulder", .base = "clavicle" }, .{ .part = "upper_arm", .base = "upperarm" },  .{ .part = "lower_arm", .base = "lowerarm" },
                    .{ .part = "hand", .base = "hand" },         .{ .part = "upper_leg", .base = "thigh" },     .{ .part = "lower_leg", .base = "calf" },
                    .{ .part = "foot", .base = "foot" },         .{ .part = "toes", .base = "ball" },
                }) |r| t.add(r.part, r.base);
            },
            .mixamo => {
                for ([_]Rule{
                    .{ .part = "hips", .base = "hips" },          .{ .part = "spine", .base = "spine" },       .{ .part = "chest", .base = "spine1" },
                    .{ .part = "upper_chest", .base = "spine2" }, .{ .part = "neck", .base = "neck" },         .{ .part = "head", .base = "head" },
                    .{ .part = "jaw", .base = "jaw" },            .{ .part = "eye", .base = "eye" },           .{ .part = "shoulder", .base = "shoulder" },
                    .{ .part = "upper_arm", .base = "arm" },      .{ .part = "lower_arm", .base = "forearm" }, .{ .part = "hand", .base = "hand" },
                    .{ .part = "upper_leg", .base = "upleg" },    .{ .part = "lower_leg", .base = "leg" },     .{ .part = "foot", .base = "foot" },
                    .{ .part = "toes", .base = "toebase" },
                }) |r| t.add(r.part, r.base);
            },
            .rigify => {
                for ([_]Rule{
                    .{ .part = "hips", .base = "spine" },           .{ .part = "spine", .base = "spine001" },    .{ .part = "chest", .base = "spine002" },
                    .{ .part = "upper_chest", .base = "spine003" }, .{ .part = "neck", .base = "spine004" },     .{ .part = "head", .base = "spine006" },
                    .{ .part = "jaw", .base = "jaw" },              .{ .part = "eye", .base = "eye" },           .{ .part = "shoulder", .base = "shoulder" },
                    .{ .part = "upper_arm", .base = "upperarm" },   .{ .part = "lower_arm", .base = "forearm" }, .{ .part = "hand", .base = "hand" },
                    .{ .part = "upper_leg", .base = "thigh" },      .{ .part = "lower_leg", .base = "shin" },    .{ .part = "foot", .base = "foot" },
                    .{ .part = "toes", .base = "toe" },
                }) |r| t.add(r.part, r.base);
            },
            .makehuman => {
                for ([_]Rule{
                    .{ .part = "hips", .base = "root" },            .{ .part = "spine", .base = "spine03" },        .{ .part = "chest", .base = "spine02" },
                    .{ .part = "upper_chest", .base = "spine01" },  .{ .part = "neck", .base = "neck01" },          .{ .part = "head", .base = "head" },
                    .{ .part = "jaw", .base = "jaw" },              .{ .part = "eye", .base = "eye" },              .{ .part = "shoulder", .base = "clavicle" },
                    .{ .part = "upper_arm", .base = "upperarm01" }, .{ .part = "lower_arm", .base = "lowerarm01" }, .{ .part = "hand", .base = "wrist" },
                    .{ .part = "upper_leg", .base = "upperleg01" }, .{ .part = "lower_leg", .base = "lowerleg01" }, .{ .part = "foot", .base = "foot" },
                    .{ .part = "toes", .base = "toe31" },
                }) |r| t.add(r.part, r.base);
            },
            .generic => {
                for ([_]Rule{
                    .{ .part = "root", .base = "root" },          .{ .part = "hips", .base = "hips" },          .{ .part = "hips", .base = "pelvis" },
                    .{ .part = "hips", .base = "hip" },           .{ .part = "spine", .base = "spine" },        .{ .part = "spine", .base = "spine1" },
                    .{ .part = "chest", .base = "chest" },        .{ .part = "chest", .base = "spine2" },       .{ .part = "upper_chest", .base = "upperchest" },
                    .{ .part = "neck", .base = "neck" },          .{ .part = "head", .base = "head" },          .{ .part = "jaw", .base = "jaw" },
                    .{ .part = "eye", .base = "eye" },            .{ .part = "shoulder", .base = "shoulder" },  .{ .part = "shoulder", .base = "clavicle" },
                    .{ .part = "shoulder", .base = "collar" },    .{ .part = "upper_arm", .base = "upperarm" }, .{ .part = "upper_arm", .base = "arm" },
                    .{ .part = "lower_arm", .base = "lowerarm" }, .{ .part = "lower_arm", .base = "forearm" },  .{ .part = "hand", .base = "hand" },
                    .{ .part = "upper_leg", .base = "thigh" },    .{ .part = "upper_leg", .base = "upperleg" }, .{ .part = "upper_leg", .base = "upleg" },
                    .{ .part = "lower_leg", .base = "calf" },     .{ .part = "lower_leg", .base = "shin" },     .{ .part = "lower_leg", .base = "lowerleg" },
                    .{ .part = "lower_leg", .base = "leg" },      .{ .part = "foot", .base = "foot" },          .{ .part = "toes", .base = "toes" },
                    .{ .part = "toes", .base = "toe" },           .{ .part = "toes", .base = "toebase" },       .{ .part = "toes", .base = "ball" },
                }) |r| t.add(r.part, r.base);
            },
        }
        t.addFingers(scheme);
    }
};

fn sided(part_name: []const u8) bool {
    return !(std.mem.eql(u8, part_name, "root") or std.mem.eql(u8, part_name, "hips") or std.mem.eql(u8, part_name, "spine") or
        std.mem.eql(u8, part_name, "chest") or std.mem.eql(u8, part_name, "upper_chest") or std.mem.eql(u8, part_name, "neck") or
        std.mem.eql(u8, part_name, "head") or std.mem.eql(u8, part_name, "jaw"));
}

fn lookup(t: *const Table, p: Parsed) ?Role {
    if (!p.ok) return null;
    const base = p.base[0..p.len];
    for (t.rules[0..t.n]) |rule| {
        if (!std.mem.eql(u8, rule.base, base)) continue;
        const s: Role.Side = if (sided(rule.part)) p.side else .none;
        if (sided(rule.part) and s == .none) continue;
        if (!sided(rule.part) and p.side != .none) continue;
        if (Role.of(rule.part, s)) |r| return r;
    }
    return null;
}

fn guessWith(names: []const []const u8, scheme: Scheme, out: *BoneMap) u32 {
    var t: Table = undefined;
    t.build(scheme);
    var n: u32 = 0;
    out.* = .{};
    for (names, 0..) |nm, j| {
        const r = lookup(&t, parseName(nm)) orelse continue;
        if (out.joint(r) != null) continue;
        out.set(r, j);
        n += 1;
    }
    return n;
}

/// The map the joint names suggest, and the naming scheme that explained the most joints (the first of
/// `mannequin`, `mixamo`, `rigify`, `makehuman`, `generic` on a tie).
pub fn guess(names: []const []const u8) struct { map: BoneMap, scheme: Scheme, count: u32 } {
    var best: BoneMap = .{};
    var best_n: u32 = 0;
    var best_scheme: Scheme = .generic;
    for ([_]Scheme{ .mannequin, .mixamo, .rigify, .makehuman, .generic }) |s| {
        var m: BoneMap = undefined;
        const n = guessWith(names, s, &m);
        if (n > best_n) {
            best = m;
            best_n = n;
            best_scheme = s;
        }
    }
    return .{ .map = best, .scheme = best_scheme, .count = best_n };
}

fn jointByName(names: []const []const u8, want: []const u8) ?usize {
    for (names, 0..) |n, i| if (std.mem.eql(u8, n, want)) return i;
    return null;
}

fn isBelow(parent: []const i16, j: usize, ancestor: usize) bool {
    var p = parent[j];
    var guard: usize = 0;
    while (p >= 0 and guard < 1024) : (guard += 1) {
        if (@as(usize, @intCast(p)) == ancestor) return true;
        p = parent[@intCast(p)];
    }
    return false;
}

/// The bone map of a rig: the guess, then the entries of `file`. `parents` is the nearest joint ancestor of each
/// joint (-1 for a root). An entry with an empty joint leaves its role without one, whatever the guess says.
/// Entries that name no joint, repeat a joint or a role, sit on the wrong side of the name, or break a limb
/// chain are reported in `issues`; a repeated or unknown entry does not change the map.
pub fn resolve(names: []const []const u8, parents: []const i16, file: ?File) Resolved {
    var res: Resolved = .{};
    const use_guess = if (file) |f| f.guess else true;
    if (use_guess) {
        const g = guess(names);
        res.map = g.map;
        res.scheme = g.scheme;
        res.guessed = g.count;
    }
    if (file) |f| {
        var seen: [Role.count]bool = @splat(false);
        for (f.map) |en| {
            if (en.joint.len == 0) {
                if (seen[@backingInt(en.role)]) {
                    res.add(.repeated, en.role, en.joint);
                    continue;
                }
                seen[@backingInt(en.role)] = true;
                res.map.set(en.role, null);
                continue;
            }
            const j = jointByName(names, en.joint) orelse {
                res.add(.unknown_joint, en.role, en.joint);
                continue;
            };
            if (seen[@backingInt(en.role)]) {
                res.add(.repeated, en.role, en.joint);
                continue;
            }
            seen[@backingInt(en.role)] = true;
            if (res.map.roleOf(j)) |old| if (old != en.role) {
                if (seen[@backingInt(old)]) {
                    res.add(.repeated, en.role, en.joint);
                    continue;
                }
                res.map.set(old, null);
            };
            const named = parseName(en.joint).side;
            const want = en.role.side();
            if (named != .none and want != .none and named != want) res.add(.wrong_side, en.role, en.joint);
            res.map.set(en.role, j);
        }
    }
    for (Role.all) |r| {
        const parent_role = r.chainParent() orelse continue;
        const j = res.map.joint(r) orelse continue;
        const a = res.map.joint(parent_role) orelse continue;
        if (!isBelow(parents, j, a)) res.add(.not_in_chain, r, names[j]);
    }
    return res;
}

pub const ParseError = error{ InvalidBoneMap, OutOfMemory };

/// Parses the text of a `.bonemap`. `arena` owns the strings of the result. On `InvalidBoneMap` the reason is
/// written to `diag` (clipped to its length) and `len` is how much.
pub fn parse(arena: std.mem.Allocator, file_name: []const u8, source: [:0]const u8, diag: []u8, len: *usize) ParseError!File {
    var zd: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(File, .{
        .gpa = arena,
        .arena = arena,
        .source = source,
        .diagnostics = &zd,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            len.* = (std.mem.print(diag, "{f}", .{zd.fmt(file_name)}) catch diag).len;
            return error.InvalidBoneMap;
        },
    };
}

/// Writes `file` as the text of a `.bonemap`. `parse` reads it back to the same value.
pub fn write(w: *std.Io.Writer, file: File) std.Io.Writer.Error!void {
    try w.print(".{{\n    .guess = {},\n    .retarget = .{s},\n", .{ file.guess, @tagName(file.retarget) });
    try w.writeAll("    .map = .{\n");
    for (file.map) |en| try w.print("        .{{ .role = .{s}, .joint = \"{s}\" }},\n", .{ en.role.name(), en.joint });
    try w.writeAll("    },\n    .keep_translation = .{");
    for (file.keep_translation, 0..) |r, i| try w.print("{s} .{s}", .{ if (i == 0) "" else ",", r.name() });
    try w.writeAll(" },\n");
    if (file.hips_scale) |s| try w.print("    .hips_scale = {d},\n", .{s}) else try w.writeAll("    .hips_scale = null,\n");
    try w.writeAll("}\n");
}
