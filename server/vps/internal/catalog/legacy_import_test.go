package catalog

import (
	"encoding/json"
	"testing"
)

func legacyRows(t *testing.T, s *State) []json.RawMessage {
	t.Helper()
	rows, err := s.ExportSnapshotRecords()
	if err != nil {
		t.Fatal(err)
	}
	result := make([]json.RawMessage, 0, len(rows))
	for _, raw := range rows {
		var row struct {
			Kind string `json:"kind"`
		}
		if err = json.Unmarshal(raw, &row); err != nil {
			t.Fatal(err)
		}
		if row.Kind != "operation_receipt" {
			result = append(result, raw)
		}
	}
	return result
}

func legacySetSource(t *testing.T, s *State, op, video, kind, url string) {
	t.Helper()
	sr := PlaybackSource{SourceID: op, RevisionID: op, Parents: []string{}, Kind: kind, URL: url}
	r := push(t, s, "device-a", rawOp(op, "playback_source.set", video, map[string]any{"source": sr}))[0]
	if r.Status != "applied" {
		t.Fatalf("set source: %+v", r)
	}
}

func legacyAddContext(t *testing.T, s *State, video, passage, text string) {
	t.Helper()
	r := push(t, s, "device-a", rawOp(passage, "context.add", video, map[string]string{"passage_id": passage, "text": text, "origin": "user"}))[0]
	if r.Status != "applied" {
		t.Fatalf("add context: %+v", r)
	}
}

func legacyMergeVideo(t *testing.T, s *State, op, from, to string) {
	t.Helper()
	r := push(t, s, "device-a", rawOp(op, "video.merge", from, map[string]string{"target_id": to}))[0]
	if r.Status != "applied" {
		t.Fatalf("merge video: %+v", r)
	}
}

func TestLegacyImportMergesContentAndTombstonesWithoutAdoptingSourceHistory(t *testing.T) {
	var dest, src State
	upsert(t, &dest, "dest", firstID, "Destination")
	legacySetSource(t, &dest, "locator-a", firstID, "direct_media", "https://CDN.example.test:443/file?q=1")
	legacyAddContext(t, &dest, firstID, "dest-context", "Destination context")
	push(t, &dest, "device-a", rawOp("dest-favorite", "favorite.add", firstID, map[string]string{"generation": "generation-one"}))
	upsert(t, &src, "source", secondID, "Imported")
	upsert(t, &src, "alias", thirdID, "Imported other title")
	legacyMergeVideo(t, &src, "imported-alias", thirdID, secondID)
	legacySetSource(t, &src, "locator-b", secondID, "direct_media", "https://cdn.example.test/file?q=1")
	legacyAddContext(t, &src, secondID, "src-context", "Imported context")
	push(t, &src, "device-a", rawOp("old-favorite", "favorite.add", secondID, map[string]string{"generation": "generation-one"}))
	push(t, &src, "device-a", rawOp("old-remove", "favorite.remove", secondID, map[string]string{"generation": "generation-one"}))
	beforeSeq, beforeLog, beforeCommits, beforeReceipts := dest.Seq, len(dest.Log), len(dest.Commits), len(dest.Receipts)
	beforeKey := append([]byte(nil), dest.CursorKey...)
	cp := dest.Checkpoint()
	if err := dest.MergeLegacyRecords(legacyRows(t, &src), src.Checkpoint()); err != nil {
		t.Fatal(err)
	}
	if dest.Seq != beforeSeq || len(dest.Log) != beforeLog || len(dest.Commits) != beforeCommits || len(dest.Receipts) != beforeReceipts || !sameJSON(dest.CursorKey, beforeKey) || dest.Checkpoint() != cp {
		t.Fatal("foreign lineage changed destination commit state")
	}
	for _, id := range []string{firstID, secondID, thirdID} {
		got := dest.Lookup([]string{id})[0].Video
		if got == nil || got.VideoID != firstID || len(got.TitleRevisions) != 3 || len(got.Contexts) != 2 || len(got.PlaybackSources) != 1 || got.FavoriteGeneration != "" {
			t.Fatalf("incorrect merge for %s: %+v", id, got)
		}
	}
	if _, ok := dest.Receipts["device-a\x00old-favorite"]; ok {
		t.Fatal("foreign receipt imported")
	}
	if r := push(t, &dest, "device-a", rawOp("stale-replay", "favorite.add", secondID, map[string]string{"generation": "generation-one"}))[0]; r.Status != "conflict" {
		t.Fatalf("tombstone did not prevent resurrection: %+v", r)
	}
	if r := push(t, &dest, "device-a", rawOp("fresh", "favorite.add", secondID, map[string]string{"generation": "generation-two", "observed_tombstone": "generation-one"}))[0]; r.Status != "applied" {
		t.Fatalf("explicit observed re-add denied: %+v", r)
	}
}

