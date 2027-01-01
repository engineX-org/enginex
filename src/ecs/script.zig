//! Scripts. A script is a component struct with optional hooks:
//!
//!     pub fn start(self: *T, go: ecs.GameObject) void       // once, before the first update
//!     pub fn update(self: *T, go: ecs.GameObject) void      // every `.update` phase
//!     pub fn onDestroy(self: *T, go: ecs.GameObject) void   // when the entity is destroyed
//!
//! Physics hooks, called by the 2D physics layer (`src/physics`) once per tick after the
//! step, on both entities of a pair:
//!
//!     pub fn onCollisionEnter(self: *T, go: ecs.GameObject, other: ecs.GameObject) void
//!     pub fn onCollisionExit(...) / onTriggerEnter(...) / onTriggerExit(...)
//!
//! (`go` may be left out of any hook.) Scripts are registered automatically the first time an
//! entity gets one (`world.registerScript(T)` is an optional explicit call). Hooks run on the
//! calling thread after the `.update` systems, one loop per script type over the archetypes that
//! have it, with static dispatch. Structural changes made through the `GameObject` are deferred
//! to the sync at the end of the phase.
const arch_mod = @import("archetype.zig");
const cfg = @import("config.zig");
const cmds = @import("commands.zig");
const events = @import("events.zig");
const prof = @import("prof.zig");
const reg = @import("registry.zig");
const std = @import("std");
const system = @import("system.zig");
const transform = @import("../transform.zig");
const World = @import("world.zig").World;

const Entity = cfg.Entity;

/// Hooks the physics layer calls, in the order of `EventKind`.
pub const event_hook_names = [_][:0]const u8{ "onCollisionEnter", "onCollisionExit", "onTriggerEnter", "onTriggerExit" };
pub const event_hook_count = event_hook_names.len;

pub const EventKind = enum(u8) { collision_enter, collision_exit, trigger_enter, trigger_exit };

/// True when `T.name` is a script hook: a function taking `*T` followed by `GameObject`
/// parameters only, between `min_go` and `max_go` of them. A method with the same name but other
/// parameters (an emitter's `update(self, dt: f32)`) is not a hook, so plain components can have
/// such methods. A function that starts like a hook but has the wrong count is a compile error.
pub fn isHook(T: type, comptime name: []const u8, comptime min_go: usize, comptime max_go: usize) bool {
    switch (@typeInfo(T)) {
        .@"struct", .@"union" => {},
        else => return false,
    }
    if (!@hasDecl(T, name)) return false;
    const info = switch (@typeInfo(@TypeOf(@field(T, name)))) {
        .@"fn" => |f| f,
        else => return false,
    };
    const ps = info.param_types;
    if (ps.len == 0 or ps[0] != *T) return false;
    inline for (ps[1..]) |p| if (p != GameObject) return false;
    const n_go = ps.len - 1;
    if (n_go < min_go or n_go > max_go) @compileError(std.fmt.comptimePrint(
        "script hook {s}.{s} takes {d} GameObject parameters, expected {d} to {d}",
        .{ @typeName(T), name, n_go, min_go, max_go },
    ));
    return true;
}

pub fn hasStart(T: type) bool {
    return isHook(T, "start", 0, 1);
}
pub fn hasUpdate(T: type) bool {
    return isHook(T, "update", 0, 1);
}
pub fn hasOnDestroy(T: type) bool {
    return isHook(T, "onDestroy", 0, 1);
}
/// Event hooks take the other entity, and optionally their own entity first.
pub fn hasEventHookNamed(T: type, comptime name: []const u8) bool {
    return isHook(T, name, 1, 2);
}

fn hasEventHook(T: type) bool {
    inline for (event_hook_names) |n| if (hasEventHookNamed(T, n)) return true;
    return false;
}

pub fn hasHooks(T: type) bool {
    return hasStart(T) or hasUpdate(T) or hasOnDestroy(T) or hasEventHook(T);
}

