FROM docker.io/oven/bun:1.5.0@sha256:01967713f1169462f5d7a800801b3371a1061262bb44b9425a9049cee5d8eed8 AS pins
ARG TARGETARCH
ARG ZIG_VERSION=0.17.0
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git xz-utils zstd \
 && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    case "${TARGETARCH:-$(dpkg --print-architecture)}" in \
      amd64) zig_arch=x86_64; zig_sha256=1cbe9df9f27e6b78d14ccbca43b6703a404ef79ef1c463de901d7f088d4e2026 ;; \
      arm64) zig_arch=aarch64; zig_sha256=9e8d11661d4ae3bd57702a3832781e23ad151dde5798e16a5ccd503f65234ff8 ;; \
      *) echo "no pinned Zig for ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    tarball="zig-${zig_arch}-linux-${ZIG_VERSION}.tar.xz"; \
    curl -fsSLo "/tmp/${tarball}" "https://ziglang.org/download/${ZIG_VERSION}/${tarball}"; \
    echo "${zig_sha256}  /tmp/${tarball}" | sha256sum -c -; \
    mkdir /opt/zig; \
    tar -xJf "/tmp/${tarball}" -C /opt/zig --strip-components=1; \
    rm "/tmp/${tarball}"; \
    ln -s /opt/zig/zig /usr/local/bin/zig; \
    zig version
WORKDIR /src
COPY engines/pins.json engines/
COPY vendor/avalanche-web-abi2/abi.json vendor/avalanche-web-abi2/
COPY src/lib/pins/abi-check.ts src/lib/pins/catalogue-source.ts src/lib/pins/types.ts src/lib/pins/
COPY scripts/build-pins.sh scripts/build-avalanche-wasm.sh scripts/check-abi.ts scripts/pins-catalogue.ts scripts/
RUN --mount=type=cache,id=avalanche-web-zig,target=/root/.cache/zig \
    --mount=type=cache,id=avalanche-web-git,target=/var/cache/avalanche \
    AVALANCHE_GIT_CACHE=/var/cache/avalanche/avalanche.git scripts/build-pins.sh /pins

FROM docker.io/oven/bun:1.5.0@sha256:01967713f1169462f5d7a800801b3371a1061262bb44b9425a9049cee5d8eed8 AS site
WORKDIR /src
RUN chown bun:bun /src
USER bun
COPY --chown=bun:bun package.json bun.lock bunfig.toml ./
RUN bun install --frozen-lockfile
COPY --chown=bun:bun . .
RUN bun run check
RUN bun run lint
RUN bun run test
RUN bun run build
RUN bun scripts/write-csp-header.ts build csp.caddy

FROM docker.io/library/caddy:2.11.4@sha256:0c994536bddb66445885237f1a5dcc1916bccea922661c76b4e9fc24061f9b52
ARG SOURCE_COMMIT=unknown
LABEL org.opencontainers.image.source="https://github.com/SnowballSH/avalanche-web" \
      org.opencontainers.image.revision="${SOURCE_COMMIT}" \
      org.opencontainers.image.version="${SOURCE_COMMIT}" \
      org.opencontainers.image.title="avalanche-web" \
      org.opencontainers.image.description="Avalanche Web: a static site running the Avalanche chess engine in the browser" \
      org.opencontainers.image.url="https://avalanche.snowballsh.com" \
      org.opencontainers.image.documentation="https://github.com/SnowballSH/avalanche-web/blob/main/docs/image.md" \
      org.opencontainers.image.vendor="SnowballSH" \
      org.opencontainers.image.licenses="GPL-3.0-only"
RUN apk add --no-cache libcap \
 && setcap -r /usr/bin/caddy \
 && apk del libcap \
 && addgroup -S -g 10001 avalanche \
 && adduser -S -D -H -u 10001 -G avalanche -h /nonexistent -s /sbin/nologin avalanche
COPY Caddyfile.container /etc/caddy/Caddyfile
COPY --from=site /src/csp.caddy /etc/caddy/csp.caddy
COPY --from=site /src/build /srv
COPY --from=pins /pins/engines /srv/engines
USER 10001:10001
EXPOSE 8080
