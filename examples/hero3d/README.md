# hero3d

hero3d is a small 3D action game on engineX. It shows the 3D renderer, Jolt
characters, skinned animation and the 3D scene editor.

A skinned hero runs, jumps, dashes and swings a sword. A wolf patrols, chases
along the baked navigation mesh around walls and props, leaps and bites.
Crystals are physics sensors counted on the HUD. Props have
colliders made from their models. The orbit camera keeps out of walls. The
level is `hero3d.scene`, with prefabs in `prefabs/`, so it is data. The
collision layers that touch are in `project.zon`.

The grass is not in the scene file. The ground entity has a `Meadow`
component, and the system `tuftSystem` in `game.zig` scatters that many tufts
over it. The system is added with `edit = true`, so the editor runs it in edit
mode too: the tufts show in the Scene view under Generated in the Hierarchy,
and they move when `Meadow` or the ground's transform changes in the
Inspector. The game also adds temporal antialiasing to its render graph in
`create` with `ctx.gfx.addToGraph(.taa)`, which the editor's views draw with
as well.

## Run

From the repository root:

```sh
zig build hero3d                                    # play
zig build hero3d -- --editor                        # the scene editor on hero3d.scene
zig build hero3d -- --headless --autopilot --seed=1 # trace of a scripted run
zig build hero3d -- --view=fp --lockstep --shots=shots --shot-frames=60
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
| `--view=orbit\|fp` | Start in the orbit camera or in first person. |
| `--graph=<file>` | Another render graph file: the way to change the effects, antialiasing and shadows of the game. `--editor` has the Render Graph panel. |
| `--shots=<dir>`, `--shot-frames=1,30` | Screenshots of render frames, with `--lockstep`. |
| `--frames=<n>` | Quit after n ticks (n measured frames with `--bench`). |
| `--debug-draw` | Debug shapes: the wolf's route, its sight and lose ranges, a sphere on every crystal. With `--editor` they show in the Scene view only. |
| `--workers=<n>` | ECS worker count. |
| `--autopilot --seed=N [--ticks=N]` | A deterministic route that prints a trace. |
| `--tick-hash=<file>` | With `--autopilot`: writes a line of subsystem hashes per tick, to compare two machines. |
| `test.zig` | The navigation test of `zig build test-hero3d`: the committed `assets/3d/hero3d.navmesh` is what a fresh bake of the level makes, every route point of the wolf has a path from the hero's start, 2000 crossings of the level find a path (the time per query is printed), and a wolf following its path reaches a hero shut in a room by a wall where a straight chase stays outside, with the same ending for 0, 4 and all workers. |
| `--editor --editor-nav-check` | Editor check of navigation (`zig build test-hero3d-editor-nav`, window and GPU): Bake navigation in the editor, sent to `zig-out/nav_bake`, writes the bytes of `assets/3d/hero3d.navmesh` and of its stamp and leaves the mesh up to date, the Scene view draws the mesh and the selected wolf's path in edit mode once the wolf has a target and while the game runs, and the Game view draws neither. The check writes no file that git tracks. `--editor-nav-shots=<dir>` keeps the pictures and the baked files there. |
| `--editor --editor-preview-check` | Editor check of the camera preview (`zig build test-hero3d-editor-preview`, window and GPU): with Preview on and the orbit camera picked, the Scene view shows the picture the Game view shows and not the editor camera's, with the first person camera picked it shows another picture, and with Preview off it shows the editor camera's again. `--editor-preview-shots=<dir>` keeps the pictures there. |
| `--nav-bake[=<file>]` | Bakes the level to `assets/3d/hero3d.navmesh` (or to `file`) and writes its stamp beside it. `zig build hero3d-nav-bake` runs it; run it again whenever the level's static geometry or the `NavMesh3D` settings in `hero3d.scene` change. |
| `--shadow-bias-check`, `--sun-atlas=<texels>` | Check of shadow bias in metres on `checks/shadow_bias.scene` (`zig build test-hero3d-shadow-bias`, offscreen by default): the lit gap at the foot of a 0.3 m cube 10 m below a spot light and of a 0.5 m cube under the sun at 45 degrees is under 3 cm, a grazing floor and the back of a double-sided quad have no acne, and each cascade's texel is its box over a tile of the atlas the graph has (`--sun-atlas` is that atlas, 2048 with `--graph=examples/hero3d/hero3d_shadow_small.zon`). |
| `--bench=<out.json>` | Writes a profiler report. Takes `--frames=N` and `--warmup=N`. |
| `--report-startup` | Prints where launch time goes. |

The effect and scale benchmarks (glow, depth of field, reflections, SDFGI, particles, a field of props, a crowd, streaming) are
entries of `checks/3d/manifest.zig`: `zig build bench-checks3d -Dcheck=<name>`.

## Tests

```sh
zig build test-hero3d          # scene check, editor ids, navigation, self check, autopilot determinism
zig build test-hero3d-golden   # autopilot hashes against the values in pins.zig
zig build hero3d-hash          # print the hashes, to compare machines
zig build test-hero3d-render   # window and GPU: the drawn run gives the pinned hashes, and a real-time run loads
zig build test-hero3d-shadow-bias # offscreen by default: shadow bias in metres, contact gaps, acne and the cascade fit in screenshots
```

## Assets

The art is in `assets/3d/` at the repository root, the one asset folder of hero3d, of `checks3d` and of the engine's 3D tests: the two
skinned models (`hero.glb`, `wolf.glb`), the props in `props/`, the decals, the models of the checks, the font in `fonts/` and the
baked `hero3d.navmesh`. Textures are embedded in the models. The folder is about 32 MB. Licenses are in `assets/3d/LICENSES.md`.
The scene, prefabs, graph, materials and animation files of the game are in `examples/hero3d/`.
