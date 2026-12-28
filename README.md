<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/engineX-Master-v0.2.svg">
    <img src="docs/brand/engineX-Light-v0.2.svg" alt="engineX" width="320">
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

Three commands take a clean machine to a running game, and build nothing but the
tool and the game:

```sh
zig build install --prefix ~/.local     # in a clone of this repository: puts only `enginex` in ~/.local/bin
enginex init --2d my_game               # a normal mapped crate sprite under a point light (--3d: a cube with shadows)
cd my_game && zig build run
```

`zig build install` builds and installs only `enginex`. `zig build
install-examples` installs the
examples too. A tagged release has the `enginex` binary for macOS, Linux and
Windows on its GitHub
release page, which replaces the first command.

`init` pins the engine: it runs `zig fetch --save=enginex` on the release
archive of its own version,
`https://github.com/engineX-org/enginex/archive/refs/tags/v<version>.tar.gz`,
where `<version>` is `.version`
in `build.zig.zon`, and writes the URL and hash to the game's `build.zig.zon`.
No release is tagged yet,
so that archive does not exist: `init` writes the game, reports the failed fetch
and exits 1. Use
`--engine-path <dir>` until the first release.

Without installing, run it through the build: `zig build init -- --2d my_game`.

The folder it writes:

```
my_game/
  build.zig            calls enginex.create and addGame
  build.zig.zon        depends on engineX
  src/main.zig         components, the world, input, the frame, one test
  src/scenes/main.scene
  src/my_game.zon      the render graph, named after the folder (3D also has src/materials/)
  assets/fonts/        a font and its OFL license
  assets/art/          the 2D crate and its normal map (CC0)
  README.md
  .gitignore
```

`init` refuses a folder that is not empty unless you pass `--force`. It prints
the next commands:

```sh
cd my_game
zig build run                # play
zig build run -- --editor    # the scene editor (Debug builds)
```

`zig build test` runs the game's own test.

A first Debug build compiles the editor, Dear ImGui and its bindings, which is
about a third of a 2D
first build. `zig build run -Deditor=false` skips them. `--editor` needs a build
with the editor.

To work on a local copy of engineX instead, pass `--engine-path <dir>` to
`init`. It writes a
path dependency on that copy, and nothing is fetched. `--release-base
<url-or-dir>` takes the release
archive `v<version>.tar.gz` from another place.

### The build helper

`build.zig` of a game:

```zig
const std = @import("std");
const enginex = @import("enginex");

pub fn build(b: *std.Build) void {
    const eng = enginex.create(b);
    const game = eng.addGame(.{
        .name = "my_game",
        .root_source_file = b.path("src/main.zig"),
        .profile = .@"2d",                 // required: .@"2d" or .@"3d"
        .assets = b.path("assets"),
        .project_dir = b.path("src"),      // where the editor reads and writes scenes
        // .smaa = true,                   // force SMAA on or off; null (default) scans the graphs, see "SMAA"
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    _ = game;
}
```

`enginex.create(b)` reads the command line options once and returns the handle;
call it once per `build.zig`. A
`build.zig` with several games calls `eng.addGame` for each. `addGame` adds the
executable, installs it with a copy of the assets in `zig-out/bin/assets`, and
adds the
steps `run` and `test`. It returns `exe`, `module`, `engine` (the engine module
built for this game),
`run`, `run_step`, `test_step` and `sheet_runs`. The command line options are
the ones in "Build options".
The other `GameOptions` fields are `assets` (the asset folder; none by default),
`project_dir` (the build root
by default), `standard_steps` (false leaves out `run` and `test` and the
install, for a `build.zig` with several
games), `profiler`, `editor`, `debug_draw`, `shipping` and `backend` (each
overrides its `-D` option),
`smaa` and `sheets`.
`game.addShader(.{ .name = "mine", .source = "src/shaders/mine.glsl" })`
compiles a shader of the game with
sokol-shdc and lets the game import it as `shd_mine`.

The runner sets the asset folder of a run (`ctx.assets.files`): the
`assets` folder of the
source tree when it exists, else `assets` next to the executable. A shipping
build also tries `assets` in
the working directory. `enginex.fileio.project_dir` is the folder the editor
reads and writes, as an
absolute path, and `enginex.fileio.projectPath(&buf, "scenes/main.scene")` is
the path of a file in it.
A build that knows its project folder reads, lists and saves below that folder
and the asset folder, so
the game and the editor run the same from `zig-out/bin`, from an IDE or from any
other folder.

A build with `-Doptimize=ReleaseSafe`, `ReleaseFast` or `ReleaseSmall` and no
editor is a shipping build.
It has no path of the build machine: `project_dir` is empty
(`enginex.fileio.projectPath(&buf, "my_game.zon")`
is null, so the game reads the render graph it embeds), the asset folder is
`assets` next to the
executable, and the debug information is stripped, so a panic prints addresses
without file names. Ship
the executable with its `assets` folder. Debug builds, and release builds with
`-Deditor=true`, keep the
paths for hot reload and the editor. `.shipping = false` in `GameOptions` keeps
them in an optimized build too
(the examples of this repository do, so that benchmarks run from the source tree
find their assets).
`zig build check-release-paths` builds shipping games and fails on
a path of the machine in them.

On Linux a shipping build made with `-Dlinux-sysroot` is not native: it targets
glibc 2.31 (Debian 11,
Ubuntu 20.04), so it has the standard dynamic linker and no RUNPATH, and runs on
a distribution without
Nix. Without the option a release build is native, and inside a Nix shell it
gets the Nix
loader and RUNPATH. Link the libraries of a sysroot the way `nix run
.#check-linux` does: build the sysroot with `nix build .#linux-sysroot-x86_64`,
then `PKG_CONFIG_PATH=
PKG_CONFIG_LIBDIR=<sysroot>/lib/pkgconfig:<sysroot>/share/pkgconfig zig build
-Doptimize=ReleaseSafe -Dlinux-sysroot=<sysroot>`.

### Profiles

`.profile` is decided at build time. It has no default: a build without it stops
and names both choices,
and a game's build prints the profile it uses. `.@"3d"` fetches and compiles
Jolt, Recast, meshoptimizer,
cgltf and FSR2, which makes the first build slower; `.@"2d"` builds none of
them.

| Profile | What is built |
|---|---|
| `.@"2d"` | The 2D canvas, Box2D, the editor's 2D Scene view. No `render3d`, `physics3d`, `nav3d`, Jolt, Recast or glTF reader. |
| `.@"3d"` | Everything, the 2D half included: a 3D world, a 3D world with a 2D HUD, or a mix. |

A 2D project that names `enginex.render3d` or `enginex.physics3d` gets a compile
error that says so. Its
render graph loader refuses a `scene3d` pass and names the pass and the file.
Components, pass kinds and
material layouts carry a dims tag: a component sets `pub const scene_dims =
.@"2d"` or `.@"3d"`, and one
without a tag is offered in every profile. The editor's Add component list,
Render Graph panel and toolbar follow the profile.

## Use engineX in an existing game

1. In the game folder, run `zig fetch --save=enginex <release archive>` (the URL
form is under "Start a
   new game"), or add a `.path` dependency named `enginex` to `build.zig.zon`.
2. Call `enginex.create(b)` and its `addGame` in `build.zig`, as above.
3. In `main.zig`, `const e = @import("enginex");` and start the game with
`e.app.runGame` (see "The game
   runner"). The generated game in `enginex init` is the shortest working
   example.

The editor needs a few methods on the game type. See "Editor".

## Features

- 2D rendering: a recorded frame drawn by a render graph that is a data file,
  with SDF text, lights, shadows and post effects.
- 3D rendering: glTF models, skinning, PBR materials, clustered forward lights
  and shadows for the sun, spot lights and point lights.
- An archetype ECS with a worker pool and deterministic command order.
- Box2D and Jolt behind ECS components, with character movers.
- Scenes and prefabs as text files, with variants and nesting.
- Tweens and timelines that animate any component field by path, with
  deterministic easing and events.
- An animation graph for skinned models: state machines, blend spaces, masked
  and additive layers, sync groups and events, with a live debugger in the
  editor.
- A scene editor for 2D and 3D scenes with undo, prefab editing and a render
  graph panel.
- A software audio mixer with buses, reverb and a compressor.
- Cameras with follow, look-ahead, confinement, shake and blends.
- Portable deterministic math, so a simulation gives the same bits on every
  machine.
- A profiler with a CPU and GPU overlay and JSON benchmark reports.
- 2D lights with soft shadows and normal maps, sprites, meshes, skeletal
  animation and GPU particles.
- A 3D post stack: temporal antialiasing, FSR2, SMAA, ambient occlusion,
  screen-space reflections and indirect light, SDFGI, volumetric fog, glow,
  depth of field, exposure and decals.
- Skinning with morph targets, joint attachments, IK, retargeting, clip
  libraries, and levels of detail for meshes and animation.
- GPU particles and trails in 3D, and asset streaming.
- Navigation meshes in 3D (Recast and Detour) and 2D, and steering agents with
  avoidance.
- Debug drawing, gamepads on macOS, Windows and Linux, and the `enginex init`
  command that writes a new game.

## Platforms and backends

| Platform | Default backend | Notes |
|---|---|---|
| macOS | Metal | Full support. |
| Windows | Direct3D 11 | XInput pads. No GPU timer or screenshots yet. |
| Linux | Vulkan | OpenGL 4.3 with `-Dbackend=gl`, for GPUs without Vulkan. Gamepads through evdev. |

See "Platforms" and "Graphics backends" for details. Consoles need sokol
backends that are under NDA.

## Requirements

- Zig 0.17.1.
- On Linux, the X11, Xi, Xcursor, Vulkan, GL and PulseAudio development
  packages.

Dependencies are in `build.zig.zon` and are fetched by `zig build`.

## Layout

```
build.zig           the build helper `addGame`, the examples, the tools and the benchmarks of this repository
enginex-build/      the build code: game.zig is the helper, test.zig adds every `test-*` and `check-*` step, examples.zig lists the examples, and the tools only the build runs
src/                the engine, root file src/enginex.zig
examples/           example games, each with its own assets/ folder (hero3d's is assets/3d)
  courier/          a 2D metroidvania
  hero3d/           a 3D action game
  anim3d/           a rigged character walking, running and jumping through an animation graph, and a second one with 163 joints and 52 face targets
  boids/            a flocking simulation on the ECS
  culling2d/        a big 2D world drawn through one, a zoomed and two cameras, with its rendered check and stress bench
  lights2d/         soft 2D lights, shadows, normal maps and masks, with their rendered check
  mesh2d/           2D meshes and the sprite trim, with their rendered check and fill bench
  nav2d/            2D navigation on a top down map with a door, its headless check, editor check, bench and fuzz
  particles2d/      2D GPU particles with their rendered check and fill bench
  physics3d/        a headless trace of Jolt bodies and characters
  skel2d/           a jointed 2D character played by an animation graph under a normal mapped light, with its rendered check
  split_demo/       one world drawn through two render graph outputs
  sprite2d/         the built-in sprites and lights, with their rendered check
  steering2d/       steering agents with avoidance, with its headless check and bench
assets/3d/          the art of hero3d, checks3d and the engine's 3D tests: models, props, decals, the font, the navmesh
checks/3d/          checks3d: the rendered 3D checks and benches, one program (`zig build checks3d -- --check=<name>`)
tools/              the `enginex` command line with its templates, the ECS benchmark, the
                    benchmark report comparer, the gamepad probe and the scripts the test steps run
third_party/        single-header C libraries
lint/, prek.toml    the lint scripts and the hooks that `just lint` runs
Justfile            `just lint` and `just test`
flake.nix           the Nix dev shell and the Linux sysroots
```

The engine folders under `src/` are `anim`, `camera2d`, `det`, `ecs`, `editor`,
`gamepad`, `material`, `nav2d`, `nav3d`, `particles`, `physics2d`, `physics3d`,
`platform`, `profiler`, `render3d`, `rendergraph`, `scene`, `shaders`,
`steering` and `testdata`. The files directly under `src/` are the app loop
(`app.zig`, `runner.zig`, `loop.zig`, `startup.zig`), the 2D layer (`gfx.zig`,
`sprite2d.zig`, `mesh2d.zig`, `lights2d.zig`, `particles2d.zig`, `skel2d.zig`,
`text.zig`, `debug.zig`), `audio.zig`, `input.zig`, `gamepad.zig`, `fileio.zig`,
`transform.zig`, `camera3d.zig`, the math (`math.zig`, `math3d.zig`,
`clock.zig`) and
`profile.zig`.

## Quick start

Run these from the repository root.

```sh
zig build courier                   # 2D metroidvania
zig build hero3d                    # 3D action game
zig build boids -- --count=50000    # flocking simulation
zig build physics3d                 # headless 3D physics trace
zig build split-demo                # two render graph outputs in one window
zig build sprite2d                  # built-in sprites and lights
zig build steering2d                # steering agents with avoidance
zig build nav2d                     # 2D navigation
zig build anim3d                    # a rigged character driven by an animation graph
zig build test                      # unit tests, example checks and autopilot runs
```

Arguments after `--` go to the example. `--help` lists the arguments of an
example, and an example with a README lists them there too. Debug is the default
build mode. Add `-Doptimize=ReleaseFast` for a
release build.

`zig build install-examples` installs every example to `zig-out/bin/`; `zig
build install` installs only
`enginex`. An example finds its
assets in `examples/<name>/assets`, the folder the build gave it, wherever you
run it from. `--assets=<dir>` overrides this.

Scenes, prefabs and the render graph are read from disk in Debug builds, so you
can edit them and restart. Release builds use copies embedded in the binary.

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

`src/rendergraph/` turns a `.zon` file into the frame pipeline. `gfx.zig`
runs it. The file lists layers, render targets and passes. Courier's file
(`examples/courier/render.zon`) has the background, the lit world (two targets),
lights,
composite, foreground, post, a four level glow chain, then the window and the
HUD.

```zig
.{
    .layers = .{ .{ .name = "bg" }, .{ .name = "world" }, .{ .name = "hud" } },
    .targets = .{
        .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } },                // rgba8, scale 1.0
        .{ .name = "glow", .format = .rgba16f, .scale = 0.5 },         // half size
    },
    .passes = .{
        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "bg", .space = .screen, .targets = .{"scene"} } } },
        .{ .name = "post", .kind = .{ .fullscreen = .{ .effect = "post", .target = "glow",
            .inputs = .{.{ .slot = "screen", .target = "scene" }} } } },
        .{ .name = "final", .kind = .{ .present = .{ .effect = "bloom_final", .layers = .{"hud"}, .inputs = ... } } },
    },
}
```

| Field | Meaning |
|---|---|
| `layers` | Names the game draws into. List order gives the bit in `Camera2D.mask`. `.per_output = true` gives each output its own canvas. |
| `targets` | `format` (`rgba8`, `rgba16f`, `rgba32f`, `r8`, `rg8`, `r16f`, `rg16f`), `scale` of the output size (default 1.0) or fixed `size = .{ w, h }`, optional `clear`, `samples` (1, 2, 4 or 8, default 1: see "Antialiasing"), `scaled` (follows the graph's `render_scale`, see "Render scale"). The graph has `render_scale` (default 1). |
| `canvas` pass | Draws a layer into 1 target, or 2 for the lit world (colour and lit mask). `space` is `.screen` or `.world` (the view of the output). |
| `lights` pass | Draws `ctx.gfx.lights` and `ctx.gfx.occluders` additively into a target. `soft = true` draws soft lights instead (see "2D lights and soft shadows"). |
| `fullscreen` pass | Runs an effect over a target. `inputs` bind targets to the effect's texture slots. `set` gives initial uniform values. `blend` overrides the effect's blend. |
| `present` pass | The last pass. Runs an effect onto the window, then draws `layers` in screen space. |

Rules the compiler checks, with the pass and field in the message: names exist,
effect slots are all bound, a pass does not sample its own target, a target is
written before it is read, and a pass that covers only part of a target
(canvas, lights, blending) needs a `clear` colour on a target it writes first.
Parse errors come from `std.zon` with file, line and column.

Games set values by name: `try ctx.gfx.setUniform("post.danger", 0.4)`, with
`"<pass name>.<field>"`. The value is a float, `Vec2`, `Color` or float array
and keeps until set again. An unknown name or a wrong size is an error.
Fields the engine fills (flip, time, texel size, camera) are not settable.

Built-in effects:

| Effect | Fields you can set |
|---|---|
| `composite` | `modulate` (canvas tint) |
| `post` | `vignette`, `grain`, `danger`, `darkness`, `hero_uv`, `fringe` |
| `bloom_down` | `texel`, `bright_pass` |
| `bloom_blur` | `dir` (a direction, divided by the input size) |
| `bloom_final` | `intensity` (glow strength) |
| `fxaa` | `subpix`, `edge_threshold`, `edge_threshold_min`, `search_steps` (see "Antialiasing") |
| `fog` | inline only, see below |

`Canvas.effect(id, params)` runs an inline effect over the canvas at that point
of the draw order, so it can sit between sprites. `Canvas.fog(.{...})` does this
for
the fog bands between background plates.

### Loading

The engine takes the graph through `app.Config.render_graph`:

```zig
.render_graph = .{
    .name = "render.zon",
    .embedded = @embedFile("render.zon"),        // same parser, same schema
    .path = "examples/courier/render.zon",     // Debug builds: load and watch this file
},
```

Debug builds read `path` first and fall back to the embedded copy. They read the
file once a second and compare its content. A file that fails to parse or
validate is logged and the old graph keeps running. Other builds use only the
embedded text. `--graph=<file>` replaces `path`. `--lockstep` turns the reload
off. Headless runs load and check the graph too, so `zig build test` fails on
a broken `render.zon`.

### Outputs

The passes run once for each `CameraBrain2D` output, with that output's view and
viewport. The camera's render hook hands them to `gfx`. Targets are sized from
the
output's pixels. A layer without `per_output` is recorded once and drawn by
every output. `View2D.mask` hides the canvas passes of layers whose bit is
off. `zig build split-demo` opens a window with two outputs.

### Backend

The graph compiles once (and again when the outputs change) into a flat list of
steps. No allocation happens per frame. Targets with the same size and format
share an image when their lifetimes do not overlap. Consecutive steps that draw
into the same targets without clearing share one GPU pass. Pipelines are built
when the graph is loaded. Each pass has a profiler zone `gfx.<pass name>`.

### Your own shader

1. Write `src/shaders/mine.glsl` with `@vs`, `@fs` and `@program`, and add
   `game.addShader(.{ .name = "mine", .source = "src/shaders/mine.glsl" })` to
   `build.zig`.
2. Name it in the options of `app.runGame`, with the names and slots from the
   generated module:

```zig
const shd = @import("shd_mine");
e.app.runGame(Game, init, .{ .name = "mygame", .effects = &.{.{
    .name = "mine",
    .kind = .fullscreen,
    .textures = &.{.{ .name = "src", .view = shd.VIEW_src }},
    .blocks = &.{.{ .stage = .fs, .slot = shd.UB_fs_params, .size = @sizeOf(shd.FsParams), .fields = &.{
        .{ .name = "strength", .offset = @offsetOf(shd.FsParams, "strength"), .count = 1, .default = .{ 0.5, 0, 0, 0 } },
    } }},
    .shader = shd.mineShaderDesc,
}} });
```

3. Use `.effect = "mine"` in a pass. A vertex shader with a `flip` block (as in
   `post.glsl`) should add `.{ .stage = .vs, .slot = 0, .size = 16, .fields =
   &.{.{ .name = "flip", .offset = 0, .count = 1, .kind = .flip }} }`.
   Field kinds `time`, `eye`, `per_texel` and `draw` ask the engine to fill the
   value.

A vertex shader that draws a mesh with the engine's `view_proj` writes depth in
the range 0 to 1. Add `@glsl_options fixup_clipspace` to it, so that OpenGL
(whose clip space is -1 to 1) stores the same depth as Metal and Vulkan. The
shadow maps, SSAO, SSR and SSIL all read that depth.

### Materials

A material is a `.material` file (ZON) that names a shader program and gives its
parameters. A pass says `.material = "materials/post.material"` instead of
`.effect`. The path is relative to the folder of the graph file. Courier's
`post`
pass is one (`examples/courier/materials/post.material`).

```zig
.{
    .shader = "post",                         // an @program of a .glsl file
    .layout = .fullscreen,                    // vertex layout: fullscreen, quad (pos + uv0) or static_mesh
    .blend = .none,                           // none, alpha, add, premul
    .sampler = .{ .filter = .linear, .wrap = .clamp },
    .textures = .{ .{ .slot = "noise", .path = "art/noise.png" } },   // a slot with no entry takes a pass input
    .params = .{
        .{ .name = "vignette", .value = .{0.5} },
        .{ .name = "hero_uv", .value = .{ 0.5, 0.6 } },
    },
}
```

The engine reads the shader's own source (`material/reflect.zig`, at comptime
for
the built-in shaders) for its uniform blocks, so every parameter is typed and
checked: a float, vec2, vec3 or vec4 member of a block, all of them given, no
unknown names, the right number of values. Mistakes come with `file:line:col`.
sokol-shdc's reflection lists blocks as vec4 arrays without member names, which
is why the parser reads the GLSL.

Hints are a trailing comment on the member in the GLSL: `// @color` (vec3 or
vec4, a colour picker in the panel) and `// @range 0 2` (a slider). Without a
hint a float is a drag box. Members called `sys_*` are filled by the engine and
are not parameters: `sys_time`, `sys_flip`, `sys_eye`, `sys_xform` (quad
layout),
`sys_camera` (a vec4 with the 3D camera's tan of the half field of view in x and
y, near and far)
and `sys_texel_<texture>` (1 / texture size).

The material model keeps the vertex layout apart from the shader file. `Layout`
has `fullscreen`, `quad` and `static_mesh` (skinned meshes use it too). `cull`
is a field of the file with a default of `.back`. A material becomes
an effect in the registry under its path, so
`ctx.gfx.setUniform("post.danger", x)`, `set`, targets and inputs work on it.
Pipelines are keyed by effect, blend and
destination, built when the graph loads; a material's values are one uniform
block per draw.

Load and reload: materials load with the graph, are watched like it, and the
embedded copies (`Source.materials`) serve shipping builds. A material that does
not check is rejected and the old one keeps running.

A mesh takes its material from `Mesh3D.material`, a `.material` of the `pbr`
program. Its
`base_color`, `metallic`, `roughness` and `normal_scale` multiply the factors of
the mesh's own glTF
material, and `emissive` is added to the file's; the file's textures stay. The
engine's own meshes,
`builtin:cube` and `builtin:ground`, have the neutral factors of glTF's
defaults, so a material on one of them means exactly what it says: metallic 1 is
metal,
`emissive` glows without a texture. A builtin mesh without a material draws as a
grey cube and as a
rough flagstone floor, which is its own look and not a material's.

### Shader hot reload

Editor builds only (`-Deditor=true`, the Debug default). The engine's shader
folder and the folders in `GraphSource.shader_dirs` are watched (content
compared
twice a second; `--lockstep` turns it off). A changed `.glsl` goes through
`sokol-shdc ... -f bare_yaml` for the language of the running backend only
(glsl410 on GL, hlsl5 on D3D11, metal_macos on Metal, spirv_vk on Vulkan, where
sokol takes
the SPIR-V as bytecode) into `shader_cache` in the
user data folder. The YAML and the source files it names become the same
`sg.ShaderDesc` the generated module has (`material/shdc.zig`), the GPU shader
is made, materials are checked again against the new reflection, and the
pipelines are rebuilt. On any error (shdc, the GPU, a material, a built-in
effect whose uniform layout changed) nothing changes, the message
`file:line:col: error: ...` goes to the Console and a toast, and the old shader
keeps running. Shipping builds compile none of this and keep the precompiled
shaders.

The tool is the host build that the sokol-shdc package brings (`bin/osx_arm64`,
`bin/osx`, `bin/linux`, `bin/linux_arm64`, `bin/win32`); `build.zig` picks the
one of the machine that builds and bakes its path in. `ENGINEX_SHDC=<path>`
overrides it. Compiling blocks the frame for about 0.2 s. Limits: a `.glsl` file
has at most 4 programs, 3 uniform blocks per program, and its uniforms sit
directly in `@vs`/`@fs`; a program that is new (no effect, no material) is
registered for materials to name.

### Antialiasing

Four options, each opt-in in the graph file. MSAA and FXAA work for 2D and 3D
games and temporal antialiasing for 3D. SMAA works for both. The build compiles
it when a graph file of the game has an smaa present pass (see "SMAA").

**MSAA.** A target with `.samples = 4` is multisampled. `canvas` and `scene3d`
passes draw into it;
`fullscreen` and `lights` passes cannot (a clear message names the pass and
target). The graph has no
explicit resolve. A multisampled colour target is resolved into a single-sample
image at the end of the
last pass that draws into it, and every pass that reads the target (`inputs`, a
`present` pass) sees
that image, so what a reader gets is always single-sample. When no pass reads
the target there is no
resolve. A pass that is switched off in the editor does not count as the last
one. Passes that draw
together must agree: the colour and depth of a mesh pass, and the targets of one
canvas pass, have the
same count, and the panel moves them together.

```zig
.targets = .{
    .{ .name = "depth", .format = .depth, .samples = 4, .clear = .{ 1, 0, 0, 0 } },
    .{ .name = "hdr", .format = .rgba16f, .samples = 4, .clear = .{ 0.05, 0.07, 0.11, 1 } },
    .{ .name = "ldr" },
},
```

Depth cannot be resolved (sokol has no depth resolve), so a multisampled `depth`
target is an
attachment only: the depth prepass and the mesh passes draw and test against it,
and no pass may read
it. A pass that needs to sample depth gets its own single-sample `depth` target,
written by a second
`depth_prepass`, instead of a copy of the multisampled one. Ambient occlusion is
the one pass that
samples scene depth (see "Ambient occlusion and fog"), so hero3d has both.
Shadow maps stay single-sample, and the graph refuses a count above 1 on them.

The count is lowered to what the backend supports: Metal and OpenGL are asked
(`supportsTextureSampleCount`, `GL_MAX_SAMPLES`), Vulkan reads the device
limits, and D3D11 is taken to
give 8. A format the backend cannot multisample falls back to 1. The Targets
list of the Render Graph
panel shows both numbers when they differ.

**FXAA.** The `fxaa` effect is FXAA 3.11 in the quality variant (Timothy Lottes'
algorithm, written
for this engine from the published description): luma edge detection, a
sub-pixel blend and a search
along the edge. It works on the final LDR image, so it sits after the tonemap
and before the HUD:
the tonemap is a `fullscreen` pass into an LDR target and `fxaa` is the
`present` pass that reads it
and draws the HUD layers on top, which stay sharp. Settings: `subpix` (0 to 1,
default 0.75),
`edge_threshold` (0.063 to 0.333, default 0.166), `edge_threshold_min` (default
0.0833) and
`search_steps` (1 to 12, default 12). `.enabled = false` on the pass switches it
off; the pass then
copies its input, so the window is never black. The Render Graph panel has a
switch for it.

```zig
.{ .name = "tonemap", .kind = .{ .fullscreen = .{ .material = "materials/tonemap.material", .inputs = .{.{ .slot = "hdr", .target = "hdr" }}, .target = "ldr" } } },
.{ .name = "fxaa", .kind = .{ .present = .{ .effect = "fxaa", .inputs = .{.{ .slot = "src", .target = "ldr" }}, .layers = .{"hud"} } } },
```

MSAA smooths the edges of geometry only; FXAA also smooths shader edges and
alpha cut-outs but
softens fine texture detail a little. Use both, either, or neither. The 3D init
template has 4x MSAA
and an FXAA pass that is off; the 2D template has FXAA on and no MSAA. A custom
effect gets the same
switch with `EffectDesc.bypass = true` and a uniform field of kind `enabled`.

**Temporal antialiasing (TAA), 3D.** It has three parts, all in the graph file.
A graph that leaves them out
renders without them: nothing is jittered, no velocity is drawn
and no history is kept.

1. A `velocity` stage (`scene3d`) draws the meshes of the camera into an
`rg16f` target, and clears and fills its
   own single-sample depth. A pixel holds its clip space position this frame
   minus the position of the same surface point
   last frame, halved, from the unjittered matrices. It covers camera motion and
   each mesh's own motion, skinned
   meshes included (the instance's last world matrix and the positions of the
   skin cache of the last frame).
   `PrevTransform3D` interpolates the pose
   that is drawn, and the velocity is between two drawn frames. The sky gets the
   motion of the camera turning.
   Masked (alpha cut-out) meshes write it too: the stage samples the base colour
   and drops the pixels the colour pass drops, static and skinned alike. A
   blended
   mesh writes its own velocity where its alpha is above one half and leaves the
   velocity of what is behind it elsewhere (particles and trails weight theirs
   by
   alpha instead; a mesh cannot, because the temporal pass reads one velocity
   per
   pixel, and a mostly clear surface is better reprojected with what shows
   through
   it). A blended mesh writes velocity only, no depth, so the stage's depth
   stays
   opaque and masked meshes; it is drawn only while the temporal pass is on.
   Masked meshes write depth and velocity (zero without the pass) whether or not
   the pass is on, so a graph whose ambient occlusion reads that depth sees
   leaves
   as solid either way. The alpha is the base colour
   texture times the material's factor; a custom effect that changes the alpha
   in its own shader is not followed. The stage can double as the depth
   prepass of ambient occlusion.
2. While an enabled pass with a history effect exists, the 3D renderer jitters
the projection of everything drawn into
   the scene targets (prepasses, opaque, sky, transparent) by a Halton (2, 3)
   position inside the pixel. Frame `n`
   takes position `n mod phases`, with 8 or 16 phases. Culling, shadows and
   light clusters use the plain matrices.
3. The `taa` material (`src/shaders/taa.glsl`) is a fullscreen pass with the
inputs `color` (the HDR scene), `velocity`
   and `depth` (from the velocity stage). It follows Karis, "High Quality
   Temporal Supersampling" (SIGGRAPH 2014),
   Salvi, "An Excursion in Temporal Supersampling" (GDC 2016) and Pedersen,
   "Temporal Reprojection Anti-Aliasing in INSIDE"
   (GDC 2016). The pass reprojects the last result with the velocity of the
   closest of the 3 x 3 depths around the pixel,
   filters it with a Catmull-Rom kernel, clips it to the mean plus or minus
   `variance_clip` standard deviations of the
   3 x 3 colours around the pixel (in YCoCg), and blends. `blend` is the share
   of the new frame (0.1); the history gets
   less weight where it differs from the pixel and in fast motion. A shader with
   a `sys_history` texture draws into two
   targets, its own and a second image of the same size that the engine owns,
   and reads what it wrote last frame.
   `sharpen` (0 to 1) undoes some of the softness on the output only, not in the
   history. A pixel never gets more than `1 + sharpen` times its unsharpened
   colour, so a bright emissive rim cannot overflow the HDR image.

```zig
.targets = .{
    .{ .name = "depth_vel", .format = .depth, .clear = .{ 1, 0, 0, 0 } },
    .{ .name = "velocity", .format = .rg16f, .clear = .{ 0, 0, 0, 0 } },
    .{ .name = "hdr", .format = .rgba16f, .clear = .{ 0.05, 0.07, 0.11, 1 } },
    .{ .name = "hdr_taa", .format = .rgba16f },
    // ... depth, ldr
},
.passes = .{
    // ... shadows, depth_prepass, ssao (reading depth_vel), opaque, sky, transparent
    .{ .name = "velocity", .kind = .{ .scene3d = .{ .stage = .velocity, .color = "velocity", .depth = "depth_vel" } } },
    .{ .name = "taa", .kind = .{ .fullscreen = .{ .material = "materials/taa.material", .inputs = .{
        .{ .slot = "color", .target = "hdr" }, .{ .slot = "velocity", .target = "velocity" }, .{ .slot = "depth", .target = "depth_vel" } }, .target = "hdr_taa" } } },
    .{ .name = "tonemap", .kind = .{ .fullscreen = .{ .material = "materials/tonemap.material", .inputs = .{.{ .slot = "hdr", .target = "hdr_taa" }}, .target = "ldr" } } },
    // ... present
},
```

```zig
// materials/taa.material
.{ .shader = "taa", .sampler = .{ .filter = .nearest }, .params = .{
    .{ .name = "blend", .value = .{0.1} }, .{ .name = "variance_clip", .value = .{1.0} },
    .{ .name = "sharpen", .value = .{0.25} }, .{ .name = "phases", .value = .{8} } } }
```

The pass sits in linear HDR, after the passes that draw the scene and before the
tonemap. The tonemap's exposure
and curve see the resolved image, and nothing after it sees the jitter. Colours
are compared and blended as
`c / (1 + luma(c))`, so a bright highlight cannot dominate a blend or a clip
whatever the exposure is. The history
is stored in linear HDR. Switching the pass off in the panel (or `.enabled =
false`) makes it copy `color`
and stops the jitter. The velocity stage keeps drawing its depth with zero
motion, so passes that read it do not
change. `phases = 1` jitters nothing, to look at the pass alone.

The history starts again (the pass shows the current frame once) when the graph,
the render scale or the target size
changes, when the pass is switched on, when the camera brain cuts
(`CameraBrain3D.cuts`), when the view moves more than
5 m or turns more than about 50 degrees in one frame, and when the game calls
`ctx.gfx.r3d.resetHistory()`. Lockstep
runs draw the same pictures every time: the jitter is the rendered frame count
modulo `phases`, and the history
follows from the frames before it.

The plan checks that the target of a history pass is a single-sample float
colour target with the size and format of
its `color` input, that `velocity` is an `rg16f` target a `velocity` stage
wrote, and that `depth` is a single-sample
depth target, all at the same `scale`. It accepts every antialiasing mix and
warns about two (`gfx: warning: ...` in
the log and in the Render Graph panel).

| Mix | Advice |
|---|---|
| TAA alone (no MSAA, FXAA off) | Recommended. The temporal pass antialiases geometry, alpha cut-outs and shading. |
| TAA and MSAA | Works, because the pass reads the resolved image, but both cost. Warned. |
| TAA and FXAA | Warned. FXAA blurs what TAA resolved. |
| MSAA 4x alone | hero3d's default. Sharp, no ghosting, leaves shader and alpha-test aliasing. |
| Render scale above 1 | Supersampling without TAA. With TAA the jitter samples a finer grid. |

Not done: motion blur. Temporal upscaling is FSR2 and the morphological filter
is SMAA, below.

### Render scale

`render_scale` on the graph and `.scaled = true` on a target: the target is
`scale` times `render_scale` times the
size of the output. The scene targets set it (colour, depth, velocity,
occlusion, the tonemapped image). The targets
that hold the final image and the HUD do not, so the HUD and every 2D layer stay
at window resolution. Above 1 the
scene is drawn larger (supersampling), below 1 smaller. The range is 0.25 to 4
and a graph at 1 is unchanged. The
Render Graph panel has a slider (in its Quality section, see "Quality settings")
that changes it live, in steps of 0.05 because
each step makes the scene targets again.

The `resample` material (a `fullscreen` pass after the tonemap, on the LDR
image) brings the scene back to the
window's size:

- A source larger than the output gets a Lanczos 2 filter stretched by the size
  ratio (up to 3), so every source texel counts.
- A source equal or smaller gets a bilinear read with `sharpen` (0 to 1), a
  contrast adaptive sharpen written from
  the published description of AMD's FidelityFX CAS. It sharpens flat areas more
  than strong edges and does not overshoot.
- When switched off, the pass copies its input bilinearly, so the window is
  never black.

```zig
.render_scale = 1.5,
.targets = .{
    .{ .name = "depth", .format = .depth, .scaled = true, .clear = .{ 1, 0, 0, 0 } },
    .{ .name = "hdr", .format = .rgba16f, .scaled = true, .clear = .{ 0.05, 0.07, 0.11, 1 } },
    .{ .name = "ldr_scene", .scaled = true },      // the tonemap's output, 1.5 x the window
    .{ .name = "ldr" },                            // window sized: resample's output, read by FXAA and the HUD
},
.passes = .{
    // ... scene, tonemap into ldr_scene
    .{ .name = "resample", .kind = .{ .fullscreen = .{ .material = "materials/resample.material", .inputs = .{.{ .slot = "src", .target = "ldr_scene" }}, .target = "ldr" } } },
    // ... present (fxaa reading ldr, layers = .{"hud"})
},
```

The tonemap runs before the filter, so the filter averages display values, not
HDR ones. Shadow maps and light clusters
keep their sizes. The 3D init template has no render scale and no TAA, and keeps
4x MSAA with FXAA off.

`test-checks3d-taa` has both: its graph is `checks/3d/checks3d.zon` plus
`ctx.gfx.addToGraph(.taa)`, `.render_scale` and
`.velocity_view`. The velocity pass of `addToGraph(.taa)` takes the place of the
graph's single-sample depth prepass (the
one of the ambient occlusion) and draws that depth, so the scene is not drawn a
second time for it. `addToGraph(.velocity_view)`
adds a debug pass after the last image that shows the velocity target instead of
the picture.

### FSR2 upscaling

AMD FidelityFX Super Resolution 2.2.1 renders the 3D scene at a lower
resolution and upscales it to the output's size from several jittered frames.
It works on the HDR scene, before the tonemap, and ends with RCAS sharpening.
A game opts in with an `fsr2` pass; a graph without one is unchanged. It needs a
velocity stage like TAA, and a perspective camera.

```zig
.render_scale = 0.5,                         // or `quality` below
.targets = .{
    .{ .name = "depth_vel", .format = .depth, .scaled = true, .clear = .{ 1, 0, 0, 0 } },
    .{ .name = "velocity", .format = .rg16f, .scaled = true, .clear = .{ 0, 0, 0, 0 } },
    .{ .name = "hdr", .format = .rgba16f, .scaled = true, .clear = .{ 0.05, 0.07, 0.11, 1 } },
    .{ .name = "hdr_up", .format = .rgba16f },  // window sized: what FSR2 writes
    .{ .name = "ldr" },
},
.passes = .{
    // ... shadows, a `velocity` stage into velocity and depth_vel, the lit scene into hdr
    .{ .name = "fsr2", .kind = .{ .fullscreen = .{
        .effect = "fsr2",
        .inputs = .{ .{ .slot = "color", .target = "hdr" }, .{ .slot = "velocity", .target = "velocity" }, .{ .slot = "depth", .target = "depth_vel" } },
        .target = "hdr_up",
        .set = .{ .{ .name = "sharpness", .value = .{0.5} }, .{ .name = "quality", .value = .{1} } },
    } } },
    .{ .name = "tonemap", .kind = .{ .fullscreen = .{ .material = "materials/tonemap.material", .inputs = .{.{ .slot = "hdr", .target = "hdr_up" }}, .target = "ldr" } } },
    // ... present
},
```

- `quality` picks the resolution the scene targets get, as FSR2 names them: 1
  Quality (1.5x fewer pixels per axis), 2 Balanced (1.7x), 3 Performance (2x), 4
  Ultra Performance (3x). It replaces the graph's `render_scale`, and the Render
  Graph panel shows that. 0 (the default) leaves the size to `render_scale`.
- `sharpness` is 0 to 1, as in FSR2's `sharpness`. 0 passes the image through
  RCAS unchanged; FSR2 itself then skips RCAS, which the engine does not.
- The pass writes an `rgba16f` target that is a storage image, at the size of
  the
  output or larger than its `color` input; it only upscales. `color`, `velocity`
  and `depth` must have the same size. The depth is the single-sample depth of
  the
  velocity stage, and the velocity is converted from the engine's convention.
  The plan rejects a colour that is not a float format, a velocity that no
  `velocity` stage wrote, a multisampled depth and sizes that do not fit, each
  with a message naming the pass and the target.
- The projection is jittered with FSR2's sequence (Halton 2, 3 in render pixels,
  `8 * ratio^2` phases). History starts again like TAA's: a new size, a camera
  cut, `ctx.gfx.r3d.resetHistory()`. Exposure is FSR2's automatic one.
