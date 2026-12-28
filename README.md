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

`render3d.Animator3D` plays the clips of a skinned model (`play`, `playLoop`,
`playOnce`, crossfades, root motion). The
sampler works on poses in structure-of-arrays form, four joints per group, and
runs one fast path: the kernels
use optimized float mode, so the compiler fuses multiply-adds where the CPU has
them and may reorder sums, and the
trigonometry is `std.math`. A pose, a palette, a root motion delta or a socket
matrix is deterministic on one machine
and one binary, and is not bit-identical across CPUs. The pose and palette are
presentation and stay out of the
hero3d state hash. A lockstep game that runs on different CPUs should not drive
gameplay from root motion or a
socket. Scalar and SIMD results agree within 1e-6 for poses and 1e-5 for
palettes on hero and wolf.

- At load each glTF clip is baked into a uniformly sampled clip
  (`src/anim/clip.zig`). The bake takes the lowest of
  24, 30, 48, 60, 90, 120 and 240 samples per second at which the clip stays
  within 1e-4 of the keys (a translation or
  scale component, or the distance between two unit quaternions) and every step
  key lies on a sample.
  `Clip.report` says what it kept; on hero and wolf that is under 1e-7 for
  translation and scale and under 1e-6 for
  rotations, at 30 and 24 samples per second. Rotations between two samples are
  a normalised lerp, except the pairs
  more than about 3.6 degrees apart, which are marked at bake time and
  interpolated spherically. Cubic spline
  channels keep their tangents.
- `src/anim/pose.zig` has the pose type (`Pose`, `PoseArena` for scratch poses
  on the stack), `Pose.blend`,
  `Skeleton.palette` and `Skeleton.jointWorld` (a socket's model-space matrix,
  the same arithmetic as the palette).
  The animation graph, IK and motion matching are meant to read and write these
  poses.
- `Animator3D` does not hold a palette. `render3d.anim.FramePalettes.of(&world)`
  holds the palette of the frame being built and the one the last drawn frame
  had, one buffer each, `joints * 48` bytes per entity.
  `palettes.current(animator)` is the palette of the last update and
  `palettes.previous(animator)` the one of the last drawn frame, which the
  velocity pass uses for temporal antialiasing however many ticks ran between
  two frames. Entities are laid out in query order, so the buffer does not
  depend on the number of workers.
- Models with more than one root joint, or non-joint nodes between joints, are
  supported (the transform between a
  joint and its parent joint is kept at rest). Channels that target a node that
  is not a joint are dropped.
- A skin has at most 256 joints (a vertex names its joints with one byte) and a
  skinned file at most 1024 nodes; a
  model over either limit fails to load with an error that names the file. The
  palettes of a frame reach the GPU as
  one list of 3x4 matrices, three vec4 to a joint, in a storage buffer that the
  skin cache's compute shader indexes
  (`src/shaders/skin.glsl`), so no backend is capped at a number of joints.
  Matrices stay
  3x4 float32, 48 bytes a joint. Half floats would halve that, and on hero and
  wolf they move a vertex by up to 0.5 mm,
  which the rendered goldens would see. `test-checks3d-skin256` draws a ribbon
  on a chain
  of 256 joints (`tools/make_chain.py` makes the model) and finds every ring
  where the palette puts it, then finds that a
  palette cut at 64 joints would put the rings of the joints above somewhere
  else.
- The skin cache skins a mesh once a frame, not once in every pass. After the
  palettes are uploaded and the morph blend has run, the compute shader
  `skin.glsl` writes every skinned mesh the frame draws into a per-view buffer:
  position, normal and tangent in the mesh's space, 40 bytes a vertex. The
  texture coordinates stay in the mesh's own vertex buffer, which the draws bind
  as a second stream. When the render graph has a `velocity` stage, a second
  buffer holds the position of the vertex in the frame before, 12 bytes, from
  last frame's palette and morph blend; without that stage nothing is allocated
  or written for it. The depth prepass, the shadow maps, the colour passes, the
  velocity pass and the SSR pass draw skinned meshes from these buffers as plain
  vertex buffers, with the shaders of static meshes and the entity's matrix. A
  skinned mesh draws with the `.static_mesh` layout, so a custom material has no
  skinned variant. A morphed and skinned mesh is blended first and skinned from
  the morph buffer. Entities with the same mesh and the same palette, this frame
  and the frame before, share one skinned output. That covers poses the
  animation level of detail shares and paused clones. The cache holds 40 bytes
  for each distinct skinned vertex a frame draws, in each view, and 52 with a
  velocity stage. Hero has 17,884 vertices, so 200 characters in 200 poses take
  143 MB, or 186 MB with velocity. `ctx.gfx.r3d.stats.skin_vertices` counts the
  vertices. There is no budget and no second path. One dispatch skins the draws
  of a mesh, up to 128 poses. `zig build bench-checks3d -Dcheck=skinbench` times
  200 animated characters with shadows.
- A vertex has up to 8 joint influences. The loader reads `JOINTS_0`/`WEIGHTS_0`
  and, when present, `JOINTS_1`/`WEIGHTS_1`,
  and rescales the weights of all of them to sum to 255. A file with more sets
  keeps the 8 largest weights of each vertex and
  prints one message for the file. A mesh with 4 influences keeps its 8-byte
  vertex stream. A mesh with 8
  has a second 8-byte stream (`Mesh.skin_vertices1`), which the skin cache's
  compute shader blends too; the choice is per
  mesh, so a scene of hero and wolf pays nothing. Every pass draws the cache's
  vertices, so a custom material on a
  skinned mesh sees all 8 influences.
  `test-checks3d-influence8` draws a ribbon on 8 joints
  (`tools/make_influence8.py`) and
  finds every ring where the CPU palette with all 8 weights puts it;
  `--run=four` of `test-checks3d-influence8` draws the first 4 and
  fails it.

### Clips from other files

A character does not have to carry its clips. `Animator3D.libraries` lists
`.glb` files whose clips play on the
entity's model when it has the same skeleton, and the animation graph of the
entity binds its clip nodes through the
same list (`src/render3d/clip_library.zig`).

```zig
world.add(hero, render3d.Animator3D{ .libraries = &.{"anim/ual.glb"}, .clip = "Walk_Loop" });
world.get(render3d.Animator3D, hero).?.play("Jump_Start", 0.1);
```

In a scene file: `.Animator3D = .{ .libraries = .{ "character_clips.glb" },
.clip = "Idle_Loop" }`.

- A library is a glTF file with animations. Its channels bind to the skeleton of
  the model by the name of the node,
  so the order of the joints or of the nodes in either file does not matter, and
  a library may keep a mesh, a skin and
  other joints of its own. A joint the skeleton has and the clip does not
  animate keeps its rest pose, as in a clip of
  the model's own file. A library whose joint names do not fit is retargeted
  when both rigs are humanoid (next section).
- A channel that animates a joint the skeleton lacks (a prop bone in the
  library, a renamed joint) is dropped and the rest
  of the clip plays. One warning per library and model names the dropped joints,
  the first 8 and the number of the others
  (`clip library: lib.glb: the channels of the joints 'Prop' are dropped,
  model.glb has no joint of that name`). A joint
  the clip does not animate keeps its rest pose. When the library has a skin,
  only the joints of that skin count; without
  one every animated node does.
- A library is refused for a model when the rig clearly differs: no clip of it
  animates the model's root joint by name and
  fewer than half of the joints it animates exist in the model. The message
  names both files and says why, and the
  model keeps its own clips.
- A clip is baked once per library file and skeleton (joint names, parents and
  rest pose) and shared by every model
  with that skeleton, whatever file the mesh is in. Two characters of one rig
  cost one set of baked clips.
- A name is looked up in the model's own clips first, then in the libraries in
  list order. A clip a name hides is not
  played, and the first time it is hidden a message says which source won.
- A `weights` channel of a library clip moves the morph targets of the mesh when
  the target count is the same and,
  where both files name the targets, so are the names in order. Else the channel
  is dropped with a message: weights are
  positional and would move the wrong shapes. A model without a skeleton takes
  no libraries.
- The Inspector lists the clips the entity can play, library clips included, in
  the picker of `clip`. `libraries` is a
  list of `.glb` file names.
- While `ctx.gfx.hot_reload` is on (Debug builds, not lockstep runs) the
  renderer
  checks the size and the modification time
  of the library files once a second, reads the ones that differ and bakes those
  whose bytes changed. The entities that
  play a clip of it keep their place by name.
- The clips of a model go when its asset unloads, and a baked library clip goes
  with the last model that uses it.
- A file with more than one skin still fails to load: the clips of a library
  bind to one skeleton at a time, and no
  asset in the repository needs two in one file.

`tools/trim_glb.py --mesh-only` and `--clips-only` split a file into a mesh and
a library;
`tools/make_clip_library.py` writes the small models of the tests.

### Retargeting

A clip made for one humanoid rig plays on another with different joint names,
proportions and rest pose. The engine
bakes the clip for the target skeleton once, when the library loads, so
playback, animation level of detail, IK and
joint attachments see an ordinary clip (`src/anim/humanoid.zig`,
`src/anim/retarget.zig`, `src/render3d/retarget.zig`).

```zig
world.add(human, render3d.Animator3D{ .libraries = &.{"character_clips.glb"}, .clip = "Walk_Loop" });
```

No new field: a library whose joint names fit fewer than half of the joints it
animates is retargeted, and the
`.bonemap` of the library can force it with `.retarget = .always`. A library
that cannot be retargeted is refused as
before, and the message says which roles are missing.

