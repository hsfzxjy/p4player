//go:build linux && cgo

package vps

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

const (
	replicaPullPath      = "/federation/v1/commits/pull"
	replicaOfferPath     = "/federation/v1/commits/offer"
	replicaRevokedPrefix = "replica_revoked:"
	replicaGrantPrefix   = "replica_device_grant:"
	replicaWorkLimit     = 12
	replicaPageLimit     = 200
	replicaByteTarget    = 524288
)

type replicaTask struct {
	tenant     string
	manifest   string
	writer     string
	checkpoint federation.Checkpoint
	outgoing   bool
}

type replicaQueue struct {
	mu      sync.Mutex
	active  map[string]struct{}
	waiting map[string]replicaTask
}

func (q *replicaQueue) enqueue(task replicaTask) (key, status string, start bool) {
	direction := "in"
	if task.outgoing {
		direction = "out"
	}
	key = direction + "\x00" + task.tenant
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.active == nil {
		q.active = map[string]struct{}{}
		q.waiting = map[string]replicaTask{}
	}
	if _, exists := q.active[key]; exists {
		if prior, ok := q.waiting[key]; !ok || prior.manifest != task.manifest || prior.outgoing || checkpointSeq(task.checkpoint) > checkpointSeq(prior.checkpoint) {
			q.waiting[key] = task
		}
		return key, "coalesced", false
	}
	if len(q.active) >= replicaWorkLimit {
		return key, "declined", false
	}
	q.active[key] = struct{}{}
	q.waiting[key] = task
	return key, "accepted", true
}
func (q *replicaQueue) take(key string) (replicaTask, bool) {
	q.mu.Lock()
	defer q.mu.Unlock()
	item, ok := q.waiting[key]
	if ok {
		delete(q.waiting, key)
		return item, true
	}
	delete(q.active, key)
	return replicaTask{}, false
}
func (q *replicaQueue) finish(key string) {
	q.mu.Lock()
	defer q.mu.Unlock()
	delete(q.active, key)
	delete(q.waiting, key)
}

func checkpointSeq(cp federation.Checkpoint) uint64 { v, _ := identity.Counter(cp.CommitSeq); return v }
func readCheckpoint(value any) (federation.Checkpoint, error) {
	var cp federation.Checkpoint
	if fields := obj(value); len(fields) != 2 {
		return cp, bad()
	}
	cp.CommitSeq = str(obj(value)["commit_seq"])
	cp.Digest = str(obj(value)["digest"])
	if !validReplicaCheckpoint(cp) {
		return cp, bad()
	}
	return cp, nil
}
func validReplicaCheckpoint(cp federation.Checkpoint) bool {
	if _, err := identity.Counter(cp.CommitSeq); err != nil {
		return false
	}
	hash, ok := strings.CutPrefix(cp.Digest, "sha256:")
	if !ok || len(hash) != 64 || hash != strings.ToLower(hash) {
		return false
	}
	_, err := hex.DecodeString(hash)
	return err == nil
}

