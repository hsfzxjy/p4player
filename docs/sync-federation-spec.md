# P4player Sync and On-Demand Federation Specification

**Status:** Review draft 0.1. This is a proposed contract, not a shipped feature.
**Initial target:** One Go server executable on a Linux VPS, SQLite, and Windows/Android Flutter clients. Multiple instances of the same executable MUST interoperate in v1. A Cloudflare Worker is a future runtime port, not a reason to defer v1 federation tests.

MUST denotes a requirement; SHOULD denotes a default with explicitly justified exceptions. Before implementing either surface, publish separate OpenAPI descriptions and a shared conformance suite derived from this specification. Do not depend on a particular provider's control plane in the wire protocol.

## 1. Scope and invariants

1. Sync video metadata only. Video/audio bytes, thumbnails, cookies, playback tokens, signed URLs, and local file paths do not cross the network. A thumbnail not cached on this device is replaced by a placeholder.
2. A federation serves one tenant and one logical library in v1. Tenant X may use A+B and tenant Y B+C. B authorizes, stores, searches, locks, and schedules work independently for X and Y.
3. A library has at most one node allowed to originate committed mutations per active epoch. There can be **zero** writable nodes during maintenance or partition. Applying a certified commit on a replica is not authority to originate a mutation.
4. Users interact with the union of the library data, not separate inventories per node. A client can send the same authorized request to any current member. Never label a partial result as the complete union.
5. Established requests carry the complete signed member list, authentication, and operation-specific parameters/cursors. There are no sticky sessions. Durable data, replay receipts, key material and fences are necessary; request statelessness is not an instruction to delete them.
6. No idle mesh, standing peer connections, periodic heartbeat, background election or automatic promotion. A user request creates a bounded collaboration scope. Only bounded jobs caused by a request can outlive it, and they stop contacting peers when complete or when waiting for explicit action. The enrolled trust, accepted manifest, locally committed data, fences and job results remain after peers disconnect.
7. Absorption locks the entire affected tenant federation until a safe commit or a proved abort. Other tenants on the same nodes remain usable.

## 2. Identities, enrollment, and envelope

| Field | Meaning |
| --- | --- |
| `tenant_id` | Random global tenant ID; not email, hostname or provider account ID. |
| `library_id` | Stable logical library ID, unchanged by moves and membership changes. |
| `node_id` | Stable fingerprint of the enrolled per-tenant node signing key; not an endpoint. |
| `device_id` | Registered, revocable client installation ID in this tenant. |
| `video_id` | Server or provisional device UUID; canonicalization may create replicated aliases. |
| `epoch` | Monotonic write fence. Increment on every authority or membership transition. |
| `commit_seq` | Monotonic logical commit position allocated transactionally; continues across epochs. |
| `manifest_id` | Digest of the canonical manifest body. |
| `request_id` / `op_id` / `job_id` | Trace ID / persistent client mutation ID / durable maintenance job ID. A trace ID is not a deduplication key. |

Tenant owners explicitly enroll peers and devices. Each peer proves possession of its key and the owner's one-time enrollment credential over HTTPS. Do not reuse a pairing credential, ship a default administrator secret or put secrets in URLs. Device credentials permit only the assigned tenant/library/role and can be revoked; they do not authorize a new membership. Keep the tenant's membership signing key separate from node keys and device tokens. The trust root and genesis anchor are enrollment data; a request-supplied public key cannot replace either. Loss of the owner credential is an administrative recovery problem, not permission to elect oneself.

