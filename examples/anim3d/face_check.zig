//! Rendered check of the face targets of the human character: `--face-check [--face-mutation=ignore|stray]`, needs a window and a GPU.
//! The sun casts no shadows here: the check is about which pixels the morph changes, and a moved jaw would also change the shadow it throws on the neck and collar, far outside the vertices it moves. Shadows of morphed meshes are checked in test-hero3d-morph.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const game_mod = @import("game.zig");

const gfx = e.gfx;
const render3d = e.render3d;
const Vec3 = e.math3d.Vec3;
const Mat4 = e.math3d.Mat4;
const Game = game_mod.Game;

pub const shot_size = e.math.Size{ .w = 1920, .h = 1080 };

pub const Mutation = enum { none, ignore, stray };

const Case = struct {
    name: []const u8,
    targets: []const []const u8,
};

const cases = [_]Case{
    .{ .name = "jaw open", .targets = &.{"jawOpen"} },
    .{ .name = "brows up", .targets = &.{"browInnerUp"} },
    .{ .name = "mouth funnel", .targets = &.{"mouthFunnel"} },
};
const max_targets = 2;
const stray_shift: f32 = 0.01;
const first_case_at = 30;
const case_len = 12;
const diff_min: i32 = 24;
const margin = 14;
const moved_min: f32 = 0.0005;
const min_inside_1080 = 40;
const max_outside = 16;
const png_off = "zig-out/face_off.png";
const png_off_again = "zig-out/face_off_again.png";
const png_cases = [cases.len][:0]const u8{ "zig-out/face_0.png", "zig-out/face_1.png", "zig-out/face_2.png" };

const Rect = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

