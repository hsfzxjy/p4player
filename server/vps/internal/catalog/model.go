package catalog

import (
	"crypto/rand"
	"encoding/json"
	"fmt"
	"sort"
	"strconv"
	"strings"
)

const (
	Ordinary = "ordinary"
	Private  = "private"
)

func ValidVisibility(v string) bool { return v == Ordinary || v == Private }

func (r *Record) visibility() string {
	if r.Visibility == "" {
		return Ordinary
	}
	return r.Visibility
}

const RankingProfile = "fts-v1"

type State struct {
	VideoLimit int `json:"-"`
	Videos     map[string]*Record
	Aliases    map[string]string
	Receipts   map[string]StoredReceipt
	Log        []Change
	Commits    []Commit
	Seq        uint64
	OldestSeq  uint64
	CursorKey  []byte
	// CertifiedDigest is filled by the caller from its signed commit chain.
	CertifiedDigest          string
	IncompleteReplicaHistory bool
}

type Record struct {
	ID                      string
	Visibility              string
	PageURL                 string
	DurationMS              string
	Resolution              *Resolution
	Titles                  map[string]TitleRevision
	Context                 map[string]ContextRevision
	Sources                 map[string]PlaybackSource
	RemovedContext          map[string]map[string]bool
	RemovedSources          map[string]map[string]bool
	Favorite                string
	FavoriteTombstones      map[string]bool
	LatestFavoriteTombstone string
	FavoriteRemovedSeq      uint64
}

type Resolution struct {
	Width  int `json:"width"`
	Height int `json:"height"`
}

type TitleRevision struct {
	RevisionID string   `json:"revision_id"`
	Parents    []string `json:"parents"`
	Text       string   `json:"text"`
	Origin     string   `json:"origin"`
	Selected   bool     `json:"selected,omitempty"`
}

type ContextRevision struct {
	PassageID  string   `json:"passage_id"`
	RevisionID string   `json:"revision_id"`
	Parents    []string `json:"parents"`
	Text       string   `json:"text"`
	Origin     string   `json:"origin"`
}

type PlaybackSource struct {
	SourceID   string   `json:"source_id"`
	RevisionID string   `json:"revision_id"`
	Parents    []string `json:"parents"`
	Kind       string   `json:"kind"`
	URL        string   `json:"url"`
}

type Video struct {
	VideoID            string            `json:"video_id"`
	Visibility         string            `json:"visibility,omitempty"`
	Title              string            `json:"title"`
	TitleRevisions     []TitleRevision   `json:"title_revisions"`
	Contexts           []ContextRevision `json:"contexts"`
	PageURL            string            `json:"page_url,omitempty"`
	DurationMS         string            `json:"duration_ms,omitempty"`
	Resolution         *Resolution       `json:"resolution,omitempty"`
	PlaybackSources    []PlaybackSource  `json:"playback_sources,omitempty"`
	FavoriteGeneration string            `json:"favorite_generation,omitempty"`
	Aliases            []string          `json:"aliases,omitempty"`
}

type Change struct {
	CommitSeq  string `json:"commit_seq"`
	Kind       string `json:"kind"`
	Video      *Video `json:"video,omitempty"`
	VideoID    string `json:"video_id,omitempty"`
	Alias      string `json:"alias,omitempty"`
	Target     string `json:"target,omitempty"`
	Generation string `json:"generation,omitempty"`
}

type Receipt struct {
	OpID             string `json:"op_id"`
	Status           string `json:"status"`
	CommitSeq        string `json:"commit_seq,omitempty"`
	CanonicalVideoID string `json:"canonical_video_id,omitempty"`
	Code             string `json:"code,omitempty"`
	PriorStatus      string `json:"prior_status,omitempty"`
}

type StoredReceipt struct {
	Digest  string
	Receipt Receipt
}

type Commit struct {
	Seq             uint64
	DeviceID        string
	OperationDigest string
	Receipt         Receipt
	Changes         []Change
}

type Checkpoint struct {
	CommitSeq string `json:"commit_seq"`
	Digest    string `json:"digest"`
}

type Error struct {
	Code    string
	Message string
}

func (err *Error) Error() string { return err.Message }

func e(code, message string) *Error { return &Error{code, message} }

func (s *State) Init() error {
	if s.Videos == nil {
		s.Videos = map[string]*Record{}
	}
	if s.Aliases == nil {
		s.Aliases = map[string]string{}
	}
	if s.Receipts == nil {
		s.Receipts = map[string]StoredReceipt{}
	}
	if len(s.CursorKey) == 0 {
		key := make([]byte, 32)
		if _, err := rand.Read(key); err != nil {
			return err
		}
		s.CursorKey = key
	}
	if len(s.CursorKey) != 32 {
		return fmt.Errorf("invalid catalog cursor key")
	}
	return nil
}

func (s *State) Checkpoint() Checkpoint {
	digest := s.CertifiedDigest
	if digest == "" {
		// The transport replaces this catalog marker with the independently signed
		// checkpoint when certifying a federation view.
		digest = digestBytes([]byte("p4player.catalog-view.v1\x00" + strconv.FormatUint(s.Seq, 10)))
	}
	return Checkpoint{strconv.FormatUint(s.Seq, 10), digest}
}

