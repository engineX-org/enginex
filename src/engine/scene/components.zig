//! Components the scene system adds to the entities it loads.
const reflect = @import("reflect.zig");

/// The stable id of an entity in its scene file. Ids never change when the file is edited, so a
/// diff shows only what a person changed. `save` writes the entities that carry one.
pub const SceneId = struct {
    id: u32,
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

comptime {
    reflect.validate(SceneId, "SceneId");
}
