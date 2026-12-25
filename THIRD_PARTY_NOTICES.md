# Third-party notices

This project redistributes a Debian-based container image that includes the
following components. This project's own code and documentation are licensed
under the MIT License (see `LICENSE`). Upstream components remain under their
own licenses; the copyright and permission notices required for redistribution
are shipped inside the published image under `/usr/share/licenses/` where the
releases provided them, and under Debian's `/usr/share/doc/<package>/copyright`
for packages installed from Debian repositories.

| Component | Version shipped | License | Notice location |
| --- | --- | --- | --- |
| OpenCode (anomalyco/opencode) | tracked upstream release (see image labels) | MIT | `LICENSES/opencode-LICENSE.txt` and `/usr/share/licenses/opencode/` in the image |
| GitHub CLI (cli/cli) | pinned `GH_VERSION` in the Dockerfile | MIT | `/usr/share/licenses/gh/` in the image |
| uv (astral-sh/uv) | pinned `UV_VERSION` in the Dockerfile | MIT OR Apache-2.0 | `LICENSES/uv-LICENSE-*.txt` and `/usr/share/licenses/uv/` in the image |
| Node.js (nodejs.org) | pinned `NODE_VERSION` in the Dockerfile | MIT (with third-party notices) | `/usr/share/licenses/node/` in the image |
| OpenCode logo (template icon) | `unraid/opencode.png`, sourced from the official OpenCode project branding | © OpenCode project / Anomaly | Used for identification in the Unraid template only |
| ripgrep, fd-find, jq, fzf, sqlite3, and Debian packages | Debian trixie repositories | See each package | `/usr/share/doc/<package>/copyright` in the image |

Debian package archives and their license metadata are fetched from official
Debian repositories at image build time. The release archives for GitHub CLI
and Node.js supply their own license files, which are copied verbatim into the
image. OpenCode's binary release archive and uv's release tarball do not
include a `LICENSE`, so their exact upstream license texts are stored in this
repository under `LICENSES/` and copied into the image instead.

If a component is missing from this notice or a license file did not make it
into the image, open an issue so the distribution can be corrected before
publishing.