func newRecord(id string) *Record {
	return &Record{
		ID: id, Titles: map[string]TitleRevision{}, Context: map[string]ContextRevision{}, Sources: map[string]PlaybackSource{},
		RemovedContext: map[string]map[string]bool{}, RemovedSources: map[string]map[string]bool{}, FavoriteTombstones: map[string]bool{},
	}
}

func cloneRecord(r *Record) *Record {
	v := newRecord(r.ID)
	v.Visibility = r.Visibility
	v.PageURL = r.PageURL
	v.DurationMS = r.DurationMS
	v.Resolution = r.Resolution
	v.Favorite = r.Favorite
	v.LatestFavoriteTombstone = r.LatestFavoriteTombstone
	v.FavoriteRemovedSeq = r.FavoriteRemovedSeq
	for k, x := range r.Titles {
		v.Titles[k] = x
	}
	for k, x := range r.Context {
		v.Context[k] = x
	}
	for k, x := range r.Sources {
		v.Sources[k] = x
	}
	for k, x := range r.FavoriteTombstones {
		v.FavoriteTombstones[k] = x
	}
	for k, x := range r.RemovedContext {
		v.RemovedContext[k] = copySet(x)
	}
	for k, x := range r.RemovedSources {
		v.RemovedSources[k] = copySet(x)
	}
	return v
}

func copySet(m map[string]bool) map[string]bool {
	v := make(map[string]bool, len(m))
	for k, b := range m {
		v[k] = b
	}
	return v
}

func sortedKeys[T any](m map[string]T) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func (s *State) Resolve(id string) string {
	id = strings.ToLower(id)
	seen := map[string]bool{}
	for s.Aliases[id] != "" {
		if seen[id] {
			return ""
		}
		seen[id] = true
		id = s.Aliases[id]
	}
	return id
}

func titleHeads(m map[string]TitleRevision) []TitleRevision {
	parents := map[string]bool{}
	for _, t := range m {
		for _, p := range t.Parents {
			parents[p] = true
		}
	}
	out := make([]TitleRevision, 0, len(m))
	for _, id := range sortedKeys(m) {
		if !parents[id] {
			out = append(out, m[id])
		}
	}
	sort.SliceStable(out, func(i, j int) bool {
		rank := func(t TitleRevision) int {
			if t.Origin == "user" && t.Selected {
				return 3
			}
			if t.Origin == "user" {
				return 2
			}
			return 1
		}
		return rank(out[i]) > rank(out[j])
	})
	return out
}

func (r *Record) contexts() []ContextRevision {
	parents := map[string]bool{}
	for _, x := range r.Context {
		for _, p := range x.Parents {
			parents[p] = true
		}
	}
	out := make([]ContextRevision, 0, len(r.Context))
	seen := map[string]bool{}
	for _, id := range sortedKeys(r.Context) {
		x := r.Context[id]
		key := Normalize(x.Text)
		if !parents[id] && !r.RemovedContext[x.PassageID][id] && !seen[key] {
			out = append(out, x)
			seen[key] = true
		}
	}
	return out
}

func (r *Record) sources() []PlaybackSource {
	parents := map[string]bool{}
	for _, x := range r.Sources {
		for _, p := range x.Parents {
			parents[p] = true
		}
	}
	out := make([]PlaybackSource, 0, len(r.Sources))
	for _, id := range sortedKeys(r.Sources) {
		x := r.Sources[id]
		if !parents[id] && !r.RemovedSources[x.SourceID][id] {
			out = append(out, x)
		}
	}
	return out
}

func (s *State) project(r *Record) Video {
	revisions := titleHeads(r.Titles)
	title := "Untitled video"
	if len(revisions) > 0 {
		title = revisions[0].Text
	}
	sources := make([]PlaybackSource, 0)
	seen := map[string]bool{}
	for _, src := range r.sources() {
		k := src.Kind + "\x00" + src.URL
		if !seen[k] {
			seen[k] = true
			sources = append(sources, src)
		}
	}
	var aliases []string
	for _, alias := range sortedKeys(s.Aliases) {
		if s.Resolve(alias) == r.ID {
			aliases = append(aliases, alias)
		}
	}
	return Video{VideoID: r.ID, Visibility: r.visibility(), Title: title, TitleRevisions: revisions, Contexts: r.contexts(), PageURL: r.PageURL,
		DurationMS: r.DurationMS, Resolution: r.Resolution, PlaybackSources: sources, FavoriteGeneration: r.Favorite, Aliases: aliases}
}

type LookupResult struct {
	RequestedID string `json:"requested_id"`
	Status      string `json:"status"`
	Video       *Video `json:"video,omitempty"`
}

func (s *State) Lookup(ids []string) []LookupResult {
	return s.LookupVisible(ids, Ordinary)
}

func (s *State) LookupVisible(ids []string, visibility string) []LookupResult {
	out := make([]LookupResult, 0, len(ids))
	for _, id := range ids {
		found := s.Videos[s.Resolve(id)]
		res := LookupResult{RequestedID: id, Status: "missing"}
		if found != nil && found.visibility() == visibility {
			v := s.project(found)
			res.Status = "found"
			res.Video = &v
		}
		out = append(out, res)
	}
	return out
}

func sameJSON(a, b any) bool {
	x, _ := json.Marshal(a)
	y, _ := json.Marshal(b)
	return string(x) == string(y)
}
