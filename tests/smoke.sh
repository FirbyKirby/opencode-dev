#!/bin/sh
set -eu

image=${1:?Pass the image tag to test}
fixture=$(mktemp -d)
server=
cleanup() {
    if [ -n "$server" ]; then docker rm -f "$server" >/dev/null; fi
    # The fixture contains files owned by the test container's UID.
    sudo rm -rf -- "$fixture"
}
trap cleanup EXIT

# Choose IDs distinct from the built-in user and the hosted runner.
uid=31111
gid=31112
mkdir "$fixture/home" "$fixture/workspace"
sudo chown "$uid:$gid" "$fixture/home" "$fixture/workspace"
chmod 0755 "$fixture"

run_fixture() {
    docker run --rm -e "PUID=$uid" -e "PGID=$gid" \
        --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
        --mount "type=bind,src=$fixture/workspace,dst=/workspace" "$image" "$@"
}

# When a server-phase check fails, report what the container was doing instead
# of leaving a bare exit code. Managed mode never logs a password.
fail_server() {
    echo "Smoke check failed: $1 (phase: $phase)" >&2
    docker inspect --format 'container: status={{.State.Status}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}} error={{.State.Error}}' \
        "$server" >&2 2>&1 || true
    docker logs --tail 30 "$server" 2>&1 \
        | sed -E 's/[A-Za-z0-9_.-]{20,}/<redacted>/g' | cut -c1-160 >&2 || true
}

# A check that is terminated by a signal leaves only an exit code, so record
# which phase was running and what the container was doing at that moment.
phase=startup
on_signal() {
    echo "smoke: signal received in phase '$phase'" >&2
    fail_server "terminated by a signal"
    exit 99
}
trap on_signal TERM INT HUP

# The image ships no state under the container-local directories: build-time
# checks run as root and must not bake entries the runtime user cannot write.
if docker run --rm --entrypoint sh "$image" -ec 'test -e /var/cache/opencode-image/opencode'; then
    echo 'The image ships build-time state under the container-local cache.' >&2; exit 1
fi
if docker run --rm --entrypoint sh "$image" -ec 'test -e /var/tmp/opencode-image/opencode'; then
    echo 'The image ships build-time state under the container-local temporary directory.' >&2; exit 1
fi
if docker run --rm "$image" true > "$fixture/missing-mount" 2>&1; then
    echo 'Startup unexpectedly accepted a missing home mount.' >&2; exit 1
fi
grep -q 'Mount /home/opencode' "$fixture/missing-mount"
if docker run --rm --mount "type=bind,src=$fixture/home,dst=/home/opencode" "$image" true > "$fixture/missing-workspace" 2>&1; then
    echo 'Startup unexpectedly accepted a missing workspace mount.' >&2; exit 1
fi
grep -q 'Mount /workspace' "$fixture/missing-workspace"
if docker run --rm -e "PUID=$uid" -e "PGID=$gid" \
    --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
    --mount "type=bind,src=$fixture/workspace,dst=/workspace,readonly" \
    "$image" true > "$fixture/readonly-workspace" 2>&1; then
    echo 'Startup unexpectedly accepted a read-only workspace.' >&2; exit 1
fi
grep -q '/workspace is not writable' "$fixture/readonly-workspace"
excerpt() {
    printf '  --- %s ---\n' "$1" >&2
    sed -n '1,25p' "$1" | sed -E 's/[A-Za-z0-9_.-]{20,}/<redacted>/g' | cut -c1-160 >&2
}
expect_in() {  # expect_in <label> <pattern> <file>
    if grep -q -- "$2" "$3"; then return 0; fi
    echo "Smoke check failed: $1" >&2
    echo "  expected in $3: $2" >&2
    excerpt "$3"
    exit 1
}
expect_absent() {  # expect_absent <label> <pattern> <file>
    if grep -q -- "$2" "$3"; then
        echo "Smoke check failed: $1 (unexpectedly found: $2)" >&2
        excerpt "$3"
        exit 1
    fi
}
# The image serves the managed service only; the stdio transport is refused.
if run_fixture opencode serve --stdio > "$fixture/stdio-transport" 2>&1; then
    echo 'Startup unexpectedly accepted the stdio transport.' >&2; exit 1
fi
expect_in 'the stdio transport is refused' 'stdio transport is not supported' "$fixture/stdio-transport"

