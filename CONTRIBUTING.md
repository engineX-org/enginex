# Contributing to enginex

## Setup

Enter the dev shell with `nix develop`, then run `just hooks`. It installs a
`pre-commit` hook that runs the linters on staged files. Run `just lint` before
you push.

## The guide

The user guide is an mdBook book in `docs/`. Its pages are in `docs/src/` and
`docs/src/SUMMARY.md` is the table of contents. A chapter written as
`- [Title]()` is a draft. Run `just docs` to build it and open it in a browser.
The recipe runs three steps:

- `zig build docs` writes the API reference of the `enginex` module to
  `zig-out/docs/api`.
- `zig build docs-test` compiles and runs every file in `docs/snippets/` as
  `test` blocks against the engine.
- `mdbook build docs` writes the guide to `zig-out/docs/guide`.

Zig code on a page comes from a snippet file, `docs/snippets/<page>.zig`. Put
it between `// ANCHOR: name` and `// ANCHOR_END: name` at the top level of the
file, since mdBook keeps the indentation of included lines, and cover it with a
`test` block in the same file. Include it with a path relative to the page:
`docs/src/manual/input.md` has `{{#include ../../snippets/input.zig:bind}}`.
The `Docs` workflow runs the three steps and the checks below on every pull
request and publishes the site from `main`.

The maintainer makes a docs version by pushing a tag. Each push to `main` and
each pushed tag rebuilds the whole site. `main` stays at `/enginex/guide/` and
`/enginex/api/`. `tools/docs-versions.sh` builds every tag that has
`docs/book.toml` into `/enginex/<tag>/guide/` and `/enginex/<tag>/api/`, each
from the tag's own tree with its own `nix develop` toolchain. It skips tags
without `docs/book.toml`. It sets the guide's `site-url` through the
`MDBOOK_OUTPUT__HTML__SITE_URL` variable, so the tagged tree stays as it is.
It writes `/enginex/versions.json`, which lists `main` and the built tags,
newest first. `docs/theme/versions.js` reads that file and adds a version
picker to the menu bar of the guide. The picker hides itself while no tag has
docs. Switching versions keeps the page when the other version has it and
opens that version's guide home otherwise. A tag made before the picker
existed has no picker on its pages.

