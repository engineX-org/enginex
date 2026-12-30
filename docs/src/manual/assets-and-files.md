# Assets and files

A game has two kinds of files. Project files are the scenes, prefabs, data
files and the render graph. `addGame` compiles them into the game, and a build
that is not a shipping build reads them from the project folder first, as
[scenes](scenes.md) and the [render graph](render-graph.md) describe. Assets
are the files a game loads at run time: images, fonts, models and sounds. They
live below the asset root, and the build installs a copy next to the
executable. [Add a game to a
build](../build/add-game.md#the-asset-and-project-folders)
says how a run finds the asset root and how `--assets=<dir>` overrides it.

## The asset store

`enginex.Assets` is the asset store of a run. The game gets it as
`ctx.assets`, and a system reaches it with `e.Assets.of(world)`, which is null
for a world that no run owns. It loads each asset once, caches it by its path
relative to the asset root, and frees everything before the graphics device
goes.

```zig
{{#include ../../snippets/assets_and_files.zig:texture}}
```

`texture(path)` loads a PNG or JPEG image. The engine compiles stb_image with
only those two decoders. A file that is missing or does not decode
logs an error and gives one white texel, so the game keeps running. A run
with no graphics device, such as `--headless` or a test, reads only the size
of the image. `registerTexture(name, texture)` names a texture made in code,
so that `texture(name)` and the `art` field of a component find it. A name
that is taken is replaced.

The store also holds the other kinds of assets:

- `ctx.assets.fonts` loads fonts, as [text](text.md) shows.
- `ctx.assets.models` and `ctx.assets.clips` hold the glTF models and clip
  libraries of a 3D game. [Models](3d/models.md) and
  [clip libraries](animation/clip-libraries.md) describe them.
- Sounds load through `ctx.audio`, from the same asset root, as
  [audio](audio.md) shows.

## Reading a file

`ctx.assets.files` is the asset root. `read(path)` returns the bytes of a
file, allocated with `e.fileio.alloc`, or null when it cannot be read. The
caller owns the bytes and frees them with `e.fileio.alloc.free(bytes)`, for
example with a `defer` after the read.
`size(path)` gives its size in bytes and `has(path)` says whether the file
exists, both without reading it. `modified(path)` gives the modification time
in nanoseconds, or 0 when the platform does not say. Paths use `/` on every
platform.

A platform with its own file system, such as a console, a package or a network
mount, sets `files.io` to an `e.fileio.AssetIo`. `read`, `size`, `open` and `has`
then go through its functions, and so does every model, texture and sound the
engine loads. A sound long enough to stream is opened once with `open` and read
in chunks with `readAt`, so the pack never hands over the whole file. `modified`
returns 0, because an `AssetIo` has no modification times:

```zig
{{#include ../../snippets/assets_and_files.zig:io}}
```

The functions run on worker threads while assets stream, and `readAt` and `close`
on the audio thread, so they must be thread safe and `readAt` must not block
for long. `read` returns bytes allocated with `e.fileio.alloc`. `open` returns a
handle, or null for a file it does not have. `readAt` copies up to `out.len`
bytes of that file from `offset` and returns how many. `close` releases the
handle, and is left out for bytes in memory, which `e.fileio.copyAt` reads.

## User data

`e.fileio.userPath` gives the path of a file in the per-user folder named by
its `.app` argument, and makes the folder. The runner sets `ctx.run.app_name`
to `Options.name`, so a game passes that. Settings and save games go there:

```zig
{{#include ../../snippets/assets_and_files.zig:user}}
```

| Platform | Folder |
| --- | --- |
| macOS | `~/Library/Application Support/<name>` |
| Windows | `%APPDATA%\<name>` |
| Linux | `$XDG_CONFIG_HOME/<name>`, or `~/.config/<name>` |

`e.fileio.readFile` and `e.fileio.writeFile` read and write a whole file at a
path. `readFile` returns bytes that the caller frees with `e.fileio.alloc`, as
for `read`. `e.fileio.listFiles` lists the files with an extension below a
folder, as paths allocated with the allocator the caller passes.
