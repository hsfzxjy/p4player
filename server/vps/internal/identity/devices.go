package identity

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"time"
)

func defaultScope() []string {
	return []string{"capabilities", "search", "videos_get", "sync_push", "sync_pull", "sync_snapshot"}
}

func (h *Handler) deviceChallenge(s *State, t *Tenant, id string, b Object, now time.Time) (Object, error) {
	device := Str(b["device_id"])
	if !fields(b, []string{"device_id"}) || !identifier(device) {
		return nil, bad("Invalid device identifier.")
	}
	purgeChallenges(s, now)
	if len(s.Challenges) > 10000 {
		return nil, fail(429, "rate_limited", "Challenge capacity exceeded.")
	}
	challenge, e := randomID()
	if e != nil {
		return nil, e
	}
	nonce, e := randomID()
	if e != nil {
		return nil, e
	}
	p := Object{"challenge_id": challenge, "nonce": nonce, "device_id": device, "tenant_id": t.ID, "library_id": t.LibraryID, "manifest_id": id, "writer_node_id": h.localNodeID(t.ID), "writer_origin": h.Origin, "expires_at": utc(now.Add(2 * time.Minute))}
	s.Challenges[challenge] = Challenge{Fields: p}
	return p, nil
}
func (h *Handler) deviceToken(ctx context.Context, s *State, t *Tenant, id string, b Object, now time.Time) (Object, error) {
	if !fields(b, []string{"challenge", "device_proof"}) {
		return nil, bad("Invalid device proof fields.")
	}
	c := Obj(b["challenge"])
	key := Str(c["challenge_id"])
	device := Str(c["device_id"])
	d, ok := t.Devices[device]
	old, found := s.Challenges[key]
	if !ok || d.Revoked || !found || old.Used || old.InvitationDigest != "" || !same(c, old.Fields) || !current(Str(c["expires_at"]), now) || c["manifest_id"] != id || c["device_id"] != device || c["tenant_id"] != t.ID || c["library_id"] != t.LibraryID {
		return nil, unauth()
	}
	if h.DeviceRevoked != nil {
		if revoked, e := h.DeviceRevoked(ctx, t.ID, device); e != nil || revoked {
			return nil, unauth()
		}
	}
	pub, e := public(d.Key)
	if e != nil || !Verify("device-token", pub, Str(b["device_proof"]), manifestScope(t.ID, t.LibraryID, id), Object{"role": "device", "device_id": device}, c) {
		return nil, unauth()
	}
	token, e := h.issueDevice(t, device, id, now)
	if e != nil {
		return nil, e
	}
	old.Used = true
	s.Challenges[key] = old
	return token, nil
}
func (h *Handler) ownerCommand(ctx context.Context, s *State, t *Tenant, id, path string, b Object, now time.Time) (Object, error) {
	command := Str(b["command_id"])
	expires := Str(b["expires_at"])
	expiry, e := parseTime(expires)
	if !identifier(command) || e != nil || !now.Before(expiry) || expiry.After(now.Add(15*time.Minute)) {
		return nil, bad("Invalid or expired command.")
	}
	var label string
	switch path {
	case "/v1/devices/pairing-invite":
		label = "device-pairing-invite"
		if !fields(b, []string{"command_id", "invitation_id", "invitation_secret_digest", "expires_at", "owner_signature"}, "existing_device_id") {
			return nil, bad("Invalid invitation command.")
		}
	case "/v1/devices/revoke":
		label = "device-revoke"
		if !fields(b, []string{"command_id", "device_id", "expires_at", "owner_signature"}) {
			return nil, bad("Invalid revocation command.")
		}
	}
	if !verifyOwner(t, label, manifestScope(t.ID, t.LibraryID, id), Obj(b["owner_signature"]), Without(b, "owner_signature")) {
		return nil, unauth()
	}
	digest, e := Digest(label, b)
	if e != nil {
		return nil, e
	}
	slot := t.ID + "\x00" + t.LibraryID + "\x00" + command
	if old, ok := s.Commands[slot]; ok {
		if old.Digest != digest {
			return nil, conflict()
		}
		return old.Result, nil
	}
	var result Object
	if label == "device-pairing-invite" {
		invitation := Str(b["invitation_id"])
		secret := Str(b["invitation_secret_digest"])
		oldDevice := Str(b["existing_device_id"])
		if !identifier(invitation) || !validDigest(secret) {
			return nil, bad("Invalid pairing invitation.")
		}
		if _, ok := s.Invitations[secret]; ok {
			return nil, conflict()
		}
		if oldDevice != "" {
			if d, ok := t.Devices[oldDevice]; !ok || d.Revoked {
				return nil, conflict()
			}
		}
		s.Invitations[secret] = Invitation{ID: invitation, Purpose: "pair_device", Tenant: t.ID, Library: t.LibraryID, Digest: secret, ExistingDevice: oldDevice, Expires: expires}
		result = Object{"command_id": command, "invitation_id": invitation, "expires_at": expires}
	} else {
		device := Str(b["device_id"])
		d, ok := t.Devices[device]
		if !ok || !identifier(device) {
			return nil, fail(404, "device_not_found", "Device does not exist.")
		}
		if h.OnRevocation == nil {
			return nil, unavailable()
		}
		seq, e := h.OnRevocation(ctx, t.ID, t.LibraryID, device, command)
		if e != nil {
			return nil, e
		}
		if _, e := Counter(seq); e != nil {
			return nil, unavailable()
		}
		d.Revoked = true
		t.Devices[device] = d
		result = Object{"command_id": command, "device_id": device, "commit_seq": seq, "status": "revoked"}
	}
	s.Commands[slot] = Command{Digest: digest, Result: result}
	return result, nil
}

