//! Rules a scene file holds as components, so the editor writes them and changing one needs no rebuild. A rule
//! is a trigger with a list of actions, and each component holds a list of rules. One of `OnTouch` runs when
//! another entity starts or stops touching its own, one of `OnAction` when its input action is pressed, one
//! of `OnAnimEvent` when an animation of the entity sends its event, one of `OnStart` when the entity is
//! loaded or spawned, and one of `OnTimer` after a wait.
//!
//!     behaviour.install(world, .{ .prefabs = ctx.prefabs });
//!
//!     _ = world.spawn(.{
//!         Transform2D{ .pos = at },
//!         physics2d.Body2D{ .kind = .static },
//!         L.Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
//!         behaviour.OnTouch{ .rules = .init(&.{.{ .other_has = scene.nameOf(Player), .actions = .init(&.{.{ .destroy = .{} }}) }}) },
//!     });
//!
//! In a scene or prefab file the same rule is
//! `.OnTouch = .{ .rules = .{ .{ .other_has = "Player", .actions = .{ .{ .destroy = .{} } } } } }`.
//!
//! Every action but `change_scene` and `send` names its entity: the entity of the rule, which is the default, the other
//! one or an entity of the scene. An action can also change a field, play a timeline or play a sprite clip.
//! Those go through `anim`, so the game calls `anim.install`:
//!
//!     behaviour.OnTouch{ .rules = .init(&.{.{ .actions = .init(&.{
//!         .{ .tween = .{ .target = .entity, .entity = door, .path = "Transform2D.pos.y", .to = .of(-64), .seconds = 0.5, .ease = .out_quad } },
//!         .{ .play_clip = .{ .clip = "pressed" } },
//!     }) }}) }
//!
//! `spawn` makes a prefab where its entity is, `play_sound` plays a sound file once and `change_scene` changes
//! to another scene file once the tick is over:
//!
//!     behaviour.OnTouch{ .rules = .init(&.{.{ .actions = .init(&.{
//!         .{ .spawn = .{ .prefab = "prefabs/puff.scene" } },
//!         .{ .play_sound = .{ .sound = "sfx/goal.wav" } },
//!         .{ .change_scene = .{ .scene = "scenes/level2.scene" } },
//!     }) }}) }
//!
//! The physics raises the touch: the entity needs a body and a collider, and its layer has to touch the
//! other's. `physics2d.Event` and `physics3d.Event` say which pairs raise events. A rule with `.on = .exit`
//! runs when the touch ends.
//!
//! A door that opens when the player stands at it and presses `use`, and a step sound on a frame of a clip:
//!
//!     behaviour.OnAction{ .rules = .init(&.{.{ .action = "use", .touching = true, .other_has = scene.nameOf(Player), .actions = .init(&.{.{ .play_timeline = .{} }}) }}) }
//!     behaviour.OnAnimEvent{ .rules = .init(&.{.{ .event = "step", .actions = .init(&.{.{ .play_sound = .{ .sound = "sfx/step.wav" } }}) }}) }
//!
//! `OnAction` reads the `input.Actions` of the world, which the game runner fills from the `input.ActionMap`
//! fields of the game. `OnAnimEvent` reads the events of `anim`.
//!
//! A spawner that makes a prefab when its scene starts and then one every two seconds of game time:
//!
//!     behaviour.OnStart{ .rules = .init(&.{.{ .actions = .init(&.{.{ .spawn = .{ .prefab = "prefabs/bat.scene" } }}) }}) }
//!     behaviour.OnTimer{ .rules = .init(&.{.{ .seconds = 2, .times = 0, .actions = .init(&.{.{ .spawn = .{ .prefab = "prefabs/bat.scene" } }}) }}) }
//!
//! `OnTimer` waits with the timers of `timer`, which `install` installs.
//!
//! `send` tells game code that a rule ran. It writes a `Signal` with its name, the entity of the rule and the
//! other entity, and a system reads it:
//!
//!     behaviour.OnTouch{ .rules = .init(&.{.{ .other_has = scene.nameOf(Player), .actions = .init(&.{ .{ .send = .{ .name = "seed_eaten" } }, .{ .destroy = .{} } }) }}) }
//!
//!     world.addSystemIn(.post_update, .react, "score", score);
//!     fn score(in: ecs.EventReader(behaviour.Signal), seeds: ecs.Lookup(.{Seed}), game: ecs.ResMut(Game)) void {
//!         for (in.read()) |s| {
//!             if (!std.mem.eql(u8, s.name, "seed_eaten")) continue;
//!             game.get().score += seeds.get(Seed, s.entity).?.points;
//!         }
//!     }
//!
//! A game adds actions of its own. One is a struct whose fields a scene file saves, with a `run`:
//!
//!     pub const AddPoints = struct {
//!         points: u32 = 1,
//!
//!         pub fn run(a: *const AddPoints, r: *behaviour.Run) void {
//!             r.w.resource(Score).?.points += a.points;
//!         }
//!     };
//!
//! The game lists it in `pub const actions = .{AddPoints};`, beside its `components`, or calls
//! `registerAction`. A rule takes it in its `game` action, by the name of the type:
//! `.{ .game = .{ .AddPoints = .{ .points = 5 } } }` in a file, `.{ .game = .of(AddPoints, .{ .points = 5 }) }` in code.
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
const sync = @import("platform/sync.zig");
const timer = @import("timer.zig");
const transform = @import("transform.zig");

