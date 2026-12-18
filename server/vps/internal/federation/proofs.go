package federation

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/url"
	"regexp"
	"strconv"
	"strings"

	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

var digestPattern = regexp.MustCompile("^sha256:[a-f0-9]{64}$")
var idPattern = regexp.MustCompile("^[^[:cntrl:]]{1,128}$")

func rawObject(v any) (map[string]any, error) {
	data, err := json.Marshal(v)
	if err != nil {
		return nil, err
	}
	return identity.DecodeObject(data)
}

func DigestManifest(m Manifest) (string, error) {
	v, err := rawObject(m)
	if err != nil {
		return "", err
	}
	return identity.Digest("manifest", v)
}

func ParseJob(plan Plan) (JobContext, error) {
	v, err := rawObject(plan)
	if err != nil {
		return JobContext{}, err
	}
	hash, err := identity.Digest("plan-id", v)
	if err != nil {
		return JobContext{}, err
	}
	return JobContext{JobID: plan.JobID, PlanDigest: hash, Plan: plan}, nil
}

// Decode rejects unknown signed fields instead of discarding bytes which
// change a signing domain's preimage. The ingress also validates JSON framing.
func Decode(data json.RawMessage, v any) error {
	if _, err := identity.DecodeObject(data); err != nil {
		return Invalid
	}
	d := json.NewDecoder(bytes.NewReader(data))
	d.DisallowUnknownFields()
	if err := d.Decode(v); err != nil {
		return Invalid
	}
	var extra any
	if err := d.Decode(&extra); err != io.EOF {
		return Invalid
	}
	return nil
}

func unsigned(v any, field string) (map[string]any, error) {
	m, err := rawObject(v)
	if err != nil {
		return nil, err
	}
	delete(m, field)
	return m, nil
}

func sequence(text string) (uint64, bool) {
	n, err := strconv.ParseUint(text, 10, 64)
	return n, err == nil && strconv.FormatUint(n, 10) == text
}

func validCheckpoint(c Checkpoint) bool {
	_, ok := sequence(c.CommitSeq)
	return ok && digestPattern.MatchString(c.Digest)
}

func validOrigin(origin string) bool {
	u, err := url.Parse(origin)
	return err == nil && u.Scheme == "https" && u.Hostname() != "" && u.Host == strings.ToLower(u.Host) &&
		u.User == nil && u.Opaque == "" && (u.EscapedPath() == "" || u.EscapedPath() == "/") &&
		u.RawQuery == "" && !u.ForceQuery && !strings.Contains(origin, "#")
}

func (m Manifest) Member(id string) (Member, bool) {
	for _, member := range m.Members {
		if member.NodeID == id {
			return member, true
		}
	}
	return Member{}, false
}

func validateManifest(m Manifest) error {
	ep, ok := sequence(m.Epoch)
	if !ok || ep == 0 || m.Protocol.Major != 1 || m.Protocol.Minor < 0 || m.Protocol.Minor > 65535 ||
		!idPattern.MatchString(m.TenantID) || !idPattern.MatchString(m.LibraryID) ||
		len(m.Members) < 1 || len(m.Members) > 5 {
		return Invalid
	}
	if (ep == 1) != (m.Previous == nil) {
		return Invalid
	}
	if m.Previous != nil && !digestPattern.MatchString(*m.Previous) {
		return Invalid
	}
	if m.DiscoveryURL != "" && !validOrigin(m.DiscoveryURL) {
		return Invalid
	}
	last := ""
	for _, member := range m.Members {
		if !idPattern.MatchString(member.NodeID) || member.NodeID <= last || !validOrigin(member.URL) {
			return Invalid
		}
		if _, err := identity.Decode64(member.Key, 32); err != nil {
			return Invalid
		}
		last = member.NodeID
	}
	if _, ok := m.Member(m.WriterNodeID); !ok {
		return Invalid
	}
	return nil
}

func scopeManifest(m Manifest, id string) map[string]any {
	return map[string]any{"tenant_id": m.TenantID, "library_id": m.LibraryID, "manifest_id": id}
}

