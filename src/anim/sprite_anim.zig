//! The 2D sprite animator: a `SpriteAnimator2D` component plays named clips of a `.anim2d` sheet file on
//! the `Sprite2D` next to it, by setting the sprite's `region` and flips every tick.
//!
//!     scene.Registry.init(scene.builtin_components)
//!     anim.install(&world, .{ .registry = &reg, .source = source });
//!
//!     .{ .Transform2D = .{},
//!        .Sprite2D = .{ .texture = "art/hero.png", .normal_texture = "art/hero_n.png" },
//!        .SpriteAnimator2D = .{ .sheet = "anim/hero.anim2d", .clip = "walk", .variant = "left" } },
//!
//! The sheet file is read like a data file (`scene.Store`):
//!
//!     .{
//!         .version = 1,
//!         .texture = "art/hero.png",
//!         .fps = 12,
//!         .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 2, .margin = .{ 0, 0 }, .spacing = .{ 0, 0 } },
//!         .clips = .{
//!             .{ .name = "walk", .row = 0, .events = .{ .{ .frame = 1, .name = "step" }, .{ .frame = 3, .name = "step" } } },
//!             .{ .name = "walk_left", .row = 0, .flip_x = true },
//!             .{ .name = "hit", .row = 1, .count = 3, .mode = .once, .events = .{.{ .frame = 2, .name = "impact" }} },
//!             .{ .name = "bob", .frames = .{ 4, 5, 6, 5 }, .fps = 6, .mode = .ping_pong },
//!         },
//!     }
//!
//! `.texture` names the image of the sheet for the editor, which draws the frames over it. The animator
//! plays the frames on the `texture` of the `Sprite2D`. Frames are cells of the grid, numbered row by
//! row, or `.regions` (a list of rects in texels) when the art is not a grid, or the named frames of an
//! atlas: `.atlas = ".enginex/hero.atlas"` names a data file
//!
//!     .{ .version = 1, .image = ".enginex/hero.png", .pivot = .{ 0, 40 }, .frames = .{ .{ .name = "idle_0", .rect = .{ 0, 0, 64, 96 } } } }
//!
//! and a clip lists `.names = .{ "idle_0", "idle_1" }`. The animator then sets the sprite's `texture` to the atlas's
//! `image` too. `sheetpack` (`GameOptions.sheets` in `enginex-build/game.zig`) makes such an atlas from a folder of frames.
//! A clip's `.pivot` (texels from the centre of the frame, like `Sprite2D.pivot`) is set on the sprite with the frame,
//! else the atlas's `pivot`, else the sprite keeps its own. A clip lists its frames (`.frames`, indices into that table) or takes a row of
//! the grid (`.row`, with `.count` frames, default all columns). `fps` of a clip defaults to the sheet's.
//! The mode is `.loop`, `.once` or `.ping_pong` (0 1 2 3 2 1 0 1 ...; the ends are shown once per pass).
//!
//! Time. The step is part of the `anim` step and runs once per tick after tweens and timelines. A clip
//! plays from `time` seconds, which grows by `dt * speed` each tick; the frame shown is
//! `floor(time * fps)` steps in, so 12 fps at 60 Hz changes frame on ticks 5, 10, 15 and so on. A new
//! clip shows its first frame from the tick it is set and moves on after that.
//!
//! Variants. With `variant = "left"` the clip `walk` is played as `walk_left` when the sheet has one,
//! else as `walk`. Changing `variant` while playing keeps `time`, so a turn does not restart the cycle.
//! Flips. The sprite's `flip_x` is the clip's `flip_x` xor the animator's, and the same for y.
//!
//! Events. Every frame entered raises `sprite_frame_event` for each event key on that frame, with the
//! key's name, once per frame entered and not once per tick: a frame that comes round again after a
//! loop wrap or a ping-pong turn raises its events again. When a tick crosses several frames (a clip
//! faster than the tick rate) the events of the frames in between are raised too, in order, all on that
//! tick. A `once` clip raises `sprite_clip_done` on the tick its last frame has been shown for its whole
//! time, and then stops with `playing` false, showing the last frame. The first events of a clip, those
//! on its first frame, come on the first tick it plays.
//!
//! Scenes save the animator (sheet, clip, variant, `time`, `playing`), not the frames or the sprite's
//! region, and a loaded scene continues bit for bit.
const anim = @import("anim.zig");
const data_files = @import("../data_files.zig");
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const std = @import("std");