# Managed service startup: status lines, password synchronisation, argument
# rewriting, and unusable configurations. `serve --help` reaches the same
# entrypoint path without binding a port, and no fixture opens a tunnel.
# Every check here fails with what it looked for and a redacted excerpt.
run_dry_serve() {  # run_dry_serve <home> <output> [docker env args...]
    dry_home=$1 dry_output=$2
    shift 2
    docker run --rm -e "PUID=$uid" -e "PGID=$gid" -e OPENCODE_SKIP_TOOL_SYNC=1 "$@" \
        --mount "type=bind,src=$dry_home,dst=/home/opencode" \
        --mount "type=bind,src=$fixture/workspace,dst=/workspace" \
        "$image" opencode serve --help > "$dry_output" 2>&1
}
dry_serve() {  # must start cleanly
    if run_dry_serve "$@"; then return 0; fi
    echo "Smoke check failed: managed startup exited non-zero ($1)" >&2
    excerpt "$2"
    exit 1
}
dry_serve_fails() {  # must refuse to start
    if run_dry_serve "$@"; then
        echo "Smoke check failed: startup unexpectedly succeeded ($1)" >&2
        excerpt "$2"
        exit 1
    fi
}
stored_password_is() {  # stored_password_is <home> <expected>
    docker run --rm --entrypoint sh --mount "type=bind,src=$1,dst=/home/opencode" "$image" -ec \
        "test \"\$(jq -r .password /home/opencode/.config/opencode/service.json)\" = $2" \
        || { echo "Smoke check failed: the stored service password in $1 is not $2" >&2; exit 1; }
}

mkdir "$fixture/managed-home"
sudo chown "$uid:$gid" "$fixture/managed-home"
dry_serve "$fixture/managed-home" "$fixture/managed-first" -e OPENCODE_PASSWORD=smoke-managed-password
expect_in 'the mode is reported' 'mode=managed' "$fixture/managed-first"
expect_in 'the listen address is reported' 'listening on 0.0.0.0:4096' "$fixture/managed-first"
expect_in 'the password is stored from the environment' 'password: set from OPENCODE_PASSWORD' "$fixture/managed-first"
expect_in 'the configuration is created' 'service configuration: created' "$fixture/managed-first"
expect_in 'the pairing state is reported' 'remote pairing: disabled' "$fixture/managed-first"
expect_in 'the tool manifest state is reported' 'tools: manifest skipped (recovery mode)' "$fixture/managed-first"
expect_absent 'the probe stays quiet with pairing disabled' 'remote tunnel:' "$fixture/managed-first"
stored_password_is "$fixture/managed-home" smoke-managed-password

managed_config="$fixture/managed-home/.config/opencode/service.json"
# The container creates its configuration directories privately, so inspect
# them with sudo like the other fixture checks do.
before=$(sudo stat -c '%i:%Y' "$managed_config")
dry_serve "$fixture/managed-home" "$fixture/managed-second" -e OPENCODE_PASSWORD=smoke-managed-password
expect_in 'an identical password is left alone' 'password: unchanged' "$fixture/managed-second"
if [ "$(sudo stat -c '%i:%Y' "$managed_config")" != "$before" ]; then
    echo 'Smoke check failed: an unchanged start rewrote the service configuration.' >&2; exit 1
fi

dry_serve "$fixture/managed-home" "$fixture/managed-third" -e OPENCODE_PASSWORD=smoke-managed-rotated
expect_in 'a changed password is replaced' 'password: replaced from OPENCODE_PASSWORD (paired clients must sign in again)' "$fixture/managed-third"
stored_password_is "$fixture/managed-home" smoke-managed-rotated

dry_serve "$fixture/managed-home" "$fixture/managed-fourth"
expect_in 'the stored password is kept without the environment' 'password: using the stored service password' "$fixture/managed-fourth"

mkdir "$fixture/managed-empty"
sudo chown "$uid:$gid" "$fixture/managed-empty"
dry_serve "$fixture/managed-empty" "$fixture/managed-fifth"
expect_in 'a generated password is announced' 'password: OpenCode will generate one' "$fixture/managed-fifth"

