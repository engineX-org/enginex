//! The Skeleton 2D panel: bones, binding and weights of the `.skel2d` rig of the selected entity.
//!
//! Every change is one undo step of the document (`skel2d_edit`). Save writes the file in the form
//! `skel2d.writeRig` gives it, and the edited scene is built again so it shows the saved rig. A running
//! game always runs the saved file, never unsaved edits.
//!
//! Clips and masks. Renaming a bone renames it in the clip and graph files of the rig, and writes the
//! rig and those files at once. Deleting a bone that such a file names asks first: drop its tracks and
//! mask entries from the files, or leave the files, which then show as problems. The line beside Save
//! names the files written, and the files an undo put back.
//!
//! Preview. A clip of the entity's `.clips2d` file is sampled on the edited rig at the time of the
//! slider, and the overlay shows the bones and the mesh in that pose. The tools work on the rest pose,
//! so they wait while a clip is shown.
//!
//! A scripted session or a test finds every widget by name: `rect("add_bone")` is where it was drawn in
//! the last frame.
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const graph = @import("../anim/graph.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const skel2d = @import("../skel2d.zig");
const std = @import("std");
const transform = @import("../transform.zig");
const c = ig.c;
const Console = @import("console.zig").Console;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const skel2d_edit = @import("skel2d_edit.zig");
const widgets = @import("widgets.zig");

const Allocator = std.mem.Allocator;
const Doc = doc_mod.Doc;
const Vec2 = m.Vec2;
const Color = m.Color;
const Affine = skel2d.Affine;
const Rig = skel2d.Rig;
const Influences = skel2d_edit.Influences;
pub const Edit = skel2d_edit.Edit;

pub const col_bone: Color = .rgb(0.93, 0.93, 0.95);
pub const col_selected: Color = .rgb(1, 0.9, 0.1);
pub const col_edge: Color = .rgba(0.55, 0.6, 0.7, 0.55);
pub const col_vertex: Color = .rgb(0.7, 0.72, 0.78);
pub const col_picked: Color = .rgb(1, 1, 1);
pub const col_weight_none: Color = .rgb(0.1, 0.3, 1);
pub const col_weight_half: Color = .rgb(0.2, 0.9, 0.3);
pub const col_weight_full: Color = .rgb(1, 0.1, 0.1);
pub const col_brush: Color = .rgb(1, 0.6, 0.9);

pub const dot_points: f32 = 3;
pub const joint_points: f32 = 5;
pub const pick_points: f32 = 8;

const dim = ig.v4(0.6, 0.6, 0.65, 1.0);
const accent = ig.v4(1.0, 0.82, 0.35, 1.0);
const red = ig.v4(1.0, 0.45, 0.4, 1.0);
const max_rows = 12;

pub const Tool = enum { off, bones, add, vertices, paint };

pub const VertexRef = struct { part: u32, vertex: u32 };

pub const Shown = struct {
    draws: u32 = 0,
    bones: usize = 0,
    parts: usize = 0,
    vertices: usize = 0,
    /// The rig as edited does not load, or the entity's clips do not fit it.
    problem: bool = false,
    /// A clip is shown, and its length in seconds.
    previewing: bool = false,
    duration: f32 = 0,
    segments: usize = 0,
};

const NewPart = struct {
    name: [48:0]u8 = @splat(0),
    rect: [4]f32 = .{ -16, -16, 32, 32 },
    cols: i32 = 2,
    rows: i32 = 2,
};

const DeleteAsked = struct {
    bone: usize,
    children: skel2d_edit.Children,
    files: [400]u8 = undefined,
    files_len: usize = 0,
    skipped: [400]u8 = undefined,
    skipped_len: usize = 0,
};

const Cache = struct {
    arena: ?std.heap.ArenaAllocator = null,
    key: u64 = 0,
    rig: ?*const skel2d.CompiledRig = null,
    clips: ?*const skel2d.CompiledClips = null,
    problem: [900]u8 = undefined,
    problem_len: usize = 0,
};

const Ui = @This();

gpa: ?Allocator = null,
path: [160]u8 = undefined,
path_len: usize = 0,
bone: ?usize = null,
part: ?usize = null,
picked: [64]VertexRef = undefined,
picked_n: usize = 0,
tool: Tool = .off,
brush: skel2d_edit.Brush = .{},
clip: [48]u8 = undefined,
clip_len: usize = 0,
time: f32 = 0,
playing: bool = false,
new_part: NewPart = .{},
drag: ?struct { bone: usize, tip: bool, grab: Vec2 } = null,
stroke: ?Vec2 = null,
hover_at: ?Vec2 = null,
w: widgets.State = .{},
load_failed: bool = false,
save_asked: bool = false,
revert_asked: bool = false,
delete_asked: ?DeleteAsked = null,
status: [200]u8 = undefined,
status_len: usize = 0,
cache: Cache = .{},
seen_frame: i32 = -10,
shown: Shown = .{},
/// Where the panel reports what it could not do. It must outlive the panel.
console: *Console,

pub fn reset(ui: *Ui) void {
    if (ui.cache.arena) |*a| a.deinit();
    const con = ui.console;
    ui.* = .{ .console = con };
}

/// Follows a rig file the editor moved, and closes the rig when its file was deleted.
pub fn pathChanged(ui: *Ui, change: doc_mod.PathChange) void {
    var buf: [1024]u8 = undefined;
    const now = change.move.apply(&buf, ui.openPath()) orelse return;
    const n = if (change.gone) 0 else @min(now.len, ui.path.len);
    @memcpy(ui.path[0..n], now[0..n]);
    ui.path_len = n;
    if (!change.gone) return;
    ui.bone = null;
    ui.part = null;
    ui.picked_n = 0;
}

pub fn openPath(ui: *const Ui) []const u8 {
    return ui.path[0..ui.path_len];
}

/// Where the widget called `key` was drawn in the last frame: x, y, w, h in ImGui points.
pub fn rect(ui: *const Ui, key: []const u8) ?[4]f32 {
    return ui.w.rect(key);
}

/// Shows clip `name` of the entity's clips at `seconds`; an empty name goes back to the rest pose.
pub fn setPreview(ui: *Ui, name: []const u8, seconds: f32) void {
    const n = @min(name.len, ui.clip.len);
    @memcpy(ui.clip[0..n], name[0..n]);
    ui.clip_len = n;
    ui.time = seconds;
    ui.playing = false;
}

pub fn previewClip(ui: *const Ui) []const u8 {
    return ui.clip[0..ui.clip_len];
}

pub fn pickedVertices(ui: *const Ui) []const VertexRef {
    return ui.picked[0..ui.picked_n];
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
            "not possible here (a name that is taken or empty, the last bone, a parent below the bone, or a list that is full)"
        else
            name;
        ui.setStatus("{s}", .{why});
        ui.console.warn("skeleton 2d: {s}", .{why});
    }
}

