//! Rules a scene file holds as components, so the editor writes them and changing one needs no rebuild.
//! `OnTouch` runs a list of actions when another entity starts to touch its own.
//!
//!     behaviour.install(world, .{ .registry = ctx.registry });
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
//! Every action names its entity: the entity of the rule, which is the default, the other one or an entity
//! of the scene. An action can also change a field, play a timeline or play a sprite clip. Those go through
//! `anim`, so the game calls `anim.install`:
//!
//!     behaviour.OnTouch{ .actions = .init(&.{
//!         .{ .tween = .{ .target = .entity, .entity = door, .path = "Transform2D.pos.y", .to = .of(-64), .seconds = 0.5, .ease = .out_quad } },
//!         .{ .play_clip = .{ .clip = "pressed" } },
//!     }) }
//!
//! The physics raises the touch: the entity needs a body and a collider, and its layer has to touch the
//! other's. `physics2d.CollisionEvents` and `physics3d.CollisionEvents` say which pairs raise events.
const anim = @import("anim/anim.zig");
const ecs = @import("ecs/ecs.zig");
const pick = @import("scene/pick.zig");
const reflect = @import("scene/reflect.zig");
const registry = @import("scene/registry.zig");
const report = @import("report.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");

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

/// What a rule does. `set`, `tween` and `play_clip` need `anim.install`, and `play_timeline` a
/// `TimelinePlayer`, which needs it too. An action that cannot run is reported once and skipped; the
/// actions after it still run.
pub const Action = union(enum) {
    destroy: Destroy,
    set: Set,
    tween: TweenTo,
    play_timeline: PlayTimeline,
    play_clip: PlayClip,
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

    fn fail(t: *Touch, action: []const u8, why: []const u8) void {
        if (t.w.get(scene.Name, t.self)) |n| {
            t.b.reportOnce(t.w, "OnTouch of '{s}': the {s} action does nothing: {s}", .{ n.str, action, why });
        } else t.b.reportOnce(t.w, "OnTouch of entity {d}: the {s} action does nothing: {s}", .{ t.self.toBits(), action, why });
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
            const target, const entity = switch (action) {
                inline else => |a| .{ a.target, a.entity },
            };
            const picked = target == .entity and w.isAlive(entity);
            if (target == .entity and entity.isNull()) out.problem("actions[{d}]: no entity: pick the one the {s} action changes", .{ i, @tagName(action) });
            if (action == .destroy or action == .play_timeline) continue;
            const an = w.resource(anim.Anim) orelse {
                out.problem("actions[{d}]: {s} needs anim.install, which this game has not called", .{ i, @tagName(action) });
                continue;
            };
            const path, const to = switch (action) {
                .set => |a| .{ a.path, a.to },
                .tween => |a| .{ a.path, a.to },
                .destroy, .play_timeline, .play_clip => continue,
            };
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
    reported: std.ArrayList(u64) = .empty,

    pub fn deinit(b: *Behaviour) void {
        b.reported.deinit(std.heap.c_allocator);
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

/// Makes the rules of `w` run. `registry` is the one the scenes of the world load with; it must outlive
/// the world. Calling it again does nothing.
pub fn install(w: *ecs.World, o: struct { registry: *const registry.Registry }) void {
    if (!w.firstInstall(@This())) return;
    w.insertResource(Behaviour{ .reg = o.registry });
    pick.Table.of(w).register(.clip, clip_set, PlayClip.listClips);
}