const gpa = std.heap.c_allocator;
const Allocator = std.mem.Allocator;
const Entity = ecs.Entity;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Sprite2D = sprite2d.Sprite2D;

pub const Mode = enum { loop, once, ping_pong };

/// Frames laid out in rows and columns on the sheet image, in texels.
pub const Grid = struct {
    /// Size of one frame. Columns of 0 means no grid.
    frame: Vec2 = .{},
    columns: u32 = 0,
    rows: u32 = 0,
    margin: Vec2 = .{},
    spacing: Vec2 = .{},

    /// The rectangle of cell `index`, counted row by row from the top left.
    pub fn cellRect(g: Grid, index: usize) Rect {
        const col: f32 = @floatFromInt(index % @max(g.columns, 1));
        const row: f32 = @floatFromInt(index / @max(g.columns, 1));
        return .{ .pos = .{ .x = g.margin.x + col * (g.frame.x + g.spacing.x), .y = g.margin.y + row * (g.frame.y + g.spacing.y) }, .size = g.frame };
    }

    /// The cell that holds the texel `at`, or null between cells and outside the grid.
    pub fn cellAt(g: Grid, at: Vec2) ?u32 {
        const step = g.frame.add(g.spacing);
        if (!(step.x > 0 and step.y > 0) or at.x < g.margin.x or at.y < g.margin.y) return null;
        const col = @floor((at.x - g.margin.x) / step.x);
        const row = @floor((at.y - g.margin.y) / step.y);
        if (col >= @as(f32, @floatFromInt(g.columns)) or row >= @as(f32, @floatFromInt(g.rows))) return null;
        const index = @as(u32, @intFromFloat(row)) * g.columns + @as(u32, @intFromFloat(col));
        return if (g.cellRect(index).hasPoint(at)) index else null;
    }

    /// The grid with the columns and rows that hold the most whole frames of an image of `image`
    /// texels, after the margin and with the spacing between frames: at least one each way and at
    /// most `max`. A side whose frame size is not above 0 keeps its count.
    pub fn fitCounts(g: Grid, o: struct { image: Vec2, max: u32 }) Grid {
        var out = g;
        const most: f32 = @floatFromInt(@max(o.max, 1));
        if (g.frame.x > 0) out.columns = @intFromFloat(std.math.clamp(@floor((o.image.x - g.margin.x + g.spacing.x) / (g.frame.x + g.spacing.x)), 1, most));
        if (g.frame.y > 0) out.rows = @intFromFloat(std.math.clamp(@floor((o.image.y - g.margin.y + g.spacing.y) / (g.frame.y + g.spacing.y)), 1, most));
        return out;
    }
};

pub const FrameEvent = struct {
    /// Position in the clip's frame list, from 0.
    frame: u32,
    name: []const u8,
};

pub const Clip = struct {
    name: []const u8,
    /// Indices into the grid cells (row by row) or into `regions`.
    frames: []const u32 = &.{},
    /// All the columns of this grid row, or `count` of them, when `frames` is empty.
    row: ?u32 = null,
    count: u32 = 0,
    /// 0 is the sheet's.
    fps: f32 = 0,
    mode: Mode = .loop,
    flip_x: bool = false,
    flip_y: bool = false,
    events: []const FrameEvent = &.{},
    /// Frames by name in the sheet's `.atlas`, in place of `.frames` and `.row`.
    names: []const []const u8 = &.{},
    pivot: ?Vec2 = null,
};

