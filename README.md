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
| `-Doffscreen=<bool>` | Run the lockstep rendered checks with no window (see "Offscreen rendering"). Default: true with Metal and Vulkan, false with OpenGL and Direct3D 11. |
| `-Dverbosity=<level>` | What every run prints: `error` (the default), `warn`, `info` or `debug` (see "Quiet checks"). |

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

| Platform | State |
|---|---|
| macOS | Full: Metal, GameController pads, GPU timer, screenshots |
| Windows | Builds and runs on D3D11 with XInput pads. No GPU timer or screenshots yet. `-Dbackend=vulkan` is a compile check only (no Vulkan loader or headers in the cross setup) |
| Linux | Runs on X11 or Xwayland with Vulkan, or with GL 4.3 for a GPU without Vulkan (`-Dbackend=gl`): GPU time from timestamp queries or GL timer queries, screenshots. Linking needs the X11, Xi, Xcursor, Vulkan, GL and PulseAudio dev packages. Gamepads through evdev (`/dev/input`). sokol_app multiplies the window by Xft.dpi / 96; an app with `high_dpi = false` is resized back at start. `vsync = false` sets Mesa's `vblank_mode=0`. A 30 Hz display (a capture dongle) caps vsynced runs at 33.3 ms |
| Consoles | Need sokol backends (under NDA) plus platform files |

OS-specific code lives in small backend files: `src/platform/` (threads,
user data
paths), `src/gamepad/` and `src/profiler/gpu_timer_*`. An OS
without a backend
fails to compile with an error that names the file to extend. User data goes to
`~/Library/Application Support/<app>`, `%APPDATA%\<app>` or
`$XDG_CONFIG_HOME/<app>`
(`~/.config/<app>`), with `<app>` taken from `app.Config.app_name`.

`zig build check-cross` compiles the engine, the examples and the engine unit
tests
for
`x86_64-windows-gnu` (linked), `x86_64-linux-gnu` and `aarch64-linux-gnu` (Zig
code only,
against the sokol bindings, no link). `zig build check-cross-c` compiles sokol's
C sources for
Linux. It needs the headers `GL/gl.h` (libgl-dev), `vulkan/vulkan.h`
(libvulkan-dev), `pulse/simple.h`
(libpulse-dev) and the X11
ones, so it fails on a host without a Linux sysroot.

### Cross-linking for Linux with Nix

Linking for Linux needs X11, Xi, Xcursor, Vulkan, GL and PulseAudio libraries.
On a Mac
or any host
without them, `flake.nix` builds a sysroot per CPU from the prebuilt Linux
packages on
cache.nixos.org (no Linux builder needed):

```sh
nix run .#check-linux          # links courier, ecs-bench, bench-compare and enginex-test
                               # into zig-out/linux-x86_64/bin and zig-out/linux-aarch64/bin
nix build .#linux-sysroot-x86_64   # or linux-sysroot-aarch64, to get the prefix yourself
```

By hand, with a sysroot at `$ROOT`:

```sh
PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="$ROOT/lib/pkgconfig:$ROOT/share/pkgconfig" \
  zig build -Dtarget=x86_64-linux-gnu -Dlinux-sysroot="$ROOT" linux-link
```

Set `PKG_CONFIG_LIBDIR` as shown. Zig runs the host pkg-config, and without the
restriction it
can pick host libraries of the wrong format. `check-cross` does not need Nix.

### Graphics backends

| Platform | Default | Other `-Dbackend` values |
|---|---|---|
| macOS | Metal (`metal`) | None |
| Windows | Direct3D 11 (`d3d11`) | `vulkan`, a compile check only |
| Linux | Vulkan (`vulkan`) | `gl`: OpenGL 4.3, for a GPU without Vulkan |

`-Dbackend=<name>` picks the backend. A name the target does not have, such as
`gl` on macOS or
Windows or `metal` on Linux, stops the build with an error that names the
target's own backend;
no value uses the default of the target. The engine needs compute shaders with
four storage
images per stage, which every backend above has (Direct3D 11 from feature level
11.0); a device
without them prints the reason and exits at start. On Linux with OpenGL, a
software renderer (llvmpipe, softpipe, swrast) prints one warning line naming
it,
and the rendered checks of `checks3d` fail with that reason. SDFGI needs Metal
or Vulkan (see "SDFGI"). All shaders are always compiled for every language,
SPIR-V (`spirv_vk`) included,
so one shader build serves every backend. Vulkan links `libvulkan` instead of
`libGL`;
`flake.nix` adds `vulkan-loader` and `vulkan-headers` to the dev shell and the
sysroots.
`nix run .#check-linux` cross-links the Vulkan variant, and `nix run
.#check-linux -- -Dbackend=gl`
the GL one.

