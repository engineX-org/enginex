//! Tweens and timelines: animate any registered component field by its path, in 2D and in 3D.
//!
//!     // Once, at startup, with the registry the game loads scenes with:
//!     anim.install(&world, .{ .registry = &reg, .source = source });
//!
//!     // A tween: `Component.field`, a value of the field's kind, seconds, options.
//!     const an = world.resource(anim.Anim).?;
//!     var cmd = world.commands();
//!     try an.tween(.{ .cmd = &cmd, .target = door, .path = "Transform3D.pos.y", .to = .of(3.0), .seconds = 0.5, .ease = .out_quad });
//!
//!     // Steps one after another, or all at once, with one event at the end.
//!     var seq = an.sequence(&cmd);
//!     try seq.tween(.{ .target = door, .path = "Transform3D.pos.y", .to = .of(3.0), .seconds = 0.5 });
//!     try seq.tween(.{ .target = door, .path = "Transform3D.rot", .to = .of(turn), .seconds = 0.25 });
//!
//!     for (world.resource(anim.AnimEvents).?.all()) |ev| switch (ev.kind) { ... };
//!
//! Tweens are entities that carry a `Tween` component; a timeline plays from a `TimelinePlayer`
//! component that names a `.timeline` file (`timeline.zig`).
//!
//! A value that is not a component field. Tweens reach a value by `Component.field`, so a game keeps
//! the values it animates (a screen fade, a HUD alpha, a volume) as fields of a component of its own, on
//! one named entity, and reads them from there:
//!
//!     try an.tween(.{ .cmd = &cmd, .target = screen, .path = "Fade.alpha", .to = .of(1.0), .seconds = 0.5 });
//!     try an.tween(.{ .cmd = &cmd, .target = any_entity, .path = "#Screen.Fade.alpha", .to = .of(1.0), .seconds = 0.5 });    // by name, from any entity
//!
//! The tween is saved with the scene, cancels by field and cannot outlive its value.
//!
//! A delayed call runs a function or sends an event after a time, and can be cancelled:
//!
//!     const id = an.after(&cmd, 1.2, .{ .tag = @intFromEnum(Action.respawn) });
//!     an.cancelCall(id);
//!     // `.call_done` with the tag comes in `AnimEvents`; `.callback` also runs a function.
//!
//! Unscaled time. A tween or a delayed call made with `.unscaled = true` advances by `World.real_dt`, the
//! tick's time before the game's time scale (`World.updateScaled`), so it keeps running through a hit-stop
//! or a pause while everything else is slowed or stopped.
//!
//! Time. The step runs once per tick in `.update` and advances by the world's `dt`. A tween of
//! `duration` seconds ends on the tick where the time it has seen reaches `duration` (to within a
//! thousandth of a tick), so 0.5 s at 60 Hz ends on tick 30, and the field is then exactly `to`.
//! A tween or call made during tick N counts from tick N, whether a system before the step, one after it or the
//! game before `update` made it; a timeline player added during tick N runs from tick N + 1 on.
//!
//! An `AnimGraph` component runs an `.animgraph` file on a skinned model (`graph.zig`).
//! Its events join the others, after the sprite ones.
//!
//! Sprite animators (`sprite_anim.zig`) play clips of a `.anim2d` file on a `Sprite2D`.
//! They step after tweens and timelines.
//!
//! Events are polled, like collision events: `AnimEvents` is rebuilt every tick when the step runs,
//! so systems in the set `.react` (`addSystemIn(.update, .react, "name", f)`), and `.post_update` and later, see
//! this tick's events, whatever order they were added in. A `.game` system sees the last tick's.
//!
//! Interruption. A tween that starts takes its field over: it begins at the field's current value
//! (no jump), and a tween that was running on the same field is cancelled (`tween_cancelled`). A
//! field is the same when the target entity, the component and the byte offset are; `pos` and
//! `pos.y` are different fields.
//!
//! Determinism. Easing and curve evaluation use `enginex.math.det`, ordering depends only on creation
//! order and entity ids, and the state of tweens and players is saved in scenes, so a reloaded scene
//! continues bit for bit.
pub const sprite_anim = @import("sprite_anim.zig");

const data_files = @import("../data_files.zig");
const fileio = @import("../fileio.zig");

const fixed_text = @import("../fixed_text.zig");

const log = @import("../log.zig");

const ecs = @import("../ecs/ecs.zig");

const scene = @import("../scene/scene.zig");

const std = @import("std");

const timeline = @import("timeline.zig");

pub const graph = @import("graph.zig");

pub const graph_text = @import("graph_text.zig");

pub const curve = @import("curve.zig");

const tr = @import("../transform.zig");

pub const ease = @import("ease.zig");

pub const humanoid = @import("humanoid.zig");

pub const retarget = @import("retarget.zig");

const value = @import("value.zig");

const gpa = fileio.uncounted;

pub const Entity = ecs.Entity;
pub const Ease = ease.Ease;
pub const Curve = curve.Curve;
pub const Value = value.Value;
pub const Slot = value.Slot;
pub const Timeline = timeline.Timeline;
pub const Track = timeline.Track;
pub const Key = timeline.Key;
pub const EventKey = timeline.EventKey;
pub const Compiled = timeline.Compiled;
pub const SpriteAnimator2D = sprite_anim.SpriteAnimator2D;
pub const AnimGraph = graph.AnimGraph;
pub const SpriteSheet = sprite_anim.SpriteSheet;

/// Why a tween, a group step or a timeline was refused. The message is in `Anim.diag`.
pub const Error = value.ResolveError || error{ KindMismatch, InvalidTimeline, InvalidSheet, InvalidGraph, FileNotFound, NotFound, Ambiguous, NoComponent, OutOfMemory };

