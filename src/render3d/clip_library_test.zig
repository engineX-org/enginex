const anim = @import("anim.zig");
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const camera3d = @import("../camera3d.zig");
const clip_library = @import("clip_library.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const log = @import("../log.zig");
const morph = @import("morph.zig");
const render = @import("render.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const dt: f32 = 1.0 / 60.0;
const Rows = anim.Rows;

const root = "src/testdata/models";

const Env = struct {
    loaded: *Assets,
    link: ecs.RunLink,

    fn begin(o: struct { io: ?fileio.AssetIo = null }) !Env {
        const loaded = try Assets.create(.{ .gpa = std.testing.allocator, .io = o.io });
        loaded.files.setRoot(root);
        return .{ .loaded = loaded, .link = .{ .gpa = std.testing.allocator, .assets = loaded } };
    }

    fn end(e: *Env) void {
        e.link.deinit();
        e.loaded.destroy();
    }
};

fn newWorld(w: *ecs.World, link: *ecs.RunLink) !void {
    w.* = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = link });
    tr.install3D(w);
    camera3d.install(w);
    render.install(w);
}

fn spawn(w: *ecs.World, mesh: []const u8, libraries: []const []const u8, clip: []const u8) ecs.Entity {
    return w.spawn(.{
        tr.Transform3D{},
        comps.Mesh3D{ .mesh = mesh },
        anim.Animator3D{ .clip = clip, .libraries = libraries },
        morph.MorphWeights{},
        tr.PrevTransform3D{},
    });
}

fn animator(w: *ecs.World, e: ecs.Entity) *anim.Animator3D {
    return w.get(anim.Animator3D, e).?;
}

fn modelOf(w: *ecs.World, e: ecs.Entity) *const assets.Model {
    return &Assets.of(w).?.models.get(w.get(comps.Mesh3D, e).?.rt.asset).model;
}

fn palette(w: *ecs.World, e: ecs.Entity) []const Rows {
    return anim.FramePalettes.of(w).current(animator(w, e)).?;
}

fn contains(hay: []const u8, needle: []const u8) bool {
    return std.mem.find(u8, hay, needle) != null;
}

fn same(a: []const Rows, b: []const Rows) bool {
    return std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
}

const lib = [_][]const u8{"lib_clips.glb"};

test "render3d: a clip of a library file gives the palettes of the same clip in the mesh's own file, whatever the order of the joints" {
    var env = try Env.begin(.{});
    defer env.end();
    for ([_][]const u8{ "Walk-loop", "Wave" }) |clip| {
        var w: ecs.World = undefined;
        try newWorld(&w, &env.link);
        defer w.deinit();
        const shared = spawn(&w, "lib_mesh.glb", &lib, clip);
        const own = spawn(&w, "lib_inline.glb", &.{}, clip);
        var moved = false;
        var first: [3]Rows = undefined;
        for (0..50) |i| {
            w.update(dt);
            try std.testing.expectEqualStrings(clip, animator(&w, shared).currentName(modelOf(&w, shared)));
            const a = palette(&w, shared);
            try std.testing.expect(same(a, palette(&w, own)));
            if (i == 0) @memcpy(&first, a);
            if (!same(a, &first)) moved = true;
        }
        try std.testing.expect(moved);
    }
}

fn restPose(p: []const Rows) bool {
    for (p) |rows| for (rows, anim.identity_rows) |x, y| if (@abs(x - y) > 2e-3) return false;
    return true;
}