fn mark(ui: *Ui, comptime fmt: []const u8, args: anytype) void {
    ui.w.mark(fmt, args);
}

fn button(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8) bool {
    return ui.w.button(key, args, label);
}

fn floatField(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8, current: f32, width: f32) ?f32 {
    return ui.w.floatField(key, args, label, current, width, "%.4g");
}

fn textField(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8, current: []const u8, width: f32) ?[]const u8 {
    return ui.w.textField(key, args, label, current, width);
}

// zlinter-disable-next-line max_positional_args - the comptime key and the anytype args cannot move into an options struct
fn combo(ui: *Ui, comptime key: []const u8, args: anytype, label: [:0]const u8, current: []const u8, options: []const []const u8, width: f32) ?usize {
    return ui.w.combo(key, args, label, current, options, width);
}

const Subject = struct {
    entity: ecs.Entity,
    rig: []const u8,
    clips: []const u8,
    xf: Affine,
};

fn subject(doc: *Doc) ?Subject {
    const ent = doc.primaryEntity() orelse return null;
    const w = doc.world();
    const s = w.get(skel2d.Skeleton2D, ent) orelse return null;
    if (s.rig.len == 0) return null;
    const g = transform.computeWorld2D(w, ent) orelse transform.GlobalTransform2D{};
    return .{ .entity = ent, .rig = s.rig, .clips = s.clips, .xf = Affine.make(g.pos, g.rot, g.scale) };
}

fn follow(ui: *Ui, sub: Subject) void {
    if (std.mem.eql(u8, sub.rig, ui.openPath())) return;
    const n = @min(sub.rig.len, ui.path.len);
    @memcpy(ui.path[0..n], sub.rig[0..n]);
    ui.path_len = n;
    ui.bone = null;
    ui.part = null;
    ui.picked_n = 0;
    ui.clip_len = 0;
    ui.time = 0;
    ui.playing = false;
    ui.drag = null;
    ui.stroke = null;
    ui.load_failed = false;
    ui.delete_asked = null;
    ui.status_len = 0;
}

fn clampSelection(ui: *Ui, rig: *const Rig) void {
    if (ui.bone) |b| if (b >= rig.bones.len) {
        ui.bone = null;
    };
    if (ui.part) |p| if (p >= rig.parts.len) {
        ui.part = null;
    };
    var k: usize = 0;
    for (ui.picked[0..ui.picked_n]) |v| {
        if (v.part >= rig.parts.len or v.vertex >= rig.parts[v.part].vertices.len) continue;
        ui.picked[k] = v;
        k += 1;
    }
    ui.picked_n = k;
}

fn addProblem(ui: *Ui, comptime fmt: []const u8, args: anytype) void {
    const cache = &ui.cache;
    if (cache.problem_len > 0 and cache.problem_len < cache.problem.len) {
        cache.problem[cache.problem_len] = '\n';
        cache.problem_len += 1;
    }
    const line = std.mem.print(cache.problem[cache.problem_len..], fmt, args) catch return;
    cache.problem_len += line.len;
}

/// What is wrong with the rig as edited, one problem a line: why it does not load, the clip track and
/// the masks of the entity's graph that name a bone the rig does not have. Empty when nothing is.
pub fn problems(ui: *Ui) []const u8 {
    return ui.cache.problem[0..ui.cache.problem_len];
}

fn graphOf(doc: *Doc, sub: Subject) ?struct { asset: []const u8, value: *const graph.Graph } {
    const g = doc.world().get(graph.AnimGraph, sub.entity) orelse return null;
    if (g.asset.len == 0) return null;
    _ = doc.dataSets();
    var diag: scene.Diag = .{};
    const value = doc.graphs.get(g.asset, &diag) catch return null;
    return .{ .asset = g.asset, .value = value };
}

fn refresh(ui: *Ui, doc: *Doc, sub: Subject, rig: *const Rig) void {
    const gpa = doc.gpa;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    skel2d.writeRig(&out.writer, rig) catch return;
    var h = std.hash.Wyhash.init(doc.reloads);
    h.update(out.written());
    h.update(sub.rig);
    h.update(&.{0});
    h.update(sub.clips);
    const masks = graphOf(doc, sub);
    if (masks) |gr| for (gr.value.masks) |mk| {
        h.update(mk.name);
        for (mk.joints) |j| {
            h.update(&.{0});
            h.update(j);
        }
    };
    const key = h.final() | 1;
    const cache = &ui.cache;
    if (cache.key == key) return;
    cache.key = key;
    if (cache.arena == null) cache.arena = .init(gpa);
    _ = cache.arena.?.reset(.retain_capacity);
    const arena = cache.arena.?.allocator();
    cache.rig = null;
    cache.clips = null;
    cache.problem_len = 0;
    var diag: scene.Diag = .{};
    const compiled = skel2d.compileRig(arena, sub.rig, rig, &diag) catch {
        ui.addProblem("{s}", .{diag.message()});
        return;
    };
    cache.rig = compiled;
    if (masks) |gr| for (gr.value.masks) |mk| for (mk.joints) |j| {
        if (compiled.boneIndex(j) == null) ui.addProblem("{s}: the mask '{s}' names the bone '{s}', which the rig does not have", .{ gr.asset, mk.name, j });
    };
    if (sub.clips.len == 0) return;
    const assets = doc.world().resource(skel2d.Assets) orelse return;
    diag.reset();
    const set = assets.clip_store.get(sub.clips, &diag) catch {
        ui.addProblem("{s}", .{diag.message()});
        return;
    };
    cache.clips = skel2d.compileClips(arena, sub.clips, set, compiled, &diag) catch {
        ui.addProblem("{s}", .{diag.message()});
        return;
    };
}