/// One field animated from its value at the start to `to`. A tween is its own entity; it is removed
/// when it ends. `target` is the entity whose component changes.
pub const Tween = struct {
    pub const scene_group = "Animation";
    pub const scene_needs = .{ .install = @import("anim.zig"), .call = "anim.install" };
    pub const scene_name = "Tween";
    pub const scene_skip = .{ "bound", "born" };
    pub const scene_hints = .{
        .target = .{ .pick = .{ .entity_with = .{ .named_by = "path" } } },
        .path = .{ .pick = .{ .field_path = .{ .target = "target", .value = "to" } }, .reported = true },
        .to = .{ .pick = .{ .field_path = .{ .path = "path" } }, .reported = true },
    };

    pub fn sceneNotes(t: *const Tween, w: *ecs.World, e: Entity, out: *scene.Notes) void {
        _ = e;
        const an = w.resource(Anim) orelse {
            out.problem("anim.install was not called: tweens do not run", .{});
            return;
        };
        if (t.path.len == 0) {
            out.problem("no path: pick the field to animate", .{});
            return;
        }
        var diag: scene.Diag = .{};
        const slot = value.resolve(an.reg, t.path, &diag) catch {
            out.problem("{s}", .{diag.message()});
            return;
        };
        out.info("{s} is a {s} field", .{ t.path, @tagName(slot.kind) });
        _ = fit(slot, t.path, t.to, &diag) catch out.problem("{s}", .{diag.message()});
        if (t.target.isNull() or !w.isAlive(t.target)) out.problem("no target: the tween is cancelled when it starts", .{});
    }

    pub const State = enum { waiting, running };

    /// Moves the tween numbering past the tweens a scene load or a spawn made, so an `Anim.set` made
    /// later cancels them and a tween made later runs after them.
    pub fn sceneDerive(w: *ecs.World, ents: []const Entity) void {
        const an = w.resource(Anim) orelse return;
        for (ents) |e| {
            const t = w.get(Tween, e) orelse continue;
            if (t.seq >= an.next_seq) an.next_seq = t.seq + 1;
            if (t.group >= an.next_group) an.next_group = t.group + 1;
        }
    }

    /// The entity whose component changes. A tween whose target is gone when it starts is cancelled.
    target: Entity = Entity.null_entity,
    /// `Component.field`, the names scene files use (`Transform2D.pos`, `Light.color.a`).
    path: []const u8 = "",
    /// The value the field has at the end. Its kind must match the field's, except that an int fits a float field.
    to: Value = .{ .float = 0 },
    /// Seconds.
    duration: f32 = 0,
    /// Seconds from creation to the start.
    delay: f32 = 0,
    ease: Ease = .linear,
    /// A number of the game's, handed back in the events.
    tag: u32 = 0,
    /// Advance by the unscaled time of the tick (`World.real_dt`), not the scaled `dt`.
    unscaled: bool = false,
    /// The sequence or parallel group this belongs to (0 for none).
    group: u32 = 0,
    /// Creation order. `Anim.tween` sets it. Tweens step in this order, so of two tweens that start on one
    /// field in the same tick, the later one wins.
    seq: u32 = 0,
    /// `.waiting` during `delay`, then `.running`. A tween that starts running cancels the other running
    /// tweens on its field.
    state: State = .waiting,
    /// Seconds seen so far, from creation.
    elapsed: f64 = 0,
    /// The value of the field when the tween started running. The tween sets it.
    from: Value = .{ .float = 0 },
    bound: Bound = .{},
    born: u32 = 0,
};

const Bound = struct { ok: bool = false, slot: Slot = .{} };

fn fit(slot: Slot, path: []const u8, to: Value, diag: *scene.Diag) error{KindMismatch}!Value {
    return to.coerce(slot.kind) orelse {
        diag.print("anim: '{s}' is a {s} field, but the value is a {s}", .{ path, @tagName(slot.kind), @tagName(to.kind()) });
        return error.KindMismatch;
    };
}

const PathLister = struct {
    out: scene.ChoiceSink,
    value_field: []const u8,
    group: []const u8 = "",
    bytes: ?[]const u8 = null,

    fn add(ctx: *anyopaque, path: []const u8, slot: Slot) void {
        const l: *PathLister = @ptrCast(@alignCast(ctx));
        const v: Value = if (l.bytes) |b| slot.read(b) else Value.zero(slot.kind);
        l.out.put(.{
            .name = path,
            .detail = @tagName(slot.kind),
            .group = l.group,
            .set = if (l.value_field.len > 0) .{ .field = l.value_field, .bytes = std.mem.asBytes(&v) } else null,
        });
    }
};

fn listFieldPaths(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const a = req.pick.field_path;
    if (req.field.kind == .@"union") {
        var diag: scene.Diag = .{};
        const slot = value.resolve(req.reg, req.text(a.path), &diag) catch return .unknown;
        out.name(@tagName(slot.kind));
        if (slot.kind == .float) out.name(@tagName(Value.Kind.int));
        return .listed;
    }
    var l: PathLister = .{ .out = out, .value_field = a.value };
    const who = req.tagOf(a.who) orelse "entity";
    const own = std.mem.eql(u8, who, "self");
    const target = if (own) req.entity else if (std.mem.eql(u8, who, "entity")) req.entityOf(a.target) else Entity.null_entity;
    var on_target = false;
    if (!target.isNull() and req.world.isAlive(target)) {
        for (req.reg.entries, 0..) |*en, i| {
            l.bytes = req.world.componentBytes(target, req.reg.ids[i]) orelse continue;
            l.group = en.name;
            on_target = true;
            value.animatableFields(req.reg, i, .{ .ctx = &l, .add = PathLister.add });
        }
    }
    if (on_target or own) return .listed;
    l.bytes = null;
    for (req.reg.entries, 0..) |*en, i| {
        l.group = en.name;
        value.animatableFields(req.reg, i, .{ .ctx = &l, .add = PathLister.add });
    }
    return .listed;
}

/// A function a delayed call runs when it fires, with the call's `tag`. It runs inside the anim step, so it
/// changes the world through `Commands`.
pub const Callback = struct {
    f: *const fn (ctx: *anyopaque, tag: u32) void,
    ctx: *anyopaque,
};

/// Waits `delay` seconds, then sends `call_done` with its `tag` and runs its `callback`, and ends. A delayed call
/// is its own entity; `Anim.after` makes one. The callback is not saved: a call loaded from a scene sends the event only.
pub const DelayedCall = struct {
    pub const scene_group = "Animation";
    pub const scene_needs = .{ .install = @import("anim.zig"), .call = "anim.install" };
    pub const scene_name = "DelayedCall";
    pub const scene_skip = .{ "callback", "born" };

    /// Seconds from creation until the call fires. 0 fires on the first tick that has time to step.
    delay: f32 = 0,
    /// A number of the game's, handed back in the event and to the callback.
    tag: u32 = 0,
    /// Advance by the unscaled time of the tick (`World.real_dt`), not the scaled `dt`.
    unscaled: bool = false,
    /// What `Anim.cancelCall` takes. `Anim.after` sets it. A call from a scene without one gets the next free id, in the
    /// order the calls were made, when the step first sees it; read it back from the component.
    id: u32 = 0,
    /// Seconds seen so far, from creation. The call fires when this reaches `delay`.
    elapsed: f64 = 0,
    callback: ?Callback = null,
    born: u32 = 0,
};

pub const CallOpts = struct {
    tag: u32 = 0,
    unscaled: bool = false,
    callback: ?Callback = null,
};

/// Plays a `.timeline` file on its entity (or on `target`).
pub const TimelinePlayer = struct {
    pub const scene_group = "Animation";
    pub const scene_needs = .{ .install = @import("anim.zig"), .call = "anim.install" };
    pub const scene_name = "TimelinePlayer";
    pub const scene_skip = .{"bound"};
    pub const scene_hints = .{
        .asset = .{ .asset = .data, .ext = data_files.timeline },
        .target = .{ .pick = .{ .entity_with = .{} } },
    };

    /// One line per track in the Inspector: the entity its path reaches, or what is missing.
    pub fn sceneNotes(p: *const TimelinePlayer, w: *ecs.World, e: Entity, out: *scene.Notes) void {
        const an = w.resource(Anim) orelse return;
        if (p.asset.len == 0) return;
        const c = an.load(p.asset) catch {
            out.problem("{s}", .{an.message()});
            return;
        };
        const root = if (p.target.isNull()) e else p.target;
        for (c.tracks, 0..) |*track, i| {
            const r = walk(w, e, root, track.path);
            var buf: [400]u8 = undefined;
            switch (r) {
                .found => |f| out.info("track {d} {s}: {s}", .{ i, track.label, nameOf(w, f) }),
                .no_child => |m| out.problem("track {d} {s}: not found: {s}", .{ i, track.label, m.name }),
                .no_entity => |m| out.problem("track {d} {s}: not found: #{s}", .{ i, track.label, m.name }),
                .ambiguous => out.problem("track {d} {s}: {s}", .{ i, track.label, describe(w, r, &buf) }),
            }
        }
    }

    /// Path of the `.timeline` file, as the `source` of `install` finds it.
    asset: []const u8 = "",
    /// The entity the tracks change; none means the entity the player is on.
    target: Entity = Entity.null_entity,
    /// False pauses the timeline. It goes false by itself when a timeline that does not loop ends, and when
    /// the file or the entity of a track cannot be found.
    playing: bool = true,
    /// Start again from 0 at the end. A looping timeline never ends, so it sends no `timeline_done`.
    loop: bool = false,
    /// 1 is real time. Below 0 counts as 0.
    speed: f32 = 1,
    /// Seconds into the timeline.
    time: f64 = 0,
    /// The first step has run, so keys at time 0 have fired.
    begun: bool = false,
    bound: u32 = 0,

    pub fn play(p: *TimelinePlayer) void {
        p.playing = true;
    }

    pub fn pause(p: *TimelinePlayer) void {
        p.playing = false;
    }

    /// The paths of the tracks are resolved again on the next step.
    pub fn restart(p: *TimelinePlayer) void {
        p.bound = 0;
        p.time = 0;
        p.begun = false;
        p.playing = true;
    }

    /// Moves to `seconds` without firing the events in between.
    pub fn seek(p: *TimelinePlayer, seconds: f64) void {
        p.time = seconds;
        p.begun = true;
    }
};

