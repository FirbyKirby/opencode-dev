#!/bin/sh
# One-shot check that an enabled remote pairing tunnel is really reachable.
#
# Runs in the background while the server starts, and may also be run by hand
# later ("opencode-remote-probe"). It stays quiet unless remote pairing is
# enabled and a tunnel identity exists, polls until the tunnel is demonstrably
# up, never blocks or fails startup, and never prints a route, a hostname, or
# a credential.
set -eu

say() { printf 'OpenCode container: %s\n' "$*" >&2; }

config=$HOME/.config/opencode/service.json
[ -f "$config" ] || exit 0
jq -e '.remote' "$config" >/dev/null 2>&1 || exit 0
find "$HOME/.local/share/opentunnel" -maxdepth 2 -name 'tunnel.json' -print -quit 2>/dev/null | grep -q . || exit 0

# The entrypoint keeps these in sync; fall back to the stored password.
password=${OPENCODE_PASSWORD:-}
if [ -z "$password" ]; then
    password=$(jq -r '.password // "" | tostring' "$config" 2>/dev/null || printf '')
fi
[ -n "$password" ] || { say 'remote tunnel: enabled, but no password is available for the readiness check'; exit 0; }

# The server's own listen address, from the command line it was started with.
host=127.0.0.1
port=4096
expect=''
for arg in "$@"; do
    if [ -n "$expect" ]; then
        case "$expect" in
            host) host=$arg ;;
            port) port=$arg ;;
        esac
        expect=''
        continue
    fi
    case "$arg" in
        --hostname) expect=host ;;
        --hostname=*) host=${arg#--hostname=} ;;
        --port) expect=port ;;
        --port=*) port=${arg#--port=} ;;
    esac
done
case "$host" in 0.0.0.0|::) host=127.0.0.1 ;; esac

body=$(mktemp "${TMPDIR:-/tmp}/opencode-remote-probe.XXXXXX")
cleanup() { rm -f -- "$body"; }
trap cleanup EXIT

# A relay is an https address the server advertises for itself; anything else
# in its address list is a local address.
relay_of() {
    jq -r '
        [.urls[]?
         | select(startswith("https://"))
         | (try (capture("^https://(?<h>[^/:]+)").h) catch "") as $h
         | select(($h | test("^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$")) and ($h | test("[A-Za-z]")))
        ] | first // ""' "$body" 2>/dev/null || printf ''
}

local_url="http://$host:$port/api/info"
relay_seen=no
last_code=000
attempt=0
while [ "$attempt" -lt 45 ]; do
    attempt=$((attempt + 1))
    status=$(curl --silent --output "$body" --write-out '%{http_code}' --max-time 5 \
        --user "opencode:$password" "$local_url" 2>/dev/null || printf '000')
    if [ "$status" = 200 ]; then
        relay=$(relay_of)
        if [ -n "$relay" ]; then
            relay_seen=yes
            last_code=$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 5 \
                "$relay/api/info" 2>/dev/null || printf '000')
            case "$last_code" in
                401|403)
                    say 'remote tunnel: connected (relay reachable; unauthenticated requests are rejected)'
                    exit 0
                    ;;
            esac
        fi
    fi
    sleep 2
done

window=$((attempt * 2))
if [ "$relay_seen" = yes ]; then
    say "remote tunnel: relay address reported but not serving within ${window}s (last unauthenticated HTTP $last_code)"
else
    say "remote tunnel: enabled, but the server reported no relay address within ${window}s"
fi
