#!/bin/sh
set -eu

image=${1:?Pass the image tag}
fixture=$(mktemp -d)
container=
cleanup() {
    if [ -n "$container" ]; then docker rm -f "$container" >/dev/null || true; fi
    if [ -n "${managed_container:-}" ]; then docker rm -f "$managed_container" >/dev/null || true; fi
    if [ -n "${incident_container:-}" ]; then docker rm -f "$incident_container" >/dev/null || true; fi
    sudo rm -rf -- "$fixture"
}
trap cleanup EXIT
mkdir -m 0700 "$fixture/home" "$fixture/projects"
uid=$(id -u)
gid=$(id -g)

run_paths() {
    home_source=$1 workspace_source=$2
    shift 2
    docker run --rm -e "PUID=$uid" -e "PGID=$gid" \
        -e "OPENCODE_SKIP_TOOL_SYNC=${skip:-0}" \
        --mount "type=bind,src=$home_source,dst=/home/opencode" \
        --mount "type=bind,src=$workspace_source,dst=/workspace" "$image" "$@"
}

run() {
    run_paths "$fixture/home" "$fixture/projects" "$@"
}

# Settings already on the share are not overwritten.
mkdir -m 0700 "$fixture/home/.ssh"
mkdir -p "$fixture/home/.config/opencode"
chmod 0700 "$fixture/home/.config"
printf '%s\n' '# existing settings' > "$fixture/home/.ssh/config"
printf '%s\n' 'keep this home file' > "$fixture/home/.config/opencode/fixture.marker"
printf '%s\n' 'keep these global instructions' > "$fixture/home/.config/opencode/AGENTS.md"
printf '%s\n' 'keep this project file' > "$fixture/projects/fixture.marker"
chmod 0600 "$fixture/home/.ssh/config"
chmod 0640 "$fixture/home/.config/opencode/fixture.marker"
chmod 0640 "$fixture/home/.config/opencode/AGENTS.md"
chmod 0644 "$fixture/projects/fixture.marker"
run sh -ec '
    grep -qx "# existing settings" "$HOME/.ssh/config"
    test "$(stat -c %a "$HOME/.ssh/config")" = 600
    grep -qx "keep this home file" "$HOME/.config/opencode/fixture.marker"
    grep -qx "keep this project file" /workspace/fixture.marker
    for marker in "$HOME/.config/opencode/fixture.marker" /workspace/fixture.marker; do
        test "$(stat -c %u:%g "$marker")" = "$(id -u):$(id -g)"
    done
    test "$(stat -c %a "$HOME/.config/opencode/fixture.marker")" = 640
    test "$(stat -c %a /workspace/fixture.marker)" = 644
    # Global instructions that the image never wrote are left alone, and no
    # management stamp is invented for them.
    grep -qx "keep these global instructions" "$HOME/.config/opencode/AGENTS.md"
    test "$(stat -c %a "$HOME/.config/opencode/AGENTS.md")" = 640
    test ! -e "$HOME/.config/opencode-image/agents.sha256"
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
    test ! -e "$HOME/go"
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
# An interactive (non-root, non-entrypoint) shell must see the recorded uv tool
# on PATH via /etc/bash.bashrc; agents started by the server get the same dir
# from the entrypoint's runtime PATH.
docker exec --user opencode "$container" bash -ic 'command -v ruff >/dev/null' 2>/dev/null \
    || { echo 'UV tool directory missing from interactive shell PATH.' >&2; exit 1; }
# The root shell environment must not expose the user-writable tool directory.
docker exec "$container" sh -ec 'case ":$PATH:" in *":$UV_TOOL_BIN_DIR:"*) exit 1 ;; esac'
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

# A later entry can fail after an earlier one installed. Keep ONE container so
# its writable layer shows the partial install, then restart it to prove that
# the failure is reconciled rather than skipped.
marker_added() { docker diff "$container" | grep -Fxq "A $marker"; }
printf '%s\n' '[["apt","hello"],["uv-tool","nonexistent-opencode-fixture-package"]]' > "$manifest"
container=$(docker create -e "PUID=$uid" -e "PGID=$gid" \
    --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
    --mount "type=bind,src=$fixture/projects,dst=/workspace" "$image" \
    sh -ec 'hello >/dev/null; test -f /var/lib/opencode-image/manifest/synced')