pub const EventKind = enum {
    tween_done,
    /// A tween ended early: another tween took its field, `Anim.cancel` stopped it, or its target is gone.
    tween_cancelled,
    /// A delayed call reached its time. `tag` is its tag; `entity` is the call.
    call_done,
    call_cancelled,
    /// A tween of a loaded scene names a field that does not exist, or of the wrong kind.
    tween_failed,
    /// The last tween of a sequence or parallel group ended.
    group_done,
    timeline_event,
    /// A timeline that does not loop reached its end.
    timeline_done,
    /// A player's timeline could not be loaded. `name` is the message.
    timeline_failed,
    /// A sprite animator entered a frame that has an event key. `entity` and `target` are the animator's
    /// entity, `name` the key's name and `tag` the frame's position in its clip.
    sprite_frame_event,
    /// A `once` clip of a sprite animator ended. `name` is the clip.
    sprite_clip_done,
    /// A sprite animator's sheet could not be loaded. `name` is the message.
    sprite_failed,
    /// A clip of an `AnimGraph` passed one of its events. `entity` and `target` are the entity, `name`
    /// the event and `tag` the id of the clip node.
    graph_event,
};

pub const Event = struct {
    kind: EventKind,
    /// The tween or the player.
    entity: Entity,
    /// The entity that was animated.
    target: Entity,
    /// Event keys: their name. `tween_failed` and `timeline_failed`: the message.
    name: []const u8 = "",
    /// Tweens: the `tag`.
    tag: u32 = 0,
    /// Tweens: the group.
    group: u32 = 0,
};

/// Resource with the events of the last step. See the module header for who sees which tick's.
pub const AnimEvents = struct {
    list: std.ArrayList(Event) = .empty,

    pub fn all(self: *const AnimEvents) []const Event {
        return self.list.items;
    }

    pub fn deinit(self: *AnimEvents) void {
        self.list.deinit(gpa);
    }

    fn fire(events: *AnimEvents, o: struct { c: *const Compiled, e: Entity, target: Entity, lo: f64, hi: f64, eps: f64 }) void {
        for (o.c.events) |ev| {
            const t: f64 = ev.t;
            if (t <= o.hi + o.eps and !(t <= o.lo + o.eps)) push(events, .{ .kind = .timeline_event, .entity = o.e, .target = o.target, .name = ev.name });
        }
    }

    pub fn push(events: *AnimEvents, ev: Event) void {
        events.list.append(gpa, ev) catch @panic("oom");
    }
};

/// Steps that run one after another (`Anim.sequence`) or all at once (`Anim.parallel`). The
/// `group_done` event, with this `id` as its `group`, comes when the last of them ends.
pub const Group = struct {
    an: *Anim,
    cmd: *ecs.Commands,
    id: u32,
    sequential: bool,
    cursor: f64 = 0,

    /// Adds a step. On an error the steps added before it stay.
    pub fn tween(g: *Group, o: struct { target: Entity, path: []const u8, to: Value, seconds: f32, ease: Ease = .linear, delay: f32 = 0, tag: u32 = 0, unscaled: bool = false }) Error!void {
        const delay = if (g.sequential) o.delay + @as(f32, @floatCast(g.cursor)) else o.delay;
        try g.an.spawnTween(.{ .cmd = g.cmd, .target = o.target, .path = o.path, .to = o.to, .seconds = o.seconds, .ease = o.ease, .delay = delay, .tag = o.tag, .unscaled = o.unscaled, .group = g.id });
        if (g.sequential) g.cursor += @as(f64, o.delay) + o.seconds;
    }

    pub fn wait(g: *Group, seconds: f32) void {
        g.cursor += seconds;
    }
};

const CancelRequest = struct { target: Entity, slot: ?Slot, before: u32 = std.math.maxInt(u32) };
const Place = struct { target: Entity, path: []const u8, slot: Slot };
const CallCancel = struct { id: u32, tries: u8 = 0 };