- Roles. A rig plays 56 roles: `root`, `hips`, `spine`, `chest`, `upper_chest`,
  `neck`, `head`, `jaw`, `eye_l`,
  `eye_r`, and per side `shoulder`, `upper_arm`, `lower_arm`, `hand`, fifteen
  finger bones (`thumb_metacarpal`,
  `thumb_proximal`, `thumb_distal`, `index_proximal`, `index_intermediate`,
  `index_distal`, and the same for `middle`,
  `ring` and `little`), `upper_leg`, `lower_leg`, `foot` and `toes`, written
  `upper_arm_l`. Left is the +x side of the
  model (glTF, facing +z). Retargeting needs the hips, a spine, both arms and
  both legs on both rigs.
- The bone map. A `.bonemap` file beside the model (`human.glb` has
  `human.bonemap`) maps roles to joint names. A
  library has its own beside it (`ual.glb` has `ual.bonemap`). Both are
  optional. Without one the map is a guess from
  the joint names. The guess knows Mixamo, Blender Rigify (`DEF-` bones),
  MakeHuman and MPFB, the mannequin naming of
  `character.glb` and a generic set, picks the scheme that explains the most
  joints, and `File.guess = false` turns it off. An entry
  with an empty joint, `.{ .role = .jaw, .joint = "" }`, leaves its role without
  a joint whatever the guess says.
  The file is ZON like scenes, materials and render graphs, so the editor writes
  it with the code that writes them and
  a diff reads line by line. It is a text file, not a field of the scene,
  because the map belongs to a rig and every
  entity and library that uses the rig shares it.

```zig
.{
    .guess = true,
    .retarget = .auto,
    .map = .{
        .{ .role = .hips, .joint = "root" },
        .{ .role = .upper_arm_l, .joint = "upperarm01.L" },
    },
    .keep_translation = .{ .jaw },
    .hips_scale = null,
}
```

- How a clip is carried over. For each role both rigs fill, the engine turns the
  bone of the target onto the bone of the
  source at rest (an A-pose onto a T-pose), then gives it the source joint's
  rotation away from its rest rotation in
  model space. The bones point where the source bones point, whatever the local
  axes of either rig are, and a
  clip that leaves a bone at rest leaves it in the aligned pose. The translation
  of `root` and `hips` is the source's
  displacement from its rest position times the ratio of the hips heights above
  the feet, or `hips_scale`. Roles in
  `keep_translation` carry their local displacement the same way. Every other
  translation and every scale track is
  dropped.
- Unmapped target joints keep their rest pose. Unmapped source joints are
  ignored. The Inspector of an `Animator3D` lists
  the library that was retargeted, the scheme of each rig, the roles one rig
  lacks, and each entry of a `.bonemap` that
  names no joint, names a joint twice, sits on the other side of the model, or
  breaks a limb chain.
- The bake runs again when the library, the model or either `.bonemap` changes
  while `ctx.gfx.hot_reload` is on. A clip
  is baked once per library, skeleton and `.bonemap`, and shared by every entity
  of that skeleton.
