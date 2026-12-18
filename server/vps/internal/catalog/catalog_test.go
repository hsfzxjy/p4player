package catalog

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
	"unicode"
)

const firstID = "9bf751cc-032c-448d-9558-7d3099724abe"
const secondID = "9bf751cc-032c-448d-9558-7d3099724abf"
const thirdID = "9bf751cc-032c-448d-9558-7d3099724ac0"

type memoryIndex []Fragment

func (x memoryIndex) Match(_ context.Context, term Term) ([]Match, error) {
	var out []Match
	for _, f := range x {
		found := false
		if term.Kind == "han1" || term.Kind == "han2" {
			found = strings.Contains(f.Normalized, term.Text)
		} else {
			tokens := strings.FieldsFunc(f.Normalized, func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsNumber(r) })
			found = strings.Contains(" "+strings.Join(tokens, " ")+" ", " "+term.Text+" ")
		}
		if found {
			out = append(out, Match{f.VideoID, f.Field, f.FragmentID, f.Text})
		}
	}
	return out, nil
}

func rawOp(op, kind, id string, payload any) json.RawMessage {
	bytes, err := json.Marshal(map[string]any{"op_id": op, "kind": kind, "video_id": id, "payload": payload})
	if err != nil {
		panic(err)
	}
	return bytes
}
func push(t *testing.T, s *State, device string, ops ...json.RawMessage) []Receipt {
	t.Helper()
	r, err := s.Push(device, ops)
	if err != nil {
		t.Fatal(err)
	}
	return r
}
func upsert(t *testing.T, s *State, op, id, title string) {
	t.Helper()
	r := push(t, s, "device-a", rawOp(op, "video.upsert", id, map[string]string{"title": title}))
	if r[0].Status != "applied" {
		t.Fatalf("upsert: %+v", r)
	}
}
func needCode(t *testing.T, err error, code string) {
	t.Helper()
	var p *Error
	if !errors.As(err, &p) || p.Code != code {
		t.Fatalf("want code %s, got %v", code, err)
	}
}

func TestPushReplayCanonicalDigestAndFraming(t *testing.T) {
	var s State
	a := json.RawMessage(`{"op_id":"one","kind":"video.upsert","video_id":"` + firstID + `","payload":{"title":"ACat","duration_ms":"9"}}`)
	b := json.RawMessage(`{ "payload": { "duration_ms":"9","title":"\u0041Cat" }, "video_id":"` + firstID + `", "kind":"video.upsert", "op_id":"one"}`)
	one := push(t, &s, "device-a", a)[0]
	if one.Status != "applied" || one.CommitSeq != "1" {
		t.Fatalf("first receipt: %+v", one)
	}
	again := push(t, &s, "device-a", b)[0]
	if again.Status != "duplicate" || again.PriorStatus != "applied" || again.CommitSeq != "1" || s.Seq != 1 {
		t.Fatalf("retry: %+v", again)
	}
	altered := rawOp("one", "video.upsert", firstID, map[string]string{"title": "other"})
	if got := push(t, &s, "device-a", altered)[0]; got.Status != "conflict" {
		t.Fatalf("%+v", got)
	}
	bad := json.RawMessage(`{"op_id":"one","op_id":"other","kind":"video.upsert","video_id":"` + firstID + `","payload":{"title":"Other"}}`)
	_, err := s.Push("device-a", []json.RawMessage{bad})
	needCode(t, err, "invalid_request")
	if s.Seq != 1 {
		t.Fatalf("invalid batch modified state: %d", s.Seq)
	}
	bytes, err := json.Marshal(s)
	if err != nil {
		t.Fatal(err)
	}
	var restored State
	if err = json.Unmarshal(bytes, &restored); err != nil {
		t.Fatal(err)
	}
	if got := push(t, &restored, "device-a", a)[0]; got.Status != "duplicate" || got.CommitSeq != "1" {
		t.Fatalf("persisted receipt %+v", got)
	}
}

