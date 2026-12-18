package identity

import (
	"context"
	"crypto/ed25519"
	"fmt"
	"time"
)

func (h *Handler) enrollmentChallenge(s *State, b Object, now time.Time) (Object, error) {
	if !fields(b, []string{"claim_id", "purpose", "invitation", "tenant_id", "library_id"}) || !identifier(Str(b["claim_id"])) || !identifier(Str(b["library_id"])) {
		return nil, bad("Invalid enrollment challenge request.")
	}
	raw, e := Decode64(Str(b["invitation"]), 32)
	if e != nil {
		return nil, unauth()
	}
	tenant, library := Str(b["tenant_id"]), Str(b["library_id"])
	member := h.MemberFor(tenant)
	if member == nil {
		return nil, bad("Invalid tenant identity.")
	}
	digest := HashRaw(raw)
	inv, ok := s.Invitations[digest]
	claim := Str(b["claim_id"])
	if !ok || inv.Purpose != Str(b["purpose"]) || !current(inv.Expires, now) || inv.UsedBy != "" && inv.UsedBy != claim || inv.Tenant != "" && inv.Tenant != tenant || inv.Library != "" && inv.Library != library {
		return nil, unauth()
	}
	for _, c := range s.Challenges {
		if c.InvitationDigest == digest && c.Fields["claim_id"] == claim && current(Str(c.Fields["expires_at"]), now) {
			if c.Fields["tenant_id"] != tenant || c.Fields["library_id"] != library {
				return nil, conflict()
			}
			return c.Fields, nil
		}
	}
	if len(s.Challenges) > 10000 {
		purgeChallenges(s, now)
		if len(s.Challenges) > 10000 {
			return nil, fail(429, "rate_limited", "Challenge capacity exceeded.")
		}
	}
	id, e := randomID()
	if e != nil {
		return nil, e
	}
	nonce, e := randomID()
	if e != nil {
		return nil, e
	}
	expire, _ := parseTime(inv.Expires)
	if x := now.Add(2 * time.Minute); x.Before(expire) {
		expire = x
	}
	c := Object{"challenge_id": id, "claim_id": claim, "invitation_id": inv.ID, "purpose": inv.Purpose, "tenant_id": tenant, "library_id": library, "destination_node_id": member["node_id"], "destination_node_key": member["key"], "destination_origin": h.Origin, "nonce": nonce, "expires_at": utc(expire)}
	s.Challenges[id] = Challenge{Fields: c, InvitationDigest: digest}
	return c, nil
}
func purgeChallenges(s *State, now time.Time) {
	for k, x := range s.Challenges {
		if !current(Str(x.Fields["expires_at"]), now) {
			delete(s.Challenges, k)
		}
	}
}

