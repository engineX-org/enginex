# 3D cameras

`enginex.camera3d` is the camera system of 3D games. It works like the
[2D cameras](../2d/cameras.md): a camera is an entity with `Camera3D` and
`Transform3D`, and a `CameraBrain3D` resource picks the enabled camera with
the highest `priority` and hands the renderer its view. `e.installDefaults`
installs it in a `3d` build, and `camera3d.install(world)` installs it on its
own. A 2D build has no `enginex.camera3d`.

A camera is a root entity. A rig writes the world transform of the camera into
its `Transform3D`, so a camera without a rig stays where its transform puts
it. This game has a third-person camera on a swing arm and a first-person
camera on the same hero:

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

`CameraSwingArm3D` is an arm from its `target` entity to the camera. The arm
starts `target_offset` above the target, in world axes, and is `length` metres
long. The camera sits at the end and looks back along the arm. `yaw` turns the
arm about +y, and at 0 the camera is behind a target that looks along -z.
`pitch` raises the arm above the target, so a positive pitch looks down on it.
`socket_offset` moves the camera at the end of the arm in its own axes: x to
the right for an over the shoulder view, y up and z back.

The root of the arm follows the target with `position_lag`. The arm turns
toward its yaw and pitch with `rotation_lag`, which is `.none` by default.
With `follow_rotation` on, the arm turns with the heading of the target, its
turn about +y, and `yaw` counts from the way the target faces. The target's
pitch and roll never tilt the arm. A chase camera is an arm with
`follow_rotation` and a `rotation_lag`.

`FirstPerson` puts the camera at the eye of its `target`, `eye_offset` above
the target's position. A positive `pitch` looks up.

Both keep `yaw` and `pitch` in radians while the game runs. A scene file holds
them as `yaw_deg` and `pitch_deg`. When the target is null or destroyed, an
arm keeps its last root, and an arm that never had a target does not place the
camera. A first-person camera without a target keeps its position and only
turns.

## Look and zoom

The game feeds the rigs before `world.update`. `ctx.input.look(dt)` is the
look input of one tick in radians: the mouse while the pointer is locked, and
the right stick of any pad. Its y looks down on the target of an arm, so a
first-person rig takes it negated:

```zig
{{#include ../../../snippets/cameras_3d.zig:look}}
```

`look` clamps the pitch between `min_pitch_deg` and `max_pitch_deg`: -20 to 80
degrees for an arm and -88 to 88 for a first-person camera.
`CameraSwingArm3D.zoom(delta)` makes the arm longer, or shorter for a negative
delta, between `min_length` and `max_length`.

## Top-down

A top-down camera is a `CameraSwingArm3D` that the game does not feed with
`look`. A steep pitch, 60 degrees here, and `follow_rotation` off keep its
angle while the target walks and turns:

```zig
{{#include ../../../snippets/cameras_3d.zig:top_down}}
```

## Shake

`CameraShake3D` shakes any `Camera3D`, with or without a rig. It works like
`CameraShake2D`. `camera3d.addTrauma(world, amount)` adds trauma to the live
camera, and `camera3d.addTraumaTo(world, camera, amount)` to one camera.
Trauma is clamped at 1 and decays by `decay` per second. Each tick the view
moves by up to `amplitude` metres along the camera's own axes and turns by up
to `rotation_amplitude_deg` in pitch, yaw and roll. Both scale with the square
of the trauma and with smooth noise that changes `frequency` times a second.
The noise comes from `seed`, so a shake is the same for the same seed, trauma
and tick rate.

```zig
{{#include ../../../snippets/cameras_3d.zig:shake}}
```

`camera3d.viewAt` adds the shake of the current tick to the view and does not
interpolate it. `camera3d.current` leaves it out, so game logic that reads the
view does not shake. `camera3d.setShakeScale(world, 0)` turns shake off, for an
accessibility option.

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

A swing arm pulls the camera in when something stands between the root of the
arm and the place the camera wants to be. The camera moves back out at
`recover_speed` metres per second.
The brain calls `CameraBrain3D.collision`, a function that casts a sphere of
`collision_radius` along the way. It gets a `camera3d.Probe` with the way, the
radius, the camera's `collision_layers` and its target, which the sphere passes
through with the entities below it. It returns the fraction of the way, 0 to 1,
that the sphere travels before it hits something, or null when the way is
clear.
`physics3d.installCameraCollision(world)` sets it from the Jolt world, as
[3D physics](../physics-3d.md) describes.