What the Vulkan backend (sokol's, documented upstream as experimental) does
here:

- Everything renders: the 2D graph, hero3d with GPU light binning (compute), the
  editor and its view
  images, boids, shader hot reload (SPIR-V bytecode).
- GPU time: two timestamp command buffers (`profiler/gpu_timer_vk.c`) submitted
  around the frame's own
  submission, using the queue from `sg_environment`. Linux only.
- Screenshots: a copy of the swapchain image after the frame is submitted
  (`gpu_vk_read_swapchain_rgba8`), so they include anything the frame drew (the
  profiler overlay when on).
  Our sokol fork (talhaHavadar/sokol-zig, branch `enginex`) requests
  `TRANSFER_SRC` usage on swapchain
  images where the surface supports it, so the copy is valid Vulkan.
- No swap interval: `vsync = false` / `--no-vsync` selects the immediate present
  mode, and only FIFO or
  immediate exist (no mailbox). sokol documents frame pacing problems on Windows
  with NVIDIA and FIFO.
- sokol stages all transient buffer writes of a frame in one buffer. The engine
  sets it to 128 MiB
  (`gfx.vulkan_desc`; sokol's default 16 MB drops sprites past ~80k per frame,
  with an error log).
- Windows: the Zig code compiles, nothing links or runs yet. There is no GPU
  timer or readback there.

### Quiet checks

A passing check, test or script prints nothing. A failing one prints, on stderr,
the
measured value, the limit and where (shot, block, entity), and exits non-zero.
`zig build test-checks3d` is silent when it passes, so a real failure is easy to
find.

| Level | What prints |
| --- | --- |
| `error` | Failures and anything broken: a file or a render graph that cannot load, a shader error, a scene that fails to reload. The default, for the checks and for a game you start by hand. |
| `warn` | And engine warnings: a particle emitter that gets fewer particles than it asks for, a physics body that cannot sit under another, a navigation mesh that does not load. |
| `info` | And what the engine does: `editor: saved`, `ecs: N worker threads`, a skipped check. |
| `debug` | And every value a check measures (lod levels, block contrast, largest step), and the lines of a run that is expected to fail. |

`zig build -Dverbosity=debug test-checks3d` sets `ENGINEX_VERBOSITY` for every
run
step: games, test binaries and the `tools/*.sh` scripts. A program you start by
hand takes
`--verbosity=<level>`, which wins over the variable. An unknown level exits with
code 2 and lists the levels. In code, `enginex.log` has `err`, `warn`, `info`,
`debug` and
`result(ok, ...)`. A check prints its failures with `err` and its measurements
with `debug`.

A check run that must fail (a mutation run, `.fails = true` in
`checks/3d/manifest.zig`)
prints its failure lines as `XFAIL`, at `debug` only. Its build step runs at
`debug` and
requires `XFAIL` on stderr, so the expected failure is still asserted.
In code, `log.expectErr(.{ .contains = text })` makes `err` print the lines
that contain `text` as `XFAIL`, at `debug` only, and every other line as
usual. `log.endExpectedErr()` ends it and says whether such a line came, so
a check that causes an error on purpose asserts that it happened.

### Offscreen rendering

`--offscreen` (`app.Config.offscreen`) renders with no window and no display
server. sokol_app makes
the window, and with it the GPU device, so an offscreen run makes the device
itself and passes it to sokol_gfx through `sg_environment`. sokol_gfx is
unchanged. The sokol fork changes sokol_imgui, which asked sokol_app for the
display size, the DPI scale and the mouse cursor: it now asks only while
sokol_app runs.

| Backend | Device | The final image |
|---|---|---|
| Metal | `MTLCreateSystemDefaultDevice` | The fixed-size image of `shot_size` (`ctx.gfx.setFixedSize`); the window pass is skipped. |
| Vulkan (Linux) | `platform/offscreen_vk.c`: an instance with no surface extension, a device with the features sokol_gfx needs, no swapchain | A colour and a depth image of `shot_size`, passed to sokol_gfx as the swapchain of its passes. The readback copies the colour image. |
| OpenGL, Direct3D 11 | none | The run opens a window, with a message. GL needs a context, which needs a window or an EGL setup the engine does not have. |

An offscreen run is lockstep (one tick per frame, no wall clock), takes no
keyboard, mouse or gamepad input and plays no sound. Frames are
`shot_size` pixels, `width` x `height` when it is not set. Screenshots
(`ctx.gfx.requestScreenshot`) read that image back, so a check reads the frame
where it does in a window and gets the same pixels. Every rendered check
step that runs lockstep (`test-sprite2d`, `test-lights2d`, `test-mesh2d*`,
`test-culling2d`, `test-particles2d`, `test-anim3d-face` and the `test-hero3d-*`
steps) runs offscreen by default on Metal and Vulkan, and `-Doffscreen=false`
runs them in a window. They run on a locked screen and over ssh with `DISPLAY`
unset.

The editor runs offscreen too when a script or the editor check drives it
(`Options.script`, `Options.script3`, `ENGINEX_EDITOR_CHECK`). The image stands
in for the window: Dear ImGui, the Scene view and the Game view are drawn into
it. It has two pixels per point when the game asks for `high_dpi` and one when
it does not, so 1600x900 points are 3200x1800 pixels or 1600x900, as in a
window on a display with two pixels per point. The script acts through
`editor.Session`,
as in a window. An editor session with no script prints why and opens a
window, since nothing would end it. The steps that open the editor
(`test-courier-editor`, `test-skel2d-editor`, `test-nav2d-editor`,
`test-hero3d-editor-nav`, `test-anim3d-editor`, `test-checks3d-editor` and the
editor check of each game in `test-init`) run offscreen by default on Metal and
Vulkan.

The real-time run of `test-hero3d-live` keeps its window. CI does not run
the rendered checks: the macOS
runner is a virtual machine, GitHub documents no GPU for it, and users report
that it has no Metal device.

`zig build check-cross` compiles Linux twice, with Vulkan and with GL, on any
host, and ignores
`-Dbackend`. `check-cross-c` compiles sokol's C for Linux with `SOKOL_VULKAN`
and with GL, and for
Windows too with `-Dbackend=vulkan`. It needs the Vulkan headers.

## 3D physics (Jolt)

`enginex.physics3d` runs Jolt Physics v5.7.0 (jrouwe/JoltPhysics, commit
cf16769) through the joltc C API (amerkoleci/joltc, commit add2fad). Both are
MIT, pinned in `build.zig.zon` and built unmodified by `enginex-build/jolt.zig`
with
Zig's libc++.

The API mirrors 2D physics: `Body3D` (static, kinematic, dynamic,
character), `Collider3D` (box, sphere, capsule, cylinder, convex hull, mesh
from `physics3d.addMesh`), layers through `physics3d.Layers(Layer)`, sensors
and collision events with the same script hooks, and the queries `raycast`,
`shapeCast`, `overlap`, `cameraProbe` and `teleport`. `unbuiltShapes` counts the
bodies whose
shape Jolt could not build (each logs a warning); a healthy world has none. The
character kind uses
Jolt's CharacterVirtual: slopes up to `max_slope_deg`, stairs up to
`step_height`, and ground state in `CharacterState3D`.

Bodies use the engine's own `Transform3D`, `GlobalTransform3D` and
`PrevTransform3D`, and `install` registers
the 3D propagation. Static and kinematic bodies follow their parent (Jolt gets
the world transform; a kinematic
body's velocity is in the parent's frame). Dynamic and character bodies are
simulated in world space and may hang
under a parent that is not simulated, with the local transform derived from the
world result; one under another
simulated body becomes a root where it stands, with a log line.
`physics3d.installCameraCollision(&world)` makes orbit cameras keep out of walls
(a sphere cast against the
`.camera_layers`, pulled in at once, eased back out at `recover_speed`).

Jolt's jobs run on the ECS worker pool; no extra threads start. The same
inputs give the same results on any worker count and on macOS and Linux, as long
as the game code that feeds
it uses `enginex.math.det` (see "Deterministic math").

    zig build test-physics3d
    zig build physics3d
    zig build -Doptimize=ReleaseFast physics3d-bench

## Navigation

`enginex.nav3d` gives 3D games paths over a baked navigation mesh. It is built
on
Recast and Detour (zlib; recastnavigation commit 9f4ce64, pinned in
`build.zig.zon`
and built unmodified by `enginex-build/recast.zig`). 3D and `both` projects
fetch and build
it; a 2D project never does, and `enginex.nav3d` is a compile error there.

What a game does:

1. Put a `NavMesh3D` component on an entity of the scene. It holds the agent the
mesh
   is made for (`agent_radius`, `agent_height`, `max_slope_deg`, `max_climb`,
   `cell_size`, `cell_height`) and `asset`, the name of the baked file in the
   asset
   folder. The editor's file picker lists the `.navmesh` files there.
2. Bake the level once, offline: load the scene, run one `update` (so
`ModelCollider`s
   become colliders), call `nav3d.bakeWorld(&world, Layer, gpa, null)` and write
   the
   result with `nav3d.save(path, result.blob)`. The bake reads every static
   `Body3D`
   with a `Collider3D` that is not a trigger: box, sphere, capsule, cylinder,
   convex
   hull and mesh, so model colliders count. A hull adds its model's triangles,
   hollows included. To choose the shapes yourself, fill a `nav3d.Geometry`
   (`addBox`, `addCapsule`, `addMesh` and so on) and call `nav3d.bake`. Commit
   the
   file: it is what ships. hero3d bakes with `zig build hero3d-nav-bake`. A game
   that calls `nav3d.bakeFrom(&world, Layer)` after `nav3d.install` can bake
   with
   `nav3d.bakeLevel(&world, gpa)`, which needs no layer type, and can bake from
   the
   editor (below).
3. Call `nav3d.install(&world)`. Its system runs before the steering and game
systems. The first agent
   update loads the file the `NavMesh3D` component names (`nav3d.load` and
   `nav3d.setBlob`
   load one by hand).
4. Give an entity a `NavAgent3D` (speed, stopping distance) and call
   `agent.setTarget(point)` or `agent.setTargetEntity(entity)`. Every tick, in
   `.update`, the nav system finds a new path when there is none, when the
   target
   moved more than `repath_distance` from where the last path ends, and every
   `repath_ticks` ticks. It writes `desired_velocity` (horizontal, `speed` long,
   zero once arrived) and `next_corner`. `state` is `idle`, `moving`, `arrived`
   or
   `blocked` (no mesh, a point off the mesh, or the agent stands at the nearest
   point
   it can reach to a target no path leads to). The game turns the velocity into
   `Body3D.velocity`, or hands it to steering. `agent.stop()` clears the target.

Direct queries, safe from jobs of the world's pool: `nav3d.findPath(&world,
from, to, &path)`
gives the corners (pulled straight, at most 32) and a status of `found`,
`partial`
(the path ends at the reachable point nearest to `to`) or `none` (a point has no
mesh
within 1 m across and 2 m up). `nav3d.nearestPoint` and `nav3d.raycast` (a walk
along the
mesh until it meets a wall or a drop) are the others. The paths of all agents
are found
in parallel on the world's workers, one Detour query object per thread, and each
result depends only on its own inputs, so any worker count gives the same paths.

The bake is deterministic: the same level and settings give the same bytes (the
geometry uses `math.det`, and Recast is built with `-ffp-contract=off`). The
file
has a header with a size and a checksum, so a truncated or damaged file is
`error.BadBlob`, not a crash.

### Baking and looking at the mesh in the editor

The editor needs one call from the game: `nav3d.bakeFrom(&world, Layer)` after
`nav3d.install`. It tells the module which collider type a bake of that world
reads,
so the editor never names the game's layer enum.

- Bake navigation is a button under the `NavMesh3D` component in the Inspector
  and
  an item of the Edit menu. It runs one zero-length update of the edited world,
  so
  colliders the game derives from models exist. It then collects the static
  colliders, bakes them with the component's settings and writes the file
  `asset`
  names into the asset folder. Then it builds the scene again from its text and
  loads the new mesh. The console shows the polygons, the bytes and the time, or
  why the bake failed. The scene and the undo history do not change. Undo does
  not take a bake back, because the file is derived from the scene. A bake needs
  edit mode.
- Under the component the Inspector shows the polygon count and the size of the
  loaded mesh, and "stale" in red when the static colliders or the bake settings
  changed since the bake.
- The Nav mesh checkbox of the toolbar, also in the View menu, draws the outline
  of every polygon in the Scene view. Selecting an entity with a `NavAgent3D`
  draws
  its path with the next corner marked. In edit mode that is the path from the
  entity to `target_entity`, or to `target` when the scene sets one. An agent
  the
  game aims at run time has neither: the view draws no path for it and the
  Inspector says so under the `NavAgent3D`. While the game runs the view draws
  the
  path the agent follows. Both are `enginex.debug` shapes of the
  Scene view, so the Game view never shows them and a build without debug
  drawing
  has no overlay.

The stale check compares two numbers. `nav3d.sourceHash(&world)` is a hash of
what a
bake would read now: the place, turn and shape of each static collider and the
bake settings. It does not depend on the order of the entities. A
`ModelCollider`
counts by its model name, mode, place and scale, so the number is the same
before
and after the collider system built it, and new content in a model file of the
same name does not change it. The other number is the stamp, a one-line text
file
beside the mesh (`level.navmesh.stamp`) that `nav3d.saveStamp` writes with the
hash
at bake time. `nav3d.load` reads it. The stamp is a file of its own so that the
mesh stays the same bytes whoever baked it; commit both. A mesh without a stamp
loads and works, and the Inspector says that it cannot tell whether it is stale.

The Inspector's note reads `nav3d.levelHash(&world)`, which keeps the hash until
`nav3d.levelChanged(&world)`. The editor calls that after an edit, an undo, a
redo
or a rebuild of the scene, so the level is hashed once per change and not once
per frame. While the game runs the note keeps the hash of the level as Play
started it.

A game can draw the same shapes itself: `nav3d.drawMesh(&world,
e.debug.of(&world), .{})`
and `nav3d.drawAgentPath(&world, draw, entity, false)`.
`nav3d.loadedMesh(&world)` gives
the mesh, and `mesh.polygon(i)` the corners of polygon `i` below
`mesh.polygonCount()`, at most six, in order around it.

Limits: one mesh per world, for one kind of agent, baked offline as one tile (no
rebuild at run time, no tile cache); no off-mesh links, no area costs, no
dynamic
obstacles; agents do not avoid each other (see Steering); a level more than
4096 cells across at the chosen cell size does not bake; a path has at most 32
corners, so a very winding route is walked in pieces. The position of an agent
is its
`Transform3D` (a character's feet), so give agents no parent.

    zig build test-nav
    zig build test-hero3d
    zig build test-hero3d-editor-nav
    zig build hero3d-nav-bake

## 2D navigation

`enginex.nav2d` gives top down 2D games paths around the static colliders of a
level.
It has no C++ and no 3D import, so it works in every profile. It has the API of
the
3D `nav3d` module: a target in, a desired velocity out.

```zig
const nav2d = e.nav2d;
nav2d.install(&world, .{});
nav2d.bakeFrom(&world, Layer);      // the module reads the static Body2D colliders of this layer enum
_ = world.spawn(.{ nav2d.NavMesh2D{ .agent_radius = 9 } });

