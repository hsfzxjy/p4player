//go:build linux && cgo

package vps

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"regexp"
	"strconv"
	"time"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

const LegacyBundleLimit = federation.MaxSnapshotBytes / 2
const legacyImportKind = "legacy.import"

var legacyUUID = regexp.MustCompile("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

type legacyBundle struct {
	Version          int                   `json:"version"`
	TenantID         string                `json:"tenant_id"`
	SourceLibraryID  string                `json:"source_library_id"`
	SourceManifestID string                `json:"source_manifest_id"`
	SourceCheckpoint federation.Checkpoint `json:"source_checkpoint"`
	Records          []json.RawMessage     `json:"records"`
}

type LegacyImportResult struct {
	ImportID   string                `json:"import_id"`
	Checkpoint federation.Checkpoint `json:"checkpoint"`
	Replayed   bool                  `json:"replayed"`
}

type legacyApproval struct {
	value              O
	version, signature string
	expires            time.Time
}

func parseLegacyApproval(raw []byte, keys ...string) (legacyApproval, error) {
	a, err := identity.DecodeObject(raw)
	if err != nil {
		return legacyApproval{}, bad()
	}
	value := obj(a["authorization"])
	if len(a) != 3 || len(value) != len(keys)+1 || str(a["key_version"]) == "" || str(a["signature"]) == "" {
		return legacyApproval{}, bad()
	}
	for _, key := range keys {
		if _, ok := value[key]; !ok {
			return legacyApproval{}, bad()
		}
	}
	expires, err := time.Parse(time.RFC3339, str(value["expires_at"]))
	if err != nil {
		return legacyApproval{}, bad()
	}
	return legacyApproval{value, str(a["key_version"]), str(a["signature"]), expires}, nil
}

func (a legacyApproval) verify(domain string, owner *identity.Tenant, f *federation.State) error {
	now := time.Now()
	if !now.Before(a.expires) || a.expires.Sub(now) > 24*time.Hour ||
		owner.KeyVersion != a.version || owner.ID != f.Active.Manifest.TenantID || owner.LibraryID != f.Active.Manifest.LibraryID {
		return federation.Untrusted
	}
	key, err := identity.Decode64(owner.OwnerKey, 32)
	if err != nil || !identity.Verify(domain, key, a.signature, scope(*f), O{"role": "owner", "key_version": a.version}, a.value) {
		return federation.Untrusted
	}
	return nil
}

func checkLegacyAuthority(f *federation.State, library, node string) error {
	if f.Active.Manifest.LibraryID != library {
		return federation.NotMember
	}
	if f.ReservedJob != "" {
		return federation.Locked
	}
	return f.CheckWrite(f.ActiveID, node)
}

// LegacyExport writes only catalog records; credentials, wrapping keys, receipts
// and scope authority are never part of a portable independent deposit.
func (s *Server) LegacyExport(ctx context.Context, tenant, library string, approval []byte) ([]byte, error) {
	a, err := parseLegacyApproval(approval, "checkpoint")
	if err != nil {
		return nil, err
	}
	want, err := readCheckpoint(a.value["checkpoint"])
	if err != nil {
		return nil, err
	}
	owner, err := s.identity.ExportTenant(ctx, tenant, library)
	if err != nil {
		return nil, err
	}
	var out []byte
	err = (fedStore{s, tenant}).View(ctx, func(ctx context.Context, f *federation.State) error {
		if err := checkLegacyAuthority(f, library, s.nodeFor(tenant)); err != nil {
			return err
		}
		if err := a.verify("legacy-export", owner, f); err != nil {
			return err
		}
		if f.Tip != want {
			return federation.Stale
		}
		c := ctx.Value(txKey{}).(tenantTx).conn
		var cat catalog.State
		if ok, err := c.Read(catRow, &cat); err != nil {
			return err
		} else if !ok {
			return federation.NotMember
		}
		if cat.Checkpoint().CommitSeq != want.CommitSeq || cat.CertifiedDigest != want.Digest {
			return federation.Untrusted
		}
		cat.Receipts = nil
		rows, err := cat.ExportSnapshotRecords()
		if err != nil {
			return err
		}
		out, err = json.Marshal(legacyBundle{1, tenant, library, f.ActiveID, want, rows})
		if err != nil {
			return err
		}
		if len(out)+1 > LegacyBundleLimit {
			return fmt.Errorf("legacy bundle exceeds %d bytes", LegacyBundleLimit)
		}
		return nil
	})
	return out, err
}

// LegacyImport commits metadata, index, cursor floor and the certified journal
// marker in the same encrypted writer transaction.
func (s *Server) LegacyImport(ctx context.Context, tenant, library string, approval, data []byte) (LegacyImportResult, error) {
	a, err := parseLegacyApproval(approval, "import_id", "previous_checkpoint", "bundle_digest")
	if err != nil {
		return LegacyImportResult{}, err
	}
	importID := str(a.value["import_id"])
	digest := str(a.value["bundle_digest"])
	if len(data) == 0 || len(data) > LegacyBundleLimit || !legacyUUID.MatchString(importID) || identity.HashRaw(data) != digest {
		return LegacyImportResult{}, federation.Untrusted
	}
	prior, err := readCheckpoint(a.value["previous_checkpoint"])
	if err != nil {
		return LegacyImportResult{}, err
	}
	owner, err := s.identity.ExportTenant(ctx, tenant, library)
	if err != nil {
		return LegacyImportResult{}, err
	}
	// Verify owner and the pinned active manifest before parsing the larger payload.
	fs := fedStore{s, tenant}
	authorize := func(f *federation.State) error {
		if err := checkLegacyAuthority(f, library, s.nodeFor(tenant)); err != nil {
			return err
		}
		return a.verify("legacy-import", owner, f)
	}
	if err = fs.View(ctx, func(_ context.Context, f *federation.State) error { return authorize(f) }); err != nil {
		return LegacyImportResult{}, err
	}
	envelope, err := identity.DecodeObject(data)
	if err != nil || len(envelope) != 6 || len(obj(envelope["source_checkpoint"])) != 2 {
		return LegacyImportResult{}, bad()
	}
	var b legacyBundle
	if err = json.Unmarshal(data, &b); err != nil || b.Version != 1 || b.TenantID != tenant || !legacyUUID.MatchString(b.SourceLibraryID) ||
		!digestPattern.MatchString(b.SourceManifestID) || !validReplicaCheckpoint(b.SourceCheckpoint) || len(b.Records) == 0 {
		return LegacyImportResult{}, federation.Untrusted
	}
	result := LegacyImportResult{ImportID: importID}
	err = fs.Update(ctx, func(ctx context.Context, f *federation.State) error {
		if err := authorize(f); err != nil {
			return err
		}
		if b.SourceManifestID == f.ActiveID {
			return federation.Untrusted
		}
		c := ctx.Value(txKey{}).(tenantTx).conn
		var entries []O
		if _, err := c.Read(journalRow, &entries); err != nil {
			return err
		}
		for _, entry := range entries {
			for _, change := range arr(entry["changes"]) {
				m := obj(change)
				if m["kind"] == legacyImportKind && m["import_id"] == importID {
					previous, err := readCheckpoint(entry["previous_checkpoint"])
					if err != nil || previous != prior || m["bundle_digest"] != digest {
						return federation.Conflict
					}
					result.Checkpoint, err = readCheckpoint(entry["checkpoint"])
					result.Replayed = err == nil
					return err
				}
				if m["kind"] == legacyImportKind && m["bundle_digest"] == digest {
					return federation.Conflict
				}
			}
		}
		if f.Tip != prior {
			return federation.Stale
		}
		var cat catalog.State
		if ok, err := c.Read(catRow, &cat); err != nil {
			return err
		} else if !ok {
			return federation.NotMember
		}
		if cat.Seq == math.MaxUint64 || cat.Checkpoint().CommitSeq != prior.CommitSeq || cat.CertifiedDigest != prior.Digest {
			return federation.Untrusted
		}
		source := catalog.Checkpoint{CommitSeq: b.SourceCheckpoint.CommitSeq, Digest: b.SourceCheckpoint.Digest}
		if err := cat.MergeLegacyRecords(b.Records, source); err != nil {
			return err
		}
		if err := validateSnapshotQuota(c, &cat); err != nil {
			return err
		}
		cat.Seq++
		cat.OldestSeq = cat.Seq
		cat.Log = nil
		cat.Commits = nil
		seq := strconv.FormatUint(cat.Seq, 10)
		marker := O{"kind": legacyImportKind, "commit_seq": seq, "import_id": importID, "source_library_id": b.SourceLibraryID, "source_manifest_id": b.SourceManifestID, "source_checkpoint": b.SourceCheckpoint, "bundle_digest": digest}
		if err := s.appendEntry(f, &entries, seq, nil, nil, nil, []O{marker}); err != nil {
			return err
		}
		result.Checkpoint = f.Tip
		cat.CertifiedDigest = f.Tip.Digest
		// A replica is required to fetch a snapshot across this boundary. Do
		// not commit a cut that cannot be produced by the peer snapshot format,
		// including the authority proof and existing signed journal.
		rawEntries, err := json.Marshal(entries)
		if err != nil {
			return err
		}
		view := *f
		if err = json.Unmarshal(rawEntries, &view.History); err != nil {
			return err
		}
		rows, err := federation.SnapshotRecords(&cat, owner, &view)
		if err != nil {
			return err
		}
		if _, err = federation.BuildSnapshot(ctx, view.Active, view.Tip, view.NodeID, rows, s.recordSigning); err != nil {
			return err
		}
		if err := replaceIndex(c, &cat, nil); err != nil {
			return err
		}
		if err := c.Write(catRow, &cat); err != nil {
			return err
		}
		return c.Write(journalRow, entries)
	})
	return result, err
}
