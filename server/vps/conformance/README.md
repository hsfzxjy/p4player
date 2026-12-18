# VPS conformance checks

These are black-box tests against the real VPS executable. The runner starts local HTTPS nodes with fresh encrypted data directories, independent wrapping and node keys, and a short-lived test CA trusted only by the child processes and HTTP test client. It creates invitations using the actual local provisioning command. No authentication bypass, in-memory fake server, operating-system CA changes, or external URLs are used. The peer loopback option is enabled only for these local fixtures.

Run from the repository root with Python 3.11+ and `cryptography`, `jsonschema` and `PyYAML`. Use a binary built for the same OS as the runner; if the binary was compiled in a Linux subsystem, run Python there as well. The runner never downloads anything. The acceptance scenarios validate success and error JSON against the checked-in contracts, including external references. The benchmark omits JSON Schema validation from its measured client path.

```sh
python3 -B server/vps/conformance/run.py --check-fixtures
python3 -B server/vps/conformance/run.py --binary /absolute/path/to/p4player-vps
python3 -B server/vps/conformance/run.py --binary /absolute/path/to/p4player-vps --scenario search
```

A selected scenario failing exits nonzero. The default runs all scenarios listed below; `--scenario` is for targeted development, not full acceptance. `--keep` retains generated test keys, state and logs in a temporary directory for diagnosis. Do not commit that directory. The runner relies on Python assertions, so do not run it with `-O`.

| Scenario | What it checks |
| --- | --- |
| `search` | Search without snapshot hydration; supplementary-plane Han, literal two-Han matching, positive Boolean precedence, multiple passages, canonical alias deduplication, page traversal and stale cursor, tombstoned context, and bounded push/pull/snapshot. |
| `device-lifecycle` | Actual paired device, key renewal, renewal replay rejection, owner-only revocation, revoked-token rejection across abrupt restart, concurrent title and context heads, stale favorite replay, and durable vs secret-bearing playback metadata. |
| `encrypted-isolation` | Two tenants on one node, distinct node/device identities, cross-tenant token and key-proof denial, protected operator route denial, no SQLite plaintext header or unique sentinel in persistent files, inability to read with stock SQLite, retained data after restart, and inability to proceed with the wrong wrapping key. |
| `admission-and-auth` | Owner proof tampering, offline admission under the existing tenant/library IDs, exact retry, no pre-membership data access, and rejection of an unsigned higher roster. |
| `federation-and-absorption` | Three real nodes; signed membership and handoff, forwards and duplicate receipts, missing writer cannot promote a replica, optional replication does not block writes, a real TLS gate holds the third participant's decision acknowledgment and verifies that retirement is not premature, abrupt coordinator kill and restart before release, signed cut/decision/release evidence, source rejection and shutdown, restart of the target, and dedupe after absorption. |
| `replica-search` | Automatic catch-up in the tested configuration, restricted writer-signed search grant, only eligible read-only search while the writer is down, suppression of automatic offers when disabled (bounded observation), and no grant upgrade to hydration, pull or write. |
| `legacy-import` | Separate same-tenant libraries, signed offline export/import, altered bundle and approval rejection, unchanged source and writer authority, context merge and single-Han search, cursor reset and snapshot, retained destination receipts, no legacy device grants or receipts, and idempotent replay after later writes. |

The suite does not inject a crash at every internal prepare/decision/transfer/release boundary or seed unique historical deposits on pending members before joining. It does not establish admin UI passkey support, independently audit the live backup/restore environment, inspect OS swap, prove a universal no-idle-traffic invariant, or test a real media player/browser navigation after hydration. It does not claim the full v1 acceptance matrix from currently implemented scenarios alone. Missing production routes or features fail selected tests; the fixture-only check does not require or test a server.

## Synthetic benchmark

The benchmark is separate, opt-in, and reports wall-clock measurements for a real encrypted VPS instance. It records bulk ingest, first search after daemon restart, warmed first page, and warmed subsequent page for a common Han character. It does not clear the OS page cache and does not measure an equivalent unencrypted SQL baseline.

```sh
python3 -B server/vps/conformance/run.py --binary /absolute/path/to/p4player-vps --benchmark-size 5000 --benchmark-repeat 30
```

To compare keyed and unkeyed storage separately from end-to-end latency, run the
same SQLCipher library against identical disposable SQL fixtures. This does not
disable encryption in the service:

```sh
python3 -B server/vps/conformance/bench_storage.py \
  --library /absolute/path/to/libsqlcipher.so --records 5000 --repeat 30
```

This reports the equivalent index workload before HTTP, authentication, and
application ranking. The unencrypted comparison contains no personal data.