# Any `opencode serve` becomes --service; prove the rewrite with a stand-in in
# place of the CLI shim, which is first on PATH. It reports how it was invoked
# and the arguments after the program name.
mkdir "$fixture/fakebin"
printf '%s\n' '#!/bin/sh' 'printf "argv0: %s\nargv: %s\n" "$0" "$*"' > "$fixture/fakebin/opencode"
chmod 0755 "$fixture/fakebin/opencode"
mkdir "$fixture/argv-home"
sudo chown "$uid:$gid" "$fixture/argv-home"
docker run --rm -e "PUID=$uid" -e "PGID=$gid" -e OPENCODE_SKIP_TOOL_SYNC=1 \
    --mount "type=bind,src=$fixture/argv-home,dst=/home/opencode" \
    --mount "type=bind,src=$fixture/workspace,dst=/workspace" \
    --mount "type=bind,src=$fixture/fakebin,dst=/opt/opencode-image/bin" \
    "$image" opencode serve --hostname 127.0.0.1 --port 4099 > "$fixture/managed-argv" 2>&1
expect_in 'PATH resolves to the stand-in first' 'argv0: .*opencode' "$fixture/managed-argv"
expect_in 'a plain serve command becomes --service' \
    'argv: serve --service --hostname 127.0.0.1 --port 4099' "$fixture/managed-argv"

# An unusable service configuration fails with an actionable message instead of
# starting a server that cannot read its own configuration.
fault() {  # fault <name> <mode> <content> <reason>
    fault_name=$1 fault_mode=$2 fault_content=$3 fault_reason=$4
    fault_home="$fixture/fault-$fault_name"
    fault_log="$fixture/fault-$fault_name.log"
    mkdir -p "$fault_home/.config/opencode"
    case "$fault_mode" in
        file) printf '%s' "$fault_content" > "$fault_home/.config/opencode/service.json" ;;
        unreadable)
            printf '%s' "$fault_content" > "$fault_home/.config/opencode/service.json"
            chmod 000 "$fault_home/.config/opencode/service.json" ;;
        directory)
            rmdir "$fault_home/.config/opencode"
            mkdir -p "$fault_home/.config/opencode/service.json" ;;
        symlink) ln -s /nonexistent "$fault_home/.config/opencode/service.json" ;;
    esac
    sudo chown -R "$uid:$gid" "$fault_home"
    dry_serve_fails "$fault_home" "$fault_log"
    expect_in "unusable $fault_name names the file" '/home/opencode/.config/opencode/service.json' "$fault_log"
    expect_in "unusable $fault_name gives a recovery step" 'recreate the container' "$fault_log"
    expect_in "unusable $fault_name gives the reason" "$fault_reason" "$fault_log"
}
fault array       file        '[]'                   'it is not a JSON object'
fault wrong-type  file        '{"password":123}'     'a value has the wrong type'
fault truncated   file        '{"password":"abc"'    'it is not valid JSON'
fault unreadable  unreadable  '{"password":"abc"}'   'cannot be read by the container user'
fault directory   directory   ''                     'is not a regular file'
fault symlink     symlink     ''                     'is a symbolic link'

# A corrupt state file is disposable and does not block startup.
mkdir -p "$fixture/state-fault/.config/opencode" "$fixture/state-fault/.local/state/opencode"
printf '%s' '{"password":"state-fault-password"}' > "$fixture/state-fault/.config/opencode/service.json"
printf 'garbage{' > "$fixture/state-fault/.local/state/opencode/service.json"
sudo chown -R "$uid:$gid" "$fixture/state-fault"
dry_serve "$fixture/state-fault" "$fixture/state-fault.log"
expect_in 'a corrupt state file does not block startup' 'mode=managed' "$fixture/state-fault.log"

# The persisted state names the server process of a previous container
# instance, and OpenCode's service commands signal that pid. Here pid 8 is
# whatever this container happens to run, so neither a mutation nor a start may
# act on it.
stale_home="$fixture/stale-state"
mkdir -p "$stale_home/.config/opencode" "$stale_home/.local/state/opencode"
printf '%s' '{"password":"stale-state-password","remote":false}' > "$stale_home/.config/opencode/service.json"
printf '%s' '{"id":"11111111-1111-1111-1111-111111111111","password":"stale-state-password","pid":8,"url":"http://127.0.0.1:1","version":"2.6.7"}' \
    > "$stale_home/.local/state/opencode/service.json"
sudo chown -R "$uid:$gid" "$stale_home"

