# 2D cameras

`enginex.camera2d` is a camera system of virtual cameras and a brain. A virtual
camera is an entity with `Camera2D` and `Transform2D`, its centre, plus
optional behaviours. The `CameraBrain2D` resource picks the enabled camera with
the highest `priority`, blends from the previous one, and hands the renderer
the view. Every camera component is a built-in scene component, so a rig is
data: `examples/courier/scenes/stage.scene` in the engine repository has one.

```zig
{{#include ../../../snippets/cameras_2d.zig:rig}}
```

`camera2d.install(world, .{})` creates the brain, the camera system and the
render hook that gives the renderer its views. A 2D build's
`e.installDefaults` calls it. Follow targets, the confiner probe and the view
centre are world positions. A camera under a parent keeps its local
`Transform2D` and is steered in world space.

```zig
{{#include ../../../snippets/cameras_2d.zig:calls}}
```

`addTrauma` shakes the live camera. `snap` places every camera where it wants
to be and cuts the view, for a teleport or the start of a level. `viewAt` gives
the view of an output at the render alpha.

## Fitting a board

`camera2d.fit` points a camera at the middle of a world rectangle and zooms it
so the rectangle, grown by `margin` world units on every side, fills the base
size of the `.view` of `project.zon`. Every canvas of every
[view policy](../text.md#canvas-units) holds the base size, so the board stays
in view at every window size and shape. Call it once, when the board or the
level is known, not every tick:

```zig
{{#include ../../../snippets/cameras_2d.zig:fit}}
```

A camera with a follow or a path behaviour moves away from where `fit` put it
on the next tick. `zoom` stays.

## Behaviours

Per tick, for each enabled camera, the system runs in this order:

1. `CameraShake2D` decays its trauma and computes its offset.
2. `CameraPath2D`, while it plays, sets the position and skips steps 3 to 8.
3. The system finds the `CameraConfiner2D` region that holds the probe point.
4. `CameraFollow2D` wants the target's position plus `offset`, scaled by the
   region's `offset_scale`.
5. `CameraLookAhead2D` adds its lead to the wanted x.
6. `CameraDeadZone2D` holds the wanted position until the target leaves the
   zone.
7. A region with `clamp = .target` clamps the wanted position.
8. Damping moves the camera toward the wanted position. A region with
   `clamp = .view`, the default, then clamps the camera's position.
9. `CameraConfiner2D.limits` clamps the position into the world.

A camera with no behaviour stays where its `Transform2D` is, so game code can
pan it by writing the transform.

- `CameraConfiner2D.clamp` picks when regions apply. `.view` clamps the
  camera's position after damping, so the view never leaves a region.
  `.target` clamps the wanted position before damping, so the camera eases
  toward the edge and can drift past it while it catches up. Courier uses
  `.target`. On an axis where a region is not larger than the view, the view is
  centred on it. The slice behind `regions` must outlive the camera.
- `Region` has `free_x`, `free_y` and `offset_scale`, for rules like "in the
  shaft the view is free vertically and looks half as far up".
- `Damping` is `.none`, `.lerp_per_second = k` or `.exp_per_second = k`. The
  lerp moves `pos += (want - pos) * min(k * dt, 1)` and depends on the tick
  rate. The exponential one moves by `1 - exp(-k * dt)` of the way and gives
  the same motion at any tick rate.
- `CameraLookAhead2D` reads the target's speed from its `Body2D.velocity`, or
  from how far it moved. Its direction comes from a `Facing` component on the
  target, or from the sign of the horizontal velocity.
- `CameraShake2D` is deterministic:
  `offset = (sin(phase.x) * amplitude.x, cos(phase.y) * amplitude.y) *
  trauma^2`.
  `camera2d.setShakeScale(world, 0)` turns shake off, for an accessibility
  option.

## In the editor

Select a camera in [the editor](../editor.md) and the Scene view draws its rig
from the values the camera system uses:

| Shape | Colour | What it is |
| --- | --- | --- |
| View rectangle | White | The part of the world the camera's output shows from where the camera is, at its `zoom`. |
| Dead zone | Yellow | The `CameraDeadZone2D` zone of `half_size` around the camera. The camera stays still while the aim point is inside. |
| Limits | Red | `CameraConfiner2D.limits`. |
| Regions | Orange | Each `Region` of the `CameraConfiner2D`. |
| Follow line and cross | Cyan | A line to the `CameraFollow2D` target, and a cross on the aim point: the target's position plus `offset`, scaled by the region's `offset_scale`. |

- The shapes are in world pixels. The dead zone does not shrink with `zoom`,
  since the system compares it with world distances.
- The view rectangle has the size of the camera's brain output. In the editor
  that is the canvas of the window the Game view shows. See
  [The Game view](../editor.md#the-game-view).
- An unselected camera draws nothing. A scene can hold many cameras, and their
  view rectangles would cover each other.
- While the game runs the shapes follow the camera as the system moves it.
- Preview in the toolbar draws the Scene view from a camera of the scene. See
  [The camera preview](../editor.md#the-camera-preview).
- Frame selection, F, fits the rig in the Scene view: every shape but the line
  to the target.
- The shapes are debug shapes, so a build without debug drawing does not show
  them. `camera2d.drawRig` draws the same rig from game code:

```zig
{{#include ../../../snippets/cameras_2d.zig:draw_rig}}
```

## Blends and priority

`Blend.cut` jumps, and `Blend.over(seconds)` eases over that time, with an
optional `Ease` curve. A blend starts from the view shown at the switch. With
equal priorities, the camera enabled last wins, then the lower entity index. A
cutscene camera with a higher priority takes over, and disabling it hands the
view back.

## When it runs

The camera system is one exclusive system in `.post_update`, in the set
`.camera`. It runs after the transforms, `physics2d` and the game systems that
move camera targets, whatever order they are installed in. Systems that read
the view join `.view` with `world.addSystemIn(.post_update, .view, "name", f)`.
Game code that runs before `world.update` can set `CameraFollow2D.offset`,
`CameraFollow2D.target`, `Facing.dir` or `Camera2D.enabled`, and the camera
sees it the same tick.

The brain keeps the previous and the current view. `viewAt(world, output,
alpha)` interpolates the centre and the zoom between them, so the camera is
smooth at any refresh rate. The shake offset is the current tick's.
`camera2d.view(world, output)` is the last tick's view without interpolation,
for game logic.

## Layers and split screen

The view moves and scales the canvas passes with `.space = .world`, the
default. Passes with `.space = .screen`, such as a background plate, stay in
screen space, and so do the overlay layers of the present pass, such as a HUD. A
`Sprite2D` with `Parallax2D` scrolls in a world
layer, as [sprites](sprites.md) shows. `Camera2D.mask` picks the render graph
layers the camera shows. `ctx.gfx.setView(center, zoom)` sets the view of a
game that does not use the camera system.

For split screen, `brain.addOutput(viewport)` adds an output and returns its
index. Cameras pick one with `.output`, and `camera2d.viewAt(world, output,
alpha)` returns its view. The passes of the [render graph](../render-graph.md)
run once per output. A brain holds up to 4 outputs.

3D games use `Camera3D` and `CameraBrain3D` with `CameraSwingArm3D` and
`FirstPerson`, as [3D cameras](../3d/cameras.md) explains.
