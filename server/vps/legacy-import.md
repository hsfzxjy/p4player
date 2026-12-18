# Importing an independent library

This is an offline metadata migration, not federation handoff, disaster recovery,
or proof that the old server may safely be retired. Both libraries must belong to
the same tenant. The existing destination writer remains the only writer of its
certified library. The source remains a separate library; neither its authority nor
its sessions or keys cross the boundary.

## Prepare and sign

1. Stop or quiesce the source service before the final export. Record its authenticated
   active manifest ID and checkpoint. The source CLI checks that exact checkpoint in
   a consistent read transaction. Changes made to the old library after that cut are
   not included. Do not expose the two histories as one live library.
2. On the owner's trusted device, create an export authorization for the source.
   Use [v1 application signing](../../docs/api/signing-v1.md) with label
   `legacy-export`, scope `{tenant_id, library_id, manifest_id}` for the **source**,
   signer `{role: "owner", key_version}`, and this value:
   `{"checkpoint":{"commit_seq":"7","digest":"sha256:..."},"expires_at":"2027-01-01T10:00:00Z"}`.
   Every approval wraps the signed value in
   `{"authorization":{...},"key_version":"1","signature":"..."}`.
   Use the enrolled owner key version; signatures are unpadded base64url.
   Expiries are RFC 3339 and must be within 24 hours at use.
3. Run the source command. As with `serve`, supply its private data directory,
   canonical origin, wrapping key path and node seed path. Bundle stdout contains
   private metadata but no credentials. Route it directly into encrypted storage.
   Do not log it, write it to an unencrypted disk, or commit it to source control.
4. Sign an import authorization with the same signing construction using label
   `legacy-import` and the **destination** scope, owner key version and active
   manifest. Sign the exact bytes emitted by export (including the trailing LF),
   using SHA-256 encoded as `sha256:<lowercase hex>` for `bundle_digest`.
   The signed value is
   `{"import_id":"<uuid>","previous_checkpoint":{"commit_seq":"5","digest":"sha256:..."},"bundle_digest":"sha256:...","expires_at":"2027-01-01T10:00:00Z"}`.
   The pending import must be reviewed and signed again if intervening writes change
   the destination checkpoint before it commits. The owner private key never goes
   on either server.
5. Run the import against the existing destination writer, preferably during a
   maintenance window. Give it the same data directory and keys as the destination
   service. The process opens the same encrypted catalog; it does not operate a
   second HTTP writer. Paths may be replaced by `-` for one input per command.

```sh
p4player-vps legacy-export --data-dir "$SOURCE_DATA" --origin "$SOURCE_ORIGIN" \
  --wrapping-key "$SOURCE_WRAP" --node-key "$SOURCE_KEY" \
  --tenant-id "$TENANT" --library-id "$SOURCE_LIBRARY" \
  --approval "$EXPORT_APPROVAL" > "$ENCRYPTED_VOLUME/legacy.json"
p4player-vps legacy-import --data-dir "$TARGET_DATA" --origin "$TARGET_ORIGIN" \
  --wrapping-key "$TARGET_WRAP" --node-key "$TARGET_KEY" \
  --tenant-id "$TENANT" --library-id "$TARGET_LIBRARY" \
  --approval "$IMPORT_APPROVAL" --bundle "$ENCRYPTED_VOLUME/legacy.json"
```

The version-1 JSON bundle contains `version` (number 1), `tenant_id`,
`source_library_id`, `source_manifest_id`, `source_checkpoint`, and `records`.
Records reuse the peer snapshot catalog rows for videos, aliases and observed
tombstones. The bundle does not confer trust on a peer; the destination owner's
signature on its exact digest authorizes the imported data. Max bundle size is
32 MiB; the resulting certified catalog must fit the normal peer snapshot
format and the tenant video quota. An ambiguous identity, colliding revision, or overflow
rejects the entire import; do not strip records or retry with a different
digest to suppress the conflict. Source receipts are not canonical operation
acknowledgments in the destination and are not exported. Preserve any source
outbox and re-pair explicitly before reconciling pending edits.

The import returns `{import_id, checkpoint, replayed}`. The same valid approval
can retrieve the same result while the active manifest and retained marker permit;
it never appends a second commit. A successful import resets pre-import client
cursors, so take a fresh snapshot without discarding local pending operations.
Replicas catch up from a verified writer snapshot when they next cross the import
marker. They do not gain write privileges. Before reusing or shutting down the
source, verify the destination and deal with pending edits on old clients.
A source process that already hosts an unrelated active library cannot join as
a new replica simply by running the import. Provision or pair a clean replica
separately.