docker run --rm -e "PUID=$uid" -e "PGID=$gid" -e OPENCODE_SKIP_TOOL_SYNC=1 \
    --mount "type=bind,src=$stale_home,dst=/home/opencode" \
    --mount "type=bind,src=$fixture/workspace,dst=/workspace" \
    "$image" opencode service set password stale-state-rotated > "$fixture/stale-mutation.log" 2>&1 \
    || { echo 'Smoke check failed: a mutating service command did not exit cleanly with stale state present.' >&2
         excerpt "$fixture/stale-mutation.log"; exit 1; }
expect_in 'a mutation reports the configuration update' \
    'service configuration updated (key: password)' "$fixture/stale-mutation.log"
expect_in 'a mutation explains how to apply it' \
    'restart the container to apply it' "$fixture/stale-mutation.log"
stored_password_is "$stale_home" stale-state-rotated

dry_serve "$stale_home" "$fixture/stale-start.log"
expect_in 'a server start clears stale state' 'cleared runtime state left by a previous container instance' "$fixture/stale-start.log"
if docker run --rm --entrypoint sh --mount "type=bind,src=$stale_home,dst=/home/opencode" "$image" -ec \
    'test -e /home/opencode/.local/state/opencode/service.json'; then
    echo 'Smoke check failed: a server start left stale service state in place.' >&2; exit 1
fi

run_fixture bash -ec '
    test "$(id -u)" = 31111
    test "$(id -g)" = 31112
    test "$PWD" = /workspace
    test "$HOME" = /home/opencode
    test -f /usr/share/zoneinfo/America/Chicago
    test "$(date +%Z)" = UTC
    test "$(stat -c %a "$HOME/.ssh")" = 700
    # Global agent instructions are seeded from the image copy, which stays
    # small because it is loaded into every session.
    cmp -s /usr/local/share/opencode-image/AGENTS.md "$HOME/.config/opencode/AGENTS.md"
    test "$(stat -c %a "$HOME/.config/opencode/AGENTS.md")" = 644
    test "$(wc -c < "$HOME/.config/opencode/AGENTS.md")" -le 1000
    test "$(cat "$HOME/.config/opencode-image/agents.sha256")" = "$(sha256sum < "$HOME/.config/opencode/AGENTS.md" | cut -d" " -f1)"
    test "$(opencode --version)" = "$(opencode2 --version)"
    for tool in bash git git-lfs gh ssh rsync curl wget rg fd jq fzf sqlite3 tree less zip unzip zstd \
        ip ss dig lsof strace make gcc g++ pkg-config cmake ninja python python3 pip uv uvx node npm npx; do
        command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
    done
    for tool in docker dockerd docker-compose docker-buildx; do
        if command -v "$tool" >/dev/null; then echo "Unexpected Docker tool: $tool" >&2; exit 1; fi
    done
    for dir in /usr/local/lib/docker/cli-plugins /usr/local/libexec/docker/cli-plugins \
        /usr/lib/docker/cli-plugins /usr/libexec/docker/cli-plugins "$HOME/.docker/cli-plugins"; do
        test ! -e "$dir/docker-compose"
        test ! -e "$dir/docker-buildx"
    done
    test ! -e /var/run/docker.sock
    case ":$PATH:" in *":$UV_TOOL_BIN_DIR:"*) ;; *) exit 1 ;; esac
    for helper in opencode-service-prepare opencode-remote-probe opencode-seed-agents devtool; do
        test -x "/usr/local/bin/$helper" || { echo "Missing helper: $helper" >&2; exit 1; }
    done
    # Container-local state directories belong to the runtime user, and the
    # terminal helper directory used by the app must be creatable there.
    for directory in /var/cache/opencode-image /run/opencode-image /var/tmp/opencode-image; do
        if [ -n "$(find "$directory" ! -user "$(id -u)" -print -quit 2>/dev/null)" ]; then
            echo "Unexpected owner under $directory" >&2; exit 1
        fi
    done
    mkdir -p "$XDG_CACHE_HOME/opencode/bin/opencode-pty"
    test -w "$XDG_CACHE_HOME/opencode/bin"
    # The CLI shim is what a bare `opencode` resolves to, so every context gets
    # the protection by default.
    test "$(command -v opencode)" = /opt/opencode-image/bin/opencode
    test "$(command -v opencode2)" = /opt/opencode-image/bin/opencode2
    opencode service get remote >/dev/null
    if curl -fsSL https://api.github.com/repos/anomalyco/opencode/releases/latest > "$TMPDIR/upstream.json" 2>/dev/null; then
        jq -er ".tag_name | sub(\"^v\"; \"\")" "$TMPDIR/upstream.json" | grep -Eq "^[0-9]+\.[0-9]+\.[0-9]+$"
    else
        rate=$(curl -sS -o /dev/null -w "%{http_code}" https://api.github.com/repos/anomalyco/opencode/releases/latest 2>/dev/null)
        case "$rate" in
            403|429) echo "GitHub API rate limited (HTTP $rate); skipping the online check." ;;
            *) echo "GitHub API unreachable (HTTP $rate)." >&2; exit 1 ;;
        esac
    fi
    if [ -n "${GH_TEST_TOKEN:-}" ]; then
        GH_TOKEN="$GH_TEST_TOKEN" gh api repos/anomalyco/opencode/releases/latest --jq ".tag_name" >/dev/null
    fi
    sudo -n true
    touch /workspace/owned-by-runtime-user
    git init -q /workspace/first
    git init -q /workspace/second
    for repo in first second; do
        test "$(git -C "/workspace/$repo" rev-parse --show-toplevel)" = "/workspace/$repo"
        git -C "/workspace/$repo" -c user.name=Smoke -c user.email=smoke@example.invalid \
            commit --allow-empty -qm "$repo fixture"
        printf "{\"commands\":{\"smoke-%s\":{\"template\":\"Fixture only\"}}}\n" "$repo" > "/workspace/$repo/opencode.json"
    done
    python -m venv "$TMPDIR/pip-test"
    "$TMPDIR/pip-test/bin/python" -m pip --version
    uv venv --no-python-downloads --python /usr/bin/python3 "$TMPDIR/uv-test"
    "$TMPDIR/uv-test/bin/python" -c "import sys; assert sys.version_info.major == 3"
    test "$(node --version)" = "v$OPENCODE_NODE_VERSION"
    mkdir "$TMPDIR/build-fixture"
    cd "$TMPDIR/build-fixture"
    printf "%s\n" "cmake_minimum_required(VERSION 3.20)" "project(smoke C)" \
        "find_package(OpenSSL REQUIRED)" "add_executable(smoke main.c)" \
        "target_link_libraries(smoke PRIVATE OpenSSL::Crypto)" > CMakeLists.txt
    printf "%s\n" "#include <openssl/crypto.h>" "int main(void) { return OpenSSL_version_num() == 0; }" > main.c
    cmake -S . -B build -G Ninja
    cmake --build build
    ./build/smoke
