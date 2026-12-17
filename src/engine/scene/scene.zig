//! Scene files: entities and their components in `.zon` files, prefabs they start from, and the
//! reflection that reads, writes and describes components. See `loader.zig` for the file format and
//! `reflect.zig` for what a component field may be.
//!
//!     const reg = scene.Registry.init(.{ Transform2D, Enemy, Sprite });
//!     var prefabs = scene.Prefabs.init(gpa, &reg, source);
//!     var loaded = try scene.load(&world, &prefabs, "scenes/level.zon", .{ .diag = &diag });
//!     try scene.save(&world, &prefabs, &writer, .{});
//!     const e = try scene.instantiate(&world, &prefabs, "prefabs/rock.zon", .{});
const loader = @import("loader.zig");
const reflect = @import("reflect.zig");

pub const Registry = @import("registry.zig").Registry;
pub const Entry = @import("registry.zig").Entry;
pub const components = @import("components.zig");
pub const SceneId = components.SceneId;
pub const Name = components.Name;
pub const PrefabLink = components.PrefabLink;

pub const Field = reflect.Field;
pub const Kind = reflect.Kind;
pub const Hint = reflect.Hint;
pub const AssetKind = reflect.AssetKind;
pub const Diag = reflect.Diag;

pub const Source = loader.Source;
pub const EmbeddedFile = loader.EmbeddedFile;
pub const EmbeddedSource = loader.EmbeddedSource;
pub const DiskSource = loader.DiskSource;
pub const LayeredSource = loader.LayeredSource;
pub const Prefabs = loader.Prefabs;
pub const Template = loader.Template;
pub const LoadResult = loader.LoadResult;
pub const LoadOptions = loader.LoadOptions;
pub const LoadError = loader.LoadError;
pub const SaveOptions = loader.SaveOptions;
pub const SaveError = loader.SaveError;
pub const InstanceOptions = loader.InstanceOptions;
pub const format_version = loader.format_version;

pub const loader_dupeZ = loader.dupeZ;
pub const load = loader.load;
pub const loadBytes = loader.loadBytes;
pub const save = loader.save;
pub const instantiate = loader.instantiate;

test {
    _ = @import("tests.zig");
}
