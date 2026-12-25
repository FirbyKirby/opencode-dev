# Releasing

The image is released automatically from stable upstream OpenCode releases.
This page describes the automation and what you as the operator need to know.

## Automatic path (upstream updates)

`.github/workflows/upstream-release.yml` runs daily and manually:

1. **Detect:** compare the newest stable `anomalyco/opencode` release with the
   `OPENCODE_VERSION` pinned in the Dockerfile.
2. **Build + test:** build the `linux/amd64` image with the new version and run
   the full suite (smoke, persistence/recipes, native builds/workflows). The
   tested image is saved as a CI artifact.
3. **Publish (only if all tests pass):** commit the version bump to `main`
   (unless already at that version), then push:
   - `ghcr.io/firbykirby/opencode-dev:<upstream>-rN` (immutable; `N` = next
     revision for that upstream version),
   - `ghcr.io/firbykirby/opencode-dev:<upstream>` (moves within that version),
   - `ghcr.io/firbykirby/opencode-dev:latest` (moves),
   - a GitHub Release named `<upstream>-rN` created at the bumped commit,
     whose notes record the exact tested image digest.

If the build or any test fails, nothing is published and `latest` is untouched;
a GitHub issue is opened (label `auto-release`) and GitHub's normal failed-run
notification alerts you.

Keep your Unraid template pointed at `latest` if you want updates automatically.
Rolling back means selecting a previous `-rN` tag/digest; the moving `latest`
alias never moves backward by itself.

## Fix-only candidates (same upstream version)

Changes to the image that do not bump the OpenCode version (tooling, entrypoint,
documentation) go through the normal PR flow and land on `main`. To test one
before the next automatic release, run **Publish release candidate** and use the
resulting `-rcN` tag on Unraid (`docs/ACCEPTANCE.md`). Candidates never touch
`latest` or stable `-rN` tags and are superseded by the next stable build.

## Manual override

Run **Upstream release** with `force: true` to build and publish the currently
pinned upstream version without waiting for a new one (for example, to seed the
first stable release after fixing image tooling). It respects the revision
counter and never overwrites an existing `-rN`.

## Tags

| Tag | Meaning | Mutable |
| --- | --- | --- |
| `2.6.6-r1` | Immutable derivative build of upstream 2.6.6 | Never overwritten |
| `2.6.6` | Newest tested build of upstream 2.6.6 | Moves within the version |
| `latest` | Newest tested stable upstream version | Moves |
| `2.6.6-rcN` | Pre-release candidate for manual Unraid testing | Never promoted to stable automatically |

"Tested" means the full CI suite in `upstream-release.yml` passed on that exact
build. A checksum-verified upstream archive, matching upstream image versions,
and the derivative revision are recorded in the image labels.