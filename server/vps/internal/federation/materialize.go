package federation

import (
	"encoding/json"
	"sort"
	"strconv"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

type SnapshotLineage struct {
	Kind       string          `json:"kind"`
	Charter    identity.Object `json:"charter"`
	Federation Federation      `json:"federation"`
}

type SnapshotDevice struct {
	Kind    string   `json:"kind"`
	ID      string   `json:"device_id"`
	Key     string   `json:"public_key"`
	Scopes  []string `json:"scopes"`
	Revoked bool     `json:"revoked"`
}

type SnapshotRetirement struct {
	Kind        string `json:"kind"`
	NodeID      string `json:"node_id"`
	Epoch       string `json:"epoch"`
	SuccessorID string `json:"successor_manifest_id"`
}

type snapshotJournalEntry struct {
	Kind  string      `json:"kind"`
	Entry CommitEntry `json:"entry"`
}

type CatalogBundle struct {
	OldestJournalSeq string                     `json:"oldest_journal_seq"`
	Journal          []CommitEntry              `json:"journal"`
	Catalog          catalog.State              `json:"catalog"`
	Devices          map[string]identity.Device `json:"devices"`
	Retirements      []SnapshotRetirement       `json:"retirement_fences"`
	Lineage          []SnapshotLineage          `json:"lineage"`
	OwnerDelegations []json.RawMessage          `json:"owner_delegations"`
}

func SnapshotRecords(cat *catalog.State, tenant *identity.Tenant, f *State) ([]json.RawMessage, error) {
	if cat == nil || tenant == nil || f == nil || f.ActiveID == "" ||
		tenant.ID != f.Active.Manifest.TenantID || tenant.LibraryID != f.Active.Manifest.LibraryID ||
		cat.CertifiedDigest != f.Tip.Digest || strconv.FormatUint(cat.Seq, 10) != f.Tip.CommitSeq {
		return nil, Untrusted
	}
	catalogRecords, err := cat.ExportSnapshotRecords()
	if err != nil {
		return nil, err
	}
	rows := make([]json.RawMessage, 0, len(catalogRecords)+len(tenant.Devices)+len(f.History)+2)
	oldest := f.Tip.CommitSeq
	if len(f.History) != 0 {
		oldest = f.History[0].PreviousCheckpoint.CommitSeq
	}
	appendRecord := func(x any) error {
		raw, err := json.Marshal(x)
		if err == nil {
			rows = append(rows, raw)
		}
		return err
	}
	if err = appendRecord(map[string]any{"kind": "header", "manifest_id": f.ActiveID, "checkpoint": f.Tip, "oldest_supported_seq": oldest}); err != nil {
		return nil, err
	}
	rows = append(rows, catalogRecords...)
	deviceIDs := make([]string, 0, len(tenant.Devices))
	for id := range tenant.Devices {
		deviceIDs = append(deviceIDs, id)
	}
	sort.Strings(deviceIDs)
	for _, id := range deviceIDs {
		d := tenant.Devices[id]
		scopes := append([]string{}, d.Scope...)
		r := SnapshotDevice{Kind: "device_grant", ID: id, Key: d.Key, Scopes: scopes, Revoked: d.Revoked}
		if err = appendRecord(r); err != nil {
			return nil, err
		}
	}
	feds := map[string]Federation{f.ActiveID: f.Active}
	for id, prior := range f.Historical {
		feds[id] = prior
	}
	jobIDs := make([]string, 0, len(f.Jobs))
	for id := range f.Jobs {
		jobIDs = append(jobIDs, id)
	}
	sort.Strings(jobIDs)
	for _, id := range jobIDs {
		j := f.Jobs[id]
		id, err := DigestManifest(j.Parent.Manifest)
		if err != nil {
			return nil, err
		}
		feds[id] = j.Parent
		if j.Decision == nil || j.Decision.Decision != "commit" {
			continue
		}
		next := j.Context.Plan.Successor
		newID, err := DigestManifest(next.Manifest)
		if err != nil {
			return nil, err
		}
		for _, m := range j.Parent.Manifest.Members {
			if _, ok := next.Manifest.Member(m.NodeID); ok {
				continue
			}
			if err = appendRecord(SnapshotRetirement{Kind: "retirement_fence", NodeID: m.NodeID, Epoch: j.Parent.Manifest.Epoch, SuccessorID: newID}); err != nil {
				return nil, err
			}
		}
	}
	keys := make([]string, 0, len(feds))
	for id := range feds {
		keys = append(keys, id)
	}
	sort.Strings(keys)
	lineage := make([]SnapshotLineage, 0, len(keys))
	for _, id := range keys {
		prior := SnapshotLineage{Kind: "lineage", Charter: tenant.Charter, Federation: feds[id]}
		lineage = append(lineage, prior)
		if err = appendRecord(prior); err != nil {
			return nil, err
		}
	}
	if err = validateSnapshotJournal(f.Active.Manifest, f.Tip, oldest, lineage, f.History); err != nil {
		return nil, err
	}
	for _, entry := range f.History {
		if err = appendRecord(snapshotJournalEntry{Kind: "journal_entry", Entry: entry}); err != nil {
			return nil, err
		}
	}
	return rows, nil
}

// MaterializeSnapshot builds a staged copy after VerifySnapshot. The caller
// still verifies lineage and the tenant's pinned charter before installation.
func MaterializeSnapshot(records []json.RawMessage, tip Checkpoint, source Manifest) (CatalogBundle, error) {
	b := CatalogBundle{Devices: map[string]identity.Device{}, Journal: []CommitEntry{}}
	sourceID, err := DigestManifest(source)
	if err != nil || validateManifest(source) != nil {
		return CatalogBundle{}, Untrusted
	}
	if len(records) == 0 || !validCheckpoint(tip) {
		return CatalogBundle{}, Invalid
	}
	catRows := make([]json.RawMessage, 0, len(records))
	for i, record := range records {
		obj, err := identity.DecodeObject(record)
		if err != nil {
			return CatalogBundle{}, Invalid
		}
		kind, ok := obj["kind"].(string)
		if !ok || (i == 0) != (kind == "header") {
			return CatalogBundle{}, Invalid
		}
		switch kind {
		case "header":
			if obj["manifest_id"] != sourceID {
				return CatalogBundle{}, Untrusted
			}
			b.OldestJournalSeq = identity.Str(obj["oldest_supported_seq"])
			if _, ok := sequence(b.OldestJournalSeq); !ok {
				return CatalogBundle{}, Invalid
			}
			if i != 0 {
				return CatalogBundle{}, Invalid
			}
			got, err := rawObject(tip)
			if err != nil {
				return CatalogBundle{}, Invalid
			}
			c, ok := obj["checkpoint"].(map[string]any)
			if !ok || c["commit_seq"] != got["commit_seq"] || c["digest"] != got["digest"] {
				return CatalogBundle{}, Untrusted
			}
		case "device_grant":
			var d SnapshotDevice
			if err = Decode(record, &d); err != nil {
				return CatalogBundle{}, err
			}
			if !idPattern.MatchString(d.ID) || d.Scopes == nil || len(d.Scopes) > 32 {
				return CatalogBundle{}, Invalid
			}
			if _, err = identity.Decode64(d.Key, 32); err != nil {
				return CatalogBundle{}, Invalid
			}
			if _, duplicate := b.Devices[d.ID]; duplicate {
				return CatalogBundle{}, Untrusted
			}
			b.Devices[d.ID] = identity.Device{Key: d.Key, Scope: d.Scopes, Revoked: d.Revoked}
		case "lineage":
			var l SnapshotLineage
			if err = Decode(record, &l); err != nil {
				return CatalogBundle{}, err
			}
			b.Lineage = append(b.Lineage, l)
		case "retirement_fence":
			var r SnapshotRetirement
			if err = Decode(record, &r); err != nil {
				return CatalogBundle{}, err
			}
			epoch, ok := sequence(r.Epoch)
			if !ok || epoch == 0 || !idPattern.MatchString(r.NodeID) || !digestPattern.MatchString(r.SuccessorID) {
				return CatalogBundle{}, Invalid
			}
			b.Retirements = append(b.Retirements, r)
		case "journal_entry":
			var j snapshotJournalEntry
			if err := Decode(record, &j); err != nil {
				return CatalogBundle{}, err
			}
			b.Journal = append(b.Journal, j.Entry)
		case "owner_delegation":
			b.OwnerDelegations = append(b.OwnerDelegations, record)
		case "video", "alias", "favorite_tombstone", "fragment_tombstone", "operation_receipt":
			catRows = append(catRows, record)
		default:
			return CatalogBundle{}, Invalid
		}
	}
	if err := b.Catalog.ImportSnapshotRecords(catRows, catalog.Checkpoint{CommitSeq: tip.CommitSeq, Digest: tip.Digest}); err != nil {
		return CatalogBundle{}, err
	}
	if err := validateSnapshotJournal(source, tip, b.OldestJournalSeq, b.Lineage, b.Journal); err != nil {
		return CatalogBundle{}, err
	}
	return b, nil
}

// validateSnapshotJournal admits a complete retained suffix only. Bind
// historical writer keys to the current, already verified manifest's digest
// chain, never to an unconnected same-tenant lineage row.
func validateSnapshotJournal(source Manifest, tip Checkpoint, oldest string, lineage []SnapshotLineage, entries []CommitEntry) error {
	cut, ok := sequence(tip.CommitSeq)
	floor, valid := sequence(oldest)
	if !validCheckpoint(tip) || !ok || !valid || floor > cut {
		return Untrusted
	}
	if len(entries) == 0 {
		if floor != cut {
			return Untrusted
		}
		return nil
	}
	if entries[0].PreviousCheckpoint.CommitSeq != oldest || entries[len(entries)-1].Checkpoint != tip {
		return Untrusted
	}
	known := map[string]Manifest{}
	for _, row := range lineage {
		m := row.Federation.Manifest
		if validateManifest(m) != nil || m.TenantID != source.TenantID || m.LibraryID != source.LibraryID {
			return Untrusted
		}
		id, err := DigestManifest(m)
		if err != nil {
			return err
		}
		if _, exists := known[id]; exists {
			return Untrusted
		}
		known[id] = m
	}
	trusted := map[string]Manifest{source.Epoch: source}
	for current := source; current.Previous != nil; {
		prior, ok := known[*current.Previous]
		if !ok {
			break
		}
		c, cOK := sequence(current.Epoch)
		p, pOK := sequence(prior.Epoch)
		if !pOK || !cOK || c < 2 || p != c-1 {
			return Untrusted
		}
		trusted[prior.Epoch] = prior
		current = prior
	}
	previous := entries[0].PreviousCheckpoint
	var epoch uint64
	for _, e := range entries {
		m, ok := trusted[e.Epoch]
		n, valid := sequence(e.Epoch)
		if !ok || !valid || n < epoch || e.PreviousCheckpoint != previous || VerifyCommit(m, e) != nil {
			return Untrusted
		}
		previous = e.Checkpoint
		epoch = n
	}
	return nil
}

// CoversJournalCheckpoint reports evidence only for the suffix verified during
// materialization; a compacted checkpoint is not silently claimed covered.
func (b CatalogBundle) CoversJournalCheckpoint(want Checkpoint) bool {
	if len(b.Journal) == 0 {
		return false
	}
	for _, entry := range b.Journal {
		if entry.PreviousCheckpoint == want || entry.Checkpoint == want {
			return true
		}
	}
	return false
}
