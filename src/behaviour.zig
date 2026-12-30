//! Rules a scene file holds as components, so the editor writes them and changing one needs no rebuild. A rule
//! is a trigger with a list of actions. `OnTouch` runs its actions when another entity starts to touch its own.
//! `OnAction` and `OnAnimEvent` each hold a list of rules: one of `OnAction` runs when its input action is
//! pressed, and one of `OnAnimEvent` when an animation of the entity sends its event.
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
//!
//! A door that opens when the player stands at it and presses `use`, and a step sound on a frame of a clip:
//!
//!     behaviour.OnAction{ .rules = .init(&.{.{ .action = "use", .touching = true, .other_has = scene.nameOf(Player), .actions = .init(&.{.{ .play_timeline = .{} }}) }}) }
//!     behaviour.OnAnimEvent{ .rules = .init(&.{.{ .event = "step", .actions = .init(&.{.{ .play_sound = .{ .sound = "sfx/step.wav" } }}) }}) }
//!
//! `OnAction` reads the `input.Actions` of the world, which the game runner fills from the `input.ActionMap`
//! fields of the game. `OnAnimEvent` reads the events of `anim`.
const anim = @import("anim/anim.zig");
const audio = @import("audio.zig");
const ecs = @import("ecs/ecs.zig");
const input = @import("input.zig");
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

/// The entity an action changes: the entity of the rule, the other entity of its trigger, or the entity the
/// action's `entity` field holds. The other entity is the one that touches the rule's. A rule of `OnAnimEvent`,
/// and one of `OnAction` without `touching`, have none, and an action that names it is reported and does nothing.
pub const Target = enum { self, other, entity };

