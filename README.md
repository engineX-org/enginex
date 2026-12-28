<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/src/brand/engineX-Master-v0.2.svg">
    <img src="docs/src/brand/engineX-Light-v0.2.svg" alt="engineX" width="320">
  </picture>
</h1>

engineX is a game engine in Zig 0.17.1 for 2D and 3D games. It uses sokol for
the window, graphics and audio, Box2D for 2D physics and Jolt for 3D physics. On
top of those it has an ECS, a render graph, a scene format and a scene editor
built on Dear ImGui.

A game is a Zig program that imports the `enginex` module. This repository
holds the engine in `src/` and example games in `examples/`. Every example runs
from a fresh clone: its assets are in the repository.

The repository is at github.com/engineX-org/enginex.

## Start a new game

See [Your first 2D
game](https://enginex-org.github.io/enginex/guide/start/first-2d-game.html),
[Your first 3D
game](https://enginex-org.github.io/enginex/guide/start/first-3d-game.html),
[Project
layout](https://enginex-org.github.io/enginex/guide/start/project-layout.html)
and [Add a game to a
build](https://enginex-org.github.io/enginex/guide/build/add-game.html) in the
guide.

## Use engineX in an existing game

See [Add engineX to an existing
project](https://enginex-org.github.io/enginex/guide/start/existing-project.html)
in the guide.

## Features

See [the guide's home
page](https://enginex-org.github.io/enginex/guide/index.html).

## Platforms and backends

See [Platform
matrix](https://enginex-org.github.io/enginex/guide/platforms/index.html) in the
guide.

## Requirements

See [Install](https://enginex-org.github.io/enginex/guide/start/install.html) in
the guide.

## Layout

See [Examples](https://enginex-org.github.io/enginex/guide/start/examples.html)
and
[Contributing](https://enginex-org.github.io/enginex/guide/project/contributing.html)
in the guide.

## Quick start

See [Examples](https://enginex-org.github.io/enginex/guide/start/examples.html)
in the guide.

### Build options

| Option | Meaning |
|---|---|
| `-Doptimize=<mode>` | `Debug` (default), `ReleaseSafe`, `ReleaseFast` or `ReleaseSmall`. |
| `-Dtarget=<triple>` | Cross-compile, for example `x86_64-windows-gnu`. |
| `-Dbackend=<name>` | Graphics backend: `metal` (macOS), `d3d11` (Windows), `vulkan` or `gl` (Linux). Default: the platform's own, which is Vulkan on Linux. A name the target does not have stops the build with an error. |
| `-Deditor=<bool>` | Compile the scene editor and Dear ImGui. Default: true for Debug builds. |
| `-Dprofiler=<bool>` | Compile the profiler, the F3 overlay and `--bench`. Default: true. |
| `-Ddebug-draw=<bool>` | Compile `enginex.debug` drawing. Default: true for Debug builds. |
| `-Dchunk-kib=<n>` | ECS chunk size in KiB, a power of two from 16. Default 256. |
| `-Dlinux-sysroot=<dir>` | Prefix with the Linux libraries, for cross-linking. |
| `-Doffscreen=<bool>` | Run the lockstep rendered checks with no window (see [Headless runs and CI](https://enginex-org.github.io/enginex/guide/platforms/headless-and-ci.html#offscreen-runs)). Default: true with Metal and Vulkan, false with OpenGL and Direct3D 11. |
| `-Dverbosity=<level>` | What every run prints: `error` (the default), `warn`, `info` or `debug` (see [Log levels](https://enginex-org.github.io/enginex/guide/platforms/headless-and-ci.html#log-levels)). |

## Render graph

See the guide: https://enginex-org.github.io/enginex/guide/manual/render-graph.html

## 2D lights and soft shadows

See [2D lights](https://enginex-org.github.io/enginex/guide/manual/2d/lights.html) in the guide.

## 2D sprites

See [Sprites](https://enginex-org.github.io/enginex/guide/manual/2d/sprites.html) in the guide.

## 2D meshes

See [2D meshes](https://enginex-org.github.io/enginex/guide/manual/2d/meshes.html) in the guide.

## 2D skeletal animation

See [2D skeletal animation](https://enginex-org.github.io/enginex/guide/manual/2d/skeletal.html) in the guide.

## 2D culling

See [2D culling](https://enginex-org.github.io/enginex/guide/manual/2d/culling.html) in the guide.

## ECS

See [ECS](https://enginex-org.github.io/enginex/guide/manual/ecs.html) in the
guide.

## Transform hierarchy

See
[Transforms](https://enginex-org.github.io/enginex/guide/manual/transforms.html)
in the guide.

## 2D GPU particles

See [2D particles](https://enginex-org.github.io/enginex/guide/manual/2d/particles.html) in the guide.

## 2D physics on the ECS

See [2D physics](https://enginex-org.github.io/enginex/guide/manual/physics-2d.html) in the guide.

## Cameras on the ECS

See [2D cameras](https://enginex-org.github.io/enginex/guide/manual/2d/cameras.html) in the guide.

## Tweens and timelines

See [Tweens and timelines](https://enginex-org.github.io/enginex/guide/manual/animation/tweens-and-timelines.html), [Sprite animation](https://enginex-org.github.io/enginex/guide/manual/animation/sprite-animation.html) and [Timeline format](https://enginex-org.github.io/enginex/guide/reference/timeline-format.html) in the guide.

## The game runner

See [The app
loop](https://enginex-org.github.io/enginex/guide/manual/app-loop.html) in the
guide.

## Scenes

See [Scenes](https://enginex-org.github.io/enginex/guide/manual/scenes.html), [Prefabs](https://enginex-org.github.io/enginex/guide/manual/prefabs.html),
[Data files](https://enginex-org.github.io/enginex/guide/manual/data-files.html) and
[Scene format](https://enginex-org.github.io/enginex/guide/reference/scene-format.html) in the guide.

## Editor

See [The editor](https://enginex-org.github.io/enginex/guide/manual/editor.html),
[The 3D editor](https://enginex-org.github.io/enginex/guide/manual/editor-3d.html) and
[Editor hooks](https://enginex-org.github.io/enginex/guide/manual/editor-hooks.html) in the guide.

## Debug drawing

See [Debug
drawing](https://enginex-org.github.io/enginex/guide/manual/debug-drawing.html)
in the guide.

## Audio

See [Audio](https://enginex-org.github.io/enginex/guide/manual/audio.html) in the guide.

## Input and gamepads

See [Input and gamepads](https://enginex-org.github.io/enginex/guide/manual/input.html)
in the guide.

## 3D

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/overview.html

### Draw distance

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/performance.html

### Skeletal animation

See [Skeletal animation](https://enginex-org.github.io/enginex/guide/manual/animation/skeletal.html)
in the guide.

### Clips from other files

See [Clip libraries](https://enginex-org.github.io/enginex/guide/manual/animation/clip-libraries.html)
in the guide.

### Retargeting

See [Retargeting](https://enginex-org.github.io/enginex/guide/manual/animation/retargeting.html)
in the guide.

### Joint attachments

See [Joint attachments](https://enginex-org.github.io/enginex/guide/manual/animation/attachments.html)
in the guide.

### Morph targets

See [Morph targets](https://enginex-org.github.io/enginex/guide/manual/animation/morph-targets.html)
in the guide.

### Animation graph

See [Animation graph](https://enginex-org.github.io/enginex/guide/manual/animation/graph.html)
in the guide.

### Animation level of detail

See [Animation level of detail](https://enginex-org.github.io/enginex/guide/manual/animation/lod.html)
in the guide.

### Inverse kinematics and constraints

See [Inverse kinematics and constraints](https://enginex-org.github.io/enginex/guide/manual/animation/ik.html)
in the guide.

### Mesh level of detail

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/performance.html

### Occlusion culling

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/performance.html

### Colours

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/environment.html

### Sky, ambient light and reflections

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/environment.html

### Ambient occlusion and fog

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/environment.html

### Volumetric fog

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/volumetric-fog.html

### Screen-space reflections

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/screen-space-reflections.html

### Screen-space indirect lighting

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/indirect-light.html

### Glow

See [Post effects](https://enginex-org.github.io/enginex/guide/manual/3d/post.html)
in the guide.

### Depth of field

See [Post effects](https://enginex-org.github.io/enginex/guide/manual/3d/post.html)
in the guide.

### Exposure and auto exposure

See [Post effects](https://enginex-org.github.io/enginex/guide/manual/3d/post.html)
in the guide.

### Tonemap curves

See [Post effects](https://enginex-org.github.io/enginex/guide/manual/3d/post.html)
in the guide.

### Decals

See [Decals](https://enginex-org.github.io/enginex/guide/manual/3d/decals.html)
in the guide.

### Asset streaming

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/performance.html

### SDFGI

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/indirect-light.html

### GPU particles

See [3D particles and trails](https://enginex-org.github.io/enginex/guide/manual/3d/particles-and-trails.html)
in the guide.

### Trails

See [3D particles and trails](https://enginex-org.github.io/enginex/guide/manual/3d/particles-and-trails.html)
in the guide.

## Deterministic math

See
[Determinism](https://enginex-org.github.io/enginex/guide/manual/determinism.html)
in the guide.

## Profiling

See
[Profiling](https://enginex-org.github.io/enginex/guide/manual/profiling.html)
and [Headless runs and
CI](https://enginex-org.github.io/enginex/guide/platforms/headless-and-ci.html)
in the guide.

## Testing

See [Testing your
game](https://enginex-org.github.io/enginex/guide/build/testing-your-game.html)
and
[Contributing](https://enginex-org.github.io/enginex/guide/project/contributing.html)
in the guide.

## Platforms

See the [platform
matrix](https://enginex-org.github.io/enginex/guide/platforms/index.html),
[Cross-compiling](https://enginex-org.github.io/enginex/guide/platforms/cross-compiling.html)
and [Headless runs and
CI](https://enginex-org.github.io/enginex/guide/platforms/headless-and-ci.html)
in the guide.

## 3D physics (Jolt)

See [3D
physics](https://enginex-org.github.io/enginex/guide/manual/physics-3d.html)
in the guide.

## Navigation

See [Navigation](https://enginex-org.github.io/enginex/guide/manual/navigation.html)
in the guide.

## 2D navigation

See [2D
navigation](https://enginex-org.github.io/enginex/guide/manual/navigation-2d.html)
in the guide.

## Steering

See [Steering](https://enginex-org.github.io/enginex/guide/manual/steering.html)
in the guide.

## License

engineX is licensed under the Apache License 2.0; see `LICENSE`. The
third-party licences are in
[Licenses](https://enginex-org.github.io/enginex/guide/project/licenses.html)
and `THIRD_PARTY_NOTICES`.
