# Go dependencies are verified against go.sum; SQLCipher source and FTS5
# behavior are verified by the repository's reference build script.
# For an immutable toolchain base, override GO_IMAGE with a reviewed digest.
ARG GO_IMAGE=golang:1.26-bookworm
FROM ${GO_IMAGE} AS build

ENV CGO_ENABLED=1 GOTOOLCHAIN=local LC_ALL=C
WORKDIR /src
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl libssl-dev pkg-config \
    && rm -rf /var/lib/apt/lists/*

COPY scripts/build-sqlcipher.sh /build-sqlcipher.sh
RUN mkdir /tmp/sqlcipher-source \
    && TMPDIR=/tmp/sqlcipher-source sh /build-sqlcipher.sh /opt/sqlcipher \
    && cp /tmp/sqlcipher-source/*/src/LICENSE.md /sqlcipher-license.md

COPY go.mod go.sum ./
RUN go mod download && go mod verify
COPY cmd/ ./cmd/
COPY internal/ ./internal/
ENV PKG_CONFIG_PATH=/opt/sqlcipher/lib/pkgconfig
RUN CGO_CFLAGS="-I/opt/sqlcipher/include/sqlcipher" \
    CGO_LDFLAGS="-L/opt/sqlcipher/lib -Wl,-rpath,/opt/sqlcipher/lib" \
    go build -mod=readonly -trimpath -buildvcs=false -tags=netgo,osusergo \
      -ldflags="-s -w" -o /p4player-vps ./cmd/p4player-vps

# Install only the ELF dependency closure and CA certificates into scratch.
COPY scripts/package-rootfs.sh /package-rootfs.sh
RUN set -eu; \
    sh /package-rootfs.sh /p4player-vps /rootfs; \
    install -D -m 0644 /sqlcipher-license.md /rootfs/usr/share/licenses/sqlcipher/LICENSE.md; \
    install -D -m 0644 "$(go env GOROOT)/LICENSE" /rootfs/usr/share/licenses/go/LICENSE; \
    install -D -m 0644 /usr/share/doc/libc6/copyright /rootfs/usr/share/licenses/glibc/copyright; \
    install -D -m 0644 /usr/share/doc/libssl3/copyright /rootfs/usr/share/licenses/openssl/copyright; \
    (chroot --userspec=65532:65532 /rootfs /usr/local/bin/p4player-vps serve --help \
      > /tmp/help 2>&1 || [ "$?" -eq 1 ]); \
    grep -q -- '-data-dir' /tmp/help

FROM scratch
LABEL org.opencontainers.image.title="P4Player VPS" \
      org.opencontainers.image.licenses="AGPL-3.0-only"
COPY --from=build /rootfs/ /
USER 65532:65532
EXPOSE 8443/tcp
ENTRYPOINT ["/usr/local/bin/p4player-vps"]
CMD ["serve", "--help"]
