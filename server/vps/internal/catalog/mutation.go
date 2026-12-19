package catalog

import (
	"bytes"
	"encoding/json"
	"math"
	"strconv"
	"strings"
)

var OperationKinds = []string{"video.upsert", "video.merge", "video.visibility.set", "title.set", "context.add", "context.revise", "context.remove", "playback_source.set", "playback_source.remove", "favorite.add", "favorite.remove"}

type operation struct {
	OpID    string          `json:"op_id"`
	Kind    string          `json:"kind"`
	VideoID string          `json:"video_id"`
	Payload json.RawMessage `json:"payload"`
}

type preparedOp struct {
	Operation operation
	Digest    string
	Code      string
}

func (s *State) Push(deviceID string, operations []json.RawMessage) ([]Receipt, error) {
	if s.IncompleteReplicaHistory {
		return nil, e("storage_unavailable", "replica projection cannot originate writes without complete history")
	}
	if !validID(deviceID) || len(operations) < 1 || len(operations) > 100 {
		return nil, e("invalid_request", "invalid device or operation batch size")
	}
	plan := make([]preparedOp, 0, len(operations))
	byteCount := 0
	for _, raw := range operations {
		byteCount += len(raw)
		if byteCount > 512*1024 {
			return nil, e("invalid_request", "operation batch exceeds byte limit")
		}
		digest, err := operationDigest(raw)
		if err != nil {
			return nil, e("invalid_request", "operation batch is not valid unambiguous JSON")
		}
		// Recover the exact wire op_id first. An otherwise malformed item can
		// still get its own rejection without rolling back unrelated items.
		var wire map[string]json.RawMessage
		var id string
		if json.Unmarshal(raw, &wire) == nil {
			_ = json.Unmarshal(wire["op_id"], &id)
		}
		var op operation
		strict := decodeOne(raw, &op)
		op.OpID = id
		// A whole-batch framing error cannot be represented by an item receipt.
		if !validID(op.OpID) {
			return nil, e("invalid_request", "operation does not have a valid op_id")
		}
		code := ""
		if strict != nil || op.Kind == "" || !uuidPattern.MatchString(op.VideoID) || len(bytes.TrimSpace(op.Payload)) == 0 || bytes.TrimSpace(op.Payload)[0] != '{' {
			code = "invalid_operation"
		}
		plan = append(plan, preparedOp{op, digest, code})
	}
	if s.Seq > math.MaxUint64-uint64(len(plan)) {
		return nil, e("storage_unavailable", "commit sequence exhausted")
	}
	if err := s.Init(); err != nil {
		return nil, err
	}
	receipts := make([]Receipt, 0, len(plan))
	for _, item := range plan {
		op := item.Operation
		key := deviceID + "\x00" + op.OpID
		if previous, found := s.Receipts[key]; found {
			if previous.Digest != item.Digest {
				receipts = append(receipts, Receipt{OpID: op.OpID, Status: "conflict", Code: "operation_conflict"})
			} else {
				duplicate := previous.Receipt
				duplicate.PriorStatus = duplicate.Status
				duplicate.Status = "duplicate"
				receipts = append(receipts, duplicate)
			}
			continue
		}
		out := Receipt{OpID: op.OpID, Status: "rejected", Code: item.Code}
		if item.Code == "" {
			id, changes, fail := s.apply(op, item.Digest)
			if fail == nil {
				s.Seq++
				out.Status = "applied"
				out.CommitSeq = strconv.FormatUint(s.Seq, 10)
				out.CanonicalVideoID = id
				s.CertifiedDigest = ""
				for i := range changes {
					changes[i].CommitSeq = out.CommitSeq
				}
				s.Log = append(s.Log, changes...)
				s.Commits = append(s.Commits, Commit{s.Seq, deviceID, item.Digest, out, changes})
			} else {
				out.Code = fail.Code
				if strings.HasSuffix(fail.Code, "_conflict") || fail.Code == "missing_video" || fail.Code == "missing_dependency" {
					out.Status = "conflict"
				}
			}
		}
		s.Receipts[key] = StoredReceipt{item.Digest, out}
		receipts = append(receipts, out)
	}
	return receipts, nil
}

func invalidPayload() *Error { return e("invalid_payload", "operation payload fails the wire schema") }
func dependency() *Error     { return e("missing_dependency", "operation references an unknown revision") }
func conflict() *Error {
	return e("revision_conflict", "operation conflicts with an existing or removed revision")
}
func limitError() *Error { return e("metadata_limit", "metadata limit reached") }