'
test "$(stat -c %u:%g "$fixture/workspace/owned-by-runtime-user")" = "$uid:$gid"
test ! -e "$fixture/home/.cache"

run_fixture sh -ec '
    output=$(ldd /usr/local/bin/opencode)
    printf "%s\n" "$output" | grep "libc.so.6"
    if printf "%s\n" "$output" | grep -q "not found"; then
        printf "%s\n" "$output" >&2
        exit 1
    fi
    test -f /usr/share/licenses/opencode/LICENSE
    for component in opencode/LICENSE gh/LICENSE uv/LICENSE-MIT uv/LICENSE-APACHE node/LICENSE; do
        test -s "/usr/share/licenses/$component" || { echo "Missing license notice: $component" >&2; exit 1; }
    done
'
version=$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$image")
upstream="ghcr.io/anomalyco/opencode:$version"
docker pull --platform linux/amd64 "$upstream"
for cmd in opencode opencode2; do
    expected=$(docker run --rm --entrypoint "$cmd" "$upstream" --version)
    actual=$(run_fixture "$cmd" --version)
    test "$expected" = "$actual"
done
docker run --rm --entrypoint sh "$upstream" -ec 'for tool in sh apk grep find tar; do command -v "$tool"; done'
run_fixture sh -ec 'for tool in sh apt-get grep find tar rg; do command -v "$tool"; done'

password=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
server=$(docker run -d --publish 127.0.0.1::4096 \
    -e "PUID=$uid" -e "PGID=$gid" -e "OPENCODE_PASSWORD=$password" \
    --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
    --mount "type=bind,src=$fixture/workspace,dst=/workspace" "$image")
address=$(docker port "$server" 4096/tcp)
request() { curl --silent --show-error --connect-timeout 1 --max-time 3 "$@"; }

