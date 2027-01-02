# 3D cameras

`enginex.camera3d` is the camera system of 3D games. It works like the
[2D cameras](../2d/cameras.md): a camera is an entity with `Camera3D` and
`Transform3D`, and a `CameraBrain3D` resource picks the enabled camera with
the highest `priority` and hands the renderer its view. `e.installDefaults`
installs it in a `3d` build, and `camera3d.install(world)` installs it on its
own. A 2D build has no `enginex.camera3d`.

A camera is a root entity. A rig writes the world transform of the camera into
its `Transform3D`, so a camera without a rig stays where its transform puts
it. This game has an orbit camera and a first-person camera on the same hero:

```zig
{{#include ../../../snippets/cameras_3d.zig:rig}}
```

`Camera3D` holds the projection, `.perspective` with `fov_deg` or
`.orthographic` with `ortho_size`, the `near` and `far` clip planes, the
priority and the blend. Its `dof` and `exposure` fields are the camera's part
of [depth of field and exposure](post.md). The
[components](../../reference/components.md) reference lists every field with
its default.

## Rigs

`ThirdPersonOrbit` circles its `target` entity. The camera orbits a pivot
`pivot_offset` above the target, `distance` metres away. `yaw` turns about +y,
and 0 looks along -z. `pitch` is the angle of the camera above the pivot, so
a positive pitch looks down on the target. `shoulder` moves the camera sideways
for an over the shoulder view. The pivot follows the target with `damping`.

`FirstPerson` puts the camera at the eye of its `target`, `eye_offset` above
the target's position. A positive `pitch` looks up.

Both keep `yaw` and `pitch` in radians while the game runs. A scene file holds
them as `yaw_deg` and `pitch_deg`. When the target is null or destroyed, an
orbit camera keeps its last pivot, and an orbit camera that never had a target
is not placed at all. A first-person camera without a target keeps its
position and only turns.

## Look and zoom

The game feeds the rigs before `world.update`. `ctx.input.look(dt)` is the
look input of one tick in radians: the mouse while the pointer is locked, and
the right stick of any pad. Its y looks down on an orbit target, so a
first-person rig takes it negated:

```zig
{{#include ../../../snippets/cameras_3d.zig:look}}
```

`look` clamps the pitch between `min_pitch_deg` and `max_pitch_deg`: -20 to 80
degrees for an orbit and -88 to 88 for a first-person camera.
`ThirdPersonOrbit.zoom(delta)` moves the camera away from the target, or
towards it for a negative delta, between `min_distance` and `max_distance`.

## Switching and blends

The live camera is the enabled one with the highest `priority`. With equal
priorities the camera enabled last wins. `blend_in` says how the view arrives
when a camera becomes the live one: `.cut` jumps, and `Blend.over(seconds)`
eases from the view shown at the switch. Disable a camera with
`Camera3D.enabled = false` to hand the view back.

## Reading the view

The camera system runs in `.post_update`, in the set `.camera`, after the
transforms, physics and the game's systems, and before `.view`. The brain keeps
the views of the last two ticks. `camera3d.viewAt(world, alpha)` interpolates
between them for the frame that `render` draws:

```zig
{{#include ../../../snippets/cameras_3d.zig:view}}
```

A `View3D` has the position, the rotation, the field of view and the clip
planes, and gives `forward()`, `viewMatrix()` and `projection(aspect)`.
`camera3d.current(world)` is the view of the last tick, for game logic.
`camera3d.snap(world)` places every camera at once and cuts the view, for a
teleport or a level start. The brain has no view before the first tick or
`snap`.

## Collision

An orbit camera pulls in when something stands between the pivot and the
place it wants to be, and moves back out at `recover_speed` metres per second.
The brain calls `CameraBrain3D.collision`, a function that casts a sphere of
`collision_radius` along the way. It gets a `camera3d.Probe` with the way, the
radius, the camera's `collision_layers` and its target, which the sphere passes
through with the entities below it. It returns the fraction of the way, 0 to 1,
that the sphere travels before it hits something, or null when the way is
clear.
`physics3d.installCameraCollision(world)` sets it from the Jolt world, as
[3D physics](../physics-3d.md) describes.
