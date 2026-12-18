//go:build linux && cgo

package vps

import (
	"context"
	"encoding/json"
	"errors"
	"strconv"

	"github.com/hsfzxjy/p4player/server/vps/internal/catalog"
	"github.com/hsfzxjy/p4player/server/vps/internal/federation"
	"github.com/hsfzxjy/p4player/server/vps/internal/identity"
	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

const fedRow = "federation"
const catRow = "catalog"
const journalRow = "signed_journal"

type txKey struct{}
type tenantTx struct {
	tenant string
	conn   *storage.Conn
}
type fedStore struct {
	s      *Server
	tenant string
}

func (x fedStore) with(ctx context.Context, write bool, fn func(context.Context, *federation.State) error) error {
	return x.s.store.With(ctx, x.tenant, false, write, func(c *storage.Conn) error {
		if err := ensureNotSuspended(c); err != nil {
			return err
		}
		var f federation.State
		ok, err := c.Read(fedRow, &f)
		if err != nil {
			return err
		}
		if !ok {
			return federation.NotMember
		}
		if err = fn(context.WithValue(ctx, txKey{}, tenantTx{x.tenant, c}), &f); err != nil {
			return err
		}
		if write {
			return c.Write(fedRow, &f)
		}
		return nil
	})
}
func (x fedStore) View(ctx context.Context, fn func(context.Context, *federation.State) error) error {
	return x.with(ctx, false, fn)
}
func (x fedStore) Update(ctx context.Context, fn func(context.Context, *federation.State) error) error {
	return x.with(ctx, true, fn)
}
func (s *Server) provision(ctx context.Context, tenant, library string, initial O, pending bool) error {
	return s.store.With(ctx, tenant, true, true, func(c *storage.Conn) error {
		var existing federation.State
		ok, err := c.Read(fedRow, &existing)
		if err != nil {
			return err
		}
		f := federation.State{NodeID: s.nodeFor(tenant), Mode: federation.Pending, Jobs: map[string]*federation.Job{}}
		if !pending {
			if err = decode(initial, &f.Active); err != nil || f.Active.Manifest.TenantID != tenant || f.Active.Manifest.LibraryID != library {
				return federation.Untrusted
			}
			f.ActiveID, err = federation.DigestManifest(f.Active.Manifest)
			if err != nil {
				return err
			}
			if err = decode(obj(initial["activation_proof"])["checkpoint"], &f.Tip); err != nil || f.Tip.CommitSeq != "0" || f.Tip.Digest == "" {
				return federation.Untrusted
			}
			f.Mode = federation.Active
			f.Covered = &f.Tip
		} else {
			f.Active.Manifest.TenantID = tenant
			f.Active.Manifest.LibraryID = library
			f.Tip = federation.Checkpoint{CommitSeq: "0", Digest: emptyCutDigest(tenant, library, s.nodeFor(tenant))}
		}
		if ok {
			if existing.NodeID != s.nodeFor(tenant) || existing.Active.Manifest.LibraryID != library || existing.ActiveID != f.ActiveID || existing.Mode != f.Mode {
				return federation.Conflict
			}
			return nil
		}
		var cat catalog.State
		if err = cat.Init(); err != nil {
			return err
		}
		cat.CertifiedDigest = f.Tip.Digest
		if err = c.Write(catRow, &cat); err != nil {
			return err
		}
		return c.Write(fedRow, &f)
	})
}
func (s *Server) authority(ctx context.Context, tenant, library string, env O) error {
	digest, err := identity.ValidateManifest(obj(env["manifest"]))
	if err != nil {
		return err
	}
	return (fedStore{s, tenant}).View(ctx, func(_ context.Context, f *federation.State) error {
		if f.Active.Manifest.LibraryID != library {
			return federation.NotMember
		}
		return f.CheckWrite(digest, f.NodeID)
	})
}
func checkpoint(x federation.Checkpoint) O { return O{"commit_seq": x.CommitSeq, "digest": x.Digest} }
func scope(f federation.State) O {
	return O{"tenant_id": f.Active.Manifest.TenantID, "library_id": f.Active.Manifest.LibraryID, "manifest_id": f.ActiveID}
}
func (s *Server) appendEntry(f *federation.State, entries *[]O, seq string, id, digest, receipt any, changes any) error {
	entry := O{"epoch": f.Active.Manifest.Epoch, "previous_checkpoint": checkpoint(f.Tip), "checkpoint": O{"commit_seq": seq}, "changes": changes, "device_id": id, "operation_digest": digest, "receipt": receipt}
	// Normalize typed catalog records to canonical wire scalars before hashing.
	v, err := wire(entry)
	if err != nil {
		return err
	}
	d, err := identity.Digest("checkpoint", O{"scope": scope(*f), "entry": v})
	if err != nil {
		return err
	}
	v["checkpoint"] = O{"commit_seq": seq, "digest": d}
	sig, err := s.recordSigning(context.Background(), f.NodeID, "commit-entry", scope(*f), v)
	if err != nil {
		return err
	}
	v["proof"] = O{"node_id": f.NodeID, "signature": sig}
	*entries = append(*entries, v)
	f.Tip = federation.Checkpoint{CommitSeq: seq, Digest: d}
	f.Covered = &f.Tip
	return nil
}
func (s *Server) revoke(ctx context.Context, tenant, library, device, commandID string) (seq string, err error) {
	err = (fedStore{s, tenant}).Update(ctx, func(ctx context.Context, f *federation.State) error {
		if f.Active.Manifest.LibraryID != library {
			return federation.NotMember
		}
		if e := f.CheckWrite(f.ActiveID, f.NodeID); e != nil {
			return e
		}
		c := ctx.Value(txKey{}).(tenantTx).conn
		if have, e := c.Read("revocation:"+commandID, &seq); e != nil {
			return e
		} else if have {
			return nil
		}
		var cat catalog.State
		ok, e := c.Read(catRow, &cat)
		if e != nil {
			return e
		}
		if !ok {
			return errors.New("catalog unavailable")
		}
		cat.Seq++
		seq = strconv.FormatUint(cat.Seq, 10)
		var entries []O
		if _, e = c.Read(journalRow, &entries); e != nil {
			return e
		}
		if e = s.appendEntry(f, &entries, seq, nil, nil, nil, []O{{"kind": "device.revoke", "commit_seq": seq, "device_id": device}}); e != nil {
			return e
		}
		cat.CertifiedDigest = f.Tip.Digest
		if e = c.Write(journalRow, entries); e != nil {
			return e
		}
		if e = c.Write(catRow, &cat); e != nil {
			return e
		}
		if e = c.Write(replicaRevokedPrefix+device, true); e != nil {
			return e
		}
		return c.Write("revocation:"+commandID, seq)
	})
	return
}
func (s *Server) applyPush(ctx context.Context, c *storage.Conn, f *federation.State, cat *catalog.State, device string, b O) (any, error) {
	raw := arr(b["operations"])
	if len(raw) == 0 || len(raw) > 100 {
		return nil, bad()
	}
	ops := make([]json.RawMessage, 0, len(raw))
	for _, v := range raw {
		x, err := json.Marshal(v)
		if err != nil {
			return nil, bad()
		}
		ops = append(ops, x)
	}
	q, err := readQuota(c)
	if err != nil {
		return nil, err
	}
	cat.VideoLimit = q
	start := len(cat.Commits)
	receipts, err := cat.Push(device, ops)
	if err != nil {
		return nil, catalogError(err)
	}
	if err = ctx.Err(); err != nil {
		return nil, err
	}
	var entries []O
	if _, err = c.Read(journalRow, &entries); err != nil {
		return nil, err
	}
	changed := map[string]bool{}
	for _, x := range cat.Commits[start:] {
		if err = s.appendEntry(f, &entries, strconv.FormatUint(x.Seq, 10), x.DeviceID, x.OperationDigest, x.Receipt, x.Changes); err != nil {
			return nil, err
		}
		for _, ch := range x.Changes {
			if ch.Video != nil {
				changed[ch.Video.VideoID] = true
			}
			for _, id := range []string{ch.Alias, ch.Target, ch.VideoID} {
				if id != "" {
					changed[id] = true
				}
			}
		}
	}
	if len(changed) > 0 {
		ids := make([]string, 0, len(changed))
		for id := range changed {
			ids = append(ids, id)
		}
		if err = replaceIndex(c, cat, ids); err != nil {
			return nil, err
		}
	}
	cat.CertifiedDigest = f.Tip.Digest
	if err = c.Write(journalRow, entries); err != nil {
		return nil, err
	}
	if err = c.Write(catRow, cat); err != nil {
		return nil, err
	}
	return O{"receipts": receipts, "high_water_mark": strconv.FormatUint(cat.Seq, 10)}, nil
}

func (s *Server) deviceRevoked(ctx context.Context, tenant, device string) (revoked bool, err error) {
	err = s.store.With(ctx, tenant, false, false, func(c *storage.Conn) error { var e error; revoked, e = replicaRevoked(c, device); return e })
	return
}

func (s *Server) grantDevice(ctx context.Context, tenant, library, device, claim string, grant identity.Device) error {
	return (fedStore{s, tenant}).Update(ctx, func(ctx context.Context, f *federation.State) error {
		if f.Active.Manifest.LibraryID != library {
			return federation.NotMember
		}
		if err := f.CheckWrite(f.ActiveID, f.NodeID); err != nil {
			return err
		}
		c := ctx.Value(txKey{}).(tenantTx).conn
		var done bool
		if yes, err := c.Read("device-grant:"+claim, &done); err != nil {
			return err
		} else if yes {
			return nil
		}
		var cat catalog.State
		if ok, err := c.Read(catRow, &cat); err != nil {
			return err
		} else if !ok {
			return federation.NotMember
		}
		var entries []O
		if _, err := c.Read(journalRow, &entries); err != nil {
			return err
		}
		cat.Seq++
		seq := strconv.FormatUint(cat.Seq, 10)
		if err := s.appendEntry(f, &entries, seq, nil, nil, nil, []O{{"kind": "device.grant", "commit_seq": seq, "grant": O{"device_id": device, "public_key": grant.Key, "scopes": grant.Scope, "revoked": false}}}); err != nil {
			return err
		}
		cat.CertifiedDigest = f.Tip.Digest
		if err := c.Write(journalRow, entries); err != nil {
			return err
		}
		if err := c.Write(catRow, &cat); err != nil {
			return err
		}
		return c.Write("device-grant:"+claim, true)
	})
}

func emptyCutDigest(tenant, library, node string) string {
	return identity.HashRaw([]byte("p4player.pending-cut.v1\x00" + tenant + "\x00" + library + "\x00" + node))
}
