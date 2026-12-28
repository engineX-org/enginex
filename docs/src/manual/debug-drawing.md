# Debug drawing

`enginex.debug` draws lines, arrows, boxes, spheres, circles and crosses over
the game. A game or an engine module appends shapes during a tick or while it
records a frame. It writes no render code, and the render graph needs no pass
for it.

```zig
{{#include ../../snippets/debug-drawing.zig:draw}}
```

| Call | Shape |
| --- | --- |
| `line`, `polyline` | Segments between 3D points. `polyline` takes `closed`. |
| `arrow` | A line with a head at its end. |
| `box`, `orientedBox` | The edges of an `Aabb`, or of a box with half sizes and a rotation. |
| `sphere`, `circle` | Three circles about the axes, or one circle in the plane of a normal. |
| `cross` | Three axis lines through a point. |
| `line2d`, `arrow2d`, `rect2d`, `orientedRect2d`, `circle2d`, `cross2d`, `polyline2d` | The same in 2D world coordinates. |

`Style` has three fields:

- `color`, sRGB as written.
- `depth_test`, for 3D shapes only, default true. A shape with `false` is
  drawn on top of the scene.
- `ticks`, how many ticks the shape stays. With `ticks = 0`, a shape appended
  during a tick stays until the next tick starts, so a frame between two ticks
  still shows it and two ticks in one frame do not draw it twice. A shape
  appended while the frame is recorded is drawn in that frame only.

## Worlds and systems

Each world has its own list of shapes, a resource that `debug.of` makes on
first use. The lists belong to the debug shapes of the run, `ctx.run.debug`,
which a world finds through its link to the run: `World.init` with
`.link = &ctx.run.link`. A world with no link is drawn by nothing, so its
handle does nothing.

Call `debug.install(&world)` once when the first shape comes from a system. A
system that runs beside others takes `ecs.Res(debug.List)` and draws through
`list.get().from()`, also from a `parEach`:

```zig
{{#include ../../snippets/debug-drawing.zig:system}}
```

Each thread of the world's pool appends to its own buffer, and the frame joins
them in an order that does not depend on the worker count.

## How it looks

The engine draws every list inside the present pass, after the last effect of
the render graph and under the screen-space layers of that pass. The colours
are the ones given: tonemap, glow, depth of field and the temporal passes never
see the lines, so TAA and FSR2 do not smear them. A line is 1.5 points wide,
`ctx.run.debug.line_width`, with a soft edge, on every backend. Masked and
blended meshes do not hide a depth tested line. A frame with a depth tested
line costs one more depth pass of the view's opaque meshes.

## Turning it off

`-Ddebug-draw=<bool>` compiles it. The default is true for Debug builds and
false otherwise, and `GameOptions.debug_draw` overrides it. Without it every
call is an empty function and `debug.compiled` is false.
`ctx.run.debug.enabled = false` turns it off at run time: nothing is appended
and nothing is drawn. The editor has a Debug checkbox for it.

## In the editor

The editor's Scene view and Game view draw the list of the game's world. A
game can also draw for the edited world, where no system runs, with an
`editorOverlay` method:

```zig
{{#include ../../snippets/debug-drawing.zig:overlay}}
```

The editor calls it once per frame while the Scene view is visible. Its shapes
show in the Scene view only, 2D or 3D, depth tested against the scene.
`zig build hero3d -- --editor --debug-draw` shows the wolf's route and ranges
this way.
