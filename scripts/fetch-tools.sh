#!/bin/sh
set -eu

opencode_version=$1
gh_version=$2
uv_version=$3
node_version=$4
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
mkdir -p /out/bin /out/node opencode gh uv

fetch() {
    curl --fail --silent --show-error --location --retry 3 --proto '=https' --output "$2" "$1"
}

verify() {
    awk -v file="$1" '$2 == file || $2 == "*" file { print $1 "  " file; count++ } END { if (count != 1) exit 1 }' "$2" > check.sha256
    sha256sum -c check.sha256
}

# Copy any license files included in an upstream release so the redistributed
# binary keeps its required copyright/permission notices. Vendored texts live
# under LICENSES/ and are copied into the downloads stage under /in/licenses.
collect_licenses() {
    name=$1
    shift
    mkdir -p "/out/licenses/$name"
    count=0
    for source in "$@"; do
        [ -e "$source" ] || continue
        find "$source" -maxdepth 2 \( -iname 'LICENSE*' -o -iname 'COPYING*' \) -type f -print 2>/dev/null | while read -r file; do
            case "$file" in *CHANGELOG*|*README*) continue ;; esac
            destination="/out/licenses/$name/$(basename "$file")"
            [ -e "$destination" ] && { echo "License name collision in $name for $(basename "$file")." >&2; exit 1; }
            install -D -m 0644 "$file" "$destination"
            printf '%s\n' "$destination"
        done | { while read -r installed; do count=$((count + 1)); done; test "$count" -gt 0; } \
            || { echo "No license file collected for $name." >&2; exit 1; }
    done
}

archive=opencode-linux-x64-baseline.tar.gz
base="https://github.com/anomalyco/opencode/releases/download/v$opencode_version"
fetch "$base/$archive" "$archive"
fetch "$base/SHA256SUMS" opencode.sums
verify "$archive" opencode.sums
tar -xzf "$archive" --no-same-owner -C opencode -- opencode
[ ! -L opencode/opencode ] && [ -f opencode/opencode ] && [ -x opencode/opencode ] \
    || { echo 'OpenCode archive member is not a regular executable.' >&2; exit 1; }
install -m 0755 opencode/opencode /out/bin/opencode
collect_licenses opencode /in/licenses/opencode opencode

stem="gh_${gh_version}_linux_amd64"
archive="$stem.tar.gz"
base="https://github.com/cli/cli/releases/download/v$gh_version"
fetch "$base/$archive" "$archive"
fetch "$base/gh_${gh_version}_checksums.txt" gh.sums
verify "$archive" gh.sums
tar -xzf "$archive" -C gh
install -m 0755 "gh/$stem/bin/gh" /out/bin/gh
collect_licenses gh gh

stem=uv-x86_64-unknown-linux-gnu
archive="$stem.tar.gz"
base="https://github.com/astral-sh/uv/releases/download/$uv_version"
fetch "$base/$archive" "$archive"
fetch "$base/$archive.sha256" uv.sums
# The upstream file is specific to this asset; bind its digest to our filename.
awk -v file="$archive" 'NR == 1 { print $1 "  " file } END { if (NR != 1) exit 1 }' uv.sums > check.sha256
sha256sum -c check.sha256
tar -xzf "$archive" -C uv
install -m 0755 "uv/$stem/uv" "uv/$stem/uvx" /out/bin/
collect_licenses uv /in/licenses/uv uv

archive="node-v$node_version-linux-x64.tar.xz"
base="https://nodejs.org/dist/v$node_version"
fetch "$base/$archive" "$archive"
fetch "$base/SHASUMS256.txt" node.sums
verify "$archive" node.sums
tar -xJf "$archive" --strip-components=1 --no-same-owner -C /out/node
collect_licenses node /out/node
