# Contributing

[CONTRIBUTING.md](https://github.com/engineX-org/enginex/blob/main/CONTRIBUTING.md)
in the repository has the rules for a change: the dev shell, one pull request
per change, the tests and docs a change carries, and how this guide is built.
This page maps the repository and its test steps.

## Layout

```text
build.zig           the build helper `addGame`, the examples, the tools and the benchmarks
enginex-build/      the build code: game.zig is the helper, test.zig adds every `test-*` and `check-*` step,
                    examples.zig lists the examples, and the tools only the build runs
src/                the engine, root file src/enginex.zig
examples/           example games, see the Examples page of the guide
assets/3d/          the art of hero3d, checks3d and the engine's 3D tests: models, props, decals, the font, the navmesh
checks/3d/          checks3d: the rendered 3D checks and benches, one program (`zig build checks3d -- --check=<name>`)
tools/              the `enginex` command line with its templates, the benchmarks, the benchmark report
                    comparer, the gamepad probe, and the scripts the test steps run
third_party/        single-header C libraries: cgltf, stb (with stb_vorbis) and dr_mp3
lint/, prek.toml    the lint rules and scripts, and the hooks that `just lint` runs
docs/               this guide and its snippets
Justfile            `just lint`, `just test` and `just docs`
flake.nix           the Nix dev shell and the Linux sysroots
```

The engine folders under `src/` are `anim`, `camera2d`, `det`, `ecs`, `editor`,
`gamepad`, `material`, `nav2d`, `nav3d`, `particles`, `physics2d`, `physics3d`,
`platform`, `profiler`, `render3d`, `rendergraph`, `scene`, `shaders`,
`steering` and `testdata`. The files directly under `src/` include:

- the app loop: `app.zig`, `runner.zig`, `loop.zig` and `startup.zig`;
- the 2D layer: `gfx.zig`, `sprite2d.zig`, `mesh2d.zig`, `lights2d.zig`,
  `particles2d.zig`, `skel2d.zig`, `text.zig` and `debug.zig`;
- the math: `math.zig`, `math3d.zig`, `det.zig` and `clock.zig`;
- `audio.zig`, `input.zig`, `gamepad.zig`, `fileio.zig`, `transform.zig`,
  `camera3d.zig`, `profiler.zig` and `profile.zig`.

## Engine tests

`zig build test` runs the tests that need no window or GPU: the engine unit
tests, built with the 3D profile and with the 2D profile, the scene tests, the
headless checks and autopilot runs of the examples, the render graph and
benchmark report checks, the check that every example rejects an unknown flag,
a compile with `-Dprofiler=false` and the check that a game with no `.profile`
stops. `just test` runs the same.

Every `test-*` step and every `check-*` step is added in
`enginex-build/test.zig`. Add a new test step there. `zig build -l` lists every
step with one line on what it runs. The steps fall into a few groups:

- `test-<area>`, such as `test-ecs`, `test-scene`, `test-render`, `test-nav`
  and `test-det`, run one part of the engine's tests.
- `test-<example>` and `test-checks3d-<name>` render scenes in a window and
  compare the pixels with a reference. They need a window and a GPU.
  `test-checks3d` runs every check in `checks/3d/manifest.zig`.
- `test-<example>-editor` and `test-init` open a game in the editor with
  `ENGINEX_EDITOR_CHECK=1`, drive it and check what it saves.
- `test-install`, `test-package` and `test-smaa-detect` need the network.
- `check-cross` compiles the engine and the examples for Windows and Linux,
  on x86_64 and aarch64, with Vulkan and with GL. `check-cross-c` compiles
  sokol's C sources for Linux and needs a Linux sysroot.
- `check-release-paths` builds shipping games and fails on a path of the build
  machine in them.

The engine tests read two fixtures in `src/testdata`: a font and a small skinned
model, `models/rig.glb`, which `tools/make_rig.py` makes.

To add a function to `math.det`, add its inputs to the table generator,
regenerate the golden table and run `zig build test-det` on x86_64 and on
arm64.

## The editor

The editor lives in `src/editor/`. `-Deditor=false` keeps every editor file,
Dear ImGui and the cimgui bindings out of the build, and `zig build
check-cross` passes with both settings. Dear ImGui, the docking branch, comes
from floooh/dcimgui, pinned by commit in `build.zig.zon`, and drives sokol
through `sokol_imgui`. The 3D Scene view's gizmo is ImGuizmo, pinned by commit
as a lazy dependency. It is fetched and compiled as C++ only when `-Deditor` is
on, with `editor/gizmo_shim.cpp` as its C interface for the Zig side. Both are
MIT.

- Undo. A field edit is a command with the scene id, the component and its
  bytes before and after, and a drag or typing merges into one. The bytes own
  their strings and name entities by scene id, so they survive a rebuild.
  Create, duplicate, paste, delete, adding or removing a component and adding
  a prefab store the scene text before and after and hand it to the host's
  reload. `editor/doc.zig` holds every command and has no ImGui, so
  `editor/tests.zig` and `zig build courier-check -- --headless
  --editor-probe` drive them directly.
- Rendering. `ctx.gfx.requestView` asks for a view. With an editor the graph
  runs once per visible view into its own RGBA8 image, `ctx.gfx.viewImage`,
  and the interface is drawn into the window afterwards with
  `ctx.gfx.postFrame`. The Scene view has its own camera and draws the world
  layers only, since the layers a graph draws in screen space, such as the
  background, foreground and HUD, are laid out for the game's camera. The Game
  view's size is the size the game records its frame for. The editor builds
  the 3D frame once for each view.
- Temporal antialiasing. Each view keeps its own jitter state, previous view
  matrices and history. A model's own motion comes from the poses the Game
  view already recorded.
- Context preview. `editor.context.leaveOut` leaves the instances of the
  edited file out of the context world. In 3D, `editor.context.attach3D` hands
  that world to `Render3d.setContext` once a frame, and the PBR shader takes
  `context_dim` of colour and light out of its models in the Scene view's
  frame, slot 1. The shots `editor_game_context_on.png` and `_off.png`, and a
  probe that compares the recorded commands, check that the Game view does not
  change with the switch.
- Input. ImGuizmo ignores clicks that land on a widget, so the window has no
  widget over the 3D view: `ConfigWindowsMoveFromTitleBarOnly` is on and the
  view reads the mouse directly.
- Screenshots. `ctx.gfx.requestScreenshot` of an editor frame captures the
  whole window, on Metal and GL. `zig build courier-check --
  --editor-shots=<dir>` plays Courier's scripted session,
  `examples/courier/editor_script.zig`, and saves fourteen pictures: two of the
  Render Graph panel, then default, selected, moved (`--editor-select=<id>`), a
  floor with its style (`--editor-floor=<id>`), a prefab tab
  (`--editor-prefab=<path>`), the Inspector on a capsule collider
  (`--editor-capsule=<id>`), the row menu of that entity with Open scene open,
  a sub-scene tab (`--editor-subscene=<file>`, centred with
  `--editor-subfocus=<id>`) without and with its context, the Game view with
  the context on and off, and the Hierarchy's Runtime section during Play with
  one of its entities in the Inspector. Without the id flags the session finds
  its entities by name, so it keeps working when the scene's ids change. The
  session checks itself and exits with 1 when an edit does not show in the
  document, a picture is missing, a pair of pictures that must differ or be
  equal is not, or Play lists no spawned entity under Runtime. It runs with
  seed 1 unless `--seed` says otherwise, so two offscreen runs save the same
  bytes.
- Tabs. A panel never opens, switches or closes a tab while it draws, since
  the change rebuilds the world and the entity list the panel is walking.
  `ed.tabs.request(ed, path)` and `ed.tabs.requestNew()` queue it, and
  `ed.tabs.applyRequests(ed)` runs it at the start of the next frame, next to
  the tab bar's own requests.
- Inspector widgets. Every widget has an ID of its own: a struct, a union
  payload, an array element or an optional payload pushes one.
  `editor.id_check.run(gpa, &registry)` draws every component headless and
  counts duplicates. Courier's tests, `zig build test-hero3d` and the editor
  tests call it.
- Optionals, unions and sparse enums are edited through accessors the
  registry generates in `Field`, `opt`, `un` and `values`, not by layout.
- Paths. The editor builds the path of every file it reads, lists or saves
  from `source_dir` with `Doc.sourcePath`, or from the folder of a data set
  with `Doc.dataPath`, never from the working directory. `Doc.sourceName`
  turns a typed absolute path below the source folder into a name.