const Entity = ecs.Entity;

/// The entity an action changes: the entity of the rule, the other entity of its trigger, or the entity the
/// action's `entity` field holds. The other entity is the one that touches the rule's. A rule of `OnAnimEvent`,
/// `OnStart` or `OnTimer`, and one of `OnAction` without `touching`, have none, and an action that names it is
/// reported and does nothing.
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
        const template = r.w.resource(Behaviour).?.prefabs.get(a.prefab, &diag) catch |err| {
            var buf: [report.Reports.line_len]u8 = undefined;
            const why = if (err == error.FileNotFound) std.mem.print(&buf, "no prefab file '{s}'", .{a.prefab}) else std.mem.print(&buf, "{s}", .{if (diag.len > 0) diag.message() else @errorName(err)});
            return r.fail("spawn", why catch buf[0..]);
        };
        const at: Place = if (transform.world2D(r.w, e)) |g| .{ .flat = g.pos } else if (transform.world3D(r.w, e)) |g| .{ .space = g.pos } else .none;
        const scope: u32 = if (r.w.get(scene.SceneId, r.self)) |id| id.scope else if (r.w.get(scene.InScene, r.self)) |in| in.scope else 0;
        var cmd = r.w.commands();
        cmd.buf.record(cmd.sys, cmd.job, Queued, Queued.make, .{ .prefabs = r.w.resource(Behaviour).?.prefabs, .rule = r.trigger, .path = template.path, .at = at, .offset = a.offset, .scope = scope });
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
        const b = r.w.resource(Behaviour).?;
        b.next_scene.clearRetainingCapacity();
        b.next_rule.clearRetainingCapacity();
        b.next_scene.appendSlice(std.heap.c_allocator, a.scene) catch @panic("behaviour: out of memory");
        b.next_rule.appendSlice(std.heap.c_allocator, r.who(&buf)) catch @panic("behaviour: out of memory");
    }
};

/// What a `send` action writes to `ecs.Events(Signal)`, the queue `install` adds. Game code reads it with an
/// `ecs.EventReader(Signal)` in a system, or with an `ecs.Events(Signal).Cursor` outside one.
pub const Signal = struct {
    /// The name the action gives, valid for as long as the world. Compare it with `std.mem.eql`.
    name: []const u8,
    /// The entity of the rule. An action of the rule may have destroyed it: a reader that runs in the phase
    /// of the rule finds it alive, and a later one finds `World.isAlive` false and `World.get` null.
    entity: Entity,
    /// The other entity of the trigger, null in a rule that has none. It may be gone, as `entity` may.
    other: ?Entity,
};