test "render3d: a channel of a joint the skeleton lacks is dropped with one warning, the rest of the clip plays and the joint stays at rest" {
    var env = try Env.begin(.{});
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, &env.link);
    defer w.deinit();
    const prop = spawn(&w, "lib_mesh_b.glb", &.{"lib_clips_prop.glb"}, "Walk-loop");
    const plain = spawn(&w, "lib_mesh_b.glb", &lib, "Walk-loop");
    const hold = spawn(&w, "lib_mesh_b.glb", &.{"lib_clips_prop.glb"}, "Hold");
    var moved = false;
    for (0..40) |_| {
        w.update(dt);
        try std.testing.expect(same(palette(&w, prop), palette(&w, plain)));
        if (!restPose(palette(&w, prop))) moved = true;
    }
    try std.testing.expect(moved);
    try std.testing.expectEqual(@as(u32, 1), env.loaded.clips.stats.notes);
    try std.testing.expect(contains(env.loaded.clips.lastMessage(&.{"lib_clips_prop.glb"}), "'Prop'"));
    try std.testing.expect(contains(env.loaded.clips.lastMessage(&.{"lib_clips_prop.glb"}), "lib_clips_prop.glb"));
    try std.testing.expect(contains(env.loaded.clips.lastMessage(&.{"lib_clips_prop.glb"}), "lib_mesh_b.glb"));
    try std.testing.expectEqualStrings("Hold", animator(&w, hold).currentName(modelOf(&w, hold)));
    try std.testing.expect(restPose(palette(&w, hold)));
    for (0..60) |_| w.update(dt);
    try std.testing.expectEqual(@as(u32, 1), env.loaded.clips.stats.notes);

    const renamed = spawn(&w, "lib_mesh_b.glb", &.{"lib_clips_renamed.glb"}, "Sway");
    animator(&w, renamed).playLoop("Sway", 0);
    const walker = spawn(&w, "lib_mesh_b.glb", &.{"lib_clips_renamed.glb"}, "Walk-loop");
    for (0..20) |_| {
        w.update(dt);
        try std.testing.expect(restPose(palette(&w, renamed)));
    }
    try std.testing.expect(!restPose(palette(&w, walker)));
    try std.testing.expect(contains(env.loaded.clips.lastMessage(&.{"lib_clips_renamed.glb"}), "'Spine.001'"));
    try std.testing.expectEqual(@as(u32, 2), env.loaded.clips.stats.notes);
}

test "render3d: a library for another rig is refused, says why, and the model keeps its own clips" {
    var env = try Env.begin(.{});
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, &env.link);
    defer w.deinit();
    const other = spawn(&w, "lib_mesh.glb", &.{"lib_other_rig.glb"}, "Walk-loop");
    for (0..3) |_| w.update(dt);
    try std.testing.expect(contains(env.loaded.clips.lastMessage(&.{"lib_other_rig.glb"}), "lib_other_rig.glb does not fit lib_mesh.glb"));
    try std.testing.expect(contains(env.loaded.clips.lastMessage(&.{"lib_other_rig.glb"}), "root joint 'Hip'"));
    try std.testing.expect(contains(env.loaded.clips.lastMessage(&.{"lib_other_rig.glb"}), "0 of the 3"));
    try std.testing.expectEqualStrings("", animator(&w, other).currentName(modelOf(&w, other)));
    animator(&w, other).play("Sway", 0);
    for (0..3) |_| w.update(dt);
    try std.testing.expectEqualStrings("Sway", animator(&w, other).currentName(modelOf(&w, other)));
    const refused = env.loaded.clips.stats.notes;
    for (0..30) |_| w.update(dt);
    try std.testing.expectEqual(refused, env.loaded.clips.stats.notes);
}

test "render3d: the unnamed clips of a library take the names the model's own unnamed clips take" {
    var env = try Env.begin(.{});
    defer env.end();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const names = env.loaded.clips.clipNames(arena.allocator(), "node_clips.glb");
    try std.testing.expectEqual(@as(usize, 3), names.len);
    for (names, [_][]const u8{ "node_clips_1", "node_clips_0", "node_clips_2" }) |got, want| try std.testing.expectEqualStrings(want, got);
}