- Switched off, or in the editor's Scene view, the pass copies `color`
  bilinearly
  to the size of the target. Not done: reactive and transparency masks (a
  transparent surface takes the motion of what is behind it), half precision,
  dynamic resolution, orthographic cameras (the pass copies).

FSR2 runs as six compute passes (luminance pyramid, reconstruction and dilation,
depth clip, lock, accumulation and RCAS). Direct3D 11 is checked to compile
only (`check-cross`).

The shaders are AMD's, from the `fsr2` package: a lazy dependency on the
`talhaHavadar/FidelityFX-FSR2` fork (v2.2.1, MIT), fetched by 3D and `both`
projects only. The fork adds sokol-shdc wrappers around AMD's headers and a
package manifest; it changes AMD's files in two `#include` lines. The engine
does not use the C++ runtime; `src/render3d/fsr2.zig` follows `ffx_fsr2.cpp`
(resources, constants, dispatch sizes). The formats sokol can bind as storage
images are fewer than FSR2 uses, so some images are `r32f` or `rgba16f` where
the
runtime has `r16f` or `rg8`, and the atomic counters are storage buffers.

`test-checks3d-fsr2` has it: `checks/3d/checks3d.zon` plus
`ctx.gfx.addToGraph(.fsr2)`, at a render scale of exactly 0.5 (the
check sets it with the graph host; the quality modes of `setUpscaler` are 1.5x
to 3x). Like TAA, FSR2 shares the
velocity pass's depth with the ambient occlusion.

### SMAA

SMAA 1x (Jimenez, Echevarria, Sousa, Masia and Gutierrez, "SMAA: Enhanced
Subpixel
Morphological Antialiasing") smooths edges from the shape of the aliased edges
in the final LDR image. It keeps thin lines and texture detail that FXAA
softens, and it costs three small passes. It works in 2D and 3D games alike. A
game opts in
with the `smaa` effect as its `present` pass, where FXAA sits; a graph without
it is
unchanged. SMAA reads the final `rgba8` image of the graph, the same image FXAA
reads, so a
2D graph points `src` at the target its `canvas` passes draw into.

**The build decides.** SMAA costs a package fetch (1.4 MB), a sokol-shdc run and
a C array
of 179 KB, so a game that does not use it builds none of it and never fetches
the `smaa`
package. With `GameOptions.smaa` left at null, `addGame` reads the `.zon` files
under the
game's `project_dir` and `assets` (every folder below, but not the ones that
start with a dot,
`zig-pkg`, `zig-out` or `node_modules`) and compiles SMAA when a render graph
has a pass
`.kind = .{ .present = .{ .effect = "smaa", ... } }`. A render graph is a `.zon`
file with a
`passes` list; the files are parsed, so an smaa in a comment, a name or a note
does not count.
The files and folders are registered with the build, so adding or removing the
pass is seen on
the next `zig build`. `.smaa = true` and `.smaa = false` override the scan, for
a graph kept
outside both folders.

A build without SMAA still knows the `smaa` effect, as a stand-in that copies
its `src` input.
A graph with the pass loads, "Add to graph" and `ctx.gfx.setAntialiasing(.{
.smaa =
.high })` work, and
the plan warns "SMAA is not in this build: rebuild to use it" while the pass is
on (the Render Graph
panel shows it with the other notes). Saving the graph keeps the pass, so the
next `zig build` finds
it and compiles SMAA.

```zig
.{ .name = "tonemap", .kind = .{ .fullscreen = .{ .material = "materials/tonemap.material", .inputs = .{.{ .slot = "hdr", .target = "hdr" }}, .target = "ldr" } } },
.{ .name = "smaa", .kind = .{ .present = .{ .effect = "smaa", .inputs = .{.{ .slot = "src", .target = "ldr" }}, .layers = .{"hud"}, .set = .{.{ .name = "preset", .value = .{3} }} } } },
```

- `preset` is 0 low, 1 medium, 2 high (the default) or 3 ultra, the
  `SMAA_PRESET_*`
  values: the search length along an edge (4, 8, 16, 32 pixels), and for high
  and
  ultra the diagonal search (8, 16) and the rounding of corners. The Render
  Graph
  panel shows a list.
- `edge_threshold` is the contrast that makes an edge, 0 to 0.5. 0 takes the
  preset's (0.15, 0.1, 0.1, 0.05); a higher value finds fewer edges.
- `.enabled = false`, or the panel's switch, makes the pass copy its input.
- One `present` pass draws three images' worth of work: luma edge detection into
  an
  `rg8` image, blending weights from it and the area and search textures into an
  `rgba8` image, and the neighborhood blend into the window with the layers on
  top,
  which stay sharp. The two images and the lookup textures belong to the engine,
  so
  the graph names only `src`. The plan rejects what the pass cannot work on,
  each
  with a message that names the pass and the target: a multisampled `src`, a
  format other than `rgba8`, a size other than the output's, a `weights` input,
  and
  the effect as a `fullscreen` pass.
- SMAA with FXAA (a `fullscreen` pass of the `fxaa` effect) or after temporal
  antialiasing or FSR2 is allowed and warned about (`gfx: warning: ...` in the
  log
  and in the panel): each blurs what the other resolved.
- Not done: SMAA T2x, S2x and 4x, predication and the colour and depth edge
  detection. They need a velocity, a multisampled image or another input.

The shaders and the lookup textures are Jimenez et al.'s, from the `smaa`
package: a
lazy dependency on the `talhaHavadar/smaa` fork of `iryoku/smaa` (MIT), fetched
only
by a game whose graph files use it (see above). The fork adds a sokol-shdc
wrapper, `sokol/smaa.glsl`, that
includes `SMAA.hlsl` unchanged, and a package manifest. The engine reads
`AreaTex.h` and `SearchTex.h` from the package at build time and uploads them
once
as an `rg8` 160 x 560 and an `r8` 64 x 16 image. The wrapper compiles the three
programs for Metal, OpenGL, Vulkan and Direct3D 11; the last is checked to
compile only (`check-cross`).

`test-checks3d-smaa` has it: `checks/3d/checks3d.zon` plus
`ctx.gfx.addToGraph(.smaa)` (no graph file of checks3d names SMAA, so its build
sets
`.smaa = true`). When the graph's FXAA present pass is off,
SMAA takes its place: no copy pass and no `ldr_fxaa` target stay. A graph that
wants both calls `addToGraph(.fxaa)` and `addToGraph(.smaa)` in either order:
FXAA, on, goes in front of SMAA. `checks/3d/radiance.zon` (no tonemap, no
occlusion, one sample, so that a shot
holds the radiance the shaders wrote) is a graph with fewer passes, which
`addToGraph` cannot make. mesh2d is a 2D game whose
`smaa.zon` makes its build take SMAA in: `zig build mesh2d -- --smaa` draws
turned rectangles through it.

### Roughness limiter

A highlight narrower than a pixel flickers when the camera moves: a detailed
normal map or a thin curved
surface turns the normal quickly from one pixel to the next, and the sun's glint
lands on a pixel centre in
one frame and between two in the next. The roughness limiter (specular
antialiasing, after Tokuyoshi and
Kaplanyan) widens the highlight where the normal changes fast: the squared
roughness of a pixel grows by
`2 * amount * (|dN/dx|^2 + |dN/dy|^2)`, at most by `limit`, where `N` is the
shading normal after the normal
map and the derivatives are the pixel quad's. A flat surface, or a smooth one
that curves slowly, has no
change in its normal and keeps its roughness. It costs a few instructions per
pixel in the mesh passes. The built-in `pbr` programs have a second compile
with the limiter in it (`pbr_limiter`, from the same source), which the mesh
passes use while the switch is on;
with it off they use the program a build without the limiter has, so nothing
changes. A shader of your own does
not get it, and neither does the G-buffer that reflections read the roughness
cutoff from.

It is a setting of the renderer and not of a scene, so it is in
`ctx.gfx.r3d.settings` (the same struct as `volfog_grid`), not in the
`Environment` component, and a scene without an `Environment` has it too. Each
run has its own `ctx.gfx.r3d`, with the settings and the counters of its frames
(`stats`).

| Field | Default | Meaning |
|---|---|---|
| `roughness_limiter` | `true` | Switches it on. Off draws exactly what a build without it draws. |
| `roughness_limiter_amount` | `0.25` | 0 to 4. How much the variance of the normal widens the highlight. |
| `roughness_limiter_limit` | `0.18` | 0 to 1. The most the squared roughness grows by (a roughness of 0.04 rises to 0.43 at most). |

It is on by default. Switch it off at start up
(`ctx.gfx.r3d.settings.roughness_limiter = false;`). It leaves a mirror-smooth
flat surface alone, softens the sparkle of a rippled shiny floor, and also makes
a rippled surface glossier (the widened highlight covers more pixels), so a
floor made for sparkle looks different with it on.
`ctx.gfx.r3d.settings.roughness_limiter_amount` (0.25) and
`roughness_limiter_limit` (0.18) tune it.

### Quality settings

A game or a settings menu picks the antialiasing and the upscaling by name, in
one call each. The
calls change the passes, targets and constants of the running graph, so nobody
edits a pass list.

```zig
try ctx.gfx.setAntialiasing(.{ .smaa = .high });        // none, fxaa, smaa, msaa (2, 4, 8), taa
try ctx.gfx.setUpscaler(.{ .fsr2 = .balanced });        // off, render_scale (f32), fsr2
try ctx.gfx.setUpscaler(.off);                          // native resolution: render scale 1, FSR2 off
if (ctx.gfx.antialiasingAvailability(.taa)) |why| log(why); // null when the mode can be set now
const now = ctx.gfx.antialiasing();                     // what the graph does
_ = ctx.gfx.setUpscalerSharpness(0.4);                  // FSR2's sharpness, or the render scale's sharpen
_ = ctx.gfx.setPassEnabled("fxaa", true);               // any pass by name; passEnabled(name) reads it
try ctx.gfx.setStage(.ssr, true);                       // a 3D effect: volumetric_fog, sdfgi, particles, ssr, ssil, glow, dof, exposure
if (ctx.gfx.stageAvailability(.ssr)) |why| log(why);    // null when the stage is in the graph
const reflects = ctx.gfx.stageEnabled(.ssr);
```

A 3D effect has one switch, its stage in the graph: `ctx.gfx.setStage`, or the
effect's checkbox in the Render
Graph panel's Quality section. The scene's `Environment` and the cameras hold
the effect's parameters and
no switch of their own, so a stage that is on shows the effect in every scene
with an `Environment`.

A mode the graph cannot express (the passes are missing) or the device cannot
run (MSAA above what
the device multisamples) fails with `error.Unavailable`. The reason is in
`ctx.gfx.antialiasingAvailability(mode)` or
`ctx.gfx.upscalerAvailability(mode)`, for
example "this
graph has no velocity stage: add TAA/FSR2 to the graph first". Nothing falls
back to another mode. The last call wins when two modes do not go together:

| Call | Switches off |
|---|---|
| `setAntialiasing(.taa)` | FXAA, SMAA, MSAA of the scene colour, FSR2 |
| `setAntialiasing(.fxaa)` | SMAA, TAA, MSAA of the scene colour, FSR2 |
| `setAntialiasing(.smaa)` | FXAA, TAA, MSAA of the scene colour, FSR2 |
| `setAntialiasing(.msaa)` | FXAA, SMAA, TAA, FSR2 |
| `setAntialiasing(.none)` | FXAA, SMAA, TAA, MSAA of the scene colour |
| `setUpscaler(.fsr2)` | FXAA, SMAA, TAA, MSAA of the scene colour, render scale |
| `setUpscaler(.render_scale)` | FSR2 |
| `setUpscaler(.off)` | FSR2, render scale (back to 1) |

FSR2 and TAA resolve the image themselves, so a filter or MSAA on top would
soften or repeat it.
Whatever switches FSR2 off restores the native resolution: the `.off` upscaler
is render scale 1 and
the FSR2 pass off, not a small image stretched. `ctx.gfx.antialiasing()` returns
the
first of TAA,
SMAA, FXAA, MSAA that is on; FSR2 shows in `ctx.gfx.upscaler()`. `.render_scale`
at
1 reads back as `.off`.

**Add to graph.** `ctx.gfx.addToGraph(feature)`
(`rendergraph.quality.addToGraph` on
a host) puts into a
graph what a mode needs, plans it and marks the graph unsaved. The new passes
are off, so the picture
does not change until a mode is set (`.fxaa` is the exception: it switches FXAA
on). Passes that need a material the project does not have (`taa`,
`resample`) get the engine's default material, which Save writes next to the
graph.

| Feature | What it adds |
|---|---|
| `.taa` | The `velocity` stage with an `rg16f` target, a `taa` pass and its `hdr_taa` target before the tonemap (before FSR2 when the graph has it), `scaled` on every scene target written before the tonemap. The velocity stage takes the place of the graph's single-sample depth prepass (the ambient occlusion's) and draws that depth, so the scene is drawn once for both; a graph without one gets a `depth_vel` target |
| `.velocity_view` | The same velocity stage, and a `velocity_view` pass after the last image the final present pass reads, off: it draws the velocity target over that image while it is on (see `checks/3d/materials/velocity_view.material`) |
| `.fsr2` | The same velocity stage and scaling, an `fsr2` pass and a window sized `hdr_up` before the tonemap. The tonemap then writes a window sized target |
| `.render_scale` | `scaled` on the scene targets, a `resample` pass after the tonemap, and the tonemap writes a scaled `ldr_scene` (window sized when the graph has FSR2) |
| `.volumetric_fog` | The `volumetric_fog` stage, off, before the opaque pass, reading the shadow maps the graph has (see "Volumetric fog") |
| `.ssr` | The `ssr` stage, off, in front of the first pass that reads the scene colour after the meshes (the temporal pass, or the tonemap), and an `hdr_ssr` target that pass reads in place of the scene. It follows the render scale (see "Screen-space reflections") |
| `.ssil` | The `ssil` stage, off, in front of the opaque pass, a new `ssil` target that the opaque pass reads, and a single-sample depth for the stage: the graph's own, from a depth prepass or the velocity stage at the size of the scene, else a `depth_ssil` target with its own prepass (switched with the stage). It follows the render scale (see "Screen-space indirect lighting") |
| `.sdfgi` | The `sdfgi` stage, off, in front of the opaque pass (see "SDFGI") |
| `.glow` | The `glow` stage, off, in front of the tonemap and after the temporal pass or FSR2 and the reflections (the temporal pass goes in front of it whichever was added first), and an `hdr_glow` target the tonemap reads in place of the scene. It follows the size of what it reads and needs no compute shaders (see "Glow") |
| `.dof` | The `dof` stage, off, after the temporal pass or FSR2 and in front of the exposure stage, the glow stage or the tonemap, an `hdr_dof` target that pass reads in place of the scene, and a single-sample depth for the stage: the graph's own, from a depth prepass or the velocity stage at the size of the scene, else a `depth_dof` target with its own prepass (switched with the stage). It follows the size of what it reads (see "Depth of field") |
| `.exposure` | The `exposure` stage, off, in front of the glow stage (or the tonemap) and after the temporal pass or FSR2, the reflections and the depth of field (the temporal pass goes in front of it whichever was added first), and an `hdr_exposed` target that pass reads in place of the scene. It follows the size of what it reads and needs no compute shaders (see "Exposure and auto exposure") |
| `.particles` | The `particles` stage, off, after the last mesh pass that draws into the scene colour (see "GPU particles") |
| `.smaa`, `.fxaa` | `.fxaa` switches FXAA on and leaves the other modes alone (`setAntialiasing` switches it off again). The last pass, a present pass, becomes a fullscreen pass (same effect, inputs, settings and blend) into a new `rgba8` target of the output's size, and the new effect is the present pass reading it as `src`, with the old pass's layers (the HUD). The target starts black when the old pass blends. Adding FXAA to a graph that has SMAA puts FXAA in front of it the same way. Adding SMAA to a graph whose FXAA present pass is off replaces that pass: no copy pass and no extra target stay; an FXAA pass that is on stays as the copy in front of SMAA. FXAA and SMAA added in either order give the same graph: FXAA on in front of SMAA. The picture is the same bytes until a mode is set |

A graph is refused, with the reason in `host.diag` and the graph unchanged, when
it lacks the shape the
patch needs: a `scene3d` pass with stage `opaque_pass` into a colour and a depth
target followed by a
fullscreen pass (the tonemap) that reads that colour and writes an `rgba8`
target for `.taa`, `.fsr2`
and `.render_scale`, or a last pass that is a present pass of an effect that can
also run as a fullscreen pass
(not SMAA, FSR2 or a temporal pass) for `.fxaa` and `.smaa`. A 2D project
refuses everything but FXAA and SMAA.

**Saving.** Everything the calls above change at run time (the sample count of
the targets, the render scale, whether a pass is on, the
constants set on a pass) is one value, `rendergraph.settings.Settings`:
`host.captureSettings(arena)` reads it, `host.applySettings(s)`
puts it over the running graph by target and pass name (a name the graph lacks
is skipped), and `s.text(gpa)` and
`Settings.parse(gpa, arena, source)` turn it into `.zon` and back, for example
`.{ .render_scale = 0.75, .targets = .{ .{ .name = "hdr", .samples = 2 } },
.passes = .{ .{ .name = "ssao", .enabled = false } } }`. The editor's Save graph
writes these values into the graph file and changes nothing else in it.
Passes that game code puts in with `ctx.gfx.addToGraph` are not edits of the
file.
The first time game code adds something, the host keeps a
second copy of the graph, the file's (`host.file_graph`); Add to graph in the
panel goes into both copies, game code's only into the running one.
Save writes the file's copy with the current settings on top: no pass, target or
material that game code added, and every edit of the panel,
made before or after.

The Render Graph panel starts with a Quality section that calls the same
functions. Its Antialiasing
and Upscaling lists grey out what the graph or the device cannot do, with the
reason as a tooltip, and
a mode that only needs passes has an Add to graph button. The render scale
slider shows for the render
scale upscaler, sharpness for FSR2 or the resample pass, and the notes of the
plan under them. The
Volumetric fog, Screen-space reflections, Screen-space indirect lighting, SDFGI,
Depth of field and Glow checkboxes switch those stages, greyed with the reason
when the
graph lacks the stage (with an Add to graph button) or the device cannot run it.
A 2D
game's list has None and FXAA, and the four SMAA presets, with an Add to graph
button when the graph has no such pass. checks3d checks all of it at run time
with `test-checks3d-quality`.

### Render graph file

`render.zon` is written by the editor in one canonical layout
(`rendergraph/writer.zig`): a file that was saved reads back to the same bytes.
Comments do not survive, so documentation is data: `.note` on the file, a target
or a pass. A pass has `.enabled = false` to skip its drawing. Fields equal to
their default are left out. `zig build courier -- --graph-fmt=<file>` rewrites a
file in that
layout, `--graph-check=<file>` fails when it is not (`zig build test` checks
`examples/courier/render.zon`).

## 2D lights and soft shadows

`enginex.lights2d` lights any 2D game: point and directional lights, shadows
from occluder
polygons that soften with the size of the light, normal mapped sprites and light
masks. A game
opts in with `soft = true` on its `lights` pass. Without it the pass draws the
classic lights
(a linear falloff, hard shadows from `ctx.gfx.occluders` rects) and nothing
below
runs. A 3D-only game has no `lights` pass and pays nothing.

```zig
.{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{ "albedo", "lit" } } } },
.{ .name = "normals", .kind = .{ .canvas = .{ .layer = "normals", .targets = .{"normal"} } } },
.{ .name = "lights", .kind = .{ .lights = .{ .target = "light", .soft = true, .lit = "lit", .normal = "normal" } } },
```

`lit` is the second target of the lit world pass: a soft pass reads the light
mask of each pixel
from it. `normal` is an `rgba8` target cleared to `.{ 0.5, 0.5, 1, 0 }` that
holds the normal
maps. Both are optional. `examples/lights2d` is a whole graph, and `zig build
test-lights2d`
(window and GPU) measures it.

A `specular` target (`rgba8`, cleared to zero, drawn by a canvas pass of the
`speculars` layer, named in the
lights pass as `.specular = "specular"`) adds highlights.
`Sprite2D.specular_texture` is read with the sprite's
region and flips; its rgb times `specular_color` is the colour of the highlight
and `specular_shininess` (1 to 255)
the exponent of `max(N.H, 0)`, with H halfway between the direction to the light
and the viewer. The height of
the light (`PointLight2D.height`, `DirectionalLight2D.height`) sets how strongly
normals show. A sprite without a
specular map has no highlight, and where it is opaque it overwrites the normal
with a flat one and the specular with
none, so each pixel is lit by the topmost sprite. `Mesh2D` and `Skeleton2D` take
`specular_art`, `specular_color`
and `specular_shininess` the same way, and `lights2d.drawSprite`, `drawQuad` and
`drawMesh` take a `speculars` canvas.
A graph without the target logs one line naming what to add. `examples/sprite2d`
has the graph and
`zig build test-sprite2d` measures it.

Components, each with `Transform2D` (and a `GlobalTransform2D`, which the
transform systems add).
`lights2d.install(&world)` adds a render hook that turns them into this frame's
lights and occluders, and
`sprite2d.install` and `skel2d.install` call it (see "2D sprites"); a game that
does not use ECS fills `ctx.gfx.lights` and `ctx.gfx.occluders` and calls
`ctx.gfx.addOccluder` itself.

| Component | Fields (default) |
|---|---|
| `PointLight2D` | `color` (white), `intensity` (1), `range` (128 px), `height` (0), `falloff` (1, linear), `offset`, `enabled`, `cast_shadows` (false), `shadow_color` (black, alpha = darkness), `shadow_filter` (`.pcf13`; `.none`, `.pcf5`), `shadow_filter_smooth` (0 px), `size` (0 px), `light_mask` (255), `shadow_mask` (1) |
| `DirectionalLight2D` | `color`, `intensity`, `height`, `enabled`, `max_distance` (2000 px), the shadow fields above, `size_deg` (0), `light_mask`, `shadow_mask`. The entity's rotation is the direction: 0 shines towards +y. |
| `LightOccluder2D` | `polygon` (local points), `closed` (true), `shadow_layers` (1) |
| `CanvasModulate` | `color`, `pass` ("composite"): the ambient tint, written into `<pass>.modulate` |

How a pixel is lit: `colour * intensity * falloff * facing * shadow`.

- `facing` is 1 for a sprite without a normal map and `max(N.L, 0)` with one,
  with
  `L = normalize(to_light_xy, height)`. A normal map is red = +x, green = up the
  screen, blue =
  out of the screen. With `height` 0 a light gives a flat normal no light at
  all, so raise it.
- Draw a sprite with `lights2d.drawSprite(world, normals, .{ .diffuse, .normal
  }, rect, tint, light_layers)`,
  which draws the colour into the lit world canvas and the normal map into the
  normals canvas.
  `light_layers` sets `Canvas.light_layers`: bits 0 to 7 that a light's
  `light_mask` is tested against (0 is
  every light). Light masks are 8 bits wide because the lit target is an `rgba8`
  image.
- An occluder blocks a light when `shadow_layers & shadow_mask != 0`. A shadow
  is the nearest
  occluder edge along each ray, kept in a map per light: 2048 columns for a
  range of 512 px or
  more, 1024 from 192 px, else 512 (up to 32 shadow casting lights, 1024 edges
  within the range
  of each). A second image holds the smallest and largest depth of 1 to 32
  columns from each
  texel, so a pixel decides lit, blocked or in the penumbra from a few fetches,
  and counts
  the lit columns of a penumbra window exactly by following the levels down to
  the edge.
- `size` is the radius of the light in px (degrees for a directional light). The
  penumbra
  half-width at a pixel is `size * (receiver - blocker) / blocker` (`tan(size) *
  (receiver -
  blocker)` for a directional light) plus `shadow_filter_smooth`, so a shadow is
  sharp at the foot of
  its occluder and widens away from it. `blocker` is the nearest occluder in a
  window around
  the pixel. The filter counts every map column across the penumbra, so there
  are no steps;
  `.pcf5` and `.pcf13` give the same filter and `.none` a hard edge. With `size`
  0 the edge
  is as wide as a map column.
- A directional light's shadow map covers the view of the first output (its
  camera), plus 5 %.
- `lights2d.shadow_bias` (1.5 px) keeps a surface from shadowing itself where it
  meets the
  polygon.
- The editor's context preview lights are not shadowed by soft lights.

## 2D sprites

`enginex.sprite2d` draws sprites and 2D lights from scene files, with no drawing
code in the game.
The components are built in: every game registers them. A game opts in by
calling `sprite2d.install` on its
world; the engine then draws the world every frame, before the game's render
callback. A game that does
not is not affected.

```zig
camera2d.install(&world, .{});
e.sprite2d.install(&world);   // the render hooks draw the world; the game's render callback keeps its HUD
```

The scene file then holds the sprite and the light:

```zig
.{ .id = 2, .name = "crate", .components = .{
    .Transform2D = .{ .pos = .{ -120, 40 }, .scale = .{ 3, 3 } },
    .Sprite2D = .{ .texture = "art/crate.png", .normal_texture = "art/crate_n.png" },
} },
.{ .id = 3, .name = "lamp", .components = .{
    .Transform2D = .{ .pos = .{ 140, -90 } },
    .PointLight2D = .{ .range = 640, .height = 110 },
} },
```

`sprite2d.components` is `Sprite2D` and `Parallax2D`, and `lights2d.components`
is `PointLight2D`, `DirectionalLight2D`,
`LightOccluder2D` and `CanvasModulate`. A game that has its own `Sprite`
component can register both. The render hook of `sprite2d.install` runs after
the one of `lights2d.install`, which gathers the lights,
occluders and canvas modulate, and records every `Sprite2D` into the canvas of
its layer.

| Field | Default | Meaning |
|---|---|---|
| `texture` | empty | Image path under the asset root. An empty path draws nothing. |
| `region` | `.{ 0, 0, 0, 0 }` | Part of the texture in texels (x, y, w, h). No area is the whole texture. A sprite animator sets it per frame. |
| `pivot` | `.{ 0, 0 }` | The texel of the region that sits at the entity's position, in texels from the centre of the region, y down: `.{ 0, h / 2 }` is the middle of the bottom edge of a region h texels high, `.{ -w / 2, -h / 2 }` the top left corner. It scales with the entity. A flip mirrors it with the texels (`flip_x` negates `pivot.x`, `flip_y` negates `pivot.y`), so the same point of the image stays at the entity. |
| `flip_x`, `flip_y` | false | Mirror the texels inside the sprite's rectangle. |
| `modulate` | white | Tint. |
| `z` | 0 | Draw order inside the layer, higher in front. Sprites with the same `z` draw in the order of the scene: by scene id, then the entities without one in the order they were made. |
| `layer` | `"world"` | The canvas layer that draws the sprite. |
| `normal_layer` | `"normals"` | The layer that draws the normal map. |
| `normal_texture` | empty | Normal map with the size of `texture`. It is read with the same region and flips as `texture`, with its x mirrored for `flip_x` and its y for `flip_y`, and turned with the sprite's rotation and scale sign. |
| `specular_layer` | `"speculars"` | The layer that draws the specular map. |
| `specular_texture` | empty | Specular map with the size of `texture`, read with the same region and flips. Its rgb times `specular_color` is the colour of the highlight; a texel with alpha below one half has none. Empty is no highlight. |
| `specular_color` | white | Multiplies the map. |
| `specular_shininess` | 32 | Exponent of the highlight, 1 to 255. |
| `light_layers` | 0 | Bits 0 to 7 tested against a light's `light_mask`. 0 is every light. |
| `lit` | true | Lights touch the sprite. Off, it shows its texture as it is. |
| `filter` | `.nearest` | `.nearest` reads whole texels, so a region never shows its neighbours. `.linear` smooths a scaled sprite and keeps the region half a texel off its edge. |
| `visible` | true | |

At scale 1 a texel is one world unit. The entity's `Transform2D` scales and
turns the sprite around
its pivot, and a `PrevTransform2D` (derived) makes it move smoothly between
ticks when the game saves
it each tick (`transform.install2D` and `physics2d.install` do).

A `Parallax2D` on the entity makes the sprite scroll at a factor of the camera's
motion: `factor` (default
`.{ 0.5, 0.5 }`, per axis) and `origin` (the view centre at which the sprite
sits where its transform puts it,
default the world origin). The sprite is drawn at its position plus `(view -
origin) * (1 - factor)`, so on the
screen it moves by `factor` times what the view moves: 1 pins it to the world, 0
to the screen, and a value
between makes a far layer. The transform of the entity is not changed. `repeat`
(world units per axis, 0 for none)
tiles the sprite with copies at multiples of the period, enough to cover the
view at any camera position. The
views are those the camera system gives `gfx` in its render hook, which runs
before the sprite hook in any install order. On a
layer with `per_output` in the graph every output draws the sprite from its own
view (split screen); on any other
layer it is drawn once, from output 0. `cover_x` and `cover_y` (`.none`, `.low`,
`.high`, `.both`) keep a sprite that is
at least as big as the view on that axis from leaving a gap at the view's edge,
however the factor moves it: `.low` moves
it up (left) while its top (left) edge would be inside the view, `.high` moves
it down (right) while its bottom (right)
edge would. A sprite smaller than the view is left where the factor puts it.

A lit sprite goes through `lights2d.drawQuad` when the graph has a soft `lights`
pass and a layer
named by `normal_layer`: the colour goes into the lit world canvas and the
normal map into the normals
canvas with the same quad, region and flips. Without them the sprite is a plain
textured quad, lit by
the classic lights of the canvas when `lit` is set. `lights2d.drawQuad(world,
normals, tex, .{ .rect, .uv0,
.uv1, .tint, .light_layers, .wrap })` is `drawSprite` for a part of a texture.
`gfx.Wrap.clamp_nearest`
clamps and reads the nearest texel.

The graph needs a `normals` layer and pass, a `normal` target and a soft
`lights` pass, as in "2D
lights and soft shadows". The template made by `enginex init --2d` has them, and
its crate and lamp are
scene entities.

The editor's context preview draws the texture of a `Sprite2D` (its region,
flips and pivot, unlit and
dimmed) in place of the marker.

