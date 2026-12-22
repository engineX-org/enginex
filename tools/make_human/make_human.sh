#!/usr/bin/env bash
# Builds the anim3d character: a MakeHuman body made in Blender with MPFB, exported as a glTF binary.
#
# Usage: tools/make_human/make_human.sh OUT.glb
#
# Needs Blender 4.2 or later (BLENDER=/path/to/Blender to name it), curl, unzip and shasum. The MPFB add-on and
# the two asset packs are downloaded once into MAKE_HUMAN_CACHE (default: a "make_human" folder under
# ${TMPDIR:-/tmp}) and checked against the hashes below. Blender runs with a throwaway user profile that is
# deleted on exit, so your own Blender settings and add-ons are neither read nor changed.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${1:?usage: make_human.sh OUT.glb}"
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac

blender="${BLENDER:-}"
if [ -z "$blender" ]; then
    if [ -x /Applications/Blender.app/Contents/MacOS/Blender ]; then
        blender=/Applications/Blender.app/Contents/MacOS/Blender
    else
        blender="$(command -v blender || true)"
    fi
fi
[ -n "$blender" ] || { echo "make_human: Blender not found (set BLENDER)" >&2; exit 1; }

cache="${MAKE_HUMAN_CACHE:-${TMPDIR:-/tmp}/make_human}"
mkdir -p "$cache"

mpfb_url=https://extensions.blender.org/download/sha256:c075b3e9b94b8e5556a5f03f4653602d02ea306de08126e8f55ed6dee28a2dad/add-on-mpfb-v2.0.18.zip
mpfb_sha=c075b3e9b94b8e5556a5f03f4653602d02ea306de08126e8f55ed6dee28a2dad
assets_url=https://files.makehumancommunity.org/asset_packs/makehuman_system_assets/makehuman_system_assets_cc0.zip
assets_sha=b542127a8e25547c7c29c19f2d1d2adb9a664c80396ecd694095dbc8028a0107
faceunits_url=https://files.makehumancommunity.org/functional/faceunits01.zip
faceunits_sha=d113107bd7eb59f3af4df6fc0ec29bfcc593f496d0b336aec14f086a80ce7146

sha_of() {
    shasum -a 256 "$1" | cut -d' ' -f1
}

fetch() {
    local name="$1" url="$2" sha="$3" file="$cache/$1.zip"
    if [ ! -f "$file" ] || [ "$(sha_of "$file")" != "$sha" ]; then
        curl -fL --retry 3 -o "$file.part" "$url"
        mv "$file.part" "$file"
    fi
    local got
    got="$(sha_of "$file")"
    if [ "$got" != "$sha" ]; then
        echo "make_human: $name.zip has sha256 $got, expected $sha" >&2
        rm -f "$file"
        exit 1
    fi
}

fetch mpfb "$mpfb_url" "$mpfb_sha"
fetch assets "$assets_url" "$assets_sha"
fetch faceunits01 "$faceunits_url" "$faceunits_sha"

profile="$(mktemp -d "${TMPDIR:-/tmp}/make_human_profile.XXXXXX")"
trap 'rm -rf "$profile"' EXIT
export BLENDER_USER_RESOURCES="$profile"

"$blender" -b --factory-startup --command extension install-file -r user_default -e "$cache/mpfb.zip" >/dev/null
enable='import bpy; bpy.ops.preferences.addon_enable(module="bl_ext.user_default.mpfb"); bpy.ops.wm.save_userpref(); print("DATA=" + bpy.utils.extension_path_user("bl_ext.user_default.mpfb", create=True))'
data="$("$blender" -b --factory-startup --python-expr "$enable" | sed -n 's/^DATA=//p')"
[ -n "$data" ] || { echo "make_human: cannot enable MPFB" >&2; exit 1; }
mkdir -p "$data/data"
unzip -qo "$cache/assets.zip" -d "$data/data"
unzip -qo "$cache/faceunits01.zip" -d "$data/data"

"$blender" -b --python "$here/build_human.py" -- "$out"
