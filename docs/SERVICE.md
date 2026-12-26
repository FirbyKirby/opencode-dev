# Managed service, authentication, and remote pairing

This image runs OpenCode as its **managed service** (`opencode serve --service`): the mode the desktop and mobile apps pair with, and the only mode that keeps a remote pairing tunnel connected across restarts and recreation. Any `opencode serve …` command is rewritten to the managed service; the stdio transport is refused.

## What persists, and where

Everything in this list lives under `/home/opencode`, the **Private OpenCode Home** mount — never under `/workspace`:

| Path | Holds | If it is lost |
| --- | --- | --- |
| `~/.config/opencode/service.json` | Service password, `remote` and `remoteAccepted`, optional hostname, port, CORS and environment entries | Regenerated on the next start; the password comes from `OPENCODE_PASSWORD` |
| `~/.local/state/opencode/service.json` | Runtime state (id, pid, url) | Disposable; rewritten on every start |
| `~/.local/share/opentunnel/<profile>/` | Device identity for the tunnel (certificate, key, token, `tunnel.json`) | Pair again to create a new one |
| `~/.local/share/opencode/` | Sessions and the database | Sessions are lost |

Caches under `/var/cache/opencode-image`, `/run/opencode-image` and `/var/tmp/opencode-image` are container-local and disposable.

## The password

OpenCode's managed service ignores `OPENCODE_PASSWORD`; it authenticates with the password stored in `service.json`. Every start reconciles the two before the server launches:

| State at start | Result | Log line |
| --- | --- | --- |
| `OPENCODE_PASSWORD` set, nothing stored | Stored | `password: set from OPENCODE_PASSWORD` |
| Set, different from the stored one | Replaced — **paired clients must sign in again** | `password: replaced from OPENCODE_PASSWORD (paired clients must sign in again)` |
| Set, identical to the stored one | File untouched; existing pairings survive | `password: unchanged (already matches OPENCODE_PASSWORD)` |
| Unset, one stored | Kept | `password: using the stored service password (OPENCODE_PASSWORD is not set)` |
| Unset, nothing stored | OpenCode generates one | `password: OpenCode will generate one; read it in …` |

Authentication itself is unchanged: HTTP Basic, username `opencode`, plus that password — so a reverse proxy such as Authentik forward auth keeps working with no change. Because the Unraid template keeps **Server Password** required, the password is the one you set there. Rotating it deliberately signs every paired client out, so change it only when you intend to.

## Startup log lines

Every line is prefixed `OpenCode container:` and contains no password, route, hostname or pairing link.

| Line | Meaning |
| --- | --- |
| `mode=managed; listening on <host>:<port>; running as <uid>:<gid>` | Which mode, address and identity the server uses |
| `service configuration: reused \| created \| none stored; OpenCode creates …` | Whether a persisted configuration existed |
| `password: …` | Which of the rules above applied |
| `remote pairing: disabled \| enabled, tunnel identity present \| enabled, no tunnel identity yet (run "opencode pair --remote")` | Persisted pairing state |
| `tools: manifest verified …` or `tools: manifest skipped (recovery mode)` | `devtool` result |
| `remote tunnel: connected (relay reachable; unauthenticated requests are rejected)` | The tunnel is up and still requires authentication |
| `remote tunnel: … not serving within <n>s` or `… reported no relay address within <n>s` | Remote is enabled but the tunnel is not usable |

The tunnel lines come from a one-shot probe that starts automatically when remote pairing is enabled and a device identity exists. It polls for up to about 90 seconds and reports once; it never fails startup. Between starts you can re-run it yourself with `opencode-remote-probe`.

## Remote pairing

Remote access is off by default and stays that way until you enable it.

**Do not change service configuration from inside the running container.** A successful `opencode service set …` stops the managed server to apply the change — and here the managed server is the container's main process, so the container stops. Make configuration changes in a **one-shot container** against the same two mounts, then recreate:

```sh
docker run --rm \
  -e PUID=99 -e PGID=100 \
  -v /mnt/user/appdata/opencode:/home/opencode \
  -v /mnt/user/home/opencode:/workspace \
  ghcr.io/firbykirby/opencode-dev:<tag> opencode service set remote true
```

Use the same `PUID`/`PGID` as the template so the file keeps its owner. For a private relay, add `-e OPENTUNNEL_API=https://relay.example.com`. Disable pairing the same way with `opencode service set remote false`. Changing `OPENCODE_PASSWORD` in the template replaces the stored password on the next start and needs no one-shot container.

After you recreate, the server connects the tunnel and the probe reports whether it is really reachable. A device keeps one tunnel on the relay that created it, so the relay address stays the same across restarts and recreation, and paired clients reconnect without pairing again.

To mint links for the desktop and mobile apps, `opencode pair` inside the container is safe: it prints one-time links for the running service and leaves it running. For a link that works through the relay, ask the server itself rather than the CLI — this is the same exchange the desktop app performs and it changes no configuration:

```sh
# in the container's terminal; $PASSWORD is the service password
relay=$(curl -s -u "opencode:$PASSWORD" http://127.0.0.1:4096/api/info \
        | jq -r '[.urls[] | select(startswith("https://"))] | first')
code=$(curl -s -u "opencode:$PASSWORD" -X POST http://127.0.0.1:4096/api/pair | jq -er .code)
printf '%s/auth/connect/%s\n' "${relay%/}" "$code"
```

Open that link in a browser, or paste it into the app's server-address field. Links work once and expire after five minutes.

## When the service configuration is unusable

Startup validates `~/.config/opencode/service.json` with OpenCode's own parser and refuses to start, naming the file and the reason: not valid JSON, not a JSON object, a value of the wrong type, unreadable, not a regular file, or a symbolic link. Recovery:

1. Move the file aside (or delete it).
2. Recreate the container. The file is regenerated, and the password comes from `OPENCODE_PASSWORD` when that variable is set.

A corrupt `~/.local/state/opencode/service.json` never blocks startup; it is disposable. A stale pid in it (the usual case after recreation) is also harmless.