pub const Anim = struct {
    world: *ecs.World,
    reg: *const scene.Registry,
    root: scene.data.Root = .source,
    store: scene.Store(Timeline),
    sheet_store: scene.Store(sprite_anim.SpriteSheet),
    atlas_store: scene.Store(sprite_anim.Atlas),
    graph_store: scene.Store(graph.Graph),
    graphs: std.ArrayList(*const graph.Compiled) = .empty,
    graph_by_path: std.StringHashMapUnmanaged(u32) = .empty,
    pose_sources: std.ArrayList(graph.NamedSource) = .empty,
    sheets: std.ArrayList(*const sprite_anim.Compiled) = .empty,
    sheet_by_path: std.StringHashMapUnmanaged(u32) = .empty,
    sprite_items: std.ArrayList(sprite_anim.Item) = .empty,
    arena: std.heap.ArenaAllocator,
    compiled: std.ArrayList(*const Compiled) = .empty,
    by_path: std.StringHashMapUnmanaged(u32) = .empty,
    failed: std.StringHashMapUnmanaged(Failure) = .empty,
    bindings: std.AutoHashMapUnmanaged(Entity.Bits, []Entity) = .empty,
    interned: std.StringHashMapUnmanaged(void) = .empty,
    cancels: std.ArrayList(CancelRequest) = .empty,
    call_cancels: std.ArrayList(CallCancel) = .empty,
    call_items: std.ArrayList(CallItem) = .empty,
    next_call: u32 = 1,
    steps: u32 = 0,
    stepped: bool = false,
    step_dt: f32 = 0,
    step_real: f32 = 0,
    prev_dt: f32 = 0,
    prev_real: f32 = 0,
    items: std.ArrayList(Item) = .empty,
    players: std.ArrayList(PlayerItem) = .empty,
    next_seq: u32 = 1,
    next_group: u32 = 1,
    /// The message of the last error a call of this resource returned.
    diag: scene.Diag = .{},

    const Failure = struct { err: Error, message: []const u8 };
    const Item = struct { e: Entity, t: *Tween, ended: bool = false, fresh: bool = false };
    const PlayerItem = struct { e: Entity, p: *TimelinePlayer };
    const CallItem = struct { e: Entity, c: *DelayedCall, ended: bool = false };

    fn init(world: *ecs.World, reg: *const scene.Registry, source: scene.Source) Anim {
        return .{ .world = world, .reg = reg, .store = scene.Store(Timeline).init(gpa, source), .sheet_store = scene.Store(sprite_anim.SpriteSheet).init(gpa, source), .atlas_store = scene.Store(sprite_anim.Atlas).init(gpa, source), .graph_store = scene.Store(graph.Graph).init(gpa, source), .arena = .init(gpa) };
    }

    pub fn deinit(an: *Anim) void {
        an.store.deinit();
        an.sheet_store.deinit();
        an.atlas_store.deinit();
        an.graph_store.deinit();
        an.graphs.deinit(gpa);
        an.graph_by_path.deinit(gpa);
        an.pose_sources.deinit(gpa);
        an.sheets.deinit(gpa);
        an.sheet_by_path.deinit(gpa);
        an.sprite_items.deinit(gpa);
        an.arena.deinit();
        an.compiled.deinit(gpa);
        an.by_path.deinit(gpa);
        an.failed.deinit(gpa);
        var bi = an.bindings.valueIterator();
        while (bi.next()) |v| gpa.free(v.*);
        an.bindings.deinit(gpa);
        an.interned.deinit(gpa);
        an.cancels.deinit(gpa);
        an.call_cancels.deinit(gpa);
        an.call_items.deinit(gpa);
        an.items.deinit(gpa);
        an.players.deinit(gpa);
    }

    pub fn message(an: *const Anim) []const u8 {
        return an.diag.message();
    }

    pub fn intern(an: *Anim, s: []const u8) []const u8 {
        if (an.interned.getKey(s)) |k| return k;
        const copy = an.arena.allocator().dupe(u8, s) catch @panic("oom");
        an.interned.put(gpa, copy, {}) catch @panic("oom");
        return copy;
    }

    fn buildTween(an: *Anim, o: struct { target: Entity, path: []const u8, to: Value, seconds: f32, ease: Ease = .linear, delay: f32 = 0, tag: u32 = 0, unscaled: bool = false, group: u32 }) Error!Tween {
        const at = try an.place(o.target, o.path);
        const v = try fit(at.slot, o.path, o.to, &an.diag);
        const seq = an.next_seq;
        an.next_seq += 1;
        return .{
            .target = at.target,
            .path = an.intern(at.path),
            .to = v,
            .duration = o.seconds,
            .delay = o.delay,
            .ease = o.ease,
            .tag = o.tag,
            .unscaled = o.unscaled,
            .born = an.born(),
            .group = o.group,
            .seq = seq,
            .bound = .{ .ok = true, .slot = at.slot },
        };
    }

    fn place(an: *Anim, target: Entity, path: []const u8) Error!Place {
        an.diag.reset();
        var at: Place = .{ .target = target, .path = path, .slot = .{} };
        if (path.len > 0 and path[0] == '#') {
            const dot = std.mem.findScalar(u8, path, '.') orelse {
                an.diag.print("anim: '{s}' needs a field after the entity, like #Lamp.PointLight3D.intensity", .{path});
                return error.UnknownField;
            };
            at.target = try an.find(target, path[0..dot]);
            at.path = path[dot + 1 ..];
        }
        at.slot = try value.resolve(an.reg, at.path, &an.diag);
        return at;
    }

    /// Writes `to` into the field `path` of `target` now. `path` and `to` are what `tween` takes. The tweens
    /// made before the call on that field end with `tween_cancelled` when the step next runs; a tween made
    /// after it starts from `to`. It fails where `check` does.
    pub fn set(an: *Anim, o: struct { target: Entity, path: []const u8, to: Value }) Error!void {
        const at = try an.place(o.target, o.path);
        const v = try fit(at.slot, o.path, o.to, &an.diag);
        const bytes = an.world.componentBytes(at.target, at.slot.comp) orelse return an.noComponent(o.path, at.path);
        at.slot.write(bytes, v);
        an.cancels.append(gpa, .{ .target = at.target, .slot = at.slot, .before = an.next_seq }) catch return error.OutOfMemory;
    }

    /// Whether `target` has a field `path` that takes `to`, the arguments of `tween` and `set`. A path that
    /// names nothing and a value of the wrong kind fail as they do in `tween`; a target without the
    /// component of the path is `error.NoComponent`. The message is in `an.diag`.
    pub fn check(an: *Anim, o: struct { target: Entity, path: []const u8, to: Value }) Error!void {
        const at = try an.place(o.target, o.path);
        _ = try fit(at.slot, o.path, o.to, &an.diag);
        if (!an.world.hasId(at.target, at.slot.comp)) return an.noComponent(o.path, at.path);
    }

    fn noComponent(an: *Anim, path: []const u8, field: []const u8) Error {
        an.diag.print("anim: '{s}': the entity has no {s}", .{ path, field[0 .. std.mem.findScalar(u8, field, '.') orelse field.len] });
        return error.NoComponent;
    }

    fn spawnTween(an: *Anim, o: struct { cmd: *ecs.Commands, target: Entity, path: []const u8, to: Value, seconds: f32, ease: Ease = .linear, delay: f32 = 0, tag: u32 = 0, unscaled: bool = false, group: u32 }) Error!void {
        const t = try an.buildTween(.{ .target = o.target, .path = o.path, .to = o.to, .seconds = o.seconds, .ease = o.ease, .delay = o.delay, .tag = o.tag, .unscaled = o.unscaled, .group = o.group });
        o.cmd.spawn(.{t});
    }

    /// Animates the field `path` (`Component.field`) of `target` to `to` over `seconds`. `to` is a
    /// float, an integer, a bool, a `Vec2`, `Vec3`, `Quat` or `Color`, the field's kind (an integer
    /// also fills a float field). A path that names nothing, or a value of the wrong kind, is an error
    /// now, with the message in `an.diag`. The tween is spawned through `cmd`, so it exists after the
    /// next sync point.
    pub fn tween(an: *Anim, o: struct { cmd: *ecs.Commands, target: Entity, path: []const u8, to: Value, seconds: f32, ease: Ease = .linear, delay: f32 = 0, tag: u32 = 0, unscaled: bool = false }) Error!void {
        try an.spawnTween(.{ .cmd = o.cmd, .target = o.target, .path = o.path, .to = o.to, .seconds = o.seconds, .ease = o.ease, .delay = o.delay, .tag = o.tag, .unscaled = o.unscaled, .group = 0 });
    }

    /// Sends `call_done` with `opts.tag` after `seconds`, and runs `opts.callback` if there is one. The call
    /// is spawned through `cmd`, and its time counts from the tick it was made in. The result is what `cancelCall` takes.
    pub fn after(an: *Anim, cmd: *ecs.Commands, seconds: f32, opts: CallOpts) u32 {
        const id = an.next_call;
        an.next_call += 1;
        cmd.spawn(.{DelayedCall{ .delay = seconds, .tag = opts.tag, .unscaled = opts.unscaled, .id = id, .born = an.born(), .callback = opts.callback }});
        return id;
    }

    fn born(an: *const Anim) u32 {
        return an.steps - @intFromBool(an.stepped) + 1;
    }

    /// Stops the delayed call `id` (what `after` returned): it does not run, and ends with `call_cancelled` when the step
    /// next runs. A call that has fired already is not affected.
    pub fn cancelCall(an: *Anim, id: u32) void {
        an.call_cancels.append(gpa, .{ .id = id }) catch @panic("oom");
    }

    /// Steps added to the result run one after another.
    pub fn sequence(an: *Anim, cmd: *ecs.Commands) Group {
        const id = an.next_group;
        an.next_group += 1;
        return .{ .an = an, .cmd = cmd, .id = id, .sequential = true };
    }

    /// Steps added to the result run at the same time.
    pub fn parallel(an: *Anim, cmd: *ecs.Commands) Group {
        const id = an.next_group;
        an.next_group += 1;
        return .{ .an = an, .cmd = cmd, .id = id, .sequential = false };
    }

    /// The entity `path` names. `#Name` is the entity called `Name` in the scope of `scope_entity`, and
    /// `#Name/child/grandchild` goes down through `ChildOf` from it; any other path goes down from
    /// `scope_entity` itself. The scope is the prefab instance `scope_entity` belongs to, or, when it is
    /// in none, the scene load it came from: every entity of that `scene.Scenes.load` that is not inside a
    /// prefab instance. A name that nothing or two entities have is `error.NotFound` or `error.Ambiguous`, with the message in `an.message()`.
    pub fn find(an: *Anim, scope_entity: Entity, path: []const u8) Error!Entity {
        an.diag.reset();
        const r = walk(an.world, scope_entity, scope_entity, path);
        switch (r) {
            .found => |f| return f,
            else => {
                var buf: [400]u8 = undefined;
                an.diag.print("anim: '{s}': {s}", .{ path, describe(an.world, r, &buf) });
                return if (r == .ambiguous) error.Ambiguous else error.NotFound;
            },
        }
    }

    /// Stops the tweens on `target`'s field `path`, or on all its fields when `path` is null. They end
    /// with `tween_cancelled` when the step next runs. The field keeps the value it has.
    pub fn cancel(an: *Anim, target: Entity, path: ?[]const u8) Error!void {
        var slot: ?Slot = null;
        if (path) |p| {
            an.diag.reset();
            slot = try value.resolve(an.reg, p, &an.diag);
        }
        an.cancels.append(gpa, .{ .target = target, .slot = slot }) catch return error.OutOfMemory;
    }

    fn recordFailure(an: *Anim, path: []const u8, err: Error) void {
        if (err == error.OutOfMemory) return log.err("anim: {s}: {s}\n", .{ path, @errorName(err) });
        const text = an.intern(if (an.diag.len > 0) an.diag.message() else @errorName(err));
        log.err("{s}\n", .{text});
        an.failed.put(gpa, an.intern(path), .{ .err = err, .message = text }) catch @panic("oom");
    }

    fn recallFailure(an: *Anim, path: []const u8) ?Error {
        const f = an.failed.get(path) orelse return null;
        an.diag.reset();
        an.diag.print("{s}", .{f.message});
        return f.err;
    }

    /// Forgets the files that failed to load: the next use of each reads it again and logs again
    /// if it still fails. Call it when files may have changed. A failure from running out of memory is
    /// not remembered.
    pub fn forgetFailures(an: *Anim) void {
        an.failed.clearRetainingCapacity();
    }

    /// Loads, checks and keeps a `.timeline` file. A file that is missing, does not parse, names a
    /// field that is not there or has a key of the wrong kind is an error, with the message in
    /// `an.diag`, which is also logged once. A failure is remembered until `forgetFailures`.
    pub fn load(an: *Anim, path: []const u8) Error!*const Compiled {
        if (an.by_path.get(path)) |i| return an.compiled.items[i];
        if (an.recallFailure(path)) |err| return err;
        return an.readTimeline(path) catch |err| {
            an.recordFailure(path, err);
            return err;
        };
    }

    fn readTimeline(an: *Anim, path: []const u8) Error!*const Compiled {
        an.diag.reset();
        const tl = an.store.get(path, &an.diag) catch |err| switch (err) {
            error.FileNotFound => return error.FileNotFound,
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidTimeline,
        };
        const c = try timeline.compile(an.arena.allocator(), an.reg, path, tl, &an.diag);
        try an.compiled.append(gpa, c);
        try an.by_path.put(gpa, c.path, @intCast(an.compiled.items.len - 1));
        return c;
    }

    /// The data files of this resource that the editor treats as known asset kinds: `.timeline`,
    /// `.animgraph` and `.anim2d`. Each set reads through the store the runtime loads that kind from, so
    /// the Inspector and the asset picker find what the runtime finds. They are listed by the picker and
    /// accepted by it, and not opened for field editing.
    pub fn dataSets(an: *Anim) [3]scene.DataSet {
        var timelines = an.store.dataSet("timeline", data_files.timeline);
        timelines.edit = false;
        timelines.root = an.root;
        var graphs = an.graph_store.dataSet("animgraph", data_files.animgraph);
        graphs.edit = false;
        graphs.root = an.root;
        var sheets = an.sheet_store.dataSet("anim2d", data_files.anim2d);
        sheets.edit = false;
        sheets.root = an.root;
        return .{ timelines, graphs, sheets };
    }

    /// Loads, checks and keeps an `.animgraph` file (`graph.zig`). A file that is missing, does not parse
    /// or does not hold together is an error, with the message in `an.diag`, which is also logged once.
    /// A failure is remembered until `forgetFailures`. The result is the same pointer on every call for
    /// a path.
    pub fn loadGraph(an: *Anim, path: []const u8) Error!*const graph.Compiled {
        if (an.graph_by_path.get(path)) |i| return an.graphs.items[i];
        if (an.recallFailure(path)) |err| return err;
        return an.readGraph(path) catch |err| {
            an.recordFailure(path, err);
            return err;
        };
    }

    fn readGraph(an: *Anim, path: []const u8) Error!*const graph.Compiled {
        an.diag.reset();
        const g = an.graph_store.get(path, &an.diag) catch |err| switch (err) {
            error.FileNotFound => return error.FileNotFound,
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidGraph,
        };
        const c = try graph.compile(an.arena.allocator(), path, g, &an.diag);
        try an.graphs.append(gpa, c);
        try an.graph_by_path.put(gpa, c.path, @intCast(an.graphs.items.len - 1));
        return c;
    }

    /// Makes `source` the pose of the `pose_source` nodes that name `name`. Call before the graph is first
    /// used on a model.
    pub fn addPoseSource(an: *Anim, name: []const u8, source: graph.PoseSource) Error!void {
        try an.pose_sources.append(gpa, .{ .name = an.intern(name), .source = source });
    }

    /// Loads, checks and keeps a `.anim2d` file (`sprite_anim.zig`). A file that is missing, does not
    /// parse or does not fit its frames is an error, with the message in `an.diag`, which is also
    /// logged once. A failure is remembered until `forgetFailures`.
    pub fn loadSheet(an: *Anim, path: []const u8) Error!*const sprite_anim.Compiled {
        if (an.sheet_by_path.get(path)) |i| return an.sheets.items[i];
        if (an.recallFailure(path)) |err| return err;
        return an.readSheet(path) catch |err| {
            an.recordFailure(path, err);
            return err;
        };
    }

    fn readSheet(an: *Anim, path: []const u8) Error!*const sprite_anim.Compiled {
        an.diag.reset();
        const sh = an.sheet_store.get(path, &an.diag) catch |err| switch (err) {
            error.FileNotFound => return error.FileNotFound,
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidSheet,
        };
        var atlas: ?*const sprite_anim.Atlas = null;
        if (sh.atlas.len != 0) {
            atlas = an.atlas_store.get(sh.atlas, &an.diag) catch |err| switch (err) {
                error.FileNotFound => {
                    an.diag.print("{s}: error: the atlas '{s}' is not there (a build step makes it)", .{ path, sh.atlas });
                    return error.FileNotFound;
                },
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.InvalidSheet,
            };
        }
        const c = try sprite_anim.compile(an.arena.allocator(), path, sh, atlas, &an.diag);
        try an.sheets.append(gpa, c);
        try an.sheet_by_path.put(gpa, c.path, @intCast(an.sheets.items.len - 1));
        return c;
    }
};

