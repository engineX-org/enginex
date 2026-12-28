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
| Linux | `x86_64-linux-gnu` or `aarch64-linux-gnu` | Vulkan, or OpenGL with `-Dbackend=gl` | Links the libraries of a Linux sysroot, from any host with Nix. See [Linux](#linux). |

### Linux

A Linux shipping build links the X11, PulseAudio and Vulkan or GL libraries of
a Linux sysroot. The executable then names the standard dynamic linker, such as
`/lib64/ld-linux-x86-64.so.2`, and no library folder of the build machine. The
flake of engineX builds the sysroot from the packages on cache.nixos.org, on
macOS or Linux. Without `-Dlinux-sysroot`, a build on Linux links the libraries
of the build machine, and one made in a Nix shell starts only where that Nix
store is.

```sh
nix build github:engineX-org/enginex#linux-sysroot-x86_64 -o linux-sysroot-x86_64
ROOT=$PWD/linux-sysroot-x86_64
PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="$ROOT/lib/pkgconfig:$ROOT/share/pkgconfig" \
  zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-gnu -Dlinux-sysroot="$ROOT" \
  --prefix zig-out/linux-x86_64
```

`linux-sysroot-aarch64` with `-Dtarget=aarch64-linux-gnu` builds for 64-bit
ARM, and `-Dbackend=gl` builds the OpenGL variant. A game that depends on a
clone of engineX can name the clone in place of
`github:engineX-org/enginex`. Set `PKG_CONFIG_LIBDIR` as shown: Zig runs the
host's pkg-config, and without the restriction it finds the host's libraries.

The build targets the newest glibc that a library of the sysroot needs, so the
player's machine needs:

| What | Debian and Ubuntu package |
| --- | --- |
| glibc 2.38 or newer | `libc6` |
| The X11 client libraries | `libx11-6`, `libxi6`, `libxcursor1` |
| The PulseAudio client library, which PipeWire desktops also have | `libpulse0` |
| Vulkan build: the Vulkan loader and a driver for Vulkan 1.3 | `libvulkan1` and the Mesa or GPU vendor driver |
| OpenGL build: libGL and a driver for OpenGL 4.3 | `libgl1` and the Mesa or GPU vendor driver |

Debian 13, Ubuntu 24.04, Fedora 39 and RHEL 10 or newer have glibc 2.38, as do
rolling distributions such as Arch Linux. Debian 12 (2.36), Ubuntu 22.04
(2.35) and RHEL 9 (2.34) have an older one, and the game does not start there.
Desktop distributions install the other libraries. Every distribution with glibc
2.38 also ships a Vulkan 1.3 loader, which the Vulkan build needs because it
calls Vulkan 1.3 functions.

The floor follows the nixpkgs that the flake of engineX pins, so a newer
engineX can raise it, as
[Cross-compiling](../platforms/cross-compiling.md#the-glibc-floor) explains.

The folder is the same as on other platforms: the executable and `assets`.
Pack it with `tar`, which keeps the executable bit.

[Cross-compiling](../platforms/cross-compiling.md) covers the compile checks
of the engine repository, and the [platform matrix](../platforms/index.md)
lists what each platform supports.
