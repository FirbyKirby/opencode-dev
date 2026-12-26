#!/bin/sh
# Prepare OpenCode's managed service before it starts.
#
# Validates the persisted service configuration with upstream's own parser,
# keeps its password in sync with OPENCODE_PASSWORD, and reports status.
# It never prints a password, a route, or any other secret.
set -eu
umask 077

say() { printf 'OpenCode container: %s\n' "$*" >&2; }
die() { say "$*"; exit 1; }

# Through the shim: its `service set` writes configuration without touching any pid.
opencode=/opt/opencode-image/bin/opencode
config=$HOME/.config/opencode/service.json
identity_dir=$HOME/.local/share/opentunnel
tunnel_hint='Move it aside or delete it and recreate the container; OpenCode regenerates the file and takes the password from OPENCODE_PASSWORD when that variable is set.'
temporary=

cleanup() { [ -z "$temporary" ] || rm -f -- "$temporary"; }
trap cleanup EXIT

# Validation: never reimplement upstream's schema here. Ask its parser, and
# classify the failure without echoing its output (which can contain secrets).
exists=no
if [ -L "$config" ] || [ -e "$config" ]; then
    exists=yes
    [ ! -L "$config" ] || die "$config is a symbolic link. $tunnel_hint"
    [ -f "$config" ] || die "$config is not a regular file. $tunnel_hint"
    [ -r "$config" ] || die "$config cannot be read by the container user. Restore mode 0600 and its ownership, or remove it. $tunnel_hint"
    temporary=$(mktemp "${TMPDIR:-/tmp}/opencode-service-prepare.XXXXXX")
    if ! "$opencode" service get password >/dev/null 2>"$temporary"; then
        reason=''
        if grep -q 'Expected a valid JSON' "$temporary"; then reason='it is not valid JSON'
        elif grep -q 'Expected object' "$temporary"; then reason='it is not a JSON object'
        elif grep -qE 'Expected (string|number|boolean|array)' "$temporary"; then reason='a value has the wrong type'
        elif grep -q 'PermissionDenied' "$temporary"; then reason='it cannot be read by the container user'
        elif grep -q 'BadResource' "$temporary"; then reason='it is not a regular file'
        elif grep -q 'ServiceConfig.InvalidError' "$temporary"; then reason="OpenCode's service-configuration parser rejected it"
        fi
        if [ -n "$reason" ]; then
            die "$config is not usable: $reason. $tunnel_hint"
        fi
        say "$config could not be validated by OpenCode; continuing so that OpenCode itself can report any problem."
    fi
fi

# Password: OpenCode's managed mode ignores OPENCODE_PASSWORD, so the stored
# service password is the one that authenticates. Sync it only when it differs,
# because replacing it signs every paired client out.
stored=''
if [ "$exists" = yes ]; then
    stored=$(jq -r '.password // "" | tostring' "$config" 2>/dev/null || printf '')
fi
created=no
if [ -n "${OPENCODE_PASSWORD:-}" ]; then
    if [ -n "$stored" ] && [ "$stored" = "$OPENCODE_PASSWORD" ]; then
        say 'password: unchanged (already matches OPENCODE_PASSWORD)'
    else
        "$opencode" service set password "$OPENCODE_PASSWORD" >/dev/null 2>&1 \
            || die 'could not store OPENCODE_PASSWORD as the managed service password.'
        created=yes
        if [ -n "$stored" ]; then
            say 'password: replaced from OPENCODE_PASSWORD (paired clients must sign in again)'
        else
            say 'password: set from OPENCODE_PASSWORD'
        fi
    fi
elif [ -n "$stored" ]; then
    say 'password: using the stored service password (OPENCODE_PASSWORD is not set)'
else
    say "password: OpenCode will generate one; read it in $config, or set OPENCODE_PASSWORD and recreate the container"
fi

# Status, after the configuration may have been created or normalised.
if [ "$exists" = yes ]; then
    say "service configuration: reused ($config)"
elif [ "$created" = yes ]; then
    say "service configuration: created ($config)"
else
    say "service configuration: none stored; OpenCode creates $config"
fi

remote='disabled'
if [ -f "$config" ] && jq -e '.remote' "$config" >/dev/null 2>&1; then
    if find "$identity_dir" -maxdepth 2 -name 'tunnel.json' -print -quit 2>/dev/null | grep -q .; then
        remote='enabled, tunnel identity present'
    else
        remote='enabled, no tunnel identity yet (run "opencode pair --remote")'
    fi
fi
say "remote pairing: $remote"
