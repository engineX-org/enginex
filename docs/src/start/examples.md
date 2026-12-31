# Examples

The engine repository has example games in `examples/`. The package that
`enginex init` fetches holds only the engine, so a game that pins a release has
no copy of them. Read them in the
[engine repository](https://github.com/engineX-org/enginex) or in a clone of
it. A path such as `examples/courier/controls.zig` on any page of this guide is
a path in the engine repository.

Every example runs from a fresh clone, because its assets are in the
repository. Run these from the root of the clone:

```sh
zig build courier                   # 2D metroidvania
zig build hero3d                    # 3D action game
zig build boids -- --count=50000    # flocking simulation
zig build physics3d                 # headless 3D physics trace
zig build split-demo                # two render graph outputs in one window
zig build sprite2d                  # built-in sprites and lights
zig build steering2d                # steering agents with avoidance
zig build tiles2d                   # a room made of one tile map
zig build hud                       # a HUD of anchored panels, images and labels
zig build nav2d                     # 2D navigation
zig build anim3d                    # a rigged character driven by an animation graph
```

| Step | Folder | What it shows |
| --- | --- | --- |
| `courier` | `examples/courier/` | A 2D metroidvania. |
| `hero3d` | `examples/hero3d/` | A 3D action game: a skinned hero, a wolf that patrols and chases, crystals collected through physics sensors. |
| `anim3d` | `examples/anim3d/` | A rigged character walking, running and jumping through an animation graph, and a second character with 163 joints and 52 face targets. |
| `boids` | `examples/boids/` | A flocking simulation on the ECS. |
| `culling2d` | `examples/culling2d/` | A big 2D world drawn through one camera, a zoomed one and two cameras at once. |
| `lights2d` | `examples/lights2d/` | Soft 2D lights, shadows, normal maps and light masks. |
| `mesh2d` | `examples/mesh2d/` | 2D meshes and the sprite trim. |
| `nav2d` | `examples/nav2d/` | 2D navigation on a top-down map with a door. |
| `particles2d` | `examples/particles2d/` | 2D GPU particles. |
| `physics3d` | `examples/physics3d/` | A headless trace of Jolt bodies and characters. |
| `skel2d` | `examples/skel2d/` | A jointed 2D character played by an animation graph under a normal mapped light. |
| `split-demo` | `examples/split_demo/` | One world drawn through two render graph outputs. |
| `sprite2d` | `examples/sprite2d/` | The built-in sprites and lights. |
| `steering2d` | `examples/steering2d/` | Steering agents with avoidance. |
| `tiles2d` | `examples/tiles2d/` | A room drawn from one tile map, whose wall tiles block the hero. |
| `hud` | `examples/hud/` | A HUD made of UI elements in a scene, which stays on screen while the game is paused. |
| `checks3d` | `checks/3d/` | One program that runs each 3D check of the engine by name: `zig build checks3d -- --check=<name>`. [Engine tests](../project/engine-tests.md) lists a `test-checks3d-<name>` step for each check. |

Most examples also have a `<name>-check` step that runs their checks, benches
and probes, such as `zig build courier-check -- --headless --autopilot=full`.
`zig build -l` lists every step with one line on what it does.

## Arguments

Arguments after `--` go to the example. `--help` lists the arguments of an
example. The examples with a README in their folder also list them there:
anim3d, boids, courier, hero3d, lights2d, physics3d, skel2d and sprite2d. Debug
is the default build mode. Add `-Doptimize=ReleaseFast` for a release build.

Every example except physics3d takes the flags of the game runner, which
[The app loop](../manual/app-loop.md) lists, such as `--headless` and
`--frames=<n>`. physics3d is a headless trace with no runner, and it reads its
own arguments.

## Assets

An example finds its assets in the folder the build gave it, wherever you run
it from: `examples/<name>/assets`, or `assets/3d` for hero3d and checks3d.
`--assets=<dir>`
overrides this. culling2d, lights2d, mesh2d, particles2d, physics3d,
split-demo and steering2d draw without asset files and have no `assets/`
folder.

Scenes, prefabs and the render graph are read from disk in Debug builds, so you
can edit them and restart. Shipping builds use the copies compiled into the
executable.

## Install them

`zig build install-examples` builds every example and tool and installs them to
`zig-out/bin/`. It compiles Jolt, Recast and FSR2, so it is slow.
`zig build install` installs only the `enginex` tool.