func scopePlan(j JobContext) map[string]any {
	m := j.Plan.Successor.Manifest
	return map[string]any{"tenant_id": m.TenantID, "library_id": m.LibraryID, "plan_digest": j.PlanDigest}
}

func (e *Engine) verifyPlan(ctx context.Context, s *State, parent Federation, j JobContext) error {
	if e.VerifyOwner == nil {
		return Untrusted
	}
	p := j.Plan
	h, err := ParseJob(p)
	if err != nil || j.JobID != p.JobID || j.PlanDigest != h.PlanDigest || !idPattern.MatchString(p.JobID) {
		return Invalid
	}
	pm, nm := parent.Manifest, p.Successor.Manifest
	if err = validateManifest(pm); err != nil {
		return err
	}
	if err = validateManifest(nm); err != nil {
		return err
	}
	oldID, err := DigestManifest(pm)
	if err != nil {
		return err
	}
	oldEpoch, _ := sequence(pm.Epoch)
	newEpoch, _ := sequence(nm.Epoch)
	if oldEpoch == math.MaxUint64 || newEpoch != oldEpoch+1 || p.ParentManifestID != oldID || nm.Previous == nil || *nm.Previous != oldID ||
		pm.TenantID != nm.TenantID || pm.LibraryID != nm.LibraryID {
		return Stale
	}
	if p.Kind != "handoff" && p.Kind != "membership" && p.Kind != "absorb" {
		return Invalid
	}
	if _, ok := pm.Member(p.CoordinatorNodeID); !ok {
		return Invalid
	}
	if _, ok := nm.Member(p.DestinationNodeID); !ok {
		return Invalid
	}
	union, removed := map[string]bool{}, map[string]bool{}
	for _, m := range pm.Members {
		union[m.NodeID] = true
		if replacement, ok := nm.Member(m.NodeID); ok {
			if replacement != m {
				return Untrusted
			}
		} else {
			removed[m.NodeID] = true
		}
	}
	for _, m := range nm.Members {
		if !union[m.NodeID] {
			if p.Kind == "handoff" {
				return Invalid
			}
			if e.VerifyEnrollment == nil {
				return Untrusted
			}
			if err = e.VerifyEnrollment(ctx, m, nm.TenantID, nm.LibraryID); err != nil {
				return Untrusted
			}
		}
		union[m.NodeID] = true
	}
	if p.Kind == "handoff" && len(removed) != 0 {
		return Invalid
	}
	if !matchIDs(p.ParticipantIDs, union) || !union[s.NodeID] || p.SourceIDs == nil || len(p.SourceIDs) > 5 {
		return Invalid
	}
	sourceSet := map[string]bool{}
	for _, id := range p.SourceIDs {
		if sourceSet[id] || !union[id] || id == p.DestinationNodeID {
			return Invalid
		}
		sourceSet[id] = true
	}
	if p.Kind == "absorb" && (!matchIDs(p.SourceIDs, removed) || len(removed) == 0) {
		return Invalid
	}
	nextID, err := DigestManifest(nm)
	if err != nil {
		return err
	}
	signedManifest, err := rawObject(nm)
	if err != nil {
		return err
	}
	if err = e.VerifyOwner(ctx, nm.TenantID, p.Successor.OwnerSignature, "owner-manifest", scopeManifest(nm, nextID), signedManifest); err != nil {
		return Untrusted
	}
	val, err := unsigned(p, "owner_signature")
	if err != nil {
		return err
	}
	if err = e.VerifyOwner(ctx, pm.TenantID, p.OwnerSignature, "transition-plan", scopeManifest(pm, oldID), val); err != nil {
		return Untrusted
	}
	return nil
}

func matchIDs(ids []string, want map[string]bool) bool {
	if len(ids) != len(want) {
		return false
	}
	seen := map[string]bool{}
	for _, id := range ids {
		if !want[id] || seen[id] {
			return false
		}
		seen[id] = true
	}
	return true
}

func jobMember(j *Job, id string) (Member, bool) {
	if member, ok := j.Parent.Manifest.Member(id); ok {
		return member, true
	}
	return j.Context.Plan.Successor.Manifest.Member(id)
}

func nodeSigner(id string) map[string]any {
	return map[string]any{"role": "node", "node_id": id}
}