pub const Check = struct {
    mutation: Mutation = .none,
    t0: u32 = 0,
    failed: bool = false,
    ready: bool = false,
    idx: [cases.len][max_targets]u32 = undefined,
    vp: Mat4 = Mat4.identity,
    reach: [cases.len]Rect = undefined,
    box: [cases.len][2]Vec3 = undefined,

    pub fn step(self: *Check, gx: *gfx.Gfx, g: *Game, frames: u32, tick_count: u32) ?u8 {
        if (tick_count < 5 or frames < 4) return null;
        if (self.t0 == 0) self.t0 = frames;
        const k = frames - self.t0;
        if (g.human.isNull()) return self.bail("the scene has no human");
        const mr = g.world.get(render3d.Mesh3D, g.human).?;
        if (mr.rt.asset == render3d.assets.invalid) return if (k > 60) self.bail("the human model did not load") else null;
        if (!self.ready) {
            if (!self.setup(g, mr)) return 1;
            self.ready = true;
        }
        const mw = g.world.get(render3d.MorphWeights, g.human).?;
        mw.weights = @splat(0);
        var active: ?usize = null;
        for (0..cases.len) |c| {
            const at = first_case_at + c * case_len;
            if (k >= at and k < at + case_len) active = c;
            if (k == at + case_len / 2) {
                self.vp = render3d.render.frame.vp;
                gx.requestScreenshot(png_cases[c]);
            }
        }
        if (active) |c| if (self.mutation != .ignore) {
            for (self.idx[c][0..cases[c].targets.len]) |i| mw.weights[i] = 1;
        };
        g.world.get(e.transform.Transform3D, g.human).?.pos.x = if (self.mutation == .stray and active != null) stray_shift else 0;
        const end = first_case_at + cases.len * case_len;
        switch (k) {
            first_case_at - 6 => gx.requestScreenshot(png_off),
            end + 4 => gx.requestScreenshot(png_off_again),
            else => {},
        }
        if (k == end + 16) return self.evaluate(g);
        return null;
    }

    fn bail(self: *Check, msg: []const u8) u8 {
        self.fail("{s}", .{msg});
        return 1;
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("anim3d: FAIL " ++ fmt ++ "\n", args);
        self.failed = true;
    }

    fn failSetup(self: *Check, msg: []const u8) bool {
        self.fail("{s}", .{msg});
        return false;
    }

    fn setup(self: *Check, g: *Game, mr: *const render3d.Mesh3D) bool {
        const loaded = e.Assets.of(g.world).?;
        const md = &loaded.models.get(mr.rt.asset).model;
        const names = targetNames(&loaded.files, mr.mesh) orelse {
            self.fail("cannot read the target names of the model", .{});
            return false;
        };
        defer names.deinit();
        for (cases, 0..) |cs, c| {
            for (cs.targets, 0..) |t, i| {
                self.idx[c][i] = for (names.list, 0..) |n, j| {
                    if (std.mem.eql(u8, n, t)) break @intCast(j);
                } else {
                    self.fail("the model has no target {s}", .{t});
                    return false;
                };
            }
            self.box[c] = movedBox(md, self.idx[c][0..cs.targets.len]);
            log.debug("anim3d: face check: {s}: target {d}, moved box ({d:.3},{d:.3},{d:.3})-({d:.3},{d:.3},{d:.3})\n", .{ cs.name, self.idx[c][0], self.box[c][0].x, self.box[c][0].y, self.box[c][0].z, self.box[c][1].x, self.box[c][1].y, self.box[c][1].z });
        }
        const sun = Game.byName(g.world, "sun") orelse return self.failSetup("the scene has no sun");
        (g.world.get(render3d.DirectionalLight3D, sun) orelse return self.failSetup("the sun has no light")).cast_shadows = false;
        const xf = g.world.get(e.transform.Transform3D, g.human).?;
        xf.pos = .{};
        xf.rot = e.math3d.Quat.identity;
        g.world.get(e.transform.Transform3D, g.hero).?.pos = .{ .x = -15 };
        const an = g.world.get(render3d.Animator3D, g.human).?;
        an.playLoop(game_mod.human_idle_clip, 0);
        an.paused = true;
        g.talking = false;
        const orbit = g.orbit();
        orbit.target = g.human;
        orbit.pivot_offset = .{ .y = 0.9 };
        orbit.distance = 3.0;
        orbit.pitch = 0.1;
        orbit.yaw = 0;
        return true;
    }

    fn evaluate(self: *Check, g: *Game) u8 {
        _ = g;
        var paths: [cases.len + 2][:0]const u8 = undefined;
        paths[0] = png_off;
        paths[1] = png_off_again;
        for (png_cases, 0..) |p, i| paths[2 + i] = p;
        var imgs: [cases.len + 2]gfx.Rgba = undefined;
        var n_read: usize = 0;
        defer for (imgs[0..n_read]) |im| im.deinit();
        for (paths) |p| {
            imgs[n_read] = gfx.readImageFile(p) orelse {
                self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{p});
                return 1;
            };
            n_read += 1;
        }
        for (imgs[1..]) |im| if (im.w != imgs[0].w or im.h != imgs[0].h) {
            self.fail("the shots differ in size", .{});
            return 1;
        };
        const off = imgs[0];
        const still = countDiff(off, imgs[1], null);
        log.debug("anim3d: face check: two shots with every target off differ in {d} pixels\n", .{still.inside + still.outside});
        if (still.inside + still.outside != 0) self.fail("the render of the same state is not stable", .{});
        for (cases, 0..) |cs, c| {
            const r = projectBox(self.vp, off, self.box[c]);
            const d = countDiff(off, imgs[2 + c], r);
            log.debug("anim3d: face check: {s}: {d} pixels differ inside the area of the moved vertices ({d},{d})-({d},{d}), {d} outside (last at {d},{d})\n", .{ cs.name, d.inside, r.x0, r.y0, r.x1, r.y1, d.outside, d.ox, d.oy });
            const scale = @as(f32, @floatFromInt(off.h)) / 1080.0;
            const min_inside: u32 = @intFromFloat(min_inside_1080 * scale * scale);
            if (d.inside < min_inside) self.fail("{s}: only {d} pixels changed where the target moves the face (at least {d})", .{ cs.name, d.inside, min_inside });
            if (d.outside > max_outside) self.fail("{s}: {d} pixels changed outside the face area (at most {d})", .{ cs.name, d.outside, max_outside });
            const body_h: i32 = @intCast(off.h);
            if (r.y1 - r.y0 > @divTrunc(body_h, 4)) self.fail("{s}: the area of the moved vertices is {d} pixels high, a quarter of the picture is {d}", .{ cs.name, r.y1 - r.y0, @divTrunc(body_h, 4) });
        }
        return if (self.failed) 1 else 0;
    }
};

const Counts = struct { inside: u32 = 0, outside: u32 = 0, ox: i32 = 0, oy: i32 = 0 };

