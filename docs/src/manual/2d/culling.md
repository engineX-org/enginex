# 2D culling

The canvas leaves out a draw when its bounds miss the view of the output that
draws it. A draw is a quad, a mesh, a polygon, a circle or a glyph. Games need
no change for it.

Every canvas call records the bounds of the vertices it emitted, after
`Canvas.xf`. At the end of the frame each canvas pass tests those bounds against
the rectangle its output shows. That rectangle is the camera's view for a
`.world` layer, and the output's size for a `.screen` layer and for the overlay
layers of the present pass. A draw that no view sees is not copied into the
vertex buffer. A draw that one output sees and another does not is only in the
batches of the first. A split-screen game, or an editor with two views, culls
each view against its own rectangle, with that view's centre and zoom. Draw
order, blending and batching do not change, so the picture is the same bytes.

## Settings

| Setting                                                | Meaning                                                                                                                                                                                                                                                       |
| ------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ctx.gfx.culling`                                      | Switch for all canvases. Default on. Courier and `culling2d` take `--no-cull`.                                                                                                                                                                               |
| `Canvas.cull`                                          | Switch for one canvas. Default on.                                                                                                                                                                                                                            |
| `ctx.gfx.cull_margin`, `Canvas.cull_margin`            | Canvas units added around every view. Default 0. Set it when a custom shader or an inline effect shows a draw beyond its bounds.                                                                                                                             |
| `Canvas.reserveTrisIn(tex, wrap, n, bounds)`           | `reserveTris` with the rectangle that holds every vertex written. Bulk draws such as particle batches pass their bounds here. `reserveTris` and `Canvas.effect` are never culled.                                                                            |
| `Canvas.custom(.{ .data, .bounds, .prepare, .draw })` | A draw made by other code, such as the [2D particles](particles.md). `bounds` is its box in canvas coordinates before `Canvas.xf`, and the canvas applies its transform. The draw is kept for the views that see the box and left out of the others. `prepare` runs either way. `data` points at the caller's own state, which must stay where it is until the frame is drawn. `prepare` and `draw` get it back, with the renderer in `CustomEnv.gfx`. |

Every view also keeps what is within 2 pixels of its edge, so rounding in the
GPU transform cannot drop the last pixel of a draw.

## What is not culled

Lights, occluders and shadow casters (`ctx.gfx.lights`, `ctx.gfx.addOccluder`)
are not canvas draws. A light outside the view still lights it, and a wall
outside the view still casts a shadow into it. Glow, blur and the other passes
of the graph work on targets that hold only the view, so a draw outside the
view has no effect on them, with or without culling.

## Counting

The [profiler](../profiling.md) has the counters `gfx.cull_items` (draws
tested, summed over views), `gfx.culled_items` and `gfx.culled_vertices`.
`gfx.vertices` and `gfx.indices` count what was uploaded. `ctx.gfx.cull_stats`
holds the same numbers for the last frame, with the draws left out of each
output in `culled_by_output`. In a clone of the engine,
`zig build culling2d` runs the stress example in `examples/culling2d`.
