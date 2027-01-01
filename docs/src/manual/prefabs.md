# Prefabs

A prefab is a `.scene` file that other files start from. An entity with
`.prefab = "prefabs/rebel.scene"` gets the prefab's components and values,
then its own changes on top. Every file shows only what it changes, and the
last layer that sets a field wins.

## One file kind

Scenes and prefabs are both `.scene` files. A scene file has entities with an
`.id`. A prefab has one entity, or a tree of entities with `.local` ids. The
prefab reader accepts either key, so any scene file can be the `.prefab` of an
entity in another one. Its first entity becomes the root of the instance and
its other entities become nodes. Nesting has no depth limit, and a cycle is an
error. `scene.fileKind(gpa, text)` tells the two kinds apart.

A prefab with one entity holds its components at the top:

```zig
{{#include ../../snippets/project/prefabs/lamp_flame.scene}}
```

## Trees

A tree lists its nodes under `.entities`. The first node is the root. A
`.local` id belongs to the file, and an entity field of a component, such as
`ChildOf.parent` or `Checkpoint.light`, names another node by its local id:

```zig
{{#include ../../snippets/project/prefabs/lantern.scene}}
```

Node 2 is itself an instance of `lamp_flame.scene` and takes `Flicker` away.
An entity's `Transform2D` is local to its `ChildOf.parent`, as
[Transforms](transforms.md) explains.

A variant is a prefab of a prefab: one entity with a `.prefab`, so the file is
a change list over its base. `.children` changes nodes of the base by their
local id. `.local = .{ 2, 5 }` goes through a nested prefab to its node 5.
Naming a node the base does not have is an error.

```zig
{{#include ../../snippets/project/prefabs/lantern_big.scene}}
```

## Instances in a scene

An entity with `.prefab`, in a scene or in a prefab, takes these keys:

| Key | What it does |
| --- | --- |
| `.components` | Sets fields of components the chain has, and adds components it lacks. |
| `.remove = .{ .Flicker }` | Takes components of the chain away, named as enum literals. |
| `.children` | Changes nodes of a tree prefab, by local id. In a scene each entry also holds the scene id of the spawned node. |
| `.removed_children = .{ 3, .{ 7, 2 } }` | Scene instances only. Deletes nodes of the tree, by local id or by a path through nested prefabs. |

```zig
{{#include ../../snippets/project/scenes/yard.scene}}
```

- Removing a component the chain does not have is an error, and so is
  removing and setting the same one. A string in `.remove` is an error that
  suggests the enum literal. A layer above may add a removed component again,
  and it starts from its defaults.
- A removed node is not spawned, and neither are its descendants: the nodes
  of a prefab nested in it, and the nodes whose `ChildOf.parent` points at it.
  A local id the prefab does not have is an error, and so is a node that
  `.children` also changes.
- Tree nodes are ordinary entities. They follow their root in
  `LoadResult.entities` and carry `scene.PrefabChild`, with the root and the
  node index.
- A new child of an instance in a scene is a new scene entity whose
  `ChildOf.parent` is the instance's id. In a prefab it is a new node.

### Scene ids of tree nodes

Nodes keep their scene ids through the `.local` to `.id` mapping, so moving or
reordering nodes in the prefab does not renumber the scene.

- A node the prefab gained after the scene was saved has no entry. It takes a
  fresh id on load, above every id in the file, and the next `save` writes it.
- An entry for a node the prefab lost is dropped on load with a warning in
  `LoadResult.warnings`, and its id is free again. In a prefab file such an
  entry is an error.

### Saving instances

`scene.save` writes only what differs from the whole chain: fields that
differ, `.remove` for components the entity lost, added components, and one
`.children` entry per spawned node, by local id.

- A node's entity fields can point at nodes of the same file, not into lists
  and not at the inner nodes of a nested prefab.
- A tree node destroyed at run time is saved in `.removed_children`. Only the
  topmost node of what went is listed.
- When a node is destroyed and a node that hangs on it by `parent` is not, the
  next load removes both.

An entity made from a scene file keeps the positions its own file gives it.
Only the root moves with the instance, and the other nodes follow through
`ChildOf`.

## Instantiating at run time

`scene.instantiate` spawns the whole tree and returns the root. With an `.id`
the entity has a scene id and `save` writes it. A tree then also needs
`.next_id`, the counter its nodes' scene ids come from:

```zig
{{#include ../../snippets/prefabs.zig:instantiate}}
```

A system records the same with `cmd.instantiate(path)`, as it records a spawn,
and the tree is made at the sync after the phase. It reads the
`scene.Prefabs` resource of the world, which the runner borrows into every
world it makes. The call gives an `ecs.Pending` for the root, and `add`
overrides a component of the root after the prefab's own:

```zig
{{#include ../../snippets/prefabs.zig:commands}}
```

A file that does not load makes nothing, and the sync adds a line naming it
to the world's reports. A system that takes `*ecs.World` may call
`scene.instantiate` itself.

## Where a value comes from

The editor asks, for each field of an entity made from a prefab, whether it is
inherited, overridden, added or removed. Nothing is stored per entity. The
answer comes from the entity's current bytes and the prefab's layers, with the
rule `save` uses:

```zig
{{#include ../../snippets/prefabs.zig:origin}}
```

| `kind` | Meaning |
| --- | --- |
| `.inherited` | The value equals the chain's. `prefab` and `depth` say which file set it. Depth 1 is the entity's own prefab. |
| `.overridden` | The value differs. `prefab` and `depth` say whose value it replaces. |
| `.added` | The chain has no such component. This is also the answer for an entity without a prefab. |
| `.removed` | The chain has the component and the entity does not. |

The second argument is the component's index in the `Registry`. The field path
is dotted struct field names, such as `"inner.x"`, or `""` for the whole
component. Arrays, slices, optionals, unions, `Vec2`, `Color` and `Rect` count
as one value. A call scans the component's layers, so ask only for what is on
screen. `scene.chainOf` returns the prefab files of an entity, base first.
`scene.removedOf` returns the set of components it lost. `scene.nodeOf`
returns the prefab node it was made from.

## Saving prefab files

`scene.savePrefab(&prefabs, path, writer, .{})` writes a prefab as the loader
read it. A tree lists its nodes under `.entities` with their `.local` ids. A
node over a base prefab writes only what differs from that base. Load then
save of a prefab gives the same bytes. A file with one plain entity is written
on few lines, as `lamp_flame.scene` above, and every other file has one key per
line. A file read from a scene, with `.id` keys, is written in prefab form with
`.local` keys. The editor opens such a file in a scene tab and writes it as a
scene. `--scene-fmt=<file>` on any game rewrites a scene or prefab file in that
form.

`scene.applyToPrefab` takes an instance, the root and its `PrefabChild` nodes,
and writes the prefab file it came from with the instance's current values:

```zig
{{#include ../../snippets/prefabs.zig:apply}}
```

What the instance changed becomes part of the prefab, and the variants of the
prefab still list only their own differences. It fails with:

- `error.UnsavedReference` when an entity field points outside the instance;
- `error.MissingNode` when a node of the prefab has no entity;
- `error.StalePrefab` when the file, or a prefab it is layered on, changed on
  disk since the cache read it. `Prefabs.isStale(path)` says so ahead of time.
  The instance's nodes are matched with the file's by index.

### Prefab tabs

`scene.applyTabToPrefab(&world, &prefabs, root, writer, .{})` is what a prefab
tab of the editor saves with. It writes the instance's values like
`applyToPrefab`, and the tree the tab changed:

- An entity of the world that is not part of the instance is a new node. It
  becomes a block of `.entities` with a `.local` id above every id the file
  has. Its parent is its `ChildOf.parent`. A new prefab instance is a block
  with `.prefab` and its changes.
- A node whose entity is gone is deleted. A node of this file is left out with
  the nodes nested in it. A node of a nested or base prefab goes into
  `.removed_children`.
- Nodes keep their local ids, and scenes that instance the file address their
  overrides by those ids, so adding or deleting nodes never shifts the
  overrides of the others. A new node takes an id above the highest the file
  has and above `.next_local`. The file keeps `.next_local` once the node with
  the highest id was deleted, so an id is never given twice.
- A scene entity that was a child of a node the prefab lost loads under the
  instance root, with a warning.
- A file with one plain entity becomes a tree when it gets its first node. The
  old entity becomes `.local = 1`.

These are refused with `error.Unsupported` or `error.UnsavedReference` and a
message in the diag, and nothing is written:

- a new node in a variant of a prefab that has children, since a tree would
  renumber its nodes;
- an instance of a prefab that contains this file;
- a component that points outside the file;
- a new node below a node that a nested prefab brought.

## Reloading after a prefab changed

Entities made from a prefab keep the values they had when the prefab file
changes on disk. Reload the scene to see the new file:

```zig
{{#include ../../snippets/prefabs.zig:reload}}
```

`reload` saves the scene to memory against the old prefab values, so only real
overrides are kept. It then reads the prefab files again, loads the text with
the new files and destroys the old entities. An override of something the new
prefab lost is dropped. Entity handles from before are dead, so find entities
again with `loaded.find(id)`. When the new files do not load, nothing changes.