fn previewed(ui: *Ui) ?*const skel2d.CompiledClip {
    if (ui.clip_len == 0) return null;
    const set = ui.cache.clips orelse return null;
    return set.find(ui.previewClip());
}

pub fn draw(ui: *Ui, ed: *Editor) void {
    if (!ed.beginPanel(.{ .panel = .skeleton_2d, .flags = c.ImGuiWindowFlags_NoFocusOnAppearing, .bottom = .dock_in })) return;
    defer c.igEnd();
    ui.body(&ed.doc);
}

pub fn body(ui: *Ui, doc: *Doc) void {
    if (ui.gpa == null) ui.gpa = doc.gpa;
    ui.w.begin();
    ui.seen_frame = c.igGetFrameCount();
    const draws = ui.shown.draws +% 1;
    const segments = ui.shown.segments;
    ui.shown = .{ .draws = draws, .segments = segments };

    const sub = subject(doc) orelse return ig.textColoredf(dim, "Select an entity with a Skeleton2D that names a rig.", .{});
    ui.follow(sub);
    if (ui.load_failed) {
        ig.textColoredf(red, "{s} does not load, see the Console", .{ui.openPath()});
        if (ui.button("retry", .{}, "Read it again")) ui.load_failed = false;
        c.igSameLine();
        if (ui.button("create", .{}, "Make a new rig file")) {
            if (skel2d_edit.createFile(doc, ui.openPath())) {
                ui.load_failed = false;
            } else |err| ui.setStatus("cannot make {s}: {s}", .{ ui.openPath(), if (err == error.NotAllowed) "the file exists" else @errorName(err) });
        }
        if (ui.status_len > 0) ig.textColoredf(red, "{s}", .{ui.status[0..ui.status_len]});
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
    const rig = e.value() catch return;
    ui.clampSelection(rig);
    ui.refresh(doc, sub, rig);
    ui.shown.bones = rig.bones.len;
    ui.shown.parts = rig.parts.len;
    for (rig.parts) |p| ui.shown.vertices += p.vertices.len;
    ui.shown.problem = ui.cache.problem_len > 0;
    if (ui.previewed()) |cl| {
        ui.shown.previewing = true;
        ui.shown.duration = cl.duration;
        if (ui.playing) ui.time = @mod(ui.time + ig.io().*.DeltaTime, cl.duration);
    } else ui.playing = false;

    ui.fileBar(doc);
    const avail = c.igGetContentRegionAvail();
    const col = @max((avail.x - 16) / 3, 180);
    const top = @max(avail.y - 64, 120);
    if (c.igBeginChild("##bones", ig.v2(col, top), c.ImGuiChildFlags_Borders, 0)) ui.bones(e, rig);
    c.igEndChild();
    c.igSameLine();
    if (c.igBeginChild("##mesh", ig.v2(col, top), c.ImGuiChildFlags_Borders, 0)) ui.mesh(doc, e, rig);
    c.igEndChild();
    c.igSameLine();
    if (c.igBeginChild("##weights", ig.v2(0, top), c.ImGuiChildFlags_Borders, 0)) ui.weights(e, rig);
    c.igEndChild();
    ui.previewBar(doc);
}

fn fileBar(ui: *Ui, doc: *Doc) void {
    const dirty = doc.isDataDirty(ui.openPath());
    ig.textf("{s}", .{ui.openPath()});
    c.igSameLine();
    if (ui.button("save", .{}, "Save")) ui.save_asked = true;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!dirty) c.igBeginDisabled(true);
    if (ui.button("revert", .{}, "Revert")) ui.revert_asked = true;
    if (!dirty) c.igEndDisabled();
    c.igSameLine();
    if (dirty) ig.textColoredf(accent, "unsaved", .{}) else ig.textColoredf(dim, "saved", .{});
    if (ui.status_len > 0) {
        c.igSameLine();
        ig.textColoredf(red, "{s}", .{ui.status[0..ui.status_len]});
    }
    if (doc.fileReport().len > 0) {
        c.igSameLine();
        ig.textColoredf(dim, "{s}", .{doc.fileReport()});
    }
}

fn askDelete(ui: *Ui, e: Edit, bone: usize, children: skel2d_edit.Children) void {
    var asked: DeleteAsked = .{ .bone = bone, .children = children };
    var skipped: []u8 = &asked.skipped;
    asked.files_len = if (e.boneUsers(bone, children, &asked.files, &skipped)) |files| files.len else |_| 0;
    asked.skipped_len = if (asked.files_len > 0) skipped.len else 0;
    if (asked.files_len > 0) {
        ui.delete_asked = asked;
        return;
    }
    ui.act(e.deleteBone(bone, children, .keep));
    ui.bone = null;
}