// replicaPeer receives only already-authenticated peer traffic. Revalidate
// role, accepted manifest and fences in the same transaction as any read.
func (s *Server) replicaPeer(ctx context.Context, path string, f federation.State, sender string, b O) (any, error) {
	tenant := f.Active.Manifest.TenantID
	fs := fedStore{s, tenant}
	switch path {
	case replicaPullPath, "/commits/pull":
		after, through, limit, maxBytes, err := replicaPullParams(b)
		if err != nil {
			return nil, err
		}
		var out federation.CommitRange
		err = fs.View(ctx, func(ctx context.Context, state *federation.State) error {
			if err := state.CheckRead(f.ActiveID); err != nil {
				return err
			}
			if sender == f.NodeID {
				return federation.Forbidden
			}
			if _, ok := state.Active.Manifest.Member(sender); !ok {
				return federation.NotMember
			}
			if state.Covered == nil || *state.Covered != state.Tip {
				return federation.NotWriter
			}
			c := ctx.Value(txKey{}).(tenantTx).conn
			var journal []federation.CommitEntry
			if _, err := c.Read(journalRow, &journal); err != nil {
				return err
			}
			state.History = journal
			out, err = state.PullCommits(after, through, limit, maxBytes)
			if err == nil {
				err = checkLegacyImportRange(out.Entries, false)
			}
			if errors.Is(err, federation.ErrSnapshotRequired) {
				return failure{409, "cursor_reset_required"}
			}
			return err
		})
		return out, err
	case replicaOfferPath, "/commits/offer":
		if len(b) != 1 {
			return nil, bad()
		}
		wanted, err := readCheckpoint(b["checkpoint"])
		if err != nil {
			return nil, err
		}
		shouldQueue := false
		err = fs.Update(ctx, func(ctx context.Context, state *federation.State) error {
			if err := state.CheckRead(f.ActiveID); err != nil {
				return err
			}
			if state.Mode != federation.Replica || sender == f.NodeID || sender != state.Active.Manifest.WriterNodeID {
				return federation.Forbidden
			}
			if s.disableReplication || checkpointSeq(wanted) < checkpointSeq(state.Tip) {
				return nil
			}
			if wanted.CommitSeq == state.Tip.CommitSeq {
				if wanted != state.Tip {
					return federation.Untrusted
				}
				if state.Covered != nil && *state.Covered == state.Tip {
					var pending replicaAuthPending
					c := ctx.Value(txKey{}).(tenantTx).conn
					if _, err := c.Read(replicaAuthPendingRow, &pending); err != nil {
						return err
					}
					shouldQueue = pending.Manifest == f.ActiveID && len(pending.Changes) > 0
					return nil
				}
			}
			c := ctx.Value(txKey{}).(tenantTx).conn
			work := replicaTask{tenant, f.ActiveID, sender, wanted, false}
			var prior replicaPending
			if _, err := c.Read(replicaPendingRow, &prior); err != nil {
				return err
			}
			if prior.Manifest == work.manifest && checkpointSeq(prior.Target) > checkpointSeq(wanted) {
				return nil
			}
			if prior.Manifest == work.manifest && prior.Target.CommitSeq == wanted.CommitSeq && prior.Target != wanted {
				return federation.Untrusted
			}
			shouldQueue = true
			return c.Write(replicaPendingRow, replicaPending{work.manifest, work.writer, work.checkpoint})
		})
		if err != nil {
			return nil, err
		}
		status := "declined"
		if shouldQueue {
			status = s.enqueueReplication(replicaTask{tenant, f.ActiveID, sender, wanted, false})
		}
		return O{"status": status}, nil
	default:
		return nil, failure{404, "not_found"}
	}
}

func replicaPullParams(b O) (after federation.Checkpoint, through *federation.Checkpoint, limit, maxBytes int, err error) {
	for k := range b {
		if k != "after" && k != "through" && k != "limit" && k != "target_bytes" {
			err = bad()
			return
		}
	}
	after, err = readCheckpoint(b["after"])
	if err != nil {
		return
	}
	if raw, ok := b["through"]; ok {
		cp, e := readCheckpoint(raw)
		if e != nil {
			err = e
			return
		}
		through = &cp
	}
	limit, err = number(b, "limit", replicaPageLimit, replicaPageLimit)
	if err != nil {
		return
	}
	maxBytes, err = number(b, "target_bytes", replicaByteTarget, replicaByteTarget)
	return
}

