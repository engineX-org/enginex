#!/usr/bin/env bash
# Fails when an example or an init template does by hand what the engine does
# for a game. Each rule names the engine feature to use. The threads-zero rule
# reads the init templates only: an example may own a world and step it itself.
#
# usage: check-example-patterns.sh [root]
#
# An exception is one line in lint/example-patterns.allow:
#   <rule> <path or glob> <reason>
# The reason is required, and an entry that no longer matches anything fails.
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/../.." && pwd)}
allow=$root/lint/example-patterns.allow

rules=(
    'app-run|(^|[^A-Za-z_.])(e\.)?app\.run\(|app\.Game\b|use e.app.runGame'
    'flag-parser|fn (argValue|hasFlag|argInt|argFloat)\(|declare a Flags struct for the runner'
    'embed-file|@embedFile\("[^"]*\.(material|scene|zon|animgraph)"\)|list the file in game_files'
    'scene-source|\b(EmbeddedSource|LayeredSource)\b|the runner builds the scene sources'
    'fx|\b(e|enginex)\.fx\b|use anim tweens and GpuParticles2D'
    'plain-tween|\.tweens\.(to|toEase|call|callReal|cancelTarget)\(|tween a component field with anim, and make a delayed call with Anim.after'
    'real-time-clock|\breal_dt\b|use .unscaled on an anim tween or delayed call, or World.real_dt'
    'parallax-layer|\bParallax[A-Za-z]+\b|\bparallax_[a-z]+|put Parallax2D on a Sprite2D'
    'pixel-pivot|\bpivot_px\b|Sprite2D.pivot is in texels'
    'scene-order|\bOrdered\(|\bkeyAt\(|sort what you draw with e.sprite2d.DrawList and orderKey, the order Sprite2D draws in'
    'threads-zero|\.threads = 0\b|leave the worker count to the engine'
    'getenv|std\.c\.getenv|\bgetenv\(|take a runner flag, not an environment variable'
    'deferred-font|\bfont_ready\b|\btext\.finish\(|call text.loadFont in init: the atlas uploads itself before the first draw'
    'audio-slot|\b(audio|e\.audio)\.(streamStart|streamStop|streamPlaying|streamSetDb)\(|\b(audio|e\.audio)\.(stop|setVolumeDb|fadeTo|fadeOut|isPlaying)\([0-9]|keep the Handle that audio.play or audio.stream returns, not a slot number'
    'manual-draw|\b(sprite2d|particles2d|skel2d)\.draw\(|\brender3d\.beginFrame\(|install the module: its render hook draws'
)

fail=0
allow_rule=()
allow_path=()
allow_used=()
if [[ -f $allow ]]; then
    while IFS= read -r line; do
        [[ -z $line || $line == \#* ]] && continue
        read -r rule path reason <<<"$line"
        if [[ -z ${reason:-} ]]; then
            echo "check-example-patterns: allowlist entry '$rule $path' gives no reason" >&2
            fail=1
        fi
        allow_rule+=("$rule")
        allow_path+=("$path")
        allow_used+=(0)
    done <"$allow"
fi

# The path of an entry may be a glob, such as examples/hero3d/*_check.zig.
allowed() {
    local rule=$1 path=$2 i hit=1
    for i in "${!allow_rule[@]}"; do
        # shellcheck disable=SC2053
        if [[ ${allow_rule[$i]} == "$rule" && $path == ${allow_path[$i]} ]]; then
            allow_used[i]=1
            hit=0
        fi
    done
    return $hit
}

mapfile -t files < <(cd "$root" && find examples tools/enginex/templates -name '*.zig' 2>/dev/null | sort)

for entry in "${rules[@]}"; do
    rule=${entry%%|*}
    rest=${entry#*|}
    hint=${rest##*|}
    regex=${rest%|*}
    for f in "${files[@]}"; do
        [[ $rule == threads-zero && $f != tools/enginex/templates/* ]] && continue
        hits=$(grep -En "$regex" "$root/$f" || true)
        [[ -z $hits ]] && continue
        allowed "$rule" "$f" && continue
        while IFS= read -r line; do
            echo "check-example-patterns: $f:${line%%:*}: [$rule] $hint" >&2
        done <<<"$hits"
        fail=1
    done
done

for i in "${!allow_rule[@]}"; do
    if [[ ${allow_used[$i]} == 0 ]]; then
        echo "check-example-patterns: allowlist entry '${allow_rule[$i]} ${allow_path[$i]}' matches nothing: remove it" >&2
        fail=1
    fi
done

exit $fail
