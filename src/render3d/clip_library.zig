//! Clips that live in another glTF file: a library of clips for every model with the same skeleton.
//!
//!     world.add(hero, render3d.Animator3D{ .libraries = &.{"anim/ual.glb"}, .clip = "Walk_Loop" });
//!
//! A library is any `.glb` with animations. Its channels name glTF nodes; they bind to the skeleton of the
//! model by node name, so the order of the joints and of the nodes in either file does not matter. Joints the
//! skeleton has and a clip does not animate keep their rest pose, as in the model's own clips. A channel that
//! animates a joint the skeleton lacks (a prop bone, a renamed joint) is dropped and the rest of the clip plays;
//! one warning per library and model names the dropped joints (the first 8 and the number of the others). When
//! the library has a skin, only the joints of that skin count as bones; without one, every animated node does.
//!
//! A library is refused for a model when the rig clearly differs: no clip of it animates the root joint of the
//! model by name and fewer than half of the joints it animates exist in the model. The message says why and the
//! model keeps its own clips.
//!
//! A clip is baked once per library file and skeleton (joint names, parents and rest pose) and shared by every
//! model with that skeleton, whatever file it comes from. `stats` counts the bakes.
//!
//! Lookup order of a name: the model's own clips, then the libraries in the order of the list. A name that
//! an earlier source has hides the later clip, and the first time prints which one won.
//!
//! A `weights` channel of a library clip applies to a model whose morph targets have the same count and, when
//! both files name their targets, the same names in the same order; else the channel is dropped and the load
//! prints a note, since weights are positional and would move the wrong shapes. A model without a skeleton
//! takes no libraries.
//!
//! A model's sets go when its asset unloads, and a bake goes with the last set that uses it.
//!
//! `reloadChanged` rebakes the library files that changed: it compares the size and the modification time of
//! each file and reads it only when one differs (a backend without a modification time compares sizes).
//! Animators playing a clip of a changed library keep their place by clip name.
const anim_clip = @import("../anim/clip.zig");
const anim_pose = @import("../anim/pose.zig");
const Assets = @import("../Assets.zig");
const c = @import("cgltf");
const fileio = @import("../fileio.zig");
const gltf_file = @import("gltf_file.zig");
const glue = @import("retarget.zig");
const hum = @import("../anim/humanoid.zig");
const log = @import("../log.zig");
const model_mod = @import("model.zig");
const rt = @import("../anim/retarget.zig");
const std = @import("std");

const Model = model_mod.Model;
const Clip = model_mod.Clip;
const gpa = fileio.alloc;

pub const Stats = struct {
    parsed: u32 = 0,
    bakes: u32 = 0,
    baked_clips: u32 = 0,
    baked_bytes: usize = 0,
    source_bytes: usize = 0,
    sets: u32 = 0,
    notes: u32 = 0,
    retargets: u32 = 0,
    retargeted_clips: u32 = 0,
};

const Message = struct {
    buf: [400]u8 = undefined,
    len: usize = 0,

    fn set(m: *Message, comptime fmt: []const u8, args: anytype) void {
        const text = std.mem.print(&m.buf, fmt, args) catch m.buf[0..];
        m.len = text.len;
    }

    fn trimmed(m: *const Message) []const u8 {
        return std.mem.trimEnd(u8, m.buf[0..m.len], "\n");
    }
};

pub const Retargeted = struct {
    library: []const u8,
    forced: bool,
    src_scheme: hum.Scheme,
    tgt_scheme: hum.Scheme,
    shared: u32,
    src_mapped: u32,
    tgt_mapped: u32,
    ratio: f32,
    /// Roles the model has a joint for and the library has not: those joints keep their rest pose.
    missing_source: []const hum.Role,
    /// Roles the library has a joint for and the model has not: those joints are ignored.
    missing_target: []const hum.Role,
    src_issues: []const hum.Issue,
    tgt_issues: []const hum.Issue,
};

const Dep = struct { path: []const u8, stamp: Stamp };

const Bake = struct {
    key: u64,
    info: ?*Retargeted = null,
    deps: []const Dep = &.{},
    arena: std.heap.ArenaAllocator,
    clips: []Clip,
    failed: bool,
    uses: u32 = 0,
    lib: *Library,
    dropped: []const []const u8 = &.{},
    dropped_total: u32 = 0,
};

const max_listed = 8;

const Stamp = struct { size: u64 = 0, mtime: i96 = 0 };