pub const Config = struct {
    /// The registry the game loads scenes with. It resolves every path and must outlive the world.
    registry: *const scene.Registry,
    source: scene.Source = scene.Source.none,
    /// Where the files of `source` are on disk, for the editor, which lists them there and saves an
    /// animation graph there: below the game's source folder, or below the asset folder.
    root: scene.data.Root = .source,
};

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ Tween, DelayedCall, TimelinePlayer, AnimGraph, SpriteAnimator2D };

/// Adds the `Anim` and `AnimEvents` resources and the step system (`.update`, set `.anim`, before `.skeleton`), and in
/// `.render_extract` shows the frame of the sprite animators spawned after the step. Calling it again does nothing.
pub fn install(w: *ecs.World, cfg: Config) void {
    if (!w.firstInstall(@This())) return;
    w.insertResource(Anim.init(w, cfg.registry, cfg.source));
    w.resource(Anim).?.root = cfg.root;
    w.insertResource(AnimEvents{});
    const picks = scene.pick.Table.of(w);
    picks.register(.field_path, "", listFieldPaths);
    sprite_anim.registerPicks(picks);
    w.configureSet(.update, .anim, .{ .before = &.{.skeleton} });
    w.configureSet(.update, .react, .{ .after = &.{ .anim, .skeleton } });
    w.addSystemWith(.update, .{ .set = .anim, .name = "anim", .timed = true }, step);
    w.addSystemWith(.render_extract, .{ .set = .anim, .name = "anim_show_spawned", .timed = true }, sprite_anim.showSpawned);
    w.addSystemWith(.render_extract, .{ .set = .anim, .name = "anim_tick_end", .timed = true }, endTick);
}