test "render3d: two meshes with the same rig in different files share one baked clip" {
    var env = try Env.begin(.{});
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, &env.link);
    defer w.deinit();
    const a = spawn(&w, "lib_mesh.glb", &lib, "Walk-loop");
    const b = spawn(&w, "lib_mesh_b.glb", &lib, "Walk-loop");
    const c = spawn(&w, "lib_mesh_b.glb", &lib, "Wave");
    for (0..5) |_| w.update(dt);
    try std.testing.expectEqual(@as(u32, 1), env.loaded.clips.stats.parsed);
    try std.testing.expectEqual(@as(u32, 1), env.loaded.clips.stats.bakes);
    try std.testing.expectEqual(@as(u32, 3), env.loaded.clips.stats.baked_clips);
    try std.testing.expectEqual(@as(u32, 2), env.loaded.clips.stats.sets);
    const sa = anim.setOf(animator(&w, a), modelOf(&w, a)).?;
    const sb = anim.setOf(animator(&w, b), modelOf(&w, b)).?;
    const sc = anim.setOf(animator(&w, c), modelOf(&w, c)).?;
    try std.testing.expect(sb == sc);
    const walk = sa.indexOf("Walk-loop").?;
    try std.testing.expect(sa.clips[walk].baked.samples.ptr == sb.clips[sb.indexOf("Walk-loop").?].baked.samples.ptr);
    try std.testing.expect(!same(palette(&w, a), palette(&w, c)));
    log.debug("clip library: {d} baked clips, {d} bytes, shared by 2 models; without sharing {d} bytes; keyframes kept {d} bytes\n", .{
        env.loaded.clips.stats.baked_clips,
        env.loaded.clips.stats.baked_bytes,
        env.loaded.clips.stats.baked_bytes * 2,
        env.loaded.clips.stats.source_bytes,
    });
}

test "render3d: the model's own clips win a name, then the libraries in list order, and the first clash says so once" {
    var env = try Env.begin(.{});
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, &env.link);
    defer w.deinit();
    const own = spawn(&w, "lib_mesh.glb", &lib, "Sway");
    const again = spawn(&w, "lib_mesh.glb", &lib, "Sway");
    const inline_ref = spawn(&w, "lib_inline.glb", &.{}, "Sway");
    const first = spawn(&w, "lib_mesh_b.glb", &.{ "lib_clips.glb", "lib_mesh.glb" }, "Sway");
    const second = spawn(&w, "lib_mesh_b.glb", &.{ "lib_mesh.glb", "lib_clips.glb" }, "Sway");
    const only_lib = spawn(&w, "lib_mesh_b.glb", &lib, "Sway");
    for (0..20) |_| w.update(dt);
    try std.testing.expect(same(palette(&w, own), palette(&w, inline_ref)));
    try std.testing.expect(same(palette(&w, again), palette(&w, inline_ref)));
    try std.testing.expect(same(palette(&w, first), palette(&w, only_lib)));
    try std.testing.expect(!same(palette(&w, first), palette(&w, second)));
    try std.testing.expect(same(palette(&w, second), palette(&w, inline_ref)));
    const m = modelOf(&w, own);
    const set = anim.setOf(animator(&w, own), m).?;
    try std.testing.expectEqual(@as(usize, m.clips.len + 2), set.clips.len);
    try std.testing.expectEqual(@as(usize, 0), set.indexOf("Sway").?);
    try std.testing.expectEqualStrings("", set.origin[0]);
    try std.testing.expectEqualStrings("lib_clips.glb", set.origin[set.indexOf("Walk-loop").?]);
    try std.testing.expectEqual(@as(u32, 3), env.loaded.clips.stats.notes);
}

test "render3d: a weights channel of a library clip moves the targets of a mesh that has the same ones, and is dropped for another" {
    var env = try Env.begin(.{});
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, &env.link);
    defer w.deinit();
    const own = spawn(&w, "morph_skinned.glb", &.{}, "Curl");
    const unnamed = spawn(&w, "lib_morph_mesh.glb", &.{"morph_skinned.glb"}, "Curl");
    const named = spawn(&w, "lib_morph_mesh_named.glb", &.{"lib_morph_clips_named.glb"}, "Curl");
    const mismatch = spawn(&w, "lib_morph_mesh_other.glb", &.{"lib_morph_clips_named.glb"}, "Curl");
    const before = env.loaded.clips.stats.notes;
    for (0..40) |_| w.update(dt);
    const want = w.get(morph.MorphWeights, own).?.weights[0];
    try std.testing.expect(want > 0.3);
    try std.testing.expectEqual(want, w.get(morph.MorphWeights, unnamed).?.weights[0]);
    try std.testing.expectEqual(want, w.get(morph.MorphWeights, named).?.weights[0]);
    try std.testing.expectEqual(@as(f32, 0), w.get(morph.MorphWeights, mismatch).?.weights[0]);
    try std.testing.expectEqual(before + 1, env.loaded.clips.stats.notes);
    try std.testing.expect(contains(env.loaded.clips.lastMessage(&.{"lib_morph_clips_named.glb"}), "weights"));
    try std.testing.expect(same(palette(&w, own), palette(&w, mismatch)));
}

