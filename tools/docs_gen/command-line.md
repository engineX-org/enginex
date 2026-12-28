# Command line

Every game that runs through `runGame` takes the flags in the first table.
Write them as `--name=value`, or as `--name` for a flag that is on or off.
`-` and `_` are the same in a name. Through `zig build`, put them after `--`:
`zig build run -- --headless --frames=600`.

A flag the game does not know prints the list of flags and exits with code 2.
A game adds its own flags with a `Flags` struct, as
[The app loop](../manual/app-loop.md#flags) shows.

The `enginex` tool writes a new game. In the engine repository,
`zig build install` puts it in `zig-out/bin`, and
`zig build init -- <flags>` runs it.