fn bones(ui: *Ui, e: Edit, rig: *const Rig) void {
    c.igSeparatorText("Bones");
    if (ui.button("add_bone", .{}, "Add bone")) {
        var at = Vec2{};
        if (ui.bone) |b| {
            var buf: [skel2d.max_bones]Affine = undefined;
            at = skel2d_edit.restWorlds(rig, &buf)[b].apply(rig.bones[b].tip);
        }
        if (e.addBone("", ui.bone, at, .{})) |made| {
            ui.bone = made;
            ui.status_len = 0;
        } else |err| ui.act(@as(skel2d_edit.Error!void, err));
        return;
    }
    if (ui.delete_asked) |asked| {
        if (ui.bone != asked.bone or asked.bone >= rig.bones.len) ui.delete_asked = null;
    }
    if (ui.delete_asked) |asked| {
        ig.textColoredf(accent, "Clip tracks or masks name what goes with '{s}', in:", .{rig.bones[asked.bone].name});
        ig.textColoredf(accent, "{s}", .{asked.files[0..asked.files_len]});
        if (asked.skipped_len > 0) ig.textColoredf(red, "Not read, left as they are: {s}", .{asked.skipped[0..asked.skipped_len]});
        var done: ?skel2d_edit.Users = null;
        if (ui.button("delete_drop", .{}, "Delete, and drop them from those files")) done = .drop;
        if (ui.button("delete_stale", .{}, "Delete, leave the files")) done = .keep;
        c.igSameLine();
        if (ui.button("delete_cancel", .{}, "Cancel")) ui.delete_asked = null;
        if (done) |named| {
            ui.act(e.deleteBone(asked.bone, asked.children, named));
            ui.delete_asked = null;
            ui.bone = null;
            return;
        }
    } else if (ui.bone) |b| {
        c.igSameLine();
        if (ui.button("delete_keep", .{}, "Delete, keep children")) return ui.askDelete(e, b, .reparent);
        if (ui.button("delete_all", .{}, "Delete with children")) return ui.askDelete(e, b, .delete);
    }
    const list_h = @max(c.igGetContentRegionAvail().y - 190, 60);
    if (c.igBeginChild("##bone_list", ig.v2(0, list_h), 0, 0)) {
        for (rig.bones, 0..) |b, i| {
            var lb: [120]u8 = undefined;
            const depth = skel2d_edit.depthOf(rig, i);
            if (depth > 0) c.igIndentEx(@as(f32, @floatFromInt(depth)) * 12);
            if (c.igSelectableEx(ig.labelf(&lb, "{s}##bone{d}", .{ b.name, i }).ptr, ui.bone == i, 0, ig.v2(0, 0))) ui.bone = i;
            ui.mark("bone:{d}", .{i});
            if (depth > 0) c.igUnindentEx(@as(f32, @floatFromInt(depth)) * 12);
        }
    }
    c.igEndChild();
    const b = ui.bone orelse return ig.textColoredf(dim, "Pick a bone to edit it.", .{});
    const bone = rig.bones[b];
    if (ui.textField("bone_name", .{}, "name", bone.name, 150)) |name| {
        ui.act(e.renameBone(b, name));
        return;
    }
    var names: [skel2d.max_bones + 1][]const u8 = undefined;
    var which: [skel2d.max_bones + 1]?usize = undefined;
    names[0] = "";
    which[0] = null;
    var n: usize = 1;
    for (rig.bones, 0..) |o, i| {
        if (i >= skel2d.max_bones or skel2d_edit.isBelow(rig, i, b)) continue;
        names[n] = o.name;
        which[n] = i;
        n += 1;
    }
    if (ui.combo("bone_parent", .{}, "parent", bone.parent, names[0..n], 150)) |picked| {
        if (e.setParent(b, which[picked])) |at| {
            ui.bone = at;
            ui.status_len = 0;
        } else |err| ui.act(@as(skel2d_edit.Error!void, err));
        return;
    }
    var pose = skel2d_edit.Pose.of(bone);
    var changed = false;
    if (ui.floatField("bone_x", .{}, "x", pose.pos.x, 70)) |v| {
        pose.pos.x = v;
        changed = true;
    }
    c.igSameLine();
    if (ui.floatField("bone_y", .{}, "y", pose.pos.y, 70)) |v| {
        pose.pos.y = v;
        changed = true;
    }
    if (ui.floatField("bone_rot", .{}, "turn (degrees)", std.math.radiansToDegrees(pose.rot), 70)) |v| {
        pose.rot = std.math.degreesToRadians(v);
        changed = true;
    }
    if (ui.floatField("bone_sx", .{}, "scale x", pose.scale.x, 70)) |v| {
        pose.scale.x = v;
        changed = true;
    }
    c.igSameLine();
    if (ui.floatField("bone_sy", .{}, "scale y", pose.scale.y, 70)) |v| {
        pose.scale.y = v;
        changed = true;
    }
    if (ui.floatField("bone_tx", .{}, "tip x", pose.tip.x, 70)) |v| {
        pose.tip.x = v;
        changed = true;
    }
    c.igSameLine();
    if (ui.floatField("bone_ty", .{}, "tip y", pose.tip.y, 70)) |v| {
        pose.tip.y = v;
        changed = true;
    }
    if (changed) ui.act(e.setBone(.{ .bone = b, .pose = pose, .merge = false }));
}

fn intField(ui: *Ui, label: [:0]const u8, comptime key: []const u8, v: *i32) void {
    c.igSetNextItemWidth(70);
    _ = c.igInputInt(label.ptr, v);
    ui.mark(key, .{});
    v.* = std.math.clamp(v.*, 1, 64);
}

fn plainFloat(ui: *Ui, label: [:0]const u8, comptime key: []const u8, v: *f32) void {
    c.igSetNextItemWidth(70);
    _ = c.igInputFloatEx(label.ptr, v, 0, 0, "%.4g", 0);
    ui.mark(key, .{});
}