func (h *Handler) enrollmentClaim(ctx context.Context, s *State, b Object, now time.Time) (Object, error) {
	if !fields(b, []string{"challenge", "tenant_id", "library_id", "charter", "charter_digest", "owner_key_version", "owner_delegations"}, "owner_proof", "device_id", "device_key", "device_proof", "genesis_manifest") {
		return nil, bad("Invalid claim fields.")
	}
	c := Obj(b["challenge"])
	claim := Str(c["claim_id"])
	opDigest, e := Digest("enrollment-claim", b)
	if e != nil {
		return nil, e
	}
	if receipt, ok := s.Claims[claim]; ok {
		if receipt.Digest != opDigest {
			return nil, unauth()
		}
		t := s.Tenants[receipt.Tenant]
		if t == nil {
			return nil, unavailable()
		}
		return h.claimResult(t, claim, receipt.Device, receipt.Purpose, false, now)
	}
	old, ok := s.Challenges[Str(c["challenge_id"])]
	if !ok || old.InvitationDigest == "" || !same(c, old.Fields) {
		return nil, unauth()
	}
	inv, found := s.Invitations[old.InvitationDigest]
	if !found || inv.UsedBy != "" && inv.UsedBy != claim {
		return nil, unauth()
	}
	tenant, library := Str(b["tenant_id"]), Str(b["library_id"])
	member := h.MemberFor(tenant)
	if member == nil || c["tenant_id"] != tenant || c["library_id"] != library ||
		c["destination_node_id"] != member["node_id"] || c["destination_node_key"] != member["key"] ||
		!identifier(library) || inv.Tenant != "" && inv.Tenant != tenant || inv.Library != "" && inv.Library != library {
		return nil, unauth()
	}
	charter, digest, owner, version, err := validateOwnership(b, tenant, library)
	if err != nil {
		return nil, err
	}
	tScope := scope(tenant, library)
	value := Without(b, "owner_proof", "device_proof")
	purpose := inv.Purpose
	device := Str(b["device_id"])
	deviceKey := Str(b["device_key"])
	if purpose != "pair_device" {
		if !Verify("enrollment-owner", owner, Str(b["owner_proof"]), tScope, Object{"role": "owner", "key_version": version}, value) {
			return nil, unauth()
		}
	} else if _, set := b["owner_proof"]; set {
		return nil, bad("Pairing does not accept an owner proof; the invitation authorizes the operation.")
	}
	if purpose != "existing_tenant" {
		pub, e := public(deviceKey)
		if e != nil || !identifier(device) || !Verify("enrollment-device", pub, Str(b["device_proof"]), tScope, Object{"role": "device", "device_id": device}, value) {
			return nil, unauth()
		}
	} else if b["device_id"] != nil || b["device_key"] != nil || b["device_proof"] != nil {
		return nil, bad("Pending admission cannot issue a device grant.")
	}
	if old.Used || !current(Str(c["expires_at"]), now) || !current(inv.Expires, now) {
		return nil, unauth()
	}
	t := s.Tenants[tenant]
	switch purpose {
	case "new_tenant", "existing_tenant":
		if t != nil {
			return nil, conflict()
		}
		t = &Tenant{ID: tenant, LibraryID: library, CharterDigest: digest, Charter: charter, KeyVersion: version, OwnerKey: Encode64(owner), Pending: purpose == "existing_tenant", Devices: map[string]Device{}}
		if purpose == "new_tenant" {
			f, err := h.genesis(t, Obj(b["genesis_manifest"]))
			if err != nil {
				return nil, err
			}
			t.Federation = f
			t.Devices[device] = Device{Key: deviceKey, Scope: defaultScope()}
		} else if b["genesis_manifest"] != nil {
			return nil, bad("Existing-tenant admission cannot create another genesis.")
		}
		if h.Provision == nil {
			return nil, unavailable()
		}
		if err := h.Provision(ctx, tenant, library, t.Federation, t.Pending); err != nil {
			return nil, err
		}
		s.Tenants[tenant] = t
	case "pair_device":
		if b["genesis_manifest"] != nil {
			return nil, bad("Pairing cannot create a genesis.")
		}
		if t == nil || t.Pending || t.LibraryID != library || t.CharterDigest != digest || t.KeyVersion != version || t.OwnerKey != Encode64(owner) || h.Authority == nil || h.Authority(ctx, tenant, library, t.Federation) != nil {
			return nil, unavailable()
		}
		if inv.ExistingDevice != "" {
			d, ok := t.Devices[device]
			if inv.ExistingDevice != device || !ok || d.Revoked || d.Key != deviceKey {
				return nil, unauth()
			}
		} else {
			if _, ok := t.Devices[device]; ok {
				return nil, conflict()
			}
			grant := Device{Key: deviceKey, Scope: defaultScope()}
			if h.OnDeviceGrant != nil {
				if err := h.OnDeviceGrant(ctx, tenant, library, device, opDigest, grant); err != nil {
					return nil, err
				}
			}
			t.Devices[device] = grant
		}
	default:
		return nil, bad("Unknown enrollment purpose.")
	}
	s.Claims[claim] = Claim{Digest: opDigest, Tenant: tenant, Library: library, Device: device, Purpose: purpose}
	inv.UsedBy = claim
	s.Invitations[old.InvitationDigest] = inv
	old.Used = true
	s.Challenges[Str(c["challenge_id"])] = old
	return h.claimResult(t, claim, device, purpose, true, now)
}