func tokenWire(prefix, label string, h *Handler, scope, claims Object) (string, error) {
	node, key, err := NodeIdentity(h.Key, Str(scope["tenant_id"]))
	if err != nil || claims["issuer_node_id"] != node {
		return "", unauth()
	}
	signer := Object{"role": "node", "node_id": node}
	sig, e := Sign(label, key, scope, signer, claims)
	if e != nil {
		return "", e
	}
	b, e := Canonical(claims)
	if e != nil {
		return "", e
	}
	return prefix + "." + Encode64(b) + "." + sig, nil
}
func (h *Handler) issueDevice(t *Tenant, device, id string, now time.Time) (Object, error) {
	d, ok := t.Devices[device]
	if !ok || d.Revoked || Obj(t.Federation["manifest"])["writer_node_id"] != h.localNodeID(t.ID) {
		return nil, unauth()
	}
	expiry := utc(now.Add(15 * time.Minute))
	claims := Object{"tenant_id": t.ID, "library_id": t.LibraryID, "manifest_id": id, "issuer_node_id": h.localNodeID(t.ID), "device_id": device, "issued_at": utc(now), "expires_at": expiry, "scopes": d.Scope}
	token, e := tokenWire("p4a1", "device-access", h, manifestScope(t.ID, t.LibraryID, id), claims)
	if e != nil {
		return nil, e
	}
	return Object{"device_id": device, "access_token": token, "expires_at": expiry}, nil
}

