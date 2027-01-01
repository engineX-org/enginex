//! Scene files: entities and their components in `.zon` files, prefabs they start from, and the
//! reflection that reads, writes and describes components. See `loader.zig` for the scene file format,
//! `prefab.zig` for prefab trees, variants and removal, `origin.zig` for where an entity's values come
//! from, and `reflect.zig` for what a component field may be.
//!
//!     const reg = scene.Registry.init(scene.gameComponents(.{ Enemy, Mover }));
//!     var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = source });
//!     var loaded = try scene.load(&world, &prefabs, "scenes/level.scene", .{ .diag = &diag });
//!     try scene.save(&world, &prefabs, &writer, .{});
//!     const e = try scene.instantiate(&world, &prefabs, "prefabs/rock.scene", .{});
const std = @import("std");

const loader = @import("loader.zig");
const origin = @import("origin.zig");
const reflect = @import("reflect.zig");

pub const Entry = @import("registry.zig").Entry;
/// The name component type `T` has in scene files and in `Registry.find`.
pub const nameOf = @import("registry.zig").nameOf;
pub const Note = @import("registry.zig").Note;
pub const Notes = @import("registry.zig").Notes;
pub const own_group = @import("registry.zig").own_group;
pub const pick = @import("pick.zig");
pub const Registry = @import("registry.zig").Registry;
pub const Pick = reflect.Pick;
pub const Choice = pick.Choice;
pub const ChoiceSink = pick.ChoiceSink;
pub const components = @import("components.zig");
const builtin = @import("builtin.zig");
pub const builtin_components = builtin.builtin_components;
pub const gameComponents = builtin.gameComponents;
pub const SceneId = components.SceneId;
pub const InScene = components.InScene;
pub const Name = components.Name;
pub const PrefabLink = components.PrefabLink;
pub const PrefabChild = components.PrefabChild;
pub const Unread = components.Unread;
pub const EditorLock = components.EditorLock;

pub const data = @import("data.zig");
pub const Store = data.Store;
pub const DataSet = data.DataSet;

pub const Field = reflect.Field;
pub const BoundedList = reflect.BoundedList;
pub const DynamicOps = reflect.DynamicOps;
pub const Kind = reflect.Kind;
pub const Hint = reflect.Hint;
pub const Located = reflect.Located;
pub const locate = reflect.locate;
pub const AssetKind = reflect.AssetKind;
pub const Diag = reflect.Diag;

pub const Source = loader.Source;
pub const EmbeddedFile = loader.EmbeddedFile;
pub const EmbeddedSource = loader.EmbeddedSource;
pub const DiskSource = loader.DiskSource;
pub const LayeredSource = loader.LayeredSource;
pub const Prefabs = loader.Prefabs;
pub const Template = loader.Template;
pub const TemplateNode = loader.TemplateNode;
pub const EntrySet = loader.EntrySet;
pub const LoadResult = loader.LoadResult;
pub const LoadOptions = loader.LoadOptions;
pub const LoadError = loader.LoadError;
pub const SaveOptions = loader.SaveOptions;
pub const SaveError = loader.SaveError;
pub const InstanceOptions = loader.InstanceOptions;
pub const format_version = loader.format_version;

pub const dupeZ = loader.dupeZ;
pub const prefab_save = @import("prefab_save.zig");
pub const savePrefab = prefab_save.savePrefab;
pub const saveTemplate = prefab_save.saveTemplate;
pub const applyToPrefab = prefab_save.applyToPrefab;
pub const applyTabToPrefab = prefab_save.applyTabToPrefab;
pub const PrefabSaveOptions = prefab_save.Options;
pub const UnreadEdit = prefab_save.UnreadEdit;
pub const UnreadLayer = @import("prefab.zig").UnreadLayer;
pub const PrefabSaveError = prefab_save.SaveError;
pub const FileKind = loader.FileKind;
/// Whether file text is a scene or a prefab (`FileKind`); allocates only while parsing.
pub const fileKind = @import("parse.zig").fileKind;
pub const load = loader.load;
pub const Scenes = @import("scenes.zig").Scenes;
pub const ScenesError = @import("scenes.zig").Error;
pub const loadBytes = loader.loadBytes;
pub const save = loader.save;
pub const newScope = loader.newScope;
pub const instantiate = loader.instantiate;
pub const reload = loader.reload;
pub const ReloadError = loader.ReloadError;

pub const Origin = origin.Origin;
pub const OriginKind = origin.OriginKind;
pub const OriginError = origin.OriginError;
pub const NodeRef = origin.NodeRef;
pub const originOf = origin.originOf;
pub const nodeOf = origin.nodeOf;
pub const chainOf = origin.chainOf;
pub const removedOf = origin.removedOf;

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
    _ = @import("rotation_tests.zig");
    _ = @import("builtin.zig");
    _ = @import("builtin_tests.zig");
}
