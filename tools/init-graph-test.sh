#!/bin/sh
set -eu

# Usage, in a generated game's folder after `zig build`: init-graph-test.sh <executable> <graph name>
# Fails unless src/<graph name>.zon is the render graph a Debug build reads from disk.

exe=$1
graph=$2

[ -f "src/$graph.zon" ] || { echo "init-graph: src/$graph.zon is missing" >&2; exit 1; }
[ ! -e src/render.zon ] || { echo "init-graph: src/render.zon was written" >&2; exit 1; }
grep -q "src/$graph.zon" README.md || { echo "init-graph: README.md does not name src/$graph.zon" >&2; exit 1; }
if grep -rq "render.zon" src README.md; then
    echo "init-graph: render.zon is still named in the game" >&2
    exit 1
fi

cp "src/$graph.zon" "$graph.zon.keep"
echo broken >"src/$graph.zon"
status=0
"$exe" --headless --frames=3 >init-graph.log 2>&1 || status=$?
cp "$graph.zon.keep" "src/$graph.zon"
rm "$graph.zon.keep"
if [ "$status" -eq 0 ]; then
    echo "init-graph: the game ran with a broken src/$graph.zon, so it does not read it from disk" >&2
    exit 1
fi
grep -q "src/$graph.zon:" init-graph.log || { cat init-graph.log >&2; echo "init-graph: the error does not name src/$graph.zon" >&2; exit 1; }
rm init-graph.log
if [ "${ENGINEX_VERBOSITY:-error}" = debug ]; then echo "init-graph: $graph ok"; fi
