//go:build linux && cgo

package vps

import (
	"context"
	"errors"
	"sort"

	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
	"github.com/hsfzxjy/p4player/server/vps/internal/operator"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

const operatorStateRow = "node-operator"
const suspendedRow = "operator-suspended"
const quotaRow = "operator-video-quota"

func (s *Server) UpdateOperator(ctx context.Context, fn func(*operator.State) error) error {
	return s.store.With(ctx, "", true, true, func(c *storage.Conn) error {
		var state operator.State
		if _, err := c.Read(operatorStateRow, &state); err != nil {
			return err
		}
		if err := fn(&state); err != nil {
			return err
		}
		return c.Write(operatorStateRow, &state)
	})
}
func (s *Server) OperatorBootstrap(ctx context.Context, recovery bool) (string, error) {
	if s.operator == nil {
		return "", errors.New("web operator console disabled")
	}
	return s.operator.Bootstrap(ctx, recovery)
}
func (s *Server) tenantMap(ctx context.Context) (out map[string]*identity.Tenant, err error) {
	err = s.store.With(ctx, "", true, false, func(c *storage.Conn) error {
		var all identity.State
		if _, err := c.Read("identity", &all); err != nil {
			return err
		}
		out = all.Tenants
		return nil
	})
	return
}
func (s *Server) listServices(ctx context.Context) ([]operator.LocalService, error) {
	tenants, err := s.tenantMap(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]operator.LocalService, 0, len(tenants))
	for id, t := range tenants {
		var suspended bool
		var limit int
		err = s.store.With(ctx, id, false, false, func(c *storage.Conn) error {
			_, e := c.Read(suspendedRow, &suspended)
			if e != nil {
				return e
			}
			limit, e = readQuota(c)
			return e
		})
		if err != nil {
			return nil, err
		}
		out = append(out, operator.LocalService{TenantID: id, LibraryID: t.LibraryID, Suspended: suspended, MaxItems: limit})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].TenantID < out[j].TenantID })
	return out, nil
}
func (s *Server) setSuspended(ctx context.Context, tenant, library string, suspend bool) error {
	return s.store.With(ctx, tenant, false, true, func(c *storage.Conn) error {
		var f federation.State
		ok, err := c.Read(fedRow, &f)
		if err != nil {
			return err
		}
		if !ok || f.Active.Manifest.LibraryID != library {
			return federation.NotMember
		}
		return c.Write(suspendedRow, suspend)
	})
}
func ensureNotSuspended(c *storage.Conn) error {
	var suspended bool
	if _, err := c.Read(suspendedRow, &suspended); err != nil {
		return err
	}
	if suspended {
		return federation.NotMember
	}
	return nil
}
func (s *Server) ResumeJobs(ctx context.Context) {
	all, err := s.tenantMap(ctx)
	if err != nil {
		return
	}
	for tenant := range all {
		f, err := s.localState(ctx, tenant)
		if err != nil {
			continue
		}
		if f.Mode != federation.Frozen && f.Mode != federation.Pending {
			_ = s.publishIdentity(ctx, tenant)
		}
		for id, j := range f.Jobs {
			if j.Phase == "complete" || j.Phase == "aborted" {
				continue
			}
			if f.NodeID == j.Context.Plan.CoordinatorNodeID {
				s.scheduleJob(tenant, id, false)
			} else if f.NodeID == j.Context.Plan.DestinationNodeID {
				s.scheduleDestination(tenant, id)
			} else {
				s.scheduleParticipant(tenant, id)
			}
		}
	}
}

func (s *Server) setQuota(ctx context.Context, tenant, library string, max int) error {
	if max < 1 || max > 100000 {
		return bad()
	}
	return s.store.With(ctx, tenant, false, true, func(c *storage.Conn) error {
		var f federation.State
		ok, e := c.Read(fedRow, &f)
		if e != nil {
			return e
		}
		if !ok || f.Active.Manifest.LibraryID != library {
			return federation.NotMember
		}
		prior, e := readQuota(c)
		if e != nil {
			return e
		}
		if (f.Mode == federation.Frozen || f.ReservedJob != "") && max < prior {
			return federation.Locked
		}
		return c.Write(quotaRow, max)
	})
}
func readQuota(c *storage.Conn) (int, error) {
	n := 100000
	if _, e := c.Read(quotaRow, &n); e != nil {
		return 0, e
	}
	return n, nil
}
