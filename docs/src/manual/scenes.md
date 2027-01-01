# Scenes

`enginex.scene` loads and saves entities from `.scene` files. A scene file is
ZON text: one block per entity, with the entity's components and their fields.
The editor edits the same files, with the game's own component types.

```zig
{{#include ../../snippets/project/scenes/level.scene}}
```

[Scene format](../reference/scene-format.md) lists every key and field kind
the loader accepts. [Prefabs](prefabs.md) covers `.prefab` and the files it
names.

## Components a scene can hold

A scene registry lists the component types a file may name. The engine
registers its own for every game: `scene.builtin_components` holds the
`components` of each module the build has. In a `.@"2d"` build those are the
2D modules: `transform`, `camera2d`, `physics2d`, `sprite2d`, `lights2d`,
`mesh2d`, `particles2d`, `skel2d`, `anim`, `nav2d`, `steering` and `audio`. A
`.@"3d"` build adds `render3d`, `physics3d` and `nav3d`.

A game lists only its own types in `Game.components`, and the runner adds the
built-ins. Listing a built-in there is a compile error. The registry is
generated at compile time from the types, so the editor lists, inspects, edits
and saves the game's types without plugins.

A component type is a struct. A few optional declarations change how files and
the Inspector see it:

```zig
{{#include ../../snippets/scenes.zig:components}}
```