fn endTick(w: *ecs.World) void {
    const an = w.resource(Anim) orelse return;
    an.stepped = false;
}

fn step(w: *ecs.World) void {
    const an = w.resource(Anim) orelse return;
    an.stepped = true;
    an.steps += 1;
    an.prev_dt = an.step_dt;
    an.prev_real = an.step_real;
    an.step_dt = w.dt;
    an.step_real = w.real_dt;
    const events = w.resource(AnimEvents).?;
    events.list.clearRetainingCapacity();
    const dt: f64 = w.dt;
    const real: f64 = w.real_dt;
    stepTweens(w, an, events, dt, real);
    stepCalls(w, an, events, dt, real);
    if (dt > 0) stepPlayers(w, an, events, dt);
    sprite_anim.stepAnimators(w, an, events, dt);
    graph.collectEvents(w, events, pushGraphEvent);
}

fn pushGraphEvent(events: *AnimEvents, ent: Entity, f: graph.Fired) void {
    (events).push(.{ .kind = .graph_event, .entity = ent, .target = ent, .name = f.name, .tag = f.clip_node });
}

fn lessItem(_: void, a: Anim.Item, b: Anim.Item) bool {
    if (a.t.seq != b.t.seq) return a.t.seq < b.t.seq;
    return a.e.toBits() < b.e.toBits();
}

fn end(w: *ecs.World, events: *AnimEvents, it: *Anim.Item, kind: EventKind) void {
    it.ended = true;
    (events).push(.{ .kind = kind, .entity = it.e, .target = it.t.target, .tag = it.t.tag, .group = it.t.group });
    var cmd = w.commands();
    cmd.destroy(it.e);
}

fn sameField(a: *const Tween, b: *const Tween) bool {
    return a.target.toBits() == b.target.toBits() and a.bound.slot.comp == b.bound.slot.comp and a.bound.slot.offset == b.bound.slot.offset;
}

fn bindTween(an: *Anim, t: *Tween) bool {
    if (t.bound.ok) return true;
    an.diag.reset();
    const slot = value.resolve(an.reg, t.path, &an.diag) catch return false;
    const to = fit(slot, t.path, t.to, &an.diag) catch return false;
    const from = t.from.coerce(slot.kind) orelse if (t.state == .waiting) Value.zero(slot.kind) else {
        an.diag.print("anim: '{s}' is a {s} field, but the tween runs from a {s}", .{ t.path, @tagName(slot.kind), @tagName(t.from.kind()) });
        return false;
    };
    t.to = to;
    t.from = from;
    t.bound = .{ .ok = true, .slot = slot };
    return true;
}

fn stepOf(unscaled: bool, dt: f64, real: f64) f64 {
    return if (unscaled) real else dt;
}

fn stepTweens(w: *ecs.World, an: *Anim, events: *AnimEvents, dt: f64, real: f64) void {
    an.items.clearRetainingCapacity();
    var q = w.query(.{*Tween}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(Tween)) |e, *t| {
            if (t.born != 0) {
                if (an.steps > t.born) t.elapsed += if (t.unscaled) an.prev_real else an.prev_dt;
                t.born = 0;
            }
            an.items.append(gpa, .{ .e = e, .t = t }) catch @panic("oom");
            if (t.seq >= an.next_seq) an.next_seq = t.seq + 1;
            if (t.group >= an.next_group) an.next_group = t.group + 1;
        }
    }
    const items = an.items.items;
    std.mem.sort(Anim.Item, items, {}, lessItem);

    for (items) |*it| {
        if (!bindTween(an, it.t)) {
            end(w, events, it, .tween_failed);
            events.list.items[events.list.items.len - 1].name = an.intern(an.diag.message());
        }
    }

    for (an.cancels.items) |req| {
        for (items) |*it| {
            if (it.ended or it.t.target.toBits() != req.target.toBits() or it.t.seq >= req.before) continue;
            if (req.slot) |s| if (it.t.bound.slot.comp != s.comp or it.t.bound.slot.offset != s.offset) continue;
            end(w, events, it, .tween_cancelled);
        }
    }
    an.cancels.clearRetainingCapacity();

    if (dt <= 0 and real <= 0) return;

    for (items) |*it| {
        if (it.ended or it.t.state != .running) continue;
        const step_dt = stepOf(it.t.unscaled, dt, real);
        if (step_dt <= 0) continue;
        const eps = step_dt * 1e-3;
        it.t.elapsed += step_dt;
        if (finishing(it.t, eps)) apply(w, events, it, eps);
    }
    for (items) |*it| {
        if (it.ended or it.t.state != .waiting) continue;
        const t = it.t;
        const step_dt = stepOf(t.unscaled, dt, real);
        if (step_dt <= 0) continue;
        const eps = step_dt * 1e-3;
        t.elapsed += step_dt;
        if (t.elapsed + eps < t.delay) continue;
        const bytes = w.componentBytes(t.target, t.bound.slot.comp) orelse {
            end(w, events, it, .tween_cancelled);
            continue;
        };
        t.from = t.bound.slot.read(bytes);
        for (items) |*other| {
            if (other == it or other.ended or other.t.state != .running) continue;
            if (sameField(other.t, t)) end(w, events, other, .tween_cancelled);
        }
        t.state = .running;
        it.fresh = true;
        apply(w, events, it, eps);
    }
    for (items) |*it| {
        if (it.ended or it.fresh) continue;
        const step_dt = stepOf(it.t.unscaled, dt, real);
        if (step_dt <= 0) continue;
        if (it.t.state == .running) apply(w, events, it, step_dt * 1e-3);
    }

    for (items, 0..) |*it, i| {
        if (!it.ended or it.t.group == 0) continue;
        const g = it.t.group;
        var again = false;
        for (items[0..i]) |*o| if (o.ended and o.t.group == g) {
            again = true;
        };
        if (again) continue;
        var alive = false;
        for (items) |*o| if (!o.ended and o.t.group == g) {
            alive = true;
        };
        if (!alive) (events).push(.{ .kind = .group_done, .entity = it.e, .target = it.t.target, .tag = it.t.tag, .group = g });
    }
}

