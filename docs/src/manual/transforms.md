# Transforms

`enginex.transform` gives every entity a place in a tree. The 2D and 3D sides
work the same way: `Transform2D`, `GlobalTransform2D`, `PrevTransform2D`,
`propagate2D`, `setParent2D` and `teleport2D` have the 3D counterparts
`Transform3D`, `GlobalTransform3D`, `PrevTransform3D`, `propagate3D`,
`setParent3D` and `teleport3D`.
`ChildOf` is shared, and a 3D entity may be a child only of a 3D entity.

```zig
{{#include ../../snippets/transforms.zig:child}}
```

- `Transform2D` is local: relative to the parent, or to the world when the
  entity has none. In pixels, y grows down, angles in radians. Scene files
  store local transforms.
- `ChildOf{ .parent }` names the parent.
- `GlobalTransform2D` is the world transform. `propagate2D` computes it, and
  everything that cares where an entity is in the world reads it: drawing,
  camera follow, picking and physics bodies. It is read-only for game code.
  The scene loader adds it next to `Transform2D` and fills it with the world
  transform of each entity it loads or instances, so the globals are right
  from the first frame, before any tick. `ensureGlobals2D`, a `.pre_update`
  system, adds it to anything else.
- `transform.world2D(w, e)` reads the world transform, and falls back to the
  local transform for an entity without a global.
  `transform.computeWorld2D(w, e)` walks the local transforms up the tree, so
  it is right even before a propagation. Loaders and the editor use it.
- `PrevTransform2D` is the world transform at the end of the last tick, for
  render interpolation: draw `GlobalTransform2D.interpolate(prev, global,
  alpha)`. `savePrev2D`, a `.pre_update` system, copies it from
  `GlobalTransform2D`, which a move written in `Game.tick` has not reached
  yet. So a move written in `Game.tick` or in a system is drawn sliding from
  the old place to the new one. A change that propagates between ticks, such
  as a `sceneLoaded`, an edit in the editor or `setParent2D`, does not slide.
- `transform.teleport2D(w, e, pos)` moves an entity to a world position
  without that slide, and its children with it. `physics2d.teleport` does the
  same and makes a body jump.
- A destroyed parent destroys its children, and theirs, in the tick that finds
  it dead.

`transform.install2D(w)` registers the systems. `e.installDefaults` and
`physics2d.install` call it, and a second call does nothing.

## Reparenting

`transform.setParent2D(w, e, parent, keep)` reparents outside a system. A
`null` parent makes the entity a root:

```zig
{{#include ../../snippets/transforms.zig:reparent}}
```

`.world` keeps the entity where it is in the world and recomputes its local
transform. `.local` keeps the numbers, so the entity moves with its new
parent. A parent that is the entity or below it is `error.Cycle`.

## When the globals change

The transform module runs `propagate2D` in `.post_update`, after the game's
systems. With `physics2d` installed it also runs in `.pre_update`, so game code
sees the world transforms of this tick's start. Physics runs it again before
it syncs the bodies and after the step, so cameras and drawing see where the
bodies ended up. A propagation allocates nothing.

It resolves the tree one depth at a time: every global starts as a copy of
its local transform, then depth 1, 2 and so on, each level in parallel on the
ECS workers. A cycle, or a chain deeper than `transform.max_depth` (32),
stays a root. With 100,002 entities in trees of a root, 4 children and 16
grandchildren, one propagation takes about 0.2 ms with workers on an Apple
M-series laptop in ReleaseFast.

## Physics bodies in the tree

- A static body follows its entity's world transform.
- A kinematic body integrates its velocity in the parent's space, and Box2D
  gets the world place.
- Dynamic and character bodies are simulated in world space. The local
  transform is derived from the result and the parent's world transform at the
  start of the step, so a parent that moves in the same step carries the body
  along.
- A simulated body under another simulated body is detached when its body is
  made. It becomes a root where it stands, and the log says so, because the two
  would fight over the same motion.

Cameras may be children too: a camera is steered in world space and keeps its
local transform.
