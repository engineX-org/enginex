#!/usr/bin/env bash
set -u

nix_version=2.36.1
nix_sha256=f2e2db957cdd61d1553e1080e984044413cf46c714ce06ba2e2cc9b84297e678
job=/root/job
start=$(date +%s)

lap() { echo "[+$(( $(date +%s) - start ))s] $*"; }
need() { "$@" || { echo "::error::setup failed: $*"; exit 1; }; }
disk() { echo "container disk $1: $(df -P -k / | awk 'NR == 2 {print int($3 / 1024) " MB used, " int($4 / 1024) " MB free"}')"; }

trap 'pkill -u ci
    rm -rf /home/ci/src /home/ci/cache /home/ci/results /home/ci/results.tgz /home/ci/xdg
    rm -rf /home/ci/nix.tar.xz /home/ci/nix-* /home/ci/devshell.sh /nix "$job"
    disk "after cleanup"' EXIT
disk "before the job"

echo "::group::Container setup"
export DEBIAN_FRONTEND=noninteractive
need apt-get update -qq
need apt-get install -y -qq curl xz-utils git ca-certificates weston xwayland
need useradd -m -s /bin/bash ci
need mkdir -m 0755 /nix
need chown ci /nix
need mkdir -m 1777 -p /tmp/.X11-unix
need mv "$job/src" /home/ci/src
need cp "$job/trusted/rendered-steps.sh" /home/ci/rendered-steps.sh
need chown -R ci:ci /home/ci
lap "tools installed"
echo "::endgroup::"

echo "::group::Nix and the dev shell"
need su - ci -c "curl -fsSL -o nix.tar.xz https://releases.nixos.org/nix/nix-$nix_version/nix-$nix_version-x86_64-linux.tar.xz && echo '$nix_sha256  nix.tar.xz' | sha256sum -c - && tar -xJf nix.tar.xz && nix-$nix_version-x86_64-linux/install --no-daemon --no-modify-profile >/dev/null 2>&1"
need su - ci -c 'mkdir -p ~/.config/nix && printf "experimental-features = nix-command flakes\nsandbox = false\n" > ~/.config/nix/nix.conf'
need su - ci -c '. ~/.nix-profile/etc/profile.d/nix.sh && cd ~/src && nix print-dev-env path:. > ~/devshell.sh'
mesa=$(su - ci -c '. ~/.nix-profile/etc/profile.d/nix.sh && cd ~/src && nix build --no-link --print-out-paths --inputs-from path:. nixpkgs#mesa')
[ -n "$mesa" ] || { echo "::error::setup failed: nixpkgs#mesa"; exit 1; }
need ln -sfn "$mesa" /run/opengl-driver
lap "dev shell ready"
disk "after setup"
echo "::endgroup::"

su - ci -c 'bash ~/rendered-steps.sh'
status=$?

if [ "$status" -ne 0 ]; then
    echo "::group::Collect shots and logs"
    su - ci -c 'cd ~ && { find src/zig-out -mindepth 2 -name "*.png" -not -path "src/zig-out/docs/*"; find src -path src/zig-pkg -prune -o -path "*/.enginex/editor-check/*.png" -print; find src/zig-out -maxdepth 1 -name "*.png" | head -400; } 2>/dev/null | tar -czf results.tgz results -T -'
    echo "::RESULTS-BEGIN::"
    base64 -w0 /home/ci/results.tgz
    echo
    echo "::RESULTS-END::"
    echo "::endgroup::"
fi
disk "after the checks"
lap "finished with status $status"
exit "$status"
