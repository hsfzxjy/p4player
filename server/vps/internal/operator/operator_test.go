package operator

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/fxamacker/cbor/v2"
)

type mem struct{ state State }

func (m *mem) UpdateOperator(_ context.Context, f func(*State) error) error {
	raw, _ := json.Marshal(m.state)
	var s State
	if e := json.Unmarshal(raw, &s); e != nil {
		return e
	}
	if e := f(&s); e != nil {
		return e
	}
	m.state = s
	return nil
}

const testOrigin = "https://operator.example.test"

func mustData(t *testing.T, v any) []byte {
	t.Helper()
	b, e := json.Marshal(v)
	if e != nil {
		t.Fatal(e)
	}
	return b
}
func asObj(v any) map[string]any { x, _ := v.(map[string]any); return x }
func b64(b []byte) string        { return base64.RawURLEncoding.EncodeToString(b) }
func app(t *testing.T, c *Console, path, origin, csrf string, cookie *http.Cookie, body any, want int) (map[string]any, *http.Cookie) {
	t.Helper()
	r := httptest.NewRequest("POST", testOrigin+"/admin/"+path, bytes.NewReader(mustData(t, body)))
	r.TLS = &tls.ConnectionState{}
	r.Header.Set("Origin", origin)
	r.Header.Set("Content-Type", "application/json")
	if csrf != "" {
		r.Header.Set("X-P4P-CSRF", csrf)
	}
	if cookie != nil {
		r.AddCookie(cookie)
	}
	w := httptest.NewRecorder()
	c.ServeHTTP(w, r)
	if w.Code != want {
		t.Fatalf("%s expected %d got %d %s", path, want, w.Code, w.Body.String())
	}
	v := map[string]any{}
	if e := json.Unmarshal(w.Body.Bytes(), &v); e != nil {
		t.Fatal(e)
	}
	var output *http.Cookie
	for _, p := range w.Result().Cookies() {
		if p.Name == cookieName {
			output = p
		}
	}
	return v, output
}

type authenticator struct {
	key *ecdsa.PrivateKey
	id  []byte
}