/// Sends a `Signal` to game code, with the name, the entity of the rule and the other entity of its trigger.
/// It has no target: the signal holds both entities.
pub const Send = struct {
    pub const scene_hints = .{ .name = .{ .pick = .signal } };

    /// What the game reads as `Signal.name`, such as `seed_eaten`.
    name: []const u8 = "",

    fn run(a: *const Send, r: *Run) void {
        if (a.name.len == 0) return r.fail("send", "it has no name");
        r.w.resource(ecs.Events(Signal)).?.send(.{ .name = r.w.resource(Behaviour).?.signalName(a.name), .entity = r.self, .other = if (r.other.isNull()) null else r.other });
    }

    fn listNames(req: *const pick.Request, out: pick.ChoiceSink) pick.Answer {
        var seen: std.ArrayList([]const u8) = .empty;
        defer seen.deinit(std.heap.c_allocator);
        inline for (components) |Component| {
            var it = req.world.query(.{Component}).chunks();
            while (it.next()) |ch| for (ch.slice(Component)) |*on| {
                for (on.rules.slice()) |*rule| for (rule.actions.slice()) |action| {
                    if (action != .send or action.send.name.len == 0) continue;
                    const name = action.send.name;
                    const listed = for (seen.items) |old| {
                        if (std.mem.eql(u8, old, name)) break true;
                    } else false;
                    if (listed) continue;
                    seen.append(std.heap.c_allocator, name) catch @panic("behaviour: out of memory");
                    out.name(name);
                };
            };
        }
        return .listed;
    }
};

const ActionType = struct {
    name: []const u8,
    alignment: std.mem.Alignment,
    fields: reflect.Field,
    run: *const fn (value: *const anyopaque, r: *Run) void,
    initDefault: *const fn (bytes: []u8) void,
    read: *const fn (ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8) reflect.ReadError!void,
    write: *const fn (w: *std.Io.Writer, names: reflect.EntityNames, bytes: []const u8) reflect.WriteError!void,
    eql: *const fn (a: []const u8, b: []const u8) bool,

    fn of(T: type) *const ActionType {
        if (@typeInfo(T) != .@"struct") @compileError("behaviour: an action type is a struct: " ++ @typeName(T));
        if (!@hasDecl(T, "run") or @TypeOf(T.run) != fn (*const T, *Run) void) {
            @compileError("behaviour: " ++ @typeName(T) ++ " needs `pub fn run(a: *const " ++ @typeName(T) ++ ", r: *behaviour.Run) void`");
        }
        const name = comptime if (@hasDecl(T, "scene_name")) T.scene_name else reflect.shortTypeName(T);
        comptime reflect.validate(T, name);
        const S = struct {
            fn run(value: *const anyopaque, r: *Run) void {
                T.run(@ptrCast(@alignCast(value)), r);
            }
            fn initDefault(bytes: []u8) void {
                const p: *T = @ptrCast(@alignCast(bytes.ptr));
                p.* = reflect.zeroed(T);
                reflect.applyDefaults(T, p);
            }
            fn read(ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8) reflect.ReadError!void {
                try reflect.readValue(T, .{ .ctx = ctx, .node = node, .out = @ptrCast(@alignCast(bytes.ptr)), .into = .fresh });
            }
            fn write(w: *std.Io.Writer, names: reflect.EntityNames, bytes: []const u8) reflect.WriteError!void {
                try reflect.writeValue(T, w, names, @ptrCast(@alignCast(bytes.ptr)));
            }
            fn eql(a: []const u8, b: []const u8) bool {
                return reflect.eql(T, @ptrCast(@alignCast(a.ptr)), @ptrCast(@alignCast(b.ptr)));
            }
            const entry: ActionType = .{
                .name = name,
                .alignment = .of(T),
                .fields = reflect.describe(T, name, .{}),
                .run = run,
                .initDefault = initDefault,
                .read = read,
                .write = write,
                .eql = eql,
            };
        };
        return &S.entry;
    }
};

const action_types = struct {
    // zlinter-disable-next-line no_global_vars - action types belong to the types of the program, not to a run or a world
    var list: std.ArrayList(*const ActionType) = .empty;
    // zlinter-disable-next-line no_global_vars - action types belong to the types of the program, not to a run or a world
    var lock: sync.Mutex = .{};

    fn at(i: usize) *const ActionType {
        lock.lock();
        defer lock.unlock();
        return list.items[i];
    }
};

/// Registers the action type `T` of a game, so scene files and the editor know it by its name (`scene_name`, or
/// the short type name). The game runner registers each type of the game's `pub const actions = .{ ... };`
/// before it loads a scene; a game that owns its world calls this before it loads one. Registering a type
/// twice does nothing, and registering a different type with the same name panics. `T` is a struct with
/// `pub fn run(a: *const T, r: *behaviour.Run) void`, which runs when a rule that holds the action does. Its
/// fields are what a scene file saves, and it takes `scene_hints` as a component does.
pub fn registerAction(T: type) void {
    const ty = ActionType.of(T);
    action_types.lock.lock();
    defer action_types.lock.unlock();
    for (action_types.list.items) |have| {
        if (have == ty) return;
        if (std.mem.eql(u8, have.name, ty.name)) std.debug.panic("behaviour: two action types are called {s}", .{ty.name});
    }
    action_types.list.append(std.heap.c_allocator, ty) catch @panic("behaviour: out of memory");
}