func TestLegacyImportDoesNotInferIdentityFromWebsiteAndTitle(t *testing.T) {
	var dest, src State
	upsert(t, &dest, "dest", firstID, "Same title")
	legacySetSource(t, &dest, "site-a", firstID, "web_page", "https://watch.example.test/watch")
	upsert(t, &src, "source", secondID, "Same title")
	legacySetSource(t, &src, "site-b", secondID, "web_page", "https://watch.example.test/watch")
	if err := dest.MergeLegacyRecords(legacyRows(t, &src), src.Checkpoint()); err != nil {
		t.Fatal(err)
	}
	if len(dest.Videos) != 2 || len(dest.Aliases) != 0 {
		t.Fatal("distinct assets were merged based on page and title")
	}
}

func TestLegacyImportReusedUnrelatedCanonicalIDIsAtomic(t *testing.T) {
	var dest, src State
	upsert(t, &dest, "dest", firstID, "Actual record")
	upsert(t, &src, "unrelated", "00000000-0000-4000-8000-000000000001", "Independent work")
	upsert(t, &src, "bad", firstID, "Unrelated record under same ID")
	before, _ := json.Marshal(&dest)
	err := dest.MergeLegacyRecords(legacyRows(t, &src), src.Checkpoint())
	needCode(t, err, "operation_conflict")
	after, _ := json.Marshal(&dest)
	if string(before) != string(after) {
		t.Fatal("rejected import modified the catalog")
	}
}

func TestLegacyImportRejectsConflictingAliasesAndRevisions(t *testing.T) {
	t.Run("alias", func(t *testing.T) {
		var dest, src State
		upsert(t, &dest, "dest", firstID, "First")
		upsert(t, &dest, "dest-alias", thirdID, "Alias on first")
		legacyMergeVideo(t, &dest, "a", thirdID, firstID)
		upsert(t, &src, "source", secondID, "Second")
		upsert(t, &src, "source-alias", thirdID, "Alias on second")
		legacyMergeVideo(t, &src, "b", thirdID, secondID)
		err := dest.MergeLegacyRecords(legacyRows(t, &src), src.Checkpoint())
		needCode(t, err, "operation_conflict")
		if got := dest.Resolve(thirdID); got != firstID || len(dest.Videos) != 1 {
			t.Fatal("old alias was rebound")
		}
	})
	t.Run("revision", func(t *testing.T) {
		var dest, src State
		upsert(t, &dest, "dest", firstID, "First")
		legacySetSource(t, &dest, "locator-a", firstID, "direct_media", "https://cdn.example.test/file")
		legacyAddContext(t, &dest, firstID, "same-revision", "First context")
		upsert(t, &src, "source", secondID, "Second")
		legacySetSource(t, &src, "locator-b", secondID, "direct_media", "https://cdn.example.test/file")
		legacyAddContext(t, &src, secondID, "same-revision", "Different context")
		err := dest.MergeLegacyRecords(legacyRows(t, &src), src.Checkpoint())
		needCode(t, err, "operation_conflict")
		if got := dest.Lookup([]string{firstID})[0].Video.Contexts[0].Text; got != "First context" || len(dest.Aliases) != 0 {
			t.Fatal("conflict was silently overwritten")
		}
	})
}