func (s *State) apply(op operation, digest string) (string, []Change, *Error) {
	id := s.Resolve(strings.ToLower(op.VideoID))
	original := s.Videos[id]
	if original == nil && op.Kind != "video.upsert" {
		return "", nil, e("missing_video", "video is not present")
	}
	if id == "" {
		return "", nil, conflict()
	}
	v := newRecord(id)
	if original != nil {
		v = cloneRecord(original)
	}
	var extras []Change
	mergeOld := ""
	switch op.Kind {
	case "video.upsert":
		if original == nil && s.VideoLimit > 0 && len(s.Videos) >= s.VideoLimit {
			return "", nil, e("tenant_quota_exceeded", "catalog item limit reached")
		}
		var p struct {
			Title      string          `json:"title"`
			Visibility json.RawMessage `json:"visibility"`
			PageURL    *string         `json:"page_url"`
			DurationMS *string         `json:"duration_ms"`
			Resolution *Resolution     `json:"resolution"`
		}
		if decodeOne(op.Payload, &p) != nil || !validText(p.Title, 1024, 4096) {
			return "", nil, invalidPayload()
		}
		if p.Visibility != nil {
			var value string
			if json.Unmarshal(p.Visibility, &value) != nil || !ValidVisibility(value) {
				return "", nil, invalidPayload()
			}
			if original == nil {
				v.Visibility = value
			}
		}
		if p.PageURL != nil {
			url, ok := normalizeURL(*p.PageURL)
			if !ok {
				return "", nil, invalidPayload()
			}
			v.PageURL = url
		}
		if p.DurationMS != nil {
			if !validCounter(*p.DurationMS) {
				return "", nil, invalidPayload()
			}
			v.DurationMS = *p.DurationMS
		}
		if p.Resolution != nil {
			if p.Resolution.Width < 1 || p.Resolution.Height < 1 || p.Resolution.Width > 65535 || p.Resolution.Height > 65535 {
				return "", nil, invalidPayload()
			}
			v.Resolution = p.Resolution
		}
		rev := "seed-" + strings.TrimPrefix(digest, "sha256:")
		v.Titles[rev] = TitleRevision{RevisionID: rev, Parents: []string{}, Text: p.Title, Origin: "extracted"}
	case "video.visibility.set":
		var p struct {
			Visibility string `json:"visibility"`
		}
		if decodeOne(op.Payload, &p) != nil || !ValidVisibility(p.Visibility) {
			return "", nil, invalidPayload()
		}
		v.Visibility = p.Visibility
	case "video.merge":
		var p struct {
			TargetID string `json:"target_id"`
		}
		if decodeOne(op.Payload, &p) != nil || !uuidPattern.MatchString(p.TargetID) {
			return "", nil, invalidPayload()
		}
		target := s.Resolve(strings.ToLower(p.TargetID))
		if target == id {
			return "", nil, conflict()
		}
		if s.Videos[target] == nil {
			return "", nil, e("missing_video", "target video is not present")
		}
		mv, err := mergeRecords(s.Videos[target], v)
		if err != nil {
			return "", nil, err
		}
		mergeOld = id
		id = target
		v = mv
	case "title.set":
		var p struct {
			Revision TitleRevision `json:"revision"`
		}
		if decodeOne(op.Payload, &p) != nil {
			return "", nil, invalidPayload()
		}
		t := p.Revision
		if !validID(t.RevisionID) || !validParents(t.Parents) || !validText(t.Text, 1024, 4096) || !validOrigin(t.Origin) || (t.Selected && t.Origin != "user") {
			return "", nil, invalidPayload()
		}
		for _, parent := range t.Parents {
			prev, ok := v.Titles[parent]
			if !ok {
				return "", nil, dependency()
			}
			if t.Origin == "extracted" && prev.Origin == "user" {
				return "", nil, conflict()
			}
		}
		if old, ok := v.Titles[t.RevisionID]; ok && !sameJSON(old, t) {
			return "", nil, conflict()
		}
		v.Titles[t.RevisionID] = t
	case "context.add":
		var p struct {
			PassageID string `json:"passage_id"`
			Text      string `json:"text"`
			Origin    string `json:"origin"`
		}
		if decodeOne(op.Payload, &p) != nil || !validID(p.PassageID) || !validText(p.Text, 8192, 8192) || !validOrigin(p.Origin) {
			return "", nil, invalidPayload()
		}
		if len(v.RemovedContext[p.PassageID]) > 0 {
			return "", nil, conflict()
		}
		rev := ContextRevision{p.PassageID, p.PassageID, []string{}, p.Text, p.Origin}
		if old, ok := v.Context[p.PassageID]; ok && !sameJSON(old, rev) {
			return "", nil, conflict()
		}
		v.Context[p.PassageID] = rev
	case "context.revise":
		var p struct {
			Revision ContextRevision `json:"revision"`
		}
		if decodeOne(op.Payload, &p) != nil {
			return "", nil, invalidPayload()
		}
		x := p.Revision
		if !validID(x.PassageID) || !validID(x.RevisionID) || !validParents(x.Parents) || len(x.Parents) == 0 || !validText(x.Text, 8192, 8192) || !validOrigin(x.Origin) {
			return "", nil, invalidPayload()
		}
		if len(v.RemovedContext[x.PassageID]) > 0 && !v.hasLiveContext(x.PassageID) {
			return "", nil, conflict()
		}
		for _, parent := range x.Parents {
			prev, ok := v.Context[parent]
			if !ok || prev.PassageID != x.PassageID {
				return "", nil, dependency()
			}
			if v.RemovedContext[x.PassageID][parent] {
				return "", nil, conflict()
			}
		}
		if old, ok := v.Context[x.RevisionID]; ok && !sameJSON(old, x) {
			return "", nil, conflict()
		}
		v.Context[x.RevisionID] = x
	case "context.remove":
		var p struct {
			PassageID string   `json:"passage_id"`
			Heads     []string `json:"observed_heads"`
		}
		if decodeOne(op.Payload, &p) != nil || !validID(p.PassageID) || !validParents(p.Heads) || len(p.Heads) == 0 {
			return "", nil, invalidPayload()
		}
		dead := v.RemovedContext[p.PassageID]
		if dead == nil {
			dead = map[string]bool{}
		}
		for _, head := range p.Heads {
			x, ok := v.Context[head]
			if !ok || x.PassageID != p.PassageID {
				return "", nil, dependency()
			}
			dead[head] = true
		}
		v.RemovedContext[p.PassageID] = dead
	case "playback_source.set":
		var p struct {
			Source PlaybackSource `json:"source"`
		}
		if decodeOne(op.Payload, &p) != nil {
			return "", nil, invalidPayload()
		}
		x := p.Source
		if !validID(x.SourceID) || !validID(x.RevisionID) || !validParents(x.Parents) || (x.Kind != "web_page" && x.Kind != "direct_media") {
			return "", nil, invalidPayload()
		}
		url, ok := normalizeURL(x.URL)
		if !ok {
			return "", nil, invalidPayload()
		}
		x.URL = url
		if len(v.RemovedSources[x.SourceID]) > 0 && !v.hasLiveSource(x.SourceID) {
			return "", nil, conflict()
		}
		if len(x.Parents) == 0 {
			for _, old := range v.Sources {
				if old.SourceID == x.SourceID && old.RevisionID != x.RevisionID {
					return "", nil, conflict()
				}
			}
		}
		for _, parent := range x.Parents {
			old, ok := v.Sources[parent]
			if !ok || old.SourceID != x.SourceID {
				return "", nil, dependency()
			}
			if v.RemovedSources[x.SourceID][parent] {
				return "", nil, conflict()
			}
		}
		if old, ok := v.Sources[x.RevisionID]; ok && !sameJSON(old, x) {
			return "", nil, conflict()
		}
		v.Sources[x.RevisionID] = x
		if x.Kind == "direct_media" {
			for _, target := range sortedKeys(s.Videos) {
				if target == id {
					continue
				}
				for _, source := range s.Videos[target].sources() {
					if source.Kind == x.Kind && source.URL == x.URL {
						m, err := mergeRecords(s.Videos[target], v)
						if err != nil {
							return "", nil, err
						}
						mergeOld = id
						id = target
						v = m
						break
					}
				}
				if mergeOld != "" {
					break
				}
			}
		}
	case "playback_source.remove":
		var p struct {
			SourceID string   `json:"source_id"`
			Heads    []string `json:"observed_heads"`
		}
		if decodeOne(op.Payload, &p) != nil || !validID(p.SourceID) || !validParents(p.Heads) || len(p.Heads) == 0 {
			return "", nil, invalidPayload()
		}
		dead := v.RemovedSources[p.SourceID]
		if dead == nil {
			dead = map[string]bool{}
		}
		for _, head := range p.Heads {
			x, ok := v.Sources[head]
			if !ok || x.SourceID != p.SourceID {
				return "", nil, dependency()
			}
			dead[head] = true
		}
		v.RemovedSources[p.SourceID] = dead
	case "favorite.add":
		var p struct {
			Generation        string `json:"generation"`
			ObservedTombstone string `json:"observed_tombstone"`
		}
		if decodeOne(op.Payload, &p) != nil || !validID(p.Generation) || (p.ObservedTombstone != "" && !validID(p.ObservedTombstone)) {
			return "", nil, invalidPayload()
		}
		if v.FavoriteTombstones[p.Generation] || (v.Favorite != "" && v.Favorite != p.Generation) {
			return "", nil, e("favorite_conflict", "generation is stale or another is live")
		}
		if v.Favorite == "" && (v.LatestFavoriteTombstone != p.ObservedTombstone) {
			return "", nil, e("favorite_conflict", "re-add does not observe a tombstone")
		}
		v.Favorite = p.Generation
	case "favorite.remove":
		var p struct {
			Generation string `json:"generation"`
		}
		if decodeOne(op.Payload, &p) != nil || !validID(p.Generation) {
			return "", nil, invalidPayload()
		}
		if v.Favorite != p.Generation && !v.FavoriteTombstones[p.Generation] {
			return "", nil, e("favorite_conflict", "generation is not the observed live favorite")
		}
		if v.Favorite == p.Generation {
			v.Favorite = ""
			v.LatestFavoriteTombstone = p.Generation
			v.FavoriteRemovedSeq = s.Seq + 1
		}
		v.FavoriteTombstones[p.Generation] = true
		extras = append(extras, Change{Kind: "favorite.tombstone", VideoID: id, Generation: p.Generation})
	default:
		return "", nil, e("unsupported_operation", "operation is not supported")
	}
	if len(titleHeads(v.Titles)) > 128 || len(v.contexts()) > 256 || len(v.sources()) > 8 {
		return "", nil, limitError()
	}
	if mergeOld != "" {
		aliases := 1
		for alias := range s.Aliases {
			resolved := s.Resolve(alias)
			if resolved == id || resolved == mergeOld {
				aliases++
			}
		}
		if aliases > 256 {
			return "", nil, limitError()
		}
		s.Aliases[mergeOld] = id
		delete(s.Videos, mergeOld)
		extras = append(extras, Change{Kind: "video.remove", VideoID: mergeOld}, Change{Kind: "alias.set", Alias: mergeOld, Target: id})
	}
	s.Videos[id] = v
	projected := s.project(v)
	extras = append(extras, Change{Kind: "video.upsert", Video: &projected})
	return id, extras, nil
}

