# OpenCode on Debian — implementation plan

> This plan records the agreed scope and design. The image is implemented, published and acceptance-tested; items phrased here as "to be validated" are covered by CI and by [docs/ACCEPTANCE.md](ACCEPTANCE.md). Decisions made after the first draft — the managed service, the CLI shim, and container-local ownership — are recorded below and in [docs/SERVICE.md](SERVICE.md).

## 1. Scope

Build one Debian/glibc OpenCode image for single-user software development across multiple projects synced to the operator’s personal GitHub account. Publish it from a public GitHub repository to GHCR, initially for `linux/amd64`. Unraid is the primary deployment and acceptance-test platform; ship a native Unraid Docker template with the first release. Community Applications submission is optional and separate from shipping the template. Document standard container deployments as a secondary option.

This is a standalone deployment. A fresh installation needs no existing official OpenCode container, and installing it does not replace an existing instance. There is no admin profile. The container does not mount the general Unraid appdata share, host logs, other instances’ state, or other host system paths. It ships no Docker CLI, Compose or Buildx plugins, daemon, or Docker-in-Docker setup, and it does not mount a host Docker socket. GitHub-hosted runners build and automatically test images; Unraid runs the prebuilt image for deployment acceptance, not as a builder or a self-hosted CI runner.

## 2. Upstream packaging and functional parity

Use a supported Debian stable base and a versioned official OpenCode **glibc** release archive. Prefer the Linux x64 baseline artifact for CPU compatibility, subject to the foundation tests. Download the archive and upstream `SHA256SUMS` for the selected release, verify the expected archive checksum, and extract only the expected executable. Check its reported version and runtime dependencies on Debian, keep the `opencode2` compatibility alias, and label the image with the upstream version and derivative revision. An upstream checksum verifies the downloaded bytes against the published value; it is not independent proof of authenticity.

The published official Alpine images inspected for this plan were `2.0.32` (the tag listed by the Unraid template at the time of review) and `2.6.6`. Both use Alpine’s minirootfs, which supplies BusyBox, `apk`, and TLS certificates, and add C/C++ runtime libraries and the OpenCode executable. The `2.0.32` build also installs standalone ripgrep; `2.6.6` does not. Neither supplies a general-purpose developer SDK or a standalone Bun runtime. Compare against the matching upstream OCI image when the tracked version changes; use its build metadata and package inventory to identify meaningful changes.

| Capability | Debian image requirement |
| --- | --- |
| OpenCode CLI, TUI, authenticated server, and pairing | Match the upstream release; verify CLI/TUI startup, authenticated server readiness, and opt-in remote pairing. |
| Interactive shell and system scripts | Use Bash for the container user and OpenCode interactive terminal; leave Debian’s `/bin/sh` unchanged. No need to ship `ash` or match BusyBox applet-for-applet. |
| File, process, search, and archive operations | Supply standard Debian/GNU utilities and standalone `rg`. Test the commands agents rely on rather than requiring identical package names. |
| Package installation and HTTPS | Use APT instead of `apk`; supply CA certificates and runtime libraries required by the glibc artifact. |

