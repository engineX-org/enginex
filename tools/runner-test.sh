#!/bin/sh
set -eu

# Usage, in a generated game's folder after `zig build`: runner-test.sh <executable>

exe=$1
scene=src/scenes/main.scene

status=0
"$exe" --headless --no-such-flag >runner.log 2>&1 || status=$?
[ "$status" -eq 2 ] || { cat runner.log >&2; echo "runner: an unknown flag exited with $status, not 2" >&2; exit 1; }
grep -q "unknown flag --no-such-flag" runner.log || { cat runner.log >&2; echo "runner: the unknown flag is not named" >&2; exit 1; }
grep -q -- "--headless" runner.log || { cat runner.log >&2; echo "runner: the known flags are not listed" >&2; exit 1; }

cp "$scene" scene.keep
printf '.{ .version = 1, .entities = .{ .{ .id = 1 ' >"$scene"
status=0
"$exe" --headless --frames=3 >runner.log 2>&1 || status=$?
cp scene.keep "$scene"
rm scene.keep
[ "$status" -eq 1 ] || { cat runner.log >&2; echo "runner: a broken scene exited with $status, not 1" >&2; exit 1; }
grep -q "main.scene:[0-9]*:[0-9]*" runner.log || { cat runner.log >&2; echo "runner: the error does not name the scene file and line" >&2; exit 1; }
rm runner.log
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "runner: ok"; fi
