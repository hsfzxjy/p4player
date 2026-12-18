package identity

import (
	"bytes"
	"crypto/ed25519"
	"encoding/hex"
	"testing"
)

func TestTenantNodeKeyIsolation(t *testing.T) {
	root := ed25519.NewKeyFromSeed(make([]byte, 32))
	tenant := "p4t1_" + Encode64(bytes.Repeat([]byte{17}, 32))
	id, key, err := NodeIdentity(root, tenant)
	if err != nil {
		t.Fatal(err)
	}
	// HKDF-SHA256 fixture independently computed with Python's hmac.digest.
	const want = "fd1ab0b6857ffe4d236fb5a6032f615524296437bfc317f19bcc826328906469"
	if got := hex.EncodeToString(key.Seed()); got != want {
		t.Fatalf("tenant seed %s, want %s", got, want)
	}
	if id != NodeFingerprint(key.Public().(ed25519.PublicKey)) {
		t.Fatal("inconsistent fingerprint")
	}
	idAgain, keyAgain, err := NodeIdentity(root, tenant)
	if err != nil || idAgain != id || !bytes.Equal(key, keyAgain) {
		t.Fatal("unstable key")
	}
	tenant2 := "p4t1_" + Encode64(bytes.Repeat([]byte{18}, 32))
	altid, alt, e := NodeIdentity(root, tenant2)
	if e != nil || altid == id || bytes.Equal(key, alt) {
		t.Fatal("tenant isolation failure")
	}
	other, e2, e := NodeIdentity(ed25519.NewKeyFromSeed(bytes.Repeat([]byte{23}, 32)), tenant)
	if e != nil || other == id || bytes.Equal(key, e2) {
		t.Fatal("deployment isolation failure")
	}
	sample := []byte("reserved test signed record")
	sig := ed25519.Sign(key, sample)
	if ed25519.Verify(root.Public().(ed25519.PublicKey), sample, sig) || ed25519.Verify(alt.Public().(ed25519.PublicKey), sample, sig) {
		t.Fatal("scope confused proof")
	}
	if _, _, e := NodeIdentity(root, "tenant-unscoped"); e == nil {
		t.Fatal("invalid tenant received a key")
	}
}