fn mesh(ui: *Ui, doc: *Doc, e: Edit, rig: *const Rig) void {
    c.igSeparatorText("Mesh");
    for (rig.parts, 0..) |p, i| {
        var lb: [120]u8 = undefined;
        if (c.igSelectableEx(ig.labelf(&lb, "{s}  ({d} vertices)##part{d}", .{ p.name, p.vertices.len, i }).ptr, ui.part == i, 0, ig.v2(0, 0))) ui.part = i;
        ui.mark("part:{d}", .{i});
    }
    if (rig.parts.len == 0) ig.textColoredf(dim, "The rig has no mesh yet. Add a part below.", .{});
    if (c.igTreeNodeEx("New part", c.ImGuiTreeNodeFlags_DefaultOpen)) {
        const np = &ui.new_part;
        c.igSetNextItemWidth(150);
        _ = c.igInputText("name##part", &np.name, np.name.len, 0);
        ui.mark("part_name", .{});
        ui.plainFloat("x##part", "part_x", &np.rect[0]);
        c.igSameLine();
        ui.plainFloat("y##part", "part_y", &np.rect[1]);
        ui.plainFloat("width", "part_w", &np.rect[2]);
        c.igSameLine();
        ui.plainFloat("height", "part_h", &np.rect[3]);
        ui.intField("columns", "part_cols", &np.cols);
        c.igSameLine();
        ui.intField("rows", "part_rows", &np.rows);
        if (ui.button("add_part", .{}, "Add part")) {
            if (e.addPart(std.mem.sliceTo(&np.name, 0), m.Rect.r(np.rect[0], np.rect[1], np.rect[2], np.rect[3]), @intCast(np.cols), @intCast(np.rows))) |made| {
                ui.part = made;
                ui.status_len = 0;
            } else |err| ui.act(@as(skel2d_edit.Error!void, err));
        }
        c.igTreePop();
    }
    if (ui.part) |p| {
        if (ui.button("delete_part", .{}, "Delete part")) {
            ui.act(e.deletePart(p));
            ui.part = null;
            return;
        }
        c.igSeparatorText("Binding");
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (ui.bone == null) c.igBeginDisabled(true);
        if (ui.button("bind_part", .{}, "Bind part to bone")) ui.act(e.bind(p, null, ui.bone.?));
        if (ui.bone == null) c.igEndDisabled();
        if (ui.button("auto_part", .{}, "Auto weight part")) ui.act(e.autoWeight(p, null));
    }
    if (ui.picked_n > 0) {
        var list: [64]u32 = undefined;
        const part = ui.picked[0].part;
        var n: usize = 0;
        for (ui.pickedVertices()) |v| if (v.part == part) {
            list[n] = v.vertex;
            n += 1;
        };
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (ui.bone == null) c.igBeginDisabled(true);
        if (ui.button("bind_picked", .{}, "Bind picked vertices to bone")) ui.act(e.bind(part, list[0..n], ui.bone.?));
        if (ui.bone == null) c.igEndDisabled();
        if (ui.button("auto_picked", .{}, "Auto weight picked vertices")) ui.act(e.autoWeight(part, list[0..n]));
    }
    c.igSeparatorText("Scene view tool");
    inline for (comptime std.enums.values(Tool), .{ "Off", "Move bones", "Add bone", "Pick vertices", "Paint weights" }) |t, label| {
        if (c.igRadioButton(label, ui.tool == t)) ui.setTool(doc, t);
        ui.mark("tool:{s}", .{@tagName(t)});
        if (t != .paint and t != .add) c.igSameLine();
    }
    if (ui.tool != .off and ui.clip_len > 0) ig.textColoredf(dim, "The tools work on the rest pose: pick (rest pose) below.", .{});
    if (ui.tool == .paint) {
        if (ui.bone == null) ig.textColoredf(accent, "Pick the bone to paint.", .{});
        ui.plainFloat("radius", "brush_radius", &ui.brush.radius);
        c.igSameLine();
        ui.plainFloat("strength", "brush_strength", &ui.brush.strength);
        ui.brush.radius = @max(ui.brush.radius, 0.01);
        ui.brush.strength = std.math.clamp(ui.brush.strength, 0, 1);
        const modes = comptime std.enums.values(skel2d_edit.BrushMode);
        var mode_names: [modes.len][]const u8 = undefined;
        inline for (modes, 0..) |md, i| mode_names[i] = @tagName(md);
        if (ui.combo("brush_mode", .{}, "mode", @tagName(ui.brush.mode), &mode_names, 110)) |picked| ui.brush.mode = modes[picked];
    }
}

/// `.off` gives the Scene view's clicks back to selecting and moving entities.
pub fn setTool(ui: *Ui, doc: *Doc, tool: Tool) void {
    if (ui.drag != null or ui.stroke != null) ui.mouseUp(doc);
    ui.tool = tool;
}

fn weights(ui: *Ui, e: Edit, rig: *const Rig) void {
    c.igSeparatorText("Weights");
    if (ui.part) |p| {
        if (ui.button("pick_part", .{}, "Pick the part's vertices")) {
            ui.picked_n = 0;
            for (0..@min(rig.parts[p].vertices.len, ui.picked.len)) |i| {
                ui.picked[i] = .{ .part = @intCast(p), .vertex = @intCast(i) };
                ui.picked_n += 1;
            }
        }
        c.igSameLine();
    }
    if (ui.button("pick_none", .{}, "Pick none")) ui.picked_n = 0;
    if (ui.picked_n == 0) return ig.textColoredf(dim, "No vertex is picked. Use the Pick vertices tool in the Scene view.", .{});
    var names: [skel2d.max_bones][]const u8 = undefined;
    const count = @min(rig.bones.len, names.len);
    for (rig.bones[0..count], 0..) |b, i| names[i] = b.name;
    for (ui.pickedVertices(), 0..) |ref, row| {
        if (row == max_rows) {
            ig.textColoredf(dim, "and {d} more", .{ui.picked_n - max_rows});
            break;
        }
        const part = rig.parts[ref.part];
        const v = part.vertices[ref.vertex];
        const inf = Influences.of(v);
        c.igPushIDInt(@intCast(row));
        defer c.igPopID();
        ig.textf("{s} {d}  ({d:.1}, {d:.1})", .{ part.name, ref.vertex, v.pos.x, v.pos.y });
        for (inf.bones[0..inf.n], inf.weights[0..inf.n], 0..) |b, w, k| {
            c.igPushIDInt(@intCast(k));
            defer c.igPopID();
            if (ui.floatField("vw:{d}:{d}", .{ row, k }, "##w", w, 70)) |nv| {
                ui.act(e.setWeight(ref.part, ref.vertex, b, nv));
                return;
            }
            c.igSameLine();
            ig.textf("{s}", .{if (b < rig.bones.len) rig.bones[b].name else "?"});
            if (inf.n > 1) {
                c.igSameLine();
                if (ui.w.smallButton("vx:{d}:{d}", .{ row, k }, "x")) {
                    ui.act(e.setWeight(ref.part, ref.vertex, b, 0));
                    return;
                }
            }
        }
        if (inf.n < skel2d_edit.max_influences) {
            if (ui.combo("va:{d}", .{row}, "add a bone", "", names[0..count], 110)) |picked| {
                ui.act(e.setWeight(ref.part, ref.vertex, picked, 0.25));
                return;
            }
        }
    }
}