fn lessCall(_: void, a: Anim.CallItem, b: Anim.CallItem) bool {
    if (a.c.id != b.c.id) return a.c.id < b.c.id;
    return a.e.toBits() < b.e.toBits();
}

fn madeBefore(w: *ecs.World, a: Anim.CallItem, b: Anim.CallItem) bool {
    return w.spawnOrder(a.e) < w.spawnOrder(b.e);
}

fn endCall(w: *ecs.World, events: *AnimEvents, it: *Anim.CallItem, kind: EventKind) void {
    it.ended = true;
    (events).push(.{ .kind = kind, .entity = it.e, .target = Entity.null_entity, .tag = it.c.tag });
    var cmd = w.commands();
    cmd.destroy(it.e);
}

fn stepCalls(w: *ecs.World, an: *Anim, events: *AnimEvents, dt: f64, real: f64) void {
    an.call_items.clearRetainingCapacity();
    var q = w.query(.{*DelayedCall}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(DelayedCall)) |e, *c| {
            if (c.born != 0) {
                if (an.steps > c.born) c.elapsed += if (c.unscaled) an.prev_real else an.prev_dt;
                c.born = 0;
            }
            an.call_items.append(gpa, .{ .e = e, .c = c }) catch @panic("oom");
            if (c.id >= an.next_call) an.next_call = c.id + 1;
        }
    }
    const items = an.call_items.items;
    std.mem.sort(Anim.CallItem, items, w, madeBefore);
    for (items) |*it| {
        if (it.c.id != 0) continue;
        it.c.id = an.next_call;
        an.next_call += 1;
    }
    std.mem.sort(Anim.CallItem, items, {}, lessCall);

    var kept: usize = 0;
    for (an.call_cancels.items) |req| {
        var found = false;
        for (items) |*it| {
            if (it.ended or it.c.id != req.id) continue;
            endCall(w, events, it, .call_cancelled);
            found = true;
        }
        if (!found and req.tries == 0) {
            an.call_cancels.items[kept] = .{ .id = req.id, .tries = 1 };
            kept += 1;
        }
    }
    an.call_cancels.shrinkRetainingCapacity(kept);

    for (items) |*it| {
        if (it.ended) continue;
        const step_dt = stepOf(it.c.unscaled, dt, real);
        if (step_dt <= 0) continue;
        it.c.elapsed += step_dt;
        if (it.c.elapsed + step_dt * 1e-3 < it.c.delay) continue;
        endCall(w, events, it, .call_done);
        if (it.c.callback) |cb| cb.f(cb.ctx, it.c.tag);
    }
}

fn finishing(t: *const Tween, eps: f64) bool {
    return t.duration <= 0 or t.elapsed - t.delay + eps >= t.duration;
}

fn apply(w: *ecs.World, events: *AnimEvents, it: *Anim.Item, eps: f64) void {
    const t = it.t;
    const bytes = w.componentBytes(t.target, t.bound.slot.comp) orelse {
        end(w, events, it, .tween_cancelled);
        return;
    };
    var run = t.elapsed - t.delay;
    if (run < eps) run = 0;
    const dur: f64 = t.duration;
    if (dur <= 0 or run + eps >= dur) {
        t.bound.slot.write(bytes, t.to);
        end(w, events, it, .tween_done);
        return;
    }
    const u: f32 = @floatCast(run / dur);
    t.bound.slot.write(bytes, value.mix(t.from, t.to, t.ease.apply(u)));
}

fn stepPlayers(w: *ecs.World, an: *Anim, events: *AnimEvents, dt: f64) void {
    an.players.clearRetainingCapacity();
    var q = w.query(.{*TimelinePlayer}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(TimelinePlayer)) |e, *p| an.players.append(gpa, .{ .e = e, .p = p }) catch @panic("oom");
    }
    std.mem.sort(Anim.PlayerItem, an.players.items, {}, struct {
        fn less(_: void, a: Anim.PlayerItem, b: Anim.PlayerItem) bool {
            return a.e.toBits() < b.e.toBits();
        }
    }.less);
    for (an.players.items) |pi| stepPlayer(.{ .w = w, .an = an, .events = events, .e = pi.e, .p = pi.p, .dt = dt });
}

fn stepPlayer(o: struct { w: *ecs.World, an: *Anim, events: *AnimEvents, e: Entity, p: *TimelinePlayer, dt: f64 }) void {
    if (!o.p.playing) return;
    const speed: f64 = @max(o.p.speed, 0);
    if (speed == 0) return;
    const c = bindPlayer(o.w, o.an, o.events, o.e, o.p) orelse return;
    const eps = o.dt * 1e-3;
    const target = if (o.p.target.isNull()) o.e else o.p.target;
    const length: f64 = c.duration;
    var lo: f64 = if (o.p.begun) o.p.time else -std.math.inf(f64);
    var now = o.p.time + o.dt * speed;
    var finished = false;
    while (now + eps >= length) {
        (o.events).fire(.{ .c = c, .e = o.e, .target = target, .lo = lo, .hi = length, .eps = eps });
        if (o.p.loop and length > 0) {
            now = @max(now - length, 0);
            lo = -std.math.inf(f64);
        } else {
            now = length;
            finished = true;
            break;
        }
    }
    if (!finished) (o.events).fire(.{ .c = c, .e = o.e, .target = target, .lo = lo, .hi = now, .eps = eps });
    o.p.time = now;
    o.p.begun = true;
    const at: f32 = @floatCast(now);
    for (c.tracks, o.an.bindings.get(o.e.toBits()).?) |*track, te| {
        const bytes = o.w.componentBytes(te, track.slot.comp) orelse continue;
        track.slot.write(bytes, timeline.sample(track, at));
    }
    if (finished) {
        o.p.playing = false;
        (o.events).push(.{ .kind = .timeline_done, .entity = o.e, .target = target });
    }
}

const Walk = union(enum) {
    found: Entity,
    no_child: struct { name: []const u8, parent: Entity },
    no_entity: struct { name: []const u8, scope: ?Entity },
    ambiguous: struct { name: []const u8, scope: ?Entity, count: usize, first: [2]Entity },
};

