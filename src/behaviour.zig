//! Rules a scene file holds as components, so the editor writes them and changing one needs no rebuild.
//! `OnTouch` runs a list of actions when another entity starts to touch its own.
//!
//!     behaviour.install(world, .{ .prefabs = ctx.prefabs });
//!
//!     _ = world.spawn(.{
//!         Transform2D{ .pos = at },
//!         physics2d.Body2D{ .kind = .static },
//!         L.Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
//!         behaviour.OnTouch{ .other_has = scene.nameOf(Player), .actions = .init(&.{.{ .destroy = .{} }}) },
//!     });
//!
//! In a scene or prefab file the same rule is
//! `.OnTouch = .{ .other_has = "Player", .actions = .{ .{ .destroy = .{} } } }`.
//!
//! Every action but `change_scene` names its entity: the entity of the rule, which is the default, the other
//! one or an entity of the scene. An action can also change a field, play a timeline or play a sprite clip.
//! Those go through `anim`, so the game calls `anim.install`:
//!
//!     behaviour.OnTouch{ .actions = .init(&.{
//!         .{ .tween = .{ .target = .entity, .entity = door, .path = "Transform2D.pos.y", .to = .of(-64), .seconds = 0.5, .ease = .out_quad } },
//!         .{ .play_clip = .{ .clip = "pressed" } },
//!     }) }
//!
//! `spawn` makes a prefab where its entity is, `play_sound` plays a sound file once and `change_scene` changes
//! to another scene file once the tick is over:
//!
//!     behaviour.OnTouch{ .actions = .init(&.{
//!         .{ .spawn = .{ .prefab = "prefabs/puff.scene" } },
//!         .{ .play_sound = .{ .sound = "sfx/goal.wav" } },
//!         .{ .change_scene = .{ .scene = "scenes/level2.scene" } },
//!     }) }
//!
//! The physics raises the touch: the entity needs a body and a collider, and its layer has to touch the
//! other's. `physics2d.Event` and `physics3d.Event` say which pairs raise events.
const anim = @import("anim/anim.zig");
const audio = @import("audio.zig");
const ecs = @import("ecs/ecs.zig");
const m = @import("math.zig");
const m3 = @import("math3d.zig");
const pick = @import("scene/pick.zig");
const reflect = @import("scene/reflect.zig");
const registry = @import("scene/registry.zig");
const report = @import("report.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const transform = @import("transform.zig");

const Entity = ecs.Entity;

/// The entity an action changes: the entity of the rule, the one that touched it, or the entity the
/// action's `entity` field holds.
pub const Target = enum { self, other, entity };

/// Destroys the target at the end of the phase.
pub const Destroy = struct {
    pub const scene_hints = .{
        .entity = .{ .pick = .{ .entity_with = .{} }, .when = .{ .target = .{.entity} } },
    };

    target: Target = .self,
    /// With `.target = .entity`: an entity of the scene. A scene file holds its id.
    entity: Entity = Entity.null_entity,

    fn run(a: *const Destroy, t: *Touch) void {
        const e = t.entityOf(.{ .target = a.target, .entity = a.entity, .action = "destroy" }) orelse return;
        var cmd = t.w.commands();
        cmd.destroy(e);
    }
};

/// Writes a value into a field. A tween that runs on the field is cancelled.
pub const Set = struct {
    pub const scene_hints = .{
        .entity = .{ .pick = .{ .entity_with = .{ .named_by = "path" } }, .when = .{ .target = .{.entity} } },
        .path = .{ .pick = .{ .field_path = .{ .target = "entity", .value = "to", .who = "target" } }, .reported = true },
        .to = .{ .pick = .{ .field_path = .{ .path = "path" } }, .reported = true },
    };

    target: Target = .self,
    /// With `.target = .entity`: an entity of the scene. A scene file holds its id.
    entity: Entity = Entity.null_entity,
    /// `Component.field`, as `anim.Tween.path` names it.
    path: []const u8 = "",
    /// Its kind must match the field's, except that an int fits a float field.
    to: anim.Value = .{ .float = 0 },

    fn run(a: *const Set, t: *Touch) void {
        const an = t.animOf("set") orelse return;
        const e = t.entityOf(.{ .target = a.target, .entity = a.entity, .action = "set" }) orelse return;
        an.set(.{ .target = e, .path = a.path, .to = a.to }) catch t.fail("set", an.message());
    }
};

/// Starts a tween of a field from the value it has to `to`. It takes the field over from a tween that
/// runs on it, as every tween does.
pub const TweenTo = struct {
    pub const scene_hints = Set.scene_hints;

    target: Target = .self,
    /// With `.target = .entity`: an entity of the scene. A scene file holds its id.
    entity: Entity = Entity.null_entity,
    /// `Component.field`, as `anim.Tween.path` names it.
    path: []const u8 = "",
    /// Its kind must match the field's, except that an int fits a float field.
    to: anim.Value = .{ .float = 0 },
    seconds: f32 = 0,
    ease: anim.Ease = .linear,

    fn run(a: *const TweenTo, t: *Touch) void {
        const an = t.animOf("tween") orelse return;
        const e = t.entityOf(.{ .target = a.target, .entity = a.entity, .action = "tween" }) orelse return;
        an.check(.{ .target = e, .path = a.path, .to = a.to }) catch return t.fail("tween", an.message());
        var cmd = t.w.commands();
        an.tween(.{ .cmd = &cmd, .target = e, .path = a.path, .to = a.to, .seconds = a.seconds, .ease = a.ease }) catch t.fail("tween", an.message());
    }
};

/// Plays the timeline of the target's `TimelinePlayer` from its start.
pub const PlayTimeline = struct {
    pub const scene_hints = .{
        .entity = .{ .pick = .{ .entity_with = .{ .component = "TimelinePlayer" } }, .when = .{ .target = .{.entity} } },
    };

    target: Target = .self,
    /// With `.target = .entity`: an entity of the scene. A scene file holds its id.
    entity: Entity = Entity.null_entity,

    fn run(a: *const PlayTimeline, t: *Touch) void {
        const e = t.entityOf(.{ .target = a.target, .entity = a.entity, .action = "play_timeline" }) orelse return;
        const player = t.w.get(anim.TimelinePlayer, e) orelse return t.fail("play_timeline", "the entity has no TimelinePlayer");
        player.restart();
    }
};

/// Plays a clip on the target's `SpriteAnimator2D` from its start. Nothing changes when the clip is
/// playing already.
pub const PlayClip = struct {
    pub const scene_hints = .{
        .entity = .{ .pick = .{ .entity_with = .{ .component = "SpriteAnimator2D" } }, .when = .{ .target = .{.entity} } },
        .clip = .{ .pick = .{ .clip = .{ .set = clip_set } } },
    };

    target: Target = .self,
    /// With `.target = .entity`: an entity of the scene. A scene file holds its id.
    entity: Entity = Entity.null_entity,
    /// A clip of the animator's sheet. Empty is the first one.
    clip: []const u8 = "",

    fn run(a: *const PlayClip, t: *Touch) void {
        const an = t.animOf("play_clip") orelse return;
        const e = t.entityOf(.{ .target = a.target, .entity = a.entity, .action = "play_clip" }) orelse return;
        const animator = t.w.get(anim.SpriteAnimator2D, e) orelse return t.fail("play_clip", "the entity has no SpriteAnimator2D");
        animator.play(an.intern(a.clip));
    }

    fn listClips(req: *const pick.Request, out: pick.ChoiceSink) pick.Answer {
        const a = req.parentAs(PlayClip) orelse return .unknown;
        const an = req.world.resource(anim.Anim) orelse return .unknown;
        const e = switch (a.target) {
            .self => req.entity,
            .entity => a.entity,
            .other => return .unknown,
        };
        const animator = req.world.get(anim.SpriteAnimator2D, e) orelse return .unknown;
        if (animator.sheet.len == 0) return .unknown;
        const sheet = an.loadSheet(animator.sheet) catch return .unknown;
        for (sheet.clips) |*cl| out.name(cl.name);
        return .listed;
    }
};

const clip_set = "rule";

/// Makes an entity from a prefab file at the end of the phase, where the target is when the rule runs. The
/// new entity has no parent and joins the scene of the rule's entity with `scene.InScene`: saving the scene
/// leaves it out, and unloading or changing the scene destroys it. A rule on an entity that is in no scene
/// spawns an entity that is in none.
pub const Spawn = struct {
    pub const scene_hints = .{
        .entity = .{ .pick = .{ .entity_with = .{} }, .when = .{ .target = .{.entity} } },
        .prefab = .{ .asset = .scene },
    };

    target: Target = .self,
    /// With `.target = .entity`: an entity of the scene. A scene file holds its id.
    entity: Entity = Entity.null_entity,
    /// A prefab file below the game's source folder.
    prefab: []const u8 = "",
    /// Added to the target's world position, along the world axes, to place the root of the prefab; a 2D
    /// prefab takes x and y. The root keeps the place its file gives it when the target has no transform,
    /// or one of the other kind.
    offset: m3.Vec3 = .zero,

    const Place = union(enum) { none, flat: m.Vec2, space: m3.Vec3 };

    const Queued = struct {
        prefabs: *scene.Prefabs,
        path: []const u8,
        at: Place,
        offset: m3.Vec3,
        scope: u32,

        fn make(w: *ecs.World, p: *anyopaque) void {
            const q: *const Queued = @ptrCast(@alignCast(p));
            const e = scene.instantiate(w, q.prefabs, q.path, .{}) catch |err| return report.add(w, "OnTouch: the spawn action could not make '{s}': {s}", .{ q.path, @errorName(err) });
            if (q.scope != 0) w.add(e, scene.InScene{ .scope = q.scope });
            switch (q.at) {
                .none => {},
                .flat => |pos| transform.teleport2D(w, e, pos.add(.{ .x = q.offset.x, .y = q.offset.y })),
                .space => |pos| transform.teleport3D(w, e, pos.add(q.offset), null),
            }
        }
    };

    fn run(a: *const Spawn, t: *Touch) void {
        if (a.prefab.len == 0) return t.fail("spawn", "it names no prefab file");
        const e = t.entityOf(.{ .target = a.target, .entity = a.entity, .action = "spawn" }) orelse return;
        var diag: scene.Diag = .{};
        const template = t.b.prefabs.get(a.prefab, &diag) catch |err| {
            var buf: [report.Reports.line_len]u8 = undefined;
            const why = if (err == error.FileNotFound) std.mem.print(&buf, "no prefab file '{s}'", .{a.prefab}) else std.mem.print(&buf, "{s}", .{if (diag.len > 0) diag.message() else @errorName(err)});
            return t.fail("spawn", why catch buf[0..]);
        };
        const at: Place = if (transform.world2D(t.w, e)) |g| .{ .flat = g.pos } else if (transform.world3D(t.w, e)) |g| .{ .space = g.pos } else .none;
        const scope: u32 = if (t.w.get(scene.SceneId, t.self)) |id| id.scope else if (t.w.get(scene.InScene, t.self)) |in| in.scope else 0;
        var cmd = t.w.commands();
        cmd.buf.record(cmd.sys, cmd.job, Queued, Queued.make, .{ .prefabs = t.b.prefabs, .path = template.path, .at = at, .offset = a.offset, .scope = scope });
    }
};

/// Plays a sound file once, with `audio.Mixer.playOnce`. The sound plays to its end even when the rule
/// destroys its entity. When every voice of the mixer is busy it does not play, and nothing is reported.
pub const PlaySound = struct {
    pub const scene_hints = .{
        .entity = .{ .pick = .{ .entity_with = .{} }, .when = .{ .target = .{.entity} } },
        .sound = .{ .asset = .sound, .ext = .{ ".wav", ".mp3", ".ogg" } },
        .volume_db = .{ .min = -80, .max = 12, .step = 0.5 },
        .pitch = .{ .min = 0.01, .max = 16, .step = 0.01 },
        .min_distance = .{ .min = 0, .step = 0.1, .when = .{ .positional = .{true} } },
        .max_distance = .{ .min = 0, .step = 0.5, .when = .{ .positional = .{true} } },
        .rolloff = .{ .when = .{ .positional = .{true} } },
    };

    target: Target = .self,
    /// With `.target = .entity`: an entity of the scene. A scene file holds its id.
    entity: Entity = Entity.null_entity,
    /// A `.wav`, `.mp3` or `.ogg` file below the asset root.
    sound: []const u8 = "",
    volume_db: f32 = 0,
    pitch: f32 = 1,
    bus: audio.Bus = .sfx,
    /// Heard from where the target is when the rule runs, as a positional `AudioSource` is. False: heard
    /// the same everywhere, and the target and the three fields below are not used.
    positional: bool = false,
    /// As `AudioSource.min_distance`.
    min_distance: ?f32 = null,
    /// As `AudioSource.max_distance`.
    max_distance: ?f32 = null,
    /// As `AudioSource.rolloff`.
    rolloff: audio.Rolloff = .inverse,

    fn run(a: *const PlaySound, t: *Touch) void {
        if (a.sound.len == 0) return t.fail("play_sound", "it names no sound file");
        const at: ?Entity = if (a.positional) t.entityOf(.{ .target = a.target, .entity = a.entity, .action = "play_sound" }) orelse return else null;
        _ = audio.Mixer.playOnce(t.w, .{ .asset = a.sound, .at = at, .volume_db = a.volume_db, .pitch = a.pitch, .bus = a.bus, .min_distance = a.min_distance, .max_distance = a.max_distance, .rolloff = a.rolloff }) catch |err| switch (err) {
            error.NoVoice => return,
            error.NotInstalled => return t.fail("play_sound", "the world has no audio mixer"),
            error.NotLoaded => {
                var buf: [report.Reports.line_len]u8 = undefined;
                return t.fail("play_sound", std.mem.print(&buf, "cannot load the sound file '{s}'", .{a.sound}) catch buf[0..]);
            },
        };
    }
};

/// Changes to a scene file, as `scene.Scenes.change` does: the scene loads and every other one unloads. The
/// change waits for `changeScene`, which the game runner calls once the world has updated, so it never runs
/// inside the physics step or a rule. When several actions ask in one tick, the one that ran last wins.
pub const ChangeScene = struct {
    pub const scene_hints = .{ .scene = .{ .asset = .scene } };

    /// A scene file below the game's source folder.
    scene: []const u8 = "",

    fn run(a: *const ChangeScene, t: *Touch) void {
        if (a.scene.len == 0) return t.fail("change_scene", "it names no scene file");
        var buf: [report.Reports.line_len]u8 = undefined;
        const b = t.b;
        b.next_scene.clearRetainingCapacity();
        b.next_rule.clearRetainingCapacity();
        b.next_scene.appendSlice(std.heap.c_allocator, a.scene) catch @panic("behaviour: out of memory");
        b.next_rule.appendSlice(std.heap.c_allocator, t.who(&buf)) catch @panic("behaviour: out of memory");
    }
};

/// What a rule does. `set`, `tween` and `play_clip` need `anim.install`, and `play_timeline` a
/// `TimelinePlayer`, which needs it too. An action that cannot run is reported once and skipped; the
/// actions after it still run.
pub const Action = union(enum) {
    destroy: Destroy,
    set: Set,
    tween: TweenTo,
    play_timeline: PlayTimeline,
    play_clip: PlayClip,
    spawn: Spawn,
    play_sound: PlaySound,
    change_scene: ChangeScene,
};

const Touch = struct {
    w: *ecs.World,
    b: *Behaviour,
    self: Entity,
    other: Entity,

    fn entityOf(t: *Touch, o: struct { target: Target, entity: Entity, action: []const u8 }) ?Entity {
        const e = switch (o.target) {
            .self => t.self,
            .other => t.other,
            .entity => o.entity,
        };
        if (!e.isNull() and t.w.isAlive(e)) return e;
        t.fail(o.action, "the entity it names is gone");
        return null;
    }

    fn animOf(t: *Touch, action: []const u8) ?*anim.Anim {
        if (t.w.resource(anim.Anim)) |an| return an;
        t.fail(action, "the game does not call anim.install");
        return null;
    }

    fn who(t: *Touch, buf: []u8) []const u8 {
        const made = if (t.w.get(scene.Name, t.self)) |n| std.mem.print(buf, "OnTouch of '{s}'", .{n.str}) else std.mem.print(buf, "OnTouch of entity {d}", .{t.self.toBits()});
        return made catch buf;
    }

    fn fail(t: *Touch, action: []const u8, why: []const u8) void {
        var buf: [report.Reports.line_len]u8 = undefined;
        t.b.reportOnce(t.w, "{s}: the {s} action does nothing: {s}", .{ t.who(&buf), action, why });
    }
};

/// Runs its actions when another entity starts to touch this one: a trigger enter or a collision enter, in
/// 2D or 3D. The entity needs a body and a collider.
pub const OnTouch = struct {
    pub const scene_group = "Behaviour";
    pub const scene_needs = .{ .install = @import("behaviour.zig"), .call = "behaviour.install" };
    pub const scene_hints = .{ .other_has = .{ .pick = .component } };

    /// The touch counts only when the other entity has the component of this name. Empty: any entity.
    other_has: []const u8 = "",
    /// Run in order.
    actions: reflect.BoundedList(Action, 4) = .{},

    pub fn onTriggerEnter(t: *OnTouch, go: ecs.GameObject, other: ecs.GameObject) void {
        t.touched(go, other);
    }

    pub fn onCollisionEnter(t: *OnTouch, go: ecs.GameObject, other: ecs.GameObject) void {
        t.touched(go, other);
    }

    fn touched(t: *const OnTouch, go: ecs.GameObject, other: ecs.GameObject) void {
        const w = go.world();
        const b = w.resource(Behaviour) orelse return;
        if (t.other_has.len > 0) {
            const i = b.reg.find(t.other_has) orelse return b.reportOnce(w, "OnTouch: the game has no component '{s}', so the rules whose .other_has names it never run", .{t.other_has});
            if (!w.hasId(other.entity(), b.reg.ids[i])) return;
        }
        var touch: Touch = .{ .w = w, .b = b, .self = go.entity(), .other = other.entity() };
        for (t.actions.slice()) |*action| switch (action.*) {
            inline else => |*a| a.run(&touch),
        };
    }

    pub fn sceneNotes(t: *const OnTouch, w: *ecs.World, e: Entity, out: *registry.Notes) void {
        if (t.actions.len == 0) out.problem("no actions: the rule does nothing", .{});
        for (t.actions.slice(), 0..) |action, i| {
            const target: Target, const entity: Entity = switch (action) {
                .change_scene => .{ .self, Entity.null_entity },
                .play_sound => |a| if (a.positional) .{ a.target, a.entity } else .{ .self, Entity.null_entity },
                inline .destroy, .set, .tween, .play_timeline, .play_clip, .spawn => |a| .{ a.target, a.entity },
            };
            const picked = target == .entity and w.isAlive(entity);
            if (target == .entity and entity.isNull()) out.problem("actions[{d}]: no entity: pick the one the {s} action changes", .{ i, @tagName(action) });
            const path: []const u8, const value: ?anim.Value = switch (action) {
                .destroy, .play_timeline => continue,
                .spawn => |a| {
                    if (a.prefab.len == 0) out.problem("actions[{d}]: no prefab: pick the file the spawn action makes", .{i});
                    continue;
                },
                .play_sound => |a| {
                    if (a.sound.len == 0) out.problem("actions[{d}]: no sound: pick the file the play_sound action plays", .{i});
                    continue;
                },
                .change_scene => |a| {
                    if (a.scene.len == 0) out.problem("actions[{d}]: no scene: pick the file the change_scene action changes to", .{i});
                    continue;
                },
                .set => |a| .{ a.path, a.to },
                .tween => |a| .{ a.path, a.to },
                .play_clip => .{ "", null },
            };
            const an = w.resource(anim.Anim) orelse {
                out.problem("actions[{d}]: {s} needs anim.install, which this game has not called", .{ i, @tagName(action) });
                continue;
            };
            const to = value orelse continue;
            if (path.len == 0) {
                out.problem("actions[{d}]: no path: pick the field the {s} action changes", .{ i, @tagName(action) });
                continue;
            }
            an.check(.{ .target = if (picked) entity else e, .path = path, .to = to }) catch |err| {
                if (err != error.NoComponent or target == .self) out.problem("actions[{d}]: {s}", .{ i, an.message() });
            };
        }
        const b = w.resource(Behaviour) orelse return;
        var bodies: usize = 0;
        inline for (.{ .{ "Body2D", "Collider2D" }, .{ "Body3D", "Collider3D" } }) |pair| {
            const body = b.has(w, e, pair[0]);
            const collider = b.has(w, e, pair[1]);
            if (body and collider) return;
            if (body) out.problem("no " ++ pair[1] ++ ": the body has no shape, so nothing touches this entity", .{});
            if (collider) out.problem("no " ++ pair[0] ++ ": the collider is not in the physics, so nothing touches this entity", .{});
            bodies += @intFromBool(body or collider);
        }
        if (bodies == 0) out.problem("no body and no collider: nothing touches this entity", .{});
    }
};

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{OnTouch};

const Behaviour = struct {
    reg: *const registry.Registry,
    prefabs: *scene.Prefabs,
    reported: std.ArrayList(u64) = .empty,
    next_scene: std.ArrayList(u8) = .empty,
    next_rule: std.ArrayList(u8) = .empty,

    pub fn deinit(b: *Behaviour) void {
        b.reported.deinit(std.heap.c_allocator);
        b.next_scene.deinit(std.heap.c_allocator);
        b.next_rule.deinit(std.heap.c_allocator);
    }

    fn has(b: *const Behaviour, w: *ecs.World, e: Entity, component: []const u8) bool {
        const i = b.reg.find(component) orelse return false;
        return w.hasId(e, b.reg.ids[i]);
    }

    fn reportOnce(b: *Behaviour, w: *ecs.World, comptime fmt: []const u8, args: anytype) void {
        var buf: [report.Reports.line_len]u8 = undefined;
        const line = std.mem.print(&buf, fmt, args) catch buf[0..];
        const hash = std.hash.Wyhash.hash(0, line);
        if (std.mem.findScalar(u64, b.reported.items, hash) != null) return;
        b.reported.append(std.heap.c_allocator, hash) catch @panic("behaviour: out of memory");
        report.add(w, "{s}", .{line});
    }
};

/// Makes the rules of `w` run. `prefabs` are the ones the scenes of the world load with; they must outlive
/// the world. A `spawn` action reads its file through them, and `other_has` names a component of their
/// registry. Calling it again does nothing.
pub fn install(w: *ecs.World, o: struct { prefabs: *scene.Prefabs }) void {
    if (!w.firstInstall(@This())) return;
    w.insertResource(Behaviour{ .reg = o.prefabs.reg, .prefabs = o.prefabs });
    pick.Table.of(w).register(.clip, clip_set, PlayClip.listClips);
}

/// Changes `scenes` to the scene a `change_scene` action of `w` asked for since the last call. True when the
/// scenes changed. A scene that does not load is reported once and nothing changes. Call it between ticks,
/// after `World.update`. The game runner calls it for the world it owns, after the world update of each
/// tick, and runs the game's `sceneLoaded` when it changed the scene; a game that owns its world calls it.
pub fn changeScene(w: *ecs.World, o: struct { scenes: *scene.Scenes }) bool {
    const b = w.resource(Behaviour) orelse return false;
    if (b.next_scene.items.len == 0) return false;
    defer b.next_scene.clearRetainingCapacity();
    var diag: scene.Diag = .{};
    _ = o.scenes.change(b.next_scene.items, .{ .diag = &diag }) catch |err| {
        b.reportOnce(w, "{s}: the change_scene action does nothing: {s}", .{ b.next_rule.items, if (diag.len > 0) diag.message() else @errorName(err) });
        return false;
    };
    return true;
}
