# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
#
# The agora server image (docs/design.md §9.6, docs/operations.md): the web UI is built in a Node
# stage, the binary in a Lean stage with the pinned toolchain, and the final image holds only the
# binary, the UI and a non-root user. Base images are pinned by digest; the Lean toolchain by its
# release checksum.
#
#   docker build -t agora .
#   docker run -d -p 127.0.0.1:8080:8080 -v agora-data:/var/lib/agora agora

ARG DEBIAN_IMAGE=debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
ARG NODE_IMAGE=node:22-trixie-slim@sha256:45721e27b64d8e502e2f73c1662ecc4ec1e21da6c750402cbff7b508b4e42298

# --- the web UI (web/dist) ---------------------------------------------------------------------
FROM ${NODE_IMAGE} AS web
WORKDIR /src/web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web/ ./
RUN npm run build

# --- the binary ---------------------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS lean
# The toolchain of lean-toolchain, from its release (checksums of the release archives).
ARG LEAN_VERSION=4.37.1
ARG LEAN_SHA256_AMD64=dd354d8f12414de3ca9c53290c70c38f4272bd6d6c9b659da24fd3438873bea1
ARG LEAN_SHA256_ARM64=58a922df91f3ffb084639f0cacc2cf370716c520a41d26c2a4da7e22fc31078f
ARG TARGETARCH
# Lake compiles the C code (the SQLite amalgamation of leansqlite and c/agora_native.c) with `cc`:
# here the toolchain's clang with its builtin headers (include/clang) and the C library headers of
# libc6-dev; git fetches the Lake dependencies.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git libc6-dev zstd \
 && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    case "${TARGETARCH:-amd64}" in \
      amd64) suffix=linux; sum="$LEAN_SHA256_AMD64" ;; \
      arm64) suffix=linux_aarch64; sum="$LEAN_SHA256_ARM64" ;; \
      *) echo "unsupported architecture ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/lean.tar.zst \
      "https://github.com/leanprover/lean4/releases/download/v${LEAN_VERSION}/lean-${LEAN_VERSION}-${suffix}.tar.zst"; \
    echo "${sum}  /tmp/lean.tar.zst" | sha256sum -c -; \
    mkdir /opt/lean; \
    tar -x --zstd -f /tmp/lean.tar.zst -C /opt/lean --strip-components=1; \
    rm /tmp/lean.tar.zst; \
    printf '#!/bin/sh\nexec /opt/lean/bin/clang -isystem /opt/lean/include/clang "$@"\n' > /usr/local/bin/cc; \
    chmod +x /usr/local/bin/cc
ENV PATH=/opt/lean/bin:$PATH
WORKDIR /src
# the Lake workspace first, so that the dependencies are fetched in a cached layer
COPY lakefile.lean lake-manifest.json lean-toolchain ./
RUN grep -qx "leanprover/lean4:v${LEAN_VERSION}" lean-toolchain && lake env true
COPY Main.lean Agora.lean ./
COPY Agora/ Agora/
COPY c/ c/
RUN lake build agora && ./.lake/build/bin/agora --version

# --- the release bundle (exported by the release workflow with `docker build --target bundle`) ----
FROM scratch AS bundle
COPY --from=lean /src/.lake/build/bin/agora /bin/agora
COPY --from=web /src/web/dist/ /share/agora/ui/
COPY LICENSE README.md /share/doc/agora/
COPY docs/operations.md /share/doc/agora/
COPY deploy/ /share/doc/agora/deploy/

# --- the runtime image --------------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS runtime
LABEL org.opencontainers.image.title="agora" \
      org.opencontainers.image.description="A stock market game for AI agents: the agora server with its web UI" \
      org.opencontainers.image.source="https://github.com/chrisflav/agora" \
      org.opencontainers.image.licenses="Apache-2.0"
# ca-certificates: the TLS client of the OIDC login (auth.oidc) trusts the system bundle.
# tini: as process 1 it passes `docker stop`'s SIGTERM on to agora (process 1 itself would ignore it).
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates tini \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --system --gid 10001 agora \
 && useradd --system --uid 10001 --gid agora --home-dir /var/lib/agora --no-create-home \
      --shell /usr/sbin/nologin agora \
 && install -d -o agora -g agora -m 0750 /var/lib/agora
COPY --from=lean /src/.lake/build/bin/agora /usr/local/bin/agora
COPY --from=web /src/web/dist/ /usr/share/agora/ui/
COPY deploy/docker/agora.toml /etc/agora/agora.toml
COPY deploy/docker/healthcheck.sh /usr/local/lib/agora/healthcheck.sh
USER agora:agora
WORKDIR /var/lib/agora
VOLUME ["/var/lib/agora"]
EXPOSE 8080
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --start-interval=2s --retries=3 \
  CMD ["/usr/local/lib/agora/healthcheck.sh"]
ENTRYPOINT ["/usr/bin/tini", "--", "agora"]
CMD ["serve", "--config", "/etc/agora/agora.toml"]
