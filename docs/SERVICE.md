# Managed service, authentication, and remote pairing

This image runs OpenCode as its **managed service** (`opencode serve --service`): the mode the desktop and mobile apps pair with, and the only mode that keeps a remote pairing tunnel connected across restarts and recreation. Any `opencode serve …` command is rewritten to the managed service; the stdio transport is refused.

## What persists, and where

Everything in this list lives under `/home/opencode`, the **Private OpenCode Home** mount — never under `/workspace`:

| Path | Holds | If it is lost |
| --- | --- | --- |
| `~/.config/opencode/service.json` | Service password, `remote` and `remoteAccepted`, optional hostname, port, CORS and environment entries | Regenerated on the next start; the password comes from `OPENCODE_PASSWORD` |
| `~/.local/state/opencode/service.json` | Runtime state (id, pid, url) | Disposable. It is **removed at every container start** — see [Service state](#service-state) |
| `~/.local/share/opentunnel/<profile>/` | Device identity for the tunnel (certificate, key, token, `tunnel.json`) | Pair again to create a new one |
| `~/.local/share/opencode/` | Sessions and the database | Sessions are lost |

Caches under `/var/cache/opencode-image`, `/run/opencode-image` and `/var/tmp/opencode-image` are container-local and disposable. The image ships nothing under them, and the entrypoint repairs their ownership at start when anything is not the runtime user — the app installs its versioned terminal helper there (`$XDG_CACHE_HOME/opencode/bin/opencode-pty/…`), so a fresh install can create it without help.

## The password

OpenCode's managed mode ignores `OPENCODE_PASSWORD`; it authenticates with the password stored in `service.json`. Every start reconciles the two before the server launches:

| State at start | Result | Log line |
| --- | --- | --- |
| `OPENCODE_PASSWORD` set, nothing stored | Stored | `password: set from OPENCODE_PASSWORD` |
| Set, different from the stored one | Replaced — **paired clients must sign in again** | `password: replaced from OPENCODE_PASSWORD (paired clients must sign in again)` |
| Set, identical to the stored one | File untouched; existing pairings survive | `password: unchanged (already matches OPENCODE_PASSWORD)` |
| Unset, one stored | Kept | `password: using the stored service password (OPENCODE_PASSWORD is not set)` |
| Unset, nothing stored | OpenCode generates one | `password: OpenCode will generate one; read it in …` |

Authentication itself is unchanged: HTTP Basic, username `opencode`, plus that password — so a reverse proxy such as Authentik forward auth keeps working with no change. The shipped template keeps its password field required, so in practice the password is the one you set there; any deployment that sets `OPENCODE_PASSWORD` gets the same behaviour. Rotating it deliberately signs every paired client out, so change it only when you intend to.

## Service state, and how service commands behave

OpenCode records the running service in `~/.local/state/opencode/service.json`, and its mutating service commands (`set`, `unset`, `start`, `stop`, `restart`) **signal the pid recorded there** to stop "the server" before applying a change. In this image that pid is the container's main process, so an unshielded command stops the container; after a recreation the recorded pid belongs to a previous container and can be an unrelated process.

The image therefore:

1. **removes that state file on every server start** (`service state: cleared runtime state left by a previous container instance`);
2. **fronts the CLI with a shim**, first on `PATH`, that gives those commands an empty state directory — so there is no pid to signal and the running service's state is never read or written.

| Command | What it does here | Exit |
| --- | --- | --- |
| `opencode service set <key> …`, `opencode service unset <key>` | Writes `~/.config/opencode/service.json`. The running server is untouched and nothing is stopped or restarted | Upstream's (0 on success) |
| `opencode service start` | Refused: nothing to start — the server is the container's main process and is already running | 1 |
| `opencode service stop` | Refused: stopping it here would stop the container | 1 |
| `opencode service restart` | Refused: restart the container from outside | 1 |
| Everything else (`get`, `status`, `pair`, `serve`, …) | Passed through unchanged | Upstream's |

Each intercepted command prints one `OpenCode container:` line saying what happened and how to apply it, for example:

```text
OpenCode container: service configuration updated (key: remote). The running server was not touched and nothing was stopped or restarted; the change takes effect the next time the container starts, so restart the container to apply it (docker restart <container>).
OpenCode container: not restarting the server - it is this container's main process. Restart the container with your container runtime (docker restart <container>); that also applies any configuration changes.
```

Changes made with `set`/`unset` apply the next time the container starts, so **restart the container** (`docker restart <container>`); recreate it only when its image or environment also changes. A command that fails upstream — an invalid key, an unreachable relay while provisioning — reports the failure, writes nothing, and exits non-zero. Calling the CLI by its absolute path (`/usr/local/bin/opencode`) bypasses the shim; nothing in the image does that.

## Changing configuration

Run the change from anywhere (a terminal in the container, an agent, or a one-shot container) and then restart the container:

```sh
opencode service set remote true     # enable pairing (also false to disable)
opencode service set env OPENTUNNEL_API https://relay.example.com   # private relay
```

The command writes the configuration and exits; the running server is untouched. **Restart the container to apply it** — the next start reads the configuration, and the probe reports what happened.

## Startup log lines

Every line is prefixed `OpenCode container:` and contains no password, route, hostname or pairing link.

| Line | Meaning |
| --- | --- |
| `mode=managed; listening on <host>:<port>; running as <uid>:<gid>` | Which mode, address and identity the server uses |
| `service state: cleared runtime state left by a previous container instance` | A stale state file was removed before anything could act on it |
| `state directories: repaired ownership of <dir>` | Something under a container-local directory was not the runtime user's and was corrected |
| `service configuration: reused \| created \| none stored; OpenCode creates …` | Whether a persisted configuration existed |
| `password: …` | Which of the rules above applied |
| `remote pairing: disabled \| enabled, tunnel identity present \| enabled, no tunnel identity yet (run "opencode pair --remote")` | Persisted pairing state |
| `tools: manifest verified …` or `tools: manifest skipped (recovery mode)` | `devtool` result |
| `remote tunnel: connected (relay reachable; unauthenticated requests are rejected)` | The tunnel is up and still requires authentication |
| `remote tunnel: … not serving within <n>s` or `… reported no relay address within <n>s` | Remote is enabled but the tunnel is not usable |

The tunnel lines come from a one-shot probe that starts automatically when remote pairing is enabled and a device identity exists. It polls for up to about 90 seconds and reports once; it never fails startup. Between starts you can re-run it yourself with `opencode-remote-probe`.

## Remote pairing

Remote access is off by default and stays that way until you enable it:

1. Run `opencode service set remote true`, from a terminal inside the container or anywhere else. It provisions the device identity on the relay (the first time) and writes the configuration without touching the running server; if provisioning fails — an unreachable relay, for example — it reports the failure and writes nothing.
2. Restart the container (`docker restart <container>`). The log should report `remote pairing: enabled, tunnel identity present` and then `remote tunnel: connected …`.
3. Mint a link for the desktop or mobile app from a terminal **inside the running container** — `opencode pair` is safe and leaves the server running. For a link that works through the relay, ask the server itself (this is the same exchange the apps perform and it changes nothing):

   ```sh
   relay=$(curl -s -u "opencode:$PASSWORD" http://127.0.0.1:4096/api/info \
           | jq -r '[.urls[] | select(startswith("https://"))] | first')
   code=$(curl -s -u "opencode:$PASSWORD" -X POST http://127.0.0.1:4096/api/pair | jq -er .code)
   printf '%s/auth/connect/%s\n' "${relay%/}" "$code"
   ```

   Open that link in a browser, or paste it into the app's server-address field. Links work once and expire after five minutes.

A device keeps one tunnel on the relay that created it, so the relay address stays the same across a restart or a recreated container, and paired clients reconnect without pairing again. To move to a different relay, delete the tunnel with the OpenTunnel CLI first, then enable pairing again. `opencode pair --remote` works as well: it enables remote access itself the first time, asking for confirmation (`--yes` without an interactive terminal), and whatever it changes takes effect the next time the container starts.

## When the service configuration is unusable

Startup validates `~/.config/opencode/service.json` with OpenCode's own parser and refuses to start, naming the file and the reason: not valid JSON, not a JSON object, a value of the wrong type, unreadable, not a regular file, or a symbolic link. Recovery:

1. Move the file aside (or delete it).
2. Recreate the container. The file is regenerated, and the password comes from `OPENCODE_PASSWORD` when that variable is set.

## Troubleshooting

- **The web terminal fails with `EACCES … opencode-pty`:** the image predates the ownership fix. As a stopgap run `chown -R <uid>:<gid> /var/cache/opencode-image/opencode`; a recreate discards that, so move to a newer image.
- **The tunnel is not connected:** look for `remote pairing: …` and `remote tunnel: …` in the log, and re-run `opencode-remote-probe` at any time.
- **A change does not seem to apply:** configuration changes take effect the next time the container starts; restart the container, and recreate it if its image or environment also changed.
