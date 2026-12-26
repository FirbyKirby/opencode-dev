#!/bin/sh
set -eu

# Initialization runs as root, including on restarts. Only use trusted paths.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
runtime_path="/opt/node/bin:/usr/local/bin:$PATH:$UV_TOOL_BIN_DIR"

fail() { printf 'OpenCode container: %s\n' "$*" >&2; exit 1; }
note() { printf 'OpenCode container: %s\n' "$*" >&2; }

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

# This image serves OpenCode's managed service only: it is the mode that keeps
# a remote pairing tunnel connected across restarts and recreation. Any
# `opencode serve` command becomes --service; the stdio transport has no
# managed equivalent and is refused.
is_serve=no
listen_host=0.0.0.0
listen_port=4096
if [ "$#" -ge 2 ] && { [ "$1" = opencode ] || [ "$1" = opencode2 ]; } && [ "$2" = serve ]; then
    is_serve=yes
    has_service=no
    has_stdio=no
    for arg in "$@"; do
        case "$arg" in
            --service) has_service=yes ;;
            --stdio) has_stdio=yes ;;
        esac
    done
    [ "$has_stdio" = no ] || fail 'This image runs OpenCode in managed service mode; the stdio transport is not supported.'
    if [ "$has_service" = no ]; then
        shift 2
        set -- opencode serve --service "$@"
    fi
    expect=''
    for arg in "$@"; do
        if [ -n "$expect" ]; then
            case "$expect" in
                host) listen_host=$arg ;;
                port) listen_port=$arg ;;
            esac
            expect=''
            continue
        fi
        case "$arg" in
            --hostname) expect=host ;;
            --hostname=*) listen_host=${arg#--hostname=} ;;
            --port) expect=port ;;
            --port=*) listen_port=${arg#--port=} ;;
        esac
    done
    note "mode=managed; listening on $listen_host:$listen_port; running as $uid:$gid"
fi

# Mutating service commands act on the pid recorded in the persisted state.
# Here that state belongs to a previous container instance, and the running
# server is this container's main process, so those commands must never see it.
service_mutation=no
if [ "$#" -ge 3 ] && { [ "$1" = opencode ] || [ "$1" = opencode2 ]; } && [ "$2" = service ]; then
    case "$3" in
        set|unset|stop|restart) service_mutation=yes ;;
    esac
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
    || note 'could not update the global agent instructions; continuing.'
cd /workspace 2>/dev/null || cd /home/opencode || fail 'Neither /workspace nor /home/opencode is usable.'

if [ "$is_serve" = yes ]; then
    # The persisted state names the server process of a previous container
    # instance, and OpenCode's service commands signal that pid. In a new
    # container that pid is some unrelated process, so remove it before
    # anything can act on it; the server writes fresh state when it starts.
    state_file=${XDG_STATE_HOME:-/home/opencode/.local/state}/opencode/service.json
    if [ -e "$state_file" ] || [ -L "$state_file" ]; then
        rm -f -- "$state_file" \
            || fail "Could not remove the stale service state at $state_file."
        note 'service state: cleared runtime state left by a previous container instance'
    fi
    # Validate the persisted service configuration and keep its password in
    # sync with OPENCODE_PASSWORD before the server starts. A failure here is
    # fatal and says what to do about it.
    gosu opencode /usr/bin/env "PATH=$runtime_path" /usr/local/bin/opencode-service-prepare \
        || fail 'Managed service preparation failed; see the message above.'
fi

case "${OPENCODE_SKIP_TOOL_SYNC:-0}" in
    0) gosu opencode /usr/bin/env "PATH=$runtime_path" /usr/local/bin/devtool sync --if-changed \
        || fail 'Tool restoration failed. Set OPENCODE_SKIP_TOOL_SYNC=1 to start in recovery mode.'
       note 'tools: manifest verified (/home/opencode/.config/opencode-image/tools.json)' ;;
    1) note 'tools: manifest skipped (recovery mode)' ;;
    *) fail 'OPENCODE_SKIP_TOOL_SYNC must be 0 or 1.' ;;
esac

# Keeps remote pairing honest: reports once whether an enabled tunnel came up.
# Runs in the background, stays quiet when remote pairing is disabled, and can
# never fail startup.
if [ "$is_serve" = yes ]; then
    gosu opencode /usr/bin/env "PATH=$runtime_path" /usr/local/bin/opencode-remote-probe "$@" &
fi
if [ "$service_mutation" = yes ]; then
    # Write configuration only: an empty state directory keeps these commands
    # from signalling any pid. The change takes effect at the next start, so
    # recreate the container to apply it.
    rm -rf /run/opencode-image/service-state
    install -d -m 0700 -o "$uid" -g "$gid" /run/opencode-image/service-state
    note "service: '$3' writes configuration only and cannot affect the running server; recreate the container to apply it"
    exec gosu opencode /usr/bin/env "PATH=$runtime_path" \
        XDG_STATE_HOME=/run/opencode-image/service-state "$@"
fi
exec gosu opencode /usr/bin/env "PATH=$runtime_path" "$@"