pub const AtlasFrame = struct { name: []const u8, rect: Rect };

pub const Atlas = struct {
    image: []const u8 = "",
    pivot: ?Vec2 = null,
    frames: []const AtlasFrame = &.{},
};

pub const SpriteSheet = struct {
    pub const scene_hints = .{ .texture = .{ .asset = .texture } };

    /// Path of the image the frames are on, under the asset root. The editor draws the sheet over it
    /// and offers the sheet to a `Sprite2D` with this texture. The animator does not read it. Empty for
    /// a sheet with an `.atlas`, which names its own image.
    texture: []const u8 = "",
    fps: f32 = 12,
    grid: Grid = .{},
    regions: []const Rect = &.{},
    clips: []const Clip = &.{},
    atlas: []const u8 = "",
};

pub const CompiledEvent = struct { frame: u32, name: []const u8 };

pub const CompiledClip = struct {
    name: []const u8,
    regions: []const Rect,
    fps: f32,
    mode: Mode,
    flip_x: bool,
    flip_y: bool,
    events: []const CompiledEvent,
    pivot: ?Vec2,
    image: []const u8,

    /// The position in `regions` of the frame shown `time` seconds into the clip. A `once` clip stays on
    /// its last frame.
    pub fn frameAt(cl: *const CompiledClip, time: f64) u32 {
        return positionOf(cl, stepOf(time, cl.fps));
    }
};

pub const Compiled = struct {
    path: []const u8,
    clips: []const CompiledClip,

    pub fn find(c: *const Compiled, name: []const u8) ?*const CompiledClip {
        for (c.clips) |*cl| if (std.mem.eql(u8, cl.name, name)) return cl;
        return null;
    }
};

pub const CompileError = error{ InvalidSheet, OutOfMemory };

fn fail(diag: *scene.Diag, path: []const u8, comptime fmt: []const u8, args: anytype) error{InvalidSheet} {
    var buf: [600]u8 = undefined;
    const msg = std.mem.print(&buf, fmt, args) catch "";
    diag.reset();
    diag.print("{s}: error: {s}", .{ path, msg });
    return error.InvalidSheet;
}

