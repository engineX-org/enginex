# Quality settings

A game or a settings menu picks the antialiasing and the upscaling by name,
in one call each. The calls change the passes, targets and constants of the
running [render graph](render-graph.md), so the game never edits a pass list.

## Antialiasing and upscaling

```zig
{{#include ../../snippets/quality_settings.zig:modes}}
```

`setAntialiasing` takes an `enginex.gfx.Antialiasing`: `.none`, `.fxaa`,
`.{ .smaa = .low }` to `.ultra`, `.{ .msaa = 2 }`, 4 or 8, and `.taa`.
`setUpscaler` takes an `enginex.gfx.Upscaler`: `.off`,
`.{ .render_scale = 1.5 }` and `.{ .fsr2 = .quality }`, `.balanced`,
`.performance`, `.ultra_performance` or `.custom`, which keeps the graph's
render scale. MSAA, TAA, the render scale and FSR2 need a 3D project.

`ctx.gfx.antialiasing()` and `ctx.gfx.upscaler()` read back what the graph
does. When several kinds of antialiasing are on, `antialiasing()` returns the
first of TAA, SMAA, FXAA and MSAA. FSR2 shows in `upscaler()`, and a render
scale of 1 reads back as `.off`. `setUpscalerSharpness` sets the sharpness of
FSR2 or of the resample pass, whichever upscales.

When two modes do not go together, the last call wins:

| Call                         | Switches off                                            |
| ---------------------------- | ------------------------------------------------------- |
| `setAntialiasing(.taa)`      | FXAA, SMAA, MSAA of the scene colour, FSR2              |
| `setAntialiasing(.fxaa)`     | SMAA, TAA, MSAA of the scene colour, FSR2               |
| `setAntialiasing(.smaa)`     | FXAA, TAA, MSAA of the scene colour, FSR2               |
| `setAntialiasing(.msaa)`     | FXAA, SMAA, TAA, FSR2                                   |
| `setAntialiasing(.none)`     | FXAA, SMAA, TAA, MSAA of the scene colour               |
| `setUpscaler(.fsr2)`         | FXAA, SMAA, TAA, MSAA of the scene colour, render scale |
| `setUpscaler(.render_scale)` | FSR2                                                    |
| `setUpscaler(.off)`          | FSR2, render scale (back to 1)                          |

FSR2 and TAA resolve the image themselves, so a filter or MSAA on top would
soften or repeat it. Whatever switches FSR2 off restores the native
resolution.

## When a mode is not available

A mode fails with `error.Unavailable` when the graph lacks its passes or the
device cannot run it, such as MSAA above what the device multisamples. Nothing
falls back to another mode. `antialiasingAvailability(mode)` and
`upscalerAvailability(mode)` return the reason, or null when the mode can be
set now. A menu can grey out an entry with it:

```zig
{{#include ../../snippets/quality_settings.zig:availability}}
```

For a graph without a velocity stage, the reason for `.taa` is "this graph has
no velocity stage: add TAA/FSR2 to the graph first".

## Add to graph

`ctx.gfx.addToGraph(feature)` puts into the running graph what a mode needs
and plans it again:

```zig
{{#include ../../snippets/quality_settings.zig:add}}
```

The new passes are off, so the picture does not change until a mode is set.
`.fxaa` is the exception: it switches FXAA on. A pass that needs a material
the project does not have, `taa` or `resample`, gets the engine's default
material. The editor's Save writes that material next to the graph.

