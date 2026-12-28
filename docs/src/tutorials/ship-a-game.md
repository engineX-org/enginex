# Ship a game

This tutorial ships the game of [A 2D platformer](2d-platformer.md): it makes
a shipping build, runs it from a folder of its own, packs that folder for
players, and builds the same game for Windows and Linux. Every command runs in
the folder of the game. [Shipping builds](../build/shipping.md) is the reference
for each step.

## Step 1: a shipping build

An optimized build without the editor is a shipping build:

```sh
zig build -Doptimize=ReleaseSafe
```

`ReleaseSafe` keeps Zig's safety checks, so a bug stops the game with a
message. `ReleaseFast` and `ReleaseSmall` drop them for speed or size. The
build installs the game into `zig-out/bin`. On an Apple silicon Mac it wrote:

```text
zig-out/bin/platformer                 3.8 MB
zig-out/bin/assets/art/crate.png       330 bytes
zig-out/bin/assets/art/crate_n.png     251 bytes
zig-out/bin/assets/art/crystal.png     10.8 KB
zig-out/bin/assets/art/lantern.png     11.3 KB
zig-out/bin/assets/art/rock_mine.png   247 KB
zig-out/bin/assets/art/LICENSES.md     234 bytes
zig-out/bin/assets/fonts/Cinzel.ttf    125 KB
zig-out/bin/assets/fonts/OFL.txt       4.4 KB
```

The executable holds the scenes and the render graph that `addGame` compiled
into it, and it no longer knows where the source folder is. An edit to
`src/scenes/main.scene` shows in a shipping build only after you build it
again. The tests still run as before:

```sh
zig build test -Doptimize=ReleaseSafe
zig-out/bin/platformer --headless --frames=600
```

Both exit with code 0.

## Step 2: run it from its own folder

Copy the installed folder to a folder named for the platform, and run the game
from there:

```sh
cp -R zig-out/bin platformer-macos
platformer-macos/platformer
```

The game finds `assets` next to the executable, whatever the working folder
is.

![The shipped game running from its folder: the crate on the rock floor beside
the lantern](ship-a-game/shipped-macos.jpg)

The folder is all a player needs. Move `assets` away and the game stops
with a message and exit code 2:

```text
platformer: cannot find the assets folder (pass --assets=<dir>)
```

`--assets=<dir>` points the game at an asset folder somewhere else. The
[folder](../build/shipping.md#the-folder) section lists where a shipping build
looks.

The platformer writes no file of its own. A game that saves settings or save
games keeps them in a folder per user, named after `Options.name`, as
[Assets and files](../manual/assets-and-files.md#user-data) shows.

## Step 3: pack it

Pack the folder into one file to hand out:

```sh
tar -czf platformer-macos.tar.gz platformer-macos
```

The archive is 1.8 MB. The linker signs the macOS executable ad hoc:
`codesign -dv platformer-macos/platformer` reports `Signature=adhoc`.

## Step 4: build for Windows

Zig cross-compiles for Windows from any host. `--prefix` installs into a
folder of its own, so the macOS build stays in `zig-out/bin`:

```sh
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-windows-gnu --prefix zig-out/windows
cp -R zig-out/windows/bin platformer-windows
zip -r platformer-windows.zip platformer-windows
```

The build wrote `zig-out/windows/bin/platformer.exe`, 5.2 MB, and the same
`assets` folder. `file` reports:

```text
platformer.exe: PE32+ executable (console) x86-64, for MS Windows
```

The Windows build draws with Direct3D 11, the default of the platform. This
build is checked to link only: no Windows machine ran it for this page.
`platformer-windows.zip` is 2.2 MB.

## Step 5: build for Linux

A Linux build links the X11, PulseAudio and Vulkan libraries of a Linux
sysroot, which the flake of engineX builds from the packages on
cache.nixos.org. It needs [Nix](https://nixos.org/download/) on the build
machine, macOS or Linux:

```sh
nix build github:engineX-org/enginex#linux-sysroot-x86_64 -o linux-sysroot-x86_64
ROOT=$PWD/linux-sysroot-x86_64
PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="$ROOT/lib/pkgconfig:$ROOT/share/pkgconfig" \
  zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-gnu -Dlinux-sysroot="$ROOT" \
  --prefix zig-out/linux
cp -R zig-out/linux/bin platformer-linux
tar -czf platformer-linux.tar.gz platformer-linux
```

The build wrote `zig-out/linux/bin/platformer`, 5.0 MB, and the same `assets`
folder. `platformer-linux.tar.gz` is 2.2 MB. `file` reports:

```text
platformer: ELF 64-bit LSB executable, x86-64, version 1 (SYSV), dynamically linked, interpreter /lib64/ld-linux-x86-64.so.2, for GNU/Linux 2.0.0, stripped
```

The game draws with Vulkan. `-Dbackend=gl` builds it for OpenGL 4.3 instead,
for a GPU without Vulkan 1.3. For 64-bit ARM, build
`linux-sysroot-aarch64` and pass `-Dtarget=aarch64-linux-gnu`.

The player needs glibc 2.38 or newer, which Debian 13, Ubuntu 24.04, Fedora 39
and later have, and the X11, PulseAudio and Vulkan or GL libraries that
desktop distributions install. The Vulkan build needs a driver for Vulkan 1.3.
[Shipping builds](../build/shipping.md#linux) lists the libraries. The folder built on a Mac,
copied unchanged to a Debian-based laptop with an AMD GPU and no Nix in the
environment, ran with Vulkan and with OpenGL:

![The Linux build running from its folder: the same crate, rock floor and
lantern](ship-a-game/shipped-linux.jpg)

## What to check before you ship

- The game runs from a copy of its folder on a machine that has never built
  it.
- `-Dprofiler=false` leaves out the profiler and its F3 overlay, if players
  should not have them.
- Every asset you added has its licence in `assets`. The template lists the
  crate in `assets/art/LICENSES.md`, and the font has `assets/fonts/OFL.txt`.
