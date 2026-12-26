# OpenCode on Debian

A Debian-based container image for [OpenCode](https://opencode.ai/) that is a
general-purpose development environment for multiple GitHub-hosted projects.
It uses the official OpenCode **glibc release binary** and adds the tools a
development agent needs, while keeping the persistent setup simple and secure.

![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)
![Build](https://github.com/FirbyKirby/opencode-dev/actions/workflows/build-test.yml/badge.svg)

> **Status:** Published to GHCR as immutable `<upstream>-rN` tags with moving
> `<upstream>` and `latest` aliases, and accepted on Unraid (7.4.1). Release
> automation is in place: see [docs/RELEASING.md](docs/RELEASING.md) for the
> convention and [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) for the checklist.

## Features

- Official OpenCode glibc binary, checksum-verified at build time, on a
  supported Debian base. A conventional development environment compared to
  the Alpine container.
- Non-root `opencode` user with configurable UID/GID and container-local
  passwordless sudo.
- Bash and a practical developer toolkit: `rg`, `fd`, `jq`, `fzf`,
  `sqlite3`, archive and network utilities, Git, Git LFS, GitHub CLI,
  OpenSSH client, and `rsync`.
- Python 3 (`python` and `python3`), `venv`, `pip`, `uv` and `uvx`, plus one
  Node.js LTS release with `npm`/`npx`.
- C and C++ build toolchain: GCC, G++, Make, `pkg-config`, CMake, Ninja, and
  common development headers (OpenSSL, zlib, libffi, Python).
- Declarative tool persistence: `devtool` restores explicitly recorded APT
  packages, Python CLI tools, and reviewed Go/Rust/Tauri recipes after the
  container is recreated.
- A compact global instruction file seeded into the home mount, so agents know
  the persistence boundary, `devtool`, and the secrets policy in every project
  without exploration. Image updates refresh it only while it is unmodified.
  See [docs/TOOLS.md](docs/TOOLS.md).
- `.ssh`, Git and `gh` authentication, OpenCode sessions, and the managed
  service configuration persist across container recreation.
- OpenCode runs as its **managed service**, the mode the desktop and mobile apps
  pair with and the only one that keeps a remote pairing tunnel connected
  across restarts and recreation. Startup reconciles the service password with
  `OPENCODE_PASSWORD`, reports status without printing secrets, and verifies
  that an enabled tunnel is really reachable. Service configuration changes are
  write-only and apply when the container is restarted; commands that would
  stop the running server are refused with an explanation.
  See [docs/SERVICE.md](docs/SERVICE.md).
- The WebUI terminal works on a fresh install: the image ships no build-time
  state under the container-local cache, runtime and temporary directories, and
  startup repairs their ownership when anything under them is off.
- Honors the `TZ` environment variable (timezone-data is bundled); Unraid's
  template exposes a **Timezone** field, and the default is UTC.
- A validated Unraid Docker template (`unraid/opencode.xml`) built around
  **exactly two required mounts**.
- Container images are built and tested on GitHub-hosted runners. No Docker
  daemon, socket, or Docker-in-Docker is installed or required in the image.

## Requirements

- Linux (x86-64). Unraid is the primary deployment and acceptance platform.
- Docker or another OCI-compatible runtime.
- Git SSH or GitHub CLI access for private repositories.

## Quick start

```bash
mkdir -p /mnt/user/appdata/opencode /mnt/user/home/opencode

docker run -d --name opencode -p 4096:4096 \
  -e PUID=99 -e PGID=100 \
  -e OPENCODE_PASSWORD='a-long-unique-secret' \
  -v /mnt/user/appdata/opencode:/home/opencode \
  -v /mnt/user/home/opencode:/workspace \
  ghcr.io/firbykirby/opencode-dev:latest
```

Sign in at `http://<host>:4096` with username `opencode` and the password you
chose. On Unraid, install `unraid/opencode.xml` via the Docker UI and follow
[docs/UNRAID.md](docs/UNRAID.md). `latest` is a moving tag; pin an exact
revision in production to control updates.

The container runs OpenCode's managed service with no extra arguments. To pair
the desktop or mobile apps remotely, run `opencode service set remote true` in a
container terminal and restart the container; the startup log then reports
whether the tunnel connected, and `opencode pair` prints the one-time links.
The WebUI terminal works out of the box. See
[docs/SERVICE.md](docs/SERVICE.md).

## Two required mounts

| Container path | Purpose | Example host source |
| --- | --- | --- |
| `/home/opencode` | Private user home: OpenCode state, Git/`gh` settings, SSH keys, tool manifest, optional pairing identity | `/mnt/user/appdata/opencode` |
| `/workspace` | The parent directory of your projects (each project in its own subdirectory) | `/mnt/user/home/opencode` |

- Use **two different host folders**; never mount the same folder to both and
  avoid nesting one inside the other. The container refuses identical mounts.
- Startup creates only missing home paths with the right permissions and never
  overwrites existing files or takes ownership of either mount.
- `/workspace` is a container of projects, not itself a Git project. The server
  opens there by default (WebUI and TUI); open each project by its own
  directory, and agents can still read across projects when asked.
- Generated caches and tools (`.cache`, `uv`/`npm` caches, Go/Rust artifacts)
  are kept container-local, so `/home/opencode` stays small and predictable.

## Tool persistence

Run `devtool` as `opencode`:

```text
devtool install apt hello     # install now, not restored after recreation
devtool add apt hello         # install and restore in future containers
devtool add uv-tool ruff      # isolated Python CLI, restored
devtool add recipe rust       # reviewed Go/Rust/Tauri recipe
devtool list / devtool sync   # show or reapply selections
```

Restored versions are the currently available ones; manifests are not version
snapshots. See [docs/TOOLS.md](docs/TOOLS.md) for the full reference and
recovery mode.

## Security

- The server authenticates with `OPENCODE_PASSWORD`, which startup stores as the
  managed service password (replacing it only when it differs, so existing
  pairings survive). Use a stable, unique password; remote access is opt-in and
  a startup probe reports whether an enabled tunnel is actually reachable.
- `/home/opencode` contains credentials: treat its appdata directory and any
  backups as secret-bearing, and keep them out of Git.
- Container-local sudo allows package installation inside the container; it
  does not grant host access. The image ships no Docker daemon or socket.
- Never commit real tokens or keys. CI keeps repository permissions minimal
  and publishes only through the separate, explicitly approved workflow.

## Building and testing

CI on GitHub-hosted runners builds the `linux/amd64` image and runs:

- smoke tests (startup, authentication, managed service, container-local ownership, required mounts, tool parity);
- persistence, recipe restoration, and pairing continuity tests;
- native builds, Python C extension, `uv`/`uvx`, `node-gyp`, sibling projects,
  and backup/rollback continuity.

Releasing is automated end to end for new upstream OpenCode versions
(`upstream-release.yml`), and a weekly maintenance workflow refreshes the
Debian base plus pinned `gh`/`uv`/Node tooling (tags only, no Release spam).
Both promote only tested digests and never overwrite an immutable `-rN`;
failures open an `auto-release` issue and leave `latest` untouched. Manual
`-rcN` candidates still exist for testing same-version image changes. See
[docs/RELEASING.md](docs/RELEASING.md) and [docs/PLAN.md](docs/PLAN.md).

## Documentation

- [docs/PLAN.md](docs/PLAN.md) — architecture, phases, release policy
- [docs/RELEASING.md](docs/RELEASING.md) — release and versioning runbook
- [docs/UNRAID.md](docs/UNRAID.md) — Unraid template installation
- [docs/TOOLS.md](docs/TOOLS.md) — `devtool` reference and recovery
- [docs/SERVICE.md](docs/SERVICE.md) — managed service, password, remote pairing
- [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) — release checklist
- [AGENTS.md](AGENTS.md) — project guidance for coding agents

## Acknowledgements

This image embeds and redistributes the official
[OpenCode](https://github.com/anomalyco/opencode) release under its MIT
license, plus Debian packages and additional developer tools (see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)). It is an independent
image and is not affiliated with or endorsed by the OpenCode project.

## License

This project is licensed under the [MIT License](LICENSE).
