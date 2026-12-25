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

## Weekly maintenance (Debian and tracked tools)

`maintenance-release.yml` runs weekly (and manually) to keep the image current
for non-OpenCode components:

1. **Detect:** compares pinned `gh`, `uv`, and Node (latest LTS) versions with
   their newest stable releases, and compares the `debian:trixie-slim` base
   digest with the one the previous image was built from (stored in the
   `org.opencontainers.image.base.digest` label).
2. **If anything changed:** bump the tool `ARG`s in the Dockerfile, build with a
   fresh Debian base, and run the full suite.
3. **Publish only on green:** the next immutable `<upstream>-rN` tag plus the
   moving `<upstream>` and `latest` aliases. No GitHub Release is created for
   maintenance revisions; Releases are reserved for new upstream OpenCode
   versions. Failures open an `auto-release` issue and leave `latest` alone.

Because a rebuild pulls `apt` packages fresh, Debian-provided dependencies
(OpenSSL, zlib, compilers, Python, etc.) track the newest versions available in
the release. Tool binaries are official static builds; their `--version`
checks run during the image build and if a future gh/uv/Node fails on this base
(make/run), the build or test suite catches it and nothing is published. The
`gh` authenticated API path is covered by the Unraid acceptance checklist, not
by CI, since the running container has no credential.

## Release notes content

- **Upstream releases** (GitHub Releases) record, for reproducibility: the
  upstream version and changelog link, the immutable image path, the moving
  aliases, the image digest, the **Debian base digest** used, and the pinned
  **gh / uv / Node** versions.
- **Maintenance runs** do not create new Releases; instead they refresh the
  *existing* GitHub Release for that upstream version, updating a
  `<!-- maintenance -->` block that records the newest `-rN`, the Debian base
  digest, and the tool versions of the latest refresh. This keeps the Releases
  tab clean while making every automatic build self-describing.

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