fn nameOf(w: *ecs.World, e: Entity) []const u8 {
    return if (w.get(scene.Name, e)) |n| n.str else "<unnamed>";
}

fn childNamed(w: *ecs.World, parent: Entity, name: []const u8) ?Entity {
    var best: ?Entity = null;
    var best_id: u32 = std.math.maxInt(u32);
    var q = w.query(.{ tr.ChildOf, scene.Name, ?scene.SceneId }).chunks();
    while (q.next()) |ch| {
        const ids = ch.slice(scene.SceneId);
        for (ch.entities(), ch.slice(tr.ChildOf), ch.slice(scene.Name), 0..) |ent, co, nm, i| {
            if (co.parent.toBits() != parent.toBits() or !std.mem.eql(u8, nm.str, name)) continue;
            const id: u32 = if (ids.len != 0) ids[i].id else std.math.maxInt(u32);
            const better = if (best) |b| id < best_id or (id == best_id and ent.toBits() < b.toBits()) else true;
            if (better) {
                best = ent;
                best_id = id;
            }
        }
    }
    return best;
}

fn scopeOf(w: *ecs.World, e: Entity) ?Entity {
    if (w.get(scene.PrefabChild, e)) |pc| return pc.root;
    if (w.has(scene.PrefabLink, e)) return e;
    return null;
}

fn firstBy(id_a: u32, bits_a: Entity.Bits, id_b: u32, bits_b: Entity.Bits) bool {
    return id_a < id_b or (id_a == id_b and bits_a < bits_b);
}

fn scopeNumber(w: *ecs.World, e: Entity) u32 {
    return if (w.get(scene.SceneId, e)) |s| s.scope else 0;
}

fn entityNamed(w: *ecs.World, scope: ?Entity, owner: u32, name: []const u8) Walk {
    var count: usize = 0;
    var best: [2]Entity = .{ Entity.null_entity, Entity.null_entity };
    var best_id: [2]u32 = .{ std.math.maxInt(u32), std.math.maxInt(u32) };
    var q = w.query(.{ scene.Name, ?scene.SceneId, ?scene.PrefabChild }).chunks();
    while (q.next()) |ch| {
        const ids = ch.slice(scene.SceneId);
        const kids = ch.slice(scene.PrefabChild);
        for (ch.entities(), ch.slice(scene.Name), 0..) |ent, nm, i| {
            if (!std.mem.eql(u8, nm.str, name)) continue;
            const inside = if (scope) |sc| ent.toBits() == sc.toBits() or (kids.len != 0 and kids[i].root.toBits() == sc.toBits()) else kids.len == 0 and (if (ids.len != 0) ids[i].scope else 0) == owner;
            if (!inside) continue;
            count += 1;
            const id: u32 = if (ids.len != 0) ids[i].id else std.math.maxInt(u32);
            if (best[0].isNull() or firstBy(id, ent.toBits(), best_id[0], best[0].toBits())) {
                best[1] = best[0];
                best_id[1] = best_id[0];
                best[0] = ent;
                best_id[0] = id;
            } else if (best[1].isNull() or firstBy(id, ent.toBits(), best_id[1], best[1].toBits())) {
                best[1] = ent;
                best_id[1] = id;
            }
        }
    }
    if (count == 0) return .{ .no_entity = .{ .name = name, .scope = scope } };
    if (count > 1) return .{ .ambiguous = .{ .name = name, .scope = scope, .count = count, .first = best } };
    return .{ .found = best[0] };
}

fn walk(w: *ecs.World, scope_entity: Entity, root: Entity, path: []const u8) Walk {
    var cur = root;
    var rest = path;
    if (path.len > 0 and path[0] == '#') {
        const slash = std.mem.findScalar(u8, path, '/') orelse path.len;
        const r = entityNamed(w, scopeOf(w, scope_entity), scopeNumber(w, scope_entity), path[1..slash]);
        if (r != .found) return r;
        cur = r.found;
        rest = if (slash < path.len) path[slash + 1 ..] else "";
    }
    var it = std.mem.splitScalar(u8, rest, '/');
    while (it.next()) |seg| {
        if (seg.len == 0) continue;
        cur = childNamed(w, cur, seg) orelse return .{ .no_child = .{ .name = seg, .parent = cur } };
    }
    return .{ .found = cur };
}

fn describeEntity(w: *ecs.World, out: *std.Io.Writer, e: Entity) void {
    if (w.get(scene.SceneId, e)) |sid| fixed_text.print(out, "scene id {d}", .{sid.id}) else fixed_text.print(out, "no scene id", .{});
    if (w.get(tr.ChildOf, e)) |co| {
        if (!co.parent.isNull()) {
            fixed_text.print(out, " (parent '{s}')", .{nameOf(w, co.parent)});
            return;
        }
    }
    fixed_text.print(out, " (no parent)", .{});
}

fn describe(w: *ecs.World, r: Walk, buf: []u8) []const u8 {
    var out = std.Io.Writer.fixed(buf);
    switch (r) {
        .found => {},
        .no_child => |m| fixed_text.print(&out, "no child '{s}' under '{s}'", .{ m.name, nameOf(w, m.parent) }),
        .no_entity => |m| fixed_text.print(&out, "no entity called '{s}' in this {s}", .{ m.name, if (m.scope == null) "scene" else "prefab instance" }),
        .ambiguous => |m| {
            fixed_text.print(&out, "'{s}' is called by {d} entities in this {s}: ", .{ m.name, m.count, if (m.scope == null) "scene" else "prefab instance" });
            describeEntity(w, &out, m.first[0]);
            fixed_text.print(&out, " and ", .{});
            describeEntity(w, &out, m.first[1]);
            if (m.count > 2) fixed_text.print(&out, " and {d} more", .{m.count - 2});
        },
    }
    return out.buffered();
}

fn bindPlayer(w: *ecs.World, an: *Anim, events: *AnimEvents, e: Entity, p: *TimelinePlayer) ?*const Compiled {
    if (p.bound != 0 and an.bindings.contains(e.toBits())) {
        const c = an.compiled.items[p.bound - 1];
        if (std.mem.eql(u8, c.path, p.asset)) return c;
    }
    const c = an.load(p.asset) catch {
        p.playing = false;
        (events).push(.{ .kind = .timeline_failed, .entity = e, .target = p.target, .name = an.intern(an.diag.message()) });
        return null;
    };
    const root = if (p.target.isNull()) e else p.target;
    const ents = gpa.alloc(Entity, c.tracks.len) catch @panic("oom");
    for (c.tracks, ents, 0..) |*track, *out, i| {
        const r = walk(w, e, root, track.path);
        if (r == .found) {
            out.* = r.found;
            continue;
        }
        gpa.free(ents);
        p.playing = false;
        var why: [400]u8 = undefined;
        var buf: [560]u8 = undefined;
        const msg = std.mem.print(&buf, "{s}: track {d} ({s}): {s}", .{ c.path, i, track.label, describe(w, r, &why) }) catch buf[0..];
        (events).push(.{ .kind = .timeline_failed, .entity = e, .target = p.target, .name = an.intern(msg) });
        return null;
    }
    if (an.bindings.fetchPut(gpa, e.toBits(), ents) catch @panic("oom")) |old| gpa.free(old.value);
    p.bound = an.by_path.get(c.path).? + 1;
    return c;
}
