# Installing OpenCode on Unraid

The [Docker template](../unraid/opencode.xml) is designed for a standalone OpenCode installation. Images are published to GHCR as immutable `<upstream>-rN` tags with moving `<upstream>` and `latest` aliases, plus `-rcN` candidates for testing same-version image changes (see [Releasing](RELEASING.md)). Pin a tested revision if you prefer to control updates, and use dedicated folders when testing a candidate. Do not change a working installation to try a candidate.

## Install without Community Applications

1. Download `unraid/opencode.xml` from the project repository. On Unraid, save the XML as `my-opencode.xml` in `/boot/config/plugins/dockerMan/templates-user/` (use a different filename if it already exists). This is a manual operator step; do not overwrite an existing template.
2. In Unraid’s **Docker** tab, choose **Add Container** and select the OpenCode user template. Check that the **Repository** points to a published image you intend to run. Pin a tested revision if you prefer to control updates.
3. Set **Private OpenCode Home** to a dedicated appdata directory and **Workspace** to the parent directory of your project repositories. Choose two different host folders; do not select the same folder twice or place one inside the other. Those are the only two path mappings. Leave broad appdata, system directories, and the Docker socket unmapped.
4. Choose a unique **Server Password** and keep it stable across recreations. On first start the container stores it as OpenCode's managed service password and keeps the two in sync; changing it later signs paired clients out. Set the host **Web UI Port**, and set **User ID** and **Group ID** to an identity that can write to both directories. The example uses `99:100`; match your filesystem rather than recursively changing ownership on the host. Set **Timezone** to your IANA zone (e.g. `America/Chicago`) so OpenCode and tools report local time; without it the container defaults to UTC. If an existing container uses the same name, port, or appdata, choose distinct values for this installation.
5. Apply the template. Use the **WebUI** entry to connect with username `opencode`. Keep the service on a trusted network. The template does not enable public remote access.

When using a template variable for the password, treat Unraid template configuration and backups as sensitive. Do not publish a populated template. Keep the private home out of Git. For upgrades or rollback, back up the private home while OpenCode is stopped; the most recent database may not be readable by an older image.

If startup reports a bad tool manifest, add a temporary Unraid variable `OPENCODE_SKIP_TOOL_SYNC=1` and recreate. Repair the selections as described in [Tool persistence](TOOLS.md), then remove the variable and recreate again. Do not use recovery mode as the normal deployment setting.

## Managed service and remote pairing

The container runs OpenCode's **managed service**, so you need no extra arguments and no template change: that mode is what the desktop and mobile apps pair with, and what keeps a remote pairing tunnel connected across restarts and recreation. Startup logs one `OpenCode container:` line each for mode, password source, remote-pairing state, tools, and — when pairing is enabled — whether the tunnel is really reachable. [Managed service, authentication, and remote pairing](SERVICE.md) is the full reference, including:

- how `OPENCODE_PASSWORD` and the stored service password are reconciled;
- why `opencode service set …` writes configuration only and never affects the running server, why `start`/`stop`/`restart` are refused with an explanation, and why you restart the container to apply a change (recreate it when its image or environment changes);
- minting pairing links for the apps;
- what to do when the service configuration becomes unusable, and why an image older than the ownership fix cannot open a WebUI terminal (`EACCES … opencode-pty`).

## Adding projects to the workspace

Both mounts must be writable by the runtime **User ID** and **Group ID**. The container runs as a non-root user, so it cannot write files owned by root, and Git refuses to operate on a repository whose owner differs from that user.

- Preferred: create or clone projects **from inside the container** (an OpenCode terminal or agent shell). Files are created as the runtime user, and no correction is ever needed.
- If a project is created or copied on the host by a root process (a root terminal, `cp`, extracting an archive), correct it once from the Unraid host with the numeric identity from the template (`99:100` in the examples):

  ```sh
  chown -R 99:100 /mnt/user/home/opencode/<project>
  ```

  This changes ownership only, never permissions. It is deliberately an operator step: the container never changes ownership under either mount. The exception is a deliberately unreadable directory such as a secrets folder, which you can leave root-owned to keep it out of the agent’s reach until a task needs it.

CI validates the XML structure and mount contract. An actual import and deployment through the Unraid UI remains a separate, authorized acceptance test.