`examples/sprite2d` is the check. `zig build test-sprite2d` (window and GPU)
loads six scene files and
measures the screenshots: every pixel of sprites of one sheet against the texel
of their region, flipped
or not, with a pivot at a corner, at a texel and for the whole texture; the edge
pixels of each texel; a smooth sprite
that shows no colour of the next region; the same sprites lit by a directional
light through the sheet's
normal map, against `albedo * (ambient + max(N.L, 0))` of the texel they came
from; a dome under a
point light that is brighter near the light than far from it, with and without
its normal map; the draw
order of overlapping sprites; a floor in the shadow of an occluder; and animated
sprites (see "Sprite
animator"): the region and flips of each frame, every pixel of each frame
against its texel, flipped by a
clip variant and by the animator, no colour from the neighbouring frames of a
linear sprite, the block step
between frames against the art, and the same frames lit by their own normals.

## 2D meshes

`enginex.mesh2d` draws arbitrary triangle meshes in the canvas and cuts the
transparent part off a
sprite. `gfx.Canvas.mesh(tex, wrap, vertices, indices)` takes `gfx.MeshVertex`
(`pos`, `uv`,
`color`) and a triangle list. It is drawn with an index buffer, with the canvas
transform,
`modulate` and `lit` like a quad, and it batches with the meshes next to it that
share texture,
wrap, blend and z. A mesh over the area of a quad, with the quad's UVs, draws
the same bytes.

`mesh2d.Mesh2D` is the scene component (`vertices`, `indices`, `art`,
`normal_art`, `modulate`, `z`,
`wrap`, `visible`, `lit`, `light_layers`). Add it to the scene registry and call
`mesh2d.draw(.{ .world = &world, .assets = ctx.assets, .cv = cv, .normals =
normals, .alpha = alpha })` once per canvas; `normals` is the normals canvas of
the soft lights or null. `Mesh2D.bounds(global)` gives the world rectangle for
the editor's
outline and picking. `lights2d.drawMesh` is `drawSprite` for a mesh.
`ctx.assets.registerTexture(name, tex)` names a
texture made in code so `art` can find it.

`mesh2d.trim(alloc, rgba, w, h, .{})` turns an RGBA8 image into a mesh that
leaves out its
transparent areas: positions in texels, UVs 0 to 1. The opaque texels are grown
by `margin` (2),
enclosed holes are filled, each piece is simplified with Douglas-Peucker
(`epsilon`, 1 texel) and cut
into triangles. A `margin` above `epsilon + 0.5` keeps every texel a linear
sampler reads, so the
trimmed sprite draws the same pixels as the quad. `mesh2d.coverageGaps` counts
the texels a mesh
misses and the points two triangles cover. Pieces never overlap where the
texture is not empty.

```zig
var mesh = try mesh2d.trim(alloc, rgba.px, rgba.w, rgba.h, .{});
cv.mesh(tex, .clamp, mesh.vertices, mesh.indices);       // texel positions: scale with cv.xf
```

`examples/mesh2d` is the check and the bench. `zig build test-mesh2d` (window
and GPU) compares
screenshots byte for byte: a mesh of the rectangle, a trimmed mesh and a
component against the quad,
lit and unlit, for four test shapes at scales 1, 2 and 1.5, and Courier's art.
At scales where
a linear sampler's weights are not whole multiples of 1/6, and on textures over
1000 texels wide,
different triangles interpolate in different last bits and a few pixels (0.04 %)
move by one step.
Fill bench: `zig build -Doptimize=ReleaseFast mesh2d-check -- --bench=out.json
--mode=quad|trim --layers=16
--no-vsync --unthrottled --res=1600x900`. `zig build mesh2d-check --
--trim-report [file.png]` prints the vertices and kept area.

## 2D skeletal animation

`enginex.skel2d` deforms 2D meshes with bones. A `Skeleton2D` component names a
rig (`.skel2d`: bones and the
parts of the mesh, up to 4 weighted bones per vertex) and clips (`.clips2d`:
rotate, translate and scale keys per
bone, by bone name). The clips are baked by the sampler of the 3D skeletons and
played by it, or by the same
animation graph (`AnimGraph` on the same entity): states, blends, layers and
bone masks work as in 3D, and mask joints are bone names. A bone is data in the
rig, not an entity: a character is
one component, saves as one component, and steps in the same order for any
number of workers. Read a bone with
`boneLocal` to attach something to it.

```zig
reg = scene.Registry.init(scene.builtin_components);
anim.install(&world, .{ .registry = &reg, .source = source });
skel2d.install(&world, .{ .source = source });
// .Skeleton2D = .{ .rig = "rig/hero.skel2d", .clips = "rig/hero.clips2d", .art = "art/hero.png",
//                  .normal_art = "art/hero_n.png", .clip = "idle" }
world.get(skel2d.Skeleton2D, hero).?.play("walk");    // without a graph
// skel2d.install also registers the render hook that draws every Skeleton2D in the canvas of its `layer`
```

Weights are normalised to sum to 1 when a rig loads; a vertex with no bone, a
missing bone, a negative weight or a
sum of 0 is an error that names the part and the vertex. Each frame the palettes
of the last two ticks are blended
by the render alpha and the vertices are skinned on the CPU (linear blend
skinning); a character of a few hundred
vertices costs far less than its draw, so there is no GPU path. The normal of
each vertex turns with the weighted
inverse transpose of its bones, and with a negative scale of the entity, so a
normal map keeps its lit side while a
bone turns half way round (`Canvas.normalMesh`). The step reads only the world's
`dt`; poses and skinning are
presentation: the same on every run on one machine and binary, not bit-identical
across CPUs (`skel2d.vertexHash`).
Draw order and slot switches are not clip data, and 2D has no animation level of
detail. A rotation between two keys
takes the shorter way, so a turn of 180 degrees or more needs a key in between.
`zig build test-skel2d` runs the API
tests and `zig build test-skel2d-render` the rendered check of `examples/skel2d`
(golden frame, seams, flicker, normals).
A bone has a `tip`, the point where it ends in its own space. The editor draws
the bone from its joint to its tip
and weights vertices by their distance to that segment. Skinning does not use
it. `skel2d.writeRig` writes a rig
in the form the editor saves: one bone and one vertex per line. The Skeleton 2D
panel of the editor edits bones,
binding and weights (see the panel table of the editor).
It saves a rig where the game reads it: below the source folder, or below the
asset folder for a game that
installs with `skel2d.install(&world, .{ .source = source, .root = .assets })`.
The art and the files of the example are written by `tools/make_skel2d_art.py`.

## 2D culling

The canvas leaves out a draw (a quad, mesh, polygon, circle or glyph) when its
bounds miss the view
of the output that draws it. Games need no change. Every canvas call records the
bounds of the
vertices it emitted, after `Canvas.xf`. At the end of the frame each canvas pass
tests those bounds
against the rectangle its output shows: the camera's view for a `.world` layer,
the output's size
for a `.screen` layer and the present pass's overlay layers. A draw that no view
sees is not copied
into the vertex buffer, and a draw that one output sees and another does not is
only in the batches
of the first. A split-screen game or an editor with two views culls each view
against its own
rectangle, with that view's centre and zoom. Draw order, blending and batching
are unchanged, so
the picture is the same bytes.

| Setting | Meaning |
|---|---|
| `ctx.gfx.culling` | Switch for all canvases. Default on. Courier and `culling2d` take `--no-cull`. |
| `Canvas.cull` | Switch for one canvas. Default on. |
| `ctx.gfx.cull_margin`, `Canvas.cull_margin` | Canvas units added around every view. Default 0. Set it when a custom shader or an inline effect shows a draw beyond its bounds. |
| `Canvas.reserveTrisIn(tex, wrap, n, bounds)` | `reserveTris` with the rectangle that holds every vertex written. Bulk draws such as particle batches pass their bounds here. `reserveTris` and `Canvas.effect` are never culled. |
| `Canvas.custom(.{ .data, .bounds, .prepare, .draw })` | A draw made by other code (the 2D particles). Its `bounds` (after the canvas transform) are its box: it is kept for the views that see it and left out of the others, and `prepare` runs either way. `data` points at the caller's own state, which must stay where it is until the frame is drawn; `prepare` and `draw` get it back, with the renderer (`CustomEnv.gfx`). |

Every view also keeps what is within 2 canvas units of its edge, so rounding in
the GPU transform
cannot drop the last pixel of a draw.

Lights, occluders and shadow casters (`ctx.gfx.lights`, `ctx.gfx.addOccluder`)
are not canvas draws and
are not culled: a light outside the view still lights it, and a wall outside the
view still casts a
shadow into it. Glow, blur and the other passes of the graph work on targets
that hold only the view,
so a draw outside the view has no effect on them with or without culling.

The profiler has the counters `gfx.cull_items` (draws tested, summed over
views), `gfx.culled_items`
and `gfx.culled_vertices`. `gfx.vertices` and `gfx.indices` count what was
uploaded. `ctx.gfx.cull_stats`
holds the same numbers for the last frame, with the draws left out of each
output.

`examples/culling2d` is the check and the stress bench. `zig build
test-culling2d` (window and GPU)
draws three scenes with culling off and on and compares the screenshots byte for
byte: one camera, a
zoomed camera, and two cameras side by side. Each has parallax plates in screen
space, rotated and
scaled sprites, meshes, additive halos, and soft lights and walls inside and
outside the view. It
also asserts that culling left draws out in every view of the split scene.
Bench:
`zig build -Doptimize=ReleaseFast culling2d-check -- --bench=out.json
--sprites=20000 [--no-cull]
--no-vsync --unthrottled --res=1600x900`.

## ECS

`src/ecs/` is an archetype ECS with a worker pool, exported as
`enginex.ecs`.

```zig
var world = try ecs.World.init(.{ .gpa = alloc, .threads = null, .link = null }); // null = ecs.defaultWorkers()
defer world.deinit();
const e = world.spawn(.{ Position{ ... }, Velocity{ ... } });
world.addSystem(.update, move); // fn move(q: ecs.Query(.{ *Position, Velocity }), time: ecs.Res(Time)) void
world.update(dt);
```

- With `.threads = null` the world uses `ecs.defaultWorkers()`. The game runner
  prints `ecs: N worker threads (reason)` once per run for the world it makes.
  On a CPU with performance and efficiency cores that is the performance
  cores minus one
  (macOS `hw.perflevel0`, Linux `cpu_capacity`, Windows `EfficiencyClass`),
  because a parallel job
  waits for its slowest piece. Elsewhere it is the logical cpus minus one. A
  game sets `.threads`
  to override it, and every game takes `--workers=N`.
- Components are plain structs. Zero-sized structs are tags and take no storage.
- Rows live in chunks of 256 KiB (`-Dchunk-kib`) with one column per
  component. `parEach` splits a chunk into pieces of 16 KiB of rows, and a piece
  never spans two chunks.
- `world.query(.{ *Position, Velocity })` makes a query. In a system the query
  is a parameter. `q.each(f)`,
  `q.chunks()` and `q.parEach(f)` iterate it. `parEach` splits chunks across
  workers.
- `ecs.Lookup(.{ *Health, Transform })` is a system parameter for access by
  entity. A system that
  takes `*World` is exclusive and runs alone.
- Systems and `parEach` callbacks change structure through `*ecs.Commands`. The
  world applies the
  records after each phase in system and chunk order, so a run does not depend
  on thread timing.
- Systems that touch the same component or resource in conflicting ways run in
  registration order.
  The others run in parallel.
- Named system sets order whole groups of systems, so the order a game installs
  its modules in does not
  matter. A set is one of `ecs.Set` (`.transform`, `.assets`, `.nav`,
  `.steering`, `.anim`, `.skeleton`, `.game`,
  `.physics`, `.react`, `.camera`, `.view`). `world.addSystem` puts a system in
  `.game`; `world.addSystemIn(phase, set,
  "name", f)` puts it in another. `world.configureSet(phase, .camera, .{ .after
  = &.{ .physics, .game }, .before =
  &.{.view} })` declares the order. The modules declare theirs in `install`:
  `physics2d` and `physics3d` run after
  `.transform`, the cameras after `.physics`, `.game` and `.react`, `nav2d` and
  `nav3d` before `.steering` and `.game`.
  A system that reads this tick's collision or animation events joins `.react`,
  which runs after `.physics`,
  `.anim` and `.skeleton`. A system that reads the view of this tick joins
  `.view`. Systems of one set, and of sets with no declared
  order, keep the order they were added in. A declared order that contradicts
  itself stops at the call that
  closes the cycle and names both systems and their sets. Every `install` is
  idempotent: a second call on the
  same world does nothing.
- Script components with `start`, `update` or `onDestroy` hooks run on the
  calling thread after
  the `.update` systems.
- Render hooks draw a world. `world.addRenderHook(stage, f)` adds `fn (w:
  *World, alpha: f32) void`, and the app loop
  runs the hooks of every world the run draws once per rendered frame, after the
  ticks and the editor's frame and before
  the game's `render`, with the interpolation alpha. The run draws the worlds in
  its `ecs.RunLink`, `ctx.run.link`, in the order they got their first hook.
  The link also carries what the run owns that a world's code reaches through
  it: the renderer (`gfx.Gfx.of(world)`) and the debug shapes.
  `World.init` takes it as `link`, with no default: a game that makes its
  own world passes `&ctx.run.link`, and a test, a headless tool or a scratch
  world passes `null` and is not drawn. The runner passes it for the world of a
  tier 1 game. The world leaves the link in `deinit`. A test draws a world
  with `world.runRenderHooks(alpha)`. A hook has a
  stage:
  `.views` (the cameras give `gfx` their
  views), then `.gather` (2D lights), then `.draw`; hooks of one stage run in
  registration order. A module registers its hook in its
  `install` (`camera2d`, `sprite2d`, `lights2d`, `skel2d`, `particles2d`,
  `render3d`), so a game that installs a module
  needs no per-frame draw call and `render` keeps its HUD. A hook records what
  the world shows and writes
  nothing a tick reads: a run with every frame drawn has the same hashes as a
  headless one.
- An entity handle is 20 bits of index and 12 of generation in a u32, so a world
  holds
  1048574 entities at once.
- Zones `ecs.*` appear in profiler reports.

## Transform hierarchy

`src/transform.zig` (exported as `enginex.transform`) gives every entity a
position in a tree.

- `Transform2D` is **local**: relative to the parent, or to the world when the
  entity has none.
- `ChildOf{ .parent }` names the parent. The local numbers are the entity's own
  `Transform2D`. Scene files
  store local transforms.
- `GlobalTransform2D` is the **world** transform, computed by
  `transform.propagate2D` and read by
  everything that cares where an entity is in the world: drawing, camera follow,
  picking, physics
  bodies. The scene loader adds it next to `Transform2D`; `ensureGlobals2D` (a
  `.pre_update` system) adds it
  to anything else. Read it with `transform.world2D(w, e)`, which falls back to
  the local transform for an
  entity without one. `transform.computeWorld2D(w, e)` walks the local
  transforms and is right even
  before a propagation (loaders and the editor use it).
- `PrevTransform2D` is the world transform at the start of the tick, for render
  interpolation:
  `GlobalTransform2D.interpolate(prev, global, alpha)`. After a teleport call
  `physics2d.teleport` (world
  position) and, for an entity with children, `transform.settle2D(w)`.
- `transform.setParent2D(w, e, parent, .world | .local)` reparents outside a
  system: `.world` keeps the
  entity where it is (the local transform is recomputed; this is the default),
  `.local` keeps the
  numbers so it moves with its new parent. A cycle is `error.Cycle`.
- A destroyed parent destroys its children, and theirs, in the tick that finds
  it dead.

`propagate2D` runs at the start of the tick (`.pre_update`, after `savePrev2D`),
before the bodies are
synced and again after the step in `.post_update`, so cameras and drawing see
where the bodies ended up.
It is one exclusive system, with no allocation per tick:

1. every global is a copy of its local transform (that is the whole story for
roots);
2. each `ChildOf` caches its parent and depth. When a parent link changed,
depths are worked out again in
   one parallel pass; otherwise this is one scan of the `ChildOf` column;
3. depth 1, 2, ... are resolved one after the other, each level in parallel on
the ECS workers. A child
   reads its parent's global (written by the level above) and writes only its
   own row.

A cycle, or a chain deeper than `transform.max_depth` (32), stays a root.
Measured with `zig build
-Doptimize=ReleaseFast ecs-bench` (Apple M-series, 100,002 entities in 4,762
trees of root, 4 children
and 16 grandchildren, per call of `propagate2D`): no workers 0.81 ms steady
(1.25 ms for the first pass,
which works out the depths), 0.82 ms when every root moved; with workers 0.18 ms
steady, 0.21 ms when
every root moved.

Physics rules: a **static** body follows its entity's world transform (the
physics layer reads
`GlobalTransform2D`); a **kinematic** body integrates its velocity in the
parent's space and Box2D gets
the world place; **dynamic** and **character** bodies are simulated in world
space: Box2D and
`move_and_slide` work on the world position, and the local transform is derived
from the result and
the parent's world transform at the start of the step. A parent that moves in
the same step carries
such a body along. A simulated body under another simulated body is detached
when its body is made (it
becomes a root where it stands, and the log says so), because the two would
fight over the same
motion. Cameras may be children too: a camera is steered in world space and
keeps its local transform.

## 2D GPU particles

`enginex.particles2d` is the `GpuParticles2D` component and its canvas draw. It
runs the simulation of the 3D particles
(`src/particles`, see "GPU particles") in the x y plane and draws textured quads
into a canvas, alpha blended or added. A 2D
profile build has no 3D code in it: `test-2d` and `check-noprofile` build it
that way.

```zig
particles2d.install(&world);   // the `.update` tick and the render hook that draws the emitters, once
```

Register `particles2d.GpuParticles2D` in the scene registry for scene files and
the inspector. The entity needs `Transform2D`.
Units are the canvas's: velocities are units per second, and the default gravity
is 98 down (y grows downwards).

The 2D differences from the 3D emitter: a shape is flat (`point`, `sphere` is a
disc, `sphere_surface` a circle, `box` a rectangle
of `emission_extents.x` and `.y`, `ring` an annulus), `spread_deg` is a fan of
angles around `direction` (180 is a full circle),
tangential acceleration turns around the z axis, nothing moves in z, and there
is no collision. The `Process` fields are the
3D ones, and only their x and y parts count.

| Field | Default | |
|---|---|---|
| `emitting`, `amount`, `lifetime`, `one_shot`, `preprocess`, `speed_scale`, `explosiveness`, `randomness`, `lifetime_randomness`, `local_coords`, `seed`, `visible` | as in 3D | `amount` is 8 |
| `process` | gravity (0, 98) | the process material |
| `blend` | `alpha` | `additive` for fire, sparks, glow |
| `size` | 8 x 8 | quad size in canvas units before `process.scale_*` |
| `edge_softness`, `square` | 0.5, false | the untextured particle is a soft disc, or a square |
| `texture`, `h_frames`, `v_frames`, `anim_speed`, `anim_offset` | none, 1, 1, 1, 0 | a sheet that a particle plays over its life, `anim_speed` times; `anim_offset` 1 starts each particle on its own frame |
| `align_to_velocity` | false | the quad's x axis follows the velocity (sparks, rain) |
| `energy`, `modulate` | 1, white | multiply the colour; `energy` above 1 shows in glow |
| `z` | 0 | place in the canvas's draw order, like a sprite |
| `lit`, `light_layers` | false, 0 | see below |

**Lights.** Particles are not lit by default. With `lit` set on the emitter and
`lit` set on the canvas, an alpha blended
particle takes the diffuse light of the soft lights like a sprite without a
normal map (it writes the lit target of a graph
that has one). Additive particles are never lit. Unlit particles in a lit graph
show `albedo * ambient`, as unlit sprites do.

**Culling.** Each frame an emitter hands the canvas `bounds`: the rectangle its
particles can be in (its shape, the speed they
start with, every acceleration, and where the emitter stood during the last
lifetime). `Canvas.custom` records the draw like any
other, with those bounds (after the canvas transform) as its box, so the canvas
keeps it for the outputs whose view sees the box and
leaves it out of the others, with `ctx.gfx.cull_stats` counting it
(`particles2d.Emitters.of(world).drawn` counts the emitters of that world the
last frame drew).
An emitter that is left out still simulates, so panning to it shows the right
particles. The bound is not tight.

**Timing.** A tick only records the emitter's clock and place. Before the passes
of the next frame `gfx` replays those steps
(`prepare`: compute passes cannot run inside a canvas pass), so a run depends on
the ticks and not on the frame rate; a frame
between two ticks draws the particles moved back along their velocity. The same
scene and seed give the same particles in every
run, and under `--lockstep` the same bytes.

Courier's bursts, motes and menu embers are `GpuParticles2D` entities. A burst
sets `despawn_when_done`, so it goes with its last particle.

`zig build particles2d -- --scene=burst|sheet|blend|cull|fountain|lit|demo`
shows the example's scenes (`demo`: fire, smoke,
sparks, a portal ring, confetti from a sheet). `zig build test-particles2d` is
the rendered check (window and GPU). Burst
positions are compared pixel by pixel with the CPU reference
(`particles2d.replay`), the burst count, the sheet frame of each
particle at four ages, the blend equations and the z order, an emitter that is
culled and then panned to, lights, and
series of frames of a fountain that starts, moves and stops: no 16 x 16 block
may change more between frames than the steady
fountain's blocks do, and no lit pixel may lie outside the emitter's bounds. A
second run takes the burst again and compares the
file byte for byte. `zig build -Doptimize=ReleaseFast particles2d-check --
--bench=out.json --amount=100000 [--additive] --frames=600
--warmup=120 --no-vsync --unthrottled --res=1280x720` is the fill bench.

GPU time of the frame on an Apple M-series Mac (Metal, ReleaseFast, 1280 x 720,
600 frames, mean of the last 3 of 5 runs; the
machine was busy, so read the figures to about 0.3 ms). A frame with one
particle takes 0.55 ms (clear and composite):

| Particles | Alpha | Additive |
|---|---|---|
| 10,000 | 0.80 ms | 1.05 ms |
| 100,000 | 2.35 ms | 3.01 ms |

## 2D physics on the ECS

`src/physics2d/` puts Box2D bodies behind components. Courier's world runs
on it (see `examples/courier/README.md`). Characters use the `Mover.slide` of
`physics2d/mover.zig`. Exported as `enginex.physics2d`.

```zig
const Layer = enum { world, player, enemy, hazard, trigger };
const L = physics2d.Layers(Layer);
var m = L.Matrix.none();
m.collide(.player, .world);
m.collide(.player, .trigger);
physics2d.install(&world, .{ .layers = m }); // also .gravity, .units_per_meter = 48, .substeps, .workers

_ = world.spawn(.{ Transform2D{ .pos = .{ .x = 0, .y = 100 } }, Body2D{ .kind = .static },
    L.Collider2D{ .shape = .{ .box = .{ .x = 400, .y = 10 } }, .layer = .world } });
const hero = world.spawn(.{ Transform2D{}, PrevTransform2D{}, Body2D{ .kind = .character }, CharacterState2D{},
    L.Collider2D{ .shape = .{ .capsule = .{ .a = .{ .y = -10 }, .b = .{ .y = 10 }, .radius = 8 } },
                  .offset = .{ .y = -18 }, .layer = .player }, Hero{} });
// Hero is a script with onCollisionEnter / onCollisionExit / onTriggerEnter / onTriggerExit hooks:
//   pub fn onTriggerEnter(self: *Hero, go: ecs.GameObject, other: ecs.GameObject) void
```

- Body kinds: `static`, `kinematic` (moves by `velocity`, never pushed),
  `dynamic` (Box2D) and
  `character` (set `velocity`, read
  `CharacterState2D.on_floor`, `on_wall`,
  `on_ceiling`, `wall_normal`). Gravity is not applied to characters or
  kinematic bodies.
- Per tick, in `.post_update`: sync new bodies, move characters (parallel),
  drive kinematic bodies,
  `b2World_Step` on the ECS workers, write dynamic bodies back to `Transform2D`
  and `Body2D.velocity`,
  collect events, call hooks, move children. Hooks run on the calling thread in
  a fixed order.
- `Transform2D` is in pixels and local to the parent. `PrevTransform2D` (the
  world transform of the
  last tick) is refreshed in `.pre_update`; draw
  `GlobalTransform2D.interpolate(prev, global, alpha)`.
- `ChildOf{ .parent }` makes an entity a child; `Transform2D` is then local to
  the parent and the
  engine computes the world transform (see "Transform hierarchy"). Static and
  kinematic bodies follow
  their parent's world transform; dynamic and character bodies are simulated in
  world space and their
  local transform is derived from the result.
- Queries: `physics2d.raycast(world, from, to, mask, .{})` and
  `physics2d.overlap(.{ .w = world, .shape = shape, .pos = pos, .rot = rot,
  .mask = mask, .query = .{}, .out = out })`, as in 3D. `shape` is a
  box, circle or capsule; `rot` is in radians. `.{ .ignore = e }` skips one
  entity.
  Masks come from `L.mask(&.{ .world, .enemy })`; triggers are skipped unless
  `.withTriggers()`.
- Events are in the `CollisionEvents` resource (sorted) and in the hooks. Box2D
  reports dynamic
  contacts and trigger overlaps. The layer raises character contacts with static
  and kinematic
  bodies itself, because Box2D makes none between kinematic bodies.
- Limits: one collider per entity, 61 layers (three Box2D category bits select
  query classes), the
  matrix is fixed at install, `units_per_meter` is process-wide, one-way
  colliders only block
  characters, characters treat dynamic bodies as walls, no joints. Collider
  edits need
  `Body2D.rebuild = true`.

## Cameras on the ECS

`src/camera2d/` is a camera system of virtual cameras and a brain, exported as
`enginex.camera2d`. A virtual
camera is an entity with `Camera2D` and `Transform2D` (its centre) plus optional
behaviours. The
`CameraBrain2D` resource picks the enabled camera with the highest `priority`,
blends from the previous
one, and hands the renderer the view. Follow targets, the confiner probe and the
view centre are world
positions (`transform.world2D`); a camera under a parent keeps its local
`Transform2D` and is steered in
world space. All of the camera components are registered for scene files, so a
rig is data: see
`examples/courier/scenes/stage.scene`.

```zig
camera2d.install(&world, .{});
const cam = world.spawn(.{
    Transform2D{ .pos = start },
    camera2d.Camera2D{ .blend_in = camera2d.Blend.over(0.8) },
    camera2d.CameraFollow2D{ .target = hero, .offset = .{ .y = -150 }, .damping = .{ .lerp_per_second = 6 } },
    camera2d.CameraLookAhead2D{ .distance = 90, .min_speed = 40, .rate = 2.5 },
    camera2d.CameraConfiner2D{ .regions = &regions, .limits = world_rect, .probe_offset = .{ .y = -20 } },
    camera2d.CameraShake2D{},
});
camera2d.addTrauma(&world, 0.4);                     // shakes the live camera
camera2d.snap(&world);                               // after a teleport: place cameras, cut the view
const view = camera2d.viewAt(&world, 0, alpha);     // in render: the view the camera's render hook gave gfx
```

- Per tick, per camera, in this order: `CameraShake2D`, `CameraPath2D`,
  `CameraFollow2D` (target +
  offset), `CameraLookAhead2D`,
  `CameraDeadZone2D`, damping, the `CameraConfiner2D` regions, the
  `CameraConfiner2D` limits.
- `CameraConfiner2D.clamp` picks when regions apply. `.view` (default)
  clamps the camera's
  position after damping, so the view never leaves a region. `.target` clamps
  the desired position
  before damping, so the camera eases toward the edge and can drift past it
  while catching up.
  Courier uses `.target`. `CameraPath2D` skips everything between itself and
  `CameraShake2D`. A
  camera with no
  behaviour stays where its `Transform2D` is, so game code can pan it by writing
  the transform.
- `Damping`: `.none`, `.lerp_per_second = k` (`pos += (want - pos) * k * dt`,
  tick-rate dependent), `.exp_per_second = k` (`1 -
  exp(-k dt)`, tick-rate
  independent).
- `Region` has `free_x`, `free_y` and `offset_scale`, for rules like "in the
  shaft the view is free
  vertically and looks half as far up".
- `CameraShake2D` is deterministic: `offset = (sin(phase.x) * amplitude.x,
  cos(phase.y)
  * amplitude.y) * trauma^2`.
  `camera2d.setShakeScale(world, 0)` turns shake off.
- Blends: `Blend.cut` or `Blend.over(seconds)` (an `Ease` curve is optional). A
  blend starts from the
  view shown at the switch. Equal priorities: the camera enabled last wins, then
  the lower entity index.
- The camera system is one exclusive system in `.post_update`, in the set
  `.camera`: it runs after `physics2d` and after the game systems that move
  camera
  targets, whatever order they are installed in. Systems that read the view
  join `.view` (`world.addSystemIn(.post_update, .view, "name", f)`). Game code
  that runs before `world.update` can set `CameraFollow2D.offset`, `Facing.dir`
  or
  `Camera2D.enabled` and is
  seen the same tick.
- The brain keeps the previous and the current view; `viewAt(world,
  output, alpha)` interpolates the
  centre and zoom like `PrevTransform2D`, so the camera is smooth at any refresh
  rate. The shake
  offset is the current tick's.
- `ctx.gfx.setView(center, zoom)` scales only the world canvas. The background,
  foreground and HUD
  canvases are in screen space; a `Sprite2D` with `Parallax2D` scrolls in the
  world layer, and a game that
  draws a screen-space canvas does its own parallax from `view.eye()`.
- Split screen: `brain.addOutput(viewport)` adds an output, cameras pick one
  with `.output`,
  `camera2d.viewAt(world, output, alpha)` returns its view. The render graph
  passes run once per output (see "Outputs").
- 3D: `Camera3D` and `CameraBrain3D` do the same for 3D, with `ThirdPersonOrbit`
  and `FirstPerson` (see "3D").


## Tweens and timelines

`src/anim/` (exported as `enginex.anim`) animates any field of a registered
component by its path, in
2D and in 3D: floats, ints, bools, `Vec2`, `Vec3`, `Quat` and `Color`. A tween
is one field moving to a
value. A timeline is a `.timeline` file with tracks of keys and event keys,
played by a component.

Install it once with the registry the game loads scenes with. `Tween`,
`DelayedCall`, `TimelinePlayer`,
`AnimGraph` and `SpriteAnimator2D` are built-in components, so scenes can hold
them in every game:

```zig
enginex.anim.install(&world, .{ .registry = &reg, .source = source });
```

### Tweens

```zig
const an = world.resource(enginex.anim.Anim).?;
var cmd = world.commands();
try an.tween(.{ .cmd = &cmd, .target = door, .path = "Transform3D.pos.y", .to = .of(3.0), .seconds = 0.5, .ease = .out_quad });
```

The path is `Component.field`, with the names scene files use. A vector,
quaternion or colour field opens
its channels (`Transform3D.pos.y`, `PointLight3D.color.a`). The value is the
field's kind; an integer also
fills a float field. `ease` defaults to `.linear`, `delay` to 0, and `tag` is a
number of yours that comes
back in the events. A path that names nothing, or a value of the wrong kind, is
an error when you call
`tween`, with the reason in `an.message()`:

```text
anim: 'Door.speed': Door has no field 'speed' (fields: open, height)
anim: 'Door.open' is a bool field, but the value is a float
```

A tween is an entity with a `Tween` component, removed when it ends. It goes
through `Commands`, so it
exists after the next sync point, and its time counts from the tick it was made
in, by whatever system or
code made it, so it ends on the tick its duration says.

- **Ends exactly.** A tween of 0.5 s at 60 Hz ends on tick 30, with the field
  set to `to` bit for bit, and
  raises `tween_done` on that tick.
- **Interruption.** A tween that starts takes its field over. It begins at the
  field's current value, so
  nothing jumps, and a tween running on that field (same entity, component and
  offset) ends with
  `tween_cancelled`. `an.cancel(entity, path)` stops tweens by hand and leaves
  the field where it is.
  A tween whose entity is destroyed ends with `tween_cancelled` too.
- **Sequences and groups.** `an.sequence(&cmd)` runs its steps one after another
  and `an.parallel(&cmd)` all at
  once. `group.tween(...)` takes the same arguments as `an.tween`, and
  `group_done` comes on the tick the
  last step ends: the sum of the durations of a sequence, the longest step of a
  parallel group.
  `sequence.wait(seconds)` adds a pause.

```zig
var seq = an.sequence(&cmd);
try seq.tween(.{ .target = door, .path = "Transform3D.pos.y", .to = .of(3.0), .seconds = 0.5 });
try seq.tween(.{ .target = door, .path = "Transform3D.rot", .to = .of(turned), .seconds = 0.25, .ease = .smooth });
// seq.id is the `group` of the events
```

`Ease` has `linear`, `smooth` and `smoother`, and `in_`, `out_` and `in_out_`
forms of `quad`, `cubic`,
`quart`, `quint`, `sine`, `expo`, `circ`, `back`, `elastic` and `bounce`. Every
curve is 0 at 0 and 1 at 1.
The camera blends use the same enum.

**A value that is not a component field.** A tween reaches a value by
`Component.field`, so a game keeps
the values it animates (a screen fade, a HUD alpha, a music volume) as fields of
a component of its own on
one named entity. A pointer to a plain field would dangle when its owner moves,
could not be saved with the
scene, and could not be cancelled by field, so tweens have no pointer target.

```zig
const Fade = struct { alpha: f32 = 0 };                       // a game component, registered with the others
// the scene has an entity named Screen with .Fade = .{}
try an.tween(.{ .cmd = &cmd, .target = any_entity, .path = "#Screen.Fade.alpha", .to = .of(1.0), .seconds = 0.5 });
const alpha = world.get(Fade, screen).?.alpha;               // read it where you draw
```

### Delayed calls

`an.after(&cmd, seconds, .{ .tag = n })` waits, then sends a `call_done` event
with the tag and, when
`.callback` is set, runs it. The result is an id: `an.cancelCall(id)` stops the
call before it fires (it ends
with `call_cancelled`). A call loaded from a scene without an `id` gets the next
free one, in the order the calls
were made, when the step first sees it; read it from the `DelayedCall`
component. A call is an entity with a `DelayedCall` component, spawned through
`Commands`, so its
time counts from the tick it was made in, and it fires once, on the tick its
time ends, as a tween does. A callback
is `.{ .f = fn (ctx: *anyopaque, tag: u32) void, .ctx = ptr }`; it runs inside
the anim step, so it changes the
world through `Commands`. The callback is not saved: a call loaded from a scene
sends its event only.

```zig
const id = an.after(&cmd, 1.2, .{ .tag = @intFromEnum(Action.respawn) });
an.cancelCall(id);
```

### Unscaled time

A game that slows or stops time (a hit-stop, a pause) calls
`world.updateScaled(scaled_dt, real_dt)`. The
runner does this with `app.tick_seconds * ctx.run.time_scale` and
`app.tick_seconds`; `world.update(dt)` passes `dt` twice. Systems
read the second as `World.real_dt`. A tween or a delayed call made with
`.unscaled = true` (`Opts.unscaled`,
`CallOpts.unscaled`) advances by `real_dt` and keeps running under a time scale
of 0, while the others wait.
`unscaled` is saved with the tween or the call. A game that pauses by not
calling `world.update` stops anim too,
the unscaled tweens and calls included: they go on when the world updates again.
To keep unscaled time running in
a pause, call `world.updateScaled(0, real_dt)`.

### Timelines

A `.timeline` file is a data file (see "Data files"), read through the same
`Source` as scenes. A
`TimelinePlayer` component names it and plays it on its entity, or on `target`:

```zig
// anim/door.timeline
.{
    .version = 1,
    .duration = 2.0,                       // seconds; 0 means the last key or event
    .tracks = .{
        .{ .component = "Transform3D", .field = "pos", .keys = .{
            .{ .t = 0, .value = .{ .vec3 = .{ 0, 0, 0 } } },
            .{ .t = 1, .value = .{ .vec3 = .{ 0, 2, 0 } }, .curve = .{ .ease = .out_quad } },
            .{ .t = 2, .value = .{ .vec3 = .{ 0, 0, 0 } }, .curve = .{ .bezier = .{ 0.4, 0, 0.2, 1 } } },
        } },
        .{ .component = "Door", .field = "open", .keys = .{
            .{ .t = 0, .value = .{ .bool = false }, .curve = .step },
            .{ .t = 1, .value = .{ .bool = true } },
        } },
        .{ .component = "PointLight3D", .field = "intensity", .path = "Hinge/Lamp", .keys = .{
            .{ .t = 0, .value = .{ .float = 0 } },
            .{ .t = 1, .value = .{ .float = 40 }, .curve = .{ .ease = .out_quad } },
        } },
        .{ .component = "Transform3D", .field = "rot", .path = "#Camera", .keys = .{
            .{ .t = 0, .value = .{ .quat_deg = .{ 0, 0, 0 } } },
            .{ .t = 2, .value = .{ .quat_deg = .{ 0, 45, 0 } } },
        } },
    },
    .events = .{ .{ .t = 1, .name = "opened" } },
}
```

