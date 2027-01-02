//! The scene document: what the editor changes, and every command that changes it. Nothing here
//! draws or knows ImGui, so a test (or a script) drives the same calls the panels do.
//!
//! The document is the game's live world. Edits write component bytes in place; commands record
//! them for undo:
//!
//!   * a field edit keeps the entity's scene id, the component and its bytes before and after. A
//!     drag of a widget is one command: while the edit is open, later changes replace `new`.
//!   * a structural change (create, duplicate, paste, delete, instantiate a prefab, add or remove a
//!     component) keeps the whole scene as text before and after. Undo and redo hand the text to
//!     the game, which tears its scene down and builds it again, so entity references, prefab
//!     trees and everything the game derives are right by construction. Scene files are small.
//!   * a rename keeps the old and new name.
//!
//! Bytes in commands own their strings (`Copy`) and name entities by scene id, so a command
//! stays valid after the world was rebuilt: undo works across Play and Stop. A command that leaves
//! the history frees its copies. Undo and redo give the live value strings of its own, so nothing
//! live names a command's memory.
const anim = @import("../anim/anim.zig");
const asset_refs = @import("asset_refs.zig");
const audio = @import("../audio.zig");
const camera2d = @import("../camera2d/camera2d.zig");
const collider2d = @import("collider2d.zig");
const console = @import("console.zig");
const context_mod = @import("context.zig");
const data_files = @import("../data_files.zig");
const ecs = @import("../ecs/ecs.zig");
const fields = @import("fields.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const host_mod = @import("host.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const mesh2d = @import("../mesh2d.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const profile = @import("../profile.zig");
const profiler = @import("../profiler.zig");
const rendergraph = @import("../rendergraph/rendergraph.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const signal_names = @import("signal_names.zig");
const sokol_time = @import("sokol").time;
const sprite2d = @import("../sprite2d.zig");
const sprite_anim = @import("../anim/sprite_anim.zig");
const std = @import("std");
const tilemap2d = @import("../tilemap2d.zig");
const transform = @import("../transform.zig");
const ui = @import("../ui/ui.zig");
const camera3d = if (profile.has3d) @import("../camera3d.zig") else struct {};
const nav3d = if (profile.has3d) @import("../nav3d/nav3d.zig") else struct {};
const nav2d = @import("../nav2d/nav2d.zig");
const skel2d = @import("../skel2d.zig");
const bonemap_store = if (profile.has3d) @import("bonemap_store.zig") else struct {
    pub const Store = struct {
        pub fn init(_: Allocator, _: ?*const fileio.AssetFiles) Store {
            return .{};
        }
        // zlinter-disable-next-line no_empty_block - the stub Store owns nothing
        pub fn deinit(_: *Store) void {}
    };
};
const render3d_comps = if (profile.has3d) @import("../render3d/components.zig") else struct {};

const Allocator = std.mem.Allocator;
const Entity = ecs.Entity;
const Host = host_mod.Host;

pub const Mode = enum { edit, playing, paused };

pub const Error = error{
    NotInEditMode,
    NoSuchEntity,
    NoSuchComponent,
    NoSuchField,
    WrongValueSize,
    HasComponent,
    LacksComponent,
    IsDerived,
    IsTreeChild,
    NoPrefab,
    NothingToRevert,
    SaveFailed,
    OutOfMemory,
    SceneError,
    /// A prefab file changed on disk after the scene loaded it: reload before writing it.
    StalePrefab,
    NoSuchData,
    NoSuchTab,
    /// The entity is not the root of a prefab instance.
    NotAnInstance,
    /// The new parent is the entity or below it.
    Cycle,
    /// The entity or its new parent has no transform of the same kind (`Transform2D` or `Transform3D`).
    NoTransform,
    /// The root of a prefab file cannot be deleted, duplicated or given a parent.
    PrefabRoot,
    /// The file of the tab cannot hold this edit; the console says why.
    NotSavable,
    /// The game does not register `ChildOf`, so a prefab file cannot have nodes below its root.
    NoHierarchy,
    /// Saving a selection: an entity inside points at one outside (or the other way round), so the
    /// file would not stand on its own.
    ReferencesOutside,
    /// A scene file name must end in `.scene` and stay below the source directory.
    BadPath,
    /// The tab is a prefab instance: it has no scene of its own to save under a new name.
    NotAScene,
    /// The entity stands in for an instance whose prefab did not load (`scene.Unread.Placeholder`). Its
    /// name and its prefab path can change, and it can be deleted.
    Placeholder,
    /// No block at that index in the entity's `scene.Unread` or its prefab node's `unread`, or a rename of a `.remove` entry.
    NoSuchBlock,
    /// Not a name a component can have.
    BadName,
    NotSceneText,
    NothingCopied,
};

pub const Options = struct {
    /// The scene file, relative to the game's source (`"scenes/chapter1.scene"`).
    scene_path: []const u8,
    /// The game's source folder: `save` writes `<source_dir>/<scene_path>`, and debug builds read from
    /// the same place. The runner passes `fileio.project_dir`, an absolute path.
    source_dir: []const u8,
    /// Components (by name) a new empty entity starts with, when the game registered them.
    new_entity_components: []const []const u8 = &.{"Transform2D"},
    /// Where the document says why a command failed and what it saved. It must outlive the document.
    console: *console.Console,
};

pub const Bytes = []align(16) u8;

const Arena = std.heap.ArenaAllocator;

const Copy = struct {
    bytes: Bytes,
    mem: Arena.State,

    fn init(o: struct { gpa: Allocator, f: *const scene.Field, from: []const u8 }) Error!Copy {
        var mem: Arena = .init(o.gpa);
        errdefer mem.deinit();
        const bytes = try mem.allocator().alignedAlloc(u8, .@"16", o.from.len);
        @memcpy(bytes, o.from);
        if (!fields.detach(.{ .f = o.f, .bytes = bytes, .pool = mem.allocator() })) return error.OutOfMemory;
        return .{ .bytes = bytes, .mem = mem.state };
    }

    fn deinit(c: Copy, gpa: Allocator) void {
        c.mem.promote(gpa).deinit();
    }
};

const FieldItem = struct { sid: u32, old: Copy, new: Copy };
const FieldCmd = struct { entry: u16, items: std.ArrayList(FieldItem) };
const NameCmd = struct { sid: u32, old: ?[]const u8, new: ?[]const u8 };
const SnapCmd = struct { before: []u8, after: []u8, sel_before: []u32, sel_after: []u32 };
/// An edit of a data file (a style): the file's path, and its value before and after.
const DataCmd = struct { set: u16, path: []const u8, old: Copy, new: Copy };
const GraphCmd = struct { pass: []const u8, field: []const u8, old: []f32, new: []f32 };
const FileChange = struct {
    set: ?u16 = null,
    root: scene.data.Root = .source,
    path: []const u8 = "",
    old_value: ?Copy = null,
    new_value: ?Copy = null,
    old_text: ?[]u8 = null,
    new_text: ?[]u8 = null,
    was_dirty: bool = false,
};
const TabChange = struct { path: []const u8 = "", old: []u8 = &.{}, new: []u8 = &.{} };
const FilesCmd = struct { files: []FileChange, tabs: []TabChange, moves: []FileMove = &.{} };

/// A file or folder that `Doc.commitFiles` moves, in the folder `root`.
pub const FileMove = struct { root: scene.data.Root, move: asset_refs.Move };

/// A path of the project that changed under the editor: `move` happened in the folder `root`, or,
/// with `gone`, the file `move.from` was deleted. `Doc.path_changes` lists them for the panels that
/// keep paths of their own.
pub const PathChange = struct { root: scene.data.Root, move: asset_refs.Move, gone: bool = false };

/// One file of `Doc.commitFiles`.
pub const FileEdit = struct {
    /// The data set of the file, or null for a file of the folder `root` (a scene, a prefab, an image).
    set: ?usize,
    root: scene.data.Root = .source,
    /// The path the file has after the moves of the step.
    path: []const u8,
    /// For a file the editor keeps its own value of (a rig, a graph, a bone map): the value
    /// `takeDataBefore` gave before the caller changed it. The file is written from the value as it
    /// is now.
    before: ?[]const u8 = null,
    /// For any other file: its new text.
    text: ?[]const u8 = null,
    /// The step deletes the file, and its undo writes it again.
    remove: bool = false,
};

/// A file a step over several files could not read, and why. The step leaves it as it is.
pub const Skipped = struct { path: []const u8, why: []const u8 };

/// The new scene text of an open tab, for `Doc.commitFiles`: what the tab holds in memory, which a
/// tab with unsaved edits does not share with its file.
pub const TabEdit = struct { tab: usize, text: []const u8 };

/// What a save of a prefab tab left on the undo step just before it, when the save changed the file's
/// nodes: the file's text and the tab's own text (one instance and what was added to it) before and
/// after. Undoing that step serves the old file from memory and builds the tab as it was at the save;
/// redoing it serves the saved file again.
const SaveCross = struct {
    path: []const u8,
    before_file: []u8,
    after_file: []u8,
    before_text: []u8,
    after_text: []u8,
};

pub const Command = struct {
    label: []const u8,
    mem: Arena.State = .init,
    data: union(enum) { field: FieldCmd, name: NameCmd, snap: SnapCmd, data: DataCmd, files: FilesCmd, graph: GraphCmd },
    /// Set when a save of a prefab tab came right after this step.
    cross: ?SaveCross = null,
    /// A number no other step of the document has, given when the step is recorded. It names the
    /// step for `Doc.foldSteps` while older steps drop off the history.
    serial: Doc.StepSerial = @fromBackingInt(@intCast(0)),
};

pub const TabKind = enum {
    /// A scene file edited as the scene: its entities are the world, saving writes the scene.
    scene,
    /// A prefab file. The world holds one instance of it, in an otherwise empty scene; edits are
    /// overrides on that instance, and saving folds them into the file (`scene.applyTabToPrefab`).
    /// Entities added in the tab are new nodes below the root (below the selected node), and entities
    /// deleted from it are deleted nodes. There is no top level beside the root.
    prefab,
};

/// One open file. The active tab's state lives in the document itself (the world, the undo stacks,
/// `selection`, `dirty`); the other tabs keep theirs here until they are switched to.
pub const Tab = struct {
    path: []const u8,
    kind: TabKind,
    /// The scene text while the tab is not active.
    text: ?[]u8 = null,
    undo: std.ArrayList(Command) = .empty,
    redo: std.ArrayList(Command) = .empty,
    selection: std.ArrayList(u32) = .empty,
    dirty: bool = false,
    /// The prefab file's text in memory, while the tab is not active and its undo went past a save
    /// (`Doc.mem_file`).
    mem_file: ?[]u8 = null,
    /// The scenes that instance this file, found when the tab opened (`context_candidates`).
    candidates: FileList = .{},
    /// Per candidate: the files between it and this one (`Doc.contextVia`).
    cand_via: [16][]const u8 = @splat(""),
    /// The scene drawn greyed out around the file; null for none. A tab opens with the scene it was opened
    /// from when that scene holds the file, else with the scene the editor was started on when that one
    /// does, else with none.
    context: ?[]const u8 = null,
    signals: std.ArrayList([]u8) = .empty,
    signal_files: std.ArrayList([]u8) = .empty,
    signals_of: ?u64 = null,
};

/// The Hierarchy rows of one scene file that the user closed, by scene id. A row not listed is open.
pub const ClosedRows = struct { path: []const u8, sids: std.ArrayList(u32) = .empty };

const RuntimeSelection = struct { e: Entity, order: u32 };

/// A short list of file paths.
pub const FileList = struct {
    items: [16][]const u8 = undefined,
    len: usize = 0,

    pub fn slice(l: *const FileList) []const []const u8 {
        return l.items[0..l.len];
    }

    pub fn add(l: *FileList, path: []const u8) void {
        for (l.slice()) |p| if (std.mem.eql(u8, p, path)) return;
        if (l.len == l.items.len) return;
        l.items[l.len] = path;
        l.len += 1;
    }
};

const ComponentClip = struct { entry: u16, copy: Copy, copied_in_tab: []const u8 };

/// The scene id of the one instance in a prefab tab.
pub const prefab_root_id: u32 = 1;

/// How many files may sit between a context scene and the file it contains.
pub const max_context_depth: u32 = 8;

/// The scene a prefab tab starts from: one instance of the file, with the id `prefab_root_id`.
fn prefabTabText(gpa: Allocator, path: []const u8) Allocator.Error![]u8 {
    return gpa.print(".{{\n    .version = 1,\n    .entities = .{{\n        .{{\n            .id = {d},\n            .prefab = \"{f}\",\n        }},\n    }},\n}}\n", .{ prefab_root_id, std.zig.fmtString(path) });
}

fn keyIsPrefix(prefix: []const u32, key: []const u32) bool {
    return key.len > prefix.len and std.mem.eql(u32, prefix, key[0..prefix.len]);
}

/// The undo steps a tab keeps. One more drops the oldest.
pub const max_history = 300;

pub const Doc = struct {
    pub const StepSerial = enum(u64) { _ };

    gpa: Allocator,
    pool: Arena,
    strings: fields.Strings,
    host: Host,
    reg: *const scene.Registry,
    opts: Options,

    undo_stack: std.ArrayList(Command) = .empty,
    redo_stack: std.ArrayList(Command) = .empty,
    /// The field edit in progress (a drag or typing): later changes of the same component merge in.
    open: ?Command = null,
    dirty_before_open: bool = false,
    /// The copies `takeBefore` gave that `freeBytes` has not taken back.
    befores: std.ArrayList([*]const u8) = .empty,
    data_befores: std.AutoHashMapUnmanaged([*]const u8, Arena.State) = .empty,
    rebuild_pending: bool = false,
    data_buf: [16]scene.DataSet = undefined,
    graphs: scene.Store(anim.graph.Graph),
    graph_disk: scene.DiskSource = .{ .root = "" },
    graph_layers: scene.LayeredSource = undefined,
    graph_set: usize = 0,
    rigs: scene.Store(skel2d.Rig),
    rig_disk: scene.DiskSource = .{ .root = "" },
    rig_layers: scene.LayeredSource = undefined,
    /// The set of the `.skel2d` files, or null in a game without `skel2d`.
    rig_set: ?usize = null,
    sheets: scene.Store(sprite_anim.SpriteSheet),
    sheet_disk: scene.DiskSource = .{ .root = "" },
    sheet_layers: scene.LayeredSource = undefined,
    /// The set of the `.anim2d` files, or null in a game without `anim.install`.
    sheet_set: ?usize = null,
    bonemaps: bonemap_store.Store,
    bonemap_set: ?usize = null,
    file_report: [480]u8 = undefined,
    file_report_len: usize = 0,

    /// The scene ids of the selected entities, in the order they were selected. The last one is the
    /// primary: the gizmo and the Inspector's header follow it.
    selection: std.ArrayList(u32) = .empty,
    /// The entity selected in the Runtime section of the Hierarchy (`selectRuntime`). It has no scene
    /// id, so `selection` cannot hold it, and the two are never set together.
    runtime_selection: ?RuntimeSelection = null,
    /// The rows of the Runtime section that the user closed. A rebuild of the scene empties it.
    runtime_closed: std.AutoHashMapUnmanaged(Entity.Bits, void) = .empty,
    /// One entry per scene file with closed Hierarchy rows, for every file of the session and not only
    /// the open tabs. The session file keeps it (`Workspace`).
    closed_rows: std.ArrayList(ClosedRows) = .empty,
    mode: Mode = .edit,
    /// The scene as it was when Play was pressed; Stop builds it again.
    snapshot: ?[]u8 = null,
    dirty: bool = false,
    graph_edited: bool = false,
    /// The active prefab tab's file is served from memory (`written`), not from disk: undo went back
    /// past a save that changed its nodes. The disk keeps the saved file until the next save.
    mem_file: bool = false,
    /// How long the game took to rebuild itself the last time, in ms.
    last_reload_ms: f64 = 0,
    /// Counts the times the game built its scene again. A rebuild may free the world and every
    /// entity handle taken from it: a panel that started drawing with them stops when this changes.
    reloads: u32 = 0,
    /// Counts the changes of the edited world: a committed edit, an undo or redo, a rebuild of the
    /// scene. Panels that cache something derived from the world compare it.
    revision: u32 = 0,
    /// What `updateEdit` keeps of the scene's entities between frames: one cell per registered component of
    /// each, in the order the world lists them, and the bytes of each as the document has them.
    edit_cells: std.ArrayList(EditCell) = .empty,
    edit_held: std.ArrayList(u8) = .empty,
    /// Holds the copies of the components that name strings or slices (`EditCell.own`).
    edit_mem: Arena.State = .{},
    /// The `reloads` the cells were made at, and the one at which a change by an edit system was last reported.
    edit_built: ?u32 = null,
    edit_reported: ?u32 = null,
    shapes: std.AutoHashMapUnmanaged(u64, host_mod.ShapeList) = .empty,
    shapes_revision: u32 = 0,
    /// Open files. Empty until a second one opens; then `tabs[0]` is the scene in `Options`.
    tabs: std.ArrayList(Tab) = .empty,
    active_tab: usize = 0,
    /// A prefab or style file was written: the next rebuild reads the files again.
    files_changed: bool = false,
    files_written: u32 = 0,
    /// Whether tabs show their context scene (the toolbar's Context switch).
    context_on: bool = true,
    /// The context scene of the active tab, built (`context.zig`), or null.
    context: ?*context_mod.Context = null,
    /// Scene files this document wrote (a selection saved as a scene), served before the game's
    /// source so the next rebuild sees them whether or not the source is the disk.
    written: std.ArrayList(scene.EmbeddedFile) = .empty,
    written_source: scene.EmbeddedSource = .{ .files = &.{} },
    run_assets: ?*RunAssets,
    listed_problems_hash: u64 = 0,
    /// What `copyEntities` copied last, as scene text; null before the first copy. Every tab shares it.
    clip_text: ?[:0]u8 = null,
    pasted_hash: u64 = 0,
    pasted_times: u32 = 0,
    next_serial: u64 = 1,
    clip_component: ?ComponentClip = null,
    /// The moves and deletes of files since the owner last emptied the list. The strings live as long
    /// as the document.
    path_changes: std.ArrayList(PathChange) = .empty,

    pub fn assetRoot(d: *const Doc) []const u8 {
        return if (d.run_assets) |a| a.files.root() else "";
    }

    pub fn init(gpa: Allocator, host: Host, opts: Options) Doc {
        const run_assets = RunAssets.of(host.world(host.ctx));
        var d: Doc = .{
            .gpa = gpa,
            .pool = .init(gpa),
            .strings = .{ .gpa = gpa },
            .graphs = .init(gpa, scene.Source.none),
            .rigs = .init(gpa, scene.Source.none),
            .sheets = .init(gpa, scene.Source.none),
            .bonemaps = .init(gpa, if (run_assets) |a| &a.files else null),
            .run_assets = run_assets,
            .host = host,
            .reg = host.scene(host.ctx).prefabs.reg,
            .opts = opts,
        };
        d.setEditing(.{ .on = true });
        d.listProblems();
        return d;
    }

    /// Tells the run whether its scene is in edit mode (`ecs.RunLink.editing`), before the game builds the
    /// world of that mode, so a world the game ticks while it builds it starts in the right mode.
    fn setEditing(d: *Doc, o: struct { on: bool }) void {
        if (d.world().link) |link| link.editing = o.on;
    }

    fn listProblems(d: *Doc) void {
        const problems = d.refs().loaded.problems;
        var hash = std.hash.Wyhash.init(problems.len);
        const mark = ": error: ";
        for (problems) |p| hash.update(p[if (std.mem.find(u8, p, mark)) |at| at + mark.len else 0..]);
        const seen = hash.final();
        if (seen == d.listed_problems_hash) return;
        d.listed_problems_hash = seen;
        for (problems) |p| d.opts.console.add(.err, p);
        if (problems.len > 0) d.opts.console.warn("{s}: kept what the game cannot read ({d} above). The Inspector shows each on its entity, and Save writes them back", .{ d.activePath(), problems.len });
    }

    pub fn deinit(d: *Doc) void {
        d.path_changes.deinit(d.gpa);
        d.dropContext();
        d.host.files(d.host.ctx).* = scene.Source.none;
        d.written.deinit(d.gpa);
        d.shapes.deinit(d.gpa);
        d.clearStack(&d.undo_stack);
        d.clearStack(&d.redo_stack);
        d.undo_stack.deinit(d.gpa);
        d.redo_stack.deinit(d.gpa);
        if (d.open) |*c| d.freeCommand(c);
        if (d.snapshot) |s| d.gpa.free(s);
        d.edit_held.deinit(d.gpa);
        d.edit_cells.deinit(d.gpa);
        d.edit_mem.promote(d.gpa).deinit();
        d.selection.deinit(d.gpa);
        d.runtime_closed.deinit(d.gpa);
        for (d.closed_rows.items) |*rows| rows.sids.deinit(d.gpa);
        d.closed_rows.deinit(d.gpa);
        if (d.clip_text) |text| d.gpa.free(text);
        if (d.clip_component) |held| held.copy.deinit(d.gpa);
        for (d.tabs.items) |*t| {
            if (t.text) |x| d.gpa.free(x);
            if (t.mem_file) |x| d.gpa.free(x);
            d.dropSignals(t);
            t.selection.deinit(d.gpa);
            d.clearStack(&t.undo);
            d.clearStack(&t.redo);
            t.undo.deinit(d.gpa);
            t.redo.deinit(d.gpa);
        }
        d.tabs.deinit(d.gpa);
        d.graphs.deinit();
        d.rigs.deinit();
        d.sheets.deinit();
        d.bonemaps.deinit();
        d.strings.deinit();
        d.pool.deinit();
        d.befores.deinit(d.gpa);
        var held = d.data_befores.valueIterator();
        while (held.next()) |mem| mem.promote(d.gpa).deinit();
        d.data_befores.deinit(d.gpa);
    }

    // ------------------------------------------------------------------ access

    pub fn world(d: *const Doc) *ecs.World {
        return d.host.world(d.host.ctx);
    }

    pub fn refs(d: *const Doc) host_mod.SceneRefs {
        return d.host.scene(d.host.ctx);
    }

    pub fn entity(d: *const Doc, sid: u32) ?Entity {
        const e = d.refs().loaded.find(sid) orelse return null;
        return if (d.world().isAlive(e)) e else null;
    }

    /// The scene id of `e` when it belongs to the scene the document edits; null for an entity with no
    /// `SceneId` and for an entity of another scene loaded beside it.
    pub fn sidOf(d: *const Doc, e: Entity) ?u32 {
        const s = d.world().get(scene.SceneId, e) orelse return null;
        if (s.scope != d.refs().loaded.scope) return null;
        return s.id;
    }

    pub fn entryIndex(d: *const Doc, comp: []const u8) ?usize {
        return d.reg.find(comp);
    }

    pub fn primary(d: *const Doc) ?u32 {
        const ids = d.selection.items;
        return if (ids.len > 0) ids[ids.len - 1] else null;
    }

    pub fn primaryEntity(d: *const Doc) ?Entity {
        return if (d.primary()) |s| d.entity(s) else null;
    }

    pub fn isSelected(d: *const Doc, sid: u32) bool {
        return std.mem.findScalar(u32, d.selection.items, sid) != null;
    }

    pub fn select(d: *Doc, sid: ?u32) void {
        d.runtime_selection = null;
        d.selection.clearRetainingCapacity();
        if (sid) |s| d.selection.append(d.gpa, s) catch return;
    }

    /// Adds `sid` to the selection and makes it the primary.
    pub fn selectAlso(d: *Doc, sid: u32) Error!void {
        d.runtime_selection = null;
        if (std.mem.findScalar(u32, d.selection.items, sid)) |i| _ = d.selection.orderedRemove(i);
        try d.selection.append(d.gpa, sid);
    }

    pub fn toggleSelected(d: *Doc, sid: u32) Error!void {
        d.runtime_selection = null;
        if (std.mem.findScalar(u32, d.selection.items, sid)) |i| {
            _ = d.selection.orderedRemove(i);
        } else try d.selection.append(d.gpa, sid);
    }

    /// Makes `ids` the selection, the last of them the primary. With `extend` they join the selection
    /// instead. `ids` must not be `selection.items`.
    pub fn selectMany(d: *Doc, o: struct { ids: []const u32, extend: bool = false }) Error!void {
        std.debug.assert(o.ids.len == 0 or o.ids.ptr != d.selection.items.ptr);
        if (!o.extend) d.selection.clearRetainingCapacity();
        try d.selection.ensureUnusedCapacity(d.gpa, o.ids.len);
        for (o.ids) |sid| try d.selectAlso(sid);
    }

    /// Selects every entity `list` gives, without the root in a prefab tab. The primary stays the
    /// primary.
    pub fn selectAll(d: *Doc) Error!void {
        var all: std.ArrayList(Item) = .empty;
        defer all.deinit(d.gpa);
        try d.list(&all);
        const root: ?u32 = if (d.isPrefabTab()) prefab_root_id else null;
        const keep = if (d.primary() == root) null else d.primary();
        d.runtime_selection = null;
        d.selection.clearRetainingCapacity();
        try d.selection.ensureUnusedCapacity(d.gpa, all.items.len);
        for (all.items) |it| {
            if (it.sid != keep and it.sid != root) d.selection.appendAssumeCapacity(it.sid);
        }
        if (keep) |sid| {
            if (d.entity(sid) != null) d.selection.appendAssumeCapacity(sid);
        }
    }

    /// The entities of the game's world that the open scene does not hold, ascending by entity index:
    /// those with no `SceneId`, which code spawned, and those of another scene loaded beside this one.
    /// In edit mode they are what the game's setup and its edit systems generated. They are read-only,
    /// and `save` never writes them.
    pub fn listRuntime(d: *Doc, out: *std.ArrayList(Entity)) Error!void {
        out.clearRetainingCapacity();
        const w = d.world();
        var unnumbered = w.query(.{ecs.Without(scene.SceneId)}).chunks();
        while (unnumbered.next()) |ch| try out.appendSlice(d.gpa, ch.entities());
        const scope = d.refs().loaded.scope;
        var numbered = w.query(.{scene.SceneId}).chunks();
        while (numbered.next()) |ch| {
            for (ch.entities(), ch.slice(scene.SceneId)) |e, sid| {
                if (sid.scope != scope) try out.append(d.gpa, e);
            }
        }
        std.mem.sort(Entity, out.items, {}, struct {
            fn lt(_: void, a: Entity, b: Entity) bool {
                return a.index < b.index;
            }
        }.lt);
    }

    /// Selects an entity of `listRuntime` in place of the scene selection, or none with null. The
    /// Inspector shows its components with live values and edits nothing.
    pub fn selectRuntime(d: *Doc, e: ?Entity) void {
        d.selection.clearRetainingCapacity();
        d.runtime_selection = if (e) |live| .{ .e = live, .order = d.world().spawnOrder(live) } else null;
    }

    /// The entity `selectRuntime` selected, while that entity lives. Once the game destroyed it, nothing
    /// is selected, also after the world gave its slot to another entity.
    pub fn runtimeSelected(d: *Doc) ?Entity {
        const held = d.runtime_selection orelse return null;
        const w = d.world();
        if (w.isAlive(held.e) and w.spawnOrder(held.e) == held.order) return held.e;
        d.runtime_selection = null;
        return null;
    }

    /// The runtime entity a click at world point `at` selects: the one of `listRuntime` drawn on top
    /// there, as `pick` orders them, or null when none is there or `scene_hit` is in front of it.
    pub fn pickRuntime(d: *Doc, o: struct { at: m.Vec2, slack: f32, scene_hit: ?Hit = null }) Error!?Entity {
        var all: std.ArrayList(Entity) = .empty;
        defer all.deinit(d.gpa);
        try d.listRuntime(&all);
        var best: ?Hit = null;
        var found: ?Entity = null;
        for (all.items) |e| {
            for (d.shapesOf(e).slice()) |s| {
                if (!s.hit(o.at, o.slack)) continue;
                const h = Hit.of(0, s);
                if (best != null and !Hit.before({}, h, best.?)) continue;
                best = h;
                found = e;
            }
        }
        const front = best orelse return null;
        if (o.scene_hit) |behind| if (Hit.before({}, behind, front)) return null;
        return found;
    }

    /// The label of an entity of `listRuntime`: its `Name`, else "entity" and its index.
    pub fn runtimeLabel(d: *const Doc, buf: []u8, e: Entity) []const u8 {
        if (d.world().get(scene.Name, e)) |n| return n.str;
        return std.mem.print(buf, "entity {d}", .{e.index}) catch "entity";
    }

    pub fn runtimeRowOpen(d: *const Doc, e: Entity) bool {
        return !d.runtime_closed.contains(e.toBits());
    }

    pub fn setRuntimeRowOpen(d: *Doc, o: struct { e: Entity, open: bool }) Error!void {
        if (o.open) _ = d.runtime_closed.remove(o.e.toBits()) else try d.runtime_closed.put(d.gpa, o.e.toBits(), {});
    }

    fn closedRowsOf(d: *const Doc, path: []const u8) ?*ClosedRows {
        for (d.closed_rows.items) |*rows| if (std.mem.eql(u8, rows.path, path)) return rows;
        return null;
    }

    /// Whether the Hierarchy row of `sid` shows its children in the active tab. A row starts open.
    pub fn rowOpen(d: *const Doc, sid: u32) bool {
        const rows = d.closedRowsOf(d.activePath()) orelse return true;
        return std.mem.findScalar(u32, rows.sids.items, sid) == null;
    }

    pub fn setRowOpen(d: *Doc, o: struct { sid: u32, open: bool }) Error!void {
        const path = d.activePath();
        const at = if (d.closedRowsOf(path)) |rows| std.mem.findScalar(u32, rows.sids.items, o.sid) else null;
        if (o.open == (at == null)) return;
        if (at) |i| {
            _ = d.closedRowsOf(path).?.sids.swapRemove(i);
            return;
        }
        try d.setClosedRows(.{ .path = path, .sids = &.{o.sid}, .extend = true });
    }

    /// Makes `sids` the closed rows of the scene file `path`, open in a tab or not. With `extend` they
    /// join the rows that are closed already.
    pub fn setClosedRows(d: *Doc, o: struct { path: []const u8, sids: []const u32, extend: bool = false }) Error!void {
        const rows = d.closedRowsOf(o.path) orelse blk: {
            try d.closed_rows.append(d.gpa, .{ .path = try d.keptText(o.path) });
            break :blk &d.closed_rows.items[d.closed_rows.items.len - 1];
        };
        if (!o.extend) rows.sids.clearRetainingCapacity();
        try rows.sids.appendSlice(d.gpa, o.sids);
    }

    /// What a command given on the entity `one[0]` acts on: the whole selection when the entity is in
    /// it, else that entity alone.
    pub fn selectionWith(d: *const Doc, one: *const [1]u32) []const u32 {
        return if (d.isSelected(one[0])) d.selection.items else one;
    }

    fn selectTouched(d: *Doc, ids: []const u32) Error!void {
        for (ids) |sid| {
            if (!d.isSelected(sid)) return d.selectMany(.{ .ids = ids });
        }
    }

    /// The entities of `ids` that have no parent (`ChildOf`), at any depth, among `ids`: the ones a
    /// move or a reparent of `ids` acts on, since the others follow their parent. `ids` may be
    /// `selection.items`.
    pub fn topLevel(d: *Doc, ids: []const u32, out: *std.ArrayList(u32)) Error!void {
        out.clearRetainingCapacity();
        for (ids) |sid| {
            const e = d.entity(sid) orelse continue;
            var up = d.parentOf(e);
            var depth: u32 = 0;
            const below = while (up) |p| : (depth += 1) {
                if (depth > 4096) break false;
                if (d.sidOf(p)) |ps| {
                    if (std.mem.findScalar(u32, ids, ps) != null) break true;
                }
                up = d.parentOf(p);
            } else false;
            if (!below) try out.append(d.gpa, sid);
        }
    }

    /// The `Transform2D.pos` of entity `sid` when a drag can write it: null without a `Transform2D`,
    /// and when another component derives it.
    pub fn movablePos(d: *Doc, sid: u32) ?m.Vec2 {
        const e = d.entity(sid) orelse return null;
        const entry = d.reg.indexOf(transform.Transform2D) orelse return null;
        if (d.isDerived(e, entry) or d.isDriven(e, entry)) return null;
        return d.getField(m.Vec2, sid, d.reg.entries[entry].name, "pos") catch null;
    }

    pub fn unreadOf(d: *const Doc, e: Entity) ?*const scene.Unread {
        return d.world().get(scene.Unread, e);
    }

    pub fn placeholderOf(d: *const Doc, e: Entity) ?scene.Unread.Placeholder {
        return if (d.unreadOf(e)) |u| u.prefab else null;
    }

    /// The prefab node `e` is, or null for an entity that is not from a prefab that loads.
    pub fn nodeOf(d: *const Doc, e: Entity) ?scene.NodeRef {
        return scene.nodeOf(d.world(), d.refs().prefabs, e) catch null;
    }

    /// True for an entity the Hierarchy marks: the load kept something of it without reading it, or, in
    /// a prefab tab, the tab's file holds such a block for its node.
    pub fn hasUnread(d: *const Doc, e: Entity) bool {
        if (d.unreadOf(e) != null) return true;
        if (!d.isPrefabTab()) return false;
        const nr = d.nodeOf(e) orelse return false;
        for (nr.node.unread) |layer| if (std.mem.eql(u8, nr.node.sources[layer.source], d.activePath())) return true;
        return false;
    }

    fn refusePlaceholder(d: *Doc, e: Entity) Error!void {
        const held = d.placeholderOf(e) orelse return;
        d.opts.console.warn("#{d} stands in for {s}, which did not load: give it a prefab path that loads first", .{ d.sidOf(e) orelse 0, held.path });
        return error.Placeholder;
    }

    pub fn editable(d: *const Doc) bool {
        return d.mode == .edit;
    }

    pub fn canUndo(d: *const Doc) bool {
        return d.mode == .edit and (d.open != null or d.undo_stack.items.len > 0);
    }

    pub fn canRedo(d: *const Doc) bool {
        return d.mode == .edit and d.redo_stack.items.len > 0;
    }

    pub fn undoLabel(d: *const Doc) ?[]const u8 {
        if (d.open) |c| return c.label;
        if (d.undo_stack.items.len == 0) return null;
        return d.undo_stack.items[d.undo_stack.items.len - 1].label;
    }

    pub fn redoLabel(d: *const Doc) ?[]const u8 {
        if (d.redo_stack.items.len == 0) return null;
        return d.redo_stack.items[d.redo_stack.items.len - 1].label;
    }

    pub fn offersAdd(d: *const Doc, e: Entity, entry: usize) bool {
        return !d.world().hasId(e, d.reg.ids[entry]) and !d.isDerived(e, entry) and profile.visible(d.reg.entries[entry].dims);
    }

    /// True while the entity's component `entry` comes from another component's `scene_derives`:
    /// the game fills it in, the file does not hold it.
    pub fn isDerived(d: *const Doc, e: Entity, entry: usize) bool {
        const w = d.world();
        for (d.reg.entries, 0..) |_, i| {
            if (i == entry) continue;
            if (w.hasId(e, d.reg.ids[i]) and d.reg.derived_masks[i].has(d.reg.ids[entry])) return true;
        }
        return false;
    }

    pub fn isDriven(d: *const Doc, e: Entity, entry: usize) bool {
        if (d.reg.indexOf(transform.Transform2D)) |flat| {
            if (entry == flat) return camera2d.rigPlaces(d.world(), e);
        }
        if (comptime !profile.has3d) return false;
        const solid = d.reg.indexOf(transform.Transform3D) orelse return false;
        return entry == solid and camera3d.rigPose(d.world(), e) != null;
    }

    const EditCell = struct { e: Entity, entry: u16, at: u32, own: ?[*]align(16) u8 = null };

    fn namesMemory(f: *const scene.Field) bool {
        return switch (f.kind) {
            .string, .slice, .dynamic => true,
            .@"struct", .@"union" => for (f.fields) |*sub| {
                if (namesMemory(sub)) break true;
            } else false,
            .array, .list, .optional => if (f.elem) |elem| namesMemory(elem) else false,
            .bool, .int, .float, .@"enum", .vec2, .vec3, .quat, .color, .rect, .entity, .void => false,
        };
    }

    fn putBackSaved(f: *const scene.Field, o: struct { was: []const u8, own: []const u8, live: []u8 }) ?[]const u8 {
        var changed: ?[]const u8 = null;
        for (f.fields) |*sub| {
            if (sub.hint.runtime) continue;
            const part: @TypeOf(o) = .{ .was = o.was[sub.offset..][0..sub.size], .own = o.own[sub.offset..][0..sub.size], .live = o.live[sub.offset..][0..sub.size] };
            if (std.mem.eql(u8, part.was, part.live)) continue;
            if (sub.kind == .@"struct") {
                if (putBackSaved(sub, part)) |_| changed = sub.name;
                continue;
            }
            @memcpy(part.live, part.own);
            changed = sub.name;
        }
        return changed;
    }

    fn holdCell(d: *Doc, cell: *EditCell, live: []const u8) Error!void {
        @memcpy(d.edit_held.items[cell.at..][0..live.len], live);
        const f = &d.reg.entries[cell.entry].fields;
        if (!namesMemory(f)) return;
        var mem = d.edit_mem.promote(d.gpa);
        defer d.edit_mem = mem.state;
        const own = try mem.allocator().alignedAlloc(u8, .@"16", live.len);
        @memcpy(own, live);
        if (!fields.detach(.{ .f = f, .bytes = own, .pool = mem.allocator() })) return error.OutOfMemory;
        cell.own = own.ptr;
    }

    /// Runs the systems the game added with `edit = true` on the edited world (`World.updateEdit`), once a
    /// frame in edit mode. What they spawn has no scene id, so `save` never writes it. They must not change
    /// what `save` writes for a scene entity, and cannot:
    ///
    /// - Every saved field of a scene entity that differs after the systems ran gets the document's value
    ///   back in the same frame, from the document's own copy of its strings and slices.
    /// - The world drops a destroy of a scene entity, and an add or a remove of a registered component on
    ///   one (`World.edit_keep`).
    ///
    /// So `save`, `play` and a change of tab always read the scene's own values. The first such change after
    /// each build of the scene is reported in the console.
    pub fn updateEdit(d: *Doc, real_dt: f32) Error!void {
        if (d.mode != .edit) return;
        const w = d.world();
        const scope = d.refs().loaded.scope;
        const entries = d.reg.entries;
        var saved: ecs.Mask = .{};
        for (d.reg.ids[0..entries.len]) |id| saved.set(id);
        w.edit_keep = .{ .marker = ecs.componentId(scene.SceneId), .saved = saved };

        const before = profiler.zone("editor.edit_guard");
        var fresh = d.edit_built != d.reloads;
        while (true) {
            if (fresh) {
                d.edit_cells.clearRetainingCapacity();
                d.edit_held.clearRetainingCapacity();
                d.edit_mem.promote(d.gpa).deinit();
                d.edit_mem = .{};
                d.edit_built = d.reloads;
            }
            var at: usize = 0;
            var stale = false;
            var entities = w.query(.{scene.SceneId}).chunks();
            scan: while (entities.next()) |ch| {
                var present: [128]u16 = undefined;
                var n: usize = 0;
                if (ch.entities().len > 0) for (d.reg.ids[0..entries.len], 0..) |id, entry| {
                    if (entries[entry].size == 0 or n == present.len or !w.hasId(ch.entities()[0], id)) continue;
                    present[n] = @intCast(entry);
                    n += 1;
                };
                for (ch.entities(), ch.slice(scene.SceneId)) |e, sid| {
                    if (sid.scope != scope) continue;
                    for (present[0..n]) |entry| {
                        const live = w.componentBytes(e, d.reg.ids[entry]).?;
                        if (fresh) {
                            try d.edit_cells.append(d.gpa, .{ .e = e, .entry = entry, .at = @intCast(d.edit_held.items.len) });
                            try d.edit_held.appendNTimes(d.gpa, 0, live.len);
                            try d.holdCell(&d.edit_cells.items[at], live);
                        } else if (at == d.edit_cells.items.len or !d.edit_cells.items[at].e.eql(e) or d.edit_cells.items[at].entry != entry) {
                            stale = true;
                            break :scan;
                        } else if (!std.mem.eql(u8, live, d.edit_held.items[d.edit_cells.items[at].at..][0..live.len])) {
                            try d.holdCell(&d.edit_cells.items[at], live);
                        }
                        at += 1;
                    }
                }
            }
            if (!stale and at == d.edit_cells.items.len) break;
            fresh = true;
        }
        before.end();

        w.updateEdit(real_dt);

        const after = profiler.zone("editor.edit_guard");
        defer after.end();
        if (w.edit_refused) |refused| {
            const sid: u32 = if (w.get(scene.SceneId, refused.e)) |id| id.id else 0;
            if (d.edit_reported != d.reloads) {
                if (refused.id) |id| {
                    const name = for (d.reg.ids[0..entries.len], entries) |held, en| {
                        if (held == id) break en.name;
                    } else "SceneId";
                    d.opts.console.err("an edit system added or removed {s} on scene entity #{d}. The editor dropped the change. An edit system may only spawn entities and change the ones it spawned.", .{ name, sid });
                } else d.opts.console.err("an edit system destroyed scene entity #{d}. The editor dropped the change. An edit system may only spawn entities and change the ones it spawned.", .{sid});
            }
            d.edit_reported = d.reloads;
        }
        for (d.edit_cells.items) |*cell| {
            const en = &entries[cell.entry];
            const live = w.componentBytes(cell.e, d.reg.ids[cell.entry]) orelse continue;
            const was = d.edit_held.items[cell.at..][0..live.len];
            if (std.mem.eql(u8, was, live)) continue;
            const own: []const u8 = if (cell.own) |copy| copy[0..live.len] else was;
            if (putBackSaved(&en.fields, .{ .was = was, .own = own, .live = live })) |field| {
                if (cell.own != null) try d.ownStrings(&en.fields, live);
                if (d.edit_reported != d.reloads) d.opts.console.err("an edit system changed {s}.{s} of scene entity #{d}. The editor put the scene's value back, and does so every frame. An edit system may only spawn entities and change the ones it spawned.", .{ en.name, field, if (w.get(scene.SceneId, cell.e)) |id| id.id else 0 });
                d.edit_reported = d.reloads;
            }
            @memcpy(was, live);
        }
    }

    /// The scene as text, the way `save` writes the file.
    pub fn sceneBytes(d: *Doc) Error![]u8 {
        var out: std.Io.Writer.Allocating = .init(d.gpa);
        errdefer out.deinit();
        var diag: scene.Diag = .{};
        const r = d.refs();
        scene.save(d.world(), r.prefabs, &out.writer, .{ .diag = &diag, .scope = r.loaded.scope, .next_id = r.loaded.next_id }) catch |err| {
            d.opts.console.err("cannot write the scene: {s}", .{@errorName(err)});
            d.opts.console.lines(.err, diag.message());
            return error.SceneError;
        };
        return out.toOwnedSlice() catch error.OutOfMemory;
    }

    // ------------------------------------------------------------------ field edits

    /// A copy of the bytes of component `entry` of `e` as they are now, for `commit`.
    /// Hand it back with `freeBytes`: until then the cell texts of tile maps and the label texts it may name stay alive.
    pub fn takeBefore(d: *Doc, e: Entity, entry: usize) Error!Bytes {
        const b = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        if (d.reg.entries[entry].sync) |f| f(b, d.world(), e);
        const copy = try d.gpa.alignedAlloc(u8, .@"16", b.len);
        errdefer d.gpa.free(copy);
        @memcpy(copy, b);
        try d.befores.append(d.gpa, copy.ptr);
        d.pinTexts();
        return copy;
    }

    /// Takes back a copy that `takeBefore` or `takeDataBefore` gave.
    pub fn freeBytes(d: *Doc, b: Bytes) void {
        if (d.data_befores.fetchRemove(b.ptr)) |held| return held.value.promote(d.gpa).deinit();
        if (std.mem.findScalar([*]const u8, d.befores.items, b.ptr)) |i| {
            _ = d.befores.swapRemove(i);
            d.pinTexts();
        }
        d.gpa.free(b);
    }

    fn pinTexts(d: *Doc) void {
        if (d.world().resource(tilemap2d.Grids)) |g| g.pins = d.befores.items.len;
        if (d.world().resource(ui.Texts)) |t| t.pins = d.befores.items.len;
    }

    /// The document's copy of `text`, the same one for the same text. It lives as long as the document,
    /// so a live component or data file can name it.
    pub fn keptText(d: *Doc, text: []const u8) Allocator.Error![]const u8 {
        return d.strings.keep(d.pool.allocator(), text);
    }

    fn ownStrings(d: *Doc, f: *const scene.Field, bytes: []u8) Error!void {
        if (!fields.detach(.{ .f = f, .bytes = bytes, .pool = d.pool.allocator(), .shared = &d.strings })) return error.OutOfMemory;
    }

    /// Records that the live bytes of component `entry` of entity `sid` changed from `before`. With
    /// `merge` the change joins the edit in progress when that edit holds the same component of the
    /// same entity. With `extend` it joins an edit in progress of the same component whatever the
    /// entity, so one undo step holds the change of several entities. Otherwise it starts a new edit.
    /// Calls the game's `finalize`. The caller keeps `before`.
    pub fn commit(d: *Doc, o: struct { sid: u32, entry: usize, before: []const u8, merge: bool, extend: bool = false, label: []const u8 }) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const e = d.entity(o.sid) orelse return error.NoSuchEntity;
        const now = d.world().componentBytes(e, d.reg.ids[o.entry]) orelse return error.LacksComponent;
        const en = &d.reg.entries[o.entry];
        if (en.toFile) |f| f(now);
        if (en.sync) |f| f(now, d.world(), e);
        if (en.size > 0 and en.eql(o.before, now)) return;
        var same_entry = false;
        var held: ?*FieldItem = null;
        if (d.open) |*c| {
            if (c.data == .field and c.data.field.entry == o.entry) {
                same_entry = true;
                for (c.data.field.items.items) |*it| {
                    if (it.sid == o.sid) held = it;
                }
            }
        }
        const joins = same_entry and (o.extend or (o.merge and held != null));
        if (!joins) try d.closeEdit();
        const new = try d.dupeBytes(o.entry, now);
        errdefer new.deinit(d.gpa);
        if (joins and held != null) {
            held.?.new.deinit(d.gpa);
            held.?.new = new;
        } else {
            const old = try d.dupeBytes(o.entry, o.before);
            errdefer old.deinit(d.gpa);
            if (joins) {
                try d.open.?.data.field.items.append(d.gpa, .{ .sid = o.sid, .old = old, .new = new });
            } else {
                var mem: Arena = .init(d.gpa);
                errdefer mem.deinit();
                const label = try mem.allocator().dupe(u8, o.label);
                var items: std.ArrayList(FieldItem) = .empty;
                errdefer items.deinit(d.gpa);
                try items.append(d.gpa, .{ .sid = o.sid, .old = old, .new = new });
                d.open = .{ .label = label, .mem = mem.state, .data = .{ .field = .{ .entry = @intCast(o.entry), .items = items } } };
                d.dirty_before_open = d.dirty;
            }
        }
        d.dirty = true;
        d.revision +%= 1;
        if (d.host.finalize) |f| {
            if (f(d.host.ctx, e) == .scene) d.rebuild_pending = true;
        }
    }

    /// `commit` for an edit made to the primary while several entities are selected. `before` is
    /// component `entry` of the primary before the edit. Every field the edit changed is written to
    /// the same component of each other selected entity that has it, and the whole is one undo step.
    /// A vector, colour or rectangle field takes only the numbers that changed.
    pub fn commitSelection(d: *Doc, o: struct { entry: usize, before: []const u8, merge: bool, label: []const u8 }) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const from = d.primary() orelse return error.NoSuchEntity;
        if (!o.merge) try d.closeEdit();
        const en = &d.reg.entries[o.entry];
        const id = d.reg.ids[o.entry];
        const rest = d.selection.items[0 .. d.selection.items.len - 1];
        for (rest) |sid| {
            const e = d.entity(sid) orelse continue;
            if (d.placeholderOf(e) != null or d.isDerived(e, o.entry) or d.isDriven(e, o.entry)) continue;
            const src = d.world().componentBytes(d.entity(from) orelse return error.NoSuchEntity, id) orelse return error.LacksComponent;
            const live = d.world().componentBytes(e, id) orelse continue;
            if (en.toFile) |f| f(live);
            const was = try d.takeBefore(e, o.entry);
            defer d.freeBytes(was);
            fields.copyChanged(&en.fields, o.before, src, live);
            if (en.fromFile) |f| f(live);
            try d.commit(.{ .sid = sid, .entry = o.entry, .before = was, .merge = o.merge, .extend = true, .label = o.label });
        }
        try d.commit(.{ .sid = from, .entry = o.entry, .before = o.before, .merge = o.merge, .extend = true, .label = o.label });
    }

    /// Ends the edit in progress: it becomes one undo step, and a rebuild the edit asked for runs.
    pub fn closeEdit(d: *Doc) Error!void {
        if (d.open) |c| {
            d.open = null;
            try d.pushUndo(c);
        }
        if (d.rebuild_pending) {
            d.rebuild_pending = false;
            try d.rebuild();
        }
    }

    /// Takes back the field edit in progress: its components hold what they held before it, the
    /// selection stays, and no undo step is left. An edit of another kind is ended as `closeEdit`
    /// ends it.
    pub fn cancelEdit(d: *Doc) Error!void {
        var c = d.open orelse return;
        if (c.data != .field) return d.closeEdit();
        d.open = null;
        defer d.freeCommand(&c);
        const selected = d.gpa.dupe(u32, d.selection.items) catch return error.OutOfMemory;
        defer d.gpa.free(selected);
        try d.apply(.{ .c = c, .backwards = true });
        try d.selectMany(.{ .ids = selected });
        d.dirty = d.dirty_before_open;
    }

    fn dupeBytes(d: *Doc, entry: usize, b: []const u8) Error!Copy {
        const copy: Copy = try .init(.{ .gpa = d.gpa, .f = &d.reg.entries[entry].fields, .from = b });
        fields.mapEntities(&d.reg.entries[entry].fields, copy.bytes, d, encodeRef);
        return copy;
    }

    fn encodeRef(d: *Doc, e: Entity) Entity {
        if (e.isNull() or !d.world().isAlive(e)) return Entity.fromBits(0);
        const sid = d.sidOf(e) orelse return Entity.fromBits(0);
        return Entity.fromBits(@intCast(sid + 1));
    }

    fn decodeRef(d: *Doc, e: Entity) Entity {
        const bits = e.toBits();
        if (bits == 0) return Entity.null_entity;
        return d.entity(@intCast(bits - 1)) orelse Entity.null_entity;
    }

    /// Sets `path` (dotted field names, "" for the whole component) of component `comp` of entity
    /// `sid` to `value`: a number, bool, enum, `Vec2`, `Color`, `Rect` or struct of the field's exact
    /// size, or a string for a string field. One undo step.
    pub fn setField(d: *Doc, sid: u32, comp: []const u8, path: []const u8, value: anytype) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        try d.refusePlaceholder(e);
        const entry = d.entryIndex(comp) orelse return error.NoSuchComponent;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, path) orelse return error.NoSuchField;
        const en = &d.reg.entries[entry];
        if (en.toFile) |f| f(live);
        const before = try d.takeBefore(e, entry);
        defer d.freeBytes(before);
        const T = @TypeOf(value);
        const is_text = comptime (@typeInfo(T) == .pointer);
        if (is_text) {
            if (loc.field.kind != .string) return error.WrongValueSize;
            const dup = try d.keptText(value);
            fields.setSlice(live[loc.offset..][0..loc.field.size], dup.ptr, dup.len);
        } else {
            if (@sizeOf(T) != loc.field.size) return error.WrongValueSize;
            @memcpy(live[loc.offset..][0..loc.field.size], std.mem.asBytes(&value));
        }
        if (!loc.field.hint.runtime) {
            if (en.fromFile) |f| f(live);
        }
        try d.commit(.{ .sid = sid, .entry = entry, .before = before, .merge = false, .label = "Edit" });
        try d.closeEdit();
    }

    /// Reads `path` of component `comp` of entity `sid` as `T`.
    pub fn getField(d: *Doc, T: type, sid: u32, comp: []const u8, path: []const u8) Error!T {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const entry = d.entryIndex(comp) orelse return error.NoSuchComponent;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, path) orelse return error.NoSuchField;
        if (@sizeOf(T) != loc.field.size) return error.WrongValueSize;
        var out: T = undefined;
        @memcpy(std.mem.asBytes(&out), live[loc.offset..][0..loc.field.size]);
        return out;
    }

    /// Reads a string field.
    pub fn getString(d: *Doc, sid: u32, comp: []const u8, path: []const u8) Error![]const u8 {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const entry = d.entryIndex(comp) orelse return error.NoSuchComponent;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, path) orelse return error.NoSuchField;
        if (loc.field.kind != .string) return error.WrongValueSize;
        return scene.pick.sliceBytes(live[loc.offset..][0..loc.field.size]);
    }

    /// The local `Transform3D` of entity `sid`.
    pub fn getTransform3D(d: *Doc, sid: u32) Error!transform.Transform3D {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const t = d.world().get(transform.Transform3D, e) orelse return error.LacksComponent;
        return t.*;
    }

    /// Sets the local `Transform3D` of entity `sid` (a gizmo drag; `merge` joins the edit in progress,
    /// so a drag is one undo step once `closeEdit` runs). `extend` is `commit`'s: a drag of several
    /// entities is one undo step.
    pub fn setTransform3D(d: *Doc, o: struct { sid: u32, t: transform.Transform3D, merge: bool = false, extend: bool = false, label: []const u8 }) Error!void {
        const e = d.entity(o.sid) orelse return error.NoSuchEntity;
        try d.refusePlaceholder(e);
        const entry = d.reg.indexOf(transform.Transform3D) orelse return error.NoSuchComponent;
        if (d.isDerived(e, entry) or d.isDriven(e, entry)) return error.IsDerived;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const fs = &d.reg.entries[entry].fields;
        const before = try d.takeBefore(e, entry);
        defer d.freeBytes(before);
        inline for (.{ .{ "pos", o.t.pos }, .{ "rot", o.t.rot }, .{ "scale", o.t.scale } }) |kv| {
            const loc = fields.locate(fs, kv[0]) orelse return error.NoSuchField;
            const v = kv[1];
            @memcpy(live[loc.offset..][0..@sizeOf(@TypeOf(v))], std.mem.asBytes(&v));
        }
        try d.commit(.{ .sid = o.sid, .entry = entry, .before = before, .merge = o.merge, .extend = o.extend, .label = o.label });
    }

    /// Moves the entity's `Transform2D.pos` (a drag; `merge` joins the edit in progress, and `extend`
    /// is `commit`'s).
    pub fn setPos(d: *Doc, o: struct { sid: u32, pos: m.Vec2, merge: bool = false, extend: bool = false }) Error!void {
        const e = d.entity(o.sid) orelse return error.NoSuchEntity;
        try d.refusePlaceholder(e);
        const entry = d.reg.indexOf(transform.Transform2D) orelse return error.NoSuchComponent;
        if (d.isDerived(e, entry) or d.isDriven(e, entry)) return error.IsDerived;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, "pos") orelse return error.NoSuchField;
        const before = try d.takeBefore(e, entry);
        defer d.freeBytes(before);
        @memcpy(live[loc.offset..][0..8], std.mem.asBytes(&o.pos));
        try d.commit(.{ .sid = o.sid, .entry = entry, .before = before, .merge = o.merge, .extend = o.extend, .label = "Move" });
    }

    /// `t.rot` is in radians; the scene file stores it as `rot_deg` in degrees. `merge` and `extend` are
    /// `commit`'s, and `label` names the undo step.
    pub fn setTransform2D(d: *Doc, o: struct { sid: u32, t: transform.Transform2D, merge: bool = false, extend: bool = false, label: []const u8 }) Error!void {
        const e = d.entity(o.sid) orelse return error.NoSuchEntity;
        try d.refusePlaceholder(e);
        const entry = d.reg.indexOf(transform.Transform2D) orelse return error.NoSuchComponent;
        if (d.isDerived(e, entry) or d.isDriven(e, entry)) return error.IsDerived;
        const live = d.world().get(transform.Transform2D, e) orelse return error.LacksComponent;
        const before = try d.takeBefore(e, entry);
        defer d.freeBytes(before);
        live.pos = o.t.pos;
        live.rot = o.t.rot;
        live.scale = o.t.scale;
        try d.commit(.{ .sid = o.sid, .entry = entry, .before = before, .merge = o.merge, .extend = o.extend, .label = o.label });
    }

    pub fn reloadTimed(d: *Doc, o: struct { bytes: []const u8, starts_play: bool = false }) void {
        const t0 = sokol_time.now();
        const refresh = d.files_changed;
        d.retryFailedLoads();
        const prefabs = d.refs().prefabs;
        if (refresh) prefabs.refresh() catch |err| d.opts.console.err("cannot refresh the prefabs: {s}", .{@errorName(err)});
        d.host.reload(d.host.ctx, .{ .bytes = o.bytes, .path = d.activePath(), .prefab = d.isPrefabTab(), .restore = d.mode != .edit, .starts_play = o.starts_play });
        d.reloads +%= 1;
        d.revision +%= 1;
        d.runtime_selection = null;
        d.runtime_closed.clearRetainingCapacity();
        if (refresh) {
            d.refs().prefabs.releaseRetired();
            d.files_changed = false;
        }
        if (d.mode == .edit) if (d.graphHost()) |h| h.resetMaterialLive();
        d.last_reload_ms = sokol_time.ms(sokol_time.since(t0));
        d.opts.console.info("scene rebuilt in {d:.1} ms", .{d.last_reload_ms});
        d.listProblems();
    }

    /// Rebuilds the game's scene from the scene as it is now: derived state follows the edits.
    pub fn rebuild(d: *Doc) Error!void {
        const bytes = try d.sceneBytes();
        defer d.gpa.free(bytes);
        d.reloadTimed(.{ .bytes = bytes });
    }

    // ------------------------------------------------------------------ hierarchy edits

    /// Makes `parent` (a scene id, or null for the scene's top level) the parent of the entities
    /// `ids`. With `.world` an entity stays where it is in the world (its local transform is
    /// recomputed), with `.local` its local transform stays and it moves with the new parent. Works for
    /// `Transform2D` and `Transform3D` entities; an entity and its parent must have the same kind. One
    /// undo step. A parent that is one of the entities or below it is `error.Cycle`.
    ///
    /// Only the entities `topLevel` gives move: an entity whose parent is in `ids` too stays under it.
    /// With more than one id, `parent` itself is left out when it is among them. `ids` may be
    /// `selection.items`. `error.NoSuchEntity` when none of `ids` is an entity.
    ///
    /// In a prefab tab the top level is the root: the root has no parent (`error.PrefabRoot`), null
    /// means the root, and the new parent must be a node the file itself holds (not one that comes
    /// from a nested prefab), or the move could not be saved (`error.NotSavable`).
    pub fn reparent(d: *Doc, o: struct { ids: []const u32, parent: ?u32, keep: transform.Keep = .world }) Error!void {
        if (o.ids.len == 0) return;
        var parent = o.parent;
        if (parent) |ps| _ = d.entity(ps) orelse return error.NoSuchEntity;
        const tab = d.isPrefabTab();
        var tops: std.ArrayList(u32) = .empty;
        defer tops.deinit(d.gpa);
        try d.topLevel(o.ids, &tops);
        if (tops.items.len == 0) return error.NoSuchEntity;
        var moved: std.ArrayList(u32) = .empty;
        defer moved.deinit(d.gpa);
        for (tops.items) |sid| {
            if (o.ids.len > 1 and o.parent == sid) continue;
            const e = d.entity(sid) orelse continue;
            try d.refusePlaceholder(e);
            if (tab and sid == prefab_root_id) {
                d.opts.console.warn("the root of a prefab file has no parent", .{});
                return error.PrefabRoot;
            }
            try moved.append(d.gpa, sid);
        }
        if (tab and moved.items.len > 0) {
            if (parent == null) parent = prefab_root_id;
            if (!d.isOwnNode(d.entity(parent.?).?)) {
                d.opts.console.warn("#{d} comes from a nested prefab: a node cannot be moved under it, because the file could not say where it went", .{parent.?});
                return error.NotSavable;
            }
        }
        const par: ?Entity = if (parent) |ps| d.entity(ps) else null;
        var at: usize = 0;
        while (at < moved.items.len) {
            const e = d.entity(moved.items[at]).?;
            const there = if (d.parentOf(e)) |cur| par != null and par.?.eql(cur) else par == null;
            if (there) {
                _ = moved.orderedRemove(at);
                continue;
            }
            try d.checkParentable(e, par);
            at += 1;
        }
        if (moved.items.len == 0) return;
        const Ctx = struct { ids: []const u32, parent: ?u32, keep: transform.Keep };
        _ = try d.structural(if (o.keep == .world) "Reparent" else "Reparent (keep local)", Ctx{ .ids = moved.items, .parent = parent, .keep = o.keep }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const to: ?Entity = if (c.parent) |ps| dd.entity(ps) else null;
                for (c.ids) |sid| try dd.setParentOf(dd.entity(sid).?, to, c.keep);
                try dd.selectTouched(c.ids);
                return null;
            }
        }.run);
    }

    /// The checks `transform.setParent2D` and `setParent3D` make, so a refusal costs no rebuild.
    fn checkParentable(d: *Doc, e: Entity, par: ?Entity) Error!void {
        const w = d.world();
        const three = w.has(transform.Transform3D, e);
        const own = three or w.has(transform.Transform2D, e);
        const same = if (par) |p| (if (three) w.has(transform.Transform3D, p) else w.has(transform.Transform2D, p)) else true;
        if (!own or !same) {
            d.opts.console.warn("#{d} and its new parent need the same kind of transform (Transform2D or Transform3D)", .{d.sidOf(e) orelse 0});
            return error.NoTransform;
        }
        if (par) |p| if (transform.isDescendantOf(w, p, e)) return error.Cycle;
    }

    /// `transform.setParent2D` or `setParent3D`, whichever the entity's transform asks for.
    fn setParentOf(d: *Doc, ent: Entity, par: ?Entity, keep: transform.Keep) Error!void {
        const w = d.world();
        const r = if (w.has(transform.Transform3D, ent))
            transform.setParent3D(w, ent, par, keep)
        else
            transform.setParent2D(w, ent, par, keep);
        r catch |err| switch (err) {
            error.Cycle => return error.Cycle,
            error.Dead => return error.NoSuchEntity,
            error.NoTransform => {
                d.opts.console.warn("#{d} and its new parent need the same kind of transform (Transform2D or Transform3D)", .{d.sidOf(ent) orelse 0});
                return error.NoTransform;
            },
        };
    }

    /// Whether the file the active tab edits holds `e` itself: the root, a node of its own list, or an
    /// entity added in the tab. A node that comes from a nested or base prefab is not.
    fn isOwnNode(d: *Doc, e: Entity) bool {
        const w = d.world();
        if (!w.has(scene.PrefabChild, e)) return true;
        const nr = (scene.nodeOf(w, d.refs().prefabs, e) catch return false) orelse return false;
        return nr.template.tree and nr.node.key.len == 1;
    }

    /// Where an entity added in a prefab tab goes: the selected node, else the root. Refuses a parent
    /// the file cannot hold new nodes under, and a game that has no `ChildOf`.
    fn tabParent(d: *Doc) Error!u32 {
        try d.tabAddable();
        var sid = prefab_root_id;
        if (d.primary()) |s| {
            if (d.entity(s) != null) sid = s;
        }
        if (!d.isOwnNode(d.entity(sid).?)) {
            d.opts.console.warn("#{d} comes from a nested prefab: select a node of this file to add under", .{sid});
            return error.NotSavable;
        }
        return sid;
    }

    /// Whether the file of the active prefab tab can hold nodes of its own at all.
    fn tabAddable(d: *Doc) Error!void {
        if (d.reg.indexOf(transform.ChildOf) == null) {
            d.opts.console.err("this game does not register ChildOf, so a prefab file has only its root", .{});
            return error.NoHierarchy;
        }
        const root = d.entity(prefab_root_id) orelse return error.NoSuchEntity;
        const link = d.world().get(scene.PrefabLink, root) orelse return error.NotAnInstance;
        var diag: scene.Diag = .{};
        const t = d.refs().prefabs.get(link.path, &diag) catch return error.SceneError;
        if (!t.tree and t.nodes.len > 1) {
            d.opts.console.err("{s} is a variant of a prefab that has children: add nodes to the base prefab", .{link.path});
            return error.NotSavable;
        }
    }

    /// Makes `e` (new in a prefab tab) a child of `parent`.
    fn attachTo(d: *Doc, e: Entity, parent: Entity, keep: transform.Keep) Error!void {
        const w = d.world();
        if (w.has(transform.Transform3D, e) and w.has(transform.Transform3D, parent)) return d.setParentOf(e, parent, keep);
        if (w.has(transform.Transform2D, e) and w.has(transform.Transform2D, parent)) return d.setParentOf(e, parent, keep);
        const ci = d.reg.indexOf(transform.ChildOf) orelse return error.NoHierarchy;
        const en = &d.reg.entries[ci];
        if (!w.hasId(e, d.reg.ids[ci])) en.add(w, e);
        const loc = fields.locate(&en.fields, "parent") orelse return error.NoSuchField;
        const b = w.componentBytes(e, d.reg.ids[ci]) orelse return error.LacksComponent;
        @memcpy(b[loc.offset..][0..@sizeOf(Entity)], std.mem.asBytes(&parent));
    }

    // ------------------------------------------------------------------ structural edits

    fn structural(d: *Doc, label: []const u8, ctx: anytype, comptime body: fn (@TypeOf(ctx), *Doc) Error!?u32) Error!?u32 {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const before = try d.sceneBytes();
        errdefer d.gpa.free(before);
        const sel_before = try d.gpa.dupe(u32, d.selection.items);
        errdefer d.gpa.free(sel_before);
        const made = body(ctx, d) catch |err| {
            // The world may be half changed: build it again from what it was.
            d.reloadTimed(.{ .bytes = before });
            d.selection.clearRetainingCapacity();
            d.selection.appendSliceAssumeCapacity(sel_before);
            return err;
        };
        const after = try d.sceneBytes();
        errdefer d.gpa.free(after);
        d.reloadTimed(.{ .bytes = after });
        const sel_after = try d.gpa.dupe(u32, d.selection.items);
        errdefer d.gpa.free(sel_after);
        var mem: Arena = .init(d.gpa);
        errdefer mem.deinit();
        try d.pushUndo(.{ .label = try mem.allocator().dupe(u8, label), .mem = mem.state, .data = .{ .snap = .{ .before = before, .after = after, .sel_before = sel_before, .sel_after = sel_after } } });
        d.dirty = true;
        return made;
    }

    /// A new entity with a scene id, a name and the components of `Options.new_entity_components`, placed at
    /// `at` (a 2D scene) or `at3` (a 3D scene) when it has a position of that kind. In a prefab tab it is a new
    /// node of the file: a child of the selected node, else of the root, at the parent's origin.
    pub fn createEntity(d: *Doc, o: struct { name: []const u8, at: ?m.Vec2 = null, at3: ?m3.Vec3 = null }) Error!u32 {
        const Ctx = struct { name: []const u8, at: ?m.Vec2, at3: ?m3.Vec3, parent: ?u32 };
        const parent: ?u32 = if (d.mode == .edit and d.isPrefabTab()) try d.tabParent() else null;
        const r = (try d.structural("Create entity", Ctx{ .name = o.name, .at = o.at, .at3 = o.at3, .parent = parent }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const loaded = dd.refs().loaded;
                const sid = loaded.next_id;
                loaded.next_id += 1;
                const w = dd.world();
                const e = w.spawn(.{scene.SceneId{ .id = sid, .scope = loaded.scope }});
                for (dd.opts.new_entity_components) |cn| {
                    if (dd.entryIndex(cn)) |i| dd.reg.entries[i].add(w, e);
                }
                if (c.name.len > 0) w.add(e, scene.Name{ .str = try dd.pool.allocator().dupe(u8, c.name) });
                if (c.parent) |ps| {
                    try dd.attachTo(e, dd.entity(ps).?, .local);
                } else {
                    if (c.at) |p| dd.writePos(e, p);
                    if (c.at3) |p| dd.writePos3(e, p);
                }
                dd.select(sid);
                return sid;
            }
        }.run)).?;
        return r;
    }

    /// A new entity named after the image `texture` (a path below the asset folder), with a
    /// `Transform2D` at `at` and a `Sprite2D` that draws the image, as one undo step. In a prefab tab
    /// it is a new node, like `createEntity`. `error.LacksComponent` when the game registers no
    /// `Sprite2D` or no `Transform2D`.
    pub fn createSprite(d: *Doc, o: struct { texture: []const u8, at: m.Vec2 }) Error!u32 {
        const Ctx = struct { texture: []const u8, at: m.Vec2, parent: ?u32, entries: [2]usize };
        const entries = [2]usize{ d.reg.indexOf(transform.Transform2D) orelse return error.LacksComponent, d.reg.indexOf(sprite2d.Sprite2D) orelse return error.LacksComponent };
        const parent: ?u32 = if (d.mode == .edit and d.isPrefabTab()) try d.tabParent() else null;
        const r = (try d.structural("Add sprite", Ctx{ .texture = o.texture, .at = o.at, .parent = parent, .entries = entries }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const loaded = dd.refs().loaded;
                const sid = loaded.next_id;
                loaded.next_id += 1;
                const w = dd.world();
                const e = w.spawn(.{scene.SceneId{ .id = sid, .scope = loaded.scope }});
                for (dd.opts.new_entity_components) |cn| {
                    if (dd.entryIndex(cn)) |i| dd.reg.entries[i].add(w, e);
                }
                for (c.entries) |i| {
                    if (w.componentBytes(e, dd.reg.ids[i]) == null) dd.reg.entries[i].add(w, e);
                }
                const pool = dd.pool.allocator();
                w.add(e, scene.Name{ .str = try pool.dupe(u8, std.Io.Dir.path.stem(c.texture)) });
                w.get(sprite2d.Sprite2D, e).?.texture = try pool.dupe(u8, c.texture);
                dd.writePos(e, c.at);
                if (c.parent) |ps| try dd.attachTo(e, dd.entity(ps).?, .world);
                dd.select(sid);
                return sid;
            }
        }.run)).?;
        return r;
    }

    /// A new entity named after the model file `mesh` (a path below the asset folder), or after the shape of a
    /// `builtin:` mesh, with a `Transform3D` at world position `at` and a `Mesh3D` that draws it, as one undo step.
    /// In a prefab tab it is a new node, like `createEntity`. `error.LacksComponent` when the game registers no
    /// `Mesh3D` or no `Transform3D`.
    pub fn createModel(d: *Doc, o: struct { mesh: []const u8, at: m3.Vec3 }) Error!u32 {
        const Ctx = struct { mesh: []const u8, at: m3.Vec3, parent: ?u32, entries: [2]usize };
        const entries = [2]usize{ d.reg.indexOf(transform.Transform3D) orelse return error.LacksComponent, d.reg.indexOf(render3d_comps.Mesh3D) orelse return error.LacksComponent };
        const parent: ?u32 = if (d.mode == .edit and d.isPrefabTab()) try d.tabParent() else null;
        const r = (try d.structural("Add model", Ctx{ .mesh = o.mesh, .at = o.at, .parent = parent, .entries = entries }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const loaded = dd.refs().loaded;
                const sid = loaded.next_id;
                loaded.next_id += 1;
                const w = dd.world();
                const e = w.spawn(.{scene.SceneId{ .id = sid, .scope = loaded.scope }});
                for (dd.opts.new_entity_components) |cn| {
                    if (dd.entryIndex(cn)) |i| dd.reg.entries[i].add(w, e);
                }
                for (c.entries) |i| {
                    if (w.componentBytes(e, dd.reg.ids[i]) == null) dd.reg.entries[i].add(w, e);
                }
                const pool = dd.pool.allocator();
                const stem = std.Io.Dir.path.stem(c.mesh);
                const name = if (std.mem.startsWith(u8, stem, "builtin:")) stem["builtin:".len..] else stem;
                w.add(e, scene.Name{ .str = try pool.dupe(u8, name) });
                w.get(render3d_comps.Mesh3D, e).?.mesh = try pool.dupe(u8, c.mesh);
                dd.writePos3(e, c.at);
                if (c.parent) |ps| try dd.attachTo(e, dd.entity(ps).?, .world);
                dd.select(sid);
                return sid;
            }
        }.run)).?;
        return r;
    }

    /// Makes an entity of the prefab file at `path`, with the same tree and overrides of nothing.
    /// `error.NotSavable` for a file that `checkNoCycle` refuses.
    pub fn instantiatePrefab(d: *Doc, path: []const u8, at: ?m.Vec2) Error!u32 {
        return d.instantiateAt(path, at, null);
    }

    /// `instantiatePrefab` for a 3D scene: the instance's root is placed at world position `at`.
    pub fn instantiatePrefab3(d: *Doc, path: []const u8, at: m3.Vec3) Error!u32 {
        return d.instantiateAt(path, null, at);
    }

    fn instantiateAt(d: *Doc, path: []const u8, at: ?m.Vec2, at3: ?m3.Vec3) Error!u32 {
        const Ctx = struct { path: []const u8, at: ?m.Vec2, at3: ?m3.Vec3, parent: ?u32 };
        var parent: ?u32 = null;
        if (d.mode == .edit) {
            if (d.isPrefabTab()) parent = try d.tabParent();
            try d.checkNoCycle(.{ .path = path });
        }
        const r = (try d.structural("Add prefab", Ctx{ .path = path, .at = at, .at3 = at3, .parent = parent }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const sid = dd.refs().loaded.next_id;
                const e = try dd.spawnInstance(c.path);
                if (c.at) |p| dd.writePos(e, p);
                if (c.at3) |p| dd.writePos3(e, p);
                if (c.parent) |ps| try dd.attachTo(e, dd.entity(ps).?, .world);
                dd.select(sid);
                return sid;
            }
        }.run)).?;
        return r;
    }

    fn spawnInstance(d: *Doc, path: []const u8) Error!Entity {
        const rf = d.refs();
        const sid = rf.loaded.next_id;
        rf.loaded.next_id += 1;
        var diag: scene.Diag = .{};
        return scene.instantiate(d.world(), rf.prefabs, path, .{ .id = sid, .next_id = &rf.loaded.next_id, .scope = rf.loaded.scope, .diag = &diag }) catch {
            d.opts.console.lines(.err, diag.message());
            return error.SceneError;
        };
    }

    /// Places an instance of the prefab file `path` at each world position of `at`, under entity
    /// `parent` (null: no parent, or the root in a prefab tab), as one undo step that leaves the
    /// selection alone. A 2D instance takes x and y of a position. `rot` turns the root of a 3D
    /// instance on top of the rotation the prefab gives it. A position is skipped when an
    /// instance of `path` with that parent is already within `slack` of it, so painting over a filled
    /// cell adds nothing. A 3D instance there that is turned another way than `rot` gives is deleted
    /// first and the position filled, in the same undo step. An instance that is a node of another
    /// prefab's tree stays. No undo step when every position is skipped. `error.NoTransform` for a
    /// prefab that `checkStampable` refuses, and `error.NotSavable` for one that `checkNoCycle` refuses.
    pub fn stampPrefab(d: *Doc, o: struct { path: []const u8, parent: ?u32, at: []const m3.Vec3, rot: m3.Quat = .{}, slack: f32 }) Error!void {
        const parent = try d.stampParent(.{ .paths = &.{o.path}, .parent = o.parent });
        var free: std.ArrayList(m3.Vec3) = .empty;
        defer free.deinit(d.gpa);
        var there: std.ArrayList(u32) = .empty;
        defer there.deinit(d.gpa);
        var turned: std.ArrayList(u32) = .empty;
        defer turned.deinit(d.gpa);
        var diag: scene.Diag = .{};
        const made = d.refs().prefabs.get(o.path, &diag) catch return error.SceneError;
        const entry3 = d.reg.indexOf(transform.Transform3D);
        const root3 = if (entry3) |i| made.root().find(i) else null;
        const want: ?m3.Quat = if (root3) |bytes| o.rot.mul(std.mem.bytesToValue(transform.Transform3D, bytes[0..@sizeOf(transform.Transform3D)]).rot).normalized() else null;
        const tab = d.isPrefabTab();
        for (o.at) |p| {
            there.clearRetainingCapacity();
            try d.stampsAt(.{ .path = o.path, .parent = parent, .at = &.{p}, .slack = o.slack, .out = &there });
            var filled = false;
            for (there.items) |sid| {
                const e = d.entity(sid).?;
                const g = transform.computeWorld3D(d.world(), e);
                const same = want == null or g == null or @abs(g.?.rot.dot(want.?)) > 1 - 1e-5;
                if (same or (!tab and d.world().has(scene.PrefabChild, e))) filled = true else try turned.append(d.gpa, sid);
            }
            if (filled) continue;
            const listed = for (free.items) |q| {
                if (q.sub(p).length() <= o.slack) break true;
            } else false;
            if (!listed) try free.append(d.gpa, p);
        }
        if (free.items.len == 0) return;
        if (turned.items.len > 0) try d.removeEntities(.{ .ids = turned.items, .label = "Stamp prefab", .keeps_selection = true });
        const removal: ?StepSerial = if (turned.items.len > 0) d.lastStep() else null;
        const Ctx = struct { path: []const u8, parent: ?u32, at: []const m3.Vec3, rot: m3.Quat };
        _ = try d.structural("Stamp prefab", Ctx{ .path = o.path, .parent = parent, .at = free.items, .rot = o.rot }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                for (c.at) |p| {
                    const e = try dd.spawnInstance(c.path);
                    if (dd.world().get(transform.Transform3D, e)) |t| {
                        dd.writePos3(e, p);
                        if (!std.meta.eql(c.rot, m3.Quat{})) t.rot = c.rot.mul(t.rot).normalized();
                    } else dd.writePos(e, .{ .x = p.x, .y = p.y });
                    if (c.parent) |ps| try dd.attachTo(e, dd.entity(ps).?, .world);
                }
                return null;
            }
        }.run);
        if (removal) |step| try d.foldSteps(step);
    }

    fn stampParent(d: *Doc, o: struct { paths: []const []const u8, parent: ?u32 }) Error!?u32 {
        if (d.mode != .edit) return error.NotInEditMode;
        for (o.paths) |path| try d.checkStampable(path);
        const tab = d.isPrefabTab();
        const parent = if (tab) o.parent orelse prefab_root_id else o.parent;
        if (parent) |ps| _ = d.entity(ps) orelse return error.NoSuchEntity;
        for (o.paths) |path| try d.checkNoCycle(.{ .path = path });
        if (tab) {
            try d.tabAddable();
            if (!d.isOwnNode(d.entity(parent.?).?)) {
                d.opts.console.warn("#{d} comes from a nested prefab: select a node of this file to stamp under", .{parent.?});
                return error.NotSavable;
            }
        }
        return parent;
    }

    /// One instance for `scatterPrefabs`: the prefab file and the world place of its root. `rot`
    /// turns the root's own rotation and `scale` multiplies its scale.
    pub const Scattered = struct { path: []const u8, pos: m3.Vec3, rot: m3.Quat = .{}, scale: f32 = 1 };

    /// Places the instances `at` under entity `parent` (null: no parent, or the root in a prefab
    /// tab), as one undo step that leaves the selection alone. No undo step when `at` is empty.
    /// `error.NoTransform` for a prefab that `checkStampable` refuses or whose root has no
    /// `Transform3D`, and `error.NotSavable` for one that `checkNoCycle` refuses.
    pub fn scatterPrefabs(d: *Doc, o: struct { parent: ?u32, at: []const Scattered }) Error!void {
        if (o.at.len == 0) return;
        var paths: std.ArrayList([]const u8) = .empty;
        defer paths.deinit(d.gpa);
        for (o.at) |p| {
            const listed = for (paths.items) |q| {
                if (std.mem.eql(u8, q, p.path)) break true;
            } else false;
            if (!listed) try paths.append(d.gpa, p.path);
        }
        const parent = try d.stampParent(.{ .paths = paths.items, .parent = o.parent });
        const Ctx = struct { parent: ?u32, at: []const Scattered };
        _ = try d.structural("Scatter prefab", Ctx{ .parent = parent, .at = o.at }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                for (c.at) |p| {
                    const e = try dd.spawnInstance(p.path);
                    const t = dd.world().get(transform.Transform3D, e) orelse {
                        dd.opts.console.warn("{s} cannot be scattered: its root has no Transform3D", .{p.path});
                        return error.NoTransform;
                    };
                    t.pos = p.pos;
                    t.rot = p.rot.mul(t.rot).normalized();
                    t.scale = t.scale.scale(p.scale);
                    if (c.parent) |ps| try dd.attachTo(e, dd.entity(ps).?, .world);
                }
                return null;
            }
        }.run);
    }

    /// `error.NoTransform`, with a line in the Console that names the file, when the root of the
    /// prefab file `path` has neither a `Transform2D` nor a `Transform3D`: its instances could not be
    /// put into cells, and every one would sit in the same place. `error.SceneError` when the file
    /// does not load.
    pub fn checkStampable(d: *Doc, path: []const u8) Error!void {
        var diag: scene.Diag = .{};
        const t = d.refs().prefabs.get(path, &diag) catch {
            d.opts.console.lines(.err, diag.message());
            return error.SceneError;
        };
        inline for (.{ transform.Transform2D, transform.Transform3D }) |T| {
            if (d.reg.indexOf(T)) |entry| if (t.root().hasEntry(entry)) return;
        }
        d.opts.console.warn("{s} cannot be stamped: its root has no Transform2D or Transform3D, so every instance would sit in the same place", .{path});
        return error.NoTransform;
    }

    /// Deletes the instances of the prefab file `path` that `stampPrefab` would find in the way at
    /// the world positions `at`: those with parent `parent` within `slack` of a position. One undo
    /// step, and the rest of the selection stays. Outside a prefab tab, an instance that is a node of
    /// another prefab's tree is left. No undo step when there is nothing to delete.
    pub fn eraseStamps(d: *Doc, o: struct { path: []const u8, parent: ?u32, at: []const m3.Vec3, slack: f32 }) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const tab = d.isPrefabTab();
        var gone: std.ArrayList(u32) = .empty;
        defer gone.deinit(d.gpa);
        try d.stampsAt(.{ .path = o.path, .parent = if (tab) o.parent orelse prefab_root_id else o.parent, .at = o.at, .slack = o.slack, .out = &gone });
        var i: usize = 0;
        while (i < gone.items.len) {
            if (!tab and d.world().has(scene.PrefabChild, d.entity(gone.items[i]).?)) _ = gone.swapRemove(i) else i += 1;
        }
        return d.removeEntities(.{ .ids = gone.items, .label = "Erase prefab", .keeps_selection = true });
    }

    /// Appends to `out` the scene ids of the instances of the prefab file `path` whose parent is
    /// `parent` (null: none) and whose root is within `slack` of one of the world positions `at`.
    pub fn stampsAt(d: *Doc, o: struct { path: []const u8, parent: ?u32, at: []const m3.Vec3, slack: f32, out: *std.ArrayList(u32) }) Error!void {
        const w = d.world();
        const scope = d.refs().loaded.scope;
        const parent: ?Entity = if (o.parent) |ps| d.entity(ps) else null;
        var q = w.query(.{ scene.PrefabLink, scene.SceneId }).chunks();
        while (q.next()) |ch| {
            for (ch.entities(), ch.slice(scene.PrefabLink), ch.slice(scene.SceneId)) |e, link, id| {
                if (id.scope != scope or !std.mem.eql(u8, link.path, o.path)) continue;
                const up = d.parentOf(e);
                const same = if (parent) |p| up != null and up.?.eql(p) else up == null;
                if (!same) continue;
                const deep = transform.computeWorld3D(w, e);
                const flat = transform.computeWorld2D(w, e);
                const pos: m3.Vec3 = if (deep) |g| g.pos else if (flat) |g| .{ .x = g.pos.x, .y = g.pos.y, .z = 0 } else continue;
                for (o.at) |p| {
                    const cell: m3.Vec3 = if (deep == null) .{ .x = p.x, .y = p.y, .z = 0 } else p;
                    if (cell.sub(pos).length() > o.slack) continue;
                    try o.out.append(d.gpa, id.id);
                    break;
                }
            }
        }
    }

    /// `error.NotSavable` when the scene file `holder` (null: the file of the active tab) cannot hold
    /// an instance of the scene file `path`: `path` is that file, or instances it directly or through
    /// other files. The Console gets a line that names the chain of files, unless `quiet`. A `path`
    /// that does not load passes.
    pub fn checkNoCycle(d: *Doc, o: struct { path: []const u8, holder: ?[]const u8 = null, quiet: bool = false }) Error!void {
        const me = o.holder orelse d.activePath();
        var through: []const []const u8 = &.{};
        if (!std.mem.eql(u8, o.path, me)) {
            var diag: scene.Diag = .{};
            const t = d.refs().prefabs.get(o.path, &diag) catch return;
            var holds = false;
            scan: for (t.nodes) |n| {
                for (n.sources, 0..) |sp, i| {
                    if (!std.mem.eql(u8, sp, me)) continue;
                    through = n.sources[i + 1 ..];
                    holds = true;
                    break :scan;
                }
            }
            if (!holds) return;
        }
        if (o.quiet) return error.NotSavable;
        var chain: std.Io.Writer.Allocating = .init(d.gpa);
        defer chain.deinit();
        var i = through.len;
        while (i > 0) : (i -= 1) chain.writer.print("{s} -> ", .{through[i - 1]}) catch return error.OutOfMemory;
        d.opts.console.err("{s} cannot hold an instance of {s}: the file would contain itself ({s} -> {s}{s})", .{ me, o.path, me, chain.written(), me });
        return error.NotSavable;
    }

    fn writePos(d: *Doc, e: Entity, p: m.Vec2) void {
        const entry = d.reg.indexOf(transform.Transform2D) orelse return;
        if (d.isDerived(e, entry)) return;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return;
        const loc = fields.locate(&d.reg.entries[entry].fields, "pos") orelse return;
        @memcpy(live[loc.offset..][0..8], std.mem.asBytes(&p));
    }

    fn nudge(d: *Doc, e: Entity, step: f32) void {
        if (step == 0) return;
        const w = d.world();
        if (w.get(transform.Transform2D, e)) |t| d.writePos(e, t.pos.add(.{ .x = step, .y = step }));
        if (w.get(transform.Transform3D, e)) |t| d.writePos3(e, t.pos.add(m3.Vec3.v(step, 0, step)));
    }

    fn writePos3(d: *Doc, e: Entity, p: m3.Vec3) void {
        const entry = d.reg.indexOf(transform.Transform3D) orelse return;
        if (d.isDerived(e, entry)) return;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return;
        const loc = fields.locate(&d.reg.entries[entry].fields, "pos") orelse return;
        @memcpy(live[loc.offset..][0..12], std.mem.asBytes(&p));
    }

    /// Entities that go with `e` when it is deleted or duplicated: its prefab tree.
    fn treeOf(d: *Doc, e: Entity, out: *std.ArrayList(Entity)) Error!void {
        try out.append(d.gpa, e);
        var q = d.world().query(.{ scene.PrefabChild, scene.SceneId }).chunks();
        while (q.next()) |ch| {
            for (ch.entities(), ch.slice(scene.PrefabChild)) |ce, pc| {
                if (pc.root.eql(e)) try out.append(d.gpa, ce);
            }
        }
    }

    /// The entities whose `ChildOf.parent` is `e`, below it, in the order found.
    fn descendantsOf(d: *Doc, e: Entity, out: *std.ArrayList(Entity)) Error!void {
        try out.append(d.gpa, e);
        const entry = d.reg.indexOf(transform.ChildOf) orelse return;
        const loc = fields.locate(&d.reg.entries[entry].fields, "parent") orelse return;
        const w = d.world();
        var i: usize = 0;
        while (i < out.items.len) : (i += 1) {
            const parent = out.items[i];
            var q = w.query(.{scene.SceneId}).chunks();
            while (q.next()) |ch| {
                for (ch.entities()) |ce| {
                    const b = w.componentBytes(ce, d.reg.ids[entry]) orelse continue;
                    const p: *const Entity = @ptrCast(@alignCast(b[loc.offset..].ptr));
                    if (p.eql(parent)) {
                        var seen = false;
                        for (out.items) |o| seen = seen or o.eql(ce);
                        if (!seen) try out.append(d.gpa, ce);
                    }
                }
            }
        }
    }

    /// Adds `e` to `out` unless it is there.
    fn addUnique(d: *Doc, out: *std.ArrayList(Entity), e: Entity) Error!void {
        for (out.items) |o| if (o.eql(e)) return;
        try out.append(d.gpa, e);
    }

    /// What goes when node `e` of a prefab tab is deleted: its `ChildOf` descendants, the nodes below
    /// it in the file (the nodes of a nested prefab it holds), and the same for each of those.
    fn tabDeleteSet(d: *Doc, e: Entity, out: *std.ArrayList(Entity)) Error!void {
        const w = d.world();
        try d.addUnique(out, e);
        var i: usize = 0;
        while (i < out.items.len) : (i += 1) {
            const cur = out.items[i];
            var kids: std.ArrayList(Entity) = .empty;
            defer kids.deinit(d.gpa);
            try d.descendantsOf(cur, &kids);
            try d.treeOf(cur, &kids);
            for (kids.items) |k| try d.addUnique(out, k);
            const pc = w.get(scene.PrefabChild, cur) orelse continue;
            const nr = (scene.nodeOf(w, d.refs().prefabs, cur) catch continue) orelse continue;
            const key = nr.node.key;
            var q = w.query(.{scene.PrefabChild}).chunks();
            while (q.next()) |ch| {
                for (ch.entities(), ch.slice(scene.PrefabChild)) |ce, other| {
                    if (!other.root.eql(pc.root) or other.node >= nr.template.nodes.len) continue;
                    if (keyIsPrefix(key, nr.template.nodes[other.node].key)) try d.addUnique(out, ce);
                }
            }
        }
    }

    /// Deletes the entities `ids`, the entities that are children of them (`ChildOf`) and their prefab
    /// trees, as one undo step that leaves nothing selected. A node of a prefab tree cannot be deleted
    /// on its own: delete or edit the prefab instead. It goes with its instance when the instance's
    /// root is in `ids` too. In a prefab tab every node but the root can go (with the nodes below it),
    /// and saving takes it out of the file. `ids` may be `selection.items`. `error.NoSuchEntity` when
    /// none of `ids` is an entity.
    pub fn deleteEntities(d: *Doc, ids: []const u32) Error!void {
        return d.removeEntities(.{ .ids = ids, .label = if (ids.len == 1) "Delete entity" else "Delete entities" });
    }

    fn removeEntities(d: *Doc, o: struct { ids: []const u32, label: []const u8, keeps_selection: bool = false }) Error!void {
        const ids = o.ids;
        if (ids.len == 0) return;
        const tab = d.isPrefabTab();
        var any = false;
        for (ids) |sid| {
            const e = d.entity(sid) orelse continue;
            any = true;
            if (tab and sid == prefab_root_id) {
                d.opts.console.warn("the root of a prefab file cannot be deleted: close the tab instead", .{});
                return error.PrefabRoot;
            }
            if (tab) continue;
            const pc = d.world().get(scene.PrefabChild, e) orelse continue;
            const with_root = if (d.sidOf(pc.root)) |rs| std.mem.findScalar(u32, ids, rs) != null else false;
            if (!with_root) {
                d.opts.console.warn("entity {d} is a node of a prefab tree; delete the whole instance or change the prefab", .{sid});
                return error.IsTreeChild;
            }
        }
        if (!any) return error.NoSuchEntity;
        const Ctx = struct { gone: []const u32, keeps_selection: bool };
        _ = try d.structural(o.label, Ctx{ .gone = ids, .keeps_selection = o.keeps_selection }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                var all: std.ArrayList(Entity) = .empty;
                defer all.deinit(dd.gpa);
                for (c.gone) |id| {
                    const ent = dd.entity(id) orelse continue;
                    if (dd.isPrefabTab()) {
                        try dd.tabDeleteSet(ent, &all);
                    } else {
                        const from = all.items.len;
                        try dd.descendantsOf(ent, &all);
                        const n = all.items.len;
                        for (from..n) |i| try dd.treeOf(all.items[i], &all);
                    }
                }
                for (all.items) |x| if (dd.world().isAlive(x)) dd.world().destroy(x);
                if (!c.keeps_selection) dd.select(null);
                var kept: usize = 0;
                for (dd.selection.items) |sid| {
                    if (dd.entity(sid) == null) continue;
                    dd.selection.items[kept] = sid;
                    kept += 1;
                }
                dd.selection.shrinkRetainingCapacity(kept);
                return null;
            }
        }.run);
    }

    /// Copies the entities `ids`, each with its prefab tree, under the same parent and with a fresh
    /// scene id, as one undo step. A copy sits `step` away from its original along x and y of its
    /// `Transform2D`, or x and z of its `Transform3D`; a copy whose parent is copied too keeps its place
    /// under that parent's copy. The copies become the selection, in the order of `ids`, so `primary`
    /// is the copy of the last one. A reference from one copied entity to another points at its copy.
    /// A node of a prefab tree is left out when its instance's root is in `ids` too, since the copy of
    /// the instance has it. In a prefab tab a copy is a new node under the same parent; the root and
    /// nodes that come from a nested prefab cannot be copied. `ids` may be `selection.items`.
    /// `error.NoSuchEntity` when none of `ids` is an entity.
    pub fn duplicateEntities(d: *Doc, o: struct { ids: []const u32, step: f32 = 0 }) Error!void {
        const ids = o.ids;
        if (ids.len == 0) return;
        const tab = d.isPrefabTab();
        var roots: std.ArrayList(u32) = .empty;
        defer roots.deinit(d.gpa);
        for (ids) |sid| {
            const e = d.entity(sid) orelse continue;
            try d.refusePlaceholder(e);
            if (tab) {
                if (sid == prefab_root_id) {
                    d.opts.console.warn("the root of a prefab file cannot be duplicated", .{});
                    return error.PrefabRoot;
                }
                try d.tabAddable();
                if (!d.isOwnNode(e) or (d.world().has(scene.PrefabChild, e) and !d.isPlainNode(e))) {
                    d.opts.console.warn("#{d} comes from a nested prefab and cannot be copied inside this file", .{sid});
                    return error.NotSavable;
                }
            } else if (d.world().get(scene.PrefabChild, e)) |pc| {
                const with_root = if (d.sidOf(pc.root)) |rs| std.mem.findScalar(u32, ids, rs) != null else false;
                if (!with_root) return error.IsTreeChild;
                continue;
            }
            try roots.append(d.gpa, sid);
        }
        if (roots.items.len == 0) return error.NoSuchEntity;
        const Ctx = struct { from: []const u32, step: f32 };
        _ = try d.structural(if (roots.items.len == 1) "Duplicate entity" else "Duplicate entities", Ctx{ .from = roots.items, .step = o.step }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const from = c.from;
                var tops: std.ArrayList(u32) = .empty;
                defer tops.deinit(dd.gpa);
                try dd.topLevel(from, &tops);
                var pairs: std.ArrayList(Pair) = .empty;
                defer pairs.deinit(dd.gpa);
                var made: std.ArrayList(u32) = .empty;
                defer made.deinit(dd.gpa);
                var copies: std.ArrayList(Pair) = .empty;
                defer copies.deinit(dd.gpa);
                for (from) |id| {
                    const old = dd.entity(id).?;
                    try made.append(dd.gpa, dd.refs().loaded.next_id);
                    try copies.append(dd.gpa, .{ .old = old, .new = try dd.spawnCopy(old, &pairs) });
                }
                for (pairs.items) |p| try dd.copyComponents(p.old, p.new, pairs.items);
                const w = dd.world();
                for (copies.items, from) |p, id| {
                    if (std.mem.findScalar(u32, tops.items, id) != null) dd.nudge(p.new, c.step);
                }
                for (copies.items) |p| {
                    const nm = w.get(scene.Name, p.old) orelse continue;
                    const text = try dd.pool.allocator().print("{s} copy", .{nm.str});
                    if (w.get(scene.Name, p.new)) |nn| nn.str = text else w.add(p.new, scene.Name{ .str = text });
                }
                try dd.selectMany(.{ .ids = made.items });
                return null;
            }
        }.run);
    }

    const Outside = struct {
        w: *ecs.World,
        count: u32 = 0,

        pub fn visit(o: *Outside, f: *const scene.Field, bytes: []u8) void {
            if (f.kind != .entity) return;
            const ent: *const Entity = @ptrCast(@alignCast(bytes.ptr));
            if (!ent.isNull() and !o.w.isAlive(ent.*)) o.count += 1;
        }
    };

    /// Writes the entities `ids`, with their children (`ChildOf`) and prefab trees, as scene text: what
    /// `save` would write for them alone. The document keeps the text for `pasteEntities` in any tab,
    /// and the returned slice is that copy, valid until the next call. Only the entities `topLevel`
    /// gives count: the others go with their parent. Those have no parent in the text, and a reference
    /// to an entity that is not copied is empty in it, which the console notes.
    ///
    /// A node of a prefab tree is copied with its instance only (`error.IsTreeChild`). In a prefab tab
    /// a node of the file is copied as an entity on its own; the root (`error.PrefabRoot`) and a node
    /// that comes from a nested prefab (`error.NotSavable`) cannot be copied. `ids` may be
    /// `selection.items`. `error.NoSuchEntity` when none of `ids` is an entity.
    pub fn copyEntities(d: *Doc, ids: []const u32) Error![:0]const u8 {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const w = d.world();
        const tab = d.isPrefabTab();
        var tops: std.ArrayList(u32) = .empty;
        defer tops.deinit(d.gpa);
        try d.topLevel(ids, &tops);
        if (tops.items.len == 0) return error.NoSuchEntity;
        var set: std.ArrayList(Entity) = .empty;
        defer set.deinit(d.gpa);
        for (tops.items) |sid| {
            if (tab and sid == prefab_root_id) {
                d.opts.console.warn("the root of a prefab file cannot be copied: add the file to a scene instead", .{});
                return error.PrefabRoot;
            }
            try d.selectionSet(d.entity(sid).?, &set);
        }
        var keep: std.ArrayList(u32) = .empty;
        defer keep.deinit(d.gpa);
        var loose: std.ArrayList(u32) = .empty;
        defer loose.deinit(d.gpa);
        for (set.items) |x| {
            const sid = d.sidOf(x) orelse continue;
            try keep.append(d.gpa, sid);
            const pc = w.get(scene.PrefabChild, x) orelse continue;
            if (inSet(set.items, pc.root)) continue;
            if (!tab) {
                d.opts.console.warn("entity {d} is a node of a prefab tree; copy the whole instance", .{sid});
                return error.IsTreeChild;
            }
            if (!d.isOwnNode(x) or !d.isPlainNode(x)) {
                d.opts.console.warn("#{d} comes from a nested prefab and cannot be copied out of this file", .{sid});
                return error.NotSavable;
            }
            try loose.append(d.gpa, sid);
        }

        const rf = d.refs();
        const full = try d.sceneBytes();
        defer d.gpa.free(full);
        const full_z = try scene.dupeZ(d.gpa, full);
        defer d.gpa.free(full_z);
        var scratch = ecs.World.init(.{ .gpa = d.gpa, .threads = 0, .link = null }) catch return error.SceneError;
        defer scratch.deinit();
        var diag: scene.Diag = .{};
        var loaded = scene.loadBytes(&scratch, rf.prefabs, "copy", full_z, .{ .diag = &diag, .quiet = true }) catch {
            d.opts.console.lines(.err, diag.message());
            return error.SceneError;
        };
        defer loaded.deinit();
        for (loaded.entities, loaded.ids) |x, sid| {
            if (std.mem.findScalar(u32, keep.items, sid) == null) scratch.destroy(x);
        }
        for (loose.items) |sid| scratch.remove(loaded.find(sid).?, scene.PrefabChild);
        if (d.reg.indexOf(transform.ChildOf)) |ci| {
            for (tops.items) |sid| {
                const x = loaded.find(sid).?;
                if (scratch.hasId(x, d.reg.ids[ci])) d.reg.entries[ci].remove(&scratch, x);
            }
        }
        var outside: Outside = .{ .w = &scratch };
        for (keep.items) |sid| {
            const x = loaded.find(sid).?;
            var derived: ecs.Mask = .{};
            for (d.reg.entries, 0..) |_, i| {
                if (scratch.hasId(x, d.reg.ids[i])) derived.unite(d.reg.derived_masks[i]);
            }
            for (d.reg.entries, 0..) |*en, i| {
                if (derived.has(d.reg.ids[i])) continue;
                const b = scratch.componentBytes(x, d.reg.ids[i]) orelse continue;
                fields.walk(&en.fields, b, &outside);
            }
        }
        var out: std.Io.Writer.Allocating = .init(d.gpa);
        defer out.deinit();
        scene.save(&scratch, rf.prefabs, &out.writer, .{ .diag = &diag }) catch {
            d.opts.console.lines(.err, diag.message());
            return error.SceneError;
        };
        const text = try scene.dupeZ(d.gpa, out.written());
        if (d.clip_text) |old| d.gpa.free(old);
        d.clip_text = text;
        d.pasted_times = 0;
        if (outside.count > 0) d.opts.console.warn("copy: {d} reference(s) to entities outside the copy are empty in it", .{outside.count});
        return text;
    }

    /// `copyEntities`, then deletes what it copied as `deleteEntities` does. One undo step.
    pub fn cutEntities(d: *Doc, ids: []const u32) Error![:0]const u8 {
        const text = try d.copyEntities(ids);
        try d.removeEntities(.{ .ids = ids, .label = "Cut" });
        return text;
    }

    const PasteCtx = struct { text: [:0]const u8, parent: ?u32, step: f32, held: *?scene.LoadResult };

    /// Adds the entities of the scene text `text` (what `copyEntities` returns) to the active tab, with
    /// fresh scene ids, as one undo step. Entity references inside the text point at the new entities.
    /// An entity without a parent in the text goes under the parent of the primary, or to the top
    /// level when nothing is selected or the primary has no parent, keeping its local transform and
    /// moved by `step` along x and y of its `Transform2D`, or x and z of its `Transform3D`. Each
    /// further paste of the same text moves by one `step` more, until `copyEntities` runs again. Those
    /// entities become the selection.
    ///
    /// In a prefab tab they are new nodes of the file, under the root when the primary is the root or
    /// nothing is selected. `error.NotSavable` when that parent comes from a nested prefab.
    ///
    /// `error.NotSavable` in any tab when the text holds an instance of a file that `checkNoCycle`
    /// refuses.
    ///
    /// `error.NotSceneText` when `text` is not a scene, and `error.SceneError`, with the lines in the
    /// console, when the scene does not load.
    pub fn pasteEntities(d: *Doc, o: struct { text: []const u8, step: f32 = 0 }) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const text = try scene.dupeZ(d.gpa, o.text);
        defer d.gpa.free(text);
        if (scene.fileKind(d.gpa, text) != .scene) return error.NotSceneText;
        var parent: ?u32 = null;
        if (d.primaryEntity()) |pe| {
            if (d.parentOf(pe)) |up| parent = d.sidOf(up);
        }
        if (d.isPrefabTab()) {
            try d.tabAddable();
            const under = parent orelse prefab_root_id;
            if (!d.isOwnNode(d.entity(under) orelse return error.NoSuchEntity)) {
                d.opts.console.warn("#{d} comes from a nested prefab: select a node of this file to paste beside", .{under});
                return error.NotSavable;
            }
            parent = under;
        }
        const hash = std.hash.Wyhash.hash(0, text);
        if (hash != d.pasted_hash) d.pasted_times = 0;
        d.pasted_hash = hash;
        const steps: f32 = @floatFromInt(d.pasted_times + 1);
        var held: ?scene.LoadResult = null;
        defer if (held) |*r| r.deinit();
        _ = try d.structural("Paste", PasteCtx{ .text = text, .parent = parent, .step = o.step * steps, .held = &held }, struct {
            fn run(c: PasteCtx, dd: *Doc) Error!?u32 {
                const w = dd.world();
                const rf = dd.refs();
                var diag: scene.Diag = .{};
                c.held.* = scene.loadBytes(w, rf.prefabs, "clipboard", c.text, .{ .diag = &diag, .quiet = true, .scope = rf.loaded.scope }) catch {
                    dd.opts.console.lines(.err, diag.message());
                    return error.SceneError;
                };
                const pasted = c.held.*.?.entities;
                for (pasted) |x| {
                    w.get(scene.SceneId, x).?.id = rf.loaded.next_id;
                    rf.loaded.next_id += 1;
                }
                const under: ?Entity = if (c.parent) |ps| dd.entity(ps) else null;
                var made: std.ArrayList(u32) = .empty;
                defer made.deinit(dd.gpa);
                for (pasted) |x| {
                    if (w.get(scene.PrefabLink, x)) |link| try dd.checkNoCycle(.{ .path = link.path });
                    if (w.has(scene.PrefabChild, x) or dd.parentOf(x) != null) continue;
                    if (under) |p| try dd.attachTo(x, p, .local);
                    dd.nudge(x, c.step);
                    try made.append(dd.gpa, w.get(scene.SceneId, x).?.id);
                }
                try dd.selectMany(.{ .ids = made.items });
                return null;
            }
        }.run);
        d.pasted_times += 1;
    }

    pub fn copyComponent(d: *Doc, o: struct { sid: u32, comp: []const u8 }) Error!void {
        const e = d.entity(o.sid) orelse return error.NoSuchEntity;
        const entry = d.entryIndex(o.comp) orelse return error.NoSuchComponent;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        if (d.reg.entries[entry].toFile) |f| f(live);
        if (d.reg.entries[entry].sync) |f| f(live, d.world(), e);
        const copy = try d.dupeBytes(entry, live);
        if (d.clip_component) |old| old.copy.deinit(d.gpa);
        d.clip_component = .{ .entry = @intCast(entry), .copy = copy, .copied_in_tab = d.activePath() };
    }

    /// The name of the component `copyComponent` holds, or null before the first copy.
    pub fn copiedComponent(d: *const Doc) ?[]const u8 {
        const held = d.clip_component orelse return null;
        return d.reg.entries[held.entry].name;
    }

    /// Writes the values `copyComponent` holds to the same component of each entity of `ids` that has
    /// it, as one undo step. An entity whose component another one derives, or that stands in for a
    /// prefab that did not load, is left out. An entity reference among the values is kept in the tab
    /// it was copied in and empty in any other. When no entity takes the values the error says why
    /// the last one did not. `ids` may be `selection.items`.
    pub fn pasteComponent(d: *Doc, ids: []const u32) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const held = d.clip_component orelse return error.NothingCopied;
        const en = &d.reg.entries[held.entry];
        const same_tab = std.mem.eql(u8, held.copied_in_tab, d.activePath());
        try d.closeEdit();
        var refused: Error = error.NoSuchEntity;
        var pasted = false;
        for (ids) |sid| {
            const e = d.entity(sid) orelse continue;
            if (d.placeholderOf(e) != null) {
                refused = error.Placeholder;
                continue;
            }
            if (d.isDerived(e, held.entry)) {
                refused = error.IsDerived;
                continue;
            }
            const live = d.world().componentBytes(e, d.reg.ids[held.entry]) orelse {
                refused = error.LacksComponent;
                continue;
            };
            if (en.toFile) |f| f(live);
            const before = try d.takeBefore(e, held.entry);
            defer d.freeBytes(before);
            @memcpy(live, held.copy.bytes);
            try d.ownStrings(&en.fields, live);
            if (same_tab) fields.mapEntities(&en.fields, live, d, decodeRef) else fields.mapEntities(&en.fields, live, d, noRef);
            if (en.fromFile) |f| f(live);
            try d.commit(.{ .sid = sid, .entry = held.entry, .before = before, .merge = false, .extend = true, .label = "Paste component values" });
            pasted = true;
        }
        try d.closeEdit();
        if (!pasted) return refused;
    }

    fn noRef(_: *Doc, _: Entity) Entity {
        return Entity.null_entity;
    }

    /// A node of a prefab tab that is only itself: no prefab below it.
    fn isPlainNode(d: *Doc, e: Entity) bool {
        const nr = (scene.nodeOf(d.world(), d.refs().prefabs, e) catch return false) orelse return false;
        return nr.node.sources.len == 1;
    }

    const Pair = struct { old: Entity, new: Entity };

    fn pairNew(pairs: []const Pair, e: Entity) Entity {
        for (pairs) |p| if (p.old.eql(e)) return p.new;
        return e;
    }

    fn spawnCopy(d: *Doc, old: Entity, pairs: *std.ArrayList(Pair)) Error!Entity {
        const w = d.world();
        const rf = d.refs();
        const new_sid = rf.loaded.next_id;
        rf.loaded.next_id += 1;
        const link = w.get(scene.PrefabLink, old) orelse {
            const made = w.spawn(.{scene.SceneId{ .id = new_sid, .scope = rf.loaded.scope }});
            try pairs.append(d.gpa, .{ .old = old, .new = made });
            return made;
        };
        var diag: scene.Diag = .{};
        const new_root = scene.instantiate(w, rf.prefabs, link.path, .{ .id = new_sid, .next_id = &rf.loaded.next_id, .scope = rf.loaded.scope, .diag = &diag }) catch {
            d.opts.console.lines(.err, diag.message());
            return error.SceneError;
        };
        try pairs.append(d.gpa, .{ .old = old, .new = new_root });
        var q = w.query(.{scene.PrefabChild}).chunks();
        while (q.next()) |ch| {
            for (ch.entities(), ch.slice(scene.PrefabChild)) |oc, opc| {
                if (!opc.root.eql(old)) continue;
                var q2 = w.query(.{scene.PrefabChild}).chunks();
                while (q2.next()) |ch2| {
                    for (ch2.entities(), ch2.slice(scene.PrefabChild)) |nc, npc| {
                        if (npc.root.eql(new_root) and npc.node == opc.node) try pairs.append(d.gpa, .{ .old = oc, .new = nc });
                    }
                }
            }
        }
        return new_root;
    }

    /// Copies the registered components of `old` to `new`, pointing entity references inside the copied
    /// tree at the new entities.
    fn copyComponents(d: *Doc, old: Entity, new: Entity, pairs: []const Pair) Error!void {
        const w = d.world();
        const tmp = try d.gpa.alignedAlloc(u8, .@"16", d.reg.max_size + 16);
        defer d.gpa.free(tmp);
        for (d.reg.entries, 0..) |*en, i| {
            if (d.isDerived(old, i) or d.isDerived(new, i)) continue;
            const src = w.componentBytes(old, d.reg.ids[i]);
            const has_new = w.hasId(new, d.reg.ids[i]);
            if (src == null) {
                if (has_new) en.remove(w, new);
                continue;
            }
            const copy = tmp[0..src.?.len];
            @memcpy(copy, src.?);
            fields.mapEntities(&en.fields, copy, pairs, pairNew);
            if (has_new) {
                @memcpy(w.componentBytes(new, d.reg.ids[i]).?, copy);
            } else {
                _ = w.addBytes(new, d.reg.ids[i], copy);
                en.noteSpawned(w, new);
            }
        }
    }

    /// Adds component `comp`, with its default values, to each entity of `ids` that can take it, as
    /// one undo step. An entity that has the component, or stands in for a prefab that did not load,
    /// is left out. When no entity can take it the error says why the last one could not. `ids` may be
    /// `selection.items`.
    pub fn addComponent(d: *Doc, o: struct { ids: []const u32, comp: []const u8 }) Error!void {
        const i = d.entryIndex(o.comp) orelse return error.NoSuchComponent;
        var takers: std.ArrayList(u32) = .empty;
        defer takers.deinit(d.gpa);
        var refused: Error = error.NoSuchEntity;
        for (o.ids) |sid| {
            const refusal: ?Error = why: {
                const e = d.entity(sid) orelse break :why error.NoSuchEntity;
                d.refusePlaceholder(e) catch |err| break :why err;
                if (d.world().hasId(e, d.reg.ids[i])) break :why error.HasComponent;
                const u = d.unreadOf(e) orelse break :why null;
                if (u.block(.component, o.comp) == null) break :why null;
                d.opts.console.warn("#{d} has a {s} block the scene file could not read: remove or rename that first", .{ sid, o.comp });
                break :why error.HasComponent;
            };
            if (refusal) |err| refused = err else try takers.append(d.gpa, sid);
        }
        if (takers.items.len == 0) return refused;
        const Ctx = struct { ids: []const u32, i: usize };
        _ = try d.structural("Add component", Ctx{ .ids = takers.items, .i = i }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                for (c.ids) |sid| dd.reg.entries[c.i].add(dd.world(), dd.entity(sid).?);
                try dd.selectTouched(c.ids);
                return null;
            }
        }.run);
    }

    /// Removes component `comp` from each entity of `ids` that has it, as one undo step. An entity
    /// whose `comp` another component derives is left out. When no entity can lose it the error says
    /// why the last one could not. `ids` may be `selection.items`.
    pub fn removeComponent(d: *Doc, o: struct { ids: []const u32, comp: []const u8 }) Error!void {
        const i = d.entryIndex(o.comp) orelse return error.NoSuchComponent;
        var losers: std.ArrayList(u32) = .empty;
        defer losers.deinit(d.gpa);
        var refused: Error = error.NoSuchEntity;
        for (o.ids) |sid| {
            const refusal: ?Error = why: {
                const e = d.entity(sid) orelse break :why error.NoSuchEntity;
                d.refusePlaceholder(e) catch |err| break :why err;
                if (!d.world().hasId(e, d.reg.ids[i])) break :why error.LacksComponent;
                break :why if (d.isDerived(e, i)) error.IsDerived else null;
            };
            if (refusal) |err| refused = err else try losers.append(d.gpa, sid);
        }
        if (losers.items.len == 0) return refused;
        const Ctx = struct { ids: []const u32, i: usize };
        _ = try d.structural("Remove component", Ctx{ .ids = losers.items, .i = i }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                for (c.ids) |sid| dd.reg.entries[c.i].remove(dd.world(), dd.entity(sid).?);
                try dd.selectTouched(c.ids);
                return null;
            }
        }.run);
    }

    /// Drops block `index` of the entity's `scene.Unread`: the component block, or the `.remove` entry,
    /// is gone from the scene. One undo step.
    pub fn removeUnread(d: *Doc, sid: u32, index: usize) Error!void {
        return d.changeUnread(.{ .label = "Remove unread block", .sid = sid, .index = index, .name = null });
    }

    /// Gives component block `index` of the entity's `scene.Unread` the name `name`, keeping its text.
    /// When the game has a component of that name and the text reads as its value, the rebuild makes it
    /// that component. A `.remove` entry has no rename (`error.NoSuchBlock`). One undo step.
    pub fn renameUnread(d: *Doc, sid: u32, index: usize, name: []const u8) Error!void {
        if (name.len == 0 or !std.zig.isValidId(name)) {
            d.opts.console.warn("\"{s}\" is not a component name", .{name});
            return error.BadName;
        }
        return d.changeUnread(.{ .label = "Rename unread block", .sid = sid, .index = index, .name = name });
    }

    const UnreadChange = struct { label: []const u8, sid: u32, index: usize, name: ?[]const u8 };

    fn changeUnread(d: *Doc, change: UnreadChange) Error!void {
        const e = d.entity(change.sid) orelse return error.NoSuchEntity;
        const old = (d.unreadOf(e) orelse return error.NoSuchBlock).blocks;
        if (change.index >= old.len) return error.NoSuchBlock;
        if (change.name) |name| {
            if (old[change.index].kind != .component) return error.NoSuchBlock;
            const u = d.unreadOf(e).?;
            const removed = scene.removedOf(d.world(), d.refs().prefabs, e) catch scene.EntrySet{};
            const live = if (d.entryIndex(name)) |i| d.world().hasId(e, d.reg.ids[i]) or removed.has(i) else false;
            if (live or u.block(.component, name) != null or u.block(.remove, name) != null) {
                d.opts.console.warn("#{d} already has {s}, or removes it from its prefab", .{ change.sid, name });
                return error.HasComponent;
            }
        }
        _ = try d.structural(change.label, change, struct {
            fn run(c: UnreadChange, dd: *Doc) Error!?u32 {
                const w = dd.world();
                const ent = dd.entity(c.sid).?;
                const u = w.get(scene.Unread, ent).?;
                const blocks = try dd.pool.allocator().dupe(scene.Unread.Block, u.blocks);
                if (c.name) |name| {
                    blocks[c.index].name = try dd.pool.allocator().dupe(u8, name);
                    u.blocks = blocks;
                } else {
                    std.mem.copyForwards(scene.Unread.Block, blocks[c.index..], blocks[c.index + 1 ..]);
                    u.blocks = blocks[0 .. blocks.len - 1];
                }
                try dd.selectTouched(&.{c.sid});
                return null;
            }
        }.run);
    }

    /// In a prefab tab: drops block `index` of the `unread` list of the prefab node `sid` is, a block of
    /// the tab's file. The file is written at once, as one undo step that puts its bytes back.
    pub fn removePrefabUnread(d: *Doc, sid: u32, index: usize) Error!void {
        return d.changePrefabUnread(.{ .label = "Remove unread block", .sid = sid, .index = index, .name = null });
    }

    /// In a prefab tab: renames component block `index` of the `unread` list of the prefab node `sid` is,
    /// as `renameUnread` does for a block of the scene. The file is written at once, as one undo step.
    pub fn renamePrefabUnread(d: *Doc, sid: u32, index: usize, name: []const u8) Error!void {
        if (name.len == 0 or !std.zig.isValidId(name)) {
            d.opts.console.warn("\"{s}\" is not a component name", .{name});
            return error.BadName;
        }
        return d.changePrefabUnread(.{ .label = "Rename unread block", .sid = sid, .index = index, .name = name });
    }

    fn changePrefabUnread(d: *Doc, change: UnreadChange) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const path = d.activePath();
        const e = d.entity(change.sid) orelse return error.NoSuchEntity;
        const nr = d.nodeOf(e) orelse return error.NoPrefab;
        if (change.index >= nr.node.unread.len) return error.NoSuchBlock;
        const layer = nr.node.unread[change.index];
        if (!d.isPrefabTab() or !std.mem.eql(u8, nr.template.path, path) or !std.mem.eql(u8, nr.node.sources[layer.source], path)) {
            d.opts.console.warn("the block is in {s}: open that file in a tab to change it", .{nr.node.sources[layer.source]});
            return error.NotSavable;
        }
        if (change.name) |name| {
            if (layer.block.kind != .component) return error.NoSuchBlock;
            const taken = for (nr.node.unread, 0..) |other, k| {
                if (k != change.index and other.source == layer.source and std.mem.eql(u8, other.block.name, name)) break true;
            } else false;
            const has = if (d.entryIndex(name)) |i| nr.node.hasEntry(i) else false;
            if (taken or has) {
                d.opts.console.warn("#{d} already has {s}, or removes it", .{ change.sid, name });
                return error.HasComponent;
            }
        }
        const prefabs = d.refs().prefabs;
        if (prefabs.isStale(path)) {
            d.opts.console.err("{s} changed on disk after the tab loaded it: reload the files first", .{path});
            return error.StalePrefab;
        }
        var out: std.Io.Writer.Allocating = .init(d.gpa);
        defer out.deinit();
        var diag: scene.Diag = .{};
        scene.saveTemplate(prefabs, nr.template, &out.writer, .{ .diag = &diag, .unread = .{ .node = nr.index, .index = change.index, .name = change.name } }) catch |err| {
            d.opts.console.lines(.err, diag.message());
            return if (err == error.OutOfMemory) error.OutOfMemory else error.SceneError;
        };
        try d.commitFiles(.{ .edits = &.{.{ .set = null, .path = path, .text = out.written() }}, .label = change.label });
    }

    /// Points a placeholder at the prefab file `typed`. When that file loads, the rebuild makes the
    /// entity an instance of it with the overrides the scene file had. One undo step.
    /// `error.NotAnInstance` for an entity that is not a placeholder, and `error.NotSavable` for a
    /// file that `checkNoCycle` refuses.
    pub fn setPlaceholderPrefab(d: *Doc, sid: u32, typed: []const u8) Error!void {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        if (d.placeholderOf(e) == null) return error.NotAnInstance;
        const path = try d.sourceName(typed);
        try d.checkNoCycle(.{ .path = path });
        const Ctx = struct { sid: u32, path: []const u8 };
        _ = try d.structural("Set prefab path", Ctx{ .sid = sid, .path = path }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const u = dd.world().get(scene.Unread, dd.entity(c.sid).?).?;
                u.prefab.?.path = try dd.pool.allocator().dupe(u8, c.path);
                try dd.selectTouched(&.{c.sid});
                return null;
            }
        }.run);
    }

    /// Puts back a component the entity removed from its prefab, with the prefab's values.
    pub fn restoreComponent(d: *Doc, sid: u32, comp: []const u8) Error!void {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const i = d.entryIndex(comp) orelse return error.NoSuchComponent;
        if (d.world().hasId(e, d.reg.ids[i])) return error.HasComponent;
        const Ctx = struct { sid: u32, i: usize };
        _ = try d.structural("Restore component", Ctx{ .sid = sid, .i = i }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const ent = dd.entity(c.sid).?;
                dd.reg.entries[c.i].add(dd.world(), ent);
                if (try dd.prefabBytes(ent, c.i)) |pb| @memcpy(dd.world().componentBytes(ent, dd.reg.ids[c.i]).?, pb);
                try dd.selectTouched(&.{c.sid});
                return null;
            }
        }.run);
    }

    /// What the prefab chain gives component `entry` of `e` (entity references of a tree not patched).
    pub fn prefabBytes(d: *Doc, e: Entity, entry: usize) Error!?[]const u8 {
        const r = d.refs();
        const nr = (scene.nodeOf(d.world(), r.prefabs, e) catch return error.NoPrefab) orelse return null;
        return nr.node.find(entry);
    }

    /// Sets `path` of `comp` back to the prefab's value. One undo step.
    pub fn revert(d: *Doc, sid: u32, comp: []const u8, path: []const u8) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const i = d.entryIndex(comp) orelse return error.NoSuchComponent;
        const pb = (try d.prefabBytes(e, i)) orelse return error.NothingToRevert;
        const live = d.world().componentBytes(e, d.reg.ids[i]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[i].fields, path) orelse return error.NoSuchField;
        const before = try d.takeBefore(e, i);
        defer d.freeBytes(before);
        @memcpy(live[loc.offset..][0..loc.field.size], pb[loc.offset..][0..loc.field.size]);
        try d.commit(.{ .sid = sid, .entry = i, .before = before, .merge = false, .label = "Revert to prefab" });
        try d.closeEdit();
    }

    pub fn rename(d: *Doc, sid: u32, name: []const u8) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        try d.closeEdit();
        const w = d.world();
        var mem: Arena = .init(d.gpa);
        errdefer mem.deinit();
        const old: ?[]const u8 = if (w.get(scene.Name, e)) |n| try mem.allocator().dupe(u8, n.str) else null;
        const new: ?[]const u8 = if (name.len > 0) try mem.allocator().dupe(u8, name) else null;
        try d.applyName(e, new);
        try d.pushUndo(.{ .label = "Rename", .mem = mem.state, .data = .{ .name = .{ .sid = sid, .old = old, .new = new } } });
        d.dirty = true;
    }

    fn applyName(d: *Doc, e: Entity, name: ?[]const u8) Error!void {
        const w = d.world();
        if (name) |s| {
            const kept = try d.keptText(s);
            if (w.get(scene.Name, e)) |n| n.str = kept else w.add(e, scene.Name{ .str = kept });
        } else if (w.has(scene.Name, e)) w.remove(e, scene.Name);
    }

    // ------------------------------------------------------------------ history

    fn freeCommand(d: *Doc, c: *Command) void {
        switch (c.data) {
            .field => |*f| {
                for (f.items.items) |it| {
                    it.old.deinit(d.gpa);
                    it.new.deinit(d.gpa);
                }
                f.items.deinit(d.gpa);
            },
            .name => {},
            .snap => |s| {
                d.gpa.free(s.before);
                d.gpa.free(s.after);
                d.gpa.free(s.sel_before);
                d.gpa.free(s.sel_after);
            },
            .data => |x| {
                x.old.deinit(d.gpa);
                x.new.deinit(d.gpa);
            },
            .files => |x| d.freeFiles(x),
            .graph => {},
        }
        if (c.cross) |x| d.freeCross(x);
        c.mem.promote(d.gpa).deinit();
    }

    fn freeFiles(d: *Doc, x: FilesCmd) void {
        for (x.files) |f| {
            if (f.old_value) |b| b.deinit(d.gpa);
            if (f.new_value) |b| b.deinit(d.gpa);
            if (f.old_text) |t| d.gpa.free(t);
            if (f.new_text) |t| d.gpa.free(t);
        }
        for (x.tabs) |t| {
            d.gpa.free(t.old);
            d.gpa.free(t.new);
        }
        d.gpa.free(x.files);
        d.gpa.free(x.tabs);
    }

    fn freeCross(d: *Doc, x: SaveCross) void {
        d.gpa.free(x.before_file);
        d.gpa.free(x.after_file);
        d.gpa.free(x.before_text);
        d.gpa.free(x.after_text);
    }

    fn clearStack(d: *Doc, s: *std.ArrayList(Command)) void {
        for (s.items) |*c| d.freeCommand(c);
        s.clearRetainingCapacity();
    }

    fn pushUndo(d: *Doc, c: Command) Error!void {
        d.file_report_len = 0;
        d.clearStack(&d.redo_stack);
        if (d.undo_stack.items.len >= max_history) {
            d.freeCommand(&d.undo_stack.items[0]);
            _ = d.undo_stack.orderedRemove(0);
        }
        var step = c;
        step.serial = @fromBackingInt(@intCast(d.next_serial));
        d.next_serial += 1;
        d.undo_stack.append(d.gpa, step) catch return error.OutOfMemory;
    }

    /// The `Command.serial` of the newest undo step, or null when there is none.
    pub fn lastStep(d: *const Doc) ?StepSerial {
        const steps = d.undo_stack.items;
        return if (steps.len > 0) steps[steps.len - 1].serial else null;
    }

    /// Makes the undo steps after the step whose `Command.serial` is `serial` part of it, so one undo
    /// takes them all back and one redo brings them all again. Does nothing when that step is not a
    /// structural one (such as a duplicate), when no step follows it, or when it is no longer in the
    /// history.
    pub fn foldSteps(d: *Doc, serial: StepSerial) Error!void {
        try d.closeEdit();
        const steps = d.undo_stack.items;
        const first = for (steps, 0..) |c, i| {
            if (c.serial == serial) break i;
        } else return;
        if (first + 1 >= steps.len or steps[first].data != .snap) return;
        const after = try d.sceneBytes();
        errdefer d.gpa.free(after);
        const sel_after = try d.gpa.dupe(u32, d.selection.items);
        for (steps[first + 1 ..]) |*c| d.freeCommand(c);
        d.undo_stack.shrinkRetainingCapacity(first + 1);
        const snap = &d.undo_stack.items[first].data.snap;
        d.gpa.free(snap.after);
        d.gpa.free(snap.sel_after);
        snap.after = after;
        snap.sel_after = sel_after;
    }

    pub fn undo(d: *Doc) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const c = d.undo_stack.pop() orelse return;
        d.file_report_len = 0;
        if (c.cross) |x| {
            // The edit came before a save: the file as it was is served from memory and the tab is
            // built as it was at the save, then the edit is undone on that.
            try d.serveFile(x.path, x.before_file);
            d.reloadTimed(.{ .bytes = x.before_text });
        }
        d.apply(.{ .c = c, .backwards = true }) catch |err| {
            try d.undo_stack.append(d.gpa, c);
            return err;
        };
        if (c.cross != null) d.applyContext();
        d.redo_stack.append(d.gpa, c) catch return error.OutOfMemory;
        if (c.data != .files and c.data != .graph) d.dirty = true;
    }

    pub fn redo(d: *Doc) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const c = d.redo_stack.pop() orelse return;
        d.file_report_len = 0;
        d.apply(.{ .c = c, .backwards = false }) catch |err| {
            try d.redo_stack.append(d.gpa, c);
            return err;
        };
        if (c.cross) |x| {
            // Back to the saved file; when that is what the disk has, the tab is clean again.
            try d.serveFile(x.path, x.after_file);
            d.reloadTimed(.{ .bytes = x.after_text });
            d.select(prefab_root_id);
            d.applyContext();
        }
        d.undo_stack.append(d.gpa, c) catch return error.OutOfMemory;
        if (c.data != .files and c.data != .graph) d.dirty = c.cross == null or d.mem_file;
    }

    fn apply(d: *Doc, o: struct { c: Command, backwards: bool }) Error!void {
        d.revision +%= 1;
        switch (o.c.data) {
            .field => |f| {
                var rebuilds = false;
                for (f.items.items) |it| {
                    const e = d.entity(it.sid) orelse return error.NoSuchEntity;
                    const live = d.world().componentBytes(e, d.reg.ids[f.entry]) orelse return error.LacksComponent;
                    @memcpy(live, if (o.backwards) it.old.bytes else it.new.bytes);
                    try d.ownStrings(&d.reg.entries[f.entry].fields, live);
                    fields.mapEntities(&d.reg.entries[f.entry].fields, live, d, decodeRef);
                    if (d.host.finalize) |fin| {
                        if (fin(d.host.ctx, e) == .scene) rebuilds = true;
                    }
                }
                if (rebuilds) try d.rebuild();
                d.selection.clearRetainingCapacity();
                for (f.items.items) |it| try d.selection.append(d.gpa, it.sid);
            },
            .name => |n| {
                const e = d.entity(n.sid) orelse return error.NoSuchEntity;
                try d.applyName(e, if (o.backwards) n.old else n.new);
            },
            .snap => |s| {
                d.reloadTimed(.{ .bytes = if (o.backwards) s.before else s.after });
                try d.selectMany(.{ .ids = if (o.backwards) s.sel_before else s.sel_after });
            },
            .data => |x| {
                const live = try d.dataBytes(x.set, x.path);
                @memcpy(live, if (o.backwards) x.old.bytes else x.new.bytes);
                try d.ownStrings(&d.dataSets()[x.set].fields, live);
                d.touchData(x.set, x.path);
            },
            .files => |x| {
                for (x.files) |f| {
                    const value = (if (o.backwards) f.old_value else f.new_value) orelse continue;
                    const live = try d.dataBytes(f.set.?, f.path);
                    @memcpy(live, value.bytes);
                    try d.ownStrings(&d.dataSets()[f.set.?].fields, live);
                }
                for (x.files) |f| {
                    const writes = (if (o.backwards) f.old_text else f.new_text) != null;
                    const made_here = (if (o.backwards) f.new_text else f.old_text) == null;
                    if (!writes or made_here) continue;
                    var before = f;
                    var moved_buf: [1024]u8 = undefined;
                    if (!o.backwards) for (x.moves) |fm| {
                        before.path = fm.move.back().apply(&moved_buf, f.path) orelse continue;
                        break;
                    };
                    var buf: [1024]u8 = undefined;
                    if (fileio.exists(try d.filePath(&buf, before))) continue;
                    d.opts.console.err("{s}: {s} was deleted, so the step cannot write it. Bring the file back first, with the undo of its delete", .{ o.c.label, before.path });
                    return error.SaveFailed;
                }
                for (x.moves) |fm| {
                    var buf: [1024]u8 = undefined;
                    const target = if (o.backwards) fm.move.from else fm.move.to;
                    const full = fileio.pathIn(&buf, d.rootDir(fm.root), target) orelse return error.SaveFailed;
                    if (!fileio.dirExists(full) and !fileio.exists(full)) continue;
                    d.opts.console.err("{s}: {s} is taken, so the step cannot move its file there. Move that file away first", .{ o.c.label, target });
                    return error.SaveFailed;
                }
                if (!o.backwards) try d.moveFiles(.{ .moves = x.moves, .backwards = false });
                try d.writeFiles(.{ .files = x.files, .backwards = o.backwards });
                if (o.backwards) try d.moveFiles(.{ .moves = x.moves, .backwards = true });
                d.reportFiles(.{ .prefix = if (o.backwards) "Undo " else "Redo ", .label = o.c.label, .verb = if (o.backwards) "restored" else "wrote", .files = x.files, .skipped = &.{} });
                try d.filesWritten(.{ .x = x, .backwards = o.backwards });
            },
            .graph => |x| {
                const h = d.graphHost() orelse return error.NoSuchField;
                const pass = for (h.parsed.graph.passes, 0..) |p, i| {
                    if (std.mem.eql(u8, p.name, x.pass)) break i;
                } else return error.NoSuchField;
                const value = if (o.backwards) x.old else x.new;
                if (!h.setConstant(pass, x.field, value)) return error.NoSuchField;
                d.graph_edited = true;
            },
        }
    }

    fn filePath(d: *Doc, buf: []u8, f: FileChange) Error![:0]const u8 {
        if (f.set) |s| return d.dataPath(buf, s, f.path);
        return fileio.pathIn(buf, d.rootDir(f.root), f.path) orelse error.SaveFailed;
    }

    /// The folder on disk that paths of `root` are relative to.
    pub fn rootDir(d: *const Doc, root: scene.data.Root) []const u8 {
        return if (root == .assets) d.assetRoot() else d.opts.source_dir;
    }

    fn moveFiles(d: *Doc, o: struct { moves: []const FileMove, backwards: bool }) Error!void {
        for (0..o.moves.len) |k| {
            const fm = o.moves[if (o.backwards) o.moves.len - 1 - k else k];
            const mv = if (o.backwards) fm.move.back() else fm.move;
            var from_buf: [1024]u8 = undefined;
            var to_buf: [1024]u8 = undefined;
            const from = fileio.pathIn(&from_buf, d.rootDir(fm.root), mv.from) orelse return error.SaveFailed;
            const to = fileio.pathIn(&to_buf, d.rootDir(fm.root), mv.to) orelse return error.SaveFailed;
            const taken = fileio.dirExists(to) or fileio.exists(to);
            if (taken or !fileio.move(from, to)) {
                d.opts.console.err("cannot move {s} to {s}{s}", .{ from, to, if (taken) ": a file of that name is there" else "" });
                const done = if (o.backwards) o.moves[o.moves.len - k ..] else o.moves[0..k];
                d.moveFiles(.{ .moves = done, .backwards = !o.backwards }) catch |err| d.opts.console.err("cannot move the files back: {s}", .{@errorName(err)});
                return error.SaveFailed;
            }
            d.noteWritten();
            d.forgetFile(fm.root, mv.from);
            d.forgetFile(fm.root, mv.to);
            try d.path_changes.append(d.gpa, .{ .root = fm.root, .move = mv });
            try d.renameInHistory(fm.root, mv);
            if (fm.root != .source and !d.oneFolder()) continue;
            const pool = d.pool.allocator();
            d.opts.scene_path = try mv.moved(pool, d.opts.scene_path);
            for (d.tabs.items) |*t| {
                t.path = try mv.moved(pool, t.path);
                if (t.context) |c| t.context = try mv.moved(pool, c);
                for (t.candidates.items[0..t.candidates.len]) |*c| c.* = try mv.moved(pool, c.*);
            }
            for (d.written.items) |*f| f.path = try mv.moved(pool, f.path);
            for (d.closed_rows.items) |*rows| rows.path = try mv.moved(pool, rows.path);
            d.syncEditorFiles();
        }
    }

    /// Whether the game reads its source files and its assets from the same folder.
    pub fn oneFolder(d: *const Doc) bool {
        return std.mem.eql(u8, d.opts.source_dir, d.assetRoot());
    }

    /// Whether `path` is a ZON text file of the project: an ending of `data_files.embedded`, or a
    /// file of a data set of the game.
    pub fn isTextFile(d: *Doc, path: []const u8) bool {
        return data_files.isEmbedded(path) or (data_files.kindOf(path) == null and d.dataSetFor(path) != null);
    }

    fn stores(d: *Doc, buf: *[48]scene.DataSet) []const scene.DataSet {
        var n: usize = 0;
        for (d.dataSets()) |ds| {
            buf[n] = ds;
            n += 1;
        }
        if (d.world().resource(anim.Anim)) |an| for (an.dataSets()) |ds| {
            buf[n] = ds;
            n += 1;
        };
        if (d.world().resource(skel2d.Assets)) |as| for (as.dataSets()) |ds| {
            buf[n] = ds;
            n += 1;
        };
        return buf[0..n];
    }

    fn forgetFile(d: *Doc, root: scene.data.Root, path: []const u8) void {
        if (root == .assets or d.oneFolder()) {
            if (d.run_assets) |a| a.forget(path);
            if (audio.Mixer.of(d.world())) |mx| mx.forget(path);
            if (d.world().resource(tilemap2d.TileSets)) |ts| ts.forget(path);
        }
        var buf: [48]scene.DataSet = undefined;
        for (d.stores(&buf)) |ds| {
            if (ds.root == root or d.oneFolder()) ds.forget(path);
        }
        d.retryFailedLoads();
    }

    fn reword(d: *Doc, mv: asset_refs.Move, text: *[]u8) Error!void {
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const new = try asset_refs.rewrite(.{ .a = a, .text = try scene.dupeZ(a, text.*), .move = mv }) orelse return;
        const owned = try d.gpa.dupe(u8, new);
        d.gpa.free(text.*);
        text.* = owned;
    }

    fn renameInHistory(d: *Doc, root: scene.data.Root, mv: asset_refs.Move) Error!void {
        var lists: std.ArrayList([]Command) = .empty;
        defer lists.deinit(d.gpa);
        try lists.append(d.gpa, d.undo_stack.items);
        try lists.append(d.gpa, d.redo_stack.items);
        for (d.tabs.items) |*t| {
            try lists.append(d.gpa, t.undo.items);
            try lists.append(d.gpa, t.redo.items);
            if (t.mem_file) |*text| try d.reword(mv, text);
        }
        const same = d.oneFolder();
        for (lists.items) |steps| for (steps) |*c| {
            var mem = c.mem.promote(d.gpa);
            defer c.mem = mem.state;
            const a = mem.allocator();
            switch (c.data) {
                .name, .graph => {},
                .field => |x| for (x.items.items) |it| {
                    for ([_]Bytes{ it.old.bytes, it.new.bytes }) |bytes| {
                        if (!fields.renamePaths(.{ .f = &d.reg.entries[x.entry].fields, .bytes = bytes, .pool = a, .move = mv })) return error.OutOfMemory;
                    }
                },
                .snap => |*snap| {
                    try d.reword(mv, &snap.before);
                    try d.reword(mv, &snap.after);
                },
                .data => |*x| {
                    const ds = d.dataSets()[x.set];
                    if (same or ds.root == root) x.path = try mv.moved(a, x.path);
                    for ([_]Bytes{ x.old.bytes, x.new.bytes }) |bytes| {
                        if (!fields.renamePaths(.{ .f = &ds.fields, .bytes = bytes, .pool = a, .move = mv })) return error.OutOfMemory;
                    }
                },
                .files => |x| {
                    for (x.files) |*f| {
                        const f_root = if (f.set) |set| d.dataSets()[set].root else f.root;
                        if (d.isTextFile(f.path)) {
                            if (f.old_text) |*text| try d.reword(mv, text);
                            if (f.new_text) |*text| try d.reword(mv, text);
                        }
                        if (same or f_root == root) f.path = try mv.moved(a, f.path);
                    }
                    for (x.tabs) |*t| {
                        if (same or root == .source) t.path = try mv.moved(a, t.path);
                        try d.reword(mv, &t.old);
                        try d.reword(mv, &t.new);
                    }
                    for (x.moves) |*older| {
                        if (!same and older.root != root) continue;
                        older.move.from = try mv.moved(a, older.move.from);
                        older.move.to = try mv.moved(a, older.move.to);
                    }
                },
            }
            if (c.cross) |*x| {
                if (same or root == .source) x.path = try mv.moved(a, x.path);
                for ([_]*[]u8{ &x.before_file, &x.after_file, &x.before_text, &x.after_text }) |text| try d.reword(mv, text);
            }
        };
        if (d.clip_component) |*held| {
            var mem = held.copy.mem.promote(d.gpa);
            defer held.copy.mem = mem.state;
            if (!fields.renamePaths(.{ .f = &d.reg.entries[held.entry].fields, .bytes = held.copy.bytes, .pool = mem.allocator(), .move = mv })) return error.OutOfMemory;
        }
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (d.clip_text) |held| if (try asset_refs.rewrite(.{ .a = a, .text = held, .move = mv })) |new| {
            const owned = try scene.dupeZ(d.gpa, new);
            d.gpa.free(held);
            d.clip_text = owned;
        };
        for (d.written.items) |*f| {
            const new = try asset_refs.rewrite(.{ .a = a, .text = f.bytes, .move = mv }) orelse continue;
            f.bytes = try scene.dupeZ(d.pool.allocator(), new);
        }
    }

    /// Writes `bytes` to `path`, creating missing parent folders, and bumps `files_written`.
    /// On failure it logs to the editor console and returns `error.SaveFailed`.
    pub fn writeFile(d: *Doc, o: struct { path: [:0]const u8, bytes: []const u8 }) Error!void {
        fileio.makeParentDirs(o.path);
        if (!fileio.writeFile(o.path, o.bytes)) {
            d.opts.console.err("cannot write {s}", .{o.path});
            return error.SaveFailed;
        }
        d.noteWritten();
    }

    /// Call after creating or removing a file without `writeFile`, so the Assets panel rescans on its next `sync`.
    pub fn noteWritten(d: *Doc) void {
        d.files_written +%= 1;
    }

    fn writeFiles(d: *Doc, o: struct { files: []const FileChange, backwards: bool }) Error!void {
        for (o.files) |f| {
            var buf: [1024]u8 = undefined;
            const full = try d.filePath(&buf, f);
            const text_to_write = if (o.backwards) f.old_text else f.new_text;
            if (text_to_write) |text| {
                try d.writeFile(.{ .path = full, .bytes = text });
            } else {
                _ = std.c.unlink(full.ptr);
                d.noteWritten();
                if (f.set == null) try d.path_changes.append(d.gpa, .{ .root = f.root, .move = .{ .from = f.path, .to = "", .folder = false }, .gone = true });
            }
        }
        d.retryFailedLoads();
    }

    /// Lets the loaders read again the files that failed, and the tile sets whose files changed. Call it after
    /// files were written, moved or removed.
    pub fn retryFailedLoads(d: *Doc) void {
        if (d.world().resource(anim.Anim)) |an| an.forgetFailures();
        if (d.world().resource(skel2d.Assets)) |as| as.forgetFailures();
        if (d.world().resource(tilemap2d.TileSets)) |ts| _ = ts.reloadChanged();
    }

    fn reportFiles(d: *Doc, o: struct { prefix: []const u8, label: []const u8, verb: []const u8, files: []const FileChange, skipped: []const Skipped }) void {
        var w = std.Io.Writer.fixed(&d.file_report);
        fill: {
            w.print("{s}{s}:", .{ o.prefix, o.label }) catch break :fill;
            if (o.files.len > 0) w.print(" {s}", .{o.verb}) catch break :fill;
            for (o.files, 0..) |f, i| w.print("{s} {s}", .{ if (i == 0) "" else ",", f.path }) catch break :fill;
            for (o.skipped, 0..) |s, i| w.print("{s} skipped {s} ({s})", .{ if (i == 0 and o.files.len == 0) "" else ",", s.path, s.why }) catch break :fill;
        }
        d.file_report_len = w.buffered().len;
        d.opts.console.info("{s}", .{d.fileReport()});
        for (o.skipped) |s| d.opts.console.warn("{s}: left {s} as it is: {s}", .{ o.label, s.path, s.why });
    }

    /// Puts files a step could not read into `fileReport` and the Console, for a step that wrote no
    /// file: "Rename joint: skipped scenes/a.scene (3:5: error: ...)". Call it after the step.
    pub fn reportSkipped(d: *Doc, label: []const u8, skipped: []const Skipped) void {
        if (skipped.len > 0) d.reportFiles(.{ .prefix = "", .label = label, .verb = "", .files = &.{}, .skipped = skipped });
    }

    fn filesWritten(d: *Doc, o: struct { x: FilesCmd, backwards: bool }) Error!void {
        var maps_changed = false;
        for (o.x.files) |f| {
            const set = f.set orelse continue;
            if (f.old_value != null) d.dataSets()[set].setDirty(.{ .path = f.path, .dirty = o.backwards and f.was_dirty });
            if (comptime profile.has3d) {
                const maps = d.bonemap_set orelse continue;
                if (maps != set) continue;
                d.bonemaps.setOnDisk(f.path, (if (o.backwards) f.old_text else f.new_text) != null);
                maps_changed = true;
            }
        }
        if (comptime profile.has3d) {
            if (maps_changed) if (d.run_assets) |a| {
                _ = a.clips.reloadChanged();
            };
        }
        var sets_buf: [48]scene.DataSet = undefined;
        for (o.x.files) |f| {
            if (f.set != null) continue;
            const there = (if (o.backwards) f.old_text else f.new_text) != null;
            if (!there or !d.isTextFile(f.path)) {
                d.forgetFile(f.root, f.path);
                continue;
            }
            const editor_sets = d.dataSets().len;
            for (d.stores(&sets_buf), 0..) |ds, i| {
                if (!ds.owns(f.path) or !(ds.root == f.root or d.oneFolder())) continue;
                var loaded: std.ArrayList([]const u8) = .empty;
                defer loaded.deinit(d.gpa);
                ds.loaded(d.gpa, &loaded) catch return error.OutOfMemory;
                const held = for (loaded.items) |p| {
                    if (std.mem.eql(u8, p, f.path)) break true;
                } else false;
                if (!held) continue;
                var diag: scene.Diag = .{};
                ds.reload(f.path, &diag) catch d.opts.console.lines(.err, diag.message());
                if (i < editor_sets) if (d.host.dataChanged) |changed| {
                    _ = changed(d.host.ctx, i, f.path);
                };
            }
        }
        var active: ?[]const u8 = null;
        for (o.x.tabs) |t| {
            const want = if (o.backwards) t.old else t.new;
            const have = if (o.backwards) t.new else t.old;
            var moved_buf: [1024]u8 = undefined;
            var path = t.path;
            if (!o.backwards) for (o.x.moves) |fm| {
                if (fm.root != .source and !d.oneFolder()) continue;
                path = fm.move.apply(&moved_buf, t.path) orelse continue;
                break;
            };
            if (std.mem.eql(u8, path, d.activePath())) {
                active = want;
                continue;
            }
            for (d.tabs.items) |*tab| {
                const text = tab.text orelse continue;
                if (!std.mem.eql(u8, tab.path, path)) continue;
                if (!std.mem.eql(u8, text, have)) {
                    d.opts.console.warn("{s} changed in its tab since: the tab keeps its text", .{path});
                    continue;
                }
                tab.text = try d.gpa.dupe(u8, want);
                d.gpa.free(text);
            }
        }
        d.files_changed = true;
        if (active) |text| d.reloadTimed(.{ .bytes = text }) else try d.rebuild();
        if (o.x.moves.len > 0) d.applyContext();
    }

    /// The scene text tab `i` holds in memory. The caller frees it with the document's allocator.
    pub fn tabText(d: *Doc, i: usize) Error![]u8 {
        if (i >= d.tabCount()) return error.NoSuchTab;
        if (i == d.active_tab or d.tabs.items.len == 0) return d.sceneBytes();
        return d.gpa.dupe(u8, d.tabs.items[i].text orelse return error.NoSuchTab);
    }

    /// What the last step that wrote several files did, such as "Rename bone: wrote rig/a.skel2d,
    /// rig/a.clips2d", or "Undo Rename bone: restored ..." after its undo. Empty once another step
    /// is undone or redone.
    pub fn fileReport(d: *const Doc) []const u8 {
        return d.file_report[0..d.file_report_len];
    }

    /// Moves and writes several files as one undo step. The caller has changed the editor's value of
    /// each file that has a `before`. The `moves` happen first, in order, and the tabs, the context
    /// scenes and the started-on scene that name a moved scene follow it. Then every file of `edits`
    /// is written or removed, so the files on disk agree with each other, and each data file among
    /// them is saved from then on. `tabs` gives open tabs their new scene text in memory; whether a
    /// tab has unsaved edits stays as it was. Undo puts back the values, the bytes each file had on
    /// disk and the text of the tabs, removes a file that was not there, and moves the moved files
    /// back; redo does the step again. The scene is built again after each. `fileReport` names the
    /// files, and after them the `skipped` ones, each with its reason.
    pub fn commitFiles(d: *Doc, o: struct {
        edits: []const FileEdit = &.{},
        tabs: []const TabEdit = &.{},
        skipped: []const Skipped = &.{},
        moves: []const FileMove = &.{},
        label: []const u8,
    }) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        var cmd: FilesCmd = .{ .files = &.{}, .tabs = &.{} };
        var pushed = false;
        var mem: Arena = .init(d.gpa);
        errdefer if (!pushed) {
            d.freeFiles(cmd);
            mem.deinit();
        };
        cmd.files = d.gpa.alloc(FileChange, o.edits.len) catch return error.OutOfMemory;
        @memset(cmd.files, .{});
        cmd.tabs = d.gpa.alloc(TabChange, o.tabs.len) catch return error.OutOfMemory;
        @memset(cmd.tabs, .{});
        const pool = mem.allocator();
        for (o.tabs, cmd.tabs) |e, *t| {
            if (e.tab >= d.tabCount()) return error.NoSuchTab;
            t.path = try pool.dupe(u8, d.tabPath(e.tab));
            t.old = try d.tabText(e.tab);
            t.new = try d.gpa.dupe(u8, e.text);
        }
        const moves = try pool.alloc(FileMove, o.moves.len);
        for (o.moves, moves) |e, *mv| mv.* = .{ .root = e.root, .move = .{ .from = try pool.dupe(u8, e.move.from), .to = try pool.dupe(u8, e.move.to), .folder = e.move.folder } };
        cmd.moves = moves;
        try d.moveFiles(.{ .moves = moves, .backwards = false });
        errdefer if (!pushed) d.moveFiles(.{ .moves = moves, .backwards = true }) catch |err| d.opts.console.err("cannot move the files back: {s}", .{@errorName(err)});
        for (o.edits, cmd.files) |e, *f| {
            f.set = if (e.set) |set| @intCast(set) else null;
            f.root = e.root;
            f.path = try pool.dupe(u8, e.path);
            var buf: [1024]u8 = undefined;
            if (fileio.readFile(try d.filePath(&buf, f.*))) |on_disk| {
                defer fileio.alloc.free(on_disk);
                f.old_text = try d.gpa.dupe(u8, on_disk);
            }
            if (e.remove) continue;
            if (e.before) |before| {
                const set = e.set orelse return error.NoSuchData;
                const ds = d.dataSets()[set];
                const live = try d.dataBytes(set, e.path);
                f.was_dirty = ds.isDirty(e.path);
                f.old_value = try d.dupeData(set, before);
                f.new_value = try d.dupeData(set, live);
                var out: std.Io.Writer.Allocating = .init(d.gpa);
                defer out.deinit();
                ds.text(e.path, &out.writer) catch return error.SceneError;
                f.new_text = try d.gpa.dupe(u8, out.written());
            } else f.new_text = try d.gpa.dupe(u8, e.text orelse return error.NoSuchData);
        }
        d.writeFiles(.{ .files = cmd.files, .backwards = false }) catch |err| {
            d.writeFiles(.{ .files = cmd.files, .backwards = true }) catch |undo_err| d.opts.console.err("cannot restore the files: {s}", .{@errorName(undo_err)});
            return err;
        };
        try d.pushUndo(.{ .label = try pool.dupe(u8, o.label), .mem = mem.state, .data = .{ .files = cmd } });
        pushed = true;
        d.revision +%= 1;
        d.reportFiles(.{ .prefix = "", .label = o.label, .verb = "wrote", .files = cmd.files, .skipped = o.skipped });
        try d.filesWritten(.{ .x = cmd, .backwards = false });
    }

    const TextFile = struct { root: scene.data.Root, rel: []const u8 };

    fn textFiles(d: *Doc, a: Allocator, out: *std.ArrayList(TextFile)) Error!void {
        const dirs = [2][]const u8{ d.opts.source_dir, d.assetRoot() };
        for (dirs, [2]scene.data.Root{ .source, .assets }, 0..) |dir, root, r| {
            if (dir.len == 0 or (r == 1 and d.oneFolder())) continue;
            const other = fileio.below(dir, dirs[1 - r]);
            var files: std.ArrayList([]u8) = .empty;
            fileio.listFiles(a, dir, "", &files) catch |err| {
                d.opts.console.err("cannot list {s}: {s}", .{ dir, @errorName(err) });
                continue;
            };
            for (files.items) |rel| {
                if (other) |inner| if (fileio.isOrBelow(rel, inner)) continue;
                if (d.isTextFile(rel)) try out.append(a, .{ .root = root, .rel = rel });
            }
        }
    }

    /// Appends the ZON text files of the project that name the file `path`, or a file below it when
    /// `folder` is set: scenes, prefabs and data files of the source folder and the asset folder,
    /// and the open tabs whose unsaved text does. The paths are relative to the folder of each file
    /// and belong to the arena `a`.
    pub fn assetUsers(d: *Doc, o: struct { a: Allocator, path: []const u8, folder: bool, out: *std.ArrayList([]const u8) }) Error!void {
        const a = o.a;
        var files: std.ArrayList(TextFile) = .empty;
        try d.textFiles(a, &files);
        for (files.items) |file| {
            var buf: [1024]u8 = undefined;
            const on_disk = fileio.readFile(fileio.pathIn(&buf, d.rootDir(file.root), file.rel) orelse continue) orelse continue;
            defer fileio.alloc.free(on_disk);
            if (try asset_refs.names(.{ .a = a, .text = try scene.dupeZ(a, on_disk), .path = o.path, .folder = o.folder })) try o.out.append(a, file.rel);
        }
        tabs: for (0..d.tabCount()) |i| {
            for (o.out.items) |listed| if (std.mem.eql(u8, listed, d.tabPath(i))) continue :tabs;
            const held = try d.tabText(i);
            defer d.gpa.free(held);
            if (try asset_refs.names(.{ .a = a, .text = try scene.dupeZ(a, held), .path = o.path, .folder = o.folder })) try o.out.append(a, try a.dupe(u8, d.tabPath(i)));
        }
    }

    /// Gives the file or folder `from` of the folder `root` the path `to`, as one undo step. Every
    /// ZON text file of the project (`isTextFile`) that names the path, or a path below the folder,
    /// is written with the new one, and so is the text of every open tab. The values the editor and
    /// the game loaded from those files are read again, and what was loaded under the old path is
    /// dropped. A file keeps its ending. `error.BadPath`, with the reason in the Console, when `from`
    /// is not there, `to` is taken or is not a path below the folder, or a data file the step would
    /// write or move has unsaved edits.
    pub fn moveAsset(d: *Doc, o: struct { root: scene.data.Root, from: []const u8, to: []const u8 }) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const con = d.opts.console;
        var from_buf: [1024]u8 = undefined;
        var to_buf: [1024]u8 = undefined;
        const from = fileio.pathIn(&from_buf, d.rootDir(o.root), o.from) orelse return error.BadPath;
        const to = fileio.pathIn(&to_buf, d.rootDir(o.root), o.to) orelse return error.BadPath;
        const folder = fileio.dirExists(from);
        const mv: asset_refs.Move = .{ .from = o.from, .to = o.to, .folder = folder };
        var why: ?[]const u8 = if (std.mem.findScalar(u8, o.to, '\\') != null) "the new path is not a path below the folder" else null;
        var parts = std.mem.splitScalar(u8, o.to, '/');
        while (parts.next()) |part| {
            if (part.len == 0 or part[0] == '.') why = "the new path is not a path below the folder";
        }
        if (!folder and !fileio.exists(from)) why = "there is no such file";
        if (fileio.dirExists(to) or fileio.exists(to)) why = "the new path is taken";
        if (!folder and !std.mem.eql(u8, std.Io.Dir.path.extension(o.from), std.Io.Dir.path.extension(o.to))) why = "a file keeps its ending";
        if (folder and mv.hits(o.to)) why = "a folder cannot go into itself";
        if (why) |reason| {
            con.err("cannot move {s} to {s}: {s}", .{ o.from, o.to, reason });
            return error.BadPath;
        }
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var edits: std.ArrayList(FileEdit) = .empty;
        var tabs: std.ArrayList(TabEdit) = .empty;
        var files: std.ArrayList(TextFile) = .empty;
        try d.textFiles(a, &files);
        for (files.items) |file| {
            var buf: [1024]u8 = undefined;
            const on_disk = fileio.readFile(fileio.pathIn(&buf, d.rootDir(file.root), file.rel) orelse continue) orelse continue;
            defer fileio.alloc.free(on_disk);
            const new = try asset_refs.rewrite(.{ .a = a, .text = try scene.dupeZ(a, on_disk), .move = mv });
            const moved: ?[]const u8 = if (file.root == o.root or d.oneFolder()) mv.apply(&buf, file.rel) else null;
            if (new == null and moved == null) continue;
            for (d.dataSets()) |ds| {
                if (!ds.owns(file.rel) or !ds.isDirty(file.rel)) continue;
                con.err("cannot move {s} to {s}: {s} has unsaved edits. Save it first", .{ o.from, o.to, file.rel });
                return error.BadPath;
            }
            if (new) |text| try edits.append(a, .{ .set = null, .root = file.root, .path = try a.dupe(u8, moved orelse file.rel), .text = text });
        }
        for (0..d.tabCount()) |i| {
            const held = try d.tabText(i);
            defer d.gpa.free(held);
            const new = try asset_refs.rewrite(.{ .a = a, .text = try scene.dupeZ(a, held), .move = mv }) orelse continue;
            try tabs.append(a, .{ .tab = i, .text = new });
        }
        const same_folder = std.mem.eql(u8, std.Io.Dir.path.dirname(o.from) orelse "", std.Io.Dir.path.dirname(o.to) orelse "");
        try d.commitFiles(.{ .edits = edits.items, .tabs = tabs.items, .moves = &.{.{ .root = o.root, .move = mv }}, .label = if (same_folder) "Rename file" else "Move file" });
    }

    /// Deletes the file `path` of the folder `root` as one undo step, or the folder `path` when it is
    /// empty, which no undo brings back. `error.BadPath`, with the reason in the Console, for a scene
    /// that is open in a tab and for a folder that holds something.
    pub fn deleteAsset(d: *Doc, o: struct { root: scene.data.Root, path: []const u8 }) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        var buf: [1024]u8 = undefined;
        const full = fileio.pathIn(&buf, d.rootDir(o.root), o.path) orelse return error.BadPath;
        if (fileio.dirExists(full)) {
            if (!fileio.removeEmptyDir(full)) {
                d.opts.console.err("cannot delete {s}: the folder is not empty", .{o.path});
                return error.BadPath;
            }
            return d.noteWritten();
        }
        if (o.root == .source or d.oneFolder()) for (0..d.tabCount()) |i| {
            if (!std.mem.eql(u8, d.tabPath(i), o.path)) continue;
            d.opts.console.err("cannot delete {s}: it is open in a tab", .{o.path});
            return error.BadPath;
        };
        try d.commitFiles(.{ .edits = &.{.{ .set = null, .root = o.root, .path = o.path, .remove = true }}, .label = "Delete file" });
    }

    /// Makes the prefab file `path` read as `bytes` from now on without writing it: from memory when
    /// that differs from the disk, from the disk when it does not. Only the active prefab tab sees the
    /// memory copy (`switchTab` takes it away while another tab is active).
    fn serveFile(d: *Doc, path: []const u8, bytes: []const u8) Error!void {
        var buf: [1024]u8 = undefined;
        const full = try d.sourcePath(&buf, path);
        const on_disk = fileio.readFile(full);
        defer if (on_disk) |b| fileio.alloc.free(b);
        if (on_disk != null and std.mem.eql(u8, on_disk.?, bytes)) {
            d.unoverlay(path);
            d.mem_file = false;
        } else {
            try d.overlay(path, bytes);
            d.mem_file = true;
        }
    }

    /// Stops serving `path` from memory.
    fn unoverlay(d: *Doc, path: []const u8) void {
        var i: usize = 0;
        while (i < d.written.items.len) {
            if (std.mem.eql(u8, d.written.items[i].path, path)) _ = d.written.orderedRemove(i) else i += 1;
        }
        d.syncEditorFiles();
        d.files_changed = true;
    }

    /// The bytes served from memory for `path`, or null.
    fn overlayBytes(d: *Doc, path: []const u8) ?[]const u8 {
        for (d.written.items) |f| if (std.mem.eql(u8, f.path, path)) return f.bytes;
        return null;
    }

    // ------------------------------------------------------------------ data files (styles)

    /// The data files the game reads (`Host.data`), such as terrain styles, and those of the animation
    /// and navigation modules and of skel2d when the game installed them. Animation graphs, sprite sheets
    /// and 2D rigs are the editor's own copies (`graphs`, `sheets`, `rigs`), and so are the bone maps of a
    /// 3D game (`bonemaps`).
    /// The slice is valid until the next call.
    pub fn dataSets(d: *Doc) []const scene.DataSet {
        var n: usize = 0;
        if (d.host.data) |f| {
            for (f(d.host.ctx)) |s| {
                if (n == d.data_buf.len) break;
                d.data_buf[n] = s;
                n += 1;
            }
        }
        const runtime = d.host.world(d.host.ctx).resource(anim.Anim);
        const graph_root: scene.data.Root = if (runtime) |an| an.root else .source;
        d.graph_disk = .{ .root = if (graph_root == .assets) d.assetRoot() else d.opts.source_dir };
        d.graph_layers = .{ .first = d.graph_disk.source(), .second = if (runtime) |an| an.graph_store.source else scene.Source.none };
        d.graphs.source = d.graph_layers.source();
        if (n < d.data_buf.len) {
            d.data_buf[n] = d.graphs.dataSet("animgraph", data_files.animgraph);
            d.data_buf[n].edit = false;
            d.data_buf[n].textFn = graphText;
            d.data_buf[n].root = graph_root;
            d.graph_set = n;
            n += 1;
        }
        d.sheet_set = null;
        if (runtime) |an| {
            d.sheet_disk = .{ .root = d.graph_disk.root };
            d.sheet_layers = .{ .first = d.sheet_disk.source(), .second = an.sheet_store.source };
            d.sheets.source = d.sheet_layers.source();
            for (an.dataSets()) |s| {
                if (std.mem.eql(u8, s.ext, data_files.animgraph)) continue;
                if (n == d.data_buf.len) break;
                d.data_buf[n] = s;
                if (std.mem.eql(u8, s.ext, data_files.anim2d)) {
                    d.data_buf[n] = d.sheets.dataSet("anim2d", data_files.anim2d);
                    d.data_buf[n].edit = false;
                    d.data_buf[n].root = s.root;
                    d.sheet_set = n;
                }
                n += 1;
            }
        }
        if (comptime profile.has3d) {
            if (d.host.world(d.host.ctx).resource(nav3d.world.Nav) != null) {
                for (nav3d.dataSets()) |s| {
                    if (n == d.data_buf.len) break;
                    d.data_buf[n] = s;
                    n += 1;
                }
            }
        }
        if (d.host.world(d.host.ctx).resource(nav2d.world.Nav) != null) {
            for (nav2d.dataSets()) |s| {
                if (n == d.data_buf.len) break;
                d.data_buf[n] = s;
                n += 1;
            }
        }
        if (d.reg.indexOf(tilemap2d.TileMap2D) != null) {
            for (tilemap2d.dataSets()) |s| {
                if (n == d.data_buf.len) break;
                d.data_buf[n] = s;
                n += 1;
            }
        }
        d.rig_set = null;
        if (d.host.world(d.host.ctx).resource(skel2d.Assets)) |assets| {
            d.rig_disk = .{ .root = if (assets.root == .assets) d.assetRoot() else d.opts.source_dir };
            d.rig_layers = .{ .first = d.rig_disk.source(), .second = assets.rig_store.source };
            d.rigs.source = d.rig_layers.source();
            for (assets.dataSets()) |s| {
                if (n == d.data_buf.len) break;
                if (std.mem.eql(u8, s.ext, data_files.skel2d)) {
                    d.data_buf[n] = d.rigs.dataSet("skel2d", data_files.skel2d);
                    d.data_buf[n].edit = false;
                    d.data_buf[n].textFn = s.textFn;
                    d.data_buf[n].root = s.root;
                    d.rig_set = n;
                    n += 1;
                    continue;
                }
                d.data_buf[n] = s;
                n += 1;
            }
        }
        d.bonemap_set = null;
        if (comptime profile.has3d) {
            if (d.reg.indexOf(render3d_comps.Mesh3D) != null and n < d.data_buf.len) {
                d.data_buf[n] = d.bonemaps.dataSet();
                d.bonemap_set = n;
                n += 1;
            }
        }
        return d.data_buf[0..n];
    }

    fn graphText(ctx: ?*anyopaque, path: []const u8, w: *std.Io.Writer) scene.data.Error!void {
        const store: *scene.Store(anim.graph.Graph) = @ptrCast(@alignCast(ctx.?));
        const g = store.find(path) orelse return error.FileNotFound;
        anim.graph_text.write(w, g) catch return error.WriteFailed;
    }

    /// Appends the paths of every file a data set owns, relative to the set's root (`source_dir` or the
    /// asset folder): what the asset picker lists.
    pub fn listDataFiles(d: *Doc, out: *std.ArrayList([]u8)) void {
        for (d.dataSets()) |ds| {
            fileio.listFiles(d.gpa, d.dataRoot(ds), ds.ext, out) catch |err| d.opts.console.err("cannot list the {s} files: {s}", .{ ds.ext, @errorName(err) });
        }
    }

    /// The set that owns `path` (by its extension), or null.
    pub fn dataSetFor(d: *Doc, path: []const u8) ?usize {
        for (d.dataSets(), 0..) |s, i| {
            if (s.owns(path)) return i;
        }
        return null;
    }

    /// The live value of the data file `path` of set `set`, read on first use. Widgets edit these bytes.
    pub fn dataBytes(d: *Doc, set: usize, path: []const u8) Error![]u8 {
        const sets = d.dataSets();
        if (set >= sets.len) return error.NoSuchData;
        var diag: scene.Diag = .{};
        return sets[set].get(path, &diag) catch {
            d.opts.console.lines(.err, diag.message());
            return error.NoSuchData;
        };
    }

    fn dupeData(d: *Doc, set: usize, b: []const u8) Error!Copy {
        return .init(.{ .gpa = d.gpa, .f = &d.dataSets()[set].fields, .from = b });
    }

    /// A copy of the live value of a data file as it is now, for `commitData`. Hand it back with
    /// `freeBytes`.
    pub fn takeDataBefore(d: *Doc, set: usize, path: []const u8) Error!Bytes {
        const live = try d.dataBytes(set, path);
        const copy = try d.dupeData(set, live);
        errdefer copy.deinit(d.gpa);
        try d.data_befores.put(d.gpa, copy.bytes.ptr, copy.mem);
        return copy.bytes;
    }

    /// Records that the live value of data file `path` changed from `before` (the data twin of
    /// `commit`): undo, the dirty mark and the game's `dataChanged`.
    pub fn commitData(d: *Doc, o: struct { set: usize, path: []const u8, before: []const u8, merge: bool, label: []const u8 }) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const live = try d.dataBytes(o.set, o.path);
        const ds = d.dataSets()[o.set];
        if (ds.eqlFn(o.before, live)) return;
        const joins = o.merge and if (d.open) |c| c.data == .data and c.data.data.set == o.set and std.mem.eql(u8, c.data.data.path, o.path) else false;
        if (!joins) try d.closeEdit();
        const new = try d.dupeData(o.set, live);
        if (joins) {
            d.open.?.data.data.new.deinit(d.gpa);
            d.open.?.data.data.new = new;
        } else {
            errdefer new.deinit(d.gpa);
            const old = try d.dupeData(o.set, o.before);
            errdefer old.deinit(d.gpa);
            var mem: Arena = .init(d.gpa);
            errdefer mem.deinit();
            const a = mem.allocator();
            d.open = .{ .label = try a.dupe(u8, o.label), .mem = mem.state, .data = .{ .data = .{ .set = @intCast(o.set), .path = try a.dupe(u8, o.path), .old = old, .new = new } } };
        }
        d.touchData(o.set, o.path);
    }

    /// A data file changed: mark it unsaved and ask the game whether the scene has to be rebuilt
    /// once the edit ends.
    fn touchData(d: *Doc, set: usize, path: []const u8) void {
        d.dataSets()[set].setDirty(.{ .path = path, .dirty = true });
        if (d.host.dataChanged) |f| {
            if (f(d.host.ctx, set, path) == .scene) d.rebuild_pending = true;
        }
    }

    /// Sets the field at dotted `field` of the data file at `path` to `value` (a number, bool, enum,
    /// `Color`, ... of the field's exact size, or a string for a string field). One undo step.
    pub fn setDataField(d: *Doc, path: []const u8, field: []const u8, value: anytype) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const set = d.dataSetFor(path) orelse return error.NoSuchData;
        const live = try d.dataBytes(set, path);
        const loc = fields.locate(&d.dataSets()[set].fields, field) orelse return error.NoSuchField;
        const before = try d.takeDataBefore(set, path);
        defer d.freeBytes(before);
        const T = @TypeOf(value);
        if (comptime (@typeInfo(T) == .pointer)) {
            if (loc.field.kind != .string) return error.WrongValueSize;
            const dup = try d.keptText(value);
            fields.setSlice(live[loc.offset..][0..loc.field.size], dup.ptr, dup.len);
        } else {
            if (@sizeOf(T) != loc.field.size) return error.WrongValueSize;
            @memcpy(live[loc.offset..][0..loc.field.size], std.mem.asBytes(&value));
        }
        try d.commitData(.{ .set = set, .path = path, .before = before, .merge = false, .label = "Edit style" });
        try d.closeEdit();
    }

    /// Reads a field of a data file as `T`.
    pub fn getDataField(d: *Doc, T: type, path: []const u8, field: []const u8) Error!T {
        const set = d.dataSetFor(path) orelse return error.NoSuchData;
        const live = try d.dataBytes(set, path);
        const loc = fields.locate(&d.dataSets()[set].fields, field) orelse return error.NoSuchField;
        if (@sizeOf(T) != loc.field.size) return error.WrongValueSize;
        var out: T = undefined;
        @memcpy(std.mem.asBytes(&out), live[loc.offset..][0..loc.field.size]);
        return out;
    }

    /// True while a data file has edits that are not on disk.
    pub fn isDataDirty(d: *Doc, path: []const u8) bool {
        const set = d.dataSetFor(path) orelse return false;
        return d.dataSets()[set].isDirty(path);
    }

    fn graphHost(d: *Doc) ?*rendergraph.host.Host {
        const gx = gfx.Gfx.of(d.world()) orelse return null;
        return gx.graphHost();
    }

    /// Sets field `field` of pass `pass` of the running render graph to `value`, as the `set` of the graph
    /// file does, and marks the graph file unsaved: `save` writes it. The graph file holds the value, so
    /// every scene of the game gets it. In edit mode the change is an undo step, and with `merge` it joins
    /// the open step of the same field, as each frame of a drag does. While the game plays the value is set
    /// and no step is recorded. `error.NoSuchField` when the game has no graph, or the graph has no such
    /// pass, field or size.
    pub fn setGraphConstant(d: *Doc, o: struct { pass: usize, field: []const u8, value: []const f32, merge: bool = false, label: []const u8 }) Error!void {
        const h = d.graphHost() orelse return error.NoSuchField;
        if (o.pass >= h.parsed.graph.passes.len) return error.NoSuchField;
        const pass = h.parsed.graph.passes[o.pass].name;
        var nm: [128]u8 = undefined;
        const full = std.mem.print(&nm, "{s}.{s}", .{ pass, o.field }) catch return error.NoSuchField;
        const at = h.plan.uniformIndex(full) orelse return error.NoSuchField;
        var before_buf: [16]f32 = undefined;
        const before = h.plan.getUniform(h.reg.slice(), at, &before_buf) catch return error.NoSuchField;
        if (before.len != o.value.len) return error.NoSuchField;
        if (std.mem.eql(f32, before, o.value)) return;
        const joins = d.mode == .edit and o.merge and if (d.open) |c| c.data == .graph and std.mem.eql(u8, c.data.graph.pass, pass) and std.mem.eql(u8, c.data.graph.field, o.field) else false;
        if (d.mode != .edit or joins) {
            if (!h.setConstant(o.pass, o.field, o.value)) return error.NoSuchField;
            if (joins) @memcpy(d.open.?.data.graph.new, o.value);
            d.graph_edited = true;
            return;
        }
        try d.closeEdit();
        var mem: Arena = .init(d.gpa);
        errdefer mem.deinit();
        const a = mem.allocator();
        const step: GraphCmd = .{ .pass = try a.dupe(u8, pass), .field = try a.dupe(u8, o.field), .old = try a.dupe(f32, before), .new = try a.dupe(f32, o.value) };
        const label = try a.dupe(u8, o.label);
        if (!h.setConstant(o.pass, o.field, o.value)) return error.NoSuchField;
        d.graph_edited = true;
        d.open = .{ .label = label, .mem = mem.state, .data = .{ .graph = step } };
    }

    /// True while a step of this document changed the render graph and the graph file does not hold it.
    pub fn graphUnsaved(d: *Doc) bool {
        const h = d.graphHost() orelse return false;
        if (!h.dirty) d.graph_edited = false;
        return d.graph_edited and h.source.path != null;
    }

    /// True while any data file, or the render graph file, has unsaved edits.
    pub fn anyDataDirty(d: *Doc) bool {
        if (d.graphUnsaved()) return true;
        for (d.dataSets()) |s| {
            var paths: std.ArrayList([]const u8) = .empty;
            defer paths.deinit(d.gpa);
            s.loaded(d.gpa, &paths) catch continue;
            for (paths.items) |p| if (s.isDirty(p)) return true;
        }
        return false;
    }

    pub fn dataRoot(d: *const Doc, ds: scene.DataSet) []const u8 {
        return d.rootDir(ds.root);
    }

    /// The path on disk of the file `rel` of the game's source folder (a scene, a prefab). The editor reads
    /// and writes source files at this path only, so the working directory never decides where a file goes.
    pub fn sourcePath(d: *const Doc, buf: []u8, rel: []const u8) Error![:0]const u8 {
        return fileio.pathIn(buf, d.opts.source_dir, rel) orelse error.SaveFailed;
    }

    /// The path on disk of the file `rel` of the data set `set`, in the folder the game reads the set from.
    pub fn dataPath(d: *Doc, buf: []u8, set: usize, rel: []const u8) Error![:0]const u8 {
        return fileio.pathIn(buf, d.dataRoot(d.dataSets()[set]), rel) orelse error.SaveFailed;
    }

    /// The name the project knows a file by, from a path the user typed or picked: a path below the
    /// source folder loses the folder, a relative path is that name already. `error.BadPath` for an
    /// absolute path outside the source folder.
    pub fn sourceName(d: *const Doc, path: []const u8) Error![]const u8 {
        if (!std.Io.Dir.path.isAbsolute(path)) return path;
        return fileio.below(d.opts.source_dir, path) orelse error.BadPath;
    }

    /// Writes the canonical text of one data file to `<root>/<path>`, where `root` is the folder of
    /// its set (`dataRoot`), so the file is saved where the game reads it.
    pub fn saveData(d: *Doc, path: []const u8) Error!void {
        const set = d.dataSetFor(path) orelse return error.NoSuchData;
        _ = try d.dataBytes(set, path);
        var out: std.Io.Writer.Allocating = .init(d.gpa);
        defer out.deinit();
        d.dataSets()[set].text(path, &out.writer) catch return error.SceneError;
        var buf: [1024]u8 = undefined;
        const full = try d.dataPath(&buf, set, path);
        try d.writeFile(.{ .path = full, .bytes = out.written() });
        d.dataSets()[set].setDirty(.{ .path = path, .dirty = false });
        d.opts.console.info("saved {s} ({d} bytes)", .{ full, out.written().len });
        if (comptime profile.has3d) {
            if (set == d.bonemap_set) if (d.run_assets) |a| {
                _ = a.clips.reloadChanged();
            };
        }
        if ((set == d.graph_set or set == d.rig_set or set == d.sheet_set or set == d.bonemap_set) and d.mode == .edit) {
            d.files_changed = true;
            try d.rebuild();
        }
    }

    /// Writes every data file with unsaved edits, and the render graph file when `graphUnsaved`.
    pub fn saveAllData(d: *Doc) Error!void {
        if (d.graphUnsaved()) {
            const h = d.graphHost().?;
            h.save() catch |err| {
                d.opts.console.err("cannot save the render graph {s}: {s}", .{ h.source.path.?, @errorName(err) });
                return error.SaveFailed;
            };
            d.graph_edited = false;
            d.noteWritten();
            d.opts.console.info("saved {s}", .{h.source.path.?});
        }
        for (d.dataSets()) |s| {
            var paths: std.ArrayList([]const u8) = .empty;
            defer paths.deinit(d.gpa);
            s.loaded(d.gpa, &paths) catch continue;
            for (paths.items) |p| {
                if (s.isDirty(p)) try d.saveData(p);
            }
        }
    }

    /// Throws away the edits of a data file: its text is read from disk again.
    pub fn revertData(d: *Doc, path: []const u8) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const set = d.dataSetFor(path) orelse return error.NoSuchData;
        try d.closeEdit();
        var diag: scene.Diag = .{};
        d.dataSets()[set].reload(path, &diag) catch {
            d.opts.console.lines(.err, diag.message());
            return error.NoSuchData;
        };
        if (d.host.dataChanged) |f| {
            if (f(d.host.ctx, set, path) == .scene) try d.rebuild();
        }
    }

    // ------------------------------------------------------------------ the files behind an entity

    /// Every file that shapes entity `sid`: the file that defines its node, the files layered on it
    /// (the scene or prefab that holds it, variants over it), innermost first, and the active tab's
    /// file last (the file the entity is listed in). A plain entity has just the tab's file. Paths
    /// belong to the prefab cache or the document, and stay valid until the next rebuild.
    pub fn sceneFilesOf(d: *Doc, sid: u32) Error!FileList {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        var out: FileList = .{};
        const chain = scene.chainOf(d.world(), d.refs().prefabs, e) catch &.{};
        for (chain) |p| out.add(p);
        out.add(d.activePath());
        return out;
    }

    /// The command behind the Hierarchy's Open scene menu: opens the `index`th file of
    /// `sceneFilesOf(sid)` in its own tab (or switches to its tab). Returns the tab's index.
    pub fn openSceneOf(d: *Doc, sid: u32, index: usize) Error!usize {
        const files = try d.sceneFilesOf(sid);
        if (index >= files.len) return error.NoSuchTab;
        return d.openTab(files.items[index]);
    }

    /// What the Hierarchy writes next to a row: null for an entity that is not from a scene file,
    /// "instance" for the root of an instance, "prefab did not load" for a placeholder, "has unread
    /// blocks" for an entity with blocks the load kept without reading them, the file's name
    /// ("hero.scene") for an instance nested in another file's tree, "node" for any other node of an
    /// instance; null for an entity that is not from a prefab.
    pub fn rowTag(d: *Doc, e: Entity) ?[]const u8 {
        const w = d.world();
        if (w.has(scene.PrefabLink, e)) return "instance";
        if (d.placeholderOf(e) != null) return "prefab did not load";
        if (d.hasUnread(e)) return "has unread blocks";
        if (!w.has(scene.PrefabChild, e)) return null;
        const nr = (scene.nodeOf(w, d.refs().prefabs, e) catch return "node") orelse return "node";
        const mine = nr.node.sources;
        const root = nr.template.nodes[0].sources;
        // The files this node has beyond what the whole instance has: the nested prefab it comes from.
        var common: usize = 0;
        while (common < mine.len and common < root.len and std.mem.eql(u8, mine[mine.len - 1 - common], root[root.len - 1 - common])) common += 1;
        const own = mine[0 .. mine.len - common];
        if (own.len == 0 or nr.node.key.len != 1) return "node";
        return std.Io.Dir.path.basename(own[own.len - 1]);
    }

    // ------------------------------------------------------------------ tabs

    fn ensureTabs(d: *Doc) Error!void {
        if (d.tabs.items.len > 0) return;
        try d.tabs.append(d.gpa, .{ .path = d.opts.scene_path, .kind = .scene });
    }

    pub fn tabCount(d: *const Doc) usize {
        return @max(d.tabs.items.len, 1);
    }

    pub fn tabPath(d: *const Doc, i: usize) []const u8 {
        return if (d.tabs.items.len == 0) d.opts.scene_path else d.tabs.items[i].path;
    }

    pub fn tabKind(d: *const Doc, i: usize) TabKind {
        return if (d.tabs.items.len == 0) .scene else d.tabs.items[i].kind;
    }

    /// Whether tab `i` has unsaved edits.
    pub fn tabDirty(d: *const Doc, i: usize) bool {
        if (i == d.active_tab) return d.dirty;
        return d.tabs.items[i].dirty;
    }

    /// The scene ids selected in tab `i`, the primary last.
    pub fn tabSelection(d: *const Doc, i: usize) []const u32 {
        return if (i == d.active_tab) d.selection.items else d.tabs.items[i].selection.items;
    }

    fn dropSignals(d: *Doc, t: *Tab) void {
        for (t.signals.items) |name| d.gpa.free(name);
        for (t.signal_files.items) |path| d.gpa.free(path);
        t.signals.deinit(d.gpa);
        t.signal_files.deinit(d.gpa);
        t.signals = .empty;
        t.signal_files = .empty;
        t.signals_of = null;
    }

    fn prefabText(d: *Doc, path: []const u8) Allocator.Error!?[:0]u8 {
        for (d.tabs.items) |*t| {
            if (t.kind == .prefab and std.mem.eql(u8, t.path, path)) if (t.mem_file) |held| return try scene.dupeZ(d.gpa, held);
        }
        if (d.overlayBytes(path)) |held| return try scene.dupeZ(d.gpa, held);
        return d.refs().prefabs.source.read(d.gpa, path);
    }

    fn signalsHash(d: *Doc, t: *const Tab) Allocator.Error!u64 {
        var hash: std.hash.Wyhash = .init(0);
        hash.update(t.text.?);
        for (t.signal_files.items) |path| {
            const bytes = try d.prefabText(path) orelse continue;
            defer d.gpa.free(bytes);
            hash.update(path);
            hash.update(bytes);
        }
        return hash.final();
    }

    pub fn tabSignals(d: *Doc, i: usize) Allocator.Error![]const []const u8 {
        if (i >= d.tabs.items.len or i == d.active_tab) return &.{};
        const t = &d.tabs.items[i];
        const text = t.text orelse return &.{};
        if (t.signals_of == try d.signalsHash(t)) return t.signals.items;
        d.dropSignals(t);
        const own = try scene.dupeZ(d.gpa, text);
        defer d.gpa.free(own);
        try signal_names.collect(.{ .gpa = d.gpa, .text = own, .names = &t.signals, .prefabs = &t.signal_files });
        var at: usize = 0;
        while (at < t.signal_files.items.len) : (at += 1) {
            const bytes = try d.prefabText(t.signal_files.items[at]) orelse continue;
            defer d.gpa.free(bytes);
            try signal_names.collect(.{ .gpa = d.gpa, .text = bytes, .names = &t.signals, .prefabs = &t.signal_files });
        }
        t.signals_of = try d.signalsHash(t);
        return t.signals.items;
    }

    /// The file the active tab edits, relative to the source directory.
    pub fn activePath(d: *const Doc) []const u8 {
        return d.tabPath(d.active_tab);
    }

    pub fn isPrefabTab(d: *const Doc) bool {
        return d.tabKind(d.active_tab) == .prefab;
    }

    /// Opens `path` (a `.scene` file) in its own tab, or switches to it when it is open. A scene file
    /// is edited as the scene; a prefab file as one instance of it, in an empty scene. Each tab has its
    /// own undo history and selection and shares the game's world: only the active tab's entities exist,
    /// the other tabs keep their scene as text. Returns the tab's index.
    pub fn openTab(d: *Doc, typed: []const u8) Error!usize {
        if (d.mode != .edit) return error.NotInEditMode;
        const path = try d.sourceName(typed);
        try d.ensureTabs();
        for (d.tabs.items, 0..) |t, i| {
            if (std.mem.eql(u8, t.path, path)) {
                try d.switchTab(i);
                return i;
            }
        }
        const bytes = d.refs().prefabs.source.read(d.gpa, path) orelse {
            d.opts.console.err("{s}: file not found", .{path});
            return error.NoSuchTab;
        };
        defer d.gpa.free(bytes);
        const kind: TabKind = switch (scene.fileKind(d.gpa, bytes)) {
            .scene => .scene,
            .prefab => .prefab,
            .invalid => {
                d.opts.console.err("{s}: not a scene or prefab file", .{path});
                return error.NoSuchTab;
            },
        };
        const text: []u8 = switch (kind) {
            .scene => try d.gpa.dupe(u8, bytes),
            .prefab => try prefabTabText(d.gpa, path),
        };
        errdefer d.gpa.free(text);
        const owned = try d.pool.allocator().dupe(u8, path);
        var tab: Tab = .{ .path = owned, .kind = kind, .text = text };
        tab.candidates = d.findContexts(owned, &tab.cand_via);
        for ([_][]const u8{ d.activePath(), d.tabPath(0) }) |open| {
            for (tab.candidates.slice()) |cand| {
                if (tab.context == null and std.mem.eql(u8, cand, open)) tab.context = cand;
            }
        }
        try d.tabs.append(d.gpa, tab);
        const idx = d.tabs.items.len - 1;
        const from = d.active_tab;
        d.switchTab(idx) catch |err| {
            // Not open after all.
            if (d.tabs.items.len == idx + 1) {
                d.gpa.free(d.tabs.items[idx].text orelse &.{});
                _ = d.tabs.pop();
            }
            return err;
        };
        if (kind == .prefab) d.select(prefab_root_id);
        if (kind == .prefab) if (d.entity(prefab_root_id)) |root| if (d.placeholderOf(root)) |held| {
            d.opts.console.lines(.err, held.why);
            try d.switchTab(from);
            try d.closeTab(idx);
            return error.SceneError;
        };
        return idx;
    }

    /// Makes tab `i` the active one: the scene of the tab being left is kept as text with its undo
    /// history and selection, and the game is rebuilt from the other tab's scene.
    pub fn switchTab(d: *Doc, i: usize) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.ensureTabs();
        if (i >= d.tabs.items.len) return error.NoSuchTab;
        if (i == d.active_tab) return;
        try d.closeEdit();
        const text = try d.sceneBytes();
        errdefer d.gpa.free(text);
        const cur = &d.tabs.items[d.active_tab];
        const next = &d.tabs.items[i];
        cur.text = text;
        cur.undo = d.undo_stack;
        cur.redo = d.redo_stack;
        cur.selection = d.selection;
        cur.dirty = d.dirty;
        d.undo_stack = next.undo;
        d.redo_stack = next.redo;
        next.undo = .empty;
        next.redo = .empty;
        d.selection = next.selection;
        next.selection = .empty;
        d.dirty = next.dirty;
        const bytes = next.text.?;
        next.text = null;
        // A prefab file served from memory is seen by its own tab only.
        if (d.mem_file) {
            if (d.overlayBytes(cur.path)) |mb| cur.mem_file = d.gpa.dupe(u8, mb) catch null;
            d.unoverlay(cur.path);
            d.mem_file = false;
        }
        if (next.mem_file) |mb| {
            d.overlay(next.path, mb) catch |err| d.opts.console.err("cannot keep the unsaved text of {s}: {s}", .{ next.path, @errorName(err) });
            d.gpa.free(mb);
            next.mem_file = null;
            d.mem_file = true;
        }
        d.active_tab = i;
        d.reloadTimed(.{ .bytes = bytes });
        d.gpa.free(bytes);
        var at = d.selection.items.len;
        while (at > 0) {
            at -= 1;
            if (d.entity(d.selection.items[at]) == null) _ = d.selection.orderedRemove(at);
        }
        d.applyContext();
    }

    // ------------------------------------------------------------------ context preview

    /// The scene files that contain `path`, directly (`.prefab = "<path>"`) or through other files, up to
    /// `max_context_depth` files deep. Order: the scene the editor was started on first, when it
    /// qualifies, then the nearest first (a scene that instances the file before one that instances a
    /// file that does), each level by name. A cycle between files is walked once. Their paths belong to
    /// the document. `via` gets, per candidate, the files between it and `path` as text (outermost
    /// first, empty for a direct one). Not for every frame: it reads every scene file.
    fn findContexts(d: *Doc, path: []const u8, via: *[16][]const u8) FileList {
        var out: FileList = .{};
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var files: std.ArrayList([]u8) = .empty;
        defer {
            for (files.items) |f| d.gpa.free(f);
            files.deinit(d.gpa);
        }
        fileio.listFiles(d.gpa, d.opts.source_dir, data_files.scene, &files) catch |err| d.opts.console.err("cannot list the scenes: {s}", .{@errorName(err)});
        const main = d.tabPath(0);
        var order: std.ArrayList([]const u8) = .empty;
        order.append(a, main) catch return out;
        for (files.items) |f| {
            if (!std.mem.eql(u8, f, main)) order.append(a, f) catch return out;
        }

        // What each file names with `.prefab = "..."`, and whether it is a scene.
        const Node = struct { name: []const u8, refs: []const []const u8, is_scene: bool, next: ?usize = null, depth: u32 = 0, seen: bool = false };
        var nodes: std.ArrayList(Node) = .empty;
        for (order.items) |f| {
            const bytes = d.refs().prefabs.source.read(d.gpa, f) orelse continue;
            defer d.gpa.free(bytes);
            var names: std.ArrayList([]const u8) = .empty;
            var rest: []const u8 = bytes;
            const key = ".prefab = \"";
            while (std.mem.find(u8, rest, key)) |at| {
                rest = rest[at + key.len ..];
                const end = std.mem.findScalar(u8, rest, '"') orelse break;
                names.append(a, a.dupe(u8, rest[0..end]) catch return out) catch return out;
                rest = rest[end..];
            }
            nodes.append(a, .{ .name = a.dupe(u8, f) catch return out, .refs = names.items, .is_scene = scene.fileKind(d.gpa, bytes) == .scene }) catch return out;
        }

        // Breadth first from the edited file up to the files that name it: `next` is the file one step
        // closer to it.
        var queue: std.ArrayList(?usize) = .empty;
        queue.append(a, null) catch return out;
        var head: usize = 0;
        var found: std.ArrayList(usize) = .empty;
        while (head < queue.items.len) : (head += 1) {
            const cur = queue.items[head];
            const cur_name = if (cur) |c| nodes.items[c].name else path;
            const cur_depth: u32 = if (cur) |c| nodes.items[c].depth else 0;
            if (cur_depth >= max_context_depth) continue;
            for (nodes.items, 0..) |*n, i| {
                if (n.seen or std.mem.eql(u8, n.name, path)) continue;
                const names = for (n.refs) |r| {
                    if (std.mem.eql(u8, r, cur_name)) break true;
                } else false;
                if (!names) continue;
                n.seen = true;
                n.next = cur;
                n.depth = cur_depth + 1;
                queue.append(a, i) catch return out;
                if (n.is_scene) found.append(a, i) catch return out;
            }
        }
        // The started-on scene first, the others as found (nearest first).
        var sorted: std.ArrayList(usize) = .empty;
        for (found.items) |i| {
            if (std.mem.eql(u8, nodes.items[i].name, main)) sorted.append(a, i) catch return out;
        }
        for (found.items) |i| {
            if (!std.mem.eql(u8, nodes.items[i].name, main)) sorted.append(a, i) catch return out;
        }
        for (sorted.items) |i| {
            if (out.len == out.items.len) break;
            const owned = d.pool.allocator().dupe(u8, nodes.items[i].name) catch return out;
            var text: std.ArrayList(u8) = .empty;
            var cur = nodes.items[i].next;
            while (cur) |c| : (cur = nodes.items[c].next) {
                if (text.items.len > 0) text.appendSlice(a, " > ") catch break;
                text.appendSlice(a, nodes.items[c].name) catch break;
            }
            via[out.len] = d.pool.allocator().dupe(u8, text.items) catch "";
            out.add(owned);
        }
        return out;
    }

    /// The files between candidate `k` of tab `i` and the edited file, outermost first, separated by
    /// " > "; empty when the scene names the file itself.
    pub fn contextVia(d: *const Doc, i: usize, k: usize) []const u8 {
        if (i >= d.tabs.items.len or k >= d.tabs.items[i].candidates.len) return "";
        return d.tabs.items[i].cand_via[k];
    }

    /// The picker's text for candidate `k` of tab `i`: the path, and `(via ...)` for an indirect one.
    pub fn contextLabel(d: *const Doc, i: usize, k: usize, buf: []u8) []const u8 {
        const cands = d.contextCandidates(i);
        if (k >= cands.len) return "";
        const via = d.contextVia(i, k);
        if (via.len == 0) return std.mem.print(buf, "{s}", .{cands[k]}) catch cands[k];
        return std.mem.print(buf, "{s} (via {s})", .{ cands[k], via }) catch cands[k];
    }

    /// How many instances of the edited file the shown context holds (it draws the file at the first
    /// one), 0 with no context.
    pub fn contextInstances(d: *const Doc) usize {
        const c = d.context orelse return 0;
        return c.instances;
    }

    /// What the picker says when the context scene holds the file more than once; empty otherwise.
    pub fn contextNote(d: *const Doc, buf: []u8) []const u8 {
        const n = d.contextInstances();
        if (n < 2) return "";
        return std.mem.print(buf, "{d} instances, the first is shown", .{n}) catch "";
    }

    /// The scenes tab `i` can show as its context.
    pub fn contextCandidates(d: *const Doc, i: usize) []const []const u8 {
        if (i >= d.tabs.items.len) return &.{};
        return d.tabs.items[i].candidates.slice();
    }

    /// The context scene of the active tab (whether shown or not), or null.
    pub fn tabContext(d: *const Doc) ?[]const u8 {
        if (d.active_tab >= d.tabs.items.len) return null;
        return d.tabs.items[d.active_tab].context;
    }

    /// Turns the context preview on or off for all tabs. Turning it on gives the active tab the first
    /// of its `contextCandidates` when it has no context scene.
    pub fn setContextOn(d: *Doc, o: struct { on: bool }) void {
        d.context_on = o.on;
        if (o.on and d.active_tab < d.tabs.items.len) {
            const t = &d.tabs.items[d.active_tab];
            if (t.context == null and t.candidates.len > 0) t.context = t.candidates.items[0];
        }
        d.applyContext();
    }

    /// Chooses the context scene of the active tab (one of `contextCandidates`), or none.
    pub fn setTabContext(d: *Doc, path: ?[]const u8) Error!void {
        if (d.active_tab >= d.tabs.items.len) return error.NoSuchTab;
        const t = &d.tabs.items[d.active_tab];
        if (path) |p| {
            var found: ?[]const u8 = null;
            for (t.candidates.slice()) |c| {
                if (std.mem.eql(u8, c, p)) found = c;
            }
            t.context = found orelse return error.NoSuchTab;
        } else t.context = null;
        d.applyContext();
    }

    fn dropContext(d: *Doc) void {
        if (d.context) |c| c.destroy(d.host);
        d.context = null;
    }

    /// Builds the context of the active tab, or drops it.
    fn applyContext(d: *Doc) void {
        d.dropContext();
        const path: []const u8 = (if (d.context_on) d.tabContext() else null) orelse return;
        const bytes = d.refs().prefabs.source.read(d.gpa, path) orelse {
            d.opts.console.warn("{s}: context scene not found", .{path});
            return;
        };
        defer d.gpa.free(bytes);
        d.context = context_mod.Context.create(d.gpa, d.host, .{ .bytes = bytes, .hide = d.activePath(), .path = path, .console = d.opts.console }) catch |err| {
            d.opts.console.warn("{s}: no context preview ({s})", .{ path, @errorName(err) });
            return;
        };
    }

    /// Closes tab `i` and drops its unsaved edits without asking; UI callers go through
    /// `Unsaved.proceed` first. Fails with `error.NoSuchTab` for tab 0 or an out-of-range `i`, and
    /// with `error.NotInEditMode` outside edit mode.
    pub fn closeTab(d: *Doc, i: usize) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        if (i == 0 or i >= d.tabs.items.len) return error.NoSuchTab;
        if (d.active_tab == i) try d.switchTab(0);
        var t = d.tabs.orderedRemove(i);
        if (t.text) |x| d.gpa.free(x);
        if (t.mem_file) |x| d.gpa.free(x);
        d.dropSignals(&t);
        t.selection.deinit(d.gpa);
        d.clearStack(&t.undo);
        d.clearStack(&t.redo);
        t.undo.deinit(d.gpa);
        t.redo.deinit(d.gpa);
        if (d.active_tab > i) d.active_tab -= 1;
    }

    // ------------------------------------------------------------------ prefab files

    /// Writes the prefab `root` was made from with the instance's values in it
    /// (`scene.applyToPrefab`), then marks the files changed so the next rebuild reads them again.
    /// Refuses with `error.StalePrefab` when the file changed on disk after the scene loaded it.
    fn writePrefabFile(d: *Doc, o: struct { root: Entity, tab: bool }) Error![]u8 {
        const link = d.world().get(scene.PrefabLink, o.root) orelse return error.NotAnInstance;
        var out: std.Io.Writer.Allocating = .init(d.gpa);
        errdefer out.deinit();
        var diag: scene.Diag = .{};
        const written = if (o.tab)
            scene.applyTabToPrefab(d.world(), d.refs().prefabs, o.root, &out.writer, .{ .diag = &diag })
        else
            scene.applyToPrefab(d.world(), d.refs().prefabs, o.root, &out.writer, .{ .diag = &diag });
        written catch |err| {
            d.opts.console.lines(.err, diag.message());
            return switch (err) {
                error.StalePrefab => error.StalePrefab,
                error.OutOfMemory => error.OutOfMemory,
                error.Unsupported, error.UnsavedReference => if (o.tab) error.NotSavable else error.SceneError,
                else => error.SceneError,
            };
        };
        var buf: [1024]u8 = undefined;
        const full = try d.sourcePath(&buf, link.path);
        try d.writeFile(.{ .path = full, .bytes = out.written() });
        d.files_changed = true;
        d.opts.console.info("saved prefab {s} ({d} bytes)", .{ full, out.written().len });
        return out.toOwnedSlice() catch error.OutOfMemory;
    }

    /// Folds the values of the prefab instance `sid` (and of its tree) into its prefab file. Every
    /// instance of the prefab changes with it; the scene is rebuilt to show that.
    pub fn applyInstance(d: *Doc, sid: u32) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        d.gpa.free(try d.writePrefabFile(.{ .root = e, .tab = false }));
        d.dirty = true;
        try d.rebuild();
    }

    /// Puts the instance `sid` back to what its prefab says: every component takes the prefab's
    /// values, components the instance added go, components it removed come back. The instance's
    /// position stays. One undo step. Refuses with `error.StalePrefab` when the prefab file changed
    /// on disk since the scene loaded it, because nodes are matched by index.
    pub fn revertInstance(d: *Doc, sid: u32) Error!void {
        const e = d.entity(sid) orelse return error.NoSuchEntity;
        const link = d.world().get(scene.PrefabLink, e) orelse return error.NotAnInstance;
        if (d.refs().prefabs.isStale(link.path)) {
            d.opts.console.err("{s} changed on disk after the scene loaded it; reload the scene before reverting", .{link.path});
            return error.StalePrefab;
        }
        _ = try d.structural("Revert to scene file", sid, struct {
            fn run(id: u32, dd: *Doc) Error!?u32 {
                try dd.revertTree(dd.entity(id).?);
                try dd.selectTouched(&.{id});
                return null;
            }
        }.run);
    }

    fn revertTree(d: *Doc, root: Entity) Error!void {
        const w = d.world();
        const rf = d.refs();
        const nr = (scene.nodeOf(w, rf.prefabs, root) catch return error.NoPrefab) orelse return error.NoPrefab;
        const t = nr.template;
        const ents = try d.gpa.alloc(Entity, t.nodes.len);
        defer d.gpa.free(ents);
        @memset(ents, Entity.null_entity);
        ents[0] = root;
        var q = w.query(.{scene.PrefabChild}).chunks();
        while (q.next()) |ch| {
            for (ch.entities(), ch.slice(scene.PrefabChild)) |ce, pc| {
                if (pc.root.eql(root) and pc.node < ents.len) ents[pc.node] = ce;
            }
        }
        for (t.nodes, 0..) |*tn, j| {
            const ent = ents[j];
            if (ent.isNull()) continue;
            for (d.reg.entries, 0..) |*en, i| {
                if (d.isDerived(ent, i)) continue;
                const has = w.hasId(ent, d.reg.ids[i]);
                if (tn.find(i)) |tb| {
                    // The root keeps its place in the scene.
                    if (j == 0 and has and (d.reg.indexOf(transform.Transform2D) == i or d.reg.indexOf(transform.Transform3D) == i)) continue;
                    if (!has) en.add(w, ent);
                    const live = w.componentBytes(ent, d.reg.ids[i]) orelse continue;
                    @memcpy(live, tb);
                    for (tn.fixups) |f| {
                        if (f.entry != i) continue;
                        const target: Entity = if (f.target < ents.len) ents[f.target] else Entity.null_entity;
                        @memcpy(live[f.offset..][0..@sizeOf(Entity)], std.mem.asBytes(&target));
                    }
                } else if (has) en.remove(w, ent);
            }
        }
    }

    /// Whether the prefab tab has nodes the file lacks, or lacks nodes the file has.
    fn tabTreeEdited(d: *Doc) bool {
        const w = d.world();
        const root = d.entity(prefab_root_id) orelse return false;
        const link = w.get(scene.PrefabLink, root) orelse return false;
        var diag: scene.Diag = .{};
        const t = d.refs().prefabs.get(link.path, &diag) catch return false;
        var kids: usize = 0;
        var other: usize = 0;
        var q = w.query(.{scene.SceneId}).chunks();
        while (q.next()) |ch| {
            for (ch.entities()) |e| {
                if (e.eql(root)) continue;
                if (w.has(scene.PrefabChild, e)) kids += 1 else other += 1;
            }
        }
        return other > 0 or kids + 1 != t.nodes.len;
    }

    /// Reads the prefab and scene files again (they changed on disk): the scene is built again from
    /// what it holds now, on top of the new files.
    pub fn reloadFiles(d: *Doc) Error!void {
        try d.closeEdit();
        d.files_changed = true;
        try d.rebuild();
    }

    /// Whether `e` or an entity above it (`ChildOf`) has a `scene.EditorLock`: the Scene view does not
    /// pick, box select or move it.
    pub fn locked(d: *Doc, e: Entity) bool {
        const entry = d.reg.indexOf(scene.EditorLock).?;
        const w = d.world();
        var at: ?Entity = e;
        var depth: u32 = 0;
        while (at) |up| : (depth += 1) {
            if (depth > 4096) return false;
            if (w.hasId(up, d.reg.ids[entry])) return true;
            at = d.parentOf(up);
        }
        return false;
    }

    /// Gives each entity of `ids` a `scene.EditorLock`, or takes it away, as one undo step. The
    /// selection stays. `error.HasComponent` or `error.LacksComponent` when no entity of `ids` changes.
    pub fn setLocked(d: *Doc, o: struct { ids: []const u32, locked: bool }) Error!void {
        const entry = d.reg.indexOf(scene.EditorLock).?;
        var changed: std.ArrayList(u32) = .empty;
        defer changed.deinit(d.gpa);
        for (o.ids) |sid| {
            const e = d.entity(sid) orelse return error.NoSuchEntity;
            try d.refusePlaceholder(e);
            if (d.world().hasId(e, d.reg.ids[entry]) != o.locked) try changed.append(d.gpa, sid);
        }
        if (changed.items.len == 0) return if (o.locked) error.HasComponent else error.LacksComponent;
        const Ctx = struct { ids: []const u32, entry: usize, locked: bool };
        _ = try d.structural(if (o.locked) "Lock" else "Unlock", Ctx{ .ids = changed.items, .entry = entry, .locked = o.locked }, struct {
            fn run(c: Ctx, dd: *Doc) Error!?u32 {
                const en = &dd.reg.entries[c.entry];
                for (c.ids) |sid| if (c.locked) en.add(dd.world(), dd.entity(sid).?) else en.remove(dd.world(), dd.entity(sid).?);
                return null;
            }
        }.run);
    }

    /// Sets the `shape` of the `Collider2D` of entity `sid` (a handle drag; `merge` joins the edit in
    /// progress, so a drag is one undo step once `closeEdit` runs).
    pub fn setCollider2DShape(d: *Doc, o: struct { sid: u32, shape: physics2d.Shape, merge: bool = false }) Error!void {
        const e = d.entity(o.sid) orelse return error.NoSuchEntity;
        try d.refusePlaceholder(e);
        const entry = d.entryIndex("Collider2D") orelse return error.NoSuchComponent;
        if (d.isDerived(e, entry)) return error.IsDerived;
        const live = d.world().componentBytes(e, d.reg.ids[entry]) orelse return error.LacksComponent;
        const loc = fields.locate(&d.reg.entries[entry].fields, "shape") orelse return error.NoSuchField;
        if (loc.field.size != @sizeOf(physics2d.Shape)) return error.WrongValueSize;
        const before = try d.takeBefore(e, entry);
        defer d.freeBytes(before);
        @memcpy(live[loc.offset..][0..@sizeOf(physics2d.Shape)], std.mem.asBytes(&o.shape));
        try d.commit(.{ .sid = o.sid, .entry = entry, .before = before, .merge = o.merge, .label = "Resize collider" });
    }

    // ------------------------------------------------------------------ focus

    /// The outlines of an entity: the rectangle its `Sprite2D`, `Mesh2D`, `Skeleton2D` or `TileMap2D` draws,
    /// then its `Collider2D`, then what the game adds, else a point at its world position. A sprite that a `SpriteAnimator2D` plays
    /// has the rectangle of the frame the Scene view shows, and one with a `Parallax2D` sits where the
    /// game's view draws it. The answer is kept until the world changes or `forgetShapes`.
    pub fn shapesOf(d: *Doc, e: Entity) host_mod.ShapeList {
        if (d.shapes_revision != d.revision) {
            d.shapes.clearRetainingCapacity();
            d.shapes_revision = d.revision;
        }
        if (d.shapes.get(e.toBits())) |known| return known;
        var out: host_mod.ShapeList = .{};
        const w = d.world();
        const at = transform.computeWorld2D(w, e);
        var z: i32 = 0;
        if (at) |g| {
            var pos = g.pos;
            var drawn: ?m.Rect = null;
            if (w.get(sprite2d.Sprite2D, e)) |held| {
                const sp = if (d.mode == .edit) sprite_anim.previewShown(w, e, held.*) else held.*;
                if (d.run_assets) |assets| if (sp.visible and sp.texture.len > 0) {
                    const quad = sprite2d.quadOf(sp, assets.texture(sp.texture)).rect;
                    drawn = quad;
                    z = sp.z;
                    if (w.get(sprite2d.Parallax2D, e)) |px| if (gfx.Gfx.of(w)) |gx| {
                        pos = px.drawnAt(.{ .gx = gx, .t = g.local(), .quad = quad, .output = 0 });
                    };
                };
            } else if (w.get(mesh2d.Mesh2D, e)) |mesh| {
                if (mesh.visible and mesh.indices.len >= 3) {
                    drawn = localBounds(mesh.vertices);
                    z = mesh.z;
                }
            } else if (w.get(skel2d.Skeleton2D, e)) |sk| {
                if (sk.visible) if (skel2d.deform(d.gpa, w, e, 1) catch null) |posed| {
                    var skinned = posed;
                    defer skinned.deinit(d.gpa);
                    drawn = localBounds(skinned.vertices);
                    z = sk.z;
                };
            } else if (w.get(tilemap2d.TileMap2D, e)) |map| {
                if (map.visible and map.columns > 0 and map.rows > 0) if (tilemap2d.TileSets.of(w).get(map.tile_set)) |ts| {
                    drawn = .{ .size = ts.tileSize().mul(m.v2(@floatFromInt(map.columns), @floatFromInt(map.rows))) };
                    z = map.z;
                    out.cells = true;
                };
            }
            const xf = gfx.Xform.make(pos, g.rot, g.scale);
            if (drawn) |r| out.add(.{ .kind = .sprite, .z = z, .geom = .{ .quad = .{
                xf.apply(r.pos),
                xf.apply(.{ .x = r.end().x, .y = r.pos.y }),
                xf.apply(r.end()),
                xf.apply(.{ .x = r.pos.x, .y = r.end().y }),
            } } });
        }
        if (collider2d.Collider.of(.{ .reg = d.reg, .world = w, .e = e })) |held| out.add(held.outline(z));
        if (d.host.shapes) |f| f(d.host.ctx, e, &out);
        if (out.len == 0) if (at) |g| out.add(.{ .kind = .marker, .geom = .{ .point = g.pos } });
        d.shapes.put(d.gpa, e.toBits(), out) catch |err| d.opts.console.err("outlines: {s}", .{@errorName(err)});
        return out;
    }

    /// Drops the outlines `shapesOf` keeps. Call it after anything that moves what an entity draws without changing the document, such as a running game or an animation preview.
    pub fn forgetShapes(d: *Doc) void {
        d.shapes.clearRetainingCapacity();
    }

    fn localBounds(vertices: []const gfx.MeshVertex) ?m.Rect {
        if (vertices.len == 0) return null;
        var lo = vertices[0].pos;
        var hi = lo;
        for (vertices[1..]) |vx| {
            lo = .{ .x = @min(lo.x, vx.pos.x), .y = @min(lo.y, vx.pos.y) };
            hi = .{ .x = @max(hi.x, vx.pos.x), .y = @max(hi.y, vx.pos.y) };
        }
        return .{ .pos = lo, .size = hi.sub(lo) };
    }

    pub const Hit = struct {
        sid: u32,
        z: i32,
        rank: Rank,
        area: f32,

        pub const Rank = enum(u2) { point, drawn, area };

        fn of(sid: u32, s: host_mod.Shape) Hit {
            const rank: Rank = if (s.geom == .point) .point else if (s.kind == .sprite) .drawn else .area;
            return .{ .sid = sid, .z = s.z, .rank = rank, .area = s.area() };
        }

        fn before(_: void, a: Hit, b: Hit) bool {
            if (a.z != b.z) return a.z > b.z;
            if (a.rank != b.rank) return @backingInt(a.rank) < @backingInt(b.rank);
            if (a.rank == .area and a.area != b.area) return a.area < b.area;
            return a.sid > b.sid;
        }
    };

    /// The entities of `items` with an outline under world point `at`, the one a click selects first.
    /// `slack` is how far outside an outline still counts, in world units. A `TileMap2D` counts on
    /// its painted cells only, and a locked entity (`locked`) never does.
    pub fn pick(d: *Doc, o: struct { items: []const Item, at: m.Vec2, slack: f32, out: *std.ArrayList(Hit) }) Error!void {
        o.out.clearRetainingCapacity();
        for (o.items) |it| {
            if (d.locked(it.e)) continue;
            const shapes = d.shapesOf(it.e);
            var best: ?Hit = null;
            for (shapes.slice(), 0..) |s, i| {
                if (!s.hit(o.at, o.slack)) continue;
                if (i == 0 and shapes.cells and !d.paintedAt(it.e, o.at)) continue;
                const h = Hit.of(it.sid, s);
                if (best == null or Hit.before({}, h, best.?)) best = h;
            }
            if (best) |h| try o.out.append(d.gpa, h);
        }
        std.mem.sort(Hit, o.out.items, {}, Hit.before);
    }

    /// The entities of `items` with an outline that overlaps `rect`, in world units, or with a point
    /// inside it: what a box select takes. In the order of `items`. A `TileMap2D` is taken by its painted
    /// cells only, and a locked entity (`locked`) never is.
    pub fn pickRect(d: *Doc, o: struct { items: []const Item, rect: m.Rect, out: *std.ArrayList(u32) }) Error!void {
        o.out.clearRetainingCapacity();
        for (o.items) |it| {
            if (d.locked(it.e)) continue;
            const shapes = d.shapesOf(it.e);
            const held = for (shapes.slice(), 0..) |s, i| {
                const touches = if (s.geom == .point) o.rect.hasPoint(s.geom.point) else o.rect.intersects(s.bounds());
                if (touches and (i > 0 or !shapes.cells or d.paintedIn(it.e, o.rect))) break true;
            } else false;
            if (held) try o.out.append(d.gpa, it.sid);
        }
    }

    fn paintedAt(d: *Doc, e: Entity, at: m.Vec2) bool {
        const map = tilemap2d.Map.of(d.world(), e) orelse return false;
        const cell = map.cellAt(at) orelse return false;
        return map.get(cell.x, cell.y) != tilemap2d.empty;
    }

    fn paintedIn(d: *Doc, e: Entity, rect: m.Rect) bool {
        const map = tilemap2d.Map.of(d.world(), e) orelse return false;
        for (0..map.grid.rows) |y| {
            for (0..map.grid.columns) |x| {
                if (map.grid.cells[y * map.grid.columns + x] == tilemap2d.empty) continue;
                const fx: f32 = @floatFromInt(x);
                const fy: f32 = @floatFromInt(y);
                const cell: host_mod.Shape = .{ .kind = .sprite, .geom = .{ .quad = .{ map.toWorld(m.v2(fx, fy)), map.toWorld(m.v2(fx + 1, fy)), map.toWorld(m.v2(fx + 1, fy + 1)), map.toWorld(m.v2(fx, fy + 1)) } } };
                if (rect.intersects(cell.bounds())) return true;
            }
        }
        return false;
    }

    /// What the scene view frames for entity `sid`: the union of its outlines that have an extent
    /// (sprite, collider, area), else the point it sits at. Null when it has neither.
    pub const Focus = struct { center: m.Vec2, bounds: ?m.Rect };

    pub fn focusOf(d: *Doc, sid: u32) ?Focus {
        const e = d.entity(sid) orelse return null;
        const shp = d.shapesOf(e);
        var bounds: ?m.Rect = null;
        var point: ?m.Vec2 = null;
        for (shp.slice()) |s| {
            if (s.geom == .point) {
                if (point == null) point = s.geom.point;
                continue;
            }
            const b = s.bounds();
            if (bounds) |o| {
                const lo = m.Vec2{ .x = @min(o.pos.x, b.pos.x), .y = @min(o.pos.y, b.pos.y) };
                const hi = m.Vec2{ .x = @max(o.end().x, b.end().x), .y = @max(o.end().y, b.end().y) };
                bounds = .{ .pos = lo, .size = hi.sub(lo) };
            } else bounds = b;
        }
        if (bounds) |b| return .{ .center = b.center(), .bounds = b };
        if (point) |p| return .{ .center = p, .bounds = null };
        return null;
    }

    // ------------------------------------------------------------------ play, stop, save

    /// Plays the scene as it is now. Edits stop until `stop`, which brings the scene back.
    pub fn play(d: *Doc) Error!void {
        if (d.mode != .edit) return;
        try d.closeEdit();
        const snap = try d.sceneBytes();
        if (d.snapshot) |old| d.gpa.free(old);
        d.snapshot = snap;
        d.setEditing(.{ .on = false });
        d.reloadTimed(.{ .bytes = snap, .starts_play = true });
        d.mode = .playing;
        if (d.host.play) |f| f(d.host.ctx);
    }

    /// In edit mode, plays the sprite animators for `dt` more seconds on the sprites that the frame
    /// being recorded draws. Pair it with `previewAnimatorsEnd` after the frame is recorded; the scene
    /// and the saved file never hold a preview frame. Does nothing while the game runs.
    pub fn previewAnimators(d: *Doc, dt: f64) void {
        if (d.mode != .edit) return;
        sprite_anim.previewBegin(d.world(), dt);
    }

    pub fn previewAnimatorsEnd(d: *Doc) void {
        sprite_anim.previewEnd(d.world());
    }

    pub fn setPaused(d: *Doc, o: struct { paused: bool }) void {
        if (d.mode == .edit) return;
        d.mode = if (o.paused) .paused else .playing;
    }

    /// Leaves play: everything that happened in the game is gone, the scene is back as it was at Play.
    pub fn stop(d: *Doc) void {
        if (d.mode == .edit) return;
        d.setEditing(.{ .on = true });
        if (d.snapshot) |snap| {
            d.reloadTimed(.{ .bytes = snap });
            d.gpa.free(snap);
            d.snapshot = null;
        }
        d.mode = .edit;
        if (d.graphHost()) |h| h.resetMaterialLive();
    }

    /// Saves the active tab and the data files with unsaved edits. A scene tab writes its scene file
    /// (`source_dir/<path>`); a prefab tab folds its instance into the prefab file. Only in edit mode.
    pub fn save(d: *Doc) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.closeEdit();
        try d.saveAllData();
        if (d.isPrefabTab()) {
            const root = d.entity(prefab_root_id) orelse return error.NoSuchEntity;
            // The nodes of the file changed, or the file was served from memory after an undo: the new
            // file is read again into a fresh instance, and the edit just before the save remembers
            // the file text from before and after, so undo can go back past the save.
            const record = d.tabTreeEdited() or d.mem_file;
            const path = d.activePath();
            var before_file: []u8 = &.{};
            var before_text: []u8 = &.{};
            if (record) {
                const raw = d.refs().prefabs.source.read(d.gpa, path) orelse return error.SaveFailed;
                defer d.gpa.free(raw);
                before_file = try d.gpa.dupe(u8, raw);
                errdefer d.gpa.free(before_file);
                before_text = try d.sceneBytes();
            }
            errdefer if (record) {
                d.gpa.free(before_file);
                d.gpa.free(before_text);
            };
            const after_file = try d.writePrefabFile(.{ .root = root, .tab = true });
            d.dirty = false;
            if (record) {
                errdefer d.gpa.free(after_file);
                if (d.mem_file) {
                    d.unoverlay(path);
                    d.mem_file = false;
                }
                const after_text = try prefabTabText(d.gpa, path);
                errdefer d.gpa.free(after_text);
                d.reloadTimed(.{ .bytes = after_text });
                d.select(prefab_root_id);
                d.applyContext();
                // No step of its own: the edit before the save remembers that it crossed it.
                if (d.undo_stack.items.len > 0) {
                    const top = &d.undo_stack.items[d.undo_stack.items.len - 1];
                    if (top.cross) |*x| {
                        d.gpa.free(x.after_file);
                        d.gpa.free(x.after_text);
                        x.after_file = after_file;
                        x.after_text = after_text;
                        d.gpa.free(before_file);
                        d.gpa.free(before_text);
                    } else {
                        top.cross = .{ .path = path, .before_file = before_file, .after_file = after_file, .before_text = before_text, .after_text = after_text };
                    }
                } else {
                    d.gpa.free(before_file);
                    d.gpa.free(before_text);
                    d.gpa.free(after_file);
                    d.gpa.free(after_text);
                }
                return;
            }
            d.gpa.free(after_file);
            // The instance now equals the file: build it again, which reads the files again.
            try d.rebuild();
            return;
        }
        const bytes = try d.sceneBytes();
        defer d.gpa.free(bytes);
        var buf: [1024]u8 = undefined;
        const path = try d.sourcePath(&buf, d.activePath());
        try d.writeFile(.{ .path = path, .bytes = bytes });
        d.dirty = false;
        d.opts.console.info("saved {s} ({d} bytes)", .{ path, bytes.len });
    }

    // ------------------------------------------------------------------ new scene, save as

    pub const empty_scene = ".{\n    .version = 1,\n    .entities = .{\n    },\n}\n";

    /// A new empty scene in a tab of its own, named `scenes/new_scene.scene` (or `..._2`, ...) until
    /// it is saved under another name. It is not a file yet: `save` or `saveAs` write it. Returns the
    /// tab's index.
    pub fn newScene(d: *Doc) Error!usize {
        if (d.mode != .edit) return error.NotInEditMode;
        try d.ensureTabs();
        var n: u32 = 1;
        var buf: [96]u8 = undefined;
        const path = while (true) : (n += 1) {
            const cand = if (n == 1) std.mem.print(&buf, "scenes/new_scene.scene", .{}) catch @panic("print buffer too small") else std.mem.print(&buf, "scenes/new_scene_{d}.scene", .{n}) catch @panic("print buffer too small");
            var taken = false;
            for (d.tabs.items) |t| taken = taken or std.mem.eql(u8, t.path, cand);
            if (!taken and !d.fileExists(cand)) break cand;
        };
        const owned = try d.pool.allocator().dupe(u8, path);
        const text = try d.gpa.dupe(u8, empty_scene);
        errdefer d.gpa.free(text);
        try d.tabs.append(d.gpa, .{ .path = owned, .kind = .scene, .text = text, .dirty = true });
        const idx = d.tabs.items.len - 1;
        try d.switchTab(idx);
        return idx;
    }

    fn fileExists(d: *Doc, path: []const u8) bool {
        if (d.refs().prefabs.source.read(d.gpa, path)) |b| {
            d.gpa.free(b);
            return true;
        }
        return false;
    }

    fn checkScenePath(path: []const u8) Error!void {
        if (!std.mem.endsWith(u8, path, data_files.scene) or path.len <= data_files.scene.len) return error.BadPath;
        if (path[0] == '/' or std.mem.find(u8, path, "..") != null or std.mem.findScalar(u8, path, '\\') != null) return error.BadPath;
    }

    fn writeSceneFile(d: *Doc, path: []const u8, bytes: []const u8) Error!void {
        var buf: [1024]u8 = undefined;
        const full = try d.sourcePath(&buf, path);
        try d.writeFile(.{ .path = full, .bytes = bytes });
        d.opts.console.info("saved {s} ({d} bytes)", .{ full, bytes.len });
    }

    /// Serves `bytes` as the file `path` to the game's prefab cache from now on (the file was just
    /// written; the game's own source may not be the folder it went to).
    fn overlay(d: *Doc, path: []const u8, bytes: []const u8) Error!void {
        const owned_path = try d.pool.allocator().dupe(u8, path);
        const owned = try scene.dupeZ(d.pool.allocator(), bytes);
        var replaced = false;
        for (d.written.items) |*f| {
            if (std.mem.eql(u8, f.path, path)) {
                f.bytes = owned;
                replaced = true;
            }
        }
        if (!replaced) try d.written.append(d.gpa, .{ .path = owned_path, .bytes = owned });
        d.syncEditorFiles();
        d.files_changed = true;
        const served = if (d.refs().prefabs.source.read(d.gpa, path)) |back| served: {
            defer d.gpa.free(back);
            break :served std.mem.eql(u8, back, bytes);
        } else false;
        if (!served) d.opts.console.err("the game does not read {s} as the editor serves it: its Prefabs must read the editorFiles slot first", .{path});
    }

    fn syncEditorFiles(d: *Doc) void {
        d.written_source = .{ .files = d.written.items };
        d.host.files(d.host.ctx).* = if (d.written.items.len > 0) d.written_source.source() else scene.Source.none;
    }

    /// Writes the active scene tab under `path` (relative to the source directory, ending in `.scene`)
    /// and keeps editing it under that name. The scene is written as it is now; the old file stays.
    /// `error.NotSavable`, with nothing written, when the scene holds an instance that `checkNoCycle`
    /// refuses for a file at `path`.
    pub fn saveAs(d: *Doc, typed: []const u8) Error!void {
        if (d.mode != .edit) return error.NotInEditMode;
        const path = try d.sourceName(typed);
        try checkScenePath(path);
        if (d.isPrefabTab()) return error.NotAScene;
        try d.closeEdit();
        var links = d.world().query(.{ scene.PrefabLink, scene.SceneId }).chunks();
        while (links.next()) |ch| {
            for (ch.slice(scene.PrefabLink), ch.slice(scene.SceneId)) |link, id| {
                if (id.scope == d.refs().loaded.scope) try d.checkNoCycle(.{ .path = link.path, .holder = path });
            }
        }
        const bytes = try d.sceneBytes();
        defer d.gpa.free(bytes);
        try d.writeSceneFile(path, bytes);
        try d.overlay(path, bytes);
        const owned = try d.pool.allocator().dupe(u8, path);
        if (!std.mem.eql(u8, owned, d.activePath())) {
            const closed = if (d.closedRowsOf(d.activePath())) |rows| rows.sids.items else &.{};
            try d.setClosedRows(.{ .path = owned, .sids = closed });
        }
        if (d.tabs.items.len == 0) {
            d.opts.scene_path = owned;
        } else {
            d.tabs.items[d.active_tab].path = owned;
            if (d.active_tab == 0) d.opts.scene_path = owned;
        }
        d.dirty = false;
    }

    const SelectionCtx = struct { ids: []const u32, path: []const u8 };

    /// The entities that go into a selection saved as a scene: the entity, its `ChildOf` descendants
    /// and the prefab trees of all of them.
    fn selectionSet(d: *Doc, root: Entity, out: *std.ArrayList(Entity)) Error!void {
        var desc: std.ArrayList(Entity) = .empty;
        defer desc.deinit(d.gpa);
        try d.descendantsOf(root, &desc);
        for (desc.items) |x| try d.treeOf(x, out);
    }

    fn inSet(set: []const Entity, e: Entity) bool {
        for (set) |x| if (x.eql(e)) return true;
        return false;
    }

    const RefCheck = struct {
        set: []const Entity,
        inside: bool,
        bad: bool = false,
        root: Entity,
        parent_of_root: Entity,

        pub fn visit(c: *RefCheck, f: *const scene.Field, bytes: []u8) void {
            if (f.kind != .entity) return;
            const ent: *const Entity = @ptrCast(@alignCast(bytes.ptr));
            if (ent.isNull()) return;
            if (c.inside) {
                // From inside: only the root's own parent may point out.
                if (!inSet(c.set, ent.*) and !ent.eql(c.parent_of_root)) c.bad = true;
            } else {
                // From outside: only the root may be pointed at.
                if (inSet(c.set, ent.*) and !ent.eql(c.root)) c.bad = true;
            }
        }
    };

    /// Writes the entities `ids` with their children and prefab trees as a scene file at `path`
    /// (relative to the source directory, ending in `.scene`) and replaces them with an instance of
    /// that file. Only the entities `topLevel` gives count: the others go with their parent.
    ///
    /// One such entity becomes the file's root: the instance keeps its scene id, name, parent and
    /// place, the root's own transform starts at the origin and the instance carries the entity's.
    /// Several go under a new root, an entity with `Options.new_entity_components` named after the
    /// file. It sits at the origin of the first one's parent, and each entity keeps its place in the
    /// world, so all of them need the root's kind of transform (`error.NoTransform`).
    ///
    /// References from the saved entities to the rest of the scene, and from the rest to anything but
    /// the root, are refused (`error.ReferencesOutside`). One undo step. Returns the scene id of the
    /// instance. `ids` may be `selection.items`.
    pub fn saveSelectionAsScene(d: *Doc, o: struct { ids: []const u32, path: []const u8 }) Error!u32 {
        if (d.mode != .edit) return error.NotInEditMode;
        const path = try d.sourceName(o.path);
        try checkScenePath(path);
        var tops: std.ArrayList(u32) = .empty;
        defer tops.deinit(d.gpa);
        try d.topLevel(o.ids, &tops);
        if (tops.items.len == 0) return error.NoSuchEntity;
        for (tops.items) |sid| {
            if (d.world().has(scene.PrefabChild, d.entity(sid).?)) return error.IsTreeChild;
            if (d.isPrefabTab() and sid == prefab_root_id) return error.PrefabRoot;
        }
        const r = (try d.structural("Save selection as scene", SelectionCtx{ .ids = tops.items, .path = path }, struct {
            fn run(c: SelectionCtx, dd: *Doc) Error!?u32 {
                const w = dd.world();
                if (c.ids.len == 1) {
                    try dd.selectionToScene(dd.entity(c.ids[0]).?, c.path);
                    try dd.selectTouched(c.ids);
                    return c.ids[0];
                }
                const loaded = dd.refs().loaded;
                const sid = loaded.next_id;
                loaded.next_id += 1;
                const group = w.spawn(.{scene.SceneId{ .id = sid, .scope = loaded.scope }});
                for (dd.opts.new_entity_components) |cn| {
                    if (dd.entryIndex(cn)) |i| dd.reg.entries[i].add(w, group);
                }
                const base = std.Io.Dir.path.basename(c.path);
                w.add(group, scene.Name{ .str = try dd.pool.allocator().dupe(u8, base[0 .. base.len - ".scene".len]) });
                if (dd.parentOf(dd.entity(c.ids[0]).?)) |under| try dd.setParentOf(group, under, .local);
                for (c.ids) |id| try dd.setParentOf(dd.entity(id).?, group, .world);
                try dd.selectionToScene(group, c.path);
                dd.select(sid);
                return sid;
            }
        }.run)).?;
        return r;
    }

    fn selectionToScene(d: *Doc, root: Entity, path: []const u8) Error!void {
        const w = d.world();
        const rf = d.refs();
        const sid = d.sidOf(root) orelse return error.NoSuchEntity;
        var set: std.ArrayList(Entity) = .empty;
        defer set.deinit(d.gpa);
        try d.selectionSet(root, &set);
        // What stays outside and what the root hangs from.
        const old_parent: Entity = d.parentOf(root) orelse Entity.null_entity;
        const old_local: ?transform.Transform2D = if (w.get(transform.Transform2D, root)) |t| t.* else null;
        const old_local3: ?transform.Transform3D = if (w.get(transform.Transform3D, root)) |t| t.* else null;

        // The file must stand on its own.
        var chk: RefCheck = .{ .set = set.items, .inside = true, .root = root, .parent_of_root = old_parent };
        for (set.items) |x| {
            for (d.reg.entries, 0..) |*en, i| {
                const b = w.componentBytes(x, d.reg.ids[i]) orelse continue;
                if (d.isDerived(x, i)) continue;
                fields.walk(&en.fields, b, &chk);
            }
            if (w.has(scene.PrefabChild, x)) {
                const pc = w.get(scene.PrefabChild, x).?;
                if (!inSet(set.items, pc.root)) return error.IsTreeChild;
            }
        }
        chk.inside = false;
        var q = w.query(.{scene.SceneId}).chunks();
        while (q.next()) |ch| {
            for (ch.entities()) |x| {
                if (inSet(set.items, x)) continue;
                for (d.reg.entries, 0..) |*en, i| {
                    const b = w.componentBytes(x, d.reg.ids[i]) orelse continue;
                    fields.walk(&en.fields, b, &chk);
                }
            }
        }
        if (chk.bad) {
            d.opts.console.err("saving #{d} as a scene: an entity points across the selection's edge", .{sid});
            return error.ReferencesOutside;
        }

        // The file: the scene as text, loaded into a scratch world, cut down to the selection.
        const full = try d.sceneBytes();
        defer d.gpa.free(full);
        const full_z = try scene.dupeZ(d.gpa, full);
        defer d.gpa.free(full_z);
        var scratch = ecs.World.init(.{ .gpa = d.gpa, .threads = 0, .link = null }) catch return error.SceneError;
        defer scratch.deinit();
        var diag: scene.Diag = .{};
        var loaded = scene.loadBytes(&scratch, rf.prefabs, "selection", full_z, .{ .diag = &diag }) catch {
            d.opts.console.lines(.err, diag.message());
            return error.SceneError;
        };
        defer loaded.deinit();
        var keep_ids: std.ArrayList(u32) = .empty;
        defer keep_ids.deinit(d.gpa);
        for (set.items) |x| try keep_ids.append(d.gpa, d.sidOf(x).?);
        std.mem.sort(u32, keep_ids.items, {}, std.sort.asc(u32));
        for (loaded.entities) |x| {
            const xs = scratch.get(scene.SceneId, x).?.id;
            var kept = false;
            for (keep_ids.items) |k| kept = kept or k == xs;
            if (!kept) scratch.destroy(x);
        }
        // Renumber: the root is 1, the rest follow in their old order.
        var next: u32 = 2;
        for (keep_ids.items) |k| {
            const x = loaded.find(k).?;
            scratch.get(scene.SceneId, x).?.id = if (k == sid) 1 else blk: {
                defer next += 1;
                break :blk next;
            };
        }
        const sroot = loaded.find(sid).?;
        if (d.reg.indexOf(transform.ChildOf)) |ci| if (scratch.hasId(sroot, d.reg.ids[ci])) d.reg.entries[ci].remove(&scratch, sroot);
        inline for (.{ transform.Transform2D, transform.Transform3D }) |T| {
            if (d.reg.indexOf(T)) |ti| {
                if (scratch.componentBytes(sroot, d.reg.ids[ti])) |tb| d.reg.entries[ti].initDefault(tb);
            }
        }
        var out: std.Io.Writer.Allocating = .init(d.gpa);
        defer out.deinit();
        scene.save(&scratch, rf.prefabs, &out.writer, .{ .diag = &diag }) catch {
            d.opts.console.lines(.err, diag.message());
            return error.SceneError;
        };
        try d.writeSceneFile(path, out.written());
        try d.overlay(path, out.written());
        rf.prefabs.refresh() catch return error.OutOfMemory;

        // The selection becomes an instance of the file, with the same id, parent and place.
        for (set.items) |x| if (w.isAlive(x)) w.destroy(x);
        var inst_diag: scene.Diag = .{};
        const inst = scene.instantiate(w, rf.prefabs, path, .{ .id = sid, .next_id = &rf.loaded.next_id, .scope = rf.loaded.scope, .diag = &inst_diag }) catch {
            d.opts.console.lines(.err, inst_diag.message());
            return error.SceneError;
        };
        // What pointed at the old root (the button that names the lamp) points at the instance.
        const pair_arr = [_]Pair{.{ .old = root, .new = inst }};
        const pairs: []const Pair = &pair_arr;
        var oq = w.query(.{scene.SceneId}).chunks();
        while (oq.next()) |ch| {
            for (ch.entities()) |x| {
                if (x.eql(inst)) continue;
                for (d.reg.entries, 0..) |*en, i| {
                    const b = w.componentBytes(x, d.reg.ids[i]) orelse continue;
                    fields.mapEntities(&en.fields, b, pairs, pairNew);
                }
            }
        }
        if (!old_parent.isNull()) w.add(inst, transform.ChildOf{ .parent = old_parent });
        if (old_local) |t| {
            if (w.get(transform.Transform2D, inst)) |nt| nt.* = t;
        }
        if (old_local3) |t| {
            if (w.get(transform.Transform3D, inst)) |nt| nt.* = t;
        }
    }

    // ------------------------------------------------------------------ listing

    pub const Item = struct { sid: u32, e: Entity };

    /// Every entity of the edited scene (`SceneRefs.loaded`), ascending by id. The nodes of an instance
    /// whose prefab did not load are left out: only its placeholder stands for it.
    pub fn list(d: *Doc, out: *std.ArrayList(Item)) Error!void {
        out.clearRetainingCapacity();
        const scope = d.refs().loaded.scope;
        var q = d.world().query(.{scene.SceneId}).chunks();
        while (q.next()) |ch| {
            for (ch.entities(), ch.slice(scene.SceneId)) |e, sid| {
                if (sid.scope != scope) continue;
                if (d.world().get(scene.PrefabChild, e)) |pc| if (d.placeholderOf(pc.root) != null) continue;
                try out.append(d.gpa, .{ .sid = sid.id, .e = e });
            }
        }
        std.mem.sort(Item, out.items, {}, struct {
            fn lt(_: void, a: Item, b: Item) bool {
                return a.sid < b.sid;
            }
        }.lt);
    }

    /// The label of an entity in lists: its name, else its prefab file's name, else "Entity".
    pub fn labelOf(d: *Doc, buf: []u8, e: Entity) []const u8 {
        const w = d.world();
        const sid = d.sidOf(e) orelse 0;
        if (w.get(scene.Name, e)) |n| return std.mem.print(buf, "{s}  #{d}", .{ n.str, sid }) catch n.str;
        const from: ?[]const u8 = if (w.get(scene.PrefabLink, e)) |l| l.path else if (d.placeholderOf(e)) |held| held.path else null;
        if (from) |path| {
            const base = std.Io.Dir.path.basename(path);
            const stem = if (std.mem.findScalarLast(u8, base, '.')) |dot| base[0..dot] else base;
            return std.mem.print(buf, "{s}  #{d}", .{ stem, sid }) catch stem;
        }
        return std.mem.print(buf, "Entity  #{d}", .{sid}) catch "Entity";
    }

    /// The `ChildOf.parent` of `e`, when the game registered `ChildOf` and `e` has it.
    pub fn parentOf(d: *Doc, e: Entity) ?Entity {
        const entry = d.reg.indexOf(transform.ChildOf) orelse return null;
        const loc = fields.locate(&d.reg.entries[entry].fields, "parent") orelse return null;
        const b = d.world().componentBytes(e, d.reg.ids[entry]) orelse return null;
        const p: *const Entity = @ptrCast(@alignCast(b[loc.offset..].ptr));
        if (p.isNull() or !d.world().isAlive(p.*)) return null;
        return p.*;
    }
};
