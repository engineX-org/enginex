#!/usr/bin/env bash
# shellcheck disable=SC2001,SC2016
set -euo pipefail

script=$(cd "$(dirname "$0")" && pwd)/lint-disables-table.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

new_repo() {
    repo=$work/$1
    mkdir -p "$repo/src"
    git -C "$repo" init -q -b main
    git -C "$repo" config user.email test@example.com
    git -C "$repo" config user.name test
    git -C "$repo" config commit.gpgsign false
    printf 'const a = 1;\n// zlinter-disable old_rule - an old reason\nconst b = 2;\n' >"$repo/src/a.zig"
    git -C "$repo" add -A
    git -C "$repo" commit -q -m base
    git -C "$repo" checkout -q -b change
}

change() {
    git -C "$repo" add -A
    git -C "$repo" commit -q -m change
}

expect_line() {
    local desc=$1 want=$2 out=$3
    if grep -qF -- "$want" <<<"$out"; then
        echo "ok   $desc"
    else
        echo "FAIL $desc: no line with: $want"
        echo "$out" | sed 's/^/     /'
        failures=$((failures + 1))
    fi
}

expect_empty() {
    local desc=$1 out=$2
    if [[ -z $out ]]; then
        echo "ok   $desc"
    else
        echo "FAIL $desc: expected no output"
        echo "$out" | sed 's/^/     /'
        failures=$((failures + 1))
    fi
}

run() {
    (cd "$repo" && "$script" main owner/repo abc123)
}

new_repo none
printf 'const c = 3;\n' >>"$repo/src/a.zig"
change
expect_empty "a change that adds no disable prints nothing" "$(run)"

new_repo added
cat >>"$repo/src/a.zig" <<'ZIG'
// zlinter-disable-next-line no_empty_block - the stub does nothing
fn stub() void {}
const x = 1; // zlinter-disable-current-line require_braces rule_two - two rules
// zlinter-disable file_naming
ZIG
change
out=$(run)
expect_line "the table has a header" "| Line | Rules | Reason |" "$out"
expect_line "a next-line disable links to its line, rule and reason" '| [src/a.zig:4](https://github.com/owner/repo/blob/abc123/src/a.zig#L4) | `no_empty_block` | `the stub does nothing` |' "$out"
expect_line "a current-line disable lists both rules" '| [src/a.zig:6](https://github.com/owner/repo/blob/abc123/src/a.zig#L6) | `require_braces rule_two` | `two rules` |' "$out"
expect_line "a disable without a reason says so" '| [src/a.zig:7](https://github.com/owner/repo/blob/abc123/src/a.zig#L7) | `file_naming` | `no reason given` |' "$out"
if grep -q old_rule <<<"$out"; then
    echo "FAIL a disable the pull request did not add is listed"
    failures=$((failures + 1))
else
    echo "ok   a disable the pull request did not add is not listed"
fi

new_repo hostile
cat >>"$repo/src/a.zig" <<'ZIG'
// zlinter-disable-next-line no_empty_block - `x` | @everyone <b>bold</b> [link](http://example.com)
fn stub() void {}
ZIG
change
out=$(run)
rows=$(grep -c '^| \[' <<<"$out" || true)
if [[ $rows -eq 1 ]] && ! grep -q '`x`' <<<"$out" && grep -qF -- '| `no_empty_block` | `' <<<"$out"; then
    echo "ok   pipes and backticks in a reason cannot break the table"
else
    echo "FAIL pipes and backticks in a reason break the table"
    echo "$out" | sed 's/^/     /'
    failures=$((failures + 1))
fi

((failures == 0)) || exit 1