/// Checks `sh` (read from `path`) and copies it into `arena`. The error message is in `diag`.
pub fn compile(arena: Allocator, path: []const u8, sh: *const SpriteSheet, atlas: ?*const Atlas, diag: *scene.Diag) CompileError!*const Compiled {
    var table: []const Rect = sh.regions;
    if (atlas != null) {
        if (sh.regions.len != 0 or sh.grid.columns != 0) return fail(diag, path, "a sheet with an .atlas takes its frames from it: drop .regions and .grid", .{});
        if (sh.texture.len != 0) return fail(diag, path, "a sheet with an .atlas takes its image from it: drop .texture", .{});
    } else if (table.len == 0) {
        const g = sh.grid;
        if (g.columns == 0 or g.rows == 0) return fail(diag, path, "the sheet has neither .regions nor a .grid with columns and rows", .{});
        if (!(g.frame.x > 0 and g.frame.y > 0)) return fail(diag, path, "the grid's .frame needs a width and a height above 0", .{});
        const cells = try arena.alloc(Rect, @as(usize, g.columns) * g.rows);
        for (cells, 0..) |*cell, i| {
            const col: f32 = @floatFromInt(i % g.columns);
            const row: f32 = @floatFromInt(i / g.columns);
            cell.* = .{
                .pos = .{ .x = g.margin.x + col * (g.frame.x + g.spacing.x), .y = g.margin.y + row * (g.frame.y + g.spacing.y) },
                .size = g.frame,
            };
        }
        table = cells;
    }
    if (!(sh.fps > 0)) return fail(diag, path, "the sheet's .fps must be above 0", .{});
    const clips = try arena.alloc(CompiledClip, sh.clips.len);
    for (sh.clips, clips, 0..) |cl, *out, ci| {
        if (cl.name.len == 0) return fail(diag, path, "clip {d} has no name", .{ci});
        for (sh.clips[0..ci]) |other| {
            if (std.mem.eql(u8, other.name, cl.name)) return fail(diag, path, "clip {d} ('{s}') repeats the name of an earlier clip", .{ ci, cl.name });
        }
        const fps = if (cl.fps != 0) cl.fps else sh.fps;
        if (!(fps > 0)) return fail(diag, path, "clip '{s}': fps must be above 0", .{cl.name});
        var n: usize = if (cl.names.len != 0) cl.names.len else cl.frames.len;
        if (cl.names.len != 0 and atlas == null) return fail(diag, path, "clip '{s}' names frames, but the sheet has no .atlas", .{cl.name});
        if (n == 0) {
            const row = cl.row orelse return fail(diag, path, "clip '{s}' has no frames: give .frames or a grid .row", .{cl.name});
            const g = sh.grid;
            if (sh.regions.len != 0 or g.columns == 0) return fail(diag, path, "clip '{s}': .row needs a .grid and no .regions", .{cl.name});
            if (row >= g.rows) return fail(diag, path, "clip '{s}': row {d} is outside the grid ({d} rows)", .{ cl.name, row, g.rows });
            if (cl.count > g.columns) return fail(diag, path, "clip '{s}': count {d} is more than the {d} columns", .{ cl.name, cl.count, g.columns });
            n = if (cl.count == 0) g.columns else cl.count;
        }
        const regions = try arena.alloc(Rect, n);
        for (regions, 0..) |*r, i| {
            if (cl.names.len != 0) {
                r.* = atlasRect(atlas.?, cl.names[i]) orelse return fail(diag, path, "clip '{s}': the atlas has no frame '{s}'", .{ cl.name, cl.names[i] });
                continue;
            }
            const idx: usize = if (cl.frames.len != 0) cl.frames[i] else @as(usize, cl.row.?) * sh.grid.columns + i;
            if (idx >= table.len) return fail(diag, path, "clip '{s}': frame {d} is outside the sheet, which has {d} frames", .{ cl.name, idx, table.len });
            r.* = table[idx];
        }
        const events = try arena.alloc(CompiledEvent, cl.events.len);
        for (cl.events, 0..) |ev, i| {
            if (ev.frame >= n) return fail(diag, path, "clip '{s}': event '{s}' is on frame {d}, but the clip has {d} frames", .{ cl.name, ev.name, ev.frame, n });
            var at = i;
            while (at > 0 and events[at - 1].frame > ev.frame) : (at -= 1) events[at] = events[at - 1];
            events[at] = .{ .frame = ev.frame, .name = try arena.dupe(u8, ev.name) };
        }
        out.* = .{
            .name = try arena.dupe(u8, cl.name),
            .regions = regions,
            .fps = fps,
            .mode = cl.mode,
            .flip_x = cl.flip_x,
            .flip_y = cl.flip_y,
            .events = events,
            .pivot = cl.pivot orelse if (atlas) |at| at.pivot else null,
            .image = if (atlas) |at| try arena.dupe(u8, at.image) else "",
        };
    }
    const c = try arena.create(Compiled);
    c.* = .{ .path = try arena.dupe(u8, path), .clips = clips };
    return c;
}

fn atlasRect(at: *const Atlas, name: []const u8) ?Rect {
    for (at.frames) |f| if (std.mem.eql(u8, f.name, name)) return f.rect;
    return null;
}

