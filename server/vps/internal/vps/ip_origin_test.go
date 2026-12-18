//go:build linux && cgo

package vps

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
)

func TestIPOriginWithoutOperatorConsole(t *testing.T) {
	key := make([]byte, 32)
	if _, err := rand.Read(key); err != nil {
		t.Fatal(err)
	}
	store, err := storage.New(t.TempDir(), key)
	if err != nil {
		t.Fatal(err)
	}
	seed := make([]byte, ed25519.SeedSize)
	if _, err := rand.Read(seed); err != nil {
		t.Fatal(err)
	}
	options := Options{
		Origin:  "https://192.0.2.3:8443",
		NodeKey: ed25519.NewKeyFromSeed(seed),
	}
	if _, err := New(store, options); err == nil {
		t.Fatal("non-loopback IP must not enable the passkey console")
	}
	options.DisableOperatorConsole = true
	server, err := New(store, options)
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{"/admin", "/admin/setup"} {
		w := httptest.NewRecorder()
		server.ServeHTTP(w, httptest.NewRequest(http.MethodGet, options.Origin+path, nil))
		if w.Code != http.StatusNotFound {
			t.Fatalf("%s returned %d with the operator console disabled", path, w.Code)
		}
	}
	if token, err := server.OperatorBootstrap(context.Background(), false); err == nil || token != "" {
		t.Fatal("a disabled console issued a setup token")
	}
	invitation, err := server.Invitation(context.Background(), "new_tenant", "")
	secret, _ := invitation["invitation"].(string)
	if err != nil || invitation["origin"] != options.Origin || secret == "" {
		t.Fatalf("IP-origin CLI invitation failed: %v", err)
	}
	request := httptest.NewRequest(http.MethodPost, options.Origin+"/v1/enrollment/challenge", strings.NewReader("{}"))
	request.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	server.ServeHTTP(w, request)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("API route returned %d instead of rejecting the invalid request", w.Code)
	}
}