func auth(t *testing.T) authenticator {
	t.Helper()
	k, e := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if e != nil {
		t.Fatal(e)
	}
	b, e := random(32)
	if e != nil {
		t.Fatal(e)
	}
	return authenticator{k, b}
}
func (a authenticator) proof(t *testing.T, result map[string]any, typ, origin string, counter uint32) map[string]any {
	t.Helper()
	p := asObj(asObj(result["options"])["publicKey"])
	c, ok := p["challenge"].(string)
	if !ok {
		t.Fatalf("missing challenge: %v", p)
	}
	client := mustData(t, map[string]any{"type": typ, "challenge": c, "origin": origin, "crossOrigin": false})
	rp := sha256.Sum256([]byte("operator.example.test"))
	flags := byte(5)
	if typ == "webauthn.create" {
		flags |= 0x40
	}
	raw := append(append([]byte{}, rp[:]...), flags)
	raw = binary.BigEndian.AppendUint32(raw, counter)
	res := map[string]any{"clientDataJSON": b64(client)}
	if typ == "webauthn.create" {
		raw = append(raw, make([]byte, 16)...)
		raw = binary.BigEndian.AppendUint16(raw, uint16(len(a.id)))
		raw = append(raw, a.id...)
		x, y := make([]byte, 32), make([]byte, 32)
		a.key.X.FillBytes(x)
		a.key.Y.FillBytes(y)
		pk, e := cbor.Marshal(map[int]any{1: 2, 3: -7, -1: 1, -2: x, -3: y})
		if e != nil {
			t.Fatal(e)
		}
		raw = append(raw, pk...)
		att, e := cbor.Marshal(map[string]any{"fmt": "none", "attStmt": map[string]any{}, "authData": raw})
		if e != nil {
			t.Fatal(e)
		}
		res["attestationObject"] = b64(att)
	} else {
		digest := sha256.Sum256(client)
		message := append(append([]byte{}, raw...), digest[:]...)
		h := sha256.Sum256(message)
		sig, e := ecdsa.SignASN1(rand.Reader, a.key, h[:])
		if e != nil {
			t.Fatal(e)
		}
		res["authenticatorData"] = b64(raw)
		res["signature"] = b64(sig)
	}
	return map[string]any{"flow_id": result["flow_id"], "credential": map[string]any{"id": b64(a.id), "rawId": b64(a.id), "type": "public-key", "response": res}}
}
func TestPasskeyConsoleLifecycle(t *testing.T) {
	db := &mem{}
	suspended := false
	quota := 100000
	c, e := New(testOrigin, db, Actions{
		List: func(context.Context) ([]LocalService, error) {
			return []LocalService{{TenantID: "tenant", LibraryID: "library", Suspended: suspended, MaxItems: quota}}, nil
		},
		SetSuspended: func(_ context.Context, tenant, library string, value bool) error { suspended = value; return nil },
		SetQuota:     func(_ context.Context, tenant, library string, n int) error { quota = n; return nil },
		IssueInvitation: func(_ context.Context, id, secret, kind, tenant string, expires time.Time) error {
			if !token(id) || !token(secret) || kind != "new_tenant" || !expires.After(time.Now()) {
				t.Fatal("invalid invitation")
			}
			return nil
		},
	})
	if e != nil {
		t.Fatal(e)
	}
	ctx := context.Background()
	empty := map[string]any{}
	app(t, c, "services", testOrigin, "", nil, empty, 401)
	app(t, c, "register/begin", testOrigin, "", nil, map[string]any{"token": b64(make([]byte, 32))}, 401)
	setup, e := c.Bootstrap(ctx, false)
	if e != nil {
		t.Fatal(e)
	}
	reg := map[string]any{"token": setup}
	app(t, c, "register/begin", "https://evil.example.test", "", nil, reg, 403)
	begin, _ := app(t, c, "register/begin", testOrigin, "", nil, reg, 200)
	a := auth(t)
	app(t, c, "register/finish", testOrigin, "", nil, a.proof(t, begin, "webauthn.create", "https://evil.example.test", 0), 401)
	begin, _ = app(t, c, "register/begin", testOrigin, "", nil, reg, 200)
	registration := a.proof(t, begin, "webauthn.create", testOrigin, 0)
	signed, cookie := app(t, c, "register/finish", testOrigin, "", nil, registration, 200)
	if cookie == nil || !cookie.Secure || !cookie.HttpOnly || cookie.Domain != "" || cookie.Path != "/" || cookie.SameSite != http.SameSiteStrictMode {
		t.Fatalf("unsafe session cookie: %+v", cookie)
	}
	csrf := signed["csrf"].(string)
	app(t, c, "register/begin", testOrigin, "", nil, reg, 401)
	app(t, c, "register/finish", testOrigin, "", nil, registration, 401)
	app(t, c, "services", testOrigin, "wrong-csrf", cookie, empty, 401)
	app(t, c, "services", testOrigin, csrf, cookie, empty, 200)
	app(t, c, "suspension", "https://evil.example.test", csrf, cookie, map[string]any{"tenant_id": "tenant", "library_id": "library", "suspended": true}, 403)
	app(t, c, "suspension", testOrigin, csrf, cookie, map[string]any{"tenant_id": "tenant", "library_id": "library", "suspended": true}, 200)
	app(t, c, "quota", testOrigin, csrf, cookie, map[string]any{"tenant_id": "tenant", "library_id": "library", "max_items": 100001}, 400)
	app(t, c, "quota", testOrigin, csrf, cookie, map[string]any{"tenant_id": "tenant", "library_id": "library", "max_items": 5}, 200)
	if quota != 5 {
		t.Fatal("quota callback not invoked")
	}
	if !suspended {
		t.Fatal("operator action not invoked")
	}
	app(t, c, "invitation", testOrigin, csrf, cookie, map[string]any{"purpose": "new_tenant"}, 200)
	app(t, c, "logout", testOrigin, csrf, cookie, empty, 200)
	app(t, c, "services", testOrigin, csrf, cookie, empty, 401)
	begin, _ = app(t, c, "login/begin", testOrigin, "", nil, empty, 200)
	login := a.proof(t, begin, "webauthn.get", testOrigin, 1)
	signed, logged := app(t, c, "login/finish", testOrigin, "", nil, login, 200)
	csrf = signed["csrf"].(string)
	app(t, c, "login/finish", testOrigin, "", nil, login, 401)
	app(t, c, "services", testOrigin, csrf, logged, empty, 200)
	recovery, e := c.Bootstrap(ctx, true)
	if e != nil {
		t.Fatal(e)
	}
	begin, _ = app(t, c, "register/begin", testOrigin, "", nil, map[string]any{"token": recovery}, 200)
	replacement := auth(t)
	app(t, c, "register/finish", testOrigin, "", nil, replacement.proof(t, begin, "webauthn.create", testOrigin, 0), 200)
	app(t, c, "services", testOrigin, csrf, logged, empty, 401)
	begin, _ = app(t, c, "login/begin", testOrigin, "", nil, empty, 200)
	app(t, c, "login/finish", testOrigin, "", nil, a.proof(t, begin, "webauthn.get", testOrigin, 2), 401)
}