/// Plays the clips of a `.anim2d` sheet on the `Sprite2D` of its entity. Each tick it sets the sprite's
/// `region` to the frame the clip is on, its flips to the clip's flips xor the animator's `flip_x` and
/// `flip_y`, its `pivot` to the clip's or else the atlas's when either has one, and, for an atlas sheet, its
/// `texture` to the atlas image.
pub const SpriteAnimator2D = struct {
    pub const scene_group = "Animation";
    pub const scene_needs = .{ .install = @import("anim.zig"), .call = "anim.install" };
    pub const scene_skip = .{"bound"};
    pub const scene_hints = .{
        .sheet = .{ .asset = .data, .ext = data_files.anim2d },
        .clip = .{ .pick = .{ .clip = .{ .set = "sheet", .from = .{"sheet"} } }, .reported = true },
        .variant = .{ .pick = .{ .clip = .{ .set = "sheet", .from = .{"sheet"}, .variant_of = "clip" } } },
    };

    pub fn sceneNotes(a: *const SpriteAnimator2D, w: *ecs.World, e: Entity, out: *scene.Notes) void {
        if (!w.has(Sprite2D, e)) out.problem("needs a Sprite2D on the same entity", .{});
        const an = w.resource(anim.Anim) orelse return;
        if (a.sheet.len == 0) return;
        const c = an.loadSheet(a.sheet) catch {
            out.problem("{s}", .{an.message()});
            return;
        };
        const playing = resolve(c, a.clip, a.variant);
        if (playing == null) out.problem("no clip '{s}' in this sheet", .{a.clip});
        for (c.clips) |*cl| {
            const mark: []const u8 = if (playing == cl) "> " else "  ";
            out.info("{s}{s}: {d} frames, {d} fps, {s}{s}", .{ mark, cl.name, cl.regions.len, cl.fps, @tagName(cl.mode), if (cl.flip_x or cl.flip_y) ", flipped" else "" });
        }
    }

    /// Path of the `.anim2d` file, as the `source` of `anim.install` finds it.
    sheet: []const u8 = "",
    /// Empty is the first clip of the sheet.
    clip: []const u8 = "",
    /// Plays `<clip>_<variant>` when the sheet has it. Empty is none.
    variant: []const u8 = "",
    /// False pauses the clip. It goes false by itself when a `once` clip ends, showing its last frame, and
    /// when the sheet cannot be loaded.
    playing: bool = true,
    /// 1 is real time. Below 0 counts as 0.
    speed: f32 = 1,
    /// Mirror the sprite on top of the clip's own flips.
    flip_x: bool = false,
    /// Flip the sprite vertically, on top of the clip's own `flip_y`.
    flip_y: bool = false,
    /// Seconds into the clip.
    time: f64 = 0,
    /// The first tick has run, so the events of the first frame have fired.
    begun: bool = false,
    bound: u32 = 0,

    /// Plays `name` from its start. Nothing changes when it is the clip that is playing. The string must
    /// outlive the component (a literal, or one from a scene).
    pub fn play(a: *SpriteAnimator2D, name: []const u8) void {
        if (a.playing and std.mem.eql(u8, a.clip, name)) return;
        a.clip = name;
        a.restart();
    }

    pub fn restart(a: *SpriteAnimator2D) void {
        a.time = 0;
        a.begun = false;
        a.playing = true;
    }
};

fn listSheetClips(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const a = req.pick.clip;
    const an = req.world.resource(anim.Anim) orelse return .unknown;
    if (a.from.len == 0) return .unknown;
    const sheet = req.text(a.from[0]);
    if (sheet.len == 0) return .unknown;
    const c = an.loadSheet(sheet) catch return .unknown;
    if (a.variant_of.len == 0) {
        for (c.clips) |*cl| out.name(cl.name);
        return .listed;
    }
    if (c.clips.len == 0) return .listed;
    const named = req.text(a.variant_of);
    const base = if (named.len == 0) c.clips[0].name else named;
    for (c.clips) |*cl| {
        if (cl.name.len > base.len + 1 and std.mem.startsWith(u8, cl.name, base) and cl.name[base.len] == '_') out.name(cl.name[base.len + 1 ..]);
    }
    return .listed;
}

pub fn registerPicks(picks: *scene.pick.Table) void {
    picks.register(.clip, "sheet", listSheetClips);
}

