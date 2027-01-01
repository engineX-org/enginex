//! Components the scene system adds to the entities it loads.
const reflect = @import("reflect.zig");
const std = @import("std");

/// The stable id of an entity in its scene file. Ids never change when the file is edited, so a
/// diff shows only what a person changed. `save` writes the entities that carry one.
pub const SceneId = struct {
    id: u32,
    /// Which load made the entity. `Scenes.load` gives each file its own number, so entities of two
    /// files loaded into one world can share names and ids; 0 is every entity no `Scenes.load` made.
    /// The loader sets it. It is not written to the file: a reload keeps the number of the scene it reloads.
    scope: u32 = 0,
};

/// Puts an entity that code spawned in a loaded scene: unloading that scene, or changing away from it,
/// destroys the entity with the entities the file made. `scope` is the `LoadResult.scope` of the scene,
/// which `Scenes` gives every load. Spawn the entity with it, or add it later:
///
///     _ = world.spawn(.{ Bullet{}, scene.InScene{ .scope = ctx.scenes.first().?.scope } });
///
/// The entity has no `SceneId`, so `save` does not write it. A scene file cannot hold `InScene`.
pub const InScene = struct {
    scope: u32,
};

/// The entity's name in the file. The string belongs to the scene's arena.
pub const Name = struct {
    str: []const u8,
};

/// The prefab the entity was made from. Only the components and fields that differ from the prefab
/// are saved.
pub const PrefabLink = struct {
    path: []const u8,
};

/// Marks an entity that a prefab tree spawned next to its root. `node` is the index in the prefab's
/// node list; `save` writes such an entity inside the root's `.children`, not as an entity of its own.
pub const PrefabChild = struct {
    root: @import("../ecs/ecs.zig").Entity,
    node: u32,
};

/// What a load kept of an entity because this build cannot read it. `save`
/// writes it back as the file had it. The strings belong to the scene's arena.
pub const Unread = struct {
    /// In file order.
    blocks: []const Block = &.{},
    /// Set on the stand-in for an instance whose prefab file did not load.
    prefab: ?Placeholder = null,

    pub const Kind = enum {
        /// An entry of `.components`: the registry lacks the name, or the value does not read.
        component,
        /// An entry of `.remove` that names a component the registry lacks.
        remove,
    };

    pub const Block = struct {
        kind: Kind,
        name: []const u8,
        /// The value as the file has it, such as `.{ .speed = 3 }`. Empty for a `.remove` entry.
        text: []const u8,
        /// The loader's error, without the file position.
        why: []const u8,
    };

    /// The entity has the block's `Transform2D`, `Transform3D` and `ChildOf` when they read without the
    /// prefab, so it has a place in the scene. Each `.children` entry with an `.id` is an entity with
    /// that id and a `PrefabChild`, so a reference to it still resolves. `save` writes the four values
    /// below and none of the entity's components.
    pub const Placeholder = struct {
        path: []const u8,
        why: []const u8,
        /// The values of the block's keys as the file has them, null for a key it lacks.
        remove: ?[]const u8 = null,
        components: ?[]const u8 = null,
        removed_children: ?[]const u8 = null,
        children: ?[]const u8 = null,
    };

    pub fn block(u: *const Unread, kind: Kind, name: []const u8) ?*const Block {
        for (u.blocks) |*b| if (b.kind == kind and std.mem.eql(u8, b.name, name)) return b;
        return null;
    }
};

/// Locks an entity in the editor: a click, a box select and a drag in the Scene view pass over it and
/// over the entities below it (`ChildOf`). The Hierarchy still selects it, and its lock button adds and
/// removes this component. A scene file holds it as `.EditorLock = .{}`. The game does not read it.
pub const EditorLock = struct {
    pub const scene_group = "Editor";
};

/// The components of this module that a scene file can hold. `Registry.init` registers them for every game.
pub const all = .{EditorLock};

comptime {
    reflect.validate(SceneId, "SceneId");
}
