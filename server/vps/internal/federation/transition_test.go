package federation

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"sync"
	"testing"

	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
)

type memoryStore struct {
	mu   sync.Mutex
	data []byte
}

func (m *memoryStore) View(ctx context.Context, fn func(context.Context, *State) error) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	var s State
	if err := json.Unmarshal(m.data, &s); err != nil {
		return err
	}
	return fn(ctx, &s)
}
func (m *memoryStore) Update(ctx context.Context, fn func(context.Context, *State) error) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	var s State
	if err := json.Unmarshal(m.data, &s); err != nil {
		return err
	}
	if err := fn(ctx, &s); err != nil {
		return err
	}
	data, err := json.Marshal(s)
	if err == nil {
		m.data = data
	}
	return err
}

type sim struct {
	t      *testing.T
	ctx    context.Context
	parent Federation
	c      JobContext
	keys   map[string]ed25519.PrivateKey
	nodes  map[string]*Engine
	stores map[string]*memoryStore
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
func testSim(t *testing.T, kind string) *sim {
	t.Helper()
	s := &sim{t: t, ctx: context.Background(), keys: map[string]ed25519.PrivateKey{},
		nodes: map[string]*Engine{}, stores: map[string]*memoryStore{}}
	var members []Member
	for _, id := range []string{"a", "b", "c", "owner"} {
		pub, priv, err := ed25519.GenerateKey(rand.Reader)
		must(t, err)
		s.keys[id] = priv
		if id != "owner" {
			members = append(members, Member{NodeID: id, URL: "https://" + id + ".example.test", Key: identity.Encode64(pub)})
		}
	}
	parent := Manifest{Protocol: Protocol{Major: 1}, TenantID: "test-tenant", LibraryID: "test-library", Epoch: "1", WriterNodeID: "a", Members: members}
	parentID, err := DigestManifest(parent)
	must(t, err)
	s.parent = Federation{OwnerManifest: OwnerManifest{Manifest: parent}, ActivationProof: json.RawMessage("{}")}
	next := parent
	next.Epoch = "2"
	next.Previous = &parentID
	next.WriterNodeID = "b"
	source := []string{}
	if kind == "absorb" {
		next.Members = append([]Member(nil), members[1:]...)
		source = []string{"a"}
	}
	nextID, err := DigestManifest(next)
	must(t, err)
	nm, err := rawObject(next)
	must(t, err)
	signer := map[string]any{"role": "owner", "key_version": "1"}
	nextSig, err := identity.Sign("owner-manifest", s.keys["owner"], scopeManifest(next, nextID), signer, nm)
	must(t, err)
	p := Plan{JobID: "transition-1", Kind: kind, ParentManifestID: parentID, Successor: OwnerManifest{Manifest: next, OwnerSignature: OwnerSignature{KeyVersion: "1", Signature: nextSig}},
		CoordinatorNodeID: "a", DestinationNodeID: "b", ParticipantIDs: []string{"a", "b", "c"}, SourceIDs: source}
	obj, err := unsigned(p, "owner_signature")
	must(t, err)
	p.OwnerSignature.KeyVersion = "1"
	p.OwnerSignature.Signature, err = identity.Sign("transition-plan", s.keys["owner"], scopeManifest(parent, parentID), signer, obj)
	must(t, err)
	s.c, err = ParseJob(p)
	must(t, err)
	tip := Checkpoint{CommitSeq: "0", Digest: identity.HashRaw([]byte("tip"))}
	for _, id := range []string{"a", "b", "c"} {
		st := State{Active: s.parent, ActiveID: parentID, NodeID: id, Mode: liveMode(id, parent), Tip: tip, Covered: &tip}
		if id == "a" {
			st.Tip.CommitSeq = "9"
			st.Tip.Digest = identity.HashRaw([]byte("writer tip"))
		}
		raw, err := json.Marshal(st)
		must(t, err)
		s.stores[id] = &memoryStore{data: raw}
		s.nodes[id] = s.engine(id)
	}
	return s
}

func (s *sim) engine(id string) *Engine {
	return &Engine{Store: s.stores[id],
		VerifyOwner: func(_ context.Context, tenant string, sig OwnerSignature, label string, scope, value map[string]any) error {
			if tenant != "test-tenant" || !identity.Verify(label, s.keys["owner"].Public().(ed25519.PublicKey), sig.Signature, scope, map[string]any{"role": "owner", "key_version": "1"}, value) {
				return Untrusted
			}
			return nil
		},
		SignNode: func(_ context.Context, node, label string, scope, value map[string]any) (string, error) {
			if node != id {
				return "", Forbidden
			}
			return identity.Sign(label, s.keys[node], scope, nodeSigner(node), value)
		},
		Install: func(_ context.Context, st *State, j *Job, _ Decision) error {
			if len(j.StagedData) == 0 || j.StagedTip == nil {
				return Locked
			}
			st.Tip = *j.StagedTip
			st.Covered = j.StagedTip
			return nil
		},
	}
}

func (s *sim) prepareAll() []FreezeReceipt {
	s.t.Helper()
	_, err := s.nodes["a"].Start(s.ctx, s.parent, s.c.Plan)
	must(s.t, err)
	cuts := make([]FreezeReceipt, 0, 3)
	for _, id := range []string{"a", "b", "c"} {
		c, err := s.nodes[id].Prepare(s.ctx, s.parent, s.c, "a")
		must(s.t, err)
		cuts = append(cuts, c)
	}
	return cuts
}
func (s *sim) canWrite(id, manifest string) error {
	return s.stores[id].View(s.ctx, func(_ context.Context, st *State) error { return st.CheckWrite(manifest, id) })
}
func (s *sim) stage(cuts []FreezeReceipt) {
	s.t.Helper()
	staged, err := s.nodes["b"].StageDestination(s.ctx, s.c, cuts, cuts[0].Checkpoint, json.RawMessage(`{"videos":[]}`))
	must(s.t, err)
	must(s.t, s.nodes["a"].RecordStage(s.ctx, s.c, staged, "b"))
}

func TestAbsorptionSurvivesRestartAndWithholdsRelease(t *testing.T) {
	s := testSim(t, "absorb")
	old := s.c.Plan.ParentManifestID
	newID, err := DigestManifest(s.c.Plan.Successor.Manifest)
	must(t, err)
	must(t, s.canWrite("a", old))
	cuts := s.prepareAll()
	// Reconstruct the service from the identical persisted record, not the
	// previous Engine's memory, midway through freezing.
	for _, node := range []string{"a", "b", "c"} {
		s.nodes[node] = s.engine(node)
	}
	if !errors.Is(s.canWrite("a", old), Locked) {
		t.Fatal("restart reopened the writer")
	}
	if _, err = s.nodes["b"].StageDestination(s.ctx, s.c, cuts[:2], cuts[0].Checkpoint, json.RawMessage(`{}`)); !errors.Is(err, Untrusted) {
		t.Fatalf("missing cut accepted: %v", err)
	}
	s.stage(cuts)
	decision, err := s.nodes["a"].Decide(s.ctx, s.c.JobID, "commit")
	must(t, err)
	if _, err = s.nodes["a"].Decide(s.ctx, s.c.JobID, "abort"); !errors.Is(err, Conflict) {
		t.Fatalf("committed plan accepted an abort: %v", err)
	}
	for _, id := range []string{"b", "a"} {
		ack, err := s.nodes[id].ApplyDecision(s.ctx, s.parent, s.c, decision, "a")
		must(t, err)
		must(t, s.nodes["a"].RecordAck(s.ctx, s.c, ack, id))
		again, err := s.nodes[id].ApplyDecision(s.ctx, s.parent, s.c, decision, "a")
		must(t, err)
		if again != ack {
			t.Fatal("unstable acknowledgement")
		}
	}
	s.nodes["b"] = s.engine("b")
	if !errors.Is(s.canWrite("b", newID), Locked) {
		t.Fatal("successor opened before release")
	}
	if _, err = s.nodes["a"].IssueRelease(s.ctx, s.c.JobID); !errors.Is(err, Locked) {
		t.Fatalf("release with missing c ack: %v", err)
	}
	ack, err := s.nodes["c"].ApplyDecision(s.ctx, s.parent, s.c, decision, "a")
	must(t, err)
	must(t, s.nodes["a"].RecordAck(s.ctx, s.c, ack, "c"))
	release, err := s.nodes["a"].IssueRelease(s.ctx, s.c.JobID)
	must(t, err)
	tampered := release
	tampered.DecisionAcks = append([]DecisionAck(nil), release.DecisionAcks[:2]...)
	if err = s.nodes["b"].ApplyRelease(s.ctx, s.c, tampered, "a"); !errors.Is(err, Untrusted) {
		t.Fatalf("tampered release accepted: %v", err)
	}
	for _, id := range []string{"b", "c", "a"} {
		must(t, s.nodes[id].ApplyRelease(s.ctx, s.c, release, "a"))
		must(t, s.nodes[id].ApplyRelease(s.ctx, s.c, release, "a"))
	}
	must(t, s.canWrite("b", newID))
	if !errors.Is(s.canWrite("a", old), NotMember) {
		t.Fatal("retired writer was not fenced")
	}
	if !errors.Is(s.canWrite("c", newID), NotWriter) {
		t.Fatal("replica illegally wrote")
	}
	if status, err := s.nodes["a"].Status(s.ctx, s.c.JobID); err != nil || status.SafeToStopSource {
		t.Fatal("retirement verified without an operational check")
	}
	s.nodes["a"].VerifyRetirement = func(_ context.Context, p Plan, r ReleaseCertificate) error {
		if p.JobID != s.c.JobID || len(r.DecisionAcks) != 3 {
			return fmt.Errorf("missing retirement evidence")
		}
		return nil
	}
	status, err := s.nodes["a"].CompleteRetirement(s.ctx, s.c.JobID)
	must(t, err)
	if !status.SafeToStopSource {
		t.Fatal("successful readiness check not recorded")
	}
}

func TestAbortRequiresCoordinatorAndReleasesOnlyItsFence(t *testing.T) {
	s := testSim(t, "handoff")
	_, err := s.nodes["a"].Start(s.ctx, s.parent, s.c.Plan)
	must(t, err)
	_, err = s.nodes["a"].Prepare(s.ctx, s.parent, s.c, "a")
	must(t, err)
	if _, err = s.nodes["b"].Prepare(s.ctx, s.parent, s.c, "c"); !errors.Is(err, Forbidden) {
		t.Fatalf("non-coordinator prepare: %v", err)
	}
	_, err = s.nodes["b"].Prepare(s.ctx, s.parent, s.c, "a")
	must(t, err)
	d, err := s.nodes["a"].Decide(s.ctx, s.c.JobID, "abort")
	must(t, err)
	for _, id := range []string{"a", "b", "c"} {
		ack, err := s.nodes[id].ApplyDecision(s.ctx, s.parent, s.c, d, "a")
		must(t, err)
		must(t, s.nodes["a"].RecordAck(s.ctx, s.c, ack, id))
	}
	must(t, s.canWrite("a", s.c.Plan.ParentManifestID))
	if _, err = s.nodes["b"].Prepare(s.ctx, s.parent, s.c, "a"); !errors.Is(err, Conflict) {
		t.Fatalf("aborted transition was re-prepared: %v", err)
	}
}
