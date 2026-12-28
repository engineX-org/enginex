#!/bin/sh
# Builds the guide and the API reference of every tag that has docs/book.toml into <site dir>/<tag>/,
# each from the tag's own tree with the toolchain of its own flake, and writes <site dir>/versions.json:
# main, then the built tags, newest first. <site dir> already holds the docs of main, as
# `zig build docs` and `mdbook build docs` write them. Run it from the checkout of main.
#
# usage: docs-versions.sh <site dir>
set -eu

site=$(cd "$1" && pwd)
base=$(sed -n 's|^site-url = "\(.*\)guide/"$|\1|p' docs/book.toml)
[ -n "$base" ] || {
    echo "docs-versions: docs/book.toml has no site-url ending in guide/" >&2
    exit 1
}

trees=$(mktemp -d)
trap 'if [ -d "$trees/tree" ]; then git worktree remove --force "$trees/tree"; fi; rm -rf "$trees"' EXIT

list='"main"'
for tag in $(git tag --list --sort=-v:refname); do
    git cat-file -e "$tag:docs/book.toml" 2>/dev/null || continue
    case $tag in
        main | guide | api | *[!A-Za-z0-9._-]*)
            echo "docs-versions: skipping $tag: a version folder is not main, guide or api, and has only letters, digits, '.', '_' and '-'" >&2
            continue
            ;;
    esac
    git worktree add --detach --quiet "$trees/tree" "$tag"
    (
        cd "$trees/tree"
        MDBOOK_OUTPUT__HTML__SITE_URL="$base$tag/guide/" nix develop -c sh -c 'zig build docs && mdbook build docs'
    )
    rm -rf "${site:?}/$tag"
    mkdir -p "$site/$tag"
    cp -R "$trees/tree/zig-out/docs/guide" "$trees/tree/zig-out/docs/api" "$site/$tag/"
    git worktree remove --force "$trees/tree"
    list="$list, \"$tag\""
done
printf '[%s]\n' "$list" >"$site/versions.json"