pub const Library = struct {
    owner: *Clips,
    path: []u8,
    /// `Clips.forget` took the library out of the lookups: its file was moved, replaced or deleted.
    forgotten: bool = false,
    hash: u64,
    stamp: Stamp = .{},
    failed: bool,
    arena: std.heap.ArenaAllocator,
    node_names: []const []const u8,
    node_bone: []const bool,
    sources: []model_mod.ClipSource,
    morph_names: []const []const u8,
    bakes: std.ArrayList(*Bake),
    retired: bool = false,
    node_parent: []const i32 = &.{},
    node_rest: []const rt.Trs = &.{},
    map_file: ?hum.File = null,
    map_stamp: Stamp = .{},
    message: Message = .{},

    fn note(l: *Library, comptime fmt: []const u8, args: anytype) void {
        l.record(fmt, args);
    }

    fn warning(l: *Library, comptime fmt: []const u8, args: anytype) void {
        log.warn("clip library: " ++ fmt, args);
        l.record(fmt, args);
    }

    fn information(l: *Library, comptime fmt: []const u8, args: anytype) void {
        log.info("clip library: " ++ fmt, args);
        l.record(fmt, args);
    }

    fn record(l: *Library, comptime fmt: []const u8, args: anytype) void {
        l.message.set(fmt, args);
        l.owner.stats.notes += 1;
    }

    fn sourceBytes(l: *const Library) usize {
        var n: usize = 0;
        for (l.sources) |s| {
            for (s.channels) |ch| n += (ch.times.len + ch.values.len) * 4;
            if (s.morph) |m| n += (m.times.len + m.values.len) * 4;
        }
        return n;
    }

    fn fill(l: *Library) void {
        const data = l.owner.files().read(l.path) orelse {
            l.note("cannot read {s}\n", .{l.path});
            l.failed = true;
            return;
        };
        l.hash = hashBytes(data);
        l.stamp = l.owner.stampOf(l.path);
        var mp: [1024]u8 = undefined;
        const map_path = glue.pathOf(&mp, l.path);
        l.map_stamp = l.owner.stampOf(map_path);
        const loaded = glue.load(l.arena.allocator(), l.owner.files(), l.path);
        l.map_file = loaded.file;
        if (loaded.broken) l.note("{s}: {s}\n", .{ map_path, loaded.text() });
        l.failed = !l.parse(data);
        if (!l.failed) {
            l.owner.stats.parsed += 1;
            l.owner.stats.source_bytes += l.sourceBytes();
        }
    }

    fn bakeFor(l: *Library, md: *const Model, key: u64) *Bake {
        for (l.bakes.items) |b| if (b.key == key) return b;
        const b = gpa.create(Bake) catch @panic("oom");
        b.* = .{ .key = key, .arena = .init(gpa), .clips = &.{}, .failed = true, .lib = l };
        l.bakes.append(gpa, b) catch @panic("oom");
        if (l.failed) return b;
        l.bakeInto(md, b) catch |e| {
            if (e != error.Invalid) l.note("{s}: cannot bake for {s}: {s}\n", .{ l.path, md.path, @errorName(e) });
            b.failed = true;
        };
        return b;
    }

    fn bakeInto(l: *Library, md: *const Model, b: *Bake) model_mod.LoadError!void {
        const sk = &md.skeleton.?;
        const a = b.arena.allocator();
        const joint_of = try a.alloc(i16, l.node_names.len);
        @memset(joint_of, -1);
        for (l.node_names, joint_of) |name, *j| {
            if (name.len == 0) continue;
            if (md.jointIndex(name)) |ji| j.* = @intCast(ji);
        }
        const animated = try a.alloc(bool, l.node_names.len);
        @memset(animated, false);
        for (l.sources) |src| {
            for (src.channels) |ch| if (l.node_bone[ch.node]) {
                animated[ch.node] = true;
            };
        }
        var total: u32 = 0;
        var matched: u32 = 0;
        var root_animated = false;
        const root_name = md.joint_names[md.root_joint];
        var dropped: std.ArrayList([]const u8) = .empty;
        for (animated, 0..) |on, ni| {
            if (!on) continue;
            total += 1;
            if (joint_of[ni] >= 0) {
                matched += 1;
                if (std.mem.eql(u8, l.node_names[ni], root_name)) root_animated = true;
            } else {
                b.dropped_total += 1;
                if (dropped.items.len < max_listed) try dropped.append(a, if (l.node_names[ni].len == 0) "(unnamed)" else l.node_names[ni]);
            }
        }
        const poor = matched * 2 < total;
        const fits = root_animated or !poor;
        const forced = if (l.map_file) |f| f.retarget == .always else false;
        var why: []const u8 = "";
        if (poor or forced) {
            why = try l.retargetInto(md, b, forced) orelse return;
        }
        if (!fits) {
            l.note("{s} does not fit {s}: no clip animates its root joint '{s}' and only {d} of the {d} joints the library animates exist in the model{s}{s}\n", .{ l.path, md.path, root_name, matched, total, if (why.len > 0) "; it cannot be retargeted: " else "", why });
            return error.Invalid;
        }
        b.dropped = dropped.items;
        const out = try a.alloc(Clip, l.sources.len);
        for (l.sources, out) |src, *o| {
            const baked = try model_mod.bakeClip(a, sk, joint_of, src);
            o.* = .{ .name = src.name, .duration = src.duration, .baked = baked, .morph = null };
            l.owner.stats.baked_clips += 1;
            l.owner.stats.baked_bytes += bakedBytes(&baked);
        }
        l.owner.stats.bakes += 1;
        b.clips = out;
        b.failed = false;
    }

    fn retargetInto(l: *Library, md: *const Model, b: *Bake, forced: bool) model_mod.LoadError!?[]const u8 {
        var tmp = std.heap.ArenaAllocator.init(gpa);
        defer tmp.deinit();
        const a = b.arena.allocator();
        const tgt_loaded = glue.load(a, l.owner.files(), md.path);
        var pb: [1024]u8 = undefined;
        const tgt_map_path = glue.pathOf(&pb, md.path);
        const deps = try a.alloc(Dep, 1);
        deps[0] = .{ .path = try a.dupe(u8, tgt_map_path), .stamp = l.owner.stampOf(tgt_map_path) };
        b.deps = deps;
        if (tgt_loaded.broken) l.note("{s}: {s}\n", .{ tgt_map_path, tgt_loaded.text() });
        const done = switch (try carry(tmp.allocator(), a, l, md, .{ .library_map = l.map_file, .model_map = tgt_loaded.file, .forced = forced })) {
            .refused => |why| return why,
            .done => |d| d,
        };
        for (done.clips) |cl| {
            l.owner.stats.baked_clips += 1;
            l.owner.stats.retargeted_clips += 1;
            l.owner.stats.baked_bytes += bakedBytes(&cl.baked);
        }
        const info = done.info;
        b.info = info;
        b.dropped_total = 0;
        l.owner.stats.bakes += 1;
        l.owner.stats.retargets += 1;
        b.clips = done.clips;
        b.failed = false;
        log.info("clip library: {s} retargeted for {s}: {d} bone roles shared ({s} to {s}), hips scale {d:.3}\n", .{ l.path, md.path, info.shared, @tagName(info.src_scheme), @tagName(info.tgt_scheme), info.ratio });
        const issues = .{
            .{ info.src_issues, l.path },
            .{ info.tgt_issues, md.path },
        };
        inline for (issues) |set| {
            for (set[0]) |is| {
                l.warning("{s}: bone map: {s} '{s}' for {s}\n", .{ set[1], @tagName(is.kind), is.joint(), is.role.name() });
            }
        }
        return null;
    }

    fn morphFits(l: *const Library, md: *const Model, t: model_mod.MorphTrack) bool {
        if (t.targets != md.morph_reach.len) return false;
        if (l.morph_names.len == 0 or md.morph_names.len == 0) return true;
        if (l.morph_names.len != md.morph_names.len) return false;
        for (l.morph_names, md.morph_names) |x, y| if (!std.mem.eql(u8, x, y)) return false;
        return true;
    }

    fn maybeFreeRetired(l: *Library) void {
        if (!l.retired or l.bakes.items.len != 0) return;
        for (l.owner.retired.items, 0..) |x, i| if (x == l) {
            _ = l.owner.retired.swapRemove(i);
            break;
        };
        l.bakes.deinit(gpa);
        l.arena.deinit();
        gpa.destroy(l);
    }

    fn mapsChanged(l: *const Library) bool {
        var pb: [1024]u8 = undefined;
        if (!std.meta.eql(l.owner.stampOf(glue.pathOf(&pb, l.path)), l.map_stamp)) return true;
        for (l.bakes.items) |b| for (b.deps) |d| if (!std.meta.eql(l.owner.stampOf(d.path), d.stamp)) return true;
        return false;
    }

    fn reloadOne(l: *Library) void {
        while (l.owner.stale_sets.pop()) |old_set| l.owner.freeSet(old_set);
        const old = gpa.create(Library) catch @panic("oom");
        old.* = l.*;
        old.retired = true;
        for (old.bakes.items) |b| b.lib = old;
        l.owner.retired.append(gpa, old) catch @panic("oom");
        var i = l.owner.sets.items.len;
        while (i > 0) {
            i -= 1;
            const set = l.owner.sets.items[i];
            for (set.bakes) |b| if (b.lib == old) {
                set.dead = true;
                l.owner.stale_sets.append(gpa, set) catch @panic("oom");
                _ = l.owner.sets.swapRemove(i);
                break;
            };
        }
        var k = old.bakes.items.len;
        while (k > 0) {
            k -= 1;
            if (old.bakes.items[k].uses == 0) freeBake(old.bakes.items[k]);
        }
        old.maybeFreeRetired();
        l.* = .{ .owner = l.owner, .path = l.path, .hash = 0, .failed = true, .arena = .init(gpa), .node_names = &.{}, .node_bone = &.{}, .sources = &.{}, .morph_names = &.{}, .bakes = .empty };
        l.fill();
        l.owner.epoch +%= 1;
    }

    fn freeLibrary(l: *Library) void {
        for (l.bakes.items) |b| {
            b.arena.deinit();
            gpa.destroy(b);
        }
        l.bakes.deinit(gpa);
        l.arena.deinit();
    }

    fn parse(into: *Library, data: []u8) bool {
        const path = into.path;
        defer fileio.alloc.free(data);
        var opts = std.mem.zeroes(c.cgltf_options);
        var why_buf: [256]u8 = undefined;
        var why = std.Io.Writer.fixed(&why_buf);
        const parsed = gltf_file.Parsed.parse(.{ .data = data, .opts = &opts, .why = &why }) catch |err| {
            into.note("{s}: not a valid glTF file: {s}\n", .{ path, if (err == error.OutOfMemory) "out of memory" else why.buffered() });
            return false;
        };
        defer if (parsed.repaired > 0) fileio.alloc.free(parsed.data);
        defer c.cgltf_free(parsed.g);
        const g = parsed.g;
        var path_buf: [1024]u8 = undefined;
        const full = into.owner.files().path(&path_buf, path);
        if (c.cgltf_load_buffers(&opts, g, full.ptr) != c.cgltf_result_success) {
            into.note("{s}: cannot read its buffers\n", .{path});
            return false;
        }
        const a = into.arena.allocator();
        build(a, g, into) catch {
            into.note("{s}: out of memory\n", .{path});
            return false;
        };
        if (into.sources.len == 0) {
            into.note("{s}: the file has no animations\n", .{path});
            return false;
        }
        return true;
    }
};

