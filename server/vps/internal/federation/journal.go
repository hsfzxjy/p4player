package federation

import (
	"context"
	"encoding/json"
	"errors"
	"math"
	"strconv"

	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

var ErrSnapshotRequired = errors.New("requested checkpoint requires a verified snapshot")

type CommitEntry struct {
	Epoch              string            `json:"epoch"`
	PreviousCheckpoint Checkpoint        `json:"previous_checkpoint"`
	Checkpoint         Checkpoint        `json:"checkpoint"`
	Changes            []json.RawMessage `json:"changes"`
	DeviceID           *string           `json:"device_id"`
	OperationDigest    *string           `json:"operation_digest"`
	Receipt            json.RawMessage   `json:"receipt"`
	Proof              NodeSignature     `json:"proof"`
}

type CommitRange struct {
	Entries        []CommitEntry `json:"entries"`
	LastCheckpoint Checkpoint    `json:"last_checkpoint"`
	Tip            Checkpoint    `json:"tip"`
	HasMore        bool          `json:"has_more"`
}

// MakeCommit runs in the caller's mutation transaction. It uses the active
// writer's key and updates coverage only with the durable signed journal.
func (e *Engine) MakeCommit(ctx context.Context, state *State, manifestID string, seq uint64, device, operationDigest *string, receipt json.RawMessage, changes []json.RawMessage) (CommitEntry, error) {
	if err := state.CheckWrite(manifestID, state.NodeID); err != nil {
		return CommitEntry{}, err
	}
	old, ok := sequence(state.Tip.CommitSeq)
	if !ok || old == math.MaxUint64 || seq != old+1 || !validCheckpoint(state.Tip) || len(changes) > 256 {
		return CommitEntry{}, Invalid
	}
	if changes == nil {
		changes = []json.RawMessage{}
	}
	entry := CommitEntry{Epoch: state.Active.Manifest.Epoch, PreviousCheckpoint: state.Tip,
		Checkpoint: Checkpoint{CommitSeq: strconv.FormatUint(seq, 10)}, Changes: changes,
		DeviceID: device, OperationDigest: operationDigest, Receipt: receipt}
	scope := scopeManifest(state.Active.Manifest, manifestID)
	digest, err := checkpointDigest(scope, entry)
	if err != nil {
		return CommitEntry{}, err
	}
	entry.Checkpoint.Digest = digest
	val, err := unsigned(entry, "proof")
	if err != nil {
		return CommitEntry{}, err
	}
	if e.SignNode == nil {
		return CommitEntry{}, Untrusted
	}
	entry.Proof.NodeID = state.NodeID
	entry.Proof.Signature, err = e.SignNode(ctx, state.NodeID, "commit-entry", scope, val)
	if err != nil {
		return CommitEntry{}, err
	}
	if err = VerifyCommit(state.Active.Manifest, entry); err != nil {
		return CommitEntry{}, err
	}
	state.History = append(state.History, entry)
	state.Tip = entry.Checkpoint
	head := entry.Checkpoint
	state.Covered = &head
	return entry, nil
}

func checkpointDigest(scope map[string]any, entry CommitEntry) (string, error) {
	v, err := unsigned(entry, "proof")
	if err != nil {
		return "", err
	}
	v["checkpoint"] = map[string]any{"commit_seq": entry.Checkpoint.CommitSeq}
	return identity.Digest("checkpoint", map[string]any{"scope": scope, "entry": v})
}

func VerifyCommit(m Manifest, entry CommitEntry) error {
	if entry.Epoch != m.Epoch || !validCheckpoint(entry.PreviousCheckpoint) || !validCheckpoint(entry.Checkpoint) ||
		entry.Proof.NodeID != m.WriterNodeID || entry.Changes == nil || len(entry.Changes) > 256 {
		return Untrusted
	}
	from, _ := sequence(entry.PreviousCheckpoint.CommitSeq)
	to, _ := sequence(entry.Checkpoint.CommitSeq)
	if from == math.MaxUint64 || to != from+1 {
		return Untrusted
	}
	writer, ok := m.Member(m.WriterNodeID)
	if !ok {
		return Untrusted
	}
	key, err := identity.Decode64(writer.Key, 32)
	if err != nil {
		return Untrusted
	}
	manifestID, err := DigestManifest(m)
	if err != nil {
		return err
	}
	scope := scopeManifest(m, manifestID)
	want, err := checkpointDigest(scope, entry)
	if err != nil || want != entry.Checkpoint.Digest {
		return Untrusted
	}
	val, err := unsigned(entry, "proof")
	if err != nil {
		return err
	}
	if !identity.Verify("commit-entry", key, entry.Proof.Signature, scope, nodeSigner(writer.NodeID), val) {
		return Untrusted
	}
	return nil
}

func (s *State) ManifestForEpoch(epoch string) (Manifest, bool) {
	if s.Active.Manifest.Epoch == epoch {
		return s.Active.Manifest, true
	}
	for _, f := range s.Historical {
		if f.Manifest.Epoch == epoch {
			return f.Manifest, true
		}
	}
	for _, j := range s.Jobs {
		if j.Parent.Manifest.Epoch == epoch {
			return j.Parent.Manifest, true
		}
	}
	return Manifest{}, false
}

func (s *State) PullCommits(after Checkpoint, through *Checkpoint, limit, maxBytes int) (CommitRange, error) {
	out := CommitRange{Entries: []CommitEntry{}, LastCheckpoint: after, Tip: s.Tip}
	if !validCheckpoint(after) || !validCheckpoint(s.Tip) || limit < 1 || limit > 200 || maxBytes < 1 || maxBytes > 524288 {
		return out, Invalid
	}
	end := s.Tip
	if through != nil {
		if !validCheckpoint(*through) {
			return out, Invalid
		}
		end = *through
		if end != s.Tip && end != after {
			ok := false
			for _, entry := range s.History {
				if entry.Checkpoint == end {
					ok = true
					break
				}
			}
			if !ok {
				return out, ErrSnapshotRequired
			}
		}
	}
	seq, _ := sequence(after.CommitSeq)
	endSeq, _ := sequence(end.CommitSeq)
	if seq > endSeq {
		return out, Stale
	}
	if after == end {
		return out, nil
	}
	i := -1
	for k, entry := range s.History {
		if entry.PreviousCheckpoint == after {
			i = k
			break
		}
	}
	if i < 0 {
		return out, ErrSnapshotRequired
	}
	n := 0
	for ; i < len(s.History); i++ {
		entry := s.History[i]
		if entry.PreviousCheckpoint != out.LastCheckpoint {
			return out, ErrSnapshotRequired
		}
		b, err := json.Marshal(entry)
		if err != nil {
			return out, err
		}
		if n+len(b) > maxBytes || len(out.Entries) == limit {
			if len(out.Entries) == 0 {
				return out, ErrSnapshotRequired
			}
			break
		}
		out.Entries = append(out.Entries, entry)
		n += len(b)
		out.LastCheckpoint = entry.Checkpoint
		if out.LastCheckpoint == end {
			break
		}
	}
	out.HasMore = out.LastCheckpoint != end
	return out, nil
}

// ApplyCommits validates every edge before committing the replica projection.
// apply runs in the same SQLite transaction as the new coverage marker.
func (e *Engine) ApplyCommits(ctx context.Context, manifestID string, entries []CommitEntry, apply func(context.Context, CommitEntry) error) error {
	if apply == nil || len(entries) > 200 {
		return Invalid
	}
	return e.Store.Update(ctx, func(tx context.Context, s *State) error {
		if err := s.CheckRead(manifestID); err != nil {
			return err
		}
		if s.Mode != Replica {
			return Forbidden
		}
		if s.Covered == nil || *s.Covered != s.Tip {
			return ErrSnapshotRequired
		}
		for _, entry := range entries {
			if entry.PreviousCheckpoint != s.Tip {
				return Untrusted
			}
			m, ok := s.ManifestForEpoch(entry.Epoch)
			if !ok {
				return Untrusted
			}
			if err := VerifyCommit(m, entry); err != nil {
				return err
			}
			if err := apply(tx, entry); err != nil {
				return err
			}
			s.History = append(s.History, entry)
			s.Tip = entry.Checkpoint
		}
		tip := s.Tip
		s.Covered = &tip
		return nil
	})
}