for attempt in 1 2; do
    if docker start -a "$container" > "$fixture/partial-$attempt" 2>&1; then
        echo 'Partially failing manifest was accepted.' >&2; exit 1
    fi
    grep -q 'Tool restoration failed' "$fixture/partial-$attempt"
    docker diff "$container" | grep -Fxq 'A /usr/bin/hello' \
        || { echo 'Expected the first selection to be installed.' >&2; exit 1; }
    if marker_added; then echo 'Partial failure wrote a success marker.' >&2; exit 1; fi
done
printf '%s\n' '[["apt","hello"]]' > "$manifest"
docker start -a "$container"
marker_added || { echo 'Repaired manifest did not write a success marker.' >&2; exit 1; }
docker rm -f "$container" >/dev/null
container=

# Unusable or aliased mounts fail before changing either mounted tree.
mkdir "$fixture/same-source"
if run_paths "$fixture/same-source" "$fixture/same-source" true > "$fixture/same" 2>&1; then echo 'Aliased mounts were accepted.' >&2; exit 1; fi
grep -q 'distinct host directories' "$fixture/same"
mkdir "$fixture/wrong-home" "$fixture/wrong-projects"
sudo chown 65534:65534 "$fixture/wrong-home" "$fixture/wrong-projects"
sudo chmod 0700 "$fixture/wrong-home" "$fixture/wrong-projects"
if run_paths "$fixture/wrong-home" "$fixture/projects" true > "$fixture/wrong-home.out" 2>&1; then echo 'Wrong-owner home was accepted.' >&2; exit 1; fi
grep -q '/home/opencode is not writable' "$fixture/wrong-home.out"
test "$(sudo stat -c '%u:%g' "$fixture/wrong-home")" = '65534:65534'
if run_paths "$fixture/home" "$fixture/wrong-projects" true > "$fixture/wrong-projects.out" 2>&1; then echo 'Wrong-owner workspace was accepted.' >&2; exit 1; fi
grep -q '/workspace is not writable' "$fixture/wrong-projects.out"
test "$(sudo stat -c '%u:%g' "$fixture/wrong-projects")" = '65534:65534'
if docker run --rm -e "PUID=$uid" -e "PGID=$gid" \
    --mount "type=bind,src=$fixture/home,dst=/home/opencode,readonly" \
    --mount "type=bind,src=$fixture/projects,dst=/workspace" "$image" true > "$fixture/ro-home.out" 2>&1; then
    echo 'Read-only home was accepted.' >&2; exit 1
fi
grep -q '/home/opencode is not writable' "$fixture/ro-home.out"

# Global agent instructions: the entrypoint seeds them on a clean home and
# refreshes them only while they are still the image-managed copy. The helper
# takes source, destination, and stamp arguments so a newer image wording can be
# simulated inside one image.
mkdir -m 0700 "$fixture/home2" "$fixture/projects2"
run_paths "$fixture/home2" "$fixture/projects2" sh -ec '
    seeded=$HOME/.config/opencode/AGENTS.md
    stamp=$HOME/.config/opencode-image/agents.sha256
    cmp -s /usr/local/share/opencode-image/AGENTS.md "$seeded"
    test "$(stat -c %a "$seeded")" = 644
    test "$(stat -c %u:%g "$seeded")" = "$(id -u):$(id -g)"
    test "$(cat "$stamp")" = "$(sha256sum < "$seeded" | cut -d" " -f1)"

    # A newer image wording replaces the pristine copy and moves the stamp.
    printf "%s\n" "updated wording" > "$TMPDIR/next"
    opencode-seed-agents "$TMPDIR/next" "$seeded" "$stamp"
    grep -qx "updated wording" "$seeded"
    test "$(cat "$stamp")" = "$(sha256sum < "$seeded" | cut -d" " -f1)"

    # Identical wording leaves the file untouched.
    inode=$(stat -c %i "$seeded")
    opencode-seed-agents "$TMPDIR/next" "$seeded" "$stamp"
    test "$(stat -c %i "$seeded")" = "$inode"

    # An edit takes ownership, even when the image wording changes again.
    printf "%s\n" "user edit" > "$seeded"
    printf "%s\n" "third wording" > "$TMPDIR/next"
    opencode-seed-agents "$TMPDIR/next" "$seeded" "$stamp"
    grep -qx "user edit" "$seeded"

    # So does emptying it.
    : > "$seeded"
    opencode-seed-agents "$TMPDIR/next" "$seeded" "$stamp"
    test ! -s "$seeded"

    # Deleting it resumes managed updates.
    rm "$seeded"
    opencode-seed-agents "$TMPDIR/next" "$seeded" "$stamp"
    grep -qx "third wording" "$seeded"
'

