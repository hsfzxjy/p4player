//go:build linux && cgo

package vps

import (
	"context"
	"encoding/json"
	"errors"
	"strconv"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

const snapshotManifestRoute = "/federation/v1/snapshot/manifest"
const snapshotChunkRoute = "/federation/v1/snapshot/chunk"
const snapshotIdentityRow = "snapshot_identity_pending"

func (s *Server) recordSigning(_ context.Context, id, label string, scope, value map[string]any) (string, error) {
	node, key, err := identity.NodeIdentity(s.key, str(scope["tenant_id"]))
	if err != nil {
		return "", err
	}
	if id != node {
		return "", federation.Forbidden
	}
	return identity.Sign(label, key, scope, O{"role": "node", "node_id": id}, value)
}

func (s *Server) exportSnapshot(ctx context.Context, tenant, library string, want federation.Checkpoint, job *federation.JobContext) (*federation.Snapshot, error) {
	// Identity operations may acquire the tenant lock while holding the
	// control lock. Read control first; the pinned checkpoint check inside
	// the tenant transaction detects sequenced authorization changes.
	t, err := s.identity.ExportTenant(ctx, tenant, library)
	if err != nil {
		return nil, err
	}
	var rows []json.RawMessage
	var active federation.Federation
	err = s.store.With(ctx, tenant, false, false, func(c *storage.Conn) error {
		var f federation.State
		have, err := c.Read(fedRow, &f)
		if err != nil {
			return err
		}
		if !have || f.Active.Manifest.LibraryID != library {
			return federation.NotMember
		}
		if want != f.Tip {
			return federation.Stale
		}
		if job == nil {
			if err = f.CheckRead(f.ActiveID); err != nil {
				return err
			}
			if f.Mode == federation.Replica && (f.Covered == nil || *f.Covered != want) {
				return federation.NotWriter
			}
		} else {
			j := f.Jobs[job.JobID]
			if j == nil || j.Context.PlanDigest != job.PlanDigest || f.FrozenJob != job.JobID ||
				j.Freeze == nil || j.Freeze.Checkpoint != want {
				return federation.Locked
			}
		}
		var state catalog.State
		have, err = c.Read(catRow, &state)
		if err != nil {
			return err
		}
		if !have {
			return federation.NotWriter
		}
		if _, err = c.Read(journalRow, &f.History); err != nil {
			return err
		}
		rows, err = federation.SnapshotRecords(&state, t, &f)
		active = f.Active
		return err
	})
	if err != nil {
		return nil, err
	}
	return federation.BuildSnapshot(ctx, active, want, s.nodeFor(tenant), rows, s.recordSigning)
}

func (s *Server) snapshotPeer(ctx context.Context, path string, f federation.State, job *federation.JobContext, sender string, b O) (any, error) {
	if sender == f.NodeID || sender == "" || job != nil && sender != job.Plan.DestinationNodeID {
		return nil, federation.Forbidden
	}
	tenant, library := f.Active.Manifest.TenantID, f.Active.Manifest.LibraryID
	switch path {
	case snapshotManifestRoute:
		if len(b) != 1 {
			return nil, bad()
		}
		checkpoint, err := readCheckpoint(b["checkpoint"])
		if err != nil {
			return nil, err
		}
		x, err := s.exportSnapshot(ctx, tenant, library, checkpoint, job)
		if err != nil {
			return nil, err
		}
		return x.Descriptor, nil
	case snapshotChunkRoute:
		if len(b) != 4 {
			return nil, bad()
		}
		offset, ok := asInt(b["offset"])
		length, ok2 := asInt(b["length"])
		if !ok || !ok2 || offset < 0 || length < 1 || offset >= federation.ChunkBytes || length > federation.ChunkBytes {
			return nil, bad()
		}
		x, err := s.exportSnapshot(ctx, tenant, library, f.Tip, job)
		if err != nil {
			return nil, err
		}
		raw, err := x.Range(str(b["snapshot_id"]), str(b["chunk_digest"]), offset, length)
		if err != nil {
			return nil, err
		}
		return snapshotBytes{Data: raw, Offset: offset}, nil
	default:
		return nil, federation.Invalid
	}
}

func asInt(v any) (int, bool) {
	n, ok := v.(json.Number)
	if !ok {
		return 0, false
	}
	x, err := strconv.Atoi(n.String())
	return x, err == nil
}

func (s *Server) transferSnapshot(ctx context.Context, parent federation.Federation, job federation.JobContext, source federation.Member, checkpoint federation.Checkpoint) (federation.CatalogBundle, error) {
	var desc federation.SnapshotDescriptor
	body := O{"checkpoint": checkpoint}
	if err := s.callPeer(ctx, source, snapshotManifestRoute, parent, &job, body, &desc); err != nil {
		return federation.CatalogBundle{}, err
	}
	if desc.Checkpoint != checkpoint || desc.SourceNodeID != source.NodeID {
		return federation.CatalogBundle{}, federation.Untrusted
	}
	if err := federation.VerifyDescriptor(parent.Manifest, desc); err != nil {
		return federation.CatalogBundle{}, err
	}
	parts := make([][]byte, 0, len(desc.Chunks))
	for _, chunk := range desc.Chunks {
		b := O{"snapshot_id": desc.ID, "chunk_digest": chunk.Digest, "offset": 0, "length": chunk.Length}
		data, err := s.exchangePeer(ctx, source, snapshotChunkRoute, parent, &job, b)
		if err != nil {
			return federation.CatalogBundle{}, err
		}
		if len(data) != chunk.Length || identity.HashRaw(data) != chunk.Digest {
			return federation.CatalogBundle{}, federation.Untrusted
		}
		parts = append(parts, data)
	}
	rows, err := federation.VerifySnapshot(parent.Manifest, desc, parts)
	if err != nil {
		return federation.CatalogBundle{}, err
	}
	return federation.MaterializeSnapshot(rows, checkpoint, parent.Manifest)
}

func (s *Server) stageDestination(ctx context.Context, parent federation.Federation, job federation.JobContext, cuts []federation.FreezeReceipt) (federation.Checkpoint, json.RawMessage, error) {
	if s.nodeFor(parent.Manifest.TenantID) != job.Plan.DestinationNodeID {
		return federation.Checkpoint{}, nil, federation.Forbidden
	}
	writer, ok := parent.Manifest.Member(parent.Manifest.WriterNodeID)
	if !ok {
		return federation.Checkpoint{}, nil, federation.Untrusted
	}
	var tip federation.Checkpoint
	for _, cut := range cuts {
		if cut.Proof.NodeID == writer.NodeID {
			tip = cut.Checkpoint
		}
	}
	if tip.CommitSeq == "" {
		return federation.Checkpoint{}, nil, federation.Untrusted
	}
	tenant, library := parent.Manifest.TenantID, parent.Manifest.LibraryID
	var bundle federation.CatalogBundle
	var err error
	if s.nodeFor(parent.Manifest.TenantID) == writer.NodeID {
		var snap *federation.Snapshot
		snap, err = s.exportSnapshot(ctx, tenant, library, tip, &job)
		if err == nil {
			var rows []json.RawMessage
			rows, err = federation.VerifySnapshot(parent.Manifest, snap.Descriptor, snap.Chunks())
			if err == nil {
				bundle, err = federation.MaterializeSnapshot(rows, tip, parent.Manifest)
			}
		}
	} else {
		bundle, err = s.transferSnapshot(ctx, parent, job, writer, tip)
	}
	if err != nil {
		return federation.Checkpoint{}, nil, err
	}
	seq, err := strconv.ParseUint(tip.CommitSeq, 10, 64)
	if err != nil {
		return federation.Checkpoint{}, nil, federation.Untrusted
	}
	// V1 already routes all committed edits through this writer. A new
	// pending participant can contribute an empty cut. Independent deposits
	// must be merged by the owner-signed offline command before admission.
	for _, cut := range cuts {
		if _, old := parent.Manifest.Member(cut.Proof.NodeID); !old {
			for _, declared := range job.Plan.SourceIDs {
				if declared == cut.Proof.NodeID {
					return federation.Checkpoint{}, nil, federation.Untrusted
				}
			}
			if cut.Checkpoint.CommitSeq != "0" {
				return federation.Checkpoint{}, nil, federation.Untrusted
			}
			continue
		}
		n, err := strconv.ParseUint(cut.Checkpoint.CommitSeq, 10, 64)
		// A routing-only member can attest that it has no catalog.
		if err == nil && n == 0 && cut.Proof.NodeID != writer.NodeID && cut.Checkpoint.Digest == emptyCutDigest(tenant, library, cut.Proof.NodeID) {
			continue
		}
		if err != nil || n > seq || n == seq && tip != cut.Checkpoint {
			return federation.Checkpoint{}, nil, federation.Untrusted
		}
		if cut.Proof.NodeID != writer.NodeID && n < seq && !bundle.CoversJournalCheckpoint(cut.Checkpoint) {
			if err = s.proveSnapshotPrefix(ctx, parent, job, writer, cut.Checkpoint, tip, bundle.Lineage); err != nil {
				return federation.Checkpoint{}, nil, err
			}
		}
	}
	if s.nodeFor(tenant) != parent.Manifest.WriterNodeID || s.nodeFor(tenant) != job.Plan.Successor.Manifest.WriterNodeID {
		if err = s.store.With(ctx, tenant, false, false, func(c *storage.Conn) error {
			var f federation.State
			have, err := c.Read(fedRow, &f)
			if err != nil {
				return err
			}
			if !have || f.FrozenJob != job.JobID {
				return federation.Locked
			}
			return validateSnapshotQuota(c, &bundle.Catalog)
		}); err != nil {
			return federation.Checkpoint{}, nil, err
		}
	}
	b, err := json.Marshal(bundle)
	if err != nil {
		return federation.Checkpoint{}, nil, err
	}
	var reopened federation.CatalogBundle
	if err = json.Unmarshal(b, &reopened); err != nil || reopened.Catalog.CertifiedDigest != tip.Digest {
		return federation.Checkpoint{}, nil, federation.Untrusted
	}
	return tip, b, nil
}

func (s *Server) proveSnapshotPrefix(ctx context.Context, parent federation.Federation, job federation.JobContext, writer federation.Member, from, tip federation.Checkpoint, lineage []federation.SnapshotLineage) error {
	views := map[string]federation.Manifest{parent.Manifest.Epoch: parent.Manifest}
	for _, l := range lineage {
		if l.Federation.Manifest.TenantID != parent.Manifest.TenantID || l.Federation.Manifest.LibraryID != parent.Manifest.LibraryID {
			return federation.Untrusted
		}
		views[l.Federation.Manifest.Epoch] = l.Federation.Manifest
	}
	for requests := 0; requests < 100 && from != tip; requests++ {
		var page federation.CommitRange
		if s.nodeFor(parent.Manifest.TenantID) == writer.NodeID {
			// The coordinator can still validate its own persisted journal.
			if err := s.localSnapshotHistory(ctx, parent.Manifest.TenantID, from, tip, &page); err != nil {
				return err
			}
		} else if err := s.callPeer(ctx, writer, "/federation/v1/commits/pull", parent, &job,
			O{"after": from, "through": tip, "limit": 200, "target_bytes": 524288}, &page); err != nil {
			return err
		}
		if len(page.Entries) == 0 || len(page.Entries) > 200 {
			return federation.Untrusted
		}
		for _, entry := range page.Entries {
			view, ok := views[entry.Epoch]
			if !ok || entry.PreviousCheckpoint != from || federation.VerifyCommit(view, entry) != nil {
				return federation.Untrusted
			}
			from = entry.Checkpoint
		}
		if page.LastCheckpoint != from {
			return federation.Untrusted
		}
	}
	if from != tip {
		return federation.Untrusted
	}
	return nil
}

func (s *Server) localSnapshotHistory(ctx context.Context, tenant string, start, tip federation.Checkpoint, out *federation.CommitRange) error {
	return s.store.With(ctx, tenant, false, false, func(c *storage.Conn) error {
		var entries []federation.CommitEntry
		if _, err := c.Read(journalRow, &entries); err != nil {
			return err
		}
		f := federation.State{History: entries, Tip: tip}
		var err error
		*out, err = f.PullCommits(start, &tip, 200, 524288)
		return err
	})
}

func validateSnapshotQuota(c *storage.Conn, incoming *catalog.State) error {
	quota, err := readQuota(c)
	if err != nil {
		return err
	}
	if len(incoming.Videos) > quota {
		return failure{429, "tenant_quota_exceeded"}
	}
	return nil
}

type stagedIdentityRecord struct {
	ManifestID    string
	CharterDigest string
	Devices       map[string]identity.Device
}

func (s *Server) installDestination(ctx context.Context, f *federation.State, j *federation.Job, _ federation.Decision) error {
	tx, ok := ctx.Value(txKey{}).(tenantTx)
	if !ok || tx.tenant != j.Parent.Manifest.TenantID {
		return errors.New("missing destination tenant transaction")
	}
	if f.NodeID == j.Parent.Manifest.WriterNodeID && f.NodeID == j.Context.Plan.Successor.Manifest.WriterNodeID {
		// The live catalog is already the certified writer cut. Replacing
		// it with its own export would discard the journal prefix needed to
		// certify a lagging replica in the next transition.
		if j.Freeze == nil || f.Tip != j.Freeze.Checkpoint ||
			f.NodeID == j.Context.Plan.DestinationNodeID && (j.StagedTip == nil || *j.StagedTip != f.Tip) {
			return federation.Untrusted
		}
		return nil
	}
	if j.StagedTip == nil || len(j.StagedData) == 0 {
		return federation.Locked
	}
	var bundle federation.CatalogBundle
	if err := json.Unmarshal(j.StagedData, &bundle); err != nil {
		return err
	}
	tip := *j.StagedTip
	if bundle.Catalog.CertifiedDigest != tip.Digest || strconv.FormatUint(bundle.Catalog.Seq, 10) != tip.CommitSeq {
		return federation.Untrusted
	}
	var charterDigest string
	for _, l := range bundle.Lineage {
		cd, err := identity.Digest("charter-id", l.Charter)
		if err != nil || cd == "" {
			return federation.Untrusted
		}
		if charterDigest != "" && charterDigest != cd {
			return federation.Untrusted
		}
		charterDigest = cd
	}
	if charterDigest == "" {
		return federation.Untrusted
	}
	activeID, err := federation.DigestManifest(j.Context.Plan.Successor.Manifest)
	if err != nil {
		return err
	}
	if err = validateSnapshotQuota(tx.conn, &bundle.Catalog); err != nil {
		return err
	}
	if err = replaceIndex(tx.conn, &bundle.Catalog, nil); err != nil {
		return err
	}
	if err = tx.conn.Write(catRow, &bundle.Catalog); err != nil {
		return err
	}
	if err = tx.conn.Write(journalRow, bundle.Journal); err != nil {
		return err
	}
	if err = tx.conn.Write(snapshotIdentityRow, stagedIdentityRecord{ManifestID: activeID, CharterDigest: charterDigest, Devices: bundle.Devices}); err != nil {
		return err
	}
	if f.Historical == nil {
		f.Historical = map[string]federation.Federation{}
	}
	byID := map[string]federation.Federation{}
	for _, l := range bundle.Lineage {
		id, err := federation.DigestManifest(l.Federation.Manifest)
		if err != nil {
			return err
		}
		if l.Federation.Manifest.TenantID != j.Parent.Manifest.TenantID || l.Federation.Manifest.LibraryID != j.Parent.Manifest.LibraryID {
			return federation.Untrusted
		}
		byID[id] = l.Federation
	}
	// Retain only historical records linked to the pinned parent, not
	// arbitrary same-tenant metadata supplied by a snapshot source.
	parentID := j.Context.Plan.ParentManifestID
	old := j.Parent
	for {
		f.Historical[parentID] = old
		if old.Manifest.Previous == nil {
			break
		}
		olderID := *old.Manifest.Previous
		next, ok := byID[olderID]
		if !ok {
			break
		}
		epoch, err := identity.Counter(old.Manifest.Epoch)
		prev, err2 := identity.Counter(next.Manifest.Epoch)
		if err != nil || err2 != nil || epoch == 0 || prev != epoch-1 {
			return federation.Untrusted
		}
		old, parentID = next, olderID
	}
	f.Tip = tip
	f.Covered = &tip
	return nil
}

// Invoke after peer commit/release or before device Auth. This keeps the
// control-plane lock order one-way while replaying the durable SQL marker.
func (s *Server) refreshSnapshotIdentity(ctx context.Context, tenant, library string) error {
	var record stagedIdentityRecord
	var cert federation.Federation
	var discovered bool
	err := s.store.With(ctx, tenant, false, false, func(c *storage.Conn) error {
		var f federation.State
		have, err := c.Read(fedRow, &f)
		if err != nil || !have {
			return err
		}
		if f.Active.Manifest.LibraryID != library || f.ActiveID == "" {
			return nil
		}
		discovered = true
		_, err = c.Read(snapshotIdentityRow, &record)
		if err != nil {
			return err
		}
		if record.ManifestID != "" && record.ManifestID != f.ActiveID {
			return federation.Stale
		}
		cert = f.Active
		return nil
	})
	if err != nil || !discovered {
		return err
	}
	var incoming *identity.Tenant
	already := false
	if err = s.UpdateIdentity(ctx, "identity", func(id *identity.State) error {
		t := id.Tenants[tenant]
		if t == nil || t.LibraryID != library {
			return federation.NotMember
		}
		if record.CharterDigest != "" && record.CharterDigest != t.CharterDigest {
			return federation.Untrusted
		}
		if record.ManifestID == "" && !t.Pending {
			a, ae := identity.Canonical(cert)
			b, be := identity.Canonical(t.Federation)
			if ae == nil && be == nil && string(a) == string(b) {
				already = true
				return nil
			}
		}
		copy := *t
		if record.ManifestID != "" {
			copy.Devices = record.Devices
		}
		incoming = &copy
		return nil
	}); err != nil || already {
		return err
	}
	wireCert, err := wire(cert)
	if err != nil {
		return err
	}
	if err = s.identity.InstallTenant(ctx, incoming, wireCert); err != nil {
		return err
	}
	if record.ManifestID == "" {
		return nil
	}
	return s.store.With(ctx, tenant, false, true, func(c *storage.Conn) error {
		var now stagedIdentityRecord
		have, err := c.Read(snapshotIdentityRow, &now)
		if err != nil || !have || now.ManifestID != record.ManifestID {
			return err
		}
		return c.Write(snapshotIdentityRow, stagedIdentityRecord{})
	})
}
