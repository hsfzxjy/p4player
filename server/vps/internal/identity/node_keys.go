package identity

import (
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/sha256"
	"errors"
	"strings"
)

// NodeIdentity derives a distinct Ed25519 signer for a deployment and tenant.
// Its local deployment seed must be provisioned independently on each node.
// The deployment key is not a federation signing key.
func NodeIdentity(deployment ed25519.PrivateKey, tenantID string) (string, ed25519.PrivateKey, error) {
	if len(deployment) != ed25519.PrivateKeySize {
		return "", nil, errors.New("invalid deployment key")
	}
	suffix := strings.TrimPrefix(tenantID, "p4t1_")
	if suffix == tenantID {
		return "", nil, errors.New("invalid tenant identifier")
	}
	tenant, err := Decode64(suffix, sha256.Size)
	if err != nil {
		return "", nil, errors.New("invalid tenant identifier")
	}

	// HKDF-SHA256 Extract and a single 32-byte output block of Expand.
	// Both public labels are versioned; replacing either changes identity
	// and therefore requires a certified membership transition.
	const salt = "p4player.node-key.hkdf-sha256.v1\x00"
	const info = "p4player.tenant-node-ed25519.v1\x00"
	extract := hmac.New(sha256.New, []byte(salt))
	_, _ = extract.Write(deployment.Seed())
	expand := hmac.New(sha256.New, extract.Sum(nil))
	_, _ = expand.Write([]byte(info))
	_, _ = expand.Write(tenant)
	_, _ = expand.Write([]byte{1})
	key := ed25519.NewKeyFromSeed(expand.Sum(nil))
	return NodeFingerprint(key.Public().(ed25519.PublicKey)), key, nil
}

// NodeFingerprint is the existing v1 representation of a node's enrolled key.
func NodeFingerprint(public ed25519.PublicKey) string {
	sum := sha256.Sum256(public)
	return "p4n1_" + Encode64(sum[:])
}
