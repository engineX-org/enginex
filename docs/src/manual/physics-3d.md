# 3D physics

`enginex.physics3d` puts Jolt Physics bodies behind components. It needs a 3D
project: in a 2D build `enginex.physics3d` is a compile error. The API follows
[2D physics](physics-2d.md), so the two feel the same. Units are meters,
kilograms and seconds, y is up, and rotations are quaternions.

## Layers and install

A game declares its collision layers as an enum. `physics3d.Layers(Layer)`
gives it a collision matrix, query masks and a typed `Collider3D`:

```zig
{{#include ../../snippets/physics_3d.zig:layers}}
```

A game with a `project.zon` can keep the matrix in the file and install with
`ctx.project.collisionMatrix(Layer)`, as
[Project settings](project-settings.md#collision-layers) shows, and a game from
`enginex init` does. The editor's Project Settings panel edits the matrix of
the file as a grid of checkboxes, see
[In the editor](project-settings.md#in-the-editor).

`install` also takes `.gravity` (default `-9.81` on y), `.workers` (Jolt
threads, the calling one included, null for all) and `.max_bodies` (32768).
It installs `transform.install3D` too, and calling it again does nothing. The
step runs in the set `.physics`, after `.transform` and before `.camera`,
whatever order the modules are installed in.

## Bodies and colliders

```zig
{{#include ../../snippets/physics_3d.zig:spawn}}
```

A body is made on the first tick its entity has `Transform3D`, `Body3D` and
`Collider3D`. It goes away with the entity, or when either component is
removed. `Body3D` derives a `PrevTransform3D`, so a spawn or a scene load adds
it and the body moves smoothly between ticks. The body kinds:

| Kind        | Moves by                                                                                                     |
| ----------- | ------------------------------------------------------------------------------------------------------------ |
| `static`    | Nothing. Writing `Transform3D` teleports it.                                                                 |
| `kinematic` | `velocity` and `angular_velocity`. It is never pushed and it pushes dynamic bodies.                          |
| `dynamic`   | Jolt. The layer writes the simulated velocity back to `Body3D.velocity`, and a value the game writes is used. |
| `character` | `velocity`, slid through the world. The origin of the entity is the character's feet.                        |

The shapes are `box` (half extents), `sphere`, `capsule`, `cylinder`,
`convex_hull` and `mesh`. Capsules and cylinders stand on the y axis.
`physics3d.addMesh(&world, vertices, indices)` registers triangles and returns
the id that `convex_hull` and `mesh` take. A `mesh` collider is for static and
kinematic bodies only. Sizes are in meters and do not follow
`Transform3D.scale`. A trigger (`is_trigger`) detects overlaps and never
blocks, and it also sees bodies that sleep.

A body's shape is fixed when Jolt makes it. After an edit to the collider,
`kind`, damping, `gravity_scale`, the locks or the flags, set
`Body3D.rebuild = true`. `physics3d.unbuiltShapes(&world)` counts the bodies
the layer could not build: a shape Jolt cannot build, a hull of points on one
line for example, and a body that locks every axis. Each of them logs why, and
a healthy world has none.

## Forces, impulses and locks

Five methods of `Body3D` push a dynamic body:

- `addForce(force)` pushes it through its center of mass, in newtons.
- `addTorque(torque)` turns it about the world axes through its center of mass,
  in newton meters.
- `addForceAt(.{ .force, .point })` pushes it at a world point. A point off the
  center of mass also turns it.
- `addImpulse(impulse)` adds impulse over mass to its velocity, on top of a
  `velocity` the game wrote in the same tick.
- `addImpulseAt(.{ .impulse, .point })` does the same at a world point. A point
  off the center of mass also changes the angular velocity, so one call kicks a
  body into a spin.

```zig
{{#include ../../snippets/physics_3d.zig:forces}}
```

What a tick adds acts in the physics step of that tick and is then cleared. A
force that lasts, such as a thruster or buoyancy, is added again every tick,
from a system in `.update` or a script's `update`. A frame that runs several
ticks runs a system or a script in each, but applies a force added once, from
the frame's render callback for example, to one tick only. While the world is
paused (`dt` of 0) what was added waits for the next step. In the editor's edit
mode it is dropped. Static, kinematic and character bodies ignore the five
methods.

`lock_rotation` and `lock_translation` are `physics3d.AxisLocks`: an `x`, `y`
and `z` flag for each world axis the body may not turn about or move along. A
crate with rotation locked on `x` and `z` slides upright when it is pushed high,
and still turns about `y`. `AxisLocks.all` locks all three. A dynamic body
needs one free axis: one that locks all six is not built, and the log says so.
Make it static instead.

```zig
{{#include ../../snippets/physics_3d.zig:locks}}
```

The Inspector shows the locks as a tick box per axis.

## Characters

A `.character` body uses Jolt's CharacterVirtual. Its shape is swept through
the world each tick, and it slides along walls. `CharacterState3D` holds the
settings and the results of the last move:

- `max_slope_deg` (50) is the steepest slope it walks up, `step_height` (0.4 m)
  the highest stair, and `floor_snap` (0.5 m) how far it is pulled down to stay
  on the ground.
- `push_strength` (100 N) and `mass` (70 kg) decide how hard it pushes dynamic
  bodies. It rides moving ground.
- `on_floor`, `on_wall`, `on_ceiling`, `ground`, `floor_normal`, `wall_normal`,
  `floor_velocity` and `floor_entity` describe the last move. `air_time` counts
  the seconds since the character left the ground, for coyote time.

A character takes no gravity. Game code adds it to `velocity` while the
character is in the air:

```zig
{{#include ../../snippets/physics_3d.zig:walk}}
```

The layer writes the slid velocity back to `Body3D.velocity`, so a game that
only adds gravity and input keeps correct values. Characters are moved one
after another, in ECS order, so the result does not depend on threads. A
character's collider must be a capsule, sphere, cylinder or box.

## Collision hooks

A script component on the entity gets the hooks of 2D physics:
`onCollisionEnter`, `onCollisionExit`, `onTriggerEnter` and `onTriggerExit`.

```zig
{{#include ../../snippets/physics_3d.zig:script}}
```

The same events go to the event queue `e.ecs.Events(physics3d.Event)`, by kind
and then by entity, and a system reads them with
`e.ecs.EventReader(physics3d.Event)`, as [ECS](ecs.md#events) describes.
Systems in the set `.react` read this tick's events, and systems that run
before the physics read them on the next tick. The events come
from collisions of a dynamic body with anything, of a character with a static
or kinematic body, and from every body that is not static entering or leaving
a trigger. In a trigger event `a` is the trigger. Two kinematic or character
bodies raise no event, and neither does a static body with a kinematic one.

A body built again, by `Body3D.rebuild` or a change of a terrain's heights,
keeps its pairs. A pair that still touches gets no second enter, and one that
no longer touches gets its exit. When an entity is destroyed, or loses its
`Body3D` or `Collider3D`, each of its pairs gets its exit. The hooks of that
exit run only on the entity that is left, and its other entity is the one that
is gone.

## Queries

```zig
{{#include ../../snippets/physics_3d.zig:queries}}
```

- `raycast(world, from, to, mask, .{ .ignore = e })` returns the closest hit,
  with its `entity`, `point`, `normal` and `fraction`.
- `shapeCast` sweeps a shape along `motion` and returns the first hit.
- `overlap` writes the entities whose colliders overlap a shape, in order of
  entity bits, and returns how many it wrote.
- `cameraProbe(.{ .w, .from, .to, .radius, .mask, .target })` returns how far
  a sphere travels from `from` towards `to` before it touches a collider of
  `mask`. It passes through `target` and the entities below it.
- `teleport(world, e, pos, rot)` moves an entity and its children to a world
  position, and rotation when `rot` is not `null`, without sweeping and without
  interpolating from the old place (`transform.teleport3D`).

Masks come from `L.mask`. Triggers are skipped unless the mask has
`.withTriggers()`.

`physics3d.installCameraCollision(&world)` keeps the swing arm cameras of the
world out of walls. The arm casts a sphere from its root towards where the
camera wants to be. It pulls the camera in at once when something is in the
way, and eases back out at `recover_speed` when the way clears. It installs
`camera3d` when the world has not.

The sphere stops only at the colliders on the camera's own
`CameraSwingArm3D.collision_layers`, every layer by default. It passes through
triggers, the camera's target and the entities below the target, so the
player's own collider never pulls the camera in. The Inspector shows the mask
as a box per layer of the game's `Collider3D`, and a game changes it at any
time; the next tick uses it.

The mask does not follow the collision matrix. A lake surface on a `water`
layer that no body collides with lets the hero walk into the lake, and still
keeps a camera whose mask names `water` above the surface when the player
turns it to look up from below. When the hero dives, the game takes `water`
out of the mask and the camera follows under the surface:

```zig
{{#include ../../snippets/physics_3d.zig:camera}}
```

## Each tick

Game code and scripts set `Body3D.velocity` in `.update`. In `.post_update`
the physics systems run in the set `.physics`:

1. Bring the world transforms up to date.
2. Make new bodies, drop the ones that lost a component, and apply teleports,
   velocity writes, forces and impulses.
3. Move characters.
4. Drive kinematic bodies.
5. Step Jolt on the ECS workers. No extra threads start.
6. Write the bodies that moved back to `Transform3D` and `Body3D.velocity`.
7. Collect events and call the hooks.
8. Bring the world transforms up to date again.

Static and kinematic bodies follow their parent: Jolt gets the world
transform, and a kinematic body's velocity is in the parent's frame. Dynamic
and character bodies are simulated in world space. They may hang under a
parent that is not simulated, and their local transform is derived from the
result. One under another dynamic or character body becomes a root where it
stands, and the log says so.

Jolt is built with its cross-platform determinism switch. The same inputs give
the same results on any worker count, as long as the game code that feeds the
bodies uses `enginex.math.det`, as [Determinism](determinism.md) explains.

## Limits

- One collider per entity.
- No joints, vehicles, soft bodies or one-way platforms.
- At most 61 layers, and the matrix is fixed at install.
- Shapes ignore `Transform3D.scale`.

`zig build physics3d` runs the 3D physics example as a headless trace, and
`zig build -Doptimize=ReleaseFast physics3d-bench` times 10000 boxes and 100
characters.