Tracks change the player's entity unless they have a `.path`. A path is entity
names separated by `/`,
each a child (`ChildOf`) of the one before, starting below the player's
`target`: `"Hinge/Lamp"` is the
child `Lamp` of the child `Hinge`. The names are the ones scene files give
entities (`.name`), so a
cutscene on one entity can move a door, a lamp and a camera. The paths are
resolved once, when the player
first steps and again after `restart()`, not every tick. Reparenting or renaming
entities during
playback does not rebind. A name that matches several children takes the one
with the lowest scene id
(entities that were not loaded from a scene come after, by entity id), the same
on every run and
after a save and load. A path that does not resolve stops the player with
`timeline_failed`:

```text
anim/door.timeline: track 2 (PointLight3D.intensity): no child 'Lamp' under 'Hinge'
```

A path that starts with `#` names an entity anywhere in the player's own scope,
and may go on down
through children: `"#Camera"`, `"#Lamp/Bulb"`. The scope is the prefab instance
the player's entity
belongs to (every entity the instance made, its root included), so a door prefab
instanced twice finds
its own `Lamp` in each. A player that is in no prefab instance has its scene as
its scope: every
entity of the same `scene.Scenes.load` that is not inside a prefab instance (the
root of an instance is in the scene, its inner entities are
not). Scenes loaded side by side with `scene.Scenes.load` each have their own
scope, so two of them can
both hold an entity called `Gate`. Any name works, with no marker on the entity,
but the name has to be
unique in the scope: no entity with that name, or two, stops the player with
`timeline_failed`, and for
two the message gives both:

```text
anim/door.timeline: track 3 (Transform3D.rot): no entity called 'Camera' in this scene
anim/door.timeline: track 3 (Transform3D.rot): 'Camera' is called by 2 entities in this scene: scene id 12 (no parent) and scene id 31 (parent 'Hall')
```

In code, `an.find(scope_entity, "#Lamp")` returns the entity, or
`error.NotFound` or `error.Ambiguous`
with the message in `an.message()`; a path without `#` goes down from
`scope_entity`. A tween path may
start with an entity too: `an.tween(.{ .cmd = &cmd, .target = some_entity, .path
= "#Lamp.PointLight3D.intensity", .to = .of(40), .seconds = 0.5 })`. With
`#`, the entity argument only picks the scope, and the tween animates the entity
that is named. The entity
part ends at the first `.`, so names in paths cannot contain one.

The Inspector shows a `TimelinePlayer` with one row per track, the name of the
entity its path reaches
or a red `not found: <name>` or the duplicate message. The rows are computed
when drawn, so renaming an
entity into a clash shows at once. A component gets such rows by declaring
`pub fn sceneNotes(self: *const T, world: *ecs.World, e: Entity, out:
*scene.Notes) void`.

- A key has a time `t`, a `value` and the `curve` that shapes the way to the
  next key: `.linear` (the
  default), `.step` (hold until the next key), `.{ .ease = .in_quad }` or `.{
  .bezier = .{ x1, y1, x2, y2 } }`
  (a cubic Bezier through (0,0) and (1,1), with x1 and x2 in 0..1). Before the
  first key the track holds
  the first value, after the last one the last value. Keys go in time order.
- The value is a tagged value: `.float`, `.int`, `.bool`, `.vec2`, `.vec3`,
  `.quat_deg` (pitch, yaw and roll in degrees) or `.color`. It has
  the field's kind, and an `.int` also fills a float. Quaternions blend by
  slerp, ints round, bools hold
  until the next key.
- Events have a time and a name. A file that names a field that is not there,
  has a key of the wrong
  kind or keys out of order is an error with the file, the track and the reason:
  `an.load(path)` checks a
  file, and a player whose file fails stops and raises `timeline_failed` with
  the message.

`TimelinePlayer` has `asset` (the file), `playing`, `loop`, `speed` and `time`,
and the methods `play`,
`pause`, `restart` and `seek`. Scenes save the player and the path, not the
tracks:

```zig
.TimelinePlayer = .{ .asset = "anim/door.timeline", .loop = true },
```

A player that does not loop stops on the last key with `timeline_done`, the
tracks at their last values.
A looping one fires the keys of each lap, the ones at time 0 included.

### Events

`AnimEvents` is a resource that lists what happened in the last step, read by
polling like
`CollisionEvents`:

```zig
for (world.resource(enginex.anim.AnimEvents).?.all()) |ev| switch (ev.kind) {
    .tween_done => if (ev.tag == door_tag) openSound(),
    .timeline_event => if (std.mem.eql(u8, ev.name, "footstep")) step(ev.target),
    else => {},
};
```

The kinds are `tween_done`, `tween_cancelled`, `tween_failed`, `call_done`,
`call_cancelled`, `group_done`, `timeline_event`,
`timeline_done`, `timeline_failed`, `sprite_frame_event`, `sprite_clip_done` and
`sprite_failed`. The step runs in `.update` and rebuilds the
list each tick. Systems in the set `.react` (`world.addSystemIn(.update, .react,
"name", f)`), and everything in
`.post_update` and `.render_extract`, see this tick's events, whatever order
they were added in. Other `.update`
systems see the last tick's.

### Determinism