pub const Clips = struct {
    owner: *Assets,
    stats: Stats = .{},
    epoch: u32 = 1,
    libraries: std.ArrayList(*Library) = .empty,
    retired: std.ArrayList(*Library) = .empty,
    sets: std.ArrayList(*Set) = .empty,
    stale_sets: std.ArrayList(*Set) = .empty,
    /// The sets that are free. A set is given back only by `deinit`, so an animator may keep a pointer to one and tell
    /// by `Set.serial` that it went.
    pool: std.ArrayList(*Set) = .empty,
    next_serial: u32 = 1,

    fn files(cs: *const Clips) *const fileio.AssetFiles {
        return &cs.owner.files;
    }

    /// Frees everything. No animator may read a set of these libraries after it.
    pub fn deinit(cs: *Clips) void {
        cs.clear();
        for (cs.pool.items) |set| gpa.destroy(set);
        cs.pool.clearAndFree(gpa);
    }

    /// The message of the last library in `list` that has one, or empty. Borrowed from the library.
    pub fn lastMessage(cs: *const Clips, list: []const []const u8) []const u8 {
        var i = list.len;
        while (i > 0) {
            i -= 1;
            const l = cs.find(list[i]) orelse continue;
            if (l.message.len > 0) return l.message.trimmed();
        }
        return "";
    }

    /// Counts of what is still allocated; all zero once every model that used a library has unloaded.
    pub fn live(cs: *const Clips) struct { sets: usize, bakes: usize, retired: usize } {
        var bakes: usize = 0;
        for (cs.libraries.items) |l| bakes += l.bakes.items.len;
        for (cs.retired.items) |l| bakes += l.bakes.items.len;
        return .{ .sets = cs.sets.items.len + cs.stale_sets.items.len, .bakes = bakes, .retired = cs.retired.items.len };
    }

    fn skeletonKey(cs: *const Clips, md: *const Model) u64 {
        const sk = &md.skeleton.?;
        var h = std.hash.Wyhash.init(0x736b);
        for (md.joint_names) |name| {
            h.update(name);
            h.update(&.{0});
        }
        h.update(std.mem.sliceAsBytes(sk.parent));
        h.update(std.mem.asBytes(&sk.root_joint));
        h.update(std.mem.sliceAsBytes(sk.rest));
        var pb: [1024]u8 = undefined;
        if (cs.files().read(glue.pathOf(&pb, md.path))) |map| {
            defer fileio.alloc.free(map);
            h.update(map);
        }
        return h.final();
    }

    fn find(cs: *const Clips, path: []const u8) ?*Library {
        for (cs.libraries.items) |l| if (!l.forgotten and std.mem.eql(u8, l.path, path)) return l;
        return null;
    }

    fn stampOf(cs: *const Clips, rel: []const u8) Stamp {
        return .{ .size = cs.files().size(rel) orelse 0, .mtime = cs.files().modified(rel) };
    }

    fn load(cs: *Clips, path: []const u8) *Library {
        if (cs.find(path)) |l| return l;
        const l = gpa.create(Library) catch @panic("oom");
        l.* = .{ .owner = cs, .path = gpa.dupe(u8, path) catch @panic("oom"), .hash = 0, .failed = true, .arena = .init(gpa), .node_names = &.{}, .node_bone = &.{}, .sources = &.{}, .morph_names = &.{}, .bakes = .empty };
        cs.libraries.append(gpa, l) catch @panic("oom");
        l.fill();
        return l;
    }

    /// Clip `clip` of the library `path` retargeted to `md` with the given bone maps, whether or not a game would
    /// retarget the library. The result stands alone: no set, no bake that an `Animator3D` plays and no counter of
    /// `stats` changes, so a game keeps running the maps on disk. Free it with `deinit`.
    pub fn preview(cs: *Clips, o: struct { path: []const u8, clip: []const u8, md: *const Model, library_map: MapSource, model_map: MapSource }) Preview {
        const md = o.md;
        var out: Preview = .{ .arena = .init(gpa) };
        const a = out.arena.allocator();
        if (md.skeleton == null) {
            out.reason = "the model has no skeleton";
            return out;
        }
        const l = cs.load(o.path);
        if (l.failed) {
            out.reason = "the library does not load";
            return out;
        }
        var tmp = std.heap.ArenaAllocator.init(gpa);
        defer tmp.deinit();
        const lib_file: ?hum.File = switch (o.library_map) {
            .disk => l.map_file,
            .file => |f| f,
        };
        const model_file: ?hum.File = switch (o.model_map) {
            .disk => glue.load(a, cs.files(), md.path).file,
            .file => |f| f,
        };
        const res = carry(tmp.allocator(), a, l, md, .{ .library_map = lib_file, .model_map = model_file, .forced = true, .only = o.clip }) catch {
            out.reason = "out of memory";
            return out;
        };
        switch (res) {
            .refused => |why| out.reason = a.dupe(u8, why) catch "",
            .done => |d| {
                out.info = d.info;
                if (d.clips.len == 0) {
                    out.reason = "the library has no clip of that name";
                    return out;
                }
                out.clip = d.clips[0];
                out.clip.?.name = a.dupe(u8, d.clips[0].name) catch "";
            },
        }
        return out;
    }

    /// The names of the clips of the library `path`, in file order. `a` owns the result. Empty when it does not load.
    pub fn clipNames(cs: *Clips, a: std.mem.Allocator, path: []const u8) []const []const u8 {
        const l = cs.load(path);
        if (l.failed) return &.{};
        const out = a.alloc([]const u8, l.sources.len) catch return &.{};
        for (out, l.sources) |*o, src| o.* = a.dupe(u8, src.name) catch "";
        return out;
    }

    /// The skeleton retargeting reads from the library `path`: its bones, their parents and their rest pose. `a` owns
    /// the result. Null when the library does not load or has fewer than two bones.
    pub fn rigOf(cs: *Clips, a: std.mem.Allocator, path: []const u8) ?rt.Rig {
        const l = cs.load(path);
        if (l.failed) return null;
        const lib = (libraryRig(a, l) catch return null) orelse return null;
        for (@constCast(lib.rig.names)) |*n| n.* = a.dupe(u8, n.*) catch return null;
        return lib.rig;
    }

    /// The clips `md` plays with `list` as its libraries: its own, then the clips of each library. Null when the
    /// list is empty, the model has no skeleton, or no library could be bound (each says why, once).
    pub fn resolve(cs: *Clips, md: *const Model, list: []const []const u8) ?*const Set {
        if (list.len == 0 or md.skeleton == null) return null;
        const key = keyOf(list);
        for (cs.sets.items) |s| if (!s.dead and s.model == md and s.key == key) return s;
        const sk_key = cs.skeletonKey(md);
        var clips: std.ArrayList(Clip) = .empty;
        var origin: std.ArrayList([]const u8) = .empty;
        var used: std.ArrayList(*Bake) = .empty;
        var failed_all = true;
        clips.appendSlice(gpa, md.clips) catch @panic("oom");
        origin.appendNTimes(gpa, "", md.clips.len) catch @panic("oom");
        for (list) |path| {
            const l = cs.load(path);
            const b = l.bakeFor(md, sk_key);
            if (b.failed) continue;
            failed_all = false;
            b.uses += 1;
            used.append(gpa, b) catch @panic("oom");
            if (b.dropped_total > 0) warnDropped(l.path, md.path, b);
            for (b.clips, l.sources) |bc, src| {
                var holder: ?[]const u8 = null;
                for (clips.items, origin.items) |have, from| if (std.mem.eql(u8, have.name, bc.name)) {
                    holder = if (from.len == 0) md.path else from;
                    break;
                };
                if (holder) |h| {
                    l.information("clip '{s}' of {s} is hidden by the one of {s}, which comes first\n", .{ bc.name, path, h });
                    continue;
                }
                var cl = bc;
                if (src.morph) |t| {
                    if (l.morphFits(md, t)) {
                        cl.morph = t;
                    } else {
                        l.warning("clip '{s}' of {s}: its weights channel has {d} targets and does not fit the morph targets of {s}, so it is dropped\n", .{ bc.name, path, t.targets, md.path });
                    }
                }
                clips.append(gpa, cl) catch @panic("oom");
                origin.append(gpa, l.path) catch @panic("oom");
            }
        }
        if (failed_all) {
            clips.deinit(gpa);
            origin.deinit(gpa);
            used.deinit(gpa);
            return null;
        }
        const s = cs.pool.pop() orelse gpa.create(Set) catch @panic("oom");
        s.* = .{
            .model = md,
            .key = key,
            .clips = clips.toOwnedSlice(gpa) catch @panic("oom"),
            .own = @intCast(md.clips.len),
            .origin = origin.toOwnedSlice(gpa) catch @panic("oom"),
            .bakes = used.toOwnedSlice(gpa) catch @panic("oom"),
            .serial = cs.next_serial,
        };
        cs.next_serial +%= 1;
        if (cs.next_serial == 0) cs.next_serial = 1;
        cs.sets.append(gpa, s) catch @panic("oom");
        cs.stats.sets += 1;
        return s;
    }

    /// Frees the sets of a model that is about to be freed, and the bakes no set uses any more. Call it before the
    /// model goes.
    pub fn forgetModel(cs: *Clips, md: *const Model) void {
        for ([_]*std.ArrayList(*Set){ &cs.sets, &cs.stale_sets }) |list| {
            var i = list.items.len;
            while (i > 0) {
                i -= 1;
                if (list.items[i].model != md) continue;
                cs.freeSet(list.swapRemove(i));
                cs.epoch +%= 1;
            }
        }
    }

    fn freeSet(cs: *Clips, set: *Set) void {
        for (set.bakes) |b| {
            const l = b.lib;
            b.uses -= 1;
            if (b.uses == 0) freeBake(b);
            l.maybeFreeRetired();
        }
        gpa.free(set.bakes);
        gpa.free(set.clips);
        gpa.free(set.origin);
        set.bakes = &.{};
        set.clips = &.{};
        set.origin = &.{};
        set.dead = true;
        set.freed = true;
        cs.pool.append(gpa, set) catch gpa.destroy(set);
    }

    /// Rebakes the library files that changed. A file is read and hashed only when its size or modification time
    /// differs from what the last read saw. True when any was rebaked.
    pub fn reloadChanged(cs: *Clips) bool {
        var any = false;
        var i: usize = 0;
        while (i < cs.libraries.items.len) : (i += 1) {
            const l = cs.libraries.items[i];
            if (l.forgotten or cs.files().size(l.path) == null) continue;
            if (l.mapsChanged()) {
                l.reloadOne();
                any = true;
                continue;
            }
            const stamp = cs.stampOf(l.path);
            if (std.meta.eql(stamp, l.stamp)) continue;
            const data = cs.files().read(l.path) orelse continue;
            const h = hashBytes(data);
            fileio.alloc.free(data);
            if (h == l.hash) {
                l.stamp = stamp;
                continue;
            }
            l.reloadOne();
            any = true;
        }
        return any;
    }

    /// Makes the next use of the library file `rel`, or of a file below the folder `rel`, read the
    /// disk again. The clips baked from it stay for the entities that play them.
    pub fn forget(cs: *Clips, rel: []const u8) void {
        for (cs.libraries.items) |l| {
            if (fileio.isOrBelow(l.path, rel)) l.forgotten = true;
        }
    }

    pub fn reload(cs: *Clips, path: []const u8) bool {
        const l = cs.find(path) orelse return false;
        l.reloadOne();
        return true;
    }

    pub fn clear(cs: *Clips) void {
        for ([_]*std.ArrayList(*Set){ &cs.sets, &cs.stale_sets }) |list| {
            for (list.items) |set| {
                gpa.free(set.bakes);
                gpa.free(set.clips);
                gpa.free(set.origin);
                set.bakes = &.{};
                set.clips = &.{};
                set.origin = &.{};
                set.dead = true;
                set.freed = true;
                cs.pool.append(gpa, set) catch @panic("oom");
            }
            list.clearAndFree(gpa);
        }
        for (cs.libraries.items) |l| {
            l.freeLibrary();
            gpa.free(l.path);
            gpa.destroy(l);
        }
        cs.libraries.clearAndFree(gpa);
        for (cs.retired.items) |l| {
            l.freeLibrary();
            gpa.destroy(l);
        }
        cs.retired.clearAndFree(gpa);
        cs.stats = .{};
        cs.epoch +%= 1;
    }
};

