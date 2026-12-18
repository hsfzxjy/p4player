# P4Player VPS server

Linux/CGO implementation of the sync and on-demand federation service. The
[behavioral specification](../../docs/sync-federation-spec.md) and
[wire contracts](../../docs/api/README.md) are the reference. This service
stores video metadata, not media, and does not resolve or fetch playback URLs.

## Build

Use Go 1.22 or newer, a C toolchain, pkg-config, and a SQLCipher build with
FTS5 and memory temp-store support. Use a currently supported Go release for
production deployment. Some distributions ship SQLCipher without
FTS5; plain SQLite is not a substitute. A reproducible reference build uses
the checksum-pinned Ubuntu SQLCipher 4.5.6 source with OpenSSL development
headers, make, curl, and standard Linux build tools:

```sh
cd server/vps
sh scripts/build-sqlcipher.sh "$HOME/.local/p4player-sqlcipher"
export PKG_CONFIG_PATH="$HOME/.local/p4player-sqlcipher/lib/pkgconfig"
export LD_LIBRARY_PATH="$HOME/.local/p4player-sqlcipher/lib"
export CGO_CFLAGS="-I$HOME/.local/p4player-sqlcipher/include/sqlcipher"
export CGO_LDFLAGS="-L$HOME/.local/p4player-sqlcipher/lib"
go test ./...
go build -o /tmp/p4player-vps ./cmd/p4player-vps
```

The script accepts a previously fetched source archive as its second argument
and verifies the same digest. It does not install system-wide packages.

For a minimal scratch image and a private SSH-forwarded test instance, see the
[Docker deployment guide](docker.md).

## Run locally

Provide a TLS certificate trusted by your clients and peers for the configured
origin. Use a private service account, a durable local data directory and
separately provisioned 32-byte wrapping-key and node-seed files. Do not place the
wrapping key alongside database backups. Disable core dumps and plaintext swap
at the host level. Backup creation, scheduling, custody and retention are
deployment responsibilities.

```sh
umask 077
head -c 32 /dev/urandom > wrapping.key
head -c 32 /dev/urandom > node.key
ulimit -c 0
/tmp/p4player-vps serve --data-dir ./data --listen 127.0.0.1:8443 \
  --origin https://node.example.test:8443 --tls-cert certificate.pem \
  --tls-key tls-key.pem --wrapping-key wrapping.key --node-key node.key
```

An optional `--peer-origins` comma-separated list pins operator-approved
outbound HTTPS origins. Private addresses additionally require explicit
`--allow-private-peers`; use that flag for the local loopback fixture only.
Peer sessions are request/job-scoped, with no idle heartbeats. A write receipt
does not wait on optional replica catch-up; disable automatic replication with
`--disable-background-replication`.

The trusted local operator can issue a single-use admission invitation using
`p4player-vps invite` with the same data directory, origin, keys and
`--purpose new_tenant` or `existing_tenant`. Never log or publish the returned
invitation secret.

### Client API on an IP address

For a non-loopback IP origin, set the canonical HTTPS origin to the IP
and start `serve` with `--disable-operator-console`. Provide a server
certificate with that address as an IP SAN, signed by a CA trusted by
the clients. No HTTP mode or certificate verification bypass is added.
The WebAuthn console requires a DNS hostname and is not served in this
mode. Issue test or tenant invitations locally with the existing `invite`
command and the same IP origin. DNS deployments retain the passkey
console by default.

## Verify

See [conformance/README.md](conformance/README.md) for the black-box harness.
It uses test-created TLS certificates, real signed tenant enrollment and
device credentials, independent data directories, and several child processes.
Do not point the harness at deployed data.

## Operator console

Run `p4player-vps operator-bootstrap` with the same data directory, origin,
wrapping key and node key to mint a short-lived setup token. Open `/admin` on
the configured HTTPS origin and enroll one passkey. Recover a lost operator
passkey locally with the same command and `--recover`. Operator cookies and
WebAuthn credentials are separate from device/library credentials; administrator
actions never expose catalog records or change a tenant's writer assignment.

## Current scope

The initial VPS implementation deliberately fails closed where a recovery or
transfer cannot preserve the current certified lineage. The local conformance
suite covers normal membership, handoff, absorption, repeat requests, replica
reads, and encrypted isolation. It also starts a lagging source, delays a
third node's decision ACK and kills/restarts the coordinator while the lock is
active. It does not by itself certify every scenario in the behavioral
specification. V1 exposes no
promotion command for an unreachable writer. Eligible replicas can answer
read-only searches until their grants expire; pending writes remain at the
client. Independent old libraries are merged through the
[owner-signed offline import procedure](legacy-import.md), not by having a join
accept a second active writer. Some transition plans with the selected
staging destination different from both the old and new writer are also
rejected. No deployment or automated backup manager is included.



### Local reference measurements

For 1,000 synthetic metadata records on one WSL instance with HTTPS, a local
run measured about 1,380 ingest operations/s, 33.5 ms for the first search after
process restart, 29.3 ms median for the warmed first page, and 30.8 ms median
for a later page (five samples each; OS caches were not cleared). This is a
reference measurement, not a latency or capacity guarantee. The separate
storage benchmark compares equivalent keyed and unkeyed synthetic SQL
workloads without adding an unencrypted service mode.
