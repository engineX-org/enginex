# engineX

engineX is a game engine in Zig 0.17.1 for 2D and 3D games. A game is a Zig
program that imports the `enginex` module. The engine uses sokol for the
window, graphics and audio, Box2D for 2D physics and Jolt for 3D physics. On
top of those it has an ECS, a render graph, a scene format and a scene editor
built on Dear ImGui.

The engine has no release yet. Its version in `build.zig.zon` is 0.0.0, so a
game depends on a local clone of the repository for now. The public API still
changes from one pull request to the next. Once releases start, each release's
notes list the steps that move a game to it.

## Where to start

- To make a game, [install](start/install.md) Zig, then write
  [your first 2D game](start/first-2d-game.md) or
  [your first 3D game](start/first-3d-game.md).
- To see what the engine can do, run [the examples](start/examples.md) from a
  clone.
- To learn one system, read its chapter of the manual, such as
  [the app loop](manual/app-loop.md) or [the ECS](manual/ecs.md).
- To work on the engine itself, read [Contributing](project/contributing.md).

The [API reference](../api/index.html) documents every public declaration of
the `enginex` module.

## What it has

- 2D rendering: a frame recorded into layers and drawn by a render graph that
  is a data file, with SDF text, lights, soft shadows, normal maps and post
  effects.
- 2D sprites, meshes, skeletal animation and GPU particles.
- 3D rendering: glTF models, skinning, PBR materials, and clustered forward
  lights with shadows for the sun, spot lights and point lights.
- A 3D post stack: temporal antialiasing, FSR2, SMAA, ambient occlusion,
  screen-space reflections and indirect light, SDFGI, volumetric fog, glow,
  depth of field, exposure and decals.
- Skinning with morph targets, joint attachments, IK, retargeting, clip
  libraries, and levels of detail for meshes and animation.
- An animation graph for skinned models: state machines, blend spaces, masked
  and additive layers, sync groups and events, with a live debugger in the
  editor.
- GPU particles and trails in 3D, and asset streaming.
- An archetype ECS with a worker pool and a command order that does not
  depend on thread timing.
- Box2D and Jolt behind ECS components, with character movers.
- Navigation meshes in 3D and 2D, and steering agents with avoidance.
- Scenes and prefabs as text files, with variants and nesting.
- Tweens and timelines that animate any component field by path.
- A scene editor for 2D and 3D scenes with undo, prefab editing and a render
  graph panel.
- A software audio mixer with buses, reverb and a compressor.
- Cameras with follow, look-ahead, confinement, shake and blends.
- Portable deterministic math, so a simulation gives the same bits on every
  machine.
- A profiler with a CPU and GPU overlay and JSON benchmark reports.
- Debug drawing, gamepads on macOS, Windows and Linux, and the `enginex init`
  command that writes a new game.

engineX runs on macOS with Metal, on Windows with Direct3D 11 and on Linux with
Vulkan or OpenGL. The [platform matrix](platforms/index.md) has the details.