func TestUnicodeBooleanSearchAndKeysetPagination(t *testing.T) {
	var s State
	upsert(t, &s, "vid1", firstID, "生態 猫 Cafe\u0301")
	upsert(t, &s, "vid2", secondID, "夜の猫")
	upsert(t, &s, "vid3", thirdID, "鳥類")
	contextAdd := func(video, passage, text string) {
		push(t, &s, "device-a", rawOp("add-"+passage, "context.add", video, map[string]string{"passage_id": passage, "text": text, "origin": "user"}))
	}
	contextAdd(firstID, "footage", "紀錄片 summer")
	contextAdd(thirdID, "sat", "撮影 𠮷 cats")
	index := memoryIndex(s.Fragments())
	search := func(query, cursor string, limit int) SearchPage {
		p, err := s.Search(context.Background(), index, query, "", cursor, limit)
		if err != nil {
			t.Fatal(err)
		}
		return p
	}
	if p := search("猫 AND 紀錄片 OR 𠮷", "", 100); len(p.Hits) != 2 || p.Hits[0].VideoID != firstID || p.Hits[1].VideoID != thirdID {
		t.Fatalf("boolean hits: %+v", p.Hits)
	}
	if p := search("ｃａｆé", "", 100); len(p.Hits) != 1 || p.Hits[0].VideoID != firstID {
		t.Fatalf("NFKC hits: %+v", p.Hits)
	}
	if p := search("態 猫", "", 100); len(p.Hits) != 0 {
		t.Fatalf("standalone phrase crossed token boundary: %+v", p.Hits)
	}
	first := search("猫", "", 1)
	if len(first.Hits) != 1 || first.NextCursor == nil {
		t.Fatalf("%+v", first)
	}
	last := search("猫", *first.NextCursor, 1)
	if len(last.Hits) != 1 || last.Hits[0].VideoID == first.Hits[0].VideoID || last.NextCursor != nil {
		t.Fatalf("%+v", last)
	}
	if _, err := s.Search(context.Background(), index, "猫 AND OR 𠮷", "", "", 100); err == nil {
		t.Fatal("malformed Boolean accepted")
	}
	upsert(t, &s, "touch", thirdID, "猫と花")
	_, err := s.Search(context.Background(), memoryIndex(s.Fragments()), "猫", "", *first.NextCursor, 1)
	needCode(t, err, "cursor_stale")
}

func TestAndDoesNotTruncateCandidatesBeforeIntersection(t *testing.T) {
	var s State
	for i := 0; i < 101; i++ {
		id := fmt.Sprintf("9bf751cc-032c-448d-9558-%012x", i)
		title := "猫"
		if i == 100 {
			title = "猫 生態"
		}
		upsert(t, &s, fmt.Sprint(i), id, title)
	}
	p, err := s.Search(context.Background(), memoryIndex(s.Fragments()), "猫 AND 生態", "", "", 1)
	if err != nil || len(p.Hits) != 1 || p.Hits[0].Title != "猫 生態" {
		t.Fatalf("%+v %v", p, err)
	}
}

func TestConflictingContextDeletionDoesNotReviveAndManualTitlesWin(t *testing.T) {
	var s State
	upsert(t, &s, "seed", firstID, "Extracted")
	add := rawOp("new", "context.add", firstID, map[string]string{"passage_id": "p", "text": "original", "origin": "user"})
	push(t, &s, "device-a", add)
	revise := func(device, rev, text string, parents []string) Receipt {
		return push(t, &s, device, rawOp(rev, "context.revise", firstID, map[string]any{"revision": ContextRevision{"p", rev, parents, text, "user"}}))[0]
	}
	revise("device-a", "revision-a", "one", []string{"p"})
	revise("device-b", "revision-b", "two", []string{"p"})
	ctx := s.Lookup([]string{firstID})[0].Video.Contexts
	if len(ctx) != 2 {
		t.Fatalf("expected concurrent heads: %+v", ctx)
	}
	push(t, &s, "device-a", rawOp("rm-one", "context.remove", firstID, map[string]any{"passage_id": "p", "observed_heads": []string{"revision-a"}}))
	ctx = s.Lookup([]string{firstID})[0].Video.Contexts
	if len(ctx) != 1 || ctx[0].Text != "two" {
		t.Fatalf("unobserved concurrent head was lost: %+v", ctx)
	}
	push(t, &s, "device-a", rawOp("rm-two", "context.remove", firstID, map[string]any{"passage_id": "p", "observed_heads": []string{"revision-b"}}))
	if r := revise("device-b", "offline-late", "late", []string{"revision-b"}); r.Status != "conflict" {
		t.Fatalf("%+v", r)
	}
	for _, rev := range []TitleRevision{{"user-b", []string{}, "User B", "user", true}, {"user-a", []string{}, "User A", "user", true}} {
		push(t, &s, rev.RevisionID, rawOp(rev.RevisionID, "title.set", firstID, map[string]any{"revision": rev}))
	}
	upsert(t, &s, "new-extract", firstID, "Another extract")
	if v := s.Lookup([]string{firstID})[0].Video; v.Title != "User A" || len(v.TitleRevisions) != 4 {
		t.Fatalf("%+v", v)
	}
}

