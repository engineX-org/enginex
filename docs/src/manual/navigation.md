# Navigation

`enginex.nav3d` gives 3D games paths over a baked navigation mesh. It is built
on Recast and Detour, which only 3D projects fetch and build. In a 2D project
`enginex.nav3d` is a compile error, and [2D navigation](navigation-2d.md) is
the module to use.

A game does four things: it names the mesh in the scene, bakes the level once,
installs the module and gives its agents goals.

## The mesh component

Put a `NavMesh3D` on an entity of the scene:

```zig
{{#include ../../snippets/navigation.zig:mesh}}
```

It holds the agent the mesh is made for: `agent_radius` (0.4 m),
`agent_height` (1.8 m), `max_slope_deg` (45), `max_climb` (0.4 m),
`cell_size` (0.2 m) and `cell_height` (0.1 m). `asset` names the baked file in
the asset folder, and the editor's file picker lists the `.navmesh` files
there. A scene has one mesh: the first `NavMesh3D`.

## Baking

Bake the level offline and commit the file, since the file is what ships:

```zig
{{#include ../../snippets/navigation.zig:bake}}
```

Run one `update` before the bake, so that `ModelCollider`s become colliders.
`nav3d.bakeWorld` reads every static `Body3D` with a `Collider3D` that is not a
trigger: boxes, spheres, capsules, cylinders, convex hulls and meshes. A hull
adds the triangles of its model, hollows included. With `null` settings the
first `NavMesh3D` gives them. To choose the shapes yourself, fill a
`nav3d.Geometry` with `addBox`, `addCapsule`, `addMesh` and the others, and
call `nav3d.bake`. hero3d bakes its level with `zig build hero3d-nav-bake`.

The bake is deterministic: the same level and settings give the same bytes.
The file has a header with a size and a checksum, so a truncated or damaged
file is `error.BadBlob` and not a crash.

A game that calls `nav3d.bakeFrom(&world, Layer)` after `nav3d.install` can
bake with `nav3d.bakeLevel(&world, gpa)`, which needs no layer type, and can
bake from the editor.

## Agents

`nav3d.install(&world)` adds the agent system. It runs in `.update`, in the set
`.nav`, before `.steering` and `.game`. The first agent update loads the file
the `NavMesh3D` names. `nav3d.load` and `nav3d.setBlob` load one by hand.

Give an entity a `NavAgent3D` with a `goal`: `.{ .point = p }` to walk to a
point, `.{ .entity = e }` to follow the world position of an entity's
`Transform3D`, or `.none` to stand still. When the goal entity is destroyed or
loses its `Transform3D`, the agent stops where it is and its goal becomes
`.none`. A goal set in the scene file or in the Inspector starts the
agent on its first tick, with no game call. At run time `setGoal` changes the
goal and `stop()` sets it to `.none`. Each tick the system copies where the
goal is into `target` and writes `desired_velocity`, horizontal and `speed`
long, and `next_corner`. The game turns the velocity into
`Body3D.velocity` in its own system, or hands it to
[steering](steering.md):

```zig
{{#include ../../snippets/navigation.zig:agent}}
```

An agent finds a new path when it has none, when its target moved more than
`repath_distance` since the last path, and every `repath_ticks` ticks.
`state` is one of these:

| State     | Meaning                                                                                                    |
| --------- | ---------------------------------------------------------------------------------------------------------- |
| `idle`    | The goal is `.none`. `agent.stop()` and a goal entity that is gone set it.                                 |
| `moving`  | Walking the path.                                                                                          |
| `arrived` | Within `stopping_distance` of the target. `desired_velocity` is zero.                                      |
| `blocked` | No mesh, a point off the mesh, or the agent stands at the nearest point it can reach to an unreachable target. |

The position of an agent is its `Transform3D`, the feet of a character, so
give agents no parent.

## Queries

```zig
{{#include ../../snippets/navigation.zig:query}}
```

`nav3d.findPath(&world, from, to, &path)` writes the corners, pulled straight,
at most 32. It returns false when the world has no mesh. `path.status` is
`found`, `partial` when the path ends at the reachable point nearest to `to`,
or `none` when a point has no mesh within 1 m across and 2 m up or down.
`nav3d.nearestPoint` gives the point of the mesh nearest to a point, and
`nav3d.raycast` walks along the mesh until it meets a wall or a drop. The
queries are safe from jobs of the world's pool. The paths of all agents are
found in parallel on the world's workers, and any worker count gives the same
paths.

## In the editor

The editor needs one call from the game: `nav3d.bakeFrom(&world, Layer)` after
`nav3d.install`. It tells the module which collider type a bake reads.

- **Bake navigation** is a button under the `NavMesh3D` component in the
  Inspector and an item of the Edit menu. It runs one zero-length update of
  the edited world, bakes the static colliders with the component's settings
  and writes the file `asset` names into the asset folder. Then it rebuilds the
  scene and loads the new mesh. The console shows the polygons, the bytes and
  the time, or why the bake failed. A bake needs edit mode, and undo does not
  take it back, since the file is derived from the scene.
- Under the component the Inspector shows the polygon count and the size of
  the loaded mesh. It shows "stale" in red when the static colliders or the
  bake settings changed since the bake.
- The Nav mesh checkbox of the toolbar, also in the View menu, draws the
  outline of every polygon in the Scene view. Selecting an entity with a
  `NavAgent3D` draws its path with the next corner marked. In edit mode that is
  the path to its `goal`. While the game runs it is the path the agent
  follows. The Game view never shows
  these shapes.

The stale check compares `nav3d.sourceHash(&world)` with a stamp. The hash
covers the place, turn and shape of each static collider and the bake
settings, in any entity order. A `ModelCollider` counts by its model name,
mode, place and scale. The stamp is a one-line file beside the mesh,
`level.navmesh.stamp`, that `nav3d.saveStamp` writes at bake time and
`nav3d.load` reads. The mesh stays the same bytes whoever baked it, so commit
both files. A mesh without a stamp loads and works, and the Inspector says it
cannot tell whether it is stale.

A game draws the same shapes itself with `nav3d.drawMesh(&world, draw, style)`
and `nav3d.drawAgentPath(.{ .w = &world, .d = draw, .e = entity, .preview =
false })`, where `draw` is `enginex.debug.of(&world)`. `nav3d.loadedMesh` gives
the mesh, and `mesh.polygon(i)` gives the corners of polygon `i`, at most six,
for `i` below `mesh.polygonCount()`.

## Limits

- One mesh per world, for one kind of agent, baked offline as one tile. There
  is no rebuild at run time and no tile cache.
- No off-mesh links, area costs or dynamic obstacles.
- Agents do not avoid each other. [Steering](steering.md) does that.
- A level more than 4096 cells across at the chosen cell size does not bake.
- A path has at most 32 corners, so a very winding route is walked in pieces.