/// The clips an `Animator3D` with a `libraries` list sees on one model: the model's own clips, at their own
/// indices, then the clips of the libraries.
pub const Set = struct {
    model: *const Model,
    key: u64,
    clips: []const Clip,
    own: u32,
    /// The library file of each clip, empty for the model's own.
    origin: []const []const u8,
    bakes: []*Bake = &.{},
    /// Tells a set from the one that reuses its memory; an animator keeps the serial of the set it bound.
    serial: u32 = 0,
    dead: bool = false,
    freed: bool = false,

    pub fn retargeted(s: *const Set, out: []*const Retargeted) usize {
        var n: usize = 0;
        for (s.bakes) |b| if (b.info) |i| {
            if (n == out.len) break;
            out[n] = i;
            n += 1;
        };
        return n;
    }

    pub fn indexOf(s: *const Set, name: []const u8) ?u32 {
        for (s.clips, 0..) |cl, i| if (std.mem.eql(u8, cl.name, name)) return @intCast(i);
        return null;
    }
};

pub fn keyOf(list: []const []const u8) u64 {
    var h = std.hash.Wyhash.init(0x6c6962);
    for (list) |p| {
        h.update(p);
        h.update(&.{0});
    }
    return h.final();
}

fn build(a: std.mem.Allocator, g: *c.cgltf_data, into: *Library) !void {
    const names = try a.alloc([]const u8, g.nodes_count);
    for (names, 0..) |*n, i| n.* = if (g.nodes[i].name) |p| try a.dupe(u8, std.mem.span(p)) else "";
    const bone = try a.alloc(bool, g.nodes_count);
    @memset(bone, g.skins_count == 0);
    for (0..g.skins_count) |si| {
        const sk = &g.skins[si];
        for (0..sk.joints_count) |ji| bone[@intCast(c.cgltf_node_index(g, sk.joints[ji]))] = true;
    }
    const parents = try a.alloc(i32, g.nodes_count);
    const rests = try a.alloc(rt.Trs, g.nodes_count);
    for (0..g.nodes_count) |i| {
        const n = &g.nodes[i];
        parents[i] = if (n.parent) |p| @intCast(c.cgltf_node_index(g, p)) else -1;
        if (n.has_matrix != 0) {
            rests[i] = rt.trsOfMatrix(n.matrix);
        } else {
            rests[i] = .{
                .r = if (n.has_rotation != 0) n.rotation else .{ 0, 0, 0, 1 },
                .t = if (n.has_translation != 0) n.translation else .{ 0, 0, 0 },
                .s = if (n.has_scale != 0) n.scale else .{ 1, 1, 1 },
            };
        }
    }
    into.node_parent = parents;
    into.node_rest = rests;
    into.node_names = names;
    into.node_bone = bone;
    const srcs = try a.alloc(model_mod.ClipSource, g.animations_count);
    for (srcs, 0..) |*s, i| s.* = try model_mod.readClip(a, &g.animations[i], g);
    const clip_names = try a.alloc([]const u8, srcs.len);
    for (clip_names, srcs) |*n, s| n.* = s.name;
    try model_mod.nameClips(.{ .a = a, .path = into.path, .names = clip_names });
    for (clip_names, srcs) |n, *s| s.name = n;
    into.sources = srcs;
    var morph_names: []const []const u8 = &.{};
    for (0..g.meshes_count) |mi| {
        const gm = &g.meshes[mi];
        if (gm.primitives_count == 0 or gm.primitives[0].targets_count == 0 or gm.target_names_count != gm.primitives[0].targets_count) continue;
        const list = try a.alloc([]const u8, gm.target_names_count);
        for (list, 0..) |*n, i| n.* = try a.dupe(u8, std.mem.span(gm.target_names[i]));
        morph_names = list;
        break;
    }
    into.morph_names = morph_names;
}

