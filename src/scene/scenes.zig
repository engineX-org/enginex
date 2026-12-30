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
//! with it. `load` adds the entities of a file, once: a file that is loaded comes back as it is;
//! `unload` destroys what that load made; `change` loads the new scene first and unloads every other
//! one only when it loaded, so a file that does not parse leaves the running scenes alone. Each loaded
//! scene is kept under its path, once.
//!
//! Every load has its own `SceneId.scope` (`result.scope`), so two scenes can hold entities of the same
//! name and id: `#Name` in a timeline or tween finds the entity of its own load. `scene.save` and
//! `scene.reload` take one scene at a time through that scope. The numbers come from the world, so
//! any number of `Scenes` can load into one world.
//!
//! A game whose scene the runner owns gets it as `ctx.scenes`; src/runner.zig says how its rebuilds
//! reload it.
//!
//! An entity that code spawns joins a scene with `scene.InScene{ .scope = result.scope }`: `unload` and
//! `change` then destroy it with that scene. Without it the entity stays in the world.
//!
//! Call these between ticks, not from a system: they spawn and destroy entities directly. Entity
//! handles from an unloaded scene are dead; find entities again in the `LoadResult` the call returns
//! (`result.find(id)`), which stays valid until the scene is unloaded.
const ecs = @import("../ecs/ecs.zig");
const loader = @import("loader.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Error = loader.LoadError;

const Slot = struct {
    path: []u8,
    result: loader.LoadResult,
};

pub const Scenes = struct {
    gpa: Allocator,
    world: *ecs.World,
    prefabs: *loader.Prefabs,
    slots: std.ArrayList(*Slot) = .empty,
    /// Goes up with every scene loaded or dropped. Keep the value and compare it later to learn
    /// whether the list changed in between.
    generation: u64 = 0,

    pub fn init(gpa: Allocator, world: *ecs.World, prefabs: *loader.Prefabs) Scenes {
        return .{ .gpa = gpa, .world = world, .prefabs = prefabs };
    }

    /// Unloads every scene and frees the list.
    pub fn deinit(s: *Scenes) void {
        s.unloadAll();
        s.slots.deinit(s.gpa);
    }

    /// Loads the scene file at `path` beside the ones that are loaded. A file that is loaded already
    /// is not loaded again: its `LoadResult` comes back, and `opts` are unused. `change` loads a file afresh.
    pub fn load(s: *Scenes, path: []const u8, opts: loader.LoadOptions) Error!*loader.LoadResult {
        return s.add(path, null, opts);
    }

    /// As `load`, with the text of the file in `bytes` instead of read from the source. For a path that
    /// is loaded already, `bytes` are ignored.
    pub fn loadBytes(s: *Scenes, path: []const u8, bytes: [:0]const u8, opts: loader.LoadOptions) Error!*loader.LoadResult {
        return s.add(path, bytes, opts);
    }

    /// Loads the scene file at `path` (from `bytes` when given) in the place of the scene loaded first,
    /// which it then unloads; with no scene loaded, it is the only one. When it does not load, nothing
    /// changes. A file that is loaded already comes back as it is.
    pub fn replaceFirst(s: *Scenes, path: []const u8, bytes: ?[:0]const u8, opts: loader.LoadOptions) Error!*loader.LoadResult {
        if (s.find(path)) |loaded| return loaded;
        const res = try s.add(path, bytes, opts);
        if (s.slots.items.len == 1) return res;
        const new = s.slots.pop().?;
        const old = s.slots.items[0];
        s.slots.items[0] = new;
        s.destroySlot(old);
        return res;
    }

    fn add(s: *Scenes, path: []const u8, bytes: ?[:0]const u8, opts: loader.LoadOptions) Error!*loader.LoadResult {
        if (s.find(path)) |loaded| return loaded;
        const slot = try s.gpa.create(Slot);
        errdefer s.gpa.destroy(slot);
        slot.path = try s.gpa.dupe(u8, path);
        errdefer s.gpa.free(slot.path);
        var o = opts;
        o.scope = loader.newScope(s.world);
        slot.result = try if (bytes) |b| loader.loadBytes(s.world, s.prefabs, path, b, o) else loader.load(s.world, s.prefabs, path, o);
        errdefer slot.result.deinit();
        try s.slots.append(s.gpa, slot);
        s.generation += 1;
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
            const idx = std.mem.findScalar(*Slot, s.slots.items, a).?;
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
        s.freeSlot(slot);
    }

    fn freeSlot(s: *Scenes, slot: *Slot) void {
        s.generation += 1;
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

    /// Deinitializes the world and empties the list: the world frees every entity at once instead of
    /// each scene destroying its own. For the owner of the world, when it rebuilds or ends it. Make the
    /// world again at the same address (`ecs.World.init`) before the next load.
    pub fn deinitWorld(s: *Scenes) void {
        s.world.deinit();
        while (s.slots.pop()) |slot| s.freeSlot(slot);
    }

    pub fn find(s: *const Scenes, path: []const u8) ?*loader.LoadResult {
        for (s.slots.items) |slot| if (std.mem.eql(u8, slot.path, path)) return &slot.result;
        return null;
    }

    /// The scene at the front of the list, or null when none is loaded. The list is in load order,
    /// except that the scene `replaceFirst` loads takes the place of the one it replaced.
    pub fn first(s: *const Scenes) ?*loader.LoadResult {
        return if (s.slots.items.len == 0) null else &s.slots.items[0].result;
    }

    /// The path of the `i`th scene of the list, `i` below `count()`, in the order `first` describes.
    pub fn pathAt(s: *const Scenes, i: usize) []const u8 {
        return s.slots.items[i].path;
    }

    pub fn count(s: *const Scenes) usize {
        return s.slots.items.len;
    }
};