func (h *Handler) claimResult(t *Tenant, claim, device, purpose string, issue bool, now time.Time) (Object, error) {
	if purpose == "existing_tenant" {
		return Object{"status": "admitted_pending_membership", "claim_id": claim, "tenant_id": t.ID, "library_id": t.LibraryID, "member": h.MemberFor(t.ID)}, nil
	}
	result := Object{"status": "active", "claim_id": claim, "federation": t.Federation}
	if issue {
		d, err := Digest("manifest", Obj(t.Federation["manifest"]))
		if err != nil {
			return nil, err
		}
		token, err := h.issueDevice(t, device, d, now)
		if err != nil {
			return nil, err
		}
		result["device"] = token
	}
	return result, nil
}
func same(a, b Object) bool {
	x, e := Canonical(a)
	y, z := Canonical(b)
	return e == nil && z == nil && string(x) == string(y)
}
func validateOwnership(b Object, tenant, library string) (Object, string, ed25519.PublicKey, string, error) {
	charter := Obj(b["charter"])
	if !fields(charter, []string{"tenant_id", "library_id", "genesis_key", "registrar", "signature"}) || Str(charter["tenant_id"]) != tenant || Str(charter["library_id"]) != library {
		return nil, "", nil, "", unauth()
	}
	genesis, e := public(Str(charter["genesis_key"]))
	if e != nil || TenantID(genesis) != tenant {
		return nil, "", nil, "", unauth()
	}
	registrar := Obj(charter["registrar"])
	if !fields(registrar, []string{"node_id", "url", "key"}) || !identifier(Str(registrar["node_id"])) || !normalizeOrigin(Str(registrar["url"])) {
		return nil, "", nil, "", unauth()
	}
	if pub, e := public(Str(registrar["key"])); e != nil || NodeFingerprint(pub) != Str(registrar["node_id"]) {
		return nil, "", nil, "", unauth()
	}
	tScope := scope(tenant, library)
	if !Verify("charter", genesis, Str(charter["signature"]), tScope, Object{"role": "genesis"}, Without(charter, "signature")) {
		return nil, "", nil, "", unauth()
	}
	digest, e := Digest("charter-id", charter)
	if e != nil || digest != Str(b["charter_digest"]) {
		return nil, "", nil, "", unauth()
	}
	chain := Arr(b["owner_delegations"])
	if len(chain) == 0 || len(chain) > 64 {
		return nil, "", nil, "", unauth()
	}
	owner := genesis
	version := ""
	for i, x := range chain {
		d := Obj(x)
		next := fmt.Sprint(i + 1)
		if !fields(d, []string{"charter_digest", "key_version", "key", "signature"}) || Str(d["key_version"]) != next || Str(d["charter_digest"]) != digest {
			return nil, "", nil, "", unauth()
		}
		signer := Object{"role": "genesis"}
		if i > 0 {
			signer = Object{"role": "owner", "key_version": version}
		}
		if !Verify("owner-delegation", owner, Str(d["signature"]), tScope, signer, Without(d, "signature")) {
			return nil, "", nil, "", unauth()
		}
		owner, e = public(Str(d["key"]))
		if e != nil {
			return nil, "", nil, "", unauth()
		}
		version = next
	}
	if version != Str(b["owner_key_version"]) {
		return nil, "", nil, "", unauth()
	}
	return charter, digest, owner, version, nil
}
func (h *Handler) genesis(t *Tenant, g Object) (Object, error) {
	if !fields(g, []string{"manifest", "owner_signature"}) {
		return nil, bad("Owner-signed genesis manifest is required.")
	}
	m := Obj(g["manifest"])
	digest, e := ValidateManifest(m)
	if e != nil {
		return nil, bad("Invalid genesis manifest.")
	}
	node, key, keyErr := NodeIdentity(h.Key, t.ID)
	if keyErr != nil {
		return nil, unauth()
	}
	member := h.MemberFor(t.ID)
	a := Arr(m["members"])
	if m["tenant_id"] != t.ID || m["library_id"] != t.LibraryID || m["epoch"] != "1" || m["previous"] != nil || m["writer_node_id"] != node || len(a) != 1 || !same(Obj(a[0]), member) || !same(Obj(t.Charter["registrar"]), member) {
		return nil, unauth()
	}
	mScope := manifestScope(t.ID, t.LibraryID, digest)
	if !verifyOwner(t, "owner-manifest", mScope, Obj(g["owner_signature"]), m) {
		return nil, unauth()
	}
	cp, e := Digest("genesis-checkpoint", Object{"scope": mScope, "charter_digest": t.CharterDigest, "commit_seq": "0"})
	if e != nil {
		return nil, e
	}
	checkpoint := Object{"commit_seq": "0", "digest": cp}
	value := Object{"charter_digest": t.CharterDigest, "checkpoint": checkpoint}
	signer := Object{"role": "node", "node_id": node}
	enroll, e := Sign("genesis-enrollment", key, mScope, signer, value)
	if e != nil {
		return nil, e
	}
	vote, e := Sign("genesis-vote", key, mScope, signer, value)
	if e != nil {
		return nil, e
	}
	proof := Object{"kind": "genesis", "charter_digest": t.CharterDigest, "checkpoint": checkpoint, "votes": []any{Object{"node_id": node, "signature": vote}}, "enrollment_receipts": []any{Object{"node_id": node, "signature": enroll}}}
	return Object{"manifest": m, "owner_signature": g["owner_signature"], "activation_proof": proof}, nil
}
func verifyOwner(t *Tenant, domain string, scope, signature, value Object) bool {
	if !fields(signature, []string{"key_version", "signature"}) || signature["key_version"] != t.KeyVersion {
		return false
	}
	owner, e := public(t.OwnerKey)
	return e == nil && Verify(domain, owner, Str(signature["signature"]), scope, Object{"role": "owner", "key_version": t.KeyVersion}, value)
}