/// The clip `clip` plays as with `variant`: `<clip>_<variant>`, else `clip`. An empty `clip` is the
/// first clip of the sheet.
pub fn resolve(c: *const Compiled, clip: []const u8, variant: []const u8) ?*const CompiledClip {
    if (c.clips.len == 0) return null;
    if (clip.len == 0) return &c.clips[0];
    if (variant.len > 0) {
        var buf: [160]u8 = undefined;
        const name = std.mem.print(&buf, "{s}_{s}", .{ clip, variant }) catch return c.find(clip);
        if (c.find(name)) |cl| return cl;
    }
    return c.find(clip);
}

fn stepOf(time: f64, fps: f64) u64 {
    const v = time * fps + 1e-3;
    return if (v <= 0) 0 else @intFromFloat(@floor(v));
}

fn positionOf(cl: *const CompiledClip, step: u64) u32 {
    const n: u64 = cl.regions.len;
    return @intCast(switch (cl.mode) {
        .once => @min(step, n - 1),
        .loop => step % n,
        .ping_pong => blk: {
            const period = @max(2 * n - 2, 1);
            const k = step % period;
            break :blk if (k < n) k else period - k;
        },
    });
}

const Silent = struct {
    // zlinter-disable-next-line no_empty_block - the listener that ignores every animation event
    fn frameEvent(_: Silent, _: []const u8, _: u32) void {}
    // zlinter-disable-next-line no_empty_block - the listener that ignores every animation event
    fn done(_: Silent) void {}
};

const Raise = struct {
    events: *ecs.Events(anim.Event),
    e: Entity,
    clip: []const u8,

    fn frameEvent(r: Raise, name: []const u8, pos: u32) void {
        r.events.send(.{ .kind = .sprite_frame_event, .entity = r.e, .target = r.e, .name = name, .tag = pos });
    }

    fn done(r: Raise) void {
        r.events.send(.{ .kind = .sprite_clip_done, .entity = r.e, .target = r.e, .name = r.clip });
    }
};

fn fireStep(cl: *const CompiledClip, step: u64, sink: anytype) void {
    const pos = positionOf(cl, step);
    for (cl.events) |ev| {
        if (ev.frame == pos) sink.frameEvent(ev.name, pos);
    }
}

fn advance(a: *SpriteAnimator2D, cl: *const CompiledClip, dt: f64, sink: anytype) void {
    if (!a.playing) return;
    const speed: f64 = @max(a.speed, 0);
    if (speed == 0) return;
    const fps: f64 = cl.fps;
    if (!a.begun) {
        a.begun = true;
        fireStep(cl, 0, sink);
    }
    const prev = stepOf(a.time, fps);
    a.time += dt * speed;
    const now = stepOf(a.time, fps);
    const n: u64 = cl.regions.len;
    var s = prev + 1;
    while (s <= now) : (s += 1) {
        if (cl.mode == .once and s >= n) break;
        fireStep(cl, s, sink);
    }
    if (cl.mode == .once and now >= n) {
        a.time = @as(f64, @floatFromInt(n)) / fps;
        a.playing = false;
        sink.done();
    }
}

fn show(a: *const SpriteAnimator2D, cl: *const CompiledClip, sp: *Sprite2D) void {
    sp.region = cl.regions[cl.frameAt(a.time)];
    sp.flip_x = a.flip_x != cl.flip_x;
    sp.flip_y = a.flip_y != cl.flip_y;
    if (cl.pivot) |pv| sp.pivot = pv;
    if (cl.image.len != 0 and !std.mem.eql(u8, sp.texture, cl.image)) sp.texture = cl.image;
}

/// Sets `sp` to what the animator `a` shows at its `time` (the sheet's texture, the frame's region, the clip's pivot and the
/// flips), without stepping it or raising events: for a world that is only drawn, like the editor's context preview, and
/// for a game that picks the time itself. False when the sheet or the clip cannot be found.
pub fn pose(an: *anim.Anim, a: *const SpriteAnimator2D, sp: *Sprite2D) bool {
    const c = an.loadSheet(a.sheet) catch return false;
    const cl = resolve(c, a.clip, a.variant) orelse return false;
    show(a, cl, sp);
    return true;
}

