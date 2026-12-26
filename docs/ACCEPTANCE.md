# Unraid and GitHub acceptance checklist

CI validates the image, native builds, tool restoration, sibling projects, and backup/rollback on hosted runners. New upstream OpenCode versions are published automatically only after that CI suite passes (`docs/RELEASING.md`); this checklist covers the live Unraid checks that CI cannot run and the checks you use before relying on an automatic release.

## 1. Publish a tested candidate image

1. In GitHub Actions, run **Publish release candidate** (`publish-candidate.yml`) from the tested branch with a tag such as `2.6.6-rc1`.
2. Wait for the `build-and-test` and `publish` jobs to succeed, and note the pushed digest from the workflow summary.
3. While the repository is private, GHCR packages are private by default. On Unraid, sign in to `ghcr.io` with a token that has `read:packages` (or make the candidate package public) before pulling.

## 2. Standalone Unraid template test

If another OpenCode container already runs on this Unraid host, choose a distinct container name, host port, and test appdata/workspace directories so the existing installation stays untouched.

1. Follow [docs/UNRAID.md](UNRAID.md) to install `unraid/opencode.xml` through Unraid’s Docker UI.
2. Set **Repository** to the published candidate tag or digest (for example `ghcr.io/firbykirby/opencode-dev:2.6.6-rc1`).
3. Confirm only two path mappings exist (`/home/opencode` and `/workspace`), networking is `bridge`, and **Privileged** is off.
4. Set `PUID`/`PGID` for your test directories and enter a unique `OPENCODE_PASSWORD`.
5. Start the container, open the **WebUI** link, and sign in with username `opencode`.
6. Verify files created in `/workspace` have the expected Unraid UID/GID and `/home/opencode/.cache` is not created.

## 3. First-release acceptance gates on Unraid

1. **Private GitHub round trip:**
   - Configure a dedicated test SSH key in `/home/opencode/.ssh` (`0700`/`0600`) and sign in with `gh auth login`.
   - Clone a private test repository into `/workspace/<repo>`, edit and test it, commit, and push.
   - Recreate the container from Unraid’s Docker UI, then verify the checkout, `git fetch`/`git push`, and `gh auth status` work without logging in again.
   - Push a Dockerfile or test change and use `gh run list` / `gh run view` from inside OpenCode to confirm GitHub Actions built and tested it.
2. **Persistent tool restoration:**
   - Run `devtool add apt hello` and `devtool add uv-tool ruff`, plus one temporary install (`devtool install apt sl`).
   - Recreate the container from Unraid’s Docker UI.
   - Confirm `hello` and `ruff` return (and sync logs report their installed versions), while `sl` does not.
3. **State continuity, upgrade, and rollback:**
   - Create an OpenCode session, stop the container, and back up the test `/home/opencode` directory.
   - Recreate or switch the Repository field to a second candidate tag/revision; confirm config, sessions, and auth survive.
   - Stop the container, switch back to the prior candidate tag, restore the backup if needed, and verify the session returns.
   - *(Optional, opt-in only)* If testing remote pairing on Unraid, switch to managed mode (`opencode serve --service --hostname 0.0.0.0 --port 4096`), enable remote pairing, recreate the container, and verify the same tunnel hostname and paired client reconnect without re-pairing.
4. **Global agent instructions:**
   - On a home that has no `~/.config/opencode/AGENTS.md`, confirm the container log reports it was seeded and that `~/.config/opencode/AGENTS.md` plus `~/.config/opencode-image/agents.sha256` exist.
   - Open a session in a project that is not this image’s repository and ask how to make a newly installed tool survive recreation. The agent should answer with `devtool add`, and name the two persistent paths, without exploring this repository.
   - Edit the file, recreate, and confirm the edit is intact. Delete it, recreate, and confirm the image wording is seeded again.
5. **Managed service and remote pairing:**
   - On a home with no `~/.config/opencode/service.json`, start the container and confirm the log reports `mode=managed`, `password: set from OPENCODE_PASSWORD`, and `remote pairing: disabled`. Confirm `curl -u opencode:<password> http://<host>:<port>/api/info` returns 200 and the WebUI still answers.
   - Recreate with the same password: confirm `password: unchanged`, and that a credential paired before the recreation still authenticates.
   - Enable remote pairing with `opencode service set remote true` in the container's terminal and confirm it reported a configuration update while the server kept running with the same process id. Restart the container, confirm the log reports `remote tunnel: connected`, pair a browser or app, then confirm the same relay address still works after another restart and after a recreated container, without pairing again.
   - Change the password deliberately: confirm the previously paired credential is rejected and the new password authenticates.
   - Rehearse recovery: corrupt `~/.config/opencode/service.json` and confirm the container refuses to start with an actionable message; move the file aside and confirm a clean start; write garbage into `~/.local/state/opencode/service.json` and confirm startup is unaffected.
   - **Web terminal:** open a terminal for a project in the WebUI and confirm a shell starts. The app installs its terminal helper under `$XDG_CACHE_HOME/opencode/bin/opencode-pty/…`, which is container-local; a fresh install must work with no manual ownership fix. Confirm nothing under `/var/cache/opencode-image`, `/run/opencode-image` or `/var/tmp/opencode-image` belongs to another user.

## 4. Record results

Record the Unraid version, tested candidate tag and digest, and pass/fail status for each gate before moving to Phase 4 release automation.
