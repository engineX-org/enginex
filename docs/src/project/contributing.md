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
third_party/        single-header C libraries: cgltf, stb and dr_mp3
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
