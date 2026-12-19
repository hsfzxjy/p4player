package catalog

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"strconv"
	"strings"
)

type cursorValue struct {
	Kind  string `json:"k"`
	Scope string `json:"scope,omitempty"`
	Query string `json:"q,omitempty"`
	Seq   uint64 `json:"seq"`
	View  string `json:"view,omitempty"`
	Last  string `json:"last,omitempty"`
	Score int    `json:"score,omitempty"`
	Part  int    `json:"part,omitempty"`
}

func (s *State) makeCursor(value cursorValue) (*string, error) {
	if len(s.CursorKey) != 32 {
		return nil, e("storage_unavailable", "cursor key unavailable")
	}
	raw, err := json.Marshal(value)
	if err != nil {
		return nil, err
	}
	mac := hmac.New(sha256.New, s.CursorKey)
	mac.Write([]byte("p4player.catalog-cursor.v1\x00"))
	mac.Write(raw)
	x := base64.RawURLEncoding.EncodeToString(raw) + "." + base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
	return &x, nil
}
func (s *State) openCursor(token string, value *cursorValue) error {
	problem := e("cursor_stale", "cursor is invalid or no longer usable")
	if len(token) > 4096 || len(s.CursorKey) != 32 {
		return problem
	}
	a, b, found := strings.Cut(token, ".")
	if !found {
		return problem
	}
	raw, err := base64.RawURLEncoding.DecodeString(a)
	if err != nil {
		return problem
	}
	sig, err := base64.RawURLEncoding.DecodeString(b)
	if err != nil {
		return problem
	}
	mac := hmac.New(sha256.New, s.CursorKey)
	mac.Write([]byte("p4player.catalog-cursor.v1\x00"))
	mac.Write(raw)
	if !hmac.Equal(sig, mac.Sum(nil)) || decodeOne(raw, value) != nil {
		return problem
	}
	return nil
}

type PullPage struct {
	Changes       []Change `json:"changes"`
	HighWaterMark string   `json:"high_water_mark"`
	NextCursor    *string  `json:"next_cursor"`
	HasMore       bool     `json:"has_more"`
}
type SnapshotPage struct {
	BaseCheckpoint Checkpoint `json:"base_checkpoint"`
	Videos         []Video    `json:"videos"`
	NextCursor     *string    `json:"next_cursor"`
	HasMore        bool       `json:"has_more"`
}

func pageLimits(limit, targetBytes int) (int, int, error) {
	if limit == 0 {
		limit = 200
	}
	if targetBytes == 0 {
		targetBytes = 512 * 1024
	}
	if limit < 1 || limit > 200 || targetBytes < 1 || targetBytes > 512*1024 {
		return 0, 0, e("invalid_request", "sync page limit or byte target is outside the permitted range")
	}
	return limit, targetBytes, nil
}