# Recreation keeps an edited file byte-for-byte and leaves no temporary files.
printf '%s\n' 'user edit' > "$fixture/home2/.config/opencode/AGENTS.md"
run_paths "$fixture/home2" "$fixture/projects2" true
test "$(cat "$fixture/home2/.config/opencode/AGENTS.md")" = 'user edit'
test -z "$(find "$fixture/home2/.config" \( -name 'AGENTS.md.??????' -o -name 'agents.sha256.??????' \))"

# A clean home is seeded on every fresh installation.
mkdir -m 0700 "$fixture/home3" "$fixture/projects3"
run_paths "$fixture/home3" "$fixture/projects3" sh -ec '
    cmp -s /usr/local/share/opencode-image/AGENTS.md "$HOME/.config/opencode/AGENTS.md"
    test "$(cat "$HOME/.config/opencode-image/agents.sha256")" = \
        "$(sha256sum < "$HOME/.config/opencode/AGENTS.md" | cut -d" " -f1)"
'
echo 'Manifest restoration, recipes, markers, recovery, mount preservation, and global instructions passed.'

# Managed service: a paired credential survives an unchanged password across
# recreation and is revoked by a real change. No tunnel is involved here.
managed_home="$fixture/managed-home"; managed_ws="$fixture/managed-ws"
mkdir -m 0700 "$managed_home" "$managed_ws"
managed_container=

start_managed_fixture() {  # start_managed_fixture <password>
    managed_container=$(docker run -d --publish 127.0.0.1::4096 \
        -e "PUID=$uid" -e "PGID=$gid" -e OPENCODE_SKIP_TOOL_SYNC=1 -e "OPENCODE_PASSWORD=$1" \
        --mount "type=bind,src=$managed_home,dst=/home/opencode" \
        --mount "type=bind,src=$managed_ws,dst=/workspace" "$image")
    for attempt in $(seq 1 60); do
        if [ "$(docker exec "$managed_container" sh -ec \
            'curl -s -o /dev/null -w "%{http_code}" --max-time 3 -u "opencode:$1" http://127.0.0.1:4096/api/info' sh "$1")" = 200 ]; then
            return 0
        fi
        sleep 1
    done
    echo 'The managed fixture server did not become ready.' >&2
    return 1
}
stop_managed_fixture() {
    [ -z "$managed_container" ] || docker rm -f "$managed_container" >/dev/null || true
    managed_container=
}
managed_status() {  # managed_status <credential>
    docker exec "$managed_container" sh -ec \
        'curl -s -o /dev/null -w "%{http_code}" --max-time 3 -u "opencode:$1" http://127.0.0.1:4096/api/info' sh "$1"
}

