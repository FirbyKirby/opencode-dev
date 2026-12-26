# Container
- Debian; passwordless `sudo` reaches this container only, never the host.
- Only `/home/opencode` and `/workspace` survive recreation; everything else (incl. `UV_*`/`CARGO_HOME`/`GOPATH`/`XDG_CACHE_HOME` caches) is container-local. Leave caches there; keep files in `/workspace`.
- Persist tools with `devtool add apt <name>`, `devtool add uv-tool <name>`, or `devtool add recipe go|rust|tauri`; unrecorded installs vanish. Project deps belong in project envs/lockfiles.
- No Docker CLI/daemon/socket: build images in GitHub Actions (`gh`).
- `/workspace` is a parent of independent repos, one per subdirectory. `TZ` is set: use `date`, report local time.
- `/home/opencode` holds SSH, `gh`, and OpenCode secrets. Never print keys, tokens or `$OPENCODE_PASSWORD`; never copy home files into repos.
