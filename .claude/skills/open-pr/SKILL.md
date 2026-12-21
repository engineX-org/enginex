---
name: open-pr
description: Open a pull request that follows CONTRIBUTING.md, with one change per pull request, a kernel-style title and a Why, Docs and Verification description. Use before running gh pr create, or when asked to open, prepare or submit a pull request.
model: haiku
---

# Open a pull request

Pull requests land by squash merge, so the title and description become the
commit message on `main`. Read `CONTRIBUTING.md` first. This skill lists the
steps, and `CONTRIBUTING.md` has the rules.

1. **Scope.** List what the branch changes with
   `git diff --stat origin/main...HEAD`. It must be one feature or one fix. If
   it also holds an unrelated fix, or a large refactor the change depends on,
   split it. Put each part on its own branch, open the refactor first, and tell
   the user the order.
2. **Tests and docs.** The branch carries the tests for its behavior change and
   updates the docs it makes wrong. Check `README.md`, the example READMEs,
   `CLAUDE.md` and `.claude/` for text the change contradicts.
3. **Checks.** Run `just lint` and `just test`. If the change reaches the
   screen, run the rendered check of each example it affects, such as
   `zig build test-particles2d`. If it touches platform or build code, run
   `zig build check-cross`. Note each tier that ran, with the operating system
   and backend for rendered checks, for the Verification section.
4. **Title and description.** Load the `unslop` skill. Write the title as
   `area: summary`, using the most specific directory or file the change
   touches. Every commit on the branch carries `Signed-off-by` from
   `git commit -s`; the description does not. Write the description to a file
   in your scratchpad with `## Why`,
   `## Docs` and `## Verification`. "Why" explains the problem and the reason
   for this solution, not a list of edits. Never add `Co-authored-by` or
   "Generated with" lines for an AI tool, in commits or in the description. Run
   `just check-pr "<title>" <file>` and fix what it reports.
5. **Open.** Push with `git push -u origin HEAD`, then run
   `gh pr create --base main --title "<title>" --body-file <file>`. Report the
   pull request URL.
