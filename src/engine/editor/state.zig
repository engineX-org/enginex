//! The editor's state: the document, the scene view's camera and the small bits of UI state the
//! panels share. One instance lives for the run (`editor.run`).
const std = @import("std");
const m = @import("../math.zig");
const ecs = @import("../ecs/ecs.zig");
const doc_mod = @import("doc.zig");
const host_mod = @import("host.zig");
const console = @import("console.zig");
const ig = @import("ig.zig");
const focus = @import("focus.zig");
const cam3 = @import("cam3.zig");
const gizmo = @import("gizmo.zig");
const m3 = @import("../math3d.zig");
const transform = @import("../transform.zig");

const Allocator = std.mem.Allocator;
const Vec2 = m.Vec2;

pub const Options = struct {
    host: host_mod.Host,
    /// The scene file, relative to the game's source ("scenes/chapter1.scene").
    scene_path: []const u8,
    /// Where the scene and prefab files are on disk, relative to the working directory.
    source_dir: []const u8 = "src/game",
    /// Components (by name) a new empty entity starts with.
    new_entity_components: []const []const u8 = &.{"Transform2D"},
    /// World units between grid lines of the scene view, and the step of snapping.
    grid: f32 = 16,
    /// The render graph layer the game's world is drawn into: the context preview joins it.
    world_layer: []const u8 = "world",
    /// Where an asset path of a field is looked for, to mark a missing file: `assetExists(path)`.
    asset_exists: ?*const fn (path: []const u8) bool = null,
    /// A scripted session for screenshots (`--editor-shots=<dir>`): the window opens, the editor
    /// saves `editor_default.png`, selects `select` and saves `editor_selected.png`, moves it and
    /// saves `editor_moved.png`, selects `floor` for `editor_floor.png`, opens `prefab` in a tab for
    /// `editor_prefab_tab.png`, then `capsule` for `editor_capsule.png` (its Collider2D in the Inspector),
    /// the right-click menu of `capsule` with Open scene open for `editor_menu.png`, and `sub_scene` in a
    /// tab without and with its context for `editor_subscene_alone.png` and `editor_subscene_context.png`, the Game
    /// view with the context on and off for `editor_game_context_on.png` and `editor_game_context_off.png`,
    /// then quits.
    script: ?Script = null,
    /// The same for a 3D scene (`--editor-shots=<dir>` of a 3D game).
    script3: ?Script3 = null,
};

/// A scripted session on a 3D scene: shots of the Scene view without overlays, with a selection and
/// each gizmo, with the overlays, and of the Game view with the overlays on and off, then quits.
pub const Script3 = struct {
    dir: []const u8,
    /// A scene id with a model: selected for the gizmo shots.
    select: u32,
    /// A scene id of a light: selected for the overlay shot.
    light: u32 = 0,
    /// Instead of the session above: a file opened in a tab for shots of its context in the Scene
    /// view (off, on) and of the Game view (on, off).
    context_file: ?[]const u8 = null,
};

pub const Script = struct {
    dir: []const u8,
    select: ?u32 = null,
    /// A scene id with terrain, selected for `editor_floor.png` (the Inspector shows its style).
    floor: u32 = 1,
    /// The prefab file opened in a tab for `editor_prefab_tab.png`.
    prefab: []const u8 = "prefabs/lantern.scene",
    /// A scene id whose Collider2D is shown, and whose Hierarchy row gets the right-click menu.
    capsule: u32 = 5,
    /// A scene file below the main scene's, opened in a tab (it has a context scene).
    sub_scene: []const u8 = "scenes/mine.scene",
    /// A scene id of `sub_scene` the view is centred on (zoom 20%); 0 leaves the camera as it is.
    sub_focus: u32 = 0,
};

pub const Hit = struct { sid: u32, z: i32, area: f32 };

pub const Camera = focus.Camera;

pub const CamDrag = enum { none, fly, orbit, pan };

/// A 3D pick: the entity and the distance along the ray.
pub const Hit3 = struct { sid: u32, t: f32, surface: bool = false };

