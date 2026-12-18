package federation

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"

	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

type failoverWire struct {
	s     *sim
	from  string
	block func(Member, string) bool
}

func (wire failoverWire) Call(ctx context.Context, m Member, path string, parent Federation, job JobContext, body, out any) error {
	if wire.block != nil && wire.block(m, path) {
		return NotWriter
	}
	b, err := json.Marshal(body)
	if err != nil {
		return err
	}
	answer, err := wire.s.nodes[m.NodeID].HandleTransition(ctx, path, parent, job, wire.from, b)
	if err != nil {
		return err
	}
	b, err = json.Marshal(answer)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, out)
}

func TestCoordinatorResumesAfterMissingDecisionAck(t *testing.T) {
	s := testSim(t, "absorb")
	_, err := s.nodes["a"].Start(s.ctx, s.parent, s.c.Plan)
	must(t, err)
	a := Runner{Engine: s.nodes["a"], Transport: failoverWire{s: s, from: "a"}}
	b := Runner{Engine: s.nodes["b"], Transport: failoverWire{s: s, from: "b"}, Stage: func(_ context.Context, _ Federation, _ JobContext, cuts []FreezeReceipt) (Checkpoint, json.RawMessage, error) {
		for _, cut := range cuts {
			if cut.Proof.NodeID == "a" {
				return cut.Checkpoint, json.RawMessage(`{"data":"verified"}`), nil
			}
		}
		return Checkpoint{}, nil, Untrusted
	}}
	if _, err = a.RunCoordinator(s.ctx, s.c.JobID); !errors.Is(err, Locked) {
		t.Fatalf("expected remote staging blocker: %v", err)
	}
	must(t, b.RunDestination(s.ctx, s.c.JobID))
	a.Transport = failoverWire{s: s, from: "a", block: func(m Member, path string) bool { return m.NodeID == "c" && path == TransitionPrefix+"decision" }}
	if _, err = a.RunCoordinator(s.ctx, s.c.JobID); !errors.Is(err, NotWriter) {
		t.Fatalf("missing peer did not park: %v", err)
	}
	newID, err := DigestManifest(s.c.Plan.Successor.Manifest)
	must(t, err)
	if !errors.Is(s.canWrite("b", newID), Locked) {
		t.Fatal("target unlocked without all acknowledgements")
	}
	s.nodes["a"] = s.engine("a")
	a.Engine = s.nodes["a"]
	a.Transport = failoverWire{s: s, from: "a"}
	status, err := a.RunCoordinator(s.ctx, s.c.JobID)
	must(t, err)
	if status.Phase != "complete" {
		t.Fatalf("expected complete, got %+v", status)
	}
	must(t, s.canWrite("b", newID))
}

func TestSignedSnapshotRangesAndCorruption(t *testing.T) {
	s := testSim(t, "handoff")
	id, err := DigestManifest(s.parent.Manifest)
	must(t, err)
	checkpoint := Checkpoint{CommitSeq: "1", Digest: identity.HashRaw([]byte("test tip"))}
	obj := func(v any) json.RawMessage { b, err := json.Marshal(v); must(t, err); return b }
	header := obj(map[string]any{"kind": "header", "manifest_id": id, "checkpoint": checkpoint, "oldest_supported_seq": "0"})
	payload := obj(map[string]any{"kind": "video", "video": map[string]any{"title": strings.Repeat("x", ChunkBytes), "contexts": []string{"東京"}}})
	snapshot, err := BuildSnapshot(s.ctx, s.parent, checkpoint, "a", []json.RawMessage{header, payload}, s.nodes["a"].SignNode)
	must(t, err)
	if len(snapshot.Descriptor.Chunks) != 2 {
		t.Fatal("line did not split across chunks")
	}
	chunks := snapshot.Chunks()
	r, err := snapshot.Range(snapshot.Descriptor.ID, snapshot.Descriptor.Chunks[0].Digest, 100, 300)
	must(t, err)
	if !bytes.Equal(r, chunks[0][100:400]) {
		t.Fatal("chunk offsets differ")
	}
	rows, err := VerifySnapshot(s.parent.Manifest, snapshot.Descriptor, chunks)
	must(t, err)
	if len(rows) != 2 {
		t.Fatal("line reconstruction failed")
	}
	chunks[1][0] ^= 1
	if _, err = VerifySnapshot(s.parent.Manifest, snapshot.Descriptor, chunks); !errors.Is(err, Untrusted) {
		t.Fatalf("changed bytes accepted: %v", err)
	}
	bad := snapshot.Descriptor
	bad.SourceNodeID = "b"
	if err = VerifyDescriptor(s.parent.Manifest, bad); !errors.Is(err, Untrusted) {
		t.Fatalf("unsigned descriptor change accepted: %v", err)
	}
}

func TestReplicaRejectsForkedOrTamperedCommit(t *testing.T) {
	s := testSim(t, "handoff")
	st := s.stores["a"]
	var entry CommitEntry
	must(t, st.Update(s.ctx, func(ctx context.Context, state *State) error {
		var err error
		entry, err = s.nodes["a"].MakeCommit(ctx, state, state.ActiveID, 10, nil, nil, nil,
			[]json.RawMessage{json.RawMessage(`{"commit_seq":"10","kind":"device.revoke","device_id":"old"}`)})
		return err
	}))
	must(t, VerifyCommit(s.parent.Manifest, entry))
	data, err := json.Marshal(entry)
	must(t, err)
	var bad CommitEntry
	must(t, Decode(data, &bad))
	bad.Changes = []json.RawMessage{json.RawMessage(`{"commit_seq":"10","kind":"device.revoke","device_id":"other"}`)}
	if !errors.Is(VerifyCommit(s.parent.Manifest, bad), Untrusted) {
		t.Fatal("modified commit verified")
	}
	manifest := s.c.Plan.ParentManifestID
	apply := func(context.Context, CommitEntry) error { return nil }
	if !errors.Is(s.nodes["b"].ApplyCommits(s.ctx, manifest, []CommitEntry{entry}, apply), Untrusted) {
		t.Fatal("replica accepted an unlinked entry")
	}
	must(t, s.stores["b"].Update(s.ctx, func(_ context.Context, state *State) error {
		state.Tip = entry.PreviousCheckpoint
		state.Covered = &state.Tip
		return nil
	}))
	must(t, s.nodes["b"].ApplyCommits(s.ctx, manifest, []CommitEntry{entry}, apply))
	must(t, st.View(s.ctx, func(_ context.Context, state *State) error {
		r, err := state.PullCommits(entry.PreviousCheckpoint, nil, 20, 50000)
		if err != nil {
			return err
		}
		if r.HasMore || r.LastCheckpoint != entry.Checkpoint || len(r.Entries) != 1 {
			return Untrusted
		}
		return nil
	}))
}
