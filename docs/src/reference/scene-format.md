# Scene format

Scene, prefab and data files are ZON text, read by `enginex.scene`. This page
lists every construct the loader accepts. [Scenes](../manual/scenes.md) and
[Prefabs](../manual/prefabs.md) show how they fit together.

## The top level

Every file starts with `.version = 1`. A file of another version is an error
that names the version this build reads. The other top-level keys depend on
the kind of file:

| File | Top-level keys |
| --- | --- |
| Scene | `.version`, `.entities` |
| Prefab tree | `.version`, `.entities`, `.next_local` |
| Prefab with one entity | `.version`, `.name`, `.prefab`, `.components`, `.remove`, `.children`, `.removed_children` |
| Data file | `.version`, then the fields of the struct |

An unknown key is an error that lists the keys the place takes. A file is a
scene when the first entity of `.entities` has `.id`, or when it has no
entities. It is a prefab when that entity has `.local`, or when the file has
components at the top. `scene.fileKind` makes this choice.

## Entities

| Key | Where | Value |
| --- | --- | --- |
| `.id` | Scene entities | The scene id: a number, unique in the file. Entity fields name entities by it. |
| `.local` | Prefab tree nodes | The node's id in its file. A prefab node may use `.id` instead, but not both. |
| `.name` | Any entity | A string. It becomes the `scene.Name` component. |
| `.prefab` | Any entity | The path of the file the entity starts from. |
| `.components` | Any entity | `.Name = .{ fields }` for each component, by its registered name. |
| `.remove` | Entities with `.prefab` | Enum literals of components of the chain to take away. |
| `.children` | Entities with `.prefab` | Changes to nodes of the prefab, each with `.local`, and `.id`, `.name`, `.components` and `.remove`. |
| `.removed_children` | Scene entities with `.prefab` | Local ids, or paths such as `.{ 7, 2 }`, of nodes not to spawn. |

`.local` in a `.children` entry is a number, or a path of local ids through
nested prefabs. `.next_local = 9` on a prefab tree says that no node has had,
or will get, a local id of 9 or more. The editor writes it when it deletes the
node with the highest id.

`scene.save` writes entities with ids ascending, components in registration
order and fields in declaration order. A field equal to its default, or to the
prefab's value, is left out. A new field in a struct therefore does not touch
old files, and a diff shows only what changed.

## Field kinds

```zig
{{#include ../../snippets/scene-format.zig:kinds}}
```

```zig
{{#include ../../snippets/project/scenes/sample.scene}}
```

| Kind | In a file |
| --- | --- |
| bool | `true`, `false` |
| Integers and floats | Numbers. An integer field takes no fraction, and a value that does not fit its type is an error. A float field also takes `inf`, `-inf` and `nan`. |
| Enum | An enum literal: `.alert`. An unknown value is an error that lists the values. |
| `Vec2`, `Vec3` | `.{ x, y }`, `.{ x, y, z }`, or the struct with its fields |
| `Color` | A hex string of 6 or 8 digits, `"6e8bb3"`, or 3 or 4 numbers. sRGB as written. |
| `Rect` | `.{ x, y, w, h }`, or the struct |
| Fixed array | A list of exactly its length |
| Slice | A list of any length |
| Optional | `null`, or the value |
| String | A string literal |
| Struct | `.{ .field = value, ... }` with the fields that differ from the defaults. A field without a default must be given. |
| Tagged union | `.variant` for a `void` payload, `.{ .variant = value }` otherwise |
| `Entity` | The scene id of another entity of the file, or `null`. In a prefab, the local id of a node of the same file. |

The loader resolves entity references after the whole file is read. An id
that names no entity is an error. In a prefab, an entity reference inside a
list is an error. The loader owns strings and slices in the `LoadResult`.
[Math](../manual/math.md) has more on `Color`.

A component without fields, a tag, is written `.Tag = .{}`.

## Angles

Angles in files are degrees, in one form only.

- `Transform2D` has `.rot_deg = 90`.
- `Transform3D` has `.rot_deg = .{ pitch, yaw, roll }`. These are the angles
  of `Quat.fromEuler`: roll about +z, then pitch about +x, positive looking
  up, then yaw about +y, positive turning left seen from above.
- Other angles are `_deg` fields too: `yaw_deg` and `pitch_deg` of
  `ThirdPersonOrbit` and `FirstPerson`, `angular_velocity_deg` of the bodies
  and `wander_turn_deg` of `SteerGoal`.

```zig
{{#include ../../snippets/project/scenes/hall.scene}}
```

A file keeps the numbers it was written with: 270, -90 and 450 load and save
as written. A quaternion or a radian field in a file is an error that names
the `_deg` field to write. At a pitch of 90 or -90 degrees, a rotation saved
from a quaternion has yaw 0 and the roll holds the whole turn.

A component keeps such an angle in a runtime field listed in
`scene_runtime = .{ "rot" }`, and gives the file its twin `rot_deg`: an `f32`,
or a `Vec3` for a `Quat`. Loading sets the runtime field from the twin.
Saving writes the twin as it is while it still describes the runtime field.
Once code changed the runtime field, saving derives the twin from it, to
1e-4 degrees. Animations and code address the runtime field, and the file and
the Inspector the twin. A `Quat` field with no twin is a compile error.

## Errors

Every message names the file, the line and the column. A load fails on a wrong
version, a duplicate id and an entity reference that names no entity. It keeps
an unknown component or field unread and logs the message as a warning, and
`--scene-check` reports it as an error:

| Text | Message |
| --- | --- |
| `.Transform3D = .{ .rot = ... }` | `unknown field .rot of Transform3D: angles are written in degrees, as .rot_deg = .{ pitch, yaw, roll }` |
| `.target = 7` with no entity 7 | `entity reference 7 does not name any entity of this scene` |
| `.Sampel = .{}` | `unknown component .Sampel; did you mean .Sample?` |
| `.version = 2` | `unsupported version 2 (this build reads 1)` |
| two entities with `.id = 1` | `duplicate entity id 1` |

A built-in component that the registry lacks names its module. A 3D component
in a 2D build says that the game builds the 2D profile.
