package catalog

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
)

func TestSnapshotRecordsPreserveCausalHistoryAndReceipts(t *testing.T) {
	var s State
	upsert(t, &s, "create", firstID, "Recorded title")
	add := rawOp("add", "context.add", firstID, map[string]string{"passage_id": "p", "text": "old text", "origin": "user"})
	push(t, &s, "device-a", add)
	revise := rawOp("revise", "context.revise", firstID, map[string]any{"revision": ContextRevision{"p", "p2", []string{"p"}, "new text", "user"}})
	push(t, &s, "device-b", revise)
	push(t, &s, "device-b", rawOp("remove", "context.remove", firstID, map[string]any{"passage_id": "p", "observed_heads": []string{"p2"}}))
	for _, pair := range [][2]string{{"a", ""}, {"b", "a"}} {
		push(t, &s, "device-b", rawOp("add-"+pair[0], "favorite.add", firstID, map[string]string{"generation": pair[0], "observed_tombstone": pair[1]}))
		push(t, &s, "device-b", rawOp("remove-"+pair[0], "favorite.remove", firstID, map[string]string{"generation": pair[0]}))
	}
	a, err := s.ExportSnapshotRecords()
	if err != nil {
		t.Fatal(err)
	}
	var dst State
	if err := dst.ImportSnapshotRecords(a, s.Checkpoint()); err != nil {
		t.Fatal(err)
	}
	b, err := dst.ExportSnapshotRecords()
	if err != nil {
		t.Fatal(err)
	}
	if !sameJSON(a, b) {
		t.Fatalf("snapshot changed after import: %s vs %s", a, b)
	}
	if x := push(t, &dst, "device-b", revise)[0]; x.Status != "duplicate" || x.PriorStatus != "applied" {
		t.Fatalf("replay after migration: %+v", x)
	}
	if x := push(t, &dst, "device-b", rawOp("late", "context.revise", firstID, map[string]any{"revision": ContextRevision{"p", "p3", []string{"p"}, "resurrect", "user"}}))[0]; x.Status != "conflict" {
		t.Fatalf("late revision revived tombstone: %+v", x)
	}
	if x := push(t, &dst, "device-b", rawOp("stale", "favorite.add", firstID, map[string]string{"generation": "c", "observed_tombstone": "a"}))[0]; x.Status != "conflict" {
		t.Fatalf("stale favorite marker: %+v", x)
	}
	if x := push(t, &dst, "device-b", rawOp("current", "favorite.add", firstID, map[string]string{"generation": "c", "observed_tombstone": "b"}))[0]; x.Status != "applied" {
		t.Fatalf("latest favorite marker lost: %+v", x)
	}
	_, err = dst.Pull("", "", 10, 0)
	needCode(t, err, "cursor_reset_required")
}

func TestSnapshotRefusesTooMuchCausalHistoryAndBadReferences(t *testing.T) {
	var s State
	upsert(t, &s, "create", firstID, "video")
	var parent string
	for i := 0; i < 9; i++ {
		id := fmt.Sprintf("r-%d", i)
		parents := []string{}
		if parent != "" {
			parents = append(parents, parent)
		}
		source := PlaybackSource{"same-source", id, parents, "web_page", "https://example.test/" + id}
		r := push(t, &s, "device-a", rawOp(id, "playback_source.set", firstID, map[string]any{"source": source}))
		if r[0].Status != "applied" {
			t.Fatalf("%+v", r)
		}
		parent = id
	}
	_, err := s.ExportSnapshotRecords()
	needCode(t, err, "snapshot_history_limit")
	var dst State
	err = dst.ImportSnapshotRecords([]json.RawMessage{json.RawMessage(`{"kind":"alias","alias":"` + firstID + `","target":"` + secondID + `"}`)}, s.Checkpoint())
	needCode(t, err, "invalid_snapshot")
	if dst.Seq != 0 || len(dst.Aliases) != 0 {
		t.Fatal("invalid import mutated destination")
	}
}

func TestCertifiedReplicaRejectsGapsAndCannotExportIncompleteHistory(t *testing.T) {
	var authority, replica State
	upsert(t, &authority, "create", firstID, "server title")
	push(t, &authority, "device-a", rawOp("context", "context.add", firstID, map[string]string{"passage_id": "p", "text": "previous term", "origin": "user"}))
	push(t, &authority, "device-a", rawOp("change", "context.revise", firstID, map[string]any{"revision": ContextRevision{"p", "r2", []string{"p"}, "updated term", "user"}}))
	c := authority.Commits[1]
	err := replica.ApplyReplicatedCommit(c.Seq, c.DeviceID, c.OperationDigest, "sha256:"+strings.Repeat("e", 64), &c.Receipt, c.Changes)
	needCode(t, err, "invalid_commit")
	for _, c := range authority.Commits {
		if err := replica.ApplyReplicatedCommit(c.Seq, c.DeviceID, c.OperationDigest, "sha256:"+strings.Repeat("e", 64), &c.Receipt, c.Changes); err != nil {
			t.Fatal(err)
		}
	}
	if replica.Seq != authority.Seq || replica.Lookup([]string{firstID})[0].Video.Contexts[0].Text != "updated term" {
		t.Fatalf("replica fails current projection: %+v", replica)
	}
	_, err = replica.ExportSnapshotRecords()
	needCode(t, err, "snapshot_history_unavailable")
}
