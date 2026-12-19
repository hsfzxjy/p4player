package catalog

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"sort"
	"strconv"
	"strings"
)

type snapshotVideo struct {
	Kind  string `json:"kind"`
	Video Video  `json:"video"`
}
type snapshotAlias struct {
	Kind   string `json:"kind"`
	Alias  string `json:"alias"`
	Target string `json:"target"`
}
type snapshotFavorite struct {
	Kind       string `json:"kind"`
	VideoID    string `json:"video_id"`
	Generation string `json:"generation"`
}
type snapshotFragment struct {
	Kind         string   `json:"kind"`
	VideoID      string   `json:"video_id"`
	FragmentKind string   `json:"fragment_kind"`
	FragmentID   string   `json:"fragment_id"`
	RevisionIDs  []string `json:"revision_ids"`
}
type snapshotReceipt struct {
	Kind            string  `json:"kind"`
	DeviceID        string  `json:"device_id"`
	OperationDigest string  `json:"operation_digest"`
	Receipt         Receipt `json:"receipt"`
}

// ExportSnapshotRecords exports the catalog-only portion of a signed peer
// snapshot; transport owns header, authority lineage and device grants.
func (s *State) ExportSnapshotRecords() ([]json.RawMessage, error) {
	if s.IncompleteReplicaHistory {
		return nil, e("snapshot_history_unavailable", "replica projection does not carry the causal history required for a writer snapshot")
	}
	out := make([]json.RawMessage, 0)
	appendRecord := func(record any) error {
		raw, err := json.Marshal(record)
		if err != nil {
			return err
		}
		d := json.NewDecoder(bytes.NewReader(raw))
		d.UseNumber()
		parsed, err := parseValue(d, 0)
		if err != nil {
			return err
		}
		raw, err = appendCanonical(nil, parsed)
		if err != nil {
			return err
		}
		out = append(out, json.RawMessage(raw))
		return nil
	}
	type latestFavorite struct {
		snapshotFavorite
		Seq uint64
	}
	var latest []latestFavorite
	for _, id := range sortedKeys(s.Videos) {
		record := s.Videos[id]
		v := s.project(record)
		if len(record.Titles) > 128 || len(record.Context) > 256 || len(record.Sources) > 8 {
			return nil, e("snapshot_history_limit", "catalog history cannot be represented in the v1 snapshot schema")
		}
		v.TitleRevisions = make([]TitleRevision, 0, len(record.Titles))
		v.Contexts = make([]ContextRevision, 0, len(record.Context))
		v.PlaybackSources = nil
		for _, key := range sortedKeys(record.Titles) {
			v.TitleRevisions = append(v.TitleRevisions, record.Titles[key])
		}
		for _, key := range sortedKeys(record.Context) {
			v.Contexts = append(v.Contexts, record.Context[key])
		}
		for _, key := range sortedKeys(record.Sources) {
			v.PlaybackSources = append(v.PlaybackSources, record.Sources[key])
		}
		if err := appendRecord(snapshotVideo{"video", v}); err != nil {
			return nil, err
		}
		for _, generation := range sortedKeys(record.FavoriteTombstones) {
			tomb := snapshotFavorite{"favorite_tombstone", id, generation}
			if generation == record.LatestFavoriteTombstone {
				latest = append(latest, latestFavorite{tomb, record.FavoriteRemovedSeq})
				continue
			}
			if err := appendRecord(tomb); err != nil {
				return nil, err
			}
		}
		addFragments := func(kind string, tombs map[string]map[string]bool) error {
			for _, fragment := range sortedKeys(tombs) {
				ids := sortedKeys(tombs[fragment])
				for len(ids) > 0 {
					n := len(ids)
					if n > 32 {
						n = 32
					}
					if err := appendRecord(snapshotFragment{"fragment_tombstone", id, kind, fragment, ids[:n]}); err != nil {
						return err
					}
					ids = ids[n:]
				}
			}
			return nil
		}
		if err := addFragments("context", record.RemovedContext); err != nil {
			return nil, err
		}
		if err := addFragments("playback_source", record.RemovedSources); err != nil {
			return nil, err
		}
	}
	// Emit each video's latest observed favorite-generation removal last.
	// Among those final markers, preserve relative order for later merges.
	sort.Slice(latest, func(i, j int) bool {
		if latest[i].Seq != latest[j].Seq {
			return latest[i].Seq < latest[j].Seq
		}
		return latest[i].VideoID < latest[j].VideoID
	})
	for _, v := range latest {
		if err := appendRecord(v.snapshotFavorite); err != nil {
			return nil, err
		}
	}
	for _, alias := range sortedKeys(s.Aliases) {
		if err := appendRecord(snapshotAlias{"alias", alias, s.Aliases[alias]}); err != nil {
			return nil, err
		}
	}
	for _, key := range sortedKeys(s.Receipts) {
		device, op, ok := strings.Cut(key, "\x00")
		stored := s.Receipts[key]
		if !ok || stored.Receipt.OpID != op {
			return nil, e("storage_unavailable", "invalid stored operation receipt")
		}
		if err := appendRecord(snapshotReceipt{"operation_receipt", device, stored.Digest, stored.Receipt}); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// ImportSnapshotRecords installs a complete, preverified catalog projection
// and authority history represented by the strict v1 record set. Catalog
// cursors before the snapshot cut can be reset because old commits are not
// present in this snapshot encoding. The caller owns the durable fence and
// the transaction that installs this shadow state.
func (s *State) ImportSnapshotRecords(records []json.RawMessage, checkpoint Checkpoint) error {
	seq, err := strconv.ParseUint(checkpoint.CommitSeq, 10, 64)
	if err != nil || !validCounter(checkpoint.CommitSeq) || !validDigest(checkpoint.Digest) {
		return snapshotBad()
	}
	next := State{Seq: seq, OldestSeq: seq, CertifiedDigest: checkpoint.Digest, CursorKey: s.CursorKey}
	if err = next.Init(); err != nil {
		return err
	}
	aliasAssertions := map[string][]string{}
	favoriteOrder := make([]snapshotFavorite, 0)
	fragments := make([]snapshotFragment, 0)
	expectedTitles := map[string]string{}
	for _, raw := range records {
		if _, err := operationDigest(raw); err != nil {
			return snapshotBad()
		}
		var kind struct {
			Kind string `json:"kind"`
		}
		if json.Unmarshal(raw, &kind) != nil {
			return snapshotBad()
		}
		switch kind.Kind {
		case "video":
			var entry snapshotVideo
			if decodeOne(raw, &entry) != nil {
				return snapshotBad()
			}
			video := entry.Video
			if next.Videos[video.VideoID] != nil {
				return snapshotBad()
			}
			record, err := recordFromVideo(video, true)
			if err != nil {
				return err
			}
			next.Videos[video.VideoID] = record
			aliasAssertions[video.VideoID] = video.Aliases
			expectedTitles[video.VideoID] = video.Title
		case "alias":
			var entry snapshotAlias
			if decodeOne(raw, &entry) != nil || !canonicalID(entry.Alias) || !canonicalID(entry.Target) || entry.Alias == entry.Target || next.Aliases[entry.Alias] != "" {
				return snapshotBad()
			}
			next.Aliases[entry.Alias] = entry.Target
		case "favorite_tombstone":
			var entry snapshotFavorite
			if decodeOne(raw, &entry) != nil || !canonicalID(entry.VideoID) || !validID(entry.Generation) {
				return snapshotBad()
			}
			favoriteOrder = append(favoriteOrder, entry)
		case "fragment_tombstone":
			var entry snapshotFragment
			if decodeOne(raw, &entry) != nil || !canonicalID(entry.VideoID) || !validID(entry.FragmentID) || !validParents(entry.RevisionIDs) || len(entry.RevisionIDs) == 0 {
				return snapshotBad()
			}
			fragments = append(fragments, entry)
		case "operation_receipt":
			var entry snapshotReceipt
			if decodeOne(raw, &entry) != nil || !validStoredReceipt(entry.DeviceID, entry.OperationDigest, entry.Receipt, seq) {
				return snapshotBad()
			}
			key := entry.DeviceID + "\x00" + entry.Receipt.OpID
			if _, exists := next.Receipts[key]; exists {
				return snapshotBad()
			}
			next.Receipts[key] = StoredReceipt{entry.OperationDigest, entry.Receipt}
		default:
			return snapshotBad()
		}
	}
	for _, entry := range favoriteOrder {
		record := next.Videos[entry.VideoID]
		if record == nil || record.Favorite == entry.Generation || record.FavoriteTombstones[entry.Generation] {
			return snapshotBad()
		}
		record.FavoriteTombstones[entry.Generation] = true
		record.LatestFavoriteTombstone = entry.Generation
	}
	seenLatest := map[string]bool{}
	for i := len(favoriteOrder) - 1; i >= 0; i-- {
		vid := favoriteOrder[i].VideoID
		if seenLatest[vid] {
			continue
		}
		seenLatest[vid] = true
		// The synthetic values preserve ordering and are below the next commit.
		rank := uint64(len(seenLatest))
		if seq >= rank {
			next.Videos[vid].FavoriteRemovedSeq = seq - rank + 1
		}
	}
	for _, entry := range fragments {
		record := next.Videos[entry.VideoID]
		if record == nil {
			return snapshotBad()
		}
		var tombs map[string]map[string]bool
		switch entry.FragmentKind {
		case "context":
			tombs = record.RemovedContext
			for _, id := range entry.RevisionIDs {
				r, ok := record.Context[id]
				if !ok || r.PassageID != entry.FragmentID {
					return snapshotBad()
				}
			}
		case "playback_source":
			tombs = record.RemovedSources
			for _, id := range entry.RevisionIDs {
				r, ok := record.Sources[id]
				if !ok || r.SourceID != entry.FragmentID {
					return snapshotBad()
				}
			}
		default:
			return snapshotBad()
		}
		if tombs[entry.FragmentID] == nil {
			tombs[entry.FragmentID] = map[string]bool{}
		}
		for _, id := range entry.RevisionIDs {
			if tombs[entry.FragmentID][id] {
				return snapshotBad()
			}
			tombs[entry.FragmentID][id] = true
		}
	}
	if !next.validAliases() {
		return snapshotBad()
	}
	for id, requested := range aliasAssertions {
		got := next.project(next.Videos[id])
		want := append([]string(nil), requested...)
		sort.Strings(want)
		if !sameJSON(got.Aliases, want) || got.Title != expectedTitles[id] {
			return snapshotBad()
		}
	}
	*s = next
	return nil
}

func snapshotBad() *Error {
	return e("invalid_snapshot", "catalog snapshot contains inconsistent records")
}
func canonicalID(id string) bool { return uuidPattern.MatchString(id) && id == strings.ToLower(id) }
func validDigest(digest string) bool {
	if !strings.HasPrefix(digest, "sha256:") || len(digest) != 71 || digest != strings.ToLower(digest) {
		return false
	}
	_, err := hex.DecodeString(digest[7:])
	return err == nil
}
func validStoredReceipt(device, digest string, r Receipt, maxSeq uint64) bool {
	if !validID(device) || !validID(r.OpID) || !validDigest(digest) || r.PriorStatus != "" {
		return false
	}
	if r.CanonicalVideoID != "" && !canonicalID(r.CanonicalVideoID) {
		return false
	}
	switch r.Status {
	case "applied":
		v, err := strconv.ParseUint(r.CommitSeq, 10, 64)
		return err == nil && validCounter(r.CommitSeq) && v > 0 && v <= maxSeq && r.CanonicalVideoID != ""
	case "conflict", "rejected":
		return r.CommitSeq == "" && r.Code != ""
	}
	return false
}

func recordFromVideo(v Video, history bool) (*Record, error) {
	if !canonicalID(v.VideoID) || !validText(v.Title, 1024, 4096) || v.TitleRevisions == nil || v.Contexts == nil || len(v.TitleRevisions) > 128 || len(v.Contexts) > 256 || len(v.PlaybackSources) > 8 || len(v.Aliases) > 256 {
		return nil, snapshotBad()
	}
	if v.Visibility != "" && !ValidVisibility(v.Visibility) {
		return nil, snapshotBad()
	}
	r := newRecord(v.VideoID)
	r.Visibility = v.Visibility
	r.PageURL = v.PageURL
	r.DurationMS = v.DurationMS
	r.Resolution = v.Resolution
	r.Favorite = v.FavoriteGeneration
	if r.PageURL != "" {
		if _, ok := normalizeURL(r.PageURL); !ok {
			return nil, snapshotBad()
		}
	}
	if r.DurationMS != "" && !validCounter(r.DurationMS) {
		return nil, snapshotBad()
	}
	if r.Resolution != nil && (r.Resolution.Width < 1 || r.Resolution.Width > 65535 || r.Resolution.Height < 1 || r.Resolution.Height > 65535) {
		return nil, snapshotBad()
	}
	if r.Favorite != "" && !validID(r.Favorite) {
		return nil, snapshotBad()
	}
	for _, x := range v.TitleRevisions {
		if !validID(x.RevisionID) || !validParents(x.Parents) || !validText(x.Text, 1024, 4096) || !validOrigin(x.Origin) || x.Selected && x.Origin != "user" {
			return nil, snapshotBad()
		}
		if _, seen := r.Titles[x.RevisionID]; seen {
			return nil, snapshotBad()
		}
		r.Titles[x.RevisionID] = x
	}
	for _, x := range v.Contexts {
		if !validID(x.PassageID) || !validID(x.RevisionID) || !validParents(x.Parents) || !validText(x.Text, 8192, 8192) || !validOrigin(x.Origin) {
			return nil, snapshotBad()
		}
		if _, seen := r.Context[x.RevisionID]; seen {
			return nil, snapshotBad()
		}
		r.Context[x.RevisionID] = x
	}
	for _, x := range v.PlaybackSources {
		if !validID(x.SourceID) || !validID(x.RevisionID) || !validParents(x.Parents) || (x.Kind != "direct_media" && x.Kind != "web_page") {
			return nil, snapshotBad()
		}
		if _, ok := normalizeURL(x.URL); !ok {
			return nil, snapshotBad()
		}
		if _, seen := r.Sources[x.RevisionID]; seen {
			return nil, snapshotBad()
		}
		r.Sources[x.RevisionID] = x
	}
	if history {
		titles := map[string][]string{}
		contexts := map[string][]string{}
		sources := map[string][]string{}
		for k, x := range r.Titles {
			titles[k] = x.Parents
		}
		for k, x := range r.Context {
			for _, p := range x.Parents {
				if r.Context[p].PassageID != x.PassageID {
					return nil, snapshotBad()
				}
			}
			contexts[k] = x.Parents
		}
		for k, x := range r.Sources {
			for _, p := range x.Parents {
				if r.Sources[p].SourceID != x.SourceID {
					return nil, snapshotBad()
				}
			}
			sources[k] = x.Parents
		}
		if !validGraph(titles) || !validGraph(contexts) || !validGraph(sources) {
			return nil, snapshotBad()
		}
	}
	return r, nil
}
func validGraph(g map[string][]string) bool {
	visited := map[string]int{}
	var visit func(string) bool
	visit = func(k string) bool {
		if visited[k] == 2 {
			return true
		}
		if visited[k] == 1 {
			return false
		}
		parents, ok := g[k]
		if !ok {
			return false
		}
		visited[k] = 1
		for _, p := range parents {
			if !visit(p) {
				return false
			}
		}
		visited[k] = 2
		return true
	}
	for k := range g {
		if !visit(k) {
			return false
		}
	}
	return true
}
func (s *State) validAliases() bool {
	for alias := range s.Aliases {
		target := s.Resolve(alias)
		if !canonicalID(alias) || s.Videos[alias] != nil || target == "" || s.Videos[target] == nil {
			return false
		}
	}
	return true
}