wait_ready() {
    for attempt in $(seq 1 15); do
        status=$(request --user "opencode:$password" -o "$fixture/info.json" -w '%{http_code}' \
            "http://$address/api/info" 2>/dev/null) || status=failed
        if [ "$status" = 200 ] && jq -e --arg version "$version" \
            '.version == $version and (.pid | type == "number") and (.urls | type == "array")' \
            "$fixture/info.json" >/dev/null; then return 0; fi
        if [ "$(docker inspect --format '{{.State.Running}}' "$server")" != true ]; then break; fi
        sleep 1
    done
    printf 'Server readiness failed (last HTTP result: %s).\n' "$status" >&2
    docker inspect --format 'Server state: {{.State.Status}} (exit {{.State.ExitCode}})' "$server" >&2
    return 1
}

expect_denied() {
    status=$(request -o /dev/null -w '%{http_code}' "$@" "http://$address/api/info")
    case "$status" in 401|403) ;; *) echo "Unexpected unauthenticated status: $status" >&2; exit 1 ;; esac
}

phase='first readiness'
wait_ready
expect_denied
expect_denied --user opencode:wrong-test-password
# The server runs as the managed service, and the entrypoint reported it. The
# state file names the running process, so check that one process rather than
# scanning /proc for a pattern this command line itself contains.
docker exec --user "$uid:$gid" "$server" sh -ec '
    pid=$(jq -r .pid /home/opencode/.local/state/opencode/service.json)
    tr "\000" " " < "/proc/$pid/cmdline" | grep -q -- "serve --service"
' || { echo 'The server is not running in managed service mode.' >&2; exit 1; }
docker logs "$server" > "$fixture/server-first.log" 2>&1 \
    || { fail_server 'docker logs on first start'; exit 1; }
expect_in 'the first start reports the mode' 'mode=managed' "$fixture/server-first.log"
expect_in 'the first start stores the environment password' 'password: set from OPENCODE_PASSWORD' "$fixture/server-first.log"
phase='sibling projects'
for repo in first second; do
    directory="/workspace/$repo"
    request --fail --user "opencode:$password" --get --data-urlencode "location[directory]=$directory" \
        "http://$address/api/location" > "$fixture/location-$repo.json"
    jq -e --arg dir "$directory" '.directory == $dir and .project.directory == $dir' \
        "$fixture/location-$repo.json" >/dev/null
    request --fail --user "opencode:$password" --get --data-urlencode "location[directory]=$directory" \
        "http://$address/api/config" > "$fixture/config-$repo.json"
    if ! jq -e --arg path "$directory/opencode.json" --arg name "smoke-$repo" \
        'any(.[]; .path == $path and .info.commands[$name].template == "Fixture only")' \
        "$fixture/config-$repo.json" >/dev/null; then
        echo "OpenCode did not return the expected configuration for $repo." >&2
        exit 1
    fi
done
first_id=$(jq -er '.project.id' "$fixture/location-first.json")
second_id=$(jq -er '.project.id' "$fixture/location-second.json")
test "$first_id" != "$second_id" || { echo 'Sibling project IDs were not distinct.' >&2; exit 1; }
echo 'Sibling project selection and configuration passed.'

# The root exec environment excludes user tool shims; the server process includes them.
check_paths() {
    docker exec "$server" sh -ec 'case ":$PATH:" in *":$UV_TOOL_BIN_DIR:"*) exit 1 ;; esac' \
        || { echo 'Smoke check failed: a root exec saw the generated-tool directory on PATH.' >&2; return 1; }
    pid=$(jq -er '.pid' "$fixture/info.json") \
        || { echo 'Smoke check failed: the server info has no process id.' >&2; return 1; }
    docker exec --user "$uid:$gid" "$server" sh -ec '
        tr "\000" "\n" < "/proc/$1/environ" | grep -q "^PATH=.*:$UV_TOOL_BIN_DIR$"
    ' sh "$pid" \
        || { echo 'Smoke check failed: the server process PATH is missing the generated-tool directory.' >&2; return 1; }
}
check_paths || { fail_server 'path checks on first start'; exit 1; }

