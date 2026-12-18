//go:build linux && cgo

package vps

import (
	"context"
	"errors"
	"unicode"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

type sqlIndex struct{ conn *storage.Conn }

func (x sqlIndex) Match(ctx context.Context, t catalog.Term) ([]catalog.Match, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	var rows []storage.Row
	var err error
	switch t.Kind {
	case "han1", "han2":
		rows, err = x.conn.Query("SELECT f.video,f.field,f.key,f.original FROM han h JOIN fragment f ON f.id=h.fragment WHERE h.term=?", t.Text)
	case "fts":
		rows, err = x.conn.Query("SELECT f.video,f.field,f.key,f.original FROM words w JOIN fragment f ON f.id=w.rowid WHERE words MATCH ?", storage.QuoteFTS(t.Text))
	default:
		return nil, errors.New("unknown term index")
	}
	if err != nil {
		return nil, err
	}
	out := make([]catalog.Match, 0, len(rows))
	for _, r := range rows {
		out = append(out, catalog.Match{VideoID: r[0].(string), Field: r[1].(string), FragmentID: r[2].(string), Text: r[3].(string)})
	}
	return out, nil
}
func hanTerms(text string) map[string]struct{} {
	terms := map[string]struct{}{}
	var prev rune
	for _, r := range text {
		if unicode.Is(unicode.Han, r) {
			terms[string(r)] = struct{}{}
			if prev != 0 {
				terms[string([]rune{prev, r})] = struct{}{}
			}
			prev = r
		} else {
			prev = 0
		}
	}
	return terms
}
func replaceIndex(c *storage.Conn, state *catalog.State, ids []string) error {
	if ids == nil {
		if err := c.Exec("DELETE FROM words"); err != nil {
			return err
		}
		if err := c.Exec("DELETE FROM fragment"); err != nil {
			return err
		}
	} else {
		for _, id := range ids {
			if err := c.Exec("DELETE FROM words WHERE rowid IN (SELECT id FROM fragment WHERE video=?)", id); err != nil {
				return err
			}
			if err := c.Exec("DELETE FROM fragment WHERE video=?", id); err != nil {
				return err
			}
		}
	}
	var frags []catalog.Fragment
	if ids == nil {
		frags = state.Fragments()
	} else {
		frags = state.FragmentsFor(ids)
	}
	for _, f := range frags {
		rid, err := c.Query("INSERT INTO fragment(video,field,key,original) VALUES(?,?,?,?) RETURNING id", f.VideoID, f.Field, f.FragmentID, f.Text)
		if err != nil {
			return err
		}
		id := rid[0][0].(int64)
		if err = c.Exec("INSERT INTO words(rowid,norm) VALUES(?,?)", id, f.Normalized); err != nil {
			return err
		}
		for term := range hanTerms(f.Normalized) {
			if err = c.Exec("INSERT INTO han(term,fragment) VALUES(?,?)", term, id); err != nil {
				return err
			}
		}
	}
	return nil
}