fn previewBar(ui: *Ui, doc: *Doc) void {
    if (ui.cache.problem_len > 0) ig.textColoredf(red, "{s}", .{ui.problems()});
    if (doc.mode != .edit) return ig.textColoredf(dim, "The game runs the saved rig. Stop it to edit.", .{});
    var names: [65][]const u8 = undefined;
    names[0] = "";
    var n: usize = 1;
    if (ui.cache.clips) |set| for (set.clips) |cl| {
        if (n == names.len) break;
        names[n] = cl.name;
        n += 1;
    };
    var cur: [64]u8 = undefined;
    const current = std.mem.print(&cur, "{s}", .{if (ui.clip_len == 0) "(rest pose)" else ui.previewClip()}) catch "";
    c.igSetNextItemWidth(160);
    var pb: [96]u8 = undefined;
    const is_open = c.igBeginCombo("clip", ig.labelf(&pb, "{s}", .{current}).ptr, 0);
    ui.mark("clip", .{});
    if (is_open) {
        for (names[0..n]) |name| {
            var ob: [96]u8 = undefined;
            const shown_name = if (name.len == 0) "(rest pose)" else name;
            if (c.igSelectableEx(ig.labelf(&ob, "{s}", .{shown_name}).ptr, std.mem.eql(u8, name, ui.previewClip()), 0, ig.v2(0, 0))) ui.setPreview(name, 0);
            ui.mark("opt:{s}", .{name});
        }
        c.igEndCombo();
    }
    const cl = ui.previewed() orelse return;
    c.igSameLine();
    c.igSetNextItemWidth(260);
    _ = c.igSliderFloatEx("time (s)", &ui.time, 0, cl.duration, "%.2f", c.ImGuiSliderFlags_AlwaysClamp);
    ui.mark("time", .{});
    c.igSameLine();
    const play_label = if (ui.playing) "Pause" else "Play";
    if (ui.button("play", .{}, play_label)) ui.playing = !ui.playing;
}

fn heat(w: f32) Color {
    const t = std.math.clamp(w, 0, 1);
    return if (t < 0.5) col_weight_none.lerp(col_weight_half, t * 2) else col_weight_half.lerp(col_weight_full, t * 2 - 1);
}

pub fn weightColor(w: f32) Color {
    return heat(w);
}

const Painter = struct {
    d: debug.Draw,
    n: usize = 0,

    fn line(p: *Painter, a: Vec2, b: Vec2, col: Color) void {
        p.d.line2d(a, b, .{ .color = col });
        p.n += 1;
    }

    fn dot(p: *Painter, at: Vec2, half: f32, col: Color) void {
        const rows = 5;
        for (0..rows) |i| {
            const y = at.y - half + 2 * half * @as(f32, @floatFromInt(i)) / (rows - 1);
            p.line(.{ .x = at.x - half, .y = y }, .{ .x = at.x + half, .y = y }, col);
        }
    }

    fn ring(p: *Painter, at: Vec2, r: f32, col: Color) void {
        const steps = 12;
        var prev = at.add(.{ .x = r, .y = 0 });
        for (1..steps + 1) |i| {
            const a = std.math.tau * @as(f32, @floatFromInt(i)) / steps;
            const q = at.add(.{ .x = @cos(a) * r, .y = @sin(a) * r });
            p.line(prev, q, col);
            prev = q;
        }
    }

    fn drawBone(p: *Painter, o: struct { xf: Affine, bone: Affine, end: Vec2, col: Color, px: f32 }) void {
        const joint = o.xf.apply(o.bone.apply(.{}));
        p.ring(joint, joint_points * o.px, o.col);
        if (o.end.x == 0 and o.end.y == 0) return;
        const tip = o.xf.apply(o.bone.apply(o.end));
        const along = tip.sub(joint);
        const len = along.length();
        if (len < 1e-6) return;
        const side = along.orthogonal().scale(@min(len * 0.12, joint_points * o.px) / len);
        const neck = joint.add(along.scale(0.18));
        p.line(joint, tip, o.col);
        p.line(joint, neck.add(side), o.col);
        p.line(joint, neck.sub(side), o.col);
        p.line(neck.add(side), tip, o.col);
        p.line(neck.sub(side), tip, o.col);
    }
};

fn skinned(pal: ?[]const Affine, v: skel2d.SkinVertex) Vec2 {
    const palette = pal orelse return v.pos;
    const inf = Influences.of(v);
    var p = Vec2{};
    for (inf.bones[0..inf.n], inf.weights[0..inf.n]) |b, w| {
        if (b >= palette.len) return v.pos;
        const q = palette[b].apply(v.pos);
        p.x += q.x * w;
        p.y += q.y * w;
    }
    return p;
}

