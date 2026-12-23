# hero3d

hero3d is a small 3D action game on engineX. It shows the 3D renderer, Jolt
characters, skinned animation and the 3D scene editor.

A skinned hero runs, jumps, dashes and swings a sword. A wolf patrols, chases
along the baked navigation mesh around walls and props, leaps and bites.
Crystals are physics sensors counted on the HUD. Props have
colliders made from their models. The orbit camera keeps out of walls. The
level is `hero3d.scene`, with prefabs in `prefabs/`, so it is data.

## Run

From the repository root:

```sh
zig build hero3d                                    # play
zig build hero3d -- --editor                        # the scene editor on hero3d.scene
zig build hero3d -- --headless --autopilot --seed=1 # trace of a scripted run
zig build hero3d -- --view=fp --shot=/abs/f.png --lockstep
zig build -Doptimize=ReleaseFast hero3d -- --bench=out.json --frames=600
```

## Controls

| Action | Keyboard and mouse | Gamepad |
|---|---|---|
| Move | WASD, relative to the camera | Left stick |
| Jump | Space (coyote time and a jump buffer) | A |
| Dash | Shift | B |
| Attack | Left mouse (two swings) | X |
| Look | Mouse | Right stick |
| Zoom | Wheel | |
| First person | F | Y |
| Mouse capture | Tab | |
| Debug views | G | |
| Profiler | F3 | |
| Quit | Esc | |

## Arguments

