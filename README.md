# OpenCode on Debian

> **Status:** Phase 3 workflow validation and candidate publishing are in progress. See the [implementation plan](docs/PLAN.md) and [Unraid acceptance checklist](docs/ACCEPTANCE.md). There is no public stable release yet.

A standalone Debian-based [OpenCode](https://opencode.ai/) container for developing multiple projects and syncing them with a personal GitHub account. It uses the official OpenCode release binary and adds the tools a development agent needs. No other OpenCode installation is required.

## What ships in the image

- Bash and a practical terminal toolkit: `rg`, `fd`, `jq`, `fzf`, `sqlite3`, archive utilities, and basic network and process diagnostics.
- Git, Git LFS, GitHub CLI (`gh`), SSH client tools, and `rsync`.
- Python 3 (as `python` and `python3`), `venv`, `pip`, `uv` and `uvx`, plus one Node.js LTS release with `npm` and `npx`. Use project environments for Python dependencies; Debian’s system Python stays protected.
- GCC, G++, Make, `pkg-config`, CMake, and Ninja, with development headers for Python, OpenSSL, zlib, and libffi.
- A non-root OpenCode user with configurable UID/GID and container-local sudo.

Go, Rust, and Tauri are supported on demand, not preinstalled. Install tools for a single container, or use the manifest helper to restore selected tools after recreation. Manifests restore currently available versions; they do not promise identical versions or a preserved OS. Keep project dependencies and version declarations in each repository. See [tool persistence and recovery](docs/TOOLS.md) for `devtool` commands and opt-in recipes.

## Unraid deployment

Unraid is the primary deployment and acceptance-test platform. The [OpenCode Docker template](unraid/opencode.xml) defines exactly two required persistent mounts. See the [Unraid installation guide](docs/UNRAID.md) for setup once an image is published. The container name, host port, and host paths are editable; if you already run another instance, choose a unique name, a free port, and a separate appdata directory. Add further mounts manually only if you need them; none are predefined in the template.

| Container path | What it holds | Example Unraid source for a fresh install |
| --- | --- | --- |
| `/home/opencode` | Private user home: OpenCode state, Git and `gh` settings, SSH credentials, tool manifests, and optional OpenTunnel identity | `/mnt/user/appdata/opencode` |
| `/workspace` | Projects, each in its own directory | `/mnt/user/home/opencode` |

The development container mounts only its **own** appdata directory, not the general appdata share or host system paths. First startup initializes missing home settings without overwriting existing files. Generated tools and caches stay outside the home wherever configurable. `/workspace` is a parent folder, not itself a project: choose the project directory in OpenCode. Cross-project reads remain possible when needed.

Keep the private home and backups out of Git. The default standalone server requires `OPENCODE_PASSWORD` and does not attach an OpenTunnel. For testing OpenCode’s managed service, override the image command with `opencode serve --service --hostname 0.0.0.0 --port 4096` (keep the image entrypoint). Managed mode uses the password in its persisted service configuration, not `OPENCODE_PASSWORD`. Public relay pairing remains opt-in and requires a separate continuity test on an explicitly approved disposable deployment.

## Container-image development

Author Dockerfiles and tests in OpenCode, push a branch, and use `gh` to inspect results. **GitHub-hosted Actions build and run the test containers.** The development image contains no Docker CLI, daemon, plugins, or host socket integration. Publishing to GHCR is separate from branch testing.

The first public release targets `linux/amd64` and automatically tracks stable OpenCode releases. Tags such as `2.6.6-r1` are immutable derivative revisions; `2.6.6` follows tested revisions of that upstream version, and `latest` follows the newest tested release. Pin an exact revision if you want to update on your own schedule. See [`docs/PLAN.md`](docs/PLAN.md) for parity, persistence, Unraid template validation, release gates, rollback, and the optional Community Applications submission.
