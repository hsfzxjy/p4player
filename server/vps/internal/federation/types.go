package federation

import (
	"context"
	"encoding/json"
	"errors"
)

const (
	Active  = "active"
	Replica = "replica"
	Pending = "pending"
	Frozen  = "frozen"
	Retired = "retired"
)

// Fault is the stable protocol code returned by a failed transition.
type Fault string

func (f Fault) Error() string { return string(f) }

const (
	Invalid   Fault = "invalid_request"
	Untrusted Fault = "manifest_untrusted"
	Stale     Fault = "manifest_stale"
	Locked    Fault = "federation_locked"
	NotMember Fault = "not_a_member"
	NotWriter Fault = "authority_unavailable"
	Forbidden Fault = "forbidden"
	Conflict  Fault = "operation_conflict"
)

func FaultCode(err error) string {
	var fault Fault
	if errors.As(err, &fault) {
		return string(fault)
	}
	return string(NotWriter)
}

type Protocol struct {
	Major int `json:"major"`
	Minor int `json:"minor"`
}
type Member struct {
	NodeID string `json:"node_id"`
	URL    string `json:"url"`
	Key    string `json:"key"`
}
type Manifest struct {
	Protocol     Protocol `json:"protocol"`
	TenantID     string   `json:"tenant_id"`
	LibraryID    string   `json:"library_id"`
	Epoch        string   `json:"epoch"`
	Previous     *string  `json:"previous"`
	WriterNodeID string   `json:"writer_node_id"`
	Members      []Member `json:"members"`
	DiscoveryURL string   `json:"discovery_url,omitempty"`
}
type OwnerSignature struct {
	KeyVersion string `json:"key_version"`
	Signature  string `json:"signature"`
}
type NodeSignature struct {
	NodeID    string `json:"node_id"`
	Signature string `json:"signature"`
}
type OwnerManifest struct {
	Manifest       Manifest       `json:"manifest"`
	OwnerSignature OwnerSignature `json:"owner_signature"`
}
type Federation struct {
	OwnerManifest
	ActivationProof    json.RawMessage     `json:"activation_proof"`
	ReleaseCertificate *ReleaseCertificate `json:"release_certificate,omitempty"`
}
type Checkpoint struct {
	CommitSeq string `json:"commit_seq"`
	Digest    string `json:"digest"`
}
type Plan struct {
	JobID             string         `json:"job_id"`
	Kind              string         `json:"kind"`
	ParentManifestID  string         `json:"parent_manifest_id"`
	Successor         OwnerManifest  `json:"successor"`
	CoordinatorNodeID string         `json:"coordinator_node_id"`
	DestinationNodeID string         `json:"destination_node_id"`
	ParticipantIDs    []string       `json:"participant_ids"`
	SourceIDs         []string       `json:"source_ids"`
	OwnerSignature    OwnerSignature `json:"owner_signature"`
}
type JobContext struct {
	JobID      string `json:"job_id"`
	PlanDigest string `json:"plan_digest"`
	Plan       Plan   `json:"plan"`
}
type FreezeReceipt struct {
	PlanDigest string        `json:"plan_digest"`
	Checkpoint Checkpoint    `json:"checkpoint"`
	Scope      string        `json:"scope"`
	Proof      NodeSignature `json:"proof"`
}
type StagingReceipt struct {
	PlanDigest   string          `json:"plan_digest"`
	StagedDigest string          `json:"staged_digest"`
	CoveredCuts  []FreezeReceipt `json:"covered_cuts"`
	Proof        NodeSignature   `json:"proof"`
}
type Decision struct {
	PlanDigest     string          `json:"plan_digest"`
	Decision       string          `json:"decision"`
	FreezeReceipts []FreezeReceipt `json:"freeze_receipts,omitempty"`
	StagingReceipt *StagingReceipt `json:"staging_receipt,omitempty"`
	Proof          NodeSignature   `json:"proof"`
}
type DecisionAck struct {
	PlanDigest string        `json:"plan_digest"`
	Decision   string        `json:"decision"`
	Proof      NodeSignature `json:"proof"`
}
type ReleaseCertificate struct {
	PlanDigest   string        `json:"plan_digest"`
	DecisionAcks []DecisionAck `json:"decision_acks"`
	Proof        NodeSignature `json:"proof"`
}

