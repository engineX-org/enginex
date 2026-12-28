# Shipping builds

A shipping build is the build you give to players. It carries no path of the
build machine, reads its project files from the copies compiled into it, and
finds its assets next to the executable. [Ship a
game](../tutorials/ship-a-game.md) makes one step by step.

## What makes a build a shipping build

A build with `-Doptimize=ReleaseSafe`, `ReleaseFast` or `ReleaseSmall` and no
editor is a shipping build. `-Deditor` is false for every optimized build
unless you pass `-Deditor=true`. The `shipping` field of `GameOptions` decides
it in `build.zig`: `null`, the default, follows the rule above, `false` keeps
the paths of the build machine in an optimized build, and `true` leaves them
out of any build. The examples of the engine repository use `false`, so that
benchmarks run from the source tree find their assets.

A shipping build differs from the builds you work with in three ways:

- `project_dir` is empty, so `enginex.fileio.projectPath` returns null. The
  game reads the scenes, prefabs, data files, materials and render graph that
  `addGame` compiled into it. An edit to a scene file shows only after a
  rebuild.
- The asset folder is found from the executable and the working directory,
  not from the source tree. See [The folder](#the-folder).
- The debug information is stripped, so a panic prints addresses without file
  names.

Debug builds, and release builds with `-Deditor=true`, keep the paths for hot
reload and the editor.

## Options

[Build options](options.md) lists every option. These are the ones that
change what ships:

| Option | For a shipping build |
| --- | --- |
| `-Doptimize` | `ReleaseSafe` keeps Zig's safety checks, so a bug stops the game with a message instead of corrupting memory. `ReleaseFast` drops them. `ReleaseSmall` makes the smallest executable. |
| `-Dtarget` | The platform to build for, such as `x86_64-windows-gnu`. Unset builds for the machine you are on. |
| `-Dbackend` | The graphics backend. Each platform has a default, listed in [Build options](options.md). |
| `-Dprofiler` | True by default, so a shipping build has the profiler, its F3 overlay and `--bench`. `-Dprofiler=false` leaves them out. |
| `-Deditor` | False for optimized builds. `true` adds the editor and makes the build keep the paths of the build machine. |
| `-Ddebug-draw` | False for optimized builds. `true` keeps `enginex.debug` drawing. |

The executable of the 2D platformer of the tutorials, built on an Apple
silicon Mac, has these sizes:

| Options | Size |
| --- | --- |
| `-Doptimize=ReleaseSafe` | 3.8 MB |
| `-Doptimize=ReleaseSafe -Dprofiler=false` | 3.7 MB |
| `-Doptimize=ReleaseFast` | 4.2 MB |
| `-Doptimize=ReleaseSmall` | 2.7 MB |

## The folder

`zig build` installs the game into `zig-out/bin`, or into
`<prefix>/bin` with `--prefix <prefix>`:

```text
zig-out/bin/
  platformer           the executable, platformer.exe on Windows
  assets/              a copy of the folder that GameOptions.assets names
    art/
    fonts/
    .enginex/          the sprite sheet atlases the build packed, when GameOptions.sheets has any
```

Ship the executable with its `assets` folder next to it. Everything else the
game needs is compiled into the executable.

A shipping build looks for its asset folder in this order:

1. The folder that `--assets=<dir>` names.
2. `assets` next to the executable.
3. `assets` in the working directory.

When none of them exists, the game prints
`<name>: cannot find the assets folder (pass --assets=<dir>)` and exits with
code 2. [Assets and files](../manual/assets-and-files.md) explains the asset
store. A game that keeps its assets in a pack file instead of a folder gives
the store an `AssetIo`, as that page shows.

## User data

The game keeps settings and save games in a folder per user, named after
`Options.name`. [Assets and files](../manual/assets-and-files.md#user-data)
lists the folder of each platform and the calls that read and write it. A
game that writes no file there creates no folder.

## Platforms

| Platform | Target | Backend | Notes |
| --- | --- | --- | --- |
| macOS | the host, `aarch64-macos` on Apple silicon | Metal | The linker signs the executable ad hoc. |
| Windows | `x86_64-windows-gnu` | Direct3D 11 | Cross-compiles from any host. The executable uses the console subsystem. |

[Cross-compiling](../platforms/cross-compiling.md) covers the compile checks
of the engine repository, and the [platform matrix](../platforms/index.md)
lists what each platform supports.
