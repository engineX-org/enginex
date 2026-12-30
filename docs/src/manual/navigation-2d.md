# 2D navigation

`enginex.nav2d` gives top down 2D games paths around the static colliders of a
level. It has no C++ and no 3D import, so it works in every profile. It has
the API of [3D navigation](navigation.md): a goal goes in and a desired
velocity comes out. Lengths are in pixels.

## Setup

```zig
{{#include ../../snippets/navigation_2d.zig:setup}}
```

`nav2d.bakeFrom(&world, Layer)` tells the module the collider layer enum of the
game, so it can read the static `Body2D` colliders. `NavMesh2D.agent_radius`
is the radius of the agents the mesh is for. The install takes `.debug_draw =
true` to draw the triangles and the path of every agent each tick.

## The mesh

Every static `Body2D` collider that is not a trigger, a box, circle or capsule
with its offset and rotation, is grown by `agent_radius`. So is every box of
the tiles of a [tile map](2d/tile-maps.md#world-points-and-tiles) that are full
or not walkable. The grown outlines are triangulated, and the triangles outside
the level or inside an outline are dropped. The level is the bounds of the
shapes, so walls that close the level must be colliders or blocking tiles too.

A path is the shortest any-angle path over the triangles. It bends where the
agent's disc touches a corner, and it passes any gap wider than the agent. A
gap narrower than the agent plus 0.02 px counts as closed. A circle becomes a
polygon that lies outside the true circle by at most `arc_error`, 0.25 px by
default, so a path never comes closer than the radius.

The mesh comes from one of two places:

- Without `asset`, the module bakes the colliders when the first agent needs
  the mesh. It bakes again on the next tick after a static collider is added,
  removed or moved, or a setting changes, unless `NavMesh2D.rebake` is false. A
  bake takes about a millisecond for 43 shapes and about 5 ms for 200 shapes on
  a 4096 px map.
- With `asset`, the module loads that baked file and never bakes at run time.
  That is the way to ship the same mesh to every machine.

To write the file, bake the world and save the bytes:

```zig
{{#include ../../snippets/navigation_2d.zig:ship}}
```

The file has a header with a size and a checksum, so a damaged file is
`error.BadBlob` and not a crash.

`nav2d.rebake(&world)` bakes again at once. On a world that uses a baked file
it also ends the use of the file, and from then on the mesh follows the
colliders. A door that opens is a collider that goes away and a rebake:

```zig
{{#include ../../snippets/navigation_2d.zig:door}}
```

## Agents

`NavAgent2D` has the fields and calls of `NavAgent3D`, in pixels: `speed`,
`stopping_distance`, `corner_reach`, `repath_distance`, `repath_ticks`,
`goal`, `setGoal`, `stop` and `path`. A `goal` of `.{ .point = p }` or
`.{ .entity = e }` set in the scene file or the Inspector starts the agent on
its first tick, with no game call, and `.none` keeps it idle. An agent follows
the world position of its goal entity. When that entity is destroyed, the
agent stops and its goal becomes `.none`. The system runs in
`.update`, in the set `.nav`, and finds paths in parallel with one query object
per worker thread. It writes `desired_velocity`, `next_corner` and `state`,
which is `idle`, `moving`, `arrived` or `blocked`.

An agent with a `steering.SteerAgent` hands its velocity to avoidance by
itself, as in the setup above. Without one, copy `desired_velocity` to
`Body2D.velocity`. The position is the `Transform2D` of the entity, so give
agents no parent.

## Queries

```zig
{{#include ../../snippets/navigation_2d.zig:query}}
```

`nav2d.findPath(&world, from, to, &path)` writes at most 128 corners and a
status of `found`, `partial` or `none`, and returns false without a mesh.
`nav2d.nearestPoint` pulls a point out of a wall onto the mesh, and
`nav2d.raycast` returns the point where a straight walk meets a wall, or null.
The queries are safe from jobs of the world's pool. They use arithmetic and
square roots only, so every worker count gives the same paths.

`nav2d.drawMesh(&world, draw, style)` and `nav2d.drawAgentPath(.{ .w = &world,
.d = draw, .e = entity, .preview = false })` draw the mesh and a path by hand.

## In the editor

The 2D editor has the commands of the 3D one, and needs the same call from the
game: `nav2d.bakeFrom(&world, Layer)` after `nav2d.install`.

- **Bake navigation** is a button under the `NavMesh2D` component in the
  Inspector and an item of the Edit menu. It bakes the static colliders of the
  edited scene and writes the file `asset` names, with a stamp file next to it,
  `level.navmesh2d.stamp`. The edited world then uses the baked mesh. The
  console shows the triangles, the bytes and the time, or why the bake failed.
  The scene and the undo history do not change, and a bake needs edit mode.
- Under the component the Inspector shows the triangle count, and "stale" in
  red when a static collider or a bake setting changed since the bake. The
  stamp holds `nav2d.sourceHash(&world)` as it was at the bake: a hash of the
  place, turn and shape of each static collider and of `agent_radius` and
  `arc_error`. Commit the stamp with the mesh.
- A `NavMesh2D` with a baked file is never baked again at run time, so a stale
  file stays in use until the next bake. A `NavMesh2D` without `asset` follows
  the colliders at run time, in the editor too, and the Inspector says so.
- The Nav mesh checkbox of the toolbar, also in the View menu, draws the
  triangles in the Scene view. Selecting an entity with a `NavAgent2D` draws
  its path with the next corner marked: in edit mode the path to its `goal`
  (`nav2d.previewPath`), and while the game runs the path the agent follows. The Game view never shows these shapes.

In the engine repository, the nav2d example keeps its level in
`examples/nav2d/scenes/nav2d.scene`, and `zig build nav2d -- --editor` opens
it. Its `NavMesh2D` names
`examples/nav2d/assets/nav2d.navmesh2d`, committed with its stamp, so the game
starts on the baked file. The door is not part of the scene: when it closes or
opens, the game calls `nav2d.rebake`. `zig build nav2d-nav-bake` writes the two
files again after the scene changed. `zig build nav2d -- --overlay` shows the
mesh and the paths.

## Limits

- Top down games only. A side scroller needs a platform graph with jump and
  drop links, which this module does not have.
- One mesh per world, for one agent radius, rebaked in full with no tiles.
- No areas, costs or off-mesh links.
- Steering avoids other agents and not walls, so a crowd can push an agent
  into the grown area of a wall.
- A path has at most 128 corners.