/// Destroys the target at the end of the phase.
pub const Destroy = struct {
    pub const scene_hints = .{
        .entity = .{ .pick = .{ .entity_with = .{} }, .when = .{ .target = .{.entity} } },
    };

    target: Target = .self,
    /// With `.target = .entity`: an entity of the scene. A scene file holds its id.
    entity: Entity = Entity.null_entity,

    fn run(a: *const Destroy, r: *Run) void {
        const e = r.entityOf(.{ .target = a.target, .entity = a.entity, .action = "destroy" }) orelse return;
        var cmd = r.w.commands();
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

    fn run(a: *const Set, r: *Run) void {
        const an = r.animOf("set") orelse return;
        const e = r.entityOf(.{ .target = a.target, .entity = a.entity, .action = "set" }) orelse return;
        an.set(.{ .target = e, .path = a.path, .to = a.to }) catch r.fail("set", an.message());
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

    fn run(a: *const TweenTo, r: *Run) void {
        const an = r.animOf("tween") orelse return;
        const e = r.entityOf(.{ .target = a.target, .entity = a.entity, .action = "tween" }) orelse return;
        an.check(.{ .target = e, .path = a.path, .to = a.to }) catch return r.fail("tween", an.message());
        var cmd = r.w.commands();
        an.tween(.{ .cmd = &cmd, .target = e, .path = a.path, .to = a.to, .seconds = a.seconds, .ease = a.ease }) catch r.fail("tween", an.message());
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

    fn run(a: *const PlayTimeline, r: *Run) void {
        const e = r.entityOf(.{ .target = a.target, .entity = a.entity, .action = "play_timeline" }) orelse return;
        const player = r.w.get(anim.TimelinePlayer, e) orelse return r.fail("play_timeline", "the entity has no TimelinePlayer");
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

    fn run(a: *const PlayClip, r: *Run) void {
        const an = r.animOf("play_clip") orelse return;
        const e = r.entityOf(.{ .target = a.target, .entity = a.entity, .action = "play_clip" }) orelse return;
        const animator = r.w.get(anim.SpriteAnimator2D, e) orelse return r.fail("play_clip", "the entity has no SpriteAnimator2D");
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
        rule: []const u8,
        path: []const u8,
        at: Place,
        offset: m3.Vec3,
        scope: u32,

        fn make(w: *ecs.World, p: *anyopaque) void {
            const q: *const Queued = @ptrCast(@alignCast(p));
            const e = scene.instantiate(w, q.prefabs, q.path, .{}) catch |err| return report.add(w, "{s}: the spawn action could not make '{s}': {s}", .{ q.rule, q.path, @errorName(err) });
            if (q.scope != 0) w.add(e, scene.InScene{ .scope = q.scope });
            switch (q.at) {
                .none => {},
                .flat => |pos| transform.teleport2D(w, e, pos.add(.{ .x = q.offset.x, .y = q.offset.y })),
                .space => |pos| transform.teleport3D(w, e, pos.add(q.offset), null),
            }
        }
    };

    fn run(a: *const Spawn, r: *Run) void {
        if (a.prefab.len == 0) return r.fail("spawn", "it names no prefab file");
        const e = r.entityOf(.{ .target = a.target, .entity = a.entity, .action = "spawn" }) orelse return;
        var diag: scene.Diag = .{};
        const template = r.b.prefabs.get(a.prefab, &diag) catch |err| {
            var buf: [report.Reports.line_len]u8 = undefined;
            const why = if (err == error.FileNotFound) std.mem.print(&buf, "no prefab file '{s}'", .{a.prefab}) else std.mem.print(&buf, "{s}", .{if (diag.len > 0) diag.message() else @errorName(err)});
            return r.fail("spawn", why catch buf[0..]);
        };
        const at: Place = if (transform.world2D(r.w, e)) |g| .{ .flat = g.pos } else if (transform.world3D(r.w, e)) |g| .{ .space = g.pos } else .none;
        const scope: u32 = if (r.w.get(scene.SceneId, r.self)) |id| id.scope else if (r.w.get(scene.InScene, r.self)) |in| in.scope else 0;
        var cmd = r.w.commands();
        cmd.buf.record(cmd.sys, cmd.job, Queued, Queued.make, .{ .prefabs = r.b.prefabs, .rule = r.trigger, .path = template.path, .at = at, .offset = a.offset, .scope = scope });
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

    fn run(a: *const PlaySound, r: *Run) void {
        if (a.sound.len == 0) return r.fail("play_sound", "it names no sound file");
        const at: ?Entity = if (a.positional) r.entityOf(.{ .target = a.target, .entity = a.entity, .action = "play_sound" }) orelse return else null;
        _ = audio.Mixer.playOnce(r.w, .{ .asset = a.sound, .at = at, .volume_db = a.volume_db, .pitch = a.pitch, .bus = a.bus, .min_distance = a.min_distance, .max_distance = a.max_distance, .rolloff = a.rolloff }) catch |err| switch (err) {
            error.NoVoice => return,
            error.NotInstalled => return r.fail("play_sound", "the world has no audio mixer"),
            error.NotLoaded => {
                var buf: [report.Reports.line_len]u8 = undefined;
                return r.fail("play_sound", std.mem.print(&buf, "cannot load the sound file '{s}'", .{a.sound}) catch buf[0..]);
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

    fn run(a: *const ChangeScene, r: *Run) void {
        if (a.scene.len == 0) return r.fail("change_scene", "it names no scene file");
        var buf: [report.Reports.line_len]u8 = undefined;
        const b = r.b;
        b.next_scene.clearRetainingCapacity();
        b.next_rule.clearRetainingCapacity();
        b.next_scene.appendSlice(std.heap.c_allocator, a.scene) catch @panic("behaviour: out of memory");
        b.next_rule.appendSlice(std.heap.c_allocator, r.who(&buf)) catch @panic("behaviour: out of memory");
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

    fn notes(o: struct { list: []const Action, w: *ecs.World, e: Entity, out: *registry.Notes, other: bool, rule: ?usize = null }) void {
        const w = o.w;
        const out = o.out;
        var buf: [32]u8 = undefined;
        const in = if (o.rule) |k| std.mem.print(&buf, "rules[{d}].", .{k}) catch "" else "";
        if (o.list.len == 0) {
            if (o.rule) |k| out.problem("rules[{d}]: no actions: the rule does nothing", .{k}) else out.problem("no actions: the rule does nothing", .{});
        }
        for (o.list, 0..) |action, i| {
            const target: Target, const entity: Entity = switch (action) {
                .change_scene => .{ .self, Entity.null_entity },
                .play_sound => |a| if (a.positional) .{ a.target, a.entity } else .{ .self, Entity.null_entity },
                inline .destroy, .set, .tween, .play_timeline, .play_clip, .spawn => |a| .{ a.target, a.entity },
            };
            const picked = target == .entity and w.isAlive(entity);
            if (target == .entity and entity.isNull()) out.problem("{s}actions[{d}]: no entity: pick the one the {s} action changes", .{ in, i, @tagName(action) });
            if (target == .other and !o.other) out.problem("{s}actions[{d}]: no other entity: this rule has none, so the {s} action does nothing", .{ in, i, @tagName(action) });
            const path: []const u8, const value: ?anim.Value = switch (action) {
                .destroy, .play_timeline => continue,
                .spawn => |a| {
                    if (a.prefab.len == 0) out.problem("{s}actions[{d}]: no prefab: pick the file the spawn action makes", .{ in, i });
                    continue;
                },
                .play_sound => |a| {
                    if (a.sound.len == 0) out.problem("{s}actions[{d}]: no sound: pick the file the play_sound action plays", .{ in, i });
                    continue;
                },
                .change_scene => |a| {
                    if (a.scene.len == 0) out.problem("{s}actions[{d}]: no scene: pick the file the change_scene action changes to", .{ in, i });
                    continue;
                },
                .set => |a| .{ a.path, a.to },
                .tween => |a| .{ a.path, a.to },
                .play_clip => .{ "", null },
            };
            const an = w.resource(anim.Anim) orelse {
                out.problem("{s}actions[{d}]: {s} needs anim.install, which this game has not called", .{ in, i, @tagName(action) });
                continue;
            };
            const to = value orelse continue;
            if (path.len == 0) {
                out.problem("{s}actions[{d}]: no path: pick the field the {s} action changes", .{ in, i, @tagName(action) });
                continue;
            }
            an.check(.{ .target = if (picked) entity else o.e, .path = path, .to = to }) catch |err| {
                if (err != error.NoComponent or target == .self) out.problem("{s}actions[{d}]: {s}", .{ in, i, an.message() });
            };
        }
    }
};

const Run = struct {
    w: *ecs.World,
    b: *Behaviour,
    trigger: []const u8,
    self: Entity,
    other: Entity = Entity.null_entity,

    fn actions(r: *Run, list: []const Action) void {
        for (list) |*action| switch (action.*) {
            inline else => |*a| a.run(r),
        };
    }

    fn entityOf(r: *Run, o: struct { target: Target, entity: Entity, action: []const u8 }) ?Entity {
        if (o.target == .other and r.other.isNull()) {
            r.fail(o.action, "the rule has no other entity");
            return null;
        }
        const e = switch (o.target) {
            .self => r.self,
            .other => r.other,
            .entity => o.entity,
        };
        if (!e.isNull() and r.w.isAlive(e)) return e;
        r.fail(o.action, "the entity it names is gone");
        return null;
    }

    fn animOf(r: *Run, action: []const u8) ?*anim.Anim {
        if (r.w.resource(anim.Anim)) |an| return an;
        r.fail(action, "the game does not call anim.install");
        return null;
    }

    fn who(r: *Run, buf: []u8) []const u8 {
        const made = if (r.w.get(scene.Name, r.self)) |n| std.mem.print(buf, "{s} of '{s}'", .{ r.trigger, n.str }) else std.mem.print(buf, "{s} of entity {d}", .{ r.trigger, r.self.toBits() });
        return made catch buf;
    }

    fn fail(r: *Run, action: []const u8, why: []const u8) void {
        var buf: [report.Reports.line_len]u8 = undefined;
        r.b.reportOnce(r.w, "{s}: the {s} action does nothing: {s}", .{ r.who(&buf), action, why });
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
        if (!b.otherFits(.{ .w = w, .trigger = "OnTouch", .other_has = t.other_has, .other = other.entity() })) return;
        var run: Run = .{ .w = w, .b = b, .trigger = "OnTouch", .self = go.entity(), .other = other.entity() };
        run.actions(t.actions.slice());
    }

    pub fn sceneNotes(t: *const OnTouch, w: *ecs.World, e: Entity, out: *registry.Notes) void {
        Action.notes(.{ .list = t.actions.slice(), .w = w, .e = e, .out = out, .other = true });
        const b = w.resource(Behaviour) orelse return;
        b.noteBodies(w, e, out);
    }
};

/// Rules that each run their actions when an input action of the game is pressed: once per press, in the
/// tick the press starts, and not again while the action is held. The world finds the action through its
/// `input.Actions`.
pub const OnAction = struct {
    pub const scene_group = "Behaviour";
    pub const scene_needs = .{ .install = @import("behaviour.zig"), .call = "behaviour.install" };

    /// With `touching` the rule runs only while another entity touches the entity of the component, and
    /// that entity is the other entity of the actions; when several touch it, the one that began first.
    /// Without `touching` the rule has no other entity.
    pub const Rule = struct {
        pub const scene_hints = .{
            .action = .{ .pick = .action },
            .other_has = .{ .pick = .component, .when = .{ .touching = .{true} } },
        };

        /// The name of the action: a tag of the enum of one of the game's `input.ActionMap`s, as
        /// `project.zon` writes it.
        action: []const u8 = "",
        /// Run only while another entity touches this one. The entity then needs a body and a collider.
        touching: bool = false,
        /// With `touching`: only an entity that has the component of this name counts. Empty: any entity.
        other_has: []const u8 = "",
        /// Run in order.
        actions: reflect.BoundedList(Action, 4) = .{},
    };

    /// Each runs on its own action, in order. Several can name one action.
    rules: reflect.BoundedList(Rule, 4) = .{},

    pub fn onTriggerEnter(_: *OnAction, go: ecs.GameObject, other: ecs.GameObject) void {
        Behaviour.setTouching(.{ .w = go.world(), .self = go.entity(), .other = other.entity(), .on = true });
    }

    pub fn onTriggerExit(_: *OnAction, go: ecs.GameObject, other: ecs.GameObject) void {
        Behaviour.setTouching(.{ .w = go.world(), .self = go.entity(), .other = other.entity(), .on = false });
    }

    pub fn onCollisionEnter(_: *OnAction, go: ecs.GameObject, other: ecs.GameObject) void {
        Behaviour.setTouching(.{ .w = go.world(), .self = go.entity(), .other = other.entity(), .on = true });
    }

    pub fn onCollisionExit(_: *OnAction, go: ecs.GameObject, other: ecs.GameObject) void {
        Behaviour.setTouching(.{ .w = go.world(), .self = go.entity(), .other = other.entity(), .on = false });
    }

    fn runPressed(w: *ecs.World) void {
        const b = w.resource(Behaviour) orelse return;
        var kept: usize = 0;
        for (b.touching.items) |pair| {
            if (!w.isAlive(pair.self) or !w.isAlive(pair.other)) continue;
            b.touching.items[kept] = pair;
            kept += 1;
        }
        b.touching.shrinkRetainingCapacity(kept);
        const maps: []const input.Actions.View = if (w.resource(input.Actions)) |a| a.maps else &.{};
        while (b.seen_updates.items.len < maps.len) b.seen_updates.append(std.heap.c_allocator, 0) catch @panic("behaviour: out of memory");
        var it = w.query(.{OnAction}).chunks();
        while (it.next()) |ch| for (ch.entities(), ch.slice(OnAction)) |e, *on| {
            for (on.rules.slice()) |*rule| {
                var run: Run = .{ .w = w, .b = b, .trigger = "OnAction", .self = e };
                var buf: [report.Reports.line_len]u8 = undefined;
                const found = if (w.resource(input.Actions)) |a| a.find(rule.action) else null;
                const at = found orelse {
                    if (rule.action.len == 0) {
                        b.reportOnce(w, "{s}: a rule names no input action, so it never runs", .{run.who(&buf)});
                    } else if (w.resource(input.Actions) == null) {
                        b.reportOnce(w, "OnAction: the world has no input.Actions, so the rules never run", .{});
                    } else b.reportOnce(w, "OnAction: the game has no input action '{s}', so the rules that name it never run", .{rule.action});
                    continue;
                };
                if (!maps[at.map].just_pressed[at.index] or maps[at.map].updates.* == b.seen_updates.items[at.map]) continue;
                if (rule.touching) {
                    run.other = for (b.touching.items) |pair| {
                        if (pair.self.eql(e) and b.otherFits(.{ .w = w, .trigger = "OnAction", .other_has = rule.other_has, .other = pair.other })) break pair.other;
                    } else continue;
                }
                run.actions(rule.actions.slice());
            }
        };
        for (maps, b.seen_updates.items[0..maps.len]) |map, *seen| seen.* = map.updates.*;
    }

    fn listActions(req: *const pick.Request, out: pick.ChoiceSink) pick.Answer {
        const a = req.world.resource(input.Actions) orelse return .unknown;
        for (a.maps) |map| {
            for (map.names) |name| out.name(name);
        }
        return .listed;
    }

    pub fn sceneNotes(t: *const OnAction, w: *ecs.World, e: Entity, out: *registry.Notes) void {
        if (t.rules.len == 0) out.problem("no rules: the component does nothing", .{});
        if (w.resource(input.Actions) == null) out.problem("the world has no input.Actions, so no rule runs: the game runner inserts it, and a game that owns its world does so itself", .{});
        var touching = false;
        for (t.rules.slice(), 0..) |*rule, i| {
            if (rule.action.len == 0) out.problem("rules[{d}]: no action: pick the input action that starts the rule", .{i});
            Action.notes(.{ .list = rule.actions.slice(), .w = w, .e = e, .out = out, .other = rule.touching, .rule = i });
            touching = touching or rule.touching;
        }
        const b = w.resource(Behaviour) orelse return;
        if (touching) b.noteBodies(w, e, out);
    }
};

/// Rules that each run their actions when an animation of this entity sends an event: an event key of the
/// timeline its `TimelinePlayer` plays, a frame event of a clip of its `SpriteAnimator2D`, or an event of a
/// clip of its `AnimGraph`. A rule runs once per event, in the tick the animation sends it, and has no
/// other entity. The game calls `anim.install`.
pub const OnAnimEvent = struct {
    pub const scene_group = "Behaviour";
    pub const scene_needs = .{ .install = @import("behaviour.zig"), .call = "behaviour.install" };

    pub const Rule = struct {
        pub const scene_hints = .{ .event = .{ .pick = .anim_event } };

        /// The name of the event, as the timeline, the sprite sheet or the animation graph writes it.
        event: []const u8 = "",
        /// Run in order.
        actions: reflect.BoundedList(Action, 4) = .{},
    };

    /// Each runs on its own event, in order. Several can name one event.
    rules: reflect.BoundedList(Rule, 4) = .{},

    fn runSent(w: *ecs.World, in: ecs.EventReader(anim.Event)) void {
        const b = w.resource(Behaviour) orelse return;
        var it = w.query(.{OnAnimEvent}).chunks();
        while (it.next()) |ch| for (ch.entities(), ch.slice(OnAnimEvent)) |e, *on| {
            for (on.rules.slice()) |*rule| {
                if (rule.event.len > 0) continue;
                var run: Run = .{ .w = w, .b = b, .trigger = "OnAnimEvent", .self = e };
                var buf: [report.Reports.line_len]u8 = undefined;
                b.reportOnce(w, "{s}: a rule names no event, so it never runs", .{run.who(&buf)});
            }
        };
        b.sent.clearRetainingCapacity();
        for (in.read()) |ev| switch (ev.kind) {
            .timeline_event, .sprite_frame_event, .graph_event => b.sent.append(std.heap.c_allocator, .{ .entity = ev.entity, .name = ev.name }) catch @panic("behaviour: out of memory"),
            else => {},
        };
        for (b.sent.items) |ev| {
            const on = w.get(OnAnimEvent, ev.entity) orelse continue;
            for (on.rules.slice()) |*rule| {
                if (!std.mem.eql(u8, rule.event, ev.name)) continue;
                var run: Run = .{ .w = w, .b = b, .trigger = "OnAnimEvent", .self = ev.entity };
                run.actions(rule.actions.slice());
            }
        }
    }

    pub fn sceneNotes(t: *const OnAnimEvent, w: *ecs.World, e: Entity, out: *registry.Notes) void {
        if (t.rules.len == 0) out.problem("no rules: the component does nothing", .{});
        if (w.resource(anim.Anim) == null) out.problem("needs anim.install, which this game has not called", .{});
        if (!w.has(anim.TimelinePlayer, e) and !w.has(anim.SpriteAnimator2D, e) and !w.has(anim.AnimGraph, e)) out.problem("no TimelinePlayer, SpriteAnimator2D or AnimGraph: no animation sends events from this entity", .{});
        for (t.rules.slice(), 0..) |*rule, i| {
            if (rule.event.len == 0) out.problem("rules[{d}]: no event: pick the animation event that starts the rule", .{i});
            Action.notes(.{ .list = rule.actions.slice(), .w = w, .e = e, .out = out, .other = false, .rule = i });
        }
    }
};

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ OnTouch, OnAction, OnAnimEvent };

const Behaviour = struct {
    reg: *const registry.Registry,
    prefabs: *scene.Prefabs,
    reported: std.ArrayList(u64) = .empty,
    next_scene: std.ArrayList(u8) = .empty,
    next_rule: std.ArrayList(u8) = .empty,
    touching: std.ArrayList(Pair) = .empty,
    seen_updates: std.ArrayList(u64) = .empty,
    sent: std.ArrayList(Sent) = .empty,

    const Pair = struct { self: Entity, other: Entity };

    const Sent = struct { entity: Entity, name: []const u8 };

    pub fn deinit(b: *Behaviour) void {
        b.touching.deinit(std.heap.c_allocator);
        b.seen_updates.deinit(std.heap.c_allocator);
        b.sent.deinit(std.heap.c_allocator);
        b.reported.deinit(std.heap.c_allocator);
        b.next_scene.deinit(std.heap.c_allocator);
        b.next_rule.deinit(std.heap.c_allocator);
    }

    fn has(b: *const Behaviour, w: *ecs.World, e: Entity, component: []const u8) bool {
        const i = b.reg.find(component) orelse return false;
        return w.hasId(e, b.reg.ids[i]);
    }

    fn setTouching(o: struct { w: *ecs.World, self: Entity, other: Entity, on: bool }) void {
        const b = o.w.resource(Behaviour) orelse return;
        if (o.on) return b.touching.append(std.heap.c_allocator, .{ .self = o.self, .other = o.other }) catch @panic("behaviour: out of memory");
        for (b.touching.items, 0..) |pair, i| {
            if (!pair.self.eql(o.self) or !pair.other.eql(o.other)) continue;
            _ = b.touching.orderedRemove(i);
            return;
        }
    }

    fn otherFits(b: *Behaviour, o: struct { w: *ecs.World, trigger: []const u8, other_has: []const u8, other: Entity }) bool {
        if (o.other_has.len == 0) return true;
        const i = b.reg.find(o.other_has) orelse {
            b.reportOnce(o.w, "{s}: the game has no component '{s}', so the rules whose .other_has names it never run", .{ o.trigger, o.other_has });
            return false;
        };
        return o.w.hasId(o.other, b.reg.ids[i]);
    }

    fn noteBodies(b: *const Behaviour, w: *ecs.World, e: Entity, out: *registry.Notes) void {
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
/// registry. The `OnAction` rules run in `.update` with the game's systems, and the `OnAnimEvent` rules in
/// the set `.react`, after the animation step. Calling it again does nothing.
pub fn install(w: *ecs.World, o: struct { prefabs: *scene.Prefabs }) void {
    if (!w.firstInstall(@This())) return;
    w.insertResource(Behaviour{ .reg = o.prefabs.reg, .prefabs = o.prefabs });
    w.addEvents(anim.Event);
    w.addSystemIn(.update, .game, "behaviour_actions", OnAction.runPressed);
    w.addSystemIn(.update, .react, "behaviour_anim_events", OnAnimEvent.runSent);
    const picks = pick.Table.of(w);
    picks.register(.clip, clip_set, PlayClip.listClips);
    picks.register(.action, "", OnAction.listActions);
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