/// The script's view of its entity. A small value (world pointer plus handle).
pub const GameObject = struct {
    w: *World,
    e: Entity,

    pub fn entity(go: GameObject) Entity {
        return go.e;
    }
    pub fn world(go: GameObject) *World {
        return go.w;
    }
    pub fn get(go: GameObject, T: type) ?*T {
        return go.w.get(T, go.e);
    }
    pub fn has(go: GameObject, T: type) bool {
        return go.w.has(T, go.e);
    }
    /// Deferred to the next sync.
    pub fn add(go: GameObject, comp: anytype) void {
        var c = go.w.commands();
        c.add(go.e, comp);
    }
    /// Deferred to the next sync.
    pub fn remove(go: GameObject, T: type) void {
        var c = go.w.commands();
        c.remove(go.e, T);
    }
    /// Deferred to the next sync.
    pub fn destroy(go: GameObject) void {
        var c = go.w.commands();
        c.destroy(go.e);
    }
    /// Delta time of the running phase, seconds.
    pub fn dt(go: GameObject) f32 {
        return go.w.time().dt;
    }

    /// `Transform2D.pos`: the position relative to the parent, or in the world for an entity with none. Panics
    /// when the entity has no `Transform2D`.
    pub fn pos2D(go: GameObject) transform.Vec2 {
        return go.transform2D().pos;
    }

    /// Writes `Transform2D.pos`, which moves the entity smoothly between the rendered frames;
    /// `transform.teleport2D` jumps instead.
    pub fn setPos2D(go: GameObject, pos: transform.Vec2) void {
        go.transform2D().pos = pos;
    }

    /// `Transform3D.pos`, as `pos2D` is for 2D. Panics when the entity has no `Transform3D`.
    pub fn pos3D(go: GameObject) transform.Vec3 {
        return go.transform3D().pos;
    }

    /// Writes `Transform3D.pos`, as `setPos2D` does for 2D.
    pub fn setPos3D(go: GameObject, pos: transform.Vec3) void {
        go.transform3D().pos = pos;
    }

    fn transform2D(go: GameObject) *transform.Transform2D {
        return go.w.get(transform.Transform2D, go.e) orelse @panic("ecs: GameObject: the entity has no Transform2D");
    }

    fn transform3D(go: GameObject) *transform.Transform3D {
        return go.w.get(transform.Transform3D, go.e) orelse @panic("ecs: GameObject: the entity has no Transform3D");
    }

    /// `Commands.spawn` on the world's commands, applied at the sync after the phase.
    pub fn spawn(go: GameObject, comps: anytype) cmds.Pending {
        var c = go.w.commands();
        return c.spawn(comps);
    }

    /// `Commands.instantiate` on the world's commands, applied at the sync after the phase.
    pub fn instantiate(go: GameObject, path: []const u8) cmds.Pending {
        var c = go.w.commands();
        return c.instantiate(path);
    }

    /// Sends `ev` to the queue `Events(T)`, which `World.addEvents(T)` added, as an `EventWriter(T)` does. A reader that
    /// runs after the hook reads it in the same update, and one that ran before it in the next.
    pub fn sendEvent(go: GameObject, T: type, ev: T) void {
        const q = go.w.resource(events.Events(T)) orelse @panic("ecs: GameObject.sendEvent needs the events " ++ @typeName(T) ++ " but World.addEvents never added them");
        q.send(ev);
    }
};

/// Commands recorded by script hooks sort after those of every system.
pub const script_sys: u32 = std.math.maxInt(u32);

pub const Entry = struct {
    comp: u16,
    pending: std.ArrayList(Entity) = .empty,
    archs: std.ArrayList(u32) = .empty,
    seen: u32 = 0,
    startFn: *const fn (*World, *Entry) void,
    updateFn: *const fn (*World, *Entry) void,
    destroyFn: ?*const fn (*World, Entity, *anyopaque) void,
    /// Physics hooks, indexed by `EventKind`: (world, this entity, the other entity).
    event_fns: [event_hook_count]?*const fn (*World, Entity, Entity) void,

    pub fn create(alloc: std.mem.Allocator, T: type, comp: u16) *Entry {
        const e = alloc.create(Entry) catch @panic("ecs: out of memory (script)");
        e.* = .{
            .comp = comp,
            .startFn = startAll(T),
            .updateFn = updateAll(T),
            .destroyFn = if (comptime hasOnDestroy(T)) destroyOne(T) else null,
            .event_fns = eventFns(T),
        };
        return e;
    }

    pub fn destroy(e: *Entry, alloc: std.mem.Allocator) void {
        e.pending.deinit(alloc);
        e.archs.deinit(alloc);
        alloc.destroy(e);
    }
};