const Files = struct {
    mesh: []u8,
    lib: []u8,
    fallback: fileio.AssetFiles,
    reads: u32 = 0,

    fn read(ctx: ?*anyopaque, rel: []const u8) ?[]u8 {
        const f: *Files = @ptrCast(@alignCast(ctx.?));
        f.reads += 1;
        if (std.mem.eql(u8, rel, "mesh.glb")) return fileio.alloc.dupe(u8, f.mesh) catch null;
        if (std.mem.eql(u8, rel, "lib.glb")) return fileio.alloc.dupe(u8, f.lib) catch null;
        return f.fallback.read(rel);
    }

    fn size(ctx: ?*anyopaque, rel: []const u8) ?u64 {
        const f: *Files = @ptrCast(@alignCast(ctx.?));
        if (std.mem.eql(u8, rel, "mesh.glb")) return f.mesh.len;
        if (std.mem.eql(u8, rel, "lib.glb")) return f.lib.len;
        return f.fallback.size(rel);
    }

    fn open(ctx: ?*anyopaque, rel: []const u8) ?*anyopaque {
        const f: *Files = @ptrCast(@alignCast(ctx.?));
        if (std.mem.eql(u8, rel, "mesh.glb")) return @ptrCast(&f.mesh);
        if (std.mem.eql(u8, rel, "lib.glb")) return @ptrCast(&f.lib);
        return null;
    }

    fn readAt(_: ?*anyopaque, file: *anyopaque, offset: u64, out: []u8) usize {
        const bytes: *const []u8 = @ptrCast(@alignCast(file));
        return fileio.copyAt(bytes.*, offset, out);
    }
};

fn fixture(name: []const u8) ![]u8 {
    var buf: [128]u8 = undefined;
    const p = try std.mem.printSentinel(&buf, "src/testdata/models/{s}", .{name}, 0);
    return fileio.readFile(p) orelse error.SkipZigTest;
}

test "render3d: a library file that changes is baked again for the entities that play it, and they keep their place" {
    var files: Files = .{ .mesh = try fixture("lib_mesh_b.glb"), .lib = try fixture("lib_clips.glb"), .fallback = .{} };
    defer fileio.alloc.free(files.mesh);
    defer fileio.alloc.free(files.lib);
    files.fallback.setRoot(root);
    var env = try Env.begin(.{ .io = .{ .ctx = &files, .read = Files.read, .size = Files.size, .open = Files.open, .readAt = Files.readAt } });
    defer env.end();
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    env.link.gfx = gx;
    gx.hot_reload = true;

    var w: ecs.World = undefined;
    try newWorld(&w, &env.link);
    defer w.deinit();
    const e = spawn(&w, "mesh.glb", &.{"lib.glb"}, "Sway");
    const wide = spawn(&w, "lib_mesh_b.glb", &lib, "Sway");
    const narrow = spawn(&w, "lib_mesh_b.glb", &.{"lib_mesh.glb"}, "Sway");
    for ([_]ecs.Entity{ e, wide, narrow }) |x| animator(&w, x).playLoop("Sway", 0);
    for (0..20) |_| {
        w.update(dt);
        try std.testing.expect(same(palette(&w, e), palette(&w, wide)));
    }
    try std.testing.expect(!same(palette(&w, e), palette(&w, narrow)));
    const parsed = env.loaded.clips.stats.parsed;
    fileio.alloc.free(files.lib);
    files.lib = try fixture("lib_mesh.glb");
    var ticks: u32 = 0;
    while (env.loaded.clips.stats.parsed == parsed) : (ticks += 1) {
        try std.testing.expect(ticks < 130);
        w.update(dt);
    }
    var apart = false;
    for (0..10) |_| {
        w.update(dt);
        try std.testing.expectEqualStrings("Sway", animator(&w, e).currentName(modelOf(&w, e)));
        try std.testing.expectEqual(animator(&w, narrow).cur.time, animator(&w, e).cur.time);
        try std.testing.expect(same(palette(&w, e), palette(&w, narrow)));
        if (!same(palette(&w, e), palette(&w, wide))) apart = true;
    }
    try std.testing.expect(apart);
}

