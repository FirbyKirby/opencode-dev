# Temporary and restorable tools

Run `devtool` as `opencode`, for example from an OpenCode terminal. The baseline tools are already installed. Use project lockfiles and environments for application libraries.

Tools installed with `devtool add uv-tool <name>` are placed on `PATH` for the
OpenCode server and for interactive non-root shells (via `/etc/bash.bashrc`).
Root shells and root console sessions never include the tool directory. If you
open a shell with `docker exec -u opencode`, `bash` will include the tool
directory; if you use `sh` directly, call tools by full path
(`/var/lib/opencode-image/bin/<name>`) or run `devtool sync` and export the
directory yourself.

| Command | Effect |
| --- | --- |
| `devtool install apt hello` | Install now without recording it. |
| `devtool add apt hello` | Install now and record it after success. |
| `devtool add uv-tool ruff` | Install an isolated Python CLI and record it. |
| `devtool add recipe rust` | Install the reviewed Rust recipe and record it. |
| `devtool list` | Show the selected tools. |
| `devtool remove apt hello` | Forget the selection; it does not uninstall the running container’s copy. |
| `devtool sync` | Reapply the manifest now. |

The manifest is `/home/opencode/.config/opencode-image/tools.json`, a JSON array of `[kind, name]` pairs. It is not executable and is never read from a cloned repo. Use bare package names from the configured package sources; URL, version, repository, and flag expressions are not supported. Newly recreated containers restore currently available versions. An unchanged container restart skips a previously successful sync. If a recorded name stops working, fix or remove it; changing the image tag cannot roll back restored tool versions. Be selective: package installations execute upstream code, and APT package setup runs as container root.

## Go, Rust, and Tauri

- **Go:** `devtool install recipe go` or `devtool add recipe go` installs Debian’s Go toolchain. In a project, let Go select the toolchain declared in `go.mod` (`GOTOOLCHAIN=auto`). Downloads and module/build caches are container-local.
- **Rust:** `devtool install recipe rust` or `devtool add recipe rust` installs Debian’s `rustup` and the minimal stable toolchain. Put `rust-toolchain.toml` in the project for its version and components. The recipe provides a usable starting toolchain, not a pin for every project. Cargo caches and Rust toolchains are container-local; preserve any private registry credentials separately in the mounted home if needed.
- **Tauri:** `devtool install recipe tauri` or `devtool add recipe tauri` installs the Rust recipe plus native Linux build prerequisites including WebKitGTK. Use the project’s Node and Rust dependencies to build. This is not a desktop environment; platform-specific GUI integration and packaging belong on suitable CI runners.

## Recovery

If the startup sync fails, set `OPENCODE_SKIP_TOOL_SYNC=1` and recreate to start without applying the manifest. Back up the manifest, fix its syntax or remove stale entries, and run `devtool sync` as `opencode`. Remove the recovery variable and recreate. A failure never writes a success marker; fixing the manifest triggers reconciliation on the next normal startup. To repair a manually removed package in an otherwise unchanged container, use `devtool sync` explicitly.
