package peerwire

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"fmt"
	"net/http"
	"testing"
	"time"
)

func TestPeerRequestAndIndependentSignatureBase(t *testing.T) {
	key := ed25519.NewKeyFromSeed(make([]byte, 32))
	pub := key.Public().(ed25519.PublicKey)
	now := time.Unix(1700000000, 0)
	target := "https://a.example.test/federation/v1/status"
	body := []byte("{\"tenant_id\":\"tenant-id\"}")
	req, _ := http.NewRequest("POST", target, bytes.NewReader(body))
	if e := SignRequest(req, body, key, "node-a", now); e != nil {
		t.Fatal(e)
	}
	nonce, exp, e := VerifyRequest(req, target, body, pub, "node-a", now)
	if e != nil || nonce == "" || exp.Sub(now) != time.Minute {
		t.Fatalf("signature rejected: %v", e)
	}

	// Construct the RFC 9421 message signature base independently from the
	// package's base builder and sign it using a different parameter order.
	d := req.Header.Get("Content-Digest")
	p := fmt.Sprintf("(\"@method\" \"@target-uri\" \"content-type\" \"content-digest\");nonce=\"fixture\";keyid=\"node-a\";expires=%d;created=%d", now.Add(time.Minute).Unix(), now.Unix())
	b := fmt.Sprintf("\"@method\": POST\n\"@target-uri\": %s\n\"content-type\": application/json\n\"content-digest\": %s\n\"@signature-params\": %s", target, d, p)
	req.Header.Set("Signature-Input", "p4p="+p)
	req.Header.Set("Signature", "p4p=:"+base64.StdEncoding.EncodeToString(ed25519.Sign(key, []byte(b)))+":")
	if nonce, _, e := VerifyRequest(req, target, body, pub, "node-a", now); e != nil || nonce != "fixture" {
		t.Fatalf("independent signature rejected: %v", e)
	}
	for _, bad := range []struct {
		target string
		body   []byte
		keyID  string
		now    time.Time
	}{
		{"https://another.example.test/federation/v1/status", body, "node-a", now},
		{target, append(append([]byte{}, body...), byte(' ')), "node-a", now},
		{target, body, "node-b", now},
		{target, body, "node-a", now.Add(time.Minute)},
	} {
		if _, _, e := VerifyRequest(req, bad.target, bad.body, pub, bad.keyID, bad.now); e == nil {
			t.Fatal("invalid binding accepted")
		}
	}
	req.Header.Add("Content-Digest", d)
	if _, _, e := VerifyRequest(req, target, body, pub, "node-a", now); e == nil {
		t.Fatal("duplicate digest accepted")
	}
}

func TestPeerResponseBindsRequestAndRange(t *testing.T) {
	key := ed25519.NewKeyFromSeed(make([]byte, 32))
	pub := key.Public().(ed25519.PublicKey)
	now := time.Unix(1700000000, 0)
	target := "https://a.example.test/federation/v1/snapshot/chunk"
	req, _ := http.NewRequest("POST", target, nil)
	in := []byte("{\"range\":\"4..8\"}")
	if e := SignRequest(req, in, key, "node-a", now); e != nil {
		t.Fatal(e)
	}
	out := []byte{0, 0xf0, 0x01, 0x05}
	headers := make(http.Header)
	headers.Set("Content-Type", "application/octet-stream")
	headers.Set("P4P-Chunk-Offset", "4")
	headers.Set("P4P-Chunk-Length", "4")
	if e := SignResponse(headers, 200, req, target, out, key, "node-a", now); e != nil {
		t.Fatal(e)
	}
	response := &http.Response{StatusCode: 200, Header: headers}
	if _, _, e := VerifyResponse(response, req, target, out, pub, "node-a", now); e != nil {
		t.Fatal(e)
	}
	headers.Set("P4P-Chunk-Offset", "8")
	if _, _, e := VerifyResponse(response, req, target, out, pub, "node-a", now); e == nil {
		t.Fatal("tampered chunk offset accepted")
	}
	headers.Set("P4P-Chunk-Offset", "4")
	altered := req.Clone(req.Context())
	altered.Header.Set("Content-Digest", digest([]byte("other request")))
	if _, _, e := VerifyResponse(response, altered, target, out, pub, "node-a", now); e == nil {
		t.Fatal("tampered request digest accepted")
	}
	response.StatusCode = 201
	if _, _, e := VerifyResponse(response, req, target, out, pub, "node-a", now); e == nil {
		t.Fatal("tampered response status accepted")
	}
}