Four pages are generated from the code: `build/options.md` (the `-D` options),
`project/engine-tests.md` (the build steps), `reference/components.md` (the
built-in scene components) and `reference/command-line.md` (the flags every
game takes and the `enginex` tool's usage). Do not edit them by hand.
`tools/docs_gen/main.zig` writes them, and the intro of each page is a file
next to it. A description comes from the code: an option's or a step's help
string, a field's `///` doc comment. Fix it there, then run
`zig build docs-gen` and commit the pages. `zig build docs-check` fails, naming
the page, when a committed page differs from what the code gives. The `Docs`
workflow runs it on every pull request.

`zig build docs-gen` also writes `docs/src/zig-version.txt`, the
`minimum_zig_version` of `build.zig.zon`. A page that names the Zig version
includes that file, as in `Zig {{#include zig-version.txt}}`, and never writes
the number by hand.

`zig build docs-coverage` fails when the guide misses part of the public
interface, and names each missing item and where it goes. It reads the pages
in `docs/src/` and checks four things:

- Each public declaration of `src/enginex.zig` is named on a page as
  `enginex.<name>` or `e.<name>`. A new module gets its page, or a section on
  the page of its topic, with compiled snippets.
- Each example in `enginex-build/examples.zig` has its folder, such as
  `` `examples/boids/` ``, on a page. The table in `start/examples.md` lists
  them.
- Each field of `GameOptions` is named in backticks on the page that names
  `GameOptions`, `build/add-game.md`.
- `SUMMARY.md` has no draft chapter outside the Tutorials part.

The link check runs lychee over the built site, offline. It fails on a
relative link to a page that does not exist, a link to a heading that does not
exist, and a link into the API reference that does not resolve. It does not
fetch external links, so an outage of another site cannot fail a docs build.
Run it after `zig build docs` and `mdbook build docs`:

```sh
lychee --offline --include-fragments --no-progress --root-dir "$PWD/zig-out/docs" \
  --remap "file://$PWD/zig-out/docs/enginex/ file://$PWD/zig-out/docs/" zig-out/docs
```

`--root-dir` and `--remap` resolve the `/enginex/guide/` links of the guide's
404 page, which the site serves below `/enginex/`. The `Docs` workflow runs
both checks on every pull request.

## One pull request per change

Pull requests land on `main` by squash merge. Each pull request becomes one
commit, so a pull request holds one feature or one fix. Anyone can then
cherry-pick that commit to another branch and get the whole change.

The pull request carries everything the change needs:

- **Code.**
- **Tests.** Follow [the testing rules](.claude/rules/testing.md). A change
  that reaches the screen also runs the example's rendered check.
- **Docs.** Update the docs that the change makes wrong: `README.md`, the
  README of each example, and `CLAUDE.md` or `.claude/` when the change affects
  how agents work. No check enforces this. Review does.
- **Examples.** A change that adds or replaces an engine feature updates the
  reference example of that feature (the table below) and every example and
  init template that does the same job by hand. A change that adds a new way to
  do something removes the old way in the same pull request: the engine has no
  users yet, so nothing is kept for compatibility. Name the examples under
  `## Docs`, as "Examples updated: ..." or "Examples updated: none (why)".
- **Breaking changes.** A change to a public interface (the engine API a game
  imports, the build helper, a file format, or the command line of `enginex`)
  lists in the pull request description what changed and the steps that
  migrate a game. Releases are tags named `v<version>`, where `<version>` is
  `.version` in `build.zig.zon`; the maintainer tags them and writes the
  release notes from those pull requests.

Keep unrelated changes out. A fix found while building a feature gets its own
pull request.

If a change needs a large refactor first, open the refactor as its own pull
request and land it first. Then rebase the feature branch onto `main` and open
the feature pull request. After the refactor is squashed, its original commits
are still on your feature branch, so drop them while you rebase:

```sh
git fetch origin
git rebase --onto origin/main refactor-branch feature-branch
```

## Reference examples

Each feature has one example that shows the current way to use it.

| Feature                                                              | Reference example                     |
| -------------------------------------------------------------------- | ------------------------------------- |
| Game runner, flags, `game_files`, `project.zon`, editor host         | The 2D and 3D `enginex init` templates |
| `Sprite2D`, `SpriteAnimator2D`                                         | sprite2d                              |
| `Sprite2D` texel pivot, scene order of equal `z`                     | sprite2d                              |
| `Parallax2D`, `SpriteAnimator2D` on a packed atlas, tweens, timers, unscaled time | courier                  |
| 2D lights                                                            | lights2d                              |
| `TileMap2D`, tile sets                                               | tiles2d                               |
| `UiNode`, `Panel`, `Image`, `Label`                                  | hud                                   |
| `GpuParticles2D`                                                     | particles2d                           |
| 2D meshes, SMAA in 2D                                                | mesh2d                                |
| 2D culling                                                           | culling2d                             |
| 2D skeletal animation                                                | skel2d                                |
| Box2D physics, the character mover, scene changes                    | courier                               |
| Steering and the neighbour grid                                      | steering2d, boids                     |
| 2D navigation                                                        | nav2d                                 |
| 3D render stages, quality settings, debug draw, particles, trails, a game's mesh shader | checks3d                 |
| 3D navigation, a Jolt character, a game made of scenes and prefabs   | hero3d                                |
| Skeletal animation, animation graph, IK, retargeting, clip libraries, morph targets | anim3d                 |
| Jolt                                                                 | physics3d                             |
| `Terrain3D`, height field colliders                                  | checks3d                              |
| Several outputs                                                      | split_demo                            |

In a 2D example and in Courier, `main.zig` is the game. Its checks, probes and
benches are in `check_main.zig`, a second program built as `<example>-check`.
`zig build <example>-check -- <flags>` runs it, and the `test-*` steps do. Add a
check there, not to `main.zig`.

The `example_*` lint rules in `lint/rules/` fail on a way the engine has
retired, in `examples/` and in the init templates. When a pull request retires a
way, it adds a rule (see "Zig lint rules" below). An exception is a
`// zlinter-disable <rule> - <reason>` comment in the file, with its reason.

## Zig lint rules

`zig build lint` runs [zlinter](https://github.com/KurtWagner/zlinter) on every
Zig file of the repository except `third_party/`: the built-in rules and the
custom rules in `lint/rules/`. [STYLE.md](STYLE.md) lists every rule and how to
allow an exception. Pass zlinter flags after `--`, for example
`zig build lint -- --rule example_fx --format json`. It lives in the child
build `lint/`, so `zig build lint` and `zig build test-lint-rules` are the only
steps that fetch zlinter. A game that depends on the engine never sees it, and
`enginex init` adds no lint step to a game. The `pre-commit` hook and
`just lint` run `zig build lint -- --max-warnings 0` whenever a Zig or ZON file
is staged, on the whole repository.

A rule is one file, `lint/rules/<rule_id>.zig`. Copy a small one such as
`example_pixel_pivot.zig`:

1. Build it with `rule_kit.Rule`, giving the rule id, the message and a
   function that matches one AST node or one token. The message names what to
   use instead.
2. Add table cases to its `test` block: snippets that must report and snippets
   that must not, including the word inside a comment and a string.
3. Import the file in `lint/rules/tests.zig`, add its id to `example_rules` (or
   add a `builder.addRule` line) in `lint/build.zig`, and run
   `zig build test-lint-rules`.
4. A rule that applies to one directory starts `.off` in `lint/build.zig` and is
   turned on by a `zlinter.zon` in that directory. The `example_*` rules do so
   in `examples/zlinter.zon` and `tools/enginex/templates/zlinter.zon`.

To allow a violation, put `// zlinter-disable-next-line <rule> - <reason>` above
it, or `// zlinter-disable <rule> - <reason>` at the top of a file for the whole
file. Review checks the reason. The pull request workflow lists the disables a
pull request adds in a comment, and `zig build lint` fails on a disable that
suppresses nothing.

A step that renders must be a dependency of `test-rendered`, or the build fails
to configure. Add the step there, or to `rendered_exceptions` in
`enginex-build/test.zig` with the reason.

## Pull request title

The title becomes the subject of the commit on `main`. It uses the kernel
style:

```text
area: summary
area: subarea: summary
```

- The area is a directory or file name, without its extension, on the path of
  a file the pull request changes. For a change to `src/render3d/occlusion.zig`,
  `occlusion`, `render3d` and `src` all work. Pick the most specific one that
  still
  names the whole change.
- Three areas do not match a path. `ci` is for `.github/`, `nix` is for
  `flake.nix` and `flake.lock`, and `treewide` is for a change across more than
  one top-level directory.
- Areas are lowercase. A directory with a leading dot drops the dot, so
  `.claude/` is `claude`.
- The summary is imperative and lowercase, with no period at the end: "cull
  against each output", not "Culled against each output.".
- The title has at most 64 characters, so it still fits in 72 when GitHub
  appends ` (#123)`.

Examples:

```text
render3d: add occlusion culling
particles2d: take part in canvas culling
hero3d: trails: fail on shots of different sizes
```

## Pull request description

The description becomes the body of the commit on `main`. Someone reading
`git log` or `git blame` in two years has only this text to learn why the
change exists. The diff shows what changed, so spend the words on why.

Use these sections. The template has them already.

```markdown
## Why

The problem, how it showed up, and why this solution over the others
you considered.

## Docs

The docs this pull request updates, or `None: <reason>`. Then one line for
the examples: `Examples updated: <names>` or `Examples updated: none (<why>)`.

## Verification

The test tiers that ran and what they showed. For a rendered check, name
the operating system and the backend (Metal, GL, Vulkan, D3D11).
```

- Give measured numbers for a change made for speed: the bench command, the
  machine, and the times before and after.
- Delete HTML comments. They would end up in the commit message.
- End with trailers, one per line:
  - `Fixes: <sha> ("<subject>")` names the commit that introduced the bug. Use
    at least 12 characters of the sha. Whoever cherry-picks the fix can tell
    from it which branches have the bug.
  - `Closes: #<issue>` links an issue, and GitHub closes it when the pull
    request merges.

A trivial change may keep the sections short, but it still needs them.
Examples of trivial changes: a typo, formatting, or a dependency bump with no
code change. In that case "Why" can be one line.

## Commits inside a pull request

The squash merge discards your branch's commit messages, so write them for the
reviewer.

Sign off every commit with `git commit -s`. The `Signed-off-by: Name <email>`
line certifies the
[Developer Certificate of Origin](https://developercertificate.org/), which
says you have the right to submit the code under the Apache 2.0 license. The
pull request description does not need it.

Do not credit AI tools in commits or pull requests. An agent commits as the
person who runs it, and that person answers for the change.

## What checks these rules

| Rule                                                              | Checked by                                                           |
| ----------------------------------------------------------------- | -------------------------------------------------------------------- |
| Title format, area and length                                     | `check-pr-message.sh` in the PR workflow, or `just check-pr` locally |
| Why, Docs and Verification sections, trailer format, no AI credit | `check-pr-message.sh`                                                |
| Zig code is formatted                                             | `zig fmt` hook in `just lint`                                        |
| Engine and headless game tests pass                               | `just test` in CI                                                    |
| Code compiles for Windows and Linux                               | `zig build check-cross` in CI                                        |
| A comment says only what code cannot                              | `/no-comments` review, required on `git commit` in Claude Code       |
| Changes come with tests                                           | Review; test steps go in `enginex-build/test.zig`                            |
| Rendered checks pass                                              | `Rendered (Linux)` in CI, on a GPU machine                           |
| Docs updated with the change                                      | Review                                                               |
| The guide's Zig snippets compile and pass                         | `zig build docs-test` in the `Docs` workflow                         |
| A public interface change lists its migration steps in the pull request | Review                                                         |
| Examples and templates use the engine's current way               | `example_*` rules in `zig build lint`                                |
| The Zig source passes the lint rules                              | `zig build lint` in `just lint` and the pre-commit hook              |
| Every lint rule has passing and failing snippets                  | `zig build test-lint-rules` in CI                                    |
| An init template's `main.zig` stays within 130 lines              | `zig build test-init`                                                |
| Every commit has `Signed-off-by` and no AI co-author              | `check-commit-trailers` hook at `commit-msg`, after `just hooks`     |

## Rendered checks in CI

The `Rendered (Linux)` job runs the rendered checks on a machine with an AMD
GPU (gfx1201). It creates a container there for every run and runs three
things in it: `zig build test`, then `zig build -Dbackend=vulkan test-rendered`
(offscreen), then `zig build -Dbackend=gl test-rendered` (OpenGL, in windows on
a headless display, without SDFGI). Run the same list on your machine with
`zig build test-rendered`. The step is in `enginex-build/test.zig`, and the
build runs windowed checks one at a time so their windows do not overlap. Only
one job runs on the GPU machine at a time; the others wait.

A failed run uploads the logs and the shots as an artifact.

Who may run code on the GPU machine:

- Pushes to `main` and pull requests from branches of this repository run
  without a label.
- A pull request from a fork runs only after a maintainer adds the `run-gpu`
  label. The label is an approval to run that commit's code on the GPU
  machine, so read the diff first, including `build.zig`, `build.zig.zon`,
  `flake.nix` and every file under `enginex-build/` and `tools/`.
- Every push to the pull request removes the label. The next commit needs a
  new approval.
- The code of a pull request never runs on the GitHub runner that holds the
  secrets. That runner only downloads the commit and sends it as an archive
  into the container. The container has no secrets and is unprivileged. The
  workflow file and `tools/ci/` come from `main`, so a pull request cannot
  change how it is tested until it merges.

The machine side is described in `tools/ci/gfx1201.md`.

## Agents

Claude Code agents follow the same rules. The `open-pr` skill walks an agent
through them, and the checks above apply to agents and people alike.
