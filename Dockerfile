# agentgateway packaged for Cloudron.
#
# The single source of truth for the upstream version is the AGENTGATEWAY_VERSION build
# argument below. The Cloudron manifest mirrors it in `upstreamVersion`; nothing else
# hardcodes it. See UPGRADING.md before changing it (two release gates apply).
#
# The official agentgateway image is distroless (Chainguard glibc-dynamic). We copy only the
# single binary from it (the admin UI is embedded in that binary) onto cloudron/base. The
# binary requires at most GLIBC_2.39, which cloudron/base:6.0.2 (glibc 2.43) provides with room to
# spare; every version bump must still re-run the linkage gate in UPGRADING.md.

ARG AGENTGATEWAY_VERSION=v1.8.1

# --- Stage 1: the official upstream image, used only as a source for the binary ----------
# Pinned by DIGEST, not by the tag alone: a tag is mutable and a reproducible build is the
# point (field guide). The tag is kept alongside for readability; both move together.
# Digest resolved 2026-12-09 for v1.8.1.
FROM ghcr.io/agentgateway/agentgateway:v1.8.1@sha256:d6298255637ec9712b02287d7eb097dc419dd2093b0946567714b51838b9b695 AS upstream

# --- Stage 1b: Node, for stdio MCP servers launched with npx -----------------------------
# cloudron/base 6 ships no Node (base 5 carried it). The package brings its own, at a versioned
# path of its own so a base bump cannot move it (field guide #291).
# Official Node.js 24.24.0 (security release 2026-12-07) from nodejs.org, checked against the release's SHASUMS256.txt,
# whose signature was verified with the Node release keys (estate evidence). Same paths as the official Docker image.
FROM docker.io/cloudron/base:6.0.2@sha256:3b2c72e405f6e04abd52d22fc285e08710df9e6bdaef3c1850b0c27f00d5bc7b AS node
ARG NODE_VERSION=24.24.0
ARG NODE_SHA256=e18f625c59096773a08eabc889e41a9b44a265478ca3ad36441b66f8216dde17
RUN set -eux; curl -fsSL -o /tmp/node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz"; \
    echo "${NODE_SHA256}  /tmp/node.tar.xz" | sha256sum -c -; \
    tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 --no-same-owner; rm /tmp/node.tar.xz; \
    /usr/local/bin/node --version

# --- Stage 2: the Cloudron app image -----------------------------------------------------
# Pinned by digest per the Cloudron packaging skill (the final stage must be this exact base
# so the file manager, web terminal, and log viewer work). Tag 6.0.2 = this digest.
FROM docker.io/cloudron/base:6.0.2@sha256:3b2c72e405f6e04abd52d22fc285e08710df9e6bdaef3c1850b0c27f00d5bc7b

# cloudron/base:6.0.2 provides gosu, curl, tini and ca-certificates, but no Node.js. We add Node
# (copied from the pinned node image, with npm and npx because the runtime calls them) and two
# pinned, checksum-verified static tools:
#   - uv  : runs uvx-based (Python) MCP servers out of the box.
#   - yq  : lets start.sh re-assert config.adminAddr on every boot (the UI can rewrite the
#           config file, and the genuine admin default binds localhost only).
ARG UV_VERSION=0.11.8
ARG UV_SHA256=56dd1b66701ecb62fe896abb919444e4b83c5e8645cca953e6ddd496ff8a0feb
ARG YQ_VERSION=v4.53.3
ARG YQ_SHA256=fa52a4e758c63d38299163fbdd1edfb4c4963247918bf9c1c5d31d84789eded4

RUN set -eux; \
    # uv + uvx
    curl -fsSL -o /tmp/uv.tar.gz "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-gnu.tar.gz"; \
    echo "${UV_SHA256}  /tmp/uv.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/uv.tar.gz -C /tmp; \
    install -m 0755 /tmp/uv-x86_64-unknown-linux-gnu/uv  /usr/local/bin/uv; \
    install -m 0755 /tmp/uv-x86_64-unknown-linux-gnu/uvx /usr/local/bin/uvx; \
    # yq
    curl -fsSL -o /usr/local/bin/yq "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_amd64"; \
    echo "${YQ_SHA256}  /usr/local/bin/yq" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/yq; \
    rm -rf /tmp/uv.tar.gz /tmp/uv-x86_64-unknown-linux-gnu; \
    # sanity: every runtime tool must resolve in the final image
    uv --version; uvx --version; yq --version; gosu --version

# Node 24.24.0 with npm and npx, at a versioned path, symlinked onto PATH. agentgateway launches
# stdio MCP servers with `npx`, so npm is a RUNTIME dependency, not only a build one.
COPY --from=node /usr/local/bin/node /usr/local/node-24.24.0/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/node-24.24.0/lib/node_modules/npm
RUN set -eux; \
    ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/node-24.24.0/bin/npm; \
    ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/node-24.24.0/bin/npx; \
    ln -s /usr/local/node-24.24.0/bin/node /usr/local/bin/node; \
    ln -s /usr/local/node-24.24.0/bin/npm  /usr/local/bin/npm; \
    ln -s /usr/local/node-24.24.0/bin/npx  /usr/local/bin/npx; \
    ldd /usr/local/node-24.24.0/bin/node; \
    if ldd /usr/local/node-24.24.0/bin/node 2>&1 | grep -q 'not found'; then echo "FATAL: node links a missing library"; exit 1; fi; \
    test "$(/usr/local/node-24.24.0/bin/node --version)" = "v24.24.0"; \
    /usr/local/node-24.24.0/bin/npm --version; \
    /usr/local/node-24.24.0/bin/npx --version; \
    node --version; npm --version; npx --version; \
    echo "BUILD GATE OK: node v24.24.0, npm and npx at the runtime path"

# The agentgateway binary (UI embedded). /app/code is read-only at runtime.
COPY --from=upstream /app/agentgateway /app/code/agentgateway

# Package entrypoint and the default config that start.sh seeds into /app/data on first run.
COPY start.sh /app/code/start.sh
COPY config/config.yaml /app/code/config.yaml
RUN chmod 0755 /app/code/agentgateway /app/code/start.sh

# Record the pinned upstream version in the image for debuggability and log output.
ARG AGENTGATEWAY_VERSION
ENV AGENTGATEWAY_VERSION=${AGENTGATEWAY_VERSION}

LABEL org.opencontainers.image.title="agentgateway-cloudron" \
      org.opencontainers.image.description="agentgateway (MCP and LLM proxy) packaged for Cloudron" \
      org.opencontainers.image.licenses="Apache-2.0"

WORKDIR /app/code

# start.sh runs as root, prepares /app/data, then drops to the cloudron user via gosu.
CMD [ "/app/code/start.sh" ]