func TestPortableLocatorAliasingAndReplayedFavoriteTombstone(t *testing.T) {
	var s State
	upsert(t, &s, "one", firstID, "Original")
	upsert(t, &s, "two", secondID, "Second")
	putSource := func(op, id, url string) Receipt {
		p := PlaybackSource{op, op, []string{}, "direct_media", url}
		return push(t, &s, "device-a", rawOp(op, "playback_source.set", id, map[string]any{"source": p}))[0]
	}
	if r := putSource("blocked", firstID, "https://a.example.test/asset?X-Amz-Signature=private"); r.Status != "rejected" {
		t.Fatalf("%+v", r)
	}
	putSource("source-1", firstID, "https://A.example.test:443/asset?q=1")
	if got := putSource("source-2", secondID, "https://a.example.test/asset?q=1"); got.CanonicalVideoID != firstID {
		t.Fatalf("%+v", got)
	}
	if got := s.Lookup([]string{secondID})[0]; got.Status != "found" || got.Video.VideoID != firstID || len(got.Video.PlaybackSources) != 1 {
		t.Fatalf("%+v", got)
	}
	add := rawOp("add-favorite", "favorite.add", firstID, map[string]string{"generation": "generation-one"})
	push(t, &s, "device-a", add)
	push(t, &s, "device-a", rawOp("remove-favorite", "favorite.remove", secondID, map[string]string{"generation": "generation-one"}))
	push(t, &s, "device-a", add)
	if r := push(t, &s, "device-b", rawOp("stale", "favorite.add", firstID, map[string]string{"generation": "generation-one"}))[0]; r.Status != "conflict" {
		t.Fatalf("%+v", r)
	}
	if s.Videos[firstID].Favorite != "" {
		t.Fatal("old favorite was revived")
	}
	if r := push(t, &s, "device-a", rawOp("intentional-re-add", "favorite.add", firstID, map[string]string{"generation": "generation-two", "observed_tombstone": "generation-one"}))[0]; r.Status != "applied" {
		t.Fatalf("%+v", r)
	}
}

func TestPullKeepsCursorAtTipAndSnapshotPinsOlderView(t *testing.T) {
	var s State
	upsert(t, &s, "one", firstID, "First")
	upsert(t, &s, "two", secondID, "Second")
	a, err := s.Snapshot("", "", 1, 0)
	if err != nil || !a.HasMore || a.NextCursor == nil || a.BaseCheckpoint.CommitSeq != "2" {
		t.Fatalf("%+v %v", a, err)
	}
	pull, err := s.Pull("", "", 2, 0)
	if err != nil || pull.HasMore || len(pull.Changes) != 2 || pull.NextCursor == nil {
		t.Fatalf("%+v %v", pull, err)
	}
	upsert(t, &s, "three", secondID, "New revision")
	b, err := s.Snapshot("", *a.NextCursor, 1, 0)
	if err != nil || b.HasMore || b.BaseCheckpoint != a.BaseCheckpoint || len(b.Videos) != 1 || b.Videos[0].Title != "Second" {
		t.Fatalf("%+v %v", b, err)
	}
	more, err := s.Pull("", *pull.NextCursor, 2, 0)
	if err != nil || len(more.Changes) != 1 || more.Changes[0].CommitSeq != "3" {
		t.Fatalf("%+v %v", more, err)
	}
	_, err = s.Pull("", *pull.NextCursor+"x", 2, 0)
	needCode(t, err, "cursor_reset_required")
}
