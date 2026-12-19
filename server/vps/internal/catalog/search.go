package catalog

import (
	"context"
	"encoding/json"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"

	"golang.org/x/text/cases"
	"golang.org/x/text/unicode/norm"
)

type Term struct {
	Text string
	Kind string
}
type Match struct{ VideoID, Field, FragmentID, Text string }
type Index interface {
	Match(context.Context, Term) ([]Match, error)
}
type Fragment struct{ VideoID, Field, FragmentID, Text, Normalized string }

type SearchHit struct {
	Visibility           string      `json:"visibility"`
	VideoID              string      `json:"video_id"`
	Title                string      `json:"title"`
	PageURL              string      `json:"page_url,omitempty"`
	DurationMS           string      `json:"duration_ms,omitempty"`
	Resolution           *Resolution `json:"resolution,omitempty"`
	PlaybackAvailability string      `json:"playback_availability"`
	Matches              []Excerpt   `json:"matches"`
}
type Excerpt struct {
	Field string `json:"field"`
	Text  string `json:"text"`
}
type Coverage struct {
	Kind           string     `json:"kind"`
	Checkpoint     Checkpoint `json:"checkpoint"`
	RankingProfile string     `json:"ranking_profile"`
}
type SearchPage struct {
	Coverage   Coverage    `json:"coverage"`
	Hits       []SearchHit `json:"hits"`
	NextCursor *string     `json:"next_cursor"`
}

func Normalize(text string) string {
	return norm.NFKC.String(cases.Fold().String(norm.NFKC.String(text)))
}

func (s *State) Fragments() []Fragment { return s.FragmentsFor(sortedKeys(s.Videos)) }
func (s *State) FragmentsFor(ids []string) []Fragment {
	var out []Fragment
	add := func(id, field, fid, value string) {
		out = append(out, Fragment{id, field, fid, value, Normalize(value)})
	}
	for _, id := range ids {
		record := s.Videos[id]
		if record == nil {
			continue
		}
		for i, rev := range titleHeads(record.Titles) {
			field := "alias"
			if i == 0 {
				field = "title"
			}
			add(id, field, rev.RevisionID, rev.Text)
		}
		for _, rev := range record.contexts() {
			add(id, "context", rev.RevisionID, rev.Text)
		}
	}
	return out
}

func hanText(text string) bool {
	if text == "" {
		return false
	}
	for _, r := range text {
		if !unicode.Is(unicode.Han, r) {
			return false
		}
	}
	return true
}
func ParseQuery(raw string) ([][]string, error) {
	if !utf8.ValidString(raw) || utf8.RuneCountInString(raw) > 256 || strings.TrimSpace(raw) == "" {
		return nil, e("invalid_query", "query is empty or exceeds 256 Unicode scalars")
	}
	parts := strings.Fields(raw)
	boolean := false
	for _, p := range parts {
		if p == "AND" || p == "OR" {
			boolean = true
			break
		}
	}
	if !boolean {
		return [][]string{{Normalize(strings.Join(parts, " "))}}, nil
	}
	if len(parts)%2 != 1 {
		return nil, e("invalid_query", "expected terms separated by AND or OR")
	}
	group := []string{}
	out := [][]string{}
	for i, p := range parts {
		if i%2 == 0 {
			if p == "AND" || p == "OR" || strings.ContainsAny(p, "()") {
				return nil, e("invalid_query", "expected a positive search term")
			}
			group = append(group, Normalize(p))
			continue
		}
		switch p {
		case "AND":
		case "OR":
			out = append(out, group)
			group = []string{}
		default:
			return nil, e("invalid_query", "expected AND or OR")
		}
	}
	return append(out, group), nil
}

func visible(scope, visibility string, r *Record) bool {
	return r != nil && r.visibility() == visibility && (scope == "" || scope == "favorites" && r.Favorite != "")
}
func validateScope(scope string) error {
	if scope != "" && scope != "favorites" {
		return e("invalid_request", "collection is not supported")
	}
	return nil
}
func fieldRank(field string) int {
	switch field {
	case "title":
		return 4
	case "alias":
		return 2
	case "context":
		return 1
	}
	return 0
}

type rankedMatch struct {
	VideoID  string
	Score    int
	Excerpts []Excerpt
}

func (s *State) Search(ctx context.Context, index Index, query, scope, cursor string, limit int) (SearchPage, error) {
	return s.SearchVisible(ctx, index, query, scope, Ordinary, cursor, limit)
}