// replicaJobPull allows only the named destination to prove a source prefix
// from the exact frozen writer and owner-approved transition cut.
func (s *Server) replicaJobPull(ctx context.Context, f federation.State, sender string, b O, job *federation.JobContext) (any, error) {
	if job == nil || sender != job.Plan.DestinationNodeID || sender == f.NodeID {
		return nil, federation.Forbidden
	}
	after, through, limit, maxBytes, err := replicaPullParams(b)
	if err != nil || through == nil {
		return nil, bad()
	}
	out := federation.CommitRange{}
	err = (fedStore{s, f.Active.Manifest.TenantID}).View(ctx, func(ctx context.Context, state *federation.State) error {
		j := state.Jobs[job.JobID]
		if state.Mode != federation.Frozen || j == nil || state.FrozenJob != job.JobID || j.Context.PlanDigest != job.PlanDigest || j.Freeze == nil || state.NodeID != j.Parent.Manifest.WriterNodeID || j.Freeze.Checkpoint != *through || state.Tip != *through {
			return federation.Locked
		}
		var journal []federation.CommitEntry
		if _, err := ctx.Value(txKey{}).(tenantTx).conn.Read(journalRow, &journal); err != nil {
			return err
		}
		state.History = journal
		out, err = state.PullCommits(after, through, limit, maxBytes)
		if err == nil {
			err = checkLegacyImportRange(out.Entries, true)
		}
		if errors.Is(err, federation.ErrSnapshotRequired) {
			return failure{409, "cursor_reset_required"}
		}
		return err
	})
	return out, err
}

const replicaPendingRow = "replica_pending"

type replicaPending struct {
	Manifest string
	Writer   string
	Target   federation.Checkpoint
}

func (s *Server) scheduleReplication(tenant string) {
	if !s.disableReplication {
		s.enqueueReplication(replicaTask{tenant: tenant, outgoing: true})
	}
}

func (s *Server) enqueueReplication(task replicaTask) string {
	key, status, start := s.replication.enqueue(task)
	if start {
		go func() {
			// Debounce requests so slow/disabled replicas do not delay responses.
			timer := time.NewTimer(40 * time.Millisecond)
			defer timer.Stop()
			<-timer.C
			ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
			defer cancel()
			for budget := 0; budget < 8 && ctx.Err() == nil; budget++ {
				job, ok := s.replication.take(key)
				if !ok {
					return
				}
				if job.outgoing {
					s.offerReplication(ctx, job.tenant)
				} else {
					s.pullReplica(ctx, job)
				}
			}
			s.replication.finish(key)
		}()
	}
	return status
}

func (s *Server) offerReplication(ctx context.Context, tenant string) {
	local, err := s.localState(ctx, tenant)
	if err != nil || local.CheckWrite(local.ActiveID, local.NodeID) != nil || !validReplicaCheckpoint(local.Tip) {
		return
	}
	for _, member := range local.Active.Manifest.Members {
		if member.NodeID == local.NodeID || ctx.Err() != nil {
			continue
		}
		if !s.replicaMayContact(ctx, tenant, local.ActiveID, local.Active.Manifest.WriterNodeID, federation.Active) {
			return
		}
		call, cancel := context.WithTimeout(ctx, 2*time.Second)
		var status struct {
			Features []string `json:"features"`
		}
		err = s.callPeer(call, member, "/federation/v1/status", local.Active, nil, O{}, &status)
		cancel()
		if err != nil {
			continue
		}
		enabled := false
		for _, feature := range status.Features {
			if feature == "commits_offer" {
				enabled = true
				break
			}
		}
		if !enabled || !s.replicaMayContact(ctx, tenant, local.ActiveID, local.Active.Manifest.WriterNodeID, federation.Active) {
			continue
		}
		call, cancel = context.WithTimeout(ctx, 2*time.Second)
		var response O
		_ = s.callPeer(call, member, replicaOfferPath, local.Active, nil, O{"checkpoint": checkpoint(local.Tip)}, &response)
		cancel()
	}
}

func (s *Server) replicaMayContact(ctx context.Context, tenant, manifest, writer, mode string) bool {
	state, err := s.localState(ctx, tenant)
	return err == nil && state.CheckRead(manifest) == nil && state.Mode == mode && state.Active.Manifest.WriterNodeID == writer
}

