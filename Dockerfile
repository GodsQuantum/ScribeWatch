# syntax=docker/dockerfile:1

FROM node:24.20.0-trixie-slim@sha256:50c3b2f6988dfc307b86e5301d69611af31f4789bdf232863b07d3b02fe55ae0 AS frontend
WORKDIR /src/frontend
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci
COPY frontend/ ./
# One cross-language contract test reads the embedded backend source.
# Include only that source file in the ephemeral frontend build stage;
# it is not copied to the runtime image.
COPY src/api/embedded.rs /src/src/api/embedded.rs
RUN npm run check && npm test && npm run build

FROM rust:1.100.0-trixie@sha256:e84068000361bf3d4a5ba2b7647f62893528b1eb9f847d7a23b493f5ce8ea254 AS builder
ARG TARGETARCH
WORKDIR /src
COPY rust-toolchain.toml ./
RUN apt-get update \
 && apt-get install -y --no-install-recommends musl-tools \
 && rm -rf /var/lib/apt/lists/* \
 && case "$TARGETARCH" in \
      amd64) target=x86_64-unknown-linux-musl ;; \
      arm64) target=aarch64-unknown-linux-musl ;; \
      *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
 && rustup target add "$target" \
 && printf '%s' "$target" >/tmp/rust-target
COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN target="$(cat /tmp/rust-target)" \
 && cargo build --release --locked --target "$target" \
 && mkdir -p /out \
 && cp "target/$target/release/scribewatch" /out/scribewatch

FROM alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc AS runtime
ENV SCRIBEWATCH_HOST=0.0.0.0 \
    SCRIBEWATCH_PORT=3000 \
    SCRIBEWATCH_CONFIG_DIR=/config \
    SCRIBEWATCH_DATA_DIR=/data \
    SCRIBEWATCH_DIST_DIR=/app/frontend \
    SCRIBEWATCH_ALLOWED_ROOTS=/media \
    HOME=/tmp \
    XDG_CACHE_HOME=/tmp/.cache
RUN apk add --no-cache \
      ca-certificates curl ffmpeg font-dejavu font-noto-cjk pandoc weasyprint py3-pip \
 && pip install --break-system-packages --no-cache-dir --upgrade "weasyprint==70.0" \
 && apk del py3-pip \
 && weasyprint --version | grep -F "70.0" \
 && addgroup -S -g 1000 scribewatch \
 && adduser -S -D -H -u 1000 -G scribewatch scribewatch \
 && mkdir -p /app/frontend /config /data /media /tmp/.cache \
 && chown -R 1000:1000 /config /data /media /tmp/.cache \
 && fc-cache -f
WORKDIR /app
COPY --from=builder /out/scribewatch /app/scribewatch
COPY --from=frontend /src/frontend/build /app/frontend
USER 1000:1000
EXPOSE 3000
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["curl","--fail","--silent","--show-error","http://127.0.0.1:3000/api/v1/health"]
ENTRYPOINT ["/app/scribewatch"]