/// The transform gizmo while a handle is held. `mat` is the matrix ImGuizmo edits; it stays here
/// between frames so that the drag does not feed on the rounding of what was written to the world.
pub const GizmoDrag = struct {
    active: bool = false,
    sid: u32 = 0,
    op: gizmo.Op = .translate,
    mat: m3.Mat4 = m3.Mat4.identity,
    start_world: transform.GlobalTransform3D = .{},
    start_local: transform.Transform3D = .{},
    parent: transform.GlobalTransform3D = .{},
};

/// The matrices of the 3D Scene view as the last frame drew it.
pub const View3Frame = struct {
    view: m3.Mat4 = m3.Mat4.identity,
    proj: m3.Mat4 = m3.Mat4.identity,
};

/// Where the scene view is in the window, in ImGui's logical points.
pub const Panel = struct {
    pos: ig.ImVec2 = .{ .x = 0, .y = 0 },
    size: ig.ImVec2 = .{ .x = 1, .y = 1 },
    hovered: bool = false,
    visible: bool = false,

    pub fn toWorld(p: Panel, cam: Camera, sx: f32, sy: f32) Vec2 {
        return .{
            .x = cam.center.x + (sx - p.pos.x - p.size.x * 0.5) / cam.zoom,
            .y = cam.center.y + (sy - p.pos.y - p.size.y * 0.5) / cam.zoom,
        };
    }

    pub fn toScreen(p: Panel, cam: Camera, w: Vec2) ig.ImVec2 {
        return .{
            .x = p.pos.x + p.size.x * 0.5 + (w.x - cam.center.x) * cam.zoom,
            .y = p.pos.y + p.size.y * 0.5 + (w.y - cam.center.y) * cam.zoom,
        };
    }
};

pub const Drag = struct {
    sid: u32,
    grab: Vec2,
    start_mouse: ig.ImVec2,
    started: bool = false,
};