| Argument | Effect |
|---|---|
| `--assets=<dir>` | Another asset folder. |
| `--res=WxH`, `--no-vsync`, `--lockstep` | Window size, pacing and frame-exact runs. |
| `--scale=N` | With `--lockstep` and a shot or a rendered check: pixels per point of the offscreen image (default 1). |
| `--unthrottled` | With `--no-vsync` on macOS: render as fast as the GPU allows (for GPU timing). |
| `--msaa=1\|2\|4\|8`, `--fxaa`, `--no-fxaa` | Samples of the `hdr` and `depth` targets and the `fxaa` pass, over what `hero3d.zon` says (it has 4x MSAA, FXAA off). |
| `--taa`, `--render-scale=<f>`, `--debug=velocity`, `--aa-graph` | Load `hero3d_aa.zon`: temporal antialiasing (no MSAA unless `--msaa`), the scene at `f` times the window size with a resample pass (Lanczos down, sharpened bilinear up), the velocity target as colour. |
| `--smaa`, `--smaa-preset=low\|medium\|high\|ultra`, `--smaa-threshold=<f>`, `--no-smaa` | Load `hero3d_smaa.zon`: SMAA 1x on the tonemapped image, without MSAA unless `--msaa` is given; `--no-smaa` is the same graph with the pass off. |
| `--exposure`, `--exposure-multiplier=<f>`, `--exposure-speed=<f>`, `--exposure-scale=<f>`, `--exposure-off`, `--exposure-no-stage` | Load `hero3d_exposure.zon` (hero3d.zon plus the `exposure` stage) and give both cameras auto exposure (`Camera3D.exposure`); `--exposure-off` leaves the cameras as they are, `--exposure-no-stage` has the default graph (the baseline of a benchmark). |
| `--tonemap=aces_fit\|linear\|reinhard\|filmic\|aces\|agx`, `--tonemap-white=<f>` | The scene's Environment picks the tonemap curve and the white point. |
| `--exposure-check` | Window check of exposure, auto exposure and the curves; run `--exposure-ref` first for its reference shot (`zig build test-hero3d-exposure` does both). |
| `--volumetric`, `--volfog-grid=<w>x<h>x<d>`, `--no-volfog-temporal`, `--volfog-density=<f>` | Load `hero3d_volumetric.zon` (hero3d.zon plus the `volumetric_fog` stage) and give the scene's Environment volumetric fog: the sun's shafts through the arch and a fog volume lit by the shrine's lights. Needs compute shaders. |
| `--volfog-check` | Window check of volumetric fog; run `--volfog-ref` first for its reference shots (`zig build test-hero3d-volfog` does both). |
| `--ssr`, `--ssr-steps=<n>`, `--ssr-half`, `--ssr-off`, `--ssr-no-stage` | Load `hero3d_ssr.zon` (hero3d.zon plus the `ssr` stage) and give the scene's Environment screen-space reflections: a polished and a satin pool in front of the arch, with the hero standing in the first. `--ssr-half` traces at half size, `--ssr-off` keeps the stage with the Environment's switch off, `--ssr-no-stage` has the same pools and view with the default graph (the baseline for timing). |
| `--ssr-check` | Window check of the reflections; run `--ssr-ref` first for its reference shot (`zig build test-hero3d-ssr` does both). |
| `--ssr-turn-check` | Check of reflections that travel across the screen: a mirror wall turning from 0 to 90 degrees to the view (`zig build test-hero3d-ssr-turn`). |
| `--ssil`, `--ssil-radius=<m>`, `--ssil-intensity=<f>`, `--ssil-half`, `--ssil-off`, `--ssil-no-stage` | Load `hero3d_ssil.zon` (hero3d.zon plus the `ssil` stage) and give the scene's Environment screen-space indirect lighting: a red wall in the sun behind the hero, a pale floor in front of it and a pale wall in the shade at its left end, which take the red light the wall bounces. `--ssil-half` computes it at half size, `--ssil-off` keeps the stage with the Environment's switch off, `--ssil-no-stage` has the same walls and view with the default graph (the baseline for timing). |
| `--ssil-check` | Window check of the indirect light; run `--ssil-ref` first for its reference shot (`zig build test-hero3d-ssil` does both). |
| `--dof`, `--dof-shape=box\|hexagon\|circle`, `--dof-quality=very_low\|low\|medium\|high`, `--dof-amount=<f>`, `--dof-near`, `--dof-off`, `--dof-no-stage` | Load `hero3d_dof.zon` (hero3d.zon plus the `dof` stage) and give the live cameras depth of field: sharp up to 8 m, blurred beyond it, fully from 20 m. `--dof-near` blurs what is within 1.2 m of the camera too, `--dof-off` keeps the stage with the cameras' blur off, `--dof-no-stage` has the same cameras with the default graph (the baseline for timing). |
| `--dof-check` | Window check of the depth of field; run `--dof-ref` first for its reference shot (`zig build test-hero3d-dof` does both). |
| `--decals` | A target of paint on the ground left of the hero (albedo, normal and glossy ORM texture) and a glowing ring on the right. |
| `--decals-n=<n>` | `n` small decals on a grid over the ground in view, each with its own turn (for benchmarks). |
| `--decal-check` | Window check of decals (`zig build test-hero3d-decal`). |
| `--debug-draw` | Debug shapes: the wolf's route, its sight and lose ranges, a sphere on every crystal. With `--editor` they show in the Scene view only. |
| `--debugdraw-check` | Window check of debug drawing (`zig build test-hero3d-debugdraw`). |
| `--sdfgi`, `--sdfgi-off`, `--sdfgi-no-stage`, `--sdfgi-cascades=<n>`, `--sdfgi-bounce=<f>`, `--sdfgi-debug=gi\|cascades` | Load `hero3d_sdfgi.zon` (hero3d.zon plus the `sdfgi` stage) and the room of `checks/sdfgi.scene`: a closed room with a red wall, a green wall, a skylight the sun shines through onto the red wall and the floor, a lamp on the floor and a partition that shuts a second lamp in a corner. The Environment asks for SDFGI. `--sdfgi-off` keeps the stage with the Environment's switch off, `--sdfgi-no-stage` has the same room with the default graph (the baseline for timing), `--sdfgi-debug=gi` shows the light of the probes alone and `cascades` tints each pixel by the cascade that lights it. |
| `--sdfgi-check` | Window check of SDFGI; run `--sdfgi-ref` first for its reference shot (`zig build test-hero3d-sdfgi` does both). |
| `--quality-check` | Default graph: adds what it lacks, switches through none, FXAA, SMAA, MSAA, TAA, FSR2, a render scale and off with `gfx.setAntialiasing` and `gfx.setUpscaler`, and checks the shots. |
| `--fsr2`, `--fsr2-quality=quality\|balanced\|performance\|ultra`, `--no-fsr2`, `--render-scale=<f>` | Load `hero3d_fsr2.zon`: FSR2 upscaling of the scene rendered at `f` (0.5 by default) or at the size the quality mode asks for; `--no-fsr2` is the same graph with a plain bilinear copy. |
| `--no-ssao`, `--no-fog` | Switch the ambient occlusion passes off in the graph, and fog off in the scene, to compare or time them. |
| `--shot=/abs/file.png` | Saves a screenshot. |
| `--view=orbit\|fp`, `--yaw`, `--pitch`, `--distance`, `--hero-at=x,z` | The starting view. |
| `--debug=<name>`, `--cluster=cpu\|gpu`, `--no-shadows`, `--no-point-shadows` | Rendering switches. |
| `--scene=<file>`, `--graph=<file>` | Another scene or render graph file. |
| `--workers=<n>` | ECS worker count. |
| `--autopilot --seed=N [--ticks=N]` | A deterministic route that prints a trace. |
| `--autopilot-check` | Runs the route twice and with every worker count, and checks the traces agree. Takes `--tick-hash=<file>`, `--expect-hash=0x..` and `--expect-state=0x..`. |
| `--selftest`, `--scene-check`, `--editor-ids` | The checks run by `test-hero3d`. |
| `--anim-check` | Headless check of tweens and timelines: a door tween ends on tick 30, a timeline on the door drives a lamp hanging from it through the path `Lamp` (peak on tick 60, end on tick 120) and slides the door, and 0 and all workers give the same numbers. The entities exist only in the check. `zig build test-hero3d-anim` runs it. |
| `--animgraph-check` | Headless check of the animation graph on the hero's model (`anim/hero.animgraph`: idle, walk and run as a blend space on speed, a jump state on a trigger with an exit time, an upper-body layer with a joint mask). A test entity named `graph hero` is driven by a script: weights and states on given ticks, the trigger consumed once, the jump's return on its exit-time tick, the `swing` event once per pass, only the masked joints moved by the layer, and the same state hashes with 0 and all workers and after a scene save and reload at tick 225. The hero itself stays on `Animator`, so the gameplay hashes do not change. `zig build test-hero3d-animgraph` runs it. |
| `--animlod-check`, `--animlod-bench=<n>` | Headless check of the animation level of detail on a crowd of the hero (see the README's Animation level of detail). `zig build test-hero3d-animlod` runs it. The bench prints the animation time of a tick for `n` characters with each switch, for 0, 1, 2, 4, 8 and all workers (`--animlod-only=<name>` and `--animlod-workers=<n or all>` pick one). The switches are on in the game; `--anim-lod-off` turns them all off, `--no-anim-rate`, `--no-anim-share` and `--no-anim-skip-hidden` one each, and `--anim-lod-hold` and `--anim-budget=<n>` change how it runs. |
| `--nav-check` | Headless check of navigation (`zig build test-hero3d-nav`): the committed `assets/hero3d.navmesh` is what a fresh bake of the level makes, every route point of the wolf has a path from the hero's start, 2000 crossings of the level find a path (the time per query is printed), and a wolf following its path reaches a hero shut in a room by a wall where a straight chase stays outside, with the same ending for 0, 4 and all workers. |
| `--editor --editor-nav-check` | Editor check of navigation (`zig build test-hero3d-editor-nav`, window and GPU): Bake navigation in the editor, sent to `zig-out/nav_bake`, writes the bytes of `assets/hero3d.navmesh` and of its stamp and leaves the mesh up to date, the Scene view draws the mesh and the selected wolf's path in edit mode once the wolf has a target and while the game runs, and the Game view draws neither. The check writes no file that git tracks. `--editor-nav-shots=<dir>` keeps the pictures and the baked files there. |
| `--nav-bake[=<file>]` | Bakes the level to `assets/hero3d.navmesh` (or to `file`) and writes its stamp beside it. `zig build hero3d-nav-bake` runs it; run it again whenever the level's static geometry or the `NavMesh` settings in `hero3d.scene` change. |
| `--point-shadow-check` | Window check that point light shadows darken the ground. |
| `--morph-check`, `--morph=cpu\|gpu` | Window check of morph targets on `checks/morph.scene`: the Khronos AnimatedMorphCube, a grid with sparse targets and a skinned ribbon are shot at weights 0, 0.5 and 1, then in frame series with weights moved by hand and played by the glTF clip, and every shot must have the model's box and vertices where the glTF file read again puts them. It also shoots two entities with one model, a grid that only a weight brings into view, the lighting of the normals, the shadows, and the velocity target with temporal antialiasing. `--morph-mutation=ignore\|double\|order\|noprev\|nonormals` must fail it (`zig build test-hero3d-morph` runs it with the blend on the GPU and on the CPU). |
| `--skin256-check` | Window check of a skin with 256 joints on `checks/skin256.scene`: a ribbon on a chain of 256 joints is drawn at rest and bent by the clip `Curl`, and every ring of the ribbon is found where the CPU palette puts it, the joints above 63 included. `--skin256-mutation=clamp` gives every joint above 63 the matrix of joint 63 and must fail it (`zig build test-hero3d-skin256`). |
| `--influence8-check` | Window check of vertices weighted to 8 joints on `checks/influence8.scene`: a ribbon on 8 joints, every vertex weighted to all 8 (`tools/make_influence8.py`), is drawn at rest and spread by the clip `Spread`, and every ring of the ribbon is found where the CPU palette with all 8 weights puts it, in the colour, shadow and velocity passes. `--influence8-mutation=four` draws the mesh with its first 4 influences and must fail it (`zig build test-hero3d-influence8`). |
| `--shadow-check` | Window check that the sun's and a spot light's shadows darken the ground. |
| `--shadow-bias-check`, `--sun-atlas=<texels>` | Check of shadow bias in metres on `checks/shadow_bias.scene` (`zig build test-hero3d-shadow-bias`, offscreen by default): the lit gap at the foot of a 0.3 m cube 10 m below a spot light and of a 0.5 m cube under the sun at 45 degrees is under 3 cm, a grazing floor and the back of a double-sided quad have no acne, and each cascade's texel is its box over a tile of the atlas the graph has (`--sun-atlas` is that atlas, 2048 with `--graph=examples/hero3d/hero3d_shadow_small.zon`). |
| `--distance-check` | Window check of the draw and shadow distances on `checks/distance.scene`: a camera backs away through a fade, every 16 x 16 block of the frame series follows the mix of the picture with and without the mesh, a hard cut shows the pop a fade avoids, with and without temporal antialiasing (`zig build test-hero3d-distance`). |
| `--distance-field=<n>`, `--draw-distance=<m>`, `--draw-fade=<m>`, `--shadow-distance=<m>` | An n x n field of props with a draw distance, a fade and a shadow distance, for benchmarks. |
| `--occlusion-culling`, `--occlusion-width=<texels>`, `--occlusion-triangles=<n>` | Turn on occlusion culling and set its depth buffer width and triangle budget. |
| `--occlusion-wall=<n>` | A wall in front of an n x n field of props, for timing occlusion culling. |
| `--occlusion-check` | Window check of occlusion culling on `checks/occlusion.scene`: a camera path past a wall with a fast turn and cuts, shot with culling off, off again and on; every 16 x 16 block of every frame with culling on must match the run with it off, and the draw counts must drop behind the wall. Build step `test-hero3d-occlusion`. |
| `--material-check` | Window check of materials on `builtin:cube`: metal, matte, rough metal, an emissive colour and a cube without a material. |
| `--no-roughness-limiter` | The roughness limiter off (it is on by default). `--roughness-amount=<f>` (0.25) and `--roughness-limit=<f>` (0.18) tune it. |
| `--roughness-check` | Window check of the roughness limiter on `checks/roughness.scene`: a rippled shiny floor under a slow camera sparkles less with it on, a flat plate does not change, amount 0 changes nothing (`zig build test-hero3d-roughness`). |
| `--sky-check` | Window check of the colour model: sRGB colours, linear lighting, and a gradient sky with a sky curve and a ground curve lighting a white floor and a white wall, read from the HDR target through `hero3d_sky.zon`. |
| `--ssao-check` | Window check of the ambient occlusion on `checks/ssao.scene`: the occlusion view (`--debug=ao`) reads 255 where nothing occludes, a thin pole, a small box on a big one, creases and the foot of a box darken within a factor of the reference values from two camera pitches, flat surfaces stay at 1, and a slow camera move adds no flicker (`zig build test-hero3d-ssao`). |
| `--fx-check` | Window check that ambient occlusion darkens a crease and fog tints a far block. |
| `--aa-check` | Window check that MSAA and FXAA soften the edges of a block. |
| `--taa-check` | Window check of temporal antialiasing, ghosting, the velocity view and the render scale. |
| `--taa-motion-check` | Window check of the motion TAA reprojects with: a walking masked leaf (smear, block flicker), a swaying masked skinned leaf, a rising blended leaf, and the first frame of a model that took the index of a destroyed one. |
| `--fsr2-check` | Window check of FSR2: sharper than a bilinear resample at the same render scale, no ghost, a camera cut starts again. |
| `--editor --editor-taa-check` | Editor check that the Scene view softens an edge with the temporal pass on, and no ghost of a block that left and came back stays visible (not a test of the velocity). |
| `--editor --editor-aa-check` | Editor check that the Render Graph panel's preview follows the FXAA switch. Takes `--editor-aa-focus=Game` and `--editor-aa-shot=<dir>`. |
| `--bench=<out.json>` | Writes a profiler report. Takes `--frames=N` and `--warmup=N`. |
| `--report-startup` | Prints where launch time goes. |

## Tests

```sh
zig build test-hero3d          # self check, scene check, editor ids, autopilot determinism
zig build test-hero3d-golden   # autopilot hashes against the values pinned in build.zig
zig build hero3d-hash          # print the hashes, to compare machines
zig build test-hero3d-render   # window and GPU: point light shadows in screenshots
zig build test-hero3d-shadow   # window and GPU: sun and spot light shadows in screenshots
zig build test-hero3d-shadow-bias # offscreen by default: shadow bias in metres, contact gaps, acne and the cascade fit in screenshots
zig build test-hero3d-material # window and GPU: metal, matte and emissive materials on builtin cubes in screenshots
zig build test-hero3d-roughness # window and GPU: the roughness limiter cuts the sparkle of a rippled shiny floor and leaves a flat plate alone
zig build test-hero3d-sky      # window and GPU: a sky and lights of known sRGB colours light a white floor with their linear value, and a gradient sky lights a floor and a wall as its integral says
zig build test-hero3d-fx       # window and GPU: ambient occlusion and fog in screenshots
zig build test-hero3d-ssao     # window and GPU: ambient occlusion on thin occluders and creases, the debug view, a moving camera
zig build test-hero3d-aa       # window and GPU: MSAA and FXAA in screenshots, and the editor preview
zig build test-hero3d-taa      # window and GPU: temporal antialiasing, velocity and render scale in screenshots
zig build test-hero3d-fsr2     # window and GPU: FSR2 against a bilinear resample, ghosting and a camera cut in screenshots
zig build test-hero3d-smaa     # window and GPU: SMAA against FXAA on edges, thin rods and a texture in screenshots
zig build test-hero3d-quality  # window and GPU: gfx.setAntialiasing and gfx.setUpscaler through every mode, off equals native
```

`-Dart=<dir>` points these steps at another asset folder.

## Assets

`assets/` holds the two skinned models (`hero.glb`, `wolf.glb`), seven props in
`props/` and the font in `fonts/`. Textures are embedded in the models. The
folder is about 32 MB. Licenses are in `assets/LICENSES.md`.

The engine's glTF tests read the same models.
