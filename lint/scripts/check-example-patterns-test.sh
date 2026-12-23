#!/usr/bin/env bash
# Self-test for check-example-patterns.sh: runs it against throwaway trees and
# checks whether each passes or fails.
set -euo pipefail

script=$(cd "$(dirname "$0")" && pwd)/check-example-patterns.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# new_tree <name>: one example and one template that run on the game runner.
new_tree() {
    tree=$work/$1
    mkdir -p "$tree/examples/demo" "$tree/tools/enginex/templates/2d/src" "$tree/lint"
    printf 'pub fn main(init: anytype) !void {\n    e.app.runGame(Game, init, .{});\n}\n' >"$tree/examples/demo/main.zig"
    cp "$tree/examples/demo/main.zig" "$tree/tools/enginex/templates/2d/src/main.zig"
}

# expect <pass|fail> <description>
expect() {
    local want=$1 desc=$2 got
    if "$script" "$tree" >/dev/null 2>&1; then got=pass; else got=fail; fi
    if [[ $got == "$want" ]]; then
        echo "ok    $desc"
    else
        echo "FAIL  $desc (expected $want, got $got)"
        failures=$((failures + 1))
    fi
}

new_tree clean
expect pass "an example and a template on the runner"

new_tree app-run
printf '    e.app.run(game, cfg);\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that calls app.run("

new_tree template-app-run
printf '    app.run(game, cfg);\n' >>"$tree/tools/enginex/templates/2d/src/main.zig"
expect fail "a template that calls app.run("

new_tree has-flag
printf 'fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {\n    return false;\n}\n' >>"$tree/examples/demo/main.zig"
expect fail "an example with a local hasFlag"

new_tree arg-value
printf 'fn argValue(args: []const [:0]const u8, name: []const u8) ?[]const u8 {\n    return null;\n}\n' >>"$tree/examples/demo/main.zig"
expect fail "an example with a local argValue"

new_tree embed
printf 'const text = @embedFile("scenes/main.scene");\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that embeds a scene file"

new_tree fx
printf 'const tweens: e.fx.Tweens = .{};\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that uses e.fx"

new_tree font-flag
printf 'var font_ready = false;\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that guards its text with a font_ready flag"

new_tree font-finish
printf '    text.finish();\n' >>"$tree/tools/enginex/templates/2d/src/main.zig"
expect fail "a template that calls text.finish()"

new_tree font-init
printf '    g.font = .{ .font = text.loadFont("fonts/Cinzel.ttf") };\n' >>"$tree/tools/enginex/templates/2d/src/main.zig"
expect pass "a template that loads its font"

new_tree manual-draw
printf '    e.sprite2d.draw(w, alpha);\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that draws the sprites itself"

new_tree plain-tween
printf '    g.tweens.to(&g.fade, 1.0, 0.5, 0);\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that tweens a plain field"

new_tree delayed-call
printf '    g.tweens.call(1.0, cb);\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that makes a delayed call by hand"

new_tree real-time
printf 'fn tick(g: *Game, dt: f32, real_dt: f32) void {}\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that keeps its own unscaled clock"

new_tree parallax
printf 'const ParallaxLayer = struct { scroll: f32 };\n' >>"$tree/examples/demo/main.zig"
expect fail "an example with its own parallax layer"

new_tree parallax-component
printf 'const layer = .{ .Parallax2D = .{} };\n' >>"$tree/examples/demo/main.zig"
expect pass "an example that uses the Parallax2D component"

new_tree pivot
printf '    pivot_px: Vec2 = .{},\n' >>"$tree/examples/demo/main.zig"
expect fail "an example with a pixel pivot of its own"

new_tree scene-order
printf '    var order: Ordered(Item) = .{};\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that orders draws by scene id itself"

new_tree template-threads
printf '    var world = try ecs.World.init(gpa, .{ .threads = 0 });\n' >>"$tree/tools/enginex/templates/2d/src/main.zig"
expect fail "a template that sets .threads = 0"

new_tree example-threads
printf '    var world = try ecs.World.init(gpa, .{ .threads = 0 });\n' >>"$tree/examples/demo/main.zig"
expect pass "an example that owns a world may set .threads = 0"

new_tree audio-slot-call
printf '    audio.streamStart(2, song, .ambience);\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that starts a stream in a slot"

new_tree audio-slot-number
printf '    e.audio.setVolumeDb(1, -6);\n' >>"$tree/examples/demo/main.zig"
expect fail "an example that sets the volume of a voice by number"

new_tree audio-handle
printf '    e.audio.setVolumeDb(g.music, -6);\n    _ = e.audio.stream(song, .{});\n' >>"$tree/examples/demo/main.zig"
expect pass "an example that keeps the handle of a voice"

new_tree allowed
printf 'const tweens: e.fx.Tweens = .{};\n' >>"$tree/examples/demo/main.zig"
printf 'fx examples/demo/main.zig the port is tracked elsewhere\n' >"$tree/lint/example-patterns.allow"
expect pass "a hit with an allowlist entry that gives a reason"

new_tree allowed-glob
printf 'const tweens: e.fx.Tweens = .{};\n' >>"$tree/examples/demo/main.zig"
printf 'fx examples/demo/*.zig the port is tracked elsewhere\n' >"$tree/lint/example-patterns.allow"
expect pass "a hit with an allowlist entry whose path is a glob"

new_tree no-reason
printf 'const tweens: e.fx.Tweens = .{};\n' >>"$tree/examples/demo/main.zig"
printf 'fx examples/demo/main.zig\n' >"$tree/lint/example-patterns.allow"
expect fail "an allowlist entry without a reason"

new_tree other-rule
printf '    e.app.run(game, cfg);\n' >>"$tree/examples/demo/main.zig"
printf 'fx examples/demo/main.zig the port is tracked elsewhere\n' >"$tree/lint/example-patterns.allow"
expect fail "an allowlist entry for another rule does not cover the hit"

new_tree stale
printf 'fx examples/demo/main.zig the port is tracked elsewhere\n' >"$tree/lint/example-patterns.allow"
expect fail "an allowlist entry that matches nothing"

if [[ $failures -gt 0 ]]; then
    echo "$failures failed"
    exit 1
fi
echo "all passed"