func (s *State) SearchVisible(ctx context.Context, index Index, query, scope, visibility, cursor string, limit int) (SearchPage, error) {
	if !ValidVisibility(visibility) {
		return SearchPage{}, e("invalid_request", "unsupported visibility")
	}
	if err := validateScope(scope); err != nil {
		return SearchPage{}, err
	}
	if index == nil {
		return SearchPage{}, e("storage_unavailable", "query index is unavailable")
	}
	groups, err := ParseQuery(query)
	if err != nil {
		return SearchPage{}, err
	}
	if limit == 0 {
		limit = 50
	}
	if limit < 1 || limit > 100 {
		return SearchPage{}, e("invalid_request", "search limit is outside 1..100")
	}
	check := s.Checkpoint()
	bind, _ := json.Marshal(groups)
	id := digestBytes(append([]byte(visibility+"\x00"), bind...))
	pos := cursorValue{}
	if cursor != "" {
		if err = s.openCursor(cursor, &pos); err != nil {
			return SearchPage{}, err
		}
		if pos.Kind != "search" || pos.Scope != scope || pos.Query != id || pos.Seq != s.Seq || pos.View != check.Digest {
			return SearchPage{}, e("cursor_stale", "search view or query changed")
		}
	}
	unique := map[string]map[string][]Match{}
	for _, group := range groups {
		for _, term := range group {
			if _, done := unique[term]; done {
				continue
			}
			q := Term{Text: term, Kind: "fts"}
			exactHan := hanText(term)
			if exactHan {
				rs := []rune(term)
				if len(rs) == 1 {
					q.Kind = "han1"
				} else {
					q.Kind = "han2"
					q.Text = string(rs[:2])
				}
			}
			found, err := index.Match(ctx, q)
			if err != nil {
				return SearchPage{}, err
			}
			joined := map[string][]Match{}
			for _, m := range found {
				key := s.Resolve(m.VideoID)
				if fieldRank(m.Field) == 0 || !visible(scope, visibility, s.Videos[key]) || exactHan && !strings.Contains(Normalize(m.Text), term) {
					continue
				}
				joined[key] = append(joined[key], m)
			}
			unique[term] = joined
		}
	}
	matches := map[string]map[string]Excerpt{}
	for _, group := range groups {
		first := group[0]
		for _, term := range group[1:] {
			if len(unique[term]) < len(unique[first]) {
				first = term
			}
		}
		for key := range unique[first] {
			ok := true
			for _, t := range group {
				if len(unique[t][key]) == 0 {
					ok = false
					break
				}
			}
			if !ok {
				continue
			}
			if matches[key] == nil {
				matches[key] = map[string]Excerpt{}
			}
			for _, t := range group {
				for _, m := range unique[t][key] {
					key2 := m.Field + "\x00" + m.FragmentID
					if _, have := matches[key][key2]; !have {
						matches[key][key2] = Excerpt{m.Field, excerpt(m.Text, t)}
					}
				}
			}
		}
	}
	ranked := make([]rankedMatch, 0, len(matches))
	for key, pieces := range matches {
		out := rankedMatch{VideoID: key}
		for _, k := range sortedKeys(pieces) {
			v := pieces[k]
			out.Score |= fieldRank(v.Field)
			out.Excerpts = append(out.Excerpts, v)
		}
		sort.SliceStable(out.Excerpts, func(i, j int) bool { return fieldRank(out.Excerpts[i].Field) > fieldRank(out.Excerpts[j].Field) })
		if len(out.Excerpts) > 8 {
			out.Excerpts = out.Excerpts[:8]
		}
		if cursor != "" && (out.Score > pos.Score || out.Score == pos.Score && key <= pos.Last) {
			continue
		}
		ranked = append(ranked, out)
	}
	sort.Slice(ranked, func(i, j int) bool {
		if ranked[i].Score != ranked[j].Score {
			return ranked[i].Score > ranked[j].Score
		}
		return ranked[i].VideoID < ranked[j].VideoID
	})
	p := SearchPage{Coverage: Coverage{"complete", check, RankingProfile}, Hits: make([]SearchHit, 0)}
	for i, m := range ranked {
		if i == limit {
			last := ranked[i-1]
			p.NextCursor, err = s.makeCursor(cursorValue{Kind: "search", Scope: scope, Query: id, Seq: s.Seq, View: check.Digest, Score: last.Score, Last: last.VideoID})
			if err != nil {
				return SearchPage{}, err
			}
			break
		}
		v := s.project(s.Videos[m.VideoID])
		avail := "metadata_only"
		if len(v.PlaybackSources) > 0 {
			avail = "available"
		}
		p.Hits = append(p.Hits, SearchHit{v.Visibility, v.VideoID, v.Title, v.PageURL, v.DurationMS, v.Resolution, avail, m.Excerpts})
	}
	return p, nil
}

func excerpt(text, query string) string {
	const max = 160
	rs := []rune(text)
	if len(rs) <= max {
		return text
	}
	normalized := Normalize(text)
	at := strings.Index(normalized, query)
	if at < 0 {
		return string(rs[:max])
	}
	pos := utf8.RuneCountInString(normalized[:at]) - 36
	if pos < 0 {
		pos = 0
	}
	if pos > len(rs)-max {
		pos = len(rs) - max
	}
	return string(rs[pos : pos+max])
}
