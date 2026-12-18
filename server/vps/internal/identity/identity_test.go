package identity

import (
	"context"
	"crypto/ed25519"
	"encoding/hex"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"
)

type memStore struct{ s State }

func (m *memStore) UpdateIdentity(_ context.Context, _ string, fn func(*State) error) error {
	raw, _ := json.Marshal(m.s)
	var next State
	if err := json.Unmarshal(raw, &next); err != nil {
		return err
	}
	if e := fn(&next); e != nil {
		return e
	}
	m.s = next
	return nil
}
func proof(t *testing.T, k ed25519.PrivateKey, label string, sc, signer, val Object) string {
	t.Helper()
	p, e := Sign(label, k, sc, signer, val)
	if e != nil {
		t.Fatal(e)
	}
	return p
}
func generated(t *testing.T) (ed25519.PublicKey, ed25519.PrivateKey) {
	t.Helper()
	pub, k, e := ed25519.GenerateKey(nil)
	if e != nil {
		t.Fatal(e)
	}
	return pub, k
}
func TestFixtureSignatures(t *testing.T) {
	raw, e := os.ReadFile("../../../../docs/api/signing-vectors-v1.json")
	if e != nil {
		t.Fatal(e)
	}
	fixture, e := DecodeObject(raw)
	if e != nil {
		t.Fatal(e)
	}
	pub, e := public(Str(fixture["public_key"]))
	if e != nil {
		t.Fatal(e)
	}
	if TenantID(pub) != fixture["tenant_id"] {
		t.Fatal("tenant-id vector mismatch")
	}
	for _, x := range Arr(fixture["vectors"]) {
		v := Obj(x)
		label := Str(v["label"])
		o := Obj(v["object"])
		p, e := Preimage(label, o)
		if e != nil || hex.EncodeToString(p) != v["preimage_hex"] || HashRaw(p) != v["sha256"] {
			t.Fatalf("preimage: %v", v["case"])
		}
		if !Verify(label, pub, Str(v["signature"]), Obj(o["scope"]), Obj(o["signer"]), Obj(o["value"])) {
			t.Fatalf("valid vector failed: %v", v["case"])
		}
		if Verify("other", pub, Str(v["signature"]), Obj(o["scope"]), Obj(o["signer"]), Obj(o["value"])) {
			t.Fatalf("cross-domain signature passed: %v", v["case"])
		}
	}
}
func TestStrictObject(t *testing.T) {
	for _, s := range []string{"{}", "{\"emoji\":\"\\ud83d\\ude00\"}", "{\"a\":{\"x\":1},\"b\":[null,true]}"} {
		if _, e := DecodeObject([]byte(s)); e != nil {
			t.Fatal(s, e)
		}
	}
	for _, s := range []string{"{\"a\":1,\"\\u0061\":2}", "{\"nested\":{\"a\":1,\"a\":2}}", "{\"a\":\"\\ud800\"}", "{\"a\":\"\\udc00\"}", "{} {}", "[]"} {
		if _, e := DecodeObject([]byte(s)); e == nil {
			t.Fatal("accepted", s)
		}
	}
	c, e := Canonical(Object{"\ue000": "b", "😀": "a", "s": "<x>&\u2028", "n": 1e-7})
	if e != nil || string(c) != "{\"n\":1e-7,\"s\":\"<x>&\u2028\",\"😀\":\"a\",\"\ue000\":\"b\"}" {
		t.Fatalf("noncanonical %s %v", c, e)
	}
}
func TestEnrollmentRenewalPairRevocation(t *testing.T) {
	ctx := context.Background()
	store := &memStore{}
	_, nk := generated(t)
	gen, gk := generated(t)
	owner, ok := generated(t)
	dev, dk := generated(t)
	now := time.Date(2027, 1, 1, 12, 0, 0, 0, time.UTC)
	h := &Handler{Store: store, NodeID: "node-a", Origin: "https://a.example.test", Key: nk, Now: func() time.Time { return now },
		Provision: func(_ context.Context, tenant, library string, f Object, pending bool) error {
			if pending || tenant == "" || library != "library-a" || f["activation_proof"] == nil {
				t.Fatal("invalid provision")
			}
			return nil
		},
		Authority:    func(context.Context, string, string, Object) error { return nil },
		OnRevocation: func(context.Context, string, string, string, string) (string, error) { return "1", nil }}
	tenant := TenantID(gen)
	library := "library-a"
	sc := scope(tenant, library)
	genesisSigner := Object{"role": "genesis"}
	ownerSigner := Object{"role": "owner", "key_version": "1"}
	member := h.MemberFor(tenant)
	charter := Object{"tenant_id": tenant, "library_id": library, "genesis_key": Encode64(gen), "registrar": member}
	charter["signature"] = proof(t, gk, "charter", sc, genesisSigner, charter)
	digest, _ := Digest("charter-id", charter)
	del := Object{"charter_digest": digest, "key_version": "1", "key": Encode64(owner)}
	del["signature"] = proof(t, gk, "owner-delegation", sc, genesisSigner, del)
	manifest := Object{"tenant_id": tenant, "library_id": library, "epoch": "1", "previous": nil, "protocol": Object{"major": 1, "minor": 0}, "writer_node_id": member["node_id"], "members": []any{member}}
	md, e := ValidateManifest(manifest)
	if e != nil {
		t.Fatal(e)
	}
	ms := manifestScope(tenant, library, md)
	genesis := Object{"manifest": manifest, "owner_signature": Object{"key_version": "1", "signature": proof(t, ok, "owner-manifest", ms, ownerSigner, manifest)}}
	secret := Encode64(make([]byte, 32))
	if e := h.IssueInvitation(ctx, "invite-1", secret, "new_tenant", "", now.Add(time.Hour)); e != nil {
		t.Fatal(e)
	}
	call := func(expected int, path string, req Object) Object {
		t.Helper()
		code, result := h.Handle(ctx, path, req, "")
		if code != expected {
			t.Fatalf("%s expected %d, got %d: %v", path, expected, code, result)
		}
		return Obj(result)
	}
	challenge := call(200, "/v1/enrollment/challenge", Object{"claim_id": "claim-a", "purpose": "new_tenant", "invitation": secret, "tenant_id": tenant, "library_id": library})
	if challenge["destination_node_key"] != member["key"] || challenge["destination_node_id"] != member["node_id"] || challenge["tenant_id"] != tenant || challenge["library_id"] != library {
		t.Fatal("missing enrollment identity binding")
	}
	another, _ := generated(t)
	call(409, "/v1/enrollment/challenge", Object{"claim_id": "claim-a", "purpose": "new_tenant", "invitation": secret, "tenant_id": TenantID(another), "library_id": library})
	claim := Object{"challenge": challenge, "tenant_id": tenant, "library_id": library, "charter": charter, "charter_digest": digest, "owner_key_version": "1", "owner_delegations": []any{del}, "device_id": "dev1", "device_key": Encode64(dev), "genesis_manifest": genesis}
	claim["owner_proof"] = proof(t, ok, "enrollment-owner", sc, ownerSigner, claim)
	claim["device_proof"] = proof(t, dk, "enrollment-device", sc, Object{"role": "device", "device_id": "dev1"}, Without(claim, "owner_proof"))
	enrolled := call(200, "/v1/enrollment/claim", claim)
	env := func(b Object) Object { return Object{"federation": enrolled["federation"], "body": b} }
	token := Str(Obj(enrolled["device"])["access_token"])
	if p, e := h.Auth(ctx, env(Object{}), token); e != nil || p.DeviceID != "dev1" || !p.Allows("search") {
		t.Fatalf("auth failed %+v %v", p, e)
	}
	replay := call(200, "/v1/enrollment/claim", claim)
	if replay["device"] != nil {
		t.Fatal("replayed secret")
	}
	now = now.Add(16 * time.Minute)
	call(200, "/v1/devices/challenge", env(Object{"device_id": "dev1"}))
	if call(200, "/v1/enrollment/claim", claim)["device"] != nil {
		t.Fatal("durable replay returned a credential")
	}
	if _, e := h.Auth(ctx, env(Object{}), token); e == nil {
		t.Fatal("expired token authorized")
	}
	c := call(200, "/v1/devices/challenge", env(Object{"device_id": "dev1"}))
	authorityProof := proof(t, dk, "device-token", ms, Object{"role": "device", "device_id": "dev1"}, c)
	renew := Object{"challenge": c, "device_proof": authorityProof}
	fresh := call(200, "/v1/devices/token", env(renew))
	call(401, "/v1/devices/token", env(renew))
	pairSecret := strings.Repeat("a", 32)
	pair := Object{"command_id": "cmd-pair", "invitation_id": "invite-pair", "invitation_secret_digest": HashRaw([]byte(pairSecret)), "expires_at": utc(now.Add(5 * time.Minute))}
	pair["owner_signature"] = Object{"key_version": "1", "signature": proof(t, ok, "device-pairing-invite", ms, ownerSigner, pair)}
	call(200, "/v1/devices/pairing-invite", env(pair))
	c2 := call(200, "/v1/enrollment/challenge", Object{"claim_id": "claim-b", "purpose": "pair_device", "invitation": Encode64([]byte(pairSecret)), "tenant_id": tenant, "library_id": library})
	dp2, dk2 := generated(t)
	claim2 := Object{"challenge": c2, "tenant_id": tenant, "library_id": library, "charter": charter, "charter_digest": digest, "owner_key_version": "1", "owner_delegations": []any{del}, "device_id": "dev2", "device_key": Encode64(dp2)}
	claim2["device_proof"] = proof(t, dk2, "enrollment-device", sc, Object{"role": "device", "device_id": "dev2"}, claim2)
	device2 := Obj(call(200, "/v1/enrollment/claim", claim2)["device"])
	revoke := Object{"command_id": "cmd-remove", "device_id": "dev1", "expires_at": utc(now.Add(2 * time.Minute))}
	revoke["owner_signature"] = Object{"key_version": "1", "signature": proof(t, ok, "device-revoke", ms, ownerSigner, revoke)}
	for i := 0; i < 2; i++ {
		if call(200, "/v1/devices/revoke", env(revoke))["commit_seq"] != "1" {
			t.Fatal("unstable revocation")
		}
	}
	if _, e := h.Auth(ctx, env(Object{}), Str(fresh["access_token"])); e == nil {
		t.Fatal("revoked credential accepted")
	}
	if _, e := h.Auth(ctx, env(Object{}), Str(device2["access_token"])); e != nil {
		t.Fatal("unrelated device denied", e)
	}
}
