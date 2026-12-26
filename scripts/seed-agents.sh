#!/bin/sh
# Seed or refresh the global OpenCode instructions from the image copy.
#
# The destination is replaced only while it is still the copy this image wrote:
# the SHA-256 recorded in the sidecar stamp must match its current content.
# A modified, emptied, hand-written, or non-regular destination is preserved,
# so every failure or edge case resolves to "leave the user's file alone".
# Deleting the destination resumes managed updates on the next start.
#
# Usage: opencode-seed-agents [source] [destination] [stamp]
set -eu
umask 077

source_file=${1:-/usr/local/share/opencode-image/AGENTS.md}
destination=${2:-/home/opencode/.config/opencode/AGENTS.md}
stamp=${3:-/home/opencode/.config/opencode-image/agents.sha256}

note() { printf 'opencode-seed-agents: %s\n' "$*" >&2; }

digest() { sha256sum < "$1" | cut -d' ' -f1; }

is_digest() {
    case $1 in
        '' | *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 64 ]
}

temporary=
cleanup() { [ -z "$temporary" ] || rm -f -- "$temporary"; }
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Replace a file atomically through a temporary file in the same directory, so
# a crash cannot leave a partially written destination behind.
install_file() {
    mkdir -p -m 0700 "$(dirname -- "$2")"
    temporary=$(mktemp "$2.XXXXXX")
    cp -- "$1" "$temporary"
    chmod "$3" "$temporary"
    mv -f -- "$temporary" "$2"
    temporary=
}

write_stamp() {
    mkdir -p -m 0700 "$(dirname -- "$stamp")"
    temporary=$(mktemp "$stamp.XXXXXX")
    printf '%s\n' "$1" > "$temporary"
    chmod 0600 "$temporary"
    mv -f -- "$temporary" "$stamp"
    temporary=
}

if [ "$(id -u)" -eq 0 ]; then
    note 'run as the runtime user, not root'
    exit 1
fi

if [ ! -f "$source_file" ]; then
    note "no image copy at $source_file; leaving $destination untouched"
    exit 0
fi

# Never follow or replace anything that is not a plain file the user owns.
if [ -L "$destination" ] || { [ -e "$destination" ] && [ ! -f "$destination" ]; }; then
    note "keeping non-regular $destination"
    exit 0
fi

wanted=$(digest "$source_file")

if [ ! -e "$destination" ]; then
    install_file "$source_file" "$destination" 0644
    write_stamp "$wanted"
    note "seeded $destination"
    exit 0
fi

recorded=
if [ -f "$stamp" ] && [ ! -L "$stamp" ]; then
    { read -r recorded < "$stamp"; } 2>/dev/null || recorded=
fi

if is_digest "$recorded" && [ "$(digest "$destination")" = "$recorded" ]; then
    if [ "$wanted" = "$recorded" ]; then
        exit 0
    fi
    install_file "$source_file" "$destination" 0644
    write_stamp "$wanted"
    note "refreshed $destination from the image"
    exit 0
fi

note "keeping $destination; it is not the image-managed copy"
exit 0