func (s *Server) pullReplica(ctx context.Context, job replicaTask) {
	for batch := 0; batch < 32 && ctx.Err() == nil; batch++ {
		state, err := s.localState(ctx, job.tenant)
		if err != nil || state.CheckRead(job.manifest) != nil || state.Mode != federation.Replica || state.Active.Manifest.WriterNodeID != job.writer {
			return
		}
		var saved replicaPending
		if err = (fedStore{s, job.tenant}).View(ctx, func(tx context.Context, _ *federation.State) error {
			_, err := tx.Value(txKey{}).(tenantTx).conn.Read(replicaPendingRow, &saved)
			return err
		}); err != nil {
			return
		}
		if saved.Manifest == job.manifest && saved.Writer == job.writer && checkpointSeq(saved.Target) > checkpointSeq(job.checkpoint) {
			job.checkpoint = saved.Target
		}
		if state.Tip == job.checkpoint && state.Covered != nil && *state.Covered == state.Tip {
			_ = s.flushReplicaAuth(ctx, job.tenant, state.Active.Manifest.LibraryID, job.manifest)
			s.clearReplicaWork(ctx, job)
			return
		}
		if checkpointSeq(state.Tip) > checkpointSeq(job.checkpoint) ||
			state.Tip.CommitSeq == job.checkpoint.CommitSeq && state.Tip != job.checkpoint {
			return
		}
		writer, ok := state.Active.Manifest.Member(job.writer)
		if !ok {
			return
		}
		if state.Covered == nil || *state.Covered != state.Tip {
			if s.installReplicaSnapshot(ctx, state, job, writer) == nil {
				s.clearReplicaWork(ctx, job)
			}
			return
		}
		call, cancel := context.WithTimeout(ctx, 3*time.Second)
		var reply federation.CommitRange
		err = s.callPeer(call, writer, replicaPullPath, state.Active, nil, O{"after": checkpoint(state.Tip), "through": checkpoint(job.checkpoint), "limit": replicaPageLimit, "target_bytes": replicaByteTarget}, &reply)
		cancel()
		if err != nil {
			var problem failure
			if errors.As(err, &problem) && problem.code == "cursor_reset_required" && s.installReplicaSnapshot(ctx, state, job, writer) == nil {
				s.clearReplicaWork(ctx, job)
			}
			return
		}
		if !validReplicaPullPage(state.Tip, job.checkpoint, reply) {
			return
		}
		if err = s.applyReplicaPage(ctx, job, state.Tip, reply.Entries); err != nil {
			// A certified marker must not be installed as an empty delta.
			if errors.Is(err, federation.ErrSnapshotRequired) && s.installReplicaSnapshot(ctx, state, job, writer) == nil {
				s.clearReplicaWork(ctx, job)
			}
			return
		}
		if !reply.HasMore {
			s.clearReplicaWork(ctx, job)
			return
		}
	}
}

func validReplicaPullPage(after, want federation.Checkpoint, reply federation.CommitRange) bool {
	if len(reply.Entries) == 0 || len(reply.Entries) > replicaPageLimit || !validReplicaCheckpoint(reply.Tip) || checkpointSeq(reply.Tip) < checkpointSeq(want) {
		return false
	}
	if reply.Tip.CommitSeq == want.CommitSeq && reply.Tip != want {
		return false
	}
	if reply.HasMore != (reply.LastCheckpoint != want) {
		return false
	}
	if checkpointSeq(reply.LastCheckpoint) > checkpointSeq(want) || reply.LastCheckpoint.CommitSeq == want.CommitSeq && reply.LastCheckpoint != want {
		return false
	}
	previous := after
	for _, entry := range reply.Entries {
		if entry.PreviousCheckpoint != previous || !validReplicaCheckpoint(entry.Checkpoint) ||
			checkpointSeq(entry.Checkpoint) <= checkpointSeq(previous) || checkpointSeq(entry.Checkpoint)-checkpointSeq(previous) != 1 {
			return false
		}
		previous = entry.Checkpoint
	}
	return previous == reply.LastCheckpoint
}