var agent: nav2d.NavAgent2D = .{ .speed = 110, .stopping_distance = 12 };
agent.setTargetEntity(hero);        // or agent.setTarget(.{ .x = 400, .y = 200 })
_ = world.spawn(.{ Transform2D{ .pos = start }, agent, steering.SteerAgent{ .radius = 9 } });
```

- The mesh is a polygon mesh. Every static, non trigger `Body2D` collider (box,
  circle,
  capsule, with its offset and rotation) is grown by `agent_radius`. The grown
  outlines
  go into a constrained Delaunay triangulation, and the triangles outside the
  level or
  inside an outline are dropped. A path is the shortest any-angle path over the
  triangles,
  found by Polyanya (an exact search on the mesh), so it bends where the agent's
  disc touches a corner and passes any gap
  wider than the agent (a gap narrower than the agent plus 0.02 px counts as
  closed). Circles are polygons that lie outside the true circle by at
  most `arc_error` (0.25 px by default), so a path never comes closer than the
  radius.
- The level is the bounds of the shapes, so walls that close the level are
  colliders too.
- `NavMesh2D.asset` names a baked file. With a file the mesh is loaded as it is
  and never
  baked at run time. Without one, and after `bakeFrom`, the module bakes the
  colliders when
  the first agent needs the mesh and again whenever a static collider is added,
  removed or
  moved or a setting changes (a door that closes, a crate that moves). A bake
  takes about a
  millisecond for 43 shapes and about 5 ms for 200 shapes on a 4096 px map, so
  the
  run time bake is the default. To ship a file, call `nav2d.bakeWorld(&world,
  Layer, gpa, null)`,
  write `mesh.save(gpa)` with `nav2d.save(path, blob)`, and set `asset`. The
  file has a
  header with a size and a checksum, so a damaged file is `error.BadBlob` and
  not a crash.
  `nav2d.rebake(&world)` bakes again at once. On a world that uses a baked file
  it also
  ends the use of the file: from then on the mesh follows the colliders.
- `NavAgent2D` has the fields and calls of `nav3d.NavAgent3D`, in pixels:
  `speed`,
  `stopping_distance`, `corner_reach`, `repath_distance`, `repath_ticks`,
  `setTarget`,
  `setTargetEntity`, `stop` and `path`. The system runs in `.update`, finds
  paths in
  parallel with one query object per worker thread, and writes
  `desired_velocity`,
  `next_corner` and `state` (`idle`, `moving`, `arrived` or `blocked`). An agent
  with a
  `steering.SteerAgent` hands the velocity to avoidance by itself. Without one,
  copy
  `desired_velocity` to `Body2D.velocity`. The position is the `Transform2D` of
  the entity,
  so give agents no parent.
- Direct queries, safe from jobs of the world's pool: `nav2d.findPath(&world,
  from, to, &path)`
  (corners, at most 128, and a status of `found`, `partial` or `none`),
  `nav2d.nearestPoint`
  and `nav2d.raycast` (the point where a straight walk meets a wall, or null).
- `nav2d.install(&world, .{ .debug_draw = true })` draws the triangles and the
  path of every
  agent each tick. `nav2d.drawMesh(&world, draw, style)` and
  `nav2d.drawAgentPath(&world, draw, entity, false)` draw them by hand.

### Baking and looking at the 2D mesh in the editor

The 2D editor has the commands of the 3D one, and needs the same call from the
game:
`nav2d.bakeFrom(&world, Layer)` after `nav2d.install`.

- Bake navigation is a button under the `NavMesh2D` component in the Inspector
  and an
  item of the Edit menu. It bakes the static colliders of the edited scene with
  the
  component's settings and writes the file `asset` names into the asset folder,
  with a
  stamp file next to it (`level.navmesh2d.stamp`). The edited world then uses
  the baked
  mesh. The console shows the triangles, the bytes and the time, or why the bake
  failed.
  The scene and the undo history do not change, and a bake needs edit mode.
- Under the component the Inspector shows the triangle count. It shows "stale"
  in red
  when a static collider or a bake setting changed since the bake. The stamp
  holds
  `nav2d.sourceHash(&world)` as it was at the bake: a hash of the place, turn
  and shape
  of each static collider and of `agent_radius` and `arc_error`. Commit the
  stamp with
  the mesh.
- A `NavMesh2D` with a baked file is never baked again at run time, so a stale
  file stays
  in use until the next bake. A `NavMesh2D` without `asset` follows the
  colliders at run
  time, in the editor too, and the Inspector says so.
- The Nav mesh checkbox of the toolbar, also in the View menu, draws the
  triangles in the
  Scene view. Selecting an entity with a `NavAgent2D` draws its path with the
  next corner
  marked. In edit mode that is the path from the entity to `target_entity`, or
  to `target`
  when the scene sets one (`nav2d.previewPath`). While the game runs the view
  draws the
  path the agent follows. Both are `enginex.debug` shapes of the Scene view, so
  the Game
  view never shows them and a build without the editor has no overlay.

The nav2d example keeps its level in `examples/nav2d/scenes/nav2d.scene`, and
`zig build nav2d -- --editor` opens it. Its `NavMesh2D` names
`examples/nav2d/assets/nav2d.navmesh2d`, which is committed with its stamp, so
the game
starts on the baked file. The door is not part of the scene. When it closes or
opens the
game calls `nav2d.rebake`. `zig build nav2d-nav-bake` writes the two files again
after the
scene changed, and `zig build test-nav2d` fails while they are not a fresh bake
of the scene.

Searches use arithmetic and square roots only, and each path depends on its own
inputs,
so every worker count gives the same paths. The bake puts every outline point on
a grid of
1/256 px and cuts the outlines at their crossings by snap rounding
(`nav2d.arrange`), so the
triangulation gets segments that meet only at their ends and its tests are
exact. A random
layout test (`nav2d.fuzz`) checks the bake against the exact distance to the
shapes.

Limits: top down games only. A side scroller such as Courier needs a platform
graph with
jump and drop links, which is a separate feature. One mesh per world for one
agent radius,
rebaked in full (no tiles). No areas or costs, no off mesh links, and no agent
avoidance of
walls: steering avoids other agents only, so a crowd can push an agent into the
grown area
of a wall. The bounds are the bounds of the colliders. A path has at most 128
corners.

    zig build nav2d -- --overlay
    zig build test-nav2d
    zig build test-nav2d-editor
    zig build -Doptimize=ReleaseFast nav2d-bench
    zig build nav2d-check -- --fuzz=100000

## Steering

`enginex.steering` moves agents toward goals and keeps them from running into
each other. It works in 2D and
3D projects and in `both`. In a 2D project it compiles without 3D physics or
navigation.

```zig
const steering = e.steering;
nav3d.install(&world);                 // 3D only
steering.install(&world, .{ .seed = 1, .debug_draw = false });