| Declaration | What it does |
| --- | --- |
| `scene_name = "Enemy"` | The name in files. The default is the short type name. |
| `scene_skip = .{ "seen_hero" }` | Fields that are runtime state. They are never read or written and keep their default. |
| `scene_runtime = .{ "rot" }` | Angles the code keeps in radians, or as a `Quat`. The file holds the twin field `rot_deg`. |
| `scene_derives = .{ A, B }` | Components that come with this one and are never saved, with what they derive in turn. The loader, `world.spawn` and `world.add` add them. They start at their defaults unless one of them has `sceneDerive`. |
| `scene_hints = .{ ... }` | How the Inspector shows each field. [Editor hooks](editor-hooks.md) lists the hints. |
| `scene_dims = .@"2d"` | The profiles whose editor offers the component in Add component. |
| `scene_group = "Audio"` | The heading of the component in the Add component list. A component without it is under "Game", which the list shows first. |
| `scene_needs = .{ .install = M, .call = "m.install", .partners = .{"Collider2D"} }` | What the component does nothing without. `install` is the module whose `install` the game must call (the file's type, or the type `firstInstall` was given), `call` is the name to show, and `partners` are components the game must register. The Inspector notes what is missing under the component and in Add component. |
| `sceneDerive(world, ents)` | Fills the derived components of the entities a load, an instance, a spawn or an add made, after their entity references point at entities. `Transform2D` and `Transform3D` use it to write the world transforms. |
| `sceneNotes(self, world, e, out)` | Lines the Inspector shows under the fields, from state the fields do not hold. |

A field of a type the scene format cannot hold, such as a pointer, is a compile
error that names the field. Add it to `scene_skip` or change its type.
`scene.Entry.fields` of a registry entry is the description the Inspector
draws.

## Loading and saving

`scene.Prefabs` reads scene and prefab files through a `scene.Source` and keeps
each prefab it has read. `scene.load` spawns the entities of a file into a
world:

```zig
{{#include ../../snippets/scenes.zig:load}}
```

- `load` returns a `LoadResult`. It owns the strings and slices of the loaded
  components, so keep it for as long as the entities live.
- `loaded.find(id)` turns the scene id of the file into an entity.
  `world.findByName(name)` finds the entity that a scene or prefab file gave
  the `.name`, the one made first when several have it, or null.
- Entities spawn in file order. A prefab tree spawns its root, then its other
  nodes.
- `instantiate` makes an entity from a prefab file at run time. Without an
  `.id` it has no scene id, and `save` skips it.
- `save` writes every entity that has a scene id. Saving an unchanged scene
  gives the bytes it was loaded from.
- A file may say `.next_id = 40`. The editor writes it when entities were
  deleted, so the next new entity takes 40 and the id of a deleted entity does
  not come back to mean another one. A file without it uses one more than its
  highest id.

A file that does not load is an error: text that is not valid ZON, an unknown
key, a duplicate id, an entity reference that names no entity. The message in
the `scene.Diag` names the file, the line and the column:

```text
scenes/bad.scene:2:18: error: unknown key .nmae (expected .id, .name, .prefab, .components, .remove, .children, .removed_children)
```

Without a `diag`, a failed load prints the message to stderr.
`LoadResult.warnings` holds `file:line:col: warning: ...` lines for what a load
fixed up, such as an override of a node a prefab no longer has.

A load does not fail on what the registry cannot read. It keeps a component
the registry lacks, a component value that does not read, a `.remove` of such
a component and an instance of a prefab that is missing or does not load, each
in the `scene.Unread` component of its entity. The entity loads without that
component, or as a placeholder for the instance. A prefab file keeps its own
such blocks in `TemplateNode.unread`. The load logs one line for each, always
printed:

```text
scenes/bad.scene:2:47: warning: unknown field .range of Enemy (fields: .patrol_range); kept as the file has it
```

`LoadResult.problems` holds the same lines with `error:`, and `save` and
`savePrefab` write what was kept back as the file had it.
`LoadOptions.quiet` or `Prefabs.quiet` keeps the lines off the log, for a host
that shows `problems` itself. `--scene-check` fails on a file with any such
line. [The editor](editor.md#a-scene-the-game-cannot-read) shows what the load
kept and has the buttons to settle it.

The runner does all of this for a game whose `project.zon` names a
`.start_scene`, as [The app loop](app-loop.md) and
[Project settings](project-settings.md) describe.

## Where the files come from

A `scene.Source` reads a file by its path:

- `DiskSource` reads below a folder on disk.
- `EmbeddedSource` serves copies compiled into the binary with `@embedFile`.
- `LayeredSource` tries one source, then another.

The runner reads from the project folder first and falls back to the copies
`addGame` compiled in. A shipping build has no project folder, so it reads the
compiled copies only. An edit to a scene file then shows on the next load,
without a rebuild.

## Changing scenes while the game runs

`scene.Scenes` loads and unloads whole scene files. A game whose scene the
runner owns gets one as `ctx.scenes`: its first `change` is the start scene of `project.zon`.
The game changes, loads and unloads files with it:

```zig
{{#include ../../snippets/scenes.zig:runner}}
```

Entity handles do not survive `ctx.reloadScene` or an editor rebuild, since
the world is made again. A game that keeps handles to entities of its scene
finds them again by name in `sceneLoaded`:

```zig
{{#include ../../snippets/scenes.zig:find_by_name}}
```

A game that owns its world makes its own `Scenes` over that world:

```zig
{{#include ../../snippets/scenes.zig:scenes}}
```

```zig
{{#include ../../snippets/scenes.zig:unload}}
```

- `load` adds the entities of a file beside the scenes already loaded. A file
  that is loaded already is not loaded again: `load` returns its `LoadResult`.
- `unload` destroys what that load made, prefab trees and nested scenes
  included.
- `change` loads the new scene first and unloads every other one only when
  the load worked. A file that does not load leaves the running scenes alone.
  Changing to a scene that is loaded reloads it.
- `find(path)` returns the `LoadResult` of a loaded file, `first()` that of the
  file loaded first, and `pathAt(i)` the path of each file in load order.

### Entities that code spawns

`unload` and `change` destroy the entities that the file made. An entity that
game code spawns stays in the world unless it joins a scene. It joins with
the component `scene.InScene`, which holds the `scope` of the scene's
`LoadResult`:

```zig
{{#include ../../snippets/scenes.zig:in_scene}}
```

`unload` and `change` destroy an `InScene` entity with the scene of its scope.
The entity has no scene id, so `save` does not write it, and a scene file
cannot hold `InScene`. Add the component to an entity that exists with
`world.add`. The `.spawn` action of a [rule](behaviour.md#actions) puts the
entity it makes in the scene of the rule.

`ChildOf` is the other way. The transform systems of `transform.install2D` and
`transform.install3D` destroy the children of a destroyed parent, and theirs,
at the end of the next tick, as [Transforms](transforms.md) explains. A child
of an entity that a scene file made goes one tick after that scene. A level
that code builds can give each entity it spawns a `ChildOf` of one root
entity, and destroying that root clears the level. Use `InScene` for an entity
that has no parent to hang on, or that must be gone before the next tick.

Each load has its own `SceneId.scope`, so two loaded scenes may use the same
ids and names. A `#Name` in a tween or a timeline finds the entity of its own
load.

Call these between ticks, not from a system, since they spawn and destroy
entities at once. A game's `tick`, `create` and `sceneLoaded` run between
ticks. Entity handles of an unloaded scene are dead. Find entities again with
`find` on the `LoadResult` the call returned.

In a game whose scene the runner owns, the runner calls `sceneLoaded` after
each tick in which `ctx.scenes` changed, once, before the world updates. A
`change` in `tick` is then followed by `sceneLoaded` with the new scene's
entities in the world. What `sceneLoaded` itself loads or unloads does not call
it again.

`ctx.reloadScene()` and the editor's rebuild make the world again and load
again every file `ctx.scenes` holds, in order. The `LoadResult` pointers do not
survive, so find entities again in `sceneLoaded`. A `sceneLoaded` that calls
`ctx.scenes.load` for a file beside the scene gets the file the rebuild loaded.

In the editor, the active tab edits one file: at the start the start scene of
`project.zon`. The Hierarchy lists the entities of that file, and Save
writes only that file. Files loaded beside it stay in the world. Opening a
tab for another scene file puts that file in place of the edited one and
keeps the others. A prefab tab shows its instance alone. Stop brings back the
files that were loaded when Play was pressed, so a scene change made during
Play is undone. While the game plays after it changed away from the edited
file, the Hierarchy shows the first file `ctx.scenes` holds.
