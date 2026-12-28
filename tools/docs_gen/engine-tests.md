# Engine tests

These are the steps of the engine repository's `build.zig`, the list that
`zig build -l` prints. Run one from the repository root with
`zig build <step>`. A step that takes flags passes on the ones after `--`, as
in `zig build courier-check -- <flags>`.

A passing test or check prints nothing. Add `-Dverbosity=debug` to see the
values it measures. A step marked "window and GPU" opens a window and needs a
GPU. CI runs those through `test-rendered` on a machine with one.
[Contributing](contributing.md) says which steps to run before a pull
request.
