//! Components the scene system adds to the entities it loads.
const reflect = @import("reflect.zig");

/// The stable id of an entity in its scene file. Ids never change when the file is edited, so a
/// diff shows only what a person changed. `save` writes the entities that carry one.
pub const SceneId = struct {
    id: u32,
    /// Which load made the entity. `Scenes.load` gives each file its own number, so entities of two
    /// files loaded into one world can share names and ids; 0 is every entity no `Scenes.load` made.
    /// The loader sets it. It is not written to the file: a reload keeps the number of the scene it reloads.
    scope: u32 = 0,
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

comptime {
    reflect.validate(SceneId, "SceneId");
}
