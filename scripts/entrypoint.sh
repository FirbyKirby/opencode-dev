#!/bin/sh
set -eu

# Initialization runs as root, including on restarts. Only use trusted paths.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

fail() { printf 'OpenCode container: %s\n' "$*" >&2; exit 1; }

uid=${PUID:-1000}
gid=${PGID:-1000}
for id_value in "$uid" "$gid"; do
    case "$id_value" in ''|0*|*[!0-9]*) fail 'PUID and PGID must be positive integers without leading zeros.' ;; esac
    [ "$id_value" -le 2147483647 ] 2>/dev/null || fail 'PUID and PGID are out of range.'
done

for target in /home/opencode /workspace; do
    mountpoint -q -- "$target" || fail "Mount $target as a separate writable volume."
done
[ "$(stat -c '%d:%i' /home/opencode)" != "$(stat -c '%d:%i' /workspace)" ] \
    || fail 'Mount distinct host directories at /home/opencode and /workspace.'

if [ "$#" -ge 2 ] && { [ "$1" = opencode ] || [ "$1" = opencode2 ]; } && [ "$2" = serve ]; then
    managed=no
    for arg in "$@"; do
        if [ "$arg" = --service ]; then managed=yes; fi
    done
    # Upstream's managed mode uses its own persisted service credential.
    if [ "$managed" = no ]; then
        [ -n "${OPENCODE_PASSWORD:-}" ] || fail 'Set OPENCODE_PASSWORD before starting the server.'
    fi
fi

uid_owner=$(getent passwd "$uid" | cut -d: -f1)
[ -z "$uid_owner" ] || [ "$uid_owner" = opencode ] || fail "PUID $uid belongs to $uid_owner in this image."

if ! getent group "$gid" >/dev/null; then
    groupadd --gid "$gid" "opencode-gid-$gid"
fi

if [ "$(id -u opencode)" != "$uid" ] || [ "$(id -g opencode)" != "$gid" ]; then
    # usermod can update ownership under the passwd home. Point it at a
    # container-local directory during the change, never the mounted home.
    account_home=$(mktemp -d /run/opencode-account.XXXXXX)
    usermod --home "$account_home" opencode
    usermod --uid "$uid" --gid "$gid" opencode
    usermod --home /home/opencode opencode
    rmdir "$account_home"
fi

# Exact, image-owned directories only. Never chown files under either mount.
install -d -m 0700 -o "$uid" -g "$gid" \
    /var/cache/opencode-image /run/opencode-image /var/tmp/opencode-image \
    /var/lib/opencode-image/bin /var/lib/opencode-image/uv-tools /var/lib/opencode-image/uv-python \
    /var/lib/opencode-image/manifest /var/lib/opencode-image/go /var/lib/opencode-image/cargo \
    /var/lib/opencode-image/rustup

for target in /home/opencode /workspace; do
    gosu opencode test -w "$target" && gosu opencode test -x "$target" \
        || fail "$target is not writable and searchable by $uid:$gid. Check the host mount's ownership and permissions."
done

gosu opencode sh -eu -c 'umask 077; mkdir -p "$HOME/.config" "$HOME/.local/share" "$HOME/.local/state" "$HOME/.ssh"'
# Seed the global agent instructions on first boot and refresh them only while
# they are still the image-managed copy. Guidance text must never block startup.
gosu opencode /usr/local/bin/opencode-seed-agents \
    || printf 'OpenCode container: could not update the global agent instructions; continuing.\n' >&2
cd /workspace 2>/dev/null || cd /home/opencode || fail 'Neither /workspace nor /home/opencode is usable.'
runtime_path="/opt/node/bin:/usr/local/bin:$PATH:$UV_TOOL_BIN_DIR"
case "${OPENCODE_SKIP_TOOL_SYNC:-0}" in
    0) gosu opencode /usr/bin/env "PATH=$runtime_path" /usr/local/bin/devtool sync --if-changed \
        || fail 'Tool restoration failed. Set OPENCODE_SKIP_TOOL_SYNC=1 to start in recovery mode.' ;;
    1) printf '%s\n' 'OpenCode container: skipping manifest restoration (recovery mode).' >&2 ;;
    *) fail 'OPENCODE_SKIP_TOOL_SYNC must be 0 or 1.' ;;
esac
exec gosu opencode /usr/bin/env "PATH=$runtime_path" "$@"