# Use a PTY and require the TUI to enter its alternate screen and stay alive.
phase='tui client'
tui_status=0
sleep 9 | TERM=xterm-256color timeout --kill-after=2s 8s script -qec \
    "docker exec -it --user $uid:$gid -e TERM=xterm-256color $server opencode --server http://127.0.0.1:4096 /workspace/first" \
    /dev/null > "$fixture/tui.out" 2>&1 || tui_status=$?
# `script` may require timeout's SIGKILL fallback to bring the PTY down.
if { [ "$tui_status" -ne 124 ] && [ "$tui_status" -ne 137 ]; } \
    || ! grep -Fq "$(printf '\033')[?1049h" "$fixture/tui.out"; then
    echo "OpenCode TUI did not stay on its alternate screen (status $tui_status)." >&2
    exit 1
fi

# The TUI step kills its client on the host; an exec'd client can outlive that
# kill inside the container. Report it, then clear it, so this phase measures
# the container rather than a leftover client.
phase='leftover clients'
leftover_clients=$(docker exec "$server" sh -ec "ps -eo args | grep -c '[o]pencode --server' || true")
case ${leftover_clients:-0} in 0|'') leftover_clients=0 ;; esac
if [ "${leftover_clients:-0}" != 0 ]; then
    echo "Note: clearing $leftover_clients client process(es) left by the TUI step." >&2
    docker exec "$server" sh -ec "pkill -f 'opencode --server'" || true
fi

phase='docker restart'
docker restart "$server" >/dev/null || { fail_server 'docker restart'; exit 1; }
phase='published port after restart'
address=$(docker port "$server" 4096/tcp) || { fail_server 'published port after restart'; exit 1; }
phase='readiness after restart'
wait_ready || { fail_server 'readiness after restart'; exit 1; }
phase='path checks after restart'
check_paths || { fail_server 'path checks after restart'; exit 1; }
phase='docker logs after restart'
docker logs "$server" > "$fixture/server-restart.log" 2>&1 \
    || { fail_server 'docker logs after restart'; exit 1; }
phase='password after restart'
expect_in 'an unchanged restart keeps the password' 'password: unchanged' "$fixture/server-restart.log"
echo 'smoke: in-place restart checks passed' >&2
if [ -e "$fixture/home/.cache" ]; then
    echo 'Smoke check failed: the home gained a cache directory.' >&2; exit 1
fi

# Exercise the upstream managed mode and pairing credential across a restart and
# replacement, without opting in to the public relay on a shared CI runner.
echo 'smoke: reached replacement phase' >&2
docker rm -f "$server" >/dev/null
echo 'smoke: server removed' >&2
server=
run_fixture opencode service set password "$password" >/dev/null
echo 'smoke: fixture password stored' >&2
start_managed() {
    server=$(docker run -d --publish 127.0.0.1::4096 \
        -e "PUID=$uid" -e "PGID=$gid" \
        --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
        --mount "type=bind,src=$fixture/workspace,dst=/workspace" \
        "$image" opencode serve --service --hostname 0.0.0.0 --port 4096)
    address=$(docker port "$server" 4096/tcp)
    wait_ready
}
start_managed
echo 'smoke: managed server ready' >&2
code=$(request --fail --user "opencode:$password" -X POST "http://$address/api/pair" | jq -er '.code')
echo 'smoke: pair code issued' >&2
paired=$(request --fail -H 'Accept: application/json' "http://$address/auth/connect/$code" | jq -er '.token')
echo 'smoke: pairing token redeemed' >&2
unset code
check_paired() {
    status=$(request --user "opencode:$paired" -o /dev/null -w '%{http_code}' "http://$address/api/info")
    if [ "$status" != 200 ]; then echo "Paired credential rejected (HTTP $status)." >&2; exit 1; fi
}
check_paired
echo 'smoke: restarting the managed server' >&2
docker restart "$server" >/dev/null
address=$(docker port "$server" 4096/tcp)
wait_ready
echo 'smoke: restart ready' >&2
check_paired
docker rm -f "$server" >/dev/null
server=
start_managed
check_paired

# The TZ environment variable is honored by the image (tzdata installed).
zone=$(docker run --rm -e "PUID=$uid" -e "PGID=$gid" -e TZ=America/Chicago \
    --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
    --mount "type=bind,src=$fixture/workspace,dst=/workspace" "$image" date +%Z)
case "$zone" in CST|CDT) ;; *) echo "TZ was not honored: $zone" >&2; exit 1 ;; esac

# Do not dump raw server logs or response bodies with secrets.
