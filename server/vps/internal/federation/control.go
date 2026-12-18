package federation

import (
	"context"

	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

type ControlCommand struct {
	JobID          string         `json:"job_id"`
	CommandID      string         `json:"command_id"`
	Command        string         `json:"command"`
	OwnerSignature OwnerSignature `json:"owner_signature"`
}

type CommandReceipt struct {
	Digest  string    `json:"digest"`
	Outcome JobStatus `json:"outcome"`
}

// Control validates the signed owner command against the transport envelope.
// The abort decision and replay receipt share one durable transaction.
func (e *Engine) Control(ctx context.Context, manifestID string, c ControlCommand) (JobStatus, error) {
	var result JobStatus
	err := e.Store.Update(ctx, func(tx context.Context, s *State) error {
		j := s.Jobs[c.JobID]
		if j == nil {
			return Stale
		}
		if !idPattern.MatchString(c.CommandID) || (c.Command != "resume" && c.Command != "request_abort") {
			return Invalid
		}
		if e.VerifyOwner == nil || s.NodeID != j.Context.Plan.CoordinatorNodeID {
			return Forbidden
		}
		if manifestID != s.ActiveID && manifestID != j.Context.Plan.ParentManifestID {
			return Stale
		}
		manifest := j.Parent.Manifest
		if manifestID == s.ActiveID {
			manifest = s.Active.Manifest
		}
		obj, err := unsigned(c, "owner_signature")
		if err != nil {
			return err
		}
		if err = e.VerifyOwner(tx, manifest.TenantID, c.OwnerSignature, "job-control", scopeManifest(manifest, manifestID), obj); err != nil {
			return Forbidden
		}
		digest, err := identity.Digest("job-control-id", obj)
		if err != nil {
			return err
		}
		if receipt, ok := j.Commands[c.CommandID]; ok {
			if receipt.Digest != digest {
				return Conflict
			}
			result = receipt.Outcome
			return nil
		}
		if c.Command == "request_abort" {
			if _, err = e.decideLocked(tx, s, j, "abort"); err != nil {
				return err
			}
		}
		result = jobStatus(j)
		if j.Commands == nil {
			j.Commands = map[string]CommandReceipt{}
		}
		j.Commands[c.CommandID] = CommandReceipt{Digest: digest, Outcome: result}
		return nil
	})
	return result, err
}