pub const Editor = struct {
    gpa: Allocator,
    doc: doc_mod.Doc,
    opts: Options,

    cam: Camera = .{},
    /// A pan or zoom to an entity in progress (`focus.zig`).
    cam_move: focus.Move = .{},
    cam_placed: bool = false,
    /// Tab changes the tab bar asked for; they run at the start of the next frame.
    tab_switch: ?usize = null,
    tab_close: ?usize = null,
    /// A file to open and a new scene to start, asked for from inside a panel (`tabs.request`).
    tab_open: [256]u8 = undefined,
    tab_open_len: usize = 0,
    tab_new: bool = false,
    /// The active tab changed from outside the bar: the bar selects it once.
    tab_sync: bool = false,
    /// A component the Inspector scrolls to once (the scripted session uses it).
    inspector_scroll_to: [32:0]u8 = @splat(0),
    /// The camera each tab had when it was left.
    tab_cams: std.ArrayList(?Camera) = .empty,
    scene: Panel = .{},
    game: Panel = .{},

    /// The Scene view shows a 3D scene (`scene3.is3d`); set each frame.
    is3d: bool = false,
    /// The 3D editor camera: editor state, never saved into a scene.
    cam3: cam3.Cam = .{},
    cam3_move: cam3.Move = .{},
    cam3_placed: bool = false,
    tab_cams3: std.ArrayList(?cam3.Cam) = .empty,
    /// A focus asked for while models were still loading; it runs once they are.
    focus3: ?struct { sid: u32, fit: bool } = null,
    gizmo_op: gizmo.Op = .translate,
    /// Gizmo axes follow the world (true) or the entity (false).
    gizmo_world: bool = true,
    gz: GizmoDrag = .{},
    view3: View3Frame = .{},
    hits3: std.ArrayList(Hit3) = .empty,
    /// The mouse drag that moves the 3D camera, from the press to the release.
    cam_drag: CamDrag = .none,
    /// The right mouse button is held in the Scene view: the camera flies.
    flying: bool = false,

    grid: f32,
    show_grid: bool = true,
    show_outlines: bool = true,
    snap_always: bool = false,

    drag: ?Drag = null,
    /// The scene view's last click, for cycling through what lies under one spot.
    last_click: ig.ImVec2 = .{ .x = -100, .y = -100 },
    cycle: usize = 0,
    hovered_sid: ?u32 = null,

    items: std.ArrayList(doc_mod.Doc.Item) = .empty,
    scroll_hierarchy_to: ?u32 = null,
    renaming: ?u32 = null,
    rename_buf: [128:0]u8 = @splat(0),
    filter_buf: [64:0]u8 = @splat(0),
    /// The file name dialog (Save as, Save selection as scene): which one is open, the name typed,
    /// and the entity a selection is saved from.
    path_dialog: PathDialog = .none,
    path_open_request: bool = false,
    path_buf: [160:0]u8 = @splat(0),
    path_sid: u32 = 0,
    entity_filter: [64:0]u8 = @splat(0),

    assets: std.ArrayList([]u8) = .empty,
    selected_asset: ?usize = null,
    /// Files the Assets panel lists besides scenes: styles.
    style_files: std.ArrayList([]u8) = .empty,
    /// Texture files below the asset root, for the picker (scanned on first use).
    textures: std.ArrayList([]u8) = .empty,
    textures_scanned: bool = false,
    texture_filter: [64:0]u8 = @splat(0),
    texture_folder: [64:0]u8 = @splat(0),
    /// The style file the Style panel shows (opened from the Assets panel), or none.
    open_style: [160:0]u8 = @splat(0),

    last_load_id: usize = 0,
    ini_path: [512:0]u8 = @splat(0),
    reset_layout: bool = false,
    quit_asked: bool = false,
    log_level_mask: u8 = 7,
    log_serial: u64 = 0,
    status: [160:0]u8 = @splat(0),
    frame_no: u32 = 0,
    script_pos: ?Vec2 = null,
    /// The scripted session opens the row menu of this entity, with Open scene open, then closes it.
    script_menu: ?u32 = null,
    script_submenu: bool = false,
    script_close_menu: bool = false,

    pub const PathDialog = enum { none, save_as, save_selection };

    /// Opens the file name dialog with a suggestion: the active scene's path, or `prefabs/<name>.scene`.
    pub fn askPath(ed: *Editor, which: PathDialog, sid: u32) void {
        ed.path_dialog = which;
        ed.path_open_request = true;
        ed.path_sid = sid;
        var tmp: [160]u8 = undefined;
        const suggestion: []const u8 = switch (which) {
            .save_as => ed.doc.activePath(),
            .save_selection => blk: {
                var nb: [96]u8 = undefined;
                const label: []const u8 = if (ed.doc.entity(sid)) |en| (if (ed.doc.world().get(@import("../scene/scene.zig").Name, en)) |nn| nn.str else "selection") else "selection";
                var n: usize = 0;
                for (label) |ch| {
                    if (n == nb.len) break;
                    nb[n] = if (std.ascii.isAlphanumeric(ch)) std.ascii.toLower(ch) else '_';
                    n += 1;
                }
                break :blk std.fmt.bufPrint(&tmp, "prefabs/{s}.scene", .{nb[0..n]}) catch "prefabs/selection.scene";
            },
            .none => "",
        };
        const l = @min(suggestion.len, ed.path_buf.len - 1);
        @memcpy(ed.path_buf[0..l], suggestion[0..l]);
        ed.path_buf[l] = 0;
    }

    pub fn setStatus(ed: *Editor, comptime fmt: []const u8, args: anytype) void {
        _ = std.fmt.bufPrintSentinel(&ed.status, fmt, args, 0) catch {};
    }

    /// Runs a command of the document and reports its failure in the console.
    pub fn report(ed: *Editor, what: []const u8, r: doc_mod.Error!void) void {
        r catch |err| {
            switch (err) {
                error.NotInEditMode => console.warn("{s}: stop the game first", .{what}),
                else => console.err("{s}: {s}", .{ what, @errorName(err) }),
            }
        };
        _ = ed;
    }

    pub fn world(ed: *Editor) *ecs.World {
        return ed.doc.world();
    }
};
