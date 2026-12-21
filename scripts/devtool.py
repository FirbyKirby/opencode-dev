#!/usr/bin/python3 -I
"""Install and restore explicit, user-owned tool selections."""

import argparse
import fcntl
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

HOME = Path('/home/opencode')
MANIFEST = HOME / '.config/opencode-image/tools.json'
STATE = Path('/var/lib/opencode-image/manifest')
STAMP = STATE / 'synced'
IDENTITY = Path('/var/lib/opencode-image/build-id')
APT = ('/usr/bin/sudo', '-n', '/usr/bin/env', '-i', 'PATH=/usr/sbin:/usr/bin:/sbin:/bin',
       'DEBIAN_FRONTEND=noninteractive', '/usr/bin/apt-get')
RECIPES = {
    'go': ('golang-go',),
    'rust': ('rustup',),
    'tauri': ('rustup', 'libwebkit2gtk-4.1-dev', 'libxdo-dev', 'libayatana-appindicator3-dev', 'librsvg2-dev'),
}
KINDS = ('apt', 'uv-tool', 'recipe')
LIMIT = 65536


class Invalid(ValueError):
    pass


def validate(kind, name):
    patterns = {'apt': r'[a-z0-9][a-z0-9.+-]*[a-z0-9]', 'uv-tool': r'[a-z0-9](?:[a-z0-9._-]*[a-z0-9])?'}
    if not isinstance(name, str) or len(name) > 128:
        raise Invalid(f'Invalid {kind} selection; expected a package or recipe name.')
    if kind == 'recipe':
        if name not in RECIPES:
            raise Invalid('Unknown recipe; use go, rust, or tauri.')
    elif not re.fullmatch(patterns[kind], name):
        raise Invalid(f'Invalid {kind} selection; flags, URLs and version expressions are unsupported.')
    return (kind, re.sub(r'[-_.]+', '-', name) if kind == 'uv-tool' else name)


def load():
    try:
        descriptor = os.open(MANIFEST, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        with os.fdopen(descriptor, 'rb') as file:
            if not stat.S_ISREG(os.fstat(file.fileno()).st_mode):
                raise Invalid('Manifest must be a regular file.')
            raw = file.read(LIMIT + 1)
    except FileNotFoundError:
        return []
    if len(raw) > LIMIT:
        raise Invalid('Manifest exceeds 64 KiB.')
    try:
        data = json.loads(raw)
    except (ValueError, RecursionError):
        raise Invalid('Manifest is not valid JSON.') from None
    if not isinstance(data, list) or len(data) > 256:
        raise Invalid('Expected an array of at most 256 [kind, name] entries.')
    entries = set()
    for pair in data:
        if not isinstance(pair, list) or len(pair) != 2 or pair[0] not in KINDS:
            raise Invalid('Expected [kind, name] with kind apt, uv-tool, or recipe.')
        entry = validate(*pair)
        if entry in entries:
            raise Invalid('Duplicate manifest selection.')
        entries.add(entry)
    return sorted(entries)


def atomic(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
        temporary = Path(file.name)
        try:
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
            temporary.replace(path)
            directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(directory)
            finally:
                os.close(directory)
        finally:
            temporary.unlink(missing_ok=True)


def encode(entries):
    return (json.dumps(entries, indent=2) + '\n').encode()


def call(*args, quiet=False):
    # Use argv, not shell expansion. Suppress raw output from user-configurable sources.
    stream = subprocess.DEVNULL if quiet else None
    subprocess.run(args, check=True, cwd=HOME, stdout=stream, stderr=stream)


def install(entries):
    recipes = {name for kind, name in entries if kind == 'recipe'}
    packages = {name for kind, name in entries if kind == 'apt'}
    for recipe in recipes:
        packages.update(RECIPES[recipe])
    if packages:
        names = sorted(packages)
        call(*APT, 'update', quiet=True)
        # apt-get can interpret an unknown package containing a dot as a pattern.
        # Confirm an exact binary package exists before passing the selection to it.
        for name in names:
            result = subprocess.run(
                ('/usr/bin/apt-cache', 'show', '--no-all-versions', '--', name),
                cwd=HOME, capture_output=True, text=True, check=False,
            )
            if result.returncode or f'Package: {name}' not in result.stdout.splitlines():
                raise Invalid(f'APT package not available by exact name: {name}.')
        call(*APT, 'install', '-y', '--no-install-recommends', '--', *names, quiet=True)
        call('/usr/bin/dpkg-query', '-W', '-f=${Package} ${Version}\n', '--', *names)
    if recipes & {'rust', 'tauri'}:
        call('/usr/bin/rustup', 'set', 'profile', 'minimal', quiet=True)
        call('/usr/bin/rustup', 'default', 'stable', quiet=True)
        call('/usr/bin/rustup', 'run', 'stable', 'rustc', '--version')
    if 'go' in recipes:
        call('/usr/bin/go', 'version')
    tools = [name for kind, name in entries if kind == 'uv-tool']
    for name in tools:
        print(f'Installing Python CLI {name}.', flush=True)
        call('/usr/local/bin/uv', '--no-config', 'tool', 'install', '--upgrade', '--', name, quiet=True)
    if tools:
        call('/usr/local/bin/uv', '--no-config', 'tool', 'list')


def apply(args):
    entries = load()
    if args.action == 'list':
        for kind, name in entries:
            print(f'{kind} {name}')
        return
    if args.action in ('add', 'install', 'remove'):
        entry = validate(args.kind, args.name)
        if args.action == 'remove':
            if entry in entries:
                atomic(MANIFEST, encode(sorted(set(entries) - {entry})))
                STAMP.unlink(missing_ok=True)
            return
        selection = sorted(set(entries) | {entry})
        if args.action == 'add' and len(selection) > 256:
            raise Invalid('Manifest already has 256 selections.')
        STAMP.unlink(missing_ok=True)
        install([entry])
        if args.action == 'add':
            atomic(MANIFEST, encode(selection))
        return

    fingerprint = hashlib.sha256(IDENTITY.read_bytes() + encode(entries)).hexdigest()
    expected = (fingerprint + '\n').encode()
    if args.if_changed and STAMP.exists() and STAMP.read_bytes() == expected:
        return
    STAMP.unlink(missing_ok=True)
    install(entries)
    atomic(STAMP, expected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest='action', required=True)
    for name in ('add', 'install', 'remove'):
        cmd = actions.add_parser(name)
        cmd.add_argument('kind', choices=KINDS)
        cmd.add_argument('name')
    actions.add_parser('list')
    actions.add_parser('sync').add_argument('--if-changed', action='store_true')
    args = parser.parse_args()
    if os.geteuid() == 0:
        parser.exit(1, 'devtool: run as the opencode user, not root.\n')
    os.umask(0o077)
    try:
        with (STATE / 'lock').open('ab') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            apply(args)
    except Invalid as error:
        parser.exit(1, f'devtool: {error}\n')
    except (OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'devtool: operation failed ({type(error).__name__}); check permissions and package availability.\n')


if __name__ == '__main__':
    main()