func (s *Server) clearReplicaWork(ctx context.Context, job replicaTask) {
	_ = (fedStore{s, job.tenant}).Update(ctx, func(ctx context.Context, state *federation.State) error {
		if state.CheckRead(job.manifest) != nil || state.Mode != federation.Replica || state.Tip != job.checkpoint {
			return nil
		}
		c := ctx.Value(txKey{}).(tenantTx).conn
		var v replicaPending
		if _, err := c.Read(replicaPendingRow, &v); err != nil {
			return err
		}
		if v.Manifest == job.manifest && v.Target == job.checkpoint {
			return c.Write(replicaPendingRow, replicaPending{})
		}
		return nil
	})
}

func (s *Server) applyReplicaPage(ctx context.Context, job replicaTask, after federation.Checkpoint, entries []federation.CommitEntry) error {
	var library string
	err := (fedStore{s, job.tenant}).Update(ctx, func(ctx context.Context, state *federation.State) error {
		if err := state.CheckRead(job.manifest); err != nil {
			return err
		}
		if state.Mode != federation.Replica || state.Covered == nil || *state.Covered != after || state.Tip != after || state.Active.Manifest.WriterNodeID != job.writer {
			return federation.Conflict
		}
		c := ctx.Value(txKey{}).(tenantTx).conn
		var cat catalog.State
		ok, err := c.Read(catRow, &cat)
		if err != nil {
			return err
		}
		if !ok || cat.CertifiedDigest != after.Digest || cat.Seq != checkpointSeq(after) {
			return federation.Untrusted
		}
		var journal []O
		if _, err = c.Read(journalRow, &journal); err != nil {
			return err
		}
		library = state.Active.Manifest.LibraryID
		var pending replicaAuthPending
		if _, err = c.Read(replicaAuthPendingRow, &pending); err != nil {
			return err
		}
		if pending.Manifest != job.manifest || pending.Changes == nil {
			pending = replicaAuthPending{Manifest: job.manifest, Changes: map[string]identity.DeviceChange{}}
		}
		changed := map[string]bool{}
		for _, entry := range entries {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			mf, ok := state.ManifestForEpoch(entry.Epoch)
			if !ok || entry.PreviousCheckpoint != state.Tip {
				return federation.Untrusted
			}
			if err = federation.VerifyCommit(mf, entry); err != nil {
				return err
			}
			changes, err := applyReplicaDeviceChanges(c, entry, pending.Changes)
			if err != nil {
				return err
			}
			var receipt *catalog.Receipt
			if string(entry.Receipt) != "null" && len(entry.Receipt) > 0 {
				receipt = &catalog.Receipt{}
				if err := json.Unmarshal(entry.Receipt, receipt); err != nil {
					return federation.Untrusted
				}
			}
			var device, digest string
			if entry.DeviceID != nil {
				device = *entry.DeviceID
			}
			if entry.OperationDigest != nil {
				digest = *entry.OperationDigest
			}
			if err = cat.ApplyReplicatedCommit(checkpointSeq(entry.Checkpoint), device, digest, entry.Checkpoint.Digest, receipt, changes); err != nil {
				return err
			}
			record, err := wire(entry)
			if err != nil {
				return err
			}
			journal = append(journal, record)
			state.Tip = entry.Checkpoint
			for _, ch := range changes {
				if ch.Video != nil {
					changed[ch.Video.VideoID] = true
				}
				for _, id := range []string{ch.Alias, ch.Target, ch.VideoID} {
					if id != "" {
						changed[id] = true
					}
				}
			}
		}
		ids := make([]string, 0, len(changed))
		for id := range changed {
			ids = append(ids, id)
		}
		sort.Strings(ids)
		if len(ids) > 0 {
			if err = replaceIndex(c, &cat, ids); err != nil {
				return err
			}
		}
		if err = c.Write(catRow, &cat); err != nil {
			return err
		}
		if err = c.Write(journalRow, journal); err != nil {
			return err
		}
		tip := state.Tip
		if len(pending.Changes) > 0 {
			pending.Seq = tip.CommitSeq
			if err = c.Write(replicaAuthPendingRow, pending); err != nil {
				return err
			}
		}
		state.Covered = &tip
		return nil
	})
	if err != nil {
		return err
	}
	// A persisted, unapplied authorization handoff is safe: an unknown new
	// device is denied; received revocations already fence catalog searches
	// at the tenant transaction regardless of control-plane timing.
	_ = s.flushReplicaAuth(ctx, job.tenant, library, job.manifest)
	return nil
}