start_managed_fixture pairing-one
token=$(docker exec "$managed_container" sh -ec '
    code=$(curl -s -u "opencode:$1" -X POST --max-time 5 http://127.0.0.1:4096/api/pair | jq -er .code)
    curl -s -H "Accept: application/json" --max-time 5 "http://127.0.0.1:4096/auth/connect/$code" | jq -er .token
' sh pairing-one)
test -n "$token"
test "$(managed_status "$token")" = 200
docker logs "$managed_container" 2>&1 | grep -q 'password: set from OPENCODE_PASSWORD'
stop_managed_fixture

# Recreation with the same OPENCODE_PASSWORD keeps the stored password and
# still accepts the credential that was paired before.
start_managed_fixture pairing-one
test "$(managed_status "$token")" = 200
docker logs "$managed_container" 2>&1 | grep -q 'password: unchanged'
if docker logs "$managed_container" 2>&1 | grep -q 'remote tunnel:'; then
    echo 'The remote probe spoke with remote pairing disabled.' >&2; exit 1
fi
stop_managed_fixture

# A different OPENCODE_PASSWORD rotates the stored password and revokes it.
start_managed_fixture pairing-two
test "$(managed_status "$token")" = 401
test "$(managed_status pairing-two)" = 200
docker logs "$managed_container" 2>&1 | grep -q 'paired clients must sign in again'
stop_managed_fixture
echo 'Managed service password synchronisation and pairing continuity passed.'

# A mutating service command inside a *running* server container must not touch
# that server. The CLI is fronted by a shim that hands those commands an empty
# state directory, so there is no recorded pid for them to signal. This is the
# command that used to stop the container. Every check reports what it saw.
expect_eq() {  # expect_eq <label> <actual> <expected>
    if [ "$2" != "$3" ]; then
        echo "Persistence check failed: $1 (expected '$3', got '$2')" >&2
        echo "  container state: $(docker inspect --format '{{.State.Status}} exit={{.State.ExitCode}}' "$incident_container" 2>&1 | head -1)" >&2
        exit 1
    fi
}
in_container() {  # in_container <shell command>
    docker exec --user "$uid:$gid" "$incident_container" sh -ec "$1"
}
incident_status() {  # incident_status <password>  (no shell, so no quoting to get wrong)
    docker exec --user "$uid:$gid" "$incident_container" \
        curl -s -o /dev/null -w '%{http_code}' --max-time 3 -u "opencode:$1" http://127.0.0.1:4096/api/info
}
incident_home="$fixture/incident-home"; incident_ws="$fixture/incident-ws"
mkdir -m 0700 "$incident_home" "$incident_ws"
incident_container=$(docker run -d -e "PUID=$uid" -e "PGID=$gid" -e OPENCODE_SKIP_TOOL_SYNC=1 \
    -e OPENCODE_PASSWORD=incident-one \
    --mount "type=bind,src=$incident_home,dst=/home/opencode" \
    --mount "type=bind,src=$incident_ws,dst=/workspace" "$image") \
    || { echo 'Persistence check failed: the incident fixture container did not start.' >&2; exit 1; }
ready=no
for attempt in $(seq 1 60); do
    if [ "$(incident_status incident-one)" = 200 ]; then ready=yes; break; fi
    sleep 1
done
[ "$ready" = yes ] || { echo 'Persistence check failed: the incident fixture server never answered.' >&2
    docker logs --tail 20 "$incident_container" >&2 2>&1 || true; exit 1; }
# The server writes its state as it starts; read it once it exists.
state_seen=no
for attempt in $(seq 1 20); do
    if [ "$(in_container 'test -f /home/opencode/.local/state/opencode/service.json && echo yes || echo no')" = yes ]; then
        state_seen=yes; break
    fi
    sleep 1
done
[ "$state_seen" = yes ] || { echo 'Persistence check failed: the incident fixture never wrote service state.' >&2; exit 1; }
before_state=$(in_container 'sha256sum < /home/opencode/.local/state/opencode/service.json')
before_pid=$(in_container 'jq -r .pid /home/opencode/.local/state/opencode/service.json')

echo 'smoke: incident fixture ready, running a mutating service command' >&2
status=0
set_output=$(docker exec --user "$uid:$gid" "$incident_container" opencode service set password incident-two 2>&1) || status=$?
if [ "$status" != 0 ]; then
    echo "Persistence check failed: service set exited $status; its output was: $set_output" >&2
    exit 1
fi
case "$set_output" in
    *'service configuration updated (key: password)'*) ;;
    *) echo "Persistence check failed: service set did not explain itself: $set_output" >&2; exit 1 ;;
esac
case "$set_output" in
    *'restart the container to apply it'*) ;;
    *) echo "Persistence check failed: service set did not say how to apply the change: $set_output" >&2; exit 1 ;;
esac
expect_eq 'stored configuration password' \
    "$(in_container 'jq -r .password /home/opencode/.config/opencode/service.json')" incident-two
expect_eq 'running server still accepts the previous password' "$(incident_status incident-one)" 200
expect_eq 'new password is not in force until restart' "$(incident_status incident-two)" 401

for refused in start stop restart; do
    status=0
    refuse_output=$(docker exec --user "$uid:$gid" "$incident_container" opencode service "$refused" 2>&1) || status=$?
    if [ "$status" != 1 ]; then
        echo "Persistence check failed: service $refused exited $status (expected 1); its output was: $refuse_output" >&2
        exit 1
    fi
    case "$refuse_output" in
        'OpenCode container:'*) ;;
        *) echo "Persistence check failed: service $refused did not explain itself: $refuse_output" >&2; exit 1 ;;
    esac
    expect_eq "server alive after service $refused" "$(incident_status incident-one)" 200
done

read_output=$(docker exec --user "$uid:$gid" "$incident_container" opencode service get remote 2>&1) || true
case "$read_output" in
    'OpenCode container:'*) echo 'Persistence check failed: a read-only service command was intercepted.' >&2; exit 1 ;;
esac
expect_eq 'live service state unchanged' "$(in_container 'sha256sum < /home/opencode/.local/state/opencode/service.json')" "$before_state"
expect_eq 'server process unchanged' "$(in_container 'jq -r .pid /home/opencode/.local/state/opencode/service.json')" "$before_pid"
docker rm -f "$incident_container" >/dev/null || true
incident_container=
echo 'Mutating service commands inside a running server no longer affect it.'
