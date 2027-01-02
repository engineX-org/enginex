# 2D physics

`enginex.physics2d` puts Box2D bodies behind components. Courier's world runs on
it, as `examples/courier/README.md` in the engine repository
describes.

## Layers and install

A game declares its collision layers as an enum. `physics2d.Layers(Layer)` gives
it a collision matrix, query masks and a typed `Collider2D`:

```zig
{{#include ../../snippets/physics_2d.zig:layers}}
```

`collide(a, b)` is symmetric. A game with a `project.zon` can keep the matrix
in the file and install with `ctx.project.collisionMatrix(Layer)`, as
[Project settings](project-settings.md#collision-layers) shows, and a game from
`enginex init` does. The editor's Project Settings panel edits the matrix of
the file as a grid of checkboxes, see
[In the editor](project-settings.md#in-the-editor).

 `install` also takes `.gravity` (pixels per
second squared, default 9.81 m/s² in pixels), `.units_per_meter` (48),
`.substeps` (4) and `.workers`. It installs `transform.install2D` too, and
calling it again does nothing.

## Bodies and colliders

```zig
{{#include ../../snippets/physics_2d.zig:spawn}}
```

A body is made on the first tick its entity has `Transform2D`, `Body2D` and
`Collider2D`. The body kinds:

| Kind        | Moves by                                                                                                                                  |
| ----------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `static`    | Nothing. Writing `Transform2D` teleports it.                                                                                              |
| `kinematic` | `velocity` and `angular_velocity`. It is never pushed and it pushes dynamic bodies.                                                       |
| `dynamic`   | Box2D.                                                                                                                                    |
| `character` | `velocity`, slid along what it touches. Read `CharacterState2D.on_floor`, `on_wall`, `on_ceiling` and `wall_normal` after the tick.        |

Gravity is not applied to characters or kinematic bodies. Characters move as
capsules: a box collider becomes the capsule inscribed in it, and a circle a
capsule of zero length. Collider sizes are in pixels and do not follow
`Transform2D.scale`. A trigger (`is_trigger`) detects overlaps and never blocks.
A `one_way` collider blocks characters and kinematic movers only while they are
above it and moving down. Dynamic bodies treat it as an ordinary solid. A tile
of a [tile map](2d/tile-maps.md#platforms-and-triggers) can be a platform or a
trigger in the same way.

## Forces, impulses and locks

Five methods of `Body2D` push a dynamic body, as in
[3D physics](physics-3d.md#forces-impulses-and-locks):

- `addForce(force)` pushes it through its center of mass.
- `addTorque(torque)` turns it about its center of mass. A positive torque
  turns it the way a positive `angular_velocity` does.
- `addForceAt(.{ .force, .point })` pushes it at a world point. A point off the
  center of mass also turns it.
- `addImpulse(impulse)` adds impulse over mass to its velocity, on top of a
  `velocity` the game wrote in the same tick.
- `addImpulseAt(.{ .impulse, .point })` does the same at a world point. A point
  off the center of mass also changes the angular velocity.

```zig
{{#include ../../snippets/physics_2d.zig:forces}}
```

What a tick adds acts in the physics step of that tick and is then cleared, so
a force that lasts is added every tick, from a system in `.update` or a
script's `update`. A frame that runs several ticks applies a force added once
to one tick only. While the world is paused (`dt` of 0) what was added waits for
the next step. Static, kinematic and character bodies ignore the five methods.

`lock_translation` is a `physics2d.AxisLocks`, an `x` and a `y` flag for each
axis the body may not move along. `lock_rotation` is a `physics2d.RotationLock`,
whose one flag `z` stops the body turning, as the same field of 3D physics does
for each of its axes. The Inspector shows every flag as a tick box.

## Collision hooks

A script component on the entity gets hooks:

```zig
{{#include ../../snippets/physics_2d.zig:script}}
```

The hooks are `onCollisionEnter`, `onCollisionExit`, `onTriggerEnter` and
`onTriggerExit`, and `go` may be left out. They run on the thread that owns the
world, in a fixed order, on both entities of a pair. The same events go to the
event queue `e.ecs.Events(physics2d.Event)`, sorted by kind and then by
entity, and a system reads them with `e.ecs.EventReader(physics2d.Event)`, as
[ECS](ecs.md#events) describes. Systems in the set `.react` read this tick's
events, and systems that run before the physics read them on the next tick.
Box2D reports dynamic contacts and trigger
overlaps. The physics layer raises the contacts of characters with static and
kinematic bodies itself, because Box2D makes none between kinematic bodies.

A pair gets one enter when it starts touching and one exit when it stops,
however many shapes of it touch. A body built again, by `Body2D.rebuild` or a
change of a tile map's cells, keeps its pairs. A pair that still touches gets
no second enter, and one that no longer touches gets its exit in that tick.
When an entity is destroyed, or loses its `Body2D` or `Collider2D`, each of its
pairs gets its exit. The hooks of that exit run only on the entity that is
left, and its other entity is the one that is gone.

## Queries

```zig
{{#include ../../snippets/physics_2d.zig:queries}}
```

`physics2d.raycast(world, from, to, mask, .{ .ignore = e })` returns the
closest hit, with its `entity`, `point`, `normal` and `fraction`. A ray that
starts inside a collider ignores it. `physics2d.overlap` writes the entities
whose colliders overlap a box, circle or capsule placed at `pos` and turned by
`rot` radians, and returns how many it wrote. Masks come from `L.mask`.
Triggers are skipped unless the mask has `.withTriggers()`.
`physics2d.teleport(world, e, pos)` moves an entity without sweeping, and
without interpolation from its old place.

## Each tick

Game code and scripts set `Body2D.velocity` in `.update`. In `.post_update` the
physics systems run in the set `.physics`:

1. Sync new bodies, and apply teleports, velocity writes, forces and impulses
   of game code.
2. Move characters, on all workers.
3. Drive kinematic bodies.
4. Step Box2D on the ECS workers.
5. Write dynamic bodies back to `Transform2D` and `Body2D.velocity`.
6. Collect events and call the hooks.
7. Update the world transforms of children.

`Transform2D` is in pixels and local to the parent. `PrevTransform2D`, the world
transform of the last tick, is saved in `.pre_update`. `Body2D` derives it, so
a spawn or a scene load adds it next to the body. Draw
`GlobalTransform2D.interpolate(prev, global, alpha)`. `ChildOf{ .parent }` makes
an entity a child, and the engine computes its world transform, as
[transforms](transforms.md) explains. Static and kinematic bodies follow their
parent's world transform. Dynamic and character bodies are simulated in world
space, and their local transform is derived from the result.

## Box2D directly

`enginex.b2` is the Box2D 3.2 C API that `physics2d` is built on. The
`physics2d.Physics2D` resource of the world holds the Box2D world as `id`, for
a world setting or a query that the components do not offer:

```zig
{{#include ../../snippets/physics_2d.zig:box2d}}
```

The engine steps that world every tick. A body made with `b2CreateBody` takes
part in the simulation, but it has no entity: no hook, query or component of
`physics2d` reports it. The engine keeps its own table of the bodies it made,
so the user data of a body made this way is the caller's. Box2D lengths are in
pixels, the units of `Transform2D`, and `units_per_meter` pixels make a metre,
48 by default.

## Limits

- One collider per entity, and no joints.
- At most 61 layers. Box2D has 64 category bits and three select query classes.
- The matrix is fixed at install.
- `units_per_meter` is global to the process, so every physics world in it
  shares one value.
- Characters treat dynamic bodies as walls and are not pushed by moving
  platforms.
- Collider edits need `Body2D.rebuild = true`.
