//go:build linux && cgo

package vps

import (
	"context"
	"crypto/ed25519"
	"errors"
	"log/slog"
	"strings"
	"time"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

func (s *Server) tenantIdentity(ctx context.Context, id string) (t *identity.Tenant, err error) {
	err = s.store.With(ctx, "", false, false, func(c *storage.Conn) error {
		var all identity.State
		if ok, e := c.Read("identity", &all); e != nil {
			return e
		} else if !ok || all.Tenants[id] == nil {
			return federation.NotMember
		}
		t = all.Tenants[id]
		return nil
	})
	return
}
func ownerValid(t *identity.Tenant, sig federation.OwnerSignature, label string, scope, value O) bool {
	if t == nil || sig.KeyVersion != t.KeyVersion {
		return false
	}
	key, e := identity.Decode64(t.OwnerKey, 32)
	if e != nil {
		return false
	}
	return identity.Verify(label, ed25519.PublicKey(key), sig.Signature, scope, O{"role": "owner", "key_version": sig.KeyVersion}, value)
}
func (s *Server) engine(tenant string) *federation.Engine {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	trust, _ := s.tenantIdentity(ctx, tenant)
	cancel()
	return &federation.Engine{
		Store: fedStore{s, tenant},
		VerifyOwner: func(_ context.Context, id string, sig federation.OwnerSignature, label string, sc, value O) error {
			if id != tenant || !ownerValid(trust, sig, label, sc, value) {
				return federation.Untrusted
			}
			return nil
		},
		VerifyEnrollment: func(_ context.Context, m federation.Member, id, library string) error {
			if trust == nil || id != tenant || trust.LibraryID != library {
				return federation.NotMember
			}
			if m.NodeID == s.nodeFor(tenant) {
				if !trust.Pending || m.URL != s.origin || m.Key != s.keyPublicFor(tenant) {
					return federation.NotMember
				}
			} else if !s.originAllowed(m.URL) {
				return federation.Forbidden
			}
			// Remote proof of admission is established by that candidate's authenticated
			// durable prepare receipt; an invited but unprovisioned peer cannot prepare.
			return nil
		},
		SignNode:         s.recordSigning,
		Install:          s.installDestination,
		VerifyRetirement: s.verifyRetirement,
	}
}
func (s *Server) runner(tenant string) *federation.Runner {
	return &federation.Runner{Engine: s.engine(tenant), Transport: runnerTransport{s}, Stage: s.stageDestination}
}
func (s *Server) checkPeerPlan(ctx context.Context, f federation.State, parent federation.Federation, j federation.JobContext) error {
	parsed, e := federation.ParseJob(j.Plan)
	if e != nil || parsed.JobID != j.JobID || parsed.PlanDigest != j.PlanDigest {
		return federation.Untrusted
	}
	pid, e := federation.DigestManifest(parent.Manifest)
	if e != nil || pid != j.Plan.ParentManifestID || j.Plan.Successor.Manifest.TenantID != parent.Manifest.TenantID || j.Plan.Successor.Manifest.LibraryID != parent.Manifest.LibraryID {
		return federation.Untrusted
	}
	if pin := f.Jobs[j.JobID]; pin != nil {
		a, _ := identity.Canonical(parent)
		b, _ := identity.Canonical(pin.Parent)
		if pin.Context.PlanDigest != j.PlanDigest || !equal(a, b) {
			return federation.Untrusted
		}
		return nil
	}
	trust, e := s.tenantIdentity(ctx, parent.Manifest.TenantID)
	if e != nil || trust.LibraryID != parent.Manifest.LibraryID {
		return federation.NotMember
	}
	if f.ActiveID != "" {
		a, _ := identity.Canonical(parent)
		b, _ := identity.Canonical(f.Active)
		if f.ActiveID != pid || !equal(a, b) {
			return federation.Stale
		}
	} else {
		if f.Mode != federation.Pending || !trust.Pending {
			return federation.NotMember
		}
		m, e := wire(parent.Manifest)
		if e != nil {
			return e
		}
		if !ownerValid(trust, parent.OwnerSignature, "owner-manifest", O{"tenant_id": trust.ID, "library_id": trust.LibraryID, "manifest_id": pid}, m) {
			return federation.Untrusted
		}
	}
	p, e := wire(j.Plan)
	if e != nil {
		return e
	}
	if !ownerValid(trust, j.Plan.OwnerSignature, "transition-plan", O{"tenant_id": trust.ID, "library_id": trust.LibraryID, "manifest_id": pid}, identity.Without(p, "owner_signature")) {
		return federation.Untrusted
	}
	return nil
}
func equal(a, b []byte) bool { return string(a) == string(b) }
func transitionAllowed(path string, j federation.JobContext, sender, self string) bool {
	p := j.Plan
	found := false
	for _, id := range p.ParticipantIDs {
		if id == sender {
			found = true
		}
	}
	if !found {
		return false
	}
	switch strings.TrimPrefix(path, federation.TransitionPrefix) {
	case "prepare", "decision", "release":
		return sender == p.CoordinatorNodeID
	case "staged":
		return sender == p.DestinationNodeID && self == p.CoordinatorNodeID
	case "status":
		return true
	}
	return false
}
func (s *Server) clientJob(ctx context.Context, p identity.Principal, op string, env O, f federation.State) (any, error) {
	// Auth has already bound the caller to a registered device on this tenant.
	// Mutating operations also independently require the active owner signature.
	if p.ReplicaSearch || p.ForwardOnly || f.Active.Manifest.LibraryID != p.LibraryID {
		return nil, federation.Forbidden
	}
	body := obj(env["body"])
	e := s.engine(p.TenantID)
	switch op {
	case "jobs_start":
		if err := f.CheckRead(p.ManifestID); err != nil {
			return nil, err
		}
		var plan federation.Plan
		if err := federation.Decode(mustJSON(body["plan"]), &plan); err != nil {
			return nil, err
		}
		result, err := e.Start(ctx, f.Active, plan)
		if err == nil {
			s.scheduleJob(p.TenantID, plan.JobID, false)
		}
		return result, err
	case "jobs_status":
		return e.Status(ctx, str(body["job_id"]))
	case "jobs_control":
		var cmd federation.ControlCommand
		if err := federation.Decode(mustJSON(body), &cmd); err != nil {
			return nil, err
		}
		result, err := e.Control(ctx, p.ManifestID, cmd)
		if err == nil {
			s.scheduleJob(p.TenantID, cmd.JobID, false)
		}
		return result, err
	default:
		return nil, failure{404, "not_found"}
	}
}
func (s *Server) scheduleDestination(tenant, id string) { s.scheduleJob(tenant, id, true) }
func (s *Server) scheduleJob(tenant, id string, destination bool) {
	key := tenant + "\x00" + id
	if destination {
		key += "\x00destination"
	}
	if _, loaded := s.jobs.LoadOrStore(key, struct{}{}); loaded {
		return
	}
	select {
	case s.jobSlots <- struct{}{}:
	default:
		s.jobs.Delete(key)
		return
	}
	go func() {
		defer s.jobs.Delete(key)
		defer func() { <-s.jobSlots }()
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		for tries := 0; tries < 10; tries++ {
			r := s.runner(tenant)
			var err error
			if destination {
				err = r.RunDestination(ctx, id)
			} else {
				_, err = r.RunCoordinator(ctx, id)
			}
			if err == nil {
				if !destination {
					_ = s.publishIdentity(ctx, tenant)
				}
				return
			}
			if !destination {
				_ = s.publishIdentity(ctx, tenant)
			}
			// Report phase failure as a stable code without logging request bodies or titles.
			slog.Info("transition retry", "job", id, "destination", destination, "attempt", tries+1, "code", newPeerError("", err).body["code"])
			var f failure
			if errors.As(err, &f) && (f.status == 400 || f.status == 401 || f.status == 403) {
				return
			}
			select {
			case <-ctx.Done():
				return
			case <-time.After(time.Duration(tries+1) * 250 * time.Millisecond):
			}
		}
	}()
}
func (s *Server) publishIdentity(ctx context.Context, tenant string) error {
	f, e := s.localState(ctx, tenant)
	if e != nil {
		return e
	}
	if f.Mode == federation.Frozen || f.Mode == federation.Pending {
		return nil
	}
	return s.refreshSnapshotIdentity(ctx, tenant, f.Active.Manifest.LibraryID)
}
func (s *Server) verifyRetirement(ctx context.Context, plan federation.Plan, release federation.ReleaseCertificate) error {
	// Verify a fresh reopen of the signed destination data and the live
	// successor roster before advertising safe retirement. Never contact a source here.
	tenant := plan.Successor.Manifest.TenantID
	f, e := s.localState(ctx, tenant)
	if e != nil || f.NodeID != plan.DestinationNodeID || f.NodeID != plan.Successor.Manifest.WriterNodeID || f.Mode != federation.Active {
		return federation.NotWriter
	}
	if e = s.publishIdentity(ctx, tenant); e != nil {
		return e
	}
	e = s.store.With(ctx, tenant, false, false, func(c *storage.Conn) error {
		var cat catalog.State
		ok, e := c.Read(catRow, &cat)
		if e != nil {
			return e
		}
		if !ok || cat.Checkpoint().CommitSeq != f.Tip.CommitSeq || cat.Checkpoint().Digest != f.Tip.Digest {
			return federation.Untrusted
		}
		if _, e = c.Query("SELECT count(*) FROM words"); e != nil {
			return e
		}
		return nil
	})
	if e != nil {
		return e
	}
	if _, e = s.identity.ExportTenant(ctx, tenant, f.Active.Manifest.LibraryID); e != nil {
		return e
	}
	for _, m := range f.Active.Manifest.Members {
		if m.NodeID == f.NodeID {
			continue
		}
		var out O
		if e = s.callPeer(ctx, m, "/federation/v1/status", f.Active, nil, O{}, &out); e != nil {
			return e
		}
		if out["manifest_id"] != f.ActiveID || out["writer_node_id"] != f.NodeID {
			return federation.Stale
		}
	}
	return nil
}

func (s *Server) scheduleParticipant(tenant, id string) {
	key := tenant + "\x00" + id + "\x00recover"
	if _, seen := s.jobs.LoadOrStore(key, struct{}{}); seen {
		return
	}
	select {
	case s.jobSlots <- struct{}{}:
	default:
		s.jobs.Delete(key)
		return
	}
	go func() {
		defer s.jobs.Delete(key)
		defer func() { <-s.jobSlots }()
		ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
		defer cancel()
		for n := 0; n < 4; n++ {
			if _, err := s.runner(tenant).RecoverParticipant(ctx, id); err == nil {
				_ = s.publishIdentity(ctx, tenant)
				return
			}
			select {
			case <-ctx.Done():
				return
			case <-time.After(time.Duration(n+1) * 250 * time.Millisecond):
			}
		}
	}()
}