pub const Item = struct { e: Entity, a: *SpriteAnimator2D, sp: *Sprite2D };

fn bind(an: *anim.Anim, events: ?*ecs.Events(anim.Event), e: Entity, a: *SpriteAnimator2D) ?*const Compiled {
    if (a.sheet.len == 0) return null;
    if (a.bound != 0) {
        const c = an.sheets.items[a.bound - 1];
        if (std.mem.eql(u8, c.path, a.sheet)) return c;
    }
    const c = an.loadSheet(a.sheet) catch {
        if (a.playing) {
            a.playing = false;
            if (events) |ev| ev.send(.{ .kind = .sprite_failed, .entity = e, .target = e, .name = an.intern(an.diag.message()) });
        }
        a.bound = 0;
        return null;
    };
    a.bound = an.sheet_by_path.get(c.path).? + 1;
    return c;
}

pub fn stepAnimators(w: *ecs.World, an: *anim.Anim, events: *ecs.Events(anim.Event), dt: f64) void {
    an.sprite_items.clearRetainingCapacity();
    var q = w.query(.{ *SpriteAnimator2D, *Sprite2D }).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(SpriteAnimator2D), ch.slice(Sprite2D)) |e, *a, *sp| {
            an.sprite_items.append(gpa, .{ .e = e, .a = a, .sp = sp }) catch @panic("oom");
        }
    }
    const items = an.sprite_items.items;
    std.mem.sort(Item, items, {}, struct {
        fn less(_: void, x: Item, y: Item) bool {
            return x.e.toBits() < y.e.toBits();
        }
    }.less);
    for (items) |it| {
        const c = bind(an, events, it.e, it.a) orelse continue;
        const cl = resolve(c, it.a.clip, it.a.variant) orelse continue;
        if (dt > 0) advance(it.a, cl, dt, Raise{ .events = events, .e = it.e, .clip = cl.name });
        show(it.a, cl, it.sp);
    }
}

/// Shows the frame of every animator that no step bound yet, such as one spawned after the step of this tick, so
/// it draws its clip's frame on its first frame. A sheet that does not load is left to the next step, which
/// raises `sprite_failed`.
pub fn showSpawned(w: *ecs.World) void {
    const an = w.resource(anim.Anim) orelse return;
    var q = w.query(.{ *SpriteAnimator2D, *Sprite2D }).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(SpriteAnimator2D), ch.slice(Sprite2D)) |e, *a, *sp| {
            if (a.bound != 0 or a.sheet.len == 0) continue;
            _ = an.loadSheet(a.sheet) catch continue;
            const c = bind(an, null, e, a) orelse continue;
            show(a, resolve(c, a.clip, a.variant) orelse continue, sp);
        }
    }
}

const tick_seconds: f64 = 1.0 / 60.0;

pub const Preview = struct {
    const Saved = struct { e: Entity, region: Rect, flip_x: bool, flip_y: bool, pivot: Vec2, texture: []const u8 };
    const Sim = struct { e: Entity, src: SpriteAnimator2D, state: SpriteAnimator2D };

    saved: std.ArrayList(Saved) = .empty,
    sims: std.ArrayList(Sim) = .empty,
    carry: f64 = 0,

    pub fn deinit(p: *Preview) void {
        p.saved.deinit(gpa);
        p.sims.deinit(gpa);
    }
};

fn sameAnimator(a: *const SpriteAnimator2D, b: *const SpriteAnimator2D) bool {
    return std.mem.eql(u8, a.sheet, b.sheet) and std.mem.eql(u8, a.clip, b.clip) and std.mem.eql(u8, a.variant, b.variant) and
        a.playing == b.playing and a.speed == b.speed and a.flip_x == b.flip_x and a.flip_y == b.flip_y and a.time == b.time and a.begun == b.begun;
}

