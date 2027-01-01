const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const focus = @import("focus.zig");
const gizmo = @import("gizmo.zig");
const host_mod = @import("host.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const session_mod = @import("session.zig");
const std = @import("std");
const transform = @import("../transform.zig");

const Vec2 = m.Vec2;

/// A collider type of the game and the tags of the enum it takes its layers from.
pub const ColliderLayers = struct {
    /// The name of the component in a scene file: `Collider2D` or `Collider3D`.
    collider: []const u8,
    layers: []const []const u8,
};

pub const Options = struct {
    /// The host the editor edits through. Null until `Editor.bind` sets it for a game that is its own host.
    host: ?host_mod.Host = null,
    /// The scene file, relative to the game's source ("scenes/chapter1.scene").
    scene_path: []const u8,
    /// The folder the scene and prefab files are in: the project folder the build recorded.
    source_dir: []const u8 = fileio.project_dir,
    /// The game's root source file. New component... writes its file next to this one and adds the
    /// component to the `components` in it. Empty turns the command off.
    game_root: []const u8 = fileio.game_root,
    /// The arguments of this process without the program name. The rebuilt editor starts with them after
    /// Rebuild and restart.
    restart_args: []const [:0]const u8 = &.{},
    /// Components (by name) a new empty entity starts with.
    new_entity_components: []const []const u8 = &.{"Transform2D"},
    /// The step of snapping, in world units: the space between the grid lines of the 2D Scene view, and the
    /// step the 3D gizmo moves by and stamp cells are rounded to. Null: 16 in a 2D scene, 0.5 in a 3D one.
    grid: ?f32 = null,
    /// The render graph layer the game's world is drawn into: the context preview joins it.
    world_layer: []const u8 = "world",
    /// The actions of the game, for the Project Settings panel: the tags of its `input.ActionMap` enums.
    actions: []const []const u8 = &.{},
    /// One entry for each collider type in the game's components. The Project Settings grid shows the
    /// layers they all have, and the rows given to `Host.collisions` leave out the layers any of them lacks.
    collider_layers: []const ColliderLayers = &.{},
    /// The name of the entity the session opens with selected (`--select=<name>`). Empty selects none.
    select: []const u8 = "",
    /// A scripted session (`--editor-shots=<dir>` in the examples): the editor calls the hook once per frame
    /// with a `Session` (see `session.zig`), so a game takes the pictures of its own scenes.
    script: Script = .none,
    /// The same for a 3D scene (`--editor-shots=<dir>` of a 3D game).
    script3: ?Script3 = null,

    /// Panics when no host is bound yet.
    pub fn boundHost(o: Options) host_mod.Host {
        return o.host orelse @panic("editor: the game is its own host, but no host was bound before the editor needed it");
    }
};

pub const Script = union(enum) {
    none,
    hook: session_mod.Hook,
    /// The session is scripted and the hook is the game's `editorScript`, taken once the game exists.
    from_game,

    pub fn active(s: Script) ?session_mod.Hook {
        return switch (s) {
            .hook => |h| h,
            .none, .from_game => null,
        };
    }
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
    copy_pending: bool = false,
    copy_step: ?doc_mod.Doc.StepSerial = null,
    moves_along_y: bool = false,
};

pub const GizmoFollower = struct {
    sid: u32,
    start_world: transform.GlobalTransform3D,
    start_local: transform.Transform3D,
    parent: transform.GlobalTransform3D,
};

/// The matrices of the 3D Scene view as the last frame drew it.
pub const View3Frame = struct {
    view: m3.Mat4 = m3.Mat4.identity,
    proj: m3.Mat4 = m3.Mat4.identity,
};

/// The window the Game view shows the game in. The view fits the game's canvas to it with the game's
/// `Options.view`, as the game's own window does, and shows the result as large as the panel allows.
pub const GameSize = union(enum) {
    /// The game's own window: `width` x `height` of its options.
    window,
    /// The largest window of this shape that the panel holds.
    aspect: m.Size,
    /// A window of this many pixels.
    fixed: m.Size,

    pub const max_side = 8192;

    /// The window in pixels. `game` is the game's own window and `room` the panel, both in pixels.
    pub fn pixels(g: GameSize, o: struct { game: m.Size, room: m.Size }) m.Size {
        const size: m.Size = switch (g) {
            .window => o.game,
            .fixed => |f| f,
            .aspect => |a| shape: {
                const aw: f32 = @floatFromInt(@max(a.w, 1));
                const ah: f32 = @floatFromInt(@max(a.h, 1));
                const k = @min(@as(f32, @floatFromInt(o.room.w)) / aw, @as(f32, @floatFromInt(o.room.h)) / ah);
                break :shape .{ .w = @intFromFloat(@floor(aw * k)), .h = @intFromFloat(@floor(ah * k)) };
            },
        };
        return .{ .w = std.math.clamp(size.w, 1, max_side), .h = std.math.clamp(size.h, 1, max_side) };
    }
};

/// Where a view is in the window, in ImGui's logical points. For the Game view it is the image, not the panel.
pub const Panel = struct {
    pos: ig.ImVec2 = .{ .x = 0, .y = 0 },
    size: ig.ImVec2 = .{ .x = 1, .y = 1 },
    hovered: bool = false,
    visible: bool = false,
    /// The panel was drawn with this size in the frame before too.
    settled: bool = false,

    pub fn aspect(p: Panel) f32 {
        return p.size.x / @max(p.size.y, 1);
    }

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

pub const Grip = enum {
    body,
    move_x,
    move_y,
    turn,
    scale_x,
    scale_y,
    scale_both,

    pub fn label(g: Grip) []const u8 {
        return switch (g) {
            .body, .move_x, .move_y => "Move",
            .turn => "Rotate",
            .scale_x, .scale_y, .scale_both => "Scale",
        };
    }
};

pub const Drag = struct {
    grabbed: u32,
    grip: Grip = .body,
    pointer_to_grabbed: Vec2,
    start_mouse: ig.ImVec2,
    grabbed_world_at_press: transform.GlobalTransform2D = .{},
    pointer_angle_last_frame: f32 = 0,
    turned_since_press: f32 = 0,
    started: bool = false,
    selects_alone: bool = false,
    copy_pending: bool = false,
    copy_step: ?doc_mod.Doc.StepSerial = null,
};

pub const DraggedAtPress = struct {
    sid: u32,
    local: transform.Transform2D,
    world: transform.GlobalTransform2D,
    parent: transform.GlobalTransform2D,
};

/// The rectangle a left drag pulls out in the Scene view, from the press at `start` (window points)
/// to the pointer. Letting go selects what it holds.
pub const BoxSelect = struct {
    start: ig.ImVec2,
    extend: bool,
    toggle: ?u32 = null,
    started: bool = false,

    pub const threshold: f32 = 3;

    pub fn lo(b: BoxSelect, mouse: ig.ImVec2) ig.ImVec2 {
        return .{ .x = @min(b.start.x, mouse.x), .y = @min(b.start.y, mouse.y) };
    }

    pub fn hi(b: BoxSelect, mouse: ig.ImVec2) ig.ImVec2 {
        return .{ .x = @max(b.start.x, mouse.x), .y = @max(b.start.y, mouse.y) };
    }
};
