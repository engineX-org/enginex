//! Rules a scene file holds as components, so the editor writes them and changing one needs no rebuild.
//! `OnTouch` runs a list of actions when another entity starts to touch its own.
//!
//!     behaviour.install(world, .{ .registry = ctx.registry });
//!
//!     _ = world.spawn(.{
//!         Transform2D{ .pos = at },
//!         physics2d.Body2D{ .kind = .static },
//!         L.Collider2D{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true },
//!         behaviour.OnTouch{ .other_has = scene.nameOf(Player), .actions = .init(&.{.{ .destroy = .self }}) },
//!     });
//!
//! In a scene or prefab file the same rule is
//! `.OnTouch = .{ .other_has = "Player", .actions = .{ .{ .destroy = .self } } }`.
//!
//! The physics raises the touch: the entity needs a body and a collider, and its layer has to touch the
//! other's. `physics2d.CollisionEvents` and `physics3d.CollisionEvents` say which pairs raise events.
const ecs = @import("ecs/ecs.zig");
const reflect = @import("scene/reflect.zig");
const registry = @import("scene/registry.zig");
const report = @import("report.zig");
const std = @import("std");

const Entity = ecs.Entity;

/// An entity of a touch, seen from the rule: its own or the one that touched it.
pub const Who = enum { self, other };

pub const Action = union(enum) {
    /// Destroys the entity at the end of the phase.
    destroy: Who,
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
            const i = b.reg.find(t.other_has) orelse return b.reportUnknown(w, t.other_has);
            if (!w.hasId(other.entity(), b.reg.ids[i])) return;
        }
        for (t.actions.slice()) |action| switch (action) {
            .destroy => |who| (if (who == .self) go else other).destroy(),
        };
    }

    pub fn sceneNotes(t: *const OnTouch, w: *ecs.World, e: Entity, out: *registry.Notes) void {
        if (t.actions.len == 0) out.problem("no actions: the rule does nothing", .{});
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
    unknown: std.ArrayList(u64) = .empty,

    pub fn deinit(b: *Behaviour) void {
        b.unknown.deinit(std.heap.c_allocator);
    }

    fn has(b: *const Behaviour, w: *ecs.World, e: Entity, component: []const u8) bool {
        const i = b.reg.find(component) orelse return false;
        return w.hasId(e, b.reg.ids[i]);
    }

    fn reportUnknown(b: *Behaviour, w: *ecs.World, name: []const u8) void {
        const hash = std.hash.Wyhash.hash(0, name);
        if (std.mem.findScalar(u64, b.unknown.items, hash) != null) return;
        b.unknown.append(std.heap.c_allocator, hash) catch @panic("behaviour: out of memory");
        report.add(w, "OnTouch: the game has no component '{s}', so the rules whose .other_has names it never run", .{name});
    }
};

/// Makes the rules of `w` run. `registry` is the one the scenes of the world load with; it must outlive
/// the world. Calling it again does nothing.
pub fn install(w: *ecs.World, o: struct { registry: *const registry.Registry }) void {
    if (!w.firstInstall(@This())) return;
    w.insertResource(Behaviour{ .reg = o.registry });
}
