//! The Bone Map panel: the humanoid roles of the selected entity's model, or of a clip library its
//! `Animator3D` names, and the joint each role maps to.
//!
//! Every change is one undo step of the document (`bonemap_edit`). Save writes the `.bonemap` beside the
//! model in the form `humanoid.write` gives it, bakes the clips retargeted with it again and builds the
//! edited scene again. A running game always runs the saved file, never unsaved edits.
//!
//! A joint the rig no longer has. When an entry names a joint that is gone, as after a model came back
//! with the joint renamed, the Issues column offers to rename it to a joint of the rig or to drop it.
//! Both also change the masks of the graph files and the scene and prefab files (`JointAttachment`,
//! `IkRig`) that name it, write the map and those files at once, and are one undo step. A drop asks
//! first when such a file names the joint. The line beside Save names the files written.
//!
//! Preview. A clip of a library is retargeted to the model with the maps as edited and shown on the
//! model at the time of the slider. Nothing an `Animator3D` plays is touched: the pose goes back when the
//! preview ends, the panel closes or another entity is selected.
//!
//! A scripted session or a test finds every widget by name: `rect("save")` is where it was drawn in
//! the last frame.
const clip_library = @import("../render3d/clip_library.zig");
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const glue = @import("../render3d/retarget.zig");
const graph = @import("../anim/graph.zig");
const hum = @import("../anim/humanoid.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const model_mod = @import("../render3d/model.zig");
const pose_mod = @import("../anim/pose.zig");
const render3d_anim = @import("../render3d/anim.zig");
const render3d_assets = @import("../render3d/assets.zig");
const render3d_attach = @import("../render3d/attach.zig");
const render3d_comps = @import("../render3d/components.zig");
const rt = @import("../anim/retarget.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const transform = @import("../transform.zig");
const c = ig.c;
const bonemap_edit = @import("bonemap_edit.zig");
const Console = @import("console.zig").Console;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const widgets = @import("widgets.zig");

const Doc = doc_mod.Doc;
const Vec3 = m3.Vec3;
const Color = m.Color;
pub const Role = hum.Role;
const Rows = pose_mod.Rows;
const Model = model_mod.Model;
pub const Edit = bonemap_edit.Edit;

pub const col_selected: Color = .rgb(1, 0.95, 0.1);
pub const col_left: Color = .rgb(0.25, 0.6, 1);
pub const col_right: Color = .rgb(1, 0.35, 0.25);
pub const col_centre: Color = .rgb(0.4, 1, 0.5);
pub const col_bone: Color = .rgb(0.8, 0.8, 0.85);

/// The size of a marker as a part of the height of the rig.
pub const marker_part: f32 = 0.02;

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const accent = ig.v4(1.0, 0.82, 0.35, 1.0);
const red = ig.v4(1.0, 0.45, 0.4, 1.0);
const max_targets = 9;
const max_libraries = 32;

const Group = struct { title: [:0]const u8, first: Role, last: Role };

pub const groups = [_]Group{
    .{ .title = "Body", .first = .root, .last = .eye_r },
    .{ .title = "Left arm", .first = .shoulder_l, .last = .hand_l },
    .{ .title = "Left hand", .first = .thumb_metacarpal_l, .last = .little_distal_l },
    .{ .title = "Left leg", .first = .upper_leg_l, .last = .toes_l },
    .{ .title = "Right arm", .first = .shoulder_r, .last = .hand_r },
    .{ .title = "Right hand", .first = .thumb_metacarpal_r, .last = .little_distal_r },
    .{ .title = "Right leg", .first = .upper_leg_r, .last = .toes_r },
};

pub const ProblemKind = enum { unknown_joint, repeated, wrong_side, not_in_chain, missing_required };

pub const Problem = struct { kind: ProblemKind, role: Role, joint: [48]u8 = @splat(0), len: u8 = 0 };

pub const Shown = struct {
    draws: u32 = 0,
    joints: usize = 0,
    mapped: usize = 0,
    scheme: hum.Scheme = .generic,
    /// A clip is shown on the model, and its length in seconds.
    previewing: bool = false,
    duration: f32 = 0,
    markers: usize = 0,
};

const View = struct {
    names: []const []const u8,
    rig: rt.Rig,
    depth: []const u8,
    guess: hum.BoneMap,
    current: hum.Resolved,
    height: f32,
};

const Cache = struct {
    arena: ?std.heap.ArenaAllocator = null,
    key: u64 = 0,
    view: ?View = null,
    files_key: u64 = 0,
    files: std.ArrayList([]u8) = .empty,
    clips_key: u64 = 0,
    clips_arena: ?std.heap.ArenaAllocator = null,
    clips: []const []const u8 = &.{},
    preview_key: u64 = 0,
    preview: ?clip_library.Preview = null,
};

const DropAsked = struct {
    joint: [48]u8 = undefined,
    joint_len: usize = 0,
    files: [400]u8 = undefined,
    files_len: usize = 0,
    skipped: [400]u8 = undefined,
    skipped_len: usize = 0,
};

const Backup = struct { entity: ecs.Entity, reloads: u32, rows: []Rows };

const Ui = @This();

asset: [160]u8 = undefined,
asset_len: usize = 0,
path: [176]u8 = undefined,
path_len: usize = 0,
target: usize = 0,
role: ?Role = null,
scroll_role: bool = false,
scroll_joint: bool = false,
filter: [48:0]u8 = @splat(0),
show_all: bool = false,
library: [160]u8 = undefined,
library_len: usize = 0,
clip: [64]u8 = undefined,
clip_len: usize = 0,
time: f32 = 0,
playing: bool = false,
w: widgets.State = .{},
load_failed: bool = false,
save_asked: bool = false,
revert_asked: bool = false,
drop_asked: ?DropAsked = null,
status: [200]u8 = undefined,
status_len: usize = 0,
problem_buf: [hum.max_issues + Role.count]Problem = undefined,
problem_n: usize = 0,
cache: Cache = .{},
backup: ?Backup = null,
seen_frame: i32 = -10,
shown: Shown = .{},
/// Where the panel reports what it could not do. It must outlive the panel.
console: *Console,

pub fn reset(ui: *Ui) void {
    if (ui.cache.arena) |*a| a.deinit();
    if (ui.cache.clips_arena) |*a| a.deinit();
    if (ui.cache.preview) |*p| p.deinit();
    for (ui.cache.files.items) |f| fileio.alloc.free(f);
    ui.cache.files.deinit(fileio.alloc);
    if (ui.backup) |b| fileio.alloc.free(b.rows);
    const con = ui.console;
    ui.* = .{ .console = con };
}

/// Follows a model file the editor moved, with the bone map next to it, and closes the map when the
/// model was deleted.
pub fn pathChanged(ui: *Ui, change: doc_mod.PathChange) void {
    var buf: [1024]u8 = undefined;
    const now = change.move.apply(&buf, ui.openAsset()) orelse return;
    const n = if (change.gone) 0 else @min(now.len, ui.asset.len);
    @memcpy(ui.asset[0..n], now[0..n]);
    ui.asset_len = n;
    ui.path_len = if (change.gone) 0 else glue.pathOf(&ui.path, ui.openAsset()).len;
    ui.drop_asked = null;
}

pub fn openPath(ui: *const Ui) []const u8 {
    return ui.path[0..ui.path_len];
}

fn openAsset(ui: *const Ui) []const u8 {
    return ui.asset[0..ui.asset_len];
}

/// Where the widget called `key` was drawn in the last frame: x, y, w, h in ImGui points.
pub fn rect(ui: *const Ui, key: []const u8) ?[4]f32 {
    return ui.w.rect(key);
}

pub fn selectRole(ui: *Ui, role: ?Role) void {
    ui.role = role;
    ui.scroll_role = true;
    ui.scroll_joint = true;
}

/// Shows the map of the model (0) or of library `index - 1` of the entity's `Animator3D`.
pub fn setTarget(ui: *Ui, index: usize) void {
    ui.target = index;
}

pub fn setShowAll(ui: *Ui, o: struct { on: bool }) void {
    ui.show_all = o.on;
}

/// Shows clip `clip` of the library `library` at `seconds`; an empty clip ends the preview.
pub fn setPreview(ui: *Ui, library: []const u8, clip: []const u8, seconds: f32) void {
    const ln = @min(library.len, ui.library.len);
    @memcpy(ui.library[0..ln], library[0..ln]);
    ui.library_len = ln;
    const cn = @min(clip.len, ui.clip.len);
    @memcpy(ui.clip[0..cn], clip[0..cn]);
    ui.clip_len = cn;
    ui.time = seconds;
    ui.playing = false;
}

pub fn previewLibrary(ui: *const Ui) []const u8 {
    return ui.library[0..ui.library_len];
}

pub fn previewClip(ui: *const Ui) []const u8 {
    return ui.clip[0..ui.clip_len];
}

pub fn problems(ui: *const Ui) []const Problem {
    return ui.problem_buf[0..ui.problem_n];
}

/// The index of the joint called `name` in the rig the panel shows: the `j:<index>` of its row.
pub fn jointIndex(ui: *Ui, name: []const u8) ?usize {
    const v = ui.cache.view orelse return null;
    for (v.names, 0..) |n, j| if (std.mem.eql(u8, n, name)) return j;
    return null;
}

pub fn jointOf(ui: *Ui, role: Role) ?[]const u8 {
    const v = ui.cache.view orelse return null;
    return v.names[v.current.map.joint(role) orelse return null];
}

fn setStatus(ui: *Ui, comptime fmt: []const u8, args: anytype) void {
    ui.status_len = if (std.mem.print(&ui.status, fmt, args)) |s| s.len else |_| 0;
}

fn act(ui: *Ui, r: anytype) void {
    if (r) |_| {
        ui.status_len = 0;
    } else |err| {
        const name = @errorName(err);
        const why: []const u8 = if (std.mem.eql(u8, name, "NotInEditMode"))
            "stop the game first"
        else if (std.mem.eql(u8, name, "NotAllowed"))
            "not possible here (a hips scale must be above 0, and a rename goes from a joint the rig lacks to one it has)"
        else
            name;
        ui.setStatus("{s}", .{why});
        ui.console.warn("bone map: {s}", .{why});
    }
}

const Subject = struct {
    loaded: *RunAssets,
    entity: ecs.Entity,
    md: *const Model,
    animator: ?*render3d_anim.Animator3D,
    palettes: *render3d_anim.FramePalettes,
    xf: transform.GlobalTransform3D,
    targets: [max_targets][]const u8 = undefined,
    target_n: usize = 0,
    ui: *const Ui,

    fn asset(s: *const Subject) []const u8 {
        return s.targets[@min(s.ui.target, s.target_n - 1)];
    }

    fn onModel(s: *const Subject) bool {
        return s.ui.target == 0;
    }
};

fn subject(ui: *Ui, doc: *Doc) ?Subject {
    const ent = doc.primaryEntity() orelse return null;
    const w = doc.world();
    const mr = w.get(render3d_comps.Mesh3D, ent) orelse return null;
    if (mr.rt.asset == render3d_assets.invalid) return null;
    const loaded = doc.run_assets orelse return null;
    const md = &loaded.models.get(mr.rt.asset).model;
    if (md.skeleton == null or md.skin == null) return null;
    var s: Subject = .{
        .loaded = loaded,
        .ui = ui,
        .entity = ent,
        .md = md,
        .animator = w.get(render3d_anim.Animator3D, ent),
        .palettes = render3d_anim.FramePalettes.of(w),
        .xf = transform.computeWorld3D(w, ent) orelse .{},
    };
    s.targets[0] = md.path;
    s.target_n = 1;
    if (s.animator) |a| for (a.libraries) |lib| {
        if (s.target_n == max_targets) break;
        s.targets[s.target_n] = lib;
        s.target_n += 1;
    };
    if (ui.target >= s.target_n) ui.target = 0;
    return s;
}

fn follow(ui: *Ui, sub: *const Subject) void {
    const asset = sub.asset();
    if (std.mem.eql(u8, asset, ui.openAsset())) return;
    const n = @min(asset.len, ui.asset.len);
    @memcpy(ui.asset[0..n], asset[0..n]);
    ui.asset_len = n;
    ui.path_len = glue.pathOf(&ui.path, ui.openAsset()).len;
    ui.scroll_role = true;
    ui.scroll_joint = true;
    ui.filter = @splat(0);
    ui.load_failed = false;
    ui.drop_asked = null;
    ui.status_len = 0;
    ui.time = 0;
    ui.playing = false;
    ui.clip_len = 0;
    ui.library_len = 0;
    if (!sub.onModel()) {
        ui.library_len = n;
        @memcpy(ui.library[0..n], asset[0..n]);
    }
}

fn mapText(doc: *Doc, path: []const u8, h: *std.hash.Wyhash) ?*hum.File {
    var diag: scene.Diag = .{};
    const file = doc.bonemaps.get(path, &diag) catch return null;
    var buf: [16 * 1024]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    hum.write(&w, file.*) catch |err| doc.opts.console.err("bone map too long to watch for changes: {s}", .{@errorName(err)});
    h.update(w.buffered());
    return file;
}

fn refresh(ui: *Ui, doc: *Doc, sub: *const Subject, file: *const hum.File) void {
    var h = std.hash.Wyhash.init(doc.reloads);
    var buf: [16 * 1024]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    hum.write(&w, file.*) catch |err| ui.console.err("bone map too long to watch for changes: {s}", .{@errorName(err)});
    h.update(w.buffered());
    h.update(ui.openAsset());
    h.update(std.mem.asBytes(&sub.md));
    h.update(std.mem.asBytes(&sub.loaded.clips.epoch));
    h.update(std.mem.asBytes(&ui.target));
    const key = h.final() | 1;
    const cache = &ui.cache;
    if (cache.key == key) return;
    cache.key = key;
    if (cache.arena == null) cache.arena = .init(fileio.alloc);
    _ = cache.arena.?.reset(.retain_capacity);
    cache.view = null;
    const a = cache.arena.?.allocator();
    const rig: rt.Rig = if (sub.onModel())
        glue.rigOfModel(a, sub.md) catch return
    else
        sub.loaded.clips.rigOf(a, ui.openAsset()) orelse return;
    const depth = a.alloc(u8, rig.joints()) catch return;
    var lo: f32 = std.math.floatMax(f32);
    var hi: f32 = -std.math.floatMax(f32);
    for (rig.order) |j| {
        depth[j] = if (rig.parent[j] >= 0) depth[@intCast(rig.parent[j])] +| 1 else 0;
        const y = rig.restPosition(j)[1];
        lo = @min(lo, y);
        hi = @max(hi, y);
    }
    var current = hum.resolve(rig.names, rig.parent, file.*);
    glue.sideIssues(&rig, &current);
    cache.view = .{
        .names = rig.names,
        .rig = rig,
        .depth = depth,
        .guess = hum.guess(rig.names).map,
        .current = current,
        .height = @max(hi - lo, 0.01),
    };
    ui.shown.scheme = hum.guess(rig.names).scheme;
}

fn listProblems(ui: *Ui, v: *const View) void {
    ui.problem_n = 0;
    for (v.current.issues()) |is| {
        var p: Problem = .{ .kind = switch (is.kind) {
            .unknown_joint => .unknown_joint,
            .repeated => .repeated,
            .wrong_side => .wrong_side,
            .not_in_chain => .not_in_chain,
        }, .role = is.role };
        p.len = @intCast(is.joint().len);
        @memcpy(p.joint[0..p.len], is.joint());
        ui.problem_buf[ui.problem_n] = p;
        ui.problem_n += 1;
    }
    var miss: [Role.count]Role = undefined;
    for (miss[0..v.current.map.missingRequired(&miss)]) |r| {
        ui.problem_buf[ui.problem_n] = .{ .kind = .missing_required, .role = r };
        ui.problem_n += 1;
    }
}

fn hasProblem(ui: *Ui, role: Role) bool {
    for (ui.problems()) |p| if (p.role == role) return true;
    return false;
}

pub fn draw(ui: *Ui, ed: *Editor) void {
    if (!ed.beginPanel(.{ .panel = .bone_map, .flags = c.ImGuiWindowFlags_NoFocusOnAppearing, .bottom = .dock_in })) return;
    defer c.igEnd();
    ui.body(&ed.doc);
}

pub fn body(ui: *Ui, doc: *Doc) void {
    ui.w.begin();
    ui.seen_frame = c.igGetFrameCount();
    const markers = ui.shown.markers;
    ui.shown = .{ .draws = ui.shown.draws +% 1, .markers = markers, .scheme = ui.shown.scheme };
    ui.problem_n = 0;
    ui.restorePose(doc);

    var sub = ui.subject(doc) orelse return ig.textColoredf(dim, "Select an entity whose model has a skeleton.", .{});
    ui.follow(&sub);
    if (ui.load_failed) {
        ig.textColoredf(red, "{s} does not load, see the Console", .{ui.openPath()});
        if (ui.w.button("retry", .{}, "Read it again")) ui.load_failed = false;
        c.igSameLine();
        if (ui.w.button("replace", .{}, "Start a new map from the guess")) {
            if (doc.bonemaps.replace(ui.openPath())) |_| {
                ui.load_failed = false;
            } else |err| ui.setStatus("{s}", .{@errorName(err)});
        }
        return;
    }
    const e = Edit.open(doc, ui.openPath()) catch {
        ui.load_failed = true;
        return;
    };
    if (ui.save_asked or ui.revert_asked) {
        const reloads = doc.reloads;
        if (ui.save_asked) ui.act(e.save()) else ui.act(doc.revertData(e.path));
        ui.save_asked = false;
        ui.revert_asked = false;
        if (doc.reloads != reloads) return;
    }
    const file = e.value() catch return;
    ui.refresh(doc, &sub, file);
    const v = &(ui.cache.view orelse return ig.textColoredf(red, "{s} has no skeleton the map could name", .{ui.openAsset()}));
    ui.listProblems(v);
    ui.shown.joints = v.names.len;
    ui.shown.mapped = v.current.map.mapped();

    ui.fileBar(doc, &sub);
    ui.settings(e, file, v);
    const avail = c.igGetContentRegionAvail();
    const top = @max(avail.y - 34, 120);
    if (c.igBeginChild("##roles", ig.v2(@max((avail.x - 16) * 0.44, 300), top), c.ImGuiChildFlags_Borders, 0)) ui.roles(v);
    c.igEndChild();
    c.igSameLine();
    if (c.igBeginChild("##joints", ig.v2(@max((avail.x - 16) * 0.3, 200), top), c.ImGuiChildFlags_Borders, 0)) ui.joints(e, file, v);
    c.igEndChild();
    c.igSameLine();
    const reloads = doc.reloads;
    if (c.igBeginChild("##issues", ig.v2(0, top), c.ImGuiChildFlags_Borders, 0)) ui.issues(doc, e, v, &sub);
    c.igEndChild();
    if (doc.reloads != reloads) return;
    ui.previewBar(doc, &sub);
}

fn fileBar(ui: *Ui, doc: *Doc, sub: *const Subject) void {
    const dirty = doc.isDataDirty(ui.openPath());
    if (sub.target_n > 1) {
        if (ui.w.combo("target", .{}, "rig", sub.asset(), sub.targets[0..sub.target_n], 200)) |picked| ui.target = picked;
        c.igSameLine();
    }
    ig.textf("{s}", .{ui.openPath()});
    c.igSameLine();
    if (ui.w.button("save", .{}, "Save")) ui.save_asked = true;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!dirty) c.igBeginDisabled(true);
    if (ui.w.button("revert", .{}, "Revert")) ui.revert_asked = true;
    if (!dirty) c.igEndDisabled();
    c.igSameLine();
    if (dirty) ig.textColoredf(accent, "unsaved", .{}) else if (doc.bonemaps.onDisk(ui.openPath())) ig.textColoredf(dim, "saved", .{}) else ig.textColoredf(dim, "no file yet: the map is the guess", .{});
    c.igSameLine();
    _ = c.igCheckbox("mark every mapped joint", &ui.show_all);
    ui.w.mark("show_all", .{});
    if (ui.status_len > 0) {
        c.igSameLine();
        ig.textColoredf(red, "{s}", .{ui.status[0..ui.status_len]});
    }
    if (doc.fileReport().len > 0) {
        c.igSameLine();
        ig.textColoredf(dim, "{s}", .{doc.fileReport()});
    }
}

fn settings(ui: *Ui, e: Edit, file: *const hum.File, v: *const View) void {
    ig.textf("Guess: {s} names, {d} of {d} joints. {d} of {d} roles mapped.", .{ @tagName(ui.shown.scheme), v.guess.mapped(), v.names.len, v.current.map.mapped(), Role.count });
    c.igSameLine();
    if (ui.w.button("use_all", .{}, "Use guess for all")) ui.act(e.useGuessAll());
    var guess_on = file.guess;
    if (c.igCheckbox("start from the guess", &guess_on)) ui.act(e.setGuess(guess_on));
    ui.w.mark("guess", .{});
    c.igSameLine();
    if (ui.w.enumCombo("retarget", .{}, "retarget", hum.Retarget, file.retarget, 90)) |mode| ui.act(e.setRetarget(mode));
    c.igSameLine();
    var auto = file.hips_scale == null;
    if (c.igCheckbox("hips scale from the heights", &auto)) ui.act(e.setHipsScale(if (auto) null else 1));
    ui.w.mark("hips_auto", .{});
    if (file.hips_scale) |s| {
        c.igSameLine();
        if (ui.w.floatField("hips_scale", .{}, "hips scale", s, 80, "%.4g")) |nv| ui.act(e.setHipsScale(nv));
    }
}

fn roles(ui: *Ui, v: *const View) void {
    const width = c.igGetContentRegionAvail().x;
    for (groups) |g| {
        c.igSeparatorText(g.title.ptr);
        var i: usize = @backingInt(g.first);
        while (i <= @backingInt(g.last)) : (i += 1) {
            const r: Role = @fromBackingInt(@intCast(i));
            var lb: [96]u8 = undefined;
            const bad = ui.hasProblem(r);
            if (bad) c.igPushStyleColor(c.ImGuiCol_Text, c.igColorConvertFloat4ToU32(red));
            const required_mark = if (r.required()) " *" else "";
            if (c.igSelectableEx(ig.labelf(&lb, "{s}{s}##role", .{ r.name(), required_mark }).ptr, ui.role == r, 0, ig.v2(0, 0))) {
                ui.role = r;
                ui.scroll_joint = true;
            }
            if (bad) c.igPopStyleColor();
            ui.w.mark("role:{s}", .{r.name()});
            if (ui.role == r and ui.scroll_role) {
                c.igSetScrollHereY(0.5);
                ui.scroll_role = false;
            }
            const now = v.current.map.joint(r);
            const guessed = v.guess.joint(r);
            c.igSameLineEx(width * 0.46, -1);
            if (now) |j| ig.textf("{s}", .{v.names[j]}) else ig.textColoredf(dim, "(none)", .{});
            if (now != guessed) {
                c.igSameLine();
                ig.textColoredf(accent, "guess: {s}", .{if (guessed) |j| v.names[j] else "none"});
            }
        }
    }
}

fn joints(ui: *Ui, e: Edit, file: *const hum.File, v: *const View) void {
    const r = ui.role orelse return ig.textColoredf(dim, "Pick a role to give it a joint.", .{});
    const current = v.current.map.joint(r);
    ig.textf("{s}{s}", .{ r.name(), if (r.required()) " (required)" else "" });
    ig.textColoredf(dim, "guess: {s}", .{if (v.guess.joint(r)) |j| v.names[j] else "none"});
    if (ui.w.button("use", .{}, "Use guess")) ui.act(e.useGuess(r, v.names));
    c.igSameLine();
    if (ui.w.button("clear", .{}, "Clear")) ui.act(e.clear(r, v.names));
    var keep = std.mem.findScalar(Role, file.keep_translation, r) != null;
    if (c.igCheckbox("keep translation", &keep)) ui.act(e.setKeepTranslation(r, keep));
    ui.w.mark("keep", .{});
    c.igSetNextItemWidth(150);
    _ = c.igInputText("filter", &ui.filter, ui.filter.len, 0);
    ui.w.mark("filter", .{});
    const needle = std.mem.sliceTo(&ui.filter, 0);
    if (c.igBeginChild("##joint_list", ig.v2(0, 0), 0, 0)) {
        for (v.names, 0..) |name, j| {
            if (ig.indexOfIgnoreCase(name, needle) == null) continue;
            var lb: [160]u8 = undefined;
            const indent: f32 = if (needle.len == 0) @as(f32, @floatFromInt(@min(v.depth[j], 16))) * 8 else 0;
            if (indent > 0) c.igIndentEx(indent);
            const label = if (v.current.map.roleOf(j)) |held|
                ig.labelf(&lb, "{s}   [{s}]##j{d}", .{ name, held.name(), j })
            else
                ig.labelf(&lb, "{s}##j{d}", .{ name, j });
            if (c.igSelectableEx(label.ptr, current == j, 0, ig.v2(0, 0))) ui.act(e.setJoint(r, name));
            ui.w.mark("j:{d}", .{j});
            if (current == j and ui.scroll_joint and needle.len == 0) c.igSetScrollHereY(0.5);
            if (indent > 0) c.igUnindentEx(indent);
        }
        ui.scroll_joint = false;
    }
    c.igEndChild();
}

fn issues(ui: *Ui, doc: *Doc, e: Edit, v: *const View, sub: *const Subject) void {
    c.igSeparatorText("Issues");
    if (ui.problem_n == 0) return ig.textColoredf(dim, "None.", .{});
    defer ui.fixGone(doc, e, v, sub);
    for (ui.problems(), 0..) |p, i| {
        var lb: [200]u8 = undefined;
        const name = p.joint[0..p.len];
        const label = switch (p.kind) {
            .unknown_joint => ig.labelf(&lb, "{s}: the rig has no joint '{s}'##{d}", .{ p.role.name(), name, i }),
            .repeated => ig.labelf(&lb, "{s}: '{s}' repeats a joint or a role, the entry is ignored##{d}", .{ p.role.name(), name, i }),
            .wrong_side => ig.labelf(&lb, "{s}: '{s}' is on the other side of the model##{d}", .{ p.role.name(), name, i }),
            .not_in_chain => ig.labelf(&lb, "{s}: '{s}' is not below the joint of {s}##{d}", .{ p.role.name(), name, if (p.role.chainParent()) |q| q.name() else "its parent", i }),
            .missing_required => ig.labelf(&lb, "{s}: retargeting needs a joint for it##{d}", .{ p.role.name(), i }),
        };
        c.igPushStyleColor(c.ImGuiCol_Text, c.igColorConvertFloat4ToU32(red));
        if (c.igSelectableEx(label.ptr, ui.role == p.role, 0, ig.v2(0, 0))) ui.selectRole(p.role);
        c.igPopStyleColor();
        ui.w.mark("issue:{d}", .{i});
    }
}

fn fixGone(ui: *Ui, doc: *Doc, e: Edit, v: *const View, sub: *const Subject) void {
    const role = ui.role orelse return;
    var old_buf: [48]u8 = undefined;
    var old: []const u8 = "";
    for (ui.problems()) |p| if (p.kind == .unknown_joint and p.role == role) {
        old = old_buf[0..p.len];
        @memcpy(old_buf[0..p.len], p.joint[0..p.len]);
    };
    if (old.len == 0) return;
    const graphs: ?bonemap_edit.Users = if (!sub.onModel()) null else .{ .model = sub.md.path, .graph = if (doc.world().get(graph.AnimGraph, sub.entity)) |g| g.asset else "" };
    if (ui.drop_asked) |asked| {
        if (!std.mem.eql(u8, asked.joint[0..asked.joint_len], old)) ui.drop_asked = null;
    }
    c.igSeparatorText("A joint the rig no longer has");
    ig.textf("'{s}'", .{old});
    if (ui.drop_asked) |asked| {
        if (asked.files_len > 0) ig.textColoredf(accent, "Masks, attachments or IK name it too, in:", .{});
        if (asked.files_len > 0) ig.textColoredf(accent, "{s}", .{asked.files[0..asked.files_len]});
        if (asked.skipped_len > 0) ig.textColoredf(red, "Not read, left as they are: {s}", .{asked.skipped[0..asked.skipped_len]});
        if (ui.w.button("fix_drop_yes", .{}, "Drop it from the map and those files")) {
            ui.act(e.dropJoint(old, v.names, graphs));
            ui.drop_asked = null;
            return;
        }
        c.igSameLine();
        if (ui.w.button("fix_drop_no", .{}, "Cancel")) ui.drop_asked = null;
        return;
    }
    var options: [pose_mod.max_joints][]const u8 = undefined;
    var option_n: usize = 0;
    const needle = std.mem.sliceTo(&ui.filter, 0);
    for (v.names) |name| {
        if (option_n == options.len or ig.indexOfIgnoreCase(name, needle) == null) continue;
        options[option_n] = name;
        option_n += 1;
    }
    if (ui.w.combo("fix_rename", .{}, "rename it to", "", options[0..option_n], 180)) |picked| {
        ui.act(e.renameJoint(old, options[picked], v.names, graphs));
        return;
    }
    if (needle.len > 0) ig.textColoredf(dim, "the list shows the joints the filter finds", .{});
    if (ui.w.button("fix_drop", .{}, "Drop it")) {
        var asked: DropAsked = .{ .joint_len = old.len };
        @memcpy(asked.joint[0..old.len], old);
        var skipped: []u8 = &asked.skipped;
        asked.files_len = if (e.jointUsers(.{ .old = old, .names = v.names, .users = graphs, .buf = &asked.files, .skipped = &skipped })) |files| files.len else |_| 0;
        asked.skipped_len = skipped.len;
        if (asked.files_len > 0 or asked.skipped_len > 0) {
            ui.drop_asked = asked;
        } else ui.act(e.dropJoint(old, v.names, graphs));
    }
}

fn libraryFiles(ui: *Ui, sub: *const Subject, out: *[max_libraries][]const u8) usize {
    const cache = &ui.cache;
    var h = std.hash.Wyhash.init(0);
    const root = sub.loaded.files.root();
    h.update(root);
    h.update(sub.md.path);
    const key = h.final() | 1;
    if (cache.files_key != key) {
        cache.files_key = key;
        for (cache.files.items) |f| fileio.alloc.free(f);
        cache.files.clearRetainingCapacity();
        fileio.listFiles(fileio.alloc, root, ".glb", &cache.files) catch |err| ui.console.err("cannot list the models: {s}", .{@errorName(err)});
        std.mem.sort([]u8, cache.files.items, {}, struct {
            fn less(_: void, a: []u8, b: []u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
    }
    var n: usize = 0;
    for (sub.targets[1..sub.target_n]) |lib| {
        out[n] = lib;
        n += 1;
    }
    next: for (cache.files.items) |f| {
        if (n == out.len) break;
        if (std.mem.eql(u8, f, sub.md.path)) continue;
        for (out[0..n]) |have| if (std.mem.eql(u8, have, f)) continue :next;
        out[n] = f;
        n += 1;
    }
    return n;
}

fn clipsOf(ui: *Ui, clips: *clip_library.Clips, library: []const u8) []const []const u8 {
    const cache = &ui.cache;
    var h = std.hash.Wyhash.init(clips.epoch);
    h.update(library);
    const key = h.final() | 1;
    if (cache.clips_key == key) return cache.clips;
    cache.clips_key = key;
    if (cache.clips_arena == null) cache.clips_arena = .init(fileio.alloc);
    _ = cache.clips_arena.?.reset(.retain_capacity);
    cache.clips = if (library.len == 0) &.{} else clips.clipNames(cache.clips_arena.?.allocator(), library);
    return cache.clips;
}

fn previewBar(ui: *Ui, doc: *Doc, sub: *const Subject) void {
    if (doc.mode != .edit) return ig.textColoredf(dim, "The game runs the saved map. Stop it to edit and to preview.", .{});
    if (sub.onModel()) {
        var files: [max_libraries][]const u8 = undefined;
        const n = ui.libraryFiles(sub, &files);
        if (ui.w.combo("library", .{}, "preview from", ui.previewLibrary(), files[0..n], 200)) |picked| ui.setPreview(files[picked], "", 0);
        c.igSameLine();
    }
    var names: [129][]const u8 = undefined;
    names[0] = "";
    var n: usize = 1;
    for (ui.clipsOf(&sub.loaded.clips, ui.previewLibrary())) |name| {
        if (n == names.len) break;
        names[n] = name;
        n += 1;
    }
    if (ui.w.combo("clip", .{}, "clip", ui.previewClip(), names[0..n], 180)) |picked| {
        var lb: [160]u8 = undefined;
        const lib = std.mem.print(&lb, "{s}", .{ui.previewLibrary()}) catch "";
        ui.setPreview(lib, names[picked], 0);
    }
    const p = ui.preview(doc, sub) orelse return;
    if (p.clip) |*cl| {
        ui.shown.previewing = true;
        ui.shown.duration = cl.duration;
        if (ui.playing and cl.duration > 0) ui.time = @mod(ui.time + ig.io().*.DeltaTime, cl.duration);
        ui.time = std.math.clamp(ui.time, 0, cl.duration);
        c.igSameLine();
        c.igSetNextItemWidth(220);
        _ = c.igSliderFloatEx("time (s)", &ui.time, 0, cl.duration, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
        ui.w.mark("time", .{});
        c.igSameLine();
        const play_label = if (ui.playing) "Pause" else "Play";
        if (ui.w.button("play", .{}, play_label)) ui.playing = !ui.playing;
        if (p.info) |info| {
            c.igSameLine();
            ig.textColoredf(dim, "{d} roles shared, hips scale {d:.3}", .{ info.shared, info.ratio });
        }
        if (sub.animator == null) {
            c.igSameLine();
            ig.textColoredf(accent, "the entity needs an Animator3D to show the pose", .{});
        }
        ui.posePreview(doc, sub, cl);
    } else {
        ui.playing = false;
        c.igSameLine();
        ig.textColoredf(red, "no preview: {s}", .{p.reason});
    }
}

fn preview(ui: *Ui, doc: *Doc, sub: *const Subject) ?*const clip_library.Preview {
    const cache = &ui.cache;
    if (ui.clip_len == 0 or ui.library_len == 0) {
        if (cache.preview) |*p| p.deinit();
        cache.preview = null;
        cache.preview_key = 0;
        return null;
    }
    var h = std.hash.Wyhash.init(doc.reloads);
    h.update(ui.previewLibrary());
    h.update(&.{0});
    h.update(ui.previewClip());
    h.update(std.mem.asBytes(&sub.md));
    h.update(std.mem.asBytes(&sub.loaded.clips.epoch));
    var mb: [1024]u8 = undefined;
    var lb: [1024]u8 = undefined;
    const model_map = mapText(doc, glue.pathOf(&mb, sub.md.path), &h);
    h.update(&.{1});
    const library_map = mapText(doc, glue.pathOf(&lb, ui.previewLibrary()), &h);
    const key = h.final() | 1;
    if (cache.preview_key != key) {
        cache.preview_key = key;
        if (cache.preview) |*p| p.deinit();
        cache.preview = sub.loaded.clips.preview(.{
            .path = ui.previewLibrary(),
            .clip = ui.previewClip(),
            .md = sub.md,
            .library_map = if (library_map) |f| .{ .file = f.* } else .disk,
            .model_map = if (model_map) |f| .{ .file = f.* } else .disk,
        });
    }
    return &cache.preview.?;
}

fn paletteOf(sub: *const Subject) ?[]Rows {
    const a = sub.animator orelse return null;
    const sk = &sub.md.skeleton.?;
    if (sub.palettes.current(a) == null or a.pal_n != sk.joints) return null;
    return sub.palettes.writable(a);
}

fn posePreview(ui: *Ui, doc: *Doc, sub: *const Subject, clip: *const model_mod.Clip) void {
    const pal = paletteOf(sub) orelse return;
    const sk = &sub.md.skeleton.?;
    const rows = fileio.alloc.dupe(Rows, pal) catch return;
    ui.backup = .{ .entity = sub.entity, .reloads = doc.reloads, .rows = rows };
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const pose = arena.pose(sk);
    clip.baked.sample(pose, ui.time);
    if (clip.baked.sampleJoint(sk.root_joint, 0)) |j0| {
        var j = pose.joint(sk.root_joint);
        j.t[0] = j0.t[0];
        j.t[2] = j0.t[2];
        pose.setJoint(sk.root_joint, j);
    }
    sk.palette(pose, pal);
}

fn restorePose(ui: *Ui, doc: *Doc) void {
    const b = ui.backup orelse return;
    ui.backup = null;
    defer fileio.alloc.free(b.rows);
    if (b.reloads != doc.reloads) return;
    const w = doc.world();
    if (!w.isAlive(b.entity)) return;
    const a = w.get(render3d_anim.Animator3D, b.entity) orelse return;
    const palettes = render3d_anim.FramePalettes.of(w);
    if (palettes.current(a) == null or a.pal_n != b.rows.len) return;
    @memcpy(palettes.writable(a), b.rows);
}

fn jointModel(sub: *const Subject, v: *const View, j: usize) Vec3 {
    if (sub.onModel()) if (paletteOf(sub)) |pal| {
        const row = pose_mod.mulRows(f32, pal[j], render3d_attach.invertRows(sub.md.skeleton.?.inverse_bind[j]));
        return Vec3.v(row[3], row[7], row[11]);
    };
    const p = v.rig.restPosition(j);
    return Vec3.v(p[0], p[1], p[2]);
}

fn placed(sub: *const Subject, p: Vec3) Vec3 {
    return (transform.Transform3D{ .pos = p }).under(sub.xf).pos;
}

fn shows(ui: *Ui, sub: *const Subject) ?*const View {
    const v = &(ui.cache.view orelse return null);
    if (!std.mem.eql(u8, sub.asset(), ui.openAsset())) return null;
    if (sub.onModel() and v.names.len != sub.md.skeleton.?.joints) return null;
    return v;
}

/// Where the overlay marks the joint of `role` in the world, or null when the role has no joint or the
/// panel shows another entity.
pub fn jointWorld(ui: *Ui, doc: *Doc, role: Role) ?Vec3 {
    const sub = ui.subject(doc) orelse return null;
    const v = ui.shows(&sub) orelse return null;
    const j = v.current.map.joint(role) orelse return null;
    return placed(&sub, jointModel(&sub, v, j));
}

fn panelOpen(ui: *const Ui) bool {
    return c.igGetCurrentContext() != null and c.igGetFrameCount() - ui.seen_frame <= 1;
}

pub fn overlay(ui: *Ui, ed: *Editor) void {
    if (!ui.panelOpen()) {
        ui.restorePose(&ed.doc);
        ui.shown.markers = 0;
        return;
    }
    ui.overlayFor(&ed.doc);
}

pub fn overlayFor(ui: *Ui, doc: *Doc) void {
    if (comptime !debug.compiled) return;
    ui.shown.markers = 0;
    const sub = ui.subject(doc) orelse return;
    const v = ui.shows(&sub) orelse return;
    const d = debug.of(doc.world());
    d.beginSceneView();
    defer d.endSceneView();
    const size = v.height * marker_part * @abs(sub.xf.scale.y);
    var n: usize = 0;
    if (!sub.onModel()) {
        for (0..v.names.len) |j| {
            if (v.rig.parent[j] < 0) continue;
            d.line(placed(&sub, jointModel(&sub, v, @intCast(v.rig.parent[j]))), placed(&sub, jointModel(&sub, v, j)), .{ .depth_test = false, .color = col_bone });
        }
    }
    if (ui.show_all) for (Role.all) |r| {
        if (ui.role == r) continue;
        const j = v.current.map.joint(r) orelse continue;
        const col = switch (r.side()) {
            .l => col_left,
            .r => col_right,
            .none => col_centre,
        };
        d.cross(placed(&sub, jointModel(&sub, v, j)), size, .{ .depth_test = false, .color = col });
        n += 1;
    };
    if (ui.role) |r| if (v.current.map.joint(r)) |j| {
        const p = placed(&sub, jointModel(&sub, v, j));
        d.cross(p, size * 2, .{ .depth_test = false, .color = col_selected });
        d.sphere(p, size, .{ .depth_test = false, .color = col_selected });
        n += 1;
    };
    ui.shown.markers = n;
}
