package federation

import (
	"context"
	"encoding/json"
	"sort"
)

const TransitionPrefix = "/federation/v1/transition/"

// Transport sends an already-authorized job-scoped TLS/RFC 9421 request.
// Implementations must enforce time/byte limits and validate signed responses.
type Transport interface {
	Call(context.Context, Member, string, Federation, JobContext, any, any) error
}

// Stager assembles and verifies data from the certified frozen cuts. Network
// and expensive reconciliation happen before StageDestination's SQL update.
type Stager func(context.Context, Federation, JobContext, []FreezeReceipt) (Checkpoint, json.RawMessage, error)

type Runner struct {
	Engine    *Engine
	Transport Transport
	Stage     Stager
}

type stageInput struct {
	StagingReceipt StagingReceipt `json:"staging_receipt"`
}
type decisionInput struct {
	Decision Decision `json:"decision"`
}
type releaseInput struct {
	Release ReleaseCertificate `json:"release_certificate"`
}

func (e *Engine) HandleTransition(ctx context.Context, path string, parent Federation, c JobContext, sender string, body json.RawMessage) (any, error) {
	switch path {
	case TransitionPrefix + "prepare":
		var b struct{}
		if err := Decode(body, &b); err != nil {
			return nil, err
		}
		return e.Prepare(ctx, parent, c, sender)
	case TransitionPrefix + "staged":
		var b stageInput
		if err := Decode(body, &b); err != nil {
			return nil, err
		}
		if err := e.RecordStage(ctx, c, b.StagingReceipt, sender); err != nil {
			return nil, err
		}
		return map[string]any{"plan_digest": c.PlanDigest, "status": "recorded"}, nil
	case TransitionPrefix + "decision":
		var b decisionInput
		if err := Decode(body, &b); err != nil {
			return nil, err
		}
		return e.ApplyDecision(ctx, parent, c, b.Decision, sender)
	case TransitionPrefix + "status":
		var b struct{}
		if err := Decode(body, &b); err != nil {
			return nil, err
		}
		return e.PeerStatus(ctx, c, sender)
	case TransitionPrefix + "release":
		var b releaseInput
		if err := Decode(body, &b); err != nil {
			return nil, err
		}
		if err := e.ApplyRelease(ctx, c, b.Release, sender); err != nil {
			return nil, err
		}
		return map[string]any{"plan_digest": c.PlanDigest, "status": "released"}, nil
	default:
		return nil, Invalid
	}
}

func (e *Engine) ReadJob(ctx context.Context, id string) (string, Job, error) {
	var node string
	var result Job
	err := e.Store.View(ctx, func(_ context.Context, s *State) error {
		j := s.Jobs[id]
		if j == nil {
			return Stale
		}
		data, err := json.Marshal(j)
		if err != nil {
			return err
		}
		if err = json.Unmarshal(data, &result); err != nil {
			return err
		}
		node = s.NodeID
		return nil
	})
	return node, result, err
}

func (r *Runner) remote(ctx context.Context, j *Job, id, route string, in, out any) error {
	member, ok := jobMember(j, id)
	if !ok {
		return NotMember
	}
	if r.Transport == nil {
		return NotWriter
	}
	if err := r.Transport.Call(ctx, member, TransitionPrefix+route, j.Parent, j.Context, in, out); err != nil {
		return errRemote(id, err)
	}
	return nil
}

// RunCoordinator advances one bounded, resumable pass. Callers control the
// retry budget and schedule subsequent passes explicitly; there is no ticker.
func (r *Runner) RunCoordinator(ctx context.Context, id string) (JobStatus, error) {
	e := r.Engine
	local, j, err := e.ReadJob(ctx, id)
	if err != nil {
		return JobStatus{}, err
	}
	c := j.Context
	if local != c.Plan.CoordinatorNodeID {
		return JobStatus{}, Forbidden
	}
	if j.Phase == "complete" {
		if c.Plan.Kind == "absorb" && !j.SafeToStop && e.VerifyRetirement != nil {
			return e.CompleteRetirement(ctx, id)
		}
		return jobStatus(&j), nil
	}
	if j.Decision == nil {
		cuts := make([]FreezeReceipt, 0, len(c.Plan.ParticipantIDs))
		for _, node := range c.Plan.ParticipantIDs {
			var cut FreezeReceipt
			if local == node {
				cut, err = e.Prepare(ctx, j.Parent, c, local)
			} else {
				err = r.remote(ctx, &j, node, "prepare", struct{}{}, &cut)
			}
			if err != nil {
				return JobStatus{}, err
			}
			cuts = append(cuts, cut)
		}
		if err = verifyCuts(&j, cuts); err != nil {
			return JobStatus{}, err
		}
		if c.Plan.DestinationNodeID == local && j.Stage == nil {
			if _, err = r.stage(ctx, j, cuts); err != nil {
				return JobStatus{}, err
			}
		}
		// A remote destination runs its own bounded pass after prepare, and
		// explicitly submits its verified durable stage back to us.
		d, err := e.Decide(ctx, id, "commit")
		if err != nil {
			return JobStatus{}, err
		}
		j.Decision = &d
	}
	for _, node := range c.Plan.ParticipantIDs {
		var ack DecisionAck
		if node == local {
			ack, err = e.ApplyDecision(ctx, j.Parent, c, *j.Decision, local)
		} else {
			err = r.remote(ctx, &j, node, "decision", decisionInput{*j.Decision}, &ack)
		}
		if err != nil {
			return JobStatus{}, err
		}
		if err = e.RecordAck(ctx, c, ack, node); err != nil {
			return JobStatus{}, err
		}
	}
	if j.Decision.Decision == "abort" {
		return e.Status(ctx, id)
	}
	release, err := e.IssueRelease(ctx, id)
	if err != nil {
		return JobStatus{}, err
	}
	for _, node := range c.Plan.ParticipantIDs {
		if local == node {
			continue
		}
		var response map[string]any
		if err = r.remote(ctx, &j, node, "release", releaseInput{release}, &response); err != nil {
			return JobStatus{}, err
		}
		if response["plan_digest"] != c.PlanDigest || response["status"] != "released" {
			return JobStatus{}, Untrusted
		}
	}
	if err = e.ApplyRelease(ctx, c, release, local); err != nil {
		return JobStatus{}, err
	}
	if c.Plan.Kind == "absorb" && e.VerifyRetirement != nil {
		return e.CompleteRetirement(ctx, id)
	}
	return e.Status(ctx, id)
}