References: [OpenCode releases](https://github.com/anomalyco/opencode/releases), [official container package](https://github.com/anomalyco/opencode/pkgs/container/opencode), [upstream CLI Dockerfile](https://github.com/anomalyco/opencode/blob/dev/packages/cli/Dockerfile), and [OpenCode container documentation](https://opencode.ai/docs/cli/web#docker).

## 3. Baseline developer environment

Common agent workflows should work without installing system tools on the first run. OpenCode runs [shell commands](https://opencode.ai/docs/tools/#shell) through the configured shell, needs Git repositories for [file snapshots](https://opencode.ai/docs/snapshots/), and runs enabled [formatters](https://opencode.ai/docs/formatters/) only when their commands and project requirements are available. The baseline also draws on [OpenAI `codex-universal`](https://github.com/openai/codex-universal/blob/main/Dockerfile), the [Claude Code dev container](https://github.com/anthropics/claude-code/blob/main/.devcontainer/Dockerfile), and the [Dev Containers common utilities](https://github.com/devcontainers/features/blob/main/src/common-utils/main.sh), without copying their larger toolsets.

| Area | Include |
| --- | --- |
| Shell and core utilities | Bash and `bash-completion`; GNU coreutils, `findutils`, `grep`, `sed`, `gawk`, `diffutils`, `patch`, `file`, `tree`, and `less`. `nano` and `vim-tiny` as editors for tools that open one unexpectedly. Set `EDITOR` and a UTF-8 locale. |
| Search and data | `ripgrep`, `fd` (available as `fd` even if Debian names it `fdfind`), `jq`, `fzf`, and the `sqlite3` CLI. |
| GitHub and remote work | Git, Git LFS, GitHub CLI (`gh`), OpenSSH client (`ssh`, `scp`, `sftp`), `rsync`, CA certificates, and `gnupg`. No SSH server. |
| Network and transfer | `curl`, `wget`, `dnsutils`, `iputils-ping`, `netcat-openbsd`, and `iproute2`. |
| Processes and debugging | `procps`, `psmisc`, `lsof`, and `strace`. `gdb`, `htop`, and similar tools are on demand. |
| Archives | `tar`, `zip`/`unzip`, `xz-utils`, `bzip2`, and `zstd` for common release artifacts and build inputs. |
| Native builds | `build-essential` (GCC, G++, Make), `pkg-config`, `cmake`, and `ninja-build`, plus common headers: `libssl-dev`, `zlib1g-dev`, `libffi-dev`, and `python3-dev`. Together these cover typical Rust crates (for example `openssl-sys` and CMake-based `-sys` crates), Python C extensions, and Node native modules built with `node-gyp`, which needs Python, Make, and a C++ compiler. |
| Python | Debian Python 3, `python-is-python3` (so `python` works), `venv`, `pip`, `python3-dev`, and `uv` (including `uvx`). Prefer `uv` for projects and Python CLI tools; keep real `pip` for existing scripts. Keep Debian’s externally-managed-environment protection: install packages in project virtual environments, and run linters and test runners such as `ruff` and `pytest` from project dependencies or `uvx` rather than global installs. No `pipx` baseline. |
| JavaScript | One supported Node.js LTS release with `npm` and `npx`. Install pnpm or Yarn per project (through Corepack where the chosen release bundles it) rather than preinstalling them globally. |
| Container startup | Configurable UID/GID, a minimal privilege-drop mechanism, an init mechanism for child processes and signals, and container-local passwordless sudo for package installation. |

Leave autotools, Clang/`libclang`, protobuf, database client headers, and Tauri’s WebKitGTK libraries on demand. Use Debian repositories where suitable; for upstream tools such as `gh`, Node LTS, and `uv`, validate and pin build inputs if using their official distribution channels. Settle exact package names and versions during implementation, measure the actual image size, and check each addition against the agent workflows above before expanding the baseline.

Go, Rust, and Tauri are supported opt-ins, not preinstalled SDKs. No Docker tooling, Java, multiple Python or Node versions, global linters, man pages, full desktop stack, alternate image flavor, or ARM64 release in v1.

## 4. Runtime, two required mounts, and projects

| Container path | Example Unraid source for a fresh install | Purpose |
| --- | --- | --- |
| `/home/opencode` | `/mnt/user/appdata/opencode` | Private home: tool and OpenCode settings, manifests, sessions, Git and `gh` state, SSH credentials, and remote pairing state. Mount only this container’s own appdata directory. |
| `/workspace` | `/mnt/user/home/opencode` | Project source, Git repositories, uncommitted changes, and project-local environments. |

Require both paths to be separately mounted and writable by the configured runtime user. Fail with an actionable message for missing or unusable mounts rather than silently writing to the container layer. Do not add anonymous volume defaults that hide deployment mistakes. Use distinct host sources for the two mounts. If another instance already uses the example appdata path, choose a new one rather than sharing or overwriting its private home. Review any reused projects directory before mounting it.

A minimal root entrypoint validates `PUID` and `PGID`, prepares container-local paths, and initializes missing home files and directories. A mounted home hides image files at that path, so store startup defaults elsewhere in the image and seed only missing items. Never overwrite existing settings, copy secrets from another container, or recursively change ownership of either bind mount. Report existing ownership problems and document a targeted correction. Use restrictive permissions on the private home and credential files. Start OpenCode as the `opencode` user, not root.

`/workspace` is a **parent directory of projects**, not itself a project. The server starts with `/workspace` as its default working location so the WebUI and TUI open on the projects folder; each repository is still its own project when selected, with its own history, project-local OpenCode settings, and language dependencies. Clients read across projects when asked. This is organizational separation, not sandboxing.

### Durable and disposable state

- Keep XDG config, app data, and durable state under the mounted home: `~/.config`, `~/.local/share`, and `~/.local/state`. The home also covers `~/.ssh` and settings for tools that use non-XDG paths.
- Set `XDG_CACHE_HOME`, `XDG_RUNTIME_DIR`, and `TMPDIR` to appropriate container-local paths with runtime-user ownership. Set `UV_CACHE_DIR`, `UV_TOOL_DIR`, `UV_TOOL_BIN_DIR`, and npm’s cache location explicitly outside the persistent home; put the container-local tool executable directory on `PATH` for OpenCode and agent subprocesses. Keep generated `uv`-managed interpreters out of the mounted home by default and restore required versions from project declarations or a supported setup recipe.
- Do not preinstall or persist language servers. [OpenCode V2 does not currently run language servers or provide LSP diagnostics](https://opencode.ai/docs/migrate-v1/#supported-fields-without-direct-native-equivalents); agents should run the project’s lint, typecheck, and compiler commands. If a later tracked release downloads language servers on demand, keep that cache container-local. A fresh container may re-download them; measure the first-use delay in that release and revisit persistence only if the wait is significant.
- For optional SDKs, configure cache and generated toolchain paths explicitly (for example, Go build/module caches and Rust toolchain/build artifacts). Preserve settings or credentials separately where an SDK needs them. A compiled artifact is not installed persistently merely because the manifest that recreates it is persistent.
- Project-local generated state may live in `/workspace`; ignore it in Git and document when to rebuild it, such as after a Python interpreter or base image change. Do not treat copied virtual environments or native dependencies as upgrade-proof.
- In clean-home CI fixtures, flag unexpected top-level entries such as `~/.cache` and verify known generated caches/tool directories are container-local. Do not delete existing user files or make arbitrary home entries a startup error. Some tools ignore cache overrides; document exceptions instead of promising universal enforcement.
- Seed one short, image-owned global instruction file (`~/.config/opencode/AGENTS.md`) stating the persistence boundary, the manifest helper, the absence of Docker tooling, and the secrets policy. These are the facts agents cannot discover and get wrong silently: an unrecorded install succeeds and disappears on the next recreation. Refresh it only while it matches the checksum recorded at `~/.config/opencode-image/agents.sha256`; a modified, emptied, or hand-written copy is never overwritten. Keep it small and version-free, because it is loaded into every session’s context.
- Ship no build-time state under the container-local directories (`/var/cache/opencode-image`, `/run/opencode-image`, `/var/tmp/opencode-image`), and repair their ownership at start when anything is not the runtime user. Build-time CLI checks run as root and otherwise leave entries the runtime user cannot write, which once blocked the app's terminal helper.
- Run OpenCode as its **managed service only** (`opencode serve --service`). That is the mode the desktop and mobile apps pair with and the only one that reconnects an existing remote pairing tunnel; a plain `serve` is rewritten to it and the stdio transport is refused. Its configuration (`~/.config/opencode/service.json`), disposable state (`~/.local/state/opencode/service.json`), tunnel identity (`~/.local/share/opentunnel/`), and sessions all live under `/home/opencode`, so the two required mounts already cover it.
- Reconcile the service password with `OPENCODE_PASSWORD` at startup and write it only when it differs, because a replacement signs every paired client out; validate the persisted service configuration with upstream’s own parser and fail with an actionable message when it is unusable; and report status without printing secrets. A startup probe verifies that an enabled tunnel is reachable, so a silently missing tunnel is visible in the log.
- Front the CLI with a shim, first on `PATH`, that gives the mutating service commands (`set`, `unset`, `start`, `stop`, `restart`) an empty state directory, and remove the persisted service state at every server start. OpenCode signals the pid recorded in that state, which after a recreation belongs to an unrelated process (in one observed case, the short-lived command itself), and the running server is the container's main process — so an unshielded command stops the container. `set`/`unset` therefore write configuration and take effect the next time the container starts, which is applied by restarting the container; `start`/`stop`/`restart` are refused with an explanation and never touch the server; reads pass through, and remote pairing stays opt-in. Continuity is still proven only by the approved hosted relay test and by an Unraid acceptance run.

### Credentials and remote pairing

Use one persistent GitHub identity across projects. Support a dedicated development SSH key, SSH config and trusted `known_hosts` in `~/.ssh` (`0700` directory, `0600` private keys), persisted `gh` login under `~/.config/gh`, and optional token-based HTTPS. Supply `GH_TOKEN` again on recreation if that mode is chosen; an environment variable is not saved by the home mount. Keep Git preferences, credentials, and sensitive backups out of project repositories and the image. Software running as the same user can use these credentials; a private home does not provide per-project secret isolation. Do not reuse admin credentials here.

The home mount covers OpenCode’s config, database/session data, and service state (`~/.config/opencode`, `~/.local/share/opencode`, `~/.local/state/opencode`) and the [OpenTunnel identity](https://github.com/anomalyco/opentunnel/blob/dev/docs/protocol.md#local-storage) (`~/.local/share/opentunnel`). Treat that identity as secret-bearing and keep remote pairing opt-in. Use a stable, externally provisioned server password (`OPENCODE_PASSWORD` for standalone `serve`, or the supported persistent password setting for a managed service). Never persist a one-time pairing link as a credential.

**Foundation validation:** determine which upstream-supported startup mode keeps the server supervised and reconnects an existing tunnel without creating another server or asking the operator to re-pair. The docs describe `pair --remote` around the managed service, so do not assume that plain `serve` reconnects it. Test an ordinary restart and full recreation: same tunnel hostname, existing paired client reconnects, and OpenCode sessions are still available. Keep the default deployment private and document that opting in to OpenTunnel exposes the authenticated service to the internet.

### Unraid Docker template

Ship an installable XML template at `unraid/opencode.xml`, with instructions for installing it through Unraid’s Docker UI without relying on a Community Applications listing. Use **OpenCode** as the template name and `opencode` as the editable default container name. Reference this project’s GHCR image and preserve its entrypoint. Include a WebUI link and an editable host port. The template must work on its own; only operators running another instance need to choose a different name, host port, and private appdata directory. Expose `PUID`/`PGID` and the supported authentication settings for the chosen server mode; never ship a real or shared default password. Use bridge networking by default, no privileged mode, no Docker socket, and no host system or device mappings.

The XML must define **exactly two required writable path mappings**: `/home/opencode` for private appdata and `/workspace` for projects, with editable host source paths. Suggest a dedicated appdata subdirectory and let the operator choose the projects directory. Do not include additional default or optional path fields. Operators may add their own mounts later in Unraid; those are outside the supported template defaults.

## 5. Tool installation and restoration

Allow agents to install tools immediately using container-local sudo, `uv`, or an appropriate upstream installer. Ordinary installs into container-local paths are for the current container only. For tools that must return, use a small helper (working name `devtool`) that installs and explicitly records a successful selection, lists selections, removes selections, and forces synchronization. Removing a selection prevents future restoration; only uninstall immediately when safe and do not remove baseline packages.

Store the declarative manifests under `~/.config/opencode-image` so they stay separate from OpenCode’s own configuration. Support these entries:

| Entry | Restores |
| --- | --- |
| APT package name | A tool or dependency available from configured Debian repositories. Go can use this where Debian’s version meets the project’s needs. |
| `uv tool` package name | A Python CLI in an isolated environment, separate from project libraries. |
| Named install recipe | A reviewed, allowlisted recipe shipped with the image. Provide a documented Go setup for projects needing a different toolchain and a `rustup` setup that honors `rust-toolchain.toml`. Tauri with React layers Node from the base, the Rust opt-in, and a documented APT set for WebKitGTK and related native dependencies. |

Provide a temporary setup and a manifest-backed setup for Go, Rust, and the Linux Tauri prerequisites. Keep project versions in project declarations, such as `go.mod`, `rust-toolchain.toml`, or lockfiles. Do not persist arbitrary installer commands, package-manager flags, third-party repository definitions, or code taken from a manifest. Do not auto-apply manifests or execute installers just because a repository was cloned. Validate inputs as data, reject unknown entries and unsafe tokens, and keep the helper’s output free of secrets.

**Version policy:** global manifests restore best-effort current versions from the configured sources, not pinned snapshots. Versions can drift or disappear; report what was installed and show actionable failures. Project-specific version declarations still apply to project setup. Image rollback does not restore old manifest-managed tool versions.

**Startup and recovery:** run root APT work first, then `uv tool` and applicable user-level setup as `opencode`, with the same explicit paths used by interactive commands. Record a successful synchronization in a container-local marker keyed to manifest contents and image/base identity. A fresh container or changed manifest must reconcile; an unchanged ordinary restart can skip it. Do not mark partial failure as success. Explicit `devtool sync` can reconcile after manual changes. Normal startup reports restoration failure clearly; provide a documented recovery mode that skips restoration so the operator can repair the manifest. Assume network access is needed for fresh restores. Never persist the OS filesystem or its package-manager state.

## 6. GitHub-hosted builds and releases

- From OpenCode, edit Dockerfiles, Compose files, and CI workflows using the baseline terminal tools; push with Git and inspect status, logs, and test results with `gh`.
- On pushes and pull requests, GitHub-hosted Linux runners build the image, launch disposable containers, exercise smoke/integration tests, and retain useful failure output without leaking credentials. Ordinary branch and PR test builds do not publish. Use an explicitly published release candidate for the manual Unraid deployment test. Tauri native/platform packaging also belongs in jobs on the appropriate runner platforms rather than installing a full desktop SDK in the base image.
- Use separate scheduled and manually triggerable release automation to detect new stable official OpenCode versions. When a newer stable version is found, automate the whole flow: commit the version bump, build and run the full test suite, and — only when it passes — publish the tested digest to the immutable `<upstream>-rN` tag, the moving `<upstream>` and `latest` aliases, and a GitHub Release. Failures open a `auto-release` issue and leave `latest` untouched rather than publishing a broken image. Manual `-rcN` candidates remain available for testing same-version image changes.
- **Versioning tracks upstream.** Image versions use the upstream OpenCode version they package, plus a derivative revision for changes on our side (baseline packages, entrypoint, Debian security rebuilds):

  | Tag | Meaning | Mutable? |
  | --- | --- | --- |
  | `2.6.6-r1` (example) | Upstream OpenCode `2.6.6`, first derivative revision; later image-only changes publish `-r2`, `-r3`, and so on | No; never overwritten |
  | `2.6.6` | Newest tested revision for upstream `2.6.6` | Moves within that upstream version |
  | `latest` | Newest stable upstream version that passed tests, at its newest tested derivative revision | Moves |

  A new upstream release starts again at `-r1`. Rebuilding an older upstream version must not move `latest` backward. Record the upstream version, derivative revision, Debian release, and source commit in OCI image labels. Publishing a new image does not require automatic deployment on Unraid: pin an exact revision and update on your own schedule, or follow `latest`. Roll back using a previous immutable revision tag or digest, not a moving alias.
- Give write access only to publication jobs, pin third-party Actions to commit SHAs, and keep user GitHub credentials out of CI. For a dedicated private-repo acceptance test, use scoped test credentials held by an authorized operator or a trusted CI job with appropriate secrets handling.
- Document backup and rollback: stop the project instance, protect the private home backup as secret-bearing, and retain a compatible OpenCode database snapshot. Select the previous image tag/digest and restore compatible state if a newer release migrated the database. Do not claim that downgrading the binary can read a newer database.

## 7. Verification and milestones

### Initial acceptance

1. **GitHub round trip:** authenticate with a dedicated test identity; clone a private repository, edit and test it, commit and push, recreate the development container, and verify the checkout, SSH access, and `gh` authentication remain usable without logging in again. Push a Dockerfile change and use `gh` to verify that a hosted runner built and ran the image tests, with no Docker tooling or socket in the development container.
2. **Tool restoration:** record one APT tool and one `uv tool` CLI, recreate the container, and verify both return and report their installed versions. Verify that an unrecorded temporary install does not return, and exercise one named recipe on recreation. Verify Go and Rust opt-ins with small compile/test fixtures and validate the Linux Tauri prerequisite setup without requiring a desktop GUI in the development container.
3. **State continuity:** verify that OpenCode config, sessions, and authentication survive recreation and upgrade. Verify rollback with a compatible backup. For opt-in remote access, prove the existing tunnel and paired client reconnect after restart and recreation without re-pairing.

Automate the repeatable checks with isolated fixtures:

- **Upstream and terminal:** exact upstream version and CLI alias, TUI startup, authenticated service readiness, shell/utils parity, and required commands on `PATH` in the non-root OpenCode shell, without relying on interactive aliases.
- **Builds and Python:** configure and build a small project with CMake and Ninja; compile and link against the common native headers and libraries; build and import a minimal Python C extension; verify `python` resolves to Python 3, create a venv with working `pip`, and run a small `uv` project and `uvx` tool. Build a Node native addon using the shipped Node/npm and a compatible `node-gyp`. Test these paths without adding OS packages or enabling optional SDKs; fixture dependencies and matching Node headers may still be fetched by project tooling.
- **Runtime:** both required mounts, first-boot initialization, correct ownership, no unintended home cache state, invalid manifest rejection and recovery, and absence of Docker tooling. Exercise two sibling repos with distinct project-local settings; verify the client opens them separately and intentional cross-project reads still work.

Keep tests requiring a real account or external relay separate from ordinary PR jobs and document how to run them.

### Unraid template acceptance

Before the first public stable release, install the XML through Unraid’s Docker UI and verify that the GitHub Actions-built candidate works as a standalone installation. Check in CI that the XML is well formed and defines only the two required path mappings. On Unraid, use dedicated test appdata and workspace locations and a free host port. Confirm the WebUI link and authentication work, the runtime UID/GID can write to both mounts, and no extra mounts or privileged settings are needed. From the Docker UI, recreate the container and change the image revision to exercise the documented upgrade and rollback. Run the GitHub, tool-restoration, and OpenCode state checks above on that installation, then record the Unraid version and tested image revision. If testing on a host with another OpenCode instance, choose nonconflicting settings and leave that instance and its storage untouched. Test deployment requires explicit authorization.

### Implementation order

1. **Foundation:** Debian build, verified glibc artifact and baseline tools; establish the non-root server, default `/workspace` location, project selection, and remote-pairing startup behavior. Add initial upstream parity and runtime tests.
2. **Persistence and template:** enforce and initialize both mounts, configure disposable paths, build the manifest helper, and verify recreation and recovery with APT, `uv tool`, and the opt-in recipes. Add the XML template and its CI checks.
3. **Workflow and Unraid validation:** prove hosted image testing, publish a candidate, and validate the two-mount template and first-release acceptance workflows on Unraid.
4. **Release:** finish automated upstream tracking and tested GHCR promotion as described in the Releases section; ship installation, backup, and recovery instructions. Community Applications submission is optional and separate.

Before publishing, settle the Debian release and official tool sources, GitHub/GHCR names, the upstream polling schedule, and the repository license. These choices do not reopen the decisions on scope, Docker, or the required mounts.

## 8. Acceptance recorded

Validated on the maintainer's Unraid host, against candidates and the resulting releases:

- The server runs as the managed service; the stored service password is reconciled with `OPENCODE_PASSWORD` at every start, and pairings survive an unchanged password and are revoked by a real change.
- Mutating service commands inside a running container cannot stop it: `start`, `stop` and `restart` are refused with an explanation, `set` and `unset` write configuration only, and the server keeps its process and state.
- Remote pairing: enabling, restarting, and the startup probe reporting a connected tunnel that still rejects unauthenticated requests; the relay address is unchanged across a restart and a recreated container, and paired desktop and mobile clients reconnect without pairing again.
- Container-local directories ship no build-time state and are owned by the runtime user, so the app installs its WebUI terminal helper on a fresh install.
- Sessions, Git/`gh`/SSH credentials, the tool manifest, and the seeded agent instructions survive recreation.
