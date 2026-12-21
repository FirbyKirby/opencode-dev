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

if docker run --rm "$image" true > "$fixture/missing-mount" 2>&1; then
    echo 'Startup unexpectedly accepted a missing home mount.' >&2; exit 1
fi
grep -q 'Mount /home/opencode' "$fixture/missing-mount"
if docker run --rm --mount "type=bind,src=$fixture/home,dst=/home/opencode" "$image" true > "$fixture/missing-workspace" 2>&1; then
    echo 'Startup unexpectedly accepted a missing workspace mount.' >&2; exit 1
fi
grep -q 'Mount /workspace' "$fixture/missing-workspace"
if run_fixture opencode serve > "$fixture/missing-password" 2>&1; then
    echo 'Startup unexpectedly accepted a missing server password.' >&2; exit 1
fi
grep -q 'Set OPENCODE_PASSWORD' "$fixture/missing-password"

run_fixture bash -ec '
    test "$(id -u)" = 31111
    test "$(id -g)" = 31112
    test "$PWD" = /home/opencode
    test "$(stat -c %a "$HOME/.ssh")" = 700
    test "$(opencode --version)" = "$(opencode2 --version)"
    for tool in bash git git-lfs gh ssh rsync curl wget rg fd jq fzf sqlite3 tree less zip unzip zstd \
        ip ss dig lsof strace make gcc g++ pkg-config cmake ninja python python3 pip uv uvx node npm npx; do
        command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
    done
    ! command -v docker
    sudo -n true
    touch /workspace/owned-by-runtime-user
    git init -q /workspace/first
    git init -q /workspace/second
    for repo in first second; do
        test "$(git -C "/workspace/$repo" rev-parse --show-toplevel)" = "/workspace/$repo"
    done
    python -m venv "$TMPDIR/pip-test"
    "$TMPDIR/pip-test/bin/python" -m pip --version
    uv venv --no-python-downloads --python /usr/bin/python3 "$TMPDIR/uv-test"
    "$TMPDIR/uv-test/bin/python" -c "import sys; assert sys.version_info.major == 3"
    node -e "if (Number(process.versions.node.split(\".\")[0]) !== 24) process.exit(1)"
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

password=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
server=$(docker run -d --publish 127.0.0.1::4096 \
    -e "PUID=$uid" -e "PGID=$gid" -e "OPENCODE_PASSWORD=$password" \
    --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
    --mount "type=bind,src=$fixture/workspace,dst=/workspace" "$image")
address=$(docker port "$server" 4096/tcp)
ready=no
for attempt in $(seq 1 45); do
    if curl -fsS --user "opencode:$password" "http://$address/api/info" >/dev/null 2>&1; then
        ready=yes
        break
    fi
    if [ "$(docker inspect --format '{{.State.Running}}' "$server")" != true ]; then break; fi
    sleep 1
done
if [ "$ready" != yes ]; then
    docker inspect --format 'Server state: {{.State.Status}} (exit {{.State.ExitCode}})' "$server" >&2
    exit 1
fi
unauthenticated=$(curl -sS -o /dev/null -w '%{http_code}' "http://$address/api/info")
case "$unauthenticated" in 401|403) ;; *) echo "Unexpected unauthenticated status: $unauthenticated" >&2; exit 1 ;; esac
# Do not dump server logs: OpenCode can print the startup password.