- An editor reads and writes the same data: `render3d.retarget.mappingOf(arena,
  model)` gives the joints, the map in
  use, the guess and the issues, `humanoid.Role.all` lists the roles, and
  `render3d.retarget.save(files, path, file)` writes the file below the asset
  folder `files` (`&ctx.assets.files`).
  The Bone Map panel of the engine editor edits the file ([Editor](#editor)).
  Its preview uses
  `ctx.assets.clips.preview`, which retargets one clip with maps given as
  values and touches no clip a game plays.
- Retargeting at runtime is not done. A baked clip costs nothing per tick,
  shares poses between entities and works with
  every consumer of a clip. Runtime retargeting would add a per-entity pass for
  no case this engine has.
- Limits. Both rigs must use +y up and +z forward. The rest alignment uses the
  direction between joints, so a rig whose
  bone roles are not at the places their names say (a hips joint with no bone
  below it) needs an explicit map.

The two rigs in `examples/anim3d` are the test pair: `character.glb` (65 joints,
T-pose) and the MakeHuman
character (163 joints, A-pose, `human.bonemap` is its explicit map).

### Joint attachments

`render3d.JointAttachment` makes an entity follow a joint of a skinned model: a
sword in a hand, a hat on a head, a light on
a lantern.

```zig
world.add(sword, render3d.JointAttachment{
    .target = hero,                                   // the entity with the skinned Mesh3D
    .joint = "ArmRLo",                                // the joint's glTF node name
    .offset = .{ .pos = .{ .y = 0.3 } },              // placement relative to the joint
});
const hand = render3d.attach.jointWorldLogic(&world, hero, "ArmRLo");   // gameplay: where the logic puts the joint
```

- The entity's world transform is the target's world transform, times the
  joint's matrix (position and rotation; the
  joint's scale is dropped), times `offset`. The entity needs a `Transform3D`;
  its own transform and `ChildOf` are
  ignored while the attachment resolves. Its children follow it through the
  hierarchy, so a particle emitter, a light or a
  collider under the sword moves with it.
- The scene file saves the joint's name (`.JointAttachment = .{ .target = 1,
  .joint = "ArmRLo" }`), never an index.
  The joint is resolved when the target's model is loaded and again when the
  model, its file or the name changes. A name
  the model lacks prints `render3d: JointAttachment: 'hero.glb' has no joint
  'Elbow'` once, leaves the entity at the target's
  origin (with the offset) and shows in the Inspector under the component;
  nothing crashes.
- It follows the pose the skin is drawn with: the palette of the frame, with IK
  applied. Rate LOD interpolation, a held pose under a
  budget, a shared pose and the catch-up of a mesh that was hidden are all in
  it, so the entity is never a frame
  behind the skin. A target that is skipped as hidden keeps its last joint and
  moves with its entity; a frame that shows
  the target again evaluates its pose first, and the attachment is where the
  skin is in that frame. An `Animator3D` with
  `lod_pin` is never hidden or slowed.
- Order. The tick's pose is written by `animateSystem` (`.update`). The
  attachment is placed after every `transform.propagate3D` (a hook at its end,
  so the physics pipeline's two propagations are covered), from the tick's
  palette and world transform: gameplay, cameras, trails and physics read it in
  the same tick. A frame (`Render3d.beginFrame`, and `Render3d.prepareView` for
  an editor view) places it again before anything is extracted, from the
  target's world transform at the frame's `alpha` and the palette the draw uses,
  and sets `PrevTransform3D` to the same value so it is not interpolated a
  second time. The frame's values are taken back at the start of the next tick
  (`.pre_update`), so a render never changes what the simulation reads.
- The Inspector lists the target's joints in a searchable combo (a name that is
  not in the list can be typed too) and the
  Scene view draws the joint, its axes and a line to the entity while the
  attachment is selected.
- Gameplay that needs a joint where the logic puts it (a hit box, a muzzle)
  reads `render3d.attach.jointWorldLogic(world, target,
  name)`, or `render3d.anim.jointWorldLogic(animator, model, index)` /
  `render3d.anim_graph.jointWorldLogic(graph, model, index)` for
  a model-space matrix. They evaluate the animator's or the graph's logic state,
  which `step` advances every tick, with no
  level of detail, budget, sharing or hiding in between, and read nothing a
  worker count can change, so 0 and N workers give
  the same bytes. Like every pose they are deterministic on one machine and one
  binary and are not bit-identical across
  CPUs (see Skeletal animation), so a lockstep game across machines should not
  drive state from them. To read one joint of
  one clip, `Clip.sampleJoint(joint, time)` gives its local transform.
- Cost: with no `JointAttachment` in the world a tick and a frame pay one
  component count. With attachments each pass walks
  the entities with `ChildOf` once per level of children that follows an
  attached entity.
- `zig build test-checks3d-anim` puts a prop on the hero's forearm and compares
  it with
  the vertex the skin puts at the joint: 1e-4 m with every switch of `anim_lod`
  off and against `jointWorldLogic`, 1 mm with
  rate 2 to 8 interpolation, a budget, a pinned animator, an alpha of 0.5, and
  after a hidden period, for 0, 2 and all
  workers with equal hashes. The editor test pins the Inspector list, the saved
  name and the Scene view's joint.

### Morph targets

A glTF mesh with morph targets (blend shapes) draws with the weights of its
entity's `MorphWeights` component, or with the
file's default weights when the entity has none:

```zig
world.add(face, render3d.MorphWeights{});                                       // every target off
world.get(render3d.MorphWeights, face).?.weights[2] = 0.5;                       // target 2 half on
try anim.tween(.{ .cmd = &cmd, .target = face, .path = "MorphWeights.weights.2", .to = .of(1.0), .seconds = 0.3 });        // or a tween or a timeline track
```

- The loader reads the POSITION and NORMAL deltas of every target, sparse
  accessors included, and the mesh's default
  weights. TANGENT deltas are not read. The deltas are kept per vertex
  (`model.Morph`): the targets that move a vertex, in
  order, each with its two deltas. A sparse target costs what it moves, and the
  number of targets does not limit the blend.
  A file whose target accessor cannot be read (a sparse index past its count),
  or whose meshes have different numbers of
  targets (an entity has one set of weights), fails to load with a message.
- A vertex is blended as `position + sum(weight * delta)` and `normalize(normal
  + sum(weight * normal delta))`. The tangent
  and the texture coordinates stay the mesh's. A skinned mesh is morphed first
  and skinned after, so a target moves with
  the joints. The bounds of an entity for culling grow by the sum over the
  targets of `|weight|` times the longest delta of
  the target, so a weight of 2 or -1 does not lose the mesh at the edge of the
  view.
- Where the blend runs. The compute shader `morph.glsl` blends one mesh of one
  entity per
  dispatch, a thread to a vertex, into a per-frame vertex buffer that the draws
  of the frame read, in the camera's
  and the shadow maps' passes alike. An
  entity whose mesh has targets is one draw of its own, not an instance of a
  batch. Each view keeps the last frame's
  blended vertices too, and the velocity pass of temporal antialiasing reads
  where a vertex was from them, so a morph shows
  its own motion in the velocity target like any other movement.
- `MorphWeights.weights` holds 64 weights; a target after the 64th is blended at
  weight 0. The inspector shows the
  component and a tween or a `.timeline` track addresses an element as
  `MorphWeights.weights.3`.
- The `weights` channel of a glTF clip (step, linear or cubic spline keys) plays
  through the `Animator3D`. The baked clip of
  the animation runtime holds joint transforms in groups of four joints, which a
  list of weights does not fit, so a clip
  keeps its weights keys as they are (`Clip.morph`) and `Animator3D` samples
  them. While such a clip plays it writes the
  targets it animates and no others, so a tween or the game can drive the rest.
  Crossfading into it starts from what the
  weights were (or from the weights of the clip it fades from, when that one
  animates them), and a clip without a weights
  channel leaves the weights as they are. The animation graph evaluates poses
  only and does not drive weights. The
  `Animator3D` of a model without joints runs only when the model has such a
  clip.
- Not covered: a mesh with morph targets has no levels of detail and is never an
  occluder, and SDFGI bakes its shape at
  rest.
- `test-checks3d-morph` shows models with
  targets in a window. The expected vertices come from reading the glTF file
  again, not from the loader: the shot's
  box and every vertex must be where the weights put them, at weights 0, 0.5 and
  1, in series of frames with weights moved
  by hand and by a clip, for a skinned ribbon where blend before skin puts them,
  for two entities that share a model, for a
  grid that only a weight brings into view, in the lighting of the normal
  deltas, in the shadows, and in the velocity
  target with temporal antialiasing (`tools/make_morph.py` makes the models with
  sparse targets and the ribbon).

### Animation graph

An `AnimGraph` component runs an `.animgraph` file on a skinned model:
parameters, hierarchical state machines, 1D
and 2D blend spaces, layers with bone masks, additive layers, clip events and
sync groups. The entity also has an
`Animator3D` (empty, it holds the palette slot) and a `Mesh3D`. `AnimGraph` is a
built-in component; a scene keeps its parameters and state and never the graph.

```zig
const c = try world.resource(anim.Anim).?.loadGraph("anim/hero.animgraph");
const speed = c.param("speed").?;                  // names resolve once, here
const jump = c.param("jump").?;
const g = world.get(anim.AnimGraph, hero).?;
g.setFloat(speed, 3.2);                            // every tick, no strings
g.trigger(jump);                                   // stays set until a transition consumes it
for (world.resource(anim.AnimEvents).?.all()) |ev| if (ev.kind == .graph_event) { ... };
```

The file is ZON read like a `.timeline`. Every node has a stable `id`, a `pos`,
an optional `comment` and `group`,
and refers to other nodes by id, so a node editor can load and save it and a
save keeps all of it. Node kinds:
`clip` (with `events` at normalised times and a `sync` group), `blend1d`,
`blend2d`, `state`, `machine`, `layer`,
`output` and `pose_source`. `examples/hero3d/anim/hero.animgraph` and
`examples/anim3d/anim/character.animgraph` are
examples; the format and the rules are in the header of `src/anim/graph.zig`.

- State machines. A state's motion is any node, so a machine inside a state
  makes them hierarchical. A machine has
  an any state of its own that applies only while the machine is active and
  never to the state it is in.
  Transitions have conditions (parameter comparisons, triggers), a duration, an
  exit time and a priority; entering a
  state restarts what is below it. A transition that starts on a tick already
  has `dt / duration` of its weight.
- Blend spaces. `blend1d` mixes the two clips around the parameter. `blend2d`
  triangulates its points once at load
  (Delaunay) and mixes the three clips of the triangle that holds the point; a
  point outside is moved to the
  nearest point of the triangulation.
- Layers. A layer has a weight (and a parameter that scales it), a mask of
  joints (with or without their children)
  and can be additive: it adds the difference between its pose and the rest
  pose. A layer whose weight goes from zero to
  above zero starts from the beginning.
- Events. A clip event fires on the tick the clip's phase passes it, once, also
  across loop wraps and in a sync
  group, and arrives in `AnimEvents` as `graph_event` (`name` the event, `tag`
  the clip node's id).
- Motion matching. A `pose_source` node takes its pose from code registered with
  `Anim.addPoseSource`
  (`graph.PoseSource`): the slot a motion matching search fills. There is no
  search in the engine.
- The compiled graph is a flat array of nodes with children ahead of their
  parents. A tick steps the logic, then
  evaluates the pose bottom-up in `PoseArena` scratch poses and writes the
  palette; nothing allocates (the arena's
  high water for the test graph is 3 poses of a 7 joint rig).

Determinism. The pose is presentation, like every pose (see above). The logic is
gameplay: parameters, active
states, transition progress, clip phases and event firing are plain IEEE
arithmetic in one fixed order, with no
optimized float mode, so they are the same on every CPU and for any number of
workers. `AnimGraph.hashInto` hashes
exactly `AnimGraph.logic`: the parameter values and which of them were written,
every machine's current and next
state, transition and elapsed time, every clip's phase, which clips were active,
the time in each state, which
layers were on and the tick count. The weights, the transition history, the
poses and the palettes are derived or
presentation and are not hashed. A scene saved mid-run and loaded again
continues with the same hash.

`zig build test-checks3d-anim` runs the graph on the hero's model headless
(states, weights, a trigger, the
exit time, events, a masked layer, the same hashes with 0 and all workers and
across a scene reload). The graph's
own tests are `zig build test-3d` (`src/anim/graph_tests.zig`).

The editor's Animation Graph Editor panel edits these files (see the panel table
of the editor). It saves with
`anim.graph_text.write`: one parameter, mask and node per line, a blend's
samples and a machine's transitions one per
line below their node, fields at their default left out. The graphs under
`examples/` are in that layout, so a save
of an untouched file leaves its bytes as they are, and `zig build
test-anim-editor` holds them to it. A file the
editor wrote has `.next_id`, the lowest id a new node gets, so the id of a
deleted node is not given out again; the
game ignores it.
The editor saves a graph where the game reads it: below the source folder, or
below the asset folder for a game
that installs with `anim.install(&world, .{ .registry = &reg, .source = source,
.root = .assets })`.

### Animation level of detail

A crowd costs the pose, not the logic. Every animated entity steps its logic
every tick (clip times, graph
parameters, state machines, events, root motion, the state hash of `AnimGraph`).
Only the pose (sampling,
blending, the palette) is cut, by four switches in the world's
`render3d.anim_lod.Settings`. Update rate, shared poses and
skipping hidden entities are on by default; the budget is off. With all four off
(`render3d.anim_lod.off`) the animation
system evaluates every animator in full every tick. The graph and autopilot
hashes
are the same either way, because the logic does not depend on the pose.

```zig
render3d.anim_lod.Settings.of(&world).* = .{ .budget = 400 };       // the defaults and a cap of 400 evaluations a tick
render3d.anim_lod.Settings.of(&world).* = render3d.anim_lod.off;         // full evaluation
world.get(render3d.Animator3D, player).?.lod_pin = true;   // always full rate, never deferred or skipped
world.get(render3d.Animator3D, boss).?.lod_bias = 2;        // keeps its full rate twice as long as the others
```

| Setting (`render3d.anim_lod.Settings.of(&world)`) | Default | Meaning |
| --- | --- | --- |
| `rate_lod` | true | Evaluate small entities every 2nd, 4th or 8th tick. |
| `half_below`, `quarter_below`, `eighth_below` | 0.30, 0.12, 0.05 | Size on the screen (share of the screen height) below which the rate is 2, 4, 8. |
| `hysteresis` | 0.15 | A rate changes only once the size is this far past its threshold. |
| `bias` | 1 | Multiplies every size; `Animator3D.lod_bias` multiplies one. |
| `interpolate` | true | Between evaluations the palette moves on from the old pose to the new one; false holds the new pose. |
| `base_rate` | 4 | From this rate on, a graph evaluation leaves out its layers and IK is skipped. |
| `catch_up` | 3 | After a switch to a finer rate the shown pose closes its gap over at least gap / `catch_up` ticks. |
| `budget` | 0 | Most evaluations in a tick, 0 for no limit. |
| `max_defer` | 16 | Ticks after which an entity is evaluated whatever the budget. |
| `share_poses` | true | Entities in the same state of the same model make one evaluation. |
| `skip_hidden` | true | Entities that no draw list of the last frame held are not evaluated. |

The settings are a resource of the world, so an editor's world and a game's can
differ. `Animator3D.lod_bias` and
`Animator3D.lod_pin` are saved with the scene and show in the Inspector with the
rest of the `Animator3D`; an editor
test pins that. Nothing else of the feature is saved. Turning every switch off
at run time frees the pose cache,
clears the state of the animators and evaluates in full from the next tick.
The pose cache of an entity is freed when it despawns or changes model.

- Rate. The size is the bounding sphere's diameter over the view's height at its
  distance, from the camera that
  `CameraBrain3D` has (without a camera, every entity runs at full rate). The
  first evaluation of an entity falls on
  a tick that depends on its index, so a crowd that spawned together does not
  evaluate on the same tick.
- Interpolation. An entity keeps the palette before its last evaluation and the
  palette of it (`2 * joints * 48`
  bytes, 21 MB for 5000 heroes) and shows a blend, so it moves every tick, a few
  ticks behind its state (up to 7 at
  rate 8). The blend is of the 3 x 4 matrices, which shortens a bone that swings
  far in one interval by a few
  percent (60 degrees: 3.4 % at the middle); that is hidden at the sizes that
  get rate 8. When a rate gets finer the
  gap closes at at most `catch_up` times the normal speed, never in one step. A
  held pose (`interpolate = false`)
  costs the same cache and pops by a whole interval.
- Budget. The rank of a due entity is its size times the ticks since its last
  evaluation, ties by entity index. The
  ones over the budget keep and blend toward their last pose. An entity that has
  waited `max_defer` ticks, a
  pinned one and a new one is evaluated beyond the budget, so the budget is a
  target and the starvation bound is
  the rule. The decisions use the tick history, the entity index and the
  positions of the camera and the entity, never
  wall time, thread order or the worker count.
- Shared poses. An evaluation is a function of the model, the detail and, for a
  graph, its parameters, machines and
  clip phases (`graph.samePose`), or, for a plain `Animator3D`, its clips, their
  times, the crossfade and the root lock, and the steps of its `IkRig` when it
  has any (see Inverse kinematics).
  Entities whose values match bit for bit make one evaluation and the others
  copy its rows, so the palettes equal
  what each would have made. A 64 bit hash only picks the candidate; the match
  is decided on the full values, and an
  entity whose values differ from its candidate's makes its own evaluation. The
  first entity in query order is the
  leader of its group. A graph
  with a pose source never matches. Sharing works out its gain when many
  entities stand in the same state at the same
  phase, which a crowd that starts together does.
- Hidden. The renderer stamps an entity when one of its draw lists holds it (the
  camera's after occlusion, a sun cascade, a spot or point shadow face). A
  skinned mesh that the frustum, the draw distance or occlusion keeps out, and
  that casts into no shadow map that reaches it, is not evaluated, and its logic
  ticks as always. A mesh that the next frame draws gets its pose first
  (`anim_lod.State.catchUp`, `Stats.caught_up`), and its motion vectors start
  fresh. A frame is one `Render3d.beginFrame`, however many views the editor
  builds from it, so an entity that only a second view shows is not skipped. A
  pose source gets the time since its entity's last evaluation as its `dt`. An
  entity spawned after the first frame is not drawn until a frame holds it, so
  its first pose comes with that frame.
- Bounds. A skinned model's frustum box is the box around the skinned vertices
  in every pose its clips make, with the
  root locked and free, sampled 30 times a second at load (`Model.anim_bounds`:
  per joint, the box of the bind pose
  vertices it moves, carried by the palette), plus 10 % on each side. With
  `skip_hidden` on the culling box is the
  bind box padded by 30 % joined with that box, so it is never smaller than the
  padded bind box; with it off the box is
  the padded bind box. `skip_hidden` is the only switch that needs it: the
  others never skip a draw. The
  check poses a graph with an additive layer, blends and a jump, and a
  crossfading animator, and holds every skinned
  vertex inside the box. A pose source can leave any box.
- Levels of detail. A skinned model takes the generated mesh levels
  (`render3d.lod`) like a static one: a level is another
  range of the same index buffer, so the second vertex stream and the palette
  are the same for every level. The
  `MSFT_lod` nodes of a file are still read for static meshes only.

`render3d.anim_lod.State.of(&world).stats` has the counts of the last tick:
`animated`,
`evaluated`, `shared`, `deferred`, `forced`,
`hidden`, `base_only` and `caught_up`.

### Inverse kinematics and constraints

An `render3d.IkRig` runs constraints on the pose of an `Animator3D` (with or
without an
`AnimGraph`) after the clip or the graph
made it and before the bone palette is built. The skin, the motion vectors and
every `JointAttachment` see the result.

```zig
world.add(hero, render3d.IkRig{ .hips = "pelvis", .constraints = &.{
    .{ .kind = .foot, .root = "thigh_l", .mid = "calf_l", .tip = "foot_l" },
    .{ .kind = .foot, .root = "thigh_r", .mid = "calf_r", .tip = "foot_r" },
    .{ .kind = .look_at, .joints = &.{ "spine_03", "neck_01", "Head" }, .target = camera, .max_angle_deg = 70, .smooth = 0.15 },
    .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .target = rail, .target_pos = .{ .y = 0.1 }, .match_rotation = true },
} });
render3d.ik.install(&world, ground_mask);          // the physics layers the foot rays hit; all layers without the call
world.get(render3d.IkRig, hero).?.weight = 0.5;    // the whole rig; each constraint has its own `weight` too
```

One component holds a list of constraints (at most 8 run) instead of one
component per kind, because a character has two legs and two
arms and an entity has one component of a type. The scene file saves the list
and
scene reflection gives the Inspector its fields; the fields a kind does not use
are hidden.

| `kind` | Joints | What it does |
| --- | --- | --- |
| `two_bone` | `root`, `mid`, `tip` | The tip reaches the target. The mid joint bends towards the pole (`use_pole`, `pole`, `pole_pos`), or keeps the plane the animation had. `soft` eases the limb into full extension. A target out of reach leaves the limb straight and pointing at it. `match_rotation` turns the tip to the target entity's rotation. |
| `look_at` | `joints`, parent first | The `aim_axis` of the last joint turns to the target. Later joints take more of the turn. `max_angle_deg` limits the whole turn and `limit_deg` each joint. |
| `chain` | `joints`, parent first | Cyclic coordinate descent moves the last joint to the target. Every joint but the last stays within `limit_deg` of the animation. |
| `twist` | `tip` is the source, `joints` the twist joints | The twist of the source about its bone is spread over the twist joints, the last of them taking all of it. The bone axis is the direction from the source's parent to the source at rest. |
| `foot` | `root`, `mid`, `tip` | A ray goes down from the animated foot. The foot is raised or lowered by the height of the ground over the entity's origin, tilts to the normal while it is planted (`max_tilt_deg`, `plant_height`), and the rig's `hips` joint drops by the largest drop of its feet, at most `max_drop`, so both feet reach. |

- Targets. `target` is an entity or null. `target_pos` is a point in that
  entity's space, or in the world when there is no entity.
  `smooth` is a time in seconds: the target the solver sees follows the real one
  with that lag (a damped follow), so a target that
  jumps does not snap the limb. A target entity that is gone disables the
  constraint.
- Joints are named by their glTF node name like `JointAttachment`, resolved when
  the model loads and again when a name or the model
  changes. A name the model lacks, or joints that are not parent and child in
  order, show in the Inspector and disable that
  constraint. The Inspector also says when the entity has no `Animator3D` or
  foot
  placement has no physics world.
- Solvers (`src/anim/ik.zig`). Two-bone IK is closed form: the law of cosines
  for the mid joint and a shortest arc for each bone, so
  the tip lands on a reachable target exactly. CCD turns joints, so a limit is a
  clamp on one rotation, where FABRIK solves
  positions and has to find rotations after, which makes limits awkward. For the
  short chains of a tail, a spine or an arm both
  converge in a few passes; CCD converges slowly only near full extension. A
  `two_bone` limb keeps the world rotation of its tip as the animation had it,
  unless `match_rotation` or the foot tilt sets it. A `chain` tip follows its
  parent.
- Weights. A weight of 0 skips the step, so the pose is bit-equal to the entity
  without IK. In between, each joint rotation is a
  slerp from the animation's to the solved one, so ramping a weight moves joints
  smoothly.
- Where it runs. `animateSystem` calls `render3d.ik.gather` first, in one serial
  pass in query order: it resolves names, reads target entities, casts the foot
  rays, smooths and writes the plan (`IkRig.rt.plan`, steps in model space) of
  every rig. The evaluation (`anim_lod.State.tick`, or the plain path with every
  switch off) then applies each entity's own plan to its pose in parallel, so
  nothing about a result depends on a thread. The foot rays start from the pose
  the animation made in the tick before (the logic state of the last tick),
  because the pose of this tick is made in parallel. The pose a foot ray reads
  and the plan are the same for 0 and N workers.
- Level of detail. An entity whose rate level of detail reaches `base_rate`
  skips IK like a graph skips its layers
  (`Detail.base`). The plan is part of the key that shared poses use, in hash
  and in the full comparison, so an entity with IK never
  shares a pose with one without, or with a different plan; two entities with
  equal plans do share. A hidden entity is not gathered; the
  frame that draws it again gathers it (`anim_lod.State.catchUp`,
  `anim_lod.State.wake`) and
  evaluates its pose with IK, with smoothed
  values starting from the target.
- Logic side. `jointWorldLogic` (`attach` and `anim`) stays the pose of the clip
  or graph without IK. It is what gameplay reads, the same
  for 0 and N workers and every level of detail, and IK depends on the physics
  world and the tick history. A game that needs the
  displayed joint reads the palette (`render3d.anim.FramePalettes.current`) or
  attaches an
  entity to it.
- In the editor the Scene view draws the rig of the selected entity with
  debug lines, on top of the meshes. Each constraint gets its chain where the
  skin shows it, a sphere at its target and a box at its pole. A `look_at` gets
  a cone of `max_angle_deg` about the animation's aim. A `chain` gets a cone of
  `limit_deg` at each joint but the last. A `foot` gets its ray, and where the
  ray hits a cross and an arrow along the normal. A constraint with weight 0 is
  drawn dim. In edit mode the targets are where they are now. While the game
  runs they are the smoothed ones the solver uses. A foot ray hits only in a
  world with physics. `render3d.ik.probe(world, entity, index, smoothed)`
  returns
  the same points in world space and writes nothing. A build without the editor
  or without debug drawing draws none of it.
- Not covered: IK on a model with no `Animator3D`, spring bones, retargeting,
  and
  a pole for `look_at`. Foot placement assumes the entity's
  origin is on the floor the animation was authored for, as a character
  controller has it, and has no foot lock: a planted foot
  follows the animation's own motion.
- `zig build test-ik` runs the solver tests on a synthetic skeleton
  (`src/anim/ik_tests.zig`) and the tests of constraints on the
  character of `examples/anim3d` with physics ground
  (`src/render3d/ik_test.zig`):
  reaching, full extension, the pole, joint limits, weights,
  ramps, a slope walked up by 0 and 4 workers, a ledge, shared poses, far
  entities and hidden ones.

The per-entity work of a tick runs in parallel. Planning (the logic step, the
rate, the key of a shared pose and the
slot of the pose cache), the evaluations and the display of the palettes each
run over the same list of ranges of
rows, and a range writes only its own rows. The serial steps in between are the
choice of the leaders and, with a
budget, the sort of the due entities; both read what the ranges left in the
order of the rows, so the result does not
depend on the worker count or on which thread ran a range. The renderer calls
`catchUp` only when the last tick
skipped an entity. `zig build -Doptimize=ReleaseFast bench-checks3d
-Dcheck=animlodbench` prints, for 0, 1, 2, 4, 8 and all
workers, the animation time of a tick with each switch and, in a build with the
profiler, the time of each pass
(`anim_lod.plan`, `anim_lod.select`, `anim_lod.evaluate`, `anim_lod.members`).
The median time of a tick for 5000
heroes on an Apple M4 Pro (10 performance and 4 efficiency cores), in
milliseconds:

| Workers | 0 | 1 | 2 | 4 | 8 | all (13) |
| --- | --- | --- | --- | --- | --- | --- |
| all switches off | 2.56 | 1.32 | 0.93 | 0.58 | 0.36 | 0.52 |
| defaults | 1.10 | 0.68 | 0.47 | 0.36 | 0.28 | 0.48 |
| defaults and a budget of 1000 | 1.10 | 0.62 | 0.47 | 0.38 | 0.30 | 0.49 |

With 500 characters the defaults take 0.11 ms with no workers and 0.03 ms with
8, against 0.26 and 0.04 with every
switch off. With 50 they take 0.014 and 0.012 against 0.027 and 0.020.

`zig build test-checks3d-anim` runs a crowd of the hero with its graph
headless. It asserts that every palette equals
the full evaluation's when the entities are too big to throttle or share, the
evaluations of a tick against the rates the
distances give, the budget and the longest wait, that shared palettes are the
unshared ones and that two groups at
different phases do not merge, the largest joint step in a tick across rate
changes and under a budget (at most 3.2
times the full-rate series' step in the 8 ticks before, where holding the pose
gives 7.7), the same graph state
hashes with the features off and on and for 0 and all workers, the same palettes
and evaluations a tick for 0, 1, 2
and 8 workers with the default settings and with a budget over a crowd whose
entities all rank alike, a skinned mesh with fewer triangles far away, and that
a
crowd behind an occluding wall is not evaluated and shows the pose it would have
had when the wall moves away.
`test-hero3d-golden` pins the autopilot hashes with every switch off, with the
defaults and with a budget.

The per-entity work of a tick runs in parallel. Planning (the logic step, the
rate, the key of a shared pose and the
slot of the pose cache), the evaluations and the display of the palettes each
run over the same list of ranges of
rows, and a range writes only its own rows. The serial steps in between are the
choice of the leaders and, with a
budget, the sort of the due entities; both read what the ranges left in the
order of the rows, so the result does not
depend on the worker count or on which thread ran a range. The renderer calls
`catchUp` only when the last tick
skipped an entity. `zig build -Doptimize=ReleaseFast bench-checks3d
-Dcheck=animlodbench` prints, for 0, 1, 2, 4, 8 and all
workers, the animation time of a tick with each switch and, in a build with the
profiler, the time of each pass
(`anim_lod.plan`, `anim_lod.select`, `anim_lod.evaluate`, `anim_lod.members`).
The median time of a tick for 5000
heroes on an Apple M4 Pro (10 performance and 4 efficiency cores), in
milliseconds:

| Workers | 0 | 1 | 2 | 4 | 8 | all (13) |
| --- | --- | --- | --- | --- | --- | --- |
| all switches off | 2.56 | 1.32 | 0.93 | 0.58 | 0.36 | 0.52 |
| defaults | 1.10 | 0.68 | 0.47 | 0.36 | 0.28 | 0.48 |
| defaults and a budget of 1000 | 1.10 | 0.62 | 0.47 | 0.38 | 0.30 | 0.49 |

With 500 characters the defaults take 0.11 ms with no workers and 0.03 ms with
8, against 0.26 and 0.04 with every
switch off. With 50 they take 0.014 and 0.012 against 0.027 and 0.020.

`zig build test-checks3d-anim` runs a crowd of the hero with its graph headless.
It asserts that every palette equals
the full evaluation's when the entities are too big to throttle or share, the
evaluations of a tick against the rates the
distances give, the budget and the longest wait, that shared palettes are the
unshared ones and that two groups at
different phases do not merge, the largest joint step in a tick across rate
changes and under a budget (at most 3.2
times the full-rate series' step in the 8 ticks before, where holding the pose
gives 7.7), the same graph state
hashes with the features off and on and for 0 and all workers, the same palettes
and evaluations a tick for 0, 1, 2
and 8 workers with the default settings and with a budget over a crowd whose
entities all rank alike, a skinned mesh with fewer triangles far away, and that
a
crowd behind an occluding wall is not evaluated and shows the pose it would have
had when the wall moves away.
`test-hero3d-golden` pins the autopilot hashes with every switch off, with the
defaults and with a budget.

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

Opt in per project: add a `glow` stage to the graph after the temporal pass (or
after the scene, in a graph without one) and
before the tonemap. The bright parts of the HDR image then bleed light into
their surroundings: a lamp gets a halo, a polished crystal or a specular glint
spreads a little, a wall under the
threshold does not. A graph without the stage or with the stage off, and a scene
without an `Environment`, draw no
glow.

```zig
.{ .name = "hdr_glow", .format = .rgba16f },       // target: the scene with the glow added
.{ .name = "glow", .kind = .{ .scene3d = .{ .stage = .glow, .color = "hdr_glow", .reads = .{"hdr"} } } },
// the tonemap reads "hdr_glow" in place of "hdr"
```

```zig
.Environment = .{ .glow_intensity = 0.3, .glow_hdr_threshold = 1.0, .glow_blend_mode = .screen },
```

`ctx.gfx.addToGraph(.glow)` puts the stage in, off, in the right place whatever
the
graph has (see "Quality settings");
`ctx.gfx.setStage(.glow, true)` or the Glow checkbox of the Render Graph panel's
Quality section switches it, and
`ctx.gfx.stageAvailability(.glow)` says why it cannot.

The stage filters the HDR image down into up to seven levels, the first half the
size of the image and each next one half
the size of the last. A level is a 13 tap downsample of the one above and a 9
tap gaussian along x and y at its own size. On
the first level every tap first takes the threshold (it glows by
`smoothstep(glow_hdr_threshold, threshold + glow_hdr_scale,
its largest channel)`, at least `glow_bloom`, at most `glow_hdr_luminance_cap`)
and is then compressed by its luma,
`c / (1 + luma / cap)`, so that no single pixel dominates the average; the first
blur's result is expanded again.
`glow_strength` multiplies every level after its blur. The levels are then added
to the image with their weights times
`glow_intensity`, by the blend mode, in one pass that also copies the image
while the glow is off. Levels without a weight
are not computed. The glow sits after TAA or FSR2, so it does not flicker with
their jitter.

| Field | Default | Meaning |
|---|---|---|
| `glow` | off | Switches it on for the scene |
| `glow_level_1` to `glow_level_7` | 0, 0.8, 0.4, 0.1, 0, 0, 0 | Weight of each level, 1 being half the size of the image and 7 a 128th. A level at 0.01 or less is skipped, and so are the levels above the last one with a weight |
| `glow_normalized` | off | Divides the weights by their sum |
| `glow_intensity` | 0.3 | Scales the glow before it is blended |
| `glow_strength` | 1.0 | Scales the glow at every level, so it widens and strengthens it |
| `glow_mix` | 0.05 | The share of the glow in the `.mix` blend mode |
| `glow_bloom` | 0.0 | The share of every pixel that glows whatever its brightness |
| `glow_blend_mode` | `.screen` | `.additive`, `.screen`, `.softlight`, `.replace` (the glow alone) or `.mix` |
| `glow_hdr_threshold` | 1.0 | Linear brightness from which a pixel glows |
| `glow_hdr_scale` | 2.0 | The glow fades in over this much above the threshold |
| `glow_hdr_luminance_cap` | 12.0 | The most a pixel contributes, and the scale of the luma compression (at least 6) |
| `glow_map`, `glow_map_strength` | none, 0.8 | An image (a lens dirt texture) stretched over the screen that the glow is multiplied with, and how much of it |

- `.screen` is `colour + glow * (1 - min(colour, 1))`: it lifts what is below
  white and leaves a pixel that is already
  above white alone. The textbook formula `colour + glow - colour * glow` would
  take light away from a bright pixel
  inside its own glow.
- `.softlight` works on the HDR colour, before the tonemap, and leaves a channel
  above 1 alone.
- The exposure of the camera (`Camera3D.exposure`, applied by the `exposure`
  stage in front of the glow) is applied before the
  threshold, so the threshold compares what the camera exposes. The exposure of
  the tonemap material is not: it comes after.
- The threshold is taken per tap before the first blur, so the energy a bright
  pixel puts into the glow does not depend
  on where it falls on the pixel grid. Taking it after the blur makes a moving 7
  pixel dot's glow vary by x1.29 from frame
  to frame, against x1.13 here; the cost is that a small bright dot glows more
  (a dot that is 7 pixels wide at 20.0: peak
  0.15 against 0.095 in a reference render with a threshold after the blur, a
  tenth of the peak at 22 px against 19).
  Large surfaces glow the same either way.
- Memory is two `rgba16f` images per level (the level and the blur's other
  axis): about 21 bytes per pixel of the image.

Cost: `zig build bench-checks3d -Dcheck=glowbench` times the scene of
`test-checks3d-glow` with the graph without the stage (`nostage`), with the
stage in the graph and glow off (`off`), and with glow on (`on`).
The cost is the passes: with the default weights (levels 2 to 4) the stage draws
4 downsamples, 8 blurs and the blend, the
level 1 pass at half the size of the image and each next at a quarter of the one
before; with glow off it draws one
full size copy.

A graph that does not add the stage pays nothing; the stage off in the graph, or
`Environment.glow` off, only copies the
image.

### Depth of field

Opt in per project and per camera: add a `dof` stage to the graph after the
temporal pass (or after the scene, in a graph
without one) and before the glow and the tonemap, and set `dof` on the
`Camera3D` that is live. What is farther than
`far_distance`, or nearer than `near_distance`, is then blurred, by as much as
`amount` allows. A graph without the
stage, a camera whose `dof` asks for no blur (the default) and a scene without a
camera render with no blur.

```zig
.{ .name = "hdr_dof", .format = .rgba16f },       // target: the scene with the blur applied
.{ .name = "dof", .kind = .{ .scene3d = .{ .stage = .dof, .color = "hdr_dof", .reads = .{ "hdr", "depth_ao" } } } },
// the tonemap (or the glow stage) reads "hdr_dof" in place of "hdr"; "depth_ao" is a single-sample depth a depth_prepass wrote
```

```zig
.Camera3D = .{ .dof = .{ .far = true, .far_distance = 8, .far_transition = 12, .amount = 0.12 } },
```

`ctx.gfx.addToGraph(.dof)` puts the stage in, off, in the right place whatever
the
graph has (see "Quality settings");
`ctx.gfx.setStage(.dof, true)` or the Depth of field checkbox of the Render
Graph
panel's Quality section switches it, and
`ctx.gfx.stageAvailability(.dof)` says why it cannot.

| `Camera3D.dof` | Default | |
| --- | --- | --- |
| `far`, `near` | off, off | Blur what is beyond the far distance, what is nearer than the near distance |
| `far_distance`, `far_transition` | 10 m, 5 m | Where the far blur begins, and the distance over which it grows to its largest |
| `near_distance`, `near_transition` | 2 m, 1 m | Where the near blur begins (nearer than it), and the distance before it over which it grows |
| `amount` | 0.1 | The largest blur: 1 is a radius of 64 pixels of the picture, whatever its size |
| `shape` | `.hexagon` | `.box`, `.hexagon` or `.circle`: the shape of a bright blurred point |
| `quality` | `.low` | `.very_low`, `.low`, `.medium` or `.high`: 6, 12, 12 or 24 samples each side of a line (the circle: how dense its spiral is); the first two blur at half the size of the picture |

A negative transition asks for the physical blur of a lens: it grows with the
distance from the focus and has no end
(it is cut at 32 pixels). The settings blend with the camera: a cut takes the
new ones at once, a blend between two
cameras moves the distances, transitions and amount between theirs, and a side
that only one of them has fades in or out.

- The blur radius of a pixel is carried in the alpha channel of a copy of the
  picture. A sample counts for a pixel only as
  far as the smaller of the two radii reaches, so a sharp slab neither spreads
  over a blurred wall behind it nor takes
  its colour in, and a blurred near object spreads over the sharp surface behind
  it with a smooth edge. The half size
  qualities mix their result back by the radius, taking the four texels around a
  pixel by their bilinear weights less
  those that belong to another surface, so the half size image does not bleed
  over a depth edge.
- It sits after the temporal pass and FSR2: the blur would not survive their
  history (the radius changes with the focus and
  a blurred pixel that is reprojected is blurred again), the radius is in pixels
  of the window and the sharpening of FSR2
  would sharpen the bokeh. It sits before the glow, so the bright points of the
  bokeh bloom. With a render scale below 1
  and no FSR2 it works at the render size, and the blur is scaled up with the
  picture.
- The depth is read by position, so it may have the size of the render while the
  picture has the one of the window (FSR2).
  With MSAA it is the single-sample depth the graph draws for the ambient
  occlusion, or a prepass of its own.
- Everything runs in fragment shaders. Memory is 8 bytes per pixel for the
  picture with its radius, 8
  more at full size for the box and the hexagon at medium and high, and 2 * 8 /
  4 for the half size images.
- The box and the hexagon at the two lowest qualities blur the transition zone
  as wide as at the two highest.

Cost, `zig build bench-checks3d -Dcheck=dofbench` times the scene of
`test-checks3d-dof` with the graph without the stage (`nostage`), with the stage
switched off (`off`), with the camera's blur off (`cameraoff`), at very low, low
(`on`), medium and high quality (`very_low`, `on`, `medium`, `high`) and with
the circle at medium (`circle`, which works at half size). The box and the
hexagon at full size cost two passes of 6 or 12 taps each side, at half size
a quarter of that.

A graph that does not add the stage pays nothing; the stage off in the graph, or
a camera without blur, only copies the image.

### Exposure and auto exposure

Opt in per project: add an `exposure` stage to the graph after the temporal pass
(or after the scene, in a graph without
one) (and after the `dof` stage, when it has one) and before the glow stage and
the tonemap, and set `exposure` on the `Camera3D` that is live. The stage
multiplies the
HDR image by the camera's exposure: a fixed `multiplier`, and with `auto` a
factor that follows how bright the image is, so
that a dark room and a sunlit field both come out at about the same brightness
once the eye has adapted. A graph without
the stage, and a camera whose exposure is the default (`multiplier` 1, `auto`
off), render with a multiplier of 1.

```zig
.{ .name = "hdr_exposed", .format = .rgba16f },     // target: the scene times the exposure
.{ .name = "exposure", .kind = .{ .scene3d = .{ .stage = .exposure, .color = "hdr_exposed", .reads = .{"hdr"} } } },
// the glow stage (or the tonemap) reads "hdr_exposed" in place of "hdr"
```

```zig
.Camera3D = .{ .exposure = .{ .auto = true, .speed = 0.5, .scale = 0.4, .max_sensitivity = 800 } },
```

`ctx.gfx.addToGraph(.exposure)` puts the stage in, off, in the right place
whatever
the graph has (see "Quality settings");
`ctx.gfx.setStage(.exposure, true)` or the Auto exposure checkbox of the Render
Graph panel's Quality section switches it, and
`ctx.gfx.stageAvailability(.exposure)` says why it cannot.

| Field of `Camera3D.exposure` | Default | Meaning |
|---|---|---|
| `multiplier` | 1 | The scene's brightness is multiplied by this |
| `auto` | off | Follow the brightness of the image |
| `speed` | 0.5 | How fast the exposure follows, per second: a frame moves `1 - exp(-speed * dt)` of the way, in stops |
| `scale` | 0.4 | The mean brightness that is left as it is: the factor is `scale` over the mean brightness |
| `min_sensitivity`, `max_sensitivity` | 0, 800 | The mean brightness is kept between 0.00125 times each (ISO 100 reads 0.125), so a dark scene is lifted at most up to the highest and a bright one held at the lowest |

- The brightness of a frame is the mean over all pixels of the largest colour
  channel, taken on the image as it is before
  the stage's own factor, so there is no loop that could ring: the same image
  always gives the same target.
- It is measured in a chain of fragment passes, each reading 4 x 4 texels of the
  level above (every level is an image of its
  own, which Vulkan wants). The chain ends in one `rgba32f` texel, the target,
  which a second pass
  moves the state toward. A device that cannot render to `rgba32f` prints `gfx:
  warning:` once and keeps the multiplier.
- The state moves in stops (the log of the brightness): a change of 16 x moves
  the exposure by the same number of stops in
  every frame instead of by most of it in the first, so there is no jump at the
  start of a fall in brightness. A frame
  step is `dt`, the time of the frame, so the pace is the same at any frame
  rate.
- A camera cut, `ctx.gfx.r3d.resetHistory()`, a resize, a view that jumps
  more than 5 m or turns more than 0.9 radians in a
  frame, and the stage coming back after it was off take the target at once:
  they start settled, with no fade.
- The stage reads the image after TAA or FSR2, which keep their history in the
  unexposed image: a change of exposure never
  invalidates it, and FSR2 sees the same image with auto exposure on as off.
  FSR2 keeps its own exposure for its upscale.
- The camera's exposure is applied before the glow, so the glow threshold
  compares what the camera exposes. The exposure of
  the tonemap material comes after both.
- A still camera and a still image give a constant exposure: the measure is an
  exact mean, and the state stops moving
  when it reaches the target.
- Memory is 16 bytes per texel of a chain that is a sixteenth of the image and a
  bit more, and two texels of state. Cost:
  one full size read for the first level, a few small passes, and one full size
  multiply that also copies the image while
  the exposure is off.

### Tonemap curves

`Environment.tonemap` selects the curve the tonemap pass applies after the
exposure, saturation and vignette of its
material, and `tonemap_white` the scene value that maps to white. A scene
without an `Environment` draws the default
(`.aces_fit`). The tonemap material reads the choice through the
engine field `sys_tonemap` (a `vec4`: curve number, white point).

| `tonemap` | Curve | White point |
|---|---|---|
| `.aces_fit` | The fit of the ACES curve by Narkowicz | none |
| `.linear` | No curve, clamped at 1 | none |
| `.reinhard` | Reinhard's extended formula `c * (1 + c / w^2) / (1 + c)` | `tonemap_white`, at least 1 (with 1 it clips like `.linear`) |
| `.filmic` | The filmic curve of Hable (Uncharted 2), input scaled by 2, divided by its value at the white point | `tonemap_white`, at least 1 |
| `.aces` | The ACES reference rendering and output transform in Hill's fit, input scaled by 1.8, divided by its value at the white point | `tonemap_white`, at least 1 |
| `.agx` | Blender's AgX inset and outset matrices around a toe and shoulder curve with AgX's contrast | `tonemap_white`, at least 2, 16.29 when 0 |

`tonemap_white` 0 takes the default of the curve: 1, and 16.29 for AgX. A grey
card of 0.18 reads 118 levels with `.linear`
and `.agx`, 141 with `.aces_fit`, 109 with `.reinhard` at a white of 4, 150 with
`.filmic` and 149 with `.aces`; the rendered check compares every curve at greys
of 0.05, 0.18, 0.5, 1 and 4 with a
reference implementation and with an independent renderer's levels (see
`test-checks3d-exposure`).

### Decals

A `Decal` entity projects a picture onto the surfaces inside its box: colour, a
normal map, occlusion, roughness and
metalness, and emission. There is nothing to add to the render graph: the lit
passes apply decals as they shade.

```zig
_ = world.spawn(.{
    Transform3D{ .pos = Vec3.v(2, 0.1, 1) },
    render3d.Decal{ .size = Vec3.v(2.6, 1, 2.6), .texture_albedo = "decals/oil.png", .texture_normal = "decals/oil_n.png" },
});
```

The box is the entity's `Transform3D` times `size`. The picture lies on the
box's local x and z axes (u along x, v along z, so
a decal on a floor, seen from above with the top of the screen towards -z, is
upright) and projects along local y, from the
upper face down to the lower face.

| `Decal` | Default | |
| --- | --- | --- |
| `enabled` | true | |
| `size` | 2, 2, 2 | The box, in metres, before the entity's scale |
| `texture_albedo` | none | sRGB colour with opacity in alpha. Without it the decal paints no colour |
| `texture_normal` | none | Normal map with the green channel towards v (down the picture), as in DirectX normal maps |
| `texture_orm` | none | Occlusion in red, roughness in green, metalness in blue, blended in by the decal's opacity |
| `texture_emission` | none | sRGB, added to the light the surface gives off whatever lights it |
| `emission_energy` | 1 | Multiplies the emission texture |
| `modulate` | white | sRGB colour that multiplies the albedo; its alpha is the opacity |
| `albedo_mix` | 1 | 0 keeps the surface's colour under the decal, 1 replaces it |
| `normal_fade` | 0 | 0 projects on every surface; towards 1 only on surfaces that face the box's +y. At 0.5 a wall at a right angle to it gets nothing |
| `upper_fade`, `lower_fade` | 0.3, 0.3 | The exponent of the fade towards the upper and lower face: `(1 - |y|)^exponent` with y in -1..1 over the box. 0 is a hard edge |
| `distance_fade`, `distance_fade_begin`, `distance_fade_length` | off, 40 m, 10 m | From `begin` metres between the camera and the decal's centre, the decal fades out over `length` metres. Past that it is not drawn at all |
| `mask` | all 20 bits | The decal marks a mesh when the two share a bit of this and the mesh's `Mesh3D.layers` (1 by default) |

The decal is a component like `FogVolume`: the editor draws its box as an orange
wire, with an arrow along the projection,
and the Inspector edits its fields (the textures with the asset picker). `Decal`
is 3D only and is not compiled into a 2D game.

**How it works.**

- Binning. A decal is binned into the clusters of the view next to the lights:
  the list image has `2 * 3456` rows of 65
  texels, the lights' indices and count first and the decals' after them. A
  cluster takes a decal when its box and the
  decal's box overlap (a separating axis test on the oriented box, not a sphere,
  so a flat decal reaches few clusters;
  in `cluster.glsl`). At most 64 decals per cluster, 512 in
  a frame. A decal that the camera cannot see is
  dropped before it is binned.
- Data. The light texture has a row of decals under the row of lights: 12 texels
  each (three rows of the world to box
  matrix, the layers of its four textures, modulate, the parameters, and its box
  for the binning).
- Shading. In `pbr.glsl`, before the lighting, a fragment loops over the decals
  of its cluster. A decal changes the
  albedo, the normal, the occlusion, roughness and metalness, and adds emission,
  in the order of the entities. The program
  with and without the roughness limiter both have it, and the limiter then sees
  the decal's normal.
- Sampling. The position's derivatives are taken once outside the loop and
  turned into the picture's gradients per decal,
  so a lookup with `textureGrad` has the mip level and the anisotropic footprint
  of the surface and not of the neighbouring
  pixels in another cluster. The sides of the box are one pixel wide ramps, so
  an opaque edge does not crawl.
- Textures. Every texture of every enabled decal (in view or not, so that the
  camera turning never rebuilds anything) is a
  layer of one RGBA8 `texture2DArray` with a full mip chain, made when the set
  changes. An array and not an atlas: Metal, Vulkan,
  OpenGL and Direct3D 11 all have them, a layer wraps, mips and filters in
  hardware, and a low mip cannot bleed into the next
  picture of an atlas. The cost is that all layers have one size,
  the runner option `decal_size` (512 by default):
  a picture is scaled to it, so a small one is stored larger than it is. 256
  layers at most. Albedo and emission are decoded
  from sRGB in the shader, filtered in sRGB space as the mips of the model
  textures are.
- The light texture and the cluster lists share images so that the lit shader
  still has 16 texture and sampler pairs, the
  fewest an OpenGL context must give a fragment shader (the first 15 were the
  lights', shadows', sky, fog and indirect light, and the lists in two
  images). Decals work on every backend; the OpenGL context needs array
  textures, and without them decals are off with a
  `gfx: warning:`.

Limits: the lit passes only. The screen-space passes that read their own buffers
do not see a decal: ambient occlusion and
indirect light use the geometry's depth and normal, and the reflection stage
shades what it reflects from the surface's own
material (a reflected decal does show, from the picture it reflects). Without an
albedo texture a decal still blends its
normal and ORM textures, by the opacity of `modulate`. A decal is applied to
blended (transparent) meshes too. Decals that
overlap are applied in the order of the entities, the last on top.

Cost, `zig build bench-checks3d -Dcheck=decalbench` times a ground, a sun and a
camera with no decal (`none`), 10 decals in
view (`ten`) and 100 overlapping decals in view (`hundred`; each 1.6 m wide,
with an albedo, a normal
and an ORM texture). A scene without decals runs one extra uniform test
per fragment.

### Asset streaming

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/performance.html

### SDFGI

See the guide: https://enginex-org.github.io/enginex/guide/manual/3d/indirect-light.html

### GPU particles

Opt in per project: add a `particles` stage to the graph after the transparent
pass, with the colour and depth of the
mesh passes, and put `GpuParticles3D` components on entities. The stage
simulates every emitter in a compute shader and
draws the particles as camera facing quads (alpha blended or added) against the
depth of the scene. A graph without the
stage, or a scene without emitters, draws no particles. A 2D project has neither
the component nor the stage.

```zig
.{ .name = "particles", .kind = .{ .scene3d = .{ .stage = .particles, .color = "hdr", .depth = "depth" } } },   // after the transparent pass
```

```zig
.GpuParticles3D = .{ .amount = 400, .lifetime = 3, .blend = .additive, .size = .{ 0.1, 0.1 },
    .process = .{ .direction = .{ 0, 1, 0 }, .spread_deg = 20, .initial_velocity_min = 3, .initial_velocity_max = 5 } },
