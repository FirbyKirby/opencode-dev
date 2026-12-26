FROM debian:trixie-slim AS downloads

ARG TARGETARCH
ARG OPENCODE_VERSION=2.6.7
ARG GH_VERSION=2.108.0
ARG UV_VERSION=0.14.0
ARG NODE_VERSION=26.15.1

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
    && rm -rf /var/lib/apt/lists/*
COPY scripts/fetch-tools.sh /usr/local/bin/fetch-tools
COPY LICENSES/opencode-LICENSE.txt /in/licenses/opencode/LICENSE
COPY LICENSES/uv-LICENSE-MIT.txt /in/licenses/uv/LICENSE-MIT
COPY LICENSES/uv-LICENSE-APACHE.txt /in/licenses/uv/LICENSE-APACHE
RUN test "$TARGETARCH" = amd64 \
    && sh /usr/local/bin/fetch-tools "$OPENCODE_VERSION" "$GH_VERSION" "$UV_VERSION" "$NODE_VERSION"

FROM debian:trixie-slim

ARG OPENCODE_VERSION=2.6.7
ARG OPENCODE_REVISION=r0
ARG OPENCODE_BASE_DIGEST=unknown
ARG NODE_VERSION=26.15.1
LABEL org.opencontainers.image.title="OpenCode on Debian" \
      org.opencontainers.image.source="https://github.com/FirbyKirby/opencode-dev" \
      org.opencontainers.image.version="${OPENCODE_VERSION}" \
      org.opencontainers.image.revision="${OPENCODE_REVISION}" \
      org.opencontainers.image.base.digest="${OPENCODE_BASE_DIGEST}" \
      org.opencontainers.image.node.version="${NODE_VERSION}"

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash bash-completion bzip2 ca-certificates coreutils curl diffutils \
        fd-find file findutils fzf gawk git git-lfs gnupg grep jq less nano \
        openssh-client patch ripgrep rsync sed sqlite3 tar tree unzip vim-tiny wget xz-utils zip zstd \
        dnsutils iproute2 iputils-ping lsof netcat-openbsd procps psmisc strace \
        tzdata \
        build-essential cmake ninja-build pkg-config libffi-dev libssl-dev zlib1g-dev \
        python3 python3-dev python3-pip python3-venv python-is-python3 \
        gosu sudo tini util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && ln -snf /usr/share/zoneinfo/Etc/UTC /etc/localtime \
    && echo Etc/UTC > /etc/timezone \
    && groupadd --gid 1000 opencode \
    && useradd --uid 1000 --gid opencode --home-dir /home/opencode --no-create-home --shell /bin/bash opencode \
    && install -d -m 0755 /home/opencode /workspace \
    && printf '%s\n' 'opencode ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/opencode \
    && chmod 0440 /etc/sudoers.d/opencode \
    && visudo -cf /etc/sudoers.d/opencode \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && ln -s opencode /usr/local/bin/opencode2

COPY --from=downloads /out/bin/ /usr/local/bin/
COPY --from=downloads /out/licenses/ /usr/share/licenses/
COPY --from=downloads /out/node/ /opt/node/
COPY --chmod=0755 scripts/entrypoint.sh /usr/local/bin/opencode-entrypoint
COPY --chmod=0755 scripts/devtool.py /usr/local/bin/devtool
COPY --chmod=0755 scripts/seed-agents.sh /usr/local/bin/opencode-seed-agents
COPY --chmod=0755 scripts/service-prepare.sh /usr/local/bin/opencode-service-prepare
# Front for the CLI that keeps mutating service commands from acting on the
# running server. It is first on PATH, so every context gets it by default.
COPY --chmod=0755 scripts/opencode-shim /opt/opencode-image/bin/opencode
COPY --chmod=0755 scripts/opencode-shim /opt/opencode-image/bin/opencode2
COPY --chmod=0755 scripts/remote-probe.sh /usr/local/bin/opencode-remote-probe
# Global agent instructions, seeded into the mounted home by the entrypoint.
# This file is loaded into every session's context, so keep it small.
COPY --chmod=0644 image/container-agents.md /usr/local/share/opencode-image/AGENTS.md
RUN install -d /var/lib/opencode-image \
    && cat /proc/sys/kernel/random/uuid > /var/lib/opencode-image/build-id

# The final stage needs NODE_VERSION for the ENV default below; the downloads
# stage pins the actual archive. Mirror the value here.
ENV HOME=/home/opencode \
    SHELL=/bin/bash \
    LANG=C.UTF-8 \
    EDITOR=nano \
    OPENCODE_NODE_VERSION=${NODE_VERSION} \
    BUN_RUNTIME_TRANSPILER_CACHE_PATH=0 \
    PATH=/opt/opencode-image/bin:/opt/node/bin:$PATH \
    XDG_CACHE_HOME=/var/cache/opencode-image \
    XDG_RUNTIME_DIR=/run/opencode-image \
    TMPDIR=/var/tmp/opencode-image \
    UV_CACHE_DIR=/var/cache/opencode-image/uv \
    UV_TOOL_DIR=/var/lib/opencode-image/uv-tools \
    UV_TOOL_BIN_DIR=/var/lib/opencode-image/bin \
    UV_PYTHON_INSTALL_DIR=/var/lib/opencode-image/uv-python \
    UV_PYTHON_BIN_DIR=/var/lib/opencode-image/bin \
    NPM_CONFIG_CACHE=/var/cache/opencode-image/npm \
    GOPATH=/var/lib/opencode-image/go \
    GOCACHE=/var/cache/opencode-image/go \
    GOTOOLCHAIN=auto \
    CARGO_HOME=/var/lib/opencode-image/cargo \
    RUSTUP_HOME=/var/lib/opencode-image/rustup

# Interactive bash shells started with docker exec (not through the entrypoint)
# inherit only the image PATH. Put the generated tool directory on PATH for
# interactive, non-root shells so manifest-installed commands like uv tools are
# immediately available. Root initialization keeps its own fixed PATH
# (scripts/entrypoint.sh), and servers get the tool dir via the entrypoint.
RUN printf '%s\n' \
    'if [ -d "${UV_TOOL_BIN_DIR:-}" ] && [ "$(id -u 2>/dev/null)" != 0 ]; then' \
    '  case ":$PATH:" in *":$UV_TOOL_BIN_DIR:"*) ;; *) export PATH="$PATH:$UV_TOOL_BIN_DIR" ;; esac' \
    'fi' >> /etc/bash.bashrc

RUN set -eu; \
    for command in opencode opencode2; do \
        reported=$("$command" --version); \
        case "$reported" in \
            "$OPENCODE_VERSION"|"opencode v$OPENCODE_VERSION") printf '%s: %s\n' "$command" "$reported" ;; \
            *) printf '%s reported unexpected version: %s\n' "$command" "$reported" >&2; exit 1 ;; \
        esac; \
    done; \
    gh --version; uv --version; node --version; npm --version; \
    instructions=/usr/local/share/opencode-image/AGENTS.md; \
    test -s "$instructions"; \
    size=$(wc -c < "$instructions"); \
    if [ "$size" -gt 1000 ]; then \
        printf 'Global agent instructions are %s bytes; they load into every session, so keep them under 1000.\n' "$size" >&2; \
        exit 1; \
    fi; \
    printf 'global agent instructions: %s bytes\n' "$size"; \
    scratch=$(mktemp -d); \
    ( HOME="$scratch" opencode service get remote >/dev/null ) \
        || { printf 'Managed service support is not available in this build.\n' >&2; exit 1; }; \
    rm -rf "$scratch"

# Build-time checks run the CLI as root, which creates state under the
# container-local directories this image hands to the runtime user. Ship none
# of it: the entrypoint recreates these directories with the right ownership.
RUN rm -rf /var/cache/opencode-image /run/opencode-image /var/tmp/opencode-image

WORKDIR /home/opencode
EXPOSE 4096
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/opencode-entrypoint"]
CMD ["opencode", "serve", "--service", "--hostname", "0.0.0.0", "--port", "4096"]