| Feature                   | What it adds                                                                                                                                           |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `.taa`                    | The `velocity` stage and its `rg16f` target, a `taa` pass and its `hdr_taa` target before the tonemap, and `scaled` on the scene targets. A single-sample depth prepass beside the scene's, when the graph has one, becomes the velocity stage, which draws that depth; else the stage gets a `depth_vel` target of its own. |
| `.fsr2`                   | The same velocity stage and scaling, an `fsr2` pass and a window sized `hdr_up` target before the tonemap.                                            |
| `.render_scale`           | `scaled` on the scene targets and a `resample` pass after the tonemap, which writes a scaled `ldr_scene`.                                             |
| `.velocity_view`          | The velocity stage, and a pass after the last image that shows the velocity target in place of the picture while it is on.                           |
| `.fxaa`, `.smaa`          | The filter as the present pass. The old present pass becomes a fullscreen pass into a new `rgba8` target, and keeps its effect, inputs and settings. The new present pass reads it and draws the old pass's layers. FXAA and SMAA added in either order give FXAA in front of SMAA. Adding SMAA to a graph whose FXAA present pass is off replaces that pass. |
| `.volumetric_fog`         | The `volumetric_fog` stage before the opaque pass, reading the graph's shadow maps.                                                                    |
| `.ssr`                    | The `ssr` stage in front of the first pass that reads the scene colour after the meshes, and an `hdr_ssr` target that pass reads instead.             |
| `.ssil`                   | The `ssil` stage before the opaque pass and its target. It reads the scene depth through the `depth_resolve` of the depth prepass, which it adds when the graph has none. |
| `.sdfgi`                  | The `sdfgi` stage before the opaque pass.                                                                                                              |
| `.glow`                   | The `glow` stage before the tonemap, and an `hdr_glow` target the tonemap reads instead of the scene.                                                 |
| `.dof`                    | The `dof` stage before the exposure stage, the glow or the tonemap, and an `hdr_dof` target. It reads the scene depth through a `depth_resolve` on the opaque pass. |
| `.exposure`               | The `exposure` stage before the glow stage or the tonemap, and an `hdr_exposed` target.                                                               |
| `.particles`              | The `particles` stage after the last mesh pass that draws into the scene colour. Its soft edges read the scene depth through a `depth_resolve` on the opaque pass. |

`addToGraph` returns `error.Refused`, with the reason in the host's `diag` and
the graph unchanged, when the graph does not have the shape the feature needs.
`.taa`, `.fsr2` and `.render_scale` need a `scene3d` pass with the
`opaque_pass` stage into a colour and a depth target, followed by a tonemap: a
fullscreen pass that reads that colour and writes an `rgba8` target. `.fxaa`
and `.smaa` need a last pass that is a present pass of an effect that can also
run as a fullscreen pass. A 2D project refuses everything but FXAA and SMAA.

## 3D effects

A 3D effect has one switch, its stage in the graph. The scene's `Environment`
and the cameras hold the effect's parameters and have no switch of their own,
so a stage that is on shows the effect in every scene with an `Environment`.

```zig
{{#include ../../snippets/quality_settings.zig:stages}}
```

The stages are `volumetric_fog`, `sdfgi`, `particles`, `ssr`, `ssil`, `glow`,
`dof` and `exposure`. `stageAvailability` returns the reason a stage cannot be
switched on, and `stageEnabled` reads the switch. `ctx.gfx.setPassEnabled`
switches any pass by name, and `passEnabled(name)` reads it.

## Saving the settings

Everything the calls above change is one value,
`enginex.rendergraph.settings.Settings`: the sample counts of the targets, the
render
scale, whether each pass is on, and the constants set on the passes. A game
keeps it in a file of its own and applies it over the graph at the next start:

```zig
{{#include ../../snippets/quality_settings.zig:settings}}
```

`applySettings` matches targets and passes by name and skips the names the
graph lacks. It returns false, with the graph as before, when the plan refuses
the result. The settings text looks like
`.{ .render_scale = 0.75, .passes = .{ .{ .name = "ssao", .enabled = false } }
}`.
A value set with `ctx.gfx.setUniform` is not a setting; the constants are the
`set` lists of the passes.

The editor's Save graph writes these settings into the graph file and changes
nothing else in it. Passes that game code adds with `ctx.gfx.addToGraph` are
not edits of the file, so Save leaves them out. Add to graph in the panel does
change the file.

## The Render Graph panel

The panel starts with a Quality section that calls the same functions. Its
Antialiasing and Upscaling lists grey out what the graph or the device cannot
do, with the reason as a tooltip. A mode that only needs passes has an Add to
graph button. The render scale slider shows for the render scale upscaler,
and the sharpness slider for FSR2 or the resample pass. The checkboxes of the
3D effects switch their stages. A 2D game's list has None, FXAA and the four
SMAA presets.
