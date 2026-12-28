# Add a game to a build

The `build.zig` of a game imports the build code of engineX as `enginex` and
adds the game with `addGame`. This is the `build.zig` that `enginex init`
writes:

```zig
{{#include ../../../tools/enginex/templates/common/build.zig}}
```

`enginex.create(b)` reads the command line options, such as `-Deditor` and
`-Dbackend`, and returns the handle. Call it once per `build.zig`. A `build.zig`
with several games calls `eng.addGame` once for each.

`addGame` adds the executable and installs it, with a copy of the assets in
`zig-out/bin/assets`. It adds the steps `run` and `test`: `zig build run --
<args>` runs the game in the build root with the arguments after `--`, and
`zig build test` runs the `test` blocks of the game's root module.

## `GameOptions`

| Field | Default | Meaning |
| --- | --- | --- |
| `name` | required | The name of the executable. |
| `root_source_file` | required | The root file of the game, which has `main`. |
| `target` | required | Usually `b.standardTargetOptions(.{})`. |
| `optimize` | required | Usually `b.standardOptimizeOption(.{})`. |
| `profile` | required | `.@"2d"` or `.@"3d"`. See [Profiles](#profiles). |
| `assets` | none | The folder of the game's runtime assets. The build installs a copy next to the executable. |
| `project_dir` | the build root | The folder the editor reads and writes scenes and the render graph in. |
| `standard_steps` | `true` | `false` leaves out `run`, `test` and the install, for a `build.zig` with several games that names its own steps. |
| `profiler` | `-Dprofiler` | Compile the profiler. |
| `editor` | `-Deditor` | Compile the scene editor and Dear ImGui. |
| `debug_draw` | `-Ddebug-draw` | Compile `enginex.debug` drawing. |
| `backend` | `-Dbackend` | The graphics backend. |
| `shipping` | `null` | `null` makes an optimized build without the editor a shipping build. `false` keeps the paths of the build machine in an optimized build. `true` leaves them out of any build. |
| `smaa` | `null` | `null` compiles SMAA when a render graph under `project_dir` or `assets` has a present pass of the `smaa` effect. `true` and `false` override the scan, for a graph kept elsewhere. |
| `sheets` | none | Folders of frame images that the build packs into sprite sheet atlases. |

`addGame` returns a `Game`:

| Field | What it is |
| --- | --- |
| `exe` | The executable. |
| `module` | The game's root module. It imports the engine as `enginex`. |
| `engine` | The engine module, built for this game's profile and options. |
| `run`, `run_step` | The run of `exe` with the arguments after `--`. |
| `test_step` | The run of the tests of the game's root module. |
| `sheet_runs` | The steps that pack `sheets`. |

`game.addShader(.{ .name = "mine", .source = "src/shaders/mine.glsl" })`
compiles a sokol-shdc shader of the game for every backend and lets the game
import it as `shd_mine`.

## Profiles

`.profile` is decided at build time and has no default. A build without it
stops with a message that names both choices. The build of a game prints
the profile it uses.

| Profile | What is built |
| --- | --- |
| `.@"2d"` | The 2D canvas, Box2D and the editor's 2D Scene view. No `render3d`, `physics3d`, `nav3d` or `camera3d`, and no Jolt, Recast, meshoptimizer, cgltf or FSR2. |
| `.@"3d"` | Everything, the 2D half included: a 3D world, a 3D world with a 2D HUD, or a mix. Jolt, Recast, meshoptimizer, cgltf and FSR2 make its first build slower. |

A 2D game that names `enginex.render3d`, `enginex.physics3d`, `enginex.nav3d`
or `enginex.camera3d` gets a compile error that says it needs
`.profile = .@"3d"`. Its render graph loader refuses a `scene3d` pass and names
the pass and the file. Components, pass kinds and material layouts carry a
dims tag: a component sets `pub const scene_dims = .@"2d"` or `.@"3d"`, and a
component without a tag is offered in both profiles. The editor's Add component
list, Render Graph panel and toolbar follow the profile.

## Options in the code

`enginex.profile` and `enginex.build_options` hold the build's choices as
compile-time constants. `e.profile.has3d` is true in a `3d` build, and
`e.build_options` has `editor`, `profiler` and `debug_draw`. Each is the value
of the `GameOptions` field of that name, or of its option, `-Deditor`,
`-Dprofiler` or `-Ddebug-draw`, when the field is null. Game code that names
a 3D module, or a declaration of `e.editor`, which is an empty struct without
the editor, puts it behind a `comptime` check:

```zig
{{#include ../../snippets/add_game.zig:profile}}
```

The branch that is not taken is not compiled, so a 2D build of this game never
names `e.physics3d`.

## The asset and project folders

The runner sets the asset folder of a run, `ctx.assets.files`. It is the
`assets` folder of the source tree when it exists, else `assets` next to the
executable. A shipping build also tries `assets` in the working directory.
`--assets=<dir>` overrides all of them.

`enginex.fileio.project_dir` is the absolute path of the project folder, and
`enginex.fileio.projectPath(&buf, "scenes/main.scene")` is the path of a file
in it. A build that knows its project folder reads, lists and saves below that
folder and the asset folder. The game and the editor then run the same from
`zig-out/bin`, from an IDE or from any other folder.

## Shipping builds

A build with `-Doptimize=ReleaseSafe`, `ReleaseFast` or `ReleaseSmall` and no
editor is a shipping build. It carries no path of the build machine:

- `project_dir` is empty, so `enginex.fileio.projectPath` returns null and the
  game reads the files compiled into it, such as its render graph.
- The asset folder is `assets` next to the executable.
- The debug information is stripped, so a panic prints addresses without file
  names.

Ship the executable with its `assets` folder. Debug builds, and release builds
with `-Deditor=true`, keep the paths for hot reload and the editor.
`.shipping = false` keeps them in an optimized build too. The examples of the
engine repository do this, so that benchmarks run from the source tree find
their assets.

On Linux a shipping build made with `-Dlinux-sysroot=<dir>` targets glibc 2.31,
the version of Debian 11 and Ubuntu 20.04. It gets the standard dynamic linker
and no RUNPATH, so it runs on a distribution without Nix. Without the option a
release build is native, and inside a Nix shell it gets the Nix loader and
RUNPATH. Build the sysroot with `nix build .#linux-sysroot-x86_64`, then limit
pkg-config to it the way `nix run .#check-linux` does:

```sh
PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR=<sysroot>/lib/pkgconfig:<sysroot>/share/pkgconfig \
  zig build -Doptimize=ReleaseSafe -Dlinux-sysroot=<sysroot>
```