fn hashBytes(data: []const u8) u64 {
    return std.hash.Wyhash.hash(0, data);
}

const LibRig = struct { rig: rt.Rig, joint_of: []i16 };

fn libraryRig(a: std.mem.Allocator, l: *const Library) !?LibRig {
    const nn = l.node_names.len;
    const joint_of = try a.alloc(i16, nn);
    @memset(joint_of, -1);
    var nj: usize = 0;
    for (0..nn) |i| if (l.node_bone[i]) {
        if (nj == anim_pose.max_joints) return null;
        joint_of[i] = @intCast(nj);
        nj += 1;
    };
    if (nj < 2) return null;
    const names = try a.alloc([]const u8, nj);
    const parent = try a.alloc(i16, nj);
    const base = try a.alloc(anim_pose.Rows, nj);
    const rest = try a.alloc(rt.Trs, nj);
    for (0..nn) |i| {
        const j = joint_of[i];
        if (j < 0) continue;
        const ju: usize = @intCast(j);
        names[ju] = l.node_names[i];
        rest[ju] = l.node_rest[i];
        var m = anim_pose.identity_rows;
        var cur = l.node_parent[i];
        while (cur >= 0 and joint_of[@intCast(cur)] < 0) : (cur = l.node_parent[@intCast(cur)]) {
            const t = l.node_rest[@intCast(cur)];
            m = anim_pose.mulRows(f32, anim_pose.composeRows(f32, t.r, t.t, t.s), m);
        }
        parent[ju] = if (cur >= 0) joint_of[@intCast(cur)] else -1;
        base[ju] = m;
    }
    return .{ .rig = try rt.Rig.init(a, names, parent, base, rest), .joint_of = joint_of };
}