func (r *Runner) stage(ctx context.Context, j Job, cuts []FreezeReceipt) (StagingReceipt, error) {
	if j.Stage != nil {
		return *j.Stage, nil
	}
	if r.Stage == nil {
		return StagingReceipt{}, Locked
	}
	// Deterministic order is preserved by the staging and decision signatures.
	sort.Slice(cuts, func(i, k int) bool { return cuts[i].Proof.NodeID < cuts[k].Proof.NodeID })
	tip, body, err := r.Stage(ctx, j.Parent, j.Context, cuts)
	if err != nil {
		return StagingReceipt{}, err
	}
	return r.Engine.StageDestination(ctx, j.Context, cuts, tip, body)
}

func (r *Runner) RunDestination(ctx context.Context, id string) error {
	e := r.Engine
	local, j, err := e.ReadJob(ctx, id)
	if err != nil {
		return err
	}
	c := j.Context
	if local != c.Plan.DestinationNodeID {
		return Forbidden
	}
	if j.Decision != nil {
		return nil
	}
	var receipt StagingReceipt
	if j.Stage != nil {
		receipt = *j.Stage
	} else {
		cuts := make([]FreezeReceipt, 0, len(c.Plan.ParticipantIDs))
		for _, node := range c.Plan.ParticipantIDs {
			if node == local {
				if j.Freeze == nil {
					return Locked
				}
				cuts = append(cuts, *j.Freeze)
				continue
			}
			var status PeerJobStatus
			if err = r.remote(ctx, &j, node, "status", struct{}{}, &status); err != nil {
				return err
			}
			if status.Freeze == nil || status.JobID != c.JobID || status.PlanDigest != c.PlanDigest || status.Freeze.Proof.NodeID != node {
				return Locked
			}
			cuts = append(cuts, *status.Freeze)
		}
		if err = verifyCuts(&j, cuts); err != nil {
			return err
		}
		receipt, err = r.stage(ctx, j, cuts)
		if err != nil {
			return err
		}
	}
	if c.Plan.CoordinatorNodeID == local {
		return e.RecordStage(ctx, c, receipt, local)
	}
	var result map[string]any
	if err = r.remote(ctx, &j, c.Plan.CoordinatorNodeID, "staged", stageInput{receipt}, &result); err != nil {
		return err
	}
	if result["plan_digest"] != c.PlanDigest || result["status"] != "recorded" {
		return Untrusted
	}
	return nil
}

// RecoverParticipant resumes a frozen participant using signed evidence
// obtained from peers. A missing decision or release never implies either.
func (r *Runner) RecoverParticipant(ctx context.Context, id string) (JobStatus, error) {
	e := r.Engine
	local, j, err := e.ReadJob(ctx, id)
	if err != nil {
		return JobStatus{}, err
	}
	if j.Phase == "complete" || j.Phase == "aborted" {
		return jobStatus(&j), nil
	}
	c := j.Context
	d, release := j.Decision, j.Release
	for _, node := range c.Plan.ParticipantIDs {
		if d != nil && (d.Decision == "abort" || release != nil) {
			break
		}
		if node == local {
			continue
		}
		var observed PeerJobStatus
		if err = r.remote(ctx, &j, node, "status", struct{}{}, &observed); err != nil {
			continue
		}
		if observed.JobID != id || observed.PlanDigest != c.PlanDigest {
			return JobStatus{}, Untrusted
		}
		if observed.Decision != nil {
			if err = checkDecision(&j, *observed.Decision); err != nil {
				return JobStatus{}, err
			}
			if d != nil && !sameWire(*d, *observed.Decision) {
				return JobStatus{}, Conflict
			}
			d = observed.Decision
		}
		if observed.Release != nil {
			if release != nil && !sameWire(*release, *observed.Release) {
				return JobStatus{}, Conflict
			}
			if observed.Release.PlanDigest != c.PlanDigest || observed.Release.Proof.NodeID != c.Plan.CoordinatorNodeID || !verify(&j, "release", *observed.Release, observed.Release.Proof) {
				return JobStatus{}, Untrusted
			}
			if err = verifyAcks(&j, observed.Release.DecisionAcks); err != nil {
				return JobStatus{}, err
			}
			release = observed.Release
		}
	}
	if d == nil {
		return JobStatus{}, Locked
	}
	if _, err = e.ApplyDecision(ctx, j.Parent, c, *d, d.Proof.NodeID); err != nil {
		return JobStatus{}, err
	}
	if d.Decision == "commit" && release != nil {
		if err = e.ApplyRelease(ctx, c, *release, release.Proof.NodeID); err != nil {
			return JobStatus{}, err
		}
	}
	return e.Status(ctx, id)
}
