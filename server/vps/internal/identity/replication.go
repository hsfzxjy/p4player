package identity

import (
	"context"
	"errors"
)

// ExportTenant is for an already-authorized internal snapshot. Its result
// contains enrolled public keys and proofs, never an invitation secret,
// device bearer, node key, or private catalog. The caller must hold the
// appropriate transition fence or otherwise pin the snapshot checkpoint.
func (h *Handler) ExportTenant(ctx context.Context, tenant, library string) (*Tenant, error) {
	var result *Tenant
	e := h.persist(ctx, func(s *State) error {
		t := s.Tenants[tenant]
		if t == nil || t.LibraryID != library || t.Pending {
			return errors.New("tenant unavailable")
		}
		result = copyTenant(t)
		return nil
	})
	return result, e
}
func copyTenant(t *Tenant) *Tenant {
	out := *t
	out.Devices = map[string]Device{}
	for k, d := range t.Devices {
		d.Scope = append([]string(nil), d.Scope...)
		out.Devices[k] = d
	}
	return &out
}

// InstallTenant accepts identity state only from verified local transition or
// checkpoint code. It is not an RPC entry point and is not a substitute for
// verifying the activation proof, durable fences, or snapshot coverage.
func (h *Handler) InstallTenant(ctx context.Context, incoming *Tenant, federation Object) error {
	if incoming == nil || !validDigest(incoming.CharterDigest) {
		return errors.New("invalid tenant transfer")
	}
	m := Obj(federation["manifest"])
	if _, e := ValidateManifest(m); e != nil || m["tenant_id"] != incoming.ID || m["library_id"] != incoming.LibraryID {
		return errors.New("invalid successor manifest")
	}
	next, e := Counter(Str(m["epoch"]))
	if e != nil {
		return e
	}
	return h.persist(ctx, func(s *State) error {
		t := copyTenant(incoming)
		t.Federation = federation
		t.Pending = false
		if old := s.Tenants[t.ID]; old != nil {
			if old.LibraryID != t.LibraryID || old.CharterDigest != t.CharterDigest {
				return conflict()
			}
			if old.Federation != nil {
				m := Obj(old.Federation["manifest"])
				oldEpoch, e := Counter(Str(m["epoch"]))
				if e != nil || next < oldEpoch {
					return conflict()
				}
				if next == oldEpoch && !same(old.Federation, federation) {
					if !same(Without(old.Federation, "release_certificate"), Without(federation, "release_certificate")) ||
						old.Federation["release_certificate"] != nil || federation["release_certificate"] == nil {
						return conflict()
					}
				}
			}
			for id, d := range old.Devices {
				if replacement, ok := t.Devices[id]; ok {
					if replacement.Key != d.Key {
						return conflict()
					}
					if d.Revoked {
						replacement.Revoked = true
						t.Devices[id] = replacement
					}
				}
			}
		}
		s.Tenants[t.ID] = t
		return nil
	})
}