pub fn roleNames(buf: []u8, roles: []const hum.Role) []const u8 {
    var n: usize = 0;
    for (roles, 0..) |r, i| {
        if (i == 4) {
            const more = std.mem.print(buf[n..], " and {d} more", .{roles.len - 4}) catch "";
            n += more.len;
            break;
        }
        const piece = std.mem.print(buf[n..], "{s}{s}", .{ if (i == 0) "" else ", ", r.name() }) catch break;
        n += piece.len;
    }
    return buf[0..n];
}

const Job = struct {
    library_map: ?hum.File,
    model_map: ?hum.File,
    forced: bool,
    only: ?[]const u8 = null,
};

const Carried = union(enum) {
    refused: []const u8,
    done: struct { clips: []Clip, info: *Retargeted },
};

fn carry(t: std.mem.Allocator, a: std.mem.Allocator, l: *const Library, md: *const Model, job: Job) model_mod.LoadError!Carried {
    const lib = (try libraryRig(t, l)) orelse return .{ .refused = "the library has no usable skeleton" };
    const tgt = try glue.rigOfModel(t, md);
    var sres = hum.resolve(lib.rig.names, lib.rig.parent, job.library_map);
    var tres = hum.resolve(tgt.names, tgt.parent, job.model_map);
    glue.sideIssues(&lib.rig, &sres);
    glue.sideIssues(&tgt, &tres);
    var miss: [hum.Role.count]hum.Role = undefined;
    var mb: [160]u8 = undefined;
    const sm = sres.map.missingRequired(&miss);
    if (sm > 0) return .{ .refused = try a.print("{s} has no joint for {s}", .{ l.path, roleNames(&mb, miss[0..sm]) }) };
    const tm = tres.map.missingRequired(&miss);
    if (tm > 0) return .{ .refused = try a.print("{s} has no joint for {s}", .{ md.path, roleNames(&mb, miss[0..tm]) }) };
    var keep: std.ArrayList(hum.Role) = .empty;
    for ([_]?hum.File{ job.model_map, job.library_map }) |f| if (f) |ff| try keep.appendSlice(t, ff.keep_translation);
    const ratio: ?f32 = if (job.model_map) |f| f.hips_scale orelse (if (job.library_map) |lf| lf.hips_scale else null) else (if (job.library_map) |lf| lf.hips_scale else null);
    const p = rt.plan(.{ .a = t, .src = &lib.rig, .src_map = sres.map, .tgt = &tgt, .tgt_map = tres.map, .ratio = ratio, .keep = keep.items }) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.NoHips => .{ .refused = "a rig has no hips joint" },
        error.NoSharedRoles => .{ .refused = "the rigs share no bone role" },
    };
    var out: std.ArrayList(Clip) = .empty;
    for (l.sources) |src| {
        if (job.only) |name| if (!std.mem.eql(u8, src.name, name)) continue;
        var raw: std.ArrayList(anim_clip.RawChannel) = .empty;
        for (src.channels) |ch| {
            const j = lib.joint_of[ch.node];
            if (j < 0) continue;
            try raw.append(t, .{
                .joint = @intCast(j),
                .path = @fromBackingInt(@intCast(@backingInt(ch.path))),
                .interp = @fromBackingInt(@intCast(@backingInt(ch.interp))),
                .times = ch.times,
                .values = ch.values,
            });
        }
        const sclip = try anim_clip.bake(.{ .alloc = t, .rest = lib.rig.rest_groups, .joints = lib.rig.joints(), .duration = src.duration, .raw = raw.items, .tol = .{} });
        const baked = try p.bake(a, &sclip, src.duration);
        try out.append(a, .{ .name = src.name, .duration = src.duration, .baked = baked, .morph = null });
    }
    var ms: std.ArrayList(hum.Role) = .empty;
    var mt: std.ArrayList(hum.Role) = .empty;
    for (hum.Role.all) |r| {
        const sj = sres.map.joint(r) != null;
        const tj = tres.map.joint(r) != null;
        if (tj and !sj) try ms.append(a, r);
        if (sj and !tj) try mt.append(a, r);
    }
    const info = try a.create(Retargeted);
    info.* = .{
        .library = l.path,
        .forced = job.forced,
        .src_scheme = sres.scheme,
        .tgt_scheme = tres.scheme,
        .shared = p.shared,
        .src_mapped = @intCast(sres.map.mapped()),
        .tgt_mapped = @intCast(tres.map.mapped()),
        .ratio = @floatCast(p.ratio),
        .missing_source = ms.items,
        .missing_target = mt.items,
        .src_issues = try a.dupe(hum.Issue, sres.issues()),
        .tgt_issues = try a.dupe(hum.Issue, tres.issues()),
    };
    return .{ .done = .{ .clips = out.items, .info = info } };
}