// Auth verifies the credential against the retained manifest and locally known
// device grant. For non-writer requests the router must additionally implement
// authority verification/forwarding and only permit replica grants on search.
func (h *Handler) Auth(ctx context.Context, env Object, bearer string) (Principal, error) {
	var answer Principal
	err := h.persist(ctx, func(s *State) error {
		t, m, id, e := accepted(s, env)
		if e != nil {
			return e
		}
		parts := strings.Split(strings.TrimPrefix(bearer, "Bearer "), ".")
		if len(parts) != 3 || len(bearer) > 8192 {
			return unauth()
		}
		prefix, label := parts[0], "device-access"
		if prefix == "p4s1" {
			label = "replica-search"
		} else if prefix != "p4a1" {
			return unauth()
		}
		b, e := Decode64(parts[1], -1)
		if e != nil {
			return unauth()
		}
		c, e := DecodeObject(b)
		if e != nil {
			return unauth()
		}
		canonical, e := Canonical(c)
		if e != nil || !bytes.Equal(canonical, b) {
			return unauth()
		}
		required := []string{"tenant_id", "library_id", "manifest_id", "issuer_node_id", "device_id", "issued_at", "expires_at", "scopes"}
		if prefix == "p4s1" {
			required = append(required, "reader_node_ids", "min_checkpoint", "collection_id")
		}
		if !fields(c, required) || c["tenant_id"] != t.ID || c["library_id"] != t.LibraryID || c["manifest_id"] != id || c["issuer_node_id"] != m["writer_node_id"] {
			return unauth()
		}
		issued, e1 := parseTime(Str(c["issued_at"]))
		expires, e2 := parseTime(Str(c["expires_at"]))
		now := h.now()
		if e1 != nil || e2 != nil || issued.After(now) || !now.Before(expires) || expires.Sub(issued) > 15*time.Minute {
			return unauth()
		}
		pub, e := public(Str(Writer(m)["key"]))
		if e != nil || !Verify(label, pub, parts[2], manifestScope(t.ID, t.LibraryID, id), Object{"role": "node", "node_id": c["issuer_node_id"]}, c) {
			return unauth()
		}
		device := Str(c["device_id"])
		d, ok := t.Devices[device]
		if d.Revoked {
			return unauth()
		}
		if !ok {
			if prefix != "p4a1" || m["writer_node_id"] == h.localNodeID(t.ID) {
				return unauth()
			}
			// Only forward: the current writer rechecks its live grant.
			d.Scope = defaultScope()
			answer.ForwardOnly = true
		}
		if h.DeviceRevoked != nil {
			if revoked, e := h.DeviceRevoked(ctx, t.ID, device); e != nil || revoked {
				return unauth()
			}
		}
		claims := Arr(c["scopes"])
		if len(claims) == 0 {
			return unauth()
		}
		if prefix == "p4s1" {
			if len(claims) != 1 || claims[0] != "search" {
				return unauth()
			}
			audience := false
			prior := ""
			for _, a := range Arr(c["reader_node_ids"]) {
				node := Str(a)
				if node == "" || node <= prior {
					return unauth()
				}
				prior = node
				if node == h.localNodeID(t.ID) {
					audience = true
				}
			}
			cp := Obj(c["min_checkpoint"])
			if !audience || !validDigest(Str(cp["digest"])) {
				return unauth()
			}
			if _, e := Counter(Str(cp["commit_seq"])); e != nil {
				return unauth()
			}
			if col := c["collection_id"]; col != nil && !identifier(Str(col)) {
				return unauth()
			}
			answer.ReplicaSearch = true
			answer.MinCheckpoint = cp
			answer.CollectionID = Str(c["collection_id"])
		}
		for _, x := range claims {
			permission := Str(x)
			if permission == "" || !contains(d.Scope, permission) {
				return unauth()
			}
			answer.Scopes = append(answer.Scopes, permission)
		}
		answer.TenantID = t.ID
		answer.LibraryID = t.LibraryID
		answer.ManifestID = id
		answer.DeviceID = device
		return nil
	})
	return answer, err
}
func contains(values []string, match string) bool {
	for _, v := range values {
		if v == match {
			return true
		}
	}
	return false
}
func (p Principal) Allows(scope string) bool { return contains(p.Scopes, scope) }

// IssueSearchGrant issues the narrower outage credential after normal writer
// authorization; the caller must select only active replicas with known coverage.
func (h *Handler) IssueSearchGrant(ctx context.Context, env Object, p Principal, readers []string, checkpoint Object, collection string) (Object, error) {
	if p.ReplicaSearch || !p.Allows("search") || len(readers) == 0 || len(readers) > 4 || !validDigest(Str(checkpoint["digest"])) {
		return nil, unauth()
	}
	if _, e := Counter(Str(checkpoint["commit_seq"])); e != nil {
		return nil, e
	}
	var result Object
	err := h.persist(ctx, func(s *State) error {
		t, m, id, e := accepted(s, env)
		if e != nil {
			return e
		}
		if p.TenantID != t.ID || p.LibraryID != t.LibraryID || p.ManifestID != id || m["writer_node_id"] != h.localNodeID(t.ID) {
			return unauth()
		}
		if h.Authority == nil || h.Authority(ctx, t.ID, t.LibraryID, t.Federation) != nil {
			return unavailable()
		}
		device, ok := t.Devices[p.DeviceID]
		if !ok || device.Revoked || !contains(device.Scope, "search") {
			return unauth()
		}
		prior := ""
		for _, aud := range readers {
			if aud <= prior || aud == h.localNodeID(t.ID) {
				return errors.New("readers must be unique, sorted replicas")
			}
			prior = aud
			found := false
			for _, n := range Arr(m["members"]) {
				if Obj(n)["node_id"] == aud {
					found = true
				}
			}
			if !found {
				return unauth()
			}
		}
		now := h.now()
		expiry := utc(now.Add(15 * time.Minute))
		var col any
		if collection != "" {
			col = collection
		}
		claims := Object{"tenant_id": t.ID, "library_id": t.LibraryID, "manifest_id": id, "issuer_node_id": h.localNodeID(t.ID), "device_id": p.DeviceID, "issued_at": utc(now), "expires_at": expiry, "scopes": []string{"search"}, "reader_node_ids": readers, "min_checkpoint": checkpoint, "collection_id": col}
		token, e := tokenWire("p4s1", "replica-search", h, manifestScope(t.ID, t.LibraryID, id), claims)
		if e != nil {
			return e
		}
		result = Object{"token": token, "expires_at": expiry}
		return nil
	})
	return result, err
}
