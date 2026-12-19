package catalog

import (
	"context"
	"testing"
)

func TestPrivateVisibilityIsScopedAndReplicated(t *testing.T) {
	var s State
	upsert(t, &s, "ordinary", firstID, "Test ordinary")
	created := push(t, &s, "device-a", rawOp("private", "video.upsert", secondID, map[string]string{"title": "Test private", "visibility": Private}))
	if created[0].Status != "applied" {
		t.Fatalf("private creation: %+v", created)
	}

	query := func(scope string) []SearchHit {
		t.Helper()
		page, err := s.SearchVisible(context.Background(), memoryIndex(s.Fragments()), "Test", "", scope, "", 5)
		if err != nil {
			t.Fatal(err)
		}
		return page.Hits
	}
	if hits := query(Ordinary); len(hits) != 1 || hits[0].VideoID != firstID {
		t.Fatalf("ordinary results: %+v", hits)
	}
	if hits := query(Private); len(hits) != 1 || hits[0].VideoID != secondID || hits[0].Visibility != Private {
		t.Fatalf("private results: %+v", hits)
	}
	if s.Lookup([]string{secondID})[0].Status != "missing" {
		t.Fatal("ordinary lookup exposed private metadata")
	}
	if got := s.LookupVisible([]string{secondID}, Private)[0].Video; got == nil || got.Visibility != Private {
		t.Fatal("private lookup failed")
	}

	changed := push(t, &s, "device-a", rawOp("hide", "video.visibility.set", firstID, map[string]string{"visibility": Private}))
	if changed[0].Status != "applied" {
		t.Fatalf("move: %+v", changed)
	}
	upsert(t, &s, "stale", firstID, "Test stale ordinary")
	if hits := query(Ordinary); len(hits) != 0 {
		t.Fatalf("stale upsert unhid a video: %+v", hits)
	}
	s2 := State{}
	for _, commit := range s.Commits {
		if err := s2.ApplyReplicatedCommit(commit.Seq, commit.DeviceID, commit.OperationDigest, s.Checkpoint().Digest, &commit.Receipt, commit.Changes); err != nil {
			t.Fatal(err)
		}
	}
	if got := s2.LookupVisible([]string{firstID}, Private)[0].Video; got == nil || got.Visibility != Private {
		t.Fatal("replica lost visibility")
	}
	snap, err := s2.Snapshot("", "", 10, 524288)
	if err != nil || len(snap.Videos) != 2 || snap.Videos[0].Visibility != Private || snap.Videos[1].Visibility != Private {
		t.Fatalf("snapshot: %+v, %v", snap, err)
	}

	changed = push(t, &s, "device-b", rawOp("unhide", "video.visibility.set", firstID, map[string]string{"visibility": Ordinary}))
	if changed[0].Status != "applied" {
		t.Fatalf("move back: %+v", changed)
	}
	if hits := query(Ordinary); len(hits) != 1 || hits[0].VideoID != firstID {
		t.Fatalf("public results: %+v", hits)
	}
}

func TestMergeCannotExposePrivateMetadata(t *testing.T) {
	var s State
	upsert(t, &s, "ordinary", firstID, "Ordinary video")
	receipts := push(t, &s, "device-b",
		rawOp("private", "video.upsert", secondID, map[string]string{"title": "Private video", "visibility": Private}),
		rawOp("merge", "video.merge", secondID, map[string]string{"target_id": firstID}),
	)
	if receipts[0].Status != "applied" || receipts[1].Status != "applied" {
		t.Fatalf("merge: %+v", receipts)
	}
	if got := s.Lookup([]string{firstID, secondID}); got[0].Status != "missing" || got[1].Status != "missing" {
		t.Fatalf("merge exposed private metadata: %+v", got)
	}
	if got := s.LookupVisible([]string{secondID}, Private)[0].Video; got == nil || got.VideoID != firstID {
		t.Fatal("private alias did not resolve")
	}
}

func TestVideoUpsertRejectsNullVisibility(t *testing.T) {
	var s State
	got := push(t, &s, "device-a", rawOp("create", "video.upsert", firstID, map[string]any{"title": "Test", "visibility": nil}))[0]
	if got.Status != "rejected" || got.Code != "invalid_payload" || s.Seq != 0 || len(s.Videos) != 0 {
		t.Fatalf("explicit null visibility was not rejected cleanly: %+v", got)
	}
}