/// An action of a type the game registered with `registerAction`. A scene file writes it by the name of the
/// type, as `.{ .AddPoints = .{ .points = 5 } }`. A file with an action this build has not registered still
/// loads: the action keeps the text of the file, a save writes it back, and it is reported once when its rule
/// runs.
pub const GameAction = struct {
    kind: ?*const ActionType = null,
    value: ?*const anyopaque = null,
    unread: ?*const reflect.DynamicOps.Kept = null,

    pub const scene_dynamic: reflect.DynamicOps = .{
        .what = "action type",
        .missing = "register it with `behaviour.registerAction` before the scene loads",
        .count = count,
        .name = name,
        .field = field,
        .alignment = alignment,
        .initDefault = initDefault,
        .read = read,
        .write = write,
        .eql = eql,
        .index = index,
        .payload = payload,
        .set = set,
        .keep = keep,
        .kept = kept,
    };

    /// The action `T` with the fields of `value`. Registers `T`.
    pub fn of(T: type, comptime value: T) GameAction {
        registerAction(T);
        const held = struct {
            const v: T = value;
        };
        return .{ .kind = ActionType.of(T), .value = &held.v };
    }

    /// The action as a `T`, or null when it holds another type or none.
    pub fn as(a: *const GameAction, T: type) ?*const T {
        if (a.kind != ActionType.of(T)) return null;
        return @ptrCast(@alignCast(a.value.?));
    }

    fn run(a: *const GameAction, r: *Run) void {
        if (a.unread) |u| {
            var buf: [report.Reports.line_len]u8 = undefined;
            return r.fail("game", std.mem.print(&buf, "this build has no action '{s}'", .{u.name}) catch buf[0..]);
        }
        const ty = a.kind orelse return r.fail("game", "it names no action of the game");
        ty.run(a.value.?, r);
    }

    fn count() usize {
        action_types.lock.lock();
        defer action_types.lock.unlock();
        return action_types.list.items.len;
    }
    fn name(i: usize) []const u8 {
        return action_types.at(i).name;
    }
    fn field(i: usize) *const reflect.Field {
        return &action_types.at(i).fields;
    }
    fn alignment(i: usize) std.mem.Alignment {
        return action_types.at(i).alignment;
    }
    fn initDefault(i: usize, bytes: []u8) void {
        action_types.at(i).initDefault(bytes);
    }
    fn read(i: usize, ctx: *reflect.ReadCtx, node: std.zig.Zoir.Node.Index, bytes: []u8) reflect.ReadError!void {
        try action_types.at(i).read(ctx, node, bytes);
    }
    fn write(i: usize, w: *std.Io.Writer, names: reflect.EntityNames, bytes: []const u8) reflect.WriteError!void {
        try action_types.at(i).write(w, names, bytes);
    }
    fn eql(i: usize, a: []const u8, b: []const u8) bool {
        return action_types.at(i).eql(a, b);
    }
    fn index(bytes: []const u8) ?usize {
        const a: *const GameAction = @ptrCast(@alignCast(bytes.ptr));
        const ty = a.kind orelse return null;
        action_types.lock.lock();
        defer action_types.lock.unlock();
        return std.mem.findScalar(*const ActionType, action_types.list.items, ty);
    }
    fn payload(bytes: []const u8) []const u8 {
        const a: *const GameAction = @ptrCast(@alignCast(bytes.ptr));
        const ty = a.kind orelse return &.{};
        return @as([*]const u8, @ptrCast(a.value.?))[0..ty.fields.size];
    }
    fn set(bytes: []u8, i: ?usize, mem: []u8) void {
        const a: *GameAction = @ptrCast(@alignCast(bytes.ptr));
        a.* = if (i) |k| .{ .kind = action_types.at(k), .value = mem.ptr } else .{};
    }
    fn keep(bytes: []u8, held: *const reflect.DynamicOps.Kept) void {
        const a: *GameAction = @ptrCast(@alignCast(bytes.ptr));
        a.* = .{ .unread = held };
    }
    fn kept(bytes: []const u8) ?*const reflect.DynamicOps.Kept {
        const a: *const GameAction = @ptrCast(@alignCast(bytes.ptr));
        return a.unread;
    }
};