fn countDiff(a: gfx.Rgba, b: gfx.Rgba, area: ?Rect) Counts {
    var out: Counts = .{};
    var y: usize = 0;
    while (y < a.h) : (y += 1) {
        var x: usize = 0;
        while (x < a.w) : (x += 1) {
            const o = (y * a.w + x) * 4;
            var d: i32 = 0;
            for (0..3) |ch| d += @intCast(@abs(@as(i32, a.px[o + ch]) - @as(i32, b.px[o + ch])));
            if (d < diff_min) continue;
            const in = if (area) |r| @as(i32, @intCast(x)) >= r.x0 and @as(i32, @intCast(x)) <= r.x1 and @as(i32, @intCast(y)) >= r.y0 and @as(i32, @intCast(y)) <= r.y1 else false;
            if (in) out.inside += 1 else {
                out.outside += 1;
                out.ox = @intCast(x);
                out.oy = @intCast(y);
            }
        }
    }
    return out;
}

fn projectBox(vp: Mat4, img: gfx.Rgba, box: [2]Vec3) Rect {
    var r: Rect = .{ .x0 = std.math.maxInt(i32), .y0 = std.math.maxInt(i32), .x1 = std.math.minInt(i32), .y1 = std.math.minInt(i32) };
    for (0..8) |i| {
        const p = Vec3.v(
            if (i & 1 == 0) box[0].x else box[1].x,
            if (i & 2 == 0) box[0].y else box[1].y,
            if (i & 4 == 0) box[0].z else box[1].z,
        );
        const clip = vp.transform4(p);
        const x: i32 = @intFromFloat((clip.x / clip.w * 0.5 + 0.5) * @as(f32, @floatFromInt(img.w)));
        const y: i32 = @intFromFloat((1 - (clip.y / clip.w * 0.5 + 0.5)) * @as(f32, @floatFromInt(img.h)));
        r.x0 = @min(r.x0, x - margin);
        r.y0 = @min(r.y0, y - margin);
        r.x1 = @max(r.x1, x + margin);
        r.y1 = @max(r.y1, y + margin);
    }
    return r;
}

fn movedBox(md: *const render3d.model.Model, targets: []const u32) [2]Vec3 {
    var lo = Vec3.v(1e9, 1e9, 1e9);
    var hi = Vec3.v(-1e9, -1e9, -1e9);
    for (md.meshes) |mesh| {
        const mo = mesh.morph orelse continue;
        for (mesh.vertices, 0..) |v, vi| {
            for (mo.entries[mo.offsets[vi]..mo.offsets[vi + 1]]) |en| {
                for (targets) |t| if (en.target == t and Vec3.v(en.dpos[0], en.dpos[1], en.dpos[2]).length() >= moved_min) {
                    const rest = Vec3.v(v.pos[0], v.pos[1], v.pos[2]);
                    const moved = rest.add(Vec3.v(en.dpos[0], en.dpos[1], en.dpos[2]));
                    for ([_]Vec3{ rest, moved }) |p| {
                        lo = Vec3.v(@min(lo.x, p.x), @min(lo.y, p.y), @min(lo.z, p.z));
                        hi = Vec3.v(@max(hi.x, p.x), @max(hi.y, p.y), @max(hi.z, p.z));
                    }
                };
            }
        }
    }
    return .{ lo, hi };
}

const Names = struct {
    list: []const []const u8,
    storage: []u8,

    fn deinit(n: Names) void {
        e.fileio.alloc.free(n.list);
        e.fileio.alloc.free(n.storage);
    }
};

fn targetNames(files: *const e.fileio.AssetFiles, model_file: []const u8) ?Names {
    var buf: [256]u8 = undefined;
    const p = files.path(&buf, model_file);
    const data = e.fileio.readFile(p) orelse return null;
    defer e.fileio.alloc.free(data);
    if (data.len < 20) return null;
    const n = std.mem.readInt(u32, data[12..16], .little);
    // zlinter-disable-next-line field_naming - the glTF file format fixes the key names
    const Doc = struct { meshes: []const struct { extras: ?struct { targetNames: ?[]const []const u8 = null } = null } };
    const parsed = std.json.parseFromSlice(Doc, e.fileio.alloc, data[20 .. 20 + n], .{ .ignore_unknown_fields = true }) catch return null;
    defer parsed.deinit();
    for (parsed.value.meshes) |mesh| {
        const ex = mesh.extras orelse continue;
        const names = ex.targetNames orelse continue;
        var total: usize = 0;
        for (names) |s| total += s.len;
        const storage = e.fileio.alloc.alloc(u8, total) catch return null;
        const list = e.fileio.alloc.alloc([]const u8, names.len) catch return null;
        var at: usize = 0;
        for (names, 0..) |s, i| {
            @memcpy(storage[at .. at + s.len], s);
            list[i] = storage[at .. at + s.len];
            at += s.len;
        }
        return .{ .list = list, .storage = storage };
    }
    return null;
}
