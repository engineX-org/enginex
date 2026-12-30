#!/bin/sh
set -eu

# Usage, in a generated game's folder after `zig build`: init-project-test.sh <executable>
# Fails unless the game reads src/project.zon when it starts, with no rebuild: a start scene, an
# action and a collision layer changed in the file change what the built executable does.

exe=$1
file=src/project.zon

[ -f "$file" ] || { echo "init-project: $file is missing" >&2; exit 1; }
grep -q "$file" README.md || { echo "init-project: README.md does not name $file" >&2; exit 1; }
grep -q 'start_scene = "scenes/main.scene"' "$file" || { echo "init-project: $file does not name scenes/main.scene as the start scene" >&2; exit 1; }
grep -q '\.quit = ' "$file" || { echo "init-project: $file does not bind the quit action" >&2; exit 1; }
grep -q '\.player = .*\.pickup' "$file" || { echo "init-project: $file does not let the player touch a pickup" >&2; exit 1; }

"$exe" --headless --frames=5 || { echo "init-project: the game does not run with the generated $file" >&2; exit 1; }

cp "$file" project.zon.keep
restore() {
    cp project.zon.keep "$file"
    rm -f project.zon.keep init-project.log
}
trap restore EXIT

sed 's|scenes/main.scene|scenes/other.scene|' project.zon.keep >"$file"
if "$exe" --headless --frames=5 >init-project.log 2>&1; then
    echo "init-project: the game ran with a start scene that does not exist, so it does not read $file when it starts" >&2
    exit 1
fi
grep -q "scenes/other.scene" init-project.log || { cat init-project.log >&2; echo "init-project: the error does not name scenes/other.scene" >&2; exit 1; }

cp src/scenes/main.scene src/scenes/other.scene
"$exe" --headless --frames=5 || { rm -f src/scenes/other.scene; echo "init-project: the game does not start on the scene $file names" >&2; exit 1; }
rm -f src/scenes/other.scene

sed 's|\.quit = |.leave = |' project.zon.keep >"$file"
if "$exe" --headless --frames=5 >init-project.log 2>&1; then
    echo "init-project: the game ran with an action it does not have" >&2
    exit 1
fi
grep -q "project.zon:[0-9]*:[0-9]*: error: the game has no action .leave" init-project.log || { cat init-project.log >&2; echo "init-project: the error does not name the file, the line and the action" >&2; exit 1; }

sed 's|\.pickup }|.pikup }|' project.zon.keep >"$file"
if "$exe" --headless --frames=5 >init-project.log 2>&1; then
    echo "init-project: the game ran with a collision layer it does not have" >&2
    exit 1
fi
grep -q "project.zon:[0-9]*:[0-9]*: error: the game has no collision layer .pikup (its layers are: world, player, enemy, pickup)" init-project.log || { cat init-project.log >&2; echo "init-project: the error does not name the file, the line and the layer" >&2; exit 1; }

if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "init-project: $exe reads $file when it starts"; fi
