package federation

import (
	"context"
	"crypto/subtle"
	"encoding/json"

	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

func (s *State) CheckRead(manifestID string) error {
	if s.Mode == Frozen || s.FrozenJob != "" {
		return Locked
	}
	if s.Mode == Retired || s.Mode == Pending {
		return NotMember
	}
	if manifestID != s.ActiveID {
		return Stale
	}
	if (s.Mode != Active && s.Mode != Replica) || s.ActiveID == "" {
		return NotMember
	}
	if _, ok := s.Active.Manifest.Member(s.NodeID); !ok {
		return NotMember
	}
	return nil
}

// CheckWrite must run inside the same transaction as a mutation commit.
func (s *State) CheckWrite(manifestID, nodeID string) error {
	if err := s.CheckRead(manifestID); err != nil {
		return err
	}
	if s.Mode != Active || s.Active.Manifest.WriterNodeID != nodeID || s.NodeID != nodeID {
		return NotWriter
	}
	return nil
}

func (s *State) initJobs() {
	if s.Jobs == nil {
		s.Jobs = map[string]*Job{}
	}
	if s.RetirementFences == nil {
		s.RetirementFences = map[string]string{}
	}
}

func (s *State) current(ctx context.Context, e *Engine, parent Federation, c JobContext) (*Job, error) {
	s.initJobs()
	existing := s.Jobs[c.JobID]
	if existing != nil {
		if existing.Context.PlanDigest != c.PlanDigest || !sameWire(existing.Context, c) {
			return nil, Conflict
		}
		return existing, nil
	}
	if (s.FrozenJob != "" && s.FrozenJob != c.JobID) || (s.ReservedJob != "" && s.ReservedJob != c.JobID) {
		return nil, Locked
	}
	if s.Mode == Retired || s.RetirementFences[c.Plan.ParentManifestID] != "" {
		return nil, NotMember
	}
	parentID, err := DigestManifest(parent.Manifest)
	if err != nil {
		return nil, Invalid
	}
	if s.ActiveID != "" && s.ActiveID != parentID {
		return nil, Stale
	}
	if s.ActiveID != "" && !sameWire(s.Active.OwnerManifest, parent.OwnerManifest) {
		return nil, Untrusted
	}
	if s.ActiveID == "" && s.Mode != Pending {
		return nil, NotMember
	}
	if err = e.verifyPlan(ctx, s, parent, c); err != nil {
		return nil, err
	}
	j := &Job{Context: c, Parent: parent, Phase: "planned", PreviousMode: s.Mode}
	s.Jobs[c.JobID] = j
	return j, nil
}

func (e *Engine) Start(ctx context.Context, parent Federation, plan Plan) (JobStatus, error) {
	c, err := ParseJob(plan)
	if err != nil {
		return JobStatus{}, err
	}
	var result JobStatus
	err = e.Store.Update(ctx, func(tx context.Context, s *State) error {
		if s.NodeID != plan.CoordinatorNodeID {
			return NotWriter
		}
		j, err := s.current(tx, e, parent, c)
		if err != nil {
			return err
		}
		if j.Decision == nil {
			s.ReservedJob = c.JobID
		}
		result = jobStatus(j)
		return nil
	})
	return result, err
}

// Prepare persists the local cut ordered against all library writes/reads.
// The caller has already authenticated sender and the parent's activation proof.
func (e *Engine) Prepare(ctx context.Context, parent Federation, c JobContext, sender string) (FreezeReceipt, error) {
	var out FreezeReceipt
	err := e.Store.Update(ctx, func(tx context.Context, s *State) error {
		if sender != c.Plan.CoordinatorNodeID {
			return Forbidden
		}
		j, err := s.current(tx, e, parent, c)
		if err != nil {
			return err
		}
		if j.Decision != nil && j.Decision.Decision == "abort" {
			return Conflict
		}
		if j.Freeze != nil {
			out = *j.Freeze
			return nil
		}
		if s.FrozenJob != "" || s.Mode == Retired || s.Mode == Frozen {
			return Locked
		}
		if !validCheckpoint(s.Tip) {
			return Untrusted
		}
		r := FreezeReceipt{PlanDigest: c.PlanDigest, Checkpoint: s.Tip, Scope: "library"}
		r.Proof, err = e.sign(tx, s, j, "freeze", r)
		if err != nil {
			return err
		}
		j.Freeze = &r
		j.PreviousMode = s.Mode
		j.Phase = "freezing"
		s.ReservedJob = c.JobID
		s.FrozenJob = c.JobID
		s.Mode = Frozen
		out = r
		return nil
	})
	return out, err
}

// StageDigest authenticates the independently verified durable bundle used by
// the staging adapter. The payload is canonical JSON, not a database file.
func StageDigest(tip Checkpoint, payload json.RawMessage) (string, error) {
	if !json.Valid(payload) || !validCheckpoint(tip) {
		return "", Invalid
	}
	return identity.Digest("staged-data", map[string]any{"checkpoint": map[string]any{"commit_seq": tip.CommitSeq, "digest": tip.Digest}, "payload_digest": identity.HashRaw(payload)})
}

func (e *Engine) StageDestination(ctx context.Context, c JobContext, cuts []FreezeReceipt, tip Checkpoint, payload json.RawMessage) (StagingReceipt, error) {
	var out StagingReceipt
	err := e.Store.Update(ctx, func(tx context.Context, s *State) error {
		j := s.Jobs[c.JobID]
		if j == nil || !sameWire(j.Context, c) {
			return Stale
		}
		if s.NodeID != c.Plan.DestinationNodeID {
			return Forbidden
		}
		digest, err := StageDigest(tip, payload)
		if err != nil {
			return Invalid
		}
		if j.Stage != nil {
			if j.Stage.StagedDigest != digest {
				return Conflict
			}
			out = *j.Stage
			return nil
		}
		if s.FrozenJob != c.JobID || j.Freeze == nil || j.Decision != nil {
			return Locked
		}
		if err = verifyCuts(j, cuts); err != nil {
			return err
		}
		if !validCheckpoint(tip) || !containsLocalCut(j, cuts) {
			return Untrusted
		}
		nextSeq, _ := sequence(tip.CommitSeq)
		for _, cut := range cuts {
			if cut.Proof.NodeID != j.Parent.Manifest.WriterNodeID {
				continue
			}
			seq, _ := sequence(cut.Checkpoint.CommitSeq)
			if nextSeq < seq || nextSeq == seq && tip != cut.Checkpoint {
				return Untrusted
			}
		}
		r := StagingReceipt{PlanDigest: c.PlanDigest, StagedDigest: digest, CoveredCuts: cuts}
		r.Proof, err = e.sign(tx, s, j, "stage", r)
		if err != nil {
			return err
		}
		j.Stage = &r
		j.StagedTip = &tip
		j.StagedData = append(json.RawMessage(nil), payload...)
		j.Phase = "staging"
		out = r
		return nil
	})
	return out, err
}

func containsLocalCut(j *Job, cuts []FreezeReceipt) bool {
	for _, r := range cuts {
		if j.Freeze != nil && r == *j.Freeze {
			return true
		}
	}
	return false
}

// RecordStage is the coordinator's authenticated staged notification.
func (e *Engine) RecordStage(ctx context.Context, c JobContext, r StagingReceipt, sender string) error {
	return e.Store.Update(ctx, func(_ context.Context, s *State) error {
		j := s.Jobs[c.JobID]
		if j == nil || !sameWire(j.Context, c) {
			return Stale
		}
		if s.NodeID != c.Plan.CoordinatorNodeID || sender != c.Plan.DestinationNodeID {
			return Forbidden
		}
		if err := validateStage(j, r); err != nil {
			return err
		}
		if j.Stage != nil {
			if !sameWire(*j.Stage, r) {
				return Conflict
			}
			return nil
		}
		if j.Decision != nil || j.Freeze == nil || !containsLocalCut(j, r.CoveredCuts) {
			return Locked
		}
		j.Stage = &r
		j.Phase = "staging"
		return nil
	})
}

// Decide persists exactly one decision before it can be sent. COMMIT derives
// its complete freeze evidence from the verified destination stage.
func (e *Engine) Decide(ctx context.Context, jobID, decision string) (Decision, error) {
	var out Decision
	err := e.Store.Update(ctx, func(tx context.Context, s *State) error {
		j := s.Jobs[jobID]
		if j == nil {
			return Stale
		}
		var err error
		out, err = e.decideLocked(tx, s, j, decision)
		return err
	})
	return out, err
}

func (e *Engine) decideLocked(tx context.Context, s *State, j *Job, decision string) (Decision, error) {
	if s.NodeID != j.Context.Plan.CoordinatorNodeID {
		return Decision{}, Forbidden
	}
	if j.Decision != nil {
		if j.Decision.Decision != decision {
			return Decision{}, Conflict
		}
		return *j.Decision, nil
	}
	d := Decision{PlanDigest: j.Context.PlanDigest, Decision: decision}
	switch decision {
	case "commit":
		if j.Stage == nil || s.FrozenJob != j.Context.JobID {
			return Decision{}, Locked
		}
		d.FreezeReceipts = j.Stage.CoveredCuts
		d.StagingReceipt = j.Stage
	case "abort":
	default:
		return Decision{}, Invalid
	}
	var err error
	d.Proof, err = e.sign(tx, s, j, "decision", d)
	if err != nil {
		return Decision{}, err
	}
	if err = checkDecision(j, d); err != nil {
		return Decision{}, err
	}
	j.Decision = &d
	j.Phase = "decided"
	return d, nil
}

// ApplyDecision installs activation/fencing and writes the ack atomically.
func (e *Engine) ApplyDecision(ctx context.Context, parent Federation, c JobContext, d Decision, sender string) (DecisionAck, error) {
	var out DecisionAck
	err := e.Store.Update(ctx, func(tx context.Context, s *State) error {
		if sender != c.Plan.CoordinatorNodeID {
			return Forbidden
		}
		j, err := s.current(tx, e, parent, c)
		if err != nil {
			return err
		}
		if err = checkDecision(j, d); err != nil {
			return err
		}
		if j.Decision != nil && !sameWire(*j.Decision, d) {
			return Conflict
		}
		if j.LocalAck != nil {
			out = *j.LocalAck
			return nil
		}
		if d.Decision == "abort" {
			if s.FrozenJob == c.JobID {
				s.Mode = j.PreviousMode
				s.FrozenJob = ""
			}
			if s.ReservedJob == c.JobID {
				s.ReservedJob = ""
			}
			j.StagedData = nil
			j.StagedTip = nil
			j.Phase = "aborted"
		} else {
			if s.FrozenJob != c.JobID || !containsLocalCut(j, d.FreezeReceipts) {
				return Locked
			}
			nm := c.Plan.Successor.Manifest
			id, err := DigestManifest(nm)
			if err != nil {
				return err
			}
			_, survives := nm.Member(s.NodeID)
			if survives && (s.NodeID == c.Plan.DestinationNodeID || s.NodeID == nm.WriterNodeID) {
				if e.Install == nil {
					return Locked
				}
				if s.NodeID == c.Plan.DestinationNodeID {
					if j.StagedTip == nil || len(j.StagedData) == 0 {
						return Locked
					}
					h, err := StageDigest(*j.StagedTip, j.StagedData)
					want := d.StagingReceipt.StagedDigest
					if err != nil || subtle.ConstantTimeCompare([]byte(h), []byte(want)) != 1 {
						return Untrusted
					}
				}
				if err = e.Install(tx, s, j, d); err != nil {
					return err
				}
			}
			activation, err := json.Marshal(map[string]any{"kind": "successor", "plan": c.Plan, "decision": d})
			if err != nil {
				return err
			}
			s.Active = Federation{OwnerManifest: c.Plan.Successor, ActivationProof: activation}
			s.ActiveID = id
			if !survives {
				s.Mode = Retired
				s.RetirementFences[c.Plan.ParentManifestID] = id
				s.FrozenJob = ""
			} else if c.Plan.Kind != "absorb" {
				s.Mode = liveMode(s.NodeID, nm)
				s.FrozenJob = ""
			}
			j.Phase = "releasing"
		}
		ack := DecisionAck{PlanDigest: c.PlanDigest, Decision: d.Decision}
		ack.Proof, err = e.sign(tx, s, j, "decision-ack", ack)
		if err != nil {
			return err
		}
		j.LocalAck = &ack
		j.Decision = &d
		out = ack
		return nil
	})
	return out, err
}

func liveMode(node string, m Manifest) string {
	if node == m.WriterNodeID {
		return Active
	}
	return Replica
}