A pairing invitation pins the tenant key and an immutable genesis anchor (the initial registrar's node ID/key). That registrar persists a compare-and-set binding from tenant/library to a single genesis digest before co-signing it; all genesis participants sign that same digest. Devices reject alternate genesis chains even if owner-signed. Recovery must not reconstruct an empty registrar latch for an existing tenant.

A manifest contains protocol major, tenant and library IDs, epoch, predecessor digest, writer ID, and an ordered member list of node IDs, pinned public keys and normalized HTTPS endpoints. It also names an optional stable discovery locator. Canonicalize with [RFC 8785](https://www.rfc-editor.org/rfc/rfc8785), sorting the members by node ID and omitting signature fields from the digest. Use SHA-256 and domain-separated Ed25519 signatures. Encode counters as canonical decimal strings, reject duplicate keys and unknown major versions. Owner signature proves intent; a genesis certificate or successor transition proof proves activation. Genesis requires enrollment receipts, full reconciliation, and activation votes from all listed participants, not merely a client supplying a list.

For every established request send a JSON envelope and scoped authorization, for example:

~~~json
{
  "request_id": "q-91",
  "protocol": { "major": 1, "minor": 0 },
  "federation": {
    "manifest": {
      "tenant_id": "tenant-x", "library_id": "library-x",
      "epoch": "4", "previous": "sha256:previous",
      "writer_node_id": "node-a",
      "members": [
        { "node_id": "node-a", "url": "https://a.example.test", "key": "..." },
        { "node_id": "node-b", "url": "https://b.example.test", "key": "..." }
      ]
    },
    "owner_signature": "...",
    "activation_proof": "..."
  },
  "body": { "query": "春节", "limit": 30, "cursor": null }
}
~~~

A node checks the active manifest digest, durable epoch floor, caller scope and its own membership before sending a peer request. A higher owner-signed manifest alone cannot lift an existing fence. A verified successor proof may refresh stale topology; an older manifest gets a structured stale response and, if known, a signed successor. Pairing and signed-manifest discovery are the only public bootstrap exceptions and reveal no catalog. Device tokens are short-lived and tenant/library-audience-bound. For online access the writer checks current device revocation before serving or issuing a signed authorization attestation bound to the request, reader and checkpoint. A replica must validate that fresh attestation against the request and checkpoint it serves; a cached checkpoint alone cannot prove authorization still holds. Without the writer/attestation, fail closed for remote private data. Offline local-cache behavior remains a device policy.

The receiver never dials arbitrary hosts from an unsigned list. Endpoints must be enrolled and operator-allowed, with peer identity pinned. Disable redirects on peer RPC, bound DNS and network time, and reject loopback, link-local, private destinations or DNS rebinding unless explicitly permitted by deployment policy. Never forward the Flutter bearer token to peers; pass a tightly scoped authenticated delegation.

## 3. Metadata and merge

The canonical state includes videos, title candidates, context passages and revisions, portable playback sources, favorites, identity aliases, generation tombstones, log entries and idempotency receipts. Restrict metadata to supported textual and scalar fields with explicit size limits. Log neither private payloads by default nor any tokens. Restricted media locators remain local even if the rest of the record is shareable.

- **Identity:** Match a known stable provider/asset identifier, an exact safely normalized shareable media URI, or an explicit authorized merge. Generic normalization may normalize scheme and hostname and remove a default port; retain path/query semantics. A page can contain several videos; a title or a page URL is not by itself a unique video ID. When in doubt keep separate rows, then allow user merge. A reliable match creates a replicated alias from the duplicate ID to the canonical one. Alias links are tenant-scoped and acyclic. Resolve them in reads, imports and writes.
- **Context:** A video can have multiple stable passage IDs. Store original text, provenance and revisions with parent revision IDs. Independent additions both survive; exact normalized duplicates appear once but preserve provenance. Concurrent changes to the same revision keep multiple heads. A resolution names the heads it supersedes. Deleting an observed passage does not delete other passages; a stale edit cannot implicitly recreate the deleted ID. Keep raw phrasing while indexing normalized text.
- **Titles:** Preserve searchable alternatives. An explicit user preference outranks extraction; simultaneous manual choices retain both and select a deterministic display winner by revision ID until resolved. A newer extraction cannot override a manual choice. Client wall clocks are display metadata, not conflict tiebreakers.
- **Favorites:** Membership and metadata are separate. An add creates a favorite generation. Removal tombstones that generation. An offline edit or replayed old add cannot resurrect it; explicit re-add references the observed tombstone and creates a new generation. Removed items are absent from the favorites index. During import, tombstones override stale states of the same generation but are not inferred for unrelated source entries.
- **Operations:** Persist `op_id` to the client's outbox before sending. The writer records the original canonical operation digest and stable receipt for (tenant, library, device, op). Same ID + same operation returns the previous result; same ID + different operation is a conflict. Resolve aliases after digesting the original operation. Record, search projection, commit sequence and receipt commit in one transaction. A batch applies sequentially with a receipt per operation; one invalid item does not invalidate unrelated items. A dependent item whose base failed receives an explicit conflict. In v1 retain compact receipts and tombstones; do not silently expire arbitrary offline devices or revive deleted state. These records transfer with the library.


### Portable playback sources

A video record MAY include `playback_sources`, an optional array of typed, declarative ways to open the video or recover a fresh playback URL. This is separate from the page where metadata was found, the video identity, and any currently resolved URL. An origin page is provenance; it is a playback source only when identified as a useful entry point for watching. Missing or empty sources mean metadata-only on other devices.

| `kind` | Required field | Client behavior |
| --- | --- | --- |
| `direct_media` | `url`: a durable, shareable absolute HTTP(S) media URL | Open in P4player. If unavailable, offer a recognized fallback without overwriting the saved sources. |
| `web_page` | `url`: a shareable absolute HTTP(S) watch-page URL | Open the page in the embedded browser on user action. Preserve the website player unless existing discovery and handoff rules find the intended video. If identification is ambiguous, let the user choose; never pick another video just because it is on the same page. |

~~~json
{
  "video_id": "video-29",
  "title": "Example documentary",
  "playback_sources": [
    {
      "source_id": "source-101",
      "kind": "web_page",
      "url": "https://publisher.example.test/watch/documentary"
    }
  ]
}
~~~

For a transient stream, save the watch page if known, not the signed manifest, blob URL, short-lived redirect or credentials that happened to work on this device. A page-only entry offers **Open source page**, not a promise of direct playback. The website remains usable if P4player cannot take over. A login, if needed, uses that device's own browser session. Future capability-negotiated source kinds may describe other ways to locate a video; v1 does not accept executable code, arbitrary request headers, selectors or extraction scripts. An unknown kind does not trigger network access or disable other recognized sources.

Sources have stable IDs and use observed revisions: add a source, supersede an observed revision, or tombstone it. Independent additions survive concurrent sync. Deduplicate exact kind + safely normalized target for display while preserving provenance, IDs or aliases, and removal markers. A temporary failure on one device does not invalidate a shared source; a replay cannot restore a deleted revision. Preserve sources, conflict information and tombstones through peer replication, export/restore and absorption. V1 allows at most eight live sources per video and 2 KiB UTF-8 per URL; reject overflow explicitly. The capability response advertises supported kinds and mutations. Full-record responses include sources; lightweight search may return only an availability indicator.

Reject userinfo and secret-bearing URLs. A URL whose access depends on embedded tokens or credentials stays local; do not guess a durable URL by stripping meaningful query keys. File paths remain device-local. The synchronization server and peers treat sources as data and never dereference them. The client does not prefetch sources to index a record; it applies ordinary navigation safeguards on a user-initiated open. This does not bypass DRM or other access restrictions. See [Web video discovery and takeover](web-video-takeover.md) for the client behavior reused after opening the page.

## 4. Public client API (C/S)

Use HTTPS, JSON UTF-8, and [RFC 9457](https://www.rfc-editor.org/rfc/rfc9457) problem details with stable machine-readable codes. Read methods below are POST so the signed roster and private query do not appear in URLs or shared access logs; they are side-effect-free with respect to library data. Responses to private requests use `Cache-Control: no-store`. Rate-limit by tenant/device as well as by IP. No endpoint sends complete video or thumbnail payloads.

| Route | Request and response | Retry contract |
| --- | --- | --- |
| `POST /v1/capabilities` | Returns wire versions, supported operations, feature flags, current manifest digest, limits and effective server profile. | Safe to repeat. |
| `POST /v1/search` | Query, collection/filter, limit, optional cursor. Returns light hits: canonical ID, chosen title, optional shareable page, duration/resolution, bounded matching excerpts, next cursor and coverage. | No writes; same pinned view yields the same ordered page. |
| `POST /v1/videos/get` | A bounded set of canonical or alias IDs; returns current visible metadata including playback sources, or a per-ID missing/restricted verdict. | No writes. |
| `POST /v1/sync/push` | Ordered operation batch and durable IDs. Returns per-operation receipt, state/conflict metadata and committed high-water mark. | Resend unchanged operations, including after timeout or topology change. |
| `POST /v1/sync/pull` | Opaque resume cursor, optional agreed collection scope, record/byte budget. Returns ordered committed changes, high-water mark, next cursor and `has_more`. | Applying the same page twice is harmless. |
| `POST /v1/sync/snapshot` | Explicit opt-in for a paginated metadata snapshot and its base sequence (for offline full-library use or a reset). | Retriable at the same snapshot; never required for search. |
| `POST /v1/federation/jobs/start` | Owner-only action, stable job ID, source roster, named destination or successor and intended resulting manifest. | Same job and plan returns the existing job; same ID + another plan is rejected. Does not accept an unapproved rollover. |
| `POST /v1/federation/jobs/status` | Job ID and authorized roster; returns phase, blockers, durable decision, and verified retirement evidence when available. | No writes. |
| `POST /v1/federation/jobs/control` | Owner-only, job ID, durable command ID, and `resume` or `request_abort`. Abort is conditional on no durable COMMIT. | Repeating the identical command returns its recorded verdict; it never creates a new transfer. |

Example push item:

~~~json
{
  "op_id": "op-413",
  "kind": "context.add",
  "video_id": "video-29",
  "payload": {
    "passage_id": "passage-8",
    "text": "A caption supplied by the user.",
    "origin": "user"
  }
}
~~~

The authenticated subject defines the actor; a body cannot override it. Valid operation receipts include `applied`, `duplicate`, `conflict` and `rejected`, with operation ID and, where committed, the same authoritative sequence and canonical IDs across retries. Push and pull are independent: a push receipt never advances the pull cursor. The client commits cursor and page application together locally; use canonical IDs and record revisions to merge cached hits with dirty outbox data. Any persisted remote overlay is distinct from the user's local drafts.

### Search without a full replica on the client

On each query the app searches its local cache immediately and queries the logical server library in parallel. A newly paired app with an empty sync cursor can discover any authorized match in the server union. Search hits do not change the sync cursor; open a result by ID for full details or selectively pin it offline. Keep the client's own drafts selectable while disconnected, and distinguish local-only search, a complete committed server view, and an explicitly degraded view. Do not assign full coverage to a node that only has local shards or an old replica.

V1 simplifies exact ranking: the authority maintains a **canonical materialized projection of the entire committed union**. Formation/adoption must reconcile all declared contributions before making them visible in the manifest; a subset does not silently become the library. After that, a replica may serve a complete view only with verified coverage for the same committed checkpoint and authorized revocation view, otherwise route the search to the authority. During a request, peers can help reconcile gaps via certified chunks or provide a proven complete projection. Do not concatenate each member's local top N: that loses hits across pages, double counts aliases, and combines incomparable scores. Normal search does not require downloading a catalog or polling every member; the authority's certified union is the fast path. A disconnected app can still show local hits. A missing authority and no usable complete replica returns a retryable error rather than pretending a partial view is complete.

Normalize indexed text (Unicode NFKC and case folding); weight chosen title above aliases above context, and provide bounded match snippets. Use SQLite FTS5 for ordinary token/phrase searching with a deterministic tie-break by canonical video ID. Specify the same ranking profile ID across backends, not the same raw SQLite BM25 score on the wire. Sanitize FTS query syntax and escape snippets as text.

**Single Han character is a required query on both the local client and the remote union.** One Unicode Han scalar is enough, including supplementary-plane characters such as 𠮷. Search all visible chosen titles, aliases and live context passages/revisions; do not skip context, require a word boundary or enforce a minimum length of two. This is literal containment after normalization, not automatic Simplified/Traditional conversion or homophone matching. The result must identify the matching field and expose a bounded excerpt where possible.

V1 maintains a dedicated Han unigram posting index alongside FTS5. For each normalized live title or passage, emit one posting per distinct Han scalar and field/fragment ID (keyed by scalar, canonical video ID, field class and fragment ID), not per repeated character occurrence. Use Unicode scalars, not UTF-8 bytes or UTF-16 code units. Update postings with the canonical metadata transaction, deduplicate final hits by canonical ID, and page all matching videos without a hidden top-N cap. Cap each response, not the searchable corpus; do not use a bounded scan that silently drops valid matches. Two-Han-character queries use contiguous bigram postings or an indexed candidate intersection with literal adjacency verification. Trigram alone cannot satisfy either case. When combining a Han query with other filters, apply authorization/collection filters before generating pages; any cache or offline client uses only its own authorized local corpus. [SQLite FTS5](https://sqlite.org/fts5.html#the_trigram_tokenizer)

Cursors are opaque, scoped to normalized query/filters, authorized collection, ranking profile, sequence and last sort key. Use keyset paging, not an unbounded offset. V1 can invalidate a search cursor on corpus/profile change rather than store a live SQL snapshot between requests: return `cursor_stale` and make the app transparently restart the query. Sync cursors are separate, encode a library-level logical sequence and scope, and never expose a server-local file position. If a server cannot read the precise position after compaction/transfer, return `cursor_reset_required` with a bounded bootstrap hint. Neither the app's pending outbox nor local-only content is discarded; a search-only device can continue to search and fetch on demand without accepting a full snapshot.

Initial limits to advertise: five members per tenant manifest, 50 results by default (100 max), 100 operations and 512 KiB decoded request size per push, 200 changes and 512 KiB target response size per pull page, 256 Unicode scalars per query, 8 KiB UTF-8 per passage with a bounded number of excerpts per hit. Enforce independently of hints and before costly processing. Bound concurrency for per-request peer work and reserve capacity across tenants. Larger jobs stream chunks with resumable checkpoints and limits; do not share a short UI request's deadline with a durable absorption job.

## 5. Writer negotiation and fencing

**V1 uses explicit handoff with unanimous durable fencing, not automatic leader election.** The client proposes a named writer and next manifest on behalf of the tenant owner. We do not elect the first responder, use a wall-clock lease, rely on last-writer-wins, or let a majority bypass a previous authoritative node. With A+B and B partitioned, A may still commit if it is the current writer and not fenced. B cannot promote itself. Loss of the current writer means new writes remain in clients' outboxes until it can participate or an operator restores a known-good authority with a provable fence against the old writer. Unique operations known only to a lost member cannot be recovered by negotiation.

- **Genesis:** When creating a fresh tenant/library, the owner proposes epoch 1 and a named writer. Every participant proves enrollment and durably reserves the tenant/library slot for that proposal, reconciling declared source deposits if any before activation. Nonempty existing library lineages are frozen/exported with explicit owner authorization; an enrollment does not silently claim them. A node with existing active state cannot vote for a new genesis that overlaps that tenant/library; it must use an ordinary transition. A competing reservation must be resolved before another proposal can proceed.
- **Per request:** Verify the signed manifest locally, inspect the durable fence, then route a mutation to exactly the recorded writer or commit locally if it is this node. A peer's signed status can confirm epoch and high-water mark, but cannot elect another writer. A receiver with an unresolved fence returns `federation_locked` even if it passes old roster/authentication checks. Forwarded requests carry the same op IDs, allow only one authority forwarding hop, and stop on epoch mismatch. Set connection and total RPC deadlines. Retries and replica catch-up start only on demand.
- **Owner-initiated next epoch:** Propose a transition digest bound to parent manifest, epoch, new manifest, named coordinator, job ID and participants. For a normal handoff the participant set is the union of old and proposed members. No old node may be excluded just because it is slow. The current writer normally coordinates; another named coordinator may relay if explicitly approved, but it cannot substitute for the writer's durable fence. Each participant may prepare/vote for only one unresolved successor of the active epoch. Persist the vote before signing it.
- **Transaction-level fence:** In the same per-tenant SQLite serialization domain as mutation commits, change the control row from `active` to `prepared/frozen` and record the final accepted sequence. A mutation that committed before the fence is in the transfer cut; one attempting to commit afterwards sees the lock. A restarted process must load fences before serving library operations. When handling a write, compare the proof, active writer, epoch, mode and library inside the transaction, not only in middleware. Filesystem or process-local locks alone are insufficient.
- **Decision/activation:** The saga has one durable COMMIT or ABORT decision for its digest. The coordinator writes it atomically to local durable storage before sending a signed decision, and never issues contradictory decisions. COMMIT requires all signed freeze receipts, checked data transfer/coverage, owner-approved successor and a verified staging digest. The destination stages the data before decision, but obtains permission to write only when it installs the complete certificate, staged state, epoch and sequence floor in one local transaction. The old writer's frozen state survives restarts; after installing the decision it is retired or a replica, never writable in its former epoch. If a participant has not received the decision it remains fenced, not writable. A missing ACK delays reporting completion, not the uniqueness of the writer.
- **Abort:** Permitted only before durable COMMIT, with a signed durable ABORT from the coordinator. Participants verify it against their prepared digest before releasing the fence. If the coordinator dies and the decision cannot be recovered from its durable record or a participant holding its signed decision, this v1 protocol blocks until recovery; timeouts cannot imply abort. This also applies to unanimous prepare without a decision. A return to service must not create a second writer.

Proof sketch: writes before transition require the old writer's un-frozen transaction; its signed durable freeze is required to activate any new epoch. Each participant can sign only one unresolved plan for a predecessor and must experience an authenticated abort to release that reservation. Every successful successor is installed from a single durable decision, so no concurrent eligible writer exists. This assumes correctly operated nodes and durable non-rolled-back fencing storage, not Byzantine replicas. Snapshots of a retired writer must not be booted as an independent active service; restored nodes start in recovery mode and validate current epoch/fences through trusted discovery before accepting writes.


## 6. Peer API (S/S) and request lifetime

Ship this as a separate `/federation/v1` surface with separate peer scopes, schemas, limits and middleware. A peer request carries the same signed membership envelope, a short-lived delegation for tenant/library/operation scope, sender and receiver IDs, a call/delegation ID, and selected checkpoint or job digest. Authenticate node possession with pinned asymmetric keys and signed HTTP requests, covering method, authority/path, digest, tenant/library, manifest digest, timestamp, nonce and receiver. Use an interoperable profile of [RFC 9421](https://www.rfc-editor.org/rfc/rfc9421) plus TLS. Reject expired/replayed transport signatures; retries use a new transport nonce but preserve the operation/job ID. A prepared transition job may be queried with its pinned old and proposed manifests plus job proof; arbitrary stale-roster data calls are forbidden. New members not activated yet get only job-scoped staging permissions.

| Route (POST) | Direction and responsibility |
| --- | --- |
| `/federation/v1/status` | Member to member. Signed response includes active digest, epoch, writer, lock/job, committed tip, certified coverage and protocol/profile support. No ballot or persistent session is created. |
| `/federation/v1/forward` | Any active member to the recorded writer. Carries the original public request body with authorization scope, not the user's raw token. One hop maximum; preserve op IDs/digests. |
| `/federation/v1/commits/pull` | Replica to authority or a certified cache. Bounded range of signed entries and preceding/final checkpoint hashes; reject gaps, mixed lineage and conflicting digests. |
| `/federation/v1/snapshot/manifest` | Participant to authorized source. Returns consistent source checkpoint, source lineage, chunk manifest, and verification hashes; no credentials or media. |
| `/federation/v1/snapshot/chunk` | Participant retrieves a bounded chunk by immutable content hash and offset within an approved job or eligible replica checkpoint. Stage by content hash; verify decoded size and hash before use. |
| `/federation/v1/transition/prepare` | Coordinator to each participant. Persist the job/parent/digest and local freeze; return signed final sequence, commit/checkpoint digest, lock scope and proof. Same digest returns the same result. |
| `/federation/v1/transition/staged` | Destination to coordinator. Digest of validated staged successor state and coverage of every source cut; can be retried without reimporting chunks. |
| `/federation/v1/transition/decision` | Coordinator to participants. Signed durable COMMIT or ABORT. A participant verifies the plan, proofs and monotone epoch; repeated delivery returns the original ACK. |
| `/federation/v1/transition/status` | Authenticated participant recovery. Returns durable decision or unresolved state plus ACK evidence. Does not synthesize a missing decision. |
| `/federation/v1/transition/release` | Coordinator distributes a release certificate after the required durable ACKs. Repeated calls are harmless; cannot unlock a different job or activate a stale epoch. |

For a normal request, authenticate on ingress before constructing a per-tenant request context keyed by (tenant, library, manifest digest, request ID). A healthy canonical writer can answer directly. Contact only listed peers needed to serve or certify a specific request; reuse durable coverage metadata, not a live peer session. Fan-out is bounded. Close scopes after completion/deadline and do not let a response from an old epoch resume them. Opt-in catch-up and owner jobs use durable work items with job ID, manifest digest, authorizations, counters and retry budget. A worker triggered by the original request may finish after the response, including resuming a recorded task on restart. No task creates a general reconciliation heartbeat. When retries are exhausted, park the job with a clear status; absorption fences remain, and an explicit authorized resume command may kick it again without resetting its plan. Status reads do not restart jobs.

A newly enrolled member with existing user data stages a signed logical export after owner approval. The active library stays the same across a join; keep imported source record lineage/aliases as needed for deduplication, and commit the merged state only at the agreed transition. A staged export is not a second writer or a live query shard. Materialize all accepted contributions once on activation; subsequent requests can use the complete projection without downloading or merging databases every time.

V1 supports primary routing and verified replica reads/catch-up; it does not support independent speculative commits to different subsets. Use one canonical checkpoint chain per library. Store signed commit sequence/digests and a consensus-free, owner-approved authority history; caches cannot claim a sequence merely because they received a higher one out of order. If peers contribute data that was staged outside this library, include it through the explicit locked join/import procedure, not in a peer response that bypasses authorization or normal merge rules.

## 7. Absorption, whole-federation lock, and safe retirement

**Definition:** Absorb one or more named source members into a named retained target, retaining the tenant/library identity while creating a successor roster without those sources. V1 absorbs the specified logical tenant library, not every tenant hosted on the same physical source. If a physical node still hosts other libraries, their owners control their own retirement. At the end no records, replay receipts, checkpoint fragments or authentication decisions needed by this library can depend on the removed node.

Use the same transition machinery as §5 with a stricter whole-federation maintenance barrier:

1. **Plan and authorize.** Confirm the current signed manifest, all active old members and any added target; list source, target, proposed writer, target capabilities/space, required backup, successor roster, affected tenant and discovery endpoint. Refuse cross-tenant import; provenance of any previously separate deposit must be owner-approved and recorded. Reject overlapping jobs through the control row. Persist the plan and stable job ID; creating it twice must not freeze unrelated libraries.
2. **Acquire the exclusive lock.** Trigger prepare on every participant, including read-only replicas and nodes not being absorbed. Every member freezes client reads and writes and stops unrelated sync jobs for this tenant; a control-plane status request remains allowed. Its prepare receipt confirms the local mode and a drained read boundary, so in-flight server responses cannot masquerade as a newer view. No moving the cut or writing unstaged production data before all receipts. During a partial prepare the remaining writer might not yet be frozen: mutations it validly acknowledges before its signed freeze must be included in its final cut. Until **all** have locked, the UI reports lock acquisition pending, not acquired. During the lock the app can still search and queue edits locally; all remote public library data calls return `federation_locked` as relevant. Do not hide this as an empty library.
3. **Capture and reconcile.** Obtain consistent logical snapshots and signed final cut/coverage from all participants. Copy only missing certified ranges/unique contributions; canonical data, aliases, tombstones, conflict heads, provenance, portable playback sources, per-device receipts/outbox acknowledgments, authority history and credential/revocation metadata must survive. Transfer only tenant-scoped authorization records needed by the successor, not a server's private or other-tenant keys; reissue incompatible credentials rather than forwarding raw bearers. Merge equivalent records and preserve independent content. Chunks are compressed if negotiated and hashed individually; compare expected source coverage, contiguous sequences, content digests, record counts by class, tombstones and receipt watermarks. Counts alone are not a sufficient check. Rebuild indexes on the target; indexes are not the source of truth.
4. **Stage and decide.** Target persists verified staging and backup before sending its prepared digest. Coordinator persists COMMIT only after all signed freeze receipts and the staged/proof checks. Apply decisions idempotently. Attach the signed successor to old members' status/discovery responses; persist a permanent retirement fence on removed nodes. If coordinator or a participant crashes, recover the same job and decision. Before decision a signed durable ABORT can discard staging and unlock; after COMMIT do not roll back to an earlier roster or writer, finish recovery forward.
5. **Keep closed until release.** Absorption's successor remains in maintenance after COMMIT while nodes install the decision. The coordinator must collect durable installation/retirement ACKs from every old participant plus verified installation by each successor member. Publish a signed release certificate for this exact successor and job only once those checks succeed. The target enables public read/write after applying it; old nodes never reopen the retired epoch. Remaining nodes that cannot verify release either fetch it from a trusted member during a later request or return locked. If a member is unreachable, report an explicit blocker and keep the job/fences. Do not use expiry to auto-unlock.
6. **Verify readiness independently of the source.** Test the survivor via a later authenticated request with the successor manifest: read an imported record, find a title/context hit, check a tombstone and replay a known mutation receipt; verify the successor's discovery is reachable without the source. Verify continuity with migrated cursors, or use explicit cursor reset while retaining the device's outbox. An old endpoint may return the signed topology change during a grace window, but correctness must not require that endpoint after retirement. An offline client whose sole known bootstrap host is the disappearing source cannot discover a new roster by magic. Provide a stable operator-controlled locator or a remaining known member and verify the configured client bootstrap path before reporting safe retirement. A device with obsolete bootstrap configuration can be re-paired without losing local changes; never mark that case as automatic recovery.

**The operator-facing `safe_to_stop_source` verdict** requires a durable release certificate, target integrity and successful recovery checks, and no remaining serving dependency on that node for this tenant. For physical shutdown, also verify no other tenant or local job requires the machine. The software does not destroy the old data or shut down a whole host as part of the tenant operation. Export/backup retention and host shutdown are separate, explicit operator decisions.

## 8. SQLite implementation and operational limits

Run the Go binary as a single service process per node. Persist each tenant's catalog in its own SQLite file on local durable storage, plus a minimal local control-plane database for enrollment and file mapping. Use prepared statements and an internal tenant handle, never derive a path from untrusted input. Open tenant databases lazily with a bounded connection/cache budget. The authoritative fence, journal, operation receipts, control metadata essential to write acceptance, and catalog must use the same per-tenant transaction boundary; a separate process-level cache must not be authoritative. Use WAL with an explicit busy timeout and durability policy appropriate for acknowledged writes. Never share a SQLite WAL file across nodes or place it on a network filesystem as a replication mechanism. Prefer a consistent logical export for portability and SQLite's online backup mechanism for local operations; do not copy a live database file without its consistent snapshot. [SQLite WAL](https://sqlite.org/wal.html) · [SQLite online backup](https://sqlite.org/backup.html)

Suggested tables: `tenant_state`, `trusted_device`, `video`, `video_alias`, `playback_source_revision`, `title_revision`, `context_revision`, `favorite_generation`, `op_receipt`, `commit_log`, `federation_job`, `transition_vote` and derived search postings including `han_posting`. Index receipt IDs, alias targets, favorite membership, and sequence ranges. A record+index+receipt commit belongs to one tenant; do not require a cross-tenant transaction. Serialize destructive maintenance against the authority's write path, and use separate per-tenant concurrency/space budgets so that a large request for X cannot monopolize Y. Back pressure returns a retryable result; it must not cause an implicit downgrade of consistency.

Persist resumable checkpoint digests and migration audit metadata, not private result snippets. Protect and encrypt backups as an operator policy; diagnostics should identify tenant-safe trace IDs, phase and counters rather than expose data. Portable export contains manifest/lineage, encrypted or redacted operational records as appropriate, content and checksums; the live SQLite schema is not the cross-runtime format. Separate media playback from these services and do not put browser credentials into the sync contract.

## 9. Compatibility and acceptance

Version client and peer APIs independently. Within v1, preserve the semantics of existing fields and operations; new optional fields are ignorable, new operation kinds or required capabilities must be negotiated before use, unknown operation kinds are explicitly rejected, and unknown enum states map to a safe failure. Use stable codes including `manifest_stale`, `manifest_untrusted`, `not_a_member`, `authority_unavailable`, `federation_locked`, `operation_conflict`, `cursor_stale`, `cursor_reset_required` and `unsupported_capability`. Inclusion of a corrective manifest never grants credentials. Use distinct status codes for auth failures (401/403), stale/conflict (409), maintenance lock (423), quota (429), and unavailable authoritative coverage (503); advertise retry hints without giving a fake success. A breaking change needs a new major with an explicit upgrade path. Do not silently fork the logical library if an old client or peer is incompatible.

The first implementation is not accepted until the following pass against real local processes on a VPS-equivalent filesystem, with synthetic metadata and Windows/Android client coverage:

| Scenario | Required outcome |
| --- | --- |
| Empty client, server has records distributed across enrolled sources before activation | After activation, search returns the authorized union without a full-device snapshot. Title, alternative title, and single-/two-Han-character queries in titles, aliases and context match (including a supplementary-plane character and more hits than one page); tapping hydrates one record. Aliases do not duplicate hits and pagination never silently skips into a changed corpus. No media or thumbnails cross the wire. |
| Reopen an expired stream on another device | Save a video with a transient signed stream and a durable watch page. Sync, search and reopen on a second device: no signed stream or credentials appear in the record, log or export; Open source page loads the publisher page even when native takeover is unavailable. Concurrent usable sources survive, and an unknown kind does not block the recognized fallback. |
| Exact single-Han coverage | Query `春` in both local and remote modes with title-only, alias-only and context-only matches, including multiple pages of results; verify `𠮷` is not split, aliases do not duplicate a hit, nonmatching records are absent, and deletion removes its posting. |
| Two offline devices change the same logical video | Independent contexts both survive; same-passage concurrent revisions and concurrent manual titles are retained. Outbox replay, including after timeout, cannot duplicate commits or revive a removed favorite. A restored client still has its pending ops. |
| Tenants X on A+B and Y on B+C | Shared B never mixes data/keys/endpoints. A forged list, a wrong tenant token, replayed peer signature, or unsigned higher epoch is refused. X's maintenance does not block Y. |
| No ongoing federation | No idle peer traffic while no requests/jobs exist. A request to B routes to the current writer or reads a proven complete view; a bounded post-response job completes and ceases traffic. |
| Transfer A to B; inject retries, delay, partitions and restarts | At no point do two writers commit. The old writer is durably fenced before new activation. Stale-roster requests recover to a verified successor or safely fail. A missing node cannot vote by timeout; local outboxes may queue without remote writes. |
| Absorb A into B with a third member C and an offline device | All old nodes lock for that tenant, including C. Delay C's release acknowledgment: B must not reopen early. Kill processes at prepare, decision, transfer and release; after recovery the same data/decision survives. Shut off A after the safe verdict and verify search, device retry, tombstone and discovery still work from B/C. Repeat with a lost receipt and a stale cursor. |
| Backward and forward compatibility | A v1 client ignores an additive response field, refuses unknown semantics, retries a batch without duplication and consumes a valid successor without replacing its pending outbox. Peer protocol mismatch cannot turn a frozen node writable. |

Implement in this order: (1) shared domain and C/S OpenAPI plus local sync/search; (2) signed manifest, durable fences and S/S conformance across multiple instances; (3) whole-federation absorption and recovery fault injection; (4) provider-neutral export/restore and public operator guide. Steps are implementation milestones, not scope cuts: all listed federation invariants and acceptance cases are required for v1. Automatic disaster failover, multi-primary replication, Cloudflare deployment automation, and AI enrichment are outside v1.