inline fn callHook(comptime f: anytype, self: anytype, go: GameObject) void {
    const n = @typeInfo(@TypeOf(f)).@"fn".param_types.len;
    if (n == 1) f(self) else f(self, go);
}

fn startAll(T: type) *const fn (*World, *Entry) void {
    return struct {
        fn run(w: *World, entry: *Entry) void {
            if (comptime !hasStart(T)) return;
            var i: usize = 0;
            while (i < entry.pending.items.len) : (i += 1) {
                const e = entry.pending.items[i];
                const p = w.get(T, e) orelse continue;
                callHook(T.start, p, .{ .w = w, .e = e });
            }
            entry.pending.clearRetainingCapacity();
        }
    }.run;
}

fn updateAll(T: type) *const fn (*World, *Entry) void {
    return struct {
        fn run(w: *World, entry: *Entry) void {
            if (comptime !hasUpdate(T)) return;
            const n_arch: u32 = @intCast(w.archetypes.items.len);
            while (entry.seen < n_arch) : (entry.seen += 1) {
                const a = w.archetypes.items[entry.seen];
                if (a.mask.has(entry.comp)) entry.archs.append(w.alloc, a.id) catch @panic("ecs: out of memory (scripts)");
            }
            for (entry.archs.items) |aid| {
                const a = w.archetypes.items[aid];
                const col: usize = if (@sizeOf(T) > 0) a.col_slot[entry.comp] else 0;
                for (a.chunks.items) |ch| {
                    const ents: [*]const Entity = @ptrCast(@alignCast(ch.data));
                    const base: [*]T = if (@sizeOf(T) > 0) @ptrCast(@alignCast(ch.data + a.offs[col])) else @ptrFromInt(@alignOf(T));
                    var i: u32 = 0;
                    while (i < ch.count) : (i += 1) {
                        callHook(T.update, &base[i], .{ .w = w, .e = ents[i] });
                    }
                }
            }
        }
    }.run;
}

fn destroyOne(T: type) *const fn (*World, Entity, *anyopaque) void {
    return struct {
        fn run(w: *World, e: Entity, p: *anyopaque) void {
            callHook(T.onDestroy, @as(*T, @ptrCast(@alignCast(p))), .{ .w = w, .e = e });
        }
    }.run;
}

fn eventFns(T: type) [event_hook_count]?*const fn (*World, Entity, Entity) void {
    var out: [event_hook_count]?*const fn (*World, Entity, Entity) void = @splat(null);
    inline for (event_hook_names, 0..) |name, i| {
        if (comptime hasEventHookNamed(T, name)) {
            out[i] = struct {
                fn run(w: *World, e: Entity, other: Entity) void {
                    const p = w.get(T, e) orelse return;
                    const f = @field(T, name);
                    const n = @typeInfo(@TypeOf(f)).@"fn".param_types.len;
                    const go: GameObject = .{ .w = w, .e = e };
                    const og: GameObject = .{ .w = w, .e = other };
                    if (n == 2) f(p, og) else f(p, go, og);
                }
            }.run;
        }
    }
    return out;
}

/// Calls the `kind` hook of every script component on `e`, in script registration order.
pub fn runEventHooks(w: *World, kind: EventKind, e: Entity, other: Entity) void {
    const k = @backingInt(kind);
    for (w.scripts.items) |entry| {
        const f = entry.event_fns[k] orelse continue;
        f(w, e, other);
    }
}

/// Start hooks of new instances, then the update loop, for every script type in registration order.
pub fn runAll(w: *World) void {
    if (w.scripts.items.len == 0) return;
    const z = prof.zone("ecs.scripts");
    defer z.end();
    const prev = system.current_sys;
    system.current_sys = script_sys;
    defer system.current_sys = prev;
    for (w.scripts.items) |entry| {
        entry.startFn(w, entry);
        entry.updateFn(w, entry);
    }
}

pub fn runDestroyHooks(w: *World, a: *const arch_mod.Archetype, e: Entity, chunk: u32, row: u32) void {
    for (w.scripts.items) |entry| {
        const f = entry.destroyFn orelse continue;
        if (!a.mask.has(entry.comp)) continue;
        const col = a.col_slot[entry.comp];
        const p: *anyopaque = if (col == arch_mod.none_col) @ptrFromInt(1) else a.cellPtr(chunk, row, col);
        f(w, e, p);
    }
}
