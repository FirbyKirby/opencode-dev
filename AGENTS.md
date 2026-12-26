# AGENTS.md

## Mission and scope

Build a maintainable, single-user Debian/glibc OpenCode development image for multiple GitHub projects. Read `README.md` and `docs/PLAN.md` before changing the design or implementation. The plan records settled decisions and calls out technical details that still need testing.

- Consume and verify official OpenCode release artifacts. Do not fork OpenCode or substitute the Alpine musl binary. Verify functional parity with the matching upstream image. Target `linux/amd64` first.
- Design for a standalone OpenCode installation. Do not assume a second container exists; leave any existing instances and their data untouched. Do not add an admin profile, broad appdata mount, host logs, system mounts, or admin credentials to this project.
- Do not ship Docker CLI, Compose or Buildx plugins, a Docker daemon, Docker-in-Docker, or host socket integration. Build and run test images on GitHub-hosted Actions, not on Unraid.

## Runtime and tools

- Ship and validate a standalone Unraid Docker template named OpenCode for the first release. Keep the instance name and host paths configurable. Define exactly two required persistent mounts: `/home/opencode` (this container’s private home) and `/workspace` (the parent directory of projects). Any extra mounts are user-added, not predefined. Initialize missing home paths only. Do not overwrite existing files or recursively change ownership of mounted directories.
- Run OpenCode as a non-root user with configurable UID/GID and container-local sudo. Use Bash interactively and keep Debian’s `/bin/sh` behavior intact. The server starts with `/workspace` as its default location; each repository is its own project, without blocking deliberate cross-project reads.
- Use the baseline inventory in `docs/PLAN.md`: Git/Git LFS/`gh`, SSH client and `rsync`, terminal utilities, GCC/G++/Make, `pkg-config`, CMake/Ninja, and common native headers. Include Python 3 as `python` and `python3` with real `pip`, `venv`, `uv`/`uvx`, and one Node LTS with `npm`/`npx`. Keep Debian’s system Python protected; put Python dependencies and test tooling in project environments. Go, Rust, and Tauri are opt-in, with temporary and manifest-backed setup.
- Restore explicit APT, `uv tool`, and reviewed named recipe selections, using currently available versions. Treat manifests as data, never as arbitrary shell commands. Separate persistent settings from container-local caches, generated tools, and package-manager state. Keep project dependencies and lockfiles in their respective projects.
- Seed a short global instruction file at `~/.config/opencode/AGENTS.md` covering the identity, persistence, `devtool`, and secrets facts agents cannot discover, and refresh it only while it matches the checksum recorded in `~/.config/opencode-image/agents.sha256`. Never overwrite a modified copy, keep the text free of versions so it does not drift, and keep it under the build's byte budget because it is loaded into every session.
- Ship no build-time state under the container-local cache, runtime and temporary directories, and repair their ownership at start, so runtime features that write there (the app's terminal helper) work after a fresh install.
- Run OpenCode as its managed service only (`opencode serve --service`), so a remote pairing tunnel reconnects and the apps can pair: rewrite a plain `serve` to it, refuse the stdio transport, reconcile the service password with `OPENCODE_PASSWORD` at startup and write it only when it differs, validate the persisted service configuration with upstream's parser, and report status without printing secrets. Keep that configuration, the tunnel identity, and sessions under the `/home/opencode` mount and never under `/workspace`. Remove the persisted service state at every server start and front the CLI with a shim, first on `PATH`, that gives the mutating service commands an empty state directory, because OpenCode signals the pid recorded in that state and the running server is the container's main process; `set`/`unset` write configuration and apply the next time the container starts, and `start`/`stop`/`restart` are refused with an explanation. Ship the startup probe that reports whether an enabled tunnel is reachable.

## Releases

- `upstream-release.yml` automatically bumps, builds, tests, and — only on a
  green full suite — publishes new stable upstream OpenCode versions to
  immutable `<upstream>-rN` tags, the moving `<upstream>`/`latest` aliases, and
  a GitHub Release. It never overwrites an existing `-rN`; on failure it opens
  an `auto-release` issue and leaves `latest` untouched.
- `maintenance-release.yml` runs weekly to refresh the Debian base and tracked
  tools (gh, uv, Node LTS); it publishes only tags (no GitHub Release) and
  never overwrites an `-rN`.
- `publish-candidate.yml` is for manual `-rcN` candidates of same-version image
  changes; candidates never touch stable tags.
- Keep `docs/RELEASING.md` accurate when changing release behavior.

## Security and verification

- Never commit or print private keys, passwords, tokens, pairing links, or sensitive diagnostics. Use dedicated development credentials and test fixtures. The home mount and its backups contain secrets; software running as the same user can access them.
- Keep remote pairing opt-in, preserve the tunnel identity and server authentication across recreation, and verify that the selected startup mode really reconnects an existing tunnel. Do not claim continuity without a test. Keep service configuration changes write-only: they never affect the running server and take effect the next time the container starts, so apply them by restarting the container.
- Test GitHub round trips, tool restoration, sibling project selection, hosted container builds, and OpenCode state continuity across recreation, upgrade, and rollback. Keep test workflows separate from GHCR publication. Track stable upstream OpenCode releases, publish tested image digests to immutable `<upstream>-rN` tags, and move the upstream-version and `latest` aliases only after tests pass.
- Do not change live Unraid state without specific authorization. A documentation or implementation task in this repository does not grant authority over host mounts, other containers, or live credentials.