type State struct {
	Historical       map[string]Federation `json:"historical_manifests,omitempty"`
	History          []CommitEntry         `json:"history,omitempty"`
	Active           Federation            `json:"active"`
	ActiveID         string                `json:"active_id"`
	NodeID           string                `json:"node_id"`
	Mode             string                `json:"mode"`
	Tip              Checkpoint            `json:"tip"`
	ReservedJob      string                `json:"reserved_job,omitempty"`
	FrozenJob        string                `json:"frozen_job,omitempty"`
	Covered          *Checkpoint           `json:"covered,omitempty"`
	Jobs             map[string]*Job       `json:"jobs"`
	RetirementFences map[string]string     `json:"retirement_fences,omitempty"`
}
type Job struct {
	Context      JobContext                `json:"context"`
	Parent       Federation                `json:"parent"`
	Phase        string                    `json:"phase"`
	PreviousMode string                    `json:"previous_mode"`
	Freeze       *FreezeReceipt            `json:"freeze_receipt,omitempty"`
	Stage        *StagingReceipt           `json:"staging_receipt,omitempty"`
	StagedData   json.RawMessage           `json:"staged_data,omitempty"`
	StagedTip    *Checkpoint               `json:"staged_tip,omitempty"`
	Decision     *Decision                 `json:"decision,omitempty"`
	LocalAck     *DecisionAck              `json:"local_ack,omitempty"`
	Acks         []DecisionAck             `json:"acks,omitempty"`
	Release      *ReleaseCertificate       `json:"release_certificate,omitempty"`
	SafeToStop   bool                      `json:"safe_to_stop_source,omitempty"`
	Commands     map[string]CommandReceipt `json:"commands,omitempty"`
}
type JobStatus struct {
	JobID            string              `json:"job_id"`
	PlanDigest       string              `json:"plan_digest"`
	Phase            string              `json:"phase"`
	Blockers         []string            `json:"blockers"`
	Decision         *Decision           `json:"decision,omitempty"`
	Release          *ReleaseCertificate `json:"release_certificate,omitempty"`
	SafeToStopSource bool                `json:"safe_to_stop_source"`
}
type PeerJobStatus struct {
	JobID      string              `json:"job_id"`
	PlanDigest string              `json:"plan_digest"`
	Decision   *Decision           `json:"decision,omitempty"`
	Freeze     *FreezeReceipt      `json:"freeze_receipt,omitempty"`
	Acks       []DecisionAck       `json:"acks"`
	Release    *ReleaseCertificate `json:"release_certificate,omitempty"`
}

// Store must serialize every Update with catalog mutations. The callback's
// context carries the existing transaction for Install, never a nested update.
type Store interface {
	View(context.Context, func(context.Context, *State) error) error
	Update(context.Context, func(context.Context, *State) error) error
}

// Hooks owned by the HTTP/storage integration must enforce admitted node
// identities and current owner-key authority, not trust candidate manifests.
type Engine struct {
	Store            Store
	VerifyOwner      func(ctx context.Context, tenant string, signature OwnerSignature, label string, scope map[string]any, value map[string]any) error
	VerifyEnrollment func(ctx context.Context, member Member, tenant, library string) error
	SignNode         func(ctx context.Context, id, label string, scope map[string]any, value map[string]any) (string, error)
	Install          func(ctx context.Context, state *State, job *Job, decision Decision) error
	VerifyRetirement func(ctx context.Context, plan Plan, release ReleaseCertificate) error
}
