# P4Player v1 signing profile

This profile is normative for the review draft. Use pure Ed25519 ([RFC 8032](https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1)), canonical UTF-8 JSON ([RFC 8785](https://www.rfc-editor.org/rfc/rfc8785.html)), SHA-256, and canonical unpadded base64url. Do not sign presentation YAML, locale-dependent strings, or a reserialized HTTP body. The separate HTTP Message Signatures profile signs HTTP fields and a digest of the original body bytes, not these application record preimages.

## Exact input

For each table entry let `label` be its fixed ASCII label. Sign or hash exactly:

```text
ASCII("p4player." + label + ".v1") || 0x00 || UTF8(JCS(object))
```

For application signatures the JCS object is exactly `{"scope":scope,"signer":signer,"value":value}`. In the table, **T** is exactly `{"tenant_id":...,"library_id":...}`; **M** is T plus `"manifest_id"`; **P** is T plus `"plan_digest"`. Resolve them from the validated parent record/envelope, never from untrusted key hints. The signer object is exactly one of `{"role":"genesis"}`, `{"role":"owner","key_version":...}`, `{"role":"node","node_id":...}`, or `{"role":"device","device_id":...}`. Verify using the genesis key pinned by the charter, the authorized owner key at that version, the manifest-enrolled node key, or the enrolled/challenge-bound device key, respectively. A signature does not establish the signer's role by itself.

“Without X” removes only the named top-level field, not signatures nested elsewhere. Copy all other present fields exactly; do not insert defaults, delete nulls, reorder arrays, or normalize user text. Fields not defined for the selected v1 signed type MUST be rejected rather than stripped. Signed records have explicit type-selected labels, never a caller-selected algorithm or domain. Compare duplicate JSON keys by decoded name and reject before parsing. Reject noncanonical counters, invalid Unicode, malformed or noncanonical base64url, wrong key/label/scope, revoked roles, mismatched referenced digests, and bad signature lengths. Schema validity is not cryptographic validity.

| Label | Scope | Signer | Exact value |
| --- | --- | --- | --- |
| `charter` | T | Genesis | Charter without `signature`. Recompute the self-certifying tenant ID from the key as specified in the behavioral SPEC. |
| `owner-delegation` | T | Genesis for the initial grant; otherwise the preceding owner | OwnerDelegation without `signature`. The signer uses the actual predecessor version; require a consecutive chain under the pinned charter. |
| `owner-manifest` | M, with the new manifest digest | Current owner | Manifest object. Validate its canonical member order before hashing. |
| `genesis-enrollment` | M | Listed participant | Object with exactly `charter_digest` and initial `checkpoint` from Genesis ActivationProof. |
| `genesis-vote` | M | Listed participant | Same projection as `genesis-enrollment`, with this distinct label. |
| `enrollment-owner` | T | Claimed current owner, verified against the charter chain | EnrollmentClaimRequest without both proof fields; includes the challenge, all present device fields and charter/chain. |
| `enrollment-device` | T | Proposed device | Same projection as `enrollment-owner`, signed with the proposed device key. |
| `device-token` | M | Enrolled device | Exact DeviceChallenge object; validate nonce, server identity, purpose inferred from this domain, and expiry before consumption. |
| `device-pairing-invite` | M | Current owner | PairingInviteRequest without `owner_signature`. |
| `device-revoke` | M | Current owner | RevokeDeviceRequest without `owner_signature`. |
| `legacy-export` | M, using the active source manifest | Current source owner | Exact authorization value with `checkpoint` and `expires_at`. Only the local export command accepts this proof. |
| `legacy-import` | M, using the active destination manifest | Current destination owner | Exact authorization value with `import_id`, `previous_checkpoint`, `bundle_digest` and `expires_at`. Hash the raw bundle bytes, without a domain prefix. Only the local import command accepts this proof. |
| `transition-plan` | M, using the parent manifest | Current owner | TransitionPlan without top-level `owner_signature`; the nested owner-signed successor manifest remains covered. |
| `freeze` | P | Participant | FreezeReceipt without `proof`. |
| `stage` | P | Destination | StagingReceipt without `proof`, retaining the ordered cut evidence. |
| `decision` | P | Named coordinator | Decision without `proof`. COMMIT and ABORT are signed with their distinct `decision` values; an ABORT cannot activate a successor. |
| `decision-ack` | P | Participant | DecisionAck without `proof`. |
| `release` | P | Named coordinator | ReleaseCertificate without `proof`, retaining the acknowledgments. |
| `job-control` | M | Current owner | Client jobs/control body without `owner_signature`, retaining the job, command IDs, and action. |
| `peer-delegation` | M | Authorized issuing node | PeerDelegation without `signature`. When forwarding, the original device and digest are mandatory. |
| `read-attestation` | M | Active writer | ReadAttestation without `proof`. |
| `commit-entry` | M for that entry's epoch | Certified writer for that epoch | Commit entry without `proof`. |
| `snapshot-manifest` | M for the source checkpoint | Authorized source node | SnapshotManifestResponse without `proof`. |
| `device-access` | M | Active writer | Access claims, defined below. |
| `replica-search` | M | Active writer | Replica search claims, defined below. |

For unsigned digests use the same prefix rule, without the signature wrapper. The `manifest` value is exactly the Manifest object (sort members by node ID before building it, and reject an unsorted input). The `charter-id` value is the complete signed Charter. The `plan-id` value is the complete signed TransitionPlan. The `client-request` value is exactly `{"operation_id":...,"envelope":...}` using the original ClientEnvelope with its body, excluding HTTP credentials. The `operation` value is the original submitted Operation before alias resolution. The `checkpoint` value is the commit entry without its top-level `proof`, with `checkpoint` replaced by `{"commit_seq":...}` to avoid a self-reference, wrapped as `{"scope":M,"entry":value}`. A genesis checkpoint uses `genesis-checkpoint` over `{"scope":M,"charter_digest":...,"commit_seq":"0"}`. Chunk IDs and invitation-secret digests are SHA-256 of raw bytes without a JCS/domain wrapper; compute a snapshot ID with `snapshot-id` over SnapshotManifestResponse without `snapshot_id` and `proof`.

## Credential wire format

Use `p4a1.<claims>.<signature>` for access tokens and `p4s1.<claims>.<signature>` for replica-search grants. Each middle segment is base64url of the JCS object itself; the final segment is base64url of the Ed25519 signature over the application envelope above, using these decoded claims as its value. Reject credentials whose decoded JSON is not already canonical. Claims contain exactly `tenant_id`, `library_id`, `manifest_id`, `issuer_node_id`, `device_id`, `issued_at`, `expires_at`, and `scopes`; replica search also contains `reader_node_ids`, `min_checkpoint` and `collection_id` (null only when the entire library is authorized). For replica search, `scopes` is exactly `["search"]` and reader IDs are sorted and unique. Use whole-second UTC timestamps in `YYYY-MM-DDTHH:MM:SSZ` form and reject credentials at or after expiry. The manifest authenticates the issuer node and tenant/library; the token prefix, signed domain and receiving route must agree. These are bearer secrets, not proof of possession on each use; proof of possession is required at issuance or renewal. Replica search does not accept an ordinary access token as a substitute for its grant.

## Conformance fixtures

[Signing vectors](signing-vectors-v1.json) contain only public test material. Each positive record includes the complete UTF-8 preimage in hex, expected digest and signature. Compare canonical bytes before verifying; changing the device, scope, or domain must invalidate the original signature. Test revocation, expiry, endpoint binding, consumed nonces and invalid JSON separately from Ed25519 verification. Transport implementations must in addition pass the RFC 9421 signature-base examples and round-trip one signed peer request/response; these record vectors do not replace the HTTP tests.
