package identity

import (
	"context"
	"errors"
)

type DeviceChange struct {
	DeviceID  string
	PublicKey string
	Scopes    []string
	Revoked   bool
}

// InstallDeviceChanges updates the local credential cache after the caller has
// verified and durably applied the certified tenant commit. The tenant DB
// checkpoint and revocation markers remain authoritative on the replica.
func (h *Handler) InstallDeviceChanges(ctx context.Context, tenant, library, manifestID string, changes []DeviceChange) error {
	if !validDigest(manifestID) {
		return errors.New("invalid identity replay manifest")
	}
	return h.persist(ctx, func(state *State) error {
		t := state.Tenants[tenant]
		if t == nil || t.Pending || t.LibraryID != library {
			return unavailable()
		}
		local, e := Digest("manifest", Obj(t.Federation["manifest"]))
		if e != nil || local != manifestID {
			return conflict()
		}
		for _, c := range changes {
			if !identifier(c.DeviceID) {
				return errors.New("invalid device identifier")
			}
			old, has := t.Devices[c.DeviceID]
			if c.Revoked {
				if has {
					old.Revoked = true
					t.Devices[c.DeviceID] = old
				}
				continue
			}
			if _, e := public(c.PublicKey); e != nil {
				return e
			}
			if has {
				if old.Key != c.PublicKey {
					return conflict()
				}
				// Grant replay may not widen scope or revert an earlier revocation.
				continue
			}
			if len(c.Scopes) == 0 || len(c.Scopes) > 32 {
				return errors.New("invalid device scopes")
			}
			for _, scope := range c.Scopes {
				if !contains(defaultScope(), scope) {
					return errors.New("unknown device scope")
				}
			}
			t.Devices[c.DeviceID] = Device{Key: c.PublicKey, Scope: append([]string(nil), c.Scopes...)}
		}
		return nil
	})
}
