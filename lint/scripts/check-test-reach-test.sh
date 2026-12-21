#!/usr/bin/env bash
# Self-test for check-test-reach.sh: runs it against throwaway src trees and
# checks whether each passes or fails.
set -euo pipefail

script=$(cd "$(dirname "$0")" && pwd)/check-test-reach.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# new_tree <name>: a src tree whose root reaches a module through a pub import,
# the module reaches its tests file through a test block and a helper through
# refAllDecls.
new_tree() {
    tree=$work/$1/src
    mkdir -p "$tree/mod"
    cat >"$tree/enginex.zig" <<'ZIG'
const std = @import("std");
pub const mod = @import("mod/mod.zig");
test {
    std.testing.refAllDecls(@This());
}
ZIG
    cat >"$tree/mod/mod.zig" <<'ZIG'
const std = @import("std");
pub const helper = @import("helper.zig");
test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
}
ZIG
    printf 'test "helper" {}\n' >"$tree/mod/helper.zig"
    printf 'test "api" {}\n' >"$tree/mod/tests.zig"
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

new_tree complete
expect pass "every file with tests is reached"

new_tree no-import
sed -i.bak '/tests.zig/d' "$tree/mod/mod.zig"
expect fail "a tests file nobody imports"

new_tree no-refalldecls
sed -i.bak '/refAllDecls/d' "$tree/mod/mod.zig"
expect fail "a pub import without refAllDecls in the file"

new_tree private-import
sed -i.bak 's/^pub const helper/const helper/' "$tree/mod/mod.zig"
expect fail "a private import without a test-block import"

new_tree private-import-listed
sed -i.bak 's/^pub const helper/const helper/' "$tree/mod/mod.zig"
sed -i.bak 's|_ = @import("tests.zig");|_ = @import("tests.zig");\n    _ = @import("helper.zig");|' "$tree/mod/mod.zig"
expect pass "a private import listed in the test block"

new_tree orphan
printf 'test "orphan" {}\n' >"$tree/orphan.zig"
expect fail "a new file with tests nobody imports"

new_tree no-tests
printf 'pub const x = 1;\n' >"$tree/orphan.zig"
expect pass "a file without tests needs no import"

new_tree parent-path
printf 'test "up" {}\n' >"$tree/shared.zig"
sed -i.bak 's|_ = @import("tests.zig");|_ = @import("tests.zig");\n    _ = @import("../shared.zig");|' "$tree/mod/mod.zig"
expect pass "an import through .."

if ((failures > 0)); then
    echo "$failures check(s) failed" >&2
    exit 1
fi
