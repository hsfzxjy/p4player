package federation

import (
	"context"
	"fmt"
)

func (e *Engine) RecordAck(ctx context.Context, c JobContext, ack DecisionAck, sender string) error {
	return e.Store.Update(ctx, func(_ context.Context, s *State) error {
		j := s.Jobs[c.JobID]
		if j == nil || !sameWire(j.Context, c) {
			return Stale
		}
		if s.NodeID != c.Plan.CoordinatorNodeID || sender != ack.Proof.NodeID {
			return Forbidden
		}
		if j.Decision == nil || ack.Decision != j.Decision.Decision || ack.PlanDigest != c.PlanDigest ||
			!verify(j, "decision-ack", ack, ack.Proof) {
			return Untrusted
		}
		for _, seen := range j.Acks {
			if seen.Proof.NodeID == sender {
				if seen != ack {
					return Conflict
				}
				return nil
			}
		}
		j.Acks = append(j.Acks, ack)
		if j.Decision.Decision == "abort" && len(j.Acks) == len(c.Plan.ParticipantIDs) {
			j.Phase = "aborted"
		}
		return nil
	})
}

func (e *Engine) IssueRelease(ctx context.Context, jobID string) (ReleaseCertificate, error) {
	var result ReleaseCertificate
	err := e.Store.Update(ctx, func(tx context.Context, s *State) error {
		j := s.Jobs[jobID]
		if j == nil {
			return Stale
		}
		if s.NodeID != j.Context.Plan.CoordinatorNodeID {
			return Forbidden
		}
		if j.Release != nil {
			result = *j.Release
			return nil
		}
		if j.Decision == nil || j.Decision.Decision != "commit" || j.LocalAck == nil {
			return Locked
		}
		if err := verifyAcks(j, j.Acks); err != nil {
			return err
		}
		result = ReleaseCertificate{PlanDigest: j.Context.PlanDigest, DecisionAcks: j.Acks}
		var err error
		result.Proof, err = e.sign(tx, s, j, "release", result)
		if err != nil {
			return err
		}
		j.Release = &result
		j.Phase = "releasing"
		return nil
	})
	return result, err
}

func (e *Engine) ApplyRelease(ctx context.Context, c JobContext, release ReleaseCertificate, sender string) error {
	return e.Store.Update(ctx, func(_ context.Context, s *State) error {
		j := s.Jobs[c.JobID]
		if j == nil || !sameWire(j.Context, c) {
			return Stale
		}
		if sender != c.Plan.CoordinatorNodeID || release.Proof.NodeID != sender {
			return Forbidden
		}
		if release.PlanDigest != c.PlanDigest || !verify(j, "release", release, release.Proof) {
			return Untrusted
		}
		if err := verifyAcks(j, release.DecisionAcks); err != nil {
			return err
		}
		if j.Decision == nil || j.Decision.Decision != "commit" || j.LocalAck == nil {
			return Locked
		}
		if j.Release != nil && !sameWire(*j.Release, release) {
			return Conflict
		}
		local := false
		for _, a := range release.DecisionAcks {
			if a == *j.LocalAck {
				local = true
			}
		}
		if !local {
			return Untrusted
		}
		if j.Phase == "complete" {
			return nil
		}
		want, err := DigestManifest(c.Plan.Successor.Manifest)
		if err != nil {
			return err
		}
		if s.ActiveID != want || s.FrozenJob != "" && s.FrozenJob != c.JobID {
			return Stale
		}
		if _, member := s.Active.Manifest.Member(s.NodeID); member {
			s.Mode = liveMode(s.NodeID, s.Active.Manifest)
		} else {
			s.Mode = Retired
		}
		s.Active.ReleaseCertificate = &release
		s.FrozenJob = ""
		s.ReservedJob = ""
		j.Release = &release
		j.StagedData = nil
		j.Phase = "complete"
		return nil
	})
}

// CompleteRetirement performs the operational verification outside SQLite
// write locks. A missing or failed verifier never reports a node safe to stop.
func (e *Engine) CompleteRetirement(ctx context.Context, jobID string) (JobStatus, error) {
	var plan Plan
	var release ReleaseCertificate
	if e.VerifyRetirement == nil {
		return JobStatus{}, Locked
	}
	err := e.Store.View(ctx, func(_ context.Context, s *State) error {
		j := s.Jobs[jobID]
		if j == nil {
			return Stale
		}
		if j.Context.Plan.Kind != "absorb" || j.Phase != "complete" || j.Release == nil {
			return Locked
		}
		plan = j.Context.Plan
		release = *j.Release
		return nil
	})
	if err != nil {
		return JobStatus{}, err
	}
	if err = e.VerifyRetirement(ctx, plan, release); err != nil {
		return JobStatus{}, err
	}
	var result JobStatus
	err = e.Store.Update(ctx, func(_ context.Context, s *State) error {
		j := s.Jobs[jobID]
		if j == nil || j.Phase != "complete" || j.Release == nil || !sameWire(*j.Release, release) {
			return Stale
		}
		j.SafeToStop = true
		result = jobStatus(j)
		return nil
	})
	return result, err
}

func jobStatus(j *Job) JobStatus {
	blockers := []string{}
	if j.Phase == "freezing" && j.Stage == nil {
		blockers = append(blockers, "waiting_for_verified_stage")
	}
	if j.Decision != nil && j.Decision.Decision == "commit" && j.Release == nil {
		blockers = append(blockers, "waiting_for_installation_acks")
	}
	if j.Context.Plan.Kind == "absorb" && j.Phase == "complete" && !j.SafeToStop {
		blockers = append(blockers, "waiting_for_source_independent_checks")
	}
	return JobStatus{JobID: j.Context.JobID, PlanDigest: j.Context.PlanDigest, Phase: j.Phase, Decision: j.Decision,
		Release: j.Release, Blockers: blockers, SafeToStopSource: j.SafeToStop}
}

func (e *Engine) Status(ctx context.Context, jobID string) (JobStatus, error) {
	var result JobStatus
	err := e.Store.View(ctx, func(_ context.Context, s *State) error {
		j := s.Jobs[jobID]
		if j == nil {
			return Stale
		}
		result = jobStatus(j)
		return nil
	})
	return result, err
}

func (e *Engine) PeerStatus(ctx context.Context, c JobContext, sender string) (PeerJobStatus, error) {
	var result PeerJobStatus
	err := e.Store.View(ctx, func(_ context.Context, s *State) error {
		j := s.Jobs[c.JobID]
		if j == nil || !sameWire(j.Context, c) {
			return Stale
		}
		if _, ok := jobMember(j, sender); !ok {
			return Forbidden
		}
		acks := make([]DecisionAck, 0, len(j.Acks)+1)
		acks = append(acks, j.Acks...)
		if j.LocalAck != nil {
			seen := false
			for _, a := range acks {
				if a.Proof.NodeID == s.NodeID {
					seen = true
				}
			}
			if !seen {
				acks = append(acks, *j.LocalAck)
			}
		}
		result = PeerJobStatus{JobID: c.JobID, PlanDigest: c.PlanDigest, Freeze: j.Freeze, Acks: acks,
			Decision: j.Decision, Release: j.Release}
		return nil
	})
	return result, err
}

func errRemote(node string, err error) error {
	return fmt.Errorf("peer %s: %w", node, err)
}