/// Where a preview takes a bone map from: the `.bonemap` on disk, or a value an editor holds (null is no file).
pub const MapSource = union(enum) { disk, file: ?hum.File };

pub const Preview = struct {
    arena: std.heap.ArenaAllocator,
    clip: ?Clip = null,
    info: ?*const Retargeted = null,
    reason: []const u8 = "",

    pub fn deinit(p: *Preview) void {
        p.arena.deinit();
        p.* = undefined;
    }
};

fn bakedBytes(cl: *const anim_clip.Clip) usize {
    return cl.samples.len * @sizeOf(anim_pose.Group) + cl.tangents.len * @sizeOf(anim_pose.Group) + cl.meta.len * @sizeOf(@TypeOf(cl.meta[0])) + cl.slerp.len;
}

fn warnDropped(lib: []const u8, model: []const u8, b: *const Bake) void {
    var buf: [400]u8 = undefined;
    var len: usize = 0;
    for (b.dropped, 0..) |name, i| {
        const piece = std.mem.print(buf[len..], "{s}'{s}'", .{ if (i == 0) "" else ", ", name }) catch break;
        len += piece.len;
    }
    const more = b.dropped_total - @as(u32, @intCast(b.dropped.len));
    if (more > 0) {
        const piece = std.mem.print(buf[len..], " and {d} more", .{more}) catch "";
        len += piece.len;
    }
    b.lib.warning("{s}: the channels of the joints {s} are dropped, {s} has no joint of that name\n", .{ lib, buf[0..len], model });
}

fn freeBake(b: *Bake) void {
    const l = b.lib;
    for (l.bakes.items, 0..) |x, i| if (x == b) {
        _ = l.bakes.swapRemove(i);
        break;
    };
    b.arena.deinit();
    gpa.destroy(b);
}
