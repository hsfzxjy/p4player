package catalog

import "strconv"

// ApplyReplicatedCommit is called only after the transport has verified the
// authority signature, the previous checkpoint and the tenant/epoch scope.
// It installs a contiguous certified projection without originating a write.
func (s *State) ApplyReplicatedCommit(seq uint64, deviceID, operationDigest, certifiedDigest string, receipt *Receipt, changes []Change) error {
	malformed := e("invalid_commit", "replicated catalog commit is inconsistent")
	if seq == 0 || seq != s.Seq+1 || !validDigest(certifiedDigest) || len(changes) > 256 {
		return malformed
	}
	next := *s
	next.Videos = make(map[string]*Record, len(s.Videos))
	next.Aliases = make(map[string]string, len(s.Aliases))
	next.Receipts = make(map[string]StoredReceipt, len(s.Receipts))
	for k, v := range s.Videos {
		next.Videos[k] = v
	}
	for k, v := range s.Aliases {
		next.Aliases[k] = v
	}
	for k, v := range s.Receipts {
		next.Receipts[k] = v
	}
	n := strconv.FormatUint(seq, 10)
	for _, change := range changes {
		if change.CommitSeq != n {
			return malformed
		}
		switch change.Kind {
		case "video.upsert":
			if change.Video == nil || change.VideoID != "" || change.Alias != "" || change.Target != "" || change.Generation != "" {
				return malformed
			}
			r, err := recordFromVideo(*change.Video, false)
			if err != nil {
				return malformed
			}
			if old := next.Videos[r.ID]; old != nil {
				for id := range old.Titles {
					if _, found := r.Titles[id]; !found {
						next.IncompleteReplicaHistory = true
					}
				}
				for id := range old.Context {
					if _, found := r.Context[id]; !found {
						next.IncompleteReplicaHistory = true
					}
				}
				for id := range old.Sources {
					if _, found := r.Sources[id]; !found {
						next.IncompleteReplicaHistory = true
					}
				}
				r.FavoriteTombstones = old.FavoriteTombstones
				r.LatestFavoriteTombstone = old.LatestFavoriteTombstone
				r.FavoriteRemovedSeq = old.FavoriteRemovedSeq
			}
			if _, err := recordFromVideo(*change.Video, true); err != nil {
				next.IncompleteReplicaHistory = true
			}
			if r.FavoriteTombstones[r.Favorite] {
				return malformed
			}
			next.Videos[r.ID] = r
		case "video.remove":
			if !canonicalID(change.VideoID) || change.Video != nil || change.Alias != "" || change.Target != "" || change.Generation != "" {
				return malformed
			}
			if next.Videos[change.VideoID] == nil {
				return malformed
			}
			// A merge's visible target update cannot encode all former revisions,
			// conflicts, and tombstones on both records.
			next.IncompleteReplicaHistory = true
			delete(next.Videos, change.VideoID)
		case "alias.set":
			if !canonicalID(change.Alias) || !canonicalID(change.Target) || change.Alias == change.Target || change.Video != nil || change.VideoID != "" || change.Generation != "" {
				return malformed
			}
			if old := next.Aliases[change.Alias]; old != "" && old != change.Target {
				return malformed
			}
			next.Aliases[change.Alias] = change.Target
		case "favorite.tombstone":
			if !canonicalID(change.VideoID) || !validID(change.Generation) || change.Video != nil || change.Alias != "" || change.Target != "" {
				return malformed
			}
			src := next.Videos[change.VideoID]
			if src == nil {
				return malformed
			}
			r := cloneRecord(src)
			if !r.FavoriteTombstones[change.Generation] {
				r.FavoriteTombstones[change.Generation] = true
				r.LatestFavoriteTombstone = change.Generation
				r.FavoriteRemovedSeq = seq
			}
			if r.Favorite == change.Generation {
				r.Favorite = ""
			}
			next.Videos[r.ID] = r
		default:
			return malformed
		}
	}
	if !next.validAliases() {
		return malformed
	}
	for _, change := range changes {
		if change.Kind == "video.upsert" {
			record := next.Videos[change.Video.VideoID]
			if record == nil {
				return malformed
			}
			video := next.project(record)
			if video.Title != change.Video.Title {
				return malformed
			}
		}
	}
	if receipt != nil {
		if receipt.Status != "applied" || receipt.CommitSeq != n || !validStoredReceipt(deviceID, operationDigest, *receipt, seq) {
			return malformed
		}
		key := deviceID + "\x00" + receipt.OpID
		if old, exists := next.Receipts[key]; exists && (old.Digest != operationDigest || !sameJSON(old.Receipt, *receipt)) {
			return malformed
		}
		next.Receipts[key] = StoredReceipt{operationDigest, *receipt}
		next.Commits = append(next.Commits, Commit{seq, deviceID, operationDigest, *receipt, changes})
	} else if deviceID != "" || operationDigest != "" {
		return malformed
	}
	next.Log = append(next.Log, changes...)
	next.Seq = seq
	next.CertifiedDigest = certifiedDigest
	if err := next.Init(); err != nil {
		return err
	}
	*s = next
	return nil
}