func TestLegacyImportRejectsAmbiguousStableLocatorsAndForeignReceipts(t *testing.T) {
	var dest, src State
	upsert(t, &dest, "dest1", firstID, "First")
	legacySetSource(t, &dest, "locator-a", firstID, "direct_media", "https://cdn.example.test/one")
	upsert(t, &dest, "dest2", secondID, "Second")
	legacySetSource(t, &dest, "locator-b", secondID, "direct_media", "https://cdn.example.test/two")
	upsert(t, &src, "source", thirdID, "Third")
	legacySetSource(t, &src, "locator-c", thirdID, "direct_media", "https://cdn.example.test/one")
	legacySetSource(t, &src, "locator-d", thirdID, "direct_media", "https://cdn.example.test/two")
	rows, err := src.ExportSnapshotRecords()
	if err != nil {
		t.Fatal(err)
	}
	needCode(t, dest.MergeLegacyRecords(rows, src.Checkpoint()), "invalid_snapshot")
	needCode(t, dest.MergeLegacyRecords(legacyRows(t, &src), src.Checkpoint()), "operation_conflict")
	if len(dest.Videos) != 2 || len(dest.Aliases) != 0 {
		t.Fatal("ambiguous existing records were merged")
	}
}

func TestLegacyImportRetainsCommonAncestryAndDoesNotResurrectFragments(t *testing.T) {
	var dest, src State
	upsert(t, &dest, "original", firstID, "Original")
	upsert(t, &src, "original", firstID, "Original")
	legacyAddContext(t, &dest, firstID, "old", "Old")
	legacyAddContext(t, &src, firstID, "old", "Old")
	push(t, &dest, "device-a", rawOp("remove", "context.remove", firstID, map[string]any{"passage_id": "old", "observed_heads": []string{"old"}}))
	legacyAddContext(t, &src, firstID, "extra", "Extra")
	if err := dest.MergeLegacyRecords(legacyRows(t, &src), src.Checkpoint()); err != nil {
		t.Fatal(err)
	}
	c := dest.Lookup([]string{firstID})[0].Video.Contexts
	if len(c) != 1 || c[0].Text != "Extra" {
		t.Fatalf("tombstone was ignored or common ancestry rejected: %+v", c)
	}
}

func TestLegacyImportIsDeterministicAcrossVideoRowOrder(t *testing.T) {
	var original, src State
	upsert(t, &original, "dest", firstID, "Destination")
	legacySetSource(t, &original, "locator-a", firstID, "direct_media", "https://cdn.example.test/one")
	upsert(t, &src, "source-two", secondID, "First imported")
	legacySetSource(t, &src, "locator-b", secondID, "direct_media", "https://cdn.example.test/one")
	upsert(t, &src, "source-three", thirdID, "Second imported")
	rows := legacyRows(t, &src)
	payload, err := json.Marshal(&original)
	if err != nil {
		t.Fatal(err)
	}
	var reordered State
	if err = json.Unmarshal(payload, &reordered); err != nil {
		t.Fatal(err)
	}
	if err = original.MergeLegacyRecords(rows, src.Checkpoint()); err != nil {
		t.Fatal(err)
	}
	for i, j := 0, len(rows)-1; i < j; i, j = i+1, j-1 {
		rows[i], rows[j] = rows[j], rows[i]
	}
	if err = reordered.MergeLegacyRecords(rows, src.Checkpoint()); err != nil {
		t.Fatal(err)
	}
	a, _ := original.ExportSnapshotRecords()
	b, _ := reordered.ExportSnapshotRecords()
	if !sameJSON(a, b) {
		t.Fatal("same legacy import produced different catalog bytes")
	}
}
