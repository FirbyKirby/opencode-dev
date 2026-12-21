#!/bin/sh
set -eu

image=${1:?Pass the image tag}
fixture=$(mktemp -d)
container=
cleanup() {
    if [ -n "$container" ]; then docker rm -f "$container" >/dev/null || true; fi
    sudo rm -rf -- "$fixture"
}
trap cleanup EXIT
mkdir -m 0700 "$fixture/home" "$fixture/projects"
uid=$(id -u)
gid=$(id -g)

run() {
    docker run --rm -e "PUID=$uid" -e "PGID=$gid" \
        -e "OPENCODE_SKIP_TOOL_SYNC=${skip:-0}" \
        --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
        --mount "type=bind,src=$fixture/projects,dst=/workspace" "$image" "$@"
}

# Settings already on the share are not overwritten.
mkdir -m 0700 "$fixture/home/.ssh"
printf '%s\n' '# existing settings' > "$fixture/home/.ssh/config"
chmod 0600 "$fixture/home/.ssh/config"
run sh -ec '
    grep -qx "# existing settings" "$HOME/.ssh/config"
    test "$(stat -c %a "$HOME/.ssh/config")" = 600
    devtool add apt hello
    devtool add uv-tool ruff
    devtool add recipe go
    devtool add recipe tauri
    devtool install apt sl
    dpkg-query -W sl
    devtool list | grep -Fx "apt hello"
    devtool list | grep -Fx "uv-tool ruff"
    if devtool add apt nonexistent-opencode-fixture-package; then exit 1; fi
    if devtool list | grep -q nonexistent-opencode-fixture-package; then exit 1; fi
'

# Startup on a fresh container restores only recorded selections.
container=$(docker run -d -e "PUID=$uid" -e "PGID=$gid" \
    --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
    --mount "type=bind,src=$fixture/projects,dst=/workspace" "$image" \
    sh -ec '
    hello >/dev/null
    ruff --version
    if dpkg-query -W sl >/dev/null 2>&1; then exit 1; fi
    pkg-config --exists webkit2gtk-4.1 ayatana-appindicator3-0.1 librsvg-2.0
    printf "package main\nfunc main() {}\n" > "$TMPDIR/fixture.go"
    go run "$TMPDIR/fixture.go"
    printf "fn main() {}\n" > "$TMPDIR/fixture.rs"
    rustup run stable rustc -o "$TMPDIR/fixture" "$TMPDIR/fixture.rs"
    cargo --version
    "$TMPDIR/fixture"
    test ! -e "$HOME/.cache"
    test ! -e "$HOME/.cargo"
    test ! -e "$HOME/.rustup"
    touch /workspace/restored
    exec sleep infinity
')
for attempt in $(seq 1 180); do
    if [ -f "$fixture/projects/restored" ]; then break; fi
    if [ "$(docker inspect --format '{{.State.Running}}' "$container")" != true ]; then
        docker logs "$container" >&2; exit 1
    fi
    sleep 2
done
test -f "$fixture/projects/restored"
rm "$fixture/projects/restored"
marker=/var/lib/opencode-image/manifest/synced
before=$(docker exec "$container" stat -c '%i %y' "$marker")
docker restart "$container" >/dev/null
for attempt in $(seq 1 30); do
    if [ -f "$fixture/projects/restored" ]; then break; fi
    sleep 1
done
test -f "$fixture/projects/restored"
test "$(docker exec "$container" stat -c '%i %y' "$marker")" = "$before"
docker exec --user "$uid:$gid" "$container" devtool remove apt hello
if docker exec --user "$uid:$gid" "$container" devtool list | grep -Fxq 'apt hello'; then exit 1; fi
docker exec --user "$uid:$gid" "$container" /usr/bin/hello >/dev/null
docker rm -f "$container" >/dev/null
container=

manifest="$fixture/home/.config/opencode-image/tools.json"
printf '%s\n' '[["apt","--purge"]]' > "$manifest"
if run true > "$fixture/invalid" 2>&1; then echo 'Invalid manifest was accepted.' >&2; exit 1; fi
grep -q 'Tool restoration failed' "$fixture/invalid"
skip=1 run sh -ec 'test ! -e /var/lib/opencode-image/manifest/synced; test ! -e /usr/bin/hello'
test "$(cat "$manifest")" = '[["apt","--purge"]]'
printf '%s\n' '[["apt","hello"]]' > "$manifest"
skip=1 run sh -ec 'devtool sync; hello >/dev/null; test -f /var/lib/opencode-image/manifest/synced'
echo 'Manifest restoration, recipes, restart marker, and recovery passed.'
