---
paths:
  - "src/**"
  - "examples/**"
  - "tools/**"
  - "build.zig"
  - "enginex-build/**"
---

# Testing

A green `zig build test` must mean nothing catastrophic broke. Tests describe
what enginex does, not how it does it: drive the engine the way a game does and
assert on what a player or a game author would see.

## Public interfaces

- The engine API that a game imports as `enginex`, and the build helper in
  `enginex-build/game.zig`.
- The file formats: scenes, prefabs, the render graph `.zon`, materials and
  styles.
- The command line of each example (`--headless`, `--autopilot`, `--probe`,
  `--bench`, `--graph-check`, `--scene-fmt`) and of the `enginex` tool.

## Tiers

| Tier          | What runs                                                                                                                             | Needs          | When                                   |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------- | -------------- | -------------------------------------- |
| Headless game | Courier built and run with `--headless`: the autopilot plays Chapter I, mechanics probes, the editor probe, graph check, bench report | CPU            | `zig build test`                       |
| API           | `test` blocks that use a subsystem only through its public API, in `src/*/tests.zig` and `examples/courier/scene_test.zig`            | CPU            | `zig build test`                       |
| Rendered      | `zig build test-<example>` and `test-checks3d-<name>` render scenes in a window and compare the pixels with a reference                                         | Window and GPU | CI `test-rendered`, and by hand        |
| Determinism   | `zig build test-det` checks `enginex.math.det` against golden tables                                                                  | Each machine   | When `src/det/` changes                |
| Cross-compile | `zig build check-cross` (Linux with Vulkan and GL), and `nix run .#check-linux -- -Doptimize=ReleaseSafe` for the Linux shipping link (Vulkan; add `-Dbackend=gl` for GL)                                                               | Zig, Nix       | When platform or build code changes    |

## When you add or change a feature

1. Cover it in the headless game tier or the API tier. Assert on outcomes: the
   exit code, the state of the world, a saved file, the recorded draw commands.
   Do not assert on internal calls.
2. If it changes what reaches the screen, add a case to the example's rendered
   check, or add an example with one. Run it before you finish.
3. Treat the engine API and the file formats as contracts. A change to a `pub`
   declaration a game uses or to a file format needs a test that pins the new
   behaviour. After a file format change, `--graph-check` still passes and
   `--scene-fmt` leaves the committed scenes unchanged. Breaking changes are
   deliberate and called out in the PR.
4. If it touches deterministic math, update the golden tables on purpose and say
   why in the commit.
5. A bug fix comes with a regression test at the tier where the bug showed up.
   A gameplay bug becomes an autopilot step or a probe.

## Output

A passing run prints nothing. A failure prints on stderr the measured value, the
limit and where. Print through `enginex.log` (`err`, `warn`, `info`, `debug`, `result`),
not `std.debug.print`: measurements go to `debug`, what the engine does to
`info`, warnings to `warn`, failures and anything broken to `err`. A run that must fail prints `XFAIL` at `debug`.
`zig build -Dverbosity=info|debug <step>` shows more, and so does
`--verbosity=<level>` on a program. A script under `tools/` prints its success
line only when `ENGINEX_VERBOSITY` is `debug`. See "Log levels" in
`docs/src/platforms/headless-and-ci.md`.

## Small tests: discouraged, not banned

Zig puts `test` blocks next to the code. Write one that reaches below the
public API only when the API cannot reasonably cover the behaviour:

- Parsers and codecs (ZON, glTF, shader reflection), where the input space is
  too large to reach from outside. Prefer table tests over one test per
  function.
- Invariants that must hold on every path, such as a stale entity handle never
  reaching a live entity.

Say in the test's name or the commit why the API could not cover it. Do not
write tests for constructors, getters, plumbing, or one test per function.

## Keeping green trustworthy

- A flaky test is a bug: fix it or delete it. No automatic retries.
- Never weaken or remove an assertion, or widen a rendered check's tolerance,
  to make a build pass without saying so in the PR.

CI runs `just test` and `zig build check-cross` on every pull request. The
`Rendered (Linux)` job runs `zig build test-rendered` on a GPU machine with
Vulkan and OpenGL. The rest are review guidelines: no lint requires tests with
a change, and the other rendered checks run only by hand.
