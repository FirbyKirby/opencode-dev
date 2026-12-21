#!/bin/sh
set -eu

image=${1:?Pass the image tag to test}
fixture=$(mktemp -d)
server=
cleanup() {
    if [ -n "$server" ]; then docker rm -f "$server" >/dev/null || true; fi
    sudo rm -rf -- "$fixture"
}
trap cleanup EXIT

uid=$(id -u)
gid=$(id -g)
mkdir -m 0700 "$fixture/home" "$fixture/workspace"

run() {
    docker run --rm -e "PUID=$uid" -e "PGID=$gid" \
        --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
        --mount "type=bind,src=$fixture/workspace,dst=/workspace" "$image" "$@"
}

# 1. Native headers, Python C extension, uv project + uvx, and Node native addon.
# Runs without installing OS packages or enabling optional SDKs.
run bash -ec '
    # Common native headers: OpenSSL, zlib, libffi
    mkdir "$TMPDIR/headers"
    cat > "$TMPDIR/headers/check.c" <<'\''EOF'\''
#include <ffi.h>
#include <openssl/crypto.h>
#include <zlib.h>
int main(void) {
    return (OpenSSL_version_num() == 0) || (zlibVersion() == NULL) || (ffi_type_sint.size == 0);
}
EOF
    gcc "$TMPDIR/headers/check.c" -o "$TMPDIR/headers/check" $(pkg-config --cflags --libs libcrypto zlib libffi)
    "$TMPDIR/headers/check"

    # Minimal Python C extension built against python3-dev in a venv
    mkdir "$TMPDIR/pyext"
    cat > "$TMPDIR/pyext/smokeext.c" <<'\''EOF'\''
#define PY_SSIZE_T_CLEAN
#include <Python.h>
static PyObject *answer(PyObject *self, PyObject *args) { return PyLong_FromLong(42); }
static PyMethodDef methods[] = {{"answer", answer, METH_NOARGS, NULL}, {NULL, NULL, 0, NULL}};
static struct PyModuleDef module = {PyModuleDef_HEAD_INIT, "smokeext", NULL, -1, methods};
PyMODINIT_FUNC PyInit_smokeext(void) { return PyModule_Create(&module); }
EOF
    gcc -shared -fPIC $(python3-config --includes) "$TMPDIR/pyext/smokeext.c" \
        -o "$TMPDIR/pyext/smokeext$(python3-config --extension-suffix)"
    python -m venv "$TMPDIR/pyext/venv"
    PYTHONPATH="$TMPDIR/pyext" "$TMPDIR/pyext/venv/bin/python" -c "import smokeext; assert smokeext.answer() == 42"

    # Real uv project and uvx tool run
    mkdir -p /workspace/uv-proj
    cd /workspace/uv-proj
    uv init --no-readme --python /usr/bin/python3 --quiet
    uv run --no-python-downloads python -c "import sys; assert sys.version_info.major == 3"
    uvx ruff --version

    # Node native addon built with node-gyp using shipped Node/npm/g++/make/python
    mkdir "$TMPDIR/node-addon"
    cd "$TMPDIR/node-addon"
    cat > binding.gyp <<'\''EOF'\''
{"targets": [{"target_name": "addon", "sources": ["addon.cc"]}]}
EOF
    cat > addon.cc <<'\''EOF'\''
#include <node_api.h>
static napi_value Answer(napi_env env, napi_callback_info info) {
    napi_value result;
    napi_create_int32(env, 42, &result);
    return result;
}
static napi_value Init(napi_env env, napi_value exports) {
    napi_value fn;
    napi_create_function(env, nullptr, 0, Answer, nullptr, &fn);
    napi_set_named_property(env, exports, "answer", fn);
    return exports;
}
NAPI_MODULE(NODE_GYP_MODULE_NAME, Init)
EOF
    npm_config_yes=true npx node-gyp rebuild --devdir="$XDG_CACHE_HOME/node-gyp"
    node -e "const a = require(\"./build/Release/addon.node\"); if (a.answer() !== 42) process.exit(1);"

    # Persistent home remains free of generated tool caches
    test ! -e "$HOME/.cache"
    test ! -e "$HOME/.npm"
'

# 2. Sibling repos, local Git round trip, and SSH key persistence across recreation.
run bash -ec '
    ssh-keygen -q -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519"
    printf "Host example.invalid\n  IdentityFile ~/.ssh/id_ed25519\n" > "$HOME/.ssh/config"
    chmod 0600 "$HOME/.ssh/config"

    git init -q --bare /workspace/origin.git
    git clone -q /workspace/origin.git /workspace/alpha
    git -C /workspace/alpha config user.name "Workflow Test"
    git -C /workspace/alpha config user.email "workflow@example.invalid"
    printf "{\"commands\":{\"alpha-only\":{\"template\":\"Alpha\"}}}\n" > /workspace/alpha/opencode.json
    git -C /workspace/alpha add opencode.json
    git -C /workspace/alpha commit -qm "alpha initial"
    git -C /workspace/alpha push -q -u origin HEAD

    git init -q /workspace/beta
    git -C /workspace/beta config user.name "Workflow Test"
    git -C /workspace/beta config user.email "workflow@example.invalid"
    printf "{\"commands\":{\"beta-only\":{\"template\":\"Beta\"}}}\n" > /workspace/beta/opencode.json
    printf "cross-project-fixture\n" > /workspace/beta/shared.txt
    git -C /workspace/beta add opencode.json shared.txt
    git -C /workspace/beta commit -qm "beta initial"