const replicaAuthPendingRow = "replica_auth_pending"

type replicaAuthPending struct {
	Manifest string
	Seq      string
	Changes  map[string]identity.DeviceChange
}

func (s *Server) flushReplicaAuth(ctx context.Context, tenant, library, manifest string) error {
	var p replicaAuthPending
	fs := fedStore{s, tenant}
	if err := fs.View(ctx, func(tx context.Context, f *federation.State) error {
		if f.ActiveID != manifest {
			return federation.Stale
		}
		_, err := tx.Value(txKey{}).(tenantTx).conn.Read(replicaAuthPendingRow, &p)
		return err
	}); err != nil {
		return err
	}
	if p.Manifest != manifest || len(p.Changes) == 0 {
		return nil
	}
	ids := make([]string, 0, len(p.Changes))
	for id := range p.Changes {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	changes := make([]identity.DeviceChange, 0, len(ids))
	for _, id := range ids {
		changes = append(changes, p.Changes[id])
	}
	if err := s.identity.InstallDeviceChanges(ctx, tenant, library, manifest, changes); err != nil {
		return err
	}
	return fs.Update(ctx, func(tx context.Context, f *federation.State) error {
		if f.ActiveID != manifest {
			return federation.Stale
		}
		c := tx.Value(txKey{}).(tenantTx).conn
		var latest replicaAuthPending
		if _, err := c.Read(replicaAuthPendingRow, &latest); err != nil {
			return err
		}
		if latest.Manifest == manifest && latest.Seq == p.Seq {
			return c.Write(replicaAuthPendingRow, replicaAuthPending{})
		}
		return nil
	})
}

// Ordinary catch-up fetches a certified full projection across an offline
// import. Job-scoped pulls retain the same signed entry as a chain edge.
func checkLegacyImportRange(entries []federation.CommitEntry, transition bool) error {
	found := false
	for _, entry := range entries {
		has, err := legacyImportEntry(entry)
		if err != nil {
			return err
		}
		found = found || has
	}
	if found && !transition {
		return federation.ErrSnapshotRequired
	}
	return nil
}

func legacyImportEntry(entry federation.CommitEntry) (bool, error) {
	for _, raw := range entry.Changes {
		var kind struct {
			Kind string `json:"kind"`
		}
		if err := json.Unmarshal(raw, &kind); err != nil {
			return false, federation.Untrusted
		}
		if kind.Kind != legacyImportKind {
			continue
		}
		fields, err := identity.DecodeObject(raw)
		if err != nil {
			return false, federation.Untrusted
		}
		return true, validateLegacyImportMarker(entry, fields)
	}
	return false, nil
}

func validateLegacyImportMarker(entry federation.CommitEntry, fields O) error {
	if len(entry.Changes) != 1 || len(fields) != 7 || str(fields["commit_seq"]) != entry.Checkpoint.CommitSeq ||
		entry.DeviceID != nil || entry.OperationDigest != nil || string(entry.Receipt) != "null" ||
		!legacyUUID.MatchString(str(fields["import_id"])) ||
		!legacyUUID.MatchString(str(fields["source_library_id"])) ||
		!digestPattern.MatchString(str(fields["source_manifest_id"])) ||
		!digestPattern.MatchString(str(fields["bundle_digest"])) {
		return federation.Untrusted
	}
	if _, err := readCheckpoint(fields["source_checkpoint"]); err != nil {
		return federation.Untrusted
	}
	return nil
}

func applyReplicaDeviceChanges(c *storage.Conn, entry federation.CommitEntry, pending map[string]identity.DeviceChange) ([]catalog.Change, error) {
	changes := make([]catalog.Change, 0, len(entry.Changes))
	for _, raw := range entry.Changes {
		fields, err := identity.DecodeObject(raw)
		if err != nil || str(fields["commit_seq"]) != entry.Checkpoint.CommitSeq {
			return nil, federation.Untrusted
		}
		switch str(fields["kind"]) {
		case legacyImportKind:
			if err := validateLegacyImportMarker(entry, fields); err != nil {
				return nil, err
			}
			return nil, federation.ErrSnapshotRequired
		case "device.revoke":
			dev := str(fields["device_id"])
			if len(fields) != 3 || dev == "" || len(dev) > 128 || strings.IndexByte(dev, 0) >= 0 {
				return nil, federation.Untrusted
			}
			if err = c.Write(replicaRevokedPrefix+dev, true); err != nil {
				return nil, err
			}
			delta := pending[dev]
			delta.DeviceID = dev
			delta.Revoked = true
			pending[dev] = delta
		case "device.grant":
			grant := obj(fields["grant"])
			dev := str(grant["device_id"])
			revoke, ok := grant["revoked"].(bool)
			if len(fields) != 3 || len(grant) != 4 || dev == "" || len(dev) > 128 || strings.IndexByte(dev, 0) >= 0 || !ok {
				return nil, federation.Untrusted
			}
			if _, err := identity.Decode64(str(grant["public_key"]), 32); err != nil {
				return nil, federation.Untrusted
			}
			if scopes := arr(grant["scopes"]); len(scopes) < 1 || len(scopes) > 32 {
				return nil, federation.Untrusted
			} else {
				seen := map[string]bool{}
				for _, v := range scopes {
					scope := str(v)
					if scope == "" || len(scope) > 128 || seen[scope] {
						return nil, federation.Untrusted
					}
					seen[scope] = true
				}
			}
			if err = c.Write(replicaGrantPrefix+dev, grant); err != nil {
				return nil, err
			}
			scopes := make([]string, 0, len(arr(grant["scopes"])))
			for _, raw := range arr(grant["scopes"]) {
				scopes = append(scopes, str(raw))
			}
			old := pending[dev]
			pub := str(grant["public_key"])
			if old.PublicKey != "" && old.PublicKey != pub {
				return nil, federation.Untrusted
			}
			pending[dev] = identity.DeviceChange{DeviceID: dev, PublicKey: pub, Scopes: scopes, Revoked: revoke || old.Revoked}
			if revoke {
				if err = c.Write(replicaRevokedPrefix+dev, true); err != nil {
					return nil, err
				}
			}
		default:
			var change catalog.Change
			if err = json.Unmarshal(raw, &change); err != nil {
				return nil, federation.Untrusted
			}
			changes = append(changes, change)
		}
	}
	return changes, nil
}

func replicaRevoked(c *storage.Conn, device string) (bool, error) {
	var revoked bool
	_, err := c.Read(replicaRevokedPrefix+device, &revoked)
	return revoked, err
}

// installReplicaSnapshot handles an unavailable certified journal prefix. The
// snapshot must come from the accepted writer and cover the exact offered
// checkpoint; install is conditional on the local view not racing ahead.
func (s *Server) installReplicaSnapshot(ctx context.Context, before federation.State, job replicaTask, writer federation.Member) error {
	var desc federation.SnapshotDescriptor
	if err := s.callPeer(ctx, writer, snapshotManifestRoute, before.Active, nil, O{"checkpoint": checkpoint(job.checkpoint)}, &desc); err != nil {
		return err
	}
	if desc.SourceNodeID != writer.NodeID || desc.Checkpoint != job.checkpoint {
		return federation.Untrusted
	}
	if err := federation.VerifyDescriptor(before.Active.Manifest, desc); err != nil {
		return err
	}
	chunks := make([][]byte, 0, len(desc.Chunks))
	for _, chunk := range desc.Chunks {
		if !s.replicaMayContact(ctx, job.tenant, job.manifest, job.writer, federation.Replica) {
			return federation.Stale
		}
		body := O{"snapshot_id": desc.ID, "chunk_digest": chunk.Digest, "offset": 0, "length": chunk.Length}
		raw, err := s.exchangePeer(ctx, writer, snapshotChunkRoute, before.Active, nil, body)
		if err != nil {
			return err
		}
		if len(raw) != chunk.Length || identity.HashRaw(raw) != chunk.Digest {
			return federation.Untrusted
		}
		chunks = append(chunks, raw)
	}
	records, err := federation.VerifySnapshot(before.Active.Manifest, desc, chunks)
	if err != nil {
		return err
	}
	bundle, err := federation.MaterializeSnapshot(records, job.checkpoint, before.Active.Manifest)
	if err != nil {
		return err
	}
	charterDigest := ""
	for _, lineage := range bundle.Lineage {
		m := lineage.Federation.Manifest
		if m.TenantID != before.Active.Manifest.TenantID || m.LibraryID != before.Active.Manifest.LibraryID {
			return federation.Untrusted
		}
		d, err := identity.Digest("charter-id", lineage.Charter)
		if err != nil || charterDigest != "" && d != charterDigest {
			return federation.Untrusted
		}
		charterDigest = d
	}
	if charterDigest == "" {
		return federation.Untrusted
	}
	err = (fedStore{s, job.tenant}).Update(ctx, func(ctx context.Context, state *federation.State) error {
		if err := state.CheckRead(job.manifest); err != nil {
			return err
		}
		if state.Mode != federation.Replica || state.Tip != before.Tip || state.Active.Manifest.WriterNodeID != job.writer {
			return federation.Conflict
		}
		if bundle.Catalog.Seq != checkpointSeq(job.checkpoint) || bundle.Catalog.CertifiedDigest != job.checkpoint.Digest {
			return federation.Untrusted
		}
		c := ctx.Value(txKey{}).(tenantTx).conn
		if err = replaceIndex(c, &bundle.Catalog, nil); err != nil {
			return err
		}
		if err = c.Write(catRow, &bundle.Catalog); err != nil {
			return err
		}
		if err = c.Write(journalRow, bundle.Journal); err != nil {
			return err
		}
		key := replicaCoverageBaseRow
		if err = c.Write(key, job.checkpoint); err != nil {
			return err
		}
		for id, dev := range bundle.Devices {
			if dev.Revoked {
				if err = c.Write(replicaRevokedPrefix+id, true); err != nil {
					return err
				}
			}
		}
		if err = c.Write(snapshotIdentityRow, stagedIdentityRecord{ManifestID: job.manifest, CharterDigest: charterDigest, Devices: bundle.Devices}); err != nil {
			return err
		}
		state.Tip = job.checkpoint
		head := state.Tip
		state.Covered = &head
		return nil
	})
	if err != nil {
		return err
	}
	// The durable identity-install marker is replayable in case of a failure
	// here; do not acquire the control lock inside the tenant transaction.
	return s.refreshSnapshotIdentity(ctx, job.tenant, before.Active.Manifest.LibraryID)
}

const replicaCoverageBaseRow = "replica_coverage_base"
