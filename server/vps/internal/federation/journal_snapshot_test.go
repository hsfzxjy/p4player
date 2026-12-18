package federation

import (
	"context"
	"encoding/json"
	"errors"
	"testing"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

func snapshotWithTwoEpochs(t *testing.T) (*sim, State, *catalog.State, *identity.Tenant) {
	t.Helper()
	s := testSim(t, "handoff")
	var first CommitEntry
	must(t, s.stores["a"].Update(s.ctx, func(ctx context.Context, state *State) error {
		var err error
		first, err = s.nodes["a"].MakeCommit(ctx, state, state.ActiveID, 10, nil, nil, nil, nil)
		return err
	}))
	source := Federation{OwnerManifest: s.c.Plan.Successor, ActivationProof: json.RawMessage(`{}`)}
	sourceID, err := DigestManifest(source.Manifest)
	must(t, err)
	f := State{Active: source, ActiveID: sourceID, NodeID: "b", Mode: Active, Tip: first.Checkpoint,
		Historical: map[string]Federation{s.c.Plan.ParentManifestID: s.parent}, History: []CommitEntry{first}}
	second, err := s.nodes["b"].MakeCommit(s.ctx, &f, sourceID, 11, nil, nil, nil, nil)
	must(t, err)
	cat := &catalog.State{Seq: 11, OldestSeq: 11, CertifiedDigest: second.Checkpoint.Digest}
	must(t, cat.Init())
	tenant := &identity.Tenant{ID: source.Manifest.TenantID, LibraryID: source.Manifest.LibraryID, Charter: identity.Object{"fixture": "test"}}
	return s, f, cat, tenant
}

func TestSnapshotCarriesAuthenticatedSignedJournalAcrossEpochs(t *testing.T) {
	s, f, cat, tenant := snapshotWithTwoEpochs(t)
	records, err := SnapshotRecords(cat, tenant, &f)
	must(t, err)
	snap, err := BuildSnapshot(s.ctx, f.Active, f.Tip, f.NodeID, records, s.nodes["b"].SignNode)
	must(t, err)
	verified, err := VerifySnapshot(f.Active.Manifest, snap.Descriptor, snap.Chunks())
	must(t, err)
	b, err := MaterializeSnapshot(verified, f.Tip, f.Active.Manifest)
	must(t, err)
	oldest := f.History[0].PreviousCheckpoint
	if b.OldestJournalSeq != oldest.CommitSeq || len(b.Journal) != 2 || !b.CoversJournalCheckpoint(oldest) {
		t.Fatalf("history dropped: %+v", b.Journal)
	}
	peer := State{Tip: f.Tip, History: b.Journal}
	r, err := peer.PullCommits(oldest, nil, 20, 524288)
	must(t, err)
	if len(r.Entries) != 2 || r.Entries[0].Epoch != "1" || r.Entries[1].Epoch != "2" || r.LastCheckpoint != f.Tip || r.HasMore {
		t.Fatalf("unexpected range after installation: %+v", r)
	}
}

func TestSnapshotJournalRejectsOmissionsForeignLineageAndCheckpointMismatch(t *testing.T) {
	_, f, cat, tenant := snapshotWithTwoEpochs(t)
	records, err := SnapshotRecords(cat, tenant, &f)
	must(t, err)
	mutate := func(filter func(map[string]any) bool, change func(map[string]any) map[string]any) []json.RawMessage {
		t.Helper()
		r := make([]json.RawMessage, 0, len(records))
		for _, raw := range records {
			o, e := identity.DecodeObject(raw)
			must(t, e)
			if filter(o) {
				o = change(o)
				if o == nil {
					continue
				}
				raw, e = json.Marshal(o)
				must(t, e)
			}
			r = append(r, raw)
		}
		return r
	}
	matching := func(kind string) func(map[string]any) bool {
		return func(o map[string]any) bool { return o["kind"] == kind }
	}
	drop := func(map[string]any) map[string]any { return nil }
	epoch1Lineage := func(o map[string]any) bool {
		return o["kind"] == "lineage" && identity.Obj(identity.Obj(o["federation"])["manifest"])["epoch"] == "1"
	}
	epoch2Entry := func(o map[string]any) bool {
		return o["kind"] == "journal_entry" && identity.Obj(o["entry"])["epoch"] == "2"
	}
	for _, tc := range []struct {
		name string
		rows []json.RawMessage
	}{
		{"compaction not represented in current floor", mutate(matching("journal_entry"), drop)},
		{"missing final signed cut", mutate(epoch2Entry, drop)},
		{"missing old writer chain", mutate(epoch1Lineage, drop)},
		{"unconnected alternative old writer chain", mutate(epoch1Lineage, func(o map[string]any) map[string]any {
			identity.Obj(identity.Obj(o["federation"])["manifest"])["writer_node_id"] = "c"
			return o
		})},
		{"modified entry", mutate(epoch2Entry, func(o map[string]any) map[string]any {
			identity.Obj(o["entry"])["changes"] = []any{map[string]any{"kind": "device.revoke", "commit_seq": "11", "device_id": "victim"}}
			return o
		})},
		{"wrong oldest", mutate(matching("header"), func(o map[string]any) map[string]any {
			o["oldest_supported_seq"] = "0"
			return o
		})},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := MaterializeSnapshot(tc.rows, f.Tip, f.Active.Manifest); !errors.Is(err, Untrusted) {
				t.Fatalf("unverified journal admitted: %v", err)
			}
		})
	}
}

func TestCompactedSnapshotKeepsExplicitPeerReset(t *testing.T) {
	_, f, cat, tenant := snapshotWithTwoEpochs(t)
	older := f.History[0].PreviousCheckpoint
	f.History = nil
	records, err := SnapshotRecords(cat, tenant, &f)
	must(t, err)
	b, err := MaterializeSnapshot(records, f.Tip, f.Active.Manifest)
	must(t, err)
	if b.OldestJournalSeq != f.Tip.CommitSeq || len(b.Journal) != 0 || b.CoversJournalCheckpoint(older) {
		t.Fatal("missing history advertised as available")
	}
	state := State{Tip: f.Tip, History: b.Journal}
	if _, err = state.PullCommits(older, nil, 20, 524288); !errors.Is(err, ErrSnapshotRequired) {
		t.Fatalf("wanted explicit peer reset: %v", err)
	}
}