/// What a rule does. `set`, `tween` and `play_clip` need `anim.install`, and `play_timeline` a
/// `TimelinePlayer`, which needs it too. `game` is an action of the game's own. An action that cannot run is
/// reported once and skipped; the actions after it still run.
pub const Action = union(enum) {
    destroy: Destroy,
    set: Set,
    tween: TweenTo,
    play_timeline: PlayTimeline,
    play_clip: PlayClip,
    spawn: Spawn,
    play_sound: PlaySound,
    change_scene: ChangeScene,
    send: Send,
    game: GameAction,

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
                .change_scene, .send, .game => .{ .self, Entity.null_entity },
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
                .send => |a| {
                    if (a.name.len == 0) out.problem("{s}actions[{d}]: no name: type the name the send action sends", .{ in, i });
                    continue;
                },
                .game => |a| {
                    if (a.unread) |u| {
                        out.problem("{s}actions[{d}]: this build has no action '{s}': it is kept as the file has it and does not run", .{ in, i, u.name });
                    } else if (a.kind == null) out.problem("{s}actions[{d}]: no action: pick the one of the game the rule runs", .{ in, i });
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

/// What an action runs with: the `run` of an action type of the game takes it.
pub const Run = struct {
    w: *ecs.World,
    /// The name of the component of the rule, such as `OnTouch`.
    trigger: []const u8,
    /// The entity of the rule.
    self: Entity,
    /// The other entity of the trigger, the null entity in a rule that has none.
    other: Entity = Entity.null_entity,
    /// The other entity was destroyed, as at the exit it sends: an action on it is skipped with no report.
    other_gone: bool = false,

    fn actions(r: *Run, list: []const Action) void {
        for (list) |*action| switch (action.*) {
            inline else => |*a| a.run(r),
        };
    }

    /// The entity `target` names; `entity` is the one `.entity` uses. Null, reported as `fail` reports, when `target`
    /// is `.other` and the rule has none, or the entity is null or gone; null with no report when `target` is `.other`
    /// and `other_gone`. `action` is the name the report gives the action.
    pub fn entityOf(r: *Run, o: struct { target: Target, entity: Entity, action: []const u8 }) ?Entity {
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
        if (o.target == .other and r.other_gone) return null;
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

    /// Reports that the action called `action` did nothing and `why`, once for each rule entity and text.
    pub fn fail(r: *Run, action: []const u8, why: []const u8) void {
        var buf: [report.Reports.line_len]u8 = undefined;
        r.w.resource(Behaviour).?.reportOnce(r.w, "{s}: the {s} action does nothing: {s}", .{ r.who(&buf), action, why });
    }
};

/// Rules that each run their actions when another entity starts to touch this one, or stops: a trigger or a
/// collision, in 2D or 3D. The entity needs a body and a collider.
pub const OnTouch = struct {
    pub const scene_group = "Behaviour";
    pub const scene_needs = .{ .install = @import("behaviour.zig"), .call = "behaviour.install" };

    pub const On = enum {
        /// The tick the touch starts.
        enter,
        /// The tick the touch ends, once per touch.
        exit,
    };

    pub const Rule = struct {
        pub const scene_hints = .{ .other_has = .{ .pick = .component } };

        on: On = .enter,
        /// The touch counts only when the other entity has the component of this name. Empty: any entity.
        other_has: []const u8 = "",
        /// Run in order.
        actions: reflect.BoundedList(Action, 4) = .{},
    };

    /// Each runs on its own touch, in order. Several can have the same `on`.
    rules: reflect.BoundedList(Rule, 4) = .{},

    pub fn onTriggerEnter(t: *OnTouch, go: ecs.GameObject, other: ecs.GameObject) void {
        t.touched(.{ .go = go, .other = other, .on = .enter });
    }

    pub fn onTriggerExit(t: *OnTouch, go: ecs.GameObject, other: ecs.GameObject) void {
        t.touched(.{ .go = go, .other = other, .on = .exit });
    }

    pub fn onCollisionEnter(t: *OnTouch, go: ecs.GameObject, other: ecs.GameObject) void {
        t.touched(.{ .go = go, .other = other, .on = .enter });
    }

    pub fn onCollisionExit(t: *OnTouch, go: ecs.GameObject, other: ecs.GameObject) void {
        t.touched(.{ .go = go, .other = other, .on = .exit });
    }

    fn touched(t: *const OnTouch, o: struct { go: ecs.GameObject, other: ecs.GameObject, on: On }) void {
        const w = o.go.world();
        const b = w.resource(Behaviour) orelse return;
        const self = o.go.entity();
        const other = o.other.entity();
        const gone = !w.isAlive(other);
        var at_enter: u8 = 0;
        if (o.on == .exit) {
            for (b.exit_rule_fits.items, 0..) |f, i| {
                if (!f.self.eql(self) or !f.other.eql(other)) continue;
                at_enter = f.fitted_rules;
                _ = b.exit_rule_fits.swapRemove(i);
                break;
            }
        }
        var fits: u8 = 0;
        var keep = false;
        for (t.rules.slice(), 0..) |*rule, i| {
            const bit = @as(u8, 1) << @intCast(i);
            const fit = if (gone and rule.other_has.len > 0) at_enter & bit != 0 else b.otherFits(.{ .w = w, .trigger = "OnTouch", .other_has = rule.other_has, .other = other });
            if (fit) fits |= bit;
            keep = keep or (rule.on == .exit and rule.other_has.len > 0);
            if (rule.on != o.on or !fit) continue;
            var run: Run = .{ .w = w, .trigger = "OnTouch", .self = self, .other = other, .other_gone = gone };
            run.actions(rule.actions.slice());
        }
        if (o.on == .exit or !keep) return;
        var kept: usize = 0;
        for (b.exit_rule_fits.items) |f| {
            if (!w.isAlive(f.self)) continue;
            b.exit_rule_fits.items[kept] = f;
            kept += 1;
        }
        b.exit_rule_fits.shrinkRetainingCapacity(kept);
        b.exit_rule_fits.append(std.heap.c_allocator, .{ .self = self, .other = other, .fitted_rules = fits }) catch @panic("behaviour: out of memory");
    }

    pub fn sceneNotes(t: *const OnTouch, w: *ecs.World, e: Entity, out: *registry.Notes) void {
        if (t.rules.len == 0) out.problem("no rules: the component does nothing", .{});
        for (t.rules.slice(), 0..) |*rule, i| Action.notes(.{ .list = rule.actions.slice(), .w = w, .e = e, .out = out, .other = true, .rule = i });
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
                var run: Run = .{ .w = w, .trigger = "OnAction", .self = e };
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
                var run: Run = .{ .w = w, .trigger = "OnAnimEvent", .self = e };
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
                var run: Run = .{ .w = w, .trigger = "OnAnimEvent", .self = ev.entity };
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

/// Rules that each run their actions once, when the entity is loaded with its scene or spawned: in the first
/// update of the world that has the entity, after the systems of `.update`. A rule has no other entity.
pub const OnStart = struct {
    pub const scene_group = "Behaviour";
    pub const scene_needs = .{ .install = @import("behaviour.zig"), .call = "behaviour.install" };
    pub const scene_hints = .{ .ran = .{ .hidden = true } };

    pub const Rule = struct {
        /// Run in order.
        actions: reflect.BoundedList(Action, 4) = .{},
    };

    /// Run in order.
    rules: reflect.BoundedList(Rule, 4) = .{},
    /// The rules have run. A scene saved after that holds it, so `scene.reload` and a load of that file do
    /// not run them again.
    ran: bool = false,

    pub fn start(t: *OnStart, go: ecs.GameObject) void {
        const w = go.world();
        if (w.resource(Behaviour) == null) return;
        if (t.ran) return;
        t.ran = true;
        for (t.rules.slice()) |*rule| {
            var run: Run = .{ .w = w, .trigger = "OnStart", .self = go.entity() };
            run.actions(rule.actions.slice());
        }
    }

    pub fn sceneNotes(t: *const OnStart, w: *ecs.World, e: Entity, out: *registry.Notes) void {
        if (t.rules.len == 0) out.problem("no rules: the component does nothing", .{});
        for (t.rules.slice(), 0..) |*rule, i| Action.notes(.{ .list = rule.actions.slice(), .w = w, .e = e, .out = out, .other = false, .rule = i });
    }
};

/// Rules that each run their actions after a wait, once or again and again. Each rule has a `timer.Timer` of
/// its own, which starts in the first update of the world that has the entity and ends with the entity or
/// the component. A rule runs in the tick its timer fires, in `.update`, in the set `.time`, and has no
/// other entity. The timers send no `timer.Fired`.
pub const OnTimer = struct {
    pub const scene_group = "Behaviour";
    pub const scene_needs = .{ .install = @import("behaviour.zig"), .call = "behaviour.install" };
    pub const scene_hints = .{ .timers = .{ .hidden = true }, .runs = .{ .hidden = true } };

    pub const Rule = struct {
        pub const scene_hints = .{ .seconds = .{ .min = 0, .step = 0.1 } };

        /// Seconds before the first run, and between two runs. 0 runs on every tick that has time to step.
        seconds: f32 = 0,
        /// How many times the rule runs. 0 runs until the entity or the component goes.
        times: u32 = 1,
        /// `.scaled` waits in game time, which `time_scale` slows and a pause stops. `.unscaled` waits in
        /// real time, through both.
        clock: timer.Clock = .scaled,
        /// Run in order.
        actions: reflect.BoundedList(Action, 4) = .{},
    };

    /// Each waits on its own.
    rules: reflect.BoundedList(Rule, max_rules) = .{},
    /// The id of the timer of each rule, 0 before it starts. A scene saved while the game runs holds it.
    timers: [max_rules]u32 = @splat(0),
    /// How many times each rule has run. A scene saved while the game runs holds it, so a loaded rule runs
    /// only the times it has left.
    runs: [max_rules]u32 = @splat(0),

    const max_rules = 4;

    fn runDue(w: *ecs.World) void {
        const b = w.resource(Behaviour) orelse return;
        const timers = w.resource(timer.Timers).?;
        b.waiting.clearRetainingCapacity();
        var it = w.query(.{*OnTimer}).chunks();
        while (it.next()) |ch| for (ch.entities(), ch.slice(OnTimer)) |e, *on| {
            for (on.rules.slice(), 0..) |*rule, i| {
                if (rule.times != 0 and on.runs[i] >= rule.times) continue;
                if (on.timers[i] == 0 or std.sort.binarySearch(Behaviour.RuleTimer, b.rule_timers.items, on.timers[i], Behaviour.RuleTimer.order) == null) {
                    on.timers[i] = timers.after(.{ .seconds = rule.seconds, .times = if (rule.times == 0) 0 else rule.times - on.runs[i], .clock = rule.clock, .send = false });
                    b.rule_timers.append(std.heap.c_allocator, .{ .id = on.timers[i], .ran_before = on.runs[i] }) catch @panic("behaviour: out of memory");
                }
                b.waiting.append(std.heap.c_allocator, .{ .id = on.timers[i], .entity = e, .rule = i }) catch @panic("behaviour: out of memory");
            }
        };
        std.mem.sort(Behaviour.Waiting, b.waiting.items, {}, Behaviour.Waiting.before);
        var kept: usize = 0;
        for (b.rule_timers.items) |made| {
            const found = std.sort.binarySearch(Behaviour.Waiting, b.waiting.items, made.id, Behaviour.Waiting.order) orelse {
                timers.cancel(made.id);
                continue;
            };
            const at = b.waiting.items[found];
            const on = w.get(OnTimer, at.entity).?;
            const rule = &on.rules.buf[at.rule];
            const due = made.ran_before + (timers.firedCount(made.id) orelse 0);
            while (on.runs[at.rule] < due) {
                on.runs[at.rule] += 1;
                var run: Run = .{ .w = w, .trigger = "OnTimer", .self = at.entity };
                run.actions(rule.actions.slice());
            }
            if (rule.times != 0 and on.runs[at.rule] >= rule.times) continue;
            b.rule_timers.items[kept] = made;
            kept += 1;
        }
        b.rule_timers.shrinkRetainingCapacity(kept);
    }

    pub fn sceneNotes(t: *const OnTimer, w: *ecs.World, e: Entity, out: *registry.Notes) void {
        if (t.rules.len == 0) out.problem("no rules: the component does nothing", .{});
        for (t.rules.slice(), 0..) |*rule, i| {
            if (rule.seconds < 0) out.problem("rules[{d}]: seconds is below 0: the rule runs on every tick", .{i});
            Action.notes(.{ .list = rule.actions.slice(), .w = w, .e = e, .out = out, .other = false, .rule = i });
        }
    }
};

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ OnTouch, OnAction, OnAnimEvent, OnStart, OnTimer };

const Behaviour = struct {
    reg: *const registry.Registry,
    prefabs: *scene.Prefabs,
    reported: std.ArrayList(u64) = .empty,
    next_scene: std.ArrayList(u8) = .empty,
    next_rule: std.ArrayList(u8) = .empty,
    touching: std.ArrayList(Pair) = .empty,
    exit_rule_fits: std.ArrayList(ExitRuleFit) = .empty,
    seen_updates: std.ArrayList(u64) = .empty,
    sent: std.ArrayList(Sent) = .empty,
    rule_timers: std.ArrayList(RuleTimer) = .empty,
    waiting: std.ArrayList(Waiting) = .empty,
    signal_names: std.ArrayList(std.ArrayList(u8)) = .empty,

    const Pair = struct { self: Entity, other: Entity };

    const ExitRuleFit = struct { self: Entity, other: Entity, fitted_rules: u8 };

    const Sent = struct { entity: Entity, name: []const u8 };

    const RuleTimer = struct {
        id: u32,
        ran_before: u32,

        fn order(id: u32, item: RuleTimer) std.math.Order {
            return std.math.order(id, item.id);
        }
    };

    const Waiting = struct {
        id: u32,
        entity: Entity,
        rule: usize,

        fn before(_: void, a: Waiting, b: Waiting) bool {
            return a.id < b.id;
        }

        fn order(id: u32, item: Waiting) std.math.Order {
            return std.math.order(id, item.id);
        }
    };

    pub fn deinit(b: *Behaviour) void {
        b.touching.deinit(std.heap.c_allocator);
        b.exit_rule_fits.deinit(std.heap.c_allocator);
        b.seen_updates.deinit(std.heap.c_allocator);
        b.sent.deinit(std.heap.c_allocator);
        b.rule_timers.deinit(std.heap.c_allocator);
        b.waiting.deinit(std.heap.c_allocator);
        b.reported.deinit(std.heap.c_allocator);
        b.next_scene.deinit(std.heap.c_allocator);
        b.next_rule.deinit(std.heap.c_allocator);
        for (b.signal_names.items) |*name| name.deinit(std.heap.c_allocator);
        b.signal_names.deinit(std.heap.c_allocator);
    }

    fn signalName(b: *Behaviour, name: []const u8) []const u8 {
        for (b.signal_names.items) |kept| if (std.mem.eql(u8, kept.items, name)) return kept.items;
        var kept: std.ArrayList(u8) = .empty;
        kept.appendSlice(std.heap.c_allocator, name) catch @panic("behaviour: out of memory");
        b.signal_names.append(std.heap.c_allocator, kept) catch @panic("behaviour: out of memory");
        return kept.items;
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
/// registry. The `OnAction` rules run in `.update` with the game's systems, the `OnAnimEvent` rules in the set
/// `.react`, after the animation step, and the `OnTimer` rules in the set `.time`, after the timer step of
/// `timer.install`, which this calls. `OnTouch` and `OnStart` are scripts. It adds the queue of `Signal`, which the
/// `send` actions write to. Calling it again does nothing.
pub fn install(w: *ecs.World, o: struct { prefabs: *scene.Prefabs }) void {
    if (!w.firstInstall(@This())) return;
    w.insertResource(Behaviour{ .reg = o.prefabs.reg, .prefabs = o.prefabs });
    w.addEvents(anim.Event);
    w.addEvents(Signal);
    timer.install(w);
    w.addSystemIn(.update, .time, "behaviour_timers", OnTimer.runDue);
    w.addSystemIn(.update, .game, "behaviour_actions", OnAction.runPressed);
    w.addSystemIn(.update, .react, "behaviour_anim_events", OnAnimEvent.runSent);
    const picks = pick.Table.of(w);
    picks.register(.clip, clip_set, PlayClip.listClips);
    picks.register(.action, "", OnAction.listActions);
    picks.register(.signal, "", Send.listNames);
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
