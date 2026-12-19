//go:build linux && cgo

package vps

import (
	"context"
	"errors"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

var videoID = regexp.MustCompile("^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")

func catalogError(err error) error {
	var e *catalog.Error
	if !errors.As(err, &e) {
		return err
	}
	status := 400
	if e.Code == "cursor_stale" || e.Code == "cursor_reset_required" || e.Code == "operation_conflict" {
		status = 409
	}
	return failure{status, e.Code}
}
func number(b O, k string, def, max int) (int, error) {
	v, has := b[k]
	if !has {
		return def, nil
	}
	x, err := strconv.Atoi(toNumber(v))
	if err != nil || x < 1 || x > max {
		return 0, bad()
	}
	return x, nil
}
func toNumber(v any) string {
	if n, ok := v.(interface{ String() string }); ok {
		return n.String()
	}
	return ""
}
func text(b O, k string, max int, nullable bool) (string, error) {
	v, ok := b[k]
	if !ok || (v == nil && nullable) {
		return "", nil
	}
	x, ok := v.(string)
	if !ok || len(x) > max || strings.IndexByte(x, 0) >= 0 {
		return "", bad()
	}
	return x, nil
}
func memberPrivate(m federation.Member) bool {
	u, e := url.Parse(m.URL)
	return e != nil || u.Hostname() == "" || strings.EqualFold(u.Hostname(), "localhost")
}
func (s *Server) localState(ctx context.Context, tenant string) (f federation.State, err error) {
	err = (fedStore{s, tenant}).View(ctx, func(_ context.Context, x *federation.State) error { f = *x; return nil })
	return
}
func (s *Server) client(ctx context.Context, p identity.Principal, op string, env O) (any, error) {
	f, err := s.localState(ctx, p.TenantID)
	if err != nil {
		return nil, err
	}
	if strings.HasPrefix(op, "jobs_") {
		return s.clientJob(ctx, p, op, env, f)
	}
	if err = f.CheckRead(p.ManifestID); err != nil {
		return nil, err
	}
	if op == "capabilities" {
		return capabilities(f.ActiveID), nil
	}
	if f.Active.Manifest.WriterNodeID != f.NodeID && !p.ReplicaSearch {
		return s.forward(ctx, p, op, env, f)
	}
	data, err := s.localClient(ctx, p, op, obj(env["body"]))
	if err != nil {
		return nil, err
	}
	if op == "search" && !p.ReplicaSearch && str(obj(env["body"])["visibility"]) != catalog.Private {
		page := data.(catalog.SearchPage)
		var readers []string
		for _, m := range f.Active.Manifest.Members {
			if m.NodeID != f.NodeID {
				readers = append(readers, m.NodeID)
			}
		}
		sort.Strings(readers)
		if len(readers) > 0 {
			col := str(obj(env["body"])["collection_id"])
			cp := O{"commit_seq": page.Coverage.Checkpoint.CommitSeq, "digest": page.Coverage.Checkpoint.Digest}
			if grant, e := s.identity.IssueSearchGrant(ctx, env, p, readers, cp, col); e == nil {
				out, e := wire(data)
				if e != nil {
					return nil, e
				}
				out["replica_search_grant"] = grant
				return out, nil
			}
		}
	}
	if op == "sync_push" && !s.disableReplication && len(f.Active.Manifest.Members) > 1 {
		s.scheduleReplication(p.TenantID)
	}
	return data, nil
}
func (s *Server) localClient(ctx context.Context, p identity.Principal, op string, b O) (result any, err error) {
	readOrWrite := (fedStore{s, p.TenantID}).View
	if op == "sync_push" {
		readOrWrite = (fedStore{s, p.TenantID}).Update
	}
	err = readOrWrite(ctx, func(ctx context.Context, f *federation.State) error {
		if f.Active.Manifest.LibraryID != p.LibraryID {
			return federation.NotMember
		}
		if e := f.CheckRead(p.ManifestID); e != nil {
			return e
		}
		if !p.ReplicaSearch {
			if e := f.CheckWrite(p.ManifestID, f.NodeID); e != nil {
				return e
			}
		}
		c := ctx.Value(txKey{}).(tenantTx).conn
		if revoked, e := replicaRevoked(c, p.DeviceID); e != nil {
			return e
		} else if revoked {
			return federation.Forbidden
		}
		var cat catalog.State
		ok, e := c.Read(catRow, &cat)
		if e != nil {
			return e
		}
		if !ok {
			return federation.NotMember
		}
		collection, e := text(b, "collection_id", 128, false)
		if e != nil {
			return e
		}
		cursor, e := text(b, "cursor", 4096, true)
		if e != nil {
			return e
		}
		visibility := catalog.Ordinary
		if raw, present := b["visibility"]; present && (op == "search" || op == "videos_get") {
			visibility = str(raw)
			if !catalog.ValidVisibility(visibility) {
				return bad()
			}
		}
		switch op {
		case "search":
			if p.ReplicaSearch {
				if visibility != catalog.Ordinary {
					return federation.Forbidden
				}
				if f.Mode != federation.Replica || f.Covered == nil || *f.Covered != f.Tip {
					return federation.NotWriter
				}
				if p.CollectionID != "" && collection != p.CollectionID {
					return federation.Forbidden
				}
				seq, e := identity.Counter(str(p.MinCheckpoint["commit_seq"]))
				if e != nil || cat.Seq < seq {
					return federation.NotWriter
				}
				cp := cat.Checkpoint()
				if cat.Seq == seq && cp.Digest != str(p.MinCheckpoint["digest"]) {
					return federation.NotWriter
				}
				if cat.Seq > seq {
					var history []O
					if _, e := c.Read(journalRow, &history); e != nil {
						return e
					}
					var base federation.Checkpoint
					_, e := c.Read(replicaCoverageBaseRow, &base)
					if e != nil {
						return e
					}
					seen := base.CommitSeq == str(p.MinCheckpoint["commit_seq"]) && base.Digest == str(p.MinCheckpoint["digest"])
					for _, entry := range history {
						q := obj(entry["checkpoint"])
						if str(q["commit_seq"]) == str(p.MinCheckpoint["commit_seq"]) && str(q["digest"]) == str(p.MinCheckpoint["digest"]) {
							seen = true
							break
						}
						q = obj(entry["previous_checkpoint"])
						if str(q["commit_seq"]) == str(p.MinCheckpoint["commit_seq"]) && str(q["digest"]) == str(p.MinCheckpoint["digest"]) {
							seen = true
							break
						}
					}
					if seq == 0 && str(p.MinCheckpoint["digest"]) == cat.CertifiedDigest {
						seen = true
					}
					if !seen {
						return federation.NotWriter
					}
				}
			}
			query, e := text(b, "query", 1024, false)
			if e != nil || query == "" {
				return bad()
			}
			limit, e := number(b, "limit", 50, 100)
			if e != nil {
				return e
			}
			page, e := cat.SearchVisible(ctx, sqlIndex{c}, query, collection, visibility, cursor, limit)
			if e != nil {
				return catalogError(e)
			}
			if p.ReplicaSearch {
				page.Coverage.Kind = "replica"
			}
			result = page
		case "videos_get":
			ids := arr(b["video_ids"])
			if len(ids) == 0 || len(ids) > 100 {
				return bad()
			}
			vals := make([]string, 0, len(ids))
			for _, v := range ids {
				a := str(v)
				if !videoID.MatchString(a) {
					return bad()
				}
				vals = append(vals, a)
			}
			result = O{"results": cat.LookupVisible(vals, visibility)}
		case "sync_pull", "sync_snapshot":
			limit, e := number(b, "limit", 200, 200)
			if e != nil {
				return e
			}
			target, e := number(b, "target_bytes", 524288, 524288)
			if e != nil {
				return e
			}
			if op == "sync_pull" {
				result, e = cat.Pull(collection, cursor, limit, target)
			} else {
				result, e = cat.Snapshot(collection, cursor, limit, target)
			}
			if e != nil {
				return catalogError(e)
			}
		case "sync_push":
			result, e = s.applyPush(ctx, c, f, &cat, p.DeviceID, b)
			return e
		default:
			return failure{404, "not_found"}
		}
		return nil
	})
	return
}
func capabilities(digest string) O {
	return O{"protocols": []O{{"major": 1, "minor": 0}}, "operations": []string{"capabilities", "search", "videos_get", "sync_push", "sync_pull", "sync_snapshot", "jobs_start", "jobs_status", "jobs_control"}, "features": []string{"positive_boolean", "single_han", "replica_search", "private_favorites"}, "manifest_id": digest, "server_profile": "vps-sqlcipher", "ranking_profile": catalog.RankingProfile,
		"playback_source_kinds": []string{"direct_media", "web_page"}, "mutation_kinds": catalog.OperationKinds,
		"limits": O{"members": 5, "search_results": 100, "push_operations": 100, "push_decoded_bytes": 524288, "pull_changes": 200, "pull_target_bytes": 524288, "query_scalars": 256, "passage_bytes": 8192, "playback_sources": 8, "playback_url_bytes": 2048}}
}
