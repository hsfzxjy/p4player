package catalog

import (
	"encoding/json"
	"strings"
)

// MergeLegacyRecords merges a verified offline export from an independent
// lineage. It never adopts that lineage's commit sequence, receipts, or
// cursor key. The caller must publish the result, rebuilt indexes, and a
// new signed destination checkpoint in one writer transaction.
func (s *State) MergeLegacyRecords(rows []json.RawMessage, source Checkpoint) error {
	if s.IncompleteReplicaHistory {
		return e("storage_unavailable", "legacy import requires a complete writer catalog")
	}
	for _, raw := range rows {
		var kind struct {
			Kind string `json:"kind"`
		}
		if err := json.Unmarshal(raw, &kind); err != nil {
			return snapshotBad()
		}
		if kind.Kind == "operation_receipt" {
			return e("invalid_snapshot", "independent operation receipts cannot join the destination lineage")
		}
	}
	var incoming State
	if err := incoming.ImportSnapshotRecords(rows, source); err != nil {
		return err
	}
	if len(incoming.Videos) == 0 {
		return nil
	}
	next := *s
	next.Videos = make(map[string]*Record, len(s.Videos)+len(incoming.Videos))
	next.Aliases = make(map[string]string, len(s.Aliases)+len(incoming.Aliases))
	for id, r := range s.Videos {
		next.Videos[id] = r
	}
	for id, v := range s.Aliases {
		next.Aliases[id] = v
	}

	// Each source URL indexes only live, normalized media locators. Page
	// provenance and web_page playback targets are not unique asset IDs.
	media := map[string]map[string]bool{}
	addMedia := func(r *Record) {
		for _, url := range stableLegacyLocators(r) {
			if media[url] == nil {
				media[url] = map[string]bool{}
			}
			media[url][r.ID] = true
		}
	}
	removeMedia := func(r *Record) {
		for _, url := range stableLegacyLocators(r) {
			delete(media[url], r.ID)
			if len(media[url]) == 0 {
				delete(media, url)
			}
		}
	}
	for _, r := range next.Videos {
		addMedia(r)
	}
	mapped := make(map[string]string, len(incoming.Videos))
	for _, srcID := range sortedKeys(incoming.Videos) {
		src := incoming.Videos[srcID]
		target := ""
		for _, url := range stableLegacyLocators(src) {
			for candidate := range media[url] {
				if target != "" && candidate != target {
					return legacyConflict("an imported video matches multiple destination records")
				}
				target = candidate
			}
		}
		if known := next.Resolve(srcID); next.Videos[known] != nil {
			record := next.Videos[known]
			if target != "" && target != known {
				return legacyConflict("an imported canonical ID conflicts with its stable media locator")
			}
			if target == "" && !sameLegacyRecordIdentity(record, src) {
				return legacyConflict("a canonical video ID is reused for unrelated content")
			}
			target = known
		}
		if target == "" {
			created := cloneRecord(src)
			// External ordinals are not destination commit positions.
			if created.LatestFavoriteTombstone != "" {
				created.FavoriteRemovedSeq = s.Seq
			}
			next.Videos[srcID] = created
			addMedia(created)
			mapped[srcID] = srcID
			continue
		}
		old := next.Videos[target]
		merged, err := mergeRecords(old, src)
		if err != nil {
			return legacyConflict("the same historical revision ID has different content")
		}
		if old.Favorite != "" && src.FavoriteTombstones[old.Favorite] {
			merged.LatestFavoriteTombstone = old.Favorite
			merged.FavoriteRemovedSeq = s.Seq
		} else if old.LatestFavoriteTombstone != "" {
			merged.LatestFavoriteTombstone = old.LatestFavoriteTombstone
			merged.FavoriteRemovedSeq = old.FavoriteRemovedSeq
		} else {
			merged.LatestFavoriteTombstone = src.LatestFavoriteTombstone
			if src.LatestFavoriteTombstone != "" {
				merged.FavoriteRemovedSeq = s.Seq
			}
		}

		// Do not install an authority which cannot emit a complete v1 snapshot
		// after merging the two revision histories.
		if len(merged.Titles) > 128 || len(merged.Context) > 256 || len(merged.Sources) > 8 {
			return e("snapshot_history_limit", "merged legacy history exceeds the v1 snapshot limits")
		}
		removeMedia(old)
		next.Videos[target] = merged
		addMedia(merged)
		mapped[srcID] = target
		if err := addLegacyAlias(&next, srcID, target); err != nil {
			return err
		}
	}
	for _, alias := range sortedKeys(incoming.Aliases) {
		target := mapped[incoming.Resolve(alias)]
		if target == "" {
			return snapshotBad()
		}
		if err := addLegacyAlias(&next, alias, target); err != nil {
			return err
		}
	}
	if !next.validAliases() {
		return legacyConflict("the merged alias graph is not valid")
	}
	aliasCounts := map[string]int{}
	for alias := range next.Aliases {
		target := next.Resolve(alias)
		aliasCounts[target]++
		if aliasCounts[target] > 256 {
			return e("snapshot_history_limit", "merged aliases exceed the v1 video limit")
		}
	}
	*s = next
	return nil
}

func legacyConflict(detail string) error { return e("operation_conflict", detail) }

func stableLegacyLocators(r *Record) []string {
	var result []string
	for _, source := range r.sources() {
		if source.Kind != "direct_media" {
			continue
		}
		if locator, ok := normalizeURL(source.URL); ok {
			result = append(result, locator)
		}
	}
	return result
}

func sameLegacyRecordIdentity(a, b *Record) bool {
	// A seed revision is bound to the original canonical operation digest.
	// Sharing one on an already-colliding video ID establishes common
	// ancestry even when the now-visible metadata has diverged.
	for id, left := range a.Titles {
		if !strings.HasPrefix(id, "seed-") || !validDigest("sha256:"+strings.TrimPrefix(id, "seed-")) {
			continue
		}
		if right, ok := b.Titles[id]; ok && sameJSON(left, right) {
			return true
		}
	}
	ac, bc := *a, *b
	ac.ID, bc.ID = "", ""
	ac.FavoriteRemovedSeq, bc.FavoriteRemovedSeq = 0, 0
	return sameJSON(ac, bc)
}

func addLegacyAlias(s *State, alias, target string) error {
	if alias == target {
		return nil
	}
	if s.Videos[alias] != nil {
		return legacyConflict("an imported alias collides with a destination canonical ID")
	}
	if s.Aliases[alias] != "" {
		if s.Resolve(alias) == target {
			return nil
		}
		return legacyConflict("an imported alias points at a different destination video")
	}
	s.Aliases[alias] = target
	return nil
}
