#!/usr/bin/env bash
# Fails when a file under src/ that holds a `test` block is never reached from
# src/enginex.zig, so its tests would not run.
#
# A file reaches another through
#   - `_ = @import("x.zig");` inside an unnamed `test {` block, or
#   - a top-level `pub const name = @import("x.zig")...;` when the same file has
#     a `test {` block that calls `refAllDecls(@This())` or walks
#     `std.meta.declarations(@This())`.
#
# usage: check-test-reach.sh [src-dir]
set -euo pipefail

src=${1:-src}
src=${src%/}
root=$src/enginex.zig
[[ -f $root ]] || {
    echo "check-test-reach: $root not found" >&2
    exit 2
}

# edges <file>: the files <file> reaches, one path per line.
edges() {
    awk -v dir="$(dirname "$1")" '
        function resolve(rel,    n, parts, i, out, k, path) {
            path = dir "/" rel
            n = split(path, parts, "/")
            k = 0
            for (i = 1; i <= n; i++) {
                if (parts[i] == "" || parts[i] == ".") continue
                if (parts[i] == ".." && k > 0 && out[k] != "..") { k--; continue }
                out[++k] = parts[i]
            }
            path = (substr(path, 1, 1) == "/") ? "/" : ""
            for (i = 1; i <= k; i++) path = path out[i] (i < k ? "/" : "")
            return path
        }
        function imports(line, into,    rest, rel) {
            rest = line
            while (match(rest, /@import\("[^"]+\.zig"\)/)) {
                rel = substr(rest, RSTART + 9, RLENGTH - 11)
                into[++into[0]] = resolve(rel)
                rest = substr(rest, RSTART + RLENGTH)
            }
        }
        /^test[ \t]*\{/ { in_test = 1 }
        in_test {
            imports($0, direct)
            if ($0 ~ /refAllDecls\(@This\(\)\)|std\.meta\.declarations\(@This\(\)\)/) all = 1
            if ($0 ~ /^\}/) in_test = 0
            next
        }
        /^pub const / { imports($0, pubs) }
        END {
            for (i = 1; i <= direct[0]; i++) print direct[i]
            if (all) for (i = 1; i <= pubs[0]; i++) print pubs[i]
        }
    ' "$1"
}

has_test() {
    grep -qE '^[[:space:]]*test([[:space:]]|$)' "$1"
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
seen=$work/seen
queue=$work/queue
: >"$seen"
echo "$root" >"$queue"

while [[ -s $queue ]]; do
    cur=$(head -n 1 "$queue")
    tail -n +2 "$queue" >"$queue.next"
    mv "$queue.next" "$queue"
    if grep -qxF "$cur" "$seen"; then continue; fi
    echo "$cur" >>"$seen"
    [[ -f $cur ]] || continue
    edges "$cur" >>"$queue"
done

missing=0
while IFS= read -r f; do
    has_test "$f" || continue
    if ! grep -qxF "$f" "$seen"; then
        echo "check-test-reach: $f has tests that nothing reaches from $root" >&2
        missing=1
    fi
done < <(find "$src" -name '*.zig' | sort)

if ((missing)); then
    echo "check-test-reach: add '_ = @import(\"...\");' to a test block, or make the import pub and call std.testing.refAllDecls(@This()) in a test block" >&2
    exit 1
fi