func (s *State) Pull(scope, cursor string, limit, targetBytes int) (PullPage, error) {
	if err := validateScope(scope); err != nil {
		return PullPage{}, err
	}
	limit, targetBytes, err := pageLimits(limit, targetBytes)
	if err != nil {
		return PullPage{}, err
	}
	pos := cursorValue{Kind: "pull", Scope: scope}
	if cursor != "" {
		if s.openCursor(cursor, &pos) != nil || pos.Kind != "pull" || pos.Scope != scope || pos.Seq > s.Seq || pos.Part < 0 {
			return PullPage{}, e("cursor_reset_required", "sync cursor cannot be used for this library view")
		}
	}
	if pos.Seq < s.OldestSeq {
		return PullPage{}, e("cursor_reset_required", "sync cursor predates retained history")
	}
	p := PullPage{Changes: make([]Change, 0), HighWaterMark: strconv.FormatUint(s.Seq, 10)}
	next := pos
	part := 0
	var last uint64
	budget := 0
	for _, change := range s.Log {
		seq, err := strconv.ParseUint(change.CommitSeq, 10, 64)
		if err != nil {
			return PullPage{}, e("storage_unavailable", "corrupt sync sequence")
		}
		if seq != last {
			part = 0
			last = seq
		}
		part++
		if seq < pos.Seq || seq == pos.Seq && part <= pos.Part {
			continue
		}
		if scope == "favorites" && change.Kind == "video.upsert" && (change.Video == nil || change.Video.FavoriteGeneration == "") {
			next.Seq = seq
			next.Part = part
			continue
		}
		if change.Video != nil {
			video := explicitVisibility(*change.Video)
			change.Video = &video
		}
		raw, err := json.Marshal(change)
		if err != nil {
			return PullPage{}, err
		}
		if len(p.Changes) >= limit || len(p.Changes) > 0 && budget+len(raw) > targetBytes {
			p.HasMore = true
			break
		}
		p.Changes = append(p.Changes, change)
		budget += len(raw)
		next.Seq = seq
		next.Part = part
	}
	if !p.HasMore && next.Seq < s.Seq {
		next.Seq = s.Seq
		next.Part = 0
	}
	p.NextCursor, err = s.makeCursor(next)
	return p, err
}

func (s *State) Snapshot(scope, cursor string, limit, targetBytes int) (SnapshotPage, error) {
	if err := validateScope(scope); err != nil {
		return SnapshotPage{}, err
	}
	limit, targetBytes, err := pageLimits(limit, targetBytes)
	if err != nil {
		return SnapshotPage{}, err
	}
	check := s.Checkpoint()
	pos := cursorValue{Kind: "snapshot", Scope: scope, Seq: s.Seq, View: check.Digest}
	if cursor != "" {
		if s.openCursor(cursor, &pos) != nil || pos.Kind != "snapshot" || pos.Scope != scope || pos.Seq < s.OldestSeq || pos.Seq > s.Seq {
			return SnapshotPage{}, e("cursor_reset_required", "snapshot cursor no longer retained")
		}
		check = Checkpoint{strconv.FormatUint(pos.Seq, 10), pos.View}
	}
	out := SnapshotPage{BaseCheckpoint: check, Videos: make([]Video, 0)}
	videos := map[string]Video{}
	if pos.Seq == s.Seq {
		for id, v := range s.Videos {
			videos[id] = s.project(v)
		}
	} else {
		if s.OldestSeq != 0 {
			return SnapshotPage{}, e("cursor_reset_required", "historical snapshot base not retained")
		}
		for _, x := range s.Log {
			seq, err := strconv.ParseUint(x.CommitSeq, 10, 64)
			if err != nil {
				return SnapshotPage{}, e("storage_unavailable", "corrupt sync sequence")
			}
			if seq > pos.Seq {
				break
			}
			switch x.Kind {
			case "video.upsert":
				if x.Video != nil {
					videos[x.Video.VideoID] = explicitVisibility(*x.Video)
				}
			case "video.remove":
				delete(videos, x.VideoID)
			}
		}
	}
	budget := 0
	for _, key := range sortedKeys(videos) {
		if key <= pos.Last {
			continue
		}
		v := videos[key]
		if scope == "favorites" && v.FavoriteGeneration == "" {
			continue
		}
		raw, err := json.Marshal(v)
		if err != nil {
			return SnapshotPage{}, err
		}
		if len(out.Videos) >= limit || len(out.Videos) > 0 && budget+len(raw) > targetBytes {
			out.HasMore = true
			break
		}
		out.Videos = append(out.Videos, v)
		budget += len(raw)
		pos.Last = key
	}
	if out.HasMore {
		out.NextCursor, err = s.makeCursor(pos)
	}
	return out, err
}

// Old persisted journal entries predate visibility. Normalize only the client
// projection, leaving the signed journal bytes unchanged.
func explicitVisibility(v Video) Video {
	if v.Visibility == "" {
		v.Visibility = Ordinary
	}
	return v
}
