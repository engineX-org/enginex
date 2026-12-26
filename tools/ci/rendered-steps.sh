#!/usr/bin/env bash
set -u

# shellcheck source=/dev/null
. ~/.nix-profile/etc/profile.d/nix.sh
set +u
# shellcheck source=/dev/null
. ~/devshell.sh
set -u
cache=$HOME/cache
mkdir -p "$cache/local" "$cache/global"
export ZIG_GLOBAL_CACHE_DIR=$cache/global
zig_build=(zig build --cache-dir "$cache/local")
mkdir -p ~/results
cd ~/src || exit 1
failed=0
(
    while true; do
        echo "$(date +%s) $(awk '/MemAvailable/ {print int($2 / 1024)}' /proc/meminfo)" >>~/results/memory.log
        sleep 5
    done
) &
memory_sampler=$!

run() {
    local name=$1 secs=$2
    shift 2
    echo "::group::$name"
    timeout --kill-after=30 "$secs" "$@" 2>&1 | tee ~/results/"$name".log
    local rc=${PIPESTATUS[0]}
    echo "::endgroup::"
    if [ "$rc" -ne 0 ]; then
        echo "::error::$name failed with exit code $rc"
        sed -n '/Build Summary/,$p' ~/results/"$name".log | head -60
        failed=1
    fi
}

run unit 900 "${zig_build[@]}" test
run vulkan 1200 "${zig_build[@]}" -Dbackend=vulkan test-rendered

export XDG_RUNTIME_DIR=$HOME/xdg
export WAYLAND_DISPLAY=wl-ci
export DISPLAY=:7
export vblank_mode=0
mkdir -m 700 "$XDG_RUNTIME_DIR"
weston --backend=headless --renderer=gl --socket=wl-ci --width=1920 --height=1080 >~/results/weston.log 2>&1 &
for _ in $(seq 1 30); do
    [ -S "$XDG_RUNTIME_DIR/wl-ci" ] && break
    sleep 1
done
Xwayland :7 -ac -geometry 1920x1080 >~/results/xwayland.log 2>&1 &
for _ in $(seq 1 20); do
    [ -S /tmp/.X11-unix/X7 ] && break
    sleep 1
done
if [ -S /tmp/.X11-unix/X7 ]; then
    (
        while true; do
            n=$(pgrep -af -- '--lockstep' | grep -vc -e '--offscreen' -e '--headless' -e pgrep)
            echo "$(date +%s) $n" >>~/results/windows.log
            sleep 1
        done
    ) &
    sampler=$!
    run gl 1500 "${zig_build[@]}" -Dbackend=gl test-rendered
    kill "$sampler"
    echo "windowed runs at once, most in one second: $(sort -k2 -n ~/results/windows.log | tail -1 | cut -d' ' -f2)"
else
    echo "::error::gl failed: no X display from weston and Xwayland"
    failed=1
fi
kill "$memory_sampler"
echo "least memory available during the run: $(sort -k2 -n ~/results/memory.log | head -1 | cut -d" " -f2) MB"
pkill -u ci weston
pkill -u ci Xwayland
exit "$failed"