```

`ctx.gfx.addToGraph(.particles)` puts the stage in, off (see "Quality
settings");
`ctx.gfx.setStage(.particles, true)` switches it on and
`ctx.gfx.stageAvailability(.particles)` says why not. `zig build bench-checks3d
-Dcheck=particlesbench` times the stage in the graph, off and on.

**The simulation.** Particle `i` of an emitter is born `i / amount` of the way
through every `lifetime` (squeezed by
`explosiveness`) and dies after its own life. Everything it does at birth is a
hash of the seed, its index and its cycle, so
the same scene gives the same particles in every run. A tick of the game does
not touch the device: it records the emitter's
clock and place (`render3d.particles.advance`), and the next frame replays those
steps in the compute shader, so a run depends on
the ticks and not on the frame rate. A frame between two ticks draws the
particles moved back along their velocity from the
newest state. A particle born between two ticks starts where the emitter was at
that moment, so a moving emitter leaves an
even trail. The state is three RGBA32F images (position and age, velocity and
cycle, life and three random numbers), 48 bytes
a particle on top of the swap copy. At most 4194304 particles an emitter.

The simulation is in `src/particles/` and does not depend on the 3D renderer:
`Process` (the parameters), `cpu.zig` (the same
arithmetic on the CPU, the reference of the checks), `sim.zig` (the device
state) and `src/shaders/particles_sim.glsl`. A 2D emitter uses them the same way
with a flat emission shape and draws the three textures itself.

| Field | Default | |
|---|---|---|
| `emitting` | true | A change from false to true starts the emitter again (`render3d.particles.Emitters.of(&world).restart(entity)` too) |
| `amount`, `lifetime` | 8, 1 s | |
| `one_shot` | off | One cycle, then nothing |
| `despawn_when_done` | off | With `one_shot`: the entity is removed when the last particle is dead, `lifetime * (2 - explosiveness)` seconds in |
| `preprocess` | 0 | Seconds simulated before the first frame, at 60 steps a second, up to 10 |
| `speed_scale` | 1 | The emitter's clock, 0 pauses |
| `explosiveness`, `randomness`, `lifetime_randomness` | 0 | 1 makes every birth at once; scatter of the birth times; shorter lives |
| `local_coords` | off | The particles move with the emitter; colliders do not apply |
| `seed` | 0 | Mixed with the entity's index |
| `visible` | true | False hides the particles; they go on being simulated |
| `blend` | alpha | `additive` for fire and sparks |
| `billboard` | camera | `y_axis`, or `stretched` along the velocity (`stretch` per m/s) |
| `size`, `edge_softness`, `square`, `energy` | 0.25 m, 0.5, off, 1 | `edge_softness` is the fade of the dot's rim; `energy` above 1 is brighter than white |
| `softness` | 0.25 m | A particle fades out over this distance towards the surface it cuts into, so a quad shows no line where it meets the floor or a wall. 0 is off |
| `texture`, `h_frames`, `v_frames`, `anim_speed`, `anim_offset` | none | A PNG (its alpha shapes the particle) played as a sheet over a life |

`process` (`Process`): `emission_shape` (`point`, `sphere`, `sphere_surface`,
`box`, `ring`), `emission_extents`,
`ring_inner_radius`, `emission_offset`, `direction` (1, 0, 0), `spread_deg` 45
degrees, `flatness`, `initial_velocity_min` and
`_max` (0), `gravity` (0, -9.8, 0), `linear_accel`, `radial_accel`,
`tangential_accel` and `damping` (each a `_min` and `_max`),
`turbulence_strength` (0, off), `_scale` and `_speed`, `collision_mode`
(`disabled`, `rigid`, `hide_on_contact`),
`collision_bounce`, `collision_friction`, `collision_radius`, `angle_min_deg`
and `_max_deg`, `angular_velocity_min_deg` and `_max_deg`,
`scale_min` and `_max`, `scale_curve` and `color_ramp` (four values at 0, 1/3,
2/3 and 1 of a life). A `ParticleCollider`
component (plane, box or ball; the first eight in the world count) is what
`collision_mode` collides with. Not there yet:
sub-emitters, particles drawn as meshes, emission from the points of a mesh,
attractors and depth sorting. Particles are not lit
and take no fog.

**Soft edges** read a single-sample depth that the stage lists in `reads`
(`addToGraph(.particles)` picks the depth of the occlusion
prepass; the particles check's graph reads `depth_ao`). A graph whose only depth
is the multisampled scene depth has none, and the
particles then end in a hard line where they cut a surface.

**Temporal antialiasing and FSR2.** The particles are drawn into the velocity
target too, inside the velocity pass and tested against
its depth, with the motion each one made since the last frame (its velocity
times the frame time, through the projections without
the jitter) and its alpha as the weight, so the temporal pass reprojects a
moving particle along its own motion and not along that
of what lies behind. The motion of an emitter with `local_coords` is not in it.
Engines that have a reactive mask for transparents
use that instead; this renderer has none yet (issue 021), and a mask would make
a moving particle show with no history at all.
`test-checks3d-particles` runs the fountain that way. The temporal pass clamps
its history to the colours around the
pixel, which keeps a particle on a dark background from leaving a trail whatever
its velocity; over a busy background the same
behaviour as for any moving object stays (10% of a particle's energy ten frames
after, in the check).

`zig build test-checks3d-particles` checks the picture of a black room: no
emitters and the stage off draw the graph without the
stage to the byte; one particle is where its fall puts it, within a pixel; a
burst is where the CPU reference puts it; particles rest on a plane, hide on
contact or fall out of the picture
without it; local coordinates follow the emitter; a fountain that starts, moves
and stops changes no 16 x 16 block more than
its steady motion does; and a second process draws the same burst byte for byte.

### Trails

A trail is a camera facing ribbon that follows a path and fades along it. Two
things make one: a `Trail3D` component on a
moving entity (a sword tip, a projectile), and `trail_enabled` on a
`GpuParticles3D`, which draws a ribbon behind every
particle. Both are drawn by the `particles` stage, after the particles and
against the same depth, so a graph without that
stage draws no trails (`gfx: warning:` once, when a `Trail3D` exists and the
stage is missing or off). Nothing changes in a
scene without trails. `zig build bench-checks3d -Dcheck=trailsbench` times the
stage in the graph, off and on.

The history is made of ticks. A `Trail3D` records the world place of its entity
(plus `offset`, in the entity's space) in
the `.post_update` phase of every tick, and a frame draws the head where the
entity is between the last two ticks. A frame
rate below the tick rate does not thin the path: a swing is as round at 15
frames per second as at 60. The pieces between two
points are a curve that only looks back, so it never changes after the tick that
made it, and a trail does not wobble as it
grows. `smooth` sets the pieces per step (1 is straight lines). Times are kept
in doubles, so the picture does not depend on
how long the game has been running.

| Field of `Trail3D` | Default | Meaning |
| --- | --- | --- |
| `emitting` | true | False stops recording. What is there fades out. A new start does not join the old path |
| `lifetime` | 0.5 | Seconds of path shown, at most 60 |
| `offset` | 0, 0, 0 | The point of the entity that leaves the trail |
| `visible` | true | False hides the ribbon but it goes on recording |
| `smooth` | 3 | Pieces drawn between two recorded points, 1 to 8 |
| `break_distance` | 0 | A jump longer than this many metres starts a new path. 0 joins everything |
| `look` | see below | Width, colour and texture |

`look` is shared with particle trails:

| Field of `Look` | Default | Meaning |
| --- | --- | --- |
| `width` | 0.2 | Metres at the head, times `width_curve`. A particle trail also multiplies the particle's scale |
| `width_curve` | 1, 0.7, 0.35, 0 | Width over the length: head, a third, two thirds, tail |
| `color_ramp` | white, alpha 1, 0.7, 0.35, 0 | Colour over the length, in four steps |
| `energy` | 1 | Multiplies the colour. Above 1 it shows in glow |
| `blend` | alpha | `additive` adds to the picture |
| `texture` | none | A PNG. Its x runs from head to tail, its y across. Its alpha shapes the ribbon |
| `texture_repeat` | 1 | Repeats of the texture over the length |
| `edge_softness` | 0.5 | Sharpness of the sides of a plain ribbon |
| `softness` | 0.25 | Metres over which a ribbon fades towards the surface it cuts into. Needs the depth in the stage's `reads`, as for particles |

The length axis is time: 0 at the head and 1 at the tail, where a point is
`lifetime` seconds old. A trail that is younger
than its `lifetime` is stretched over the length it has, so it starts as a point
and not with a blunt end. A trail whose entity
stopped shrinks and fades as one.

**Particle trails.** `GpuParticles3D.trail_enabled` (off), `trail_lifetime` (0.3
s), `trail_points` (16, 2 to 64) and `trail`
(a `Look`). The device keeps a ring of the last `trail_points` positions of
every particle, written after the simulation
steps by a compute shader (`particles_trail.glsl`), and the draw reads it
(`trails.glsl`, one instance a particle, two vertices a point). A point is taken
when `trail_lifetime / (trail_points - 1)`
seconds have passed on the emitter's clock, so a trail is at most `trail_points`
simulation steps long. The ring costs
`amount * trail_points` texels of 16 bytes, at most 64 MiB an emitter: a bigger
emitter keeps fewer points and warns. The
ribbon takes the particle's colour and scale and dissolves over the last
`trail_lifetime` of the particle's life, which
spares a pop when the particle dies. With local coordinates the trail moves with
the emitter. The history code is in
`src/particles/trail.zig` and does not depend on the 3D renderer.

**Temporal antialiasing and FSR2.** Ribbons are drawn into the velocity target.
A point of the path stays where it is in the
world, so only the head carries a motion vector: the entity's step for a
`Trail3D`, the particle's velocity for a particle
trail.

`zig build test-checks3d-trails` checks the picture of a black room. No trail
recording, or the stage off, draws the graph
without the stage to the byte. A ribbon starts and ends where the entity and its
path `lifetime` seconds ago are, and is as
thick as `width`. It narrows and fades as its curves say. On a circle every
place recorded in the last `lifetime` is lit and
the places beside it and the ones it left earlier are dark. A swing of 20
degrees a tick draws one picture with a frame every
tick and with a frame every fourth tick. A pause does not leave a ribbon across
the gap. A ribbon fades out towards the ground.
A particle's trail follows the CPU reference positions of its last
`trail_lifetime`. A trail that starts, moves and stops changes no 16 x 16
block more than its steady motion does, with and
without TAA, and leaves a ghost of at most 30% of its energy under TAA. A second
process draws the same circle and burst byte
for byte.

Not done: tube trails, trail meshes that follow a skeleton, and sorting trails
by depth against each other.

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