const hero = world.spawn(.{ Transform2D{ .pos = .{ .x = 0, .y = 0 } }, Body2D{ .kind = .kinematic },
    steering.SteerAgent{ .radius = 12, .max_speed = 90 },
    steering.SteerGoal{ .kind = .arrive, .point = .{ .x = 400, .y = 200 }, .slowing_radius = 80, .stopping_distance = 6 } });
```

Every tick, in `.update`, the system does four things for all agents:

1. It takes the preferred velocity. The first match wins: the `desired_velocity`
of an active `NavAgent3D` (3D) or `NavAgent2D`, a
   `SteerGoal` that is not `.idle`, else `SteerAgent.desired`, which game code
   may
   set every tick. The result is
   limited to `max_speed`.
2. It copies position, velocity, radius, priority and layers of every agent into
a neighbour grid.
3. Each agent solves avoidance against its nearest neighbours.
4. It writes the result. With a `Body2D` or `Body3D` the safe velocity goes to
`Body.velocity` (3D writes x and z
   and keeps the body's y). Without a body the system moves `Transform2D.pos`,
   or x and z of
   `Transform3D.pos`. `max_acceleration` limits the change per second.

Physics reads the velocity in `.post_update`, so the agent moves in the same
tick.

| Goal | Behaviour |
|---|---|
| `idle` | No preferred velocity. The agent still gives way. |
| `seek` | Full speed at the target. It overshoots a point. |
| `arrive` | Slows inside `slowing_radius`, stops inside `stopping_distance`, and leaves again when the target moves away. `SteerGoal.arrived()` tells. |
| `flee` | Full speed away. With `flee_distance` above 0 it stops running once the target is farther. |
| `wander` | Turns by up to `wander_turn_deg` degrees per second. The turn each tick is a hash of the steering seed, the entity index and the tick, so every run and every worker count wanders the same way. |

The target is `target` while that entity is alive and has a `Transform2D` or
`Transform3D`, else `point`. The
point is on the ground plane: x and y in 2D, x and z in 3D.

### Avoidance

Agents are discs. 3D agents live on the ground plane (x and z);
`SteerAgent.height`
stops agents on other floors from
seeing each other. Avoidance is optimal reciprocal collision avoidance (RVO2):
each neighbour gives one half
plane of forbidden velocities for `time_horizon` seconds, and a small linear
program picks the allowed
velocity nearest to the preferred one. `max_neighbors` (at most 32) nearest
neighbours within `neighbor_distance`
count. `priority` splits the effort: an agent takes `other / (own + other)` of
every avoidance, so an agent with
a high priority barely moves aside. `layers` and `mask` choose who avoids whom,
and `avoid = false` makes an agent
that never gives way (the others then take all the effort).

Head-on agents on one exact line have no side to pass on, and plain ORCA only
slows them. The system gives each
agent a sideways push of its share of half its speed, along the orthogonal of
its heading, when a neighbour sits
nearly dead ahead and closing. Two agents then pass on opposite sides. The push
is a function of the geometry, not
a random number.

Agents avoid each other, not walls. Steering knows no level geometry. The
velocity it
writes can push an agent into a wall, for example when a crowd squeezes through
a door. Keep
agents off walls with navigation paths (a `NavAgent3D` path stays on the mesh,
which is
baked away from walls by the agent radius) or with physics bodies and colliders
(the body
stops at the wall, and the agent then avoids the others from where it stands).
An agent
without a body is moved by the transform alone and nothing stops it at a wall.

`neighbor_distance` is how far an agent looks for neighbours, and the neighbour
grid has
cells of the largest value among the agents. The cost of a tick grows with the
number of
agents in the 3x3 cells around each agent, so a large range in a dense crowd is
slow:
10000 agents spaced four radii apart take 4.5 ms with a range of 100 units at
radius 9
(about 11 radii) and 11.5 ms with 200 (22 radii). The default, 0, uses
`2 * radius + 2 * max_speed * time_horizon` but at most 12 radii, which keeps
the cells
near the size of the agents. Set `neighbor_distance` yourself when agents are
fast and must
see far ahead, or when the crowd is sparse and large. Rule of thumb for a dense
crowd: about
2.5 times the typical spacing between agents, enough to find `max_neighbors`
neighbours.

### Neighbour grid

`steering.Grid(D, T)` is the counting-sort grid of the boids example, promoted
into the engine and generic over 2 or
3 dimensions. `fit(lo, hi, cell)` covers the box of the agents each tick, so the
world needs no fixed size and may
hold negative coordinates. When the box needs more cells than `configure` made
room for, the cell edge grows. A
point outside the box counts as in its nearest edge cell. The serial build is
the same on every run. The
atomic `countAtomic` and `placeAtomic` calls (boids `--grid=parallel`) order the
items inside a cell by thread timing,
and steering never uses them. Nothing allocates after `configure`.

### Determinism

An agent reads the snapshot, writes only its own row, takes neighbours in grid
order and breaks distance ties by
slot. The solve uses add, subtract, multiply, divide and square root, and
`math.det` does the trig. The state is
the same for 0 and N workers and for two runs, and the hash is pinned in the
tests across macOS and Linux.

### Debug drawing

With `debug_draw = true` (or `steering.Steering.debug_draw` at run
time) every agent draws its radius,
its neighbour range, an arrow of the preferred velocity and an arrow of the safe
velocity. In the editor the
Scene view draws the same for the selected entity. The arrows show while the
game runs.

    zig build test-steering
    zig build test-steering2d
    zig build steering2d -- --debug-draw
    zig build -Doptimize=ReleaseFast steering-bench

## License

engineX and the example code are licensed under the Apache License 2.0; see
`LICENSE`. Example assets carry their own licenses, listed in
`examples/<name>/assets/LICENSES.md`: the art is CC0 1.0, the fonts are under
the SIL Open Font License 1.1 and Courier's audio is CC0 1.0. The test models
in `src/testdata` are generated by `tools/make_rig.py` and fall under the
Apache License 2.0 with the code.

Third-party code the engine builds or vendors keeps its own licence: sokol and
Box2D (zlib, MIT), Dear ImGui and ImGuizmo (MIT), Jolt Physics and joltc (MIT),
cgltf (MIT), stb_image, stb_image_write and stb_truetype (public domain or MIT)
and dr_mp3 (public domain or MIT-0), vendored in `third_party/`, Recast and
Detour (zlib, the `recast` package, 3D builds only), meshoptimizer (MIT,
copyright (c) 2016-2026 Arseny Kapoulkine, fetched
into 3D builds as the `meshopt` package), AMD FidelityFX Super Resolution 2
(MIT) and SMAA (MIT), the last two fetched
into 3D builds as the `fsr2` and `smaa` packages (`smaa` only into builds of
games that use it). FSR2's notice:

    Copyright (c) 2022-2023 Advanced Micro Devices, Inc. All rights reserved.

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in
    all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
    THE SOFTWARE.

Jimenez et al.'s SMAA (MIT) is fetched, into builds of games that use it, as the
`smaa` package. Its notice:

    Copyright (C) 2013 Jorge Jimenez (jorge@iryoku.com)
    Copyright (C) 2013 Jose I. Echevarria (joseignacioechevarria@gmail.com)
    Copyright (C) 2013 Belen Masia (bmasia@unizar.es)
    Copyright (C) 2013 Fernando Navarro (fernandn@microsoft.com)
    Copyright (C) 2013 Diego Gutierrez (diegog@unizar.es)

    Permission is hereby granted, free of charge, to any person obtaining a copy
    this software and associated documentation files (the "Software"), to deal in
    the Software without restriction, including without limitation the rights to
    use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
    the Software, and to permit persons to whom the Software is furnished to do so,
    subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software. As clarification, there is no
    requirement that the copyright notice and permission be included in binary
    distributions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
    FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
    COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
    IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
    CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

Mikko Mononen's Recast and Detour (zlib) are fetched into 3D builds as the
`recast` package and built into
the engine for navigation. Their notice:

    Copyright (c) 2009 Mikko Mononen memon@inside.org

    This software is provided 'as-is', without any express or implied
    warranty.  In no event will the authors be held liable for any damages
    arising from the use of this software.

    Permission is granted to anyone to use this software for any purpose,
    including commercial applications, and to alter it and redistribute it
    freely, subject to the following restrictions:

    1. The origin of this software must not be misrepresented; you must not
       claim that you wrote the original software. If you use this software
       in a product, an acknowledgment in the product documentation would be
       appreciated but is not required.
    2. Altered source versions must be plainly marked as such, and must not be
       misrepresented as being the original software.
    3. This notice may not be removed or altered from any source distribution.

Zeux's meshoptimizer (MIT) is fetched into 3D builds as the `meshopt` package,
and its simplifier is built
into the engine. Its notice:

    Copyright (c) 2016-2026 Arseny Kapoulkine

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