test "render3d: an untouched library file is not read again, whatever the number of ticks" {
    var files: Files = .{ .mesh = try fixture("lib_mesh_b.glb"), .lib = try fixture("lib_clips.glb"), .fallback = .{} };
    defer fileio.alloc.free(files.mesh);
    defer fileio.alloc.free(files.lib);
    files.fallback.setRoot(root);
    var env = try Env.begin(.{ .io = .{ .ctx = &files, .read = Files.read, .size = Files.size, .open = Files.open, .readAt = Files.readAt } });
    defer env.end();
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    env.link.gfx = gx;
    gx.hot_reload = true;

    var w: ecs.World = undefined;
    try newWorld(&w, &env.link);
    defer w.deinit();
    const e = spawn(&w, "mesh.glb", &.{"lib.glb"}, "Sway");
    for (0..5) |_| w.update(dt);
    try std.testing.expectEqualStrings("Sway", animator(&w, e).currentName(modelOf(&w, e)));
    const reads = files.reads;
    const parsed = env.loaded.clips.stats.parsed;
    for (0..300) |_| w.update(dt);
    try std.testing.expectEqual(reads, files.reads);
    try std.testing.expectEqual(parsed, env.loaded.clips.stats.parsed);
    try std.testing.expect(!env.loaded.clips.reloadChanged());
    try std.testing.expectEqual(reads, files.reads);
}

test "render3d: a model that loads and unloads 100 times with a library leaves no set, no bake and no retired file" {
    var env = try Env.begin(.{});
    defer env.end();
    for (0..100) |_| {
        const a = try env.loaded.models.load(null, "lib_mesh.glb");
        const b = try env.loaded.models.load(null, "lib_mesh_b.glb");
        const sa = env.loaded.clips.resolve(&env.loaded.models.get(a).model, &lib).?;
        _ = env.loaded.clips.resolve(&env.loaded.models.get(b).model, &lib).?;
        try std.testing.expectEqual(@as(usize, 3), sa.clips.len);
        try std.testing.expectEqual(@as(usize, 2), env.loaded.clips.live().sets);
        try std.testing.expectEqual(@as(usize, 1), env.loaded.clips.live().bakes);
        env.loaded.models.unload(a);
        try std.testing.expectEqual(@as(usize, 1), env.loaded.clips.live().sets);
        try std.testing.expectEqual(@as(usize, 1), env.loaded.clips.live().bakes);
        env.loaded.models.unload(b);
        try std.testing.expectEqual(@as(usize, 0), env.loaded.clips.live().sets);
        try std.testing.expectEqual(@as(usize, 0), env.loaded.clips.live().bakes);
    }
    try std.testing.expectEqual(@as(u32, 1), env.loaded.clips.stats.parsed);
    try std.testing.expectEqual(@as(u32, 100), env.loaded.clips.stats.bakes);

    const h = try env.loaded.models.load(null, "lib_mesh.glb");
    const set = env.loaded.clips.resolve(&env.loaded.models.get(h).model, &lib).?;
    try std.testing.expectEqual(@as(usize, 3), set.clips.len);
    try std.testing.expect(env.loaded.clips.reload("lib_clips.glb"));
    try std.testing.expectEqual(@as(usize, 1), env.loaded.clips.live().retired);
    try std.testing.expectEqual(@as(usize, 1), env.loaded.clips.live().sets);
    env.loaded.models.unload(h);
    try std.testing.expectEqual(@as(usize, 0), env.loaded.clips.live().retired);
    try std.testing.expectEqual(@as(usize, 0), env.loaded.clips.live().sets);
    try std.testing.expectEqual(@as(usize, 0), env.loaded.clips.live().bakes);
}