func (r *Record) hasLiveContext(passage string) bool {
	parents := map[string]bool{}
	for _, x := range r.Context {
		for _, p := range x.Parents {
			parents[p] = true
		}
	}
	for id, x := range r.Context {
		if x.PassageID == passage && !parents[id] && !r.RemovedContext[passage][id] {
			return true
		}
	}
	return false
}
func (r *Record) hasLiveSource(id string) bool {
	for _, s := range r.sources() {
		if s.SourceID == id {
			return true
		}
	}
	return false
}

func mergeRecords(target, source *Record) (*Record, *Error) {
	out := cloneRecord(target)
	if source.visibility() == Private {
		out.Visibility = Private
	}
	if out.PageURL == "" {
		out.PageURL = source.PageURL
	}
	if out.DurationMS == "" {
		out.DurationMS = source.DurationMS
	}
	if out.Resolution == nil {
		out.Resolution = source.Resolution
	}
	for k, v := range source.Titles {
		if x, ok := out.Titles[k]; ok && !sameJSON(x, v) {
			return nil, conflict()
		}
		out.Titles[k] = v
	}
	for k, v := range source.Context {
		if x, ok := out.Context[k]; ok && !sameJSON(x, v) {
			return nil, conflict()
		}
		out.Context[k] = v
	}
	for k, v := range source.Sources {
		if x, ok := out.Sources[k]; ok && !sameJSON(x, v) {
			return nil, conflict()
		}
		out.Sources[k] = v
	}
	combine := func(left, right map[string]map[string]bool) {
		for k, v := range right {
			if left[k] == nil {
				left[k] = map[string]bool{}
			}
			for id := range v {
				left[k][id] = true
			}
		}
	}
	combine(out.RemovedContext, source.RemovedContext)
	combine(out.RemovedSources, source.RemovedSources)
	for k := range source.FavoriteTombstones {
		out.FavoriteTombstones[k] = true
	}
	if source.FavoriteRemovedSeq > out.FavoriteRemovedSeq {
		out.FavoriteRemovedSeq = source.FavoriteRemovedSeq
		out.LatestFavoriteTombstone = source.LatestFavoriteTombstone
	}
	if out.FavoriteTombstones[out.Favorite] {
		out.Favorite = ""
	}
	if out.Favorite == "" && !out.FavoriteTombstones[source.Favorite] {
		out.Favorite = source.Favorite
	}
	return out, nil
}