Time is the world's `dt` added once per tick, so a tween ends on a tick that
depends only on the
duration and the tick length, never on a clock. Easing and curves use
`enginex.math.det`. Tweens run in
the order they were made and players in entity order, whatever the worker count.
The state of tweens and
players is saved in scenes (a tween's target by scene id), so a scene saved in
the middle of a run and loaded
again goes on with the same bits. `zig build test` replays a timeline with every
track kind in a built
world and in a saved and reloaded one and compares `StateHash`es; `zig build
test-checks3d-anim` runs a door
tween and a light timeline on a plain world.

The curve sampler (`anim.curve`: `segment`, `span`, `shape`, `lerp`, `hermite`,
`bezier`) is for tweens and
timelines. The skeletal sampler of `render3d` has its own (see "Skeletal
animation" under the 3D renderer).

Tweens made in code have no scene id, so a scene saves the tweens that came from
a file and not the ones
a game added while it ran. Paths in a loaded scene stay valid while its
`LoadResult` lives.

### Sprite animator

A `SpriteAnimator2D` plays named clips of a `.anim2d` sheet file on the
`Sprite2D` of its entity. It sets the
sprite's `region` and flips every tick, so the normal map, the lights and the
flips of "2D sprites" work
on every frame with no extra code. Call `anim.install` once:

```zig
// scene file
.{ .id = 2, .name = "hero", .components = .{
    .Transform2D = .{},
    .Sprite2D = .{ .texture = "art/hero.png", .normal_texture = "art/hero_n.png" },
    .SpriteAnimator2D = .{ .sheet = "anim/hero.anim2d", .clip = "walk", .variant = "left" },
} },
```

```zig
// anim/hero.anim2d
.{
    .version = 1,
    .fps = 12,                                    // the default of every clip
    .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 2, .margin = .{ 0, 0 }, .spacing = .{ 0, 0 } },
    .clips = .{
        .{ .name = "walk", .row = 0, .events = .{ .{ .frame = 1, .name = "step" }, .{ .frame = 3, .name = "step" } } },
        .{ .name = "walk_left", .row = 0, .flip_x = true },
        .{ .name = "hit", .row = 1, .count = 3, .mode = .once, .events = .{.{ .frame = 2, .name = "impact" }} },
        .{ .name = "bob", .frames = .{ 4, 5, 6, 5 }, .fps = 6, .mode = .ping_pong },
    },
}
```

- **Frames.** The sheet is a `.grid` (frames numbered row by row), a `.regions`
  list of rects in texels, or an
  `.atlas`. A clip lists its frames with `.frames` (indices into that table),
  takes a grid `.row`, `.count` of
  them (default every column), or lists atlas frames by `.names`. `.fps` of a
  clip defaults to the sheet's.
- **Atlas.** `.atlas = ".enginex/hero.atlas"` names a data file with the packed
  image, a pivot and the frames by name,
  `.{ .version = 1, .image = ".enginex/hero.png", .pivot = .{ 0, 40 }, .frames =
  .{ .{ .name = "idle_0", .rect = .{ 0, 0, 64, 96 } } } }`.
  The animator sets the sprite's `texture` to the image, the region to the frame
  and the `pivot` to the clip's `.pivot`
  (texels from the centre of the frame, like `Sprite2D.pivot`), else the
  atlas's, else leaves the sprite's own.
  `sprite_anim.pose(an, animator, sprite)` sets a sprite to what an animator
  shows at its `time` without stepping it,
  for a world that is only drawn and for a game that picks the time itself
  (`speed = 0`).
- **Packing frames.** A folder of trimmed frame images becomes an atlas at build
  time: list it in
  `GameOptions.sheets` (`.{ .name = "hero", .frames = "assets/art/hero",
  .anchors = "assets/art/hero/anchors.json" }`)
  and the build runs `sheetpack` (`enginex-build/sheetpack.zig`), which puts
  every frame in a cell of one size with its anchor
  (`anchors.json` maps a frame name to `[x, y]` pixels from its top left; the
  middle of the bottom edge when missing)
  on the same point, and writes `.enginex/hero.png` and `.enginex/hero.atlas` in
  the project folder. The atlas's `pivot`
  is that point, so one pivot lines up every frame. The files are generated: a
  project lists `.enginex/` in its
  `.gitignore` (the templates do). A run from the source tree reads them from
  the project folder (`fileio.generated_dir`),
  and the install step copies them to `assets/.enginex` for a run from
  `zig-out`. Each atlas is also in `@import("game_files").files`
  as `.enginex/<name>.atlas`, read from the step that makes it, so a compile
  never needs the project folder to have it. A game
  embeds it from there and never names a `.enginex/` path in `@embedFile`.
- **Modes.** `.loop`, `.once` and `.ping_pong` (0 1 2 1 0 1 2 for three frames:
  each end shows once per pass).
  A `once` clip stops on its last frame, with `playing` false.
- **Time.** `time` is seconds into the clip and grows by `dt * speed` each tick.
  The frame shown is
  `floor(time * fps)` frames in, so 12 fps at 60 Hz changes frame on ticks 5,
  10, 15 and so on, whatever the
  frame rate of the window. The step runs inside the `anim` step, after tweens
  and timelines, so a timeline
  can drive `speed` or `playing`.
- **Variants.** With `variant = "left"` the clip `walk` plays as `walk_left`
  when the sheet has it, else as
  `walk`. A variant can reuse the frames of its clip and set `flip_x`. Changing
  `variant` while playing keeps
  `time`, so a turn does not restart the cycle.
- **Flips.** The sprite's `flip_x` is the clip's `flip_x` xor the animator's
  own, and the same for y.
- **Events.** Each frame entered raises `sprite_frame_event` for its event keys,
  with the key's name in
  `name` and the frame's position in the clip in `tag`. It is once per frame
  entered, not once per tick,
  and a frame that comes round again after a loop wrap or a ping-pong turn
  raises its events again. When a
  tick crosses several frames (a clip faster than 60 fps), the events of the
  frames in between are raised
  too, in order, all on that tick. The events of a clip's first frame come on
  the first tick it plays.
  A `once` clip raises `sprite_clip_done` (`name` is the clip) on the tick its
  last frame has been shown for
  its whole time. A sheet that fails to load stops the animator with
  `sprite_failed` and the message.
- **Code.** `animator.play("hit")` restarts a clip and does nothing for the one
  that is playing. `restart()`
  starts the current clip again. An empty `clip` plays the first clip of the
  sheet.
- **Checks.** `anim.loadSheet(path)` reads and checks a file: no frames, a row
  outside the grid, a frame
  index or an event past the end, a repeated name and a bad fps are errors with
  the file and the clip.
- **Saving.** A scene saves the animator's `sheet`, `clip`, `variant`,
  `playing`, `speed`, flips, `time` and
  `begun`, not the frames. The sprite's `region` is saved as it is on that tick
  and rewritten on the next one.
  A scene saved in the middle of a run and loaded again continues with the same
  bits.
- **Editor.** The Inspector lists the clips of the sheet under the component,
  the playing one marked with
  `>`, or the reason the sheet or the clip is wrong. In edit mode the Scene and
  Game views play the
  animators on a copy of their state, and the scene, its undo history and the
  saved file never hold a
  preview frame. A `once` clip starts again when it ends. The game view runs the
  real animators while Play is on.

## The game runner

`e.app.runGame(Game, init, options)` runs a game: it parses the flags, finds the
assets, makes the world,
the scene registry and the scene sources, loads the scene, hosts the editor and
runs the app loop. It is the
only way to run a game: the loop itself is not public, and `app.Config` is what
`configure` edits.

```zig
pub const Game = struct {
    pub const components = .{Mover};                           // the game's own; the engine's are built in
    pub fn install(ctx: *e.app.Ctx) void { ... }               // systems, before the scene loads
    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game { ... } // allocates the game; the scene is loaded
    pub fn destroy(g: *Game) void { ... }                      // frees what `create` made, `g` too
    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void { ... } // the world updates after it
    pub fn render(g: *Game, ctx: *e.app.Ctx, alpha: f32) void { ... }
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(Game, init, .{ .name = "mygame", .scene = "scenes/main.scene", .graph = "mygame.zon", .files = @import("game_files").files });
}
```

Every callback is optional, and `install` takes the game's `Flags` as a last
parameter; `create` takes them as a `flags` field of its argument struct.
`create` and `destroy` come as a pair. `o.gpa` is the allocator of the run
(`ctx.gpa`): the game keeps it and frees itself with it in `destroy`. A game
without `create` is made as `.{}` and freed by the runner. The game is a
pointer, and its address never changes, so it may hand out pointers into itself.
`configureEditor(o[, flags])` runs before the game exists; a game that is its
own editor host (`editorWorld`, or `editorHost(g)`) is bound once `create` ran,
and `editorScript(g)` supplies the hook of a session that set `o.script =
.from_game`.
`sceneLoaded(g, ctx)` runs after the first load and after each
editor reload
(entity handles do not survive a reload, so refresh them there).
`ctx.reloadScene()` makes the world and loads the scene again after the current
tick, the same way, to restart a level. `ctx.mode` is `.play`, `.headless`,
`.offscreen` or `.editor` (`--offscreen` on a backend that needs a window is
`.play`); a game reads `ctx.gfx.headless` and never sets it. `ctx.gfx` is the
renderer of the run: the layers to draw into, the view size, the quality
settings and screenshots. Code that has only a world reaches it with
`gfx.Gfx.of(world)`, which is null for a world no run draws. `ctx.world` keeps
its address across reloads. `ctx.run` is the `app.Run` of this run:
`ctx.quit(code)` ends it with
an exit code, `ctx.run.time_scale` scales the tick delta, and
`ctx.run.profiler` has what the profiler measured. An editor script
ends its session with `s.quit(code)`.
A scene that does not load prints `file:line:column: error: ...` and exits 1; in
the editor it goes to the
console and the scene that was open comes back.
A game whose own flag picks the scene declares `pub fn sceneName(ctx:
*e.app.Ctx, flags: Flags) ?[]const u8`: the runner calls it
after parsing the flags and loads that scene in place of `Options.scene`; null
keeps `Options.scene`. `graphName` does the same for
the render graph.

`addGame` compiles every `.scene`, `.material`, `.zon` and `.animgraph` file
under `project_dir` into the
module `game_files`, so a new material ships with no `@embedFile` line.
A game that owns its world sets `scene = null` and keeps its own loading. A game
with no assets folder
sets `assets = false`.

Every game takes `--assets=<dir>`, `--headless`, `--frames=<n>`, `--lockstep`,
`--offscreen`, `--editor`,
`--graph=<file>`, `--shots=<dir>` with `--shot-frames=1,30`, `--res=WxH`,
`--scale=<n>`, `--lowdpi`,
`--bench=<out>` with `--warmup=<n>`, `--no-vsync`, `--unthrottled`,
`--report-startup`,
`--workers=<n>` (the world's worker threads, 0 for the calling thread only;
`Options.workers` is the default; a
tier 1 game prints `ecs: <n> worker threads (--workers)`, a tier 2 game reads
`ctx.flags.workers` when it makes its world),
`--scene-fmt=<file>`, `--scene-check=<file>`, `--graph-fmt=<file>`,
`--graph-check=<file>` and `--help`.
`--scene-check` writes nothing and exits 1 with the file's name when
`--scene-fmt` would change the file;
`zig build check-scenes` runs it on every scene under `examples/` and `checks/`.
A flag it does not know
exits 2 and lists the known ones. A game adds its own with `pub const Flags =
struct { demo: bool = false,
shot_tick: u32 = 200 };` (`--demo`, `--shot-tick=7`) and receives the struct in
`create`.
`e.app.Harness(Game).init(gpa, options)` runs the same world and callbacks
headless for a test.

## Scenes

`src/scene/` (exported as `enginex.scene`) loads and saves entities from
`.scene` files (ZON text). A game
registers its component types once; reflection over the types is generated at
compile time, so the
editor lists, inspects, edits and saves the game's own types
without runtime plugins. `scene.builtin_components` holds the engine's: the
`components` of every module
(`transform`, `camera2d`, `physics2d`, `sprite2d`, `lights2d`, `anim`, `nav2d`,
`steering` and the other 2D modules in a
`.@"2d"` build, plus `render3d`, `physics3d` and `nav3d` in a `.@"3d"` build).
`runGame` registers them for every game,
so `Game.components` lists only the game's own; listing a built-in there is a
compile error.

```zig
const reg = scene.Registry.init(scene.gameComponents(.{ Collider, Enemy, Sprite })); // at startup
var prefabs = scene.Prefabs.init(gpa, &reg, source);      // source: disk, embedded, or both
var loaded = try scene.load(&world, &prefabs, "scenes/level.scene", .{ .diag = &diag });
defer loaded.deinit();                                    // owns strings and slices; keep it as long as the entities
const e = loaded.find(12).?;                              // stable id -> entity
const rock = try scene.instantiate(&world, &prefabs, "prefabs/rock.scene", .{}); // runtime entity
try scene.save(&world, &prefabs, &writer, .{});           // entities that carry a SceneId
```

```zig
.{
    .version = 1,
    .entities = .{
        .{
            .id = 12,
            .name = "rebel_1",
            .prefab = "prefabs/rebel.scene",
            .components = .{
                .Transform2D = .{ .pos = .{ 2256, 480 } },
                .Enemy = .{ .patrol_range = 144 },
            },
        },
    },
}
```

- One file per scene, one entity per block, ids ascending, components in
  registration order, fields
  in declaration order. Fields equal to their default (or the prefab's value)
  are left out, so a
  new field in a struct does not touch old files and a diff shows only what
  changed.
- Entities are spawned in file order, and the file order is the order of the
  world. Entities of a
  file share archetypes with entities made later by `instantiate` with an `.id`.
- Field kinds: bool, ints, floats, enums, `Vec2`, `Color` (hex string or 3/4
  numbers, sRGB as written, see "Colours"), `Rect`
  (x, y, w, h), arrays, slices, optionals, strings (arena), structs, tagged
  unions, `Entity` (stored
  as the scene id, resolved after load; a dangling id is an error with
  file:line:col).
- Rotations in files are degrees, one form only. `Transform2D` has `.rot_deg =
  90`. `Transform3D` has
  `.rot_deg = .{ pitch, yaw, roll }`: roll about +z, then pitch about +x
  (positive looks up), then yaw about +y
  (positive turns left, seen from above), the angles of `Quat.fromEuler`. Other
  angles are `_deg` fields too
  (`yaw_deg` and `pitch_deg` of `ThirdPersonOrbit` and `FirstPerson`,
  `angular_velocity_deg` of the bodies,
  `wander_turn_deg` of `SteerGoal`). A file keeps the numbers it was written
  with: 270, -90 and 450 load and save as
  written. A quaternion or a radian value in a file is an error that names the
  `_deg` field to write. At pitch 90 or
  -90 the yaw of a quaternion is 0 and the roll holds the whole turn.
- A component keeps an angle the code uses in radians, or a `Quat`, in a field
  listed in `scene_runtime = .{ "rot" }` and
  gives the file its twin `rot_deg` (an `f32`, or a `Vec3` for a `Quat`).
  Loading sets the runtime field from the twin.
  Saving writes the twin as it is while it still describes the runtime field,
  and derives it (to 1e-4 degrees) once
  code changed the runtime field. Animations and code address the runtime field;
  the file and the Inspector the twin.
  A `Quat` field with no twin is a compile error.
- On a component type: `scene_name`, `scene_skip = .{ "rt" }` for runtime
  fields, `scene_hints`
  (min, max, step, asset kind and `ext`, `when`, `pick`, `bits`) for the
  inspector, `scene_derives = .{ A, B }` for components the
  loader adds next to it and does not save (the game fills them in after load).
  A field of any other
  type is a compile error that names it. `Entry.fields` is the inspector
  description.
- Hierarchy is the `ChildOf` component (`enginex.transform`); its `parent` is an
  entity reference and the
  entity's `Transform2D` is local to it. `GlobalTransform2D` is derived
  (`Transform2D.scene_derives`) and never saved.
- Errors read `file:line:col: error: message`. `Source` is `DiskSource`,
  `EmbeddedSource` or
  `LayeredSource`: Debug builds of a game read the files from disk and fall back
  to embedded copies.

### Prefabs, trees and variants

A prefab file is a tree of entities. The layers apply base first and the last
layer that sets a field
wins. Every file shows only what it changes.

```zig
// prefabs/lantern.scene: a tree. The first entity is the root. `.local` ids belong to this file.
// An entity field of a component (`parent`, `light`) names another node by its local id.
.{
    .version = 1,
    .entities = .{
        .{ .local = 1, .components = .{ .Sprite = .{ .art = "art/props/lantern.png" }, .Checkpoint = .{ .id = .yard, .light = 2 } } },
        .{ .local = 2, .name = "flame", .prefab = "prefabs/lamp_flame.scene", // a nested prefab
            .components = .{ .ChildOf = .{ .parent = 1 }, .Transform2D = .{ .pos = .{ 0, -24 } } },
            .remove = .{ .Flicker } },                                      // take away what lamp_flame adds
    },
}

// prefabs/lantern_big.scene: a variant (prefab of prefab). One entity: the file is a change list
// over its base. `.children` addresses nodes of the base by local id, `.{ 2, 5 }` goes through a
// nested prefab. Naming a node the base does not have is an error.
.{
    .version = 1,
    .prefab = "prefabs/lantern.scene",
    .components = .{ .Sprite = .{ .scale = 1.6 } },
    .children = .{ .{ .local = 2, .components = .{ .Light = .{ .energy = 2 } } } },
}
```

A scene entity (or a prefab entity) with `.prefab` takes these keys:

- `.components`: set fields of components the chain has, add components it
  lacks.
- `.remove = .{ .Collider2D }`: take components of the chain away, named as enum
  literals (a string
  is an error that suggests the literal). Removing one the chain does not
  have is an error with line:col, and so is removing and setting the same one. A
  component a layer
  removed can be added again by a layer above it (it starts from the defaults).
- `.children`: changes to the nodes of a tree prefab, by local id. In a scene
  each entry also holds
  the scene id of the spawned entity.
- `.removed_children = .{ 3, .{ 7, 2 } }` (scene instances only): delete nodes
  of the tree, by local
  id or by a path through nested prefabs. The node and its descendants are not
  spawned: the nodes of
  a prefab nested in it, and the nodes whose `parent` field (`ChildOf.parent`)
  points at a removed
  node. A local id the prefab does not have is an error with line:col, and so is
  a node that
  `.children` also changes.

```zig
.{
    .id = 31,
    .prefab = "prefabs/lantern.scene",
    .components = .{ .Transform2D = .{ .pos = .{ 96, 480 } } },
    .children = .{
        .{ .local = 2, .id = 32 },                    // no changes: the id mapping only
        .{
            .local = 3,
            .id = 33,
            .name = "yard flame",
            .remove = .{ .Flicker },
            .components = .{ .Light = .{ .energy = 1.1 } },
        },
    },
}
```

- `save` writes only the differences from the whole chain: fields that differ,
  `.remove` for
  components the entity lost, added components, and one `.children` entry per
  spawned child,
  ordered by local id. Load then save of an unchanged file gives the same bytes.
- Children keep their scene ids through the `.local` to `.id` mapping, so moving
  or reordering nodes
  in the prefab does not renumber the scene. A node the prefab gained after the
  scene was saved has
  no entry: it takes a fresh id on load (above every id in the file, in prefab
  order) and `save`
  writes it. An entry for a node the prefab lost is dropped on load with a line
  in
  `LoadResult.warnings` (`file:line:col: warning: ...`) and its id becomes free.
  In a prefab file such
  an entry is an error.
- Tree children are ordinary entities, in `LoadResult.entities` after their
  root, with `PrefabChild`
  (`root`, `node`). Adding a child to an instance in a scene means a new scene
  entity with
  `ChildOf.parent` set to the instance's id; adding one in a prefab means a new
  node.
- Limits: a node's entity fields can point at nodes of the same file (not into
  lists or through a
  nested prefab's inner nodes). Destroying a tree child at run time is saved as
  `.removed_children`
  (only the topmost node of what went is listed). If a child is destroyed but a
  node that hangs on
  it by `parent` is not, the next load removes both.
- `instantiate` spawns the whole tree and returns the root. With `.id` a tree
  also needs
  `.next_id`, the counter the children's scene ids come from.

### Saving prefab files

```zig
try scene.savePrefab(&prefabs, "prefabs/lantern.scene", &writer, .{});   // canonical text of a prefab file
try scene.applyToPrefab(&world, &prefabs, lantern, &writer, .{});      // the same file with an instance's values in it
```

`savePrefab` writes a prefab as `load` read it: a tree lists its nodes under
`.entities` with their
`.local` ids; a node over a base prefab (a variant, or a node with `.prefab`)
writes only what differs
from that base: fields, added components, `.remove`, and `.children` for nodes
of the base. Load then
save of every prefab of Courier gives the same bytes (a test covers all of
them). A file with one plain
entity is written compactly (`.{ .version = 1, .components = .{ ... } }`), every
other file one key per
line. `zig build courier -- --scene-fmt=examples/courier/prefabs/x.scene`
rewrites a file in that form.

`applyToPrefab` takes an instance (the root entity and its `PrefabChild` nodes)
and writes the prefab
file it came from with the instance's current values: what the instance changed
becomes part of the
prefab, and variants of it still list only their own differences. An entity
field that points outside
the instance is `error.UnsavedReference`; a node with no entity is
`error.MissingNode`.

`applyTabToPrefab(&world, &prefabs, root, &writer, .{})` is what a prefab tab
saves with: it writes the
instance's values like `applyToPrefab`, and also the tree the tab changed.

- An entity of the world that is not part of the instance (a scene id, no
  `PrefabChild`) is a new node. It
  becomes a block of `.entities` with a `.local` id above every id the file has,
  and its parent is its
  `ChildOf.parent`, written as the parent's local id like any entity field. A
  new prefab instance is a
  block with `.prefab` and its changes.
- A node whose entity is gone is deleted: a node of this file is left out with
  the nodes nested in it, a
  node of a nested or base prefab goes into `.removed_children`.
- Nodes keep their local ids, and scenes that instance the file address their
  overrides by those ids
  (`.children`), so adding or deleting nodes never shifts the overrides of the
  others. A scene's entry
  for a node that is gone is dropped on load with a warning. A new node takes an
  id above the highest the
  file has and above `.next_local`, a number the file keeps (written when the
  node with the highest id
  was deleted), so an id is never given twice. A scene entity that was a child
  of a node the prefab
  lost loads under the instance root, with a warning.
- A file with one plain entity becomes a tree when it gets its first node: the
  old entity is
  `.local = 1`, which is the key it had.
- Refused with `error.Unsupported` or `error.UnsavedReference` and a message in
  the diag, with nothing
  written: a new node in a variant of a prefab that has children (a tree would
  renumber its nodes), an
  instance of a prefab that contains this file, a component that points outside
  the file, and a new node
  below a node that a nested prefab brought.

After a prefab file changed on disk, entities made from it keep the values they
had. To see the new
file, reload the scene:

```zig
try scene.reload(&world, &prefabs, &loaded, "scenes/level.scene", .{ .diag = &diag });
```

`reload` saves the scene to memory (against the old prefab values, so only real
overrides are kept),
refreshes the prefab cache, loads the text again with the new files (an override
of something the new
prefab lost is dropped), and destroys the old entities. Entity handles from
before are dead; find
entities again by scene id with `loaded.find(id)`. If the new files do not load,
nothing changes.
By hand: `scene.save` to a buffer, `loaded.unload`, `prefabs.clear()`,
`scene.loadBytes`; `clear` frees
the strings of the old prefabs, so unload first.

### Where a value comes from

The editor asks, per component and field of an entity made from a prefab,
whether it is inherited,
overridden, added or removed. Nothing is stored per entity: the answer is
computed from the
entity's current bytes and the prefab's layers, with the same rule `save` uses.

```zig
const o = try scene.originOf(&world, &prefabs, e, entry_index, "pos"); // "" is the whole component
switch (o.kind) {
    .inherited => {},  // equals the chain's value; o.prefab and o.depth say which file set it (depth 1 = the entity's prefab)
    .overridden => {}, // differs; o.prefab and o.depth say whose value it replaces
    .added => {},      // the chain has no such component (also for entities without a prefab)
    .removed => {},    // the chain has it, the entity does not; o.prefab is where it came from
}
const chain = try scene.chainOf(&world, &prefabs, e);       // the prefab files, base first
const gone = try scene.removedOf(&world, &prefabs, e);      // EntrySet of removed components
```

`entry_index` is the index in the `Registry`. A field path is dotted struct
field names
(`"inner.x"`); arrays, slices, optionals, unions and `Vec2`, `Color`, `Rect`
count as one value.
It costs a scan of the component's layers, so ask for what is on screen.
`scene.nodeOf` returns the
prefab node (`Template`, node index, instance root) an entity was made from.

### One file kind: any scene is an instance

Scenes and prefabs are both `.scene` files (`scenes/chapter1.scene`,
`prefabs/rebel.scene`). A scene
file has entities with `.id`; a prefab has `.local` ids (or is one entity). The
prefab reader accepts
either key, so any scene file can be named by `.prefab` in another one: its
first entity is the root
of the instance and its other entities are nodes, with their own `.prefab`
instances, `.children`
changes and `.removed_children` inside them. Nesting has no depth limit (a cycle
is an error). The
outer scene overrides nodes by path, `.removed_children = .{ .{ 2, 2 } }`
deletes a node of a nested
instance, and `save` writes the outer scene back unchanged (a test saves and
loads a two-level nesting and
compares bytes). `scene.fileKind(gpa, text)` tells the two apart. Entities of an
instanced scene keep
the positions they have in their own file: only the root moves with the
instance, children follow
only through `ChildOf`.

`savePrefab` on a file that uses `.removed_children` writes it back. A file that
was read from a
scene (with `.id`) is written in prefab form (`.local`); the editor opens such
files in a scene tab
and writes them as scenes.

`Prefabs.isStale(path)` is true when the file, or a prefab it is layered on,
reads differently from
the bytes the cache parsed (a hash taken at read time). `applyToPrefab` and
`applyTabToPrefab` return
`error.StalePrefab` then, since the nodes of an instance in memory are matched
with the file's nodes by
index (the files themselves match by local id).

### Loading and changing scenes at run time

```zig
var scenes = scene.Scenes.init(gpa, &world, &prefabs);
defer scenes.deinit();
_ = try scenes.change("scenes/title.scene", .{});     // the one scene there is
_ = try scenes.change("scenes/chapter1.scene", .{});  // title goes, chapter1 comes
const hud = try scenes.load("scenes/hud.scene", .{}); // additive: stays beside chapter1
hud.find(3);                                          // a LoadResult, ids as in the file
_ = scenes.unload("scenes/hud.scene");
```

`load` adds the entities of a file (`error.AlreadyLoaded` when it is). `unload`
destroys what that load
made, prefab trees and nested scenes included. `change` loads the new scene
first and unloads every other
one only when it loaded, so a file that does not parse leaves the running scenes
alone; changing to a
loaded scene reloads it. Call them between ticks, not from a system. Handles of
an unloaded scene are
dead. Courier does not use it: its title is a menu over the world that is
already built.

### Data files (styles)

`scene.Store(T)` reads a struct `T` from a text file through the scene `Source`,
with the same
reflection as components (`scene.data`). Courier uses it for terrain looks
(`examples/courier/styles/`).

```zig
// styles/rock_mine.style: `.version`, then the fields that differ from the type's defaults, one per line
.{
    .version = 1,
    .fill = "2e333f",
    .rock = "art/rock_mine.png",
    .rock_tint = .{ 0.78, 0.82, 0.9 },
    .lip = "art/v3/lip_mine.png",
    .edge = "art/fg/edge_bottom.png",
    .roughness = 5,
    .shade = .{ 0.035, 0.04, 0.055, 0.62 },
    .tufts = true,
    .drips = true,
    .lens = .mine,
}
```

Fields that do not apply to a style's `kind` are hidden in the Inspector. Any
component or data type can
do the same with a `when` hint in `scene_hints`, naming a sibling enum or bool
field and the values it
must have:

```zig
pub const scene_hints = .{
    .rock = .{ .asset = .texture, .when = .{ .kind = .{.rock} } },
    .walkway = .{ .asset = .texture, .when = .{ .kind = .{ .plank, .timber } } },
    .key = .{ .when = .{ .locked = .{true} } },          // a bool sibling
};
```

A field with no `when`, or whose sibling is not an enum or bool, is always
shown. Hidden fields keep their
values and stay in the file; only the panel changes (`editor.fields.shown`).

### Fields picked from a list

A field whose values the editor can list gets a `pick` hint. The Inspector then
shows a list with a
filter instead of a text box. It still takes a typed value, and it adds a red
line under the component
when the value is not in the list. Each kind names the sibling fields it reads:

```zig
pub const scene_hints = .{
    .layer = .{ .pick = .layer },                                         // a layer of the render graph
    .pass = .{ .pick = .{ .render_pass = .{ .effect = "composite" } } },  // a pass that runs the effect
    .joint = .{ .pick = .{ .joint = .{ .model_of = "target" } } },        // a joint of the target's model
    .hips = .{ .pick = .{ .joint = .{} } },                               // a joint of the entity's own model
    .clip = .{ .pick = .{ .clip = .{ .set = "sheet", .from = .{"sheet"} } } },
    .variant = .{ .pick = .{ .clip = .{ .set = "sheet", .from = .{"sheet"}, .variant_of = "clip" } } },
    .target = .{ .pick = .{ .entity_with = .{ .component = Transform2D } } },
    .output = .{ .pick = .output },                                       // an output of the camera brain
    .path = .{ .pick = .{ .field_path = .{ .target = "target", .value = "to" } } },
    .mesh = .{ .asset = .other, .ext = .{ ".glb", ".gltf" } },            // files with one of these endings
    .light_layers = .{ .bits = "light2d" },                            // a checkbox per bit
};
```

The hint of a list field is the hint of its elements, and a struct inside a list
keeps its own hints.
A sibling name that is not a field is a compile error. The clip sets are
`"model"` (an `Animator3D`),
`"skel2d"` and `"sheet"`.

The module that owns the values lists them. It registers one function in its
`install`, in the table of the world, and the function
gets the struct that holds the field and its bytes:

```zig
scene.pick.Table.of(world).register(.clip, "sheet", listSheetClips);

fn listSheetClips(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const sheet = loadSheet(req.text(req.pick.clip.from[0])) orelse return .unknown;
    for (sheet.clips) |cl| out.name(cl.name);
    return .listed;
}
```

`.listed` means the list is every value the runtime takes now. `.unknown` means
the source is not there
(no model loaded, no render graph), and then the Inspector judges no value. A
choice can carry a dimmed
detail, a group heading and a sibling value that is written in the same undo
step (`scene.Choice`).

A `Tween` uses all of this. `target` lists the entities that have a component,
or the component `path`
names. `path` lists the animatable fields of the target's components with their
kinds, the fields that
`an.tween` accepts. Picking a path sets `to` to the field's current value, so
`to` has the field's kind,
and the kind list of `to` offers only what the field takes. The lines under the
component say which field
the path names, or why the tween will not run. A tween that fails at run time
puts the same text in the
`name` of its `tween_failed` event.

A `layers` or `mask` field with a `bits` hint is a list of checkboxes. The game
names the bits of a group when it builds its world, and
bits without a name show their number:

```zig
scene.pick.Table.of(world).nameBits(enginex.lights2d.light_bits, &.{ "world", "player", "ui" });
```

The groups are `lights2d.light_bits` (a light's `light_mask` and the
`light_layers` of sprites, meshes,
skeletons and emitters), `lights2d.shadow_bits` (a light's `shadow_mask` and an
occluder's `shadow_layers`),
`render3d.mesh_bits` (a mesh's `layers` and a decal's `mask`) and
`steering.agent_bits` (an
agent's `layers` and `mask`). A `Camera2D.mask` is named after the layers of the
render graph.


## Editor

`enginex.editor` is a scene editor that wraps a game: `zig build courier --
--editor`
for Courier.
It edits the scene file the game loads, with the game's own component types.

```sh
zig build courier -- --editor             # Debug builds have the editor
zig build -Doptimize=ReleaseFast -Deditor=true    # a Release build with it
zig build -Deditor=false                  # no editor files, no Dear ImGui in the binary
zig build test-editor                     # the editor tests, without a window
```

`-Deditor` defaults to true for Debug and false otherwise. Without it every
editor file, Dear
ImGui and the cimgui bindings stay out of the build, and `enginex.editor` is an
empty struct.
`zig build check-cross` passes with both settings. Dear ImGui (docking branch,
MIT) comes from
floooh/dcimgui, pinned by commit in `build.zig.zon`, and drives sokol through
`sokol_imgui`. The 3D Scene view's gizmo is ImGuizmo (MIT), pinned by commit in
`build.zig.zon` as a lazy dependency, so it is fetched and compiled as C++ (with
the shim
`editor/gizmo_shim.cpp`, a C interface for the Zig side) only when `-Deditor` is
on.

Panels, docked: Hierarchy left, Scene (with a Game tab) in the
middle, Inspector right,
Assets, Console and Profiler below. The first run builds this layout in code;
after that
`imgui.ini` in the app's user data folder (`platform/paths.zig`) keeps the
user's. View, Reset layout
goes back. The file is per user and per game, named by the game's app name. It
is not in the project
folder, because a layout fits one person's screen and would show up as a change
in version control, and
it is not in the working directory, because the editor runs from any folder. The
editor check (`ENGINEX_EDITOR_CHECK`) and a scripted session neither read nor
write the file: they start from the first-run layout, so their pictures do not
depend on the layout a user saved on that machine.

| Panel | What it does |
|---|---|
| Scene | In a 3D scene, the 3D view below. Otherwise a tab bar (below) over the world, seen through the game's render graph, with an editor camera (middle mouse or Space and left drag pans, the wheel zooms at the cursor, F frames the selection), a grid, outlines of colliders and triggers, click to select (click again on the same spot to cycle through what lies there), drag to move. Hold Ctrl (Cmd) to snap to the grid; the step is in the toolbar |
| Game | What the game's camera shows, with its HUD, drawn for the size of the panel |
| Hierarchy | Entities that have a scene id, as a tree by `ChildOf`; instances of scene files are marked `instance`, an instance nested in another file's tree shows its file name (`hero.scene`), other nodes `node`. Right click any row, Open scene: one entry per file behind it (the file that defines it, the files that hold or layer on it, then the tab's file), each opening in its own tab. Drag a row onto another to make it a child (it keeps its place in the world); hold Alt (Option) to keep its local transform, so it moves with the new parent; drop on the empty space to take it out of its parent. It works for `Transform2D` and `Transform3D` entities (both need the same kind), onto a prefab instance or any node of one, and a move that cannot be done says why in the Console. One undo step each. A click selects and pans the Scene view to the entity (about 0.15 s, zoom kept); a double click or F also zooms to fit its sprite, collider or area (an entity with no extent is centred on its `Transform2D`). Rename (F2 or the context menu), duplicate (Ctrl+D), delete (Del), create, drop a scene |
| Inspector | Every registered component of the selection, from the registry's `Field` tree: ints, floats, bools, enums, `Vec2`, colours, rectangles, arrays, optionals, nested structs, strings, entity pickers. Hints (`min`, `max`, `step`) apply. A field that overrides its prefab is drawn bold with an R button that reverts it. Components the game derives are read-only. Add and remove components |
| Assets | The `.scene` and style files below the source directory (listed through `fileio.listFiles`); drag a scene into the Scene view or the Hierarchy to instance it (at the drop position in the Scene view), double click to open it in a tab, double click a style to edit it in the Style panel |
| Style | The style file chosen in the Assets panel: its fields, Save and Revert |
| Console | The editor's messages, scene load warnings and errors, and sokol's log |
| Profiler | `enginex.profiler` data: frame times, GPU time, the busiest zones |
| Animation Graph | A debugger for the selected entity with an `AnimGraph`: the active state path, each machine's transition progress, layer and clip weights, the parameters (editable), and the last transitions with their ticks. While the game runs it reads and writes the live component; a game that sets a parameter every tick overwrites an edit on the next tick, and Pause keeps it. In edit mode it runs a preview copy of the saved state, tied to the loaded graph as Play would tie it, and a time slider (0 to 20 s, in engine ticks) replays the graph from it with the parameters set in the panel; each preview parameter has a Reset button and the scene is never changed or marked dirty. The entity needs a `Mesh3D` with a skinned model and an `Animator3D`, as the game runs the graph only then; the panel says what is missing, and that a 2D build has no animation graphs. It does not draw a pose in the Scene view. Docked below the Inspector in the first-run layout; a window with no saved place in an existing `imgui.ini` opens in the Console's node; `editor/anim_debug.zig` |
| Animation Graph Editor | A node editor for `.animgraph` files. The canvas shows one state machine: states as boxes (drag to move, double click to open a nested machine), transitions as arrows, the any state in the corner; the buttons above it add a state, a transition from the selected state or from any state, set the entry state and delete. The left column has the parameters (name, kind, default, and a value that drives the preview or the running game), the layers and the bone masks. The right column has the settings of the selection: a state and what it plays (a clip with speed, loop, sync group and events; a 1D blend with its samples on a strip; a 2D blend with a point editor that shows the triangulation and the weights and takes drags of the samples and of the preview point; a machine), a transition (crossfade, exit time, priority, ease, conditions), a layer (weight, weight parameter, mask, additive) and a mask (joints ticked from the model's skeleton or the 2D rig's bones). Below the canvas a time slider replays the edited graph from the saved state of the entity that uses it, with the clip lengths of its model or rig, and the active state and transition light up with their weights; while the game plays the canvas shows the running graph. The problems of the file are listed and a click shows the node: what the game refuses to load, states no transition reaches, transitions to nodes that are not states, parameters that are not declared, conditions on a parameter of the wrong kind, nodes the output does not reach, and a state with more than 8 transitions out of it. Every change is one undo step; Save writes the file and builds the scene again so it runs the saved graph. A running game runs the saved file, never unsaved edits; `editor/AnimEditor.zig`, `editor/anim_edit.zig`, `editor/anim_validate.zig` |
| Skeleton 2D | The rig (`.skel2d`) of the selected entity with a `Skeleton2D`. The Bones column lists the bones as a tree and edits the picked one: name, parent, rest position, turn, scale and tip. Add bone puts a child at the tip of the picked bone. A bone is deleted with its children, or its children take its parent and stay where they are. The Mesh column lists the parts, adds a part as a grid of triangles over a rectangle, binds a part or the picked vertices to the picked bone, and weights them by their distance to the two nearest bones. The Weights column shows up to 4 bones for each picked vertex, with a number for each weight. The tools take the clicks of the Scene view: Move bones drags a joint or a tip, Add bone puts a joint at the click and drags its tip, Pick vertices picks the nearest vertex (Shift adds), Paint weights adds, subtracts or smooths the weight of the picked bone under a brush with a radius and a strength. A vertex an edit touches is written with weights that sum to 1. While the panel is open the Scene view draws the bones, the picked bone in yellow, the edges of the mesh and a dot on each vertex, coloured by the weight of the picked bone from blue (0) over green to red (1). The clip list below samples a clip of the entity's `.clips2d` file on the rig as edited, at the time of the slider or playing, and the overlay shows that pose. The tools work on the rest pose. Every change is one undo step. Save writes the file in the form `skel2d.writeRig` gives it and builds the scene again so it shows the saved rig. A running game runs the saved file, never unsaved edits. Clips and masks name bones. Renaming a bone renames it in the `.clips2d` and `.animgraph` files of the rig: the clips and the graph of each entity of the scene that uses the rig, and the files of the folder that name no bone the rig lacks. The rig and those files are written at once, as one undo step that puts back the bytes each file had. Deleting a bone that such a file names asks first: drop its tracks and mask entries from the files, or leave the files, which then show as problems in the panel. The line beside Save names the files written, and a clip or graph file that does not load, which is left as it is, with its error; `editor/Skel2dEditor.zig`, `editor/skel2d_edit.zig`, `editor/joint_refs.zig` |
| Bone Map | The `.bonemap` of the selected entity's model, or of a clip library its `Animator3D` names (the rig list picks which). The roles are listed by body part, each with its joint, and with the guess when the guess differs. A role that an issue names is red, and `*` marks a role retargeting needs. Pick a role, then click a joint in the joint list to give it to the role. The filter narrows the list by name. A joint plays one role, so the entry of another role that named it goes. Use guess gives the role the joint its name suggests, Clear leaves it without one, Use guess for all drops every entry, and keep translation adds the role to `keep_translation`. The bar has `guess`, `retarget` and `hips_scale`, and shows the naming scheme the guess found. The Issues list has what `humanoid.resolve` and `sideIssues` report (a joint the rig lacks, a repeated joint or role, a joint on the other side of the model, a joint outside its limb chain) and the required roles without a joint. A click on an issue picks its role. The Scene view marks the joint of the picked role in yellow, and with "mark every mapped joint" every mapped joint: left roles blue, right roles red, centre roles green. The map of a library draws the library's rest skeleton at the entity. The preview retargets one clip of a library to the model with the maps as edited and poses the model at the time of the slider or playing. The entity needs an `Animator3D` for that. The pose goes back when the preview ends. Every change is one undo step. Save writes the file beside the model in the form `humanoid.write` gives it, bakes the retargeted clips again and builds the scene again. A running game runs the saved file, never unsaved edits. When an entry names a joint the rig no longer has, as after a model came back with the joint renamed, the Issues column renames it to a joint of the rig or drops it, in the map and in everything else that names it for the model: the masks of the graph files, and the fields of scene and prefab files whose hint is `.pick = .{ .joint = ... }` (`JointAttachment.joint`, `IkRig.hips` and the joints of its constraints), with prefabs and their overrides resolved and open tabs included. Only the name changes in a scene file; a drop leaves a single name empty and takes the name out of a list, and asks first when such a file names the joint. A graph, scene or prefab file that does not load is left as it is: the line beside Save and the Console name it with its error after the files written, and the question before a drop lists it. The map and those files are written at once, as one undo step that puts back the bytes each file had and removes a file it made; `editor/BonemapEditor.zig`, `editor/bonemap_edit.zig`, `editor/bonemap_store.zig`, `editor/joint_refs.zig`, `editor/joint_scenes.zig` |
| Render Graph | A Quality section (antialiasing and upscaling by name, see "Quality settings"), the passes in order with an on switch each (a disabled pass skips its drawing, its target is still cleared), the settings of the selected pass (the fields of its effect, or the parameters of its material with sliders and colour pickers, live), Save graph (`render.zon`) and Save material, and a Targets list with a samples selector (1x, 2x, 4x, 8x) for each target, and a target viewer: any render target as the frame left it, or `(output)`, the final image of the view, with channel select (RGB, R, G, B, A) and exposure in EV for float targets. The viewer draws even when no view panel is visible, so it follows every edit at once. The FXAA pass has a switch and sliders like any other pass. Shader hot reload messages go to the Console and a toast. A tab next to Profiler; `editor/GraphPanel.zig` |

### The 3D Scene view

A tab is 3D when its entities carry `Transform3D` and none carries
`Transform2D`; an empty file follows
`Options.new_entity_components`. The Scene view then draws the world through
`render3d` from an editor camera
into an image of the panel's size (`gfx.ViewRequest.view3d`; the editor builds
the 3D frame once for each
view, so the Game view keeps the game's camera and never shows an overlay). 2D
tabs are unchanged.
hero3d opens in it: `zig build hero3d -- --editor`.

| What | How |
|---|---|
| Camera | Right mouse drag looks; while it is held WASD fly, Q and E go down and up, Shift is faster, the wheel changes the speed. Alt and left drag orbit the pivot, middle drag pans, the wheel dollies toward the cursor. The view cube (top right, ImGuizmo) turns the view. The camera is editor state, never saved; the first view frames the whole scene, F or a double click in the Hierarchy frames the selection (eased move), a single click there centres on it |
| Select | Left click casts a ray: model triangles (the box when a model has more than 400k), colliders without a model by their shape (read through the registry, so any `Collider3D` layer enum works), lights, cameras and empty entities by their icon. Clicking the same spot again cycles through the hits. The Hierarchy follows |
| Gizmo | W move, E rotate, R scale (toolbar buttons show the mode), X or the toolbar switches global and local axes. Ctrl (Cmd) snaps: 0.5 m, 15 degrees, 0.1 (`View3d.snap_*`). The gizmo's matrix is converted into the entity's local `Transform3D` through its parent (`GlobalTransform3D.relativeTo`), only the part the mode changes. A drag is one undo step. Nothing can be edited while the game runs |
| Overlays | An XZ grid that fades with distance (Grid), light icons with the sun's direction, a point light's range and a spot light's cones, camera frusta, fog volume and decal boxes, collider wireframes (Outlines), the selection's box, the hovered object. All are ImGui lines projected from 3D and clipped at the camera plane |
| Assets | Dragging a scene file from Assets into the view puts it on the surface under the cursor, else on y = 0 |

The window needs no widget over the 3D view (ImGuizmo ignores clicks that land
on one), so
`ConfigWindowsMoveFromTitleBarOnly` is on and the view reads the mouse directly.

Toolbar: Play, Pause, Stop. Play saves the scene to memory, builds the game from
it and runs
its normal tick. Stop builds the scene again from that copy, so nothing the game
did stays. Edits and
saving are off while it runs. Ctrl+S writes the scene file in the source
directory; saving an
unedited scene gives the same bytes as the file. Ctrl+Z, Ctrl+Shift+Z undo and
redo, also across
Play and Stop.

### Hierarchy, new scenes and saving

Moving a parent in the Scene view (or the Inspector) moves its children: the
views draw world
transforms, which are brought up to date every frame in edit mode. The same
operations are commands of
the document, so tests and scripts drive them without a window:

```zig
try doc.reparent(sid, parent_sid, .world);           // 2D or 3D; .local keeps the local transform; null parent: top level (the root in a prefab tab)
const tab = try doc.newScene();                       // File > New scene: scenes/new_scene.scene, in its own tab
try doc.saveAs("scenes/hall.scene");                  // File > Save as...: writes the tab, keeps editing it under that name
const inst = try doc.saveSelectionAsScene(sid, "prefabs/lamp_set.scene");  // File > Save selection as scene...
```

`saveSelectionAsScene` writes the entity, its `ChildOf` descendants and their
prefab trees as a scene file
(the first entity is the root, at the origin) and replaces them with an instance
of that file that keeps
the scene id, name, parent and place. Anything that pointed at the root points
at the instance. A selection
that points across its edge, or is pointed at from outside anywhere but its
root, is refused with
`error.ReferencesOutside`; so is a node of an instance. A new file is served to
the prefab cache from
memory, so it works whatever the game's source is. All of it is undoable.

### Tabs, prefab files and styles

Every open file has a tab over the Scene view (double click a `.scene` in
Assets, or Open in the
Inspector). The game has one world, so only the active tab's entities exist; the
other tabs keep
their scene as text, with their own undo history, selection and camera.
Switching rebuilds the game
from the other tab's text. A tab shows exactly its file: the editor adds nothing
to it. Courier's systems and drawing skip the hero and camera work when the
scene has none (a sub-scene like `mine.scene` opened alone), and the editor
camera is used.

- A scene file (entities with `.id`) opens as the scene: Ctrl+S writes it like
  the main scene.
- A prefab file opens as one instance of itself in an empty scene
  (`prefab_root_id`, scene id 1), and
  edits the whole file as a tree. + Entity, Duplicate, a prefab dropped in the
  Hierarchy or the Scene
  view, and the new entity's parent all go under the selected node, else under
  the root; the top level
  is the root, so a move to the top level means the root and the root itself
  cannot be deleted, copied
  or given a parent. Ctrl+S writes the file with `scene.applyTabToPrefab`: new
  nodes (with their
  components and parent), deleted nodes and moved nodes, by local id, then the
  game is built again from
  the files, so every instance in the other tabs shows the new prefab when you
  switch to it, with its
  overrides on the other nodes. A save is no undo step; the edit just before it
  remembers the file text from before and after. Ctrl+Z on that edit puts the
  old file text back in
  memory (only this tab reads it; other tabs keep the file on disk, and the tab
  shows as unsaved) and
  undoes the edit; redo serves the saved text again, and the tab is clean once
  it equals the disk. The
  disk changes at the next save. What the
  file cannot hold is refused with a Console message and nothing is written: see
  `applyTabToPrefab`.
  A file that is a variant of a prefab with children takes no new node (add it
  to the base).
- The Inspector shows Apply to scene file and Revert to scene file on an
  instance (Revert keeps the
  position, rotation and scale of a 3D root as it keeps a 2D root's position,
  and is one undo step). Both, and Ctrl+S in a prefab tab, refuse with a console
  error when
  the prefab file (or one it is layered on) changed on disk after the scene
  loaded it, because
  instances and files are matched by node index. File > Reload files from disk
  reads them again.
- A string field with a texture hint shows a thumbnail and a `...` picker (png
  files below the asset
  root, filtered by folder and text). A field with the `.data` hint, like
  `Terrain.style`, also gets
  an expandable Style section with the style's fields (colours as pickers);
  editing it redraws the
  terrain at once, undoes, and is written by Ctrl+S next to the scene, in
  canonical form. Courier
  rebuilds the scene when the edit ends because outlines and tufts depend on the
  style.
- The animation module registers `.timeline`, `.animgraph` and `.anim2d` files
  as data files, over the
  stores the runtime loads them from. The picker lists them below the source
  folder and the Inspector
  accepts them, whether or not the file sits in the asset root. They have no
  Style section, because
  their tracks, states and clips are lists of structs.

### Context preview

A scene or prefab tab can show the scene that instances its file, greyed out
behind it, as its
environment: `mine.scene` opens with `chapter1.scene` around it. The editor
builds it for any game:
the context scene is loaded into a world of its own (the game's registry and
prefab source), never
ticked, with the instances of the edited file left out
(`editor.context.leaveOut`) and placed so the file
sits where it does in the parent (the instance's move, turn and scale are
undone, 2D and 3D). It is not
in the Hierarchy, cannot be picked, is never saved. The toolbar's Context switch
turns it on or off for
all tabs, and a menu picks the scene when several hold the file.

A scene counts when it holds the file directly (`.prefab = "<file>"`) or through
other files, up to 8
files deep (`hero.scene` in `stage.scene` in `chapter1.scene`: opening
`hero.scene` offers `chapter1.scene`
too). Files that name each other are walked once. The menu lists the editor's
main scene first when it
qualifies, then the nearest scene first, each level by name, and labels an
indirect one with the files
between, outermost first: `scenes/chapter1.scene (via scenes/stage.scene)`. The
first entry is the default.
The file is drawn where it ends up in the chosen scene, through the position,
turn and scale of every
level between, and every instance of it at any depth is left out, and nothing
else. When the scene holds
the file more than once, the preview uses the first (lowest scene id of the
holder, then file order) and
the toolbar says `N instances, the first is shown`; there is no way yet to
choose another.

Only the Scene view shows it. The commands go into the world layer's canvas
(`Options.world_layer`,
default `"world"`) marked `gfx.Canvas.context`, behind the tab's own (`z_bias`),
with their lights and
shadow casters (`gfx.Light.context`, `gfx.OccluderSegment.context`; a game that
draws the context world
adds them with `lights2d.gatherWorld(.{ .gfx = ctx.gfx, .w = world, .alpha =
alpha, .context = true, .shift = ..., .dim = ... })`); the Game view and every
frame without an
editor run the same canvas without them, so the Game view is pixel-identical
with the switch on and off
(the shots `editor_game_context_on.png` and `_off.png`, and a probe that
compares the recorded commands).

In a 3D tab the context is drawn by the renderer, with no game hooks. The
context scene's models are
placed so the file's root sits where the instance did (rotation and scale
included), the instances of
the file are left out, and `Render3d.setContext`
(`editor.context.attach3D`, once a frame) hands the
world to the renderer. Its models are drawn after the tab's own, in the Scene
view's frame only
(slot 1), with `render.context_dim` of colour and light taken out in the PBR
shader (`sys_fs_draw.draw.y`;
an effect with another shader draws them undimmed). Its lights and sun light the
whole view and its models
cast shadows. It is never ticked, so animated models stand in their bind pose.
The Game view's frame is
built without it. `zig build hero3d -- --editor --editor-shots=<dir>
--editor-context=<file>` opens a file in
a tab and saves the Scene view with the context off and on and the Game view on
and off.

What the context looks like comes from the game, through optional host hooks
about its own world data:

```zig
pub fn editorContextPrepare(g: *Game, world: *ecs.World, loaded: *const scene.LoadResult) ?*anyopaque // spawn-state setup
pub fn editorContextDraw(g: *Game, state: ?*anyopaque, world: *ecs.World, cv: *gfx.Canvas, style: editor.DrawStyle) void
pub fn editorContextFree(g: *Game, state: ?*anyopaque) void
pub fn editorShapesIn(g: *Game, world: *ecs.World, e: ecs.Entity, out: *editor.ShapeList) void
```

`cv` is already set up (tint, shift, z bias); `style.alpha` dims lights.
Courier's `editorContextDraw` runs
the same `render.zig` code as the real world against the context world: terrain,
props, enemies and
NPCs in their first frame, lanterns, crystals, planks, and lights. A game with
none of the hooks gets a
view of what the editor knows of any game. Every entity with a
`GlobalTransform2D` shows the texture of its
`Sprite2D` (see "2D sprites"), and the shapes `editorShapesIn` gives. An entity
with neither shows a marker.
The engine has no light or terrain drawing in the preview, so a game that wants
those implements
`editorContextDraw`.

### Opting in

A game implements a few methods and passes them in `main`:

```zig
pub fn editorWorld(g: *Game) *ecs.World
pub fn editorScene(g: *Game) e.editor.SceneRefs               // .{ .prefabs = &g.prefabs, .loaded = &g.scene_loaded.? }
pub fn editorReload(g: *Game, bytes: []const u8) void         // tear down, rebuild from these scene bytes
pub fn editorFiles(g: *Game) *e.scene.Source                  // the slot for the files the editor serves from memory
// optional
pub fn editorFinalize(g: *Game, ent: ecs.Entity) e.editor.Rebuild   // after an edit; .scene asks for a rebuild
pub fn editorPlay(g: *Game) void                              // after Play rebuilt the scene (skip a title screen)
pub fn editorShapes(g: *Game, ent: ecs.Entity, out: *e.editor.ShapeList) void  // outlines to draw and pick by
pub fn editorData(g: *Game) []const e.scene.DataSet                               // data files (styles) the Inspector edits
pub fn editorDataChanged(g: *Game, set: usize, path: []const u8) e.editor.Rebuild
pub fn editorOverlay(g: *Game, world: *ecs.World) void        // debug shapes for the Scene view, see "Debug drawing"
```

```zig
if (comptime e.build_options.editor) {
    if (hasFlag(args, "editor")) {
        const ed = try e.editor.Editor.create(.{ .gpa = gpa, .config = .{
            .host = e.editor.Host.from(Game, &game),
            .scene_path = "scenes/chapter1.scene",
            .source_dir = e.fileio.project_dir,
            .grid = 48,
        }, .gfx = ctx.gfx, .assets = ctx.assets });
        defer ed.destroy();
        return ed.run(app_game, app_config);
    }
}
```

The editor is an object the caller owns: `create` allocates it with `gpa`,
`run` hosts the app loop with it, and `destroy` frees it. Its panels, its
console and the document are fields of it, so nothing of the editor outlives
it.

`editorReload` must read the prefab files again (the editor writes them; a game
that keeps its
`Prefabs` across a reload gets them refreshed by the editor first) and must read
`bytes` instead of the file for every later load;
Courier does it in
`examples/courier/scene_load.zig` (`setOverride`) and `editor_support.zig`.

`editorFiles` is required. A host without it does not compile. It returns a
`scene.Source` the game owns, `scene.Source.none` until the editor sets it.
The editor points it at the files it serves from memory: a prefab it wrote
somewhere the game does not read from, or the old text of a prefab while an
undo went back past its save. The game reads the slot ahead of its own source
in every `Prefabs` it builds:

```zig
files: e.scene.LayeredSource = .{ .first = e.scene.Source.none, .second = own_source },

pub fn editorFiles(g: *Game) *e.scene.Source {
    return &g.files.first;
}

g.prefabs = e.scene.Prefabs.init(gpa, &g.registry, g.files.source());
```

A game that is its own host and reads through `ctx.source` returns
`ctx.editor_files`. The editor prints an error in its console when a file it
serves does not read back through the game's `Prefabs`.

`editorFinalize`
returns `.scene` when the
edit changes what other entities derive from (Courier's solids, zones, spawn
points); the editor then
rebuilds once the edit ends, not on every frame of a drag.
Without `editorShapes` an entity shows as a point at its `Transform2D`.

The editor moves, parents and places entities through the engine's
`Transform2D`,
`Transform3D` and `ChildOf` types. It finds them in the registry by type, so an
alias is fine. A game that registers none of them can still edit fields.

A scripted session (screenshots for docs, a smoke test) is a hook the game gives
in `Options.script`: `.{ .ctx = &state, .step = step }`. The editor calls
`step(ctx, session, frame)` once per frame. `session` is an `editor.Session`:
`select`, `selectAndFrame`, `screenshot`, `openTab`, `scrollInspectorTo`,
`setContext`,
`openRowMenu`, `selectGraphTarget`, `setMaterialParam`, `quit` and the document
through
`session.doc()`. Courier's script is `examples/courier/editor_script.zig`.

### How it works

- Undo. A field edit is a command with the scene id, the component and its bytes
  before and after;
  a drag or typing merges into one. Bytes own their strings and name entities by
  scene id, so they
  survive a rebuild. Create, duplicate, delete, add or remove a component and
  add a prefab store
  the scene text before and after and hand it to `editorReload`. `doc.zig` holds
  all commands and
  has no ImGui, so `editor/tests.zig` and `zig build courier-check -- --headless
  --editor-probe`
  drive them directly.
- Temporal antialiasing. A graph with an enabled `taa` pass runs it in the 3D
  Scene view too. Each view keeps
  its own jitter state, previous view matrices and history, so the Scene view's
  editor camera is jittered, reprojected
  and cut like the game's: the history starts again at a jump of the editor
  camera (more than 5 m or about 50
  degrees in a frame), when the view was not drawn the frame before (a hidden
  tab), and at
  `ctx.gfx.r3d.resetHistory()`. A model's own motion comes from the poses
  the game view already recorded, so
  moving a model in the Scene view is reprojected. The models of a tab's context
  are drawn still. FSR2 keeps
  no history in the Scene view and does not jitter it.
- Rendering. `ctx.gfx.requestView` asks for a view; with an editor the graph
  runs
  once per visible view into
  its own RGBA8 image (`ctx.gfx.viewImage`), and the interface is drawn into the
  window afterwards
  (`ctx.gfx.postFrame`). The Scene view has its own camera and draws the world
  layers only (layers the
  graph draws in screen space, like the background, foreground and HUD, are laid
  out for the game's
  camera). The Game view's size is the size the game records its frame for.
- Screenshots (`ctx.gfx.requestScreenshot`) of an editor frame capture the whole
  window (Metal and GL).
  `--editor-shots=<dir>` plays Courier's scripted session
  (`examples/courier/editor_script.zig`) and saves thirteen: two of the Render
  Graph panel, then default, selected, moved (`--editor-select=<id>`), a floor
  with its style (`--editor-floor=<id>`), a prefab tab
  (`--editor-prefab=<path>`), the Inspector on a capsule collider
  (`--editor-capsule=<id>`), the row menu of that entity with Open scene open,
  a sub-scene tab (`--editor-subscene=<file>`, centred with
  `--editor-subfocus=<id>`) without and with its context, and the Game view
  with the context on and off. Without the id flags the session finds its
  entities by name (`signpost 1`, `parade yard`, `hero`), so it keeps working
  when the
  scene's ids change. The session checks itself and exits with 1 when an edit
  does not show in the document, a picture is missing, or a pair of pictures
  that must differ or be equal is not. It runs with seed 1 unless `--seed`
  says otherwise, so two runs offscreen save the same bytes.
- Tabs. A panel never opens, switches or closes a tab while it draws: the change
  rebuilds the world and
  the entity list the panel is walking. `ed.tabs.request(ed, path)` and
  `ed.tabs.requestNew()` queue it, and
  `ed.tabs.applyRequests(ed)` runs it at the start of the next frame, next to
  the tab
  bar's own requests.
- Inspector widgets. Every widget has an ID of its own (a struct, union payload,
  array element or
  optional payload pushes one); `editor.id_check.run(gpa, &registry)` draws
  every component headless
  and counts duplicates. Courier's tests, `zig build test-hero3d` and the editor
  tests call it.
- Optionals, unions and sparse enums are edited through accessors the registry
  generates in `Field` (`opt`, `un`, `values`), not by layout.
- Limits: slices cannot be resized, a node of a
  prefab tree cannot be
  deleted on its own in a scene tab (a prefab tab can delete it from the file).
- Paths. The editor builds the path of every file it reads, lists or saves from
  `source_dir`
  (`Doc.sourcePath`) or from the folder of a data set (`Doc.dataPath`), never
  from the working directory.
  `source_dir` defaults to `fileio.project_dir`. A path typed in Save as or Save
  selection as scene is a
  name below the source folder. An absolute path below that folder is accepted
  and stored as that name
  (`Doc.sourceName`); an absolute path outside it is refused.

## Debug drawing

`enginex.debug` draws lines, arrows, boxes, spheres, circles and crosses over
the game. A game or an engine module appends shapes during a tick or while it
records a frame. It writes no render code and the render graph needs no pass.

```zig
const dbg = e.debug.of(&world);
dbg.line(a, b, .{ .color = .rgb(1, 0, 0) });
dbg.arrow(pos, pos.add(velocity), .{});
dbg.box(bounds, .{ .depth_test = false });          // drawn on top of the scene
dbg.orientedBox(center, half, rot, .{ .ticks = 60 }); // stays for 60 ticks
dbg.sphere(center, radius, .{});
dbg.circle2d(pos, 24, .{});                           // 2D world coordinates
```

| Call | Shape |
|---|---|
| `line`, `polyline` | Segments between 3D points. `polyline` takes `closed`. |
| `arrow` | A line with a head at its end. |
| `box`, `orientedBox` | The edges of an `Aabb`, or of a box with half sizes and a rotation. |
| `sphere`, `circle` | Three circles about the axes, or one circle in the plane of a normal. |
| `cross` | Three axis lines through a point. |
| `line2d`, `arrow2d`, `rect2d`, `orientedRect2d`, `circle2d`, `cross2d`, `polyline2d` | The same in 2D world coordinates. |

`Style` has `color` (sRGB as written), `depth_test` (3D only, default true) and
`ticks`. With `ticks = 0` a shape appended during a tick stays until the next
tick starts, so a frame between two ticks still shows it and two ticks in one
frame do not draw it twice. A shape appended while the frame is recorded is
drawn in that frame only.

Each world has its own list, a resource that `debug.of` creates on first use.
The lists belong to the debug shapes of the run, `ctx.run.debug`, which a world
finds through its link to the run (`World.init` with `.link = &ctx.run.link`). A
world with no link is drawn by nothing, so its handle does nothing. Call
`debug.install(&world)` once when the first shape comes from a system. A
system that runs beside others takes `ecs.Res(debug.List)` and draws through
`debug.from(list.get())`. Every thread of the world's pool appends to its own
buffer. The frame joins the buffers in thread order and, when a parallel job
appended, sorts the joined segments by their bytes, so the list is the same for
0 and for N workers.

The engine draws every list inside the present pass, after the last effect of
the graph and under the screen-space layers of that pass. The colours are the
ones given: tonemap, glow, depth of field and the temporal passes never see the
lines, so TAA and FSR2 do not smear them. A line is a quad 1.5 points wide
(`ctx.run.debug.line_width`) with a soft edge, on every backend. 3D lines use
the
view's projection without the TAA jitter. A view with a depth tested line gets
one more depth pass of its opaque meshes, at the size of the output, and the
pixel shader compares against it. That pass works with a multisampled or a
scaled scene depth, and it is skipped in a frame without depth tested lines.
Masked and blended meshes do not hide a line. 2D lines use the world transform
of the output's 2D view.

`-Ddebug-draw=<bool>` compiles it. The default is true for Debug builds and
false otherwise, and `GameOptions.debug_draw` overrides it. Without it every
call is an empty function and `debug.compiled` is false.
`ctx.run.debug.enabled = false` turns it off at run time: nothing is appended
and nothing is drawn. The editor
has a Debug checkbox for it.

In the editor the Scene view and the Game view draw the list of the game's
world. A game can also draw for the edited world, where no system runs:

```zig
pub fn editorOverlay(g: *Game, world: *ecs.World) void {
    const d = e.debug.of(world);
    _ = nav3d.drawMesh(world, d, .{}); // any code that draws into `d`
}
```

The editor calls it once per frame while the Scene view is visible. Its shapes
show in the Scene view only, 2D or 3D, depth tested against the scene.
`zig build hero3d -- --editor --debug-draw` shows the wolf's route and ranges.

`zig build test-checks3d-debugdraw` checks a line in front of a wall, a depth
tested box behind it, the same box with the depth test off and a 2D circle in
screenshots.

## Audio

`enginex.audio` mixes WAV sounds and MP3 streams on three buses (`music`,
`ambience`, `sfx`). The runner owns the `audio.Mixer` of a run, and a game gets
it as `ctx.audio`. A call that starts a voice returns a `Handle`. A game keeps
the handle and passes it to everything else. Two systems that both stream get
two voices, and a handle whose voice ended does nothing, even when another
sound has taken the voice since.

```zig
const e = @import("enginex");
const files = &ctx.assets.files;
const hit = e.audio.Sound.load(files, "audio/sfx/hit_0.wav").?;
_ = ctx.audio.play(hit, .{ .volume_db = -3, .pitch = 1.05 });

const song = e.audio.StreamData.load(files, "audio/music/title.mp3").?;
const music = ctx.audio.stream(song, .{ .bus = .music }) orelse .none;
ctx.audio.fadeOut(music, 2.0);
```

`stop`, `isPlaying`, `setVolumeDb`, `fadeTo` and `fadeOut` take the handle.
`play` and `stream` return null when every voice is busy. A mixer without an
audio device (`--headless`, or `.audio = false`) still starts and ends voices;
`activeVoices()` and `activeStreams()` report them. A mixer opened with
`device = false` decodes and mixes with no device, and the caller pulls the
samples with `mix`; `zig build -Doptimize=ReleaseFast audio-bench` times the
mixer that way.

`AudioSource` plays a sound or stream from a scene file. It has no position:
positional audio is a later item.

```zig
.AudioSource = .{ .asset = "audio/music/amb_mine.mp3", .loop = true, .bus = .ambience, .play_on_start = false },
```

| Field | Meaning |
| --- | --- |
| `asset` | A `.wav` (a sound) or `.mp3` (a stream) below the asset root. The editor lists such files. |
| `volume_db` | The voice's volume; a change applies while it plays. |
| `loop` | Repeat until stopped. A sound that does not loop ends and sets `playing` to false. |
| `play_on_start` | Whether the entity starts playing on its first tick. |
| `bus` | `music`, `ambience` or `sfx`. Only `sfx` goes through the reverb and the compressor. |

A game starts or stops a source with its `playing` field, which is not saved:
`source.playing = true` plays (again), `false` stops. The field works from
code, from a tween and from the editor alike, and the voice handle stays inside
the component. Destroying the entity or removing the component stops the voice.
The game runner installs the system; a game that makes its own world calls
`ctx.audio.install(&world)`. Courier's ambient loops are `AudioSource`
components
on the `outpost` and `mine` prefabs; its music crossfades in code, with handles.

## Input and gamepads

`src/input.zig` has a generic action map. A game declares its own action
enum and binds
keys, gamepad buttons and stick or trigger directions to each action:

```zig
const Act = enum { left, right, jump };
var map = e.input.ActionMap(Act){};
map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
map.bind(.left, &.{ .{ .key = .A }, .{ .button = .dpad_left }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
map.setDeadzone(.left, 0.3);
```

The runner owns the keyboard, mouse and pad state of the run as an
`input.State`, and a game gets it as `ctx.input`. Call `map.update(ctx.input)`
at the start of each physics tick. Then `pressed`,
`justPressed`,
`justReleased`, `strength` and `axis(neg, pos)` read the state. Actions
listen to every connected pad. Courier's bindings are in
`examples/courier/controls.zig`.

`ctx.input` also answers direct questions: `keyDown`, `keyJustPressed`,
`mouseDelta`, `mouseScroll`, `mousePos`, `mouseDown`, and `look(dt)`, which
turns the mouse and the right stick into radians for a 3D camera rig. A test
makes its own `input.State` and feeds it events with `onEvent`.

`ctx.input.pads` (`gamepad.Pads` in `src/gamepad.zig`) gives direct access to
up to four pads with an Xbox
layout. The engine
polls them once per tick and logs connects and disconnects. The backends are
the GameController framework on macOS (Xbox, PlayStation and Switch Pro
controllers over USB or Bluetooth), XInput on Windows and evdev on Linux (Xbox
pads and pads with the same layout, read from `/dev/input`, so the user needs
read access to the event nodes). Another platform needs one C function,
`gp_native_poll` in `src/gamepad/gamepad_native.h`, and a line in
`enginex-build/game.zig` to compile it. `zig build gamepad-probe` prints what
the action map sees from
each connected pad.

## 3D

`src/render3d/` adds a 3D renderer on the same ECS and render graph. The
`hero3d` example (`examples/hero3d/`) shows it: a skinned hero and wolf, PBR
props, 86 point and spot lights, a sun with cascaded shadows, spot shadows and
point shadows.

- Components: `Transform3D` (same hierarchy rules as 2D, `setParent3D`),
  `Mesh3D`, `Animator3D`, `MorphWeights`, `JointAttachment`, `IkRig`,
  `DirectionalLight3D`, `PointLight3D`, `SpotLight3D`, `Environment`,
  `FogVolume`,
  `Decal`, `GpuParticles3D`, `ParticleCollider`, `Trail3D`, `Camera3D`,
  `ThirdPersonOrbit` and `FirstPerson`.
- Models: glTF 2.0 and `.glb` through vendored cgltf. Meshes, skins, clips,
  metal-rough PBR with ORM packing and embedded or external textures.
  `builtin:ground` and `builtin:cube` need no file.
  Levels of detail from `MSFT_lod` or made with meshoptimizer (see "Mesh level
  of detail").
  A skin may have up to 256 joints (see "Skeletal animation").
  Morph targets are blended (see "Morph targets").
- Animation: clips with crossfade, loop or once, and root motion
  (off, extract or apply). See "Skeletal animation" below.
- Lighting: clustered forward, 16x9x24 clusters, up to 64 lights per cluster and
  1024 lights. A compute shader bins the lights.
- Shadows: sun cascades, spot lights and point lights. Every light casts shadows
  by default (`cast_shadows = true`); set it to false for small fill lights so
  they leave the budget to the lights that matter. A shadowed point light gets
  six 90 degree depth faces, packed as tiles in one 2D target (6 across, 4 down:
  face = column, shadow slot = row; the tile is the smaller of width / 6 and
  height / 4, so a 3072 x 2048 target gives 512 texel tiles). The
  `point_shadows` stage of the render graph (a `depth` target, read by the lit
  passes) turns them on; a graph without it has none and the lights stay
  unshadowed. At most 4 lights per frame get faces: the lowest distance to the
  camera over range, ties by entity. A face with no casters, or that the view
  cannot reach, is not drawn. `PointLight3D.depth_bias` is in metres along the
  face axis; the normal offset follows the texel size at the fragment's
  distance. `ctx.gfx.r3d.settings.point_shadows = false` turns them off to
  compare. Counters: `render3d.point_lights`, `render3d.point_faces`,
  `render3d.point_draws`. Not done: caching the faces of lights that do not
  move, soft edges beyond the 3 x 3 PCF (the sun and spot lights have the
  rotated disk above).
- Sun and spot shadows are filtered with 8 hardware-compared taps on a Vogel
  disk, rotated per pixel by interleaved gradient
  noise. The radius is 2 texels of the cascade, and it follows the view depth
  between the cascades, so an edge keeps its
  width in metres across a seam. The rotation changes every frame only while a
  temporal pass (TAA or FSR2) runs and
  averages it; with none, a still camera shows the same dither in every frame.
  `DirectionalLight3D.angular_size_deg`
  (0; the real sun is about 0.5) and `SpotLight3D.radius` (0 m) soften the edge
  with the distance from the caster to the
  lit surface, found by a search for blockers and then a wider disk (at most 10
  texels); a contact stays sharp. 0 keeps the
  plain 2 texel filter. Volumetric fog takes the same filter.
- Shadow bias is in metres for every light: `SpotLight3D.depth_bias` (0.02)
  along the axis of the cone and
  `DirectionalLight3D.depth_bias` (0.02) along the light, in every cascade. A
  shadow starts that far from its caster
  and no farther, at 2 m or 12 m from a spot light and in any cascade. The
  shader converts the length to depth for
  each cascade and each distance. `DirectionalLight3D.normal_bias` (1.5) is in
  texels of the cascade, because the
  offset a flat surface needs follows the texel; a spot light's normal offset is
  2 cm. A back face of a double-sided
  mesh is offset along the side the light reaches. The sun's cascades are fitted
  to the `sun_shadow` target the
  graph has: a cascade is a quarter of it. `--shadow-bias-check` (build step
  `test-hero3d-shadow-bias`) measures the
  gap at the foot of a cube, acne on a grazing floor and on the back of a
  double-sided quad, and the cascade fit.
- Draw distance: a range of distances per `Mesh3D`, with a dither fade, and a
  per-mesh shadow distance (see
  "Draw distance").
- Occlusion culling: meshes hidden behind large opaque meshes are not drawn (see
  "Occlusion culling").
- Sky and image based lighting: an `Environment` component and a `sky` stage in
  the render graph (see
  "Sky, ambient light and reflections").
- Screen space ambient occlusion and distance fog (see "Ambient occlusion and
  fog").
- Volumetric fog on a froxel grid, lit by the sun, the lights and their shadow
  maps, with local `FogVolume`
  entities (see "Volumetric fog").
- Decals: a `Decal` entity projects albedo, normal, ORM and emission textures
  onto the surfaces in its box (see "Decals").
- Screen-space reflections of the `Environment`, in fragment shaders (see
  "Screen-space reflections").
- Cameras: `ThirdPersonOrbit` (with a collision callback) and `FirstPerson`,
  under the same brain with priorities and blends as 2D.
- Temporal antialiasing, a render scale, FSR2 upscaling and SMAA (see
  "Antialiasing", "Render scale", "FSR2 upscaling" and "SMAA").
- Render graph: a `scene3d` pass kind, a `depth` image format, `.static_mesh`
  material layout and a `cull` field.

- Vec3 is a scene field kind: files write `.pos = .{ x, y, z }` (the named form
  `.{ .x = 1 }` also loads, as for
  `Vec2`). Rotations are degrees: `.rot_deg = .{ pitch, yaw, roll }` for a
  `Transform3D`. The inspector edits both with
  drag fields.
- Textures get a full mip chain at load (sampled trilinear, 8x anisotropy),
  images decode on the worker pool
  and a model's images upload together, so a launch shows a loading frame within
  ~100 ms and the first real
  frame within ~300 ms (ReleaseFast, M4). `--report-startup` prints where launch
  time goes.
- A frame is built from what exists when it is drawn: the 3D render hook of
  `render3d.install` gives new entities their world
  transform and loads their models, and places the cameras on the first call, so
  a
  frame that comes before the first tick is complete.
- `render3d.collider` makes physics shapes from models: `ModelCollider` (hull,
  mesh or box, in scene files) and
  `shapeFor`. A scene saves the built `Collider3D` with a mesh id that only its
  own world knows, so every world
  that loads the scene builds the collider again.
- GPU time: on macOS the sum of `GPUEndTime - GPUStartTime` of the command
  buffers sokol commits (a hook on the queue class, no sokol patch), so display
  waiting is not counted; `GL_TIME_ELAPSED` queries on Linux GL; timestamp
  queries on Linux Vulkan (`gpu_ms` in bench reports). Apple GPUs change their
  clock with load, so repeat runs and compare medians.

Limits: animation steps at the 60 Hz tick, only graph output 0 renders in 3D,
masked and blended primitives cast no shadows, normals assume
uniform scale. The editor opens 3D scenes (see "The 3D Scene view"). A tab with
no
game camera, such as a prefab, does not tick the simulation. The Game view
draws from a camera at the origin and shows little. The Scene view draws the
tab from the editor camera.

### Draw distance

A `Mesh3D` can be drawn only within a range of distances from the camera, and
can stop casting shadows at a
distance. Without these fields set a mesh is drawn and casts shadows at every
distance.

```zig
.Mesh3D = .{
    .mesh = "props/tree.glb",
    .visibility_range_end = 80,
    .visibility_range_end_margin = 10,
    .visibility_range_fade_mode = .self,
    .shadow_distance = 30,
},
```

| Field | Default | Meaning |
| --- | --- | --- |
| `visibility_range_begin` | 0 | Metres from the camera to the centre of the mesh's bounds from which it is drawn. |
| `visibility_range_end` | 0 | Metres past which it is not drawn. 0 is no limit. |
| `visibility_range_begin_margin` | 0 | Fade in over this many metres past the begin. |
| `visibility_range_end_margin` | 0 | Fade out over this many metres before the end. |
| `visibility_range_fade_mode` | `.disabled` | `.disabled`, `.self` or `.dependencies`. |
| `visibility_parent` | none | An entity with `.dependencies` whose fade this mesh follows. |
| `shadow_distance` | 0 | Metres past which it casts no shadow. 0 is no limit. |
| `shadow_distance_margin` | 2 | The shadow fades out over this many metres before `shadow_distance`. |

- `.disabled`: drawn or not. A margin is hysteresis: a hidden mesh comes back
  only that far inside the range,
  a shown one stays that far outside it, so a camera resting on a limit does not
  flicker.
- `.self`: the mesh fades itself over the margins.
- `.dependencies`: the mesh itself is drawn or not as with `.disabled`. The
  meshes that name it as their
  `visibility_parent` fade by what its fade leaves: gone while it is solid,
  whole when it is out of range.
  Give a far proxy of a group `.dependencies` and make the detailed meshes of
  the group its dependents, and the
  detail crosses over to the proxy without a hole.
- A mesh outside its range casts no shadow. Inside it, `shadow_distance` limits
  the shadow alone.
- The camera's `far` plane still applies, and `Environment` SDFGI ignores the
  range: a static mesh stays in the
  field whether it is drawn or not.

How a fade is drawn: the pixel shaders keep a share of the mesh's pixels by an 8
x 8 ordered pattern fixed on the
screen (and on the shadow map), so a fade is 64 steps with no extra pass and no
sorting. Without temporal antialiasing the pattern shows as a fine
screen door; with it the pattern averages out. A mesh in a fade is its own draw,
so a few fading meshes cost a few
more draws. The depth prepass, the velocity pass, the reflection pass and the
shadow maps dither with the same
weight, so ambient occlusion, motion vectors and shadows agree with the picture.

Counters: `Stats.range_culled` (meshes kept out by the range), `Stats.faded`
(meshes in a fade) and
`Stats.shadow_culled` (shadows dropped by the distance); the profiler has
`render3d.range_culled` and `render3d.faded`.
`zig build bench-checks3d -Dcheck=distancebench` times a 60 x 60 field of props
drawn to any distance (`all`) and
with a draw distance of 80 m, a fade of 10 m and a shadow distance of 40 m
(`limited`). `test-checks3d-distance` backs a
camera away through a fade and compares every 16 x 16 block of a frame series
with the mix of the picture with and
without the mesh.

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

A model can carry coarser versions of its meshes. The renderer draws the
coarsest one whose error, projected on the
screen, stays under a threshold, so a far prop costs a fraction of the
triangles. Level of detail is off until
`ctx.assets.models.lod.enabled` is set: with it off no level is made and every
mesh draws level 0.
Turning it on or off while models are loaded works: at the start of the next
frame the loaded models get their
generated levels made, or dropped (a file's own levels stay). `levels`, `ratio`
and `max_error` work the same way:
a change remakes the generated levels. All of it happens in one frame: about 45
ms for the hero and 100 ms for
hero3d's whole level (ReleaseFast), so change these settings at a load screen,
not in the middle of play.

```zig
ctx.assets.models.lod.enabled = true;
ctx.assets.models.lod.threshold_px = 1;   // the default
// per object: 2 holds a mesh to half the error, 0.5 allows twice as much
.Mesh3D = .{ .mesh = "props/rock.glb", .lod_bias = 0.5 },
```

Where the levels come from, in this order:

- The file's own: glTF `MSFT_lod`. A node that names other nodes in `ids` gets
  their meshes as its levels (a
  primitive takes the range of the level's primitive with the same material);
  the level nodes are not drawn on their
  own. The node's `extras.MSFT_screencoverage` says where each level starts (a
  fraction of the screen height); without
  it a level starts at half the coverage of the one before. A skinned mesh takes
  no `MSFT_lod` levels; the ones made at import apply to it.
- Generated at import, when the file has none: meshoptimizer's simplifier (MIT)
  makes up to `levels` coarser
  index lists of every primitive from the full one. It never moves or adds a
  vertex, so a level is another range of
  the same index buffer and a switch changes one draw range. The normal, the
  texture coordinates and, on a skinned
  mesh, the joint weights steer the collapses, so texture seams and hard edges
  cost more to collapse than flat
  parts. A level that saves under 10 % of the one before is dropped. Import
  takes a few milliseconds a model, on the
  loading thread.

Each level has an error: the largest distance its surface strays from the full
mesh, in model units. The renderer
projects it on the screen with the object's scale, its distance and the camera's
field of view (or ortho size) and
the framebuffer height. A level is used while the error is within `threshold_px`
/ (`bias` x `lod_bias`) pixels.

| Setting (`ctx.assets.models.lod`) | Default | Meaning |
| --- | --- | --- |
| `enabled` | false | Make levels for every model and pick them when drawing. |
| `threshold_px` | 1 | Screen error a level may have, in pixels. |
| `bias` | 1 | Global multiplier on quality: above 1 keeps finer levels, below 1 takes coarser ones. |
| `hysteresis` | 0.15 | A level changes only once the error is this fraction past the threshold. |
| `shadow_scale` | 2 | Shadow maps allow this many times the error, so they use coarser levels. |
| `levels` | 3 | Coarser levels to make (at most 5). |
| `ratio` | 0.5 | The share of indices a level keeps of the one before. |
| `max_error` | 0.05 | Error limit of a level, as a fraction of the primitive's size. |

`Mesh3D.lod_bias` (default 1) is the per-object multiplier. `Asset.finest_lod`
(default 0) is a floor on
the level of one model: a streamer that has loaded only the coarse data of a
model raises it, and sets it back
when the rest arrives.

How a switch stays out of sight: the camera's level and the shadow's each carry
hysteresis from frame to frame
(`Mesh3D.rt.lod`), so a camera resting at a threshold does not flip a mesh
between two levels. The threshold
sets how big a switch can be (a level's error is at most that many pixels).
There is no crossfade between
levels: a switch changes silhouette and shading by under a pixel at the default
threshold, which the frame series
below measures. The levels of one mesh draw as one batch per level; the depth
prepass, the velocity pass and the
shadow maps use the same level of an item as the colour pass, so they agree.
SDFGI bakes level 0.

Counters: `Stats.triangles` and `Stats.shadow_triangles` (submitted to the
camera's and the shadow maps' lists, after
level of detail); the profiler has `render3d.triangles` and
`render3d.shadow_triangles`.
`zig build bench-checks3d -Dcheck=lodbench` times a 60 x 60 field of props with
levels of detail off (`off`) and on (`on`). `test-checks3d-lod`
backs a camera away from a prop through all its levels and compares every 16 x
16 block of a frame series with the
same series at level 0: no block may depart from level 0's own change by more
than a bound in a frame, in the
frames where a level changes, and a camera swaying over a threshold may change
the level at most twice.
The runs `coarse` and `hysteresis` of `test-checks3d-lod` use a far too coarse
threshold, or no hysteresis; both must fail.

### Occlusion culling

A mesh that the meshes in front of it hide completely is left out of the draw
lists. It is off by default.

```zig
ctx.gfx.r3d.settings.occlusion_culling = true;
```

| Setting (`ctx.gfx.r3d.settings`) | Default | Meaning |
| --- | --- | --- |
| `occlusion_culling` | `false` | Turns it on. |
| `occlusion_width` | 256 | Texels across the depth buffer; the height follows the aspect. Fewer is faster and culls less. |
| `occlusion_triangles` | 30000 | Triangles the occluders of one view may use. |
| `occlusion_min_screen_share` | 0.004 | A mesh is an occluder when its bounds cover this share of the screen or more. |

How it works:

- The large opaque meshes of the view are rasterised on the CPU into a small
  depth buffer, nearest and largest first,
  until the triangle budget is spent. A mesh that does not fit in what is left
  is not an occluder.
- The buffer is built from the camera that draws the frame, then a pyramid of
  the farthest occluder depth in each
  block is made from it (a hierarchical Z). The bounds of every mesh are tested
  against the pyramid before the mesh
  goes into a draw list.
- Nothing is read back from the GPU and there is no history, so it works the
  same on Metal, Vulkan and GL.
  A camera cut, a fast turn or a moving occluder needs no special case: the
  first frame after a cut is tested like
  any other, because the buffer is made from that frame's own view.
- Only static, opaque meshes with the default material occlude. A skinned mesh
  is occluded (and with the `skip_hidden` switch of `anim_lod` is not evaluated
  while it is) but occludes nothing, and neither does a mesh with a blended or
  alpha
  tested primitive (those primitives are skipped), a mesh with its own material
  effect and a mesh in a fade do not.
  A one-sided mesh occludes only from its front, as it is drawn.
- Shadows keep their own culling: a hidden mesh still casts into the cascades
  and the shadow maps. SDFGI,
  decals and asset streaming do not look at it either.

It never culls what can show. A texel is covered only when its centre is inside
a triangle and the buffer is then
eroded by one texel with a 3 x 3 maximum (so an occluder's outline gives up a
texel, and a slanted occluder counts
as far away as it gets in the texel); a mesh must be 0.5 % of its distance and 5
cm behind the occluder; a mesh whose
bounds reach the near plane counts as in view. The cost is that a mesh peeking
out by less than a texel
(about 0.4 % of the screen width) is drawn though it is hidden.

Cost and gain, `zig build bench-checks3d -Dcheck=occlusionbench` times 1600
props behind one wall with culling off (`plain`) and on (`culled`), and with
`ctx.gfx.r3d.settings.shadows = false` (`plain_noshadows`, `culled_noshadows`).
The shadow maps still draw every prop.

Counters: `Stats.occlusion_culled` (meshes it kept out of the view),
`Stats.occluders` and
`Stats.occluder_triangles`; the profiler has `render3d.occlusion` (the zone),
`render3d.occlusion_culled` and
`render3d.occluder_triangles`. `Stats.visible` and the draw counts are after it.

`zig build bench-checks3d -Dcheck=occlusionbench` puts a wall in front of a 40 x
40 field of props and times it with culling off and on, with
shadows and without (`ctx.gfx.r3d.settings.occlusion_width` and
`occlusion_triangles` set the depth buffer). `test-checks3d-occlusion` shoots a
camera path past a wall (a walk along it, a fast turn, cuts to places behind the
wall,
under the ground, against it and inside it, a prop that walks out from behind it
and a wall that slides away) with
culling off, off again and on, and compares every 16 x 16 block of every frame
of the on run with the off run.

Not done:

- A Hi-Z from last frame's depth, reprojected. It needs a GPU read-back, which
  sokol has no call for on Vulkan, and
  it pops on a cut, so the buffer is made on the CPU from the current view
  instead. SSR keeps marching without a pyramid.
- An occluder proxy: a low-poly stand-in for a detailed building. A mesh over
  the triangle budget is not an occluder.
- The editor's context world neither occludes nor is culled.

### Colours

Every `Color` is sRGB as written, in a scene file (`"6e8bb3"` or `.{ 0.43, 0.55,
0.7 }`) and in Zig
(`Color.hex("6e8bb3")`, `Color.rgb(...)`, the fields of a component).
`Color.hex` and the scene parser
store the channel over 255 and do no conversion, so a colour is the same number
whichever way it is
written, and the inspector shows and saves what is stored.

- 2D draws a colour as it is. The 2D pipeline does no sRGB conversion, so a
  sprite, text, UI and a 2D
  light show the colour they were given.
- 3D lights with the linear value. The renderer converts each colour it lights
  with exactly once, when
  it uploads it, with `Color.toLinear()` (the sRGB transfer function on each
  channel, alpha unchanged;
  a channel above 1 follows the same curve). `Color.fromLinear(r, g, b)` goes
  the other way, for a colour
  whose linear value is known. The tonemap converts the lit image back to sRGB
  for the window.
- What 3D converts: the `color` of `DirectionalLight3D`, `PointLight3D` and
  `SpotLight3D`; the `Environment`
  colours `zenith`, `horizon`, `ground`, `ambient_color`, `fog_color`,
  `volumetric_fog_albedo` and
  `volumetric_fog_emission`; and the `albedo` and `emission` of a `FogVolume`.
  Everything after the upload
  (the sky bake, the spherical harmonics, the fog, the clusters) is linear.
- What it does not convert: the parameters of a `.material` file. They are
  numbers for the shader, linear
  as always (`base_color`, `emissive`, a `// @color` parameter), and the glTF
  factors and textures keep
  their own rules.

A colour of 0.5 therefore lights with 0.21. To light with a known linear value
`L`, write
`Color.fromLinear(L, L, L)` or the number array of its sRGB form. A uniform sky
of colour `C` lights a
white matte floor with `C.toLinear()`, and a sun of colour `C` and intensity `I`
lights a white matte
surface with `C.toLinear() * I * N.L / pi` (`test-checks3d-sky` measures both
from the HDR target, within
5 %, which leaves room for the Fresnel term the diffuse light has).

### Sky, ambient light and reflections

Opt in per project: add a `sky` stage to the graph (after `opaque`, same `color`
and `depth`) and an
`Environment` component to one entity of the scene. Without the stage, or
without the component, the
meshes get a fixed sky and ground ambient light.

```zig
.{ .name = "sky", .kind = .{ .scene3d = .{ .stage = .sky, .color = "hdr", .depth = "depth" } } },
```

```zig
.Environment = .{ .zenith = "2347b3", .horizon = "8cadd9", .ground = "242120", .curve = 0.3 },
```

| Field | Meaning |
|---|---|
| `sky` | `procedural` or `panorama` |
| `energy` | Multiplies the sky seen directly, its ambient light and its reflections |
| `zenith`, `horizon`, `ground`, `curve` | Procedural sky: three sRGB colours (see "Colours") blended along `curve` |
| `ground_follow_horizon`, `ground_horizon`, `ground_curve` | The ground half of the gradient: `ground_horizon` (sRGB) is the ground's colour at the horizon, used once `ground_follow_horizon` is off (it is on, so the ground meets the horizon in `horizon`); `ground_curve` shapes the ground like `curve` shapes the sky, 0 (the default) uses `curve` |
| `sun_size_deg`, `sun_energy` | The sun's disc, placed and coloured by the scene's first `DirectionalLight3D`. Size 0 draws none. `sun_energy` (0.2) is the disc's mean radiance as a share of the light's colour times intensity; the disc is darker towards its limb (linear law, 0.6) and fades over the outer third of its radius. At the default exposure and tonemap the disc is a bright gradient, not a white block: a value near 10 puts all of it past the tonemap's shoulder |
| `panorama`, `rotation_deg` | An equirectangular `.hdr` (Radiance RGBE), `.png` or `.jpg` from the asset folder, turned about +Y |
| `ambient` | `sky` (9 spherical harmonics coefficients of the sky), `color` (`ambient_color`) or `off`; `ambient_energy` scales it |
| `reflections`, `reflection_energy` | Specular light from the prefiltered sky, with the split-sum BRDF table; the material's metallic, roughness and occlusion apply |

The procedural gradient has a sky half and a ground half. With `y` the height of
a direction (the sine of its
elevation), the share of the near colour is `(1 - |y|)^(1 / curve)` above the
horizon (`horizon` towards `zenith`)
and `(1 - |y|)^(1 / ground_curve)` below it (`ground_horizon` towards `ground`).
A small `ground_curve` such as 0.03
keeps the ground's horizon colour to a thin band, so a surface that faces
sideways sees mostly the ground colour in
its lower half. With the defaults the ground half
uses `curve` and `horizon`. The sky you see
and the light it casts come from the same baked image, so one gradient serves
both. `test-checks3d-sky` measures a
white floor and a white wall under a gradient with both curves against the
numerical integral of the gradient,
within 5 %. The ambient light is 9 spherical harmonics coefficients, which blur
a bright horizon band by a few
per cent.

The sky is baked to an equirect HDR image (512 x 256 for a procedural sky, at
most 2048 wide for a
panorama), with its mip chain. The CPU projects it to the spherical harmonics.
The GPU prefilters it
into a 1024 x 512 equirect image whose 7 mip levels hold roughness 0 to 1, one
draw per level. This
runs on the first frame and again only when the sky, its colours, `curve` and
the ground fields, the panorama path or
`rotation_deg` change, so editing them in the Inspector updates the scene live.
Brightness fields are
uniforms and bake nothing. The BRDF table (64 x 64, RG16F) is computed once on
the CPU.

Storage is equirect 2D images with mips, not cube maps. The source is equirect
already, one draw per
level replaces six per face and level, lookups use an explicit mip so the
longitude seam needs no
care, and a render target has no per-backend face orientation to get wrong.
Texels stretch near the
poles, so the sky pass gives the sampler the footprint of each pixel
(`textureGrad`, from the derivatives of
the view direction, 16x anisotropic): a pixel near the zenith spans many texels
along the longitude and
is averaged, so the pole shows the mean of the row and does not alias.
`test-checks3d-skyshape` checks both the disc and the zenith.
The sun is not in the prefiltered sky or the harmonics: the directional light
supplies it.

The tonemap curve is `Environment.tonemap` (see "Tonemap curves"), the camera's
exposure is on `Camera3D` (see
"Exposure and auto exposure"), and the exposure, saturation and vignette of the
whole picture stay in the tonemap
material. The component is tagged `.@"3d"`, so a 2D project's editor
does not offer it. Not done: reflection probes placed in the scene. Screen space
reflections are in
"Screen-space reflections".

### Ambient occlusion and fog

Both are opt-in, like the sky. A graph without the ambient occlusion passes, or
a scene whose
`Environment` has `fog = false` (the default) or that has no `Environment`,
draws neither.

**Ambient occlusion (SSAO).** Three passes and one extra target read:

```zig
.targets = .{
    .{ .name = "depth_ao", .format = .depth, .clear = .{ 1, 0, 0, 0 } },
    .{ .name = "ao_raw", .format = .r8, .scale = 0.5, .clear = .{ 1, 1, 1, 1 } },
    .{ .name = "ao", .format = .r8, .scale = 0.5, .clear = .{ 1, 1, 1, 1 } },
    // ... depth, hdr
},
.passes = .{
    // ... depth_prepass
    .{ .name = "ssao_depth", .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = "depth_ao" } } },
    .{ .name = "ssao", .kind = .{ .fullscreen = .{ .material = "materials/ssao.material", .inputs = .{.{ .slot = "depth", .target = "depth_ao" }}, .target = "ao_raw" } } },
    .{ .name = "ssao_blur", .kind = .{ .fullscreen = .{ .material = "materials/ssao_blur.material", .inputs = .{ .{ .slot = "ao", .target = "ao_raw" }, .{ .slot = "scene_depth", .target = "depth_ao" } }, .target = "ao" } } },
    // the opaque pass: .reads = .{ "sun_shadow", "spot_shadow", "point_shadow", "ao" }
},
```

`ssao` measures, for each pixel, how much of its hemisphere the visible surface
around it hides. It rebuilds the
view space position of depth texels and the normal of the pixel (from the
neighbour on each axis that is closer in
depth, so it does not bend over an edge; the graph has no normal target). It
reads `samples` pairs of depth texels
on a disk around the pixel (each texel and the one opposite it, the disk turned
by a 4 x 4 pattern), `radius` metres
wide at the pixel's distance. Each texel is a point of the visible surface, and
it hides
`max(0, cos - horizon) * (1 - d^2 / radius^2)` of the hemisphere, with `cos` the
angle between the normal and the
direction to the point and `d` its distance. The four neighbouring texels add
the same at a quarter of the range,
times `detail`, for creases finer than the disk (not across a depth edge). A tap
far in front of the pixel counts less,
so a near object does not leave a halo on what is behind it. The weighted mean
times `intensity`, capped at 0.98, is
the obscurance, and the map holds `(1 - obscurance) ^ power`. The test reads the
surface that is seen, not a volume
behind it, so an 8 cm pole 11 cm from a wall darkens the wall, and a flat
surface stays at exactly 1 (`horizon` is the
cosine below which a point does not occlude). The disk shrinks when the camera
is within 1.2 `radius` of the surface
and towards the screen border, so a crease at the edge of the picture or close
to the camera keeps its occlusion; it is
at most 35% of the picture's height. `ssao_blur` averages 5 x 5 taps, weighting
each by how close its depth is to the
centre's, so the pattern goes and edges stay.
Both are `fullscreen` passes with materials (`ssao.material`,
`ssao_blur.material`), so their settings are fields of
the material. They show in the Render Graph panel and change live. `sys_camera`,
the camera's tan of the half field of
view, near and far, is filled by the engine; an orthographic camera gives no
occlusion.

| `ssao.material` field | Default | Meaning |
|---|---|---|
| `radius` | 1.0 | Reach in metres. |
| `intensity` | 1.75 | Gain on the obscurance before the power. |
| `power` | 1.5 | Exponent of the result: higher darkens creases more and leaves the open parts alone. |
| `bias` | 0.01 | Fraction of the distance the pixel is moved towards the camera, so depth rounding does not shade a flat surface. |
| `samples` | 6 | Pairs of taps per pixel (1 to 16). The cost is linear in it; the pattern and the blur hide the noise. |
| `horizon` | 0.06 | Cosine under which a point is not an occluder. 0 shades flat surfaces a little at grazing angles. |
| `detail` | 0.5 | Weight of the four neighbouring texels (0 off). |
| `fade_from`, `fade_to` | 50, 300 | Distances in metres between which the occlusion fades out. |

`intensity` and `power` replace the single exponent of earlier versions (1.6),
and `bias` is now a fraction, not metres.
A material file from before needs the new fields (a material has to give every
parameter of its shader).

Half resolution is the `scale` of the `ao_raw` and `ao` targets (0.5 above, 1
for full size). That is
the one place the size is set. The pbr shader reads `ao` with a linear sampler,
so half size is
bilinear upsampled and can halo a little at silhouettes. A mesh pass that lists
an `r8` target in
`reads` uses it as its occlusion map and multiplies it into the ambient and
image based light
only: direct lights, emission and the sky are untouched. Put it on the opaque
pass; a blended
surface would take the occlusion of what is behind it. A disabled `ssao` or
`ssao_blur` leaves the
`ao` target cleared to white (the clear colour in the file), so switching the
passes off in the panel
removes the effect. `--debug=ao` (`Debug.ao`) shows the map itself in the scene
colour: occlusion 1 is white 255. The sky
is not drawn, and the tonemap, exposure, vignette and the temporal pass pass it
through (a pass reads `sys_debug`, the
number of the debug view, to step aside; FSR2 and the render scale filters still
act on it).

Combined with the other ambient terms: the map multiplies the ambient and image
based light, the light of SDFGI too, and
the specular ambient. With the `ssil` stage on, the diffuse ambient takes the
smaller of the map and the stage's
openness (the stage's own occlusion).

With MSAA the depth cannot be read, so the passes read their own single-sample
`depth_ao`, written
by a second `depth_prepass` (`ssao_depth`). That is the cost: the scene's
vertices are drawn once
more, without pixel work, plus a half size `ssao` and `ssao_blur`. Without MSAA,
or in a game that has a single-sample depth
already, the prepass can be left out and `ssao` can read the scene's.
`ctx.gfx.addToGraph(.taa)` and `.fsr2` need a velocity stage with a
single-sample
depth, and make `ssao_depth` that stage (the
`velocity` pass draws `depth_ao` too), so TAA or FSR2 with the occlusion draw
the scene's vertices once for both.

**Fog.** Fields of the `Environment` component (`fog` and the `fog_*` fields),
shown in the Inspector
when `fog` is on:

```zig
.Environment = .{ .fog = true, .fog_follow_sky = true, .fog_density = 0.012, .fog_start = 8, .fog_height_falloff = 0.08, .fog_sun_scatter = 0.5, .fog_sky_affect = 0.7 },
```

| Field | Meaning |
|---|---|
| `fog` | Switches it on. |
| `fog_color`, `fog_follow_sky` | The colour, or the sky's horizon colour times `energy` (a panorama gives the mean of its ambient light around the horizon) |
| `fog_density` | Per metre, at `fog_height` |
| `fog_start` | Metres from the camera before the fog begins |
| `fog_height`, `fog_height_falloff` | The density is `fog_density * exp(-falloff * (height - fog_height))`, integrated along the ray: fog hangs low and thins going up. 0 falloff is uniform fog |
| `fog_sun_scatter` | 0 to 1: tint the fog with the sun's colour when looking towards the sun |
| `fog_sky_affect` | 0 to 1: how much of the fog the sky takes |

A surface's colour is mixed towards the fog colour by `1 - exp(-density *
length)`, where the length is
that of the ray from the camera through the fog (after `fog_start`). It is
applied at the end of the
pbr shader, in the opaque and the blended pass, so it needs no depth read and
works with MSAA at no
extra pass; the cost is a few instructions per pixel . It is not
volumetric: nothing scatters the light of lamps. Fog does not need the `sky`
stage. The sky is fogged
as if it lay at the far plane, so with a height falloff the horizon takes the
fog colour and the
zenith stays clear, and the fog meets the sky without a seam; `fog_sky_affect =
0` leaves the sky out.
Fog does not need ambient occlusion and the other way round.

### Volumetric fog

Opt in per project: add a `volumetric_fog` stage to the graph before the opaque
pass. Light then
scatters in the fog of the scene's `Environment`:
shafts of the sun through gaps, lamps that glow in the air, fog that is
dark where a shadow falls. A graph without the stage or with the stage off, a
scene whose `Environment`
has a `volumetric_fog_density` of 0 and no `FogVolume`, and a scene without an
`Environment` draw the
distance fog.

```zig
.{ .name = "volumetric_fog", .kind = .{ .scene3d = .{ .stage = .volumetric_fog, .reads = .{ "sun_shadow", "spot_shadow", "point_shadow" } } } },
```

```zig
.Environment = .{ .volumetric_fog_density = 0.03, .volumetric_fog_anisotropy = 0.6, .volumetric_fog_length = 64 },
.FogVolume = .{ .shape = .ellipsoid, .size = .{ 6, 4, 6 }, .density = 0.2, .albedo = "ffd9a8" },
```

`ctx.gfx.addToGraph(.volumetric_fog)` puts the stage in, switched off (see
"Quality
settings"), and
`ctx.gfx.setStage(.volumetric_fog, true)` or the Volumetric fog checkbox of the
Render Graph panel switches it on.

| `Environment` field | Default | Meaning |
|---|---|---|
| `volumetric_fog` | off | Switches it on for the scene. While it runs it replaces the distance fog of `fog` |
| `volumetric_fog_density` | 0.05 | Per metre at `fog_height`. `fog_height` and `fog_height_falloff` shape it: `density * exp(-falloff * (height - fog_height))` |
| `volumetric_fog_albedo` | white | The colour of the light the fog scatters (sRGB, see "Colours") |
| `volumetric_fog_emission` | black | Light the fog gives off per metre at density 1, lit or not (sRGB) |
| `volumetric_fog_anisotropy` | 0.2 | Henyey Greenstein g, -0.95 to 0.95: above 0 the fog scatters light on towards where it was going, so shafts show when you look at a light |
| `volumetric_fog_length` | 64 | Metres the grid covers. Surfaces beyond it and the sky get the fog of its end |
| `volumetric_fog_detail_spread` | 2 | The depth of z coordinate `t` of the grid is `length * t^spread`: 1 is even, higher puts more cells near the camera |
| `volumetric_fog_ambient_inject` | 0 | Scales the ambient light (the sky's average, `ambient_color`, or the two colour gradient) that the fog scatters |
| `volumetric_fog_sky_affect` | 1 | How much of the fog at the end of the grid the sky takes |
| `volumetric_fog_reprojection` | on | Blends each frame's grid with the last one's at the same place in the world |
| `volumetric_fog_temporal_amount` | 0.9 | The share of the history that stays, 0 to 0.99 |

`DirectionalLight3D`, `PointLight3D` and `SpotLight3D` have
`volumetric_fog_energy` (1): the share of their
light the fog scatters, 0 leaves a light out of the fog. A `FogVolume` entity
adds local fog: `shape`
(`box` or `ellipsoid`), `size` in metres times the entity's scale, `density`
(negative takes fog
away), `albedo`, `emission` and `edge_fade` (the share of the half extent over
which the density
falls to zero). Up to 32 volumes per frame. The editor draws a volume as its box
or ellipses.
`ctx.gfx.r3d.settings.volfog_grid` is the grid, 160 x 90 x 64 cells by default
(`volfogbench` runs three grids).

**How it works.** The grid is aligned to the camera frustum: x and y across the
screen, z along the
view depth. It is stored in `rgba16f` images as a 2D atlas, the depth slices
side by side (8 x 8
tiles of 160 x 90 texels for the default grid), and a lookup blends the two
nearest slices by hand.
A real 3D image would filter in depth by itself, but sokol's Vulkan backend
makes a 2D view of a 3D
storage image, which Vulkan rejects, so the atlas is the layout on every
backend. Three compute
passes run each frame, in the `volumetric_fog` stage:

1. `inject` fills every cell with the light the fog scatters towards the camera
and its extinction:
   the global density with its height falloff plus the volumes at the cell's
   world position, lit by
   the sun (with its cascaded shadow map), the point and spot lights of the
   cell's cluster (with
   the shadow maps the atlases have) and the ambient light, times the Henyey
   Greenstein phase
   function. The sample is jittered along the depth by a pattern that changes
   every frame, and the
   result is blended with the last frame's cell at the same world position.
2. `integrate` sums each column front to back: the light that reaches the eye
and the
   transmittance, up to the centre of each cell.
3. The opaque and transparent passes and the sky read that volume with one
filtered lookup at the
   pixel's depth: `color * transmittance + light`. A blended surface takes the
   fog up to itself and
   keeps the fog behind it from what it blends with.

The volume is engine owned, so the stage names no targets, only the shadow maps
it reads (`reads`,
at most one of each kind). Put it after `light_binning` and the shadow stages
and before
`opaque_pass`. A camera cut, `ctx.gfx.r3d.resetHistory()` (the call the
temporal antialiasing and
FSR2 take too), a change of the grid and a frame without the stage drop the
history. Each view
(the editor draws two) has its own volumes. An orthographic camera has no
volumetric fog.

**Backends.** Metal and Vulkan run the stage (tested), Direct3D 11 and OpenGL
4.3 compile it.
`ctx.gfx.stageAvailability(.volumetric_fog)` says why the stage cannot be
switched
on, and the panel's checkbox
is greyed with that reason.

**Cost.** `zig build bench-checks3d -Dcheck=volfogbench` times the scene of
`test-checks3d-volfog` with the analytic distance fog (run `analytic`) and with
a grid of 96 x 54 x 48 (`grid96`), 160 x 90 x 64 (the default, `grid160`) and
240 x 135 x 96 cells (`grid240`).

The cost is the cells: it goes with width times height times depth, and the
lookups in the lit
passes are a few instructions per pixel.

Limits: cells do not know where the surfaces are, so the light of a lit cell
just behind a wall
leaks a little into the pixels in front of it, which shows against black; shafts
are as sharp as a
cell (10 pixels at 1600 wide); no noise textures or animated density (a follow
up); no volumetric
fog in an orthographic view.

### Screen-space reflections

Opt in per project: add an `ssr` stage to the graph after the blended meshes,
point the tonemap (or the
temporal pass) at its target. Glossy surfaces then reflect what
the camera sees. Where a ray misses or leaves the picture, the
reflection of the sky (see "Sky, ambient light and reflections") stays, so there
is no hole. A graph
without the stage or with the stage off, and a scene without an `Environment`,
draw no screen-space
reflections.

```zig
.{ .name = "hdr_ssr", .format = .rgba16f },       // target: the scene with the reflections
.{ .name = "ssr", .kind = .{ .scene3d = .{ .stage = .ssr, .color = "hdr_ssr", .reads = .{ "hdr", "ao" } } } },
// the tonemap reads "hdr_ssr" where it read "hdr"
```

```zig
.Environment = .{ .ssr_max_steps = 64, .ssr_fade_in = 0.15, .ssr_fade_out = 2.0, .ssr_depth_tolerance = 0.2 },
```

`reads` is the lit scene colour (a multisampled target is read through its
resolve) and, optionally, the
ambient occlusion map of the opaque pass. `color` is a single-sample `rgba16f`
target of the same size. The
`sky` stage has to be in the graph: the environment's reflection is what the
stage replaces, so without it
the plan warns (`gfx: warning: pass 'ssr': screen space reflections replace the
environment's specular
light, and the graph has no sky stage ... the pass copies the scene`) and the
stage copies its input.
`ctx.gfx.addToGraph(.ssr)` puts the stage in, off (see "Quality settings");
`ctx.gfx.setStage(.ssr, true)`
or the Screen-space reflections checkbox of the Render Graph panel switches it
on.

| `Environment` field | Default | Meaning |
|---|---|---|
| `ssr` | off | Switches it on for the scene |
| `ssr_max_steps` | 64 | Steps of the march, 8 to 256. The stride is the ray's length on the screen over this, at least one pixel |
| `ssr_fade_in` | 0.15 | Metres of ray from the surface over which the reflection fades in, which hides the contact line |
| `ssr_fade_out` | 2.0 | Exponent of the fade towards the end of the ray: the reflection is `1 - (distance / length)^fade_out` strong, with `length` the distance to where the ray leaves the picture. Higher keeps it strong until closer to the end, 0 does not fade |
| `ssr_depth_tolerance` | 0.2 | Metres behind a surface within which a ray counts as hitting it. A ray that goes farther behind goes on |
| `ssr_roughness_cutoff` | 0.5 | Surfaces rougher than this get no reflection; it fades out over the last 30% |
| `ssr_half_resolution` | off | Traces at half the size of the picture and upsamples the result |

**How it works.** All five steps are fragment shaders:

1. The opaque meshes of the camera are drawn again into engine owned
single-sample images: the world normal
   (octahedral) and roughness, the weight of the environment's specular light,
   and a depth. The weight is
   what `pbr.glsl` multiplies the prefiltered sky with (the split-sum scale of
   Fresnel and roughness, the
   material's occlusion, the ambient occlusion map and the fog), so the stage
   uses the lit passes' own
   Fresnel and roughness. Normal maps, skinned meshes and alpha cut-outs are the
   ones the opaque pass has.
   This is the cost of a mesh pass without lights, and MSAA does not matter: the
   images are single-sample.
2. The lit scene is blurred into four smaller copies (half, a quarter, an eighth
and a sixteenth of the size),
   each its own image, since sokol tracks a Vulkan image's access as a whole and
   a pass may not read and
   write one.
3. Each pixel whose roughness is under the cutoff marches its reflection ray in
screen space with perspective
   correct interpolation: a linear march with the stride above, and a bisection
   (6 steps) of the segment where
   the ray crosses the depth. A crossing counts as a hit when the ray is less
   than `ssr_depth_tolerance`
   behind the surface. The hit takes its colour from the scene or the blurred
   copies, blended by a cone: its
   width at the hit grows with the roughness squared and with the distance the
   ray travelled, so rough
   surfaces blur and a mirror stays sharp. The result fades with the ray's
   length (`ssr_fade_in`,
   `ssr_fade_out`), within 8% of the screen edge, with roughness towards the
   cutoff, and for rays that head
   back at the camera, which the picture cannot answer.
4. The trace is filtered over the surface the pixel is on. The march decides hit
or miss against the depth
   buffer, which has no antialiasing, so along a silhouette in a reflection the
   decision follows the pixel grid
   and, stretched across a surface seen at a grazing angle, shows as steps
   several pixels wide and as a hard
   cut where an object ends. Two passes (along x, then along y) average 7 taps
   each, over 3 pixels at roughness
   0 and up to 16 at high roughness (`3 + 80 * roughness^2`), weighting each tap
   by its distance from the
   pixel's tangent plane and the angle between the normals, so the edge of the
   surface stays sharp. A half
   size trace is upsampled by the same taps, which are taken from the full size
   depth and normals.
5. The composite writes `scene + weight * (reflection - confidence * sky)` to
`color`: the reflection takes the
   place of the environment's specular light where a ray hit, in proportion to
   how sure the hit is, and is
   not added to it. Where the confidence is 0 the scene is the pixel as it was.

A hierarchical depth march would reach farther per step, but it needs a depth
mip chain made of separate
images per level and a pass per level. The linear march costs one depth fetch
per step, which the table
below shows is cheap at 64 steps; the stride is where it loses thin objects,
which the thickness test and
the bisection make up for partly. Reflections of what is not on the screen are
the environment's.

**Temporal.** The stage keeps no history of its own. The start of each pixel's
march is offset by a
pattern fixed per pixel, so a still camera gives the same picture every frame
(the check measures a
frame to frame change of 0 without TAA). With TAA or FSR2 in the graph the
offset changes every frame and
their history averages it; the stage goes in front of them, so they take the
reflections as part of the
scene, and they drop their history at a camera cut or
`ctx.gfx.r3d.resetHistory()` as they always do. Rays
use the jittered projection the scene was drawn with, and `render_scale` below 1
shrinks the stage's
images with the scene's.

**Limits.** Anything the picture does not show is not reflected, so a mirror
shows the environment where an
object is behind the camera or off the screen. The stride can skip an object
thinner than a few pixels at
64 steps and a long ray. Reflected silhouettes are soft: the filter costs the
sharpness of a mirror, about 3 pixels. Blended surfaces draw before the stage,
so they show in reflections but get none, and a blended
surface in front of a glossy one gets its reflection added to the whole pixel.
The sky behind opaque
surfaces gets none. An orthographic camera and a graph without the `sky` stage
get none. There are no
backend limits: the only warning is the one for a missing `sky` stage.

**Cost.** `zig build bench-checks3d -Dcheck=ssrbench` times the scene of
`test-checks3d-ssr` (a mirror floor and a cube) with the graph without the stage
(`nostage`), with the stage in the graph switched off (`off`), and with it on at
full size and 64 steps (`on`), at half size (`half`) and at 16, 128 and 256
steps (`steps16`, `steps128`, `steps256`).

The stage off costs a copy of the scene. Switched on, it costs a
fixed part (the second mesh pass, the blurred copies, the filter and the
composite) and the trace, which grows with the number of steps and with the
glossy surface in view. A graph that does not add the stage pays nothing.

### Screen-space indirect lighting

Opt in per project: add an `ssil` stage to the graph before the opaque pass,
list its target in the opaque pass's
`reads`. Each surface then takes one bounce of diffuse light from what
the camera sees: a red wall in the sun tints the floor beside it, and a lit
panel brightens the shaded wall that faces it. It adds to the ambient diffuse
light of the opaque meshes and does not
touch direct lighting, emission, the sky or the reflections. A graph without the
stage or with the stage off, and a
scene without an `Environment`, draw without it.

```zig
.{ .name = "ssil", .format = .rgba16f },          // target: light (rgb) and openness (a)
.{ .name = "ssil", .kind = .{ .scene3d = .{ .stage = .ssil, .color = "ssil", .reads = .{ "depth_ao", "hdr" } } } },
// the opaque pass: .reads = .{ "sun_shadow", "spot_shadow", "point_shadow", "ao", "ssil" }
```

```zig
.Environment = .{ .ssil_radius = 5, .ssil_intensity = 1, .ssil_sharpness = 0.98, .ssil_normal_rejection = 1 },
```

`reads[0]` is a single-sample depth that a `depth_prepass` wrote before the
stage (the `depth_ao` of the ambient
occlusion, or a prepass of its own: with MSAA the scene's depth cannot be read).
`reads[1]` is the lit scene colour,
the target the opaque and sky passes draw into. `color` is a single-sample
`rgba16f` target of the same size. The
graph keeps the lit scene's image for the stage alone.
`ctx.gfx.addToGraph(.ssil)`
puts all of it in, off (see "Quality
settings"); `ctx.gfx.setStage(.ssil, true)` or the Screen-space indirect
lighting
checkbox of the Render
Graph panel switches it on.

| `Environment` field | Default | Meaning |
|---|---|---|
| `ssil` | off | Switches it on for the scene |
| `ssil_radius` | 5.0 | Metres around a pixel that bounce light reaches it from, and that occlude |
| `ssil_intensity` | 1.0 | Scales the bounced light (not the occlusion). Above `1 / albedo` an enclosed room could feed on itself; the cap below bounds it |
| `ssil_sharpness` | 0.98 | 0 to 1: how little the filter takes across a change of depth. The tolerance is `0.004 + 0.3 * (1 - sharpness)^1.2` of the distance to the pixel |
| `ssil_normal_rejection` | 1.0 | 0 to 8: how much the filter rejects neighbours that face another way (their normals' cosine to the power `8 * value`); 0 ignores normals |
| `ssil_half_resolution` | off | Computes the light at half the size of the picture and upsamples it |

**How it works.** All of it is fragment shaders, and no mesh is drawn again:

1. The normal of each pixel is rebuilt from the depth, as the ambient occlusion
does (the neighbour that is closer in
   depth on each axis, so a normal does not bend over an edge), with the
   distance and the depth slope.
2. Each pixel takes 8 points of a cosine weighted hemisphere of `radius` metres,
turned by a 4 x 4 pattern that moves
   every frame. A point that lies behind the depth buffer, within the radius of
   the pixel and not on the pixel's own plane, is a
   surface that bounces light and occludes: its colour is what that point of the
   surface had at the end of the last
   frame (the pixel is moved from this frame's view to last frame's, and counts
   only where the depth it had matches),
   weighted so that the sum is the light of the surfaces around the pixel
   whatever their distance, fading out at the
   radius. A surface must face the pixel and lie above its plane. The sky is
   neither: a point over the sky is open.
3. The trace is blended with last frame's result at the same place in the world
(a share of 0.9 at most; the first
   frames after a reset average), then filtered along x and y over 7 taps, each
   weighted by its distance from the
   pixel's tangent plane and the angle between the normals. At half size a
   bilateral upsample takes the four nearest
   texels by the same weights.
4. The opaque pass adds `albedo * light * intensity * (1 - metallic)` (times the
material's occlusion) to its ambient
   diffuse light, and multiplies the diffuse part of the environment's ambient
   light (the harmonics of the sky, the
   flat colour or the two colour gradient) with the openness `a`. With an
   ambient occlusion map in the
   graph the smaller of the openness and the map counts, so the same crevice is
   not darkened twice. The specular
   ambient light keeps the map alone, and a metal surface (no diffuse term) is
   untouched.

**The source is last frame.** The light of this frame's colour would have to
exist before the pass that applies it.
A pass after the meshes would need the albedo and the occlusion of every pixel
again (a second mesh pass), and could not
occlude the harmonics in place. So the stage reads the lit scene as it was at
the end of the last frame (`gfx` copies
it once per frame), moved to where each surface is now. Consequences: the light
a pixel
gets from a surface that moves lags by a frame (a moving surface gives none, as
its depth does not match), light that
the pixel receives is in the next frame's source and bounces again, and the
first frame after a camera cut or
`ctx.gfx.r3d.resetHistory()` has the occlusion but no bounce, and the next
has about half of it. When the stage appears (it is
switched on or added to the graph) the light fades in over 8 frames
instead of popping in: the first frame shows nothing, then each frame shows an
eighth more of the occlusion and the
bounce (a cut or a resize does not fade: the stage was showing). The bounce does
not grow without
bound: the brightness taken from the picture is capped at 16 (linear), which
bounds the sum however high the intensity is
(the check measures 0.1% growth between frame 10 and frame 120 at the default
intensity). Where the picture does not show the surface (off the
screen, hidden behind something) no light comes from it.

**With the other stages.** MSAA: the stage reads the resolved scene, so the cost
does not change. A render scale
below 1 and FSR2 shrink its images with the scene's; TAA and FSR2 take the light
as part of the scene and keep their
own history, which they drop at a cut as always (the stage drops its own at the
same moments). Memory is six
`rgba16f` images of the scene's size, 48 bytes a pixel (about 100 MB at 1920 x
1080), less at half size.
Nothing has a backend limit, so there is no fallback warning.

**Limits.** Only what is on the screen bounces; a surface behind the camera does
not light the floor in front of it.
A thin wall can leak: a point behind a surface the camera sees counts as lit by
what is in front of it within the radius,
whatever stands between (the depth shows only the front). A silhouette against a
far background can halo
a little where the filter upsamples. Blended surfaces are not a source of light
nor a receiver.

**Cost.** `zig build bench-checks3d -Dcheck=ssilbench` times the scene of
`test-checks3d-ssil` (the walls in view) with the graph without the stage
(`nostage`), with the stage switched off (`off`), and with it on at full size
(`on`) and at half size (`half`).

Half size runs the
trace and the filter on a quarter of the pixels; the rest is the normals, the
upsample and the copy of the scene, which
stay at full size. The cost does not depend on what is in view.

A graph that does not add the stage pays nothing; the stage off in the graph, or
`Environment.ssil` off, runs none of
its passes.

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

Models load when the camera comes near and unload when it leaves, on a worker
  thread, under a memory budget, and their textures start small and grow as the
  camera nears. It is off by default: nothing runs and models load when their
  entity first shows up, as they always did.

```zig
ctx.assets.streaming.settings = .{ .enabled = true, .memory_budget_mb = 512, .load_radius = 150, .unload_radius = 200 };
```

Set it before the first update. The streamed things are the `Mesh3D`s
  whose `mesh` is a file (not `builtin:`). A model path is one unit: its
  distance is the distance from the camera to the nearest entity that uses it,
  less that entity's bounding radius. `streaming.setFocus(pos)` streams around
  another point.

| Setting | Default | |
| --- | --- | --- |
| `enabled` | false | Off: no model is streamed. |
| `memory_budget_mb` | 512 | What the streamed models hold: CPU data, buffers, textures and what waits for its upload. |
| `load_radius` | 150 | Metres. A model loads when the nearest entity is this close. |
| `unload_radius` | 200 | Metres. A model is freed when the nearest entity is farther. The gap is the hysteresis. |
| `max_jobs` | 2 | Reads, decodes and texture upgrades at the same time on the workers. |
| `streaming_mipmaps` | true | Textures load at `initial_texture_size` and grow with the camera. |
| `initial_texture_size` | 256 | Longest side of a texture at load. |
| `min_texture_size` | 64 | |
| `mip_margin` | 2 | A texture is kept this many times larger than the object looks on the screen. |
| `upload_mb_per_frame` | 8 | What the main thread sends to the GPU in one update; one model or image always goes through. |

- A model is read and its images decoded on a pool worker
  (`jobs.Pool.spawnBackground`: a task that only workers run, never the thread
  that owns the pool, so a frame never waits for it). The main thread then makes
  the buffers and textures. Until then its entities are not drawn, so pick a
  `load_radius` larger than the camera's far plane, plus the biggest model, plus
  what the camera travels while a model loads. Then nothing pops into the view.
  A pool with no workers (`--workers=0`) runs one job per update on the main
  thread.
- A load that would not fit in the budget first frees the models farthest from
  the camera that are outside `load_radius`. When nothing is left to free it
  waits, and `stats.starved` counts it. The budget holds `Asset.bytes` of the
  loaded models plus the decoded images that wait for their upload plus an
  estimate for the jobs that run (the size the model had last time, or twice its
  file). The working memory of a worker while it decodes one image (the decoded
  pixels next to the mip chain) is not in it.
- A texture is kept at least `mip_margin` times larger than the object looks on
  the screen (`2 * radius * view_scale / distance` pixels, with the nearest
  entity and the camera's field of view), so the levels the GPU samples are in
  it. The levels of a small texture are the levels of a large one bit for bit,
  so the swap, a new image made on the main thread and the old one destroyed
  (sokol images are immutable), changes no pixel. Textures never shrink while
  the model stays; the whole model is freed at once. A texture upgrade uploads
  one image at most per update, up to 22 MB for a 2048 x 2048 image.
- Distance culling: a `Mesh3D` with a `visibility_range_end` that is out of the
  picture (and, when it
  casts shadows, past its `shadow_distance`) does not count as near, so its
  model loads only when the camera
  is within `load_radius - far` of the range, and frees when the camera goes
  away. Meshes with no range are
  always near. Begin ranges are not used.
- A model something else loaded (`ctx.assets.models.load`, a `ModelCollider`)
  stays where
  it is and is not counted.
- Models are read through the runner option `asset_io`, an interface of two
  functions (`read`, `size`) that a platform with its own file system gives;
  without one the files below the asset root are read. Both are called from
  worker threads. External `.bin` buffers of a `.gltf` are still read by cgltf
  itself.
- `streaming.stats` has what is loaded, the bytes, the largest bytes ever held,
  loads, unloads, upgrades, loads that did not fit, the main thread time of the
  last and of the longest update, and the longest a worker spent on a model. The
  profiler has the zone `render3d.streaming` and the counters
  `stream.resident_mb`
  and `stream.in_flight`.
- `zig build bench-checks3d -Dcheck=streamingbench` walks a road of 10 stations
  of props, 900 m long, that
  holds 520 MB of models, with a budget of 200 MB (`streaming`) and with the
  same world loaded at the start
  (`loaded`). The rendered check
  `zig build test-checks3d-streaming` runs `--run=ref` (streaming off) and
  `--run=check`: the streamed models stay under the budget, every prop
  within the far plane has its model (the camera holds still until every model
  within the far plane plus 25 m is there, so a slow worker cannot show a
  pop), every model is wanted 50 m ahead of the far plane, no update takes more
  than 20 ms of CPU time of the main thread (frame
  wall times are printed, never asserted), everything is freed
  with the camera far from the road, and shots of a walk back, in windows where
  stations come in and textures grow, differ from the reference run by under 6
  levels in every block of 16 x 16 pixels.
- Not done: regions (only distance), LODs (see mesh LOD), streaming of audio and
  of `.gltf` buffers through the interface, a cancel for a job whose model is no
  longer wanted, shrinking textures of a model that stays.

### SDFGI

Opt in per project: add an `sdfgi` stage to the graph before the opaque pass.
The meshes marked `static` then bounce diffuse light off one another at any
distance and off screen,
and rough surfaces reflect it: a lamp lights the floor it stands on, a red wall
in the
sun tints the room, and the light does not pass through a wall. It replaces the
sky's ambient diffuse light where the
cascades reach, and the sky's light still comes in wherever rays leave the room.
A graph without the stage or with the
stage off, and a scene without an `Environment`, keep the sky's ambient light.

SDFGI needs Metal or Vulkan. Under OpenGL (the Linux default today) the stage
never runs: a scene that asks for it renders with the sky's ambient light
and logs one line, `gfx: SDFGI needs Metal or Vulkan: scenes render without it`.
`ctx.gfx.setStage(.sdfgi, true)` and `addToGraph(.sdfgi)` are refused with that
reason,
the editor's SDFGI checkbox is greyed with it, and `checks3d --check=sdfgi
--run=check` skips with it. Use `-Dbackend=vulkan` on Linux for SDFGI.

SDFGI's diffuse light is multiplied by the ambient occlusion map like the sky's
ambient light: the contact shading at
joints and under objects that the probes are too coarse for. The map has no grid
in it (a flat surface is exactly 1 and
the 4 x 4 pattern is blurred away), so it does not show in the light.

```zig
.{ .name = "sdfgi", .kind = .{ .scene3d = .{ .stage = .sdfgi } } },   // before the opaque pass
```

```zig
.Environment = .{ .sdfgi_cascades = 4, .sdfgi_min_cell_size = 0.2, .sdfgi_bounce_feedback = 1 },
.Mesh3D = .{ .mesh = "room.glb", .gi_mode = .static },
```

`ctx.gfx.addToGraph(.sdfgi)` puts the stage in, off (see "Quality settings");
`ctx.gfx.setStage(.sdfgi, true)` or the SDFGI
checkbox of the Render Graph panel switches it on.

`Mesh3D.gi_mode`:

| Mode | Meaning |
|---|---|
| `.static` (default) | In the field: the mesh bounces light, occludes it and receives it. Moving, hiding or changing it bakes the cells it touches again |
| `.dynamic` | Receives the light but is not in the field: it neither occludes nor bounces, so it is free to move |
| `.disabled` | Not in the field and lit as if SDFGI were off |

A skinned mesh and a blended primitive are never in the field.

| `Environment` field | Default | Meaning |
|---|---|---|
| `sdfgi` | off | Switches it on for the scene |
| `sdfgi_cascades` | 4 | Cascades, 1 to 8. Each has cells twice as large as the one before |
| `sdfgi_min_cell_size` | 0.2 | Metres per cell of the finest cascade, which is 96 cells across: 19 m at the default |
| `sdfgi_y_scale` | 0.75 | Height of a cascade relative to its width, 0.5 to 1 |
| `sdfgi_use_occlusion` | on | Weighs a probe by whether it sees the cell of the point it lights. Off, light leaks through walls |
| `sdfgi_read_sky_light` | on | The sky lights the probes where their rays leave the cascades. Off for an interior |
| `sdfgi_bounce_feedback` | 0.5 | 0 to 4: how much of the light that reaches a surface bounces on. 1 is the physical value |
| `sdfgi_energy` | 1 | Scales the light the probes give |
| `sdfgi_normal_bias` | 2.5 | Cells a lit point moves along its normal before the probes are read. Voxels are up to a cell thicker than the mesh, so less than 2 lets light in from behind a wall |
| `sdfgi_probe_ray_count` | 16 | Rays per probe and frame of the finest cascade, 1 to 64 (rounded down to a power of two); the next cascade has a quarter as many and the others 4, so 28 rays per probe position at the default. Every probe of every cascade is traced in every frame, so this is the cost, whatever changes. A probe shows the average of its last 24 frames of rays (384 at 16): fewer rays are noisier, they do not make the light follow a change more slowly |
| `sdfgi_warmup_sweeps` | 48 | Rounds of bounce, trace and integration that a cascade starting from nothing runs in its first frame, after 16 rounds that settle the bounce; each puts a frame of rays into one of the 24 history slots, so under 24 leaves slots equal. 0 runs no rounds and spreads the work over later frames, and the light climbs and flickers while it does |

**How it works.** All of it is compute shaders; every volume is a 2D image of
its slices side by side, because
sokol's Vulkan backend rejects 3D storage image views.

1. The meshes with `gi_mode == .static` are voxelised on the GPU into each
cascade (albedo, normal, emission), only
   in the cells a moved grid or a changed mesh uncovers. A cell is solid when a
   triangle overlaps it; a surface that
   lies on the border of two cells is in the cell behind it, and a cell that
   several triangles touch takes the albedo and
   normal of the one with the largest area in it, so that the voxels are the
   same in every run. An emissive cell also keeps, for each of its six faces,
   the
   share of the face that its emissive triangles cover seen along that axis. The
   grids follow the camera in steps of
   one probe spacing and are addressed modulo their size, so a move writes only
   the slab it uncovers.
2. Jump flooding turns the cells into a distance field (the distance in cells
and the offset to the nearest solid cell).
3. Every solid cell gets the light it gives off: albedo / pi times the sun and
the point and spot lights that reach it
   (shadowed by marching the distance fields, so they work beyond the shadow
   maps; the sun's shadow is hard, the
   lights' shadows are soft), and
   `sdfgi_bounce_feedback` times the probes' irradiance times the albedo.
4. Probes sit 6 cells apart, 1.2 m at the finest cascade, half a spacing off the
world's axes so that a floor or a
   wall at a round number does not run through a row of them. A probe at or
   inside a surface is pushed out of it along
   the gradient of the field, or along the nearest axis when it is inside a
   solid (by at most half a spacing), and left
   out when that does not work. Every probe of every cascade traces
   `sdfgi_probe_ray_count` rays in every frame. A ray
   ends at the surface of the voxels, about half a cell from a solid cell's
   centre, and sees the light of the nearest
   solid cell there plus its emission times the covered share of the faces that
   the surface faces (from the gradient
   of the field), so a lamp gives off light over its own area, whatever its size
   and place against the cells. It
   adds what they found, as spherical harmonics of order 2 (9 texels), to a ring
   of 24 slots; the rays of slot s are
   the directions s, s + 24, s + 48 ... of a spiral over the sphere that starts
   at an angle of its own for each probe,
   so that the 24 slots together cover it evenly. The probe shows the average of
   its slots: an irradiance map from the
   harmonics and a radiance map for rough reflections. The irradiance map holds
   the cosine-weighted sum of the radiance
   divided by 4, not by pi: 4 / pi (1.27) times the physical value. This matches
   a common convention for probe
   irradiance on purpose, and it is not fitted to a scene. Because every bounce
   goes through the probes, a room's light
   grows by about 2x, not 1.27x. Because the rays of a slot are always the same,
   a light that
   does not change gives the same slots in every frame and the picture does not
   move at all (0.0000 levels measured),
   and one that does change moves the average one slot a frame, in steps of the
   same size, whatever lights, meshes
   or camera do. A blend of 0.2 of the average into what the probe showed in the
   last frame (a second copy of the nine
   texels, ping-ponged) turns a change that arrives everywhere at once into a
   fade with steps that shrink.
5. For every cell of a cascade, a pass marches through the distance field to
each of the 8 probes of the cube the cell
   is in and stores how much of the way is clear (8 values of 5 bits in one
   texel of the probe image). It runs when
   the field changes.
6. The opaque pass reads the 8 probes around a point, moved along its normal,
each weighted by its trilinear share
   (eased) and by the visibility the cells around the point store, and uses the
   result as the ambient diffuse light.
   Probes that are inside a surface do not count; where every probe that is left
   is hidden from the point it goes
   dark, and where none is left the point takes half the light of the probes
   around it. Rough reflections read the radiance
   maps.

**Warm-up.** A cascade that starts from nothing (the first frame with SDFGI on,
`resetHistory`, a camera cut, a jump of
the camera farther than the grid is wide) first runs 16 rounds that write every
slot with the newest bounce, so the
bounce settles whatever the walls reflect, then `sdfgi_warmup_sweeps` rounds
that each put one frame of rays into a
slot, and shows the result at once: no climb from black and no flicker. A slab
of new cells that a
moving camera uncovers does the same for its new probes (12 rounds at most), and
a cascade whose voxels changed (a static
mesh that moved or was switched on, a lamp) puts 24 rounds of rays into its
slots in the frame, after 16 rounds that let the
bounce of the new light settle, so that its slots hold the new light together,
and the picture fades to it from the old. The first frame costs more (see
below); a game can
switch SDFGI on behind a loading screen. With 0 the cascades converge over the
following frames.

**Constant cost.** SDFGI does the same work in every frame: it traces the rays,
adds them to the history, integrates the
probes, and computes the direct light and the bounce of a quarter of the voxels
(slabs of the grid, in turn), whether
the lights, the sun and the sky change or not. A point light that moves in every
frame, a flickering lamp or a turning
sun costs what a still room costs (see the table below). Only a change of the
voxels (a static mesh that moves, appears or
goes) and a moved grid cost more in their frame: they voxelise, flood and run
the rounds of the warm-up for the cascades
they touch.

**Limits.**

- Light comes from the meshes' base colour and emission, averaged over their
  textures, one colour per mesh; metals
  bounce nothing.
- Cells are 20 cm at the finest cascade, so a wall thinner than a cell is not in
  the field, and voxels grow up to a cell
  past the surface. Contact shadows finer than that come from SSAO, not SDFGI.
- The probes are 1.2 m apart at the finest cascade. The light a point gets is
  read from probes up to a spacing away,
  so a small bright light close to a surface (a lamp 0.5 m from a wall) lights a
  wide, soft patch, not a sharp one, and
  a surface lit only by something at its own height is lit less than it should
  be. Make a lamp that has to light its
  surroundings sharply a real light.
- A light that changes reaches the picture over the 24 frames of the history,
  and the direct light of the voxels
  4 frames later (a point light that moves is followed with a lag of about half
  a second). A mesh that goes out is
  different: it changes the voxels, the slots are filled at once and the light
  fades in about 20 frames.
- Between two frames no 16 x 16 pixel block of the picture changes by more than
  a quarter of the change a lamp makes (23
  levels in the first frame of a lamp switching on, 11 switching off), and the
  changes only shrink. A point light that
  moves in every frame gives at most 3 levels, under a bound of 13.6. A lamp
  here
  is a mesh, so all of its light fades in, its direct light too.
- A lamp lights the room in proportion to its area, within the noise of the
  probe rays: in the room of the SDFGI
  check, with the lamp at the back wall and the sky's light alone, cubes of 0.5,
  0.4 and 0.2 m give 0.20, 0.12 and
  0.04 of the 1 m cube's light on the green wall, and a 1 x 0.05 x 1 m panel
  0.38. A lamp of one or two cells is seen
  by few of a probe's rays, so where it stands against the probes moves its
  light: the 0.4 m cube moved by a quarter
  or half a cell lights the room up to 1.3x more at one place than at another.
- The probes' irradiance is 4 / pi times the physical value at every bounce, so
  colour builds up where a saturated
  wall and a pale one face each other in a corner. In the room of the SDFGI
  check, with the sky's light alone, the
  partition beside the sunlit red wall is 0.54 red. A path tracer that scales
  each bounce the same way gives 0.50 there,
  and 0.32 with the physical value.
- The finest cascade reaches 9.6 m from the camera, and its probes cover 8 m of
  it; what is farther is lit by the next
  cascade, with cells twice the size.
- Moving a static mesh each frame bakes its cells and resets its cascades each
  frame; make it `.dynamic`.

**Cost and memory.** `zig build bench-checks3d -Dcheck=sdfgibench` times the
room of `test-checks3d-sdfgi` with the graph without the stage (`nostage`), with
the stage switched off (`off`), on with the lights still (`on`), on with a point
light that moves in every frame (`moving`), and on after the camera jumped 300 m
into the closed box (`teleport`; `off_teleport` is the same view with the stage
off).

The cost does not depend on the light. It is the lookups that every lit pixel
makes in the probes
(8 probes with the visibility of the cells around the point, in 1 or 2
cascades), and 28 rays for each probe position
(16, 4, 4 and 4 for the four cascades) with their
history, the integration of the 12 288 probes, and the direct light and the
bounce of a quarter of the voxels. On a machine that is busy
with other work the GPU time of every line grows, because the timer then also
counts waiting.

Memory at 4 cascades, 96 x 72 x 96 cells: 6 RGBA16F volumes of 5.5 MB per
cascade (albedo, normal, emission, distance
field, direct light, light) = 33 MB a cascade, 133 MB in all, the two jump
flooding images 11 MB, the probe image 47 MB
(radiance and irradiance tiles and the visibility of the cells), and the history
of the probes: 24 slots of 9 texels per
probe, 21.2 MB, with the two copies of what the probes showed, 1.8 MB, the
covered shares of the faces of the emissive
cells (an R32UI volume, 2.7 MB per cascade, 10.6 MB) and the 20 bytes a cell of
one cascade that the voxeliser sums them
in, with the triangle that a cell takes its look from, 13 MB: 238 MB in all
(`ctx.gfx.r3d.sdfgiMemoryBytes()`).
`sdfgi_cascades` and the cell count (`cells` in `render3d/sdfgi.zig`) set it.

A graph that does not add the stage pays nothing; the stage off in the graph, or
`Environment.sdfgi` off, runs none of
its passes.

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

Simulation uses `enginex.math.det`. Rendering may use the builtins.

Two machines that run the same simulation from the same inputs must end in the
same state. Replays, lockstep netplay,
a trace compared across a Mac and a Linux box and a bug report that says "seed
7, tick 993" all need it. Jolt and
Box2D already give the same bits everywhere. Game code does not when it calls
`@sin`, `@cos`, `@exp`, `@log`, `@tan`,
`std.math.atan2` or `@mod` on floats:

- In ReleaseFast on macOS, LLVM merges `@sin(x)` and `@cos(x)` into libSystem's
  `__sincosf_stret`, and `@exp`,
  `@log` and `@tan` call libSystem. On Linux and in Debug they run Zig's
  compiler_rt or glibc. These differ in the
  last bit for 1% (sin) to 20% (tan) of inputs.
- `@mod` on floats is lowered by the backend. LLVM computes `fmod(fmod(x, y) +
  y, y)` for a negative `x`. Zig's own
  x86_64 backend, the Debug default on x86_64 Linux, gives `y` where LLVM gives
  `0` for a tiny negative `x`. A heading
  difference of one ulp then turned the hero by a full circle on Linux and not
  on macOS (hero3d, seed 1, tick 993).
- `std.math.pow` for f32 is an approximation that differs from libm in 45% of
  inputs. It is the same everywhere.

`enginex.math.det` has these functions in plain Zig. It uses add, subtract,
multiply, divide, square root,
comparisons and bit operations. Zig's float mode is strict on every target, so
there is no fused multiply-add and no
reordering. The same operations give the same bits on x86_64 and arm64.

```zig
const det = e.math.det;
const s = det.sin(angle);               // f32 or f64, same type out
const a = det.atan2(dir.x, dir.z);      // y first, like std.math.atan2
const k = 1 - det.exp(-rate * dt);
const r = det.mod(x, tau);              // [0, tau), the bits LLVM's @mod gives, on every backend
```

The functions are `sin cos tan sincos atan atan2 asin acos exp log pow sqrt fmod
mod fposmod angleDifference
lerpAngle`. Each is within 1 ulp of the correctly rounded result. `pow` is
within 0.54 ulp in f64, and the f32 `pow` is
the f64 result rounded once. `sqrt` is the hardware instruction, which IEEE-754
requires to be exact. The code is
musl and FreeBSD msun, taken from Zig's `compiler_rt` and `std.math` and copied
into `src/det/`, so a Zig
upgrade cannot change the bits.

The engine calls `det` wherever a value feeds the simulation: `Vec2.angle` and
`fromAngle`, `lerpAngle`,
`angleDifference`, `fposmod`, `Quat.axisAngle`, `fromEuler`, `slerp` and
`toEuler`, 2D transform propagation, camera
damping, shake, look-ahead and paths, the Box2D rotation helpers, the Jolt slope
angle and the animation clock.
Projections, light clusters, shadow splits, the audio mixer and the editor keep
the builtins, because the last bit
does not matter there. Games follow the same split. Steering, AI, timers, camera
rigs and procedural spawns call
`det`. A pulse in a shader uniform may call `@sin`.

Do not compute one quantity with `det` on one machine and a builtin on another.

`det.impl` has the portable code by width (`sin32`, `sin64`).

`zig build det-bench` (use `-Doptimize=ReleaseFast`) prints ns per call against
the builtins. On an Apple M-series
laptop, f32: `sin` 2.2 (builtin 2.2), `cos` 2.4 (2.4), `tan` 2.0 (2.4), `exp`
1.9 (1.2), `log` 1.7 (1.5),
`atan2` 3.3 (3.2), `pow` 6.9 (`std.math.pow` 8.4), `mod` 3.4 (`@mod` 5.6). On an
x86_64 Linux laptop, `sin` 1.6
(2.6), `exp` 3.0 (4.0), `pow` 8.9 (18.8). hero3d runs 100000 ticks in 1.67 s
before and after the change.

### Finding where two runs differ

`det.StateHash` hashes components, structs and floats by bit pattern. Hash each
subsystem into its own hash, print one
line per tick and diff two files:

```sh
zig build hero3d -- --headless --autopilot --seed=1 --ticks=1500 --tick-hash=mac.txt
zig build courier-check -- --headless --autopilot=full --seed=1 --tick-hash=mac.txt
# run the same on the other machine into linux.txt, then
diff mac.txt linux.txt | head -1       # the first line is the first differing tick
```

hero3d writes `tick controls hero wolf camera animation crystals`. Courier
writes `tick hero world bodies camera rng`.
Compare the columns of the first differing line to see which subsystem went
first, then print its fields at that tick.

`examples/hero3d/golden_test.zig` prints `hash=` (hero and wolf positions) and
`state=` (every subsystem on every tick). It
checks that two runs and every worker count agree, and that this machine gives
the values in `examples/hero3d/pins.zig`
for the assets in `assets/3d`. The animation column of the state hash covers the
playback state of each animator and
leaves out its palette and root delta. `zig build hero3d-hash` prints both
lines. Run it on each machine and compare.
`zig build test-hero3d-golden` checks the pinned values. Debug and ReleaseFast
builds give the same values.

### Determinism tests

`zig build test-det` runs `src/det/tests.zig` through the public functions.
`golden.zig` holds 128 random inputs
per function and width. Each has the bits the code gave when the table was made,
and the correctly rounded result
computed with 140-digit decimal arithmetic. The test fails when a bit differs,
so the same file passing on x86_64 and
arm64 is the cross-machine check. It also fails when a result is more than 1 ulp
from the correct one. To add a
function, add its inputs to the table generator, regenerate the table and run
the test on both machines.

## Profiling

F3 toggles the profiler overlay. `-Dprofiler=false` compiles the profiler out.
`--bench=<out.json>` with `--frames=N` and `--warmup=N` runs an example for a
fixed number of frames and writes a report. The format is in `src/profiler.zig`.

`profiler.zone("name")`, `profiler.counter` and `profiler.add` record into the
frame in progress from any engine or game code on the main thread. What a run
measured is its `profiler.Stats`, which a game reads as `ctx.run.profiler`:
`recentFrame()`, `recentZone("tick")`, `recentZones(rows)`, `frameTimes(out)`,
`counterLast("gpu.ms")` and `writeReport(writer, info)`. A tool with no app loop
makes its own with `profiler.Stats.create(.{ .gpa = gpa })` and calls
`frameBegin()` and `frameEnd()` around each frame, as `tools/ecs_bench.zig`
does.

```sh
zig build -Doptimize=ReleaseFast bench                  # Courier, headless: zig-out/bench/headless.json
zig build -Doptimize=ReleaseFast ecs-bench              # ECS and transform benchmark: zig-out/bench/ecs.json
zig build -Doptimize=ReleaseFast audio-bench            # the audio mixer on Courier's sounds and music, no device
zig build -Doptimize=ReleaseFast profiler-bench         # ns per profiler zone, counter write and frame
zig build -Doptimize=ReleaseFast debug-bench            # ns per debug drawing handle, segment and frame merge
zig build -Doptimize=ReleaseFast boids-bench            # 10k to 200k boids: zig-out/bench/boids_*.json
zig build -Doptimize=ReleaseFast physics3d-bench        # 10k boxes and 100 characters
zig build -Doptimize=ReleaseFast det-bench              # deterministic math against the builtins
zig build install-examples; zig-out/bin/bench-compare a.json b.json                 # compare two reports, exit 1 on regression
```

Courier takes the timing options `--lowdpi` (one pixel per point), `--res=WxH`
(a window of exactly that many pixels), `--pass-off=a,b` (switch render graph
passes off), `--no-vsync` and, on macOS, `--unthrottled` (render as fast as the
GPU allows). hero3d takes `--res`, `--no-vsync` and `--unthrottled`, boids takes
`--no-vsync`.

`--lockstep` runs exactly one tick per rendered frame and ignores the wall
clock, so screenshot runs repeat byte for byte. `--seed=N` fixes the random
seed. Courier, hero3d and boids take both. A lockstep run ignores the keyboard,
mouse and gamepads, so touching them does not change the frames.

Screenshots of a lockstep run do not depend on the display. With `--lockstep`
and `--shots=<dir>` (Courier, hero3d) or the rendered checks
(`checks3d`), the engine draws every frame into an offscreen image of a fixed
size
(`app.Config.shot_size`, `ctx.gfx.setFixedSize`) and saves that image, whatever
the window or the monitor. The window shows that image scaled to fit. The size
is
`--res` in points times `--scale` in pixels per point: Courier defaults to
1600x900 at scale 2 (3200x1800, `--lowdpi` is scale 1), hero3d to 1600x900 at
scale 1. It is the image a window of that size would give, byte for byte. Only
Metal does this in a window today. Elsewhere the frame is drawn into the window
and a shot
has the size of the window (a message says so), unless the run is offscreen (see
"Offscreen rendering"), whose frames have this size on Metal and Vulkan. The
editor ignores it in a
window; offscreen, it is the size of the image that stands in for the window.

## Testing

`zig build test` runs the engine unit tests, the unit tests of the 2D profile,
the tests of the sheet packer and of the SMAA scan, the scene tests of Courier,
the headless autopilot, mechanics and jump probes of Courier, the render graph
file check and the benchmark report check. It also runs the boids grid tests,
the headless checks of nav2d and steering2d, the physics3d trace, the hero3d
self checks and autopilot determinism, the headless checks of checks3d and
anim3d, the check that every example rejects an unknown flag, the compile with
`-Dprofiler=false` and the check that a game with no `.profile` stops.

Every `test-*` step and every `check-*` step is added in
`enginex-build/test.zig`; add a new test step there.

| Step | What it runs |
|---|---|
| `test` | Everything above. |
| `test-ecs` | The ECS tests alone. |
| `test-scene` | Scene tests and Courier's scene file. |
| `test-render` | Render graph, material and shader reflection tests. |
| `test-3d` | Math, transforms, glTF, animation, lighting and 3D cameras. |
| `test-physics3d` | The Jolt tests. |
| `test-nav` | The navigation tests: a baked room, a path around a pillar, a place no path leads to, the agent radius, the same bytes from two bakes, a damaged file, agents with 0 and 4 workers. |
| `test-nav2d-editor` | 2D navigation in nav2d's editor (window and GPU): Bake navigation, sent to a folder under `zig-out`, writes the bytes of the committed `nav2d.navmesh2d` and of its stamp, which are the bytes of a fresh bake of the scene. The Inspector says the mesh is up to date. A moved wall makes it say stale, a second bake clears that, and a bake after Undo writes the first bytes again. The Scene view draws the mesh and the selected agent's path, and the Game view draws neither. |
| `test-det` | Golden tables of `math.det`. Run it on each machine. |
| `test-sprite2d` | The built-in sprites and lights, measured in screenshots. Needs a window and a GPU. |
| `test-editor` | The editor document and its commands, without a window. Courier's `--editor-probe` runs in an empty temporary folder (`tools/editor-cwd-test.sh`): the scene, a prefab, the render graph and an asset load from the project, the save lands in `.enginex/editor-probe/` of the project and the working directory stays empty. |
| `test-anim-editor` | The Animation Graph Editor, drawn without a window and driven through its widgets: a graph built from nothing (parameters, states, a 1D blend, transitions with conditions) saves to the bytes of a hand-written file and steps like it tick for tick; a state and a 2D blend sample move by dragging; every kind of edit undoes and redoes to the same file bytes, also after Play and Stop; a crafted file shows each kind of problem; the example graphs have none and save to their own bytes; the graph of a 2D rig previews with the rig's clip lengths and its mask picks from the rig's bones. |
| `test-skel2d-panel` | The Skeleton 2D panel, drawn without a window and driven through its widgets and the Scene view's tools: a two-bone rig built from nothing on a new mesh (bones, binding, automatic weights, a weight typed in) saves, loads again and bends as the engine's arm test expects; a brush stroke changes the weights inside the brush only and leaves every vertex normalised; every kind of edit is one undo step and undoes and redoes to the same file bytes; a bone that changes its parent or is deleted leaves the mesh bound and the other bones in place; the rigs of the example save to their own bytes; the overlay draws the bones, the picked bone and its weight colours for the selected entity only. |
| `test-skel2d-editor` | Opens skel2d in the editor with `ENGINEX_EDITOR_CHECK=1`: the hero scene loads, saves and loads again, and the Animation Graph Editor previews the hero's graph: its active state and transition equal the entity's own graph stepped the same ticks with the rig's clip lengths, at rest and three ticks after the speed is set, and the canvas is live in Play. It then selects the hero: the Skeleton 2D panel opens the rig to the bytes of its file, and a screenshot shows the picked bone and the weight colours of two vertices where the overlay draws them, and none of them with nothing selected. A run with `ENGINEX_EDITOR_CHECK` reads the saved panel layout and never writes it. Needs a window and a GPU. |
| `test-bonemap-editor` | The Bone Map panel, drawn without a window and driven through its widgets, on the MakeHuman character of anim3d with the clip library of `character.glb`: a role given another joint in the joint list saves, the walk is baked again and turns that joint and no longer the old one, also after a fresh load; the example's map opens and saves to its own bytes; every kind of edit is one undo step and undoes and redoes to the same file bytes; a crafted map shows each kind of issue, a click on an issue picks its role and the guess clears it; the overlay marks the picked role's joint where the model has it and every mapped joint by side, for the selected entity only; the preview poses the model with the map as edited before a save, changes no baked clip and gives the pose back; the map of a library is made by the first save and the clips are baked with it. |
| `test-boids` | The boids grid. |
| `test-hero3d` | hero3d self check, scene check, editor ids, the tween and timeline check and autopilot determinism. |
| `bench-checks3d` | `zig build -Doptimize=ReleaseFast bench-checks3d -Dcheck=<name>` times one bench entry of `checks/3d/manifest.zig` and writes `zig-out/bench/<name>-<run>.json` for each of its runs (window and GPU). The effect benches (`ssrbench`, `ssilbench`, `glowbench`, `dofbench`, `exposurebench`, `volfogbench`, `sdfgibench`, `particlesbench`, `trailsbench`) run the graph without the stage, the stage off and on; the scale benches are `distancebench`, `lodbench`, `occlusionbench`, `skinbench`, `streamingbench` and `decalbench`; `animlodbench` is CPU only. |
| `test-checks3d-anim` | Tweens and timelines, an animation graph, the animation level of detail and joint attachments on a plain world, headless: events on their ticks, states and blend weights, the same hashes with 0 and all workers and across a scene reload, palettes unchanged while nothing throttles, and a prop on a joint within 1e-4 m of the skin. |
| `test-anim3d` | The anim3d example headless: scripted keyboard and gamepad input, then the states and blend weights of its graph on given ticks; the human character has 163 joints, 8 influences and 52 face targets, finite palettes and bounds that hold its posed vertices. No window or GPU. |
| `test-anim3d-face` | Rendered check of anim3d's human character: a shot with a face target on differs from the shot with it off around the vertices the target moves and nowhere else (`--face-mutation=ignore` must fail it). Needs a window and a GPU. |
| `test-anim3d-editor` | Opens anim3d in the editor with `ENGINEX_EDITOR_CHECK=1`: the scene loads with the character and its `AnimGraph`, a screenshot has the size of the window and shows a marker where the editor drew it, the Scene view draws the character (the view must change when every entity is deleted, then undone), a save round-trips and the scene file ends byte-identical. It then gives the character an `IkRig` and finds the overlay's colours in a screenshot at the projected targets, the pole and the start of each foot ray, and none of them with nothing selected. It then selects the human character: the Bone Map panel opens `human.bonemap` to the bytes of its file, and a screenshot shows the marker of the picked role's joint and the markers of a left, a right and a centre role where the overlay draws them, and none of them with nothing selected. Needs a window and a GPU. The Animation Graph Editor then previews the character's graph: its active state and transition equal the entity's own graph stepped the same ticks, at rest and three ticks after a jump, and the canvas is live in Play. |
| `test-retarget` | The retargeting tests: the name guess for each rig and for Mixamo, Rigify, MakeHuman and mannequin names, bone map files, end effectors of a walk and arm clips between the two example rigs, arms out of the body, a round trip, hips scaling, a swapped map, level of detail with IK and attachments for 0 and 4 workers, and the Inspector notes with a hot reload. |
| `test-anim3d-retarget` | Rendered check of a walk retargeted from `character.glb` to the MakeHuman character, side by side: end effectors in pixels, coverage and silhouettes against a shot of the empty ground (`--retarget-mutation=own` must fail it). Runs offscreen. |
| `test-hero3d-editor-nav` | Navigation in hero3d's editor (window and GPU): Bake navigation, sent to a folder under `zig-out`, writes the bytes of the committed `hero3d.navmesh` and of its stamp and leaves the mesh up to date, the Scene view draws the mesh and the wolf's path, and the Game view draws neither. |
| `test-hero3d-golden` | hero3d autopilot hashes against pinned values. |
| `test-checks3d-pointshadow` | Point light shadows in screenshots. Needs a window and a GPU. |
| `test-hero3d-render` | hero3d drawn offscreen gives the autopilot hashes of `test-hero3d-golden`, and a real-time run loads. Needs a window and a GPU. |
| `test-checks3d-debugdraw` | Debug drawing in screenshots: a line in front of a wall shows, a depth tested box behind the wall does not, the same box with the depth test off does, a 2D circle is where the 2D view puts it, and with `debug.enabled` false the picture is the one without shapes, byte for byte. Needs a window and a GPU. |
| `test-checks3d-shadow` | The sun's cascaded shadows and a spot light's shadow in screenshots: the ground in a plank's shadow is darker with shadows on than off, a patch beside it is not. Needs a window and a GPU. |
| `test-hero3d-shadow-bias` | Shadow bias in metres in screenshots, offscreen by default: the lit gap at the foot of a 0.3 m cube 10 m below a spot light, of a 0.5 m cube and of a 0.1 m slab under the sun at 45 degrees is under 3 cm, a grazing floor and the back of a double-sided quad have no acne, and the cascades match the sun atlas of two graphs (4096 and 2048 texels). |
| `test-checks3d-sky` | Colours are sRGB as written: a white floor under a uniform sky, a sun, a point light and a spot light has the radiance of the colour converted to linear, read from the HDR target (the graph copies it to the window with no tonemap). Needs a window and a GPU. |
| `test-checks3d` | Every rendered check of `checks/3d` (`checks3d --check=<name>`; the list is `checks/3d/manifest.zig`): sky, skyshape and fogstart so far. `test-checks3d-<name>` runs one. Needs a window and a GPU. |
| `test-checks3d-material` | Materials on `builtin:cube` mean what they say: a smooth metal cube takes the colour of the sky and none of the sun, a matte cube shows the sun, a rough metal cube is blurred, an emissive colour glows, and a cube without a material looks as it always did. Needs a window and a GPU. |
| `test-checks3d-roughness` | The roughness limiter, on a rippled shiny metal floor seen from above with a camera that moves a millimetre a frame and no TAA: with it on, the share of floor pixels that jump 24 levels between two frames (sparkles) falls at least 10 times and the largest change of a 16 x 16 block between two frames at least 1.3 times; a flat plate of the same metal is not changed by it while the floor is; amount 0 draws what it draws off. Needs a window and a GPU. |
| `test-checks3d-fx` | Ambient occlusion darkens the foot of a wall and not open floor, and fog moves a far block to its colour and leaves a near one, in screenshots. Needs a window and a GPU. |
| `test-checks3d-aa` | MSAA and FXAA soften the edges of a block in screenshots, and the editor's target preview follows the FXAA switch. Needs a window and a GPU. |
| `test-checks3d-taa` | Temporal antialiasing softens the edges of a block and leaves no ghost of a block that moved, the velocity view shows its motion, and the render scale keeps the window size and softens at 1.5. Needs a window and a GPU. |
| `test-checks3d-fsr2` | FSR2 at half the render scale is closer to the full resolution picture than a bilinear resample, leaves no ghost of a block that moved, and starts again at a camera cut. Needs a window and a GPU. |
| `test-checks3d-volfog` | Volumetric fog off draws what the graph without the stage draws, byte for byte; a wall's shadow darkens the air; a lamp lights a fog volume; reprojection calms a still picture; a camera cut or a reset drops the history. Needs a window and a GPU. |
| `test-checks3d-quality` | The antialiasing and upscaling settings: `ctx.gfx.setAntialiasing` and `ctx.gfx.setUpscaler` through every mode on the default graph, after Add to graph. Needs a window and a GPU. |
| `test-checks3d-ssr` | Screen-space reflections off (the stage) draw what the graph without the stage draws, byte for byte; a smooth floor shows the colour of a cube where the cube's image lies and not beside it; a rough floor, a cube out of view and a sky of the cube's colour leave the floor as the environment alone draws it, with no dark pixels at the edge of the picture; a still camera gives a still picture, with and without TAA, and the first frame after a camera cut equals the settled one; the silhouette of the reflection of a leaning pillar stays within 0.5 pixels RMS of a straight line (0.6 at half size). Needs a window and a GPU. |
| `test-checks3d-ssrturn` | A mirror wall under a black sky turns from 0 (its plane holds the view direction) to 90 degrees (it faces the camera) with a glowing box at the place its reflection shows at the wall's middle: the light the reflections add at 45 degrees, where the ray leaves sideways across the picture, is 0.5 to 2 times the value at 0, past 45 it only falls, by at most 0.35 of its largest value per degree, and at 90 nothing is left; while the wall turns half a degree a frame the largest 16 x 16 block step between frames stays at or below 0.3008. Offscreen with `-Doffscreen` (the default on Metal and Vulkan), or in a window. |
| `test-checks3d-ssil` | Screen-space indirect lighting off (the stage) draws what the graph without the stage draws, byte for byte; a white floor beside a lit red wall is redder near it, less farther and not beyond the radius; a white wall in the shade is brighter with a lit one opposite; the picture does not grow over 120 still frames; an open floor under a bright coloured sky and a metal slab do not change; a still camera gives a still picture; a camera on the move keeps the bounce; `resetHistory` and a camera cut drop the history and it comes back; half size, TAA, a render scale and FSR2 show the bounce; switching the light on in a settled still view adds light from the first frames, comes within a measured bound of the settled picture and changes no 16 x 16 block between two frames by more than a camera cut does. Needs a window and a GPU. |
| `test-checks3d-dof` | Depth of field off (the camera's, or the stage) draws what the graph without the stage draws, byte for byte; a slab beyond the far distance has a blurred edge, one in focus is as sharp as without the stage, one in the transition is in between; a slab at 1 m has a smooth edge with no ring over a sharp wall; a sharp slab and a blurred wall do not bleed over each other either way; the shapes and qualities blur alike; the blur holds with TAA, with a render scale of 0.5 and with FSR2; a camera that slides while the focus distance falls, without and with TAA, and a point that moves a pixel a frame, do not flicker. Needs a window and a GPU. |
| `test-checks3d-decal` | No decal in view, an inert decal, a cull mask that shares no layer and a decal past its distance fade all draw the scene without decals, byte for byte, and giving the meshes the layer brings the decal back to the byte; a decal changes its box and not one pixel outside it; the albedo mix, the upper and lower fades give their numbers; a normal fade of 0.5 keeps a wall at a right angle free of paint while the floor keeps it; a normal map tilted towards the sun, a metal ORM texture and an emission texture change what they should; a one texel checker on a floor and a wall does not flicker in any 16 x 16 or 4 x 4 block as the camera orbits, and a target does not swim on its surface, without and with TAA. Needs a window and a GPU. |
| `test-checks3d-glow` | Glow off (the stage) draws what the graph without the stage draws, byte for byte; a surface under the threshold adds no glow and is not changed by the blend, one over it glows; a 7 pixel dot at 20.0 has a glow within a band of the measured one (peak 0.10 to 0.22, a tenth at 12 to 35 px); a 2 pixel glint at 300.0 splashes under 0.05; a dot that moves a pixel a frame keeps its glow's peak and energy within x1.2; the dot and a slab sliding 1.5 pixels a frame, without and with TAA, change no 16 x 16 block by more than a bound and keep its step steady; a still camera with TAA gives a still glow; `addToGraph(.taa)` on a graph with the stage puts the temporal pass in front of it. Needs a window and a GPU. |
| `test-checks3d-exposure` | A camera with the default exposure, and the stage off, draw what the graph without the stage draws, byte for byte; a camera multiplier of 2 and 0.5 scales a wall by 2 and 0.5; each tonemap curve (and white point) reads within 2 levels of a reference at greys of 0.05 to 4; auto exposure starts settled, settles a 0.05 wall and a 0.8 wall to the same display value, falls back smoothly in about 90 frames after a turn from the dark wall to the bright one and rises smoothly on the way back (no reversal, no step beyond a bound, no 16 x 16 block that steps more than 14 levels), and a still camera, without and with TAA, changes no block; `addToGraph(.taa)` on a graph with the stage puts the temporal pass in front of it. Writes `zig-out/exposure_curve.csv`, the mean level and the largest block step of every frame. Needs a window and a GPU. |
| `test-checks3d-streaming` | Asset streaming over a road of props that holds 2.6 times the memory budget: the streamed models stay under the budget, every prop within the far plane has its model, no update takes more than 20 ms of CPU time of the main thread (wall times are printed, not asserted), everything is freed with the camera far from the road, and a walk back shows no 16 x 16 block that differs from the run with everything loaded (the first run is that reference). Needs a window and a GPU. |
| `test-checks3d-smaa` | SMAA softens the edges of a block, keeps more of a grille of thin rods and of a texture than FXAA, a higher edge threshold finds fewer edges, and with the pass off the image equals the one without it. Needs a window and a GPU. |
| `test-mesh2d-aa-add` | Add to graph for FXAA and SMAA on a graph that ends in a present pass with three inputs (mesh2d's lit graph, with turned rectangles that have hard edges): adding both leaves the picture the same bytes, FXAA on and SMAA on each change at least half of the hard-edge pixels, and both off give the first bytes again. Needs a window and a GPU. |
| `test-mesh2d-smaa` | SMAA in a 2D game (mesh2d, whose `smaa.zon` puts SMAA in its build): turned rectangles drawn with hard edges, with SMAA off and at each preset. At least 0.35 of the edge pixels take a value in between, flat areas stay within 1 level, and an edge threshold of 0.4 leaves a weak edge alone. Needs a window and a GPU. |
| `check-cross` | Compile the engine and the examples for Windows (Direct3D 11) and Linux, on x86_64 and aarch64, each with Vulkan and with GL. It ignores `-Dbackend`. With `-Doptimize=ReleaseSafe` it also scans the outputs for paths of the build machine. |
| `check-release-paths` | Build shipping games (Courier, hero3d, the 2D and 3D `enginex init` games, and Courier for Windows and Linux), scan them for `/Users/`, `/home/`, `/nix/store/`, `.zig-cache`, the home folder and the checkout path, and run Courier and the `init` games from a copy of their folder in another working directory. |
| `check-cross-c` | Compile sokol's C sources for Linux, for Vulkan and for GL. Needs a Linux sysroot. |
| `test-2d` | The engine unit tests built with the 2D profile, without and with `.smaa = true`. The build also fails when that engine, or Courier's, reaches Jolt, Recast, meshoptimizer, cgltf or an FSR2 shader. |
| `test-profile-required` | Generate a 2D game, remove its `.profile` line and build it: the build must fail with the message that names `.@"2d"` and `.@"3d"`. Part of `test`. |
| `test-smaa-detect` | Generate a 2D game, check its build leaves SMAA out and fetches no `smaa` package, add an smaa present pass to its graph, check the next build takes SMAA in. Needs the network. |
| `test-package` | A game generated by `init` builds and runs against the release archive of only the files that `.paths` in `build.zig.zon` lists, as a consumer of the package gets them. Needs the network. |
| `test-install` | The path from a clean machine: `zig build install` installs only `enginex`, `enginex init` pins the release archive (a local archive, not the network), and the game builds and runs without building Jolt, Recast, FSR2 or meshoptimizer. Needs the network for the other dependencies. |
| `test-init` | Generate a 2D and a 3D game with `enginex init` from a local release archive, check `build.zig.zon` pins that archive by URL and hash, build, test and run each headless, then open each in the editor with `ENGINEX_EDITOR_CHECK=1 ./<game> --editor` run in `zig-out/bin`, which must hold the same files afterwards. The editor lists the project's scene files, reads the render graph from the project and an asset from the asset folder, loads the game's scene, draws it in the Scene view (the view must change when every entity is deleted, then undone), saves an edit, undoes it and saves again, and loads the saved file again; the scene file ends byte-identical. Needs a window and a GPU. |
| `test-ik` | The IK tests: solvers on a skeleton, constraints on animated entities, foot placement on physics ground. |
| `test-steering` | The steering tests: neighbour grid, ORCA avoidance, goals, a door with nav paths. |
| `test-steering2d` | The steering2d example headless with 0 and 4 workers: both end in the pinned state. Part of `test`. |
| `test-nav2d` | nav2d headless: every agent reaches the target around the walls with the door open, closed and cycling, 0 and 4 workers give one state, and the committed mesh is a fresh bake of the scene. |
| `test-flags` | Every example rejects an unknown flag with exit code 2. Part of `test`. |
| `test-no-comments-gate` | The self-test of `lint/scripts/no-comments-gate.sh`. Needs bash and git. |
| `test-lights2d` | Soft 2D lights in screenshots: point and directional lights, soft shadows, normal maps and light masks. Needs a window and a GPU. |
| `test-mesh2d` | 2D meshes in screenshots. Needs a window and a GPU. |
| `test-culling2d` | 2D culling in screenshots. Needs a window and a GPU. |
| `test-particles2d` | 2D GPU particles in screenshots. Needs a window and a GPU. |
| `test-skel2d` | The 2D skeletal animation tests: skinning, weights, normals, graph, replay. |
| `test-skel2d-render` | 2D skeletal animation in screenshots: a golden frame, seams, flicker and normals under bones. Runs offscreen. |
| `test-courier-editor` | Courier in the editor: the Scene and Game views drawn in one frame show the soft 2D shadows each shows alone, and the scripted session (`--editor-shots`) makes its edits and takes its pictures to the end. Needs a window and a GPU. |
| `test-courier-render` | Courier's per-tick state hashes with every frame drawn offscreen equal the headless ones. Needs a window and a GPU. |
| `test-checks3d-scenes` | Every checks3d scene loads and is in canonical form. Part of `test`. |
| `test-checks3d-env` | The sky, ambient light and reflections in screenshots. Needs a window and a GPU. |
| `test-checks3d-ssao` | Ambient occlusion in screenshots. Needs a window and a GPU. |
| `test-checks3d-shadowedge` | The edges of sun and spot shadows: no texel steps, no flicker, one width across a cascade seam. Needs a window and a GPU. |
| `test-checks3d-taasharpen` | The sharpening of the temporal pass cannot push a bright rim past its bound. Needs a window and a GPU. |
| `test-checks3d-taamotion` | The velocity of moving, skinned and blended meshes under temporal antialiasing. Needs a window and a GPU. |
| `test-checks3d-editoraa` | The Render Graph panel preview follows the FXAA switch. Needs a window and a GPU. |
| `test-checks3d-editortaa` | Temporal antialiasing in the editor's Scene view. Needs a window and a GPU. |
| `test-checks3d-trails` | Trails in screenshots. Needs a window and a GPU. |
| `det-bench` | ns per call of `enginex.math.det` against the builtins. Use `-Doptimize=ReleaseFast`. |
| `hero3d-hash` | Prints the hero3d autopilot hash and state hash for seeds 1 and 7, to compare machines. |
| `gamepad-probe` | Prints every gamepad button, stick and trigger change as the action map sees it. No window. |
| `audio-bench` | Mixes 120 s of Courier's sounds and music with no audio device and prints the time. Use `-Doptimize=ReleaseFast`. |
| `profiler-bench` | Prints the ns of a profiler zone, a counter write and a frame of bookkeeping with 60 zones. Use `-Doptimize=ReleaseFast`. |
| `debug-bench` | Prints the ns of a debug drawing handle, of a segment and of a frame's merge and drop per segment. Use `-Doptimize=ReleaseFast`. |
| `init` | `zig build init -- --2d <dir>`: write a new game. |
| `check-noprofile` | Compile Courier with `-Dprofiler=false`. |
| `linux-link` | Link for Linux, with `-Dtarget` and `-Dlinux-sysroot`. Links Vulkan, or GL with `-Dbackend=gl`. |
| `check-backend` | Fail when a Linux build does not link `libvulkan` without `-Dbackend` (or with `-Dbackend=vulkan`), or does not link `libGL` with `-Dbackend=gl`. Part of `check-cross`. |

Tests describe what the engine does through its public interface. The engine
tests read two fixtures in `src/testdata`: a font and a small skinned model,
`models/rig.glb`, made by `tools/make_rig.py`. The checks on the real hero3d
models are in `zig build test-hero3d`.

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