func (e *Engine) sign(ctx context.Context, s *State, j *Job, label string, value any) (NodeSignature, error) {
	if e.SignNode == nil {
		return NodeSignature{}, Untrusted
	}
	p, err := unsigned(value, "proof")
	if err != nil {
		return NodeSignature{}, err
	}
	sig, err := e.SignNode(ctx, s.NodeID, label, scopePlan(j.Context), p)
	if err != nil {
		return NodeSignature{}, err
	}
	proof := NodeSignature{NodeID: s.NodeID, Signature: sig}
	if !verify(j, label, value, proof) {
		return NodeSignature{}, Untrusted
	}
	return proof, nil
}

func verify(j *Job, label string, value any, proof NodeSignature) bool {
	member, ok := jobMember(j, proof.NodeID)
	if !ok {
		return false
	}
	key, err := identity.Decode64(member.Key, 32)
	if err != nil {
		return false
	}
	p, err := unsigned(value, "proof")
	return err == nil && identity.Verify(label, key, proof.Signature, scopePlan(j.Context), nodeSigner(proof.NodeID), p)
}

func verifyCuts(j *Job, cuts []FreezeReceipt) error {
	want := map[string]bool{}
	for _, id := range j.Context.Plan.ParticipantIDs {
		want[id] = true
	}
	ids := make([]string, 0, len(cuts))
	for _, r := range cuts {
		if r.PlanDigest != j.Context.PlanDigest || !validCheckpoint(r.Checkpoint) || r.Scope != "library" || !verify(j, "freeze", r, r.Proof) {
			return Untrusted
		}
		ids = append(ids, r.Proof.NodeID)
	}
	if !matchIDs(ids, want) {
		return Untrusted
	}
	return nil
}

func validateStage(j *Job, stage StagingReceipt) error {
	if stage.PlanDigest != j.Context.PlanDigest || stage.Proof.NodeID != j.Context.Plan.DestinationNodeID ||
		!digestPattern.MatchString(stage.StagedDigest) || !verify(j, "stage", stage, stage.Proof) {
		return Untrusted
	}
	return verifyCuts(j, stage.CoveredCuts)
}

func checkDecision(j *Job, d Decision) error {
	if d.PlanDigest != j.Context.PlanDigest || d.Proof.NodeID != j.Context.Plan.CoordinatorNodeID || !verify(j, "decision", d, d.Proof) {
		return Untrusted
	}
	switch d.Decision {
	case "abort":
		if len(d.FreezeReceipts) != 0 || d.StagingReceipt != nil {
			return Invalid
		}
	case "commit":
		if err := verifyCuts(j, d.FreezeReceipts); err != nil {
			return err
		}
		if d.StagingReceipt == nil {
			return Untrusted
		}
		if err := validateStage(j, *d.StagingReceipt); err != nil {
			return err
		}
		if len(d.FreezeReceipts) != len(d.StagingReceipt.CoveredCuts) {
			return Untrusted
		}
		for i, cut := range d.FreezeReceipts {
			if cut != d.StagingReceipt.CoveredCuts[i] {
				return Untrusted
			}
		}
	default:
		return Invalid
	}
	return nil
}

func verifyAcks(j *Job, acks []DecisionAck) error {
	want := map[string]bool{}
	for _, id := range j.Context.Plan.ParticipantIDs {
		want[id] = true
	}
	ids := make([]string, 0, len(acks))
	for _, ack := range acks {
		if ack.PlanDigest != j.Context.PlanDigest || ack.Decision != "commit" || !verify(j, "decision-ack", ack, ack.Proof) {
			return Untrusted
		}
		ids = append(ids, ack.Proof.NodeID)
	}
	if !matchIDs(ids, want) {
		return fmt.Errorf("%w: incomplete installation evidence", Locked)
	}
	return nil
}

func sameWire(a, b any) bool {
	aa, e1 := rawObject(a)
	bb, e2 := rawObject(b)
	if e1 != nil || e2 != nil {
		return false
	}
	ac, e1 := identity.Canonical(aa)
	bc, e2 := identity.Canonical(bb)
	return e1 == nil && e2 == nil && bytes.Equal(ac, bc)
}