/// Plays the animators of `w` for `seconds` more on copies of their state, and writes what they show
/// into the sprites. Call `previewEnd` after the frame is drawn: it puts the sprites back as they were,
/// so a save never holds a preview frame. A `once` clip starts again when it has ended. Does nothing
/// without `anim.install`.
pub fn previewBegin(w: *ecs.World, seconds: f64) void {
    const an = w.resource(anim.Anim) orelse return;
    const p = w.resource(Preview) orelse blk: {
        w.insertResource(Preview{});
        break :blk w.resource(Preview).?;
    };
    if (p.saved.items.len != 0) previewEnd(w);
    p.carry += seconds;
    var ticks: u32 = 0;
    while (p.carry >= tick_seconds and ticks < 600) : (ticks += 1) p.carry -= tick_seconds;
    if (ticks == 600) p.carry = 0;

    var keep: usize = 0;
    for (p.sims.items) |s| {
        if (w.isAlive(s.e) and w.has(SpriteAnimator2D, s.e)) {
            p.sims.items[keep] = s;
            keep += 1;
        }
    }
    p.sims.shrinkRetainingCapacity(keep);

    var q = w.query(.{ *SpriteAnimator2D, *Sprite2D }).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(SpriteAnimator2D), ch.slice(Sprite2D)) |e, *a, *sp| {
            const c = bind(an, null, e, a) orelse continue;
            const known: ?*Preview.Sim = for (p.sims.items) |*s| {
                if (s.e.toBits() == e.toBits()) break s;
            } else null;
            const sim: *Preview.Sim = known orelse added: {
                p.sims.append(gpa, .{ .e = e, .src = a.*, .state = a.* }) catch @panic("oom");
                break :added &p.sims.items[p.sims.items.len - 1];
            };
            if (!sameAnimator(&sim.src, a)) {
                sim.src = a.*;
                sim.state = a.*;
            }
            const cl = resolve(c, a.clip, a.variant) orelse continue;
            for (0..ticks) |_| {
                advance(&sim.state, cl, tick_seconds, Silent{});
                if (sim.src.playing and !sim.state.playing) {
                    sim.state = sim.src;
                    sim.state.time = 0;
                    sim.state.begun = false;
                }
            }
            p.saved.append(gpa, .{ .e = e, .region = sp.region, .flip_x = sp.flip_x, .flip_y = sp.flip_y, .pivot = sp.pivot, .texture = sp.texture }) catch @panic("oom");
            show(&sim.state, cl, sp);
        }
    }
}

/// The sprite `sp` of entity `e` as the last `previewBegin` showed it: the region, flips, pivot and
/// texture of the frame its animator was at. `sp` as it is for an entity the preview does not play.
pub fn previewShown(w: *ecs.World, e: Entity, sp: Sprite2D) Sprite2D {
    const an = w.resource(anim.Anim) orelse return sp;
    const p = w.resource(Preview) orelse return sp;
    for (p.sims.items) |*s| {
        if (s.e.toBits() != e.toBits()) continue;
        if (s.state.bound == 0) return sp;
        const cl = resolve(an.sheets.items[s.state.bound - 1], s.state.clip, s.state.variant) orelse return sp;
        var out = sp;
        show(&s.state, cl, &out);
        return out;
    }
    return sp;
}

pub fn previewEnd(w: *ecs.World) void {
    const p = w.resource(Preview) orelse return;
    for (p.saved.items) |s| {
        if (!w.isAlive(s.e)) continue;
        const sp = w.get(Sprite2D, s.e) orelse continue;
        sp.region = s.region;
        sp.flip_x = s.flip_x;
        sp.flip_y = s.flip_y;
        sp.pivot = s.pivot;
        sp.texture = s.texture;
    }
    p.saved.clearRetainingCapacity();
}