/// Where the overlay draws vertex `vertex` of part `part`, in the world: skinned by the previewed
/// clip, then placed by the entity.
pub fn vertexWorld(ui: *Ui, doc: *Doc, part: usize, vertex: usize) ?Vec2 {
    const sub = subject(doc) orelse return null;
    const e = Edit.open(doc, sub.rig) catch return null;
    const rig = e.value() catch return null;
    if (part >= rig.parts.len or vertex >= rig.parts[part].vertices.len) return null;
    var buf: [skel2d.max_bones]Affine = undefined;
    return sub.xf.apply(skinned(ui.posePalette(&buf), rig.parts[part].vertices[vertex]));
}

pub fn boneWorld(ui: *Ui, doc: *Doc, bone: usize) ?[2]Vec2 {
    const sub = subject(doc) orelse return null;
    const e = Edit.open(doc, sub.rig) catch return null;
    const rig = e.value() catch return null;
    if (bone >= rig.bones.len or bone >= skel2d.max_bones) return null;
    var rest_buf: [skel2d.max_bones]Affine = undefined;
    var pal_buf: [skel2d.max_bones]Affine = undefined;
    var w = skel2d_edit.restWorlds(rig, &rest_buf)[bone];
    if (ui.posePalette(&pal_buf)) |pal| w = pal[bone].mul(w);
    return .{ sub.xf.apply(w.apply(.{})), sub.xf.apply(w.apply(rig.bones[bone].tip)) };
}

fn posePalette(ui: *Ui, buf: *[skel2d.max_bones]Affine) ?[]const Affine {
    const cl = ui.previewed() orelse return null;
    const compiled = ui.cache.rig orelse return null;
    return compiled.paletteAt(cl, ui.time, buf);
}

fn panelOpen(ui: *const Ui) bool {
    return c.igGetCurrentContext() != null and c.igGetFrameCount() - ui.seen_frame <= 1;
}

pub fn overlay(ui: *Ui, ed: *Editor) void {
    if (comptime !debug.compiled) return;
    if (!ui.panelOpen()) return;
    ui.overlayFor(&ed.doc, ed.viewport.cam.zoom);
}

/// Appends the overlay of the selected entity's rig to the debug list of the edited world, for a Scene
/// view at `zoom` points a world unit.
pub fn overlayFor(ui: *Ui, doc: *Doc, zoom: f32) void {
    if (comptime !debug.compiled) return;
    ui.shown.segments = 0;
    const sub = subject(doc) orelse return;
    const w = doc.world();
    var p: Painter = .{ .d = debug.of(w) };
    p.d.beginSceneView();
    defer p.d.endSceneView();
    defer ui.shown.segments = p.n;
    const px = 1 / @max(zoom, 1e-6);

    if (doc.mode != .edit) {
        const s = w.get(skel2d.Skeleton2D, sub.entity) orelse return;
        const loaded = s.rt.loaded orelse return;
        const pal = s.palette() orelse return;
        for (0..loaded.rig.names.len) |i| {
            const bw = pal[i].mul(loaded.rig.rest(i));
            p.drawBone(.{ .xf = sub.xf, .bone = bw, .end = loaded.rig.tips[i], .col = col_bone, .px = px });
        }
        return;
    }
    const e = Edit.open(doc, sub.rig) catch return;
    const rig = e.value() catch return;
    if (rig.bones.len > skel2d.max_bones) return;
    var pal_buf: [skel2d.max_bones]Affine = undefined;
    const pal = if (std.mem.eql(u8, sub.rig, ui.openPath())) ui.posePalette(&pal_buf) else null;
    const sel: ?usize = if (std.mem.eql(u8, sub.rig, ui.openPath())) ui.bone else null;

    for (rig.parts, 0..) |part, pi| {
        var t: usize = 0;
        while (t + 3 <= part.indices.len) : (t += 3) {
            const tri = part.indices[t..][0..3];
            if (tri[0] >= part.vertices.len or tri[1] >= part.vertices.len or tri[2] >= part.vertices.len) continue;
            var q: [3]Vec2 = undefined;
            for (tri, 0..) |i, k| q[k] = sub.xf.apply(skinned(pal, part.vertices[i]));
            for (0..3) |k| p.line(q[k], q[(k + 1) % 3], col_edge);
        }
        for (part.vertices, 0..) |v, vi| {
            const at = sub.xf.apply(skinned(pal, v));
            const col = if (sel) |b| heat(Influences.of(v).weightOf(@intCast(b))) else col_vertex;
            p.dot(at, dot_points * px, col);
            for (ui.pickedVertices()) |ref| if (ref.part == pi and ref.vertex == vi) {
                p.d.rect2d(.{ .pos = at.sub(.{ .x = (dot_points + 2) * px, .y = (dot_points + 2) * px }), .size = .{ .x = (dot_points + 2) * 2 * px, .y = (dot_points + 2) * 2 * px } }, .{ .color = col_picked });
                p.n += 4;
            };
        }
    }
    var rest_buf: [skel2d.max_bones]Affine = undefined;
    const worlds = skel2d_edit.restWorlds(rig, &rest_buf);
    for (worlds, 0..) |rw, i| {
        if (sel == i) continue;
        p.drawBone(.{ .xf = sub.xf, .bone = if (pal) |pl| pl[i].mul(rw) else rw, .end = rig.bones[i].tip, .col = col_bone, .px = px });
    }
    if (sel) |i| p.drawBone(.{ .xf = sub.xf, .bone = if (pal) |pl| pl[i].mul(worlds[i]) else worlds[i], .end = rig.bones[i].tip, .col = col_selected, .px = px });
    if (ui.tool == .paint and pal == null) if (ui.hover_at) |at| {
        const span = sub.xf.apply(.{ .x = ui.brush.radius, .y = 0 }).dist(sub.xf.apply(.{}));
        p.d.circle2d(at, span, .{ .color = col_brush });
    };
}

