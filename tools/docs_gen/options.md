# Build options

A game's `build.zig` takes these options as `-D` arguments to `zig build`,
as in `zig build run -Dbackend=gl -Doptimize=ReleaseFast`. The game gets them
from `enginex.create(b)` and from the `b.standardTargetOptions` and
`b.standardOptimizeOption` calls in the template's `build.zig`.

An option with no default is unset until you pass it. With `-Dtarget` unset
the build is for the machine you are on, and with `-Doptimize` unset it is a
`debug` build. `-Doptimize` also takes `Debug`, `ReleaseSafe`, `ReleaseFast`
and `ReleaseSmall`. Cross-compile with a triple, such as
`-Dtarget=x86_64-windows-gnu`.

A `-Dbackend` that the target does not have stops the build with an error
that names the target's backend.

The second table lists the options that only the build of the engine
repository takes, for its own tests and checks.
