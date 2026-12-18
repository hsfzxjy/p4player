# Minimal Docker deployment

Build with `server/vps` as the context so the Docker allowlist excludes
local deployments, credentials and data:

```sh
docker build -t p4player-vps:test server/vps
```

The final image uses `scratch` and contains only the VPS executable, its
runtime library dependencies and the CA bundle. SQLCipher is built from
the repository's checksum-pinned source with FTS5 enabled. The runtime
has no shell, compiler or package manager. The image defaults to a
non-root user, UID/GID 65532. An isolated test may override that with a
non-root host UID/GID so it can write a private bind-mounted directory.

## Building without registry access

If the deployment host cannot reach the base-image registry, build and test
the image on another Linux machine, then move it with `docker save` and
`docker load`. When the build machine itself has no registry access, use the
[reference Linux build](README.md#build) and a locally available Go toolchain.
Build with the verified SQLCipher include/library flags, plus the normalized
runtime path below:

```sh
cd server/vps
export SQLCIPHER_PREFIX="$HOME/.local/p4player-sqlcipher"
export PKG_CONFIG_PATH="$SQLCIPHER_PREFIX/lib/pkgconfig"
export CGO_CFLAGS="-I$SQLCIPHER_PREFIX/include/sqlcipher"
export CGO_LDFLAGS="-L$SQLCIPHER_PREFIX/lib -Wl,-rpath,/opt/sqlcipher/lib"
go build -mod=readonly -trimpath -buildvcs=false -tags=netgo,osusergo \
  -ldflags="-s -w" -o /tmp/p4player-vps ./cmd/p4player-vps
# Use a new absolute output directory.
sh scripts/package-rootfs.sh /tmp/p4player-vps /tmp/p4player-runtime "$SQLCIPHER_PREFIX/lib"
tar -C /tmp/p4player-runtime -cf - . | docker import \
  --change 'USER 65532:65532' \
  --change 'ENTRYPOINT ["/usr/local/bin/p4player-vps"]' \
  --change 'CMD ["serve","--help"]' \
  --change 'EXPOSE 8443/tcp' - p4player-vps:test

docker save p4player-vps:test | gzip > p4player-vps-test.tar.gz
sha256sum p4player-vps-test.tar.gz
# Verify the same SHA-256 on the receiving host before docker load.
```

Use the same architecture as the destination. Mount a writable /data volume
owned by the container user; the image needs no write access outside the
configured volumes or temporary filesystem.

## Loopback-only test instance

Use separate data, key and certificate directories. Generate the raw 32-byte
wrapping key and node seed once; never replace them on an existing database
or put them in the image. The following example assumes a TLS certificate
valid for IP address `127.0.0.1` has already been provisioned; the private CA key,
if using a test CA, does not belong in the container.

```sh
root="$HOME/p4player/test"
umask 077
mkdir -p "$root/data" "$root/keys" "$root/runtime"
# Only for a new, empty deployment. Preserve existing keys on all restarts.
test ! -e "$root/keys/wrapping.key" && openssl rand -out "$root/keys/wrapping.key" 32
test ! -e "$root/keys/node.key" && openssl rand -out "$root/keys/node.key" 32

docker run -d --name p4player-vps-test --restart unless-stopped \
  --user "$(id -u):$(id -g)" --read-only --cap-drop ALL \
  --security-opt no-new-privileges --tmpfs /tmp:rw,noexec,nosuid,nodev,size=16m \
  -p 127.0.0.1:18443:8443 \
  --mount "type=bind,src=$root/data,dst=/data" \
  --mount "type=bind,src=$root/keys,dst=/run/secrets,readonly" \
  --mount "type=bind,src=$root/runtime,dst=/run/tls,readonly" \
  p4player-vps:test serve --listen 0.0.0.0:8443 --origin https://127.0.0.1:18443 \
  --data-dir /data --wrapping-key /run/secrets/wrapping.key \
  --node-key /run/secrets/node.key --tls-cert /run/tls/server.pem \
  --tls-key /run/tls/server.key
```

Reach it from a client over an authorized SSH tunnel without opening the
application port publicly:

```sh
ssh -N -T -L 127.0.0.1:18443:127.0.0.1:18443 test-host
```

Set up TLS trust for the client or pass the public test CA to the isolated
integration harness. Keep hostname and certificate verification enabled.
Generate one-use test invitations with the same mounted directories:

```sh
docker exec p4player-vps-test /usr/local/bin/p4player-vps invite \
  --data-dir /data --origin https://127.0.0.1:18443 \
  --wrapping-key /run/secrets/wrapping.key --node-key /run/secrets/node.key \
  --purpose new_tenant
```

Do not publish or commit the output. To test a running instance rather than
provision one locally, use the
[Windows and Android integration instructions](../../integration_test/README.md).