pub fn wantsMouse(ui: *Ui, doc: *Doc) bool {
    if (ui.tool == .off or doc.mode != .edit or ui.clip_len > 0) return false;
    if (!ui.panelOpen()) return false;
    const sub = subject(doc) orelse return false;
    return std.mem.eql(u8, sub.rig, ui.openPath());
}

pub fn busy(ui: *const Ui) bool {
    return ui.drag != null or ui.stroke != null;
}

/// Where the mouse is over the Scene view, in the world, or null when it is elsewhere.
pub fn hover(ui: *Ui, world: ?Vec2) void {
    ui.hover_at = world;
}

const Reach = struct { e: Edit, rig: *const Rig, local: Vec2, radius: f32 };

fn reach(doc: *Doc, world: Vec2, zoom: f32) ?Reach {
    const sub = subject(doc) orelse return null;
    const inv = sub.xf.inverse() orelse return null;
    const e = Edit.open(doc, sub.rig) catch return null;
    const rig = e.value() catch return null;
    if (rig.bones.len > skel2d.max_bones) return null;
    const unit = sub.xf.apply(.{ .x = 1, .y = 0 }).dist(sub.xf.apply(.{}));
    return .{ .e = e, .rig = rig, .local = inv.apply(world), .radius = pick_points / @max(zoom, 1e-6) / @max(unit, 1e-6) };
}

/// A press of the left button in the Scene view at `world`, at `zoom` points a world unit. `more`
/// (Shift) adds to the picked vertices. True when a tool took the press.
pub fn mouseDown(ui: *Ui, o: struct { doc: *Doc, world: Vec2, zoom: f32, more: bool }) bool {
    if (!ui.wantsMouse(o.doc)) return false;
    const r = reach(o.doc, o.world, o.zoom) orelse return false;
    var buf: [skel2d.max_bones]Affine = undefined;
    const worlds = skel2d_edit.restWorlds(r.rig, &buf);
    switch (ui.tool) {
        .off => return false,
        .bones => {
            var best: f32 = r.radius;
            var hit: ?usize = null;
            var tip = false;
            for (worlds, 0..) |bw, i| {
                const joint = bw.apply(.{});
                const end = bw.apply(r.rig.bones[i].tip);
                if (end.dist(joint) > 0 and end.dist(r.local) < best) {
                    best = end.dist(r.local);
                    hit = i;
                    tip = true;
                }
                if (joint.dist(r.local) <= best) {
                    best = joint.dist(r.local);
                    hit = i;
                    tip = false;
                }
            }
            if (hit == null) for (worlds, 0..) |bw, i| {
                const d = skel2d_edit.distToSegment(r.local, bw.apply(.{}), bw.apply(r.rig.bones[i].tip));
                if (d < best) {
                    best = d;
                    hit = i;
                    tip = false;
                }
            };
            const i = hit orelse return true;
            ui.bone = i;
            ui.drag = .{ .bone = i, .tip = tip, .grab = if (tip) .{} else worlds[i].apply(.{}).sub(r.local) };
        },
        .add => {
            const made = r.e.addBoneDragged(ui.bone, r.local) catch |err| {
                ui.act(@as(skel2d_edit.Error!void, err));
                return true;
            };
            ui.bone = made;
            ui.drag = .{ .bone = made, .tip = true, .grab = .{} };
        },
        .vertices => {
            var best: f32 = r.radius;
            var hit: ?VertexRef = null;
            for (r.rig.parts, 0..) |part, pi| for (part.vertices, 0..) |v, vi| {
                if (v.pos.dist(r.local) < best) {
                    best = v.pos.dist(r.local);
                    hit = .{ .part = @intCast(pi), .vertex = @intCast(vi) };
                }
            };
            if (!o.more) ui.picked_n = 0;
            const ref = hit orelse return true;
            for (ui.pickedVertices(), 0..) |pv, k| if (pv.part == ref.part and pv.vertex == ref.vertex) {
                ui.picked[k] = ui.picked[ui.picked_n - 1];
                ui.picked_n -= 1;
                return true;
            };
            if (ui.picked_n < ui.picked.len) {
                ui.picked[ui.picked_n] = ref;
                ui.picked_n += 1;
            }
            ui.part = ref.part;
        },
        .paint => {
            const b = ui.bone orelse {
                ui.setStatus("pick the bone to paint", .{});
                return true;
            };
            ui.act(r.e.endStroke());
            ui.act(ui.dab(r.e, b, r.local));
            ui.stroke = r.local;
        },
    }
    return true;
}

fn dab(ui: *Ui, e: Edit, bone: usize, at: Vec2) skel2d_edit.Error!void {
    _ = try e.paint(null, bone, at, ui.brush);
}

pub fn mouseDrag(ui: *Ui, doc: *Doc, world: Vec2, zoom: f32) void {
    if (!ui.busy()) return;
    const r = reach(doc, world, zoom) orelse return ui.mouseUp(doc);
    if (ui.drag) |d| {
        if (d.bone >= r.rig.bones.len) return ui.mouseUp(doc);
        ui.act(if (d.tip) r.e.aimBone(.{ .bone = d.bone, .to = r.local, .merge = true }) else r.e.moveBone(.{ .bone = d.bone, .to = r.local.add(d.grab), .merge = true }));
    } else if (ui.stroke) |last| {
        const b = ui.bone orelse return ui.mouseUp(doc);
        if (last.dist(r.local) < ui.brush.radius * 0.25) return;
        ui.act(ui.dab(r.e, b, r.local));
        ui.stroke = r.local;
    }
}

/// Ends the drag or stroke as one undo step.
pub fn mouseUp(ui: *Ui, doc: *Doc) void {
    ui.drag = null;
    ui.stroke = null;
    doc.closeEdit() catch |err| ui.console.err("skeleton 2d: {s}", .{@errorName(err)});
}