'

# Verify Git history and SSH credentials survive container recreation.
run bash -ec '
    test "$(stat -c %a "$HOME/.ssh")" = 700
    test "$(stat -c %a "$HOME/.ssh/id_ed25519")" = 600
    test "$(stat -c %a "$HOME/.ssh/config")" = 600
    git -C /workspace/alpha fetch -q
    printf "second\n" > /workspace/alpha/second.txt
    git -C /workspace/alpha add second.txt
    git -C /workspace/alpha commit -qm "alpha second"
    git -C /workspace/alpha push -q
'

# 3. Cross-project read, OpenCode state continuity, backup, recreation, and rollback.
password=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
request() { curl --silent --show-error --connect-timeout 1 --max-time 5 "$@"; }

start_server() {
    server=$(docker run -d --publish 127.0.0.1::4096 \
        -e "PUID=$uid" -e "PGID=$gid" -e "OPENCODE_PASSWORD=$password" \
        --mount "type=bind,src=$fixture/home,dst=/home/opencode" \
        --mount "type=bind,src=$fixture/workspace,dst=/workspace" "$image")
    address=$(docker port "$server" 4096/tcp)
    for attempt in $(seq 1 20); do
        status=$(request --user "opencode:$password" -o /dev/null -w '%{http_code}' \
            "http://$address/api/info" 2>/dev/null) || status=failed
        if [ "$status" = 200 ]; then return 0; fi
        if [ "$(docker inspect --format '{{.State.Running}}' "$server")" != true ]; then break; fi
        sleep 1
    done
    echo "Server failed to become ready (last HTTP: $status)." >&2
    return 1
}

stop_server() {
    docker rm -f "$server" >/dev/null
    server=
}

start_server

# Distinct sibling projects + intentional cross-project read via /api/fs/list
alpha_id=$(request --fail --user "opencode:$password" --get \
    --data-urlencode "location[directory]=/workspace/alpha" \
    "http://$address/api/location" | jq -er '.project.id')
beta_id=$(request --fail --user "opencode:$password" --get \
    --data-urlencode "location[directory]=/workspace/beta" \
    "http://$address/api/location" | jq -er '.project.id')
test "$alpha_id" != "$beta_id"
request --fail --user "opencode:$password" --get \
    --data-urlencode "location[directory]=/workspace/alpha" \
    --data-urlencode "path=/workspace/beta" \
    "http://$address/api/fs/list" | jq -e 'any(.data[]; .type == "file" and (.path | endswith("beta/shared.txt")))' >/dev/null
echo 'Sibling project separation and intentional cross-project listing passed.'

# Create a baseline session, stop cleanly, and back up /home/opencode
session1=$(request --fail --user "opencode:$password" -X POST \
    -H 'Content-Type: application/json' \
    -d '{"title":"Baseline session","location":{"directory":"/workspace/alpha"}}' \
    "http://$address/api/session" | jq -er '.data.id')
stop_server
tar -czf "$fixture/home-backup.tar.gz" -C "$fixture/home" .

# Recreate container, verify baseline session persists, then create a post-backup session
start_server
request --fail --user "opencode:$password" "http://$address/api/session/$session1" \
    | jq -e --arg id "$session1" '.data.id == $id and .data.title == "Baseline session"' >/dev/null
session2=$(request --fail --user "opencode:$password" -X POST \
    -H 'Content-Type: application/json' \
    -d '{"title":"Post-backup session","location":{"directory":"/workspace/alpha"}}' \
    "http://$address/api/session" | jq -er '.data.id')
stop_server

# Simulate rollback by restoring the backup into a clean home directory
rm -rf "$fixture/home"
mkdir -m 0700 "$fixture/home"
tar -xzf "$fixture/home-backup.tar.gz" -C "$fixture/home"

start_server
request --fail --user "opencode:$password" "http://$address/api/session/$session1" \
    | jq -e --arg id "$session1" '.data.id == $id and .data.title == "Baseline session"' >/dev/null
post_status=$(request --user "opencode:$password" -o /dev/null -w '%{http_code}' \
    "http://$address/api/session/$session2")
test "$post_status" = 404
stop_server
test ! -e "$fixture/home/.cache"
echo 'Native builds, Python C ext, uv/uvx, Node addon, cross-project read, and backup/rollback passed.'
