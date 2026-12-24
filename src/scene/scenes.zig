//! Loading and unloading whole scene files while a game runs: `scene.Scenes`.
//!
//!     var scenes = scene.Scenes.init(gpa, &world, &prefabs);
//!     defer scenes.deinit();
//!     _ = try scenes.change("scenes/title.scene", .{});     // the one scene there is, now
//!     _ = try scenes.change("scenes/chapter1.scene", .{});  // title goes, chapter1 comes
//!     _ = try scenes.load("scenes/hud.scene", .{});         // additive: stays beside chapter1
//!     scenes.unload("scenes/hud.scene");
//!
//! A scene file is the same file the editor edits, so what it holds (nested scenes, prefab trees) comes
//! with it. `load` adds the entities of a file; `unload` destroys what that load made; `change` loads
//! the new scene first and unloads every other one only when it loaded, so a file that does not parse
//! leaves the running scenes alone. Each loaded scene is kept under its path, once.
//!
//! Every load has its own `SceneId.scope` (`result.scope`), so two scenes can hold entities of the same
//! name and id: `#Name` in a timeline or tween finds the entity of its own load. `scene.save` and
//! `scene.reload` take one scene at a time through that scope. The numbers come from the world, so
//! any number of `Scenes` can load into one world.
//!
//! Call these between ticks, not from a system: they spawn and destroy entities directly. Entity
//! handles from an unloaded scene are dead; find entities again in the `LoadResult` the call returns
//! (`result.find(id)`), which stays valid until the scene is unloaded.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const loader = @import("loader.zig");

const Allocator = std.mem.Allocator;

pub const Error = loader.LoadError || error{AlreadyLoaded};

const Slot = struct {
    path: []u8,
    result: loader.LoadResult,
};

pub const Scenes = struct {
    gpa: Allocator,
    world: *ecs.World,
    prefabs: *loader.Prefabs,
    slots: std.ArrayList(*Slot) = .empty,

    pub fn init(gpa: Allocator, world: *ecs.World, prefabs: *loader.Prefabs) Scenes {
        return .{ .gpa = gpa, .world = world, .prefabs = prefabs };
    }

    /// Unloads every scene and frees the list.
    pub fn deinit(s: *Scenes) void {
        s.unloadAll();
        s.slots.deinit(s.gpa);
    }

    /// Loads the scene file at `path` beside the ones that are loaded. `error.AlreadyLoaded` when it is.
    pub fn load(s: *Scenes, path: []const u8, opts: loader.LoadOptions) Error!*loader.LoadResult {
        if (s.find(path) != null) return error.AlreadyLoaded;
        const slot = try s.gpa.create(Slot);
        errdefer s.gpa.destroy(slot);
        slot.path = try s.gpa.dupe(u8, path);
        errdefer s.gpa.free(slot.path);
        var o = opts;
        o.scope = loader.newScope(s.world);
        slot.result = try loader.load(s.world, s.prefabs, path, o);
        errdefer slot.result.deinit();
        try s.slots.append(s.gpa, slot);
        return &slot.result;
    }

    /// Makes the scene at `path` the only one: loads it, then unloads every other. When it does not
    /// load, nothing changes. Changing to the scene that is loaded reloads it.
    pub fn change(s: *Scenes, path: []const u8, opts: loader.LoadOptions) Error!*loader.LoadResult {
        const old_count = s.slots.items.len;
        var again: ?*Slot = null;
        for (s.slots.items) |slot| if (std.mem.eql(u8, slot.path, path)) {
            again = slot;
        };
        // A scene that is loaded is replaced by a fresh load of itself: take the old one out of the
        // list while the new one loads, so a failure puts it back.
        if (again) |a| {
            const idx = std.mem.indexOfScalar(*Slot, s.slots.items, a).?;
            _ = s.slots.orderedRemove(idx);
            const res = s.load(path, opts) catch |err| {
                s.slots.insert(s.gpa, idx, a) catch @panic("scene: out of memory");
                return err;
            };
            s.destroySlot(a);
            s.unloadExcept(res);
            return res;
        }
        const res = try s.load(path, opts);
        std.debug.assert(s.slots.items.len == old_count + 1);
        s.unloadExcept(res);
        return res;
    }

    fn unloadExcept(s: *Scenes, keep: *loader.LoadResult) void {
        var i: usize = 0;
        while (i < s.slots.items.len) {
            const slot = s.slots.items[i];
            if (&slot.result == keep) {
                i += 1;
                continue;
            }
            _ = s.slots.orderedRemove(i);
            s.destroySlot(slot);
        }
    }

    fn destroySlot(s: *Scenes, slot: *Slot) void {
        slot.result.unload(s.world);
        slot.result.deinit();
        s.gpa.free(slot.path);
        s.gpa.destroy(slot);
    }

    /// Destroys the entities of the scene loaded from `path`. False when it is not loaded.
    pub fn unload(s: *Scenes, path: []const u8) bool {
        for (s.slots.items, 0..) |slot, i| {
            if (std.mem.eql(u8, slot.path, path)) {
                _ = s.slots.orderedRemove(i);
                s.destroySlot(slot);
                return true;
            }
        }
        return false;
    }

    pub fn unloadAll(s: *Scenes) void {
        while (s.slots.pop()) |slot| s.destroySlot(slot);
    }

    pub fn find(s: *const Scenes, path: []const u8) ?*loader.LoadResult {
        for (s.slots.items) |slot| if (std.mem.eql(u8, slot.path, path)) return &slot.result;
        return null;
    }

    pub fn count(s: *const Scenes) usize {
        return s.slots.items.len;
    }
};
